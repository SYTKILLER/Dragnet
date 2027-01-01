import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_header.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/activity_store.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';

/// 回归体检样本（与仓库 rules/verify-samples.list 7/7 口径对齐；属测试夹具，
/// 豁免 M4-R1 规则不可内嵌约束）。
class VerifyProbeCase {
  const VerifyProbeCase({
    required this.domain,
    required this.expectedAction,
    required this.purpose,
  });

  final String domain;
  final String expectedAction; // BLOCK | ALLOW | NOMATCH
  final String purpose;
}

const List<VerifyProbeCase> defaultVerifyProbes = [
  VerifyProbeCase(
      domain: 'doubleclick.net', expectedAction: 'BLOCK', purpose: 'Google 广告域'),
  VerifyProbeCase(
      domain: 'googlesyndication.com',
      expectedAction: 'BLOCK',
      purpose: 'Google 联盟广告'),
  VerifyProbeCase(
      domain: 'umeng.com', expectedAction: 'BLOCK', purpose: '友盟统计遥测'),
  VerifyProbeCase(
      domain: 'beacon.qq.com', expectedAction: 'BLOCK', purpose: '腾讯灯塔遥测'),
  VerifyProbeCase(
      domain: 'alipay.com', expectedAction: 'ALLOW', purpose: '支付宝防误杀保护'),
  VerifyProbeCase(
      domain: 'msftconnecttest.com',
      expectedAction: 'ALLOW',
      purpose: '联网探测防误杀'),
  VerifyProbeCase(
      domain: 'example.com', expectedAction: 'NOMATCH', purpose: '普通域默认放行'),
];

/// 匹配自检实验室（Match Lab）：
/// - 批量自检：支持多行粘贴 URL/域名，批量输出优先级判定链与一键放行/拦截；
/// - 7/7 回归体检：一键校验种子拦截与防误杀保护是否完整生效。
class MatchTestPage extends StatefulWidget {
  const MatchTestPage({
    super.key,
    required this.controller,
    this.initialInput = '',
  });

  final AppController controller;
  final String initialInput;

  @override
  State<MatchTestPage> createState() => _MatchTestPageState();
}

class _MatchTestPageState extends State<MatchTestPage> {
  late final TextEditingController _fieldController =
      TextEditingController(text: widget.initialInput);
  int _mode = 0; // 0=批量自检, 1=7/7 体检
  bool _busy = false;
  String? _error;
  List<({String domain, MatchResult result})> _batchResults = const [];
  List<({VerifyProbeCase probe, MatchResult? actual, bool passed})>
      _verifyResults = const [];

  @override
  void dispose() {
    _fieldController.dispose();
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

  /// 从多行/逗号/空白分隔的输入文本中提取去重域名列表。
  List<String> _parseDomains(String raw) {
    final tokens = raw.split(RegExp(r'[\s,;，；]+'));
    final seen = <String>{};
    final out = <String>[];
    for (final t in tokens) {
      final d = extractDomainFromInput(t);
      if (d.isNotEmpty && seen.add(d)) out.add(d);
    }
    return out;
  }

  Future<void> _runBatch() async {
    final domains = _parseDomains(_fieldController.text);
    if (domains.isEmpty || _busy) return;
    HapticFeedback.selectionClick();
    setState(() {
      _busy = true;
      _error = null;
    });
    final out = <({String domain, MatchResult result})>[];
    for (final d in domains) {
      final res = await widget.controller.matchTest(d);
      if (!mounted) return;
      if (res == null) {
        setState(() {
          _busy = false;
          _error = '引擎空载或查询失败（请先启动拦截并确认已加载规则）';
        });
        return;
      }
      out.add((domain: d, result: res));
    }
    setState(() {
      _busy = false;
      _batchResults = out;
    });
  }

  Future<void> _runVerifySuite() async {
    if (_busy) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _error = null;
    });
    final out =
        <({VerifyProbeCase probe, MatchResult? actual, bool passed})>[];
    for (final p in defaultVerifyProbes) {
      final res = await widget.controller.matchTest(p.domain);
      if (!mounted) return;
      out.add((
        probe: p,
        actual: res,
        passed: res != null && res.action == p.expectedAction,
      ));
    }
    setState(() {
      _busy = false;
      _verifyResults = out;
    });
  }

  Future<void> _quickRule(String domain, {required bool allow}) async {
    final msg = await widget.controller.addQuickUserRule(domain, allow: allow);
    if (!mounted) return;
    _snack(msg);
    if (_mode == 0 && _batchResults.isNotEmpty) {
      await _runBatch();
    }
  }

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    final viewBottom = MediaQuery.of(context).padding.bottom;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: GlassHeaderOverlay(
        title: '匹配自检实验室',
      leading: HeaderIconButton(
        icon: Icons.arrow_back,
        tooltip: '返回',
        onTap: () => Navigator.of(context).maybePop(),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16,
            statusBar + GlassTokens.headerRowHeight + 12, 16, 24 + viewBottom),
        children: [
          // 分段切换
          ContentCard(
            radius: GlassTokens.innerRadius,
            padding: const EdgeInsets.all(4),
            child: Row(
              children: [
                for (final (idx, label, icon) in const [
                  (0, '批量自检', Icons.manage_search),
                  (1, '7 项体检', Icons.health_and_safety_outlined),
                ])
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (_mode == idx) return;
                        HapticFeedback.selectionClick();
                        setState(() => _mode = idx);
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
          if (_mode == 0) ..._buildBatchSection(context) else ..._buildVerifySection(context),
        ],
      ),
      ),
    );
  }

  List<Widget> _buildBatchSection(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return [
      ContentCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _fieldController,
              maxLines: 5,
              minLines: 2,
              style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
              decoration: InputDecoration(
                hintText: '每行输入一个域名或完整 URL\n例如：\ndoubleclick.net\nhttps://alipay.com/pay',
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
                  child: Text('支持粘贴多个网址，自动提取主机域名',
                      style:
                          TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                ),
                GlassSurface(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  onTap: _busy ? null : () => unawaited(_runBatch()),
                  child: Center(
                    child: _busy
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text('开始检测',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: cs.primary)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      if (_error != null)
        ContentCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(Icons.info_outline, size: 20, color: cs.error),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(_error!,
                      style: TextStyle(fontSize: 13, color: cs.error))),
            ],
          ),
        )
      else if (_batchResults.isEmpty)
        const ContentCard(
          padding: EdgeInsets.all(20),
          child: EmptyState(
            icon: Icons.manage_search,
            title: '输入域名或链接开始批量自检',
            subtitle: 'BLOCK=命中阻断 · ALLOW=白名单/保护放行 · NOMATCH=默认放行',
          ),
        )
      else
        for (final item in _batchResults) ...[
          _BatchResultCard(
            domain: item.domain,
            result: item.result,
            onAllow: () => unawaited(_quickRule(item.domain, allow: true)),
            onBlock: () => unawaited(_quickRule(item.domain, allow: false)),
          ),
          const SizedBox(height: 10),
        ],
    ];
  }

  List<Widget> _buildVerifySection(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final passedCount = _verifyResults.where((r) => r.passed).length;
    final total = defaultVerifyProbes.length;
    return [
      ContentCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(Icons.health_and_safety_outlined,
                size: 22, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('7 项规则回归体检',
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  Text('一键核验广告拦截与防误杀保护是否同时生效',
                      style:
                          TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            GlassSurface(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              onTap: _busy ? null : () => unawaited(_runVerifySuite()),
              child: Center(
                child: _busy
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text('运行体检',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.primary)),
              ),
            ),
          ],
        ),
      ),
      if (_verifyResults.isNotEmpty) ...[
        const SizedBox(height: 12),
        ContentCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(
                passedCount == total
                    ? Icons.check_circle_outline
                    : Icons.warning_amber_rounded,
                size: 20,
                color: passedCount == total ? cs.primary : cs.error,
              ),
              const SizedBox(width: 8),
              Text(
                passedCount == total
                    ? '$passedCount/$total 全部通过'
                    : '$passedCount/$total 通过（${total - passedCount} 项异常）',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: passedCount == total ? cs.primary : cs.error,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (final r in _verifyResults) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ContentCard(
              radius: GlassTokens.innerRadius,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    r.passed
                        ? Icons.check_circle_outline
                        : Icons.cancel_outlined,
                    size: 18,
                    color: r.passed ? cs.primary : cs.error,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.probe.domain,
                            style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                fontFamily: 'monospace')),
                        Text(
                          '${r.probe.purpose} · 预期 ${r.probe.expectedAction}'
                          ' · 实际 ${r.actual?.action ?? '空载'}'
                          '${(r.actual?.list ?? '').isNotEmpty ? ' (${r.actual!.list})' : ''}',
                          style: TextStyle(
                              fontSize: 11.5, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    ];
  }
}

class _BatchResultCard extends StatelessWidget {
  const _BatchResultCard({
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
    final explain = switch (result.action) {
      'BLOCK' => '命中阻断规则，连接/解析将被拦截',
      'ALLOW' => result.rule.contains(r'$important')
          ? '命中高优白名单（\$important），覆盖所有普通阻断'
          : '命中白名单例外，放行通过',
      _ => '未命中任何规则，按 fail-open 默认放行',
    };
    return ContentCard(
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
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: color)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(domain,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'monospace')),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(explain,
              style: TextStyle(fontSize: 12.5, color: color)),
          if (result.rule.isNotEmpty || result.list.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '规则：${result.rule.isEmpty ? '—' : result.rule}\n'
              '来源：${result.list.isEmpty ? '—' : result.list}',
              style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: cs.onSurfaceVariant,
                  height: 1.4),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              if (!isAllow)
                GlassSurface(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: onAllow,
                  child: Center(
                    child: Text('加入放行',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: cs.primary)),
                  ),
                ),
              if (!isAllow && !isBlock) const SizedBox(width: 8),
              if (!isBlock)
                GlassSurface(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: onBlock,
                  child: Center(
                    child: Text('加入拦截',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: cs.error)),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
