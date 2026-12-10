import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:peipal/data/services/api/extractor_config.dart';
import 'package:peipal/data/services/content_template_extractor.dart';
import 'package:peipal/domain/models/content_template.dart';
import 'package:peipal/domain/models/message.dart';
import 'package:peipal/domain/models/record_meta.dart';
import 'package:peipal/domain/models/template.dart';

void main() {
  final structure = Template(
    id: 'st_adm',
    name: '入院记录',
    slots: const [
      TemplateSlot(
        key: 'chief',
        label: '主诉',
        type: SlotType.text,
        required: true,
        order: 0,
      ),
      TemplateSlot(
        key: 'sex',
        label: '性别',
        type: SlotType.dropdown,
        options: ['男', '女'],
        defaultValue: '男',
        order: 1,
      ),
      TemplateSlot(
        key: 'diagnosis',
        label: '诊断',
        type: SlotType.multiline,
        catalogType: 'diagnosis',
        order: 2,
      ),
    ],
  );

  group('buildAssistantPrompt', () {
    test('includes full slot metadata, template name, and all filled canvas context even when focused on one slot', () {
      final p = ContentTemplateExtractor.buildAssistantPrompt(
        targetStructure: structure,
        templateName: '心内科常规',
        currentGlobalGuidance: '严谨简练',
        currentFields: {
          'chief': const TemplateSlotDraft(
            guidance: '20字以内',
            examples: ['胸痛3天。', '胸闷气短1周。'],
          ),
          'diagnosis': const TemplateSlotDraft(
            guidance: '参考 \uFFFC[CATALOG:diagnosis:心内科]\uFFFC',
          ),
        },
        userMessage: '帮我补全性别字段的要求',
        focusSlotKey: 'sex',
      );

      expect(p.system, contains('入院记录'));
      expect(p.system, contains('心内科常规'));
      expect(p.system, contains('必填'));
      expect(p.system, contains('默认值：男'));
      expect(p.system, contains('选项：男/女'));
      expect(p.system, contains('关联词库：diagnosis'));
      expect(p.system, contains('[本次仅允许修改此字段]'));
      expect(p.system, contains('[只读上下文]'));

      // Existing filled slots MUST remain visible in user prompt as context!
      expect(p.user, contains('胸痛3天。'));
      expect(p.user, contains('胸闷气短1周。'));
      // Outbound catalog mention uses clean [CATALOG:...] without raw \uFFFC
      expect(p.user, contains('[CATALOG:diagnosis:心内科]'));
      expect(p.user, isNot(contains('\uFFFC')));
    });

    test('serializes template reference, starred record, and review edit diff attachments', () {
      final otherSt = Template(
        id: 'st_other',
        name: '首次病程记录',
        slots: const [
          TemplateSlot(key: 'summary', label: '病例特点', type: SlotType.multiline),
        ],
      );
      final otherCt = ContentTemplate(
        structureTemplateId: otherSt.id,
        name: '首程模板',
        globalGuidance: '高度凝练',
        slots: {
          'summary': const SlotContent(
            examples: ['范例1', '范例2'],
            guidance: '分段归纳',
          ),
        },
      );

      final feedbackMsg = Message(
        patientId: 'p1',
        sender: MessageSender.system,
        type: MessageType.generatedRecord,
        templateId: structure.id,
        recordJson: jsonEncode({'chief': '胸痛3天。'}),
        recordMeta: RecordMeta(
          templateName: '入院记录',
          generatedAt: DateTime(2026, 12, 10),
          aiOriginalValues: const {'chief': '胸痛三天'},
        ),
      );

      final p = ContentTemplateExtractor.buildAssistantPrompt(
        targetStructure: structure,
        templateName: '心内科模板',
        currentGlobalGuidance: '',
        currentFields: const {},
        userMessage: '综合这些材料帮我生成',
        attachments: [
          TemplateRefAttachment(
            id: 't1',
            structure: otherSt,
            content: otherCt,
          ),
          ReviewFeedbackAttachment(
            id: 'f1',
            record: feedbackMsg,
            displayTitle: '改稿1',
          ),
        ],
      );

      expect(p.user, contains('content_template_reference'));
      expect(p.user, contains('范例1'));
      expect(p.user, contains('范例2'));
      expect(p.user, contains('review_edit_feedback'));
      expect(p.user, contains('胸痛三天'));
      expect(p.user, contains('胸痛3天。'));
    });
  });

  group('Catalog token normalization & preservation', () {
    test('normalizes bare [CATALOG:type:tag] back to canonical U+FFFC wrapped token', () {
      const bare = '诊断参考 [CATALOG:diagnosis:冠心病] 排序输出';
      final normalized = ContentTemplateExtractor.normalizeCatalogMentions(bare);
      expect(normalized, contains('\uFFFC[CATALOG:diagnosis:冠心病]\uFFFC'));
    });

    test('preserves existing catalog mentions if LLM drops them during update', () {
      const oldG = '必须包含标准诊断 \uFFFC[CATALOG:diagnosis:冠心病]\uFFFC';
      const newG = '按主次顺序排列诊断，不超过3条';
      final merged = ContentTemplateExtractor.preserveCatalogMentions(oldG, newG);
      expect(merged, contains('\uFFFC[CATALOG:diagnosis:冠心病]\uFFFC'));
      expect(merged, contains('按主次顺序排列诊断'));
    });
  });

  group('parseAssistantResponse', () {
    test('parses multi-example patch, conversational clarification, explicit clears, and restores U+FFFC tokens', () {
      final r = ContentTemplateExtractor.parseAssistantResponse(
        jsonEncode({
          'reply': '已更新主诉并清空性别范例。',
          'suggested_name': '冠心病入院',
          'global_guidance': '严谨简练',
          'fields': {
            'chief': {
              'guidance': '时间用阿拉伯数字',
              'examples': ['胸痛3天。', '胸闷1周。'],
            },
            'sex': {
              'guidance': ContentTemplateExtractor.clearSentinel,
              'examples': [],
            },
            'diagnosis': {
              'guidance': '参考 [CATALOG:diagnosis:心内科]',
            },
            'bogus_key': {
              'guidance': '应被过滤',
            },
          },
        }),
        structure.sortedSlots,
      );

      expect(r.reply, '已更新主诉并清空性别范例。');
      expect(r.suggestedName, '冠心病入院');
      expect(r.globalGuidance, '严谨简练');
      expect(r.fields.containsKey('bogus_key'), isFalse);

      expect(r.fields['chief']!.guidance, '时间用阿拉伯数字');
      expect(r.fields['chief']!.examples, ['胸痛3天。', '胸闷1周。']);

      expect(r.fields['sex']!.clearGuidance, isTrue);
      expect(r.fields['sex']!.clearExamples, isTrue);

      expect(
        r.fields['diagnosis']!.guidance,
        '参考 \uFFFC[CATALOG:diagnosis:心内科]\uFFFC',
      );
      expect(r.fields['diagnosis']!.hasExamplesChange, isFalse);
    });

    test('supports pure clarification turn with empty fields', () {
      final r = ContentTemplateExtractor.parseAssistantResponse(
        '{"reply":"现有范例中包含影像所见，是否一并删除？","fields":{}}',
        structure.sortedSlots,
      );
      expect(r.reply, contains('是否一并删除'));
      expect(r.hasEdits, isFalse);
      expect(r.isEmpty, isFalse);
    });

    test('throws FormatException when there is no JSON', () {
      expect(
        () => ContentTemplateExtractor.parseAssistantResponse(
          '抱歉我做不到',
          structure.sortedSlots,
        ),
        throwsFormatException,
      );
    });
  });

  group('extractStreamingReply & multi-turn full memory', () {
    test('incrementally decodes streaming JSON reply and detects fields section', () {
      final s1 = ContentTemplateExtractor.extractStreamingReply(
        '{"reply":"正在整理\\n第1',
      );
      expect(s1.reply, '正在整理\n第1');
      expect(s1.writingFields, isFalse);

      final s2 = ContentTemplateExtractor.extractStreamingReply(
        '{"reply":"已按\\"原样\\"归位。","fields":{"chief":{',
      );
      expect(s2.reply, '已按"原样"归位。');
      expect(s2.writingFields, isTrue);
    });

    test('buildUserTurnMemoryContent preserves full source template payload for later turns', () {
      final otherSt = Template(
        id: 'st_t2dm',
        name: 'T2DM 模板结构',
        slots: const [
          TemplateSlot(key: 'exam', label: '查体', type: SlotType.multiline),
        ],
      );
      final otherCt = ContentTemplate(
        structureTemplateId: otherSt.id,
        name: 'T2DM',
        slots: {
          'exam': const SlotContent(
            guidance: '必须逐字保留的原始查体要求',
            examples: ['必须逐字保留的原始查体范文'],
          ),
        },
      );

      final mem = ContentTemplateExtractor.buildUserTurnMemoryContent(
        targetStructure: structure,
        userMessage: '先参考这个模板',
        attachments: [
          TemplateRefAttachment(
            id: 't_t2dm',
            structure: otherSt,
            content: otherCt,
          ),
        ],
      );

      expect(mem, contains('必须逐字保留的原始查体要求'));
      expect(mem, contains('必须逐字保留的原始查体范文'));
      expect(mem, contains('T2DM'));
    });
  });

  group('ExtractorConfig defaults', () {
    test('default assistant prompt enforces copy fidelity and forbids fabricating examples while staying domain-agnostic', () {
      expect(
        ExtractorConfig.defaultAssistantPromptTemplate,
        contains('严禁凭空编造新范文'),
      );
      expect(
        ExtractorConfig.defaultAssistantPromptTemplate,
        contains('原样照抄'),
      );
      const forbidden = ['住院号', '阴性症状', '体征', '入院记录', '首次病程记录', '出院记录', '病种'];
      for (final term in forbidden) {
        expect(
          ExtractorConfig.defaultAssistantPromptTemplate,
          isNot(contains(term)),
        );
      }
    });

    test('fromJson preserves user-edited prompts and upgrades legacy unedited prompts', () {
      final custom = ExtractorConfig.fromJson({
        'assistant_prompt_template': '自定义提示词 {field_list}',
      });
      expect(custom.assistantPromptTemplate, '自定义提示词 {field_list}');

      final upgraded = ExtractorConfig.fromJson({});
      expect(
        upgraded.assistantPromptTemplate,
        ExtractorConfig.defaultAssistantPromptTemplate,
      );
    });
  });
}
