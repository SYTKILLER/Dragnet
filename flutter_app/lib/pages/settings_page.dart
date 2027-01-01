import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_meta.dart';
import '../design/glass_dialog.dart';
import '../design/glass_header.dart';
import '../design/glass_scope.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/app_bypass.dart';
import '../services/app_update.dart';
import '../services/config_snapshot.dart';
import '../services/rule_source.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';

/// 设置页（对齐鸿蒙 SettingsPage）：玻璃质感 / 主题 / 更新（App + 规则）/
/// 规则自动更新开关 / 关于。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _checkingApp = false;
  bool _checkingRules = false;
  bool _autoRules = true;
  String _dnsUp = defaultDnsUp;
  final _dnsCtrl = TextEditingController();
  bool _savingDns = false;
  bool _probingDns = false;
  int? _probeMs; // >=1 毫秒，负数=失败/超时

  SubscriptionService get _svc => SubscriptionService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_loadConfig());
  }

  @override
  void dispose() {
    _dnsCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    await _svc.ensureLoaded(widget.controller.rulesDir);
    final dns = await _svc.readDnsUp();
    if (!mounted) return;
    setState(() {
      _autoRules = _svc.appConfig.autoUpdateRules;
      _dnsUp = dns;
      _dnsCtrl.text = dns;
    });
  }

  Future<void> _saveDnsUp() async {
    if (_savingDns) return;
    final v = _dnsCtrl.text.trim();
    if (!isValidDnsUpstream(v)) {
      _snack('格式需为 ip:port（如 223.5.5.5:53）、https://（DoH）或 tls://（DoT）');
      return;
    }
    setState(() {
      _savingDns = true;
      _probeMs = null;
    });
    await _svc.writeDnsUp(v);
    if (!mounted) return;
    setState(() {
      _savingDns = false;
      _dnsUp = v;
    });
    if (widget.controller.running) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('已保存 $v，重连后生效'),
          width: 360,
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
            label: '立即重连',
            onPressed: () => unawaited(widget.controller.restartBlock()),
          ),
        ));
    } else {
      _snack('已保存 $v，下次启动拦截生效');
    }
  }

  Future<void> _probeDnsNow() async {
    if (_probingDns) return;
    final v = _dnsCtrl.text.trim();
    if (!isValidDnsUpstream(v)) {
      _snack('请先填写合法的 UDP / DoH / DoT 地址再测速');
      return;
    }
    setState(() {
      _probingDns = true;
      _probeMs = null;
    });
    final ms = await widget.controller.probeDns(v);
    if (!mounted) return;
    setState(() {
      _probingDns = false;
      _probeMs = ms;
    });
    if (ms >= 1) {
      _snack('测速成功：$v 延迟 ${ms}ms');
    } else {
      _snack('测速失败或超时（请检查网络或确认内核已更新）');
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(msg),
          width: 360,
          behavior: SnackBarBehavior.floating));
  }

  // ── App 自更新检查 ────────────────────────────────────────────────────────

  Future<void> _checkAppUpdate() async {
    if (_checkingApp) return;
    setState(() => _checkingApp = true);
    final r = await checkAppUpdate();
    if (!mounted) return;
    setState(() => _checkingApp = false);
    switch (r.status) {
      case AppUpdateStatus.error:
        _snack('检查失败：${r.message}');
      case AppUpdateStatus.upToDate:
        AppUpdateNotifier.instance.clear();
        await showAppDialog(
          context,
          builder: (ctx) => GlassAlertDialog(
            title: '检查更新',
            content: Text('已是最新版本（v$appVersion）。',
                style: TextStyle(
                    fontSize: 14,
                    color: Theme.of(ctx).colorScheme.onSurface)),
            actions: [
              GlassDialogAction('好',
                  emphasized: true,
                  onPressed: () =>
                      Navigator.of(ctx, rootNavigator: true).pop()),
            ],
          ),
        );
      case AppUpdateStatus.available:
        if (r.release != null) await _showUpdateDialog(r.release!);
    }
  }

  Future<void> _showUpdateDialog(AppRelease rel) async {
    AppUpdateNotifier.instance.clear();
    await showAppDialog(
      context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final urlCtrl = TextEditingController(text: rel.downloadUrl);
        return GlassAlertDialog(
          title: '发现新版本 ${rel.tag}',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (rel.notes.trim().isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: Text(
                      summarizeNotes(rel.notes),
                      style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          color: cs.onSurface,
                          fontFamily: 'monospace'),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Text('下载地址',
                  style: TextStyle(
                      fontSize: 12.5, color: cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: urlCtrl,
                      readOnly: true,
                      maxLines: 1,
                      style: const TextStyle(
                          fontSize: 12, fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10)),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 9),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassSurface(
                    circle: true,
                    height: 40,
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: urlCtrl.text));
                      _snack('已复制下载链接');
                    },
                    child: Icon(Icons.copy_outlined,
                        size: 18, color: cs.onSurface),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            GlassDialogAction('关闭',
                onPressed: () =>
                    Navigator.of(ctx, rootNavigator: true).pop()),
            GlassDialogAction(
              '复制链接',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: urlCtrl.text));
                _snack('已复制下载链接');
              },
            ),
            GlassDialogAction(
              '前往下载',
              emphasized: true,
              onPressed: () {
                Navigator.of(ctx, rootNavigator: true).pop();
                unawaited(widget.controller
                    .openSystemSettings('url', url: urlCtrl.text));
              },
            ),
          ],
        );
      },
    );
  }

  // ── 规则更新 ─────────────────────────────────────────────────────────────

  Future<void> _checkRulesNow() async {
    if (_checkingRules) return;
    setState(() => _checkingRules = true);
    try {
      final summary = await widget.controller.updateAllSources();
      if (!mounted) return;
      final msg = StringBuffer('规则检查：更新 ${summary.updated}'
          ' · 跳过 ${summary.skipped} · 失败 ${summary.failed}');
      if (summary.warnings.isNotEmpty) {
        msg.write('；⚠ ${summary.warnings.join('；')}');
      }
      _snack(msg.toString());
    } finally {
      if (mounted) setState(() => _checkingRules = false);
    }
  }

  Future<void> _toggleAutoRules(bool v) async {
    setState(() => _autoRules = v);
    await _svc.saveAppConfig(autoUpdateRules: v);
  }

  // ── 备份快照与脱敏诊断 ───────────────────────────────────────────────────

  Future<void> _exportSnapshot() async {
    final snap = await captureCurrentSnapshot();
    if (!mounted) return;
    final jsonText = snap.toPrettyJson();
    await showAppDialog<void>(
      context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return GlassAlertDialog(
          title: '导出配置快照',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '包含 ${snap.sources.length} 个订阅源、${snap.userRules.length} 行用户规则、'
                '${snap.bypassApps.length} 个分流应用与 DNS/外观配置。',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  child: SelectableText(
                    jsonText,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            GlassDialogAction('关闭',
                onPressed: () =>
                    Navigator.of(ctx, rootNavigator: true).pop()),
            GlassDialogAction(
              '复制快照',
              emphasized: true,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: jsonText));
                Navigator.of(ctx, rootNavigator: true).pop();
                _snack('已复制配置快照 JSON');
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> _importSnapshot() async {
    final inputCtrl = TextEditingController();
    String? errText;
    DragnetSnapshot? preview;
    await showAppDialog<void>(
      context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final cs = Theme.of(ctx).colorScheme;
            void parseNow(String text) {
              final r = parseSnapshotJson(text);
              setDialogState(() {
                preview = r.snapshot;
                errText = text.trim().isEmpty ? null : r.error;
              });
            }

            return GlassAlertDialog(
              title: '导入配置快照',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: inputCtrl,
                    maxLines: 6,
                    minLines: 3,
                    onChanged: parseNow,
                    style: const TextStyle(
                        fontSize: 11.5, fontFamily: 'monospace'),
                    decoration: InputDecoration(
                      hintText: '粘贴先前导出的配置快照 JSON',
                      border: OutlineInputBorder(
                        borderRadius:
                            BorderRadius.circular(GlassTokens.innerRadius),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (errText != null)
                    Text(errText!,
                        style: TextStyle(fontSize: 12, color: cs.error))
                  else if (preview != null)
                    Text(
                      '校验通过：${preview!.sources.length} 个订阅源 · '
                      '${preview!.userRules.length} 行用户规则 · '
                      '${preview!.bypassApps.length} 个绕过应用 · '
                      'DNS ${preview!.dnsUpstream}',
                      style: TextStyle(fontSize: 12, color: cs.primary),
                    ),
                ],
              ),
              actions: [
                GlassDialogAction('取消',
                    onPressed: () =>
                        Navigator.of(ctx, rootNavigator: true).pop()),
                GlassDialogAction(
                  '应用恢复',
                  emphasized: true,
                  onPressed: preview == null
                      ? null
                      : () async {
                          final snap = preview!;
                          Navigator.of(ctx, rootNavigator: true).pop();
                          final rc =
                              await applySnapshot(snap, widget.controller);
                          if (!mounted) return;
                          await _loadConfig();
                          _snack(rc == 0
                              ? '配置快照已恢复并热重载'
                              : '配置已恢复（规则重载 rc=$rc）');
                        },
                ),
              ],
            );
          },
        );
      },
    );
    inputCtrl.dispose();
  }

  void _copyDiagnostics() {
    final report = buildSanitizedDiagnostics(
      controller: widget.controller,
      dnsUpstream: _dnsUp,
      sources: _svc.sources,
      metas: _svc.metas,
      lastErrors: _svc.lastErrors,
      bypassAppCount: AppBypassService.instance.count,
    );
    Clipboard.setData(ClipboardData(text: report));
    _snack('已复制脱敏诊断报告（IP 已脱敏）');
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    final cs = Theme.of(context).colorScheme;
    return GlassHeaderOverlay(
      title: '设置',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, statusBar + GlassTokens.headerRowHeight + 12, 16, 16),
        children: [
          // ── 玻璃质感 ──────────────────────────────────────────────────
          ContentCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome, size: 20, color: cs.primary),
                    const SizedBox(width: 8),
                    Text('玻璃质感',
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 4),
                Text('液态：真折射透镜（Impeller）；Material：自洽 M3 材质',
                    style:
                        TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                const SizedBox(height: 12),
                _GlassModeSegmented(),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // ── 外观 ──────────────────────────────────────────────────────
          ContentCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.dark_mode_outlined,
                        size: 20, color: cs.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Text('主题',
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 12),
                ValueListenableBuilder<ThemeMode>(
                  valueListenable: appThemeMode,
                  builder: (context, currentMode, _) {
                    return Row(
                      children: [
                        for (final (i, mode) in const [
                          (ThemeMode.system, '跟随系统'),
                          (ThemeMode.light, '浅色'),
                          (ThemeMode.dark, '深色'),
                        ].indexed)
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(left: i == 0 ? 0 : 8),
                              child: _ThemeChip(
                                label: mode.$2,
                                selected: currentMode == mode.$1,
                                onTap: () {
                                  appThemeMode.value = mode.$1;
                                  unawaited(_svc.saveAppConfig(
                                      themeMode: themeModeToKey(mode.$1)));
                                },
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // ── 更新 ─────────────────────────────────────────────────────
          ContentCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [
                // 检查更新（静默检查命中后这里带角标）
                AnimatedBuilder(
                  animation: AppUpdateNotifier.instance,
                  builder: (context, _) {
                    final n = AppUpdateNotifier.instance;
                    return _SettingsRow(
                      icon: Icons.system_update_outlined,
                      title: '检查更新',
                      subtitle: n.updateAvailable
                          ? '有新版本 ${n.release?.tag ?? ''}'
                          : 'GitHub Releases（app-v*）',
                      badge: n.updateAvailable,
                      trailing: _checkingApp
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2.2))
                          : Icon(Icons.chevron_right,
                              size: 22, color: cs.onSurfaceVariant),
                      onTap: _checkingApp ? null : _checkAppUpdate,
                    );
                  },
                ),
                const Divider(height: 1),
                _SettingsRow(
                  icon: Icons.info_outline,
                  title: '当前版本',
                  subtitle: 'v$appVersion+$appBuild · 包名 com.march.dragnet_app',
                  trailing: null,
                ),
                const Divider(height: 1),
                _SettingsRow(
                  icon: Icons.autorenew_outlined,
                  title: '规则自动更新',
                  subtitle: '启动时与每 6 小时静默检查一次订阅源',
                  trailing: Switch(
                    value: _autoRules,
                    onChanged: (v) => unawaited(_toggleAutoRules(v)),
                  ),
                ),
                const Divider(height: 1),
                _SettingsRow(
                  icon: Icons.cloud_download_outlined,
                  title: '立即检查规则更新',
                  subtitle: '顺序拉取全部启用源并热切换',
                  trailing: _checkingRules
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2))
                      : Icon(Icons.chevron_right,
                          size: 22, color: cs.onSurfaceVariant),
                  onTap: _checkingRules ? null : _checkRulesNow,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // ── 出站 DNS 上游（支持加密 DoH/DoT + 明文 UDP + 实时测速）────
          ContentCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.dns_outlined, size: 20, color: cs.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('出站 DNS 上游',
                          style: Theme.of(context)
                              .textTheme
                              .titleSmall
                              ?.copyWith(fontWeight: FontWeight.w600)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: (dnsUpstreamKindOf(_dnsUp) ==
                                    DnsUpstreamKind.udp
                                ? cs.onSurfaceVariant
                                : cs.primary)
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        dnsUpstreamKindLabel(dnsUpstreamKindOf(_dnsUp)),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color:
                              dnsUpstreamKindOf(_dnsUp) == DnsUpstreamKind.udp
                                  ? cs.onSurfaceVariant
                                  : cs.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text('推荐使用 DoH/DoT 防运营商劫持；保存后可一键重连生效',
                    style:
                        TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                const SizedBox(height: 10),
                // 加密预置行（DoH / DoT）
                Row(
                  children: [
                    for (final (i, p) in encryptedDnsPresets.indexed)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(left: i == 0 ? 0 : 6),
                          child: _ThemeChip(
                            label: p.label,
                            selected: _dnsUp == p.value,
                            onTap: () {
                              _dnsCtrl.text = p.value;
                              unawaited(_saveDnsUp());
                            },
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                // 明文 UDP 预置行
                Row(
                  children: [
                    for (final (i, p) in plainDnsPresets.indexed)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(left: i == 0 ? 0 : 8),
                          child: _ThemeChip(
                            label: p.label,
                            selected: _dnsUp == p.value,
                            onTap: () {
                              _dnsCtrl.text = p.value;
                              unawaited(_saveDnsUp());
                            },
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _dnsCtrl,
                        enabled: !_savingDns,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => unawaited(_saveDnsUp()),
                        style: const TextStyle(
                            fontSize: 13, fontFamily: 'monospace'),
                        strutStyle: const StrutStyle(
                            forceStrutHeight: true, height: 1.25),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'ip:port / https://… / tls://…',
                          hintStyle: TextStyle(
                              fontSize: 12,
                              color:
                                  cs.onSurfaceVariant.withValues(alpha: 0.8)),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GlassSurface(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      onTap: _probingDns
                          ? null
                          : () => unawaited(_probeDnsNow()),
                      child: Center(
                        widthFactor: 1,
                        child: _probingDns
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : Text(
                                _probeMs != null && _probeMs! > 0
                                    ? '${_probeMs}ms'
                                    : '测速',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _probeMs != null && _probeMs! < 0
                                      ? cs.error
                                      : cs.onSurface,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GlassSurface(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      onTap: _savingDns ? null : () => unawaited(_saveDnsUp()),
                      child: Center(
                        widthFactor: 1,
                        child: _savingDns
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : Text('保存',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary)),
                      ),
                    ),
                  ],
                ),
                if (!isValidDnsUpstream(_dnsUp)) ...[
                  const SizedBox(height: 8),
                  Text('当前值非法，内核将回退默认 $defaultDnsUp',
                      style: TextStyle(fontSize: 12, color: cs.error)),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          // ── 系统环境与保活 ────────────────────────────────────────────
          AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) {
              final h = widget.controller.health;
              return ContentCard(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Column(
                  children: [
                    _SettingsRow(
                      icon: Icons.dns_outlined,
                      title: '系统私人 DNS 状态',
                      subtitle: h.privateDnsActive
                          ? '已开启（${h.privateDnsServer.isEmpty ? '自动' : h.privateDnsServer}），建议关闭以免绕过拦截'
                          : '未检测到私人 DNS 冲突',
                      badge: h.privateDnsActive,
                      trailing: Icon(Icons.chevron_right,
                          size: 22, color: cs.onSurfaceVariant),
                      onTap: () => unawaited(
                          widget.controller.openSystemSettings('private_dns')),
                    ),
                    const Divider(height: 1),
                    _SettingsRow(
                      icon: Icons.battery_saver_outlined,
                      title: '后台保活（电池优化）',
                      subtitle: h.ignoringBatteryOpt
                          ? '已豁免电池优化，后台稳定运行'
                          : '建议设为无限制，避免被系统清理',
                      badge: !h.ignoringBatteryOpt,
                      trailing: Icon(Icons.chevron_right,
                          size: 22, color: cs.onSurfaceVariant),
                      onTap: () => unawaited(
                          widget.controller.openSystemSettings('battery')),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 16),
          // ── 备份与诊断 ────────────────────────────────────────────────
          ContentCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [
                _SettingsRow(
                  icon: Icons.upload_file_outlined,
                  title: '导出配置快照',
                  subtitle: '打包订阅源、用户规则、应用分流与 DNS 偏好',
                  trailing: Icon(Icons.chevron_right,
                      size: 22, color: cs.onSurfaceVariant),
                  onTap: () => unawaited(_exportSnapshot()),
                ),
                const Divider(height: 1),
                _SettingsRow(
                  icon: Icons.download_for_offline_outlined,
                  title: '导入配置快照',
                  subtitle: '粘贴 JSON 快照一键恢复并热重载',
                  trailing: Icon(Icons.chevron_right,
                      size: 22, color: cs.onSurfaceVariant),
                  onTap: () => unawaited(_importSnapshot()),
                ),
                const Divider(height: 1),
                _SettingsRow(
                  icon: Icons.bug_report_outlined,
                  title: '复制脱敏诊断报告',
                  subtitle: '自动隐藏 IP 末段，便于排障与问题反馈',
                  trailing: Icon(Icons.copy_outlined,
                      size: 18, color: cs.onSurfaceVariant),
                  onTap: _copyDiagnostics,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // ── 关于 ──────────────────────────────────────────────────────
          ContentCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('罗网 Dragnet',
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Text(
                  '免证书的域名与连接级广告、跟踪器拦截。\n'
                  'Go 统一内核（libdragnet.so）+ Flutter 薄壳；'
                  '整机 GPL-3.0。',
                  style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurfaceVariant,
                      height: 1.6),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// 设置行：图标 + 标题/副标题 + 尾部（可带角标红点）。
class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.trailing,
    this.badge = false,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final bool badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          children: [
            Icon(icon, size: 20, color: cs.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface)),
                      ),
                      if (badge) ...[
                        const SizedBox(width: 6),
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                              color: cs.error, shape: BoxShape.circle),
                        ),
                      ],
                    ],
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5, color: cs.onSurfaceVariant)),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing!,
            ],
          ],
        ),
      ),
    );
  }
}

class _GlassModeSegmented extends StatelessWidget {
  const _GlassModeSegmented();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final liquid = GlassMaterialScope.of(context) == GlassMaterialMode.liquid;
    // 分段控件（指南 §10 简版）：高亮块 AnimatedPositioned 200ms easeOutCubic
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      const items = ['液态', 'Material'];
      return GlassSurface(
        height: 40,
        padding: const EdgeInsets.all(4),
        child: Stack(
          children: [
            AnimatedPositioned(
              duration: GlassTokens.motionDuration,
              curve: GlassTokens.motionCurve,
              left: liquid ? 0 : w / 2 - 4,
              top: 0,
              width: w / 2 - 4,
              height: 32,
              child: Container(
                decoration: BoxDecoration(
                  color: GlassTokens.selectedHighlight(cs),
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
            Row(
              children: [
                for (final (i, label) in items.indexed)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        final next = i == 0
                            ? GlassMaterialMode.liquid
                            : GlassMaterialMode.material;
                        glassMaterialMode.value = next;
                        if (next == GlassMaterialMode.liquid) {
                          unawaited(warmUpLiquidGlassShaders());
                        }
                        unawaited(SubscriptionService.instance
                            .saveAppConfig(glassMode: glassModeToKey(next)));
                      },
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: GlassTokens.motionDuration,
                          style: DefaultTextStyle.of(context).style.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: (i == 0) == liquid
                                ? cs.onSurface
                                : cs.onSurfaceVariant,
                          ),
                          child: Text(label),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      );
    });
  }
}

class _ThemeChip extends StatelessWidget {
  const _ThemeChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: GlassTokens.motionDuration,
        curve: GlassTokens.motionCurve,
        height: 36,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: 0.16)
              : cs.onSurface.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(GlassTokens.innerRadius),
          border: Border.all(
            color: selected
                ? cs.primary.withValues(alpha: 0.5)
                : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? cs.primary : cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
