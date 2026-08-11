import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 集中管理所有本地持久化儲存：API Key (加密)、Prompt、Base URL
class StorageService {
  static const _secureStorage = FlutterSecureStorage();
  static SharedPreferences? _prefs;

  static const _keyApiKey = 'gemini_api_key';
  static const _keyPrompt = 'user_prompt';
  static const _keyBaseUrl = 'base_url';

  // 預設的個性化 Prompt（PRD 2.5 規定）
  static const defaultPrompt =
      '中文以台灣說話方式朗讀，英語則以英格蘭口音，遇到6歲以下兒童不宜的不要朗讀，語速為0.9';

  /// 初始化 SharedPreferences（App 啟動時呼叫一次）
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  // ── API Key（加密儲存）──
  static Future<void> saveApiKey(String key) async {
    await _secureStorage.write(key: _keyApiKey, value: key);
  }

  static Future<String?> getApiKey() async {
    return await _secureStorage.read(key: _keyApiKey);
  }

  // ── 個性化 Prompt ──
  static Future<void> savePrompt(String prompt) async {
    await _prefs?.setString(_keyPrompt, prompt);
  }

  static String getPrompt() {
    return _prefs?.getString(_keyPrompt) ?? defaultPrompt;
  }

  // ── Base URL（自訂伺服器）──
  static Future<void> saveBaseUrl(String url) async {
    await _prefs?.setString(_keyBaseUrl, url);
  }

  static String getBaseUrl() {
    return _prefs?.getString(_keyBaseUrl) ?? '';
  }
}
