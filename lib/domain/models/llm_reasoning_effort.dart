/// Only expose effort levels documented for these provider/model pairs.
class LlmReasoningEffort {
  static const labels = {
    '': '服务商默认',
    'none': '关闭',
    'low': '低',
    'high': '高（默认）',
    'max': '最高',
  };

  /// 用于生成向导第 3 步选项与总览的紧凑标签。
  static const shortLabels = {
    '': '服务商默认',
    'none': '关闭',
    'low': '低',
    'high': '高',
    'max': '最高',
  };

  static String shortLabel(String value) =>
      shortLabels[value] ?? (value.isEmpty ? '服务商默认' : value);

  /// 用于快捷胶囊与历史标题的超短标签（如：推理高 / 推理最高 / 推理默认）。
  static String presetBadgeLabel(String value) => switch (value) {
        '' => '推理默认',
        'none' => '推理关闭',
        'low' => '推理低',
        'high' => '推理高',
        'max' => '推理最高',
        _ => '推理$value',
      };

  static List<String> options(String providerId, String model) {
    final name = model.trim().toLowerCase();
    if (providerId == 'deepseek' &&
        (name == 'deepseek-flash' || name == 'deepseek-v4-pro')) {
      return const ['', 'none', 'low', 'high', 'max'];
    }
    if (providerId == 'zhipu') {
      if (name == 'glm-5.3' || name.startsWith('glm-5.3-')) {
        return const ['', 'low', 'high', 'max'];
      }
      if (name == 'glm-5.2' || name.startsWith('glm-5.2-')) {
        return const ['', 'none', 'low', 'high', 'max'];
      }
    }
    return const [];
  }

  static String resolve(String providerId, String model, String? value) {
    final supported = options(providerId, model);
    if (value == null) return supported.contains('high') ? 'high' : '';
    return supported.contains(value) ? value : '';
  }
}
