import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/content_template.dart';
import '../../domain/models/message.dart';
import '../../domain/models/patient.dart';
import '../../domain/models/pipeline_graph.dart';
import '../../domain/models/template.dart';
import '../../domain/models/typing_profile.dart';
import '../repositories/content_template_repository.dart';
import '../repositories/message_repository.dart';
import '../repositories/patient_repository.dart';
import '../repositories/settings_repository.dart';
import '../repositories/template_repository.dart';
import 'media/media_storage.dart';

class SampleDataService {
  static const String samplePatientId = 'sample_patient_demo';
  static const String sampleTemplateId = 'tpl_sample_generic';
  static const String sampleContentTemplateId = 'ctpl_sample_generic';
  static const String sampleDailyProgressTemplateId =
      'tpl_sample_daily_progress';
  static const String sampleDailyGeneralContentId = 'ctpl_sample_daily_general';
  static const String sampleDailyNeuroContentId = 'ctpl_sample_daily_neuro';
  // 早期版本使用过的医疗化示例 ID，升级时一并清理。
  static const List<String> _legacyTemplateIds = [
    'tpl_sample_admission',
  ];
  static const List<String> _legacyContentTemplateIds = [
    'ctpl_sample_admission',
  ];
  static const String keySampleSeeded = 'sample_patient_seeded';
  static const String keySampleVersion = 'sample_data_version';
  static const String currentSampleVersion = '8';

  final PatientRepository patientRepo;
  final MessageRepository messageRepo;
  final TemplateRepository templateRepo;
  final ContentTemplateRepository contentTemplateRepo;
  final SettingsRepository settingsRepo;
  final bool seedMedia;

  SampleDataService({
    required this.patientRepo,
    required this.messageRepo,
    required this.templateRepo,
    required this.contentTemplateRepo,
    required this.settingsRepo,
    this.seedMedia = true,
  });

  /// 检查并在首次运行时注入示例模板、示例会话与示例消息。
  ///
  /// 示例内容为一份真实的结肠息肉内镜与病理材料，用于演示完整整理流程。
  Future<void> ensureSampleData({bool force = false}) async {
    try {
      final version = await settingsRepo.get(keySampleVersion);
      final seeded = await settingsRepo.get(keySampleSeeded);
      if (version == currentSampleVersion && seeded == 'true' && !force) {
        return;
      }

      // 旧版本示例或手动重走教程时，先清理旧的示例数据，避免残留。
      // 若是版本升级触发（非 force）且用户已把示例会话当成真实会话追加了内容，则保留其患者与消息。
      if (version != currentSampleVersion || force) {
        final preserveSamplePatient =
            !force && await _hasUserModifiedSamplePatient();
        final preserveFirstProgressTemplate =
            !force && await _hasUserModifiedFirstProgressTemplate();
        await _cleanupSampleData(
          preserveSamplePatient: preserveSamplePatient,
          preserveFirstProgressTemplate: preserveFirstProgressTemplate,
          cleanDailyProgress: force,
        );
      }

      await _seedSampleTemplateIfNeeded(force: force);
      await _seedSamplePatientAndMessages();

      await settingsRepo.set(keySampleSeeded, 'true');
      await settingsRepo.set(keySampleVersion, currentSampleVersion);
    } catch (e, st) {
      debugPrint('初始化示例数据失败: $e\n$st');
    }
  }

  static const Set<String> _seededTextContents = {
    '来摘息肉的，没什么不舒服，一个月前做的肠镜和病理，都做好的',
    '有冠心病，吃阿司匹林和阿托伐，阿司匹林停6天了',
  };

  Future<bool> _hasUserModifiedSamplePatient() async {
    try {
      final existing = await patientRepo.getById(samplePatientId);
      if (existing == null) return false;
      if (existing.name != '示例会话' ||
          existing.medicalRecordNumber != null ||
          existing.status != PatientStatus.active ||
          existing.extraData.isNotEmpty) {
        return true;
      }
      final msgs = await messageRepo.getAllChronological(samplePatientId);
      if (msgs.length > 4) return true;
      for (final m in msgs) {
        if (m.sender != MessageSender.user) return true;
        if (m.type == MessageType.generatedRecord ||
            m.type == MessageType.voice ||
            m.type == MessageType.document) {
          return true;
        }
        if (m.type == MessageType.text &&
            !_seededTextContents.contains(m.content?.trim() ?? '')) {
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _hasUserModifiedFirstProgressTemplate() async {
    try {
      final existing = await templateRepo.getById(sampleTemplateId);
      if (existing == null) return false;
      // 仅当仍是旧版未改动的「示例病史」（无自定义流程且未新增额外内容模板）时自动替换升级。
      if (existing.name != '示例病史' || existing.pipeline.nodes.isNotEmpty) {
        return true;
      }
      final linkedCts =
          await contentTemplateRepo.getByStructure(sampleTemplateId);
      if (linkedCts.any((c) => c.id != sampleContentTemplateId)) {
        return true;
      }
      return false;
    } catch (_) {
      return true;
    }
  }

  Future<void> _cleanupSampleData({
    bool preserveSamplePatient = false,
    bool preserveFirstProgressTemplate = false,
    bool cleanDailyProgress = false,
  }) async {
    if (!preserveSamplePatient) {
      try {
        await patientRepo.delete(samplePatientId);
      } catch (_) {}
      if (seedMedia) {
        try {
          await MediaStorage.deletePatientMedia(samplePatientId);
        } catch (_) {}
      }
    }
    if (!preserveFirstProgressTemplate) {
      try {
        await contentTemplateRepo.delete(sampleContentTemplateId);
      } catch (_) {}
      try {
        await templateRepo.delete(sampleTemplateId);
      } catch (_) {}
    }
    if (cleanDailyProgress) {
      for (final cid in const [
        sampleDailyGeneralContentId,
        sampleDailyNeuroContentId,
      ]) {
        try {
          await contentTemplateRepo.delete(cid);
        } catch (_) {}
      }
      try {
        await templateRepo.delete(sampleDailyProgressTemplateId);
      } catch (_) {}
    }
    for (final id in _legacyContentTemplateIds) {
      try {
        await contentTemplateRepo.delete(id);
      } catch (_) {}
    }
    for (final id in _legacyTemplateIds) {
      try {
        await templateRepo.delete(id);
      } catch (_) {}
    }
  }

  PipelineGraph _buildFirstProgressPipeline() {
    return PipelineGraph(
      nodes: [
        PipelineNode(
          id: '0c81628c-c6d1-42c7-ac92-312aeb28ed4e',
          label: '起点',
          col: 0,
          row: 0,
          slotKeys: const [],
          group: 0,
        ),
        PipelineNode(
          id: 'b7fc538a-58e9-4ec9-9fda-ac2e481610bf',
          label: '辅检',
          col: 0,
          row: 1,
          slotKeys: const ['辅检'],
          group: 1,
        ),
        PipelineNode(
          id: '13cebb7b-996c-47bb-b5b4-db93880f6b4a',
          label: '专科查体',
          col: 0,
          row: 1,
          slotKeys: const ['查体'],
          group: 1,
        ),
        PipelineNode(
          id: '2fba9952-92b2-445e-9583-ad635e9c7aa1',
          label: '主诉',
          col: 0,
          row: 3,
          slotKeys: const ['主诉'],
          group: 2,
        ),
        PipelineNode(
          id: '0c7cc6b8-b797-40c7-acf6-737ef546d55e',
          label: '现病史',
          col: 0,
          row: 3,
          slotKeys: const ['现病史'],
          group: 2,
        ),
        PipelineNode(
          id: '0e0c66d5-f7ff-4889-a3f1-e3a38b916d91',
          label: '既往史',
          col: 0,
          row: 3,
          slotKeys: const ['既往史'],
          group: 2,
        ),
        PipelineNode(
          id: '3412adc6-f91a-42f5-9244-0a2120c3786b',
          label: '诊断',
          col: 0,
          row: 5,
          slotKeys: const ['诊断'],
          group: 3,
        ),
        PipelineNode(
          id: '548bec72-4330-4abc-9411-5c647f279587',
          label: '诊断依据',
          col: 0,
          row: 5,
          slotKeys: const ['诊断依据'],
          group: 3,
        ),
        PipelineNode(
          id: '289b6d99-4ff7-4a8d-bed9-10ad4bf83939',
          label: '诊疗计划',
          col: 0,
          row: 7,
          slotKeys: const ['诊疗计划'],
          group: 0,
        ),
      ],
      edges: const [
        PipelineEdge(
          from: '0c81628c-c6d1-42c7-ac92-312aeb28ed4e',
          to: 'b7fc538a-58e9-4ec9-9fda-ac2e481610bf',
        ),
        PipelineEdge(
          from: 'b7fc538a-58e9-4ec9-9fda-ac2e481610bf',
          to: '2fba9952-92b2-445e-9583-ad635e9c7aa1',
        ),
        PipelineEdge(
          from: '2fba9952-92b2-445e-9583-ad635e9c7aa1',
          to: '3412adc6-f91a-42f5-9244-0a2120c3786b',
        ),
        PipelineEdge(
          from: '3412adc6-f91a-42f5-9244-0a2120c3786b',
          to: '289b6d99-4ff7-4a8d-bed9-10ad4bf83939',
        ),
      ],
    );
  }

  Future<void> _seedSampleTemplateIfNeeded({bool force = false}) async {
    final existingFirst = await templateRepo.getById(sampleTemplateId);
    if (existingFirst != null) {
      // 检查已存的内置示例模板是否仍包含旧版 {TAB}，若是则平滑升级为 {ENTER}
      final hasTab =
          existingFirst.slots.any((s) => s.postKeys.contains('{TAB}'));
      if (hasTab) {
        final updatedSlots = existingFirst.slots.map((s) {
          final updatedPostKeys =
              s.postKeys.map((k) => k == '{TAB}' ? '{ENTER}' : k).toList();
          return s.copyWith(postKeys: updatedPostKeys);
        }).toList();
        await templateRepo.update(existingFirst.copyWith(slots: updatedSlots));
      }
    }

    final templates = await templateRepo.getAll();
    final hasCustomTemplatesOnly = templates.isNotEmpty &&
        templates.every(
          (t) =>
              t.id != sampleTemplateId &&
              t.id != sampleDailyProgressTemplateId,
        );
    if (!force && hasCustomTemplatesOnly) {
      // 用户已有自己的模板且不依赖示例模板，就不再强行注入默认内置模板，但仍会创建示例会话。
      return;
    }

    // 1. 内置文书类型一：首次病程录（含 4 阶段解析流程 + 通用模板）
    if (existingFirst == null) {
      final firstProgressTemplate = Template(
        id: sampleTemplateId,
        name: '首次病程录',
        version: '1.0',
        slots: const [
          TemplateSlot(
            key: '主诉',
            label: '主诉',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 0,
          ),
          TemplateSlot(
            key: '现病史',
            label: '现病史',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 1,
          ),
          TemplateSlot(
            key: '既往史',
            label: '既往史',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 2,
          ),
          TemplateSlot(
            key: '辅检',
            label: '辅检',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 3,
          ),
          TemplateSlot(
            key: '查体',
            label: '专科查体',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 4,
          ),
          TemplateSlot(
            key: '诊断',
            label: '诊断',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 5,
            catalogType: 'diagnosis',
          ),
          TemplateSlot(
            key: '诊断依据',
            label: '诊断依据',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 6,
          ),
          TemplateSlot(
            key: '诊疗计划',
            label: '诊疗计划',
            type: SlotType.text,
            postKeys: ['{ENTER}'],
            order: 7,
          ),
        ],
        pipeline: _buildFirstProgressPipeline(),
        typingProfiles: [
          TypingProfile(
            id: '0c373f49-f790-4b6d-8efd-39cd95d0bc8e',
            name: '默认',
            keyComboHoldMs: 50,
            postKeySettleMs: 300,
          ),
        ],
      );

      await templateRepo.insert(firstProgressTemplate);

      final firstProgressCt = ContentTemplate(
        id: sampleContentTemplateId,
        structureTemplateId: sampleTemplateId,
        name: '通用模板',
        globalGuidance: '',
        fullExample: '',
        slots: const {
          '主诉': SlotContent(
            guidance:
                '一句话概括主要症状或体征及持续时间，句末用句号；时间用阿拉伯数字直接加时间单位（如2天、3月、半年余），不写汉字数字加量词再跟时间单位；一般最多体现两个主要矛盾；慢性病控制不佳或急性加重从最初发病时间写起。',
          ),
          '现病史': SlotContent(
            guidance:
                '按时间顺序写明发病时间、诱因、主要症状特点、伴随症状及有鉴别意义的阴性症状；既往诊疗经过只提炼关键检查、处理及反应；写明目前病情变化；结尾写“现为求进一步诊治，收治我科病房”，已有明确诊断可写拟“XX诊断”收治我科病房；按实际病种选择症状和阴性描述。',
          ),
          '既往史': SlotContent(
            guidance:
                '按模板要求合并记录平素健康状况（良好/一般/较差）、既往疾病史（慢性病写明病程、关键病情或最高指标、用药及控制情况；若与现病史为同一疾病则写详见现病史）。',
          ),
          '辅检': SlotContent(
            guidance:
                '按照时间、范围、标题、编号、内容，整理罗列所有的辅助检查内容，包括检验，影像，病理，功能学检查等。日期按报告日期，不要申请日期或送检日期，如果没有确切日期，只提供年或者月也可。编号取影像号或者病理号等最有意义的标识符，不要住院号或者排队号等等，如果没有可以略过。最后按照2026.10.01 北京市第一人民医院 胸部CT 影像号123abc 具体内容 的方式整理好，日期从旧到新，旧的先汇报，新的后汇报。除非特别指明，不需要汇报影像的所见，只汇报诊断或者印象或者结论即可。',
          ),
          '查体': SlotContent(
            examples: [
              '神志清，对答清楚，呼吸平稳，口齿清楚。双侧瞳孔等大等圆，对光反应正常。全身皮肤黏膜无黄染。心率63次/分，律齐，未闻及病理性杂音。双肺呼吸音清，未及啰音。腹软，无压痛、反跳痛，肝脾肋下未及。双下肢不肿，四肢肌力V级，肌张力正常。生理反射存在，病理反射未引出。',
            ],
            guidance:
                '写专科查体，围绕主诉、诊断及鉴别诊断选择相应系统或专科检查内容，记录阳性体征和有鉴别意义的阴性体征；一般情况和生命体征按模板要求记录。',
          ),
          '诊断': SlotContent(
            guidance:
                '分条列出诊断，使用连续编号，用逗号分隔；必须从标准库选择符合的诊断，不在标准库提供的诊断原则上不录入，除非有仍成立的既往出院诊断；按主要诊断、与主诉或主要疾病最相关诊断、其他疾病重要程度排序。',
          ),
          '诊断依据': SlotContent(
            guidance:
                '按诊断逐条对应，使用与诊断字段一致的编号；主要疾病及其并发症或合并症的依据可集中描述，其他疾病依据集中描述；依据包括关键病史、专科查体、辅检阳性结果及有鉴别意义的阴性结果；提炼支撑点，避免整段复制现病史和辅检。',
          ),
          '诊疗计划': SlotContent(
            guidance:
                '根据诊断、病情及合并症制定个体化计划，分条列出：完善必要检查以明确诊断和评估病情及并发症；一般治疗、病因或对症治疗及药物方案（剂量、途径、调整依据）；监测和观察指标；护理、饮食、生活方式及健康教育按病种安排；需会诊、转科、手术或介入等注明。按实际病种调整。',
          ),
        },
      );
      await contentTemplateRepo.insert(firstProgressCt);
    }

    // 2. 内置文书类型二：日常病程录（含 日常病程录通用模板 + 神经内科日常模板）
    final latestTemplates = await templateRepo.getAll();
    final hasDailyProgress = latestTemplates.any(
      (t) =>
          t.id == sampleDailyProgressTemplateId ||
          t.name.trim() == '日常病程录',
    );
    if (!hasDailyProgress) {
      final dailyProgressTemplate = Template(
        id: sampleDailyProgressTemplateId,
        name: '日常病程录',
        version: '1.0',
        slots: const [
          TemplateSlot(
            key: '日常病程',
            label: '日常病程',
            type: SlotType.text,
            order: 0,
          ),
        ],
        typingProfiles: [
          TypingProfile(
            id: '393e6377-4227-413b-a39b-0c021e48d892',
            name: '默认',
            keyComboHoldMs: 50,
            postKeySettleMs: 300,
          ),
        ],
      );
      await templateRepo.insert(dailyProgressTemplate);

      final dailyGeneralCt = ContentTemplate(
        id: sampleDailyGeneralContentId,
        structureTemplateId: sampleDailyProgressTemplateId,
        name: '日常病程录通用模板',
        globalGuidance: '',
        fullExample: '',
        slots: const {
          '日常病程': SlotContent(
            examples: [
              '今日查房，患者未诉多尿、多饮，无视物模糊，无头晕头痛，无恶心呕吐，无胸闷气促，无肢体麻木。查体：神志清，精神可，呼吸平稳，双肺呼吸音清，未及啰音，心率78次/分，律齐，腹软，无压痛，双下肢不肿，双足背动脉搏动可，双下肢浅感觉正常。辅助检查：2026.03.12 本院 电解质 血钾3.2mmol/L↓，血钠138mmol/L；2026.03.12 本院 糖化血红蛋白9.8%↑。今日处理：患者查血钾偏低，故予口服氯化钾缓释片1.0g tid补钾治疗；患者全日血糖偏高，调整降糖方案为门冬胰岛素30注射液早12U、晚10U皮下注射。其余治疗同前，密切观察患者生命体征及病情变化，及时处理。',
            ],
            guidance:
                '注意日期，须从所给素材中推断（如体征测量时间、辅助检查报告时间、医嘱下达时间），不得凭空指定。\n'
                '1、症状体征：依据用户提供的信息如实更新当日症状与体征，写明阳性发现及与诊断相关的阴性症状，重点记录主诊断相关查体；无不适者写“无明显不适”。\n'
                '2、辅助检查：整理当日及近期回报的检验、检查结果，按报告时间逐条汇报，注明时间、机构、项目及单位；影像、病理需注明编号，血检不编号；不标注参考范围，仅以↑↓标注异常；有详细描述时只汇报诊断、印象或结论，不写患者姓名；格式如“2026.03.12 上海市第一人民医院 胸部CT平扫 影像号abc123 诊断结论”。\n'
                '3、当日处理：列出末次查房之后到本次文书撰写时拟行或已行的处理，注意判别时间。来源为口述告知或图片转文字的医嘱，逐条写清药名、剂量、用法或操作名称，相同作用的药物可合并书写，当内容较多时则应该适当简略，不提具体药名；若处理与患者症状、体征或辅检结果相关，须写明关联及原因，如“因查血钾3.2mmol/L↓，予口服氯化钾缓释片补钾”“因患者诉胸闷、心率偏快，予……”。当日无新处理时说明继续原方案。\n'
                '4、固定结尾：段末统一写“其余治疗同前，密切观察患者生命体征及病情变化，及时处理。”',
          ),
        },
      );
      await contentTemplateRepo.insert(dailyGeneralCt);

      final dailyNeuroCt = ContentTemplate(
        id: sampleDailyNeuroContentId,
        structureTemplateId: sampleDailyProgressTemplateId,
        name: '神经内科日常模板',
        globalGuidance: '',
        fullExample: '',
        slots: const {
          '日常病程': SlotContent(
            examples: [
              '今日查房，患者未诉头晕头痛，无恶心呕吐，无视物模糊、视物成双，无言语含糊，无饮水呛咳、吞咽困难，无肢体麻木无力，无抽搐及意识障碍。查体：神志清，精神可，言语流利，对答切题，查体合作。双侧瞳孔等大等圆，直径约3mm，对光反射灵敏，双眼球各方向活动充分，无眼震，额纹对称，闭目有力，口角无歪斜，伸舌居中，软腭上抬可，咽反射存在。四肢肌力5级，肌张力正常，四肢腱反射（++），双侧Babinski征、Chaddock征阴性。双下肢深浅感觉正常，指鼻试验、跟膝胫试验稳准，Romberg征阴性。颈软，无抵抗，Kernig征、Brudzinski征阴性。辅助检查：2026.03.12 本院 血脂 低密度脂蛋白4.2mmol/L↑，同型半胱氨酸18.6μmol/L↑；2026.03.12 本院 头颅MR平扫+弥散 影像号XXX 影像诊断：双侧基底节区多发腔隙性脑梗死；2026.03.12 本院 颈动脉超声 影像号XXX 诊断结论：双侧颈动脉硬化并右侧斑块形成。处理：患者查血脂低密度脂蛋白4.2mmol/L↑，予阿托伐他汀钙片20mg qn口服强化调脂、稳定斑块治疗；患者诉入睡困难，予艾司唑仑片1mg睡前口服改善睡眠。其余治疗同前，密切观察患者生命体征及病情变化，及时处理。',
            ],
            guidance:
                '注意日期，须从所给素材中推断（如体征测量时间、辅助检查报告时间、医嘱下达时间），不得凭空指定。\n'
                '1、症状体征：依据用户提供的信息如实更新当日症状与体征，写明阳性发现及与诊断相关的阴性症状（如主诊断为脑血管病时报“无肢体麻木无力、无言语含糊、无饮水呛咳吞咽困难、无意识障碍及抽搐”，主诊断为癫痫相关时报“无抽搐发作、无意识丧失”，主诊断为头晕相关时报“无视物旋转、无恶心呕吐”等）。查体重点记录神经内科专科内容：神志、精神、言语及对答，颅神经（瞳孔大小及对光反射、眼球各向活动与眼震、额纹与闭目力量、口角、伸舌居中、软腭上抬及咽反射），运动系统（四肢肌力、肌张力），腱反射及病理征（Babinski征等），感觉，共济（指鼻、跟膝胫试验、Romberg征）及脑膜刺激征（颈软/颈抵抗、Kernig征、Brudzinski征）；无不适者写“无明显不适”。\n'
                '2、辅助检查：整理当日及近期回报的检验、检查结果，按报告时间逐条汇报，注明时间、机构、项目及单位；影像（头颅CT/MRI、颈动脉及经颅多普勒超声等）、病理需注明编号，血检不编号；不标注参考范围，仅以↑↓标注异常；有详细描述时只汇报诊断、印象或结论，不写患者姓名；格式如“2026.03.12 上海市第一人民医院 头颅MR平扫+弥散 影像号abc123 影像诊断：双侧基底节区多发腔隙性脑梗死”。\n'
                '3、当日处理：列出末次查房之后到本次文书撰写时拟行或已行的处理，注意判别时间。来源为口述告知或图片转文字的医嘱，逐条写清药名、剂量、用法或操作名称，相同作用的药物可合并书写，当内容较多时则应该适当简略，不提具体药名；若处理与患者症状、体征或辅检结果相关，须写明关联及原因，如“因查血脂低密度脂蛋白4.2mmol/L↑，予阿托伐他汀钙片20mg qn强化调脂稳定斑块”“因患者诉入睡困难，予艾司唑仑片1mg睡前口服”。当日无新处理时说明继续原方案。\n'
                '4、固定结尾：段末统一写“其余治疗同前，密切观察患者生命体征及病情变化，及时处理。”',
          ),
        },
      );
      await contentTemplateRepo.insert(dailyNeuroCt);
    }
  }

  Future<void> _seedSamplePatientAndMessages() async {
    final existing = await patientRepo.getById(samplePatientId);
    if (existing != null) {
      final msgs = await messageRepo.getAllChronological(samplePatientId);
      if (msgs.length == 4 && msgs.first.type == MessageType.text) {
        final photos = msgs.where((m) => m.type == MessageType.photo).toList();
        final texts = msgs.where((m) => m.type == MessageType.text).toList();
        if (photos.length == 2 && texts.length == 2) {
          final base = existing.createdAt;
          await messageRepo.update(photos[0].copyWith(createdAt: base.add(const Duration(minutes: 5))));
          await messageRepo.update(photos[1].copyWith(createdAt: base.add(const Duration(minutes: 10))));
          await messageRepo.update(texts[0].copyWith(createdAt: base.add(const Duration(minutes: 15))));
          await messageRepo.update(texts[1].copyWith(createdAt: base.add(const Duration(minutes: 20))));
        }
      }
      return;
    }

    final now = DateTime.now();
    final patient = Patient(
      id: samplePatientId,
      name: '示例会话',
      notes: '结肠息肉内镜与病理示例',
      status: PatientStatus.active,
      createdAt: now.subtract(const Duration(minutes: 30)),
      updatedAt: now,
    );
    await patientRepo.insert(patient);

    // 1. 肠镜检查报告（内置真实示例图片，图在前）
    final colonoscopyDraft = Message(
      patientId: samplePatientId,
      sender: MessageSender.user,
      type: MessageType.photo,
      content: '肠镜检查报告',
      extractedText: '主诉:\n'
          '临床诊断:直肠息肉\n'
          '术前用药:\n'
          '镜下所见:\n'
          '进镜情况:肠道准备差.腔内可见较多粪水,影响部分观察.结肠镜顺利插至回肠末\n'
          '端,粘膜绒毛状.回盲瓣呈唇形,阑尾内口光滑.\n'
          '所见结肠及直肠:横结肠可见散在多枚大小约4-5mm广基息肉,表面充血,乙降交\n'
          '界以远直肠可见散在多发3-4mm扁平息肉,余所见黏膜呈桔红色,光滑湿润,有光\n'
          '泽.黏膜血管纹理呈树枝状,清晰可见.\n'
          '内镜诊断：\n'
          '结直肠多发息肉',
      createdAt: now.subtract(const Duration(minutes: 25)),
    );
    final colonoscopy = await _materializeAsset(
      assetPath: 'assets/sample/sample_colonoscopy.jpg',
      resolveDestPath: () async {
        final dir =
            await MediaStorage.photoDir(samplePatientId, colonoscopyDraft.id);
        return p.join(dir, 'page_001.jpg');
      },
    );
    final m1 = colonoscopy == null
        ? colonoscopyDraft
        : colonoscopyDraft.copyWith(
            filePaths: [colonoscopy.path],
            fileSizes: [colonoscopy.size],
          );

    // 2. 病理检查报告（内置真实示例图片，图在前）
    final pathologyDraft = Message(
      patientId: samplePatientId,
      sender: MessageSender.user,
      type: MessageType.photo,
      content: '病理检查报告',
      extractedText: '送检材料：乙状结肠息肉送\n'
          '临床诊断：乙状结肠息肉性质待查\n'
          '镜下所见：\n'
          '病理诊断：\n'
          '(乙状结肠粘膜）腺瘤性息肉，部分腺体呈低级别上皮内瘤变.',
      createdAt: now.subtract(const Duration(minutes: 20)),
    );
    final pathology = await _materializeAsset(
      assetPath: 'assets/sample/sample_pathology.jpg',
      resolveDestPath: () async {
        final dir =
            await MediaStorage.photoDir(samplePatientId, pathologyDraft.id);
        return p.join(dir, 'page_001.jpg');
      },
    );
    final m2 = pathology == null
        ? pathologyDraft
        : pathologyDraft.copyWith(
            filePaths: [pathology.path],
            fileSizes: [pathology.size],
          );

    // 3. 聊天记录：就诊目的（文字在后）
    final m3 = Message(
      patientId: samplePatientId,
      sender: MessageSender.user,
      type: MessageType.text,
      content: '来摘息肉的，没什么不舒服，一个月前做的肠镜和病理，都做好的',
      createdAt: now.subtract(const Duration(minutes: 12)),
    );

    // 4. 聊天记录：既往史与用药（文字在后）
    final m4 = Message(
      patientId: samplePatientId,
      sender: MessageSender.user,
      type: MessageType.text,
      content: '有冠心病，吃阿司匹林和阿托伐，阿司匹林停6天了',
      createdAt: now.subtract(const Duration(minutes: 6)),
    );

    await messageRepo.insert(m1);
    await messageRepo.insert(m2);
    await messageRepo.insert(m3);
    await messageRepo.insert(m4);
  }

  /// 把打包进 assets 的示例媒体复制到应用媒体目录，供语音/图片组件正常打开。
  Future<({String path, int size})?> _materializeAsset({
    required String assetPath,
    required Future<String> Function() resolveDestPath,
  }) async {
    if (!seedMedia) return null;
    try {
      final data = await rootBundle.load(assetPath);
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final path = await resolveDestPath();
      await File(path).writeAsBytes(bytes, flush: true);
      return (path: path, size: bytes.length);
    } catch (e) {
      debugPrint('示例媒体写入失败($assetPath): $e');
      return null;
    }
  }
}
