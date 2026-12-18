import 'dart:math';

class ModelSelectorService {
  static const List<String> _visionBlacklist = [
    'tts', 'image', 'transcribe', 'audio', 'customtools', 'omni', 'embed', 
    'veo', 'thinking', 'robotics', 'lyria', 'deep-research', 'gemma',
    'pro', 'antigravity', 'computer'
  ];

  static double _extractVersion(String modelName) {
    final regExp = RegExp(r'gemini-(\d+(?:\.\d+)?)');
    final match = regExp.firstMatch(modelName.toLowerCase());
    if (match != null) {
      return double.tryParse(match.group(1) ?? '0.0') ?? 0.0;
    }
    return 0.0;
  }

  static bool _isVisionModel(Map<String, dynamic> modelJson, int validKeyCount) {
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    final List methods = modelJson['supportedGenerationMethods'] ?? [];

    if (!methods.contains('generateContent')) return false;
    
    for (var badWord in _visionBlacklist) {
      if (name.contains(badWord)) return false;
    }

    // 根據 2026 年最新配額，gemini-1 與 gemini-2 (2.0) 的免費額度已被清零 (0/0/0)
    // 但 gemini-2.5 仍有配額，因此我們精準剔除 1.x 與 2.0
    if (name.contains('gemini-1') || name.contains('gemini-2.0') || name.contains('gemini-2-')) {
      return false;
    }

    // 視覺模型只收錄含 flash（含 flash-lite）的模型，以及視同 Gemini 4 Flash 的 gemini-4-hydrogen
    // 藉此排除不含 flash 的 gemini-4-argon/carbon/neon 等未開放或高成本模型
    if (!name.contains('flash') && !name.contains('gemini-4-hydrogen')) {
      return false;
    }
    
    return true;
  }

  /// 判斷是否為標準 Flash 層級模型（將 Gemini 4 Hydrogen 視同 Gemini 4 Flash，排除 Lite）
  static bool _isFlashNonLite(String lowerName) {
    final isFlashTier = lowerName.contains('flash') || lowerName.contains('gemini-4-hydrogen');
    return isFlashTier && !lowerName.contains('lite');
  }

  /// 取出最新兩代 flash 版本號 (排除 lite)
  static List<double> _getTopTwoFlashVersions(List<dynamic> models, int validKeyCount) {
    Set<double> flashVersions = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        String name = (m['name'] ?? '').toString().toLowerCase();
        if (_isFlashNonLite(name)) {
          flashVersions.add(_extractVersion(name));
        }
      }
    }
    List<double> sorted = flashVersions.toList()..sort((a, b) => b.compareTo(a));
    if (sorted.length > 2) {
      return sorted.sublist(0, 2);
    }
    return sorted;
  }

  /// 第一階段與第三階段：要求速度 (偏好 flash-lite)
  static double _calculateSpeedScore(Map<String, dynamic> modelJson, List<double> topTwoFlashVersions) {
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    
    double version = _extractVersion(name);
    double majorVersion = version.floorToDouble();
    double minorVersion = (version - majorVersion) * 10.0;
    
    double score = majorVersion * 1000000.0; 
    
    if (name.contains('lite')) score += 500000.0;
    else if (_isFlashNonLite(name)) score += 300000.0;
    
    score += minorVersion * 1000.0;
    
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 300.0;
    }

    if (topTwoFlashVersions.contains(version) && !name.contains('lite')) {
      score -= 5000000.0;
    }

    return score;
  }

  /// 第二階段：要求高品質空間理解 (偏好 flash 以上)
  static double _calculateLayoutScore(Map<String, dynamic> modelJson, List<double> topTwoFlashVersions) {
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    
    double version = _extractVersion(name);
    double majorVersion = version.floorToDouble();
    double minorVersion = (version - majorVersion) * 10.0;
    
    double score = majorVersion * 1000000.0;
    
    if (_isFlashNonLite(name)) {
      score += 500000.0;
    } else if (name.contains('lite')) {
      score += 100000.0; // lite penalty for layout
    }
    
    score += minorVersion * 1000.0;

    if (name.contains('preview') || name.contains('experimental')) {
      score -= 300.0;
    }
    
    return score;
  }

  static List<String> selectSpeedModel(List<dynamic> models, {required int validKeyCount, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    List<double> topTwo = _getTopTwoFlashVersions(models, validKeyCount);

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        scoredModels[name] = _calculateSpeedScore(m, topTwo);
      }
    }

    return _sortAndLog(scoredModels, 'Speed (flash-lite)', onLog);
  }

  static List<String> selectLayoutModel(List<dynamic> models, {required int validKeyCount, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    List<double> topTwo = _getTopTwoFlashVersions(models, validKeyCount);

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        scoredModels[name] = _calculateLayoutScore(m, topTwo);
      }
    }

    return _sortAndLog(scoredModels, 'Layout (flash)', onLog);
  }

  static List<String> selectTtsModel(List<dynamic> models, {void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      final String name = (m['name'] ?? '').toString().toLowerCase();
      
      // 純淨過濾：必須包含 tts
      if (!name.contains('tts')) continue;
      if (name.contains('pro')) continue; // 排除 PRO 模型
      if (name.contains('gemini-1') || name.contains('gemini-2.0') || name.contains('gemini-2-')) continue; // 排除已死亡的免費額度模型

      final modelName = name.replaceFirst('models/', '');
      double score = _extractVersion(modelName);

      if (name.contains('preview') || name.contains('experimental')) {
        score -= 0.01;
      }
      scoredModels[modelName] = score;
    }

    return _sortAndLog(scoredModels, 'TTS', onLog);
  }

  static List<String> _sortAndLog(Map<String, double> scoredModels, String taskName, void Function(String)? onLog) {
    if (scoredModels.isNotEmpty) {
      var sortedKeys = scoredModels.keys.toList()
        ..sort((a, b) => scoredModels[b]!.compareTo(scoredModels[a]!));
      
      final topList = sortedKeys;
      
      final msg = "⚙️ [Model Selection] Task: $taskName | Top 1: ${topList.first} (Score: ${scoredModels[topList.first]})";
      onLog?.call(msg);
      
      if (topList.length > 1) {
        onLog?.call("   - Fallback: ${topList.skip(1).join(', ')}");
      }
      return topList;
    }
    throw Exception('No suitable model found for $taskName');
  }
}
