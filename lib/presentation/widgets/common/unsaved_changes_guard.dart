import 'package:flutter/material.dart';

enum UnsavedChangesAction { discard, stay, save }

/// 统一的「未保存修改」确认弹窗。
///
/// 当 [showSaveAction] 为 true 时展示三选项（放弃修改 / 继续编辑 / 保存并退出）；
/// 为 false 时仅展示放弃与继续两选项。
Future<UnsavedChangesAction?> showUnsavedChangesDialog(
  BuildContext context, {
  String title = '有未保存的修改',
  String content = '当前修改尚未保存，离开将会丢失修改。',
  String discardLabel = '放弃修改',
  String stayLabel = '继续编辑',
  String saveLabel = '保存并退出',
  bool showSaveAction = true,
}) {
  return showDialog<UnsavedChangesAction>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, UnsavedChangesAction.discard),
          child: Text(discardLabel, style: const TextStyle(color: Colors.red)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, UnsavedChangesAction.stay),
          child: Text(stayLabel),
        ),
        if (showSaveAction)
          FilledButton(
            onPressed: () => Navigator.pop(ctx, UnsavedChangesAction.save),
            child: Text(saveLabel),
          ),
      ],
    ),
  );
}

/// 统一的未保存退出拦截包装器。
///
/// 用法：包裹编辑页或全屏编辑抽屉的 `Scaffold`。
/// - [hasUnsavedChanges] 为 false 时直接放行返回（保留原生右滑返回体验）。
/// - [hasUnsavedChanges] 为 true 时拦截返回并弹出统一确认框：
///   - 「放弃修改」：直接退出当前页。
///   - 「继续编辑」：留在当前页。
///   - 「保存并退出」：执行 [onSave]，仅当返回 `true` 时退出页面（若 [onSave]
///     内部已自行带返回值 pop，可返回 `false` 避免重复 pop）。
class UnsavedChangesGuard extends StatefulWidget {
  final bool hasUnsavedChanges;
  final bool isBusy;
  final Future<bool> Function()? onSave;
  final VoidCallback? onPopConfirmed;
  final String title;
  final String content;
  final String discardLabel;
  final String stayLabel;
  final String saveLabel;
  final Widget child;

  const UnsavedChangesGuard({
    super.key,
    required this.hasUnsavedChanges,
    this.isBusy = false,
    this.onSave,
    this.onPopConfirmed,
    this.title = '有未保存的修改',
    this.content = '当前修改尚未保存，离开将会丢失修改。',
    this.discardLabel = '放弃修改',
    this.stayLabel = '继续编辑',
    this.saveLabel = '保存并退出',
    required this.child,
  });

  @override
  State<UnsavedChangesGuard> createState() => _UnsavedChangesGuardState();
}

class _UnsavedChangesGuardState extends State<UnsavedChangesGuard> {
  bool _handlingPop = false;
  bool _allowPop = false;

  Future<void> _handleBlockedPop() async {
    if (_handlingPop || widget.isBusy) return;
    _handlingPop = true;
    try {
      final action = await showUnsavedChangesDialog(
        context,
        title: widget.title,
        content: widget.content,
        discardLabel: widget.discardLabel,
        stayLabel: widget.stayLabel,
        saveLabel: widget.saveLabel,
        showSaveAction: widget.onSave != null,
      );
      if (!mounted) return;
      if (action == UnsavedChangesAction.discard) {
        _performPop();
      } else if (action == UnsavedChangesAction.save && widget.onSave != null) {
        final shouldPop = await widget.onSave!();
        if (shouldPop && mounted) {
          _performPop();
        }
      }
    } finally {
      if (mounted) {
        _handlingPop = false;
      }
    }
  }

  void _performPop() {
    setState(() => _allowPop = true);
    if (widget.onPopConfirmed != null) {
      widget.onPopConfirmed!();
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _allowPop || (!widget.hasUnsavedChanges && !widget.isBusy),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !widget.isBusy) {
          _handleBlockedPop();
        }
      },
      child: widget.child,
    );
  }
}
