import 'dart:typed_data';

import 'core/gemini_api_client.dart';
import '1_rotation/rotation_service.dart';
import '2_crop/crop_service.dart';
import '3_ocr/ocr_service.dart';
import '4_tts/tts_service.dart';

class GeminiService {
  static Stream<Map<String, dynamic>> extractTextFromImageStream({
    required String apiKey,
    required String imagePath,
    void Function(String)? onLog,
  }) async* {
    GeminiApiClient.resetCancelToken();

    try {
      final topModels = await GeminiApiClient.discoverFlashModel(apiKey, onLog: onLog);

      final rotationResult = await RotationService.detectRotation(
        imagePath: imagePath,
        apiKey: apiKey,
        topModels: topModels,
        onLog: onLog,
      );

      final cropResult = await CropService.performLayoutAndCrop(
        imagePath: imagePath,
        rotationResult: rotationResult,
        apiKey: apiKey,
        topModels: topModels,
        onLog: onLog,
      );

      yield* OcrService.processCropChunks(
        cropResult: cropResult,
        apiKey: apiKey,
        topModels: topModels,
        onLog: onLog,
      );

    } catch (e) {
      onLog?.call('🚨 處理流程發生錯誤: $e');
      yield {'isBook': false, 'error': e.toString(), 'text': ''};
    }
  }

  static Future<void> generateAudioFromBlocks({
    required String apiKey,
    required List<Map<String, dynamic>> blocks,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    void Function(String)? onLog,
  }) async {
    try {
      final topModels = await GeminiApiClient.discoverTTSModel(apiKey, onLog: onLog);
      await TtsService.generateAudioFromBlocks(
        apiKey: apiKey,
        blocks: blocks,
        onAudioReceived: onAudioReceived,
        topModels: topModels,
        onLog: onLog,
      );
    } catch (e) {
      onLog?.call('🚨 TTS 流程發生錯誤: $e');
    }
  }

  static void cancelRequest() {
    GeminiApiClient.cancelRequest();
  }
}
