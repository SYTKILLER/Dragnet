import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/glass_dialog.dart';
import '../design/glass_header.dart';
import '../design/glass_menu.dart';
import '../design/glass_surface.dart';
import '../design/glass_tokens.dart';
import '../services/activity_store.dart';
import '../state/app_controller.dart';
import 'common_cards.dart';

/// 首页「防护」仪表盘：
/// 一体式 Hero 防护核（五态可视 + 原子临时暂停 5/15/30/60 分钟）
/// + 系统环境异常提醒（私人 DNS 冲突 / 电池优化）
/// + 快捷入口（刚被误杀了？一键急救 / 查看实时动态）
/// + DNS 拦截率概览与核心协议网格。
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.controller,
    this.onOpenActivity,
  });

  final AppController controller;
  final VoidCallback? onOpenActivity;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  bool _dismissedPrivateDns = false;
  bool _dismissedBattery = false;
  bool _showTechError = false;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    // 仅在处于临时暂停状态时每秒轻刷倒计时，无额外 IPC 开销
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.controller.isPaused) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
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

  Future<void> _pauseFor(Duration d, String label) async {
    HapticFeedback.mediumImpact();
    final until = await widget.controller.setPause(d);
    if (!mounted) return;
    if (until < 0) {
      _snack('当前内核版本不支持不断连暂停，请更新内核库后重试');
      return;
    }
    _snack('已临时暂停拦截 $label（不断开现有连接，到点自动恢复）');
  }

  Future<void> _resumeNow() async {
    HapticFeedback.mediumImpact();
    await widget.controller.resumeProtection();
    if (!mounted) return;
    _snack('已恢复广告与跟踪拦截');
  }

  void _openPauseMenu(BuildContext anchorContext) {
    unawaited(showGlassMenu(
      anchorContext,
      options: [
        GlassMenuOption(
          label: '暂停 5 分钟',
          icon: Icons.timer_outlined,
          description: '临时处理支付码或验证码',
          onTap: () => unawaited(_pauseFor(const Duration(minutes: 5), '5 分钟')),
        ),
        GlassMenuOption(
          label: '暂停 15 分钟',
          icon: Icons.timer_outlined,
          description: '短暂绕过，到期自动恢复',
          onTap: () =>
              unawaited(_pauseFor(const Duration(minutes: 15), '15 分钟')),
        ),
        GlassMenuOption(
          label: '暂停 30 分钟',
          icon: Icons.hourglass_bottom_outlined,
          onTap: () =>
              unawaited(_pauseFor(const Duration(minutes: 30), '30 分钟')),
        ),
        GlassMenuOption(
          label: '暂停 1 小时',
          icon: Icons.hourglass_full_outlined,
          onTap: () =>
              unawaited(_pauseFor(const Duration(hours: 1), '1 小时')),
        ),
      ],
    ));
  }

  Future<void> _openFalsePositiveRescue() async {
    HapticFeedback.selectionClick();
    if (widget.controller.running) {
      await widget.controller.syncLogsNow();
    }
    if (!mounted) return;
    await showGlassBottomSheet<void>(
      context,
      title: '刚刚被拦截的域名',
      scrollable: false,
      builder: (_) => _FalsePositiveRescueSheet(
        controller: widget.controller,
        onAllowed: (domain, msg) {
          _snack(
            msg,
            undo: msg.contains('即时生效')
                ? () => unawaited(widget.controller
                    .removeQuickUserRule(domain, allow: true)
                    .then((ok) {
                      if (mounted && ok) _snack('已撤销对 $domain 的放行');
                    }))
                : null,
          );
        },
        onOpenAllLogs: widget.onOpenActivity,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final statusBar = MediaQuery.of(context).padding.top;
    return GlassHeaderOverlay(
      title: '罗网 Dragnet',
      body: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          final cs = Theme.of(context).colorScheme;
          final health = widget.controller.health;
          final showPrivateDns =
              health.privateDnsActive && !_dismissedPrivateDns;
          final showBattery = !health.ignoringBatteryOpt && !_dismissedBattery;
          return ListView(
            padding: EdgeInsets.fromLTRB(
                16, statusBar + GlassTokens.headerRowHeight + 12, 16, 16),
            children: [
              _HeroShieldCard(
                controller: widget.controller,
                showTechError: _showTechError,
                onToggleTechError: () =>
                    setState(() => _showTechError = !_showTechError),
                onTogglePower: () {
                  HapticFeedback.mediumImpact();
                  if (widget.controller.running) {
                    unawaited(widget.controller.stopBlock());
                  } else {
                    unawaited(widget.controller.startBlock());
                  }
                },
                onQuickPause15m: () => unawaited(
                    _pauseFor(const Duration(minutes: 15), '15 分钟')),
                onOpenPauseMenu: _openPauseMenu,
                onResume: () => unawaited(_resumeNow()),
              ),
              if (showPrivateDns) ...[
                const SizedBox(height: 12),
                _HealthBanner(
                  icon: Icons.dns_outlined,
                  accent: Colors.amber.shade700,
                  title: '检测到系统已开启私人 DNS',
                  subtitle: health.privateDnsServer.isEmpty
                      ? '加密 DNS 会绕过本地过滤，建议在系统设置中关闭私人 DNS'
                      : '当前指向 ${health.privateDnsServer}，加密 DNS 会绕过广告过滤',
                  actionLabel: '去关闭',
                  onAction: () => unawaited(
                      widget.controller.openSystemSettings('private_dns')),
                  onDismiss: () => setState(() => _dismissedPrivateDns = true),
                ),
              ],
              if (showBattery) ...[
                const SizedBox(height: 12),
                _HealthBanner(
                  icon: Icons.battery_saver_outlined,
                  accent: cs.primary,
                  title: '建议允许后台无限制运行',
                  subtitle: '豁免电池优化可防止系统清理本地拦截服务',
                  actionLabel: '去设置',
                  onAction: () => unawaited(
                      widget.controller.openSystemSettings('battery')),
                  onDismiss: () => setState(() => _dismissedBattery = true),
                ),
              ],
              const SizedBox(height: 14),
              // 快捷入口双卡：误杀急救 + 跳转实时动态（零重复）
              Row(
                children: [
                  Expanded(
                    child: _EntryCard(
                      icon: Icons.healing_outlined,
                      title: '刚被误杀了？',
                      caption: '近 60 秒拦截一键放行',
                      onTap: () => unawaited(_openFalsePositiveRescue()),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _EntryCard(
                      icon: Icons.bolt_outlined,
                      title: '查看实时动态',
                      caption: '流水排查与生态洞察',
                      onTap: widget.onOpenActivity ?? () {},
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _DnsShareCard(controller: widget.controller),
              const SizedBox(height: 14),
              _ProtocolGrid(controller: widget.controller),
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }
}

/// 一体式 Hero 防护主控卡（五态：未运行 / 启动中 / 防护中 / 临时暂停 / 启动异常）。
class _HeroShieldCard extends StatelessWidget {
  const _HeroShieldCard({
    required this.controller,
    required this.showTechError,
    required this.onToggleTechError,
    required this.onTogglePower,
    required this.onQuickPause15m,
    required this.onOpenPauseMenu,
    required this.onResume,
  });

  final AppController controller;
  final bool showTechError;
  final VoidCallback onToggleTechError;
  final VoidCallback onTogglePower;
  final VoidCallback onQuickPause15m;
  final ValueChanged<BuildContext> onOpenPauseMenu;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final running = controller.running;
    final starting = controller.starting;
    final paused = controller.isPaused;
    final remainSec = controller.pauseRemainingSec;
    final ruleInfo = controller.ruleInfo;

    final pauseAmber = cs.brightness == Brightness.dark
        ? Colors.amber.shade400
        : Colors.amber.shade800;
    final accent = paused
        ? pauseAmber
        : running
            ? cs.primary
            : cs.onSurfaceVariant;

    final hasKernelError = !running &&
        !starting &&
        controller.lastStartRc != 0 &&
        controller.kernelLastError != null &&
        controller.kernelLastError!.isNotEmpty;
    final hasAnyError = controller.startError != null || hasKernelError;

    final titleText = starting
        ? '防护启动中…'
        : paused
            ? '拦截已临时暂停'
            : running
                ? '拦截运行中'
                : '拦截已停止';

    final subtitleText = paused
        ? '${formatCountdown(remainSec)} 后自动恢复（不断开现有连接）'
        : running
            ? '已运行 ${formatUptime(controller.stats!.uptimeSec)}'
                '${ruleInfo == null ? '' : ' · ${ruleInfo.lists} 列表 / ${ruleInfo.ruleLines} 行'}'
            : (ruleInfo == null
                ? '免证书域名与连接级广告、跟踪器拦截'
                : '已就绪 ${ruleInfo.lists} 列表 / ${ruleInfo.ruleLines} 条规则');

    return ContentCard(
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
      child: Column(
        children: [
          // 顶部状态胶囊
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      starting
                          ? '启动中'
                          : paused
                              ? '临时暂停'
                              : running
                                  ? '防护中'
                                  : '未运行',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              if (ruleInfo != null)
                Text(
                  formatBytes(ruleInfo.ruleBytes),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                    color: cs.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          // 中央一体式主开关球
          GestureDetector(
            onTap: starting ? null : onTogglePower,
            child: AnimatedContainer(
              duration: GlassTokens.motionDuration,
              curve: GlassTokens.motionCurve,
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: accent.withValues(alpha: running ? 0.14 : 0.08),
                border: Border.all(
                  color: accent.withValues(alpha: running ? 0.55 : 0.25),
                  width: running ? 2.2 : 1.2,
                ),
              ),
              child: Center(
                child: starting
                    ? SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.8,
                          color: accent,
                        ),
                      )
                    : Icon(
                        paused
                            ? Icons.pause_circle_outline
                            : running
                                ? Icons.verified_user_outlined
                                : Icons.power_settings_new,
                        size: 40,
                        color: accent,
                      ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            titleText,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            subtitleText,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: running ? accent : cs.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          // 运行中才显示临时暂停/恢复控件（渐进披露）
          if (running && !starting) ...[
            const SizedBox(height: 14),
            if (paused)
              GlassSurface(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                onTap: onResume,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.play_arrow_rounded, size: 18, color: cs.primary),
                    const SizedBox(width: 4),
                    Text('立即恢复拦截',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.primary)),
                  ],
                ),
              )
            else
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  GlassSurface(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    onTap: onQuickPause15m,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.pause_circle_outline,
                            size: 16, color: cs.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Text('暂停 15 分钟',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Builder(
                    builder: (anchor) => GlassSurface(
                      circle: true,
                      height: 36,
                      onTap: () => onOpenPauseMenu(anchor),
                      child: Icon(Icons.more_horiz,
                          size: 18, color: cs.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
          ],
          if (hasAnyError) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(GlassTokens.innerRadius),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.error_outline, size: 16, color: cs.error),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          controller.startError ?? '上次启动拦截未能成功，请重试',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: cs.error),
                        ),
                      ),
                      if (hasKernelError)
                        GestureDetector(
                          onTap: onToggleTechError,
                          child: Text(
                            showTechError ? '收起详情' : '查看详情',
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: cs.error),
                          ),
                        ),
                    ],
                  ),
                  if (hasKernelError && showTechError) ...[
                    const SizedBox(height: 6),
                    Text(
                      'rc=${controller.lastStartRc} · ${controller.kernelLastError}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        color: cs.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HealthBanner extends StatelessWidget {
  const _HealthBanner({
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
    required this.onDismiss,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ContentCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface)),
                const SizedBox(height: 2),
                Text(subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ],
            ),
          ),
          const SizedBox(width: 6),
          GlassSurface(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            onTap: onAction,
            child: Center(
              child: Text(actionLabel,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accent)),
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, size: 16, color: cs.onSurfaceVariant),
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

/// 首页「刚被误杀了？」一键急救底部弹层：列出近 60 秒拦截域，支持一键放行。
class _FalsePositiveRescueSheet extends StatefulWidget {
  const _FalsePositiveRescueSheet({
    required this.controller,
    required this.onAllowed,
    this.onOpenAllLogs,
  });

  final AppController controller;
  final void Function(String domain, String msg) onAllowed;
  final VoidCallback? onOpenAllLogs;

  @override
  State<_FalsePositiveRescueSheet> createState() =>
      _FalsePositiveRescueSheetState();
}

class _FalsePositiveRescueSheetState extends State<_FalsePositiveRescueSheet> {
  final Set<String> _allowedInSheet = {};
  bool _busy = false;

  Future<void> _allow(String domain) async {
    if (_busy) return;
    setState(() => _busy = true);
    final msg = await widget.controller.addQuickUserRule(domain, allow: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _allowedInSheet.add(domain);
    });
    widget.onAllowed(domain, msg);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final recent = ActivityStore.instance
        .recentBlockedDomains(window: const Duration(seconds: 60));
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 460),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '遇到网页打不开、图片加载失败或登录异常？点右侧「放行」立即加入白名单生效。',
            style: TextStyle(
                fontSize: 12.5, color: cs.onSurfaceVariant, height: 1.4),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: recent.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: EmptyState(
                      icon: Icons.check_circle_outline,
                      title: '近 60 秒内没有拦截记录',
                      subtitle: '可前往「动态」页查看更早的完整流水，或尝试临时暂停 15 分钟排查',
                    ),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: recent.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final d = recent[i];
                      final done = _allowedInSheet.contains(d.domain);
                      return ContentCard(
                        radius: GlassTokens.innerRadius,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        child: Row(
                          children: [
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
                                  const SizedBox(height: 2),
                                  Text(
                                    '拦截 ${d.count} 次 · ${d.category}'
                                    '${d.list.isNotEmpty ? ' · ${d.list}' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            GlassSurface(
                              height: 32,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              onTap: done || _busy
                                  ? null
                                  : () => unawaited(_allow(d.domain)),
                              child: Center(
                                child: Text(
                                  done ? '已放行' : '放行',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: done
                                        ? cs.onSurfaceVariant
                                        : cs.primary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          if (widget.onOpenAllLogs != null) ...[
            const SizedBox(height: 12),
            GlassSurface(
              height: 40,
              borderRadius: BorderRadius.circular(GlassTokens.innerRadius),
              onTap: () {
                Navigator.of(context, rootNavigator: true).pop();
                widget.onOpenAllLogs!();
              },
              child: Center(
                child: Text('查看完整实时流水',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.primary)),
              ),
            ),
          ],
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    required this.icon,
    required this.title,
    required this.caption,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String caption;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ContentCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, size: 20, color: cs.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface)),
                Text(caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DnsShareCard extends StatelessWidget {
  const _DnsShareCard({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = controller.stats;
    final blocked = s?.dnsBlocked ?? 0;
    final forwarded = s?.dnsForwarded ?? 0;
    final total = blocked + forwarded;
    final ratio = total == 0 ? 0.0 : blocked / total;
    return ContentCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('DNS 查询占比',
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(
                total == 0
                    ? '暂无查询'
                    : '拦截率 ${(ratio * 100).toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: total == 0 ? cs.onSurfaceVariant : cs.error,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child:
                    _ShareItem(label: '阻断', value: '$blocked', color: cs.error),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: _ShareItem(
                    label: '放行', value: '$forwarded', color: cs.primary),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 6,
              child: Row(
                children: [
                  Expanded(
                    flex: total == 0 ? 1 : blocked,
                    child: ColoredBox(color: cs.error),
                  ),
                  Expanded(
                    flex: total == 0 ? 1 : forwarded,
                    child:
                        ColoredBox(color: cs.primary.withValues(alpha: 0.45)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ShareItem extends StatelessWidget {
  const _ShareItem({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 6),
        Text(label,
            style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ],
    );
  }
}

class _ProtocolGrid extends StatelessWidget {
  const _ProtocolGrid({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = controller.stats;
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 2.1,
      children: [
        StatTile(label: 'TCP 阻断', value: '${s?.tcpBlocked ?? 0}'),
        StatTile(label: 'TCP 转发', value: '${s?.tcpRelayed ?? 0}'),
        StatTile(label: 'UDP 阻断', value: '${s?.udpBlocked ?? 0}'),
        StatTile(label: 'UDP 转发', value: '${s?.udpRelayed ?? 0}'),
        StatTile(
            label: 'DNS 阻断',
            value: '${s?.dnsBlocked ?? 0}',
            valueColor: cs.error),
        StatTile(
            label: '真实 IP 缓存',
            value: '${s?.cache ?? 0}',
            valueColor: cs.primary),
      ],
    );
  }
}
