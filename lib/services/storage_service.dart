import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class StorageService {
  static late SharedPreferences _prefs;
  static const _secureStorage = FlutterSecureStorage();

  static const String _keyBaseUrl = 'base_url';
  static const String _keyPrompt = 'custom_prompt';
  static const String _keyApiKey = 'gemini_api_key';

  static const String defaultPrompt = '中文以台灣說話方式朗讀，英語則以英格蘭口音，遇到6歲以下兒童不宜的不要朗讀，語速為0.9';

  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  // --- Secure Storage for API Key ---
  static Future<void> saveApiKey(String key) async {
    await _secureStorage.write(key: _keyApiKey, value: key);
  }

  static Future<String?> getApiKey() async {
    return await _secureStorage.read(key: _keyApiKey);
  }

  // --- Shared Prefs for General Settings ---
  static Future<void> saveBaseUrl(String url) async {
    await _prefs.setString(_keyBaseUrl, url);
  }

  static String getBaseUrl() {
    return _prefs.getString(_keyBaseUrl) ?? ''; // Empty means use Google default
  }

  static Future<void> savePrompt(String prompt) async {
    await _prefs.setString(_keyPrompt, prompt);
  }

  static String getPrompt() {
    return _prefs.getString(_keyPrompt) ?? defaultPrompt;
  }
}
