import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../domain/models/catalog_definition.dart';
import '../../../domain/models/catalog_mention.dart';
import '../../../providers/providers.dart';

enum DiffChangeKind {
  none,
  added,
  modified,
  cleared,
}

/// Tracks a pending AI change for a single text value.
/// Reusable across ContentTemplateEditorPage and RecordReviewPage.
class PendingTextDiff {
  final String beforeText;
  final String afterText;

  const PendingTextDiff({
    required this.beforeText,
    required this.afterText,
  });

  DiffChangeKind get kind {
    final b = beforeText.trim();
    final a = afterText.trim();
    if (b == a) return DiffChangeKind.none;
    if (b.isEmpty && a.isNotEmpty) return DiffChangeKind.added;
    if (b.isNotEmpty && a.isEmpty) return DiffChangeKind.cleared;
    return DiffChangeKind.modified;
  }

  bool get hasChange => kind != DiffChangeKind.none;
}

/// Tracks a pending AI change for a list of examples.
class PendingListDiff {
  final List<String> beforeItems;
  final List<String> afterItems;

  const PendingListDiff({
    required this.beforeItems,
    required this.afterItems,
  });

  List<String> get _cleanBefore =>
      beforeItems.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  List<String> get _cleanAfter =>
      afterItems.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  DiffChangeKind get kind {
    final b = _cleanBefore;
    final a = _cleanAfter;
    if (b.length == a.length) {
      var same = true;
      for (var i = 0; i < b.length; i++) {
        if (b[i] != a[i]) {
          same = false;
          break;
        }
      }
      if (same) return DiffChangeKind.none;
    }
    if (b.isEmpty && a.isNotEmpty) return DiffChangeKind.added;
    if (b.isNotEmpty && a.isEmpty) return DiffChangeKind.cleared;
    return DiffChangeKind.modified;
  }

  bool get hasChange => kind != DiffChangeKind.none;

  String get beforePreviewText {
    final b = _cleanBefore;
    if (b.isEmpty) return '';
    if (b.length == 1) return b.first;
    return [
      for (var i = 0; i < b.length; i++) '${i + 1}. ${b[i]}',
    ].join('\n');
  }
}

/// Top summary bar when there are pending AI changes in the editor.
class DiffSummaryBanner extends StatelessWidget {
  final int addedCount;
  final int modifiedCount;
  final int clearedCount;
  final VoidCallback onAcceptAll;
  final VoidCallback onRevertAll;
  final bool filterChangesOnly;
  final ValueChanged<bool>? onToggleFilterChanges;
  final bool pinned;

  const DiffSummaryBanner({
    super.key,
    required this.addedCount,
    required this.modifiedCount,
    this.clearedCount = 0,
    required this.onAcceptAll,
    required this.onRevertAll,
    this.filterChangesOnly = false,
    this.onToggleFilterChanges,
    this.pinned = false,
  });

  int get totalCount => addedCount + modifiedCount + clearedCount;

  @override
  Widget build(BuildContext context) {
    if (totalCount == 0) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final parts = <String>[];
    if (addedCount > 0) parts.add('新增 $addedCount');
    if (modifiedCount > 0) parts.add('修改 $modifiedCount');
    if (clearedCount > 0) parts.add('清空 $clearedCount');
    final detail = parts.join('，');

    return Container(
      margin: pinned ? EdgeInsets.zero : const EdgeInsets.only(bottom: 14),
      padding: pinned
          ? const EdgeInsets.fromLTRB(14, 9, 14, 9)
          : const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: pinned
          ? BoxDecoration(
              color: Color.alphaBlend(
                cs.primaryContainer.withValues(alpha: 0.42),
                cs.surface,
              ),
              border: Border(
                bottom: BorderSide(
                  color: cs.primary.withValues(alpha: 0.22),
                  width: 1,
                ),
              ),
            )
          : BoxDecoration(
              color: cs.primaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.primary.withValues(alpha: 0.35),
                width: 1.2,
              ),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'AI 已更新 $totalCount 项（$detail）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
              ),
              if (onToggleFilterChanges != null)
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => onToggleFilterChanges!(!filterChangesOnly),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: filterChangesOnly
                          ? cs.primary
                          : cs.surface.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: cs.primary.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Text(
                      filterChangesOnly ? '显示全部' : '仅看变更',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: filterChangesOnly ? cs.onPrimary : cs.primary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    foregroundColor: Colors.red.shade700,
                    backgroundColor: cs.surface.withValues(alpha: 0.75),
                    side: BorderSide(
                      color: Colors.red.shade300,
                    ),
                  ),
                  onPressed: onRevertAll,
                  icon: const Icon(Icons.undo_rounded, size: 15),
                  label: const Text(
                    '全部撤回',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  ),
                  onPressed: onAcceptAll,
                  icon: const Icon(Icons.check_rounded, size: 15),
                  label: const Text(
                    '全部采纳',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact badge + accept/revert actions for a single card or section.
class DiffActionBadge extends StatelessWidget {
  final DiffChangeKind kind;
  final VoidCallback onAccept;
  final VoidCallback onRevert;

  const DiffActionBadge({
    super.key,
    required this.kind,
    required this.onAccept,
    required this.onRevert,
  });

  @override
  Widget build(BuildContext context) {
    if (kind == DiffChangeKind.none) return const SizedBox.shrink();

    final badgeColor = switch (kind) {
      DiffChangeKind.added => Colors.teal,
      DiffChangeKind.modified => Colors.amber.shade800,
      DiffChangeKind.cleared => Colors.red.shade700,
      DiffChangeKind.none => Colors.grey,
    };
    final badgeLabel = switch (kind) {
      DiffChangeKind.added => '新增',
      DiffChangeKind.modified => '已修改',
      DiffChangeKind.cleared => '已清空',
      DiffChangeKind.none => '',
    };

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: badgeColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
          ),
          child: Text(
            badgeLabel,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: badgeColor,
            ),
          ),
        ),
        const SizedBox(width: 4),
        InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onAccept,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check, size: 13, color: Colors.green.shade700),
                const SizedBox(width: 2),
                Text(
                  '采纳',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.green.shade700,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
        InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onRevert,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.red.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.undo, size: 12, color: Colors.red.shade700),
                const SizedBox(width: 2),
                Text(
                  '撤回',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: Colors.red.shade700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Shows the previous value right above an input field when a value was modified or cleared.
class InlineBeforePreviewBox extends ConsumerStatefulWidget {
  final String beforeText;
  final String label;
  final VoidCallback? onRestoreThis;

  const InlineBeforePreviewBox({
    super.key,
    required this.beforeText,
    this.label = '修改前',
    this.onRestoreThis,
  });

  @override
  ConsumerState<InlineBeforePreviewBox> createState() =>
      _InlineBeforePreviewBoxState();
}

class _InlineBeforePreviewBoxState
    extends ConsumerState<InlineBeforePreviewBox> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final catalogNames = {
      for (final c in (ref.watch(catalogsProvider).valueOrNull ??
          const <CatalogDefinition>[]))
        c.id: c.name,
    };
    final displayBefore = CatalogMentionHelper.toDisplayText(
      widget.beforeText.trim(),
      catalogNames: catalogNames,
    );
    if (displayBefore.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: Colors.amber.shade700.withValues(alpha: 0.25),
        ),
      ),
      child: InkWell(
        onTap: () => setState(() => _expanded = !_expanded),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.history_rounded,
                size: 14,
                color: Colors.amber.shade900,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${widget.label}：$displayBefore',
                    maxLines: _expanded ? null : 2,
                    overflow: _expanded
                        ? TextOverflow.visible
                        : TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (widget.onRestoreThis != null) ...[
              const SizedBox(width: 6),
              InkWell(
                onTap: widget.onRestoreThis,
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  child: Text(
                    '还原此项',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Seamless L-shaped (folder-tab) diff picker that visually merges whichever
/// side (Left red = original, Right green = AI new) is selected directly into
/// the full-width live editor panel below, with zero redundant outer wrappers.
class LinkedDiffEditorBox extends ConsumerWidget {
  final String beforeText;
  final String afterText;
  final String beforeLabel;
  final String afterLabel;
  final bool isAfterSelected;
  final VoidCallback onSelectBefore;
  final VoidCallback onSelectAfter;
  final VoidCallback onConfirmSelection;
  final Widget editorChild;

  static const double _gap = 8.0;
  static const double _unselectedBottomGap = 7.0;
  static const double _radius = 10.0;
  static const double _innerRadius = 6.0;
  static const double _strokeWidth = 1.6;

  static const _redFill = Color(0xFFFEF2F2);
  static const _redBorderSoft = Color(0xFFFCA5A5);
  static const _redBorderActive = Color(0xFFDC2626);
  static const _redAccent = Color(0xFFB91C1C);

  static const _greenFill = Color(0xFFECFDF5);
  static const _greenBorderSoft = Color(0xFF86EFAC);
  static const _greenBorderActive = Color(0xFF16A34A);
  static const _greenAccent = Color(0xFF15803D);

  const LinkedDiffEditorBox({
    super.key,
    required this.beforeText,
    required this.afterText,
    this.beforeLabel = '原内容',
    this.afterLabel = 'AI 新版',
    required this.isAfterSelected,
    required this.onSelectBefore,
    required this.onSelectAfter,
    required this.onConfirmSelection,
    required this.editorChild,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalogNames = {
      for (final c in (ref.watch(catalogsProvider).valueOrNull ??
          const <CatalogDefinition>[]))
        c.id: c.name,
    };
    final cleanBefore = CatalogMentionHelper.toDisplayText(
      beforeText.trim(),
      catalogNames: catalogNames,
    );
    final cleanAfter = CatalogMentionHelper.toDisplayText(
      afterText.trim(),
      catalogNames: catalogNames,
    );

    final activeFill = isAfterSelected ? _greenFill : _redFill;
    final activeBorder = isAfterSelected ? _greenBorderActive : _redBorderActive;
    final activeAccent = isAfterSelected ? _greenAccent : _redAccent;

    final leftWidget = isAfterSelected
        ? Padding(
            padding: const EdgeInsets.only(bottom: _unselectedBottomGap),
            child: _UnselectedSideCard(
              label: beforeLabel,
              body: cleanBefore.isEmpty ? '（原为空）' : cleanBefore,
              isPlaceholder: cleanBefore.isEmpty,
              bgColor: _redFill,
              borderColor: _redBorderSoft,
              accentColor: _redAccent,
              actionText: '留原版',
              onTap: onSelectBefore,
            ),
          )
        : _SelectedConnectedTab(
            label: beforeLabel,
            body: cleanBefore.isEmpty ? '（原为空）' : cleanBefore,
            isPlaceholder: cleanBefore.isEmpty,
            isRightTab: false,
            fillColor: _redFill,
            borderColor: _redBorderActive,
            accentColor: _redAccent,
            selectedText: '已选原版',
            radius: _radius,
            innerRadius: _innerRadius,
            strokeWidth: _strokeWidth,
            onTap: onSelectBefore,
          );

    final rightWidget = isAfterSelected
        ? _SelectedConnectedTab(
            label: afterLabel,
            body: cleanAfter.isEmpty ? '（建议清空）' : cleanAfter,
            isPlaceholder: cleanAfter.isEmpty,
            isRightTab: true,
            fillColor: _greenFill,
            borderColor: _greenBorderActive,
            accentColor: _greenAccent,
            selectedText: '已选新版',
            radius: _radius,
            innerRadius: _innerRadius,
            strokeWidth: _strokeWidth,
            onTap: onSelectAfter,
          )
        : Padding(
            padding: const EdgeInsets.only(bottom: _unselectedBottomGap),
            child: _UnselectedSideCard(
              label: afterLabel,
              body: cleanAfter.isEmpty ? '（建议清空）' : cleanAfter,
              isPlaceholder: cleanAfter.isEmpty,
              bgColor: _greenFill,
              borderColor: _greenBorderSoft,
              accentColor: _greenAccent,
              actionText: '留新版',
              onTap: onSelectAfter,
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: leftWidget),
              const SizedBox(width: _gap),
              Expanded(child: rightWidget),
            ],
          ),
        ),
        CustomPaint(
          painter: _ConnectedBodyPainter(
            fillColor: activeFill,
            borderColor: activeBorder,
            connectFromRight: isAfterSelected,
            gap: _gap,
            radius: _radius,
            innerRadius: _innerRadius,
            strokeWidth: _strokeWidth,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      isAfterSelected
                          ? Icons.subdirectory_arrow_left_rounded
                          : Icons.subdirectory_arrow_right_rounded,
                      size: 14,
                      color: activeAccent,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        isAfterSelected
                            ? '当前生效：AI 新版（可直接修改）'
                            : '当前生效：原内容（可直接修改）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: activeAccent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: onConfirmSelection,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: activeAccent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_rounded,
                              size: 13,
                              color: Colors.white,
                            ),
                            SizedBox(width: 3),
                            Text(
                              '确定保留',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                editorChild,
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _UnselectedSideCard extends StatelessWidget {
  final String label;
  final String body;
  final bool isPlaceholder;
  final Color bgColor;
  final Color borderColor;
  final Color accentColor;
  final String actionText;
  final VoidCallback onTap;

  const _UnselectedSideCard({
    required this.label,
    required this.body,
    required this.isPlaceholder,
    required this.bgColor,
    required this.borderColor,
    required this.accentColor,
    required this.actionText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
        decoration: BoxDecoration(
          color: bgColor.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: borderColor),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.radio_button_unchecked,
                        size: 12,
                        color: accentColor,
                      ),
                      const SizedBox(width: 2.5),
                      Text(
                        actionText,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: accentColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              body,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: isPlaceholder
                    ? accentColor.withValues(alpha: 0.65)
                    : const Color(0xFF334155),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectedConnectedTab extends StatelessWidget {
  final String label;
  final String body;
  final bool isPlaceholder;
  final bool isRightTab;
  final Color fillColor;
  final Color borderColor;
  final Color accentColor;
  final String selectedText;
  final double radius;
  final double innerRadius;
  final double strokeWidth;
  final VoidCallback onTap;

  const _SelectedConnectedTab({
    required this.label,
    required this.body,
    required this.isPlaceholder,
    required this.isRightTab,
    required this.fillColor,
    required this.borderColor,
    required this.accentColor,
    required this.selectedText,
    required this.radius,
    required this.innerRadius,
    required this.strokeWidth,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: CustomPaint(
        painter: _ConnectedTabPainter(
          fillColor: fillColor,
          borderColor: borderColor,
          isRightTab: isRightTab,
          radius: radius,
          innerRadius: innerRadius,
          strokeWidth: strokeWidth,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(9, 7, 9, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: accentColor,
                      ),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: borderColor,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.check_circle_rounded,
                          size: 12,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 2.5),
                        Text(
                          selectedText,
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                body,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: isPlaceholder
                      ? accentColor.withValues(alpha: 0.65)
                      : const Color(0xFF0F172A),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConnectedTabPainter extends CustomPainter {
  final Color fillColor;
  final Color borderColor;
  final bool isRightTab;
  final double radius;
  final double innerRadius;
  final double strokeWidth;

  const _ConnectedTabPainter({
    required this.fillColor,
    required this.borderColor,
    required this.isRightTab,
    required this.radius,
    required this.innerRadius,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final d = strokeWidth / 2;
    final r = radius.clamp(d + 1, math.min(w / 2, h)).toDouble();
    final innerR = innerRadius.clamp(0.0, math.max(0.0, h - r)).toDouble();
    final elbowY = h + d - innerR;

    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;

    final fillPath = Path()
      ..moveTo(d, h + 1.0)
      ..lineTo(d, r)
      ..arcToPoint(Offset(r, d), radius: Radius.circular(r - d), clockwise: true)
      ..lineTo(w - r, d)
      ..arcToPoint(
        Offset(w - d, r),
        radius: Radius.circular(r - d),
        clockwise: true,
      )
      ..lineTo(w - d, h + 1.0)
      ..close();
    canvas.drawPath(fillPath, fillPaint);

    final strokePaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final strokePath = Path()
      ..moveTo(d, isRightTab ? elbowY : h)
      ..lineTo(d, r)
      ..arcToPoint(Offset(r, d), radius: Radius.circular(r - d), clockwise: true)
      ..lineTo(w - r, d)
      ..arcToPoint(
        Offset(w - d, r),
        radius: Radius.circular(r - d),
        clockwise: true,
      )
      ..lineTo(w - d, isRightTab ? h : elbowY);
    canvas.drawPath(strokePath, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _ConnectedTabPainter old) =>
      old.fillColor != fillColor ||
      old.borderColor != borderColor ||
      old.isRightTab != isRightTab ||
      old.radius != radius ||
      old.innerRadius != innerRadius ||
      old.strokeWidth != strokeWidth;
}

class _ConnectedBodyPainter extends CustomPainter {
  final Color fillColor;
  final Color borderColor;
  final bool connectFromRight;
  final double gap;
  final double radius;
  final double innerRadius;
  final double strokeWidth;

  const _ConnectedBodyPainter({
    required this.fillColor,
    required this.borderColor,
    required this.connectFromRight,
    required this.gap,
    required this.radius,
    required this.innerRadius,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final d = strokeWidth / 2;
    final r = radius.clamp(d + 1, math.min(w / 4, h / 2)).toDouble();
    final innerR = innerRadius.clamp(0.0, gap).toDouble();

    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;

    final strokePaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    if (connectFromRight) {
      final tabLeftX = (w + gap) / 2 + d;
      final elbowY = d - innerR;

      final fillPath = Path()
        ..moveTo(tabLeftX, elbowY)
        ..arcToPoint(
          Offset(tabLeftX - innerR, d),
          radius: Radius.circular(innerR),
          clockwise: true,
        )
        ..lineTo(r, d)
        ..arcToPoint(
          Offset(d, r),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(d, h - r)
        ..arcToPoint(
          Offset(r, h - d),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - r, h - d)
        ..arcToPoint(
          Offset(w - d, h - r),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - d, -1.0)
        ..lineTo(tabLeftX, -1.0)
        ..close();
      canvas.drawPath(fillPath, fillPaint);

      // Cover any subpixel hairline at the tab-to-body join
      canvas.drawRect(
        Rect.fromLTRB(tabLeftX + d, -1.5, w - strokeWidth, 1.5),
        fillPaint,
      );

      final strokePath = Path()
        ..moveTo(tabLeftX, elbowY)
        ..arcToPoint(
          Offset(tabLeftX - innerR, d),
          radius: Radius.circular(innerR),
          clockwise: true,
        )
        ..lineTo(r, d)
        ..arcToPoint(
          Offset(d, r),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(d, h - r)
        ..arcToPoint(
          Offset(r, h - d),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - r, h - d)
        ..arcToPoint(
          Offset(w - d, h - r),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - d, 0);
      canvas.drawPath(strokePath, strokePaint);
    } else {
      final tabRightX = (w - gap) / 2 - d;
      final elbowY = d - innerR;

      final fillPath = Path()
        ..moveTo(d, -1.0)
        ..lineTo(d, h - r)
        ..arcToPoint(
          Offset(r, h - d),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - r, h - d)
        ..arcToPoint(
          Offset(w - d, h - r),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - d, r)
        ..arcToPoint(
          Offset(w - r, d),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(tabRightX + innerR, d)
        ..arcToPoint(
          Offset(tabRightX, elbowY),
          radius: Radius.circular(innerR),
          clockwise: true,
        )
        ..lineTo(tabRightX, -1.0)
        ..close();
      canvas.drawPath(fillPath, fillPaint);

      // Cover any subpixel hairline at the tab-to-body join
      canvas.drawRect(
        Rect.fromLTRB(strokeWidth, -1.5, tabRightX - d, 1.5),
        fillPaint,
      );

      final strokePath = Path()
        ..moveTo(d, 0)
        ..lineTo(d, h - r)
        ..arcToPoint(
          Offset(r, h - d),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - r, h - d)
        ..arcToPoint(
          Offset(w - d, h - r),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(w - d, r)
        ..arcToPoint(
          Offset(w - r, d),
          radius: Radius.circular(r - d),
          clockwise: false,
        )
        ..lineTo(tabRightX + innerR, d)
        ..arcToPoint(
          Offset(tabRightX, elbowY),
          radius: Radius.circular(innerR),
          clockwise: true,
        );
      canvas.drawPath(strokePath, strokePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ConnectedBodyPainter old) =>
      old.fillColor != fillColor ||
      old.borderColor != borderColor ||
      old.connectFromRight != connectFromRight ||
      old.gap != gap ||
      old.radius != radius ||
      old.innerRadius != innerRadius ||
      old.strokeWidth != strokeWidth;
}
