import 'dart:convert';
import 'dart:typed_data';

import 'package:PiliPlus/grpc/bilibili/app/playurl/v1.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/device.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/fawkes.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/locale.pb.dart';
import 'package:PiliPlus/grpc/bilibili/metadata/network.pb.dart' as network;
import 'package:PiliPlus/grpc/custom_playurl_grpc.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CustomPlayUrlGrpc request encoding', () {
    test('encodes the captured PlayView wire fields and gzip frame', () {
      final frame = CustomPlayUrlGrpc.encodeGrpcFrame(
        CustomPlayUrlGrpc.encodePlayViewRequest(
          aid: 123456,
          cid: 654321,
          quality: 120,
        ),
      );
      final request = _parseRequest(
        CustomPlayUrlGrpc.decodeGrpcFrame(frame),
      );

      expect(request[1], const _WireField(0, 123456));
      expect(request[2], const _WireField(0, 654321));
      expect(request[3], const _WireField(0, 64));
      expect(request[5], const _WireField(0, 400));
      expect(
        request[9],
        const _WireField(2, 'main.ugc-video-detail.0.0'),
      );
      expect(
        request[10],
        const _WireField(2, 'search.search-result.0.0'),
      );
      expect(request[12], const _WireField(0, 2));
      expect(request[14], const _WireField(0, 1));
      expect(request.keys.toList(), [1, 2, 3, 5, 9, 10, 12, 14]);
      expect(frame.first, 1);
    });

    test('encodes captured client metadata with supplied credentials', () {
      const credentials = CustomPlayUrlCredentials(
        accessKey: 'fixture-key',
        mid: 42,
        buvid: 'fixture-buvid',
        auroraEid: 'fixture-eid',
      );
      final headers = CustomPlayUrlGrpc.buildHeaders(
        credentials,
        sessionId: 'fixture-session',
      );
      final metadata = Metadata.fromBuffer(
        base64Decode(base64.normalize(headers['x-bili-metadata-bin']!)),
      );
      final device = Device.fromBuffer(
        base64Decode(base64.normalize(headers['x-bili-device-bin']!)),
      );
      final fawkes = FawkesReq.fromBuffer(
        base64Decode(base64.normalize(headers['x-bili-fawkes-req-bin']!)),
      );
      final locale = Locale.fromBuffer(
        base64Decode(base64.normalize(headers['x-bili-locale-bin']!)),
      );
      final networkMetadata = network.Network.fromBuffer(
        base64Decode(base64.normalize(headers['x-bili-network-bin']!)),
      );

      expect(metadata.accessKey, 'fixture-key');
      expect(metadata.mobiApp, 'android');
      expect(metadata.build, 7141100);
      expect(metadata.channel, 'master');
      expect(metadata.device, 'android');
      expect(metadata.buvid, 'fixture-buvid');
      expect(device.appId, 1);
      expect(device.build, 7141100);
      expect(device.versionName, '7.14.1');
      expect(device.channel, 'master');
      expect(fawkes.appkey, 'android64');
      expect(fawkes.env, 'prod');
      expect(locale.cLocale.language, 'zh');
      expect(locale.cLocale.region, 'CN');
      expect(networkMetadata.type, network.NetworkType.WIFI);
      expect(networkMetadata.oid, '302780');
      expect(headers['authorization'], 'identify_v1 fixture-key');
      expect(headers['x-bili-mid'], '42');
      expect(headers['buvid'], 'fixture-buvid');
      expect(headers['x-bili-trace-id'], isNotEmpty);
      expect(headers['user-agent'], contains('Dalvik/2.1.0'));
      expect(headers['user-agent'], contains('7.14.1'));
      expect(headers['user-agent'], contains('build/7141100'));
      expect(headers['x-bili-metadata-bin'], isNot(contains('=')));
      expect(headers['x-bili-device-bin'], isNot(contains('=')));
      expect(headers['x-bili-fawkes-req-bin'], isNot(contains('=')));
      expect(headers['x-bili-locale-bin'], isNot(contains('=')));
      expect(headers['x-bili-network-bin'], isNot(contains('=')));
      expect(headers['grpc-encoding'], 'gzip');
      expect(headers['grpc-accept-encoding'], 'identity,gzip');
      expect(headers.containsKey('te'), isFalse);
      expect(headers['content-type'], 'application/grpc');
    });

    test('aligns request qn to captured 64 even when higher quality is asked', () {
      final request = _parseRequest(
        CustomPlayUrlGrpc.encodePlayViewRequest(
          aid: 123456,
          cid: 654321,
          quality: 129,
        ),
      );

      expect(request[3], const _WireField(0, 64));
    });
  });

  test('decodes PlayViewReply into the existing 4K DASH model', () {
    final reply = PlayViewReply(
      videoInfo: VideoInfo(
        quality: 64,
        format: 'flv720',
        timelength: Int64(1206833),
        videoCodecid: 7,
        streamList: [
          Stream(
            streamInfo: StreamInfo(
              quality: 120,
              format: 'hdflv2',
              newDescription: '4K 超高清',
              displayDesc: '4K',
            ),
            dashVideo: DashVideo(
              baseUrl: 'http://pcdn.example.invalid:8000/video.m4s',
              backupUrl: ['http://backup.example.invalid:8000/video.m4s'],
              bandwidth: 15919759,
              codecid: 12,
              frameRate: '59.937',
              width: 3840,
              height: 2160,
            ),
          ),
          Stream(
            streamInfo: StreamInfo(
              quality: 116,
              format: 'hdflv2',
              newDescription: '1080P 60帧',
              displayDesc: '1080P60',
            ),
            dashVideo: DashVideo(
              baseUrl: 'relative/video-1080p60.m4s',
              backupUrl: [
                'http://pcdn.example.invalid:8000/video-1080p60.m4s',
              ],
              bandwidth: 8000000,
              codecid: 12,
              frameRate: '59.937',
              width: 1920,
              height: 1080,
            ),
          ),
          Stream(
            streamInfo: StreamInfo(
              quality: 64,
              format: 'flv720',
              newDescription: '720P 准高清',
              displayDesc: '720P',
            ),
            dashVideo: DashVideo(
              baseUrl: 'https://example.invalid/video-720.m4s',
              bandwidth: 878474,
              codecid: 12,
              frameRate: '29.969',
              width: 1280,
              height: 720,
            ),
          ),
        ],
        dashAudio: [
          DashItem(
            id: 30232,
            baseUrl: 'https://example.invalid/audio.m4s',
            bandwidth: 110772,
          ),
        ],
      ),
    );
    final result = CustomPlayUrlGrpc.fromHttpResponse(
      CustomPlayUrlHttpResponse(
        httpStatus: 200,
        grpcStatus: '0',
        body: CustomPlayUrlGrpc.encodeGrpcFrame(
          Uint8List.fromList(reply.writeToBuffer()),
        ),
      ),
    );

    expect(result.succeeded, isTrue);
    final model = result.model!;
    expect(model.quality, 64);
    expect(model.format, 'flv720');
    expect(model.timeLength, 1206833);
    expect(model.videoCodecid, 7);
    expect(model.supportFormats?.length, 3);
    expect(model.supportFormats?.first.quality, 120);
    expect(model.supportFormats?.first.newDesc, '4K 超高清');

    final video = model.dash!.video!.first;
    expect(video.id, 120);
    expect(video.baseUrl, 'http://pcdn.example.invalid:8000/video.m4s');
    expect(video.backupUrl, ['http://backup.example.invalid:8000/video.m4s']);
    expect(video.bandWidth, 15919759);
    expect(video.width, 3840);
    expect(video.height, 2160);
    expect(video.frameRate, '59.937');
    expect(video.codecid, 12);
    expect(video.codecs, 'hev1');
    expect(video.mimeType, 'video/mp4');
    expect(model.dash!.video!.map((item) => item.id), [120, 116, 64]);
    expect(CustomPlayUrlGrpc.lastStatusSummary, '命中 gRPC：最高 120 (3轨)');
    expect(model.dash?.audio?.single.id, 30232);
    expect(model.dash?.audio?.single.mimeType, 'audio/mp4');
  });

  test('decodes HTTP 200 gRPC body when trailers omit grpc-status', () {
    final reply = PlayViewReply(
      videoInfo: VideoInfo(
        quality: 64,
        format: 'flv720',
        timelength: Int64(1206833),
        streamList: [
          Stream(
            streamInfo: StreamInfo(
              quality: 120,
              format: 'hdflv2',
              newDescription: '4K 超高清',
              displayDesc: '4K',
            ),
            dashVideo: DashVideo(
              baseUrl: 'http://pcdn.example.invalid:8000/video.m4s',
              bandwidth: 15919759,
              codecid: 12,
              frameRate: '59.937',
              width: 3840,
              height: 2160,
            ),
          ),
        ],
      ),
    );

    final result = CustomPlayUrlGrpc.fromHttpResponse(
      CustomPlayUrlHttpResponse(
        httpStatus: 200,
        grpcStatus: null,
        body: CustomPlayUrlGrpc.encodeGrpcFrame(
          Uint8List.fromList(reply.writeToBuffer()),
        ),
      ),
    );

    expect(result.succeeded, isTrue);
    expect(result.model?.dash?.video?.single.id, 120);
    expect(CustomPlayUrlGrpc.lastStatusSummary, '命中 gRPC：最高 120 (1轨)');
  });

  test('rejects unsupported and relative stream addresses', () {
    final reply = PlayViewReply(
      videoInfo: VideoInfo(
        streamList: [
          Stream(
            streamInfo: StreamInfo(quality: 120, format: 'hdflv2'),
            dashVideo: DashVideo(
              baseUrl: 'ftp://example.invalid/video.m4s',
              backupUrl: ['relative/video.m4s', 'http:///missing-host.m4s'],
            ),
          ),
        ],
      ),
    );
    final result = CustomPlayUrlGrpc.fromHttpResponse(
      CustomPlayUrlHttpResponse(
        httpStatus: 200,
        grpcStatus: '0',
        body: CustomPlayUrlGrpc.encodeGrpcFrame(
          Uint8List.fromList(reply.writeToBuffer()),
        ),
      ),
    );

    expect(result.model, isNull);
    expect(result.fallbackReason, 'empty_video_streams');
  });

  test('falls back to REST when only low quality streams (<= 32) return', () {
    final reply = PlayViewReply(
      videoInfo: VideoInfo(
        quality: 32,
        streamList: [
          Stream(
            streamInfo: StreamInfo(quality: 32, format: 'flv480'),
            dashVideo: DashVideo(
              baseUrl: 'http://pcdn.example.invalid:8000/480.m4s',
              bandwidth: 400000,
              codecid: 12,
            ),
          ),
          Stream(
            streamInfo: StreamInfo(quality: 16, format: 'mp4'),
            dashVideo: DashVideo(
              baseUrl: 'http://pcdn.example.invalid:8000/360.m4s',
              bandwidth: 250000,
              codecid: 12,
            ),
          ),
        ],
      ),
    );
    final result = CustomPlayUrlGrpc.fromHttpResponse(
      CustomPlayUrlHttpResponse(
        httpStatus: 200,
        grpcStatus: '0',
        body: CustomPlayUrlGrpc.encodeGrpcFrame(
          Uint8List.fromList(reply.writeToBuffer()),
        ),
      ),
    );

    expect(result.model, isNull);
    expect(result.fallbackReason, 'low_quality');
    expect(CustomPlayUrlGrpc.lastStatusSummary, '回退 REST：low_quality_32 (2轨)');
  });

  test('normalizes a List<int> response body to Uint8List', () {
    final result = CustomPlayUrlGrpc.normalizeResponseBody([0, 1, 2, 255]);

    expect(result, isA<Uint8List>());
    expect(result, [0, 1, 2, 255]);
  });

  group('automatic fallback', () {
    test('does not send for an anonymous account', () async {
      var sent = false;
      final attempt = await CustomPlayUrlGrpc.fetchWithCredentials(
        aid: 1,
        cid: 2,
        quality: 120,
        isLoggedIn: false,
        credentials: null,
        sender: (_, _, _) async {
          sent = true;
          return CustomPlayUrlHttpResponse(
            httpStatus: 200,
            grpcStatus: '0',
            body: Uint8List(0),
          );
        },
      );

      expect(attempt.fallbackReason, 'not_logged_in');
      expect(sent, isFalse);
    });

    test('does not send when accessKey is empty', () async {
      var sent = false;
      final attempt = await CustomPlayUrlGrpc.fetchWithCredentials(
        aid: 1,
        cid: 2,
        quality: 120,
        isLoggedIn: true,
        credentials: const CustomPlayUrlCredentials(
          accessKey: ' ',
          mid: 42,
          buvid: 'fixture-buvid',
          auroraEid: 'fixture-eid',
        ),
        sender: (_, _, _) async {
          sent = true;
          return CustomPlayUrlHttpResponse(
            httpStatus: 200,
            grpcStatus: '0',
            body: Uint8List(0),
          );
        },
      );

      expect(attempt.fallbackReason, 'missing_access_key');
      expect(
        CustomPlayUrlGrpc.lastStatusSummary,
        '回退 REST：missing_access_key',
      );
      expect(sent, isFalse);
    });

    test('falls back on a non-zero gRPC status', () async {
      final attempt = await CustomPlayUrlGrpc.fetchWithCredentials(
        aid: 1,
        cid: 2,
        quality: 120,
        isLoggedIn: true,
        credentials: const CustomPlayUrlCredentials(
          accessKey: 'fixture-key',
          mid: 42,
          buvid: 'fixture-buvid',
          auroraEid: 'fixture-eid',
        ),
        sender: (uri, _, _) async {
          expect(uri.toString(), CustomPlayUrlGrpc.endpoint);
          return CustomPlayUrlHttpResponse(
            httpStatus: 200,
            grpcStatus: '7',
            body: Uint8List(0),
          );
        },
      );

      expect(attempt.model, isNull);
      expect(attempt.fallbackReason, 'grpc_error');
      expect(
        CustomPlayUrlGrpc.lastStatusSummary,
        '回退 REST：grpc_error (http=200, grpc=7, body=0B)',
      );
      for (final secret in [
        'fixture-key',
        'fixture-eid',
        'fixture-buvid',
        'grpc.biliapi.net',
      ]) {
        expect(CustomPlayUrlGrpc.lastStatusSummary, isNot(contains(secret)));
      }
    });

    test('falls back when grpc-status is omitted and body is empty', () {
      final attempt = CustomPlayUrlGrpc.fromHttpResponse(
        CustomPlayUrlHttpResponse(
          httpStatus: 200,
          grpcStatus: null,
          body: Uint8List(0),
        ),
      );

      expect(attempt.model, isNull);
      expect(attempt.fallbackReason, 'grpc_error');
      expect(
        CustomPlayUrlGrpc.lastStatusSummary,
        '回退 REST：grpc_error (http=200, grpc=unknown, body=0B)',
      );
    });

    test('does not expose non-numeric gRPC status text in diagnostics', () {
      CustomPlayUrlGrpc.fromHttpResponse(
        CustomPlayUrlHttpResponse(
          httpStatus: 200,
          grpcStatus: '7 authorization=fixture-key',
          body: Uint8List(0),
        ),
      );

      expect(
        CustomPlayUrlGrpc.lastStatusSummary,
        '回退 REST：grpc_error (http=200, grpc=unknown, body=0B)',
      );
      expect(CustomPlayUrlGrpc.lastStatusSummary, isNot(contains('fixture-key')));
    });
  });
}

Map<int, _WireField> _parseRequest(Uint8List bytes) {
  final fields = <int, _WireField>{};
  var offset = 0;
  while (offset < bytes.length) {
    final tag = _readVarint(bytes, offset);
    offset = tag.$2;
    final fieldNumber = tag.$1 >> 3;
    final wireType = tag.$1 & 7;
    if (wireType == 0) {
      final value = _readVarint(bytes, offset);
      offset = value.$2;
      fields[fieldNumber] = _WireField(wireType, value.$1);
    } else if (wireType == 2) {
      final length = _readVarint(bytes, offset);
      offset = length.$2;
      final end = offset + length.$1;
      fields[fieldNumber] = _WireField(
        wireType,
        utf8.decode(bytes.sublist(offset, end)),
      );
      offset = end;
    } else {
      throw FormatException('unsupported wire type $wireType');
    }
  }
  return fields;
}

(int, int) _readVarint(Uint8List bytes, int offset) {
  var result = 0;
  var shift = 0;
  while (offset < bytes.length) {
    final byte = bytes[offset++];
    result |= (byte & 0x7f) << shift;
    if ((byte & 0x80) == 0) return (result, offset);
    shift += 7;
  }
  throw const FormatException('truncated varint');
}

class _WireField {
  const _WireField(this.wireType, this.value);

  final int wireType;
  final Object value;

  @override
  bool operator ==(Object other) =>
      other is _WireField &&
      other.wireType == wireType &&
      other.value == value;

  @override
  int get hashCode => Object.hash(wireType, value);
}
