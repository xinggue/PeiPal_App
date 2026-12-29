import 'package:intl/intl.dart';

import '../../../domain/generation/generation_plan.dart';
import '../../../domain/generation/standard_catalog.dart';
import '../../../domain/models/catalog_mention.dart';
import '../../../domain/models/message.dart';
import '../../../domain/models/patient.dart';
import '../../../domain/models/template.dart';
import '../api/llm_prompt_config.dart';
import '../privacy/local_ner_engine.dart';
import '../privacy/privacy_redactor.dart';
import '../processing_service.dart';
import 'output_schema_builder.dart';

class _TimelineEntry {
  final DateTime timestamp;
  final int orderRank;
  final bool isAiFeedback;
  final String label;
  final String rawText;
  final String? title;

  const _TimelineEntry({
    required this.timestamp,
    required this.orderRank,
    required this.isAiFeedback,
    required this.label,
    required this.rawText,
    this.title,
  });
}

class CompiledBatchPrompt {
  final String systemPrompt;
  final String userPrompt;

  const CompiledBatchPrompt({
    required this.systemPrompt,
    required this.userPrompt,
  });
}

class StagePromptCompiler {
  static final _dateFormat = DateFormat('yyyy-MM-dd HH:mm');

  /// Extracts all outbound text fragments from [plan] for pre-building a
  /// deterministic session-scoped [PrivacyRedactionSession].
  static List<String> _collectCorpusTexts(GenerationPlan plan) {
    final texts = <String>[];
    if (plan.patient.notes != null && plan.patient.notes!.trim().isNotEmpty) {
      texts.add(plan.patient.notes!);
    }
    for (final e in plan.patient.extraData.entries) {
      final val = e.value?.toString().trim() ?? '';
      if (val.isNotEmpty) texts.add(val);
    }
    for (final m in plan.historicalRecords) {
      final json = m.recordJson;
      if (json != null && json.trim().isNotEmpty) {
        texts.add(json);
      }
      final feedback = m.recordMeta?.aiFeedback?.trim() ?? '';
      if (feedback.isNotEmpty) {
        texts.add(feedback);
      }
    }
    for (final m in plan.rawChatStream) {
      final textContent = m.content?.trim() ?? '';
      final asrContent = ProcessingService.isFailureText(m.transcribedText)
          ? ''
          : (m.transcribedText?.trim() ?? '');
      final ocrContent = m.type == MessageType.document
          ? m.usableDocumentText
          : ProcessingService.isFailureText(m.extractedText)
              ? ''
              : (m.extractedText?.trim() ?? '');

      if (ocrContent.isNotEmpty) {
        if (m.type == MessageType.photo &&
            textContent.isNotEmpty &&
            textContent != ocrContent) {
          texts.add(textContent);
        }
        texts.add(ocrContent);
      } else if (asrContent.isNotEmpty) {
        texts.add(asrContent);
      } else if (textContent.isNotEmpty && m.type != MessageType.document) {
        texts.add(textContent);
      }
    }
    if (plan.extraInstructions != null &&
        plan.extraInstructions!.trim().isNotEmpty) {
      texts.add(plan.extraInstructions!.trim());
    }
    return texts;
  }

  /// Prepares a session-scoped redaction table (including on-device NER if
  /// enabled) once before multi-stage compilation so prefix caches remain stable.
  static Future<PrivacyRedactionSession> prepareRedactionSession(
    GenerationPlan plan, {
    PrivacyNerEngine? nerEngine,
  }) async {
    if (plan.redactionSession != null) return plan.redactionSession!;
    if (!plan.privacyConfig.isEnabled) {
      return PrivacyRedactionSession.passthrough();
    }
    return PrivacyRedactor.prepareSession(
      config: plan.privacyConfig,
      knownNames: [plan.patient.name],
      knownIds: [
        if (plan.patient.medicalRecordNumber != null &&
            plan.patient.medicalRecordNumber!.trim().isNotEmpty)
          plan.patient.medicalRecordNumber!,
      ],
      corpusTexts: _collectCorpusTexts(plan),
      nerEngine: nerEngine,
    );
  }

  static PrivacyRedactionSession _resolveSyncRedactionSession(
    GenerationPlan plan,
    PrivacyRedactionSession? override,
  ) {
    final existing = override ?? plan.redactionSession;
    if (existing != null) return existing;
    if (!plan.privacyConfig.isEnabled) {
      return PrivacyRedactionSession.passthrough();
    }
    return PrivacyRedactor.prepareSyncRulesOnly(
      config: plan.privacyConfig,
      knownNames: [plan.patient.name],
      knownIds: [
        if (plan.patient.medicalRecordNumber != null &&
            plan.patient.medicalRecordNumber!.trim().isNotEmpty)
          plan.patient.medicalRecordNumber!,
      ],
      corpusTexts: _collectCorpusTexts(plan),
    );
  }

  static List<_TimelineEntry> _collectTimelineEntries(GenerationPlan plan) {
    final entries = <_TimelineEntry>[];

    for (final m in plan.rawChatStream) {
      final senderLabel =
          m.sender == MessageSender.user ? '用户消息' : '系统消息';

      final textContent = m.content?.trim() ?? '';
      // 识别失败的占位文本不是素材，直接丢弃
      final asrContent = ProcessingService.isFailureText(m.transcribedText)
          ? ''
          : (m.transcribedText?.trim() ?? '');
      final ocrContent = m.type == MessageType.document
          ? m.usableDocumentText
          : ProcessingService.isFailureText(m.extractedText)
              ? ''
              : (m.extractedText?.trim() ?? '');

      if (ocrContent.isNotEmpty) {
        final typeLabel = m.type == MessageType.document ? '文档提取' : '图片OCR';
        final photoTitle = (m.type == MessageType.photo &&
                textContent.isNotEmpty &&
                textContent != ocrContent)
            ? textContent
            : null;
        entries.add(_TimelineEntry(
          timestamp: m.createdAt,
          orderRank: 0,
          isAiFeedback: false,
          label: '[用户消息][$typeLabel]',
          rawText: ocrContent,
          title: photoTitle,
        ));
      } else if (asrContent.isNotEmpty) {
        entries.add(_TimelineEntry(
          timestamp: m.createdAt,
          orderRank: 0,
          isAiFeedback: false,
          label: '[用户消息][语音转写]',
          rawText: asrContent,
        ));
      } else if (textContent.isNotEmpty && m.type != MessageType.document) {
        entries.add(_TimelineEntry(
          timestamp: m.createdAt,
          orderRank: 0,
          isAiFeedback: false,
          label: '[$senderLabel][文字]',
          rawText: textContent,
        ));
      }
    }

    // 将历史文书附带的 AI 附言按时间线混排进聊天流，方便大模型自然承接用户的后续回复。
    // 在「仅增量素材」模式下，仅带入紧邻新素材前的最后一份历史文书附言。
    final feedbackSourceRecords = plan.allMaterials
        ? plan.historicalRecords
        : (plan.historicalRecords.isNotEmpty
            ? [plan.historicalRecords.last]
            : const <Message>[]);

    for (final m in feedbackSourceRecords) {
      final feedback = m.recordMeta?.aiFeedback?.trim() ?? '';
      if (feedback.isEmpty) continue;
      entries.add(_TimelineEntry(
        timestamp: m.createdAt,
        orderRank: 1,
        isAiFeedback: true,
        label: '[AI留言]',
        rawText: feedback,
      ));
    }

    entries.sort((a, b) {
      final t = a.timestamp.compareTo(b.timestamp);
      return t != 0 ? t : a.orderRank.compareTo(b.orderRank);
    });
    return entries;
  }

  /// Compiles system and user prompts for an execution batch.
  ///
  /// 顺序按“越静态越靠前、越动态越靠后”编排，最大化多阶段与重复生成时的前缀缓存命中率：
  /// - System Prompt：仅包含跨阶段不变的静态块（角色定位、输出格式、全文规范等）；
  /// - User Prompt：会话基础信息 → 既往文书 → 聊天与OCR/ASR材料 → 特别补充要求 → 当前生成时间 → 前置阶段已生成字段 → 本阶段专属指引与目标字段规格。
  static CompiledBatchPrompt compile({
    required GenerationPlan plan,
    required List<TemplateSlot> batchSlots,
    required Map<String, String> accumulatedOutputs,
    List<String> priorStageFeedbacks = const [],
    String? batchPrompt, // node or group custom prompt
    String? batchTitle,
    DateTime? refTime,
    PrivacyRedactionSession? redactionSession,
  }) {
    final redaction = _resolveSyncRedactionSession(plan, redactionSession);
    final systemBuffer = StringBuffer();
    final stageTaskBuffer = StringBuffer();
    final userBuffer = StringBuffer();
    final timelineEntries = _collectTimelineEntries(plan);
    final hasHistoricalAiFeedback =
        timelineEntries.any((e) => e.isAiFeedback);

    // 1. Compile individual modular blocks content
    // Global guidance
    final globalGuidance = plan.contentTemplate?.globalGuidance.trim() ?? '';

    // Stage prompt
    final stagePrompt = batchPrompt?.trim() ?? '';

    // Field specifications
    final fieldSpecsBuffer = StringBuffer();
    for (final slot in batchSlots) {
      fieldSpecsBuffer.write('- 字段键名: "${slot.key}" (${slot.label}, 类型: ${_typeLabel(slot.type)}');
      if (slot.required) fieldSpecsBuffer.write(', 必填');
      if (slot.defaultValue != null) fieldSpecsBuffer.write(', 默认值: "${slot.defaultValue}"');
      if (slot.options != null && slot.options!.isNotEmpty) {
        fieldSpecsBuffer.write(', 可选范围: [${slot.options!.join(" / ")}]');
      }
      fieldSpecsBuffer.writeln(')');

      final slotContent = plan.contentTemplate?.slots[slot.key];
      final rawGuidance = slotContent?.guidance ?? '';

      // Per-slot guidance (将内部 \uFFFC Token 转换为 LLM 友好阅读的自然语言指示标记)
      if (rawGuidance.trim().isNotEmpty) {
        final llmGuidance = CatalogMentionHelper.toLlmReadableText(
          rawGuidance.trim(),
          catalogNames: _catalogNames(plan),
        );
        fieldSpecsBuffer.writeln('  * 撰写要求/约束: $llmGuidance');
      }

      // Per-slot examples (Few-shot)
      if (slotContent != null && slotContent.examples.isNotEmpty) {
        final nonEmptyEx = slotContent.examples
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (nonEmptyEx.isNotEmpty) {
          if (nonEmptyEx.length == 1) {
            fieldSpecsBuffer.writeln(
              '  * 示范文本参考（贴合其句式、用词习惯与详略尺度；具体事实严格以当前会话素材为准，勿照抄无关阳性事实）:',
            );
            fieldSpecsBuffer.writeln('    "${nonEmptyEx.first}"');
          } else {
            fieldSpecsBuffer.writeln(
              '  * 示范文本参考（共 ${nonEmptyEx.length} 条，请取共同的句式骨架与表达习惯；具体事实严格以当前会话素材为准）:',
            );
            for (var i = 0; i < nonEmptyEx.length; i++) {
              fieldSpecsBuffer.writeln('    ${i + 1}. "${nonEmptyEx[i]}"');
            }
          }
        }
      }

      // Standard catalogs content (就近注入：紧随当前字段的撰写要求并列展开各个 @Mention 标签对应的词条)
      final mentions = CatalogMentionHelper.parseMentions(rawGuidance);
      if (mentions.isNotEmpty) {
        for (final m in mentions) {
          final availableEntries = plan.catalogEntriesByType[m.catalogType] ?? const [];
          final prompt = _compileSingleTagCatalogPrompt(
            catalogLabel: _catalogLabel(plan, m.catalogType),
            tag: m.tag,
            availableEntries: availableEntries,
          );
          if (prompt.isNotEmpty) {
            fieldSpecsBuffer.writeln(prompt);
          }
        }
      } else if (slot.catalogType != null && slot.catalogType!.isNotEmpty) {
        // 向后兼容旧模板
        final catalogType = slot.catalogType!;
        final availableEntries = plan.catalogEntriesByType[catalogType];
        if (availableEntries != null && availableEntries.isNotEmpty) {
          final prompt = _compileLegacyCatalogPrompt(
            catalogLabel: _catalogLabel(plan, catalogType),
            catalogTags: slotContent?.catalogTags ?? const [],
            availableEntries: availableEntries,
          );
          if (prompt.isNotEmpty) {
            fieldSpecsBuffer.writeln(prompt);
          }
        }
      }
    }

    // Assemble System Prompt (static blocks) and Stage Task tail (stage-scoped blocks)
    // strictly following the order and enabled flags of configured blocks.
    final blocks = plan.promptConfig.effectiveSystemBlocks;
    for (final block in blocks) {
      if (!block.isEnabled) continue;

      switch (block.id) {
        case 'role':
          var text = block.templateText
              .replaceAll('{document_title}', plan.template.name);
          if (text.trim().isNotEmpty) systemBuffer.writeln('$text\n');
          break;

        case 'globalGuidance':
          if (globalGuidance.isNotEmpty) {
            var text = block.templateText
                .replaceAll('{global_guidance}', globalGuidance);
            if (text.trim().isNotEmpty) systemBuffer.writeln('$text\n');
          }
          break;

        case 'stageCustomPrompt':
          if (stagePrompt.isNotEmpty) {
            var text = block.templateText
                .replaceAll('{stage_title}', batchTitle ?? '当前批次')
                .replaceAll('{stage_prompt}', stagePrompt);
            if (text.trim().isNotEmpty) stageTaskBuffer.writeln('$text\n');
          }
          break;

        case 'fieldSpecs':
          if (fieldSpecsBuffer.isNotEmpty) {
            var text = block.templateText
                .replaceAll('{field_specs}', fieldSpecsBuffer.toString().trim());
            if (text.trim().isNotEmpty) stageTaskBuffer.writeln('$text\n');
          }
          break;

        case 'standardCatalogs':
          // 标准术语参考已就近内聚编译在各字段规格中，此块不再重复输出
          break;

        case 'outputFormat':
          if (block.templateText.trim().isNotEmpty) {
            systemBuffer.writeln('${block.templateText.trim()}\n');
          }
          break;

        default:
          if (block.templateText.trim().isNotEmpty) {
            final target = LlmPromptConfig.isStageScopedBlock(block.id)
                ? stageTaskBuffer
                : systemBuffer;
            target.writeln('${block.templateText.trim()}\n');
          }
      }
    }

    if (hasHistoricalAiFeedback) {
      systemBuffer.writeln(
        '【历史消息角色说明】：\n'
        '聊天流中标注为「[AI留言]」的内容，是你此前生成文书时留给用户的建议或核对提醒，不代表客观事实；'
        '若后续时间更晚的「[用户消息]」对此作出回应、确认或纠正，一律以用户最新消息为准，已解决的问题勿再重复提醒。\n',
      );
    }

    if (plan.aiFeedbackEnabled) {
      final customPrompt = plan.aiFeedbackPrompt?.trim() ?? '';
      final effectiveFeedbackPrompt = customPrompt.isNotEmpty
          ? customPrompt
          : OutputSchemaBuilder.defaultAiFeedbackPrompt;
      systemBuffer.writeln(
        '【AI 留言字段 (${OutputSchemaBuilder.aiFeedbackKey})】：\n'
        '输出 JSON 除本阶段目标字段外，额外包含保留键 "${OutputSchemaBuilder.aiFeedbackKey}"（字符串，不写入正式文书正文）：\n'
        '$effectiveFeedbackPrompt\n'
        '（多阶段规则：若下方已提供「前置阶段已记录的 AI 留言」，切勿重复相同提醒，仅补充本阶段新发现的要点；无新发现则输出 ""。）\n',
      );
    }

    // ---------------- User Prompt (静态/共享素材在前 → 动态/阶段任务在后) ----------------

    // 1. Session Baseline Profile (会话内不变)
    userBuffer.writeln('【会话基础信息】：');
    final subjectName = redaction.isEnabled
        ? redaction.redactSubjectName(plan.patient.name)
        : plan.patient.name.trim();
    userBuffer.write('名称: $subjectName，性别: ${plan.patient.gender.label}');
    if (plan.patient.age != null) userBuffer.write('，年龄: ${plan.patient.age}岁');
    if (plan.patient.medicalRecordNumber != null &&
        plan.patient.medicalRecordNumber!.isNotEmpty) {
      final subjectId = redaction.isEnabled
          ? redaction.redactSubjectId(plan.patient.medicalRecordNumber!)
          : plan.patient.medicalRecordNumber!;
      userBuffer.write('，编号: $subjectId');
    }
    userBuffer.write('，建档时间: ${_dateFormat.format(plan.patient.createdAt)}');
    final extraParts = <String>[];
    for (final e in plan.patient.extraData.entries) {
      final k = e.key.trim();
      final v = e.value?.toString().trim() ?? '';
      if (k.isNotEmpty && v.isNotEmpty) {
        extraParts.add('$k: ${redaction.redact(v)}');
      }
    }
    if (extraParts.isNotEmpty) {
      userBuffer.write('\n附加信息: ${extraParts.join('，')}');
    }
    if (plan.patient.notes != null && plan.patient.notes!.isNotEmpty) {
      userBuffer.write('\n备注: ${redaction.redact(plan.patient.notes!)}');
    }
    userBuffer.writeln();

    // 2. Historical Past Records (历次已生成文书卡片，跨阶段不变且按时间只追加)
    if (plan.historicalRecords.isNotEmpty) {
      userBuffer.writeln('\n【既往已生成文书背景 (请保持前后连贯一致)】：');
      for (int i = 0; i < plan.historicalRecords.length; i++) {
        final m = plan.historicalRecords[i];
        final timeStr = _dateFormat.format(m.createdAt);
        final tmplName = m.recordMeta?.templateName?.trim() ?? '';
        final ctName = m.recordMeta?.contentTemplateName?.trim() ?? '';
        final metaLabel = [
          if (tmplName.isNotEmpty) tmplName,
          if (ctName.isNotEmpty) ctName,
        ].join(' / ');
        final headerDetail =
            metaLabel.isNotEmpty ? '$timeStr · $metaLabel' : timeStr;
        userBuffer.writeln('--- 历史文书 #${i + 1} ($headerDetail) ---');
        userBuffer.writeln(redaction.redact(m.recordJson ?? ''));
      }
    }

    // 3. Chat & Materials Stream (聊天记录、语音识别、图片OCR材料及历史AI附言：按时间线混排)
    final materialsHeader = (!plan.allMaterials && plan.historicalRecords.isNotEmpty)
        ? '\n【本次聊天记录与材料（增量模式：仅含末次历史文书后的新增素材）】：'
        : '\n【本次聊天记录与材料】：';
    userBuffer.writeln(materialsHeader);
    if (timelineEntries.isEmpty) {
      userBuffer.writeln('(暂无其他聊天记录，请根据上方基础信息与历史文书规范生成)');
    } else {
      for (final entry in timelineEntries) {
        final timeStr = _dateFormat.format(entry.timestamp);
        final entryLabel = (entry.title != null && entry.title!.isNotEmpty)
            ? '${entry.label.substring(0, entry.label.length - 1)} · ${redaction.redact(entry.title!)}]'
            : entry.label;
        userBuffer.writeln(
          '[$timeStr] $entryLabel ${redaction.redact(entry.rawText)}',
        );
      }
    }

    // 4. Special Extra Requirements (单次生成内跨阶段不变)
    if (plan.extraInstructions != null &&
        plan.extraInstructions!.trim().isNotEmpty) {
      userBuffer.writeln('\n【本次生成特别补充要求与指示 (最高优先级准则)】：');
      userBuffer.writeln(redaction.redact(plan.extraInstructions!.trim()));
    }

    // 5. Generation Timestamp Baseline (锚定本次生成时间，置于大段静态素材之后以避免隔分钟重跑导致素材前缀失效)
    final effectiveTime = refTime ?? plan.now ?? DateTime.now();
    final timeStr = _dateFormat.format(effectiveTime);
    final weekdayStr = switch (effectiveTime.weekday) {
      1 => '星期一',
      2 => '星期二',
      3 => '星期三',
      4 => '星期四',
      5 => '星期五',
      6 => '星期六',
      7 => '星期日',
      _ => '',
    };
    userBuffer.writeln('\n【当前生成时间】：$timeStr ($weekdayStr)');

    // 6. Accumulated Prior Stage Outputs (前置阶段已生成的字段，按阶段单调追加)
    if (accumulatedOutputs.isNotEmpty) {
      userBuffer.writeln('\n【前置阶段已生成的文书字段 (当前阶段须以此为事实根据)】：');
      for (final e in accumulatedOutputs.entries) {
        userBuffer.writeln('${e.key}: ${e.value}');
      }
    }

    // 6b. Accumulated Prior Stage AI Feedbacks (前置阶段已记录的留言，单调追加以防重复提醒)
    if (plan.aiFeedbackEnabled && priorStageFeedbacks.isNotEmpty) {
      userBuffer.writeln('\n【前置阶段已记录的 AI 留言（勿重复，仅补充本阶段新发现）】：');
      for (var i = 0; i < priorStageFeedbacks.length; i++) {
        userBuffer.writeln('${i + 1}. ${priorStageFeedbacks[i]}');
      }
    }

    // 7. Stage-Scoped Instructions & Target Field Specifications (每阶段变化，置于最末尾)
    final stageTaskText = stageTaskBuffer.toString().trim();
    if (stageTaskText.isNotEmpty) {
      userBuffer.writeln('\n$stageTaskText');
    }

    return CompiledBatchPrompt(
      systemPrompt: systemBuffer.toString().trim(),
      userPrompt: userBuffer.toString().trim(),
    );
  }

  /// 为单个 @Mention 标签就近编译其词条列表
  static String _compileSingleTagCatalogPrompt({
    required String catalogLabel,
    required String tag,
    required List<CatalogItem> availableEntries,
  }) {
    final cleanTag = tag.trim().toLowerCase();
    final filtered = availableEntries
        .where((item) => item.tags.any((t) => t.trim().toLowerCase() == cleanTag))
        .toList();
    if (filtered.isEmpty) {
      return '  * [标准$catalogLabel词条: $tag] 包含的规范名称及编码：(词库中暂无此标签词条)';
    }

    final b = StringBuffer('  * [标准$catalogLabel词条: $tag] 包含的规范名称及编码：\n');
    for (final item in filtered) {
      b.write('    - ${item.name}');
      if (item.code.isNotEmpty) b.write(' (${item.code})');
      if (item.note != null && item.note!.isNotEmpty) {
        b.write(' [${item.note}]');
      }
      b.writeln();
    }
    return b.toString().trimRight();
  }

  /// 兼容旧 slot.catalogType 的编译辅助
  static String _compileLegacyCatalogPrompt({
    required String catalogLabel,
    required List<String> catalogTags,
    required List<CatalogItem> availableEntries,
  }) {
    List<CatalogItem> targetList = availableEntries;
    if (catalogTags.isNotEmpty) {
      final filtered = availableEntries
          .where((item) => item.tags.any((t) => catalogTags.contains(t)))
          .toList();
      if (filtered.isNotEmpty) {
        targetList = filtered;
      }
    }

    if (targetList.isEmpty) return '';

    final b = StringBuffer('  * [标准$catalogLabel词条参考]：\n');
    for (final item in targetList) {
      b.write('    - ${item.name}');
      if (item.code.isNotEmpty) b.write(' (${item.code})');
      if (item.note != null && item.note!.isNotEmpty) {
        b.write(' [${item.note}]');
      }
      b.writeln();
    }
    return b.toString().trimRight();
  }

  /// 平铺编译完整单阶段 Prompt（用于手动挡：无多阶段切分，将所有字段要求与全部上下文材料平铺拼装）
  static String compileFlatManualPrompt(
    GenerationPlan plan, {
    PrivacyRedactionSession? redactionSession,
  }) {
    final effectiveSlotList = plan.selectedSlotKeys != null
        ? plan.template.sortedSlots
            .where((s) => plan.selectedSlotKeys!.contains(s.key))
            .toList()
        : plan.template.sortedSlots;

    final compiled = compile(
      plan: plan,
      batchSlots: effectiveSlotList,
      accumulatedOutputs: const {},
      batchTitle: '完整文书生成',
      redactionSession: redactionSession,
    );

    final exampleLines = [
      ...effectiveSlotList.take(3).map((s) => '  "${s.key}": "..."'),
      if (plan.aiFeedbackEnabled)
        '  "${OutputSchemaBuilder.aiFeedbackKey}": ""',
    ].join(',\n');

    return '''
===== 系统要求与字段规范 =====
${compiled.systemPrompt.trim()}

===== 会话信息与材料流水 =====
${compiled.userPrompt.trim()}

===== 最终输出要求 =====
请综合上述会话全部材料与书写要求，直接输出包含上方所有字段键名的纯 JSON 对象。
不要添加多余的聊天引言、解释或非 JSON 字符。
格式示例：
```json
{
$exampleLines
}
```'''.trim();
  }

  static String _catalogLabel(GenerationPlan plan, String catalogType) {
    final configured = plan.catalogs[catalogType]?.name;
    if (configured != null && configured.trim().isNotEmpty) return configured;
    return switch (catalogType) {
      'procedure' => '手术',
      'diagnosis' => '诊断',
      _ => catalogType,
    };
  }

  static Map<String, String> _catalogNames(GenerationPlan plan) {
    final names = {
      for (final entry in plan.catalogs.entries) entry.key: entry.value.name,
    };
    names.putIfAbsent('diagnosis', () => '诊断');
    names.putIfAbsent('procedure', () => '手术');
    return names;
  }

  static String _typeLabel(SlotType t) => switch (t) {
        SlotType.text => '文本',
        SlotType.multiline => '多行文本',
        SlotType.dropdown => '下拉单选',
        SlotType.checkbox => '多选',
        SlotType.typedChoice => '按选项键入',
        SlotType.date => '日期',
      };
}
