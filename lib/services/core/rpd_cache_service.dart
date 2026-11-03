import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// 持久化管理 Gemini API 模型的 RPD（每日額度）冷卻狀態。
/// 使用 SharedPreferences 儲存，APP 重啟後冷卻記錄不遺失。
class RpdCacheService {
  static const _keyRpdCooldowns = 'rpd_cooldowns_v1';
  static const _keyBlockedModels = 'rpd_blocked_models_v1';

  static SharedPreferences? _prefs;
  
  /// 記憶體快取（避免每次都讀 SharedPreferences）
  static Map<String, String> _cooldowns = {};
  static Set<String> _blockedModels = {};

  /// 初始化：從 SharedPreferences 載入快取，並清理過期記錄
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    _loadFromDisk();
    cleanupExpiredRecords();
  }

  /// 從磁碟讀入記憶體
  static void _loadFromDisk() {
    // 載入冷卻記錄
    final cooldownStr = _prefs?.getString(_keyRpdCooldowns);
    if (cooldownStr != null && cooldownStr.isNotEmpty) {
      try {
        final Map<String, dynamic> decoded = jsonDecode(cooldownStr);
        _cooldowns = decoded.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {
        _cooldowns = {};
      }
    }

    // 載入永久封鎖清單 (RPD=0)
    final blockedStr = _prefs?.getString(_keyBlockedModels);
    if (blockedStr != null && blockedStr.isNotEmpty) {
      try {
        final List<dynamic> decoded = jsonDecode(blockedStr);
        _blockedModels = decoded.map((e) => e.toString()).toSet();
      } catch (_) {
        _blockedModels = {};
      }
    }
  }

  /// 寫入磁碟
  static Future<void> _saveCooldownsToDisk() async {
    await _prefs?.setString(_keyRpdCooldowns, jsonEncode(_cooldowns));
  }

  static Future<void> _saveBlockedToDisk() async {
    await _prefs?.setString(_keyBlockedModels, jsonEncode(_blockedModels.toList()));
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
      if (firstHit != null && DateTime.now().difference(firstHit).inHours < 3) {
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
  // RPD=0 永久封鎖（該帳戶不可用的模型）
  // ═══════════════════════════════════════════

  /// 標記某模型為 RPD=0（不可調用），永久跳過
  static Future<void> markModelBlocked(String apiKey, String modelName) async {
    final key = '$apiKey:$modelName';
    if (_blockedModels.contains(key)) return;
    _blockedModels.add(key);
    await _saveBlockedToDisk();
  }

  /// 查詢某模型是否被永久封鎖
  static bool isModelBlocked(String apiKey, String modelName) {
    return _blockedModels.contains('$apiKey:$modelName');
  }

  // ═══════════════════════════════════════════
  // 過期記錄清理（25 小時以上）
  // ═══════════════════════════════════════════

  /// 清除超過 25 小時的 RPD 冷卻記錄，避免 cache 臃腫
  static void cleanupExpiredRecords() {
    final now = DateTime.now().toUtc();
    final keysToRemove = <String>[];

    for (final entry in _cooldowns.entries) {
      final firstHit = DateTime.tryParse(entry.value);
      if (firstHit == null || now.difference(firstHit).inHours >= 25) {
        keysToRemove.add(entry.key);
      }
    }

    if (keysToRemove.isNotEmpty) {
      for (final k in keysToRemove) {
        _cooldowns.remove(k);
      }
      _saveCooldownsToDisk();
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
