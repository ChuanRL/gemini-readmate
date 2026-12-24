import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/core/gemini_api_client.dart';
import 'package:gemini_readmate/services/core/rpd_cache_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _StubResponder = ({int statusCode, dynamic body}) Function(
  String apiKey,
  String modelName,
  RequestOptions options,
);

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this._responder);

  final _StubResponder _responder;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final apiKey = (options.headers['x-goog-api-key'] ?? '').toString();
    final modelMatch = RegExp(r'/models/([^:]+):').firstMatch(options.path);
    final modelName = modelMatch?.group(1) ?? '';

    final result = _responder(apiKey, modelName, options);
    final payload = result.body is String ? result.body as String : jsonEncode(result.body);
    return ResponseBody.fromString(
      payload,
      result.statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _rpdBody({String quotaId = 'GenerateRequestsPerDayPerProjectPerModel-FreeTier'}) {
  return {
    'error': {
      'code': 429,
      'status': 'RESOURCE_EXHAUSTED',
      'message': 'Quota exceeded for metric.',
      'details': [
        {
          'violations': [
            {'quotaId': quotaId, 'quotaValue': '20'},
          ],
        },
      ],
    },
  };
}

Map<String, dynamic> _serviceUnavailableBody() {
  return {
    'error': {
      'code': 503,
      'status': 'UNAVAILABLE',
      'message': 'This model is currently experiencing high demand.',
    },
  };
}

Map<String, dynamic> _okBody() {
  return {
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': 'ok'},
          ],
        },
      },
    ],
  };
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    RpdCacheService.resetForTest();
    await RpdCacheService.init();
    GeminiApiClient.resetCancelToken();
    GeminiApiClient.resetKeyCursors(clearModelCache: true);
    GeminiApiClient.debugResetTransientPenalties();
    GeminiApiClient.debugTransientRescueDelay = Duration.zero;
  });

  tearDown(() {
    GeminiApiClient.debugDioFactory = null;
    GeminiApiClient.debugKeysProvider = null;
    GeminiApiClient.debugResetTransientPenalties();
    GeminiApiClient.debugTransientRescueDelay = const Duration(milliseconds: 1500);
    GeminiApiClient.resetKeyCursors(clearModelCache: true);
    RpdCacheService.resetForTest();
  });

  group('GeminiApiClient.classifyQuotaErrorData', () {
    test('parses JSON String input and prioritizes PerDay over earlier PerMinute', () {
      final rawJson = jsonEncode({
        'error': {
          'code': 429,
          'message': 'Multiple quota violations.',
          'details': [
            {
              'violations': [
                {'quotaId': 'RequestsPerMinutePerProject', 'quotaValue': '5'},
                {'quotaId': 'RequestsPerDayPerProject', 'quotaValue': '20'},
              ],
            },
          ],
        },
      });

      expect(GeminiApiClient.classifyQuotaErrorData(rawJson), 'rpd');
    });

    test('classifies quotaValue "0" and exact limit: 0 as rpd_zero', () {
      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Quota exceeded.',
            'details': [
              {
                'violations': [
                  {'quotaId': 'RequestsPerMinutePerProject', 'quotaValue': '0'},
                ],
              },
            ],
          },
        }),
        'rpd_zero',
      );

      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Quota exceeded, limit: 0, model: gemini-4-argon',
          },
        }),
        'rpd_zero',
      );

      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Quota exceeded, limit:0',
          },
        }),
        'rpd_zero',
      );
    });

    test('does not misclassify limit: 0.5 or limit: 05 as rpd_zero', () {
      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Rate limit exceeded, limit: 0.5 requests per minute',
          },
        }),
        'rpm',
      );

      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Rate limit exceeded, limit: 05 per minute',
          },
        }),
        'rpm',
      );
    });

    test('classifies pure PerMinute as rpm and handles per_day / daily variants', () {
      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Quota exceeded.',
            'details': [
              {
                'violations': [
                  {'quotaId': 'GenerateRequestsPerMinutePerProject', 'quotaValue': '10'},
                ],
              },
            ],
          },
        }),
        'rpm',
      );

      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'Quota exceeded.',
            'details': [
              {
                'violations': [
                  {
                    'quotaMetric': 'generativelanguage.googleapis.com/requests_per_day',
                    'quotaValue': '20',
                  },
                ],
              },
            ],
          },
        }),
        'rpd',
      );

      expect(
        GeminiApiClient.classifyQuotaErrorData({
          'error': {
            'message': 'You exceeded your daily request quota.',
          },
        }),
        'rpd',
      );
    });
  });

  group('GeminiApiClient 3-track key cursors and mixed-error handling', () {
    void installStub(_StubResponder responder, {List<String> keys = const ['key-1', 'key-2']}) {
      GeminiApiClient.debugKeysProvider = () async => keys;
      GeminiApiClient.debugDioFactory = ({void Function(String)? onLog, Duration receiveTimeout = const Duration(seconds: 120)}) {
        final dio = Dio(BaseOptions(receiveTimeout: receiveTimeout));
        dio.httpClientAdapter = _FakeHttpClientAdapter(responder);
        return dio;
      };
    }

    test('TTS exhausting Key 1 advances only tts cursor while layout and ocr stay on Key 1', () async {
      installStub((apiKey, modelName, _) {
        if (apiKey == 'key-1') {
          return (statusCode: 429, body: _rpdBody());
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeTtsTask(
        topModels: ['gemini-3.8-flash-tts'],
        dataBuilder: (_) => {'contents': []},
      );

      expect(resp.statusCode, 200);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.tts), 1);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.layout), 0);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.ocr), 0);
    });

    test('Layout exhausting Key 1 advances only layout cursor while ocr and tts stay on Key 1', () async {
      installStub((apiKey, modelName, _) {
        if (apiKey == 'key-1') {
          return (statusCode: 429, body: _rpdBody());
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-helium', 'gemini-4-hydrogen'],
        data: {'contents': []},
      );

      expect(resp.statusCode, 200);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.layout), 1);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.ocr), 0);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.tts), 0);
    });

    test('Single key mixed RPD + 503 does not advance cursor and throws transient error (not QUOTA_EXCEEDED)', () async {
      installStub((apiKey, modelName, _) {
        if (modelName == 'model-a') {
          return (statusCode: 429, body: _rpdBody());
        }
        return (statusCode: 503, body: _serviceUnavailableBody());
      }, keys: const ['only-key']);

      await expectLater(
        GeminiApiClient.executeVisionTask(
          track: QuotaTrack.layout,
          topModels: ['model-a', 'model-b'],
          data: {'contents': []},
        ),
        throwsA(predicate((e) => e.toString().contains('ALL_MODELS_TEMPORARILY_UNAVAILABLE'))),
      );

      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.layout), 0);
      expect(RpdCacheService.isModelCoolingDown('only-key', 'model-a'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('only-key', 'model-b'), isFalse);
    });

    test('Key 1 mixed RPD + 503 rescues request via Key 2 without advancing cursor past Key 1', () async {
      installStub((apiKey, modelName, _) {
        if (apiKey == 'key-1') {
          if (modelName == 'model-a') {
            return (statusCode: 429, body: _rpdBody());
          }
          return (statusCode: 503, body: _serviceUnavailableBody());
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.ocr,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );

      expect(resp.statusCode, 200);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.ocr), 0);
      expect(RpdCacheService.isModelCoolingDown('key-1', 'model-a'), isTrue);
    });

    test('Pure transient 503 on Key 1 rescues top 2 models once on Key 1 and never calls Key 2', () async {
      final calledKeys = <String>[];
      final calledModels = <String>[];
      installStub((apiKey, modelName, _) {
        calledKeys.add(apiKey);
        calledModels.add(modelName);
        return (statusCode: 503, body: _serviceUnavailableBody());
      });

      await expectLater(
        GeminiApiClient.executeVisionTask(
          track: QuotaTrack.layout,
          topModels: ['model-a', 'model-b', 'model-c'],
          data: {'contents': []},
        ),
        throwsA(predicate((e) => e.toString().contains('ALL_MODELS_TEMPORARILY_UNAVAILABLE'))),
      );

      expect(calledKeys, everyElement('key-1'));
      expect(calledModels, ['model-a', 'model-b', 'model-c', 'model-a', 'model-b']);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.layout), 0);
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('key-1', 'model-a'), isFalse);
    });

    test('Pure transient 503 rescue succeeds on second pass and clears 5m penalty', () async {
      int attempts = 0;
      installStub((apiKey, modelName, _) {
        attempts++;
        if (attempts <= 3) {
          return (statusCode: 503, body: _serviceUnavailableBody());
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b', 'model-c'],
        data: {'contents': []},
      );

      expect(resp.statusCode, 200);
      expect(attempts, 4);
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isFalse);
      expect(GeminiApiClient.debugIsModelPenalized('model-b'), isTrue);
    });

    test('5m circuit breaker reorders penalized model to tail without RPD cooldown or cursor advance', () async {
      final order = <String>[];
      installStub((apiKey, modelName, _) {
        order.add(modelName);
        if (order.length == 1 && modelName == 'model-a') {
          return (statusCode: 503, body: _serviceUnavailableBody());
        }
        return (statusCode: 200, body: _okBody());
      });

      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('key-1', 'model-a'), isFalse);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.layout), 0);

      order.clear();
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      expect(order, ['model-b']);
    });

    test('HTTP 404 blocks model for 30 days and skips it on subsequent calls', () async {
      final called = <String>[];
      installStub((apiKey, modelName, _) {
        called.add(modelName);
        if (modelName == 'dead-model') {
          return (
            statusCode: 404,
            body: {'error': {'code': 404, 'message': 'Model not found'}},
          );
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['dead-model', 'live-model'],
        data: {'contents': []},
      );
      expect(resp.statusCode, 200);
      expect(RpdCacheService.isModelBlocked('key-1', 'dead-model'), isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('dead-model'), isFalse);

      called.clear();
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['dead-model', 'live-model'],
        data: {'contents': []},
      );
      expect(called, ['live-model']);
    });

    test('Injects thinkingLevel on 3.0+ and downgrades MINIMAL -> LOW -> none on HTTP 400 thinking error', () async {
      final sentLevels = <String?>[];
      installStub((apiKey, modelName, options) {
        final cfg = (options.data as Map)['generationConfig'] as Map?;
        final level = (cfg?['thinkingConfig'] as Map?)?['thinkingLevel'] as String?;
        sentLevels.add(level);
        if (level != null) {
          return (
            statusCode: 400,
            body: {'error': {'code': 400, 'message': 'Unsupported thinking level: $level'}},
          );
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.ocr,
        topModels: ['gemini-3.0-test-fallback'],
        preferredThinkingLevel: 'MINIMAL',
        data: {'contents': []},
      );

      expect(resp.statusCode, 200);
      expect(sentLevels, ['MINIMAL', 'LOW', null]);

      sentLevels.clear();
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.ocr,
        topModels: ['gemini-3.0-test-fallback'],
        preferredThinkingLevel: 'MINIMAL',
        data: {'contents': []},
      );
      expect(sentLevels, [null]);
    });

    test('legacyFlashThinkingLevel MEDIUM applies only to 3.0-3.5 when provided and downgrades MEDIUM -> LOW -> none', () async {
      final recorded = <String>[];
      installStub((apiKey, modelName, options) {
        final cfg = (options.data as Map)['generationConfig'] as Map?;
        final level = (cfg?['thinkingConfig'] as Map?)?['thinkingLevel'] as String?;
        recorded.add('$modelName:$level');
        return (statusCode: 200, body: _okBody());
      });

      // Phase 2 passes legacyFlashThinkingLevel: 'MEDIUM' -> 3.0 uses MEDIUM, 4.0.5 stays LOW
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3-flash-preview'],
        preferredThinkingLevel: 'LOW',
        legacyFlashThinkingLevel: 'MEDIUM',
        data: {'contents': []},
      );
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-helium'],
        preferredThinkingLevel: 'LOW',
        legacyFlashThinkingLevel: 'MEDIUM',
        data: {'contents': []},
      );
      // Phase 1 omits legacyFlashThinkingLevel -> 3.0 stays LOW
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3-flash-preview'],
        preferredThinkingLevel: 'LOW',
        data: {'contents': []},
      );

      expect(recorded, [
        'gemini-3-flash-preview:MEDIUM',
        'gemini-helium:LOW',
        'gemini-3-flash-preview:LOW',
      ]);

      // HTTP 400 fallback: MEDIUM -> LOW -> null (remembered across calls)
      final fallbackLevels = <String?>[];
      installStub((apiKey, modelName, options) {
        final cfg = (options.data as Map)['generationConfig'] as Map?;
        final level = (cfg?['thinkingConfig'] as Map?)?['thinkingLevel'] as String?;
        fallbackLevels.add(level);
        if (level != null) {
          return (
            statusCode: 400,
            body: {'error': {'code': 400, 'message': 'Unsupported thinking level: $level'}},
          );
        }
        return (statusCode: 200, body: _okBody());
      });

      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3.1-test-medium-fallback'],
        preferredThinkingLevel: 'LOW',
        legacyFlashThinkingLevel: 'MEDIUM',
        data: {'contents': []},
      );
      expect(fallbackLevels, ['MEDIUM', 'LOW', null]);
    });

    test('TTS RPM 429 retry does NOT trigger 5m transient penalty', () async {
      int calls = 0;
      installStub((apiKey, modelName, _) {
        calls++;
        if (calls == 1) {
          return (
            statusCode: 429,
            body: {
              'error': {
                'code': 429,
                'message': 'Rate limit exceeded',
                'details': [
                  {
                    'violations': [
                      {'quotaId': 'RequestsPerMinutePerProject', 'quotaValue': '3'},
                    ],
                  },
                ],
              },
            },
          );
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeTtsTask(
        topModels: ['gemini-3.8-flash-tts'],
        dataBuilder: (_) => {'contents': []},
      );
      expect(resp.statusCode, 200);
      expect(calls, 2);
      expect(GeminiApiClient.debugIsModelPenalized('gemini-3.8-flash-tts'), isFalse);
    });

    test('Throws QUOTA_EXCEEDED only when all keys and models are exhausted/blocked/cooling down', () async {
      await RpdCacheService.recordRpd('key-1', 'model-a');
      installStub((apiKey, modelName, _) {
        if (apiKey == 'key-1' && modelName == 'model-b') {
          return (statusCode: 429, body: {
            'error': {'message': 'Quota exceeded, limit: 0'},
          });
        }
        return (statusCode: 429, body: _rpdBody());
      });

      await expectLater(
        GeminiApiClient.executeVisionTask(
          track: QuotaTrack.layout,
          topModels: ['model-a', 'model-b'],
          data: {'contents': []},
        ),
        throwsA(predicate((e) => e.toString().contains('QUOTA_EXCEEDED'))),
      );

      expect(RpdCacheService.isModelBlocked('key-1', 'model-b'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('key-2', 'model-a'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('key-2', 'model-b'), isTrue);
    });
  });
}
