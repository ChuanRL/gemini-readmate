import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 集中管理所有本地持久化儲存：API Keys (加密)、Prompt、Base URL
class StorageService {
  static const _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: false),
  );
  static SharedPreferences? _prefs;

  static const _keyApiKeys = 'gemini_api_keys_v2'; // 新的 JSON 陣列 key
  static const _keyPrompt = 'user_prompt';
  static const _keyBaseUrl = 'base_url';

  // 預設的個性化 Prompt 已移至語系檔 (app_zh_TW.arb 等) 中動態載入

  /// 初始化 SharedPreferences（App 啟動時呼叫一次）
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  static List<String>? _cachedApiKeys;

  // ── API Keys（加密儲存 JSON 陣列）──
  static Future<void> saveApiKeys(List<String> keys) async {
    final validKeys = keys.map((k) => k.trim()).toList();
    _cachedApiKeys = validKeys; // 更新快取
    await _secureStorage.write(key: _keyApiKeys, value: jsonEncode(validKeys));
  }

  /// 回傳一個絕對有 5 個元素的 List，空字串代表未填寫
  static Future<List<String>> getApiKeys() async {
    if (_cachedApiKeys != null) {
      List<String> result = ['', '', '', '', ''];
      for (int i = 0; i < _cachedApiKeys!.length && i < 5; i++) {
        result[i] = _cachedApiKeys![i];
      }
      return result;
    }

    final str = await _secureStorage.read(key: _keyApiKeys);
    List<String> result = ['', '', '', '', ''];
    if (str != null && str.isNotEmpty) {
      try {
        final List<dynamic> decoded = jsonDecode(str);
        for (int i = 0; i < decoded.length && i < 5; i++) {
          result[i] = decoded[i].toString().trim();
        }
      } catch (e) {
        // 舊版單一字串遷移，或解析失敗
        result[0] = str.trim();
      }
    } else {
      // 嘗試讀取舊版的單一 API Key
      final oldKey = await _secureStorage.read(key: 'gemini_api_key');
      if (oldKey != null && oldKey.isNotEmpty) {
        result[0] = oldKey.trim();
        // 讀取後馬上寫入新版格式，以利後續使用
        await saveApiKeys(result);
      }
    }
    _cachedApiKeys = result; // 寫入快取
    return result;
  }

  /// 取得所有**有效的** API Keys，過濾掉空字串
  static Future<List<String>> getValidApiKeys() async {
    final allKeys = await getApiKeys();
    return allKeys.where((k) => k.isNotEmpty).toList();
  }

  // ── 個性化 Prompt ──
  static Future<void> savePrompt(String prompt) async {
    await _prefs?.setString(_keyPrompt, prompt);
  }

  static String getPrompt() {
    return _prefs?.getString(_keyPrompt) ?? '';
  }

  // ── Base URL（自訂伺服器）──
  static Future<void> saveBaseUrl(String url) async {
    await _prefs?.setString(_keyBaseUrl, url);
  }

  static String getBaseUrl() {
    return _prefs?.getString(_keyBaseUrl) ?? '';
  }
}
