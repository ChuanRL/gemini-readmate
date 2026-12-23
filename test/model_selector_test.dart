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
    test('includes gemini-helium variants, excludes gemini-4-helium, and excludes lite when standard flash exists', () {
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

      expect(layout, containsAll([
        'gemini-helium',
        'gemini-helium-preview',
        'gemini-4-hydrogen',
        'gemini-4-hydrogen-preview',
      ]));
      expect(layout, isNot(contains('gemini-helium-lite')));
      expect(layout, isNot(contains('gemini-4-helium')));
      expect(layout, isNot(contains('gemini-4-helium-preview')));

      expect(layout.indexOf('gemini-helium'), lessThan(layout.indexOf('gemini-helium-preview')));
      expect(layout.indexOf('gemini-helium-preview'), lessThan(layout.indexOf('gemini-4-hydrogen')));
      expect(layout.indexOf('gemini-4-hydrogen'), lessThan(layout.indexOf('gemini-4-hydrogen-preview')));
    });

    test('falls back to lite flash in selectLayoutModel only when no standard flash exists', () {
      final liteOnlyModels = [
        _model('models/gemini-3.5-flash-lite'),
        _model('models/gemini-helium-lite'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(liteOnlyModels, validKeyCount: 1);

      expect(layout, ['gemini-helium-lite', 'gemini-3.5-flash-lite']);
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

    test('keeps gemini-10-flash and gemini-2.5-flash while dropping 1.5 and 2.0', () {
      final models = [
        _model('models/gemini-1.5-flash'),
        _model('models/gemini-2.0-flash'),
        _model('models/gemini-2-flash'),
        _model('models/gemini-2.5-flash'),
        _model('models/gemini-10-flash'),
      ];

      final layout = ModelSelectorService.selectLayoutModel(models, validKeyCount: 1);

      expect(layout, ['gemini-10-flash', 'gemini-2.5-flash']);
    });

    test('Speed prefers flash-lite and demotes top two non-lite flash versions including 10.x', () {
      final models = [
        _model('models/gemini-10-flash'),
        _model('models/gemini-4.0.5-flash'),
        _model('models/gemini-3.6-flash'),
        _model('models/gemini-3.5-flash-lite'),
        _model('models/gemini-helium-lite'),
      ];

      final speed = ModelSelectorService.selectSpeedModel(models, validKeyCount: 1);

      expect(speed.first, 'gemini-helium-lite');
      expect(speed.indexOf('gemini-3.5-flash-lite'), lessThan(speed.indexOf('gemini-3.6-flash')));
      expect(speed.indexOf('gemini-3.6-flash'), lessThan(speed.indexOf('gemini-10-flash')));
      expect(speed.indexOf('gemini-3.6-flash'), lessThan(speed.indexOf('gemini-4.0.5-flash')));
    });
  });

  group('ModelSelectorService.selectTtsModel', () {
    test('uses 3-part SemVer ordering and filters pro, legacy and non-generateContent models', () {
      final models = [
        _model('models/gemini-3.10-flash-tts'),
        _model('models/gemini-3.8-flash-tts'),
        _model('models/gemini-3.1-flash-tts-preview'),
        _model('models/gemini-3.8-pro-tts'),
        _model('models/gemini-2.5-flash-tts'),
        _model('models/gemini-2.0-flash-tts'),
        _model('models/gemini-1.5-flash-tts'),
        _model('models/gemini-4.0-flash-tts', methods: const ['countTokens']),
      ];

      final tts = ModelSelectorService.selectTtsModel(models);

      expect(tts, [
        'gemini-3.10-flash-tts',
        'gemini-3.8-flash-tts',
        'gemini-3.1-flash-tts-preview',
        'gemini-2.5-flash-tts',
      ]);
    });
  });
}
