import '../../data/services/api/llm_prompt_config.dart';
import '../../data/services/privacy/privacy_redaction_config.dart';
import '../../data/services/privacy/privacy_redactor.dart';
import '../../domain/models/catalog_definition.dart';
import '../../domain/models/content_template.dart';
import '../../domain/models/message.dart';
import '../../domain/models/patient.dart';
import '../../domain/models/template.dart';
import 'standard_catalog.dart';

/// All raw clinical materials and specifications fed into Generation Engine A.
class GenerationPlan {
  final Template template;
  final ContentTemplate? contentTemplate;
  final Patient patient;
  final List<Message> rawChatStream;
  final List<Message> historicalRecords;

  /// External standard catalog entries grouped by catalogType (e.g. 'diagnosis': [...], 'procedure': [...]).
  final Map<String, List<CatalogItem>> catalogEntriesByType;

  /// Catalog metadata keyed by catalog id, used for display names in prompts.
  final Map<String, CatalogDefinition> catalogs;

  final LlmPromptConfig promptConfig;
  final bool allMaterials;

  /// 用户显式指定的生成字段 key 列表（为 null 表示全量生成）。
  /// 若用户定制了字段子集（isCustomSlotSelection == true），则引擎仅执行包含这些槽位的阶段，且不触发其余字段的自动兜底。
  final Set<String>? selectedSlotKeys;

  /// 用户在生成前最后填写的额外指示/特殊要求/补充病史信息（如："突出患者青霉素过敏"、"着重补充腹部触诊"）
  final String? extraInstructions;

  /// 本次生成显式指定的推理强度覆盖值（null 表示沿用当前模型设置，空字符串表示显式走服务商默认）。
  final String? reasoningEffortOverride;

  /// 是否显式定制了字段选择（即非全量全选）
  bool get isCustomSlotSelection =>
      selectedSlotKeys != null &&
      selectedSlotKeys!.length < template.slots.length;

  /// 生成基准时间（为测试和重现性提供确定性；不传则使用当前时间）
  final DateTime? now;

  /// 出站隐私脱敏配置（默认开启标准档位）
  final PrivacyRedactionConfig privacyConfig;

  /// 预编译的会话级脱敏上下文（可选；若已预先通过本地 NER 编译，则跨阶段直接复用以保持前缀缓存一致）
  final PrivacyRedactionSession? redactionSession;

  /// 是否允许 AI 在输出 JSON 中附带 `_ai_feedback` 留言（默认关闭）。
  final bool aiFeedbackEnabled;

  /// 用户可自定义的「AI 留言」提示词正文（为空时使用默认指引）。
  final String? aiFeedbackPrompt;

  const GenerationPlan({
    required this.template,
    this.contentTemplate,
    required this.patient,
    required this.rawChatStream,
    required this.historicalRecords,
    this.catalogEntriesByType = const {},
    this.catalogs = const {},
    this.promptConfig = const LlmPromptConfig(),
    this.allMaterials = true,
    this.selectedSlotKeys,
    this.extraInstructions,
    this.reasoningEffortOverride,
    this.now,
    this.privacyConfig = PrivacyRedactionConfig.defaults,
    this.redactionSession,
    this.aiFeedbackEnabled = false,
    this.aiFeedbackPrompt,
  });

  GenerationPlan withRedactionSession(PrivacyRedactionSession session) {
    return GenerationPlan(
      template: template,
      contentTemplate: contentTemplate,
      patient: patient,
      rawChatStream: rawChatStream,
      historicalRecords: historicalRecords,
      catalogEntriesByType: catalogEntriesByType,
      catalogs: catalogs,
      promptConfig: promptConfig,
      allMaterials: allMaterials,
      selectedSlotKeys: selectedSlotKeys,
      extraInstructions: extraInstructions,
      reasoningEffortOverride: reasoningEffortOverride,
      now: now,
      privacyConfig: privacyConfig,
      redactionSession: session,
      aiFeedbackEnabled: aiFeedbackEnabled,
      aiFeedbackPrompt: aiFeedbackPrompt,
    );
  }
}
