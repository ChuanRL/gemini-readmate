class ModelSelectorService {
  static const List<String> _visionBlacklist = [
    'tts', 'image', 'transcribe', 'audio', 'customtools', 'omni', 'embed', 
    'veo', 'thinking', 'robotics', 'lyria', 'deep-research', 'gemma',
    'pro', 'antigravity', 'computer'
  ];

  /// 僅供模型篩選與評分計算使用的虛擬別名對照（不更動 Log 顯示與實際 API 呼叫名稱）：
  /// - `gemini-helium` / `gemini-helium-*` → 替換前綴為 `gemini-4.0.5-flash`（保留後綴）
  /// - `gemini-4-hydrogen` / `gemini-4-hydrogen-*` → 替換前綴為 `gemini-4.0.0-flash`（保留後綴）
  /// 註：`gemini-4-helium` / `gemini-4-helium-*` 與 `gemini-helium` 共用後端與配額，明確維持排除。
  static String _toVirtualName(String lowerName) {
    final trimmed = lowerName.trim();
    final bare = trimmed.startsWith('models/') ? trimmed.substring('models/'.length) : trimmed;
    if (bare == 'gemini-4-helium' || bare.startsWith('gemini-4-helium-')) {
      return bare;
    }
    if (bare == 'gemini-helium' || bare.startsWith('gemini-helium-')) {
      return 'gemini-4.0.5-flash${bare.substring('gemini-helium'.length)}';
    }
    if (bare == 'gemini-4-hydrogen' || bare.startsWith('gemini-4-hydrogen-')) {
      return 'gemini-4.0.0-flash${bare.substring('gemini-4-hydrogen'.length)}';
    }
    return bare;
  }

  /// 三段式版號解析，避免 4.0.5 / 4.05 / 4.1 / 4.5 混淆
  static ({int major, int minor, int patch}) _extractSemVer(String modelName) {
    final regExp = RegExp(r'gemini-(\d+)(?:\.(\d+))?(?:\.(\d+))?');
    final match = regExp.firstMatch(modelName.toLowerCase());
    if (match != null) {
      return (
        major: int.tryParse(match.group(1) ?? '0') ?? 0,
        minor: int.tryParse(match.group(2) ?? '0') ?? 0,
        patch: int.tryParse(match.group(3) ?? '0') ?? 0,
      );
    }
    return (major: 0, minor: 0, patch: 0);
  }

  static int _semVerKey(({int major, int minor, int patch}) v) {
    return v.major * 10000 + v.minor * 100 + v.patch;
  }

  /// 單一事實來源：解析模型名稱對應的三段式 SemVer 整數鍵（major * 10000 + minor * 100 + patch）。
  /// - `gemini-helium` / `gemini-helium-*` → 40005
  /// - `gemini-4-hydrogen` / `gemini-4-hydrogen-*` → 40000
  /// - `gemini-4-helium` / `gemini-4-helium-*` 與無版號模型 → null
  static int? resolveSemVerKey(String modelName) {
    final lower = modelName.toLowerCase().trim();
    final bare = lower.startsWith('models/') ? lower.substring('models/'.length) : lower;
    if (bare == 'gemini-4-helium' || bare.startsWith('gemini-4-helium-')) {
      return null;
    }
    final virtualName = _toVirtualName(bare);
    final v = _extractSemVer(virtualName);
    if (v.major == 0 && v.minor == 0 && v.patch == 0) {
      return null;
    }
    return _semVerKey(v);
  }

  /// 淘汰 1.x 與 2.0（含無小版號的 gemini-2-*），保留 2.5、10+ 與無版號別名
  static bool _isDeprecatedVersion(({int major, int minor, int patch}) v) {
    return v.major == 1 || (v.major == 2 && v.minor == 0);
  }

  static bool _isVisionModel(Map<String, dynamic> modelJson, int validKeyCount) {
    final String name = _toVirtualName((modelJson['name'] ?? '').toString().toLowerCase());
    final List methods = modelJson['supportedGenerationMethods'] ?? [];

    if (!methods.contains('generateContent')) return false;
    
    for (var badWord in _visionBlacklist) {
      if (name.contains(badWord)) return false;
    }

    // 根據 2026 年最新配額，gemini-1.x 與 gemini-2.0 的免費額度已被清零，改以 SemVer 精準剔除以免誤殺 gemini-10
    if (_isDeprecatedVersion(_extractSemVer(name))) {
      return false;
    }

    // 視覺模型只收錄含 flash（含 flash-lite）的模型
    // （gemini-helium 已於 _toVirtualName 視為 gemini-4.0.5-flash，gemini-4-hydrogen 視為 gemini-4.0.0-flash）
    if (!name.contains('flash')) {
      return false;
    }
    
    return true;
  }

  /// 判斷是否為標準 Flash 層級模型（排除 Lite）
  static bool _isFlashNonLite(String virtualLowerName) {
    return virtualLowerName.contains('flash') && !virtualLowerName.contains('lite');
  }

  /// 取出最新兩代 flash 版本號 (排除 lite)，以三段式整數鍵比較
  static List<int> _getTopTwoFlashVersions(List<dynamic> models, int validKeyCount) {
    Set<int> flashVersions = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        String name = _toVirtualName((m['name'] ?? '').toString().toLowerCase());
        if (_isFlashNonLite(name)) {
          flashVersions.add(_semVerKey(_extractSemVer(name)));
        }
      }
    }
    List<int> sorted = flashVersions.toList()..sort((a, b) => b.compareTo(a));
    if (sorted.length > 2) {
      return sorted.sublist(0, 2);
    }
    return sorted;
  }

  /// 第一階段與第三階段：要求速度 (偏好 flash-lite)
  static double _calculateSpeedScore(Map<String, dynamic> modelJson, List<int> topTwoFlashVersions) {
    final String name = _toVirtualName((modelJson['name'] ?? '').toString().toLowerCase());
    
    final v = _extractSemVer(name);
    final int vKey = _semVerKey(v);
    
    double score = v.major * 10000000.0 + v.minor * 10000.0 + v.patch * 10.0;
    
    if (name.contains('lite')) {
      score += 5000000.0;
    } else if (_isFlashNonLite(name)) {
      score += 3000000.0;
    }
    
    if (name.contains('preview') || name.contains('experimental')) {
      score -= 1.0;
    }

    if (topTwoFlashVersions.contains(vKey) && !name.contains('lite')) {
      score -= 1000000000.0;
    }

    return score;
  }

  /// 第二階段：要求高品質空間理解 (偏好 flash 以上)
  static double _calculateLayoutScore(Map<String, dynamic> modelJson, List<int> topTwoFlashVersions) {
    final String name = _toVirtualName((modelJson['name'] ?? '').toString().toLowerCase());
    
    final v = _extractSemVer(name);
    
    double score = v.major * 10000000.0 + v.minor * 10000.0 + v.patch * 10.0;
    
    if (_isFlashNonLite(name)) {
      score += 5000000.0;
    } else if (name.contains('lite')) {
      score += 1000000.0; // lite penalty for layout
    }

    if (name.contains('preview') || name.contains('experimental')) {
      score -= 1.0;
    }
    
    return score;
  }

  static List<String> selectSpeedModel(List<dynamic> models, {required int validKeyCount, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    List<int> topTwo = _getTopTwoFlashVersions(models, validKeyCount);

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

    List<int> topTwo = _getTopTwoFlashVersions(models, validKeyCount);

    Map<String, double> standardFlashModels = {};
    Map<String, double> liteFallbackModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        final String virtualName = _toVirtualName(name.toLowerCase());
        final double score = _calculateLayoutScore(m, topTwo);
        if (_isFlashNonLite(virtualName)) {
          standardFlashModels[name] = score;
        } else {
          liteFallbackModels[name] = score;
        }
      }
    }

    // 優先僅回傳標準 Flash（避免 Key 1 Flash 額滿後退化用同 Key Lite 而錯過 Key 2 標準 Flash）
    final chosen = standardFlashModels.isNotEmpty ? standardFlashModels : liteFallbackModels;
    return _sortAndLog(chosen, 'Layout (flash)', onLog);
  }

  static List<String> selectTtsModel(List<dynamic> models, {void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    Map<String, double> scoredModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      final List methods = m['supportedGenerationMethods'] ?? [];
      if (!methods.contains('generateContent')) continue;

      final String name = (m['name'] ?? '').toString().toLowerCase();
      
      // 純淨過濾：必須包含 tts，排除 pro
      if (!name.contains('tts')) continue;
      if (name.contains('pro')) continue;

      final modelName = name.replaceFirst('models/', '');
      final v = _extractSemVer(modelName);
      if (_isDeprecatedVersion(v)) continue;

      final int? vKey = resolveSemVerKey(modelName);
      if (vKey == null) continue;

      double score = vKey * 10.0;
      if (name.contains('preview') || name.contains('experimental')) {
        score -= 1.0;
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
