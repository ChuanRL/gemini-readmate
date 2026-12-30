import 'dart:async';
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

typedef _AsyncStubResponder = Future<({int statusCode, dynamic body})> Function(
  String apiKey,
  String modelName,
  RequestOptions options,
  Future<void>? cancelFuture,
);

class _FakeAsyncHttpClientAdapter implements HttpClientAdapter {
  _FakeAsyncHttpClientAdapter(this._responder);

  final _AsyncStubResponder _responder;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final apiKey = (options.headers['x-goog-api-key'] ?? '').toString();
    final modelMatch = RegExp(r'/models/([^:]+):').firstMatch(options.path);
    final modelName = modelMatch?.group(1) ?? '';

    final result = await _responder(apiKey, modelName, options, cancelFuture);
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
    GeminiApiClient.debugHedgeDelay = null;
  });

  tearDown(() {
    GeminiApiClient.debugDioFactory = null;
    GeminiApiClient.debugKeysProvider = null;
    GeminiApiClient.debugResetTransientPenalties();
    GeminiApiClient.debugTransientRescueDelay = const Duration(milliseconds: 1500);
    GeminiApiClient.debugHedgeDelay = null;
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
      GeminiApiClient.debugDioFactory = ({void Function(String)? onLog, Duration receiveTimeout = const Duration(seconds: 180)}) {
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
      Duration? ttsReceiveTimeout;
      installStub((apiKey, modelName, options) {
        ttsReceiveTimeout = options.receiveTimeout;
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
      expect(ttsReceiveTimeout, const Duration(seconds: 180));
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

  group('Batch 7D: level-scoped circuit breaker, MEDIUM 25s timeout, and staggered hedging', () {
    void installAsyncStub(_AsyncStubResponder responder, {List<String> keys = const ['key-1', 'key-2']}) {
      GeminiApiClient.debugKeysProvider = () async => keys;
      GeminiApiClient.debugDioFactory = ({void Function(String)? onLog, Duration receiveTimeout = const Duration(seconds: 180)}) {
        final dio = Dio(BaseOptions(receiveTimeout: receiveTimeout));
        dio.httpClientAdapter = _FakeAsyncHttpClientAdapter(responder);
        return dio;
      };
    }

    Future<({int statusCode, dynamic body})> waitOrCancel(
      Duration delay,
      Future<void>? cancelFuture,
      RequestOptions options,
      ({int statusCode, dynamic body}) response,
      void Function() onCancelled,
    ) {
      final c = Completer<({int statusCode, dynamic body})>();
      final timer = Timer(delay, () {
        if (!c.isCompleted) c.complete(response);
      });
      cancelFuture?.then((_) {
        timer.cancel();
        onCancelled();
        if (!c.isCompleted) {
          c.completeError(DioException.requestCancelled(requestOptions: options, reason: 'cancelled'));
        }
      });
      return c.future;
    }

    test('Level-scoped penalty isolates MEDIUM timeout from LOW and sets 25s timeout only for MEDIUM', () async {
      final recordedTimeouts = <String, Duration?>{};
      final calledOrder = <String>[];

      installAsyncStub((apiKey, modelName, options, cancelFuture) async {
        final cfg = (options.data as Map)['generationConfig'] as Map?;
        final level = (cfg?['thinkingConfig'] as Map?)?['thinkingLevel'] as String? ?? 'DEFAULT';
        final key = '$modelName:$level';
        recordedTimeouts[key] = options.receiveTimeout;
        calledOrder.add(key);
        if (key == 'gemini-3-flash-preview:MEDIUM') {
          throw DioException(requestOptions: options, type: DioExceptionType.receiveTimeout);
        }
        return (statusCode: 200, body: _okBody());
      });

      // Phase 2 MEDIUM on gemini-3-flash-preview times out (25s) -> falls through to gemini-helium:LOW (20s)
      final p2Resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3-flash-preview', 'gemini-helium'],
        preferredThinkingLevel: 'LOW',
        legacyFlashThinkingLevel: 'MEDIUM',
        data: {'contents': []},
      );
      expect(p2Resp.statusCode, 200);
      expect(recordedTimeouts['gemini-3-flash-preview:MEDIUM'], const Duration(seconds: 25));
      expect(recordedTimeouts['gemini-helium:LOW'], const Duration(seconds: 14));
      expect(GeminiApiClient.debugIsModelPenalized('gemini-3-flash-preview', thinkingLevel: 'MEDIUM'), isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('gemini-3-flash-preview', thinkingLevel: 'LOW'), isFalse);

      // Phase 1 LOW still ranks gemini-3-flash-preview FIRST (not dragged down by MEDIUM penalty!)
      calledOrder.clear();
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3-flash-preview', 'gemini-helium'],
        preferredThinkingLevel: 'LOW',
        data: {'contents': []},
      );
      expect(calledOrder, ['gemini-3-flash-preview:LOW']);

      // Phase 2 MEDIUM moves gemini-3-flash-preview to tail behind gemini-helium
      calledOrder.clear();
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3-flash-preview', 'gemini-helium'],
        preferredThinkingLevel: 'LOW',
        legacyFlashThinkingLevel: 'MEDIUM',
        data: {'contents': []},
      );
      expect(calledOrder, ['gemini-helium:LOW']);
    });

    test('Staggered hedging: Model A returning 200 before hedgeDelay never dispatches Model B', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 80);
      final called = <String>[];
      installAsyncStub((apiKey, modelName, options, cancelFuture) async {
        called.add(modelName);
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      expect(resp.statusCode, 200);
      expect(called, ['model-a']);
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isFalse);
      expect(GeminiApiClient.debugIsModelPenalized('model-b'), isFalse);
    });

    test('Staggered hedging: hung Model A dispatches Model B which wins, cancels A, and penalizes A only', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 30);
      final called = <String>[];
      bool aCancelled = false;
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        called.add(modelName);
        if (modelName == 'model-a') {
          return waitOrCancel(
            const Duration(seconds: 5),
            cancelFuture,
            options,
            (statusCode: 200, body: _okBody()),
            () => aCancelled = true,
          );
        }
        return waitOrCancel(
          const Duration(milliseconds: 10),
          cancelFuture,
          options,
          (statusCode: 200, body: _okBody()),
          () {},
        );
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(resp.statusCode, 200);
      expect(called, ['model-a', 'model-b']);
      expect(aCancelled, isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('model-b'), isFalse);
      expect(RpdCacheService.isModelCoolingDown('key-1', 'model-a'), isFalse);
      expect(GeminiApiClient.debugGetKeyIndex(QuotaTrack.layout), 0);
    });

    test('Staggered hedging: if Model A wins after Model B starts, Model B is cancelled and NOT penalized', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 25);
      final called = <String>[];
      bool bCancelled = false;
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        called.add(modelName);
        if (modelName == 'model-a') {
          return waitOrCancel(
            const Duration(milliseconds: 55),
            cancelFuture,
            options,
            (statusCode: 200, body: _okBody()),
            () {},
          );
        }
        return waitOrCancel(
          const Duration(seconds: 5),
          cancelFuture,
          options,
          (statusCode: 200, body: _okBody()),
          () => bCancelled = true,
        );
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(resp.statusCode, 200);
      expect(called, ['model-a', 'model-b']);
      expect(bCancelled, isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isFalse);
      expect(GeminiApiClient.debugIsModelPenalized('model-b'), isFalse);
    });

    test('Staggered hedging: fast 503 on Model A switches to Model B immediately without waiting hedgeDelay', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(seconds: 5);
      final sw = Stopwatch()..start();
      final called = <String>[];
      installAsyncStub((apiKey, modelName, options, cancelFuture) async {
        called.add(modelName);
        if (modelName == 'model-a') {
          return (statusCode: 503, body: _serviceUnavailableBody());
        }
        return (statusCode: 200, body: _okBody());
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      sw.stop();
      expect(resp.statusCode, 200);
      expect(called, ['model-a', 'model-b']);
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    test('Staggered hedging: both failing accounts mixed RPD+503 and double-RPD accurately', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 25);

      // Mixed: A=RPD, B=503 on single key -> cursor stays 0, throws transient error
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        if (modelName == 'model-a') {
          return waitOrCancel(
            const Duration(milliseconds: 45),
            cancelFuture,
            options,
            (statusCode: 429, body: _rpdBody()),
            () {},
          );
        }
        return waitOrCancel(
          const Duration(milliseconds: 15),
          cancelFuture,
          options,
          (statusCode: 503, body: _serviceUnavailableBody()),
          () {},
        );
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

      // Double RPD on single key -> advances cursor & throws QUOTA_EXCEEDED
      RpdCacheService.resetForTest();
      await RpdCacheService.init();
      GeminiApiClient.debugResetTransientPenalties();
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        return waitOrCancel(
          Duration(milliseconds: modelName == 'model-c' ? 45 : 15),
          cancelFuture,
          options,
          (statusCode: 429, body: _rpdBody()),
          () {},
        );
      }, keys: const ['key-x']);

      await expectLater(
        GeminiApiClient.executeVisionTask(
          track: QuotaTrack.layout,
          topModels: ['model-c', 'model-d'],
          data: {'contents': []},
        ),
        throwsA(predicate((e) => e.toString().contains('QUOTA_EXCEEDED'))),
      );
      expect(RpdCacheService.isModelCoolingDown('key-x', 'model-c'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('key-x', 'model-d'), isTrue);
    });

    test('Staggered hedging: parent cancel propagates USER_CANCELLED to both A and B cleanly', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 25);
      bool aCancelled = false;
      bool bCancelled = false;
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        return waitOrCancel(
          const Duration(seconds: 5),
          cancelFuture,
          options,
          (statusCode: 200, body: _okBody()),
          () {
            if (modelName == 'model-a') aCancelled = true;
            if (modelName == 'model-b') bCancelled = true;
          },
        );
      });

      final future = GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
      );
      await Future<void>.delayed(const Duration(milliseconds: 55));
      GeminiApiClient.cancelRequest();

      await expectLater(
        future,
        throwsA(predicate((e) =>
            e is DioException &&
            e.type == DioExceptionType.cancel &&
            e.message == 'USER_CANCELLED')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(aCancelled, isTrue);
      expect(bCancelled, isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('model-a'), isFalse);
      expect(GeminiApiClient.debugIsModelPenalized('model-b'), isFalse);
    });

    test('OCR and TTS tracks never trigger staggered hedging', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 20);
      final called = <String>[];
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        called.add(modelName);
        return waitOrCancel(
          const Duration(milliseconds: 70),
          cancelFuture,
          options,
          (statusCode: 200, body: _okBody()),
          () {},
        );
      });

      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.ocr,
        topModels: ['ocr-a', 'ocr-b'],
        data: {'contents': []},
      );
      expect(called, ['ocr-a']);

      called.clear();
      await GeminiApiClient.executeTtsTask(
        topModels: ['tts-a', 'tts-b'],
        dataBuilder: (_) => {'contents': []},
      );
      expect(called, ['tts-a']);
    });

    test('Batch 7E rolling 2-in-flight hedge immediately backfills Model C when Model A returns 503 after Model B passed hedgeDelay', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 40);
      final events = <String>[];
      final sw = Stopwatch()..start();

      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        events.add('$modelName@${sw.elapsedMilliseconds}');
        if (modelName == '4-hydrogen') {
          // 模擬 4-hydrogen 在 Model B 已超過 hedgeDelay（t=100ms, B 已在途 60ms >= 40ms）後才回 503
          return waitOrCancel(
            const Duration(milliseconds: 100),
            cancelFuture,
            options,
            (statusCode: 503, body: _serviceUnavailableBody()),
            () {},
          );
        }
        if (modelName == '3.8-flash') {
          // 模擬 3.8-flash 卡死長達 5 秒，絕不可死等逾時
          return waitOrCancel(
            const Duration(seconds: 5),
            cancelFuture,
            options,
            (statusCode: 200, body: _okBody()),
            () {},
          );
        }
        // 3.6-flash 遞補後迅速成功
        return waitOrCancel(
          const Duration(milliseconds: 15),
          cancelFuture,
          options,
          (statusCode: 200, body: _okBody()),
          () {},
        );
      });

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['4-hydrogen', '3.8-flash', '3.6-flash'],
        data: {'contents': []},
      );
      sw.stop();

      expect(resp.statusCode, 200);
      expect(events.map((e) => e.split('@').first).toList(), [
        '4-hydrogen',
        '3.8-flash',
        '3.6-flash',
      ]);
      // 必須遠小於 3.8-flash 的 5 秒卡頓（驗證立即遞補不死等）
      expect(sw.elapsedMilliseconds, lessThan(1000));
      expect(GeminiApiClient.debugIsModelPenalized('4-hydrogen'), isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('3.8-flash'), isTrue);
      expect(GeminiApiClient.debugIsModelPenalized('3.6-flash'), isFalse);
    });

    test('Batch 7E never wakes penalized sick model for hedging and falls back sequentially only after healthy pool fails', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 25);

      // 先讓 gemini-helium:LOW 進入 5 分鐘降級
      installAsyncStub((apiKey, modelName, options, cancelFuture) async {
        if (modelName == 'gemini-helium') {
          return (statusCode: 503, body: _serviceUnavailableBody());
        }
        return (statusCode: 200, body: _okBody());
      });
      await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-helium', 'gemini-3-flash-preview'],
        preferredThinkingLevel: 'LOW',
        data: {'contents': []},
      );
      expect(GeminiApiClient.debugIsModelPenalized('gemini-helium', thinkingLevel: 'LOW'), isTrue);

      // Phase 2（MEDIUM）健康池僅剩 gemini-3-flash-preview，即使耗時 > hedgeDelay 亦絕不喚醒病號 gemini-helium:LOW
      final called = <String>[];
      installAsyncStub((apiKey, modelName, options, cancelFuture) {
        called.add(modelName);
        return waitOrCancel(
          Duration(milliseconds: modelName == 'gemini-3-flash-preview' ? 75 : 5),
          cancelFuture,
          options,
          (statusCode: 200, body: _okBody()),
          () {},
        );
      });
      final okResp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['gemini-3-flash-preview', 'gemini-helium'],
        preferredThinkingLevel: 'LOW',
        legacyFlashThinkingLevel: 'MEDIUM',
        data: {'contents': []},
      );
      expect(okResp.statusCode, 200);
      expect(called, ['gemini-3-flash-preview']);

      // 若健康池 RPD 失敗，Stage 2 才循序兜底病號；若兩者皆 RPD，仍正確觸發 QUOTA_EXCEEDED
      called.clear();
      installAsyncStub((apiKey, modelName, options, cancelFuture) async {
        called.add(modelName);
        return (statusCode: 429, body: _rpdBody());
      }, keys: const ['solo-key']);
      await expectLater(
        GeminiApiClient.executeVisionTask(
          track: QuotaTrack.layout,
          topModels: ['gemini-3-flash-preview', 'gemini-helium'],
          preferredThinkingLevel: 'LOW',
          legacyFlashThinkingLevel: 'MEDIUM',
          data: {'contents': []},
        ),
        throwsA(predicate((e) => e.toString().contains('QUOTA_EXCEEDED'))),
      );
      expect(called, ['gemini-3-flash-preview', 'gemini-helium']);
      expect(RpdCacheService.isModelCoolingDown('solo-key', 'gemini-3-flash-preview'), isTrue);
      expect(RpdCacheService.isModelCoolingDown('solo-key', 'gemini-helium'), isTrue);
    });

    test('Batch 7E suppresses red [API_ERROR] log when hedged loser is cancelled', () async {
      GeminiApiClient.debugHedgeDelay = const Duration(milliseconds: 25);
      final logs = <String>[];
      GeminiApiClient.debugKeysProvider = () async => const ['key-1'];
      GeminiApiClient.debugDioFactory = ({void Function(String)? onLog, Duration receiveTimeout = const Duration(seconds: 180)}) {
        final dio = GeminiApiClient.createDio(onLog: onLog, receiveTimeout: receiveTimeout);
        dio.httpClientAdapter = _FakeAsyncHttpClientAdapter((apiKey, modelName, options, cancelFuture) {
          if (modelName == 'model-a') {
            return waitOrCancel(
              const Duration(seconds: 5),
              cancelFuture,
              options,
              (statusCode: 200, body: _okBody()),
              () {},
            );
          }
          return waitOrCancel(
            const Duration(milliseconds: 10),
            cancelFuture,
            options,
            (statusCode: 200, body: _okBody()),
            () {},
          );
        });
        return dio;
      };

      final resp = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: ['model-a', 'model-b'],
        data: {'contents': []},
        onLog: logs.add,
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(resp.statusCode, 200);
      expect(logs.any((l) => l.contains('[API_ERROR]')), isFalse);
      expect(logs.any((l) => l.contains('搶先完成')), isTrue);
    });

    test('Batch 7E redacts API keys in onLog output and error messages', () async {
      const fakeGoogleKey = 'AIzaSyFakeSecretKey1234567890';
      const fakeAqKey = 'AQ.Ab8RN6FakeToken1234567890';
      const customKey = 'my-custom-secret-key-xyz';

      final redacted = GeminiApiClient.redactSensitiveText(
        'err=$fakeGoogleKey token=$fakeAqKey raw=$customKey short=key-1',
        knownKeys: const [customKey, 'key-1'],
      );
      expect(redacted, isNot(contains(fakeGoogleKey)));
      expect(redacted, isNot(contains(fakeAqKey)));
      expect(redacted, isNot(contains(customKey)));
      expect(redacted, contains('short=key-1'));
      expect(redacted, contains('[REDACTED_KEY]'));

      final logs = <String>[];
      GeminiApiClient.debugKeysProvider = () async => const [fakeGoogleKey];
      GeminiApiClient.debugDioFactory = ({void Function(String)? onLog, Duration receiveTimeout = const Duration(seconds: 180)}) {
        final dio = GeminiApiClient.createDio(onLog: onLog, receiveTimeout: receiveTimeout);
        dio.httpClientAdapter = _FakeAsyncHttpClientAdapter((apiKey, modelName, options, cancelFuture) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: options,
              statusCode: 400,
              data: {'error': {'message': 'echo $fakeGoogleKey'}},
            ),
            message: 'proxy reflected key $fakeGoogleKey and $fakeAqKey',
          );
        });
        return dio;
      };

      await expectLater(
        GeminiApiClient.executeVisionTask(
          track: QuotaTrack.ocr,
          topModels: ['model-x'],
          data: {'contents': []},
          onLog: logs.add,
        ),
        throwsA(isA<Exception>()),
      );
      expect(logs, isNotEmpty);
      for (final line in logs) {
        expect(line, isNot(contains(fakeGoogleKey)));
        expect(line, isNot(contains(fakeAqKey)));
      }
      expect(logs.any((l) => l.contains('[REDACTED_KEY]')), isTrue);
    });
  });
}
