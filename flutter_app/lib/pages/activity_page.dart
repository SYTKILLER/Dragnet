import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_dialog.dart';
import '../design/glass_header.dart';
import '../design/glass_reveal.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/activity_store.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';
import 'quick_lookup_sheet.dart';

/// 统一「动态」页（Tab 1）：顶部分段在「实时流水」与「拦截洞察」之间切换。
/// - 实时流水：搜索、暂停/继续流刷新、结果×协议多维筛选、点行完整归因抽屉（支持放行精确域/主域）。
/// - 拦截洞察：8 项平衡协议指标、离线广告生态分布、Top 拦截域名（一键放行）、Top 命中规则源。
class ActivityPage extends StatefulWidget {
  const ActivityPage({
    super.key,
    required this.controller,
    this.onOpenDashboard,
  });

  final AppController controller;
  final VoidCallback? onOpenDashboard;

  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  int _tab = 0; // 0=实时流水, 1=拦截洞察
  String _actionFilter = 'all'; // all | block | allow | forward
  String _protoFilter = 'all'; // all | dns | tcp | udp
  bool _showFab = false;

  ActivityStore get _store => ActivityStore.instance;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    if (widget.controller.running) {
      unawaited(widget.controller.syncLogsNow());
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    final show = _scroll.hasClients && _scroll.position.pixels >= 300;
    if (show != _showFab) setState(() => _showFab = show);
  }

  void _snack(String msg, {VoidCallback? undo}) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        width: 340,
        behavior: SnackBarBehavior.floating,
        action: undo == null
            ? null
            : SnackBarAction(label: '撤销', onPressed: undo),
      ));
  }

  Future<void> _quickRule(String domain, {required bool allow}) async {
    HapticFeedback.selectionClick();
    final msg = await widget.controller.addQuickUserRule(domain, allow: allow);
    if (!mounted) return;
    _snack(
      msg,
      undo: msg.contains('即时生效')
          ? () => unawaited(widget.controller
              .removeQuickUserRule(domain, allow: allow)
              .then((ok) {
                if (mounted && ok) _snack('已撤销对 $domain 的规则');
              }))
          : null,
    );
  }

  List<LogEvent> _filteredEvents(List<LogEvent> all) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final out = <LogEvent>[];
    for (var i = all.length - 1; i >= 0; i--) {
      final e = all[i];
      if (_actionFilter == 'block' && e.action != 'block') continue;
      if (_actionFilter == 'allow' && e.action != 'allow') continue;
      if (_actionFilter == 'forward' &&
          e.action != 'forward' &&
          e.action != 'relay') {
        continue;
      }
      if (_protoFilter != 'all' && e.kind != _protoFilter) continue;
      if (q.isNotEmpty) {
        final hit = e.domain.toLowerCase().contains(q) ||
            e.rule.toLowerCase().contains(q) ||
            e.list.toLowerCase().contains(q) ||
            e.dest.toLowerCase().contains(q);
        if (!hit) continue;
      }
      out.add(e);
    }
    return out;
  }

  Future<void> _openEventDetail(LogEvent e) async {
    HapticFeedback.selectionClick();
    final domain = e.domain;
    final parent = domain.isEmpty ? null : registrableParentDomain(domain);
    await showGlassBottomSheet<void>(
      context,
      title: '判定详情',
      scrollable: true,
      builder: (sheetCtx) {
        final cs = Theme.of(sheetCtx).colorScheme;
        final color = _actionColor(e.action, cs);
        final time = DateTime.fromMillisecondsSinceEpoch(e.ts);
        final tsStr =
            '${time.hour.toString().padLeft(2, '0')}:'
            '${time.minute.toString().padLeft(2, '0')}:'
            '${time.second.toString().padLeft(2, '0')}.'
            '${time.millisecond.toString().padLeft(3, '0')}';

        void closeAndRun(VoidCallback fn) {
          Navigator.of(sheetCtx, rootNavigator: true).pop();
          fn();
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _actionLabel(e.action),
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: color),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: cs.onSurface.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    e.kind.toUpperCase(),
                    style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant),
                  ),
                ),
                const Spacer(),
                Text(
                  tsStr,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SelectableText(
              domain.isEmpty ? (e.dest.isEmpty ? '（无域名）' : e.dest) : domain,
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            _DetailKv('生态分类', domain.isEmpty ? '—' : classifyAdDomain(domain)),
            _DetailKv('命中规则', e.rule.isEmpty ? '—' : e.rule, mono: true),
            _DetailKv('来源列表', e.list.isEmpty ? '—' : e.list, mono: true),
            if (e.dest.isNotEmpty) _DetailKv('目标地址', e.dest, mono: true),
            if (e.process.isNotEmpty) _DetailKv('来源应用', e.process),
            const SizedBox(height: 16),
            if (domain.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: GlassSurface(
                      height: 40,
                      borderRadius:
                          BorderRadius.circular(GlassTokens.innerRadius),
                      onTap: () => closeAndRun(
                          () => unawaited(_quickRule(domain, allow: true))),
                      child: Center(
                        child: Text('放行此域',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: cs.primary)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GlassSurface(
                      height: 40,
                      borderRadius:
                          BorderRadius.circular(GlassTokens.innerRadius),
                      onTap: () => closeAndRun(
                          () => unawaited(_quickRule(domain, allow: false))),
                      child: Center(
                        child: Text('拦截此域',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: cs.error)),
                      ),
                    ),
                  ),
                ],
              ),
              if (parent != null) ...[
                const SizedBox(height: 8),
                GlassSurface(
                  height: 38,
                  borderRadius: BorderRadius.circular(GlassTokens.innerRadius),
                  onTap: () => closeAndRun(
                      () => unawaited(_quickRule(parent, allow: true))),
                  child: Center(
                    child: Text('放行主域（$parent）',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: cs.primary)),
                  ),
                ),
              ],
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                if (domain.isNotEmpty) ...[
                  Expanded(
                    child: GlassSurface(
                      height: 38,
                      borderRadius:
                          BorderRadius.circular(GlassTokens.innerRadius),
                      onTap: () => closeAndRun(() => unawaited(
                          showQuickLookupSheet(context, widget.controller,
                              initialQuery: domain))),
                      child: Center(
                        child: Text('在速查中复测',
                            style: TextStyle(
                                fontSize: 12.5, color: cs.onSurface)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: GlassSurface(
                    height: 38,
                    borderRadius:
                        BorderRadius.circular(GlassTokens.innerRadius),
                    onTap: () => closeAndRun(() {
                      final copyText = domain.isEmpty ? e.dest : domain;
                      Clipboard.setData(ClipboardData(text: copyText));
                      _snack('已复制 $copyText');
                    }),
                    child: Center(
                      child: Text('复制域名',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurface)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.controller, _store]),
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final isLogsTab = _tab == 0;
        final filtered = _filteredEvents(_store.events);
        return GlassHeaderOverlay(
          title: '动态',
          actions: [
            if (isLogsTab) ...[
              HeaderIconButton(
                icon: _store.streamPaused
                    ? Icons.play_circle_outline
                    : Icons.pause_circle_outline,
                color: _store.streamPaused ? cs.primary : cs.onSurface,
                tooltip: _store.streamPaused ? '继续刷新' : '暂停刷新',
                onTap: () {
                  HapticFeedback.selectionClick();
                  _store.setStreamPaused(!_store.streamPaused);
                },
              ),
              HeaderIconButton(
                icon: Icons.delete_sweep_outlined,
                tooltip: '清屏',
                onTap: _store.events.isEmpty && _store.pendingCount == 0
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        _store.clearView();
                      },
              ),
            ],
          ],
          body: isLogsTab
              ? _buildLogsBody(context, statusBar, filtered)
              : _buildInsightsBody(context, statusBar),
          extra: [
            if (isLogsTab)
              Positioned(
                right: 16,
                bottom: 24 + MediaQuery.of(context).padding.bottom,
                child: ScrollToTopFab(
                  visible: _showFab,
                  onPressed: () => unawaited(_scroll.animateTo(
                    0,
                    duration: const Duration(milliseconds: 320),
                    curve: GlassTokens.motionCurve,
                  )),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildModeSwitcher(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ContentCard(
      radius: GlassTokens.innerRadius,
      padding: const EdgeInsets.all(4),
      child: Row(
        children: [
          for (final (idx, label, icon) in const [
            (0, '实时流水', Icons.receipt_long_outlined),
            (1, '拦截洞察', Icons.insights_outlined),
          ])
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_tab == idx) return;
                  HapticFeedback.selectionClick();
                  setState(() => _tab = idx);
                },
                child: AnimatedContainer(
                  duration: GlassTokens.motionDuration,
                  curve: GlassTokens.motionCurve,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: _tab == idx
                        ? cs.primary.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon,
                          size: 16,
                          color: _tab == idx ? cs.primary : cs.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              _tab == idx ? FontWeight.w700 : FontWeight.w500,
                          color: _tab == idx ? cs.primary : cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLogsBody(
    BuildContext context,
    double statusBar,
    List<LogEvent> filtered,
  ) {
    final cs = Theme.of(context).colorScheme;
    final viewBottom = MediaQuery.of(context).padding.bottom;
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(16,
          statusBar + GlassTokens.headerRowHeight + 12, 16, 24 + viewBottom),
      itemCount: filtered.isEmpty ? 2 : filtered.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildModeSwitcher(context),
              const SizedBox(height: 10),
              // 搜索框
              TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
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
                  hintText: '搜索域名、规则、来源列表或 IP',
                  hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontSize: 13.5,
                        color: cs.onSurfaceVariant,
                      ),
                  filled: true,
                  fillColor: cs.onSurface.withValues(alpha: 0.04),
                  border: OutlineInputBorder(
                    borderRadius:
                        BorderRadius.circular(GlassTokens.innerRadius),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                ),
              ),
              if (_store.streamPaused) ...[
                const SizedBox(height: 8),
                ContentCard(
                  radius: GlassTokens.innerRadius,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  onTap: () => _store.setStreamPaused(false),
                  child: Row(
                    children: [
                      Icon(Icons.pause_circle_filled,
                          size: 16, color: cs.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _store.pendingCount > 0
                              ? '流刷新已暂停 · 新增 ${_store.pendingCount} 条记录，点此恢复'
                              : '流刷新已暂停，点此恢复实时滚动',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: cs.primary),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              // 动作筛选 + 协议筛选 + 条数
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final (label, val) in const [
                            ('全部', 'all'),
                            ('拦截', 'block'),
                            ('放行', 'allow'),
                            ('转发', 'forward'),
                          ]) ...[
                            _FilterPill(
                              label: label,
                              selected: _actionFilter == val,
                              onTap: () => setState(() => _actionFilter = val),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Container(
                            width: 1,
                            height: 16,
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            color: cs.outlineVariant.withValues(alpha: 0.4),
                          ),
                          for (final (label, val) in const [
                            ('全协议', 'all'),
                            ('DNS', 'dns'),
                            ('TCP', 'tcp'),
                            ('UDP', 'udp'),
                          ]) ...[
                            _FilterPill(
                              label: label,
                              selected: _protoFilter == val,
                              onTap: () => setState(() => _protoFilter = val),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${filtered.length} 条',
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
        if (filtered.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: EmptyState(
              icon: widget.controller.running
                  ? Icons.receipt_long_outlined
                  : Icons.shield_outlined,
              title: widget.controller.running ? '暂无匹配的转发记录' : '防护未开启',
              subtitle: widget.controller.running
                  ? '产生网络请求后将在这里实时呈现，点任意记录可一键放行或拦截'
                  : '在「防护」页开启拦截后，这里将实时展示域名与连接判定流水',
            ),
          );
        }
        final e = filtered[i - 1];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _ActivityLogRow(
            event: e,
            onTap: () => unawaited(_openEventDetail(e)),
          ),
        );
      },
    );
  }

  Widget _buildInsightsBody(BuildContext context, double statusBar) {
    final cs = Theme.of(context).colorScheme;
    final viewBottom = MediaQuery.of(context).padding.bottom;
    final s = widget.controller.stats;
    final topDomains = _store.topBlockedDomains(limit: 10);
    final topLists = _store.topHitLists(limit: 6);
    final categories = _store.categoryBreakdown();
    final hasRunningStats = widget.controller.running && s != null;

    return ListView(
      padding: EdgeInsets.fromLTRB(16,
          statusBar + GlassTokens.headerRowHeight + 12, 16, 24 + viewBottom),
      children: [
        _buildModeSwitcher(context),
        const SizedBox(height: 14),
        if (!hasRunningStats && topDomains.isEmpty) ...[
          const SizedBox(height: 64),
          const EmptyState(
            icon: Icons.insights_outlined,
            title: '内核未运行',
            subtitle: '在「防护」页开启拦截后，这里展示实时统计、广告生态归类与 Top 拦截榜',
          ),
          if (widget.onOpenDashboard != null) ...[
            const SizedBox(height: 16),
            Center(
              child: GlassSurface(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                onTap: widget.onOpenDashboard,
                child: Center(
                  widthFactor: 1,
                  child: Text('前往防护页开启',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: cs.primary)),
                ),
              ),
            ),
          ],
        ] else ...[
          if (hasRunningStats) ...[
            _buildStatsSection(context, s),
            const SizedBox(height: 14),
          ],
          if (categories.isNotEmpty) ...[
            _buildCategoryCard(context, categories),
            const SizedBox(height: 14),
          ],
          if (topDomains.isNotEmpty) ...[
            _buildTopDomainsCard(context, topDomains),
            const SizedBox(height: 14),
          ],
          if (topLists.isNotEmpty) _buildTopListsCard(context, topLists),
        ],
      ],
    );
  }

  Widget _buildStatsSection(BuildContext context, KernelStats s) {
    final cs = Theme.of(context).colorScheme;
    final dnsTotal = s.dnsBlocked + s.dnsForwarded;
    final dnsRate = dnsTotal == 0
        ? '0.0%'
        : '${(s.dnsBlocked * 100 / dnsTotal).toStringAsFixed(1)}%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ContentCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(Icons.timer_outlined, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Text('本次已运行 ${formatUptime(s.uptimeSec)}',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600)),
              const Spacer(),
              if (s.isPaused)
                Text('临时暂停中',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.amber.shade700)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        GridView.count(
          padding: EdgeInsets.zero,
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 2.1,
          children: [
            StatTile(
                label: 'DNS 阻断',
                value: '${s.dnsBlocked}',
                valueColor: cs.error),
            StatTile(
                label: 'DNS 放行',
                value: '${s.dnsForwarded}',
                valueColor: cs.primary),
            StatTile(
                label: 'DNS 阻断率',
                value: dnsRate,
                valueColor: s.dnsBlocked > 0 ? cs.error : null),
            StatTile(
                label: '真实 IP 缓存',
                value: '${s.cache}',
                valueColor: cs.primary),
            StatTile(label: 'TCP 阻断', value: '${s.tcpBlocked}'),
            StatTile(label: 'TCP 转发', value: '${s.tcpRelayed}'),
            StatTile(label: 'UDP 阻断', value: '${s.udpBlocked}'),
            StatTile(label: 'UDP 转发', value: '${s.udpRelayed}'),
          ],
        ),
      ],
    );
  }

  Widget _buildCategoryCard(
      BuildContext context, List<CategoryStat> categories) {
    final cs = Theme.of(context).colorScheme;
    final total = categories.fold<int>(0, (sum, c) => sum + c.count);
    return ContentCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.pie_chart_outline, size: 19, color: cs.primary),
              const SizedBox(width: 8),
              Text('广告生态归类',
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600)),
              const Spacer(),
              Text('本地离线分析',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: 12),
          for (final c in categories) ...[
            Row(
              children: [
                Expanded(
                  child: Text(c.category,
                      style: TextStyle(fontSize: 13, color: cs.onSurface)),
                ),
                Text(
                  '${c.count} 次（${total == 0 ? 0 : (c.count * 100 / total).round()}%）',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: total == 0 ? 0 : c.count / total,
                minHeight: 5,
                backgroundColor: cs.onSurface.withValues(alpha: 0.06),
                valueColor: AlwaysStoppedAnimation(cs.primary),
              ),
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _buildTopDomainsCard(BuildContext context, List<DomainStat> items) {
    final cs = Theme.of(context).colorScheme;
    return ContentCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.leaderboard_outlined, size: 19, color: cs.error),
              const SizedBox(width: 8),
              Text('Top 被拦截域名',
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 10),
          for (final (idx, d) in items.indexed) ...[
            if (idx > 0) const Divider(height: 12),
            Row(
              children: [
                SizedBox(
                  width: 22,
                  child: Text(
                    '${idx + 1}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: idx < 3 ? cs.error : cs.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.domain,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            fontFamily: 'monospace'),
                      ),
                      Text(
                        '${d.category}${d.list.isNotEmpty ? ' · ${d.list}' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${d.count}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: cs.error,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 8),
                GlassSurface(
                  height: 28,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  onTap: () => unawaited(_quickRule(d.domain, allow: true)),
                  child: Center(
                    child: Text('放行',
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: cs.primary)),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTopListsCard(BuildContext context, List<ListStat> lists) {
    final cs = Theme.of(context).colorScheme;
    return ContentCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.layers_outlined, size: 19, color: cs.primary),
              const SizedBox(width: 8),
              Text('命中规则源分布',
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in lists)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${item.listName} · ${item.count}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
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

Color _actionColor(String action, ColorScheme cs) => switch (action) {
      'block' => cs.error,
      'allow' => cs.primary,
      _ => cs.onSurfaceVariant,
    };

String _actionLabel(String action) => switch (action) {
      'block' => '拦截',
      'allow' => '放行',
      'forward' => '转发',
      'relay' => '中继',
      _ => action,
    };

class _FilterPill extends StatelessWidget {
  const _FilterPill({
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

class _ActivityLogRow extends StatelessWidget {
  const _ActivityLogRow({required this.event, required this.onTap});

  final LogEvent event;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = _actionColor(event.action, cs);
    final title = event.domain.isEmpty ? event.dest : event.domain;
    final time = DateTime.fromMillisecondsSinceEpoch(event.ts);
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final ss = time.second.toString().padLeft(2, '0');
    final ruleOrList = event.list.isNotEmpty
        ? event.list
        : (event.rule.isNotEmpty ? event.rule : '—');
    return ContentCard(
      radius: GlassTokens.innerRadius,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: title.isEmpty ? cs.onSurfaceVariant : cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$hh:$mm:$ss · ${event.kind.toUpperCase()} · $ruleOrList',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _actionLabel(event.action),
            style: TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}

class _DetailKv extends StatelessWidget {
  const _DetailKv(this.label, this.value, {this.mono = false});

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(label,
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: mono ? 'monospace' : null,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
