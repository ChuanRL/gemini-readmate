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
    
    // 嚴格依照指示：只留下帶有 tts 的模型，不要管其他
    if (!name.contains('tts')) return -9999.0;

    // 單純以版本新舊來排序 (例如 3.1 -> 3.1, 4.0 -> 4.0)
    // 以保留未來出現更優模型的擴充彈性，延長 APP 壽命
    double score = _extractVersion(name);

    // 在相同版本號的情況下，正式版稍微優先於預覽版
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 0.01;
    }

    return score;
  }

  static double calculateLayoutScore(Map<String, dynamic> modelJson, double maxVersion) {
    if (!_isValidModel(modelJson)) return -9999.0;
    
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    
    // 嚴格排除非文字處理模型
    if (name.contains('tts') || name.contains('image') || name.contains('transcribe') || name.contains('customtools')) {
      return -9999.0;
    }

    double version = _extractVersion(name);
    double majorVersion = version.floorToDouble();
    double minorVersion = (version - majorVersion) * 10.0;
    
    // 1. 世代絕對優勢 (例如 3.x 起步就有 300 萬分)
    double score = majorVersion * 1000000.0;
    
    // 2. 家族優先級：Flash (+50萬) > Pro (+30萬) > Flash-lite (+10萬)
    if (name.contains('flash') && !name.contains('lite')) {
      score += 500000.0;
    } else if (name.contains('pro')) {
      score += 300000.0;
    } else if (name.contains('lite')) {
      score += 100000.0;
    }
    
    // 3. 次版號加分 (例如 3.6 比 3.5 多 1000 分)
    score += minorVersion * 1000.0;

    // 4. preview 稍微扣分，作為相同型號時的 fallback (-300)
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 300.0;
    }
    
    // 5. 「降一版適配」：如果是所有可用模型中最高的版本，給予兩百萬分的巨大懲罰，讓它自動退居備位
    if (version == maxVersion && maxVersion > 0) {
      score -= 2000000.0;
    }
    
    return score;
  }

  static List<String> selectLayoutModel(List<dynamic> models, {void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('模型名單為空');

    double maxVersion = 0.0;
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isValidModel(m)) {
        double v = _extractVersion((m['name'] ?? '').toString());
        if (v > maxVersion) maxVersion = v;
      }
    }

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
      final double score = calculateLayoutScore(m, maxVersion);
      if (score > -1000) {
        scoredModels[name] = score;
      }
    }

    if (scoredModels.isNotEmpty) {
      var sortedKeys = scoredModels.keys.toList()
        ..sort((a, b) => scoredModels[b]!.compareTo(scoredModels[a]!));
      
      final top3 = sortedKeys.take(3).toList();
      
      final msg = "🔍 [Model Selection] Task: Layout | Top 1: ${top3.first} (Score: ${scoredModels[top3.first]})";
      onLog?.call(msg);
      
      if (top3.length > 1) {
        onLog?.call("   - Fallback: ${top3.skip(1).join(', ')}");
      }
      
      return top3;
    }

    throw Exception('無可用 Layout 模型');
  }

  /// 動態決定最佳模型 (回傳 Top 3 作為備援)
  static List<String> selectBestModel(List<dynamic> models, {required bool isOcr, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('模型名單為空');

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
      // 依分數高低排序
      var sortedKeys = scoredModels.keys.toList()
        ..sort((a, b) => scoredModels[b]!.compareTo(scoredModels[a]!));
      
      // 取前三名
      final top3 = sortedKeys.take(3).toList();
      
      final msg = "🔍 [Model Selection] Task: ${isOcr ? 'OCR' : 'TTS'} | Top 1: ${top3.first} (Score: ${scoredModels[top3.first]})";
      onLog?.call(msg);
      
      if (top3.length > 1) {
        onLog?.call("   - Fallback: ${top3.skip(1).join(', ')}");
      }
      
      return top3;
    }

    throw Exception('無可用模型');
  }
}
