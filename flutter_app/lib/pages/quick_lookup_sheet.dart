import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_dialog.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/activity_store.dart';
import '../services/builtin_rules.dart';
import '../services/rule_source.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';
import 'match_test_page.dart';

/// 全局「速查 / 自检」底部浮层（方案 A）：一框三用——
/// ① 实时引擎判定（支持直接粘贴完整 URL 自动剥离域名，含一键放行/拦截）
/// ② 最近日志命中（来自 ActivityStore）
/// ③ 已有规则命中（用户规则 + 内置种子规则）
Future<void> showQuickLookupSheet(
  BuildContext context,
  AppController controller, {
  String initialQuery = '',
}) {
  return showGlassBottomSheet<void>(
    context,
    title: '速查与自检',
    scrollable: false,
    builder: (_) => _QuickLookupContent(
      controller: controller,
      initialQuery: initialQuery,
    ),
  );
}

class _QuickLookupContent extends StatefulWidget {
  const _QuickLookupContent({
    required this.controller,
    required this.initialQuery,
  });

  final AppController controller;
  final String initialQuery;

  @override
  State<_QuickLookupContent> createState() => _QuickLookupContentState();
}

class _QuickLookupContentState extends State<_QuickLookupContent> {
  late final TextEditingController _input =
      TextEditingController(text: widget.initialQuery);
  MatchResult? _match;
  String? _matchError;
  bool _busy = false;
  String _queriedDomain = '';
  List<UserRuleEntry> _userRules = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadUserRules());
    if (widget.initialQuery.trim().isNotEmpty) {
      unawaited(Future.microtask(_runQuery));
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _loadUserRules() async {
    final lines = await SubscriptionService.instance.readUserRuleLines();
    if (!mounted) return;
    setState(() => _userRules = parseUserRules(lines.join('\n')));
  }

  Future<void> _runQuery() async {
    final domain = extractDomainFromInput(_input.text);
    if (domain.isEmpty || _busy) return;
    HapticFeedback.selectionClick();
    setState(() {
      _busy = true;
      _matchError = null;
      _queriedDomain = domain;
    });
    final res = await widget.controller.matchTest(domain);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (res == null) {
        _match = null;
        _matchError = '引擎当前空载或未运行，仅展示本地日志与已有规则检索';
      } else {
        _match = res;
      }
    });
  }

  Future<void> _quickRule(bool allow) async {
    if (_queriedDomain.isEmpty) return;
    HapticFeedback.selectionClick();
    final messenger = ScaffoldMessenger.maybeOf(
        Navigator.of(context, rootNavigator: true).context);
    final msg = await widget.controller
        .addQuickUserRule(_queriedDomain, allow: allow);
    if (!mounted) return;
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        width: 340,
        behavior: SnackBarBehavior.floating,
      ));
    await _loadUserRules();
    await _runQuery();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final q = extractDomainFromInput(_input.text);
    final recentLogs = q.isEmpty
        ? const <LogEvent>[]
        : ActivityStore.instance.searchRecent(q, limit: 6);
    final hitUserRules = q.isEmpty
        ? const <UserRuleEntry>[]
        : _userRules
            .where((e) =>
                e.domain.toLowerCase().contains(q) ||
                e.raw.toLowerCase().contains(q))
            .take(5)
            .toList();
    final hitBuiltIns = q.isEmpty
        ? const <BuiltInRuleEntry>[]
        : BuiltInRulesService.instance.entries
            .where((e) => e.domain.toLowerCase().contains(q))
            .take(5)
            .toList();

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 540),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 搜索与自检输入框
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  autofocus: widget.initialQuery.isEmpty,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => unawaited(_runQuery()),
                  style: const TextStyle(fontSize: 14, fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search,
                        size: 20, color: cs.onSurfaceVariant),
                    suffixIcon: _input.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _input.clear();
                              setState(() {
                                _match = null;
                                _matchError = null;
                                _queriedDomain = '';
                              });
                            },
                          ),
                    hintText: '输入域名或粘贴链接（如 doubleclick.net）',
                    hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontSize: 13.5,
                          color: cs.onSurfaceVariant,
                        ),
                    border: OutlineInputBorder(
                        borderRadius:
                            BorderRadius.circular(GlassTokens.innerRadius)),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GlassSurface(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                onTap: _busy ? null : () => unawaited(_runQuery()),
                child: Center(
                  widthFactor: 1,
                  child: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text('检测',
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: cs.primary)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_queriedDomain.isEmpty && q.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: EmptyState(
                        icon: Icons.manage_search,
                        title: '一框查判定、查日志、查规则',
                        subtitle:
                            '支持粘贴完整网址，自动提取域名并检索当前引擎与最近动态',
                      ),
                    ),
                  // ① 引擎实时判定
                  if (_match != null) ...[
                    _MatchSummaryCard(
                      domain: _queriedDomain,
                      result: _match!,
                      onAllow: () => unawaited(_quickRule(true)),
                      onBlock: () => unawaited(_quickRule(false)),
                    ),
                    const SizedBox(height: 12),
                  ] else if (_matchError != null) ...[
                    ContentCard(
                      radius: GlassTokens.innerRadius,
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline,
                              size: 18, color: cs.onSurfaceVariant),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(_matchError!,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    color: cs.onSurfaceVariant)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  // ② 最近动态命中
                  if (recentLogs.isNotEmpty) ...[
                    _SectionTitle(
                        label: '最近动态命中（${recentLogs.length}）',
                        icon: Icons.bolt_outlined),
                    const SizedBox(height: 6),
                    for (final ev in recentLogs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: _MiniLogItem(event: ev),
                      ),
                    const SizedBox(height: 8),
                  ],
                  // ③ 已有规则命中
                  if (hitUserRules.isNotEmpty || hitBuiltIns.isNotEmpty) ...[
                    _SectionTitle(
                        label:
                            '本地已有规则（${hitUserRules.length + hitBuiltIns.length}）',
                        icon: Icons.rule_outlined),
                    const SizedBox(height: 6),
                    for (final u in hitUserRules)
                      _MiniRuleItem(
                        domain: u.kind == UserRuleKind.other ? u.raw : u.domain,
                        source: '用户规则',
                        isAllow: u.kind == UserRuleKind.allow,
                        enabled: true,
                      ),
                    for (final b in hitBuiltIns)
                      _MiniRuleItem(
                        domain: b.domain,
                        source: b.file == protectedAllowFileName
                            ? '保护清单'
                            : '内置种子',
                        isAllow: b.kind == BuiltInKind.allow,
                        enabled: b.enabled,
                      ),
                  ],
                  const SizedBox(height: 8),
                  GlassSurface(
                    height: 38,
                    borderRadius:
                        BorderRadius.circular(GlassTokens.innerRadius),
                    onTap: () {
                      final seed = _input.text.trim();
                      Navigator.of(context, rootNavigator: true).pop();
                      unawaited(Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => MatchTestPage(
                          controller: widget.controller,
                          initialInput: seed,
                        ),
                      )));
                    },
                    child: Center(
                      child: Text('进入自检实验室（批量检测 / 7 项体检）',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.primary)),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MatchSummaryCard extends StatelessWidget {
  const _MatchSummaryCard({
    required this.domain,
    required this.result,
    required this.onAllow,
    required this.onBlock,
  });

  final String domain;
  final MatchResult result;
  final VoidCallback onAllow;
  final VoidCallback onBlock;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isBlock = result.action == 'BLOCK';
    final isAllow = result.action == 'ALLOW';
    final color = isBlock
        ? cs.error
        : isAllow
            ? cs.primary
            : cs.onSurfaceVariant;
    final zh = switch (result.action) {
      'BLOCK' => '命中阻断',
      'ALLOW' => '命中放行（白名单）',
      _ => '未命中规则（默认放行）',
    };
    return ContentCard(
      radius: GlassTokens.innerRadius,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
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
                child: Text(result.action,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: color)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(zh,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: color)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(domain,
              style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace')),
          if (result.rule.isNotEmpty || result.list.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text.rich(
              TextSpan(
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                children: [
                  const TextSpan(text: '规则：'),
                  TextSpan(
                    text: result.rule.isEmpty ? '—' : result.rule,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  const TextSpan(text: '  ·  来源：'),
                  TextSpan(
                    text: result.list.isEmpty ? '—' : result.list,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              if (!isAllow)
                Expanded(
                  child: GlassSurface(
                    height: 36,
                    borderRadius:
                        BorderRadius.circular(GlassTokens.innerRadius),
                    onTap: onAllow,
                    child: Center(
                      child: Text('加入放行',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.primary)),
                    ),
                  ),
                ),
              if (!isAllow && !isBlock) const SizedBox(width: 8),
              if (!isBlock)
                Expanded(
                  child: GlassSurface(
                    height: 36,
                    borderRadius:
                        BorderRadius.circular(GlassTokens.innerRadius),
                    onTap: onBlock,
                    child: Center(
                      child: Text('加入拦截',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.error)),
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

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.label, required this.icon});

  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: cs.onSurfaceVariant),
        const SizedBox(width: 6),
        Text(label,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant)),
      ],
    );
  }
}

class _MiniLogItem extends StatelessWidget {
  const _MiniLogItem({required this.event});

  final LogEvent event;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = switch (event.action) {
      'block' => cs.error,
      'allow' => cs.primary,
      _ => cs.onSurfaceVariant,
    };
    return ContentCard(
      radius: GlassTokens.innerRadius,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              event.domain.isEmpty ? event.dest : event.domain,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
            ),
          ),
          const SizedBox(width: 6),
          Text(event.kind.toUpperCase(),
              style: TextStyle(
                  fontSize: 10.5,
                  fontFamily: 'monospace',
                  color: cs.onSurfaceVariant)),
          const SizedBox(width: 6),
          Text(
            switch (event.action) {
              'block' => '拦截',
              'allow' => '放行',
              'forward' => '转发',
              'relay' => '中继',
              _ => event.action,
            },
            style: TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}

class _MiniRuleItem extends StatelessWidget {
  const _MiniRuleItem({
    required this.domain,
    required this.source,
    required this.isAllow,
    required this.enabled,
  });

  final String domain;
  final String source;
  final bool isAllow;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = isAllow ? cs.primary : cs.error;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: ContentCard(
          radius: GlassTokens.innerRadius,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                isAllow ? Icons.verified_outlined : Icons.block_outlined,
                size: 16,
                color: color,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(domain,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(fontSize: 13, fontFamily: 'monospace')),
              ),
              Text(
                '$source · ${enabled ? (isAllow ? '放行' : '拦截') : '已停用'}',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
