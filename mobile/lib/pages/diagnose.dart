// 诊断（专业模式）：输入 URL / 域名 / IP，推演 DNS → 规则 → 出站，并与实际连接对照。与桌面端「诊断」一致。
// Android 没有系统代理，省略桌面端的「系统代理」一步。下方是泄漏体检（设置页也有入口）。

import '../i18n.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../lockdown.dart';
import '../state.dart';
import '../widgets.dart';

class DiagnosePage extends StatefulWidget {
  const DiagnosePage({super.key});

  @override
  State<DiagnosePage> createState() => _DiagnosePageState();
}

class _DiagnosePageState extends State<DiagnosePage> {
  final _ctl = TextEditingController();
  Json? _res;
  List<Json> _live = [];
  String? _err;
  bool _all = false;
  bool _busy = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final target = _ctl.text.trim();
    if (target.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    final api = Velum.read(context).api;
    try {
      final r = await api.why(target);
      final tgt = (r['report'] as Json)['target'] as Json;
      final live = await api.connections(limit: 5, host: (tgt['domain'] ?? tgt['ip'] ?? '') as String);
      setState(() {
        _res = r;
        _live = live;
        _err = null;
      });
    } catch (e) {
      setState(() => _err = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final res = _res;
    return ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _ctl,
              decoration: InputDecoration(hintText: t('URL、域名或 IP，如 www.google.com'), isDense: true, border: OutlineInputBorder()),
              keyboardType: TextInputType.url,
              autocorrect: false,
              onSubmitted: (_) => _run(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: _busy ? null : _run, child: Text(t('推演'))),
        ]),
      ),
      if (_err != null) Padding(padding: const EdgeInsets.all(16), child: Text(_err!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      if (res != null) ..._report(context, res),
      const CheckupCard(),
    ]);
  }

  List<Widget> _report(BuildContext context, Json res) {
    final r = res['report'] as Json;
    final tgt = r['target'] as Json;
    final dns = r['dns'] as Json;
    final d = r['decision'] as Json;
    final rules = ((r['rules'] as List?) ?? []).cast<Json>();
    final shown = rules.where((x) => _all || x['matched'] == true || x['unknown'] == true).toList();
    final scheme = Theme.of(context).colorScheme;
    final outline = TextStyle(color: scheme.outline);
    final resolved = ((res['resolved'] as List?) ?? []).cast<String>();
    final chain = ((res['chain'] as List?) ?? []).cast<String>();
    Map<String, dynamic>? src(Object? s) => (s as Map?)?.cast<String, dynamic>();

    return [
      Section(
        title: '${tgt['domain'] ?? tgt['ip']}:${tgt['port']}',
        trailing: d['uncertain'] == true
            ? Chip(label: Text(t('结论不确定')), visualDensity: VisualDensity.compact)
            : Chip(label: Text(t('确定')), visualDensity: VisualDensity.compact),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _Step('① DNS', [
            Text(dns['applicable'] != true
                ? t('目标是 IP，无需解析')
                : (dns['answer'] as List?)?.isNotEmpty == true
                    ? t('hosts 覆盖 {0}', [(dns['answer'] as List).join(', ')])
                    : '${dns['server'] ?? ''}'),
            if (src(dns['source']) != null) SelectableText(srcText(src(dns['source'])), style: outline),
            if (resolved.isNotEmpty) Text(t('解析结果 {0}', [resolved.join(', ')]), style: outline),
            if ((res['resolve_error'] as String?)?.isNotEmpty == true) Text(t('解析失败：{0}', [res['resolve_error']]), style: const TextStyle(color: Colors.orange)),
          ]),
          _Step(t('② 规则'), [
            for (final x in shown)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 40, child: Text('#${x['index']}', style: outline)),
                  Text(x['action'] == 'resolve' ? '↻ ' : x['matched'] == true ? '✓ ' : x['unknown'] == true ? '? ' : '✗ ',
                      style: TextStyle(color: x['action'] == 'resolve' ? scheme.primary : x['matched'] == true ? Colors.green : x['unknown'] == true ? Colors.orange : scheme.outline)),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SelectableText(srcText(src(x['source']))),
                      Text('${x['reason']}', style: outline),
                    ]),
                  ),
                ]),
              ),
            if ((d['rule_index'] as num) < 0) Text('final ✓ ${srcText(src(d['source']))}'),
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              onPressed: () => setState(() => _all = !_all),
              child: Text(_all ? t('只看命中与未知') : t('显示全部 {0} 条（含未命中原因）', [rules.length])),
            ),
          ]),
          _Step(t('③ 出站'), [
            Text(chain.isNotEmpty ? chain.join(' → ') : (d['action'] == 'reject' ? t('拦截') : '${d['outbound'] ?? ''}'),
                style: const TextStyle(fontWeight: FontWeight.w600)),
            if ((d['override_address'] as String?)?.isNotEmpty == true) Text(t('目标改写为 {0}（hosts 覆盖）', [d['override_address']]), style: outline),
          ]),
          for (final n in ((r['notes'] as List?) ?? []).cast<String>())
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
              child: Text(n),
            ),
        ]),
      ),
      Section(
        title: t('实际连接（最近 5 条）'),
        child: _live.isEmpty
            ? Text(t('暂无记录。经 Velum 访问一次该目标后再推演，可对照实际走向。'), style: outline)
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final c in _live)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text(((c['chain'] as List?) ?? []).join(' → '))),
                        if (c['rule_index'] != d['rule_index']) Text(t('与推演不一致'), style: TextStyle(color: Colors.orange)),
                      ]),
                      Text(
                        '${(c['rule_index'] as num) >= 0 ? '#${c['rule_index']} ' : 'final '}${srcText(src(c['provenance']))} · ↓${human(c['download'] as num)}',
                        style: outline,
                      ),
                    ]),
                  ),
              ]),
      ),
    ];
  }
}

class _Step extends StatelessWidget {
  const _Step(this.title, this.children);
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.outline)),
        const SizedBox(height: 2),
        ...children,
      ]),
    );
  }
}

/// 泄漏体检的独立页面（设置页的入口）。
class CheckupPage extends StatelessWidget {
  const CheckupPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t('泄漏体检'))),
      body: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: const [CheckupCard()]),
    );
  }
}

/// 泄漏体检：核心检查出口、IPv6、DNS、UDP、时区与断网保护；断网保护一项用系统设置的状态补充。
/// WebRTC 要在 WebView 里测，App 不带 WebView，这里跳过。
class CheckupCard extends StatefulWidget {
  const CheckupCard({super.key});

  @override
  State<CheckupCard> createState() => _CheckupCardState();
}

class _CheckupCardState extends State<CheckupCard> {
  Json? _r;
  SysLockdown? _sys;
  String? _err;
  bool _busy = false;

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    final api = Velum.read(context).api;
    try {
      final sys = await Native.vpnLockdown();
      final r = await api.checkup(platformLockdown: sysLockdownOn(sys));
      if (mounted) {
        setState(() {
          _r = r;
          _sys = sys;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _err = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final scheme = Theme.of(context).colorScheme;
    final outline = TextStyle(color: scheme.outline);
    final exit = r?['exit'] as Json?;
    final direct = r?['direct'] as Json?;
    final checks = ((r?['checks'] as List?) ?? []).cast<Json>();
    return Section(
      title: t('泄漏体检'),
      trailing: FilledButton.tonal(
        onPressed: _busy ? null : _run,
        child: Text(_busy ? t('检查中…') : r == null ? t('开始体检') : t('重新体检')),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_busy) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          Text(t('大约需要 20 秒'), style: outline),
        ] else if (r == null && _err == null)
          Text(t('访问几个公开的检测服务，看看普通应用能看到的出口、DNS 与 UDP 地址是否都经过代理。'), style: outline),
        if (_err != null) Text(_err!, style: TextStyle(color: scheme.error)),
        if (r != null) ...[
          KV(t('出口'), SelectableText(exit == null ? t('没有取到') : _exitText(exit))),
          if (exit?['timezone'] != null) KV(t('时区'), Text('${exit!['timezone']}')),
          if (direct != null) KV(t('本地网络'), SelectableText(_exitText(direct))),
          const Divider(height: 20),
          for (final c in checks) _row(context, c),
          _row(context, {'id': 'webrtc', 'status': 'skip', 'title': 'WebRTC', 'detail': t('Android 版不做 WebRTC 检测：可以在浏览器里打开 WebRTC 泄漏检测网页自查')}),
        ],
      ]),
    );
  }

  static String _exitText(Json e) =>
      [e['ip'], e['city'], e['country'], e['org']].where((x) => x is String && x.isNotEmpty).join(' · ');

  Widget _row(BuildContext context, Json c) {
    var status = c['status'] as String? ?? 'skip';
    final notes = <String>[if ((c['detail'] as String?)?.isNotEmpty == true) c['detail'] as String];
    // 断网保护在 Android 要系统设置配合：Velum 里开了、系统没开时并不生效
    final sys = _sys;
    var guide = false;
    if (c['id'] == 'lockdown' && sys != null) {
      notes.add(sysLockdownText(sys));
      guide = status == 'pass' && sysLockdownOn(sys) != true;
      if (guide) status = 'warn';
    }
    final scheme = Theme.of(context).colorScheme;
    final (icon, color) = switch (status) {
      'pass' => (Icons.check_circle, Colors.green),
      'warn' => (Icons.error, Colors.orange),
      'fail' => (Icons.cancel, scheme.error),
      _ => (Icons.remove_circle_outline, scheme.outline),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${c['title'] ?? c['id']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            for (final n in notes) Text(n, style: TextStyle(color: scheme.outline, fontSize: 13)),
            if (guide)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                  onPressed: () => openVpnSettings(context),
                  child: Text(t('去系统设置')),
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}
