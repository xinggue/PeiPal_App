import '../../../domain/models/template.dart';

/// 为当前批次要生成的槽位生成严格的 JSON Schema。
///
/// 供 OpenAI 兼容后端的 `response_format: {"type": "json_schema", "json_schema": ...}` 使用。
class OutputSchemaBuilder {
  /// 系统保留键：用于在生成文书的 JSON 中携带 AI 给用户的可选附言/核对提醒。
  /// 不属于模板槽位，不会写入文书正文或参与键盘输出。
  static const String aiFeedbackKey = '_ai_feedback';

  /// 默认的「AI 留言」撰写指引（可在会话设置中自由修改，不影响底层 JSON 协议外壳）。
  static const String defaultAiFeedbackPrompt =
      '1. 仅在确实发现重要情况时填写：如素材前后矛盾、关键信息缺失、OCR/ASR 疑似错漏、生成时的关键取舍或值得核对的专业提醒。用简明、自然的口吻写出（1~3 条短句即可）。\n'
      '2. 一切正常、无重要发现时必须直接输出空字符串 ""；严禁写寒暄、客套话（如“已为您生成完毕”“请查收”）或复述已填正文。';

  static Map<String, dynamic> build({
    required String stageTitle,
    required List<TemplateSlot> slots,
    bool includeAiFeedback = false,
  }) {
    final properties = <String, dynamic>{};
    final requiredKeys = <String>[];

    for (final slot in slots) {
      requiredKeys.add(slot.key);
      final desc = '${slot.label} (${_typeDesc(slot.type)})';

      if ((slot.type == SlotType.dropdown || slot.type == SlotType.typedChoice) &&
          slot.options != null &&
          slot.options!.isNotEmpty) {
        final cleanOptions = slot.options!
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList();
        // 允许空字符串（当素材不足或不需要填入时，模型不会被强制幻觉出某个选项）
        final enumList = ['', ...cleanOptions];
        properties[slot.key] = {
          'type': 'string',
          'description': desc,
          'enum': enumList,
        };
      } else {
        properties[slot.key] = {
          'type': 'string',
          'description': desc,
        };
      }
    }

    if (includeAiFeedback && !properties.containsKey(aiFeedbackKey)) {
      requiredKeys.add(aiFeedbackKey);
      properties[aiFeedbackKey] = {
        'type': 'string',
        'description':
            '给用户的简短 AI 留言（仅在发现素材矛盾、关键信息缺失、识别存疑、重要取舍或专业提醒时填写；无重要发现输出空字符串 ""，严禁客套话）',
      };
    }

    return {
      'name': 'clinical_record_batch',
      'strict': true,
      'schema': {
        'type': 'object',
        'properties': properties,
        'required': requiredKeys,
        'additionalProperties': false,
      },
    };
  }

  static String _typeDesc(SlotType t) => switch (t) {
        SlotType.text => '单行文本',
        SlotType.multiline => '多行详细文本',
        SlotType.dropdown => '单选',
        SlotType.checkbox => '多选，逗号分隔',
        SlotType.typedChoice => '选项键入',
        SlotType.date => '日期',
      };
}
