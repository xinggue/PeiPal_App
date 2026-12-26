import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:peipal/presentation/widgets/common/app_toast.dart';

import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/content_template.dart';
import '../../../domain/models/message.dart';
import '../../../domain/models/patient.dart';
import '../../../domain/models/template.dart';
import '../../../providers/privacy_redaction_provider.dart';
import '../../../providers/providers.dart';

Map<String, String> _decodeRecordJsonMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return {
        for (final e in decoded.entries)
          e.key.toString(): e.value?.toString() ?? '',
      };
    }
  } catch (_) {}
  return const {};
}

bool _recordHasManualEdits(Message r) {
  final orig = r.recordMeta?.aiOriginalValues;
  if (orig == null || orig.isEmpty) return false;
  final current = _decodeRecordJsonMap(r.recordJson);
  for (final k in {...orig.keys, ...current.keys}) {
    if ((orig[k] ?? '').trim() != (current[k] ?? '').trim()) return true;
  }
  return false;
}

class _SessionPreview {
  final int textCount;
  final int audioCount;
  final int imageCount;
  final int recordCount;
  final List<({String tag, String text})> snippets;

  const _SessionPreview({
    required this.textCount,
    required this.audioCount,
    required this.imageCount,
    required this.recordCount,
    required this.snippets,
  });

  bool get hasMaterials => textCount + audioCount + imageCount > 0;
}

/// Dedicated sheet for running an in-memory dry-run against a historical
/// patient session using the current unsaved editor draft (zero DB writes).
class TemplateDryRunSheet extends ConsumerStatefulWidget {
  final Template structureTemplate;
  final ContentTemplate draftContentTemplate;
  final String? savedContentTemplateId;
  final Patient? initialPatient;
  final Message? initialBaseline;

  const TemplateDryRunSheet({
    super.key,
    required this.structureTemplate,
    required this.draftContentTemplate,
    this.savedContentTemplateId,
    this.initialPatient,
    this.initialBaseline,
  });

  @override
  ConsumerState<TemplateDryRunSheet> createState() =>
      _TemplateDryRunSheetState();
}

class _TemplateDryRunSheetState extends ConsumerState<TemplateDryRunSheet> {
  bool _loadingSessions = true;
  List<Patient> _patients = const [];
  Set<String> _usedPatientIds = const {};
  final Map<String, _SessionPreview> _previews = {};
  final Set<String> _expandedPatientIds = {};

  // Dry-run execution state
  Patient? _runningPatient;
  bool _isRunning = false;
  String _stageStatus = '';
  CancelToken? _cancelToken;
  Map<String, String>? _dryRunOutputs;
  Map<String, String>? _baselineOutputs;
  String? _baselineLabel;

  @override
  void initState() {
    super.initState();
    _loadData();
    if (widget.initialPatient != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _runDryRunForPatient(
          widget.initialPatient!,
          explicitBaseline: widget.initialBaseline,
        );
      });
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _loadData() async {
    final patients = await ref.read(patientRepositoryProvider).getAll();
    final usedIds = <String>{};
    if (widget.savedContentTemplateId != null &&
        widget.savedContentTemplateId!.isNotEmpty) {
      try {
        final records = await ref
            .read(messageRepositoryProvider)
            .getRecordsByContentTemplate(widget.savedContentTemplateId!);
        usedIds.addAll(records.map((r) => r.patientId));
      } catch (_) {}
    }
    if (!mounted) return;

    final sortedPatients = List<Patient>.from(patients)
      ..sort((a, b) {
        final aUsed = usedIds.contains(a.id) ? 0 : 1;
        final bUsed = usedIds.contains(b.id) ? 0 : 1;
        if (aUsed != bUsed) return aUsed.compareTo(bUsed);
        return b.updatedAt.compareTo(a.updatedAt);
      });

    // Build lightweight previews for recent sessions in parallel.
    final previewTargets = sortedPatients.take(30).toList();
    final msgRepo = ref.read(messageRepositoryProvider);
    final loadedPreviews = <String, _SessionPreview>{};
    await Future.wait(
      previewTargets.map((p) async {
        try {
          final msgs = await msgRepo.getByPatient(p.id, limit: 30);
          loadedPreviews[p.id] = _buildSessionPreview(msgs);
        } catch (_) {}
      }),
    );

    if (!mounted) return;
    setState(() {
      _patients = sortedPatients;
      _usedPatientIds = usedIds;
      _previews.addAll(loadedPreviews);
      _loadingSessions = false;
    });
  }

  _SessionPreview _buildSessionPreview(List<Message> msgs) {
    var textCount = 0;
    var audioCount = 0;
    var imageCount = 0;
    var recordCount = 0;
    final snippets = <({String tag, String text})>[];

    for (final m in msgs) {
      switch (m.type) {
        case MessageType.text:
          textCount++;
          final t = (m.content ?? '').trim();
          if (t.isNotEmpty && snippets.length < 5) {
            snippets.add((tag: '文字', text: t));
          }
        case MessageType.voice:
          audioCount++;
          final t = (m.transcribedText ?? m.content ?? '').trim();
          if (t.isNotEmpty && snippets.length < 5) {
            snippets.add((tag: '语音', text: t));
          }
        case MessageType.asrResult:
          final t = (m.transcribedText ?? m.content ?? '').trim();
          if (t.isNotEmpty && snippets.length < 5) {
            snippets.add((tag: '语音转写', text: t));
          }
        case MessageType.photo:
        case MessageType.document:
          imageCount++;
          final t = m.type == MessageType.document
              ? m.usableDocumentText
              : (m.extractedText ?? m.content ?? '').trim();
          if (t.isNotEmpty && snippets.length < 5) {
            snippets.add((tag: m.type == MessageType.document ? '文档' : '图片', text: t));
          }
        case MessageType.ocrResult:
          final t = (m.extractedText ?? m.content ?? '').trim();
          if (t.isNotEmpty && snippets.length < 5) {
            snippets.add((tag: '图文识别', text: t));
          }
        case MessageType.generatedRecord:
          recordCount++;
      }
    }

    // If no input text snippets found, fall back to a brief preview of existing record.
    if (snippets.isEmpty) {
      for (final m in msgs) {
        if (m.type == MessageType.generatedRecord) {
          final fields = _decodeRecordJsonMap(m.recordJson);
          final firstVal = fields.values
              .map((v) => v.trim())
              .firstWhere((v) => v.isNotEmpty, orElse: () => '');
          if (firstVal.isNotEmpty) {
            snippets.add((tag: '已有文书', text: firstVal));
            break;
          }
        }
      }
    }

    return _SessionPreview(
      textCount: textCount,
      audioCount: audioCount,
      imageCount: imageCount,
      recordCount: recordCount,
      snippets: snippets,
    );
  }

  Future<void> _ensurePreviewLoaded(String patientId) async {
    if (_previews.containsKey(patientId)) return;
    try {
      final msgs = await ref
          .read(messageRepositoryProvider)
          .getByPatient(patientId, limit: 30);
      if (!mounted) return;
      setState(() {
        _previews[patientId] = _buildSessionPreview(msgs);
      });
    } catch (_) {}
  }

  Future<void> _runDryRunForPatient(
    Patient patient, {
    Message? explicitBaseline,
  }) async {
    if (_isRunning) return;
    if (!ref.read(llmConfigProvider).isConfigured) {
      showAppToast(context, '请先在设置中配置 API 密钥');
      return;
    }

    final cancelToken = CancelToken();
    setState(() {
      _runningPatient = patient;
      _isRunning = true;
      _stageStatus = '正在加载会话素材…';
      _cancelToken = cancelToken;
      _dryRunOutputs = null;
      _baselineOutputs = null;
      _baselineLabel = null;
    });

    try {
      final messages = await ref
          .read(messageRepositoryProvider)
          .getAllChronological(patient.id);
      final favs = await ref.read(catalogEntryRepositoryProvider).getAll();
      final catalogList =
          ref.read(catalogsProvider).valueOrNull ?? const <CatalogDefinition>[];
      await ref.read(llmPromptConfigProvider.notifier).ready;
      if (!mounted) return;

      Message? baseline = explicitBaseline;
      if (baseline == null) {
        for (final m in messages.reversed) {
          if (m.type == MessageType.generatedRecord &&
              m.templateId == widget.structureTemplate.id &&
              (m.recordJson?.trim().isNotEmpty ?? false)) {
            baseline = m;
            break;
          }
        }
      }

      final filteredMessages = baseline == null
          ? messages
          : messages.where((m) => m.id != baseline!.id).toList();

      await ref.read(privacyRedactionConfigProvider.notifier).ready;
      final engine = ref.read(generationEngineProvider);
      final plan = engine.buildPlan(
        template: widget.structureTemplate,
        contentTemplate: widget.draftContentTemplate,
        patient: patient,
        chatMessages: filteredMessages,
        favoriteDiagnoses: favs,
        catalogs: {for (final c in catalogList) c.id: c},
        promptConfig: ref.read(llmPromptConfigProvider),
        allMaterials: true,
        privacyConfig: ref.read(privacyRedactionConfigProvider),
        aiFeedbackEnabled: false,
      );

      final result = await engine.executePlan(
        plan,
        cancelToken: cancelToken,
        onProgress: (title, cur, total) {
          if (mounted) {
            setState(() => _stageStatus = '试生成中（$cur/$total）：$title');
          }
        },
      );

      if (!mounted) return;
      final df = DateFormat('MM-dd HH:mm');
      setState(() {
        _dryRunOutputs = result.fieldValues;
        if (baseline != null) {
          _baselineOutputs = _decodeRecordJsonMap(baseline.recordJson);
          _baselineLabel =
              '会话已有定稿（${df.format(baseline.createdAt.toLocal())}）';
        }
      });
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        if (mounted) showAppToast(context, '已取消试生成');
      } else if (mounted) {
        showAppToast(context, '试生成失败: ${e.message ?? e}');
      }
    } catch (e) {
      if (mounted) {
        showAppToast(context, '试生成失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _isRunning = false;
          _cancelToken = null;
          _stageStatus = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final maxH = MediaQuery.sizeOf(context).height * 0.85;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Icon(
                    Icons.play_circle_outline_rounded,
                    size: 19,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '选会话试生成',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_dryRunOutputs != null && !_isRunning)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => setState(() {
                        _dryRunOutputs = null;
                        _baselineOutputs = null;
                        _runningPatient = null;
                      }),
                      child: const Text('换个会话'),
                    ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      _cancelToken?.cancel();
                      Navigator.pop(context);
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: _isRunning
                  ? _buildRunningView(cs)
                  : _dryRunOutputs != null
                      ? _buildResultView(cs)
                      : _loadingSessions
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 40),
                              child: Center(child: CircularProgressIndicator()),
                            )
                          : _buildSessionPicker(cs),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRunningView(ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(strokeWidth: 2.5),
          const SizedBox(height: 14),
          Text(
            _stageStatus.isEmpty ? '正在试生成当前草稿…' : _stageStatus,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: cs.primary,
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton(
            onPressed: () => _cancelToken?.cancel(),
            child: const Text('取消试生成'),
          ),
        ],
      ),
    );
  }

  Widget _buildSessionPicker(ColorScheme cs) {
    if (_patients.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 36),
        child: Center(child: Text('暂无可用历史会话')),
      );
    }

    final df = DateFormat('MM-dd HH:mm');
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
      itemCount: _patients.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final p = _patients[i];
        final used = _usedPatientIds.contains(p.id);
        final preview = _previews[p.id];
        final expanded = _expandedPatientIds.contains(p.id);

        final countParts = <String>[
          if (preview != null && preview.textCount > 0)
            '文字 ${preview.textCount}',
          if (preview != null && preview.audioCount > 0)
            '语音 ${preview.audioCount}',
          if (preview != null && preview.imageCount > 0)
            '图文 ${preview.imageCount}',
          if (preview != null && preview.recordCount > 0)
            '文书 ${preview.recordCount}',
        ];

        return Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: used
                  ? cs.primary.withValues(alpha: 0.35)
                  : cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top row: Name + used badge + timestamp
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (used) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '用过此模板',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                                color: cs.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Text(
                    df.format(p.updatedAt.toLocal()),
                    style: TextStyle(
                      fontSize: 11,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),

              if (p.notes != null && p.notes!.trim().isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  p.notes!.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ],

              // Material counts strip
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: countParts.isNotEmpty
                    ? [
                        for (final part in countParts)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest
                                  .withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              part,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ]
                    : [
                        Text(
                          preview == null ? '点击展开预览素材' : '暂无对话素材',
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                          ),
                        ),
                      ],
              ),

              // Material text preview box
              if (preview != null && preview.snippets.isNotEmpty) ...[
                const SizedBox(height: 7),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() {
                    if (expanded) {
                      _expandedPatientIds.remove(p.id);
                    } else {
                      _expandedPatientIds.add(p.id);
                    }
                  }),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final item in (expanded
                            ? preview.snippets
                            : preview.snippets.take(1))) ...[
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '[${item.tag}] ',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                                TextSpan(
                                  text: item.text.replaceAll('\n', ' '),
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.35,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            maxLines: expanded ? 4 : 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (expanded && item != preview.snippets.last)
                            const SizedBox(height: 4),
                        ],
                        if (preview.snippets.length > 1 ||
                            preview.snippets.first.text.length > 60) ...[
                          const SizedBox(height: 3),
                          Text(
                            expanded
                                ? '收起预览 ▲'
                                : '展开素材预览 (共 ${preview.snippets.length} 条) ▼',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ] else if (preview == null) ...[
                const SizedBox(height: 4),
                InkWell(
                  onTap: () => _ensurePreviewLoaded(p.id),
                  child: Text(
                    '加载素材预览',
                    style: TextStyle(fontSize: 11.5, color: cs.primary),
                  ),
                ),
              ],

              // Action row
              const SizedBox(height: 6),
              Row(
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () {
                      Navigator.pop(context);
                      context.push('/patients/${p.id}/chat');
                    },
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 15,
                    ),
                    label: const Text(
                      '进入会话',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  const Spacer(),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: () => _runDryRunForPatient(p),
                    icon: const Icon(Icons.play_arrow_rounded, size: 16),
                    label: const Text(
                      '试生成',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildResultView(ColorScheme cs) {
    final outputs = _dryRunOutputs!;
    final baseline = _baselineOutputs;
    final slots = widget.structureTemplate.sortedSlots;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '试生成会话：${_runningPatient?.name ?? ""}（仅预览，未写入原会话）'
            '${_baselineLabel != null ? "\n对比基准：$_baselineLabel" : ""}',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ),
        for (final s in slots) ...[
          _buildDryRunFieldCard(
            cs,
            label: s.label,
            newText: (outputs[s.key] ?? '').trim(),
            oldText: baseline == null ? null : (baseline[s.key] ?? '').trim(),
          ),
        ],
      ],
    );
  }

  Widget _buildDryRunFieldCard(
    ColorScheme cs, {
    required String label,
    required String newText,
    String? oldText,
  }) {
    final changed = oldText != null && oldText != newText;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: changed
              ? cs.primary.withValues(alpha: 0.45)
              : cs.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (changed) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '有变化',
                    style: TextStyle(fontSize: 10.5, color: cs.primary),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            newText.isEmpty ? '（空）' : newText,
            style: const TextStyle(fontSize: 13, height: 1.45),
          ),
          if (changed && oldText.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '原定稿',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    oldText,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Dedicated sheet showing historical records generated by this content
/// template, with inline structured field previews and one-tap entry to
/// the record review page or source chat session.
class TemplateLinkedRecordsSheet extends ConsumerStatefulWidget {
  final Template structureTemplate;
  final String contentTemplateId;
  final ContentTemplate? draftContentTemplate;
  final bool allowDryRun;

  const TemplateLinkedRecordsSheet({
    super.key,
    required this.structureTemplate,
    required this.contentTemplateId,
    this.draftContentTemplate,
    this.allowDryRun = false,
  });

  @override
  ConsumerState<TemplateLinkedRecordsSheet> createState() =>
      _TemplateLinkedRecordsSheetState();
}

class _TemplateLinkedRecordsSheetState
    extends ConsumerState<TemplateLinkedRecordsSheet> {
  bool _loading = true;
  List<Message> _records = const [];
  Map<String, Patient> _patientMap = const {};
  final Set<String> _expandedRecordIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final patients = await ref.read(patientRepositoryProvider).getAll();
    final records = await ref
        .read(messageRepositoryProvider)
        .getRecordsByContentTemplate(widget.contentTemplateId);
    if (!mounted) return;
    setState(() {
      _patientMap = {for (final p in patients) p.id: p};
      _records = records;
      _loading = false;
    });
  }

  List<({String label, String value})> _extractOrderedFields(Message r) {
    final raw = _decodeRecordJsonMap(r.recordJson);
    if (raw.isEmpty) return const [];
    final result = <({String label, String value})>[];
    final seen = <String>{};

    for (final slot in widget.structureTemplate.sortedSlots) {
      final v = (raw[slot.key] ?? '').trim();
      if (v.isNotEmpty) {
        result.add((label: slot.label, value: v));
        seen.add(slot.key);
      }
    }
    for (final entry in raw.entries) {
      if (seen.contains(entry.key)) continue;
      final v = entry.value.trim();
      if (v.isNotEmpty) {
        result.add((label: entry.key, value: v));
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final maxH = MediaQuery.sizeOf(context).height * 0.85;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Icon(
                    Icons.description_outlined,
                    size: 19,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '已生成文书 (${_records.length})',
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : _records.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 40),
                          child: Center(child: Text('暂无使用该内容模板生成的文书')),
                        )
                      : _buildRecordsList(cs),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecordsList(ColorScheme cs) {
    final df = DateFormat('yyyy-MM-dd HH:mm');
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
      itemCount: _records.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final r = _records[i];
        final p = _patientMap[r.patientId];
        final meta = r.recordMeta;
        final hasEdits = _recordHasManualEdits(r);
        final fields = _extractOrderedFields(r);
        final expanded = _expandedRecordIds.contains(r.id);
        final visibleFields = expanded ? fields : fields.take(3).toList();

        return Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header row: Patient name + star + manual-edit badge + time
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          p?.name ?? '未知会话',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (meta?.isStarred == true)
                          const Icon(
                            Icons.star_rounded,
                            size: 15,
                            color: Colors.amber,
                          ),
                        if (meta?.starNote?.trim().isNotEmpty == true)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              meta!.starNote!.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: Colors.amber.shade900,
                              ),
                            ),
                          ),
                        if (hasEdits)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '有手动修改',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: cs.primary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Text(
                    df.format(r.createdAt.toLocal()),
                    style: TextStyle(
                      fontSize: 11,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),

              // Structured field content preview
              if (fields.isNotEmpty) ...[
                const SizedBox(height: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() {
                    if (expanded) {
                      _expandedRecordIds.remove(r.id);
                    } else {
                      _expandedRecordIds.add(r.id);
                    }
                  }),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final f in visibleFields) ...[
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '${f.label}：',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurface,
                                  ),
                                ),
                                TextSpan(
                                  text: expanded
                                      ? f.value
                                      : f.value.replaceAll('\n', ' '),
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            maxLines: expanded ? null : 2,
                            overflow: expanded
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                          ),
                          if (f != visibleFields.last)
                            const SizedBox(height: 5),
                        ],
                        if (fields.length > 3 ||
                            visibleFields.any((f) => f.value.length > 60)) ...[
                          const SizedBox(height: 5),
                          Text(
                            expanded
                                ? '收起内容 ▲'
                                : '展开全部字段 (共 ${fields.length} 项) ▼',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],

              // Action buttons
              const SizedBox(height: 6),
              Row(
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () {
                      Navigator.pop(context);
                      context.push('/patients/${r.patientId}/chat');
                    },
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 15,
                    ),
                    label: const Text(
                      '进入会话',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  if (widget.allowDryRun &&
                      p != null &&
                      widget.draftContentTemplate != null)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () {
                        final nav = Navigator.of(context);
                        final hostContext = nav.context;
                        nav.pop();
                        showModalBottomSheet<void>(
                          context: hostContext,
                          isScrollControlled: true,
                          useSafeArea: true,
                          builder: (_) => TemplateDryRunSheet(
                            structureTemplate: widget.structureTemplate,
                            draftContentTemplate: widget.draftContentTemplate!,
                            savedContentTemplateId: widget.contentTemplateId,
                            initialPatient: p,
                            initialBaseline: r,
                          ),
                        );
                      },
                      icon: const Icon(Icons.play_arrow_rounded, size: 15),
                      label: const Text(
                        '试生成对比',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  const Spacer(),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                    ),
                    onPressed: () {
                      Navigator.pop(context);
                      context.push(
                        '/patients/${r.patientId}/records/${r.id}/review',
                      );
                    },
                    icon: const Icon(Icons.open_in_new_rounded, size: 14),
                    label: const Text(
                      '打开审阅页',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
