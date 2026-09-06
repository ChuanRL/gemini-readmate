import 'dart:math';

class ModelSelectorService {
  static const List<String> _visionBlacklist = [
    'tts', 'image', 'transcribe', 'audio', 'customtools', 'omni', 'embed', 
    'imagen', 'veo', '8b', 'nano', 'thinking', 'robotics',
    'lyria', 'deep-research', 'gemma'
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

    // 當填寫 3 把 (含) 以上 API Key 時，封印 2.X 模型
    if (validKeyCount >= 3) {
      if (name.contains('gemini-2') || name.contains('gemini-1')) return false;
    }
    
    return true;
  }

  /// 第一階段與第三階段：要求速度 (偏好 flash-lite)
  static double _calculateSpeedScore(Map<String, dynamic> modelJson) {
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    
    double version = _extractVersion(name);
    double majorVersion = version.floorToDouble();
    double minorVersion = (version - majorVersion) * 10.0;
    
    double score = majorVersion * 1000000.0; 
    
    if (name.contains('lite')) score += 500000.0;
    else if (name.contains('flash')) score += 300000.0;
    else if (name.contains('pro')) score += 100000.0;
    
    score += minorVersion * 1000.0;
    
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 300.0;
    }
    return score;
  }

  /// 第二階段：要求高品質空間理解 (偏好 flash 以上)
  static double _calculateLayoutScore(Map<String, dynamic> modelJson, double maxVersion) {
    final String name = (modelJson['name'] ?? '').toString().toLowerCase();
    
    double version = _extractVersion(name);
    double majorVersion = version.floorToDouble();
    double minorVersion = (version - majorVersion) * 10.0;
    
    double score = majorVersion * 1000000.0;
    
    if (name.contains('flash') && !name.contains('lite')) {
      score += 500000.0;
    } else if (name.contains('pro')) {
      score += 300000.0;
    } else if (name.contains('lite')) {
      score += 100000.0; // lite penalty for layout
    }
    
    score += minorVersion * 1000.0;

    if (name.contains('preview') || name.contains('experimental')) {
      score -= 300.0;
    }
    
    if (version == maxVersion) {
      score -= 2000000.0;
    }
    
    return score;
  }

  static List<String> selectSpeedModel(List<dynamic> models, {required int validKeyCount, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        scoredModels[name] = _calculateSpeedScore(m);
      }
    }

    return _sortAndLog(scoredModels, 'Speed (flash-lite)', onLog);
  }

  static List<String> selectLayoutModel(List<dynamic> models, {required int validKeyCount, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    double maxVersion = 0.0;
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        double v = _extractVersion((m['name'] ?? '').toString());
        if (v > maxVersion) maxVersion = v;
      }
    }

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        scoredModels[name] = _calculateLayoutScore(m, maxVersion);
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
      
      final msg = "🧠 [Model Selection] Task: $taskName | Top 1: ${topList.first} (Score: ${scoredModels[topList.first]})";
      onLog?.call(msg);
      
      if (topList.length > 1) {
        onLog?.call("   - Fallback: ${topList.skip(1).join(', ')}");
      }
      return topList;
    }
    throw Exception('找不到適用的 $taskName 模型');
  }
}
