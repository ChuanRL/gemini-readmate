import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/core/rpd_cache_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    RpdCacheService.resetForTest();
  });

  test('stores SHA-256 hashed keys with zero plaintext API key in SharedPreferences', () async {
    SharedPreferences.setMockInitialValues({});
    await RpdCacheService.init();

    const secretKey = 'SECRET_TEST_KEY_ALPHA_12345';
    await RpdCacheService.recordRpd(secretKey, 'gemini-3.5-flash-lite');
    await RpdCacheService.markModelBlocked(secretKey, 'gemini-4-argon');

    final prefs = await SharedPreferences.getInstance();
    final rawCooldowns = prefs.getString('rpd_cooldowns_v1') ?? '';
    final rawBlocked = prefs.getString('rpd_blocked_models_v2') ?? '';

    expect(rawCooldowns, isNot(contains(secretKey)));
    expect(rawBlocked, isNot(contains(secretKey)));
    expect(rawCooldowns, contains('sha256:'));
    expect(rawBlocked, contains('sha256:'));
    expect(RpdCacheService.isModelCoolingDown(secretKey, 'gemini-3.5-flash-lite'), isTrue);
    expect(RpdCacheService.isModelBlocked(secretKey, 'gemini-4-argon'), isTrue);
    expect(RpdCacheService.getCoolingDownModels(secretKey), ['gemini-3.5-flash-lite']);
  });

  test('migrates legacy plaintext v1/v2 entries on init and removes all plaintext keys', () async {
    const legacyKey1 = 'LEGACY_KEY_ONE_99999';
    const legacyKey2 = 'LEGACY_KEY_TWO_88888';
    const legacyV1Key = 'LEGACY_V1_KEY_77777';
    final recentIso = DateTime.now().toUtc().subtract(const Duration(minutes: 30)).toIso8601String();

    SharedPreferences.setMockInitialValues({
      'rpd_cooldowns_v1': jsonEncode({'$legacyKey1:gemini-3.5-flash-lite': recentIso}),
      'rpd_blocked_models_v2': jsonEncode({'$legacyKey2:gemini-4-argon': recentIso}),
      'rpd_blocked_models_v1': jsonEncode(['$legacyV1Key:gemini-old-model']),
    });

    await RpdCacheService.init();

    final prefs = await SharedPreferences.getInstance();
    final rawCooldowns = prefs.getString('rpd_cooldowns_v1') ?? '';
    final rawBlocked = prefs.getString('rpd_blocked_models_v2') ?? '';

    expect(prefs.containsKey('rpd_blocked_models_v1'), isFalse);
    expect(rawCooldowns, isNot(contains(legacyKey1)));
    expect(rawBlocked, isNot(contains(legacyKey2)));
    expect(rawBlocked, isNot(contains(legacyV1Key)));
    expect(RpdCacheService.isModelCoolingDown(legacyKey1, 'gemini-3.5-flash-lite'), isTrue);
    expect(RpdCacheService.isModelBlocked(legacyKey2, 'gemini-4-argon'), isTrue);
    expect(RpdCacheService.isModelBlocked(legacyV1Key, 'gemini-old-model'), isTrue);
  });

  test('keeps first timestamp for 3h cooldown, overwrites 30d block, and cleans expired records', () async {
    const apiKey = 'KEY_TIMING_CHECK';
    final twoHoursAgo = DateTime.now().toUtc().subtract(const Duration(hours: 2)).toIso8601String();
    final expiredRpd = DateTime.now().toUtc().subtract(const Duration(hours: 26)).toIso8601String();
    final oldBlock = DateTime.now().toUtc().subtract(const Duration(days: 10)).toIso8601String();
    final expiredBlock = DateTime.now().toUtc().subtract(const Duration(days: 31)).toIso8601String();

    SharedPreferences.setMockInitialValues({
      'rpd_cooldowns_v1': jsonEncode({
        '$apiKey:active-model': twoHoursAgo,
        '$apiKey:expired-rpd-model': expiredRpd,
      }),
      'rpd_blocked_models_v2': jsonEncode({
        '$apiKey:blocked-active': oldBlock,
        '$apiKey:blocked-expired': expiredBlock,
      }),
    });

    await RpdCacheService.init();

    // 過期項目已被清理
    expect(RpdCacheService.isModelCoolingDown(apiKey, 'expired-rpd-model'), isFalse);
    expect(RpdCacheService.isModelBlocked(apiKey, 'blocked-expired'), isFalse);

    // 未過期的 RPD 記錄首次觸發時間不覆寫
    await RpdCacheService.recordRpd(apiKey, 'active-model');
    final prefs = await SharedPreferences.getInstance();
    final cooldownsAfter = jsonDecode(prefs.getString('rpd_cooldowns_v1')!) as Map<String, dynamic>;
    expect(cooldownsAfter.values, contains(twoHoursAgo));

    // 未過期的 RPD=0 封鎖覆寫為最新時間
    await RpdCacheService.markModelBlocked(apiKey, 'blocked-active');
    final blockedAfter = jsonDecode(prefs.getString('rpd_blocked_models_v2')!) as Map<String, dynamic>;
    expect(blockedAfter.values, isNot(contains(oldBlock)));
    expect(RpdCacheService.isModelBlocked(apiKey, 'blocked-active'), isTrue);
  });

  test('serializes concurrent recordRpd and markModelBlocked writes without losing entries', () async {
    SharedPreferences.setMockInitialValues({});
    await RpdCacheService.init();

    const apiKey = 'CONCURRENT_KEY_XYZ';
    await Future.wait([
      RpdCacheService.recordRpd(apiKey, 'model-a'),
      RpdCacheService.recordRpd(apiKey, 'model-b'),
      RpdCacheService.recordRpd(apiKey, 'model-c'),
      RpdCacheService.markModelBlocked(apiKey, 'blocked-x'),
      RpdCacheService.markModelBlocked(apiKey, 'blocked-y'),
      RpdCacheService.markModelBlocked(apiKey, 'blocked-z'),
    ]);

    expect(RpdCacheService.isModelCoolingDown(apiKey, 'model-a'), isTrue);
    expect(RpdCacheService.isModelCoolingDown(apiKey, 'model-b'), isTrue);
    expect(RpdCacheService.isModelCoolingDown(apiKey, 'model-c'), isTrue);
    expect(RpdCacheService.isModelBlocked(apiKey, 'blocked-x'), isTrue);
    expect(RpdCacheService.isModelBlocked(apiKey, 'blocked-y'), isTrue);
    expect(RpdCacheService.isModelBlocked(apiKey, 'blocked-z'), isTrue);

    final prefs = await SharedPreferences.getInstance();
    final persistedCooldowns = jsonDecode(prefs.getString('rpd_cooldowns_v1')!) as Map<String, dynamic>;
    final persistedBlocked = jsonDecode(prefs.getString('rpd_blocked_models_v2')!) as Map<String, dynamic>;

    expect(persistedCooldowns.length, 3);
    expect(persistedBlocked.length, 3);
    expect(prefs.getString('rpd_cooldowns_v1'), isNot(contains(apiKey)));
    expect(prefs.getString('rpd_blocked_models_v2'), isNot(contains(apiKey)));
  });
}
