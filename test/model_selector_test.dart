import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/model_selector_service.dart';

Map<String, dynamic> _model(
  String name, {
  List<String> methods = const ['generateContent'],
}) {
  return {
    'name': name,
    'supportedGenerationMethods': methods,
  };
}

void main() {
  group('ModelSelectorService.resolveSemVerKey', () {
    test('resolves aliases, standard versions and excludes gemini-4-helium', () {
      expect(ModelSelectorService.resolveSemVerKey('gemini-helium'), 40005);
      expect(ModelSelectorService.resolveSemVerKey('models/gemini-helium-preview'), 40005);
      expect(ModelSelectorService.resolveSemVerKey('gemini-helium-lite'), 40005);
      expect(ModelSelectorService.resolveSemVerKey('gemini-4-hydrogen'), 40000);
      expect(ModelSelectorService.resolveSemVerKey('models/gemini-4-hydrogen-preview'), 40000);
      expect(ModelSelectorService.resolveSemVerKey('gemini-3.8-flash'), 30800);
      expect(ModelSelectorService.resolveSemVerKey('gemini-4.0.10-flash'), 40010);
      expect(ModelSelectorService.resolveSemVerKey('gemini-4.1.0-flash'), 40100);
      expect(ModelSelectorService.resolveSemVerKey('gemini-10-flash'), 100000);
      expect(ModelSelectorService.resolveSemVerKey('gemini-4-helium'), isNull);
      expect(ModelSelectorService.resolveSemVerKey('models/gemini-4-helium-preview'), isNull);
      expect(ModelSelectorService.resolveSemVerKey('gemini-flash-latest'), isNull);
    });
  });

  group('ModelSelectorService vision selection', () {
    test('prunes vision <3.0/latest/deprecated/GA-covered previews and orders >=2.5 TTS fallback descending', () {
      final rawModels = [
        _model('models/gemini-helium'),
        _model('models/gemini-4-hydrogen'),
        _model('models/gemini-3.8-flash'),
        _model('models/gemini-3.7-flash'),
        _model('models/gemini-3.7-flash-preview'),
        _model('models/gemini-3.6-flash'),
        _model('models/gemini-3.5-flash'),
        _model('models/gemini-3-flash-preview'),
        _model('models/gemini-2.5-flash'),
        _model('models/gemini-flash-latest'),
        _model('models/gemini-3.5-flash-lite'),
        _model('models/gemini-3.1-flash-lite'),
        _model('models/gemini-3.1-flash-lite-preview'),
        _model('models/gemini-2.5-flash-lite'),
        _model('models/gemini-flash-lite-latest'),
        _model('models/gemini-4-helium'),
        _model('models/gemini-3.8-flash-tts'),
        _model('models/gemini-3.8-flash-lite-tts'),
        _model('models/gemini-3.1-flash-tts-preview'),
        _model('models/gemini-2.5-flash-preview-tts'),
        _model('models/gemini-2.5-flash-tts'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(rawModels, validKeyCount: 1);
      final speed = ModelSelectorService.selectSpeedModel(rawModels, validKeyCount: 1);
      final tts = ModelSelectorService.selectTtsModel(rawModels);

      expect(layout, [
        'gemini-helium',
        'gemini-4-hydrogen',
        'gemini-3.8-flash',
        'gemini-3.6-flash',
        'gemini-3-flash-preview',
      ]);
      expect(speed, [
        'gemini-3.5-flash-lite',
        'gemini-3.1-flash-lite',
      ]);
      expect(tts, [
        'gemini-3.8-flash-tts',
        'gemini-3.8-flash-lite-tts',
        'gemini-3.1-flash-tts-preview',
        'gemini-2.5-flash-tts',
        'gemini-2.5-flash-preview-tts',
      ]);
    });

    test('includes gemini-helium and gemini-4-hydrogen, filters GA-covered previews and excludes gemini-4-helium', () {
      final models = [
        _model('models/gemini-helium'),
        _model('models/gemini-helium-preview'),
        _model('models/gemini-helium-lite'),
        _model('models/gemini-4-helium'),
        _model('models/gemini-4-helium-preview'),
        _model('models/gemini-4-hydrogen'),
        _model('models/gemini-4-hydrogen-preview'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(models, validKeyCount: 1);

      expect(layout, ['gemini-helium', 'gemini-4-hydrogen']);
      expect(layout, isNot(contains('gemini-helium-preview')));
      expect(layout, isNot(contains('gemini-4-hydrogen-preview')));
      expect(layout, isNot(contains('gemini-helium-lite')));
      expect(layout, isNot(contains('gemini-4-helium')));
      expect(layout, isNot(contains('gemini-4-helium-preview')));
    });

    test('keeps preview when no GA exists and falls back to lite in layout only when no standard flash exists', () {
      final liteOnlyModels = [
        _model('models/gemini-3.5-flash-lite'),
        _model('models/gemini-helium-lite'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(liteOnlyModels, validKeyCount: 1);
      expect(layout, ['gemini-helium-lite', 'gemini-3.5-flash-lite']);

      final noGaPreview = [
        _model('models/gemini-4-hydrogen-preview'),
      ];
      expect(
        ModelSelectorService.selectLayoutModel(noGaPreview, validKeyCount: 1),
        ['gemini-4-hydrogen-preview'],
      );
    });

    test('orders 4.1.0 above 4.0.10 and 4.0.2-preview above 4.0.0 without overflow', () {
      final models = [
        _model('models/gemini-4.0.0-flash'),
        _model('models/gemini-4.0.2-flash-preview'),
        _model('models/gemini-4.0.10-flash'),
        _model('models/gemini-4.0.11-flash'),
        _model('models/gemini-4.1.0-flash'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(models, validKeyCount: 1);

      expect(layout, [
        'gemini-4.1.0-flash',
        'gemini-4.0.11-flash',
        'gemini-4.0.10-flash',
        'gemini-4.0.2-flash-preview',
        'gemini-4.0.0-flash',
      ]);
    });

    test('keeps gemini-10-flash while dropping 1.5, 2.0 and 2.5', () {
      final models = [
        _model('models/gemini-1.5-flash'),
        _model('models/gemini-2.0-flash'),
        _model('models/gemini-2-flash'),
        _model('models/gemini-2.5-flash'),
        _model('models/gemini-10-flash'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(models, validKeyCount: 1);

      expect(layout, ['gemini-10-flash']);
    });

    test('Speed strictly limits to flash-lite when available and falls back to standard flash only if none exist', () {
      final mixed = [
        _model('models/gemini-10-flash'),
        _model('models/gemini-4.0.5-flash'),
        _model('models/gemini-3.6-flash'),
        _model('models/gemini-3.5-flash-lite'),
        _model('models/gemini-helium-lite'),
      ];

      expect(
        ModelSelectorService.selectSpeedModel(mixed, validKeyCount: 1),
        ['gemini-helium-lite', 'gemini-3.5-flash-lite'],
      );

      final standardOnly = [
        _model('models/gemini-3.8-flash'),
        _model('models/gemini-3.6-flash'),
      ];
      expect(
        ModelSelectorService.selectSpeedModel(standardOnly, validKeyCount: 1),
        ['gemini-3.8-flash', 'gemini-3.6-flash'],
      );
    });
  });

  group('ModelSelectorService.selectTtsModel', () {
    test('keeps 3.8, 3.1 and 2.5 TTS ordered descending (non-lite > lite, GA > preview) while dropping pro and <2.5', () {
      final models = [
        _model('models/gemini-3.10-flash-tts'),
        _model('models/gemini-3.8-flash-tts'),
        _model('models/gemini-3.8-flash-tts-preview'),
        _model('models/gemini-3.8-flash-lite-tts'),
        _model('models/gemini-3.1-flash-tts-preview'),
        _model('models/gemini-3.8-pro-tts'),
        _model('models/gemini-2.5-flash-tts'),
        _model('models/gemini-2.5-flash-preview-tts'),
        _model('models/gemini-2.0-flash-tts'),
        _model('models/gemini-1.5-flash-tts'),
        _model('models/gemini-4.0-flash-tts', methods: const ['countTokens']),
      ];

      expect(ModelSelectorService.selectTtsModel(models), [
        'gemini-3.10-flash-tts',
        'gemini-3.8-flash-tts',
        'gemini-3.8-flash-lite-tts',
        'gemini-3.1-flash-tts-preview',
        'gemini-2.5-flash-tts',
        'gemini-2.5-flash-preview-tts',
      ]);
    });
  });
}
