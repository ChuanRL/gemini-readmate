import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../services/gemini_service.dart';
import '../../services/prompt_generator.dart';
import '../../services/reading_session_store.dart';
import '../../services/storage_service.dart';
import '../../services/4_tts/audio_sentence_aligner.dart';
import '../../services/4_tts/text_chunker.dart';
import '../../services/share/android_share_bridge.dart';
import '../../services/share/pdf_text_extractor.dart';
import '../../services/share/share_content_extractor.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:gemini_readmate/l10n/generated/app_localizations.dart';
import 'settings_screen.dart';

/// 核心畫面：相機掃描 / 跨 App 分享 → Gemini API 朗讀
/// UI 狀態機：掃描中 → 朗讀中 → 已暫停 → 下一頁
class CameraReaderScreen extends StatefulWidget {
  const CameraReaderScreen({
    super.key,
    this.initialShare,
    this.shareExtractor,
  });

  final IncomingSharePayload? initialShare;
  final ShareContentExtractor? shareExtractor;

  @override
  State<CameraReaderScreen> createState() => _CameraReaderScreenState();
}

enum ReaderState { scanning, reading, paused }

class _AudioChunk {
  final String text;
  final List<String> sentences;
  final List<GlobalKey> sentenceKeys;
  final Set<int> paragraphBreakAfterIndices;
  final bool isTitle = false;
  final bool isEndOfBlock;
  String? audioFilePath;
  String? savedAudioFileName;
  List<Duration> sentenceStarts = const [];
  Duration? audioDuration;
  bool isFetching = false;
  bool isReady = false;
  bool isError = false;

  _AudioChunk({
    required this.text,
    required this.sentences,
    this.paragraphBreakAfterIndices = const {},
    this.isEndOfBlock = false,
  }) : sentenceKeys = List<GlobalKey>.generate(
          sentences.length,
          (_) => GlobalKey(),
        );
}

class _CameraReaderScreenState extends State<CameraReaderScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  final AudioPlayer _audioPlayer = AudioPlayer();
  ReaderState _state = ReaderState.scanning;
  String _displayText = '';
  String _debugLogs = ''; // 用於顯示除錯訊息
  bool _isConnecting = false;

  // 播放佇列與狀態
  final List<_AudioChunk> _chunks = [];
  int _currentPlayingIndex = -1;
  int? _prefetchSessionId;
  bool _prefetchPending = false;
  bool _isOcrFinished = false;
  bool _isPageFinished = false;
  bool _isChunkPlaying = false;
  bool _isChunkPaused = false;
  bool _isStartingPlayback = false;
  bool _isQuotaDialogShown = false;
  int _pageSessionId = 0;
  final ValueNotifier<({int chunk, int sentence})> _activeHighlight =
      ValueNotifier((chunk: -1, sentence: -1));
  StreamSubscription<void>? _playerCompleteSubscription;
  StreamSubscription<Duration>? _playerPositionSubscription;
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

  // --- 跨 App 分享朗讀狀態 ---
  late final ShareContentExtractor _shareExtractor;
  bool _isShareMode = false;
  bool _isLoadingShare = false;
  String? _shareTitle;
  ShareSourceType? _shareSourceType;
  bool _shareWasTruncated = false;
  String? _activeSharedFilePath;

  // --- 單槽背景恢復狀態 ---
  final ReadingSessionStore _sessionStore = ReadingSessionStore();
  Duration _lastPosition = Duration.zero;
  Duration? _pendingSeekPosition;
  bool _needsColdStartLoad = false;
  DateTime? _lastPersistTime;

  // --- 流水線 TTS 狀態機變數 ---
  final TextChunker _textChunker = TextChunker();

  // 滑動視窗 (Sliding Window) 控速防護（毫秒精度）
  final List<DateTime> _ttsRequestTimes = [];

  void _setHighlight(int chunkIdx, int sentenceIdx, {bool scroll = false}) {
    final next = (chunk: chunkIdx, sentence: sentenceIdx);
    if (_activeHighlight.value == next) return;
    _activeHighlight.value = next;
    if (!scroll || chunkIdx < 0 || chunkIdx >= _chunks.length) return;
    final chunk = _chunks[chunkIdx];
    if (sentenceIdx < 0 || sentenceIdx >= chunk.sentenceKeys.length) return;
    final key = chunk.sentenceKeys[sentenceIdx];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final targetContext = key.currentContext;
      if (targetContext == null || !targetContext.mounted) return;
      Scrollable.ensureVisible(
        targetContext,
        alignment: 0.35,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _shareExtractor = widget.shareExtractor ??
        ShareContentExtractor(
          pdfExtractor: const PdfrxTextExtractor(),
          dnsLookup: InternetAddress.lookup,
        );
    _initAppInfo();
    unawaited(_cleanupStaleTempAudioFiles());
    unawaited(GeminiService.prewarmModels());
    _initAudioPlayer();

    final incoming = widget.initialShare;
    if (incoming != null) {
      _isShareMode = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_startShareReading(incoming));
        }
      });
    } else {
      unawaited(_initColdStartOrCamera());
    }

    // 監聽播放進度更新逐句高亮（僅於實際變動時通知局部重建）與 2 秒節流持久化
    _playerPositionSubscription = _audioPlayer.onPositionChanged.listen((Duration pos) {
      if (!mounted ||
          _state != ReaderState.reading ||
          !_isChunkPlaying ||
          _currentPlayingIndex < 0 ||
          _currentPlayingIndex >= _chunks.length) {
        return;
      }
      _lastPosition = pos;
      final now = DateTime.now();
      if (_lastPersistTime == null ||
          now.difference(_lastPersistTime!).inSeconds >= 2) {
        _lastPersistTime = now;
        unawaited(_persistCurrentSession());
      }
      final chunk = _chunks[_currentPlayingIndex];
      if (chunk.sentenceStarts.isEmpty) return;
      final nextIdx = AudioSentenceAligner.resolveActiveSentenceIndex(
        chunk.sentenceStarts,
        pos,
      );
      _setHighlight(_currentPlayingIndex, nextIdx, scroll: true);
    });

    // 監聽播放完成事件，自動播放下一段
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
      // last_reading_session/ 由 ReadingSessionStore.clear() 統一控管，避免 dispose 誤刪恢復檔
      if (path != null && !path.contains('last_reading_session')) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _cleanupStaleTempAudioFiles() async {
    try {
      final tempDir = await getTemporaryDirectory();
      final stalePattern = RegExp(r'^p\d+_chunk_\d+\.(wav|mp3|ogg)$');
      for (final entity in tempDir.listSync()) {
        if (entity is File) {
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : '';
          if (stalePattern.hasMatch(name)) {
            try {
              entity.deleteSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {
      // 忽略暫存目錄清理例外，不影響畫面啟動
    }
  }

  Future<void> _initCameraWithPermission() async {
    try {
      final status = await Permission.camera.request();
      if (!mounted) return;
      _addDebugLog('✅ 權限請求完成');
      if (!status.isGranted) {
        _addDebugLog('⚠️ 未取得相機權限，無法啟動掃描');
        return;
      }
      await _initCamera();
    } on CameraException catch (e) {
      _addDebugLog('❌ 相機初始化失敗: ${e.code} ${e.description ?? ''}');
    } catch (e) {
      _addDebugLog('❌ 相機初始化異常: $e');
    }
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
    if (!mounted) return;
    if (cameras.isNotEmpty) {
      final camera = cameras.first;
      final controller = CameraController(
        camera,
        ResolutionPreset.max,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420, // Android 預設，利於提取亮度
      );
      _controller = controller;
      await controller.initialize();
      if (mounted) {
        setState(() {});
        _startStabilityDetection();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      unawaited(_persistCurrentSession());
    }
  }

  ShareSourceType? _parseShareSourceType(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final t in ShareSourceType.values) {
      if (t.name == name) return t;
    }
    return null;
  }

  Future<void> _initColdStartOrCamera() async {
    final saved = await _sessionStore.loadValidSession();
    if (!mounted) return;
    if (saved == null || widget.initialShare != null || _pageSessionId != 0) {
      _initCameraWithPermission();
      return;
    }

    final restoredChunks = <_AudioChunk>[];
    for (final item in saved.chunks) {
      final chunk = _AudioChunk(
        text: item.text,
        sentences: item.sentences,
        paragraphBreakAfterIndices: item.paragraphBreakAfterIndices,
        isEndOfBlock: item.isEndOfBlock,
      );
      chunk.isError = item.isError;
      chunk.sentenceStarts =
          item.sentenceStartsMs.map((ms) => Duration(milliseconds: ms)).toList();
      chunk.audioDuration = item.audioDurationMs == null
          ? null
          : Duration(milliseconds: item.audioDurationMs!);
      final savedName = item.audioFileName;
      if (savedName != null && savedName.isNotEmpty) {
        chunk.savedAudioFileName = savedName;
        chunk.audioFilePath = await _sessionStore.resolveChunkAudioPath(savedName);
        chunk.isReady = true;
      }
      restoredChunks.add(chunk);
    }

    if (!mounted || widget.initialShare != null || _pageSessionId != 0) return;

    final resumePos = Duration(milliseconds: saved.positionMs);
    setState(() {
      _chunks
        ..clear()
        ..addAll(restoredChunks);
      _displayText = saved.displayText;
      _isShareMode = saved.isShareMode;
      _shareTitle = saved.shareTitle;
      _shareSourceType = _parseShareSourceType(saved.shareSourceTypeName);
      _shareWasTruncated = saved.shareWasTruncated;
      _isOcrFinished = true;
      _isPageFinished = saved.isPageFinished;
      _currentPlayingIndex = saved.isPageFinished ? -1 : saved.currentPlayingIndex;
      _lastPosition = resumePos;
      _pendingSeekPosition =
          (!saved.isPageFinished && saved.positionMs > 0) ? resumePos : null;
      _needsColdStartLoad = !saved.isPageFinished;
      _isChunkPaused = !saved.isPageFinished;
      _isChunkPlaying = false;
      _state = ReaderState.paused;
    });
    _setHighlight(saved.highlightChunk, saved.highlightSentence, scroll: true);
    _addDebugLog('♻️ 已恢復上次閱讀進度（按播放鍵 0 API 續播，按下一頁開啟相機）');
  }

  Future<void> _persistCurrentSession() async {
    if (_chunks.isEmpty || _displayText.isEmpty) return;
    final savedChunks = _chunks
        .map(
          (c) => SavedReadingChunk(
            text: c.text,
            sentences: c.sentences,
            paragraphBreakAfterIndices: c.paragraphBreakAfterIndices,
            isEndOfBlock: c.isEndOfBlock,
            audioFileName: c.savedAudioFileName,
            sentenceStartsMs: c.sentenceStarts.map((d) => d.inMilliseconds).toList(),
            audioDurationMs: c.audioDuration?.inMilliseconds,
            isError: c.isError,
          ),
        )
        .toList();
    final session = SavedReadingSession(
      displayText: _displayText,
      chunks: savedChunks,
      isShareMode: _isShareMode,
      shareTitle: _shareTitle,
      shareSourceTypeName: _shareSourceType?.name,
      shareWasTruncated: _shareWasTruncated,
      isPageFinished: _isPageFinished,
      currentPlayingIndex: _currentPlayingIndex < 0 ? 0 : _currentPlayingIndex,
      positionMs: _isPageFinished ? 0 : _lastPosition.inMilliseconds,
      highlightChunk: _activeHighlight.value.chunk,
      highlightSentence: _activeHighlight.value.sentence,
    );
    await _sessionStore.save(session);
  }

  @override
  void didUpdateWidget(covariant CameraReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final incoming = widget.initialShare;
    if (incoming != null && incoming.id != oldWidget.initialShare?.id) {
      unawaited(_handleHotIncomingShare(incoming));
    }
  }

  Future<void> _handleHotIncomingShare(IncomingSharePayload payload) async {
    _pageSessionId++;
    _isDetecting = false;
    _isOcrFinished = false;
    _isPageFinished = false;
    _isChunkPlaying = false;
    _isChunkPaused = false;
    _isStartingPlayback = false;
    _isQuotaDialogShown = false;
    _prefetchSessionId = null;
    _prefetchPending = false;
    _textChunker.reset();
    _setHighlight(-1, -1);
    final oldChunks = List<_AudioChunk>.from(_chunks);
    _chunks.clear();
    _currentPlayingIndex = -1;
    _lastPosition = Duration.zero;
    _pendingSeekPosition = null;
    _needsColdStartLoad = false;
    unawaited(_sessionStore.clear());
    final previousSharedFile = _activeSharedFilePath;
    if (previousSharedFile != null && previousSharedFile != payload.filePath) {
      _activeSharedFilePath = null;
      unawaited(AndroidShareBridge.cleanupSharedFile(previousSharedFile));
    }
    await _audioPlayer.stop();
    GeminiService.cancelRequest();
    _cleanupChunkFiles(oldChunks);
    if (!mounted) return;
    await _startShareReading(payload);
  }

  String _mapShareError(ShareExtractErrorCode code, AppLocalizations l10n) {
    switch (code) {
      case ShareExtractErrorCode.unsupportedLegacyDoc:
        return l10n.share_err_legacy_doc;
      case ShareExtractErrorCode.scannedPdfNoText:
        return l10n.share_err_scanned_pdf;
      case ShareExtractErrorCode.encryptedOrCorruptedPdf:
        return l10n.share_err_pdf_corrupt;
      case ShareExtractErrorCode.invalidDocx:
        return l10n.share_err_invalid_docx;
      case ShareExtractErrorCode.invalidUrl:
        return l10n.share_err_invalid_url;
      case ShareExtractErrorCode.httpFailed:
        return l10n.share_err_http_failed;
      case ShareExtractErrorCode.timeout:
        return l10n.share_err_timeout;
      case ShareExtractErrorCode.fileTooLarge:
        return l10n.share_err_too_large;
      case ShareExtractErrorCode.emptyContent:
        return l10n.share_err_empty;
    }
  }

  String _shareSourceBadge(ShareSourceType? type) {
    switch (type) {
      case ShareSourceType.url:
        return 'WEB';
      case ShareSourceType.pdf:
        return 'PDF';
      case ShareSourceType.docx:
        return 'DOCX';
      case ShareSourceType.txt:
      case ShareSourceType.plainText:
        return 'TEXT';
      case null:
        return 'SHARE';
    }
  }

  Future<void> _startShareReading(IncomingSharePayload payload) async {
    final l10n = AppLocalizations.of(context)!;
    final int sessionId = ++_pageSessionId;
    final oldChunks = List<_AudioChunk>.from(_chunks);
    _chunks.clear();
    _cleanupChunkFiles(oldChunks);
    _textChunker.reset();
    _isOcrFinished = false;
    _isPageFinished = false;
    _isChunkPlaying = false;
    _isChunkPaused = false;
    _isStartingPlayback = false;
    _isQuotaDialogShown = false;
    _prefetchSessionId = null;
    _prefetchPending = false;
    _currentPlayingIndex = -1;
    _lastPosition = Duration.zero;
    _pendingSeekPosition = null;
    _needsColdStartLoad = false;
    unawaited(_sessionStore.clear());
    _setHighlight(-1, -1);
    _activeSharedFilePath = payload.filePath;

    setState(() {
      _isShareMode = true;
      _isLoadingShare = true;
      _isConnecting = true;
      _state = ReaderState.reading;
      _displayText = '';
      _debugLogs = '';
      _shareTitle = null;
      _shareSourceType = null;
      _shareWasTruncated = false;
    });

    void releaseActiveFile() {
      final path = _activeSharedFilePath;
      if (path != null && path == payload.filePath) {
        _activeSharedFilePath = null;
        unawaited(AndroidShareBridge.cleanupSharedFile(path));
      }
    }

    try {
      if (payload.kind == 'error') {
        if (payload.errorCode == 'file_too_large') {
          throw const ShareExtractException(ShareExtractErrorCode.fileTooLarge);
        }
        throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
      }

      final ShareExtractResult result;
      if (payload.kind == 'file' && payload.filePath != null) {
        result = await _shareExtractor.extractFromFile(
          payload.filePath!,
          mimeType: payload.mimeType,
        );
      } else if (payload.kind == 'text' && payload.text != null) {
        result = await _shareExtractor.extractFromSharedText(
          payload.text!,
          subjectTitle: payload.subject,
        );
      } else {
        throw const ShareExtractException(ShareExtractErrorCode.emptyContent);
      }

      releaseActiveFile();
      if (!mounted || sessionId != _pageSessionId) return;

      _addDebugLog(
        '【分享模式】來源: ${_shareSourceBadge(result.sourceType)} | 字數: ${result.text.length}'
        '${result.wasTruncated ? " (已從 ${result.originalCharCount} 字截斷)" : ""}',
      );

      final produced = _textChunker.addBlocks(
        [
          {'block_type': 'STORY_TEXT', 'text': result.text}
        ],
        isLast: true,
        skipContains: l10n.error_read_failed,
        mode: ChunkingMode.maxBatch,
      );
      _isOcrFinished = true;

      if (produced.isEmpty) {
        setState(() {
          _isLoadingShare = false;
          _isConnecting = false;
        });
        _showErrorDialog(l10n.share_err_empty);
        return;
      }

      setState(() {
        _isLoadingShare = false;
        _isConnecting = false;
        _shareTitle = result.title;
        _shareSourceType = result.sourceType;
        _shareWasTruncated = result.wasTruncated;
        _displayText = result.text;
        for (final chunk in produced) {
          _chunks.add(_AudioChunk(
            text: chunk.text,
            sentences: chunk.sentences,
            paragraphBreakAfterIndices: chunk.paragraphBreakAfterIndices,
            isEndOfBlock: chunk.isEndOfBlock,
          ));
        }
      });

      _prefetchNextChunks();
    } on ShareExtractException catch (e) {
      releaseActiveFile();
      if (!mounted || sessionId != _pageSessionId) return;
      _addDebugLog('❌ 分享內容解析失敗: $e');
      setState(() {
        _isLoadingShare = false;
        _isConnecting = false;
      });
      _showErrorDialog(_mapShareError(e.code, l10n));
    } catch (e) {
      releaseActiveFile();
      if (!mounted || sessionId != _pageSessionId) return;
      _addDebugLog('❌ 分享處理異常: $e');
      setState(() {
        _isLoadingShare = false;
        _isConnecting = false;
      });
      _showErrorDialog(e.toString());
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
              _isPageFinished = false;
              _isChunkPlaying = false;
              _isChunkPaused = false;
              _isStartingPlayback = false;
              _isQuotaDialogShown = false;
              _prefetchSessionId = null;
              _prefetchPending = false;
              _textChunker.reset();
              _setHighlight(-1, -1);
              _audioPlayer.stop();
              GeminiService.cancelRequest();
              _lastPosition = Duration.zero;
              _pendingSeekPosition = null;
              _needsColdStartLoad = false;
              unawaited(_sessionStore.clear());
              final staleShareFile = _activeSharedFilePath;
              _activeSharedFilePath = null;
              unawaited(AndroidShareBridge.cleanupSharedFile(staleShareFile));
              final oldChunks = List<_AudioChunk>.from(_chunks);
              setState(() {
                _state = ReaderState.scanning; // 強制切回相機模式
                _isShareMode = false;
                _isLoadingShare = false;
                _shareTitle = null;
                _shareSourceType = null;
                _shareWasTruncated = false;
                _displayText = '';
                _chunks.clear();
                _currentPlayingIndex = -1;
                _isConnecting = false;
              });
              _cleanupChunkFiles(oldChunks);
              
              // 給予人類 3 秒的絕對安全期 (發呆/舉起手)，
              // 3 秒後才啟動防手震偵測；分享模式冷啟動尚未建立相機時則懶啟動權限與相機
              Future.delayed(const Duration(seconds: 3), () {
                if (mounted && _state == ReaderState.scanning) {
                  if (_controller == null) {
                    unawaited(_initCameraWithPermission());
                  } else {
                    _startStabilityDetection();
                  }
                }
              });
            },
            child: Text(AppLocalizations.of(context)!.error_dialog_ok),
          )
        ],
      ),
    );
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
      _textChunker.reset();
      // _ttsRequestTimes.clear(); // 移除以維持跨頁全域防護
      _isOcrFinished = false;
      _isPageFinished = false;
      _isChunkPlaying = false;
      _isChunkPaused = false;
      _isStartingPlayback = false;
      _isQuotaDialogShown = false;
      _prefetchSessionId = null;
      _prefetchPending = false;
      _currentPlayingIndex = -1;
      _lastPosition = Duration.zero;
      _pendingSeekPosition = null;
      _needsColdStartLoad = false;
      unawaited(_sessionStore.clear());
      _setHighlight(-1, -1);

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

    if (!mounted || createdSessionId != _pageSessionId) return;
    final int sessionId = createdSessionId;

    try {
      final imagePath = image.path;

      _addDebugLog('【階段一】開始影像辨識...');
      final stopwatch = Stopwatch()..start();
      
      bool isBook = true;
      bool isQuotaExceeded = false;
      String? pipelineError;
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

        if (data['error'] == 'NOT_A_BOOK') {
          isBook = false;
        } else if (data['error'] == 'QUOTA_EXCEEDED') {
          isQuotaExceeded = true;
        } else if (data['error'] != null && data['error'].toString().isNotEmpty) {
          pipelineError = data['error'].toString();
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
                    texts.add('...');
                } else {
                    texts.add(outOfOrderBlocks[i]!.map((b) => b['text'] as String).join(' '));
                }
            }
            _displayText = texts.join('\n\n');
          });
          
          // 確保順序地餵給 TTS 狀態機，避免 TTS 文字順序錯亂
          while (lastProcessedIndex < outOfOrderBlocks.length && outOfOrderBlocks[lastProcessedIndex] != null) {
            final bool isSingleChunkDone = totalChunks == 1 && lastProcessedIndex == 0;
            _processNewBlocks(outOfOrderBlocks[lastProcessedIndex]!, isLast: isSingleChunkDone);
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
        if (!_isQuotaDialogShown) {
          _isQuotaDialogShown = true;
          _showErrorDialog(AppLocalizations.of(context)!.settings_quota_exceeded);
        }
        setState(() => _isConnecting = false);
        return;
      }

      if (!isBook) {
        _addDebugLog('判斷為非書本，終止流程');
        _showErrorDialog(AppLocalizations.of(context)!.error_not_a_book);
        setState(() => _isConnecting = false);
        return;
      }

      if (pipelineError != null) {
        _addDebugLog('❌ 處理流程錯誤: $pipelineError');
        _showErrorDialog(pipelineError);
        setState(() => _isConnecting = false);
        return;
      }

      if (outOfOrderBlocks.isEmpty || outOfOrderBlocks.every((b) => b == null || b.isEmpty)) {
        _addDebugLog('未偵測到文字，終止流程');
        _showErrorDialog(AppLocalizations.of(context)!.error_no_text);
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

  /// 處理新抵達的區塊，並透過純 Dart TextChunker 動態產出 TTS Chunk
  void _processNewBlocks(List<Map<String, dynamic>> newBlocks, {required bool isLast}) {
    final skipErrorText = AppLocalizations.of(context)!.error_read_failed;
    final produced = _textChunker.addBlocks(
      newBlocks,
      isLast: isLast,
      skipContains: skipErrorText,
    );

    if (produced.isEmpty) return;

    setState(() {
      for (final chunk in produced) {
        _chunks.add(_AudioChunk(
          text: chunk.text,
          sentences: chunk.sentences,
          paragraphBreakAfterIndices: chunk.paragraphBreakAfterIndices,
          isEndOfBlock: chunk.isEndOfBlock,
        ));
      }
    });

    // 觸發背景下載 (邊播邊預載，僅超前準備下一段)
    _prefetchNextChunks();
  }

  /// 背景預載接下來的句子 (邊播邊預載：最多只超前下載目前播放段 + 1，以節省 TTS RPD)
  Future<void> _prefetchNextChunks() async {
    if (!mounted) return;
    final int sessionId = _pageSessionId;
    if (_state != ReaderState.reading) return;
    if (_prefetchSessionId == sessionId) {
      // 同頁已有預載任務執行中（可能處於冷卻等待），標記待補跑以避免遺漏下一段
      _prefetchPending = true;
      return;
    }
    final savedPrompt = StorageService.getPrompt();
    final userPrompt = savedPrompt.isNotEmpty
        ? savedPrompt
        : DynamicPromptService.getDefaultPromptForContext(context);
    final quotaExceededMsg = AppLocalizations.of(context)!.settings_quota_exceeded;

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
            
            // --- 滑動視窗 3 RPM 防護與 3.5 秒安全間距（毫秒精度＋自動清理過期紀錄）---
            const int minIntervalMs = 3500;
            const int windowMs = 65000;
            final now = DateTime.now();
            _ttsRequestTimes.removeWhere((t) => now.difference(t).inMilliseconds >= windowMs);

            if (_ttsRequestTimes.isNotEmpty) {
              final elapsedMs = now.difference(_ttsRequestTimes.last).inMilliseconds;
              if (elapsedMs < minIntervalMs) {
                await Future.delayed(Duration(milliseconds: minIntervalMs - elapsedMs));
              }
            }

            final nowAfterGap = DateTime.now();
            _ttsRequestTimes.removeWhere(
              (t) => nowAfterGap.difference(t).inMilliseconds >= windowMs,
            );
            if (_ttsRequestTimes.length >= 3) {
              // 檢查倒數第 3 次請求的時間 (動態 3 RPM 限制，含 5 秒冗餘)
              final oldestRelevantRequest = _ttsRequestTimes[_ttsRequestTimes.length - 3];
              final elapsedWindowMs = nowAfterGap.difference(oldestRelevantRequest).inMilliseconds;
              if (elapsedWindowMs < windowMs) {
                final waitMs = windowMs - elapsedWindowMs;
                _addDebugLog('⏳ 滑動視窗防護啟動：需冷卻 ${(waitMs / 1000).toStringAsFixed(1)} 秒以避免 429');
                await Future.delayed(Duration(milliseconds: waitMs));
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
              String? pendingTempFilePath;
              void deletePendingTempFile() {
                final path = pendingTempFilePath;
                if (path == null) return;
                pendingTempFilePath = null;
                try {
                  final f = File(path);
                  if (f.existsSync()) {
                    f.deleteSync();
                  }
                } catch (_) {}
              }

              try {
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
                    String ext = '.mp3';
                    if (mimeType.contains('wav')) ext = '.wav';
                    if (mimeType.contains('ogg')) ext = '.ogg';
                    final file = File('${tempDir.path}/p${sessionId}_chunk_$i$ext');
                    pendingTempFilePath = file.path;
                    await file.writeAsBytes(audioBytes, flush: true);

                    if (!mounted || sessionId != _pageSessionId) {
                      deletePendingTempFile();
                      return;
                    }

                    // 透過純 static 函式在背景 Isolate 計算 WAV 換氣停頓對齊（物理隔絕 this / State Context）
                    final bool isWav = mimeType.toLowerCase().contains('wav');
                    final chunkSentences = List<String>.from(chunk.sentences);
                    Duration? wavDuration;
                    List<Duration> alignedStarts =
                        List<Duration>.filled(chunkSentences.length, Duration.zero);
                    if (isWav) {
                      final alignRes = await AudioSentenceAligner.analyzeWavInBackground(
                        audioBytes,
                        chunkSentences,
                      );
                      wavDuration = alignRes.duration;
                      alignedStarts = alignRes.starts;
                    }

                    if (!mounted || sessionId != _pageSessionId) {
                      deletePendingTempFile();
                      return;
                    }
                    chunk.audioDuration = wavDuration;
                    chunk.sentenceStarts = alignedStarts;
                    chunk.audioFilePath = file.path;
                    chunk.savedAudioFileName = await _sessionStore.copyChunkAudio(
                      sourcePath: file.path,
                      chunkIndex: i,
                      extension: ext,
                    );
                    chunk.isReady = true;
                    chunk.isFetching = false;
                    pendingTempFilePath = null;
                    unawaited(_persistCurrentSession());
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
                if (!chunk.isReady) {
                  deletePendingTempFile();
                }
                if (!mounted || sessionId != _pageSessionId) return;
                chunk.isError = true;
                chunk.isFetching = false;
                _addDebugLog('❌ Chunk ${i + 1} 下載失敗: $e');

                if (e.toString().contains('QUOTA_EXCEEDED')) {
                  if (!_isQuotaDialogShown) {
                    _isQuotaDialogShown = true;
                    _pageSessionId++;
                    _prefetchSessionId = null;
                    _prefetchPending = false;
                    _isChunkPlaying = false;
                    _isChunkPaused = false;
                    _isStartingPlayback = false;
                    await _audioPlayer.stop();
                    GeminiService.cancelRequest();
                    if (mounted) {
                      setState(() => _state = ReaderState.paused);
                      _showErrorDialog(quotaExceededMsg);
                    }
                  }
                  return;
                }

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

  /// 播放下一段
  void _playNextChunk() async {
    if (_isStartingPlayback || _isChunkPlaying) return;
    if (_currentPlayingIndex + 1 >= _chunks.length) {
      if (!_isOcrFinished) {
        _addDebugLog('⏳ OCR 尚未結束，等待後續文字區塊...');
        return;
      }
      _addDebugLog('🎉 全部朗讀完畢');
      _isPageFinished = true;
      _isChunkPlaying = false;
      _isChunkPaused = false;
      _lastPosition = Duration.zero;
      _pendingSeekPosition = null;
      _needsColdStartLoad = false;
      _setHighlight(-1, -1);
      setState(() => _state = ReaderState.paused);
      unawaited(_persistCurrentSession());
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
        _setHighlight(nextChunkIndex, 0, scroll: true);

        _addDebugLog('▶️ 開始播放 Chunk ${nextChunkIndex + 1} (${fileSize}B)');
        await _audioPlayer.play(DeviceFileSource(nextChunk.audioFilePath!));
        _lastPosition = Duration.zero;
        _pendingSeekPosition = null;
        _needsColdStartLoad = false;
        unawaited(_persistCurrentSession());

        // 起播瞬間競態防護：防止使用者於 play() 尚未完成時按暫停或換頁導致狀態撕裂
        if (!mounted || sessionId != _pageSessionId) {
          await _audioPlayer.stop();
          return;
        }
        if (_state != ReaderState.reading) {
          _isChunkPlaying = false;
          _isChunkPaused = true;
          await _audioPlayer.pause();
          return;
        }

        // 非 WAV 退化模式：起播後讀取一次總長度以純比例時間軸對齊
        if (nextChunk.audioDuration == null && nextChunk.sentences.length > 1) {
          final dur = await _audioPlayer.getDuration();
          if (mounted &&
              sessionId == _pageSessionId &&
              dur != null &&
              dur > Duration.zero) {
            nextChunk.audioDuration = dur;
            nextChunk.sentenceStarts = AudioSentenceAligner.align(
              sentences: nextChunk.sentences,
              totalDuration: dur,
            );
          }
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
        _addDebugLog('⚠️ 略過無法播放的 Chunk ${nextChunkIndex + 1}: $e');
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

  /// 暫停 / 繼續 / 整頁播完免費重聽（0 API 消耗）
  void _togglePause() async {
    if (_state == ReaderState.paused) {
      if (_isPageFinished) {
        final hasLocalFile = _chunks.any((c) {
          final path = c.audioFilePath;
          return path != null && File(path).existsSync();
        });
        if (!hasLocalFile) {
          final hasRecordedFile = _chunks.any((c) => c.audioFilePath != null);
          final hasFailedChunks = _chunks.any((c) => c.isError);
          if (hasFailedChunks && !hasRecordedFile) {
            _addDebugLog('⚠️ 此頁音訊生成或處理失敗，請重新掃描此頁（不自動呼叫 API）');
          } else {
            _addDebugLog('⚠️ 本地暫存音訊已被系統清理，請重新掃描此頁（不自動呼叫 API）');
          }
          return;
        }
        _currentPlayingIndex = -1;
        _isPageFinished = false;
        _isChunkPaused = false;
        _isChunkPlaying = false;
        setState(() => _state = ReaderState.reading);
        _playNextChunk();
        return; // 嚴守 0 API 紅線：跳過背景預載
      }

      final int sessionId = _pageSessionId;
      setState(() => _state = ReaderState.reading);
      if (_isChunkPaused) {
        _isChunkPaused = false;
        _isChunkPlaying = true;
        try {
          if (_needsColdStartLoad) {
            final idx = _currentPlayingIndex < 0 ? 0 : _currentPlayingIndex;
            final resumePath =
                (idx >= 0 && idx < _chunks.length) ? _chunks[idx].audioFilePath : null;
            if (resumePath == null || !File(resumePath).existsSync()) {
              _isChunkPlaying = false;
              _needsColdStartLoad = false;
              _pendingSeekPosition = null;
              unawaited(_sessionStore.clear());
              _addDebugLog('⚠️ 上次音訊檔已遺失，請按下一頁重新掃描');
              return;
            }
            final startAt = _pendingSeekPosition;
            _needsColdStartLoad = false;
            _pendingSeekPosition = null;
            await _audioPlayer.play(
              DeviceFileSource(resumePath),
              position: startAt,
            );
          } else {
            await _audioPlayer.resume();
          }
          if (!mounted || sessionId != _pageSessionId) {
            await _audioPlayer.stop();
            return;
          }
          if (_state != ReaderState.reading) {
            _isChunkPlaying = false;
            _isChunkPaused = true;
            await _audioPlayer.pause();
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
      unawaited(_persistCurrentSession());
    }
  }

  /// 下一頁（返回掃描模式）
  void _nextPage() async {
    _pageSessionId++;
    _isOcrFinished = false;
    _isPageFinished = false;
    _isChunkPlaying = false;
    _isChunkPaused = false;
    _isStartingPlayback = false;
    _isQuotaDialogShown = false;
    _prefetchSessionId = null;
    _prefetchPending = false;
    _textChunker.reset();
    _setHighlight(-1, -1);
    final oldChunks = List<_AudioChunk>.from(_chunks);
    _lastPosition = Duration.zero;
    _pendingSeekPosition = null;
    _needsColdStartLoad = false;
    unawaited(_sessionStore.clear());
    final staleShareFile = _activeSharedFilePath;
    _activeSharedFilePath = null;
    unawaited(AndroidShareBridge.cleanupSharedFile(staleShareFile));
    setState(() {
      _state = ReaderState.scanning;
      _isShareMode = false;
      _isLoadingShare = false;
      _shareTitle = null;
      _shareSourceType = null;
      _shareWasTruncated = false;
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
      if (_controller == null) {
        unawaited(_initCameraWithPermission());
      } else {
        _startStabilityDetection(); // 重新啟動穩定度偵測
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_controller?.value.isStreamingImages ?? false) {
      try {
        _controller?.stopImageStream().catchError((_) {});
      } catch (_) {}
    }
    _isDetecting = false;
    _controller?.dispose();
    unawaited(AndroidShareBridge.cleanupSharedFile(_activeSharedFilePath));
    _cleanupChunkFiles(_chunks);
    _playerCompleteSubscription?.cancel();
    _playerPositionSubscription?.cancel();
    _playerLogSubscription?.cancel();
    _activeHighlight.dispose();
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
                          SelectionArea(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (_isShareMode &&
                                    ((_shareTitle != null && _shareTitle!.isNotEmpty) ||
                                        _shareSourceType != null))
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.brown.shade100,
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            _shareSourceBadge(_shareSourceType),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.brown.shade800,
                                            ),
                                          ),
                                        ),
                                        if (_shareTitle != null && _shareTitle!.isNotEmpty)
                                          Text(
                                            _shareTitle!,
                                            style: TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.brown.shade900,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                if (_isShareMode && _shareWasTruncated)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 16),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.shade50,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: Colors.amber.shade300),
                                    ),
                                    child: Text(
                                      AppLocalizations.of(context)!.share_truncated_hint,
                                      style: TextStyle(
                                        fontSize: 14,
                                        color: Colors.brown.shade800,
                                      ),
                                    ),
                                  ),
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
                                  ValueListenableBuilder<({int chunk, int sentence})>(
                                    valueListenable: _activeHighlight,
                                    builder: (context, highlight, _) {
                                      return Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: _chunks.asMap().entries.map((entry) {
                                          final cIdx = entry.key;
                                          final chunk = entry.value;
                                          final spans = <InlineSpan>[];
                                          for (int sIdx = 0; sIdx < chunk.sentences.length; sIdx++) {
                                            if (sIdx > 0 &&
                                                !chunk.paragraphBreakAfterIndices
                                                    .contains(sIdx - 1) &&
                                                TextChunker.needsSpaceBetweenSentences(
                                                  chunk.sentences[sIdx - 1],
                                                  chunk.sentences[sIdx],
                                                )) {
                                              spans.add(const TextSpan(text: ' '));
                                            }
                                            final isActive =
                                                highlight.chunk == cIdx &&
                                                    highlight.sentence == sIdx;
                                            spans.add(
                                              WidgetSpan(
                                                alignment: PlaceholderAlignment.middle,
                                                child: SizedBox(
                                                  key: chunk.sentenceKeys[sIdx],
                                                  width: 0,
                                                  height: 22,
                                                ),
                                              ),
                                            );
                                            spans.add(
                                              TextSpan(
                                                text: chunk.sentences[sIdx],
                                                style: TextStyle(
                                                  fontSize: 22,
                                                  height: 1.8,
                                                  color: isActive
                                                      ? Colors.orange.shade900
                                                      : Colors.brown,
                                                  fontWeight: isActive
                                                      ? FontWeight.bold
                                                      : FontWeight.normal,
                                                  backgroundColor: isActive
                                                      ? Colors.orange.shade100
                                                      : Colors.transparent,
                                                ),
                                              ),
                                            );
                                            if (chunk.paragraphBreakAfterIndices.contains(sIdx) &&
                                                sIdx < chunk.sentences.length - 1) {
                                              spans.add(const TextSpan(text: '\n\n'));
                                            }
                                          }
                                          return Padding(
                                            padding: const EdgeInsets.only(bottom: 16),
                                            child: Text.rich(
                                              TextSpan(children: spans),
                                            ),
                                          );
                                        }).toList(),
                                      );
                                    },
                                  ),
                              ],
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
                    Text(
                      _isLoadingShare
                          ? AppLocalizations.of(context)!.share_loading
                          : AppLocalizations.of(context)!.camera_communicating,
                      style: const TextStyle(color: Colors.white, fontSize: 18),
                    ),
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
                  final navigator = Navigator.of(context);
                  final hasCamera =
                      !_isShareMode && _controller != null && _controller!.value.isInitialized;
                  if (hasCamera) {
                    if (_controller!.value.isStreamingImages) {
                      try {
                        await _controller!.stopImageStream();
                      } catch (_) {}
                      _isDetecting = false;
                    }
                    await _controller!.pausePreview();
                  }
                  
                  if (mounted) {
                    await navigator.push(
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                  }
                  
                  if (mounted &&
                      !_isShareMode &&
                      _controller != null &&
                      _controller!.value.isInitialized) {
                    await Future.delayed(const Duration(seconds: 2));
                    if (!mounted || _isShareMode) return;
                    await _controller?.resumePreview();
                    if (mounted && !_isShareMode && _state == ReaderState.scanning) {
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
