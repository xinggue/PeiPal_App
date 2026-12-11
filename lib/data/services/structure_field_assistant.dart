import 'dart:convert';

import 'package:dio/dio.dart';

import '../../domain/models/catalog_definition.dart';
import '../../domain/models/template.dart';
import 'api/api_service.dart';
import 'content_template_extractor.dart';

/// Text/OCR reference material attached to a structure-field assistant turn.
class StructureFieldAttachment {
  final String id;
  final String title;
  final String text;
  final List<String> imagePaths;

  const StructureFieldAttachment({
    required this.id,
    required this.title,
    required this.text,
    this.imagePaths = const [],
  });

  StructureFieldAttachment copyWith({String? title, String? text}) =>
      StructureFieldAttachment(
        id: id,
        title: title ?? this.title,
        text: text ?? this.text,
        imagePaths: imagePaths,
      );
}

/// One newly suggested field proposed by the AI assistant (strictly add-only).
class SuggestedField {
  final String label;
  final SlotType type;
  final List<String>? options;
  final String? defaultValue;
  final String? catalogType;

  const SuggestedField({
    required this.label,
    this.type = SlotType.text,
    this.options,
    this.defaultValue,
    this.catalogType,
  });

  /// Converts into a concrete [TemplateSlot] with a collision-free key.
  TemplateSlot toTemplateSlot({
    required Set<String> existingKeys,
    required int order,
  }) {
    final base = label.trim();
    var candidate = base.isEmpty ? 'field_${order + 1}' : base;
    var n = 2;
    while (existingKeys.contains(candidate)) {
      candidate = '${base}_$n';
      n++;
    }
    return TemplateSlot(
      key: candidate,
      label: label.trim(),
      type: type,
      defaultValue:
          (defaultValue?.trim().isNotEmpty == true) ? defaultValue!.trim() : null,
      options: (options != null && options!.isNotEmpty) ? List.of(options!) : null,
      catalogType:
          (catalogType?.trim().isNotEmpty == true) ? catalogType!.trim() : null,
      order: order,
    );
  }
}

/// Parsed output of one conversational turn with [StructureFieldAssistant].
class StructureFieldAiResult {
  final String reply;
  final String reasoning;
  final String rawJson;
  final String suggestedDocName;
  final List<SuggestedField> suggestedFields;

  const StructureFieldAiResult({
    this.reply = '',
    this.reasoning = '',
    this.rawJson = '',
    this.suggestedDocName = '',
    this.suggestedFields = const [],
  });

  StructureFieldAiResult copyWith({
    String? reply,
    String? reasoning,
    String? rawJson,
    String? suggestedDocName,
    List<SuggestedField>? suggestedFields,
  }) =>
      StructureFieldAiResult(
        reply: reply ?? this.reply,
        reasoning: reasoning ?? this.reasoning,
        rawJson: rawJson ?? this.rawJson,
        suggestedDocName: suggestedDocName ?? this.suggestedDocName,
        suggestedFields: suggestedFields ?? this.suggestedFields,
      );
}

/// One turn in the structure-field assistant chat history.
class StructureChatTurn {
  final String role; // 'user' | 'assistant'
  final String displayText;
  final String promptText;
  final String reasoning;
  final List<String> attachmentLabels;
  final String suggestedDocName;
  final List<SuggestedField> suggestedFields;

  const StructureChatTurn({
    required this.role,
    required this.displayText,
    required this.promptText,
    this.reasoning = '',
    this.attachmentLabels = const [],
    this.suggestedDocName = '',
    this.suggestedFields = const [],
  });
}

/// Add-only AI assistant that extracts or designs new fields for a [Template].
///
/// Design invariant: NEVER proposes modifying, renaming, reordering, or deleting
/// existing fields. Existing slots are passed strictly so the model avoids
/// duplicating them.
class StructureFieldAssistant {
  final ApiService _api;

  StructureFieldAssistant(this._api);

  static String _normalizeLabel(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'[\s：:（）()]+'), '');

  static String buildSystemPrompt({
    required String docName,
    required List<TemplateSlot> existingSlots,
    List<CatalogDefinition> availableCatalogs = const [],
  }) {
    final safeName = docName.trim().isEmpty ? '（尚未命名）' : docName.trim();
    final existingText = existingSlots.isEmpty
        ? '（当前尚无任何字段）'
        : existingSlots.map((s) => '- ${s.label}').join('\n');
    final catalogText = availableCatalogs.isEmpty
        ? '（无可用标准词库）'
        : availableCatalogs
            .map((c) => '- ${c.id}：${c.name}')
            .join('\n');

    return '''
你是结构化文书字段拆解助手，当前协助用户为文书类型「$safeName」设计或提取需要新增的字段清单。

【严格规则】
1. 只允许提出「需要新增的字段」：绝对不要修改、重命名、重排或删除用户已有的字段。已有字段仅用于去重参考。
2. 若用户提供了表单照片识别文本或参考文本，忠实按原表单栏目顺序提取字段名，不要遗漏也不要编造原表单不存在的字段。
3. 填写形式 `type` 仅允许从以下 4 种中选：
   - `text`：普通文本（默认首选；无论短文本还是长段落一律用 `text`）
   - `dropdown`：单选（仅当材料明确给出固定可选项时使用，并在 `options` 中列出）
   - `checkbox`：多选（仅当材料明确为可多选勾选框组时使用，并在 `options` 中列出）
   - `date`：日期（仅当栏目明确为日期时间项时使用）
   严禁为普通文本字段凭空编造 `options`。
4. `default_value` 仅在材料明确写了默认/缺省值或用户明文要求时填写，否则省略。
5. `catalog_type` 仅在字段语义与下列可用词库高度吻合时填入对应 ID，否则省略。
6. 仅当当前文书尚未命名时，才可在 `suggested_doc_name` 给出简洁名称，否则留空串。
7. 仅输出一个合法 JSON 对象，结构如下（不要输出 Markdown 代码围栏）：
{
  "reply": "给用户的简洁说明（1-2句话）",
  "suggested_doc_name": "",
  "fields": [
    {
      "label": "字段名称",
      "type": "text",
      "options": [],
      "default_value": "",
      "catalog_type": ""
    }
  ]
}

【当前已有字段（严禁重复输出）】
$existingText

【可用标准词库】
$catalogText
'''
        .trim();
  }

  static String buildUserTurnMemory({
    required String userMessage,
    List<StructureFieldAttachment> attachments = const [],
  }) {
    final buf = StringBuffer();
    if (attachments.isNotEmpty) {
      buf.writeln('【参考表单/文书材料】：');
      for (var i = 0; i < attachments.length; i++) {
        final att = attachments[i];
        buf
          ..writeln('--- 材料 ${i + 1}：${att.title} ---')
          ..writeln(att.text.trim())
          ..writeln();
      }
    }
    final cleanMsg = userMessage.trim();
    buf.writeln('【用户需求】：');
    buf.writeln(
      cleanMsg.isNotEmpty ? cleanMsg : '请从上述参考材料中提取需要新增的字段清单。',
    );
    return buf.toString().trim();
  }

  static Map<String, dynamic> buildResponseSchema() {
    return {
      'name': 'structure_field_add_suggestions',
      'strict': false,
      'schema': {
        'type': 'object',
        'properties': {
          'reply': {
            'type': 'string',
            'description': '给用户的简洁说明',
          },
          'suggested_doc_name': {
            'type': 'string',
            'description': '文书未命名时建议的简短名称，否则空串',
          },
          'fields': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'label': {'type': 'string'},
                'type': {
                  'type': 'string',
                  'enum': ['text', 'dropdown', 'checkbox', 'date'],
                },
                'options': {
                  'type': 'array',
                  'items': {'type': 'string'},
                },
                'default_value': {'type': 'string'},
                'catalog_type': {'type': 'string'},
              },
              'required': ['label'],
              'additionalProperties': false,
            },
          },
        },
        'required': ['reply', 'fields'],
        'additionalProperties': false,
      },
    };
  }

  static SlotType _parseType(dynamic raw) {
    final v = raw?.toString().trim().toLowerCase() ?? '';
    return switch (v) {
      'dropdown' || 'single' || 'single_choice' || 'typedchoice' =>
        SlotType.dropdown,
      'checkbox' || 'multi' || 'multi_choice' => SlotType.checkbox,
      'date' || 'datetime' => SlotType.date,
      _ => SlotType.text,
    };
  }

  static StructureFieldAiResult parseResponse(
    String raw, {
    List<TemplateSlot> existingSlots = const [],
    Set<String> validCatalogIds = const {},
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

    final reply = (decoded['reply'] ?? decoded['summary'] ?? '').toString().trim();
    final suggestedDocName = (decoded['suggested_doc_name'] ?? '').toString().trim();

    final seen = <String>{
      for (final s in existingSlots) ...[
        _normalizeLabel(s.label),
        _normalizeLabel(s.key),
      ],
    };

    final rawFields = decoded['fields'];
    final suggestions = <SuggestedField>[];
    if (rawFields is List) {
      for (final item in rawFields) {
        if (item is String) {
          final label = item.trim();
          final norm = _normalizeLabel(label);
          if (label.isEmpty || !seen.add(norm)) continue;
          suggestions.add(SuggestedField(label: label));
          continue;
        }
        if (item is! Map) continue;
        final label = (item['label'] ?? item['name'] ?? '').toString().trim();
        final norm = _normalizeLabel(label);
        if (label.isEmpty || !seen.add(norm)) continue;

        var type = _parseType(item['type']);
        List<String>? options;
        final rawOpts = item['options'];
        if (rawOpts is List) {
          final clean = rawOpts
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toSet()
              .toList();
          if (clean.isNotEmpty) {
            options = clean;
          }
        }
        // Choice types without options gracefully fall back to text.
        if ((type == SlotType.dropdown || type == SlotType.checkbox) &&
            (options == null || options.isEmpty)) {
          type = SlotType.text;
        }
        if (type != SlotType.dropdown && type != SlotType.checkbox) {
          options = null;
        }

        final dvRaw = (item['default_value'] ?? '').toString().trim();
        final catRaw = (item['catalog_type'] ?? '').toString().trim();
        final validCat = (catRaw.isNotEmpty &&
                (validCatalogIds.isEmpty || validCatalogIds.contains(catRaw)))
            ? catRaw
            : null;

        suggestions.add(
          SuggestedField(
            label: label,
            type: type,
            options: options,
            defaultValue: dvRaw.isEmpty ? null : dvRaw,
            catalogType: validCat,
          ),
        );
      }
    }

    return StructureFieldAiResult(
      reply: reply,
      suggestedDocName: suggestedDocName,
      suggestedFields: suggestions,
    );
  }

  /// Streams one conversational turn and parses newly suggested fields.
  Future<StructureFieldAiResult> suggestFields({
    required String docName,
    required List<TemplateSlot> existingSlots,
    required String userMessage,
    List<StructureFieldAttachment> attachments = const [],
    List<StructureChatTurn> history = const [],
    List<CatalogDefinition> availableCatalogs = const [],
    CancelToken? cancelToken,
    void Function(String reasoning, String partialReply, bool writingFields)?
        onStreamState,
  }) async {
    final systemPrompt = buildSystemPrompt(
      docName: docName,
      existingSlots: existingSlots,
      availableCatalogs: availableCatalogs,
    );
    final userPrompt = buildUserTurnMemory(
      userMessage: userMessage,
      attachments: attachments,
    );
    final historyMessages = <Map<String, String>>[
      for (final turn in history)
        if (turn.promptText.trim().isNotEmpty)
          {'role': turn.role, 'content': turn.promptText.trim()},
    ];

    final validCatIds = availableCatalogs.map((c) => c.id).toSet();
    final schema = buildResponseSchema();
    FormatException? lastError;

    for (var attempt = 0; attempt < 2; attempt++) {
      var capturedReasoning = '';
      final effectiveUser = attempt == 0
          ? userPrompt
          : '$userPrompt\n\n【格式纠正】：上一次输出无法解析为 JSON（${lastError?.message ?? "格式错误"}），请严格只输出一个合法 JSON 对象，勿附带任何解释或 Markdown 围栏。';

      final raw = await _api.chatCompletion(
        systemPrompt: systemPrompt,
        userPrompt: effectiveUser,
        historyMessages: historyMessages.isEmpty ? null : historyMessages,
        jsonMode: true,
        jsonSchema: schema,
        cancelToken: cancelToken,
        onStreamDetail: (reasoning, content) {
          capturedReasoning = reasoning;
          if (onStreamState != null) {
            final extracted =
                ContentTemplateExtractor.extractStreamingReply(content);
            onStreamState(
              reasoning,
              extracted.reply,
              extracted.writingFields,
            );
          }
        },
      );

      try {
        final parsed = parseResponse(
          raw,
          existingSlots: existingSlots,
          validCatalogIds: validCatIds,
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
}
