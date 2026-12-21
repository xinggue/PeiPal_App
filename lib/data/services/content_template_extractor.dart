import 'dart:convert';

import 'package:dio/dio.dart';

import '../../domain/models/catalog_mention.dart';
import '../../domain/models/content_template.dart';
import '../../domain/models/message.dart';
import '../../domain/models/template.dart';
import 'api/api_service.dart';
import 'api/extractor_config.dart';
import 'privacy/local_ner_engine.dart';
import 'privacy/privacy_redaction_config.dart';
import 'privacy/privacy_redactor.dart';

/// Current canvas draft state for one slot.
class TemplateSlotDraft {
  final List<String> examples;
  final String guidance;

  const TemplateSlotDraft({
    this.examples = const [],
    this.guidance = '',
  });

  bool get isEmpty =>
      guidance.trim().isEmpty && examples.every((e) => e.trim().isEmpty);
}

/// Explicit tristate patch for one slot:
/// - null & !clear => untouched
/// - clear => explicitly cleared
/// - non-null => replaced with new value
class TemplateFieldPatch {
  final String? guidance;
  final bool clearGuidance;
  final List<String>? examples;
  final bool clearExamples;

  const TemplateFieldPatch({
    this.guidance,
    this.clearGuidance = false,
    this.examples,
    this.clearExamples = false,
  });

  bool get hasGuidanceChange => clearGuidance || guidance != null;
  bool get hasExamplesChange => clearExamples || examples != null;
  bool get isEmpty => !hasGuidanceChange && !hasExamplesChange;
}

/// Result of one conversational turn with the AI template assistant.
class TemplateAiResult {
  final String reply;
  final String reasoning;
  final String rawJson;
  final String suggestedName;
  final String? globalGuidance;
  final bool clearGlobalGuidance;
  final Map<String, TemplateFieldPatch> fields;

  const TemplateAiResult({
    this.reply = '',
    this.reasoning = '',
    this.rawJson = '',
    this.suggestedName = '',
    this.globalGuidance,
    this.clearGlobalGuidance = false,
    this.fields = const {},
  });

  TemplateAiResult copyWith({
    String? reply,
    String? reasoning,
    String? rawJson,
    String? suggestedName,
    String? globalGuidance,
    bool? clearGlobalGuidance,
    Map<String, TemplateFieldPatch>? fields,
  }) =>
      TemplateAiResult(
        reply: reply ?? this.reply,
        reasoning: reasoning ?? this.reasoning,
        rawJson: rawJson ?? this.rawJson,
        suggestedName: suggestedName ?? this.suggestedName,
        globalGuidance: globalGuidance ?? this.globalGuidance,
        clearGlobalGuidance: clearGlobalGuidance ?? this.clearGlobalGuidance,
        fields: fields ?? this.fields,
      );

  bool get hasGlobalGuidanceChange =>
      clearGlobalGuidance ||
      (globalGuidance != null && globalGuidance!.trim().isNotEmpty);

  bool get hasEdits =>
      hasGlobalGuidanceChange || fields.values.any((f) => !f.isEmpty);

  bool get isEmpty => reply.trim().isEmpty && !hasEdits;
}

/// One in-memory turn in the current editing session's AI chat.
class TemplateChatTurn {
  final String role; // 'user' | 'assistant'
  final String displayText;
  /// Full prompt text passed into multi-turn `historyMessages` (includes full
  /// serialized attachment payloads so later turns never forget earlier docs).
  final String promptText;
  /// Optional collapsible reasoning text captured during streaming.
  final String reasoning;
  final List<String> attachmentLabels;
  final List<String> touchedKeys;

  const TemplateChatTurn({
    required this.role,
    required this.displayText,
    required this.promptText,
    this.reasoning = '',
    this.attachmentLabels = const [],
    this.touchedKeys = const [],
  });
}

/// Reference material attached to a user turn.
sealed class TemplateAiAttachment {
  final String id;
  final String chipLabel;

  const TemplateAiAttachment({required this.id, required this.chipLabel});
}

/// Pasted sample text, clinical guideline, or OCR result (optionally retaining
/// original photo paths so users can inspect source images before sending).
class TextSampleAttachment extends TemplateAiAttachment {
  final String title;
  final String text;
  final List<String> imagePaths;

  const TextSampleAttachment({
    required super.id,
    required this.title,
    required this.text,
    this.imagePaths = const [],
  }) : super(chipLabel: title);

  TextSampleAttachment copyWith({String? title, String? text}) =>
      TextSampleAttachment(
        id: id,
        title: title ?? this.title,
        text: text ?? this.text,
        imagePaths: imagePaths,
      );
}

/// Reference to another local or Hub content template (same or cross-structure).
class TemplateRefAttachment extends TemplateAiAttachment {
  final Template structure;
  final ContentTemplate content;
  final bool isExternal;

  TemplateRefAttachment({
    required super.id,
    required this.structure,
    required this.content,
    this.isExternal = false,
  }) : super(chipLabel: '模板：${content.name}');
}

/// Reference to a starred generated document.
class StarredRecordAttachment extends TemplateAiAttachment {
  final Message record;
  final String displayTitle;
  final String? patientName;

  StarredRecordAttachment({
    required super.id,
    required this.record,
    required this.displayTitle,
    this.patientName,
  }) : super(chipLabel: '收藏：$displayTitle');
}

/// Review feedback carrying AI original draft vs user-edited final record.
class ReviewFeedbackAttachment extends TemplateAiAttachment {
  final Message record;
  final String displayTitle;
  final String? patientName;

  ReviewFeedbackAttachment({
    required super.id,
    required this.record,
    required this.displayTitle,
    this.patientName,
  }) : super(chipLabel: '改稿记录：$displayTitle');
}

/// Legacy single-example DTO kept for backward compatibility in tests/callers.
class ExtractedField {
  final String text;
  final String guidance;

  const ExtractedField({this.text = '', this.guidance = ''});

  bool get isEmpty => text.isEmpty && guidance.isEmpty;
}

class ExtractionResult {
  final Map<String, ExtractedField> fields;
  final String globalGuidance;

  const ExtractionResult({required this.fields, this.globalGuidance = ''});

  bool get isEmpty =>
      globalGuidance.isEmpty && fields.values.every((f) => f.isEmpty);
}

/// Unified conversational AI engine for creating, refining, adapting, and
/// updating [ContentTemplate] drafts with multi-example & patch Diff support.
class ContentTemplateExtractor {
  static const String clearSentinel = '__CLEAR__';

  final ApiService _api;

  ContentTemplateExtractor(this._api);

  /// Converts `\uFFFC[CATALOG:type:tag]\uFFFC` into clean `[CATALOG:type:tag]`
  /// so LLMs never strip or corrupt invisible Unicode object replacement chars.
  static String toPromptCatalogText(String text) {
    if (!CatalogMentionHelper.hasMentions(text)) return text;
    return CatalogMentionHelper.replaceMentions(
      text,
      (ref) => '[CATALOG:${ref.catalogType}:${ref.tag}]',
    );
  }

  /// Normalizes any bare or partially-wrapped `[CATALOG:type:tag]` returned by
  /// the LLM into canonical `\uFFFC[CATALOG:type:tag]\uFFFC` tokens so
  /// [MentionTextEditingController] always renders interactive chips.
  static String normalizeCatalogMentions(String text) {
    if (!CatalogMentionHelper.hasMentions(text)) return text;
    return CatalogMentionHelper.replaceMentions(text, (ref) => ref.token);
  }

  /// Preserves existing [CatalogMentionRef] tokens from [oldGuidance] if the
  /// LLM accidentally dropped them during non-clearing guidance updates.
  static String preserveCatalogMentions(
      String oldGuidance, String newGuidance) {
    final normalizedNew = normalizeCatalogMentions(newGuidance);
    if (oldGuidance.trim().isEmpty || normalizedNew.trim().isEmpty) {
      return normalizedNew;
    }
    final oldMentions = CatalogMentionHelper.parseMentions(oldGuidance);
    if (oldMentions.isEmpty) return normalizedNew;

    var result = normalizedNew;
    for (final m in oldMentions) {
      if (!result.contains('[CATALOG:${m.catalogType}:${m.tag}]')) {
        result = '$result ${m.token}';
      }
    }
    return result.trim();
  }

  static String _ensurePromptCatalogTokens(
    String guidance,
    List<CatalogMentionRef> refs,
    String fallbackCatalogType,
  ) {
    var result = toPromptCatalogText(guidance);
    for (final ref in refs) {
      final type = ref.catalogType.trim().isEmpty
          ? fallbackCatalogType
          : ref.catalogType;
      final token = '[CATALOG:$type:${ref.tag}]';
      if (!result.contains(token)) {
        result = result.isEmpty ? token : '$result $token';
      }
    }
    return result;
  }

  static String _formatSlotList(
    List<TemplateSlot> allSlots, {
    String? focusSlotKey,
  }) {
    final buf = StringBuffer();
    for (final s in allSlots) {
      buf.write('- ${s.key}：${s.label}（${_typeLabel(s.type)}');
      if (s.required) buf.write('，必填');
      if (s.defaultValue != null && s.defaultValue!.trim().isNotEmpty) {
        buf.write('，默认值：${s.defaultValue!.trim()}');
      }
      if (s.options != null && s.options!.isNotEmpty) {
        buf.write('，选项：${s.options!.join('/')}');
      }
      if (s.catalogType != null && s.catalogType!.trim().isNotEmpty) {
        buf.write('，关联词库：${s.catalogType}');
      }
      if (s.condition != null) {
        buf.write('，条件显示：依赖 ${s.condition!.field}');
      }
      if (focusSlotKey != null) {
        buf.write(s.key == focusSlotKey ? '，[本次仅允许修改此字段]' : '，[只读上下文]');
      }
      buf.writeln('）');
    }
    return buf.toString().trimRight();
  }

  static String _renderSystemTemplate(
    String template, {
    required String targetDocName,
    required String templateName,
    required String fieldList,
  }) {
    final safeTemplateName =
        templateName.trim().isEmpty ? '（未命名）' : templateName.trim();
    var out = template
        .replaceAll('{target_doc_name}', targetDocName)
        .replaceAll('{template_name}', safeTemplateName);

    if (out.contains('{field_list}')) {
      out = out.replaceAll('{field_list}', fieldList);
    } else {
      out = '$out\n\n【目标文书字段规格】：\n$fieldList';
    }
    return out.trim();
  }

  static Map<String, String> _decodeRecordValues(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map) {
        return {
          for (final e in decoded.entries)
            e.key.toString(): e.value?.toString() ?? '',
        };
      }
    } catch (_) {}
    return const {};
  }

  static Map<String, String> _slotLabelsFromMeta(Message record) {
    final map = <String, String>{};
    for (final s in record.recordMeta?.slotSnapshots ?? const []) {
      final k = s['key']?.toString();
      final l = s['label']?.toString();
      if (k != null && k.isNotEmpty) {
        map[k] = (l != null && l.isNotEmpty) ? l : k;
      }
    }
    return map;
  }

  static Map<String, dynamic> _serializeAttachment(
    TemplateAiAttachment att, {
    required String targetStructureId,
  }) {
    switch (att) {
      case TextSampleAttachment():
        return {
          'type': 'text_reference',
          'title': att.title,
          'content': att.text.trim(),
        };

      case TemplateRefAttachment():
        final sourceSlots = att.structure.sortedSlots;
        final labelMap = {for (final s in sourceSlots) s.key: s.label};
        final visited = <String>{};
        final sections = <Map<String, dynamic>>[];

        void addSlot(String key, String label, SlotContent sc, String fallbackCat) {
          final cleanExamples = sc.examples
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          final refs = sc.catalogRefs.isNotEmpty
              ? sc.catalogRefs
              : [
                  for (final tag in sc.catalogTags)
                    CatalogMentionRef(catalogType: '', tag: tag),
                ];
          final guidance = _ensurePromptCatalogTokens(
            sc.guidance,
            refs,
            fallbackCat,
          ).trim();
          if (cleanExamples.isEmpty && guidance.isEmpty) return;
          sections.add({
            'source_key': key,
            'source_label': label,
            if (cleanExamples.isNotEmpty) 'examples': cleanExamples,
            if (guidance.isNotEmpty) 'guidance': guidance,
          });
        }

        for (final s in sourceSlots) {
          final sc = att.content.slots[s.key];
          if (sc == null || sc.isEmpty) continue;
          visited.add(s.key);
          addSlot(s.key, s.label, sc, s.catalogType ?? 'diagnosis');
        }
        for (final e in att.content.slots.entries) {
          if (visited.contains(e.key) || e.value.isEmpty) continue;
          addSlot(e.key, labelMap[e.key] ?? e.key, e.value, 'diagnosis');
        }

        return {
          'type': 'content_template_reference',
          'same_structure': att.structure.id == targetStructureId,
          'source_doc_name': att.structure.name,
          'source_template_name': att.content.name,
          if (att.content.globalGuidance.trim().isNotEmpty)
            'source_global_guidance':
                toPromptCatalogText(att.content.globalGuidance.trim()),
          'source_sections': sections,
        };

      case StarredRecordAttachment():
        final values = _decodeRecordValues(att.record.recordJson);
        final labels = _slotLabelsFromMeta(att.record);
        return {
          'type': 'starred_document',
          'title': att.displayTitle,
          'source_doc_name': att.record.recordMeta?.templateName ?? '',
          'fields': [
            for (final e in values.entries)
              if (e.value.trim().isNotEmpty)
                {
                  'key': e.key,
                  'label': labels[e.key] ?? e.key,
                  'content': e.value.trim(),
                },
          ],
        };

      case ReviewFeedbackAttachment():
        final finalVals = _decodeRecordValues(att.record.recordJson);
        final aiOrig = att.record.recordMeta?.aiOriginalValues ?? const {};
        final labels = _slotLabelsFromMeta(att.record);
        final allKeys = {...aiOrig.keys, ...finalVals.keys};
        final editedDiffs = <Map<String, dynamic>>[];
        final unchangedFields = <Map<String, dynamic>>[];

        for (final k in allKeys) {
          final orig = (aiOrig[k] ?? '').trim();
          final fin = (finalVals[k] ?? '').trim();
          if (orig.isEmpty && fin.isEmpty) continue;
          final label = labels[k] ?? k;
          if (orig != fin) {
            editedDiffs.add({
              'key': k,
              'label': label,
              'ai_original': orig,
              'user_final': fin,
            });
          } else {
            unchangedFields.add({
              'key': k,
              'label': label,
              'final_content': fin,
            });
          }
        }

        return {
          'type': 'review_edit_feedback',
          'title': att.displayTitle,
          'source_doc_name': att.record.recordMeta?.templateName ?? '',
          'edited_fields_diff': editedDiffs,
          if (unchangedFields.isNotEmpty)
            'unchanged_approved_fields': unchangedFields,
        };
    }
  }

  /// Serializes just the user's turn (focus + full reference attachments + message)
  /// without repeating the mutable canvas snapshot. This exact text is persisted
  /// in multi-turn history so later turns ALWAYS have full access to earlier
  /// reference templates / samples / starred documents.
  static String buildUserTurnMemoryContent({
    required Template targetStructure,
    required String userMessage,
    List<TemplateAiAttachment> attachments = const [],
    String? focusSlotKey,
  }) {
    final allSlots = targetStructure.sortedSlots;
    final buf = StringBuffer();

    if (focusSlotKey != null) {
      final focusSlot =
          allSlots.where((s) => s.key == focusSlotKey).firstOrNull;
      final label = focusSlot?.label ?? focusSlotKey;
      buf
        ..writeln('【本次聚焦字段】：仅允许修改 `$focusSlotKey`（$label），其余字段仅供上下文参考，严禁输出。')
        ..writeln();
    }

    if (attachments.isNotEmpty) {
      final serialized = [
        for (final att in attachments)
          _serializeAttachment(att, targetStructureId: targetStructure.id),
      ];
      buf
        ..writeln('【用户本轮附加的参考材料（完整原文）】：')
        ..writeln(const JsonEncoder.withIndent('  ').convert(serialized))
        ..writeln();
    }

    final cleanMsg = userMessage.trim();
    buf
      ..writeln('【用户本轮消息】：')
      ..writeln(cleanMsg.isNotEmpty
          ? cleanMsg
          : '请结合所附参考材料与当前模板状态，给出合理的模板生成或调整方案。');

    return buf.toString().trim();
  }

  /// Builds the system + user prompts for one conversational turn.
  static ({String system, String user}) buildAssistantPrompt({
    required Template targetStructure,
    required String templateName,
    required String currentGlobalGuidance,
    required Map<String, TemplateSlotDraft> currentFields,
    required String userMessage,
    List<TemplateAiAttachment> attachments = const [],
    String? focusSlotKey,
    ExtractorConfig? config,
  }) {
    final cfg = config ?? const ExtractorConfig();
    final allSlots = targetStructure.sortedSlots;
    final fieldList = _formatSlotList(allSlots, focusSlotKey: focusSlotKey);
    final system = _renderSystemTemplate(
      cfg.assistantPromptTemplate,
      targetDocName: targetStructure.name,
      templateName: templateName,
      fieldList: fieldList,
    );

    final filledFieldsJson = <String, dynamic>{};
    for (final s in allSlots) {
      final draft = currentFields[s.key];
      if (draft == null || draft.isEmpty) continue;
      final cleanEx = draft.examples
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final cleanG = toPromptCatalogText(draft.guidance.trim());
      filledFieldsJson[s.key] = {
        'label': s.label,
        if (cleanG.isNotEmpty) 'guidance': cleanG,
        if (cleanEx.isNotEmpty) 'examples': cleanEx,
      };
    }

    final hasCanvasContent =
        currentGlobalGuidance.trim().isNotEmpty || filledFieldsJson.isNotEmpty;

    final userBuf = StringBuffer();
    if (hasCanvasContent) {
      userBuf
        ..writeln('【当前模板画布最新状态】：')
        ..writeln(const JsonEncoder.withIndent('  ').convert({
          'template_name': templateName.trim(),
          if (currentGlobalGuidance.trim().isNotEmpty)
            'global_guidance': toPromptCatalogText(currentGlobalGuidance.trim()),
          'fields': filledFieldsJson,
        }))
        ..writeln();
    } else {
      userBuf
        ..writeln(
            '【当前模板画布最新状态】：（当前为空白模板${templateName.trim().isNotEmpty ? "，名称：${templateName.trim()}" : ""}）')
        ..writeln();
    }

    userBuf.write(
      buildUserTurnMemoryContent(
        targetStructure: targetStructure,
        userMessage: userMessage,
        attachments: attachments,
        focusSlotKey: focusSlotKey,
      ),
    );

    return (system: system, user: userBuf.toString().trim());
  }

  /// Incrementally extracts the decoded `"reply"` string from a partial
  /// streaming JSON payload so the chat UI can display a smooth typewriter
  /// response instead of raw JSON braces.
  static ({String reply, bool writingFields}) extractStreamingReply(
      String partialJson) {
    final writingFields = RegExp(r'"fields"\s*:').hasMatch(partialJson);
    final match = RegExp(r'"(?:reply|summary|message)"\s*:\s*"')
        .firstMatch(partialJson);
    if (match == null) {
      return (reply: '', writingFields: writingFields);
    }

    final out = StringBuffer();
    var i = match.end;
    while (i < partialJson.length) {
      final ch = partialJson[i];
      if (ch == '"') break;
      if (ch == r'\') {
        if (i + 1 >= partialJson.length) break;
        final next = partialJson[i + 1];
        switch (next) {
          case '"':
            out.write('"');
            i += 2;
          case r'\':
            out.write(r'\');
            i += 2;
          case '/':
            out.write('/');
            i += 2;
          case 'n':
            out.write('\n');
            i += 2;
          case 'r':
            out.write('\r');
            i += 2;
          case 't':
            out.write('\t');
            i += 2;
          case 'u':
            if (i + 6 <= partialJson.length) {
              final hex = partialJson.substring(i + 2, i + 6);
              final code = int.tryParse(hex, radix: 16);
              if (code != null) {
                out.writeCharCode(code);
              }
              i += 6;
            } else {
              return (reply: out.toString(), writingFields: writingFields);
            }
          default:
            out.write(next);
            i += 2;
        }
      } else {
        out.write(ch);
        i++;
      }
    }
    return (reply: out.toString(), writingFields: writingFields);
  }

  /// Builds a flexible JSON Schema for structured response enforcement.
  static Map<String, dynamic> buildResponseSchema(
      List<TemplateSlot> editableSlots) {
    final slotProps = <String, dynamic>{};
    for (final s in editableSlots) {
      slotProps[s.key] = {
        'type': ['object', 'null'],
        'description': '${s.label} (${_typeLabel(s.type)})',
        'properties': {
          'guidance': {
            'type': ['string', 'null'],
            'description': '新撰写要求；清空传 "$clearSentinel"；不改省略或 null',
          },
          'examples': {
            'type': ['array', 'null'],
            'items': {'type': 'string'},
            'description': '新示范文本数组（1~3条）；清空传 []；不改省略或 null',
          },
        },
        'additionalProperties': false,
      };
    }

    return {
      'name': 'content_template_assistant_turn',
      'strict': false,
      'schema': {
        'type': 'object',
        'properties': {
          'reply': {
            'type': 'string',
            'description': '给用户的简明回复、修改说明或冲突确认提示',
          },
          'suggested_name': {
            'type': 'string',
            'description': '若模板尚未命名时建议的简短名称，否则空串',
          },
          'global_guidance': {
            'type': ['string', 'null'],
            'description': '新全文撰写要求；清空传 "$clearSentinel"；不改省略或 null',
          },
          'fields': {
            'type': 'object',
            'properties': slotProps,
            'additionalProperties': false,
          },
        },
        'required': ['reply', 'fields'],
        'additionalProperties': false,
      },
    };
  }

  /// Parses an assistant JSON turn response into [TemplateAiResult].
  static TemplateAiResult parseAssistantResponse(
    String raw,
    List<TemplateSlot> editableSlots, {
    Map<String, TemplateSlotDraft> currentFields = const {},
  }) {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw const FormatException('模型返回中没有 JSON');
    }
    final decoded = jsonDecode(raw.substring(start, end + 1));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('模型返回的 JSON 不是对象');
    }

    final reply = _asText(
      decoded['reply'] ?? decoded['summary'] ?? decoded['message'],
    );
    final suggestedName = _asText(decoded['suggested_name']);

    String? globalGuidance;
    var clearGlobalGuidance = false;
    final rawGlobal = decoded['global_guidance'];
    if (rawGlobal != null) {
      final text = _asText(rawGlobal);
      if (text == clearSentinel) {
        clearGlobalGuidance = true;
      } else if (text.isNotEmpty) {
        globalGuidance = normalizeCatalogMentions(text);
      }
    }

    final validKeys = editableSlots.map((s) => s.key).toSet();
    final fields = <String, TemplateFieldPatch>{};
    final rawFields = decoded['fields'];
    if (rawFields is Map) {
      for (final e in rawFields.entries) {
        final key = e.key.toString();
        if (!validKeys.contains(key)) continue;
        final v = e.value;
        if (v == null) continue;

        final oldG = currentFields[key]?.guidance ?? '';
        if (v is Map) {
          String? guidance;
          var clearGuidance = false;
          if (v.containsKey('guidance') && v['guidance'] != null) {
            final gText = _asText(v['guidance']);
            if (gText == clearSentinel) {
              clearGuidance = true;
            } else if (gText.isNotEmpty) {
              guidance = preserveCatalogMentions(oldG, gText);
            }
          }

          List<String>? examples;
          var clearExamples = false;
          if (v.containsKey('examples') && v['examples'] != null) {
            final rawEx = v['examples'];
            if (rawEx is List) {
              final list = rawEx
                  .map(_asText)
                  .where((s) => s.isNotEmpty)
                  .toList();
              if (list.isEmpty) {
                clearExamples = true;
              } else {
                examples = list;
              }
            } else {
              final single = _asText(rawEx);
              if (single == clearSentinel) {
                clearExamples = true;
              } else if (single.isNotEmpty) {
                examples = [single];
              }
            }
          } else if (v.containsKey('text') && v['text'] != null) {
            // Backward compatibility if a model emits legacy "text" key.
            final tText = _asText(v['text']);
            if (tText == clearSentinel) {
              clearExamples = true;
            } else if (tText.isNotEmpty) {
              examples = [tText];
            }
          }

          final patch = TemplateFieldPatch(
            guidance: guidance,
            clearGuidance: clearGuidance,
            examples: examples,
            clearExamples: clearExamples,
          );
          if (!patch.isEmpty) {
            fields[key] = patch;
          }
        } else {
          final bare = _asText(v);
          if (bare.isNotEmpty) {
            fields[key] = TemplateFieldPatch(examples: [bare]);
          }
        }
      }
    }

    return TemplateAiResult(
      reply: reply,
      suggestedName: suggestedName,
      globalGuidance: globalGuidance,
      clearGlobalGuidance: clearGlobalGuidance,
      fields: fields,
    );
  }

  /// Sends one turn to the LLM with multi-turn history, JSON schema,
  /// separated reasoning/reply streaming callback, and cancellation support.
  Future<TemplateAiResult> assist({
    required Template targetStructure,
    required String templateName,
    required String currentGlobalGuidance,
    required Map<String, TemplateSlotDraft> currentFields,
    required String userMessage,
    List<TemplateAiAttachment> attachments = const [],
    List<TemplateChatTurn> history = const [],
    String? focusSlotKey,
    ExtractorConfig? config,
    PrivacyRedactionConfig privacyConfig = PrivacyRedactionConfig.defaults,
    PrivacyNerEngine? nerEngine,
    CancelToken? cancelToken,
    void Function(String chunk, String accumulated)? onChunk,
    void Function(String reasoning, String partialReply, bool writingFields)?
        onStreamState,
  }) async {
    final allSlots = targetStructure.sortedSlots;
    final editableSlots = focusSlotKey == null
        ? allSlots
        : allSlots.where((s) => s.key == focusSlotKey).toList();

    final prompt = buildAssistantPrompt(
      targetStructure: targetStructure,
      templateName: templateName,
      currentGlobalGuidance: currentGlobalGuidance,
      currentFields: currentFields,
      userMessage: userMessage,
      attachments: attachments,
      focusSlotKey: focusSlotKey,
      config: config,
    );

    var outboundUser = prompt.user;
    final rawHistory = <Map<String, String>>[
      for (final turn in history)
        if (turn.promptText.trim().isNotEmpty)
          {'role': turn.role, 'content': turn.promptText.trim()},
    ];

    List<Map<String, String>> historyMessages = rawHistory;
    if (privacyConfig.isEnabled) {
      final session = await PrivacyRedactor.prepareSession(
        config: privacyConfig,
        corpusTexts: [
          outboundUser,
          for (final h in rawHistory) h['content'] ?? '',
        ],
        nerEngine: nerEngine ?? OnnxPrivacyNerEngine.instance,
      );
      outboundUser = session.redact(outboundUser);
      historyMessages = [
        for (final h in rawHistory)
          {
            'role': h['role']!,
            'content': session.redact(h['content']!),
          },
      ];
    }

    final schema = buildResponseSchema(editableSlots);
    FormatException? lastError;

    for (var attempt = 0; attempt < 2; attempt++) {
      var capturedReasoning = '';
      final effectiveUser = attempt == 0
          ? outboundUser
          : '$outboundUser\n\n【格式纠正】：上一次输出无法解析为 JSON（${lastError?.message ?? "格式错误"}），请严格只输出一个合法 JSON 对象，勿附带任何解释或 Markdown 围栏。';
      final raw = await _api.chatCompletion(
        systemPrompt: prompt.system,
        userPrompt: effectiveUser,
        historyMessages: historyMessages.isEmpty ? null : historyMessages,
        jsonMode: true,
        jsonSchema: schema,
        cancelToken: cancelToken,
        onChunk: onChunk,
        onStreamDetail: (reasoning, content) {
          capturedReasoning = reasoning;
          if (onStreamState != null) {
            final extracted = extractStreamingReply(content);
            onStreamState(
              reasoning,
              extracted.reply,
              extracted.writingFields,
            );
          }
        },
      );
      try {
        final parsed = parseAssistantResponse(
          raw,
          editableSlots,
          currentFields: currentFields,
        );
        return parsed.copyWith(
          reasoning: capturedReasoning.trim(),
          rawJson: raw.trim(),
        );
      } on FormatException catch (e) {
        lastError = e;
      }
    }

    throw lastError ?? const FormatException('模型返回解析失败');
  }

  static String _asText(dynamic v) {
    if (v == null) return '';
    if (v is List) return v.map((e) => e.toString()).join('\n').trim();
    return v.toString().trim();
  }

  static String _typeLabel(SlotType t) => switch (t) {
        SlotType.text => '文本',
        SlotType.multiline => '多行文本',
        SlotType.dropdown => '下拉',
        SlotType.checkbox => '多选',
        SlotType.typedChoice => '按选项键入',
        SlotType.date => '日期',
      };
}
