import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../design/glass_scope.dart';
import '../services/activity_store.dart';
import '../services/app_bypass.dart';
import '../services/app_update.dart';
import '../services/rule_source.dart';

/// 内核运行统计（cmd/dragnetvpn nativeStats JSON 字段）。
class KernelStats {
  const KernelStats({
    required this.uptimeSec,
    required this.dnsBlocked,
    required this.dnsForwarded,
    required this.tcpBlocked,
    required this.tcpRelayed,
    required this.udpBlocked,
    required this.udpRelayed,
    required this.cache,
    this.pausedUntil = 0,
  });

  final int uptimeSec;
  final int dnsBlocked;
  final int dnsForwarded;
  final int tcpBlocked;
  final int tcpRelayed;
  final int udpBlocked;
  final int udpRelayed;
  final int cache;

  /// 临时暂停截止的 Unix 秒时间戳（0=未暂停或已自动恢复）。
  final int pausedUntil;

  bool isPausedAt(DateTime now) =>
      pausedUntil > 0 && now.millisecondsSinceEpoch ~/ 1000 < pausedUntil;

  bool get isPaused => isPausedAt(DateTime.now());

  int pauseRemainingSecAt(DateTime now) {
    final rem = pausedUntil - (now.millisecondsSinceEpoch ~/ 1000);
    return rem > 0 ? rem : 0;
  }

  int get pauseRemainingSec => pauseRemainingSecAt(DateTime.now());

  static KernelStats? fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return KernelStats(
        uptimeSec: (m['uptime_sec'] as num?)?.toInt() ?? 0,
        dnsBlocked: (m['dns_blocked'] as num?)?.toInt() ?? 0,
        dnsForwarded: (m['dns_forwarded'] as num?)?.toInt() ?? 0,
        tcpBlocked: (m['tcp_blocked'] as num?)?.toInt() ?? 0,
        tcpRelayed: (m['tcp_relayed'] as num?)?.toInt() ?? 0,
        udpBlocked: (m['udp_blocked'] as num?)?.toInt() ?? 0,
        udpRelayed: (m['udp_relayed'] as num?)?.toInt() ?? 0,
        cache: (m['cache'] as num?)?.toInt() ?? 0,
        pausedUntil: (m['paused_until'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 系统环境健康体检结果（Android 私人 DNS 冲突 / 电池优化白名单）。
class SystemHealth {
  const SystemHealth({
    this.privateDnsActive = false,
    this.privateDnsServer = '',
    this.ignoringBatteryOpt = true,
  });

  final bool privateDnsActive;
  final String privateDnsServer;
  final bool ignoringBatteryOpt;

  bool get hasWarning => privateDnsActive || !ignoringBatteryOpt;

  static SystemHealth fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return const SystemHealth();
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return SystemHealth(
        privateDnsActive: m['private_dns_active'] as bool? ?? false,
        privateDnsServer: (m['private_dns_server'] as String?) ?? '',
        ignoringBatteryOpt: m['ignoring_battery_opt'] as bool? ?? true,
      );
    } catch (_) {
      return const SystemHealth();
    }
  }
}

/// 已加载规则规模（nativeRuleInfo JSON 字段）。
class RuleInfo {
  const RuleInfo({
    required this.lists,
    required this.ruleLines,
    required this.ruleBytes,
  });

  final int lists;
  final int ruleLines;
  final int ruleBytes;

  static RuleInfo? fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return RuleInfo(
        lists: m['lists'] as int? ?? 0,
        ruleLines: m['rule_lines'] as int? ?? 0,
        ruleBytes: m['rule_bytes'] as int? ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 匹配自检结果（nativeMatch JSON 字段；action ∈ BLOCK/ALLOW/NOMATCH）。
class MatchResult {
  const MatchResult({
    required this.action,
    required this.rule,
    required this.list,
  });

  final String action;
  final String rule;
  final String list;

  static MatchResult? fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return MatchResult(
        action: m['action'] as String? ?? 'NOMATCH',
        rule: m['rule'] as String? ?? '',
        list: m['list'] as String? ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

/// 转发日志单条（nativeLogs JSON events 元素；ts 为毫秒）。
/// 语义：block=命中规则阻断；allow=命中白名单例外；forward=DNS 正常转发；
/// relay=TCP/UDP 正常中继。
class LogEvent {
  const LogEvent({
    required this.id,
    required this.ts,
    required this.kind,
    required this.action,
    required this.domain,
    required this.rule,
    required this.list,
    required this.dest,
    required this.process,
  });

  final int id;
  final int ts;
  final String kind; // dns | tcp | udp
  final String action; // block | allow | forward | relay
  final String domain;
  final String rule;
  final String list;
  final String dest;
  final String process;

  static LogEvent? fromJson(Map<String, dynamic> m) {
    final id = (m['id'] as num?)?.toInt();
    if (id == null) return null;
    return LogEvent(
      id: id,
      ts: (m['ts'] as num?)?.toInt() ?? 0,
      kind: (m['kind'] as String?) ?? '',
      action: (m['action'] as String?) ?? '',
      domain: (m['domain'] as String?) ?? '',
      rule: (m['rule'] as String?) ?? '',
      list: (m['list'] as String?) ?? '',
      dest: (m['dest'] as String?) ?? '',
      process: (m['process'] as String?) ?? '',
    );
  }
}

/// 一次 logs 拉取的返回（cursor=内核侧最大 id；events 升序）。
class LogsChunk {
  const LogsChunk({required this.cursor, required this.events});

  final int cursor;
  final List<LogEvent> events;
}

/// 原生桥 + 全局状态。内核自 M6-A（2026-11-11）起运行在独立 :vpn 进程
///（对齐鸿蒙壳 UI/VPN 分离架构；通道契约不变，Java 侧经 Messenger IPC 透传），
/// "运行中"判据 = nativeStats() 非 null（对齐鸿蒙端的轮询口径，2s 周期）。
class AppController extends ChangeNotifier {
  static const _channel = MethodChannel('dragnet/native');

  static final AppController instance = AppController._();

  AppController._();

  KernelStats? stats;
  bool running = false;
  bool starting = false; // startBlock 已发出、等内核上线
  String? startError; // 最近一次启动失败原因
  RuleInfo? ruleInfo;
  String rulesDir = '';

  /// lastStartRc≠0 时的内核 startVpn 失败原因（lastError 通道）。
  int lastStartRc = 0;
  String? kernelLastError;

  /// 系统环境健康体检（私人 DNS 冲突 / 电池优化状态）。
  SystemHealth health = const SystemHealth();

  bool get isPaused => running && (stats?.isPaused ?? false);
  int get pauseRemainingSec => running ? (stats?.pauseRemainingSec ?? 0) : 0;

  Timer? _pollTimer;
  Timer? _ruleAutoTimer;
  bool _bgStarted = false;
  bool _inForeground = true;

  bool get inForeground => _inForeground;

  /// 应用生命周期感知：退后台/息屏时暂停 2s 统计轮询省电，回前台立即补刷一次。
  void handleAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _inForeground = true;
        unawaited(refreshSystemHealth(quiet: true));
        if (running) {
          unawaited(refreshStats(quiet: true));
          unawaited(syncLogsNow());
        }
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _inForeground = false;
      case AppLifecycleState.inactive:
        break;
    }
  }

  Future<T?> _invoke<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      debugPrint('dragnet/native $method 失败: ${e.message}');
      rethrow;
    } on MissingPluginException {
      debugPrint('dragnet/native $method: 无原生实现（测试环境）');
      rethrow;
    }
  }

  /// 启动拦截：授权（如需）→ startService → 轮询等内核上线（≤6s）。
  /// 返回 true=已在运行；false=失败（startError 已置）。
  Future<bool> startBlock() async {
    if (running || starting) return running;
    starting = true;
    startError = null;
    notifyListeners();
    try {
      final ok = await _invoke<bool>('startBlock') ?? false;
      if (!ok) {
        starting = false;
        startError = 'VPN 授权被拒绝';
        notifyListeners();
        return false;
      }
      // 轮询 nativeStats 非 null 即内核上线
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await refreshStats(quiet: true);
        if (running) {
          starting = false;
          startError = null;
          notifyListeners();
          unawaited(refreshRuleInfo()); // 规则在 startVpn 时装载
          return true;
        }
      }
      starting = false;
      startError = '内核未在 6s 内上线（logcat -s Dragnet 查看详情）';
      await refreshStartFailure(); // lastStartRc≠0 时透出 lastError 具体原因
      notifyListeners();
      return false;
    } on PlatformException {
      starting = false;
      startError = '原生桥调用失败';
      notifyListeners();
      return false;
    }
  }

  /// 停止拦截：startService(ACTION_STOP)，轮询确认下线（≤3s）。
  Future<void> stopBlock() async {
    startError = null;
    try {
      await _invoke<bool>('stopBlock');
    } on PlatformException {
      // 忽略：轮询会给出真实状态
    }
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await refreshStats(quiet: true);
      if (!running) break;
    }
    notifyListeners();
  }

  Future<void> refreshStats({bool quiet = false}) async {
    try {
      final raw = await _invoke<String>('stats');
      final s = KernelStats.fromJsonString(raw);
      stats = s;
      final wasRunning = running;
      running = s != null;
      if (running) startError = null;
      if (!running && wasRunning) {
        // 运行中→停止（内核崩溃/被杀）：查询 lastStartRc/lastError 透出原因
        unawaited(refreshStartFailure());
      }
      if (!quiet || wasRunning != running) notifyListeners();
    } on PlatformException {
      if (!quiet) notifyListeners();
    }
  }

  Future<void> refreshRuleInfo() async {
    try {
      ruleInfo = RuleInfo.fromJsonString(await _invoke<String>('ruleInfo'));
      rulesDir = await _invoke<String>('rulesDir') ?? rulesDir;
      notifyListeners();
    } on PlatformException {
      // 静默：规则页显示空态
    }
  }

  Future<MatchResult?> matchTest(String domain) async {
    try {
      return MatchResult.fromJsonString(
          await _invoke<String>('match', {'domain': domain}));
    } on PlatformException {
      return null;
    }
  }

  /// 热切换重载规则（'reloadRules'，复用 nativeLoadRules 原子热切换，
  /// 运行中调用也生效）。返回 0=成功，负数=失败。
  Future<int> reloadRules() async {
    try {
      return await _invoke<int>('reloadRules', {'dir': rulesDir}) ?? -1;
    } on PlatformException {
      return -1;
    }
  }

  /// 增量拉取转发日志（'logs'）。返回 null=通道异常（调用方忽略本次）；
  /// 旧 .so 无符号时原生侧返回 null → 当空处理（cursor 原样带回）。
  Future<LogsChunk?> fetchLogs(int cursor) async {
    try {
      final raw = await _invoke<String>('logs', {'cursor': cursor});
      if (raw == null) return LogsChunk(cursor: cursor, events: const []);
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final c = (m['cursor'] as num?)?.toInt() ?? cursor;
      final events = <LogEvent>[];
      for (final e in (m['events'] as List?) ?? const []) {
        if (e is Map<String, dynamic>) {
          final ev = LogEvent.fromJson(e);
          if (ev != null) events.add(ev);
        }
      }
      return LogsChunk(cursor: c, events: events);
    } on PlatformException {
      return null;
    }
  }

  /// 原子临时暂停拦截（不断 TUN、不停现有连接）：duration <= 0 立即恢复。
  /// 返回暂停截止 Unix 秒时间戳（0=已恢复，负数=不支持/失败）。
  Future<int> setPause(Duration duration) async {
    try {
      final res = await _invoke<Object?>(
          'setPause', {'durationSec': duration.inSeconds});
      final until = (res as num?)?.toInt() ?? -1;
      await refreshStats(quiet: false);
      return until;
    } on PlatformException {
      return -1;
    }
  }

  /// 立即恢复拦截（清除临时暂停）。
  Future<int> resumeProtection() => setPause(Duration.zero);

  /// 重连拦截（修改分应用绕过或出站 DNS 后一键生效）。
  Future<bool> restartBlock() async {
    if (running) {
      await stopBlock();
    }
    final ok = await startBlock();
    if (ok) {
      AppBypassService.instance.markApplied();
    }
    return ok;
  }

  /// 对指定出站 DNS（UDP/DoH/DoT）进行延迟测速：返回毫秒数（>=1），负数表示失败。
  Future<int> probeDns(String dns) async {
    try {
      final res = await _invoke<Object?>('probeDns', {'dns': dns.trim()});
      return (res as num?)?.toInt() ?? -2;
    } on PlatformException {
      return -2;
    } on MissingPluginException {
      return -2;
    }
  }

  /// 枚举设备上已安装的应用列表（排除自身），供分应用绕过页面展示。
  Future<List<InstalledAppInfo>> fetchInstalledApps() async {
    try {
      final raw = await _invoke<String>('installedApps');
      return parseInstalledAppsJson(raw);
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// 查询 Android 系统环境体检（私人 DNS / 电池优化）。
  Future<void> refreshSystemHealth({bool quiet = false}) async {
    try {
      final raw = await _invoke<String>('systemHealth');
      final next = SystemHealth.fromJsonString(raw);
      final changed = next.privateDnsActive != health.privateDnsActive ||
          next.privateDnsServer != health.privateDnsServer ||
          next.ignoringBatteryOpt != health.ignoringBatteryOpt;
      health = next;
      if (!quiet || changed) notifyListeners();
    } on PlatformException {
      // 测试环境或非 Android 保持默认健康态
    } on MissingPluginException {
      // 无原生实现保持默认
    }
  }

  /// 跳转系统设置（private_dns / battery / vpn / url）。
  Future<bool> openSystemSettings(String target, {String? url}) async {
    try {
      return await _invoke<bool>('openSystemSettings', {
            'target': target,
            'url': ?url,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 立即增量拉取一次内核日志进入共享 [ActivityStore]。
  Future<void> syncLogsNow() => ActivityStore.instance.pullOnce(fetchLogs);

  /// 快捷写入一条用户规则（拦截/放行）并热切换引擎。
  /// 返回用户可读结果文案（供 SnackBar 反馈）。
  Future<String> addQuickUserRule(String domain, {required bool allow}) async {
    final normalized = extractDomainFromInput(domain);
    if (!isValidDomain(normalized)) {
      return '域名格式无效：$domain';
    }
    final svc = SubscriptionService.instance;
    if (svc.rulesDir.isEmpty) {
      return '规则目录未就绪';
    }
    final lines = await svc.readUserRuleLines();
    final line = formatUserRuleLine(normalized, allow: allow);
    if (lines.contains(line)) {
      return '规则已存在：$normalized';
    }
    lines.add(line);
    final rc = await applyUserRules(lines);
    if (rc == 0) {
      unawaited(refreshRuleInfo());
      return '已${allow ? '放行' : '拦截'} $normalized（即时生效）';
    }
    return '已写入规则，但热重载失败（rc=$rc）';
  }

  /// 撤销刚添加的一条用户规则并热切换。
  Future<bool> removeQuickUserRule(String domain, {required bool allow}) async {
    final normalized = extractDomainFromInput(domain);
    final svc = SubscriptionService.instance;
    if (svc.rulesDir.isEmpty) return false;
    final lines = await svc.readUserRuleLines();
    final line = formatUserRuleLine(normalized, allow: allow);
    final idx = lines.lastIndexOf(line);
    if (idx < 0) return false;
    lines.removeAt(idx);
    final rc = await applyUserRules(lines);
    unawaited(refreshRuleInfo());
    return rc == 0;
  }

  /// 内核未运行时的失败原因透出：lastStartRc≠0 → 取 lastError 具体文本。
  Future<void> refreshStartFailure() async {
    try {
      final rc = await _invoke<int>('lastStartRc');
      lastStartRc = rc ?? 0;
      kernelLastError = null;
      if (lastStartRc != 0) {
        try {
          kernelLastError = await _invoke<String>('lastError');
        } on PlatformException {
          kernelLastError = null;
        }
      }
      notifyListeners();
    } on PlatformException {
      // 静默：桥不可用时无信息可透出
    }
  }

  /// 一轮全部订阅更新（手动/自动共用）：顺序逐源拉取 → 回写 lastRulesCheck
  /// → 有更新则 reloadRules 热切换并刷新 ruleInfo。
  Future<UpdateAllSummary> updateAllSources({
    void Function(int done, int total, String name)? onProgress,
  }) async {
    final svc = SubscriptionService.instance;
    final summary = await svc.updateAll(onProgress: onProgress);
    await svc.saveAppConfig(lastRulesCheck: DateTime.now());
    if (summary.anyUpdated) {
      final rc = await reloadRules();
      await refreshRuleInfo();
      if (rc != 0) debugPrint('规则热切换失败 rc=$rc（沿用旧引擎）');
    }
    return summary;
  }

  /// 用户规则写文件 → reloadRules → 返回 rc（UI snackbar 反馈用）。
  Future<int> applyUserRules(List<String> lines) async {
    final svc = SubscriptionService.instance;
    try {
      await svc.writeUserRuleLines(lines);
    } catch (e) {
      debugPrint('用户规则写盘失败: $e');
      return -1;
    }
    return reloadRules();
  }

  /// main() 启动钩子：种子规则写入 + 订阅/App 自动检查调度。
  /// ⛔ 全程静默失败（try/catch + debugPrint），不做任何可能阻塞 init 的事。
  Future<void> startBackgroundServices() async {
    if (_bgStarted) return;
    _bgStarted = true;
    await refreshRuleInfo();
    unawaited(refreshSystemHealth(quiet: true));
    final svc = SubscriptionService.instance;
    if (rulesDir.isEmpty) return;
    try {
      await svc.ensureLoaded(rulesDir);
      unawaited(AppBypassService.instance.ensureLoaded(rulesDir));
      // 恢复持久化的外观偏好（主题模式 / 玻璃质感）
      appThemeMode.value = themeModeFromKey(svc.appConfig.themeMode);
      final savedGlass = glassModeFromKey(svc.appConfig.glassMode);
      glassMaterialMode.value = savedGlass;
      if (savedGlass == GlassMaterialMode.liquid) {
        unawaited(warmUpLiquidGlassShaders());
      }
    } catch (e) {
      debugPrint('订阅服务初始化失败: $e');
      return;
    }
    try {
      await svc.seedRulesIfEmpty(); // M4-R1：首启无 *.txt 时落盘种子
    } catch (e) {
      debugPrint('种子规则写入失败: $e');
    }
    if (!running) unawaited(refreshStartFailure());
    unawaited(_autoRuleCheckOnce());
    _ruleAutoTimer?.cancel();
    _ruleAutoTimer = Timer.periodic(const Duration(hours: 6), (_) {
      unawaited(_autoRuleCheck());
    });
    unawaited(_autoAppUpdateCheck());
  }

  Future<void> _autoRuleCheckOnce() async {
    try {
      final cfg = SubscriptionService.instance.appConfig;
      if (!cfg.autoUpdateRules) return;
      final last = DateTime.tryParse(cfg.lastRulesCheck);
      if (last != null &&
          DateTime.now().difference(last) <= const Duration(hours: 6)) {
        return;
      }
      await updateAllSources(); // 后台静默，完成后已刷新 ruleInfo
    } catch (e) {
      debugPrint('自动规则检查失败: $e');
    }
  }

  Future<void> _autoRuleCheck() async {
    try {
      if (!SubscriptionService.instance.appConfig.autoUpdateRules) return;
      await updateAllSources();
    } catch (e) {
      debugPrint('周期规则检查失败: $e');
    }
  }

  Future<void> _autoAppUpdateCheck() async {
    try {
      final cfg = SubscriptionService.instance.appConfig;
      final last = DateTime.tryParse(cfg.lastAppUpdateCheck);
      if (last != null &&
          DateTime.now().difference(last) <= const Duration(hours: 24)) {
        return;
      }
      final r = await checkAppUpdate();
      await SubscriptionService.instance
          .saveAppConfig(lastAppUpdateCheck: DateTime.now());
      if (r.isNewVersion && r.release != null) {
        AppUpdateNotifier.instance.markAvailable(r.release!); // 设置页角标提示一次
      }
    } catch (e) {
      debugPrint('App 自更新检查失败: $e');
    }
  }

  /// 2s 周期轮询：运行中且在前台时刷新统计并增量同步日志；stats 变 null 即判停。
  void startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (running && _inForeground) {
        unawaited(refreshStats(quiet: true));
        unawaited(syncLogsNow());
      }
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _ruleAutoTimer?.cancel();
    super.dispose();
  }
}

/// 时长格式化（对齐鸿蒙端口径）。
String formatUptime(int sec) {
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  final s = sec % 60;
  if (h > 0) return '$h 小时 $m 分';
  if (m > 0) return '$m 分 $s 秒';
  return '$s 秒';
}

/// 暂停倒计时格式化（如 14:32 或 01:05:10）。
String formatCountdown(int sec) {
  final safe = sec < 0 ? 0 : sec;
  final h = safe ~/ 3600;
  final m = (safe % 3600) ~/ 60;
  final s = safe % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  if (h > 0) return '${h.toString().padLeft(2, '0')}:$mm:$ss';
  return '$mm:$ss';
}

String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}
