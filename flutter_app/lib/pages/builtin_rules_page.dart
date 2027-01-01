import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_header.dart';
import '../design/glass_tokens.dart';
import '../services/builtin_rules.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';

/// 内置规则独立分组检索页：消除嵌套滚动，按种子注释自动分组，支持关键词搜索与单项启停。
class BuiltInRulesPage extends StatefulWidget {
  const BuiltInRulesPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<BuiltInRulesPage> createState() => _BuiltInRulesPageState();
}

class _BuiltInRulesPageState extends State<BuiltInRulesPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _filter = 'all'; // all | block | allow | disabled

  BuiltInRulesService get _svc => BuiltInRulesService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_svc.ensureLoaded(widget.controller.rulesDir));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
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

  Future<void> _toggle(BuiltInRuleEntry e) async {
    if (_svc.busy) return;
    HapticFeedback.selectionClick();
    final wasEnabled = e.enabled;
    final ok = await _svc.toggle(e);
    if (!mounted) return;
    if (!ok) {
      _snack('启停写盘失败：${e.domain}');
      return;
    }
    final rc = await widget.controller.reloadRules();
    await widget.controller.refreshRuleInfo();
    if (!mounted) return;
    _snack('已${wasEnabled ? '停用' : '启用'} ${e.domain}'
        '${rc == 0 ? '（已即时生效）' : '（重载失败 rc=$rc）'}');
  }

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    final viewBottom = MediaQuery.of(context).padding.bottom;
    return AnimatedBuilder(
      animation: _svc,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final q = _searchCtrl.text.trim().toLowerCase();
        final filtered = _svc.entries.where((e) {
          if (_filter == 'block' && e.kind != BuiltInKind.block) return false;
          if (_filter == 'allow' && e.kind != BuiltInKind.allow) return false;
          if (_filter == 'disabled' && e.enabled) return false;
          if (q.isNotEmpty) {
            return e.domain.toLowerCase().contains(q) ||
                e.group.toLowerCase().contains(q);
          }
          return true;
        }).toList();

        // 按出现顺序保留分组
        final grouped = <String, List<BuiltInRuleEntry>>{};
        for (final e in filtered) {
          grouped.putIfAbsent(e.group, () => []).add(e);
        }
        final groupEntries = grouped.entries.toList();

        return Scaffold(
          body: GlassHeaderOverlay(
            title: '内置规则（${_svc.entries.length}）',
          leading: HeaderIconButton(
            icon: Icons.arrow_back,
            tooltip: '返回',
            onTap: () => Navigator.of(context).maybePop(),
          ),
          body: ListView(
            padding: EdgeInsets.fromLTRB(16,
                statusBar + GlassTokens.headerRowHeight + 12, 16, 24 + viewBottom),
            children: [
              TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon:
                      Icon(Icons.search, size: 18, color: cs.onSurfaceVariant),
                  suffixIcon: _searchCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {});
                          },
                        ),
                  hintText: '搜索域名或分组（如 Google / 支付）',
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
              const SizedBox(height: 8),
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
                            ('已停用', 'disabled'),
                          ]) ...[
                            _FilterChip(
                              label: label,
                              selected: _filter == val,
                              onTap: () => setState(() => _filter = val),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                  ),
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
              const SizedBox(height: 12),
              if (groupEntries.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: EmptyState(
                    icon: Icons.tune,
                    title: '没有匹配的内置规则',
                    subtitle: '尝试清空关键词或切换上方筛选条件',
                  ),
                )
              else
                for (final g in groupEntries) ...[
                  ContentCard(
                    padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                g.key,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            Text(
                              '${g.value.where((x) => x.enabled).length}/${g.value.length}',
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        for (final (idx, e) in g.value.indexed) ...[
                          if (idx > 0)
                            Divider(
                              height: 1,
                              color: cs.outlineVariant.withValues(alpha: 0.25),
                            ),
                          _BuiltInRow(
                            entry: e,
                            busy: _svc.busy,
                            onToggle: () => unawaited(_toggle(e)),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
            ],
          ),
          ),
        );
      },
    );
  }
}

class _BuiltInRow extends StatelessWidget {
  const _BuiltInRow({
    required this.entry,
    required this.busy,
    required this.onToggle,
  });

  final BuiltInRuleEntry entry;
  final bool busy;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isBlock = entry.kind == BuiltInKind.block;
    final color = isBlock ? cs.error : cs.primary;
    return Opacity(
      opacity: entry.enabled ? 1 : 0.48,
      child: Row(
        children: [
          Icon(
            isBlock ? Icons.block_outlined : Icons.verified_outlined,
            size: 17,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              entry.domain,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
            ),
          ),
          if (!entry.enabled) ...[
            const SizedBox(width: 4),
            Text('已停用',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ],
          const SizedBox(width: 4),
          Text(isBlock ? '拦截' : '放行',
              style: TextStyle(fontSize: 11.5, color: color)),
          Switch(
            value: entry.enabled,
            onChanged: busy ? null : (_) => onToggle(),
          ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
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
