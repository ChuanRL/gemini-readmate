import 'package:flutter/material.dart';
import '../../services/storage_service.dart';
import 'api_key_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _promptController = TextEditingController();
  final _urlController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _promptController.text = StorageService.getPrompt();
    _urlController.text = StorageService.getBaseUrl();
  }

  void _saveSettings() async {
    await StorageService.savePrompt(_promptController.text);
    await StorageService.saveBaseUrl(_urlController.text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('設定已儲存 ✅'), duration: Duration(seconds: 1)),
      );
      Navigator.pop(context);
    }
  }

  void _resetApiKey() async {
    await StorageService.saveApiKey('');
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const ApiKeyScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('設定'),
        backgroundColor: const Color(0xFFF9F5F0),
        foregroundColor: Colors.brown,
      ),
      backgroundColor: const Color(0xFFF9F5F0),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          // ── 個性化 Prompt ──
          const Text('個性化 Prompt 設定',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.brown)),
          const SizedBox(height: 8),
          const Text(
            '您可以在此加入客製化指令，例如：中文以台灣說話方式朗讀，'
            '英語則以英格蘭口音，語速為0.9。請用生動活潑、說故事的語氣朗讀。',
            style: TextStyle(color: Colors.black54),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _promptController,
            maxLines: 5,
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 24),

          // ── 自訂伺服器 ──
          const Text('自訂伺服器 (Base URL)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.brown)),
          const SizedBox(height: 8),
          TextField(
            controller: _urlController,
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              hintText: '留空則使用 Google 官方伺服器',
            ),
          ),
          const SizedBox(height: 32),

          // ── 儲存按鈕 ──
          ElevatedButton(
            onPressed: _saveSettings,
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              backgroundColor: Colors.brown,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('儲存設定', style: TextStyle(fontSize: 18)),
          ),
          const SizedBox(height: 24),

          // ── 重設 API Key ──
          TextButton(
            onPressed: _resetApiKey,
            child: const Text('重新輸入 API Key', style: TextStyle(color: Colors.red, fontSize: 16)),
          ),
        ],
      ),
    );
  }
}
