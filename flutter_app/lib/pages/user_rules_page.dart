import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_header.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/activity_store.dart';
import '../services/rule_source.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';

/// 用户规则独立双模管理页（zzz-user-rules.txt）：
/// - 列表模式：搜索、筛选、单条启停（`! ` 前缀，对齐鸿蒙 M5-H）、精准删行与快捷添加。
/// - 原文编辑模式：批量粘贴编辑、实时语法守卫（捕获行尾注释防引擎静默丢行）、一键导出 Clash。
class UserRulesPage extends StatefulWidget {
  const UserRulesPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<UserRulesPage> createState() => _UserRulesPageState();
}

class _UserRulesPageState extends State<UserRulesPage> {
  final TextEditingController _addInput = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _rawCtrl = TextEditingController();

  List<String> _lines = [];
  int _mode = 0; // 0=列表模式, 1=原文编辑
  String _filter = 'all'; // all | block | allow | disabled
  bool _allow = false; // 快捷添加默认拦截
  bool _busy = false;

  SubscriptionService get _svc => SubscriptionService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _addInput.dispose();
    _searchCtrl.dispose();
    _rawCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final lines = await _svc.readUserRuleLines();
    if (!mounted) return;
    setState(() {
      _lines = lines;
      _rawCtrl.text = lines.join('\n');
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

  Future<void> _applyLines(List<String> nextLines, String okMsg) async {
    setState(() => _busy = true);
    final rc = await widget.controller.applyUserRules(nextLines);
    await widget.controller.refreshRuleInfo();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _lines = nextLines;
      _rawCtrl.text = nextLines.join('\n');
    });
    _snack(rc == 0 ? '$okMsg（已即时生效）' : '已写文件但重载失败（rc=$rc）');
  }

  Future<void> _add() async {
    if (_busy) return;
    final domain = extractDomainFromInput(_addInput.text);
    if (domain.isEmpty) return;
    if (!isValidDomain(domain)) {
      _snack('域名不合法：仅支持 [a-z0-9.-] 且至少含一个点');
      return;
    }
    final line = formatUserRuleLine(domain, allow: _allow);
    if (_lines.contains(line)) {
      _snack('规则已存在：$line');
      return;
    }
    HapticFeedback.selectionClick();
    final next = [..._lines, line];
    _addInput.clear();
    await _applyLines(next, '已添加 ${_allow ? '放行' : '拦截'} $domain');
  }

  Future<void> _toggleEntry(UserRuleEntry e) async {
    if (_busy) return;
    final next = toggleUserRuleLine(_lines, e.lineIndex);
    if (next == null) return;
    HapticFeedback.selectionClick();
    await _applyLines(next, '已${e.enabled ? '停用' : '启用'} ${e.domain}');
  }

  Future<void> _deleteEntry(UserRuleEntry e) async {
    if (_busy) return;
    final next = removeUserRuleLine(_lines, e.lineIndex);
    if (next == null) return;
    HapticFeedback.mediumImpact();
    await _applyLines(next, '已删除 ${e.domain.isEmpty ? e.raw : e.domain}');
  }

  Future<void> _saveRaw() async {
    if (_busy) return;
    final text = _rawCtrl.text.replaceAll('\r\n', '\n');
    final issues = validateUserRulesText(text);
    if (issues.isNotEmpty) {
      _snack('第 ${issues.first.lineNumber} 行存在语法问题：${issues.first.reason}');
      return;
    }
    HapticFeedback.mediumImpact();
    final next = text.split('\n');
    while (next.isNotEmpty && next.last.trim().isEmpty) {
      next.removeLast();
    }
    await _applyLines(next, '已保存 ${parseUserRules(text).length} 条用户规则');
  }

  void _copyAsClash() {
    final yaml = exportUserRulesAsClash(_lines.join('\n'));
    Clipboard.setData(ClipboardData(text: yaml));
    _snack('已复制 Clash classical 规则片段');
  }

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    final viewBottom = MediaQuery.of(context).padding.bottom;
    final cs = Theme.of(context).colorScheme;
    final entries = parseUserRules(_lines.join('\n'));

    return Scaffold(
      body: GlassHeaderOverlay(
        title: '用户规则（${entries.length}）',
      leading: HeaderIconButton(
        icon: Icons.arrow_back,
        tooltip: '返回',
        onTap: () => Navigator.of(context).maybePop(),
      ),
      actions: [
        HeaderIconButton(
          icon: Icons.ios_share_outlined,
          tooltip: '导出为 Clash 片段',
          onTap: entries.isEmpty ? null : _copyAsClash,
        ),
      ],
      body: ListView(
        padding: EdgeInsets.fromLTRB(16,
            statusBar + GlassTokens.headerRowHeight + 12, 16, 24 + viewBottom),
        children: [
          // 双模切换
          ContentCard(
            radius: GlassTokens.innerRadius,
            padding: const EdgeInsets.all(4),
            child: Row(
              children: [
                for (final (idx, label, icon) in const [
                  (0, '列表模式', Icons.list_alt_outlined),
                  (1, '原文编辑', Icons.code_outlined),
                ])
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (_mode == idx) return;
                        HapticFeedback.selectionClick();
                        setState(() {
                          _mode = idx;
                          if (idx == 1) _rawCtrl.text = _lines.join('\n');
                        });
                      },
                      child: AnimatedContainer(
                        duration: GlassTokens.motionDuration,
                        curve: GlassTokens.motionCurve,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: _mode == idx
                              ? cs.primary.withValues(alpha: 0.14)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon,
                                size: 16,
                                color: _mode == idx
                                    ? cs.primary
                                    : cs.onSurfaceVariant),
                            const SizedBox(width: 6),
                            Text(label,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: _mode == idx
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: _mode == idx
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                )),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_mode == 0)
            ..._buildListMode(context, entries)
          else
            ..._buildRawMode(context),
        ],
      ),
      ),
    );
  }

  List<Widget> _buildListMode(
      BuildContext context, List<UserRuleEntry> entries) {
    final cs = Theme.of(context).colorScheme;
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = entries.where((e) {
      if (_filter == 'block' && e.kind != UserRuleKind.block) return false;
      if (_filter == 'allow' && e.kind != UserRuleKind.allow) return false;
      if (_filter == 'disabled' && e.enabled) return false;
      if (q.isNotEmpty) {
        return e.domain.toLowerCase().contains(q) ||
            e.raw.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return [
      // 快捷添加卡片
      ContentCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _addInput,
                    enabled: !_busy,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => unawaited(_add()),
                    style:
                        const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '输入域名或粘贴链接，如 ads.example.com',
                      border: OutlineInputBorder(
                        borderRadius:
                            BorderRadius.circular(GlassTokens.innerRadius),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 9),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                GlassSurface(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onTap: _busy ? null : () => unawaited(_add()),
                  child: Center(
                    child: Text('添加',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.primary)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _TypeToggle(
                  label: '拦截（||域名^）',
                  selected: !_allow,
                  activeColor: cs.error,
                  onTap: () => setState(() => _allow = false),
                ),
                const SizedBox(width: 8),
                _TypeToggle(
                  label: '放行（优先白名单）',
                  selected: _allow,
                  activeColor: cs.primary,
                  onTap: () => setState(() => _allow = true),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      if (entries.isNotEmpty) ...[
        TextField(
          controller: _searchCtrl,
          onChanged: (_) => setState(() {}),
          style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: Icon(Icons.search, size: 18, color: cs.onSurfaceVariant),
            suffixIcon: _searchCtrl.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {});
                    },
                  ),
            hintText: '搜索已有用户规则',
            filled: true,
            fillColor: cs.onSurface.withValues(alpha: 0.04),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(GlassTokens.innerRadius),
              borderSide: BorderSide.none,
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (label, val) in const [
                ('全部', 'all'),
                ('拦截', 'block'),
                ('放行', 'allow'),
                ('已停用', 'disabled'),
              ]) ...[
                _TypeToggle(
                  label: label,
                  selected: _filter == val,
                  activeColor: cs.primary,
                  onTap: () => setState(() => _filter = val),
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
      ],
      if (filtered.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 36),
          child: EmptyState(
            icon: Icons.edit_note_outlined,
            title: entries.isEmpty ? '还没有用户规则' : '没有匹配的用户规则',
            subtitle: entries.isEmpty
                ? '在上方输入域名添加拦截/放行，或切换到「原文编辑」批量粘贴'
                : '试试清空关键词或切换筛选条件',
          ),
        )
      else
        for (final e in filtered) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _UserRuleRow(
              entry: e,
              busy: _busy,
              onToggle: e.kind == UserRuleKind.other
                  ? null
                  : () => unawaited(_toggleEntry(e)),
              onDelete: () => unawaited(_deleteEntry(e)),
            ),
          ),
        ],
    ];
  }

  List<Widget> _buildRawMode(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final issues = validateUserRulesText(_rawCtrl.text);
    return [
      ContentCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  issues.isEmpty
                      ? Icons.verified_outlined
                      : Icons.warning_amber_rounded,
                  size: 18,
                  color: issues.isEmpty ? cs.primary : cs.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    issues.isEmpty
                        ? '实时语法守卫：全部规则行格式正常'
                        : '发现 ${issues.length} 处语法风险（保存前请修正）',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: issues.isEmpty ? cs.primary : cs.error,
                    ),
                  ),
                ),
              ],
            ),
            if (issues.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final iss in issues.take(5))
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '• 第 ${iss.lineNumber} 行：${iss.reason}',
                    style: TextStyle(
                        fontSize: 11.5, color: cs.error, height: 1.4),
                  ),
                ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _rawCtrl,
              enabled: !_busy,
              maxLines: 14,
              minLines: 8,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.45,
                fontFamily: 'monospace',
              ),
              decoration: InputDecoration(
                hintText: '! 注释请独立成行\n||ads.example.com^\n@@||alipay.com^\$important',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(GlassTokens.innerRadius),
                ),
                contentPadding: const EdgeInsets.all(12),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: GlassSurface(
                    height: 40,
                    borderRadius:
                        BorderRadius.circular(GlassTokens.innerRadius),
                    onTap: _busy || issues.isNotEmpty
                        ? null
                        : () => unawaited(_saveRaw()),
                    child: Center(
                      child: _busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              '保存并热重载',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: issues.isEmpty
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ];
  }
}

class _TypeToggle extends StatelessWidget {
  const _TypeToggle({
    required this.label,
    required this.selected,
    required this.activeColor,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color activeColor;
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
              ? activeColor.withValues(alpha: 0.14)
              : cs.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? activeColor.withValues(alpha: 0.5)
                : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? activeColor : cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _UserRuleRow extends StatelessWidget {
  const _UserRuleRow({
    required this.entry,
    required this.busy,
    required this.onToggle,
    required this.onDelete,
  });

  final UserRuleEntry entry;
  final bool busy;
  final VoidCallback? onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isBlock = entry.kind == UserRuleKind.block;
    final color = entry.kind == UserRuleKind.other
        ? cs.onSurfaceVariant
        : (isBlock ? cs.error : cs.primary);
    return Opacity(
      opacity: entry.enabled ? 1 : 0.5,
      child: ContentCard(
        radius: GlassTokens.innerRadius,
        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
        child: Row(
          children: [
            Icon(
              entry.kind == UserRuleKind.other
                  ? Icons.help_outline
                  : (isBlock ? Icons.block_outlined : Icons.verified_outlined),
              size: 18,
              color: color,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.kind == UserRuleKind.other ? entry.raw : entry.domain,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'monospace'),
                  ),
                  Text(
                    entry.kind == UserRuleKind.other
                        ? '自定义规则行'
                        : '${isBlock ? '拦截' : '放行'}${entry.enabled ? '' : ' · 已停用'}',
                    style: TextStyle(fontSize: 11, color: color),
                  ),
                ],
              ),
            ),
            if (onToggle != null)
              Switch(
                value: entry.enabled,
                onChanged: busy ? null : (_) => onToggle!(),
              ),
            IconButton(
              icon: Icon(Icons.delete_outline,
                  size: 18, color: cs.onSurfaceVariant),
              tooltip: '删除',
              onPressed: busy ? null : onDelete,
            ),
          ],
        ),
      ),
    );
  }
}
