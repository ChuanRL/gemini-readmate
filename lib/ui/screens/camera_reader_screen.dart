import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'dart:async';
import 'settings_screen.dart';

class CameraReaderScreen extends StatefulWidget {
  const CameraReaderScreen({super.key});

  @override
  State<CameraReaderScreen> createState() => _CameraReaderScreenState();
}

class _CameraReaderScreenState extends State<CameraReaderScreen> {
  CameraController? _controller;
  bool _isReading = false;
  bool _isPaused = false;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    final cameras = await availableCameras();
    if (cameras.isNotEmpty) {
      _controller = CameraController(cameras.first, ResolutionPreset.medium, enableAudio: false);
      await _controller!.initialize();
      if (mounted) setState(() {});
    }
  }

  void _simulateSnap() {
    // MVP v0.3 先以手動觸發模擬「畫面已停頓 1.5 秒」的情境
    setState(() {
      _isReading = true;
      _isPaused = false;
    });
    // 未來在此處傳送照片給 GeminiService 並呼叫語音模組
  }

  void _togglePause() {
    setState(() {
      _isPaused = !_isPaused;
    });
  }

  void _nextPage() {
    setState(() {
      _isReading = false; // 返回相機畫面
      _isPaused = false;
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null || !_controller!.value.isInitialized) {
      return const Scaffold(backgroundColor: Colors.black, body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 相機預覽層
          _isReading ? Container(color: const Color(0xFFF9F5F0)) : CameraPreview(_controller!),
          
          // 2. 隱藏的設定入口 (左上角，半透明上鎖圖示，長按進入)
          Positioned(
            top: 48, left: 24,
            child: Opacity(
              opacity: 0.3,
              child: GestureDetector(
                onLongPress: () {
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
                },
                child: const Icon(Icons.lock_rounded, size: 36, color: Colors.grey),
              ),
            ),
          ),

          // 3. 掃描中：MVP 手動拍照按鈕
          if (!_isReading)
            Positioned(
              bottom: 60, left: 0, right: 0,
              child: Center(
                child: ElevatedButton(
                  onPressed: _simulateSnap,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white70, 
                    padding: const EdgeInsets.all(24), 
                    shape: const CircleBorder()
                  ),
                  child: const Icon(Icons.camera_alt_rounded, size: 40, color: Colors.brown),
                ),
              ),
            ),

          // 4. 朗讀中 / 已暫停：防誤觸 UI 狀態機
          if (_isReading)
            Positioned(
              bottom: 80, left: 0, right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // 暫停 / 繼續 按鈕
                  FloatingActionButton.large(
                    heroTag: 'pause_btn',
                    onPressed: _togglePause,
                    backgroundColor: _isPaused ? Colors.green.shade400 : Colors.orange.shade400,
                    child: Icon(_isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 48, color: Colors.white),
                  ),
                  // 下一頁按鈕 (只有按下暫停後才解鎖亮起)
                  FloatingActionButton.large(
                    heroTag: 'next_btn',
                    onPressed: _isPaused ? _nextPage : null,
                    backgroundColor: _isPaused ? Colors.brown : Colors.grey.shade400,
                    elevation: _isPaused ? 6 : 0,
                    child: Icon(Icons.skip_next_rounded, size: 48, color: _isPaused ? Colors.white : Colors.white60),
                  ),
                ],
              ),
            ),
            
           if (_isReading && !_isPaused)
            const Positioned(
              top: 150, left: 0, right: 0,
              child: Center(child: Text('小樹懶正在為您朗讀...', style: TextStyle(color: Colors.brown, fontSize: 24, fontWeight: FontWeight.bold))),
            ),
        ],
      ),
    );
  }
}
