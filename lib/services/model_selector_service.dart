import 'dart:math';

class ModelSelectorService {
  // 1. 致命地雷黑名單 (絕對禁止進入候選池)
  static const List<String> _blacklist = [
    'image', 'imagen', 'veo', // 圖像生成模型 (防 429)
    '8b', 'nano',             // 輕量化剪枝模型 (防 OCR 幻覺)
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
    
    // 將版本號權重放大 (3.6 -> 3600)
    double score = _extractVersion(name) * 1000.0; 

    // 根據您的指示：Lite 模型因為「能力受限」，反而不容易根據殘缺的紙張邊緣腦補故事！
    // 算式設定：Flash 基礎加 100 分，Lite 額外重賞 600 分。
    if (name.contains('flash')) score += 100.0;
    if (name.contains('lite')) score += 600.0;

    if (name.contains('pro')) score -= 5000.0;   // 【絕對防護】Pro 重扣分，保護免費配額
    if (name.contains('tts')) score -= 5000.0;   // 排除純語音模型
    
    // 扣分機制：讓 3.5-flash 大於 3.1-flash-lite-preview，以防預覽版無預警被關閉
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 300.0; // 加大扣分幅度，讓 preview 模型往後退
    }

    return score;
  }

  /// 階段二 & 三：TTS 語音任務評分算式
  static double calculateTtsScore(Map<String, dynamic> modelJson) {
    if (!_isValidModel(modelJson)) return -9999.0;

    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    
    // 嚴格依照指示：只留下有 tts 結尾的模型 (這會自動排除掉那些以 preview 結尾的不穩定模型)
    if (!name.endsWith('tts')) return -9999.0;

    double score = _extractVersion(name) * 100.0;
    if (name.contains('tts')) {
      score += 5000.0; // 擁有 tts 字眼的專屬模型享有絕對優先權
    } else if (name.contains('live') || name.contains('voice')) {
      score += 2000.0; // 擁有 live 或 voice 字眼的專屬模型為次優選 (保證絕對大於任何純文字模型)
    } else if (name.contains('flash')) {
      score += 100.0;  // 舊版或純文字 Flash 墊底備用
    } else {
      score -= 500.0;  // 其他非語音模型重扣分
    }

    if (name.contains('lite')) score += 50.0; // Lite 輕量化額外加分

    if (name.contains('pro')) score -= 5000.0; // 【絕對防護】禁止 Pro 燒錢

    // 預覽版輕微扣分：讓 3.6-TTS (正式) > 3.6-TTS-Preview > 3.5-TTS (正式)
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 10.0;
    }

    return score;
  }

  /// 階段四：動態決定最終模型 (回傳 Top 3 作為備援名單)
  static List<String> selectBestModel(List<dynamic> models, {required bool isOcr, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('模型清單為空');

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
      final double score = isOcr ? calculateOcrScore(m) : calculateTtsScore(m);
      if (score > -1000) {
        scoredModels[name] = score;
      }
    }

    if (scoredModels.isNotEmpty) {
      // 依分數高到低排序
      var sortedKeys = scoredModels.keys.toList()
        ..sort((a, b) => scoredModels[b]!.compareTo(scoredModels[a]!));
      
      // 取前三名
      final top3 = sortedKeys.take(3).toList();
      
      final msg = "🚀 [Model Selection] Task: ${isOcr ? 'OCR' : 'TTS'} | Top 1: ${top3.first} (Score: ${scoredModels[top3.first]})";
      onLog?.call(msg);
      
      if (top3.length > 1) {
        onLog?.call("   - Fallback: ${top3.skip(1).join(', ')}");
      }
      
      return top3;
    }

    throw Exception('無可用模型');
  }
}
