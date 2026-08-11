import 'dart:math';

class ModelSelectorService {
  // 1. 致命地雷黑名單 (絕對禁止進入候選池)
  static const List<String> _blacklist = [
    'image', 'imagen', 'veo', // 圖像生成模型 (防 429)
    'lite', '8b', 'nano',     // 輕量化剪枝模型 (防 OCR 幻覺)
    'embed', 'thinking', 'robotics' // 特殊用途模型
  ];

  /// 解析模型版本號 (例: models/gemini-3.6-flash -> 3.6)
  static double _extractVersion(String modelName) {
    final regExp = RegExp(r'gemini-(\d+(?:\.\d+)?)');
    final match = regExp.firstMatch(modelName.toLowerCase());
    if (match != null) {
      return double.tryParse(match.group(1) ?? '0.0') ?? 0.0;
    }
    return 0.0;
  }

  /// 第一階段：黑名單與基礎能力硬過濾
  static bool _isValidModel(Map<String, dynamic> modelJson) {
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    final List methods = modelJson['supportedGenerationMethods'] ?? [];

    // 必須支援內容生成
    if (!methods.contains('generateContent')) return false;
    
    // 嚴格比對黑名單
    for (var badWord in _blacklist) {
      if (name.contains(badWord)) return false;
    }
    return true;
  }

  /// 階段二 & 三：OCR 視覺任務評分算式
  static double calculateOcrScore(Map<String, dynamic> modelJson) {
    if (!_isValidModel(modelJson)) return -9999.0;

    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    double score = _extractVersion(name) * 100.0; // 基礎版號分 (3.6 -> 360)

    if (name.contains('flash')) score += 100.0; // Flash 優先 (速度與額度最佳)
    if (name.contains('pro')) score -= 500.0;   // 【絕對防護】Pro 重扣分，保護免費配額
    if (name.contains('tts')) score -= 500.0;   // 排除純語音模型
    if (name.contains('preview') || name.contains('experimental')) score -= 5.0;

    return score;
  }

  /// 階段二 & 三：TTS 語音任務評分算式
  static double calculateTtsScore(Map<String, dynamic> modelJson) {
    if (!_isValidModel(modelJson)) return -9999.0;

    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    double score = _extractVersion(name) * 100.0;

    if (name.contains('flash')) score += 100.0; // 優先使用全模態的 Flash
    if (name.contains('pro')) score -= 500.0;   // 【絕對防護】Pro 重扣分
    if (name.contains('tts')) score += 15.0;    // 微幅加分，但不允許逆襲高版本的 Flash
    if (name.contains('preview') || name.contains('experimental')) score -= 5.0;

    return score;
  }

  /// 執行模型篩選並回傳最佳 Endpoint Name
  /// [modelsList] 為 API GET /v1beta/models 回傳的 JSON Array
  static String selectBestModel(List<dynamic> modelsList, {required bool isOcr, void Function(String)? onLog}) {
    Map<String, double> scoredModels = {};

    for (var model in modelsList) {
      final name = model['name'].toString().replaceAll('models/', '');
      final score = isOcr 
          ? calculateOcrScore(model)
          : calculateTtsScore(model);
      
      if (score > 0) {
        scoredModels[name] = score;
      }
    }

    if (scoredModels.isNotEmpty) {
      // 依分數高到低排序
      var sortedKeys = scoredModels.keys.toList()
        ..sort((a, b) => scoredModels[b]!.compareTo(scoredModels[a]!));
      
      final msg = "🚀 [Model Selection] Task: ${isOcr ? 'OCR' : 'TTS'} | Selected: ${sortedKeys.first} | Score: ${scoredModels[sortedKeys.first]}";
      if (onLog != null) {
        onLog(msg);
      } else {
        print(msg);
      }
      return sortedKeys.first;
    }

    // 終極保險底線 (Fallback)
    final msg = "⚠️ [Model Selection] 演算法未命中，啟用 Fallback 端點";
    if (onLog != null) {
      onLog(msg);
    } else {
      print(msg);
    }
    return 'gemini-3.6-flash'; 
  }
}
