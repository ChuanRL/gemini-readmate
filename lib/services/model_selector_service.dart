class ModelSelectorService {
  static const List<String> _visionBlacklist = [
    'tts', 'image', 'transcribe', 'audio', 'customtools', 'omni', 'embed',
    'veo', 'thinking', 'robotics', 'lyria', 'deep-research', 'gemma',
    'pro', 'antigravity', 'computer', 'latest'
  ];

  /// 已棄用且官方透明路由至他款模型的精確基礎名（避免重複排隊與重複計費）。
  /// 註：比對時採精確名稱匹配（絕不誤傷 gemini-3.5-flash-lite）。
  static const Set<String> _deprecatedRoutedModels = {
    'gemini-3.7-flash',
    'gemini-3.5-flash',
  };

  static final RegExp _previewSuffixPattern = RegExp(
    r'-(?:preview|experimental)(?:-\d{2}-\d{2,4})?$',
  );

  static String _stripModelsPrefix(String lowerName) {
    final trimmed = lowerName.trim();
    return trimmed.startsWith('models/')
        ? trimmed.substring('models/'.length)
        : trimmed;
  }

  static String _stripPreviewSuffix(String bareLowerName) {
    return bareLowerName.replaceFirst(_previewSuffixPattern, '');
  }

  static bool _isDeprecatedRoutedModel(String bareLowerName) {
    final baseName = _stripPreviewSuffix(bareLowerName);
    return _deprecatedRoutedModels.contains(baseName);
  }

  /// 若候選清單已存在對應正式版（GA），自動過濾同款 -preview / -experimental 變體；
  /// 尚無正式版者（例如 gemini-3-flash-preview）則完整保留。
  static Map<String, double> _filterPreviewsCoveredByGa(
    Map<String, double> scoredModels,
  ) {
    final lowerSet = scoredModels.keys.map((k) => k.toLowerCase()).toSet();
    final filtered = <String, double>{};
    scoredModels.forEach((name, score) {
      final lower = name.toLowerCase();
      final stripped = _stripPreviewSuffix(lower);
      if (stripped != lower && lowerSet.contains(stripped)) {
        return;
      }
      filtered[name] = score;
    });
    return filtered;
  }

  /// 僅供模型篩選與評分計算使用的虛擬別名對照（不更動 Log 顯示與實際 API 呼叫名稱）：
  /// - `gemini-helium` / `gemini-helium-*` → 替換前綴為 `gemini-4.0.5-flash`（保留後綴）
  /// - `gemini-4-hydrogen` / `gemini-4-hydrogen-*` → 替換前綴為 `gemini-4.0.0-flash`（保留後綴）
  /// 註：`gemini-4-helium` / `gemini-4-helium-*` 與 `gemini-helium` 共用後端與配額，明確維持排除。
  static String _toVirtualName(String lowerName) {
    final bare = _stripModelsPrefix(lowerName);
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
    final bare = _stripModelsPrefix(modelName.toLowerCase());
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

  /// 淘汰視覺模型 < 3.0 舊世代（含 1.x / 2.0 / 2.5）
  static bool _isDeprecatedVersion(({int major, int minor, int patch}) v) {
    return v.major < 3;
  }

  /// TTS 專用下限：保留 >= 2.5（含 3.1 / 2.5 作備援排於 3.8 之後），僅淘汰 < 2.5
  static bool _isDeprecatedTtsVersion(({int major, int minor, int patch}) v) {
    return v.major < 2 || (v.major == 2 && v.minor < 5);
  }

  static bool _isVisionModel(Map<String, dynamic> modelJson, int validKeyCount) {
    final String rawBare = _stripModelsPrefix((modelJson['name'] ?? '').toString().toLowerCase());
    final List methods = modelJson['supportedGenerationMethods'] ?? [];

    if (!methods.contains('generateContent')) return false;
    if (_isDeprecatedRoutedModel(rawBare)) return false;

    final String name = _toVirtualName(rawBare);
    for (var badWord in _visionBlacklist) {
      if (name.contains(badWord)) return false;
    }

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

  /// 第一階段與第三階段：要求速度與低成本 (純 SemVer 偏好 flash-lite)
  static double _calculateSpeedScore(Map<String, dynamic> modelJson) {
    final String name = _toVirtualName((modelJson['name'] ?? '').toString().toLowerCase());
    final v = _extractSemVer(name);

    double score = v.major * 10000000.0 + v.minor * 10000.0 + v.patch * 10.0;

    if (name.contains('lite')) {
      score += 5000000.0;
    } else if (_isFlashNonLite(name)) {
      score += 3000000.0;
    }

    if (name.contains('preview') || name.contains('experimental')) {
      score -= 1.0;
    }

    return score;
  }

  /// 第二階段：要求高品質空間理解 (偏好標準 flash 以上)
  static double _calculateLayoutScore(Map<String, dynamic> modelJson) {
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

    Map<String, double> liteModels = {};
    Map<String, double> standardFallbackModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        final String virtualName = _toVirtualName(name.toLowerCase());
        final double score = _calculateSpeedScore(m);
        if (virtualName.contains('lite')) {
          liteModels[name] = score;
        } else {
          standardFallbackModels[name] = score;
        }
      }
    }

    // 嚴格限 Lite（僅在全清單無任何 Lite 模型時才退回標準 Flash），徹底隔離 OCR 與 Layout 額度桶
    final chosen = _filterPreviewsCoveredByGa(
      liteModels.isNotEmpty ? liteModels : standardFallbackModels,
    );
    return _sortAndLog(chosen, 'Speed (flash-lite)', onLog);
  }

  static List<String> selectLayoutModel(List<dynamic> models, {required int validKeyCount, void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    Map<String, double> standardFlashModels = {};
    Map<String, double> liteFallbackModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      if (_isVisionModel(m, validKeyCount)) {
        final String name = (m['name'] ?? '').toString().replaceFirst('models/', '');
        final String virtualName = _toVirtualName(name.toLowerCase());
        final double score = _calculateLayoutScore(m);
        if (_isFlashNonLite(virtualName)) {
          standardFlashModels[name] = score;
        } else {
          liteFallbackModels[name] = score;
        }
      }
    }

    // 優先僅回傳標準 Flash（避免 Key 1 Flash 額滿後退化用同 Key Lite 而錯過 Key 2 標準 Flash）
    final chosen = _filterPreviewsCoveredByGa(
      standardFlashModels.isNotEmpty ? standardFlashModels : liteFallbackModels,
    );
    return _sortAndLog(chosen, 'Layout (flash)', onLog);
  }

  static List<String> selectTtsModel(List<dynamic> models, {void Function(String)? onLog}) {
    if (models.isEmpty) throw Exception('No models available');

    Map<String, double> ttsModels = {};
    for (var m in models) {
      if (m is! Map<String, dynamic>) continue;
      final List methods = m['supportedGenerationMethods'] ?? [];
      if (!methods.contains('generateContent')) continue;

      final String name = (m['name'] ?? '').toString().toLowerCase();

      // 純淨過濾：必須包含 tts，排除 pro
      if (!name.contains('tts')) continue;
      if (name.contains('pro')) continue;

      final modelName = _stripModelsPrefix(name);
      final v = _extractSemVer(modelName);
      if (_isDeprecatedTtsVersion(v)) continue;

      final int? vKey = resolveSemVerKey(modelName);
      if (vKey == null) continue;

      // 依版號降序排序：同版 non-lite > lite，GA > preview/experimental
      double score = vKey * 10.0;
      if (!modelName.contains('lite')) {
        score += 0.2;
      }
      if (name.contains('preview') || name.contains('experimental')) {
        score -= 0.5;
      }

      ttsModels[modelName] = score;
    }

    // 合併現代（>= 3.8）與備援（2.5–3.7）池，嚴格依版號由高到低排列
    final chosen = _filterPreviewsCoveredByGa(ttsModels);
    return _sortAndLog(chosen, 'TTS', onLog);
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
