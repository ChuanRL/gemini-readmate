import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../services/gemini_service.dart';
import '../../services/storage_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:gemini_readmate/l10n/generated/app_localizations.dart';
import 'settings_screen.dart';

import '../../services/model_selector_service.dart';
import '../../services/1_rotation/rotation_service.dart';
import '../../services/2_crop/crop_service.dart';
import '../../services/3_ocr/ocr_service.dart';
import '../../services/4_tts/tts_service.dart';

/// 核心畫面：相機掃描 → Gemini API 朗讀
/// UI 狀態機：掃描中 → 朗讀中 → 已暫停 → 下一頁
class CameraReaderScreen extends StatefulWidget {
  const CameraReaderScreen({super.key});

  @override
  State<CameraReaderScreen> createState() => _CameraReaderScreenState();
}

enum ReaderState { scanning, reading, paused }

class _AudioChunk {
  final String text;
  final bool isTitle;
  final bool isEndOfBlock;
  String? audioFilePath;
  bool isFetching = false;
  bool isReady = false;
  bool isError = false;
  
  _AudioChunk(this.text, {this.isTitle = false, this.isEndOfBlock = false});
}

class _CameraReaderScreenState extends State<CameraReaderScreen> {
  CameraController? _controller;
  final AudioPlayer _audioPlayer = AudioPlayer();
  ReaderState _state = ReaderState.scanning;
  String _displayText = '';
  String _debugLogs = ''; // 用於顯示除錯訊息
  bool _isConnecting = false;

  // 播放佇列與狀態
  List<_AudioChunk> _chunks = [];
  int _currentPlayingIndex = -1;
  int? _prefetchSessionId;
  bool _prefetchPending = false;
  bool _isOcrFinished = false;
  bool _isChunkPlaying = false;
  bool _isChunkPaused = false;
  bool _isStartingPlayback = false;
  int _pageSessionId = 0;
  StreamSubscription<void>? _playerCompleteSubscription;
  StreamSubscription<String>? _playerLogSubscription;
  
  final ScrollController _logScrollController = ScrollController();

  void _addDebugLog(String log) {
    if (mounted) {
      setState(() {
        _debugLogs += '${DateTime.now().toIso8601String().substring(11, 19)} $log\n';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_logScrollController.hasClients) {
          _logScrollController.jumpTo(_logScrollController.position.maxScrollExtent);
        }
      });
    }
  }

  // 影像穩定度偵測相關變數
  bool _isDetecting = false;
  bool _isCapturing = false;
  int _stableFrameCount = 0;
  List<int>? _previousLuminance;
  static const int _stabilityThreshold = 15; // 容忍的像素平均差異 (越低越嚴格)
  static const int _requiredStableFrames = 15; // 約 1.5 ~ 2.5 秒的穩定幀數

  // --- 流水線 TTS 狀態機變數 ---
  final List<int> _chunkSizes = [10, 30, 90];
  int _currentSizeIdx = 0;
  List<String> _pendingSentences = [];
  
  // 滑動視窗 (Sliding Window) 控速防護
  List<DateTime> _ttsRequestTimes = [];

  @override
  void initState() {
    super.initState();
    _initAppInfo();
    _requestPermissions();
    _initCamera();
    _initAudioPlayer();
    
    // 監聽播放完成事件，自動播放下一句
    _playerCompleteSubscription = _audioPlayer.onPlayerComplete.listen((_) async {
      final int sessionId = _pageSessionId;
      _isChunkPlaying = false;
      _isChunkPaused = false;
      if (!mounted || sessionId != _pageSessionId || _state != ReaderState.reading) {
        return;
      }
      if (_currentPlayingIndex >= 0 && _currentPlayingIndex < _chunks.length) {
        final currentChunk = _chunks[_currentPlayingIndex];
        if (currentChunk.isTitle) {
          _addDebugLog('💤 標題播畢，暫停 0.8 秒換氣...');
          await Future.delayed(const Duration(milliseconds: 800));
        }
      }
      if (mounted && sessionId == _pageSessionId && _state == ReaderState.reading) {
        _playNextChunk();
      }
    });
  }

  Future<void> _initAudioPlayer() async {
    _playerLogSubscription = _audioPlayer.onLog.listen((msg) {
      _addDebugLog('🔊 [AudioPlayer] $msg');
    });
    try {
      await _audioPlayer.setAudioContext(
        AudioContext(
          android: AudioContextAndroid(
            stayAwake: false,
            contentType: AndroidContentType.speech,
            usageType: AndroidUsageType.media,
            audioFocus: AndroidAudioFocus.gain,
          ),
        ),
      );
    } catch (e) {
      _addDebugLog('⚠️ AudioContext 設定失敗: $e');
    }
  }

  void _cleanupChunkFiles(List<_AudioChunk> chunks) {
    for (final chunk in chunks) {
      final path = chunk.audioFilePath;
      if (path != null) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _requestPermissions() async {
    final status = await Permission.manageExternalStorage.status;
    if (!status.isGranted) {
      _addDebugLog('⚠️ 請求所有檔案存取權限 (用於除錯儲存圖檔)...');
      await Permission.manageExternalStorage.request();
    }
    await [
      Permission.storage,
      Permission.camera,
    ].request();
    _addDebugLog('✅ 權限請求完成');
  }

  Future<void> _initAppInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _addDebugLog('📱 App 版本: v${info.version}+${info.buildNumber}');
    } catch (e) {
      _addDebugLog('📱 App 版本讀取失敗: $e');
    }
  }

  /// 初始化相機
  Future<void> _initCamera() async {
    final cameras = await availableCameras();
    if (cameras.isNotEmpty) {
      final camera = cameras.first;
      _controller = CameraController(
        camera,
        ResolutionPreset.max,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420, // Android 預設，利於提取亮度
      );
      await _controller!.initialize();
      if (mounted) {
        setState(() {});
        _startStabilityDetection();
      }
    }
  }

  /// 顯示詳細錯誤對話框 (支援文字選取複製)
  void _showErrorDialog(String error) {
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false, // 強制使用者點擊按鈕，避免誤觸關閉
      builder: (ctx) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.error_dialog_title),
        content: SingleChildScrollView(child: SelectableText(error)),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _pageSessionId++;
              _isOcrFinished = false;
              _isChunkPlaying = false;
              _isChunkPaused = false;
              _isStartingPlayback = false;
              _prefetchSessionId = null;
              _prefetchPending = false;
              _audioPlayer.stop();
              GeminiService.cancelRequest();
              final oldChunks = List<_AudioChunk>.from(_chunks);
              setState(() {
                _state = ReaderState.scanning; // 強制切回相機模式
                _displayText = '';
                _chunks.clear();
                _currentPlayingIndex = -1;
                _isConnecting = false;
              });
              _cleanupChunkFiles(oldChunks);
              
              // 給予人類 3 秒的絕對安全期 (發呆/舉起手)，
              // 3 秒後才啟動防手震偵測 (此後需保持畫面穩定約 2 秒才會觸發拍照)
              Future.delayed(const Duration(seconds: 3), () {
                if (mounted && _state == ReaderState.scanning) {
                  _startStabilityDetection();
                }
              });
            },
            child: Text(AppLocalizations.of(context)!.error_dialog_ok),
          )
        ],
      ),
    );
  }

  /// 產生 WAV 標頭以供播放器讀取 Raw PCM
  Uint8List _addWavHeader(Uint8List pcmData, int sampleRate, int channels) {
    int byteRate = sampleRate * channels * 2;
    var header = ByteData(44);
    header.setUint32(0, 0x52494646, Endian.big); // "RIFF"
    header.setUint32(4, 36 + pcmData.length, Endian.little);
    header.setUint32(8, 0x57415645, Endian.big); // "WAVE"
    header.setUint32(12, 0x666D7420, Endian.big); // "fmt "
    header.setUint32(16, 16, Endian.little); // chunk size
    header.setUint16(20, 1, Endian.little); // audio format (PCM)
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, channels * 2, Endian.little); // block align
    header.setUint16(34, 16, Endian.little); // bits per sample
    header.setUint32(36, 0x64617461, Endian.big); // "data"
    header.setUint32(40, pcmData.length, Endian.little);

    var wavBytes = Uint8List(44 + pcmData.length);
    wavBytes.setRange(0, 44, header.buffer.asUint8List());
    wavBytes.setRange(44, wavBytes.length, pcmData);
    return wavBytes;
  }

  DateTime? _scanStartTime;

  /// 啟動影像串流進行穩定度偵測
  Future<void> _startStabilityDetection() async {
    if (_controller == null || !_controller!.value.isInitialized || _isDetecting) return;
    _isDetecting = true;
    _stableFrameCount = 0;
    _previousLuminance = null; // 這裡的 previousLuminance 將作為「基準幀 (Reference Frame)」
    _scanStartTime = DateTime.now(); // 紀錄開始時間

    // 保留 Android 15 CameraX Session（拍照前不呼叫 stopImageStream）：
    // 若底層串流仍在運行，直接復用既有 callback，避免重複呼叫 startImageStream() 拋出 CameraException。
    if (_controller!.value.isStreamingImages) {
      return;
    }

    try {
      await _controller!.startImageStream((CameraImage image) {
        if (!_isDetecting || _state != ReaderState.scanning || _isConnecting) return;

        // 【新增】：給予人類 2 秒的反應時間，剛開啟或剛翻完頁的頭 2 秒絕對不要拍照
        if (_scanStartTime != null && DateTime.now().difference(_scanStartTime!).inSeconds < 2) {
           return;
        }

        final plane = image.planes[0]; // Y-plane (亮度)
        final bytes = plane.bytes;
        final width = image.width;
        final height = image.height;
        
        // 抽樣中間一列的像素 (約 50 個點)，降低 CPU 負載
        final step = height ~/ 50;
        if (step <= 0) return;
        
        final currentLuminance = <int>[];
        final centerX = width ~/ 2;
        final bytesPerPixel = plane.bytesPerPixel ?? 1;
        
        for (var y = 0; y < height; y += step) {
          final index = y * plane.bytesPerRow + centerX * bytesPerPixel;
          if (index < bytes.length) {
            currentLuminance.add(bytes[index]);
          }
        }

        if (_previousLuminance == null) {
          // 第一張畫面作為初始基準幀
          _previousLuminance = currentLuminance;
          return;
        }

        if (_previousLuminance!.length == currentLuminance.length) {
          int totalDiff = 0;
          for (var i = 0; i < currentLuminance.length; i++) {
            totalDiff += (currentLuminance[i] - _previousLuminance![i]).abs();
          }
          final avgDiff = totalDiff / currentLuminance.length;
          
          // 黃金配置：與「基準幀」進行比對
          if (avgDiff < _stabilityThreshold) {
            // 畫面相對於基準幀是穩定的
            _stableFrameCount++;
            if (_stableFrameCount >= _requiredStableFrames) {
              _triggerAutoCapture();
            }
          } else {
            // 畫面變動超過門檻 (可能正在翻書或移動)
            // 刷新基準幀，重新計算計時器
            _stableFrameCount = 0;
            _previousLuminance = currentLuminance;
          }
        }
      });
    } on CameraException catch (e) {
      _isDetecting = false;
      _addDebugLog('⚠️ startImageStream 失敗: ${e.code} ${e.description ?? ''}');
    }
  }

  /// 達成穩定條件，觸發拍照
  Future<void> _triggerAutoCapture() async {
    if (_isConnecting || _isCapturing || _state != ReaderState.scanning) return;
    await _captureAndSend();
  }
  /// 拍照並傳送給 Gemini
  Future<void> _captureAndSend() async {
    if (_controller == null || !_controller!.value.isInitialized || _isCapturing) return;

    // 僅鎖定 getValidApiKeys() 與 takePicture()，避免 OCR 期間換頁造成跨頁鎖殘留
    _isCapturing = true;
    // 拍照前取消偵測旗標（修復 Android 15 CameraX 硬體死鎖：不要呼叫 stopImageStream 拆毀 Session）
    _isDetecting = false;

    XFile? image;
    int? createdSessionId;
    try {
      final validKeys = await StorageService.getValidApiKeys();
      if (!mounted) return;
      final apiKey = validKeys.isNotEmpty ? validKeys.first : null;
      if (apiKey == null || apiKey.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context)!.api_key_error_empty)),
        );
        _startStabilityDetection(); // 恢復串流
        return;
      }

      // 初始化 TTS 狀態機並於 takePicture() 前遞增 sessionId
      createdSessionId = ++_pageSessionId;
      _cleanupChunkFiles(_chunks);
      _chunks.clear();
      _currentSizeIdx = 0;
      _pendingSentences.clear();
      // _ttsRequestTimes.clear(); // 移除以維持跨頁全域防護
      _isOcrFinished = false;
      _isChunkPlaying = false;
      _isChunkPaused = false;
      _isStartingPlayback = false;
      _prefetchSessionId = null;
      _prefetchPending = false;
      _currentPlayingIndex = -1;

      setState(() {
        _state = ReaderState.reading;
        _displayText = '';
        _debugLogs = '';
        _isConnecting = true;
      });

      image = await _controller!.takePicture();
    } catch (e) {
      if (createdSessionId != null && createdSessionId != _pageSessionId) return;
      _addDebugLog('❌ 拍照發生錯誤: $e');
      _showErrorDialog(e.toString());
      if (mounted) {
        setState(() {
          _state = ReaderState.scanning;
          _isConnecting = false;
        });
      }
      return;
    } finally {
      _isCapturing = false;
    }

    if (!mounted || image == null || createdSessionId == null || createdSessionId != _pageSessionId) return;
    final int sessionId = createdSessionId;

    try {
      final imagePath = image.path;

      _addDebugLog('【階段一】開始影像辨識...');
      final stopwatch = Stopwatch()..start();
      
      bool isBook = true;
      bool isQuotaExceeded = false;
      List<List<Map<String, dynamic>>?> outOfOrderBlocks = [];
      int lastProcessedIndex = 0;
      bool isFirstChunk = true;
      
      await for (final data in GeminiService.extractTextFromImageStream(imagePath: imagePath, 
        
        onLog: (msg) {
          if (mounted && sessionId == _pageSessionId) {
            _addDebugLog(msg);
          }
        },
      )) {
        if (!mounted || sessionId != _pageSessionId) break;

        if (data['isBook'] == false) {
          isBook = false;
          if (data['error'] == 'QUOTA_EXCEEDED') isQuotaExceeded = true;
        }
        
        if (data['blocks'] != null) {
          final newBlocks = (data['blocks'] as List<dynamic>).cast<Map<String, dynamic>>();
          if (newBlocks.isEmpty) continue;
          
          final int totalChunks = data['totalChunks'] ?? 1;
          final int chunkIndex = data['chunkIndex'] ?? 0;

          if (isFirstChunk) {
            isFirstChunk = false;
            outOfOrderBlocks = List.filled(totalChunks, null);
            setState(() {
              _isConnecting = false; // 獲得第一塊！立即解除 Loading，準備漸進式顯示
            });
            _addDebugLog('【階段二】開始漸進式呈現與動態語音...');
          }
          
          // 將回傳的區塊安插到對應的位置
          outOfOrderBlocks[chunkIndex] = newBlocks;

          // Type-in 動態顯示文字 (拼圖式呈現)
          setState(() {
            List<String> texts = [];
            for (int i = 0; i < outOfOrderBlocks.length; i++) {
                if (outOfOrderBlocks[i] == null) {
                    texts.add('... (解析中)');
                } else {
                    texts.add(outOfOrderBlocks[i]!.map((b) => b['text'] as String).join(' '));
                }
            }
            _displayText = texts.join('\n\n');
          });
          
          // 確保順序地餵給 TTS 狀態機，避免 TTS 文字順序錯亂
          while (lastProcessedIndex < outOfOrderBlocks.length && outOfOrderBlocks[lastProcessedIndex] != null) {
            _processNewBlocks(outOfOrderBlocks[lastProcessedIndex]!, isLast: false);
            lastProcessedIndex++;
          }
        }
      }
      
      stopwatch.stop();
      if (!mounted || sessionId != _pageSessionId) return;
      _addDebugLog('影像辨識完成 (總耗時: ${stopwatch.elapsedMilliseconds}ms)');

      // 強制輸出剩餘句子並標記 OCR 結束
      _processNewBlocks([], isLast: true);
      _isOcrFinished = true;

      if (isQuotaExceeded) {
        _addDebugLog('❌ Quota Exceeded across all keys');
        _showErrorDialog(AppLocalizations.of(context)!.settings_quota_exceeded);
        setState(() => _isConnecting = false);
        return;
      }

      if (!isBook || outOfOrderBlocks.isEmpty || outOfOrderBlocks.every((b) => b == null || b.isEmpty)) {
        _addDebugLog('判斷為非書本或無文字，終止流程');
        if (!isBook) {
          _showErrorDialog(AppLocalizations.of(context)!.error_not_a_book);
        } else {
          _showErrorDialog(AppLocalizations.of(context)!.error_no_text);
        }
        setState(() => _isConnecting = false);
        return;
      }

      setState(() {
        _isConnecting = false;
      });

      // 若前面區塊已播畢且無新 Chunk 產生，觸發結尾轉為 paused
      if (mounted &&
          sessionId == _pageSessionId &&
          _state == ReaderState.reading &&
          !_isStartingPlayback &&
          !_isChunkPlaying &&
          _currentPlayingIndex + 1 >= _chunks.length) {
        _playNextChunk();
      }
    } catch (e) {
      if (!mounted || sessionId != _pageSessionId) return;
      _addDebugLog('❌ 發生錯誤: $e');
      _showErrorDialog(e.toString());
      setState(() {
        if (_displayText.isNotEmpty && _displayText != AppLocalizations.of(context)!.error_fallback) {
          _state = ReaderState.paused; // 保留文字在畫面上
        } else {
          _state = ReaderState.scanning; // 沒有文字時回到掃描模式
        }
        _isConnecting = false;
      });
    }
  }

  /// 處理新抵達的區塊，並嘗試動態送出 TTS Chunk
  void _processNewBlocks(List<Map<String, dynamic>> newBlocks, {required bool isLast}) {
    for (int i = 0; i < newBlocks.length; i++) {
      var block = newBlocks[i];
      String text = (block['text'] as String?)?.trim() ?? '';
      if (text.isEmpty || text.contains(AppLocalizations.of(context)!.error_read_failed)) continue;

      final isTitle = block['isTitle'] as bool? ?? false;
      final blockType = block['block_type'] as String? ?? 'STORY_TEXT';
      bool isTitleBlock = isTitle || blockType == 'TITLE';

      if (isTitleBlock) {
         _pendingSentences.add(text);
         continue;
      }
      
      // 處理 Gemini 可能回傳的字面 \n
      String normalizedText = text.replaceAll('\\n', ' ');
      
      // 將刪節號保護起來，避免被當作一般句點切斷
      String protectedText = normalizedText.replaceAll('...', '__ELLIPSIS_3__').replaceAll('…', '__ELLIPSIS_1__');
      
      final RegExp regex = RegExp(r'([^。.?？．｡]+[。.?？．｡]*)');
      final matches = regex.allMatches(protectedText);
      for (var m in matches) {
        String s = m.group(0)?.trim() ?? '';
        if (s.isNotEmpty) {
          s = s.replaceAll('__ELLIPSIS_3__', '...').replaceAll('__ELLIPSIS_1__', '…');
          _pendingSentences.add(s);
        }
      }
    }

    // 嘗試切出符合當前大小的 Chunk
    while (_pendingSentences.isNotEmpty) {
      final int targetSize = _currentSizeIdx < _chunkSizes.length ? _chunkSizes[_currentSizeIdx] : _chunkSizes.last;
      final int totalPendingChars = _pendingSentences.fold<int>(0, (sum, s) => sum + s.length);
      
      // 如果還沒達到目標，且不是強制輸出 (最後一次)，就等待後續的區塊。
      if (_pendingSentences.length < targetSize && !isLast) {
        break;
      }
      
      // 最後一批 (isLast=true) 直接依字數上限整包合併，避免多切一塊浪費 TTS RPD
      int takeCount = isLast
          ? _pendingSentences.length
          : (_pendingSentences.length < targetSize ? _pendingSentences.length : targetSize);

      // 首段維持 350 字以確保最快開始朗讀（若整頁已結尾且 <= 450 字則單次完成）
      // 第 2 段起上限放寬至 1000 字，將同頁後段合併成單一請求以節省 TTS RPD
      final int maxChars = _chunks.isEmpty
          ? ((isLast && totalPendingChars <= 450) ? 450 : 350)
          : 1000;
      
      int charCount = 0;
      int actualTakeCount = 0;
      for (int i = 0; i < takeCount; i++) {
         if (charCount + _pendingSentences[i].length > maxChars && actualTakeCount > 0) {
            break;
         }
         charCount += _pendingSentences[i].length;
         actualTakeCount++;
      }
      
      final chunkSentences = _pendingSentences.sublist(0, actualTakeCount);
      _pendingSentences.removeRange(0, actualTakeCount);
      
      final combinedText = chunkSentences.join(' ');
      if (combinedText.trim().isNotEmpty) {
        bool isEndOfBlock = isLast && _pendingSentences.isEmpty;
        _chunks.add(_AudioChunk(combinedText, isEndOfBlock: isEndOfBlock));
        
        // 觸發背景下載 (邊播邊預載，僅超前準備下一段)
        _prefetchNextChunks(); 
      }
      
      _currentSizeIdx++;
    }
  }

  /// 背景預載接下來的句子 (邊播邊預載：最多只超前下載目前播放段 + 1，以節省 TTS RPD)
  Future<void> _prefetchNextChunks() async {
    final int sessionId = _pageSessionId;
    if (!mounted || _state != ReaderState.reading) return;
    if (_prefetchSessionId == sessionId) {
      // 同頁已有預載任務執行中（可能處於冷卻等待），標記待補跑以避免遺漏下一段
      _prefetchPending = true;
      return;
    }
    _prefetchSessionId = sessionId;
    _prefetchPending = false;

    try {
      do {
        _prefetchPending = false;
        final int maxAllowedIndex = _currentPlayingIndex + 1;
        for (int i = 0;
            i < _chunks.length &&
                i <= maxAllowedIndex &&
                mounted &&
                sessionId == _pageSessionId &&
                _state == ReaderState.reading;
            i++) {
          final chunk = _chunks[i];
          if (!chunk.isReady && !chunk.isFetching && !chunk.isError) {
            chunk.isFetching = true;
            
            // --- 滑動視窗 3 RPM 防護與 3 秒安全間距 ---
            if (_ttsRequestTimes.isNotEmpty) {
              // 確保與上一次發送間隔至少 3 秒，避免模型回傳亂序或突發擁塞
              final timeSinceLast = DateTime.now().difference(_ttsRequestTimes.last);
              if (timeSinceLast.inSeconds < 3) {
                await Future.delayed(Duration(seconds: 3 - timeSinceLast.inSeconds));
              }
            }

            if (_ttsRequestTimes.length >= 3) {
              // 檢查倒數第 3 次請求的時間 (動態 3 RPM 限制)
              final oldestRelevantRequest = _ttsRequestTimes[_ttsRequestTimes.length - 3];
              final timeSinceOldest = DateTime.now().difference(oldestRelevantRequest);
              
              // 必須大於 65 秒 (含冗餘)
              if (timeSinceOldest.inSeconds < 65) {
                final waitSeconds = 65 - timeSinceOldest.inSeconds;
                _addDebugLog('⏳ 滑動視窗防護啟動：需冷卻 $waitSeconds 秒以避免 429');
                await Future.delayed(Duration(seconds: waitSeconds));
              }
            }
            
            if (!mounted || sessionId != _pageSessionId || _state != ReaderState.reading) {
              chunk.isFetching = false;
              if (sessionId == _pageSessionId && _state == ReaderState.paused) {
                _addDebugLog('⏸️ 暫停狀態，停止預載背景佇列');
              }
              return;
            }

            // 等待期間若已跳過此區塊，取消發送以節省 TTS RPD
            if (i <= _currentPlayingIndex) {
              chunk.isFetching = false;
              continue;
            }

            // 紀錄本次請求時間
            _ttsRequestTimes.add(DateTime.now());
            // ------------------------------------------

            _addDebugLog('開始下載 Chunk ${i + 1} (長度: ${chunk.text.length}字)');
            
            final stopwatch = Stopwatch()..start();
            // 呼叫語音 TTS 背景服務 (No await)
            () async {
              try {
                final savedPrompt = StorageService.getPrompt();
                final defaultPrompt = AppLocalizations.of(context)!.settings_prompt_example;
                final userPrompt = savedPrompt.isNotEmpty ? savedPrompt : defaultPrompt;
                await GeminiService.generateAudioFromBlocks(
                  blocks: [
                    {
                      'block_type': chunk.isTitle ? 'TITLE' : 'STORY_TEXT',
                      'text': chunk.text
                    }
                  ],
                  userPrompt: userPrompt,
                  onLog: (msg) {
                    if (mounted && sessionId == _pageSessionId) {
                      _addDebugLog(msg);
                    }
                  },
                  onAudioReceived: (Uint8List audioBytes, String mimeType) async {
                    if (!mounted || sessionId != _pageSessionId) return;
                    final tempDir = await getTemporaryDirectory();
                    File file;
                    if (mimeType.contains('pcm') || mimeType.contains('L16') || mimeType.contains('l16')) {
                      final wavData = _addWavHeader(audioBytes, 24000, 1);
                      file = File('${tempDir.path}/p${sessionId}_chunk_$i.wav');
                      await file.writeAsBytes(wavData, flush: true);
                    } else {
                      String ext = '.mp3';
                      if (mimeType.contains('wav')) ext = '.wav';
                      if (mimeType.contains('ogg')) ext = '.ogg';
                      file = File('${tempDir.path}/p${sessionId}_chunk_$i$ext');
                      await file.writeAsBytes(audioBytes, flush: true);
                    }
                    
                    if (!mounted || sessionId != _pageSessionId) return;
                    chunk.audioFilePath = file.path;
                    chunk.isReady = true;
                    chunk.isFetching = false;
                    _addDebugLog('✅ Chunk ${i + 1} 下載完成 (${stopwatch.elapsedMilliseconds}ms)');

                    // 如果目前處於朗讀狀態，且未在起播／播放中，且正是下一個待播區塊，立刻播放！
                    if (_state == ReaderState.reading &&
                        !_isStartingPlayback &&
                        !_isChunkPlaying &&
                        _currentPlayingIndex == i - 1) {
                       _playNextChunk();
                    }
                  },
                );
              } catch (e) {
                if (!mounted || sessionId != _pageSessionId) return;
                chunk.isError = true;
                chunk.isFetching = false;
                _addDebugLog('❌ Chunk ${i + 1} 下載失敗: $e');
                if (_state == ReaderState.reading &&
                    !_isStartingPlayback &&
                    !_isChunkPlaying &&
                    _currentPlayingIndex == i - 1) {
                  _playNextChunk();
                }
              }
            }();
          }
        }
      } while (_prefetchPending &&
          mounted &&
          sessionId == _pageSessionId &&
          _state == ReaderState.reading);
    } finally {
      if (_prefetchSessionId == sessionId) {
        _prefetchSessionId = null;
        _prefetchPending = false;
      }
    }
  }

  /// 播放下一句
  void _playNextChunk() async {
    if (_isStartingPlayback || _isChunkPlaying) return;
    if (_currentPlayingIndex + 1 >= _chunks.length) {
      if (!_isOcrFinished) {
        _addDebugLog('⏳ OCR 尚未結束，等待後續文字區塊...');
        return;
      }
      _addDebugLog('🎉 全部朗讀完畢');
      setState(() => _state = ReaderState.paused);
      return;
    }

    final nextChunkIndex = _currentPlayingIndex + 1;
    final nextChunk = _chunks[nextChunkIndex];

    if (nextChunk.isReady && nextChunk.audioFilePath != null) {
      _isStartingPlayback = true;
      final int sessionId = _pageSessionId;
      bool shouldAdvanceOnError = false;
      try {
        final file = File(nextChunk.audioFilePath!);
        if (!await file.exists()) {
          throw Exception('音訊檔不存在: ${nextChunk.audioFilePath}');
        }
        final int fileSize = await file.length();
        if (fileSize <= 0) {
          throw Exception('音訊檔大小為 0 bytes');
        }
        if (!mounted || sessionId != _pageSessionId || _state != ReaderState.reading) {
          return;
        }

        _currentPlayingIndex = nextChunkIndex;
        _isChunkPaused = false;
        _isChunkPlaying = true;
        if (mounted) setState(() {}); // 更新 UI 高亮

        _addDebugLog('▶️ 開始播放 Chunk ${nextChunkIndex + 1} (${fileSize}B)');
        await _audioPlayer.play(DeviceFileSource(nextChunk.audioFilePath!));

        if (!mounted || sessionId != _pageSessionId || _state != ReaderState.reading) {
          if (sessionId == _pageSessionId) _isChunkPlaying = false;
          return;
        }

        // 目前這段開始播放後，再背景預載下一段 (Just-In-Time 節省 TTS RPD)
        _prefetchNextChunks();
      } catch (e) {
        if (sessionId == _pageSessionId) {
          _isChunkPlaying = false;
          _isChunkPaused = false;
          _currentPlayingIndex = nextChunkIndex;
          shouldAdvanceOnError = mounted && _state == ReaderState.reading;
        }
        _addDebugLog('❌ Chunk ${nextChunkIndex + 1} 播放失敗: $e');
      } finally {
        if (sessionId == _pageSessionId) {
          _isStartingPlayback = false;
        }
      }
      if (shouldAdvanceOnError) {
        _playNextChunk();
      }
    } else if (nextChunk.isError) {
      _addDebugLog('⚠️ 跳過錯誤的 Chunk ${nextChunkIndex + 1}');
      _currentPlayingIndex = nextChunkIndex;
      _playNextChunk(); // 遞迴跳過錯誤句
    } else {
      _addDebugLog('⏳ 等待 Chunk ${nextChunkIndex + 1} 下載中...');
      _prefetchNextChunks(); // 確保目標 Chunk 已排入下載
    }
  }

  /// 暫停 / 繼續
  void _togglePause() async {
    if (_state == ReaderState.paused) {
      final int sessionId = _pageSessionId;
      setState(() => _state = ReaderState.reading);
      if (_isChunkPaused) {
        _isChunkPaused = false;
        _isChunkPlaying = true;
        try {
          await _audioPlayer.resume();
          if (!mounted || sessionId != _pageSessionId || _state != ReaderState.reading) {
            if (sessionId == _pageSessionId) _isChunkPlaying = false;
            return;
          }
        } catch (e) {
          if (sessionId == _pageSessionId) {
            _isChunkPlaying = false;
            _addDebugLog('⚠️ resume 失敗，改嘗試播放下一段: $e');
            if (mounted && _state == ReaderState.reading) {
              _playNextChunk();
            }
          }
        }
      } else {
        // 如果是在等待下載中被暫停，恢復時嘗試播放下一個就緒的 Chunk
        _playNextChunk();
      }
      
      // 恢復背景預載佇列
      StorageService.getValidApiKeys().then((keys) {
        if (mounted &&
            sessionId == _pageSessionId &&
            keys.isNotEmpty &&
            _state == ReaderState.reading) {
          _prefetchNextChunks();
        }
      });
    } else {
      final wasPlaying = _isChunkPlaying;
      _isChunkPlaying = false;
      _isChunkPaused = wasPlaying;
      setState(() => _state = ReaderState.paused);
      await _audioPlayer.pause();
    }
  }

  /// 下一頁（返回掃描模式）
  void _nextPage() async {
    _pageSessionId++;
    _isOcrFinished = false;
    _isChunkPlaying = false;
    _isChunkPaused = false;
    _isStartingPlayback = false;
    _prefetchSessionId = null;
    _prefetchPending = false;
    final oldChunks = List<_AudioChunk>.from(_chunks);
    setState(() {
      _state = ReaderState.scanning;
      _displayText = '';
      _chunks.clear();
      _currentPlayingIndex = -1;
      _isConnecting = false;
      _scanStartTime = DateTime.now(); // 下一頁也給 2 秒反應時間
    });
    await _audioPlayer.stop();
    GeminiService.cancelRequest(); // 取消可能還在進行的 API 請求
    _cleanupChunkFiles(oldChunks);
    if (mounted && _state == ReaderState.scanning) {
      _startStabilityDetection(); // 重新啟動穩定度偵測
    }
  }

  @override
  void dispose() {
    if (_controller?.value.isStreamingImages ?? false) {
      try {
        _controller?.stopImageStream().catchError((_) {});
      } catch (_) {}
    }
    _isDetecting = false;
    _controller?.dispose();
    _cleanupChunkFiles(_chunks);
    _playerCompleteSubscription?.cancel();
    _playerLogSubscription?.cancel();
    _audioPlayer.dispose();
    _logScrollController.dispose();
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
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_chunks.isEmpty)
                            Text(
                              _displayText,
                              style: const TextStyle(
                                fontSize: 22,
                                color: Colors.brown,
                                height: 1.8,
                              ),
                            )
                          else
                            RichText(
                              text: TextSpan(
                                children: _chunks.asMap().entries.map((entry) {
                                  final idx = entry.key;
                                  final chunk = entry.value;
                                  final isPlaying = idx == _currentPlayingIndex;
                                  return TextSpan(
                                    text: chunk.text,
                                    style: TextStyle(
                                      fontSize: 22,
                                      height: 1.8,
                                      color: isPlaying ? Colors.orange.shade800 : Colors.brown,
                                      fontWeight: isPlaying ? FontWeight.bold : FontWeight.normal,
                                      backgroundColor: isPlaying ? Colors.orange.shade100 : Colors.transparent,
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          if (_debugLogs.isNotEmpty) ...[
                            const SizedBox(height: 32),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: SelectableText(
                                _debugLogs,
                                style: const TextStyle(
                                  color: Colors.greenAccent,
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    )
                  : SingleChildScrollView(
                      controller: _logScrollController,
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const CircularProgressIndicator(color: Colors.brown),
                          const SizedBox(height: 24),
                          Text(
                            AppLocalizations.of(context)!.camera_preparing,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.brown,
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (_debugLogs.isNotEmpty) ...[
                            const SizedBox(height: 32),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: SelectableText(
                                _debugLogs,
                                style: const TextStyle(
                                  color: Colors.greenAccent,
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),

          // ═══ 處理中指示器 ═══
          if (_isConnecting)
            Container(
              color: Colors.black45,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: Colors.white),
                    const SizedBox(height: 16),
                    Text(AppLocalizations.of(context)!.camera_communicating, style: const TextStyle(color: Colors.white, fontSize: 18)),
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
                onLongPress: () async {
                  if (_controller?.value.isStreamingImages ?? false) {
                    try {
                      await _controller?.stopImageStream();
                    } catch (_) {}
                    _isDetecting = false;
                  }
                  await _controller?.pausePreview();
                  
                  if (mounted) {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                  }
                  
                  if (mounted) {
                    await Future.delayed(const Duration(seconds: 2));
                    await _controller?.resumePreview();
                    if (_state == ReaderState.scanning) {
                      _startStabilityDetection();
                    }
                  }
                },
                child: const Icon(Icons.lock_rounded, size: 36, color: Colors.grey),
              ),
            ),
          ),

          // ═══ 掃描中：拍照按鈕 (手動備用) ═══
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
