import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'core/gemini_api_client.dart';
import '1_rotation/rotation_service.dart';
import '2_crop/crop_service.dart';
import '3_ocr/ocr_service.dart';
import '4_tts/tts_service.dart';
import 'dto/pipeline_dtos.dart';

class GeminiService {
  static Future<void> prewarmModels() {
    return GeminiApiClient.prewarmModels();
  }

  static Stream<Map<String, dynamic>> extractTextFromImageStream({
    required String imagePath,
    void Function(String)? onLog,
  }) async* {
    GeminiApiClient.resetCancelToken();

    try {
      final speedModels = await GeminiApiClient.discoverSpeedModel(onLog: onLog);
      final layoutModels = await GeminiApiClient.discoverLayoutModel(onLog: onLog);

      // 統一讀取點：避免多次讀取硬碟造成 I/O 延遲
      final Uint8List imageBytes = await File(imagePath).readAsBytes();

      final PageImageWorker imageWorker = PageImageWorker();
      final CropResult cropResult;
      try {
        final rotationResult = await RotationService.detectRotation(
          imageBytes: imageBytes,
          topModels: layoutModels,
          worker: imageWorker,
          onLog: onLog,
        );

        cropResult = await CropService.performLayoutAndCrop(
          imageBytes: imageBytes,
          rotationResult: rotationResult,
          topModels: layoutModels,
          worker: imageWorker,
          onLog: onLog,
        );
      } finally {
        // Phase 2.5 完成或中途異常／取消，立即釋放高解析度點陣圖記憶體
        await imageWorker.dispose();
      }

      yield* OcrService.processCropChunks(
        cropResult: cropResult,
        topModels: speedModels,
        rescueModels: layoutModels,
        onLog: onLog,
      );

    } catch (e) {
      if (e is DioException &&
          (CancelToken.isCancel(e) || e.type == DioExceptionType.cancel)) {
        onLog?.call('⏹️ 處理流程已取消');
        return;
      }
      final errMsg = e.toString();
      if (errMsg.contains('NOT_A_BOOK')) {
        yield {'isBook': false, 'error': 'NOT_A_BOOK', 'text': ''};
      } else if (errMsg.contains('QUOTA_EXCEEDED')) {
        yield {'isBook': false, 'error': 'QUOTA_EXCEEDED', 'text': ''};
      } else {
        onLog?.call('❌ 處理流程發生錯誤: $e');
        yield {'isBook': true, 'error': errMsg, 'text': ''};
      }
    }
  }

  static Future<void> generateAudioFromBlocks({
    required List<Map<String, dynamic>> blocks,
    required FutureOr<void> Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    required String userPrompt,
    void Function(String)? onLog,
  }) async {
    try {
      final ttsModels = await GeminiApiClient.discoverTTSModel(onLog: onLog);
      await TtsService.generateAudioFromBlocks(
        blocks: blocks,
        onAudioReceived: onAudioReceived,
        topModels: ttsModels,
        userPrompt: userPrompt,
        onLog: onLog,
      );
    } catch (e) {
      if (e.toString().contains('QUOTA_EXCEEDED')) {
        onLog?.call('❌ TTS_QUOTA_EXCEEDED');
      } else {
        onLog?.call('❌ TTS 流程發生錯誤: $e');
      }
      rethrow;
    }
  }

  static void cancelRequest() {
    GeminiApiClient.cancelRequest();
  }
}
