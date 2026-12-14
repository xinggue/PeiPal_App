import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/services/task/background_keep_alive_service.dart';
import '../../../providers/background_task_settings_provider.dart';
import '../../../providers/providers.dart';

class NotificationSettingsPage extends ConsumerStatefulWidget {
  const NotificationSettingsPage({super.key});

  @override
  ConsumerState<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState
    extends ConsumerState<NotificationSettingsPage>
    with WidgetsBindingObserver {
  BackgroundPermissionStatus _permissionStatus =
      BackgroundPermissionStatus.unsupported;
  bool _loadingPermissions = false;

  BackgroundKeepAliveService get _keepAlive =>
      BackgroundKeepAliveService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_keepAlive.isSupportedPlatform) {
      unawaited(_refreshPermissions());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _keepAlive.isSupportedPlatform) {
      unawaited(_refreshPermissions());
    }
  }

  Future<void> _refreshPermissions() async {
    if (_loadingPermissions) return;
    setState(() => _loadingPermissions = true);
    final status = await _keepAlive.getPermissionStatus();
    if (!mounted) return;
    setState(() {
      _permissionStatus = status;
      _loadingPermissions = false;
    });
  }

  Future<void> _ensureNotificationPermissionIfNeeded() async {
    if (!_keepAlive.isSupportedPlatform) return;
    final status = await _keepAlive.getPermissionStatus();
    if (!status.notificationsEnabled) {
      await _keepAlive.requestNotificationPermission();
      await _refreshPermissions();
    }
  }

  Future<void> _handleRequestNotification() async {
    final granted = await _keepAlive.requestNotificationPermission();
    await _refreshPermissions();
    if (!granted && mounted && !_permissionStatus.notificationsEnabled) {
      await _keepAlive.openNotificationSettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final fontScale = ref.watch(appFontScaleProvider);
    final settings = ref.watch(backgroundTaskSettingsProvider);
    final notifier = ref.read(backgroundTaskSettingsProvider.notifier);
    final colorScheme = Theme.of(context).colorScheme;
    final isMobile = _keepAlive.isSupportedPlatform;
    final isAndroid = _keepAlive.isAndroid;

    return Scaffold(
      appBar: AppBar(title: const Text('显示、个性化与通知')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _groupLabel(context, '显示与字号'),
          _groupCard(context, [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  const Icon(Icons.format_size_rounded, size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    '字号',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  Text(
                    '${(fontScale * 100).round()}%',
                    style: TextStyle(
                      fontSize: 12,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in const [
                    ('紧凑', 0.90),
                    ('标准', 1.00),
                    ('舒适', 1.12),
                    ('大字', 1.25),
                    ('特大', 1.40),
                  ])
                    ChoiceChip(
                      label: Text(preset.$1, style: const TextStyle(fontSize: 12)),
                      selected: (fontScale - preset.$2).abs() < 0.03,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        ref
                            .read(appFontScaleProvider.notifier)
                            .setScale(preset.$2);
                      },
                    ),
                ],
              ),
            ),
            Slider(
              value: fontScale.clamp(0.85, 1.45),
              min: 0.85,
              max: 1.45,
              divisions: 12,
              label: '${(fontScale * 100).round()}%',
              onChanged: (v) {
                ref
                    .read(appFontScaleProvider.notifier)
                    .setScale(v, persist: false);
              },
              onChangeEnd: (v) {
                ref
                    .read(appFontScaleProvider.notifier)
                    .setScale(v, persist: true);
              },
            ),
          ]),
          if (!isMobile) ...[
            _groupLabel(context, '通知与后台运行'),
            _groupCard(context, const [
              ListTile(
                leading: Icon(Icons.desktop_mac_outlined),
                title: Text('当前为桌面端'),
                subtitle: Text('切换窗口不会中断网络任务，无需额外保活权限'),
              ),
            ]),
          ] else ...[
            _groupLabel(context, '系统权限'),
            _groupCard(context, [
              ListTile(
                leading: const Icon(Icons.notifications_active_outlined),
                title: const Text(
                  '通知权限',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: _StatusPill(
                  label: _permissionStatus.notificationsEnabled ? '已开启' : '未开启',
                  ok: _permissionStatus.notificationsEnabled,
                ),
                trailing: _permissionStatus.notificationsEnabled
                    ? TextButton(
                        onPressed: () => _keepAlive.openNotificationSettings(),
                        child: const Text('系统设置'),
                      )
                    : FilledButton.tonal(
                        onPressed: _handleRequestNotification,
                        child: const Text('去开启'),
                      ),
              ),
              if (isAndroid &&
                  _permissionStatus.supportsBatteryOptimization) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.battery_saver_outlined),
                  title: const Text(
                    '后台电池策略',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: _StatusPill(
                    label: _permissionStatus.batteryOptimizationIgnored
                        ? '无限制'
                        : '受系统限制',
                    ok: _permissionStatus.batteryOptimizationIgnored,
                  ),
                  trailing: TextButton(
                    onPressed: () =>
                        _keepAlive.requestIgnoreBatteryOptimizations(),
                    child: Text(
                      _permissionStatus.batteryOptimizationIgnored
                          ? '查看'
                          : '去放行',
                    ),
                  ),
                ),
              ],
            ]),
            _groupLabel(context, '任务保活与提醒'),
            _groupCard(context, [
              SwitchListTile(
                secondary: const Icon(Icons.bolt_rounded),
                title: Text(
                  isAndroid ? '通知栏保活' : '后台运行延长',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  isAndroid
                      ? '任务运行时显示常驻进度通知，降低切后台断流概率'
                      : '切后台时向系统申请延长运行时间',
                ),
                value: settings.keepAliveEnabled,
                onChanged: (v) async {
                  await notifier.setKeepAliveEnabled(v);
                  if (v && isAndroid) {
                    await _ensureNotificationPermissionIfNeeded();
                  }
                },
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.mark_chat_unread_outlined),
                title: const Text(
                  '后台完成提醒',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text('应用在后台完成文书生成、转写或识别后推送通知'),
                value: settings.completionNotificationEnabled,
                onChanged: (v) async {
                  await notifier.setCompletionNotificationEnabled(v);
                  if (v) {
                    await _ensureNotificationPermissionIfNeeded();
                  }
                },
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.sync_rounded),
                title: const Text(
                  '切回前台自动恢复',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text('后台连接被系统断开时，返回应用后从断点继续'),
                value: settings.autoResumeOnForeground,
                onChanged: (v) => notifier.setAutoResumeOnForeground(v),
              ),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _groupLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  Widget _groupCard(BuildContext context, List<Widget> children) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final bool ok;

  const _StatusPill({required this.label, required this.ok});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = ok
        ? cs.primaryContainer.withValues(alpha: 0.7)
        : cs.errorContainer.withValues(alpha: 0.65);
    final fg = ok ? cs.onPrimaryContainer : cs.onErrorContainer;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
