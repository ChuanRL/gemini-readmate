import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// 持久化管理 Gemini API 模型的 RPD（每日額度）冷卻狀態。
/// 使用 SharedPreferences 儲存，APP 重啟後冷卻記錄不遺失。
///
/// 兩種冷卻類型：
/// 1. RPD（每日額度耗盡）：3 小時冷卻，記錄首次觸發時間（不覆寫）
/// 2. RPD=0（帳戶無權限 / 尚未開放）：30 天冷卻，記錄最新嘗試時間（覆寫）
class RpdCacheService {
  static const _keyRpdCooldowns = 'rpd_cooldowns_v1';
  static const _keyBlockedModelsV1 = 'rpd_blocked_models_v1'; // 舊版（永久封鎖 Set）
  static const _keyBlockedModels = 'rpd_blocked_models_v2';   // 新版（30天冷卻 Map）

  static SharedPreferences? _prefs;
  
  /// 記憶體快取（避免每次都讀 SharedPreferences）
  static Map<String, String> _cooldowns = {};
  static Map<String, String> _blockedModels = {};

  /// 初始化：從 SharedPreferences 載入快取，並清理過期記錄
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    _loadFromDisk();
    cleanupExpiredRecords();
  }

  /// 從磁碟讀入記憶體
  static void _loadFromDisk() {
    // 載入 RPD 冷卻記錄
    final cooldownStr = _prefs?.getString(_keyRpdCooldowns);
    if (cooldownStr != null && cooldownStr.isNotEmpty) {
      try {
        final Map<String, dynamic> decoded = jsonDecode(cooldownStr);
        _cooldowns = decoded.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {
        _cooldowns = {};
      }
    }

    // 載入 RPD=0 封鎖清單（v2: Map 格式）
    final blockedStr = _prefs?.getString(_keyBlockedModels);
    if (blockedStr != null && blockedStr.isNotEmpty) {
      try {
        final Map<String, dynamic> decoded = jsonDecode(blockedStr);
        _blockedModels = decoded.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {
        _blockedModels = {};
      }
    } else {
      // 嘗試從舊版 v1（Set 格式）遷移
      _migrateFromV1();
    }
  }

  /// 從 v1 永久封鎖清單遷移至 v2 含時間戳記格式
  static void _migrateFromV1() {
    final oldStr = _prefs?.getString(_keyBlockedModelsV1);
    if (oldStr == null || oldStr.isEmpty) return;

    try {
      final List<dynamic> oldList = jsonDecode(oldStr);
      final now = DateTime.now().toUtc().toIso8601String();
      for (final entry in oldList) {
        _blockedModels[entry.toString()] = now;
      }
      // 寫入新版並清除舊版
      _saveBlockedToDisk();
      _prefs?.remove(_keyBlockedModelsV1);
    } catch (_) {}
  }

  /// 寫入磁碟
  static Future<void> _saveCooldownsToDisk() async {
    await _prefs?.setString(_keyRpdCooldowns, jsonEncode(_cooldowns));
  }

  static Future<void> _saveBlockedToDisk() async {
    await _prefs?.setString(_keyBlockedModels, jsonEncode(_blockedModels));
  }

  // ═══════════════════════════════════════════
  // RPD 冷卻記錄（3 小時有效期）
  // ═══════════════════════════════════════════

  /// 記錄某模型首次達到 RPD 額滿的時間。
  /// 如果已經有記錄（且未過期），不覆寫。
  static Future<void> recordRpd(String apiKey, String modelName) async {
    final key = '$apiKey:$modelName';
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
    final key = '$apiKey:$modelName';
    final timeStr = _cooldowns[key];
    if (timeStr == null) return false;

    final firstHit = DateTime.tryParse(timeStr);
    if (firstHit == null) return false;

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
    final key = '$apiKey:$modelName';
    // 總是覆寫為最新嘗試時間
    _blockedModels[key] = DateTime.now().toUtc().toIso8601String();
    await _saveBlockedToDisk();
  }

  /// 查詢某模型是否處於 RPD=0 冷卻期（30 天內）
  static bool isModelBlocked(String apiKey, String modelName) {
    final key = '$apiKey:$modelName';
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
  static void cleanupExpiredRecords() {
    final now = DateTime.now().toUtc();
    bool changed = false;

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
      _saveCooldownsToDisk();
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
      _saveBlockedToDisk();
    }
  }

  /// 取得某個 API Key 下所有正在冷卻中的模型名稱（用於 debug log）
  static List<String> getCoolingDownModels(String apiKey) {
    final result = <String>[];
    for (final entry in _cooldowns.entries) {
      if (entry.key.startsWith('$apiKey:')) {
        final firstHit = DateTime.tryParse(entry.value);
        if (firstHit != null && DateTime.now().toUtc().difference(firstHit).inHours < 3) {
          result.add(entry.key.replaceFirst('$apiKey:', ''));
        }
      }
    }
    return result;
  }
}
