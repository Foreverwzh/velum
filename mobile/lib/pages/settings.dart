// 设置：订阅、按应用分流、本地覆盖、告警、日志、防泄漏、专业模式与关于。

import '../i18n.dart';
import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../state.dart';
import '../widgets.dart';
import '../lockdown.dart';
import 'apps.dart';
import 'diagnose.dart';
import 'subscription.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final v = Velum.of(context);
    final s = v.status;
    final sub = s?['subscription'] as Json?;
    final outline = TextStyle(color: Theme.of(context).colorScheme.outline);
    final tun = s?['tun'] as Json?;
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Velum(state: Velum.read(context), child: page)));

    return ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
      Section(
        title: t('订阅'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (sub != null && (sub['source'] as String? ?? '').isNotEmpty) ...[
            Text(t('{0} 个节点 · {1} 个策略组 · {2} 条规则', [sub['nodes'], sub['groups'], sub['rules']]), style: outline),
            if ((sub['fetch_error'] as String?)?.isNotEmpty == true)
              Text(t('上次更新失败：{0}', [sub['fetch_error']]), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
          ],
          SubscriptionForm(onSaved: v.refresh),
        ]),
      ),
      Section(
        padding: EdgeInsets.zero,
        child: Column(children: [
          ListTile(
            leading: const Icon(Icons.apps),
            title: Text(t('按应用分流')),
            subtitle: Text(tun == null
                ? t('选择不经 Velum 的应用')
                : (tun['include_apps'] as List?)?.isNotEmpty == true
                    ? t('只有 {0} 个应用经 Velum', [(tun['include_apps'] as List).length])
                    : (tun['exclude_apps'] as List?)?.isNotEmpty == true
                        ? t('{0} 个应用不经 Velum', [(tun['exclude_apps'] as List).length])
                        : t('所有应用都经 Velum')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => push(const AppsPage()),
          ),
          ListTile(
            leading: const Icon(Icons.edit_note),
            title: Text(t('本地覆盖')),
            subtitle: Text(t('开发直连、hosts 覆盖（overlay.yaml）')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => push(const OverlayPage()),
          ),
          ListTile(
            leading: const Icon(Icons.warning_amber),
            title: Text(t('告警')),
            subtitle: Text(t('{0} 条：订阅中不支持或已降级的内容', [s?['warnings'] ?? 0])),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => push(const WarningsPage()),
          ),
          ListTile(
            leading: const Icon(Icons.article_outlined),
            title: Text(t('日志')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => push(const LogPage()),
          ),
        ]),
      ),
      Section(
        padding: EdgeInsets.zero,
        child: SwitchListTile(
          secondary: const Icon(Icons.swap_vert),
          title: Text(t('域名规则优先')),
          subtitle: Text(t('先匹配所有域名规则，都没命中才解析 DNS 并匹配 IP 规则，可以少查 DNS。排在前面的 IP 规则不再优先于后面的域名规则。')),
          value: s?['domain_first'] == true,
          onChanged: s == null
              ? null
              : (on) async {
                  try {
                    await v.run(() => v.api.setDomainFirst(on));
                  } catch (e) {
                    if (context.mounted) toast(context, errText(e));
                  }
                },
        ),
      ),
      if (s != null) _ProtectSection(s, onCheckup: () => push(const CheckupPage())),
      Section(
        padding: EdgeInsets.zero,
        child: SwitchListTile(
          secondary: const Icon(Icons.tune),
          title: Text(t('专业模式')),
          subtitle: Text(t('显示连接与诊断页面')),
          value: v.pro,
          onChanged: v.setPro,
        ),
      ),
      Section(
        title: t('关于'),
        child: Column(children: [
          KV(t('版本'), Text('${s?['version'] ?? '—'}')),
          KV(t('Velum 目录'), SelectableText(v.home)),
        ]),
      ),
    ]);
  }
}

/// 防泄漏：断网保护、只走 IPv4、阻断 QUIC，以及泄漏体检的入口。三项整体提交（PUT /v1/protect 是整体替换）。
class _ProtectSection extends StatelessWidget {
  const _ProtectSection(this.status, {required this.onCheckup});
  final Json status;
  final VoidCallback onCheckup;

  @override
  Widget build(BuildContext context) {
    final v = Velum.of(context);
    final p = (status['protect'] as Json?) ?? const {};
    final lockdown = p['lockdown'] == true, ipv4Only = p['ipv4_only'] == true, blockQuic = p['block_quic'] == true;
    final remoteDns = p['remote_dns'] == true;

    Future<void> set({bool? l, bool? v4, bool? q, bool? d}) async {
      try {
        await v.run(() => v.api.setProtect(
            lockdown: l ?? lockdown, ipv4Only: v4 ?? ipv4Only, blockQuic: q ?? blockQuic, remoteDns: d ?? remoteDns));
      } catch (e) {
        if (context.mounted) toast(context, errText(e));
      }
    }

    return Section(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(t('防泄漏'), style: Theme.of(context).textTheme.titleSmall),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.shield_outlined),
          title: Text(t('断网保护')),
          subtitle: Text(t('Velum 意外退出时不放行直连，也不因认证页面、其他 VPN 暂停接管。Android 上还要在系统设置里开启。')),
          value: lockdown,
          onChanged: (on) => set(l: on),
        ),
        if (lockdown) SysLockdownTile(key: ValueKey(status['tun_on'])),
        SwitchListTile(
          secondary: const Icon(Icons.looks_4_outlined),
          title: Text(t('只走 IPv4')),
          subtitle: Text(t('不经 IPv6 连接，DNS 不返回 IPv6 地址，避免 IPv6 绕开代理。')),
          value: ipv4Only,
          onChanged: (on) => set(v4: on),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.bolt_outlined),
          title: Text(t('阻断 QUIC')),
          subtitle: Text(t('拦截 UDP 443，浏览器和应用随即改用 TCP。')),
          value: blockQuic,
          onChanged: (on) => set(q: on),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.dns_outlined),
          title: Text(t('DNS 防泄漏')),
          subtitle: Text(t('除了按规则直连的域名，域名都经代理解析，本地网络的 DNS 看不到你访问了什么。')),
          value: remoteDns,
          onChanged: (on) => set(d: on),
        ),
        ListTile(
          leading: const Icon(Icons.health_and_safety_outlined),
          title: Text(t('泄漏体检')),
          subtitle: Text(t('核对出口、IPv6、DNS、UDP 与时区')),
          trailing: const Icon(Icons.chevron_right),
          onTap: onCheckup,
        ),
      ]),
    );
  }
}

/// 本地覆盖（overlay.yaml）：先校验再写入，应用失败时核心自动改回原内容。
class OverlayPage extends StatefulWidget {
  const OverlayPage({super.key});

  @override
  State<OverlayPage> createState() => _OverlayPageState();
}

class _OverlayPageState extends State<OverlayPage> {
  final _ctl = TextEditingController();
  bool _loaded = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    Velum.read(context).api.overlay().then((r) {
      if (mounted) {
        setState(() {
          _ctl.text = (r['content'] as String?) ?? '';
          _loaded = true;
        });
      }
    }).catchError((Object e) {
      if (mounted) toast(context, errText(e));
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await Velum.read(context).run(() => Velum.read(context).api.saveOverlay(_ctl.text));
      if (mounted) toast(context, t('已应用'));
    } catch (e) {
      if (mounted) toast(context, errText(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t('本地覆盖')), actions: [
        TextButton(onPressed: !_loaded || _saving ? null : _save, child: Text(_saving ? t('应用中…') : t('应用'))),
      ]),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: TextField(
          controller: _ctl,
          enabled: _loaded,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          autocorrect: false,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
      ),
    );
  }
}

class WarningsPage extends StatefulWidget {
  const WarningsPage({super.key});

  @override
  State<WarningsPage> createState() => _WarningsPageState();
}

class _WarningsPageState extends State<WarningsPage> {
  List<Json>? _list;

  @override
  void initState() {
    super.initState();
    Velum.read(context).api.warnings().then((w) {
      if (mounted) setState(() => _list = w);
    }).catchError((Object e) {
      if (mounted) toast(context, errText(e));
    });
  }

  static final _names = {
    'node': t('节点'), 'provider': t('订阅源'), 'group': t('策略组'), 'rule': t('规则'), 'ruleset': t('规则集'), 'dns': 'DNS', 'global': t('全局'), 'overlay': t('本地设置'),
  };

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final byCat = <String, List<Json>>{};
    for (final w in list ?? <Json>[]) {
      byCat.putIfAbsent(w['category'] as String, () => []).add(w);
    }
    final outline = TextStyle(color: Theme.of(context).colorScheme.outline);
    return Scaffold(
      appBar: AppBar(title: Text(t('告警'))),
      body: list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
              ? Center(child: Text(t('没有告警'), style: outline))
              : ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
                  for (final e in byCat.entries)
                    Section(
                      title: '${_names[e.key] ?? e.key}（${e.value.length}）',
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        for (final w in e.value)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('${(w['subject'] as String?)?.isNotEmpty == true ? '${w['subject']}：' : ''}${w['reason']}'),
                              SelectableText(srcText((w['source'] as Map?)?.cast<String, dynamic>()), style: outline),
                            ]),
                          ),
                      ]),
                    ),
                ]),
    );
  }
}

/// 核心日志（最后 500 行）。核心与界面在同一进程，直接读文件。
class LogPage extends StatefulWidget {
  const LogPage({super.key});

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  String _text = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final f = File('${Velum.read(context).home}/logs/velumd.log');
    String text;
    try {
      final lines = await f.readAsLines();
      text = lines.skip(lines.length > 500 ? lines.length - 500 : 0).join('\n');
    } catch (e) {
      text = t('无法读取日志：{0}', [e]);
    }
    if (mounted) setState(() => _text = text);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t('日志')), actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]),
      body: SingleChildScrollView(
        reverse: true,
        padding: const EdgeInsets.all(12),
        child: SelectableText(_text, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
      ),
    );
  }
}
