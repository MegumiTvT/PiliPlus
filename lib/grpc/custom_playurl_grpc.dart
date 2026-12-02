import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/grpc/bilibili/app/playurl/v1.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/device.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/fawkes.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/locale.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/network.pb.dart' as network;
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:dio_http2_adapter/dio_http2_adapter.dart';
import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, visibleForTesting;

const _logPrefix = '[CustomPlayUrlGrpc]';

class CustomPlayUrlCredentials {
  const CustomPlayUrlCredentials({
    required this.accessKey,
    required this.mid,
    required this.buvid,
    required this.auroraEid,
  });

  final String accessKey;
  final int mid;
  final String buvid;
  final String auroraEid;
}

class CustomPlayUrlHttpResponse {
  const CustomPlayUrlHttpResponse({
    required this.httpStatus,
    required this.grpcStatus,
    required this.body,
  });

  final int httpStatus;
  final String? grpcStatus;
  final Uint8List body;
}

typedef CustomPlayUrlSender = Future<CustomPlayUrlHttpResponse> Function(
  Uri uri,
  Uint8List body,
  Map<String, String> headers,
);

class CustomPlayUrlAttempt {
  const CustomPlayUrlAttempt._({this.model, this.fallbackReason});

  final PlayUrlModel? model;
  final String? fallbackReason;

  bool get succeeded => model != null;

  factory CustomPlayUrlAttempt.success(PlayUrlModel model) {
    final videos = model.dash?.video ?? const [];
    final highestQuality = videos.fold<int>(
      0,
      (highest, video) => video.id > highest ? video.id : highest,
    );
    CustomPlayUrlGrpc._recordStatusSummary(
      '命中 gRPC：最高 $highestQuality (${videos.length}轨)',
    );
    return CustomPlayUrlAttempt._(model: model);
  }

  factory CustomPlayUrlAttempt.fallback(
    String reason, {
    String? statusSummary,
  }) {
    CustomPlayUrlGrpc._recordStatusSummary(
      statusSummary ?? '回退 REST：$reason',
    );
    if (kDebugMode) debugPrint('$_logPrefix fallback reason=$reason');
    return CustomPlayUrlAttempt._(fallbackReason: reason);
  }
}

abstract final class CustomPlayUrlGrpc {
  static const endpoint =
      'https://grpc.biliapi.net/bilibili.app.playurl.v1.PlayURL/PlayView';
  static const _build = 7141100;
  static const _versionName = '7.14.1';
  static const _channel = 'master';
  static const _platform = 'android';
  static const _mobiApp = 'android';
  static const _minAcceptedQuality = 116;
  static String _lastStatusSummary = '尚未尝试自定义 gRPC 解析';

  static String get lastStatusSummary => _lastStatusSummary;

  static void _recordStatusSummary(String value) {
    _lastStatusSummary = value;
  }

  static Uri get _endpointUri => Uri.parse(endpoint);

  static Future<CustomPlayUrlAttempt> fetch({
    required int aid,
    required int cid,
    required int quality,
  }) async {
    try {
      final account = Accounts.get(AccountType.video);
      final accessKey = account.accessKey;
      final credentials = accessKey == null
          ? null
          : CustomPlayUrlCredentials(
              accessKey: accessKey,
              mid: account.mid,
              buvid: account.buvid,
              auroraEid: account.headers['x-bili-aurora-eid'] ?? '',
            );
      return await fetchWithCredentials(
        aid: aid,
        cid: cid,
        quality: quality,
        isLoggedIn: account.isLogin,
        credentials: credentials,
      );
    } catch (_) {
      return CustomPlayUrlAttempt.fallback('credentials_error');
    }
  }

  @visibleForTesting
  static Future<CustomPlayUrlAttempt> fetchWithCredentials({
    required int aid,
    required int cid,
    required int quality,
    required bool isLoggedIn,
    required CustomPlayUrlCredentials? credentials,
    CustomPlayUrlSender? sender,
  }) async {
    final failure = preflightFailure(
      isLoggedIn: isLoggedIn,
      accessKey: credentials?.accessKey,
    );
    if (failure != null) return CustomPlayUrlAttempt.fallback(failure);
    if (credentials!.mid <= 0 || credentials.buvid.isEmpty) {
      return CustomPlayUrlAttempt.fallback('missing_credentials');
    }

    try {
      final headers = buildHeaders(
        credentials,
        sessionId: Utils.generateRandomString(8),
      );
      if (kDebugMode) debugPrint('$_logPrefix request hit');
      final response = await (sender ?? _send)(
        _endpointUri,
        encodeGrpcFrame(
          encodePlayViewRequest(aid: aid, cid: cid, quality: quality),
        ),
        headers,
      );
      return fromHttpResponse(response);
    } on DioException catch (error) {
      final isTimeout = switch (error.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout => true,
        _ => false,
      };
      return CustomPlayUrlAttempt.fallback(
        isTimeout ? 'timeout' : 'network_error',
      );
    } on TimeoutException {
      return CustomPlayUrlAttempt.fallback('timeout');
    } catch (_) {
      return CustomPlayUrlAttempt.fallback('grpc_error');
    }
  }

  @visibleForTesting
  static String? preflightFailure({
    required bool isLoggedIn,
    required String? accessKey,
  }) {
    if (!isLoggedIn) return 'not_logged_in';
    if (accessKey == null || accessKey.trim().isEmpty) {
      return 'missing_access_key';
    }
    return null;
  }

  @visibleForTesting
  static Uint8List encodePlayViewRequest({
    required int aid,
    required int cid,
    required int quality,
  }) {
    if (aid <= 0 || cid <= 0 || quality <= 0) {
      throw ArgumentError('aid, cid, and quality must be positive');
    }

    final bytes = BytesBuilder(copy: false);
    _writeVarintField(bytes, 1, aid);
    _writeVarintField(bytes, 2, cid);
    _writeVarintField(bytes, 3, 64);
    _writeVarintField(bytes, 5, 400);
    _writeStringField(bytes, 9, 'main.ugc-video-detail.0.0');
    _writeStringField(bytes, 10, 'search.search-result.0.0');
    _writeVarintField(bytes, 12, 2);
    _writeVarintField(bytes, 14, 1);
    return bytes.takeBytes();
  }

  @visibleForTesting
  static Map<String, String> buildHeaders(
    CustomPlayUrlCredentials credentials, {
    required String sessionId,
  }) {
    final locale = Locale(
      cLocale: LocaleIds(language: 'zh', region: 'CN'),
      sLocale: LocaleIds(language: 'zh', region: 'CN'),
    );
    final device = Device(
      appId: 1,
      build: _build,
      buvid: credentials.buvid,
      mobiApp: _mobiApp,
      platform: _platform,
      device: _platform,
      channel: _channel,
      brand: 'Samsung',
      model: 'SM-S9280',
      osver: '12',
      versionName: _versionName,
    );
    final metadata = Metadata(
      accessKey: credentials.accessKey,
      mobiApp: _mobiApp,
      device: _platform,
      build: _build,
      channel: _channel,
      buvid: credentials.buvid,
      platform: _platform,
    );
    final fawkes = FawkesReq(
      appkey: 'android64',
      env: 'prod',
      sessionId: sessionId,
    );
    final networkMetadata = network.Network(
      type: network.NetworkType.WIFI,
      oid: '302780',
    );
    const userAgent =
        'Dalvik/2.1.0 (Linux; U; Android 12; SM-S9280 Build/705addc.0) '
        '$_versionName os/android model/SM-S9280 mobi_app/$_mobiApp '
        'build/$_build channel/$_channel innerVer/7141110 osVer/12 '
        'network/2 grpc-java-cronet/1.36.1';

    return {
      'content-type': 'application/grpc',
      'grpc-encoding': 'gzip',
      'grpc-accept-encoding': 'identity,gzip',
      'grpc-timeout': '18S',
      'user-agent': userAgent,
      'authorization': 'identify_v1 ${credentials.accessKey}',
      'x-bili-mid': credentials.mid.toString(),
      'x-bili-aurora-eid': credentials.auroraEid,
      'x-bili-aurora-zone': '',
      'x-bili-trace-id': Constants.traceId,
      'buvid': credentials.buvid,
      'x-bili-fawkes-req-bin': _encodeBinHeader(fawkes.writeToBuffer()),
      'x-bili-metadata-bin': _encodeBinHeader(metadata.writeToBuffer()),
      'x-bili-device-bin': _encodeBinHeader(device.writeToBuffer()),
      'x-bili-network-bin': _encodeBinHeader(networkMetadata.writeToBuffer()),
      'x-bili-locale-bin': _encodeBinHeader(locale.writeToBuffer()),
      'x-bili-restriction-bin': '',
      'x-bili-exps-bin': '',
    };
  }

  static String _encodeBinHeader(List<int> bytes) =>
      base64Encode(bytes).replaceAll('=', '');

  @visibleForTesting
  static Uint8List encodeGrpcFrame(Uint8List message, {bool gzip = true}) {
    final body = gzip ? const GZipEncoder().encodeBytes(message) : message;
    return Uint8List(5 + body.length)
      ..[0] = gzip ? 1 : 0
      ..buffer.asByteData(1, 4).setUint32(0, body.length, Endian.big)
      ..setAll(5, body);
  }

  @visibleForTesting
  static Uint8List decodeGrpcFrame(Uint8List frame) {
    if (frame.length < 5) throw const FormatException('short gRPC frame');
    final compressionFlag = frame[0];
    if (compressionFlag != 0 && compressionFlag != 1) {
      throw const FormatException('invalid gRPC compression flag');
    }
    final length = ByteData.sublistView(frame, 1, 5).getUint32(0, Endian.big);
    if (frame.length != length + 5) {
      throw const FormatException('gRPC frame length mismatch');
    }
    final body = Uint8List.sublistView(frame, 5);
    return compressionFlag == 1
        ? const GZipDecoder().decodeBytes(body)
        : body;
  }

  @visibleForTesting
  static CustomPlayUrlAttempt fromHttpResponse(
    CustomPlayUrlHttpResponse response,
  ) {
    if (response.httpStatus != 200) {
      return _responseFallback('http_error', response);
    }
    if (response.grpcStatus != null && response.grpcStatus != '0') {
      return _responseFallback('grpc_error', response);
    }
    if (response.grpcStatus == null && response.body.length < 5) {
      return _responseFallback('grpc_error', response);
    }

    try {
      final reply = PlayViewReply.fromBuffer(decodeGrpcFrame(response.body));
      if (!reply.hasVideoInfo()) {
        return _responseFallback('empty_video_streams', response);
      }
      final model = _toPlayUrlModel(reply.videoInfo);
      final videos = model.dash?.video;
      if (videos == null ||
          videos.isEmpty ||
          !videos.any((video) => _hasPlayableUrl(video.baseUrl, video.backupUrl))) {
        return _responseFallback('empty_video_streams', response);
      }
      final highest = videos.map((video) => video.id).reduce(
        (left, right) => left > right ? left : right,
      );
      if (highest < _minAcceptedQuality) {
        return CustomPlayUrlAttempt.fallback(
          'low_quality',
          statusSummary: '回退 REST：low_quality_$highest (${videos.length}轨)',
        );
      }
      if (kDebugMode) {
        debugPrint(
          '$_logPrefix success highestQuality=$highest '
          'videoTracks=${videos.length} audioTracks=${model.dash?.audio?.length ?? 0}',
        );
      }
      return CustomPlayUrlAttempt.success(model);
    } catch (_) {
      return _responseFallback('decode_error', response);
    }
  }

  static CustomPlayUrlAttempt _responseFallback(
    String reason,
    CustomPlayUrlHttpResponse response,
  ) {
    final grpcStatus = response.grpcStatus;
    final safeGrpcStatus =
        grpcStatus != null && RegExp(r'^\d+$').hasMatch(grpcStatus)
        ? grpcStatus
        : 'unknown';
    return CustomPlayUrlAttempt.fallback(
      reason,
      statusSummary:
          '回退 REST：$reason (http=${response.httpStatus}, grpc=$safeGrpcStatus, body=${response.body.length}B)',
    );
  }

  static PlayUrlModel _toPlayUrlModel(VideoInfo info) {
    final formatItems = info.streamList
        .where((stream) => stream.hasStreamInfo())
        .map((stream) => stream.streamInfo)
        .where((streamInfo) => streamInfo.quality > 0)
        .map(
          (streamInfo) => FormatItem(
            quality: streamInfo.quality,
            format: streamInfo.format,
            newDesc: streamInfo.newDescription,
            displayDesc: streamInfo.displayDesc,
          ),
        )
        .toList()
      ..sort((left, right) => (right.quality ?? 0).compareTo(left.quality ?? 0));

    final videos = info.streamList
        .where((stream) => stream.hasStreamInfo() && stream.hasDashVideo())
        .map((stream) {
          final streamInfo = stream.streamInfo;
          final item = stream.dashVideo;
          return VideoItem(
            id: streamInfo.quality,
            quality: VideoQuality.fromFormat(streamInfo.quality, formatItems),
            baseUrl: item.baseUrl,
            backupUrl: item.backupUrl.toList(),
            bandWidth: item.bandwidth,
            width: item.width,
            height: item.height,
            frameRate: item.frameRate,
            codecid: item.codecid,
            mimeType: 'video/mp4',
            codecs: _codecForCodecid(item.codecid),
          );
        })
        .where((item) => _hasPlayableUrl(item.baseUrl, item.backupUrl))
        .toList()
      ..sort((left, right) => right.id.compareTo(left.id));

    final audio = info.dashAudio
        .map(
          (item) => AudioItem.fromJson({
            'id': item.id,
            'baseUrl': item.baseUrl,
            'backupUrl': item.backupUrl.toList(),
            'bandwidth': item.bandwidth,
            'codecid': item.codecid,
            'frameRate': item.frameRate,
            'mime_type': 'audio/mp4',
            'codecs': _codecForCodecid(item.codecid),
          }),
        )
        .where((item) => _hasPlayableUrl(item.baseUrl, item.backupUrl))
        .toList();

    final supportQualities = formatItems
        .map((item) => item.quality)
        .whereType<int>()
        .toList();
    return PlayUrlModel(
      quality: info.quality,
      format: info.format,
      timeLength: info.timelength.toInt(),
      videoCodecid: info.videoCodecid,
      acceptQuality: supportQualities,
      acceptFormat: formatItems
          .map((item) => item.format)
          .whereType<String>()
          .join(','),
      acceptDesc: formatItems.map((item) => item.newDesc).toList(),
      supportFormats: formatItems,
      dash: Dash(
        duration: info.timelength.toInt() ~/ 1000,
        video: videos,
        audio: audio.isEmpty ? null : audio,
      ),
    );
  }

  static bool _hasPlayableUrl(String? baseUrl, List<String>? backupUrl) =>
      _isSupportedHttpUrl(baseUrl) ||
      (backupUrl?.any(_isSupportedHttpUrl) ?? false);

  static bool _isSupportedHttpUrl(String? value) {
    if (value == null || value.isEmpty) return false;
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  @visibleForTesting
  static Uint8List normalizeResponseBody(Object? data) {
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    throw const FormatException('gRPC body is not bytes');
  }

  static String? _codecForCodecid(int codecid) => switch (codecid) {
    7 => 'avc1',
    12 => 'hev1',
    13 => 'av01',
    _ => null,
  };

  static void _writeVarintField(BytesBuilder builder, int field, int value) {
    _writeVarint(builder, field << 3);
    _writeVarint(builder, value);
  }

  static void _writeStringField(BytesBuilder builder, int field, String value) {
    final bytes = utf8.encode(value);
    _writeVarint(builder, (field << 3) | 2);
    _writeVarint(builder, bytes.length);
    builder.add(bytes);
  }

  static void _writeVarint(BytesBuilder builder, int value) {
    var remaining = value;
    while (remaining >= 0x80) {
      builder.addByte((remaining & 0x7f) | 0x80);
      remaining >>= 7;
    }
    builder.addByte(remaining);
  }

  static Future<CustomPlayUrlHttpResponse> _send(
    Uri uri,
    Uint8List body,
    Map<String, String> headers,
  ) async {
    final proxyPort = int.tryParse(Pref.systemProxyPort);
    final useProxy = Pref.enableSystemProxy &&
        Pref.systemProxyHost.isNotEmpty &&
        proxyPort != null;
    final connectionManager = ConnectionManager(
      idleTimeout: const Duration(seconds: 15),
      onClientCreate: useProxy
          ? (_, config) => config
              ..proxy = Uri(
                scheme: 'http',
                host: Pref.systemProxyHost,
                port: proxyPort,
              )
          : null,
    );
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 18),
        responseType: ResponseType.bytes,
      ),
    )..httpClientAdapter = Http2Adapter(connectionManager);

    try {
      final response = await dio.post<Object?>(
        uri.toString(),
        data: body,
        options: Options(
          contentType: 'application/grpc',
          headers: headers,
          validateStatus: (_) => true,
        ),
      );
      final data = normalizeResponseBody(response.data);
      return CustomPlayUrlHttpResponse(
        httpStatus: response.statusCode ?? 0,
        grpcStatus: response.headers.value('Grpc-Status'),
        body: data,
      );
    } finally {
      dio.close(force: true);
      connectionManager.close(force: true);
    }
  }
}
