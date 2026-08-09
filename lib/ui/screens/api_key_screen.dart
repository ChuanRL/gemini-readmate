import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/storage_service.dart';
import 'camera_reader_screen.dart';

/// 初次啟動時的 API Key 輸入畫面
class ApiKeyScreen extends StatefulWidget {
  const ApiKeyScreen({super.key});

  @override
  State<ApiKeyScreen> createState() => _ApiKeyScreenState();
}

class _ApiKeyScreenState extends State<ApiKeyScreen> {
  final _keyController = TextEditingController();
  bool _isObscured = true;

  void _saveAndContinue() async {
    final key = _keyController.text.trim();
    if (key.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先輸入 API Key')),
      );
      return;
    }
    await StorageService.saveApiKey(key);
    if (mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const CameraReaderScreen()),
      );
    }
  }

  void _openApiKeyPage() async {
    // 2026.08 目前 Google AI Studio 申請 API Key 的網址
    const url = 'https://aistudio.google.com/apikey';
    await Clipboard.setData(const ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('網址已複製到剪貼簿，請開啟瀏覽器貼上')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9F5F0),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 48),
              // 小樹懶 icon
              const Icon(Icons.auto_stories_rounded, size: 80, color: Colors.brown),
              const SizedBox(height: 24),
              const Text(
                '歡迎使用小樹懶伴讀',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Colors.brown),
              ),
              const SizedBox(height: 16),
              const Text(
                '第一次使用，請輸入 Google Gemini 的 API Key 才能連線喔！\n'
                '(長按輸入框可以貼上)',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, color: Colors.black54, height: 1.5),
              ),
              const SizedBox(height: 32),

              // API Key 輸入框（支援貼上、可切換顯示）
              TextField(
                controller: _keyController,
                obscureText: _isObscured,
                enableInteractiveSelection: true, // 確保可以長按貼上
                decoration: InputDecoration(
                  labelText: '請貼上 Gemini API Key',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(_isObscured ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _isObscured = !_isObscured),
                  ),
                ),
              ),
              const SizedBox(height: 24),

              // 開始閱讀
              ElevatedButton(
                onPressed: _saveAndContinue,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  backgroundColor: Colors.brown,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: const Text('開始閱讀', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 24),

              // 申請 API Key 的按鈕
              OutlinedButton.icon(
                onPressed: _openApiKeyPage,
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('還沒有 Key？前往 Google AI Studio 申請'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  foregroundColor: Colors.blueGrey,
                  side: const BorderSide(color: Colors.blueGrey),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'https://aistudio.google.com/apikey',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.blueGrey, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
