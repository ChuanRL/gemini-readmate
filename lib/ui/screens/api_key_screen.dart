import 'package:flutter/material.dart';
import '../../services/storage_service.dart';
import 'camera_reader_screen.dart';
// Note: In real app, url_launcher would be used. Keeping it simple for initial MVP UI.

class ApiKeyScreen extends StatefulWidget {
  const ApiKeyScreen({super.key});

  @override
  State<ApiKeyScreen> createState() => _ApiKeyScreenState();
}

class _ApiKeyScreenState extends State<ApiKeyScreen> {
  final _keyController = TextEditingController();

  void _saveAndContinue() async {
    final key = _keyController.text.trim();
    if (key.isNotEmpty) {
      await StorageService.saveApiKey(key);
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const CameraReaderScreen()),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9F5F0), // 溫暖柔軟的背景色
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.menu_book_rounded, size: 80, color: Colors.brown),
              const SizedBox(height: 24),
              const Text(
                '歡迎使用小樹懶伴讀',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Colors.brown),
              ),
              const SizedBox(height: 16),
              const Text(
                '第一次使用，請輸入 Google Gemini 的 API Key 才能連線喔！\n(長按輸入框可以貼上)',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, color: Colors.black54, height: 1.5),
              ),
              const SizedBox(height: 32),
              TextField(
                controller: _keyController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: '請貼上 API Key',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 24),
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
              const Text(
                '還沒有 Key？請用瀏覽器前往：\nhttps://aistudio.google.com/app/apikey',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.blueGrey),
              )
            ],
          ),
        ),
      ),
    );
  }
}
