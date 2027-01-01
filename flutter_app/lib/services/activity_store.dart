import 'package:flutter/foundation.dart';

import '../state/app_controller.dart';

/// 域名统计条目（Top 拦截域 / 误杀急救共用）。
class DomainStat {
  const DomainStat({
    required this.domain,
    required this.count,
    required this.lastTs,
    required this.rule,
    required this.list,
    required this.category,
  });

  final String domain;
  final int count;
  final int lastTs;
  final String rule;
  final String list;
  final String category;
}

/// 命中规则源分布条目。
class ListStat {
  const ListStat({required this.listName, required this.count});

  final String listName;
  final int count;
}

/// 离线广告生态归类分布条目。
class CategoryStat {
  const CategoryStat({required this.category, required this.count});

  final String category;
  final int count;
}

// ── 纯函数工具（单测覆盖）───────────────────────────────────────────────────

/// 从用户输入或剪贴板文本中智能提取主机域名：
/// 支持完整 URL（https://sub.ad.com:443/path?q=1）、规则片段（||ad.com^）、
/// 尾随点与大小写归一化。
String extractDomainFromInput(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return '';
  // 容忍直接粘贴 AdGuard 规则行
  if (s.startsWith('@@||')) s = s.substring(4);
  if (s.startsWith('||')) s = s.substring(2);
  final caret = s.indexOf('^');
  if (caret >= 0) s = s.substring(0, caret);

  if (s.contains('://')) {
    final uri = Uri.tryParse(s);
    if (uri != null && uri.host.isNotEmpty) {
      s = uri.host.toLowerCase();
    }
  } else {
    // 去掉可能附带的路径/查询/端口
    final slash = s.indexOf('/');
    if (slash >= 0) s = s.substring(0, slash);
    final q = s.indexOf('?');
    if (q >= 0) s = s.substring(0, q);
    final colon = s.indexOf(':');
    if (colon >= 0) s = s.substring(0, colon);
  }
  while (s.endsWith('.')) {
    s = s.substring(0, s.length - 1);
  }
  while (s.startsWith('.')) {
    s = s.substring(1);
  }
  return s;
}

const Set<String> _multiPartTlds = {
  'com.cn',
  'net.cn',
  'org.cn',
  'gov.cn',
  'edu.cn',
  'co.uk',
  'org.uk',
  'co.jp',
  'ne.jp',
  'com.hk',
  'com.tw',
  'com.au',
};

/// 提取可注册主域（用于日志详情中提供“放行精确域 vs 放行主域”）。
/// 若输入本身已是主域或非多级域名，返回 null。
String? registrableParentDomain(String domain) {
  final d = extractDomainFromInput(domain);
  final parts = d.split('.');
  if (parts.length <= 2) return null;
  final tail2 = '${parts[parts.length - 2]}.${parts.last}';
  final need = _multiPartTlds.contains(tail2) ? 3 : 2;
  if (parts.length <= need) return null;
  return parts.sublist(parts.length - need).join('.');
}

/// 纯本地离线广告生态归类（零联网、零隐私泄露），帮助普通用户看懂拦截来源。
String classifyAdDomain(String domain) {
  final d = domain.toLowerCase();
  if (d.contains('doubleclick') ||
      d.contains('googlesyndication') ||
      d.contains('googleadservices') ||
      d.contains('googletagmanager') ||
      d.contains('google-analytics') ||
      d.contains('adservice.google') ||
      d.contains('admob') ||
      d.contains('app-measurement') ||
      d.contains('crashlytics') ||
      d.contains('firebase')) {
    return 'Google 广告与分析';
  }
  if (d.contains('snssdk') ||
      d.contains('pangle') ||
      d.contains('pangolin') ||
      d.contains('byteimg') ||
      d.contains('gdt.qq.com') ||
      d.contains('beacon.qq.com') ||
      d.contains('bugly.qq.com') ||
      d.contains('e.qq.com') ||
      d.contains('tanx.com') ||
      d.contains('mmstat.com') ||
      d.contains('umeng') ||
      d.contains('cnzz.com') ||
      d.contains('bdurl.net') ||
      d.contains('pos.baidu.com') ||
      d.contains('cpro.baidu.com')) {
    return '国内广告联盟';
  }
  if (d.contains('miui.com') ||
      d.contains('xiaomi') ||
      d.contains('hicloud') ||
      d.contains('heytap') ||
      d.contains('oppomobile') ||
      d.contains('vivo.com.cn') ||
      d.contains('data.microsoft.com') ||
      d.contains('samsung') ||
      d.contains('metrics.icloud')) {
    return '系统与厂商遥测';
  }
  if (d.contains('appsflyer') ||
      d.contains('adjust.com') ||
      d.contains('branch.io') ||
      d.contains('growingio') ||
      d.contains('sensorsdata') ||
      d.contains('mixpanel') ||
      d.contains('amplitude') ||
      d.contains('clarity.ms') ||
      d.contains('hotjar') ||
      d.contains('scorecardresearch') ||
      d.contains('miaozhen') ||
      d.contains('admaster')) {
    return '统计与埋点追踪';
  }
  return '其他广告与跟踪';
}

// ── 全局会话事件与本地洞察仓库 ───────────────────────────────────────────────

/// 共享的增量转发日志与本地聚合仓库：
/// 供「动态（实时流水 + 拦截洞察）」「首页误杀急救」「全局速查」共用，
/// 避免单页销毁丢记录或重复轮询内核。
class ActivityStore extends ChangeNotifier {
  static final ActivityStore instance = ActivityStore._();

  ActivityStore._();

  static const int localCap = 2000;

  final List<LogEvent> _visible = []; // 升序追加
  final List<LogEvent> _pending = []; // 暂停流刷新时暂存
  int _cursor = 0;
  bool _streamPaused = false;
  bool _pulling = false;

  int get cursor => _cursor;
  bool get streamPaused => _streamPaused;
  int get pendingCount => _pending.length;

  /// 当前可见事件（按原始升序，UI 展示通常倒序取最新在上）。
  List<LogEvent> get events => List.unmodifiable(_visible);

  /// 包含暂停期间暂存事件的完整视图（供洞察统计与误杀急救使用）。
  Iterable<LogEvent> get _allSessionEvents sync* {
    yield* _visible;
    yield* _pending;
  }

  /// 注入增量事件（内核拉取结果或单元测试直接调用）。
  void ingestEvents(List<LogEvent> batch, {int? nextCursor}) {
    if (nextCursor != null && nextCursor > _cursor) {
      _cursor = nextCursor;
    }
    if (batch.isEmpty) return;
    if (_streamPaused) {
      _pending.addAll(batch);
      if (_pending.length > localCap) {
        _pending.removeRange(0, _pending.length - localCap);
      }
    } else {
      _appendVisible(batch);
    }
    notifyListeners();
  }

  void _appendVisible(Iterable<LogEvent> batch) {
    _visible.addAll(batch);
    if (_visible.length > localCap) {
      _visible.removeRange(0, _visible.length - localCap);
    }
  }

  /// 暂停/继续实时流水刷新：暂停期间后台继续接新事件防丢失，恢复时一次性并入。
  void setStreamPaused(bool paused) {
    if (_streamPaused == paused) return;
    _streamPaused = paused;
    if (!paused && _pending.isNotEmpty) {
      _appendVisible(_pending);
      _pending.clear();
    }
    notifyListeners();
  }

  /// 清屏（不动内核环，cursor 维持在已拉到的最新位置）。
  void clearView() {
    _visible.clear();
    _pending.clear();
    notifyListeners();
  }

  /// 测试用全量重置。
  @visibleForTesting
  void resetForTest() {
    _visible.clear();
    _pending.clear();
    _cursor = 0;
    _streamPaused = false;
    _pulling = false;
    notifyListeners();
  }

  /// 向原生通道增量拉取一次日志。
  Future<void> pullOnce(Future<LogsChunk?> Function(int cursor) fetcher) async {
    if (_pulling) return;
    _pulling = true;
    try {
      final chunk = await fetcher(_cursor);
      if (chunk == null) return;
      ingestEvents(chunk.events, nextCursor: chunk.cursor);
    } finally {
      _pulling = false;
    }
  }

  /// 最近窗口内（默认 60 秒）被拦截的域名汇总，按最新时间优先 + 次数排序
  /// ——直接服务首页「刚被误杀了？」一键急救流。
  List<DomainStat> recentBlockedDomains({
    Duration window = const Duration(seconds: 60),
    DateTime? now,
    int limit = 12,
  }) {
    final cutoffMs =
        (now ?? DateTime.now()).millisecondsSinceEpoch - window.inMilliseconds;
    final byDomain = <String, _DomainAgg>{};
    for (final e in _allSessionEvents) {
      if (e.action != 'block' || e.domain.isEmpty) continue;
      if (e.ts < cutoffMs) continue;
      final agg = byDomain.putIfAbsent(e.domain, () => _DomainAgg(e.domain));
      agg.add(e);
    }
    final list = byDomain.values.map((a) => a.toStat()).toList()
      ..sort((a, b) {
        final cmp = b.lastTs.compareTo(a.lastTs);
        return cmp != 0 ? cmp : b.count.compareTo(a.count);
      });
    return list.length > limit ? list.sublist(0, limit) : list;
  }

  /// 会话 Top 被拦截域名榜（按拦截次数降序）。
  List<DomainStat> topBlockedDomains({int limit = 10}) {
    final byDomain = <String, _DomainAgg>{};
    for (final e in _allSessionEvents) {
      if (e.action != 'block' || e.domain.isEmpty) continue;
      final agg = byDomain.putIfAbsent(e.domain, () => _DomainAgg(e.domain));
      agg.add(e);
    }
    final list = byDomain.values.map((a) => a.toStat()).toList()
      ..sort((a, b) {
        final cmp = b.count.compareTo(a.count);
        return cmp != 0 ? cmp : b.lastTs.compareTo(a.lastTs);
      });
    return list.length > limit ? list.sublist(0, limit) : list;
  }

  /// 会话 Top 命中规则源分布。
  List<ListStat> topHitLists({int limit = 6}) {
    final counts = <String, int>{};
    for (final e in _allSessionEvents) {
      if (e.action != 'block') continue;
      final name = e.list.isEmpty ? '未署名规则' : e.list;
      counts[name] = (counts[name] ?? 0) + 1;
    }
    final list = counts.entries
        .map((kv) => ListStat(listName: kv.key, count: kv.value))
        .toList()
      ..sort((a, b) => b.count.compareTo(a.count));
    return list.length > limit ? list.sublist(0, limit) : list;
  }

  /// 本地离线广告生态归类分布。
  List<CategoryStat> categoryBreakdown() {
    final counts = <String, int>{};
    for (final e in _allSessionEvents) {
      if (e.action != 'block' || e.domain.isEmpty) continue;
      final cat = classifyAdDomain(e.domain);
      counts[cat] = (counts[cat] ?? 0) + 1;
    }
    final list = counts.entries
        .map((kv) => CategoryStat(category: kv.key, count: kv.value))
        .toList()
      ..sort((a, b) => b.count.compareTo(a.count));
    return list;
  }

  /// 按关键字搜索最近日志（最新在上），供全局速查浮层使用。
  List<LogEvent> searchRecent(String query, {int limit = 8}) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final matched = <LogEvent>[];
    final all = _allSessionEvents.toList();
    for (var i = all.length - 1; i >= 0 && matched.length < limit; i--) {
      final e = all[i];
      if (e.domain.toLowerCase().contains(q) ||
          e.rule.toLowerCase().contains(q) ||
          e.list.toLowerCase().contains(q) ||
          e.dest.toLowerCase().contains(q)) {
        matched.add(e);
      }
    }
    return matched;
  }
}

class _DomainAgg {
  _DomainAgg(this.domain);

  final String domain;
  int count = 0;
  int lastTs = 0;
  String rule = '';
  String list = '';

  void add(LogEvent e) {
    count++;
    if (e.ts >= lastTs) {
      lastTs = e.ts;
      if (e.rule.isNotEmpty) rule = e.rule;
      if (e.list.isNotEmpty) list = e.list;
    }
  }

  DomainStat toStat() => DomainStat(
        domain: domain,
        count: count,
        lastTs: lastTs,
        rule: rule,
        list: list,
        category: classifyAdDomain(domain),
      );
}
