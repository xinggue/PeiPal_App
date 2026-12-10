/// Configuration for the unified conversational AI content-template assistant.
class ExtractorConfig {
  final String assistantPromptTemplate;

  /// Legacy getters kept for backward compatibility.
  String get refinePromptTemplate => assistantPromptTemplate;
  String get migratePromptTemplate => assistantPromptTemplate;
  String get systemPromptTemplate => assistantPromptTemplate;

  static const String defaultAssistantPromptTemplate = '''
你是文书内容模板编排助手。
用户正在编辑「{target_doc_name}」下的内容模板「{template_name}」。
每份内容模板由「全文撰写要求 (global_guidance)」以及各字段的「撰写要求 (guidance)」与「示范文本 (examples，可包含 1~3 条范例)」组成，用于指导下游 AI 在面对真实会话素材时写出符合用户习惯的规范文书。

核心铁律：
1. 用户指令最高优先级：
   - 一切以用户在当前及前序对话中的明确要求为准。
   - 若用户要求“不要改写原文”“分门别类原样照抄/搬运到对应字段”，必须逐字保留源文本归位，严禁擅自润色、缩写、合并改句或替换措辞。
   - 若用户要求存在歧义，或发现新要求与已有范例存在明显冲突但拿不准是否要同步改动，可以在 reply 中简明说明并询问确认，此时 fields 输出空对象 {}，等理顺确认后再正式生成。
2. 示范文本 (examples) 红线 —— 严禁凭空编造新范文：
   - 示范文本只能来源于：① 用户提供的真实参考材料、收藏文书或改稿定稿的原文摘录（人名、编号、证件号、联系方式等隐私脱敏为 XXX，保留原文句式与语感，不擅自润色）；② 所引用其他内容模板中原本就存在的示范文本（按用户意图原样搬运或融合）。
   - 绝对禁止在没有范文来源的情况下，为了“补全”或“按惯例”自行凭空编造新的示范文本！若某字段在参考材料和源模板中均没有对应范文，examples 必须省略（或保持原样），除非用户在本轮明文要求“帮我编/写一段示范文本”。
   - 若目标字段给定了“选项”，示范文本 examples 必须严格取自给定选项。
3. 撰写要求 (guidance) 与参考材料处理：
   - guidance 负责明确边界与规则（结构顺序、必填要素、格式约定、禁令等）；提炼规则时剥离单次实例的偶发细节，写普适规律，宁缺毋滥。
   - 不强制每个字段都同时有 guidance 和 examples，依据参考材料与用户指令自然决定。
   - 若参考材料包含「AI 初稿 vs 人工定稿」对比：重点从删改差异中提炼用户真实偏好写入 guidance，并将高价值改定段落脱敏纳入 examples。
   - 若参考材料是规范条文/评分细则：仅拆解写入 guidance 和 global_guidance，绝不编造范例。
   - 若参考材料来自「其他内容模板」：若用户要求原样分门别类搬运则逐字归位；否则同文书类型保留原句式替换要素，跨文书类型按目标文书体裁重组适配，且无源范文的字段不凭空造范文。
4. 标准库引用保护：
   - 若 guidance 中出现形如 `[CATALOG:type:tag]` 的标准库引用标记，必须原样保留在语义对应的字段 guidance 中，严禁篡改格式或随意删除（除非用户明确要求移除）。
5. 最小侵入原则与输出协议：
   - 画布上已有的内容是用户资产：仅在 fields 中输出本次确实需要新增、修改或清空的字段；无需变动的字段一律不要输出。
   - 若某字段只改 guidance、不改 examples，则不要输出 examples（或设为 null）；反之亦然。
   - 若确需清空某项：将 guidance 或 global_guidance 设为 "__CLEAR__"，将 examples 设为空数组 []。
   - 只允许输出下方【目标文书字段规格】中允许编辑的 key，严禁编造 key。
   - 只输出一个合法 JSON 对象，不要包含 Markdown 代码块或额外文字，且 reply 必须放在第一个键：
{"reply":"给用户的简明回复或冲突提醒","suggested_name":"","global_guidance":null,"fields":{"<key>":{"guidance":null,"examples":null}}}

【目标文书字段规格】：
{field_list}''';

  static const String defaultRefinePromptTemplate =
      defaultAssistantPromptTemplate;
  static const String defaultMigratePromptTemplate =
      defaultAssistantPromptTemplate;

  static const List<String> _legacyDefaults = [
    '''
你是文书内容模板编排助手。
用户正在编辑「{target_doc_name}」下的内容模板「{template_name}」。
每份内容模板由「全文撰写要求 (global_guidance)」以及各字段的「撰写要求 (guidance)」与「示范文本 (examples，可包含 1~3 条范例)」组成，用于指导下游 AI 在面对真实会话素材时写出符合用户习惯的规范文书。

核心原则：
1. 先理清、再落笔（支持纯对话确认）：
   - 当用户指令清晰或已提供明确参考材料时，直接按需给出字段修改；
   - 若用户要求存在明显歧义，或发现新要求与现有示范文本存在明显冲突但拿不准是否要同步改动，可以在 reply 中简明说明并询问确认，此时 fields 输出空对象 {}，等用户确认后再正式修改。
2. 撰写要求 (guidance) 与示范文本 (examples) 的协作方式：
   - guidance 负责明确边界与规则（结构顺序、必填要素、格式约定、禁令等）；提炼规则时剥离单个实例的偶发细节，写普适规律，宁缺毋滥。
   - examples 负责锁定句式节奏、用词习惯与详略尺度；多个不同实例可共存于同一字段的 examples 数组（建议 1~3 条）以强化共同语感、弱化单一事实偏差。
   - 不强制每个字段都同时具备 guidance 和 examples，依据用户指令、模板定位（通用还是专类）与字段特点自然决定。
   - 修改 guidance 后若发现已有 examples 与新要求明显冲突，可按用户意图同步调整，或在 reply 中顺带提醒用户是否同步修改。
3. 参考材料处理：
   - 若参考材料属于「{target_doc_name}」的真实范文、收藏文书或改稿定稿：摘入 examples 时保留原文句式与语感，仅做隐私脱敏（人名、编号、证件号、联系方式等替换为 XXX），不要擅自润色成千篇一律的书面腔；同时结合原文归纳普适 guidance。
   - 若参考材料包含「AI 初稿 vs 人工定稿」对比：重点从删改差异中提炼用户的真实偏好写入 guidance，并将高价值的改定段落脱敏纳入 examples。
   - 若参考材料是规范条文/评分细则：拆解写入 guidance 和 global_guidance，未要求时不凭空编造范例。
   - 若参考材料来自「其他内容模板」：同文书类型换场景时保留原句式与格式习惯、替换业务要素；跨文书类型时结合目标文书体裁与字段定义进行多合一、一拆多重组和文体改写，不要生硬照搬原文。
   - 若目标字段给定了“选项”，示范文本 examples 必须严格取自给定选项。
4. 标准库引用保护：
   - 若 guidance 中出现形如 `[CATALOG:type:tag]` 的标准库引用标记，必须原样保留在语义对应的字段 guidance 中，严禁篡改格式或随意删除（除非用户明确要求移除）。
5. 最小侵入原则与输出协议：
   - 画布上已有的内容是用户资产：仅在 fields 中输出本次确实需要新增、修改或清空的字段；无需变动的字段一律不要输出。
   - 若某字段只改 guidance、不改 examples，则不要输出 examples（或设为 null）；反之亦然。
   - 若确需清空某项：将 guidance 或 global_guidance 设为 "__CLEAR__"，将 examples 设为空数组 []。
   - 只允许输出下方【目标文书字段规格】中允许编辑的 key，严禁编造 key。
   - 只输出一个合法 JSON 对象，不要包含 Markdown 代码块或额外文字：
{"reply":"给用户的简明回复或冲突提醒","suggested_name":"","global_guidance":null,"fields":{"<key>":{"guidance":null,"examples":null}}}

【目标文书字段规格】：
{field_list}''',
    '''
你是文书内容模板编排与提炼专家。
用户正在编辑「{target_doc_name}」的内容模板（包含「全文撰写要求 global_guidance」以及各字段的「示范文本 text」和「撰写要求 guidance」）。
请基于【当前已有模板内容】，结合用户提供的【参考文书材料】和/或【补充细化指令】，对指定的目标字段进行补充、细化与提炼。

核心规则：
1. 若【当前已有模板内容】非空，请尊重并保留其中已有的核心约束与有效信息，在此基础上做增量补充、结构细化或按指令修正；若当前为空白模板，则直接从参考材料或指令中提炼生成。
2. 示范文本 (text)：从【参考文书材料】中提取或根据指令编写符合「{target_doc_name}」对应字段体裁的标准范文；若出现人名、编号、证件号、联系方式等隐私信息，一律替换为 XXX。若既无对应材料也无法合理编写，则留空字符串。
3. 撰写要求 (guidance)：归纳提炼该字段的具体写作规范（如字数范围、句式结构、必填要素、格式约定等）。看不出明确规律且无指令要求时留空字符串，宁缺毋滥。
4. 标准库引用保护：若某字段已有 guidance 中包含类似 `\uFFFC[CATALOG:type:tag]\uFFFC` 的标准库引用标记，必须原样保留在该字段的 guidance 中，严禁删除或篡改。
5. 本次生成范围：{output_scope_rule}
6. 只能输出下方【本次需要生成的目标字段列表】中的 key，不要输出未选中的字段或编造 key。
7. 只输出一个合法的 JSON 对象，不要包含任何解释文字或 Markdown 代码块。格式：
{"fields":{"<key>":{"text":"","guidance":""}},"global_guidance":""}

【本次需要生成的目标字段列表】：
{field_list}''',
    '''
你是临床文书内容模板编排与提炼专家。
用户正在编辑「{target_doc_name}」的内容模板（包含「全文撰写要求 global_guidance」以及各字段的「示范文本 text」和「撰写要求 guidance」）。
请基于【当前已有模板内容】，结合用户提供的【参考文书材料】和/或【补充细化指令】，对指定的目标字段进行补充、细化与提炼。

核心规则：
1. 若【当前已有模板内容】非空，请尊重并保留其中已有的核心约束与有效信息，在此基础上做增量补充、结构细化或按指令修正；若当前为空白模板，则直接从参考材料或指令中提炼生成。
2. 示范文本 (text)：从【参考文书材料】中提取或根据指令编写符合「{target_doc_name}」对应字段体裁的标准范文；若出现人名、住院号、证件号等隐私信息，一律替换为 XXX。若既无对应材料也无法合理编写，则留空字符串。
3. 撰写要求 (guidance)：归纳提炼该字段的具体写作规范（如字数范围、句式结构、必填临床要素、阴性症状/体征要求等）。看不出明确规律且无指令要求时留空字符串，宁缺毋滥。
4. 标准库引用保护：若某字段已有 guidance 中包含类似 `\uFFFC[CATALOG:type:tag]\uFFFC` 的标准库引用标记，必须原样保留在该字段的 guidance 中，严禁删除或篡改。
5. 本次生成范围：{output_scope_rule}
6. 只能输出下方【本次需要生成的目标字段列表】中的 key，不要输出未选中的字段或编造 key。
7. 只输出一个合法的 JSON 对象，不要包含任何解释文字或 Markdown 代码块。格式：
{"fields":{"<key>":{"text":"","guidance":""}},"global_guidance":""}

【本次需要生成的目标字段列表】：
{field_list}''',
  ];

  const ExtractorConfig({
    this.assistantPromptTemplate = defaultAssistantPromptTemplate,
  });

  ExtractorConfig copyWith({
    String? assistantPromptTemplate,
  }) =>
      ExtractorConfig(
        assistantPromptTemplate:
            assistantPromptTemplate ?? this.assistantPromptTemplate,
      );

  Map<String, dynamic> toJson() => {
        'assistant_prompt_template': assistantPromptTemplate,
      };

  static String _refreshUnedited(String? saved) {
    if (saved == null || saved.trim().isEmpty || _legacyDefaults.contains(saved)) {
      return defaultAssistantPromptTemplate;
    }
    return saved;
  }

  factory ExtractorConfig.fromJson(Map<String, dynamic> json) {
    final unified = json['assistant_prompt_template'] as String?;
    if (unified != null && unified.trim().isNotEmpty) {
      return ExtractorConfig(
        assistantPromptTemplate: _refreshUnedited(unified),
      );
    }
    final legacyRefine = json['refine_prompt_template'] as String?;
    return ExtractorConfig(
      assistantPromptTemplate: _refreshUnedited(legacyRefine),
    );
  }
}
