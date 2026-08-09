import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import '../../services/gemini_service.dart';
import '../../services/storage_service.dart';
import 'settings_screen.dart';

/// 核心畫面：相機掃描 → Gemini API 朗讀
/// UI 狀態機：掃描中 → 朗讀中 → 已暫停 → 下一頁
class CameraReaderScreen extends StatefulWidget {
  const CameraReaderScreen({super.key});

  @override
  State<CameraReaderScreen> createState() => _CameraReaderScreenState();
}

enum ReaderState { scanning, reading, paused }

class _CameraReaderScreenState extends State<CameraReaderScreen> {
  CameraController? _controller;
  ReaderState _state = ReaderState.scanning;
  String _displayText = '';
  bool _isConnecting = false;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  /// 初始化相機
  Future<void> _initCamera() async {
    final cameras = await availableCameras();
    if (cameras.isNotEmpty) {
      _controller = CameraController(
        cameras.first,
        ResolutionPreset.medium,
        enableAudio: false,
      );
      await _controller!.initialize();
      if (mounted) setState(() {});
    }
  }

  /// 拍照並傳送給 Gemini
  Future<void> _captureAndSend() async {
    if (_controller == null || !_controller!.value.isInitialized) return;

    final apiKey = await StorageService.getApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先設定 API Key')),
      );
      return;
    }

    try {
      final image = await _controller!.takePicture();
      final bytes = await image.readAsBytes();
      final base64Jpeg = base64Encode(bytes);

      setState(() {
        _state = ReaderState.reading;
        _displayText = '';
        _isConnecting = true;
      });

      // 傳送圖片給 Gemini REST API
      await GeminiService.sendImageAndRead(
        apiKey: apiKey,
        base64Jpeg: base64Jpeg,
        onAudioReceived: (Uint8List audioBytes) {
          // 收到語音資料 (PCM 或 WAV)
          // v0.3 MVP 確保通路正常，後續實作播放器
        },
        onTextReceived: (String text) {
          if (mounted) {
            setState(() {
              _displayText += text;
            });
          }
        },
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('處理失敗：$e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isConnecting = false;
        });
      }
    }
  }

  /// 暫停 / 繼續
  void _togglePause() {
    setState(() {
      _state = _state == ReaderState.paused
          ? ReaderState.reading
          : ReaderState.paused;
    });
  }

  /// 下一頁（返回掃描模式）
  void _nextPage() {
    GeminiService.cancelRequest(); // 取消可能還在進行的 API 請求
    setState(() {
      _state = ReaderState.scanning;
      _displayText = '';
      _isConnecting = false;
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    GeminiService.cancelRequest();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cameraReady = _controller != null && _controller!.value.isInitialized;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // ═══ 背景層 ═══
          if (_state == ReaderState.scanning && cameraReady)
            CameraPreview(_controller!)
          else
            Container(
              color: const Color(0xFFF9F5F0),
              child: _displayText.isNotEmpty
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 120, 24, 160),
                      child: Text(
                        _displayText,
                        style: const TextStyle(
                          fontSize: 22,
                          color: Colors.brown,
                          height: 1.8,
                        ),
                      ),
                    )
                  : const Center(
                      child: Text(
                        '小樹懶正在為您朗讀...',
                        style: TextStyle(
                          color: Colors.brown,
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
            ),

          // ═══ 處理中指示器 ═══
          if (_isConnecting)
            Container(
              color: Colors.black45,
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: Colors.white),
                    SizedBox(height: 16),
                    Text('正在與 Gemini 溝通...', style: TextStyle(color: Colors.white, fontSize: 18)),
                  ],
                ),
              ),
            ),

          // ═══ 隱藏的設定入口（左上角半透明鎖頭，長按進入）═══
          Positioned(
            top: 48,
            left: 24,
            child: Opacity(
              opacity: 0.3,
              child: GestureDetector(
                onLongPress: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  );
                },
                child: const Icon(Icons.lock_rounded, size: 36, color: Colors.grey),
              ),
            ),
          ),

          // ═══ 掃描中：拍照按鈕 ═══
          if (_state == ReaderState.scanning && cameraReady && !_isConnecting)
            Positioned(
              bottom: 60,
              left: 0,
              right: 0,
              child: Center(
                child: ElevatedButton(
                  onPressed: _captureAndSend,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white70,
                    padding: const EdgeInsets.all(24),
                    shape: const CircleBorder(),
                  ),
                  child: const Icon(
                    Icons.camera_alt_rounded,
                    size: 40,
                    color: Colors.brown,
                  ),
                ),
              ),
            ),

          // ═══ 朗讀中 / 已暫停：防誤觸雙步驟按鈕 ═══
          if (_state == ReaderState.reading || _state == ReaderState.paused)
            Positioned(
              bottom: 80,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // 暫停 / 繼續 按鈕
                  FloatingActionButton.large(
                    heroTag: 'pause_btn',
                    onPressed: _togglePause,
                    backgroundColor: _state == ReaderState.paused
                        ? Colors.green.shade400
                        : Colors.orange.shade400,
                    child: Icon(
                      _state == ReaderState.paused
                          ? Icons.play_arrow_rounded
                          : Icons.pause_rounded,
                      size: 48,
                      color: Colors.white,
                    ),
                  ),
                  // 下一頁按鈕（只有暫停後才解鎖）
                  FloatingActionButton.large(
                    heroTag: 'next_btn',
                    onPressed: _state == ReaderState.paused ? _nextPage : null,
                    backgroundColor: _state == ReaderState.paused
                        ? Colors.brown
                        : Colors.grey.shade400,
                    elevation: _state == ReaderState.paused ? 6 : 0,
                    child: Icon(
                      Icons.skip_next_rounded,
                      size: 48,
                      color: _state == ReaderState.paused
                          ? Colors.white
                          : Colors.white60,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
