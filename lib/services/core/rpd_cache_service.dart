import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 持久化管理 Gemini API 模型的 RPD（每日額度）冷卻狀態。
/// 使用 SharedPreferences 儲存，且 API Key 一律經 SHA-256 雜湊後再組成儲存鍵，不保留明文。
///
/// 兩種冷卻類型：
/// 1. RPD（每日額度耗盡）：3 小時冷卻，記錄首次觸發時間（不覆寫）
/// 2. RPD=0（帳戶無權限 / 尚未開放）：30 天冷卻，記錄最新嘗試時間（覆寫）
class RpdCacheService {
  static const _keyRpdCooldowns = 'rpd_cooldowns_v1';
  static const _keyBlockedModelsV1 = 'rpd_blocked_models_v1'; // 舊版（永久封鎖 Set）
  static const _keyBlockedModels = 'rpd_blocked_models_v2'; // 新版（30天冷卻 Map）
  static final RegExp _hashedKeyPattern = RegExp(r'^sha256:[0-9a-f]{64}:.+$');

  static SharedPreferences? _prefs;

  /// 記憶體快取（避免每次都讀 SharedPreferences）
  static Map<String, String> _cooldowns = {};
  static Map<String, String> _blockedModels = {};

  /// 獨立的序列化合併寫入佇列（防平行寫檔互相覆蓋遺失）
  static Future<void>? _cooldownsWriteChain;
  static bool _cooldownsDirty = false;
  static Future<void>? _blockedWriteChain;
  static bool _blockedDirty = false;

  static String _hashApiKey(String apiKey) {
    final digest = sha256.convert(utf8.encode(apiKey)).toString();
    return 'sha256:$digest';
  }

  static String _makeCacheKey(String apiKey, String modelName) {
    return '${_hashApiKey(apiKey)}:$modelName';
  }

  /// 將舊版明文 `apiKey:modelName` 正規化為 `sha256:<hex>:modelName`；
  /// 已為雜湊格式則原樣保留，無法拆分的異常鍵回傳 null（直接丟棄避免殘留）。
  static String? _normalizeStorageKey(String rawKey) {
    if (_hashedKeyPattern.hasMatch(rawKey)) return rawKey;
    final sepIndex = rawKey.lastIndexOf(':');
    if (sepIndex <= 0 || sepIndex >= rawKey.length - 1) return null;
    final rawApiKey = rawKey.substring(0, sepIndex);
    final modelName = rawKey.substring(sepIndex + 1);
    return _makeCacheKey(rawApiKey, modelName);
  }

  static void _mergeTimestamp(
    Map<String, String> target,
    String key,
    String candidateIso, {
    required bool keepEarlier,
  }) {
    final existingIso = target[key];
    if (existingIso == null) {
      target[key] = candidateIso;
      return;
    }
    final existingTime = DateTime.tryParse(existingIso);
    final candidateTime = DateTime.tryParse(candidateIso);
    if (existingTime == null) {
      target[key] = candidateIso;
      return;
    }
    if (candidateTime == null) return;
    if (keepEarlier ? candidateTime.isBefore(existingTime) : candidateTime.isAfter(existingTime)) {
      target[key] = candidateIso;
    }
  }

  /// 初始化：從 SharedPreferences 載入快取、完成明文鍵遷移並清理過期記錄
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    await _loadFromDisk();
    await cleanupExpiredRecords();
  }

  /// 測試用狀態重置，避免跨案例污染
  @visibleForTesting
  static void resetForTest() {
    _prefs = null;
    _cooldowns = {};
    _blockedModels = {};
    _cooldownsWriteChain = null;
    _cooldownsDirty = false;
    _blockedWriteChain = null;
    _blockedDirty = false;
  }

  /// 從磁碟讀入記憶體並將既有明文鍵遷移為 SHA-256 雜湊鍵
  static Future<void> _loadFromDisk() async {
    // 載入 RPD 冷卻記錄
    final cooldownStr = _prefs?.getString(_keyRpdCooldowns);
    if (cooldownStr != null && cooldownStr.isNotEmpty) {
      bool changed = false;
      final migrated = <String, String>{};
      try {
        final Map<String, dynamic> decoded = jsonDecode(cooldownStr);
        for (final entry in decoded.entries) {
          final normalizedKey = _normalizeStorageKey(entry.key);
          if (normalizedKey == null) {
            changed = true;
            continue;
          }
          if (normalizedKey != entry.key) {
            changed = true;
          }
          _mergeTimestamp(migrated, normalizedKey, entry.value.toString(), keepEarlier: true);
        }
        _cooldowns = migrated;
      } catch (_) {
        _cooldowns = {};
        changed = true;
      }
      if (changed) {
        await _saveCooldownsToDisk();
      }
    }

    // 載入 RPD=0 封鎖清單（v2: Map 格式）
    final blockedStr = _prefs?.getString(_keyBlockedModels);
    if (blockedStr != null && blockedStr.isNotEmpty) {
      bool changed = false;
      final migrated = <String, String>{};
      try {
        final Map<String, dynamic> decoded = jsonDecode(blockedStr);
        for (final entry in decoded.entries) {
          final normalizedKey = _normalizeStorageKey(entry.key);
          if (normalizedKey == null) {
            changed = true;
            continue;
          }
          if (normalizedKey != entry.key) {
            changed = true;
          }
          _mergeTimestamp(migrated, normalizedKey, entry.value.toString(), keepEarlier: false);
        }
        _blockedModels = migrated;
      } catch (_) {
        _blockedModels = {};
        changed = true;
      }
      if (changed) {
        await _saveBlockedToDisk();
      }
    }

    // 不論 v2 是否存在，只要舊版 v1 仍殘留就完成雜湊遷移並移除，確保零明文
    if (_prefs?.containsKey(_keyBlockedModelsV1) ?? false) {
      await _migrateFromV1();
    }
  }

  /// 從 v1 永久封鎖清單遷移至 v2 含時間戳記的雜湊鍵格式並移除舊鍵
  static Future<void> _migrateFromV1() async {
    final oldStr = _prefs?.getString(_keyBlockedModelsV1);
    if (oldStr != null && oldStr.isNotEmpty) {
      try {
        final List<dynamic> oldList = jsonDecode(oldStr);
        final now = DateTime.now().toUtc().toIso8601String();
        bool added = false;
        for (final entry in oldList) {
          final normalizedKey = _normalizeStorageKey(entry.toString());
          if (normalizedKey == null) continue;
          _mergeTimestamp(_blockedModels, normalizedKey, now, keepEarlier: false);
          added = true;
        }
        if (added) {
          await _saveBlockedToDisk();
        }
      } catch (_) {
        // 損毀資料直接清除舊鍵，避免殘留明文
      }
    }
    await _prefs?.remove(_keyBlockedModelsV1);
  }

  /// 寫入磁碟（獨立 dirty + writeChain 序列化合併）
  static Future<void> _saveCooldownsToDisk() {
    _cooldownsDirty = true;
    final existing = _cooldownsWriteChain;
    if (existing != null) return existing;

    final future = () async {
      try {
        while (_cooldownsDirty) {
          _cooldownsDirty = false;
          final snapshot = jsonEncode(_cooldowns);
          await _prefs?.setString(_keyRpdCooldowns, snapshot);
        }
      } finally {
        _cooldownsWriteChain = null;
      }
    }();
    _cooldownsWriteChain = future;
    return future;
  }

  static Future<void> _saveBlockedToDisk() {
    _blockedDirty = true;
    final existing = _blockedWriteChain;
    if (existing != null) return existing;

    final future = () async {
      try {
        while (_blockedDirty) {
          _blockedDirty = false;
          final snapshot = jsonEncode(_blockedModels);
          await _prefs?.setString(_keyBlockedModels, snapshot);
        }
      } finally {
        _blockedWriteChain = null;
      }
    }();
    _blockedWriteChain = future;
    return future;
  }

  // ═══════════════════════════════════════════
  // RPD 冷卻記錄（3 小時有效期）
  // ═══════════════════════════════════════════

  /// 記錄某模型首次達到 RPD 額滿的時間。
  /// 如果已經有記錄（且未過期），不覆寫。
  static Future<void> recordRpd(String apiKey, String modelName) async {
    final key = _makeCacheKey(apiKey, modelName);
    if (_cooldowns.containsKey(key)) {
      // 已有記錄，檢查是否過期
      final firstHit = DateTime.tryParse(_cooldowns[key]!);
      if (firstHit != null && DateTime.now().toUtc().difference(firstHit).inHours < 3) {
        return; // 未過期，不覆寫
      }
    }
    // 記錄首次 RPD 時間
    _cooldowns[key] = DateTime.now().toUtc().toIso8601String();
    await _saveCooldownsToDisk();
  }

  /// 查詢某模型是否處於 RPD 冷卻期（3 小時內）
  static bool isModelCoolingDown(String apiKey, String modelName) {
    final key = _makeCacheKey(apiKey, modelName);
    final timeStr = _cooldowns[key];
    if (timeStr == null) return false;

    final firstHit = DateTime.tryParse(timeStr);
    if (firstHit == null) {
      // 無法解析時間，移除無效記錄（對齊 isModelBlocked）
      _cooldowns.remove(key);
      _saveCooldownsToDisk();
      return false;
    }

    final elapsed = DateTime.now().toUtc().difference(firstHit);
    if (elapsed.inHours >= 3) {
      // 已過期，移除記錄
      _cooldowns.remove(key);
      _saveCooldownsToDisk(); // 非同步清理
      return false;
    }
    return true;
  }

  // ═══════════════════════════════════════════
  // RPD=0 冷卻（30 天有效期，記錄最新嘗試時間）
  // ═══════════════════════════════════════════

  /// 標記某模型為 RPD=0（帳戶無權限 / 尚未開放）。
  /// 與 RPD 不同：每次嘗試都覆寫為最新時間，30 天後自動解封重試。
  static Future<void> markModelBlocked(String apiKey, String modelName) async {
    final key = _makeCacheKey(apiKey, modelName);
    // 總是覆寫為最新嘗試時間
    _blockedModels[key] = DateTime.now().toUtc().toIso8601String();
    await _saveBlockedToDisk();
  }

  /// 查詢某模型是否處於 RPD=0 冷卻期（30 天內）
  static bool isModelBlocked(String apiKey, String modelName) {
    final key = _makeCacheKey(apiKey, modelName);
    final timeStr = _blockedModels[key];
    if (timeStr == null) return false;

    final lastAttempt = DateTime.tryParse(timeStr);
    if (lastAttempt == null) {
      // 無法解析時間，移除無效記錄
      _blockedModels.remove(key);
      _saveBlockedToDisk();
      return false;
    }

    final elapsed = DateTime.now().toUtc().difference(lastAttempt);
    if (elapsed.inDays >= 30) {
      // 已滿 30 天，自動解除封鎖
      _blockedModels.remove(key);
      _saveBlockedToDisk();
      return false;
    }
    return true;
  }

  // ═══════════════════════════════════════════
  // 過期記錄清理
  // ═══════════════════════════════════════════

  /// 清除過期的冷卻記錄，避免 cache 臃腫
  /// - RPD 冷卻：超過 25 小時
  /// - RPD=0 冷卻：超過 30 天
  static Future<void> cleanupExpiredRecords() async {
    final now = DateTime.now().toUtc();

    // 清理 RPD 冷卻（25 小時）
    final rpdKeysToRemove = <String>[];
    for (final entry in _cooldowns.entries) {
      final firstHit = DateTime.tryParse(entry.value);
      if (firstHit == null || now.difference(firstHit).inHours >= 25) {
        rpdKeysToRemove.add(entry.key);
      }
    }
    if (rpdKeysToRemove.isNotEmpty) {
      for (final k in rpdKeysToRemove) {
        _cooldowns.remove(k);
      }
      await _saveCooldownsToDisk();
    }

    // 清理 RPD=0 冷卻（30 天）
    final blockedKeysToRemove = <String>[];
    for (final entry in _blockedModels.entries) {
      final lastAttempt = DateTime.tryParse(entry.value);
      if (lastAttempt == null || now.difference(lastAttempt).inDays >= 30) {
        blockedKeysToRemove.add(entry.key);
      }
    }
    if (blockedKeysToRemove.isNotEmpty) {
      for (final k in blockedKeysToRemove) {
        _blockedModels.remove(k);
      }
      await _saveBlockedToDisk();
    }
  }

  /// 取得某個 API Key 下所有正在冷卻中的模型名稱（用於 debug log）
  static List<String> getCoolingDownModels(String apiKey) {
    final prefix = '${_hashApiKey(apiKey)}:';
    final result = <String>[];
    for (final entry in _cooldowns.entries) {
      if (entry.key.startsWith(prefix)) {
        final firstHit = DateTime.tryParse(entry.value);
        if (firstHit != null && DateTime.now().toUtc().difference(firstHit).inHours < 3) {
          result.add(entry.key.substring(prefix.length));
        }
      }
    }
    return result;
  }
}
