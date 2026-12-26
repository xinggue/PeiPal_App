import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:record/record.dart';

import 'package:peipal/presentation/widgets/common/app_toast.dart';
import '../../../domain/models/message.dart';
import '../../../domain/models/template.dart';
import '../../../domain/models/content_template.dart';
import '../../../data/repositories/message_repository.dart';
import '../../../data/services/media/media_storage.dart';
import '../../../providers/privacy_redaction_provider.dart';
import '../../../providers/providers.dart';
import '../../../providers/quick_generation_presets_provider.dart';
import '../../../providers/storefront_compliance_provider.dart';
import '../../../domain/models/patient.dart';
import '../../../data/services/document_processing_service.dart';
import '../../../domain/models/document_parser_provider.dart';
import '../../../providers/document_parser_provider.dart';
import '../../../providers/document_processing_provider.dart';
import '../../widgets/chat/message_bubble.dart';
import '../../widgets/chat/input_bar.dart';
import '../../widgets/chat/recording_overlay.dart';
import '../../widgets/chat/generation_pending_bubble.dart';
import '../../widgets/chat/manual_prompt_preview_dialog.dart';
import '../../widgets/chat/quick_generation_bar.dart';
import '../../widgets/chat/record_generation_wizard_sheet.dart';
import '../../widgets/chat/record_output_actions.dart';
import '../../widgets/chat/session_info_quick_sheet.dart';
import 'llm_dry_run_preview_page.dart';
import 'generation_run_page.dart';
import '../../../data/services/task/task_center.dart';
import '../../../domain/generation/generation_plan.dart';
import '../../../providers/tutorial_provider.dart';
import '../../widgets/common/asr_key_prompt_dialog.dart';
import '../../widgets/tutorial/tutorial_spotlight_overlay.dart';

class ChatPage extends ConsumerStatefulWidget {
  final String patientId;
  final String? highlightMessageId;

  const ChatPage({
    super.key,
    required this.patientId,
    this.highlightMessageId,
  });

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final _scrollController = ScrollController();
  MessageRepository get _msgRepo => ref.read(messageRepositoryProvider);
  final _inputKey = GlobalKey<ChatInputBarState>();
  final _generateBtnKey = GlobalKey();

  RecordingPhase _recPhase = RecordingPhase.holding;
  TouchTarget _touchTarget = TouchTarget.normal;
  Stream<Amplitude>? _amplitudeStream;
  bool _showOverlay = false;
  bool _hasScrolledToHighlight = false;
  bool _isStartingGeneration = false;
  bool _quickBarDismissed = false;
  Timer? _recordTimer;
  int _recordDurationMs = 0;
  String? _previewWavPath;

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _recordTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _onSendText(String text) async {
    final msg = Message.text(patientId: widget.patientId, content: text);
    await _msgRepo.insert(msg);
    _notifyDataChanged();
  }

  Future<void> _onSendPhotos({
    required List<String> filePaths,
    required List<int> fileSizes,
  }) async {
    final draft = Message.photo(
      patientId: widget.patientId,
      filePaths: filePaths,
      fileSizes: fileSizes,
    );
    final List<String> finalPaths;
    try {
      finalPaths = await MediaStorage.savePhotos(
        widget.patientId,
        draft.id,
        filePaths,
      );
    } catch (e) {
      debugPrint('保存照片到永久目录失败: $e');
      if (mounted) {
        showAppToast(context, '保存照片失败，请重试');
      }
      return;
    }

    final msg = draft.copyWith(filePaths: finalPaths);
    await _msgRepo.insert(msg);
    if (mounted) _notifyDataChanged();

    // 绑定至该图片文书本身进行 OCR，绝不产生多余错位的孤立占位消息
    ref.read(processingServiceProvider.notifier)
        .processOcr(widget.patientId, finalPaths, targetPhotoMsgId: msg.id);
  }

  /// 接收文书装订工作台交付的多份文书批量投递
  Future<void> _onSendDocuments(List<List<String>> documentPhotoBatches) async {
    try {
      for (final paths in documentPhotoBatches) {
        final validPaths = <String>[];
        final sizes = <int>[];
        for (final path in paths) {
          final f = File(path);
          if (await f.exists()) {
            validPaths.add(path);
            sizes.add(await f.length());
          }
        }
        if (validPaths.isEmpty) {
          if (mounted) {
            showAppToast(context, '部分照片文件已失效，请重新选择');
          }
          continue;
        }
        await _onSendPhotos(filePaths: validPaths, fileSizes: sizes);
      }
    } catch (e) {
      if (mounted) {
        showAppToast(context, '导入照片失败：$e');
      }
    }
  }

  Future<void> _onSendVoice({
    required String filePath,
    required int fileSize,
    required int durationMs,
  }) async {
    final draft = Message.voice(
      patientId: widget.patientId,
      filePath: filePath,
      fileSize: fileSize,
      durationMs: durationMs,
    );
    final String finalPath;
    try {
      finalPath = await MediaStorage.saveAudio(
        widget.patientId,
        draft.id,
        filePath,
      );
    } catch (e) {
      debugPrint('保存语音到永久目录失败: $e');
      if (mounted) {
        showAppToast(context, '保存语音失败，请重试');
      }
      return;
    }

    final msg = draft.copyWith(filePaths: [finalPath]);
    await _msgRepo.insert(msg);
    if (mounted) _notifyDataChanged();

    if (!ref.read(asrConfigProvider).isConfigured) {
      if (mounted) {
        await showAsrKeyPromptDialog(context, voiceSaved: true);
      }
      return;
    }

    // Hand off to ProcessingService for async ASR
    ref.read(processingServiceProvider.notifier)
        .processAsr(widget.patientId, finalPath);
  }

  Future<bool> _validateDocument(String path) async {
    try {
      await ref.read(documentParserProvider.notifier).ready;
      final config = ref.read(documentParserProvider).requireValue.activeProvider;
      await DocumentProcessingService.validateFile(path, config);
      return true;
    } catch (e) {
      if (!mounted) return false;
      final message = e is FormatException ? e.message : '文件无法读取，请重新选择';
      if (!DocumentParserProviderConfig.isLocalFile(path)) {
        final openSettings = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('无法发送文件'), content: Text(message),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('关闭')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('文件解析设置'))]));
        if (openSettings == true && mounted) context.push('/settings/document-parser');
      } else { showAppToast(context, message); }
      return false;
    }
  }

  /// Documents keep their original file; only text files are decoded locally.
  Future<void> _onSendFile(String filePath) async {
    if (!await _validateDocument(filePath)) return;
    if (!mounted) return;
    final repo = _msgRepo;
    final processor = ref.read(documentProcessingProvider.notifier);
    String? savedPath;
    var inserted = false;
    try {
      final file = File(filePath);
      final msg = Message.document(patientId: widget.patientId, filePath: filePath,
        fileSize: await file.length(), fileName: file.uri.pathSegments.last);
      final saved = await MediaStorage.saveDocument(widget.patientId, msg.id, filePath);
      savedPath = saved;
      await repo.insert(msg.copyWith(filePaths: [saved]));
      inserted = true;
      if (mounted) _notifyDataChanged();
      unawaited(processor.process(msg.id));
    } catch (e) {
      if (!inserted && savedPath != null) await MediaStorage.deleteDocument(savedPath);
      if (mounted) showAppToast(context, '保存文件失败，请重试');
    }
  }

  void _notifyDataChanged() {
    ref.invalidate(messagesProvider(widget.patientId));
    ref.invalidate(lastMessageProvider(widget.patientId));
    ref.invalidate(patientsProvider);
  }

  Future<void> _openSessionInfoQuickSheet(
    Patient? p, {
    bool autoExtract = false,
  }) async {
    if (p == null) return;
    final msgs = await _msgRepo.getByPatient(widget.patientId, limit: 200);
    if (!mounted) return;
    await SessionInfoQuickSheet.show(
      context,
      patient: p,
      messages: msgs,
      autoExtractOnOpen: autoExtract,
    );
  }

  /// 统一收集病历生成规划（通过三步生成向导收集类型与字段、内容模板、素材范围与要求）
  Future<({Template template, ContentTemplate? contentTemplate, GenerationPlan plan})?>
      _collectGenerationInputs({
    required bool isDryRun,
    QuickGenerationPreset? initialQuickPreset,
  }) async {
    final templates = await ref.read(templateRepositoryProvider).getAll();
    if (!mounted) return null;

    if (templates.isEmpty) {
      showWarningToast(context, '暂无文书类型，请先在菜单中创建文书类型');
      return null;
    }

    // 弹出三步病历生成向导（1.类型与字段 -> 2.内容模板 -> 3.生成要求与总览）
    final wizardResult = await showDialog<GenerationWizardResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => RecordGenerationWizardSheet(
        patientId: widget.patientId,
        isDryRun: isDryRun,
        initialQuickPreset: initialQuickPreset,
      ),
    );

    if (wizardResult == null || !mounted) return null;

    if (!isDryRun) {
      await ref.read(quickGenerationPresetsProvider.notifier).recordUsage(
            template: wizardResult.template,
            contentTemplate: wizardResult.contentTemplate,
            allMaterials: wizardResult.allMaterials,
            selectedSlotKeys: wizardResult.selectedSlotKeys,
            reasoningEffort: wizardResult.reasoningEffort,
          );
      if (!mounted) return null;
    }

    final messages = await _msgRepo.getAllChronological(widget.patientId);
    if (!mounted) return null;
    final lastRecord = messages.lastIndexWhere((m) => m.type == MessageType.generatedRecord);
    final scopedMessages = !wizardResult.allMaterials && lastRecord >= 0 ? messages.sublist(lastRecord + 1) : messages;
    final incomplete = scopedMessages.where((m) => m.documentNeedsAttention).length;
    if (incomplete > 0) {
      final proceed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('文件尚未完整解析'),
        content: Text('有 $incomplete 份文件解析中、失败或仅部分完成。是否仅使用已有的可用内容？'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('返回')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('继续生成'))]));
      if (proceed != true || !mounted) return null;
    }
    final patient =
        await ref.read(patientRepositoryProvider).getById(widget.patientId);
    if (patient == null || !mounted) return null;

    final engine = ref.read(generationEngineProvider);
    final favDiags =
        await ref.read(favoriteDiagnosisRepositoryProvider).getAll();
    if (!mounted) return null;

    await ref.read(llmPromptConfigProvider.notifier).ready;
    await ref.read(privacyRedactionConfigProvider.notifier).ready;
    await ref.read(aiFeedbackEnabledProvider.notifier).ready;
    await ref.read(aiFeedbackPromptProvider.notifier).ready;
    if (!mounted) return null;

    final catalogList = await ref.read(catalogsProvider.future);
    if (!mounted) return null;
    final catalogsById = {for (final c in catalogList) c.id: c};

    final plan = engine.buildPlan(
      template: wizardResult.template,
      contentTemplate: wizardResult.contentTemplate,
      patient: patient,
      chatMessages: messages,
      favoriteDiagnoses: favDiags,
      catalogs: catalogsById,
      promptConfig: ref.read(llmPromptConfigProvider),
      allMaterials: wizardResult.allMaterials,
      selectedSlotKeys: wizardResult.selectedSlotKeys,
      extraInstructions: wizardResult.extraInstructions,
      reasoningEffortOverride: wizardResult.reasoningEffort,
      privacyConfig: ref.read(privacyRedactionConfigProvider),
      aiFeedbackEnabled: ref.read(aiFeedbackEnabledProvider),
      aiFeedbackPrompt: ref.read(aiFeedbackPromptProvider),
    );

    return (
      template: wizardResult.template,
      contentTemplate: wizardResult.contentTemplate,
      plan: plan,
    );
  }

  Future<void> _onGenerateRecord({
    bool forceManual = false,
    QuickGenerationPreset? initialQuickPreset,
  }) async {
    if (_isStartingGeneration) return;
    _isStartingGeneration = true;
    try {
      await _runGenerateRecordFlow(
        forceManual: forceManual,
        initialQuickPreset: initialQuickPreset,
      );
    } finally {
      _isStartingGeneration = false;
    }
  }

  Future<void> _runGenerateRecordFlow({
    bool forceManual = false,
    QuickGenerationPreset? initialQuickPreset,
  }) async {
    final isAiRestricted = ref.read(isChinaAiRestrictedProvider);
    final inputs = await _collectGenerationInputs(
      isDryRun: false,
      initialQuickPreset: initialQuickPreset,
    );
    if (inputs == null || !mounted) return;

    bool useManual = forceManual || isAiRestricted;
    final llmConfig = ref.read(llmConfigProvider);

    // 教程最后一步、或未配置密钥时，在「确认开始生成」弹出方式选择。
    final tutorial = ref.read(tutorialProvider);
    final isTutorialConfirm = tutorial.isActive &&
        tutorial.activeTutorial == TutorialType.basicFlow &&
        tutorial.currentStep == 4;

    final needChoice = !useManual && !llmConfig.isConfigured;

    if (needChoice) {
      if (isTutorialConfirm) {
        ref.read(tutorialProvider.notifier).goToStep(5);
      }
      if (!mounted) return;
      final choice = await _showGenerationModeDialog(
        isTutorial: isTutorialConfirm,
        aiConfigured: llmConfig.isConfigured,
      );
      if (choice == null) {
        if (isTutorialConfirm) {
          ref.read(tutorialProvider.notifier).goToStep(4);
        }
        return;
      }
      if (choice == 'manual') {
        useManual = true;
        if (isTutorialConfirm) {
          await ref.read(tutorialProvider.notifier).completeTutorial();
        }
      } else if (choice == 'has_key') {
        if (isTutorialConfirm) {
          await ref.read(tutorialProvider.notifier).completeTutorial();
        }
        await ref
            .read(tutorialProvider.notifier)
            .startTutorial(TutorialType.aiConfig, step: 1);
        if (mounted) {
          context.go('/patients');
        }
        return;
      } else if (choice == 'no_key') {
        if (isTutorialConfirm) {
          await ref.read(tutorialProvider.notifier).completeTutorial();
        }
        if (mounted) {
          context.push('/settings/api-key-guides');
        }
        return;
      } else if (choice == 'direct_generate') {
        if (isTutorialConfirm) {
          await ref.read(tutorialProvider.notifier).completeTutorial();
        }
      }
    } else if (isTutorialConfirm) {
      await ref.read(tutorialProvider.notifier).completeTutorial();
    }

    if (useManual) {
      final engine = ref.read(generationEngineProvider);
      final redactionSession = await engine.prepareRedactionSession(inputs.plan);
      if (!mounted) return;
      final redactedPlan = inputs.plan.withRedactionSession(redactionSession);
      final taskId = ref.read(taskCenterProvider).startManualGenerationTask(
        plan: redactedPlan,
        patientId: widget.patientId,
        patientName: redactedPlan.patient.name,
      );
      final task = ref.read(taskCenterProvider).getTask(taskId);
      if (task?.manualPrompt != null) {
        Clipboard.setData(ClipboardData(text: task!.manualPrompt!));
      }

      if (mounted && task?.manualPrompt != null) {
        showManualPromptPreviewDialog(
          context: context,
          title: '已整理对话内容 · ${inputs.plan.template.name}',
          promptText: task!.manualPrompt!,
        );
      }
      return;
    }

    // 打开全屏等待与故障恢复界面
    if (!mounted) return;
    final savedMsgId = await Navigator.push<String?>(
      context,
      MaterialPageRoute(
        builder: (_) => GenerationRunPage(
          plan: inputs.plan,
          patientId: widget.patientId,
        ),
      ),
    );

    _notifyDataChanged();

    // 生成全量成功或部分保存成功后，直接打开审核页
    if (savedMsgId != null && mounted) {
      context.push('/patients/${widget.patientId}/records/$savedMsgId/review');
    }
  }

  Future<String?> _showGenerationModeDialog({
    required bool isTutorial,
    required bool aiConfigured,
  }) async {
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isTutorial)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '新手指引 · 5/5',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                ),
              const Row(
                children: [
                  Icon(Icons.play_circle_outline_rounded, color: Colors.amber, size: 22),
                  SizedBox(width: 8),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '最后一步：确认开始生成',
                        maxLines: 1,
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  aiConfigured
                      ? '已配置 AI 接口，你可以直接生成或去调整配置：'
                      : '还没有配置 AI 密钥，请选择接下来的方式：',
                  style: TextStyle(fontSize: 13.5, color: Colors.grey.shade700, height: 1.4),
                ),
                const SizedBox(height: 14),
                if (aiConfigured) ...[
                  _buildModeChoiceCard(
                    ctx: ctx,
                    value: 'direct_generate',
                    icon: Icons.auto_awesome,
                    title: '使用当前 AI 直接生成',
                    badge: '已就绪',
                    subtitle: '在应用内自动整理并生成结果。',
                    bgColor: Colors.teal.withValues(alpha: 0.1),
                    borderColor: Colors.teal.withValues(alpha: 0.45),
                    accentColor: Colors.teal.shade700,
                  ),
                  const SizedBox(height: 10),
                ],
                // 已有 API Key：前往 LLM 配置页
                _buildModeChoiceCard(
                  ctx: ctx,
                  value: 'has_key',
                  icon: Icons.key_rounded,
                  title: aiConfigured ? '去查看或更换密钥' : '已有 Key，去配置',
                  badge: aiConfigured ? null : '去配置',
                  subtitle: '点开「大语言模型」设置页，填入密钥即可使用。',
                  bgColor: scheme.primaryContainer.withValues(alpha: 0.35),
                  borderColor: scheme.primary.withValues(alpha: 0.4),
                  accentColor: scheme.primary,
                ),
                const SizedBox(height: 10),
                // 没有 API Key：进入智谱获取教程
                _buildModeChoiceCard(
                  ctx: ctx,
                  value: 'no_key',
                  icon: Icons.menu_book_rounded,
                  title: '没有 Key，查看教程',
                  badge: '去获取',
                  subtitle: '选择 DeepSeek 或智谱，查看获取教程并一键配置。',
                  bgColor: Colors.indigo.shade50,
                  borderColor: Colors.indigo.shade300,
                  accentColor: Colors.indigo.shade700,
                ),
                const SizedBox(height: 10),
                // 剧情三：手动生成，直接结束
                _buildModeChoiceCard(
                  ctx: ctx,
                  value: 'manual',
                  icon: Icons.copy_all_rounded,
                  title: '手动生成（复制到外部 AI）',
                  badge: '免配置',
                  subtitle: '自动整理内容并复制，粘贴到任意外部 AI 生成后再贴回。',
                  bgColor: Colors.amber.shade50,
                  borderColor: Colors.amber.shade400,
                  accentColor: Colors.amber.shade900,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildModeChoiceCard({
    required BuildContext ctx,
    required String value,
    required IconData icon,
    required String title,
    String? badge,
    required String subtitle,
    required Color bgColor,
    required Color borderColor,
    required Color accentColor,
  }) {
    return KeyPromptOptionCard(
      icon: icon,
      title: title,
      badge: badge,
      subtitle: subtitle,
      bgColor: bgColor,
      borderColor: borderColor,
      accentColor: accentColor,
      onTap: () => Navigator.pop(ctx, value),
    );
  }

  Future<void> _onDryRunTest() async {
    final inputs = await _collectGenerationInputs(isDryRun: true);
    if (inputs == null || !mounted) return;

    final engine = ref.read(generationEngineProvider);
    final stages = await engine.dryRunAsync(inputs.plan);

    if (mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LlmDryRunPreviewPage(
            templateName: inputs.template.name,
            stages: stages,
          ),
        ),
      );
    }
  }

  void _showMessageActions(Message msg, Message? subMsg) {
    final canDelete = msg.sender == MessageSender.user ||
        msg.type == MessageType.asrResult ||
        msg.type == MessageType.ocrResult ||
        msg.type == MessageType.generatedRecord;

    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (msg.type == MessageType.generatedRecord) ...[
              ListTile(
                leading: const Icon(Icons.copy_all_outlined),
                title: const Text('复制全文'),
                onTap: () {
                  Navigator.pop(ctx);
                  RecordOutputActions.copyRecord(
                    context,
                    recordJson: msg.recordJson,
                    title: msg.recordMeta?.templateName,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.file_download_outlined),
                title: const Text('导出为文件'),
                onTap: () {
                  Navigator.pop(ctx);
                  RecordOutputActions.exportRecordFile(
                    context,
                    recordJson: msg.recordJson,
                    title: msg.recordMeta?.templateName,
                  );
                },
              ),
            ],
            if (canDelete)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: Text(
                  msg.type == MessageType.generatedRecord ? '删除此文书记录' : '删除',
                  style: const TextStyle(color: Colors.red),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('确认删除'),
                      content: Text(msg.type == MessageType.generatedRecord
                          ? '确定要删除这份已生成的文书记录吗？\n删除后不可恢复。'
                          : '确定要删除这条消息吗？'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text('取消')),
                        TextButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: const Text('删除',
                                style: TextStyle(color: Colors.red))),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    if (msg.type == MessageType.document) ref.read(documentProcessingProvider.notifier).cancel(msg.id);
                    await _msgRepo.delete(msg.id);
                    if (subMsg != null) await _msgRepo.delete(subMsg.id);
                    try {
                      if (msg.type == MessageType.voice) {
                        for (final f in msg.filePaths) {
                          await MediaStorage.deleteAudio(f);
                        }
                      } else if (msg.type == MessageType.photo) {
                        await MediaStorage.deletePhotos(
                            widget.patientId, msg.id);
                      } else if (msg.type == MessageType.document) {
                        for (final path in msg.filePaths) { await MediaStorage.deleteDocument(path); }
                      }
                    } catch (_) {}
                    _notifyDataChanged();
                  }
                },
              ),
            if (msg.type == MessageType.voice && msg.filePaths.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('重新识别 (ASR)'),
                onTap: () {
                  Navigator.pop(ctx);
                  if (!ref.read(asrConfigProvider).isConfigured) {
                    showAsrKeyPromptDialog(context, voiceSaved: true);
                    return;
                  }
                  ref.read(processingServiceProvider.notifier).processAsr(
                    widget.patientId,
                    msg.filePaths.first,
                    existingMsgId: subMsg?.id,
                  );
                },
              ),
            if (msg.type == MessageType.photo &&
                msg.filePaths.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('重新识别 (OCR)'),
                onTap: () {
                  Navigator.pop(ctx);
                  ref.read(processingServiceProvider.notifier).processOcr(
                    widget.patientId,
                    msg.filePaths,
                    targetPhotoMsgId: msg.id,
                  );
                },
              ),
            if (msg.type == MessageType.document &&
                msg.filePaths.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('重新解析'),
                onTap: () async {
                  Navigator.pop(ctx);
                  if (await _validateDocument(msg.filePaths.first)) {
                    unawaited(ref.read(documentProcessingProvider.notifier).process(msg.id));
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAiRestricted = ref.watch(isChinaAiRestrictedProvider);
    final patient = ref.watch(patientProvider(widget.patientId));
    final messages = ref.watch(messagesProvider(widget.patientId));

    // Listen for ProcessingService ticks → refresh messages from DB
    ref.listen<int>(processingServiceProvider, (previous, next) {
      _notifyDataChanged();
    });

    final runningTask = ref.watch(
      taskCenterProvider.select((tc) => tc.getRunningGenerationForPatient(widget.patientId)),
    );

    return patient.when(
      data: (p) => Stack(
        children: [
          Scaffold(
        appBar: AppBar(
          title: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _openSessionInfoQuickSheet(p),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      p?.name ?? '会话',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.arrow_drop_down_rounded, size: 20),
                ],
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              icon: const Icon(Icons.assignment_outlined, size: 20),
              label: const Text('已生成文书', style: TextStyle(fontWeight: FontWeight.bold)),
              onPressed: () =>
                  context.push('/patients/${widget.patientId}/records'),
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert),
              tooltip: '会话选项',
              onSelected: (val) async {
                if (p == null) return;
                switch (val) {
                  case 'edit':
                    context.push('/patients/${p.id}/edit');
                    break;
                  case 'toggle_status':
                    final newStatus = p.status == PatientStatus.active
                        ? PatientStatus.discharged
                        : PatientStatus.active;
                    final updatedPatient = p.copyWith(
                      status: newStatus,
                    );
                    await ref.read(patientRepositoryProvider).update(updatedPatient);
                    ref.invalidate(patientProvider(p.id));
                    ref.invalidate(patientsProvider);
                    if (context.mounted) {
                      showSuccessToast(
                        context,
                        newStatus == PatientStatus.discharged ? '已标记为归档' : '已恢复为进行中',
                      );
                    }
                    break;
                  case 'delete':
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('删除会话'),
                        content: Text('确定要删除会话「${p.name}」吗？\n所有相关消息、材料与生成的文书都将被永久删除。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: Colors.red),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true) {
                      await ref.read(patientRepositoryProvider).delete(p.id);
                      await MediaStorage.deletePatientMedia(p.id);
                      ref.invalidate(patientsProvider);
                      if (context.mounted) {
                        context.pop();
                      }
                    }
                    break;
                }
              },
              itemBuilder: (ctx) => [
                const PopupMenuItem(
                  value: 'edit',
                  child: Row(
                    children: [
                      Icon(Icons.edit_outlined, size: 18),
                      SizedBox(width: 8),
                      Text('编辑会话信息'),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'toggle_status',
                  child: Row(
                    children: [
                      Icon(
                        p?.status == PatientStatus.active ? Icons.archive_outlined : Icons.unarchive_outlined,
                        size: 18,
                        color: Colors.orange,
                      ),
                      const SizedBox(width: 8),
                      Text(p?.status == PatientStatus.active ? '标记归档' : '恢复进行中'),
                    ],
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline, size: 18, color: Colors.red),
                      SizedBox(width: 8),
                      Text('删除此会话', style: TextStyle(color: Colors.red)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        body: Stack(
          children: [
            Column(
          children: [
            // 后台生成任务常驻提示胶囊（可点击直接切回全屏监控）
            if (runningTask != null)
              InkWell(
                onTap: () {
                  if (runningTask.generationPlan != null) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => GenerationRunPage(
                          plan: runningTask.generationPlan!,
                          patientId: widget.patientId,
                          existingTaskId: runningTask.id,
                        ),
                      ),
                    );
                  }
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  color: Colors.blue.withValues(alpha: 0.12),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '后台生成中: ${runningTask.stageDescription}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.blue,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const Text(
                        '点击查看 ➔',
                        style: TextStyle(fontSize: 11, color: Colors.blue),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: messages.when(
                data: (list) {
                  
                  if (list.isEmpty) {
                    return const Center(
                        child: Text('开始采集信息',
                            style: TextStyle(color: Colors.grey)));
                  }

                  final List<BackgroundTask> runningGenTasks =
                      runningTask != null ? [runningTask] : const <BackgroundTask>[];
                  final int pendingTasksCount = runningGenTasks.length;

                  // 如果有外部传递的 highlightMessageId，且尚未执行滚动，计算目标索引并自动滚动
                  if (widget.highlightMessageId != null && !_hasScrolledToHighlight) {
                    final targetIndex = list.indexWhere((m) =>
                        m.id == widget.highlightMessageId ||
                        (m.recordMeta != null && m.id == widget.highlightMessageId));
                    if (targetIndex >= 0) {
                      _hasScrolledToHighlight = true;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (_scrollController.hasClients) {
                          // reverse: true 下，每个消息大概 100~150px 高度
                          final targetOffset =
                              ((targetIndex + pendingTasksCount) * 110.0).clamp(
                            0.0,
                            _scrollController.position.maxScrollExtent,
                          );
                          _scrollController.animateTo(
                            targetOffset,
                            duration: const Duration(milliseconds: 350),
                            curve: Curves.easeOutCubic,
                          );
                        }
                      });
                    }
                  }

                  final totalCount =
                      ref.watch(patientMessageCountProvider(widget.patientId)).valueOrNull ??
                          list.length;
                  final hasMoreHistory = list.length < totalCount;

                  return ListView.builder(
                        controller: _scrollController,
                        reverse: true,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 12),
                        itemCount: list.length +
                            pendingTasksCount +
                            (hasMoreHistory ? 1 : 0),
                        itemBuilder: (_, i) {
                          // 优先在最底端（最新位置）展示正在生成中或等待贴回的手动挡卡片
                          if (i < pendingTasksCount) {
                            return GenerationPendingBubble(
                              task: runningGenTasks[i],
                            );
                          }

                          final int msgIndex = i - pendingTasksCount;
                          if (hasMoreHistory && msgIndex == list.length) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Center(
                                child: OutlinedButton(
                                  onPressed: () {
                                    ref
                                        .read(chatMessageLimitProvider(
                                                widget.patientId)
                                            .notifier)
                                        .state += 100;
                                  },
                                  child: Text(
                                      '加载更早消息（已显示 ${list.length} / $totalCount 条）'),
                                ),
                              ),
                            );
                          }
                          final msg = list[msgIndex];
                          Message? subMsg;
                          // With reverse:true, newer messages have lower index.
                          // A voice's asrResult is at i-1 (created after the voice).
                          if (msgIndex > 0) {
                            final newer = list[msgIndex - 1];
                            if ((msg.type == MessageType.voice &&
                                    newer.type == MessageType.asrResult) ||
                                (msg.type == MessageType.photo &&
                                    newer.type == MessageType.ocrResult)) {
                              subMsg = newer;
                            }
                          }
                          // Skip sub-messages when they're already shown as paired
                          if (msgIndex + 1 < list.length) {
                            final older = list[msgIndex + 1];
                            if ((older.type == MessageType.voice &&
                                    msg.type == MessageType.asrResult) ||
                                (older.type == MessageType.photo &&
                                    msg.type == MessageType.ocrResult)) {
                              return const SizedBox.shrink();
                            }
                          }
                          // Detect pending processing from DB placeholder state
                          final isPlaceholder = subMsg != null &&
                              ((subMsg.type == MessageType.asrResult &&
                                      (subMsg.transcribedText?.isEmpty ?? true)) ||
                                  (subMsg.type == MessageType.ocrResult &&
                                      (subMsg.extractedText?.isEmpty ?? true)));
                          final ageSeconds = DateTime.now().difference(msg.createdAt).inSeconds;
                          final showPending = isPlaceholder && ageSeconds < 120;
                          final isHighlighted = widget.highlightMessageId != null &&
                              (msg.id == widget.highlightMessageId ||
                                  subMsg?.id == widget.highlightMessageId);

                          return Container(
                            decoration: isHighlighted
                                ? BoxDecoration(
                                    color: Colors.amber.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: Colors.amber.shade400, width: 1.5),
                                  )
                                : null,
                            margin: isHighlighted
                                ? const EdgeInsets.symmetric(vertical: 4, horizontal: 2)
                                : EdgeInsets.zero,
                            child: GestureDetector(
                              onLongPress: () => _showMessageActions(msg, subMsg),
                              child: MessageBubble(
                                message: msg,
                                subMessage: subMsg,
                                showProcessing: showPending,
                                ref: ref,
                              ),
                            ),
                          );
                        },
                      );
                  },
                  loading: () =>
                    const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text('加载失败: $e')),
              ),
            ),
            if (!isAiRestricted && ref.watch(llmDryRunEnabledProvider))
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                color: Colors.amber.withValues(alpha: 0.15),
                child: Row(
                  children: [
                    const Icon(Icons.bug_report_outlined,
                        size: 14, color: Colors.brown),
                    const SizedBox(width: 6),
                    const Text('LLM 提示词监视模式开启中',
                        style: TextStyle(
                            fontSize: 11,
                            color: Colors.brown,
                            fontWeight: FontWeight.bold)),
                    const Spacer(),
                    InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: _onDryRunTest,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.amber[800],
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.visibility,
                                size: 12, color: Colors.white),
                            SizedBox(width: 4),
                            Text('测试 Prompt (试跑)',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (ref.watch(chatQuickPresetsEnabledProvider) && !_quickBarDismissed)
              QuickGenerationBar(
                showTopBorder: true,
                onClose: () => setState(() => _quickBarDismissed = true),
                onSelectPreset: (preset) =>
                    _onGenerateRecord(initialQuickPreset: preset),
              ),
            ChatInputBar(
              key: _inputKey,
              generateButtonKey: _generateBtnKey,
              onSendText: _onSendText,
              onSendPhotos: _onSendPhotos,
              onSendDocuments: _onSendDocuments,
              onSendVoice: _onSendVoice,
              onSendFile: _onSendFile,
              onRecordingHoldingStarted: (stream) {
                _recordTimer?.cancel();
                _recordDurationMs = 0;
                _previewWavPath = null;
                _recordTimer = Timer.periodic(const Duration(milliseconds: 200), (t) {
                  if (mounted && _showOverlay) {
                    setState(() {
                      _recordDurationMs =
                          _inputKey.currentState?.currentDurationMs ?? (t.tick * 200);
                    });
                  }
                });
                setState(() {
                  _amplitudeStream = stream;
                  _recPhase = RecordingPhase.holding;
                  _touchTarget = TouchTarget.normal;
                  _showOverlay = true;
                });
              },
              onTouchTargetChanged: (target) {
                if (mounted) setState(() => _touchTarget = target);
              },
              onHoldingFinished: (lockToWorkbench, cancel) async {
                if (cancel) {
                  _recordTimer?.cancel();
                  if (mounted) setState(() => _showOverlay = false);
                } else if (lockToWorkbench) {
                  // 进入锁定的录音工作台模式（继续录音）
                  if (mounted) {
                    setState(() {
                      _recPhase = RecordingPhase.lockedRecording;
                    });
                  }
                } else {
                  // 正常长按松手后直接发送完成
                  _recordTimer?.cancel();
                  if (mounted) setState(() => _showOverlay = false);
                }
              },
              onGenerateRecord: _onGenerateRecord,
              onManualGenerateRecord:
                  isAiRestricted ? null : () => _onGenerateRecord(forceManual: true),
              onAutofillSessionInfo: () => _openSessionInfoQuickSheet(p, autoExtract: true),
              isAiRestricted: isAiRestricted,
              isDryRunEnabled:
                  isAiRestricted ? false : ref.watch(llmDryRunEnabledProvider),
              onDryRunTest: _onDryRunTest,
            ),
          ],
        ),
        if (_showOverlay && _amplitudeStream != null)
          RecordingOverlay(
            phase: _recPhase,
            currentTouchTarget: _touchTarget,
            amplitudeStream: _amplitudeStream!,
            durationMs: _recordDurationMs,
            audioPath: _previewWavPath,
            onDirectTapCancel: () async {
              _recordTimer?.cancel();
              await _inputKey.currentState?.cancelRecording();
              if (mounted) setState(() => _showOverlay = false);
            },
            onDirectTapLock: () {
              if (mounted) {
                setState(() {
                  _recPhase = RecordingPhase.lockedRecording;
                });
              }
            },
            onStopRecording: () async {
              _recordTimer?.cancel();
              final wav = await _inputKey.currentState?.stopAndPrepareWav();
              if (mounted) {
                setState(() {
                  _previewWavPath = wav;
                  _recPhase = RecordingPhase.stoppedReview;
                });
              }
            },
            onSend: () async {
              _recordTimer?.cancel();
              await _inputKey.currentState?.confirmSendCachedVoice();
              if (mounted) setState(() => _showOverlay = false);
            },
            onCancel: () async {
              _recordTimer?.cancel();
              await _inputKey.currentState?.cancelRecording();
              if (mounted) setState(() => _showOverlay = false);
            },
          ),
      ],
    ),
  ),
        Consumer(
          builder: (context, ref, _) {
            final tutorialState = ref.watch(tutorialProvider);
            if (!tutorialState.isActive ||
                tutorialState.activeTutorial != TutorialType.basicFlow ||
                (tutorialState.currentStep != 3 &&
                    tutorialState.currentStep != 4)) {
              return const SizedBox.shrink();
            }
            if (tutorialState.currentStep == 3) {
              return TutorialSpotlightOverlay(
                highlightLowerHalf: true,
                lowerHalfStart: 0.3,
                pinTooltip: true,
                borderRadius: 18,
                stepTag: '新手指引 · 3/5',
                title: '像微信一样录入材料',
                description:
                    '上方是聊天记录，下方输入框可以打字、按住说话；点「+」展开后还能拍照或发送图片文件。\n语音和图片会自动转成文字。',
                nextButtonLabel: '下一步',
                onNext: () => ref.read(tutorialProvider.notifier).nextStep(),
                onSkip: () => ref.read(tutorialProvider.notifier).skipTutorial(),
              );
            } else {
              return TutorialSpotlightOverlay(
                targetKey: _generateBtnKey,
                targetPadding: 16,
                pinTooltip: true,
                stepTag: '新手指引 · 4/5',
                title: '最后一步：整理生成',
                description: isAiRestricted
                    ? '点击这个按钮会按模板整理会话素材，拼装完整提示词并一键复制，粘贴到外部工具处理后再贴回校对录入。'
                    : '点击这个按钮会打开文书生成指引，依次选择：类型与字段 → 内容模板 → 生成要求。',
                nextButtonLabel: isAiRestricted ? '整理文书' : '开始生成',
                onNext: () => _onGenerateRecord(),
                onSkip: () => ref.read(tutorialProvider.notifier).skipTutorial(),
              );
            }
          },
        ),
      ],
    ),
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Scaffold(
        body: Center(child: Text('加载失败: $e')),
      ),
    );
  }
}
