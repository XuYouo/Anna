import 'package:flutter_test/flutter_test.dart';
import 'package:ui/services/scene_model_config_service.dart';

void main() {
  test('scene model binding parses BYOK profile and model', () {
    final binding = SceneModelBindingEntry.fromMap(const {
      'sceneId': 'scene.dispatch.model',
      'providerProfileId': 'provider-1',
      'modelId': 'deepseek-chat',
    });

    expect(binding.sceneId, 'scene.dispatch.model');
    expect(binding.providerProfileId, 'provider-1');
    expect(binding.modelId, 'deepseek-chat');
  });

  test('scene model binding defaults missing fields to empty strings', () {
    expect(SceneModelBindingEntry.fromMap(null).sceneId, isEmpty);
    expect(
      SceneModelBindingEntry.fromMap(const {}).providerProfileId,
      isEmpty,
    );
    expect(SceneModelBindingEntry.fromMap(const {}).modelId, isEmpty);
  });
}
