// 断网保护在 Android 由系统控制：App 不能自己开，只能读当前状态并引导用户去系统设置。设置页与泄漏体检共用。

import 'package:flutter/material.dart';

import 'api.dart';
import 'i18n.dart';
import 'state.dart';

typedef SysLockdown = ({bool? alwaysOn, bool? lockdown});

/// 两项都开着为 true；VPN 没在运行、读不到时为 null。
bool? sysLockdownOn(SysLockdown s) => s.alwaysOn == null || s.lockdown == null ? null : s.alwaysOn! && s.lockdown!;

String sysLockdownText(SysLockdown s) {
  if (s.alwaysOn == null || s.lockdown == null) return t('VPN 未运行，读不到系统设置：连接后再看，或直接去系统设置检查');
  if (s.alwaysOn! && s.lockdown!) return t('系统已开启「始终开启的 VPN」和「屏蔽未使用 VPN 的连接」');
  if (s.alwaysOn!) return t('系统已开启「始终开启的 VPN」，还没开启「屏蔽未使用 VPN 的连接」');
  return t('系统还没开启「始终开启的 VPN」');
}

Future<void> openVpnSettings(BuildContext context) async {
  final ok = await Native.openVpnSettings();
  if (!ok && context.mounted) toast(context, t('打不开系统的 VPN 设置'));
}

/// 系统断网保护的当前状态与引导。回到 App 时重新读取（用户可能刚在系统设置里改过）。
class SysLockdownTile extends StatefulWidget {
  const SysLockdownTile({super.key});

  @override
  State<SysLockdownTile> createState() => _SysLockdownTileState();
}

class _SysLockdownTileState extends State<SysLockdownTile> with WidgetsBindingObserver {
  SysLockdown? _s;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final s = await Native.vpnLockdown();
    if (mounted) setState(() => _s = s);
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    if (s == null) return const SizedBox.shrink();
    final on = sysLockdownOn(s);
    final scheme = Theme.of(context).colorScheme;
    final color = on == true ? Colors.green : on == false ? Colors.orange : scheme.outline;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(on == true ? Icons.verified_user : Icons.info_outline, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(sysLockdownText(s))),
          ]),
          if (on != true) ...[
            const SizedBox(height: 6),
            Text(
              t('Android 不允许 App 自己开启断网保护：去系统设置，点 Velum 旁的齿轮，开启「始终开启的 VPN」与「屏蔽未使用 VPN 的连接」。'),
              style: TextStyle(color: scheme.outline, fontSize: 12),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => openVpnSettings(context),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: Text(t('去系统设置')),
              ),
            ),
          ],
        ]),
      ),
    );
  }
}
