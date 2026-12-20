import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/services/ble/ble_auth_protocol.dart';
import '../../../data/services/ble/ble_service.dart';
import '../../../data/services/ble/timing_params.dart';
import '../common/app_toast.dart';

final _alnumFormatter = FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]'));

/// 弹出输入编码模式选择底部面板（6 种免驱 USB-HID 模式）。
Future<void> showInputModePickerSheet(
  BuildContext context, {
  required KeyboardInputMode current,
  required ValueChanged<KeyboardInputMode> onSelected,
}) async {
  final scheme = Theme.of(context).colorScheme;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 10),
          child: Text(
            '输入编码',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
        for (final mode in KeyboardInputMode.values)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            selected: mode == current,
            selectedTileColor: scheme.primary.withValues(alpha: 0.08),
            title: Text(
              mode.label,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: mode == current ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
            subtitle: mode.requirementHint.isEmpty
                ? null
                : Text(
                    mode.requirementHint,
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
            trailing: mode == current
                ? Icon(Icons.check, color: scheme.primary, size: 20)
                : null,
            onTap: () {
              Navigator.of(ctx).pop();
              if (mode != current) onSelected(mode);
            },
          ),
      ],
    ),
  );
}

/// 弹出密码输入验证对话框（控制器生命周期严格绑定对话框 State，避免退场动画提前 dispose）。
Future<String?> _promptPasswordDialog(
  BuildContext context, {
  required String title,
  String confirmLabel = '确认',
  String? hint,
  bool destructive = false,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _PasswordPromptDialog(
      title: title,
      confirmLabel: confirmLabel,
      hint: hint,
      destructive: destructive,
    ),
  );
}

class _PasswordPromptDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final String? hint;
  final bool destructive;

  const _PasswordPromptDialog({
    required this.title,
    required this.confirmLabel,
    this.hint,
    this.destructive = false,
  });

  @override
  State<_PasswordPromptDialog> createState() => _PasswordPromptDialogState();
}

class _PasswordPromptDialogState extends State<_PasswordPromptDialog> {
  final _ctrl = TextEditingController();
  String? _errText;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.hint != null && widget.hint!.isNotEmpty) ...[
            Text(
              widget.hint!,
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _ctrl,
            obscureText: true,
            autofocus: true,
            maxLength: kBleAuthPinMaxLength,
            inputFormatters: [_alnumFormatter],
            decoration: InputDecoration(
              labelText: '管理密码',
              hintText: '4~16 位字母或数字',
              errorText: _errText,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          style: widget.destructive
              ? FilledButton.styleFrom(backgroundColor: Colors.red)
              : null,
          onPressed: () {
            final pin = _ctrl.text;
            final err = validateAuthPassword(pin);
            if (err != null) {
              setState(() => _errText = err);
              return;
            }
            Navigator.of(context).pop(pin);
          },
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// 弹出 CapsLock 物理主权验证实时进度对话框（5 次开锁 / 8 次忘记密码重置）。
Future<BleAuthResult> _runCapsVerifyDialog(
  BuildContext context, {
  required BleService ble,
  required int expectedTotal,
  required bool isReset,
  required Future<BleAuthResult> Function() action,
}) async {
  final res = await showDialog<BleAuthResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CapsVerifyDialog(
      ble: ble,
      expectedTotal: expectedTotal,
      isReset: isReset,
      action: action,
    ),
  );
  return res ?? BleAuthResult.fail('CANCELLED');
}

class _CapsVerifyDialog extends StatefulWidget {
  final BleService ble;
  final int expectedTotal;
  final bool isReset;
  final Future<BleAuthResult> Function() action;

  const _CapsVerifyDialog({
    required this.ble,
    required this.expectedTotal,
    required this.isReset,
    required this.action,
  });

  @override
  State<_CapsVerifyDialog> createState() => _CapsVerifyDialogState();
}

class _CapsVerifyDialogState extends State<_CapsVerifyDialog> {
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    widget.action().then((result) {
      if (!_popped && mounted) {
        _popped = true;
        Navigator.of(context).pop(result);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<BleAuthVerifyProgress?>(
      stream: widget.ble.verifyProgressStream,
      initialData: BleAuthVerifyProgress(
        current: 0,
        total: widget.expectedTotal,
        isReset: widget.isReset,
      ),
      builder: (ctx, snap) {
        final scheme = Theme.of(ctx).colorScheme;
        final prog = snap.data;
        final cur = prog?.current ?? 0;
        final total = prog?.total ?? widget.expectedTotal;
        return AlertDialog(
          title: Text(widget.isReset ? '物理重置确认' : '电脑键盘确认'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.isReset
                    ? '请在 15 秒内连按 $total 下电脑键盘 CapsLock 键，清空密码与全部已注册设备。'
                    : '请在 30 秒内连按 $total 下电脑键盘 CapsLock 键确认设备归属。',
                style: const TextStyle(fontSize: 13.5),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: List.generate(total, (i) {
                  final done = i < cur;
                  return Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done
                          ? scheme.primary
                          : scheme.surfaceContainerHighest,
                      border: Border.all(
                        color: done ? scheme.primary : scheme.outlineVariant,
                      ),
                    ),
                    child: done
                        ? Icon(Icons.check, size: 14, color: scheme.onPrimary)
                        : Center(
                            child: Text(
                              '${i + 1}',
                              style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                  );
                }),
              ),
              const SizedBox(height: 10),
              Text(
                '$cur / $total',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Mac 如开启 CapsLock 切输入法，请每次稍长按亮灯',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                unawaited(widget.ble.cancelPhysicalVerify());
                if (!_popped && mounted) {
                  _popped = true;
                  Navigator.of(context).pop(BleAuthResult.fail('CANCELLED'));
                }
              },
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }
}

enum _UnlockDialogOutcome { cancelled, unlocked, forgotPassword }

/// 当连接的键盘已开启安全锁且本机未注册时，弹出密码注册/解锁框（含忘记密码物理重置）。
Future<bool> showBleAuthUnlockDialog(
  BuildContext context,
  BleService ble,
) async {
  final outcome = await showDialog<_UnlockDialogOutcome>(
    context: context,
    builder: (_) => _AuthUnlockDialog(ble: ble),
  );

  if (outcome == _UnlockDialogOutcome.unlocked) {
    if (context.mounted) {
      showAppToast(context, '验证通过，本机已注册');
    }
    return true;
  }

  if (outcome == _UnlockDialogOutcome.forgotPassword && context.mounted) {
    final resetRes = await _runCapsVerifyDialog(
      context,
      ble: ble,
      expectedTotal: 8,
      isReset: true,
      action: () => ble.startPhysicalResetWithCapsVerify(),
    );
    if (context.mounted) {
      showAppToast(
        context,
        resetRes.ok ? '已重置安全锁与全部授权' : resetRes.message,
      );
    }
    return resetRes.ok;
  }

  return false;
}

class _AuthUnlockDialog extends StatefulWidget {
  final BleService ble;

  const _AuthUnlockDialog({required this.ble});

  @override
  State<_AuthUnlockDialog> createState() => _AuthUnlockDialogState();
}

class _AuthUnlockDialogState extends State<_AuthUnlockDialog> {
  final _pinCtrl = TextEditingController();
  late final TextEditingController _labelCtrl;
  String? _errorText;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _labelCtrl = TextEditingController(text: widget.ble.defaultAuthDeviceLabel);
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    _labelCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('设备已锁定'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _pinCtrl,
            obscureText: true,
            autofocus: true,
            maxLength: kBleAuthPinMaxLength,
            inputFormatters: [_alnumFormatter],
            decoration: InputDecoration(
              labelText: '管理密码',
              hintText: '4~16 位字母或数字',
              errorText: _errorText,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _labelCtrl,
            maxLength: 20,
            decoration: const InputDecoration(
              labelText: '本机名称',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () => Navigator.of(context)
                  .pop(_UnlockDialogOutcome.forgotPassword),
          child: const Text('忘记密码'),
        ),
        TextButton(
          onPressed: _busy
              ? null
              : () =>
                  Navigator.of(context).pop(_UnlockDialogOutcome.cancelled),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy
              ? null
              : () async {
                  final pin = _pinCtrl.text;
                  final err = validateAuthPassword(pin);
                  if (err != null) {
                    setState(() => _errorText = err);
                    return;
                  }
                  setState(() {
                    _busy = true;
                    _errorText = null;
                  });
                  final res = await widget.ble.registerDeviceWithPin(
                    pin,
                    label: _labelCtrl.text,
                  );
                  if (!context.mounted) return;
                  if (res.ok) {
                    Navigator.of(context).pop(_UnlockDialogOutcome.unlocked);
                  } else {
                    setState(() {
                      _busy = false;
                      _errorText = res.message;
                    });
                  }
                },
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('验证并注册'),
        ),
      ],
    );
  }
}

class _ChangePasswordDialog extends StatefulWidget {
  const _ChangePasswordDialog();

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
  final _oldCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  String? _errText;

  @override
  void dispose() {
    _oldCtrl.dispose();
    _newCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修改管理密码'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _oldCtrl,
            obscureText: true,
            maxLength: kBleAuthPinMaxLength,
            inputFormatters: [_alnumFormatter],
            decoration: const InputDecoration(
              labelText: '当前密码',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _newCtrl,
            obscureText: true,
            maxLength: kBleAuthPinMaxLength,
            inputFormatters: [_alnumFormatter],
            decoration: const InputDecoration(
              labelText: '新密码（4~16 位字母数字）',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _confirmCtrl,
            obscureText: true,
            maxLength: kBleAuthPinMaxLength,
            inputFormatters: [_alnumFormatter],
            decoration: InputDecoration(
              labelText: '确认新密码',
              errorText: _errText,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final oldErr = validateAuthPassword(_oldCtrl.text);
            if (oldErr != null) {
              setState(() => _errText = '当前$oldErr');
              return;
            }
            final newErr = validateAuthPassword(_newCtrl.text);
            if (newErr != null) {
              setState(() => _errText = '新$newErr');
              return;
            }
            if (_newCtrl.text != _confirmCtrl.text) {
              setState(() => _errText = '两次输入的新密码不一致');
              return;
            }
            Navigator.of(context).pop((_oldCtrl.text, _newCtrl.text));
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 打开设备安全锁管理面板（支持首次开启 + 5 次 CapsLock 验证、开关锁、设备列表、改密、彻底重置）。
Future<void> showBleAuthManageSheet(
  BuildContext context,
  BleService ble,
) async {
  if (!ble.isConnected) return;
  if (ble.isAuthLocked) {
    await showBleAuthUnlockDialog(context, ble);
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => _BleAuthManageSheetBody(ble: ble),
  );
}

class _BleAuthManageSheetBody extends StatefulWidget {
  final BleService ble;

  const _BleAuthManageSheetBody({required this.ble});

  @override
  State<_BleAuthManageSheetBody> createState() =>
      _BleAuthManageSheetBodyState();
}

class _BleAuthManageSheetBodyState extends State<_BleAuthManageSheetBody> {
  final _pinCtrl = TextEditingController();
  final _confirmPinCtrl = TextEditingController();
  final _labelCtrl = TextEditingController();

  List<BleAuthorizedDevice> _devices = const [];
  String _selfClientId = '';
  bool _loading = true;
  bool _busy = false;
  String? _setupError;

  @override
  void initState() {
    super.initState();
    _labelCtrl.text = widget.ble.defaultAuthDeviceLabel;
    _reload();
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmPinCtrl.dispose();
    _labelCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final status = await widget.ble.queryAuthStatus();
    final selfId = await widget.ble.getLocalClientId();
    List<BleAuthorizedDevice> devs = const [];
    if (status != null && status.initialized && !status.isLocked) {
      devs = await widget.ble.listAuthorizedDevices();
    }
    if (!mounted) return;
    setState(() {
      _selfClientId = selfId;
      _devices = devs;
      _loading = false;
    });
  }

  Future<void> _handleFirstSetup() async {
    final pin = _pinCtrl.text;
    final err = validateAuthPassword(pin);
    if (err != null) {
      setState(() => _setupError = err);
      return;
    }
    if (pin != _confirmPinCtrl.text) {
      setState(() => _setupError = '两次输入的密码不一致');
      return;
    }
    setState(() {
      _setupError = null;
      _busy = true;
    });

    final res = await _runCapsVerifyDialog(
      context,
      ble: widget.ble,
      expectedTotal: 5,
      isReset: false,
      action: () => widget.ble.startSetupLockWithCapsVerify(
        pin,
        label: _labelCtrl.text,
      ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    showAppToast(context, res.ok ? '设备安全锁已开启' : res.message);
    if (res.ok) {
      _pinCtrl.clear();
      _confirmPinCtrl.clear();
      await _reload();
    }
  }

  Future<void> _toggleLock(bool targetOn) async {
    final pin = await _promptPasswordDialog(
      context,
      title: targetOn ? '开启设备安全锁' : '关闭设备安全锁',
      hint: targetOn
          ? '开启后仅已注册设备可输入'
          : '关闭后允许任意设备输入，保留管理密码与已注册设备',
      confirmLabel: targetOn ? '开启' : '关闭',
    );
    if (pin == null || !mounted) return;
    setState(() => _busy = true);
    final res = targetOn
        ? await widget.ble.enableLockWithPin(pin)
        : await widget.ble.disableLockWithPin(pin);
    if (!mounted) return;
    setState(() => _busy = false);
    showAppToast(
      context,
      res.ok ? (targetOn ? '已开启设备安全锁' : '已关闭设备安全锁') : res.message,
    );
    await _reload();
  }

  Future<void> _removeDevice(BleAuthorizedDevice dev) async {
    final pin = await _promptPasswordDialog(
      context,
      title: '移除「${dev.label}」',
      confirmLabel: '移除',
      destructive: true,
    );
    if (pin == null || !mounted) return;
    setState(() => _busy = true);
    final res = await widget.ble.removeAuthorizedDevice(dev.clientId, pin);
    if (!mounted) return;
    setState(() => _busy = false);
    showAppToast(context, res.ok ? '已移除设备' : res.message);
    await _reload();
  }

  Future<void> _changePassword() async {
    final pair = await showDialog<(String, String)>(
      context: context,
      builder: (_) => const _ChangePasswordDialog(),
    );
    if (pair == null || !mounted) return;

    setState(() => _busy = true);
    final res = await widget.ble.changeLockPassword(pair.$1, pair.$2);
    if (!mounted) return;
    setState(() => _busy = false);
    showAppToast(context, res.ok ? '管理密码已更新' : res.message);
  }

  Future<void> _wipeAll() async {
    final pin = await _promptPasswordDialog(
      context,
      title: '重置全部授权',
      hint: '将清空管理密码与全部已注册设备并关闭锁，不影响设备名称和输入参数。',
      confirmLabel: '确认重置',
      destructive: true,
    );
    if (pin == null || !mounted) return;
    setState(() => _busy = true);
    final res = await widget.ble.wipeAuthWithPin(pin);
    if (!mounted) return;
    setState(() => _busy = false);
    showAppToast(context, res.ok ? '已重置全部授权' : res.message);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = widget.ble.authStatus;
    final initialized = status?.initialized ?? false;
    final lockEnabled = status?.lockEnabled ?? false;
    final maxDevices = status?.maxDevices ?? 8;

    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: _loading
          ? const SizedBox(
              height: 160,
              child: Center(child: CircularProgressIndicator()),
            )
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '设备安全锁',
                    style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 14),
                  if (!initialized) ...[
                    TextField(
                      controller: _pinCtrl,
                      obscureText: true,
                      maxLength: kBleAuthPinMaxLength,
                      inputFormatters: [_alnumFormatter],
                      decoration: const InputDecoration(
                        labelText: '设置管理密码',
                        hintText: '4~16 位字母或数字',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _confirmPinCtrl,
                      obscureText: true,
                      maxLength: kBleAuthPinMaxLength,
                      inputFormatters: [_alnumFormatter],
                      decoration: InputDecoration(
                        labelText: '确认管理密码',
                        errorText: _setupError,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _labelCtrl,
                      maxLength: 20,
                      decoration: const InputDecoration(
                        labelText: '本机名称',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _busy ? null : _handleFirstSetup,
                      child: const Text('下一步：电脑键盘确认并开启'),
                    ),
                  ] else ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        '启用设备锁',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      value: lockEnabled,
                      onChanged: _busy ? null : _toggleLock,
                    ),
                    const Divider(height: 16),
                    Row(
                      children: [
                        Text(
                          '已注册设备 (${_devices.length}/$maxDevices)',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (_devices.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '暂无已注册设备',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      for (final dev in _devices)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.devices_outlined,
                            size: 20,
                            color: scheme.primary,
                          ),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  dev.label,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (dev.clientId == _selfClientId) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.primary.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    '本机',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          subtitle: Text(
                            dev.clientId,
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline, size: 19),
                            onPressed: _busy ? null : () => _removeDevice(dev),
                          ),
                        ),
                    const Divider(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _busy ? null : _changePassword,
                            child: const Text('修改密码'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red,
                            ),
                            onPressed: _busy ? null : _wipeAll,
                            child: const Text('重置全部授权'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}
