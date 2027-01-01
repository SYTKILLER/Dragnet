import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_header.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/app_bypass.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';

/// 应用分流（分应用绕过）管理页：
/// 勾选的应用将写入 config/bypass-apps.txt，在 VPN 启动时通过 Android
/// VpnService.Builder.addDisallowedApplication 直连物理网络，不经本地拦截。
class AppBypassPage extends StatefulWidget {
  const AppBypassPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<AppBypassPage> createState() => _AppBypassPageState();
}

class _AppBypassPageState extends State<AppBypassPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<InstalledAppInfo> _apps = const [];
  bool _loading = true;
  bool _restarting = false;
  bool _showSystem = false;
  String _filter = 'all'; // all | bypassed | recommended

  AppBypassService get _svc => AppBypassService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    await _svc.ensureLoaded(widget.controller.rulesDir);
    final apps = await widget.controller.fetchInstalledApps();
    if (!mounted) return;
    setState(() {
      _apps = apps;
      _loading = false;
    });
  }

  void _snack(String msg) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        width: 340,
        behavior: SnackBarBehavior.floating,
      ));
  }

  Future<void> _restartNow() async {
    if (_restarting) return;
    HapticFeedback.mediumImpact();
    setState(() => _restarting = true);
    final ok = await widget.controller.restartBlock();
    if (!mounted) return;
    setState(() => _restarting = false);
    _snack(ok ? '已重新连接拦截，应用分流规则已生效' : '重连失败，请返回防护页查看详情');
  }

  List<InstalledAppInfo> _filteredApps() {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _apps.where((app) {
      if (!_showSystem && app.isSystem && !_svc.isBypassed(app.packageName)) {
        return false;
      }
      if (_filter == 'bypassed' && !_svc.isBypassed(app.packageName)) {
        return false;
      }
      if (_filter == 'recommended' && !app.isRecommended) {
        return false;
      }
      if (q.isNotEmpty) {
        return app.label.toLowerCase().contains(q) ||
            app.packageName.toLowerCase().contains(q);
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    final viewBottom = MediaQuery.of(context).padding.bottom;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.controller, _svc]),
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final filtered = _filteredApps();
        final unappliedRecommended = _apps
            .where((a) => a.isRecommended && !_svc.isBypassed(a.packageName))
            .toList();
        return Scaffold(
          body: GlassHeaderOverlay(
            title: '应用分流',
          leading: HeaderIconButton(
            icon: Icons.arrow_back,
            tooltip: '返回',
            onTap: () => Navigator.of(context).maybePop(),
          ),
          actions: [
            HeaderIconButton(
              icon: Icons.clear_all,
              tooltip: '清空绕过名单',
              onTap: _svc.count == 0
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      unawaited(_svc.clearAll());
                      _snack('已清空绕过列表');
                    },
            ),
          ],
          body: ListView.builder(
            padding: EdgeInsets.fromLTRB(16,
                statusBar + GlassTokens.headerRowHeight + 12, 16, 24 + viewBottom),
            itemCount: _loading
                ? 2
                : (filtered.isEmpty ? 2 : filtered.length + 1),
            itemBuilder: (context, i) {
              if (i == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 顶部说明 + 运行态重连横幅
                    ContentCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.call_split_outlined,
                                  size: 19, color: cs.primary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '已绕过 ${_svc.count} 个应用',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              if (widget.controller.running &&
                                  _svc.hasPendingChanges)
                                GlassSurface(
                                  height: 30,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12),
                                  onTap: _restarting
                                      ? null
                                      : () => unawaited(_restartNow()),
                                  child: Center(
                                    child: _restarting
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2),
                                          )
                                        : Text('立即重连生效',
                                            style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: cs.primary)),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '勾选的应用将直接走物理网络，不经过本地拦截（适合网银、支付、代理软件或特定游戏）。',
                            style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                                height: 1.45),
                          ),
                        ],
                      ),
                    ),
                    if (unappliedRecommended.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      ContentCard(
                        radius: GlassTokens.innerRadius,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          unawaited(_svc.addAll(unappliedRecommended
                              .map((e) => e.packageName)));
                          _snack(
                              '已一键豁免 ${unappliedRecommended.length} 个推荐应用');
                        },
                        child: Row(
                          children: [
                            Icon(Icons.auto_fix_high_outlined,
                                size: 18, color: cs.primary),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '发现 ${unappliedRecommended.length} 个支付/银行/代理类应用，点此一键豁免',
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary),
                              ),
                            ),
                            Icon(Icons.chevron_right,
                                size: 18, color: cs.primary),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    // 搜索框
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(fontSize: 13.5),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search,
                            size: 18, color: cs.onSurfaceVariant),
                        suffixIcon: _searchCtrl.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() {});
                                },
                              ),
                        hintText: '搜索应用名称或包名',
                        filled: true,
                        fillColor: cs.onSurface.withValues(alpha: 0.04),
                        border: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(GlassTokens.innerRadius),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 9),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // 筛选条 + 显示系统应用
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final (label, val) in const [
                                  ('全部', 'all'),
                                  ('已绕过', 'bypassed'),
                                  ('推荐豁免', 'recommended'),
                                ]) ...[
                                  _Chip(
                                    label: label,
                                    selected: _filter == val,
                                    onTap: () => setState(() => _filter = val),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                _Chip(
                                  label: '含系统应用',
                                  selected: _showSystem,
                                  onTap: () => setState(
                                      () => _showSystem = !_showSystem),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${filtered.length} 项',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                );
              }
              if (_loading) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (filtered.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 44),
                  child: EmptyState(
                    icon: Icons.apps_outlined,
                    title: '没有匹配的应用',
                    subtitle: '试试清空搜索关键词或开启「含系统应用」',
                  ),
                );
              }
              final app = filtered[i - 1];
              final bypassed = _svc.isBypassed(app.packageName);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _AppRow(
                  app: app,
                  bypassed: bypassed,
                  onToggle: () {
                    HapticFeedback.selectionClick();
                    unawaited(_svc.toggle(app.packageName));
                  },
                ),
              );
            },
          ),
          ),
        );
      },
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: 0.16)
              : cs.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? cs.primary.withValues(alpha: 0.5)
                : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? cs.primary : cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    required this.app,
    required this.bypassed,
    required this.onToggle,
  });

  final InstalledAppInfo app;
  final bool bypassed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final initial =
        app.label.isEmpty ? '?' : app.label.characters.first.toUpperCase();
    return ContentCard(
      radius: GlassTokens.innerRadius,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      onTap: onToggle,
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: (bypassed ? cs.primary : cs.onSurfaceVariant)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                initial,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: bypassed ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        app.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    if (app.recommendedTag != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          app.recommendedTag!,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 1),
                Text(
                  app.packageName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: bypassed,
            onChanged: (_) => onToggle(),
          ),
        ],
      ),
    );
  }
}
