import 'dart:convert';

import '../app_meta.dart';
import '../design/glass_scope.dart';
import '../state/app_controller.dart';
import 'app_bypass.dart';
import 'rule_source.dart';

/// 配置快照数据结构（v1）：打包外观偏好、出站 DNS、订阅源清单、用户规则与分应用绕过名单，
/// 用于跨设备迁移、重装备份与一键回滚。
class DragnetSnapshot {
  const DragnetSnapshot({
    required this.schemaVersion,
    required this.exportedAt,
    required this.appVersionTag,
    required this.autoUpdateRules,
    required this.themeMode,
    required this.glassMode,
    required this.dnsUpstream,
    required this.sources,
    required this.userRules,
    required this.bypassApps,
  });

  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String exportedAt;
  final String appVersionTag;
  final bool autoUpdateRules;
  final String themeMode;
  final String glassMode;
  final String dnsUpstream;
  final List<SourceConfig> sources;
  final List<String> userRules;
  final List<String> bypassApps;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'exportedAt': exportedAt,
        'appVersion': appVersionTag,
        'appConfig': {
          'autoUpdateRules': autoUpdateRules,
          'themeMode': themeMode,
          'glassMode': glassMode,
        },
        'dnsUpstream': dnsUpstream,
        'sources': [for (final s in sources) s.toJson()],
        'userRules': userRules,
        'bypassApps': bypassApps,
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// 导出当前配置为 JSON 快照文本。
Future<DragnetSnapshot> captureCurrentSnapshot() async {
  final svc = SubscriptionService.instance;
  final dns = await svc.readDnsUp();
  final userRules = await svc.readUserRuleLines();
  final bypass = AppBypassService.instance.bypassed.toList()..sort();
  return DragnetSnapshot(
    schemaVersion: DragnetSnapshot.currentSchemaVersion,
    exportedAt: DateTime.now().toUtc().toIso8601String(),
    appVersionTag: '$appVersion+$appBuild',
    autoUpdateRules: svc.appConfig.autoUpdateRules,
    themeMode: themeModeToKey(appThemeMode.value),
    glassMode: glassModeToKey(glassMaterialMode.value),
    dnsUpstream: dns,
    sources: List<SourceConfig>.of(svc.sources),
    userRules: userRules,
    bypassApps: bypass,
  );
}

/// 解析快照 JSON，格式或字段非法时返回具体错误文案。
({DragnetSnapshot? snapshot, String? error}) parseSnapshotJson(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return (snapshot: null, error: '内容为空，请粘贴导出的配置快照 JSON');
  }
  dynamic decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (e) {
    return (snapshot: null, error: 'JSON 解析失败：$e');
  }
  if (decoded is! Map<String, dynamic>) {
    return (snapshot: null, error: '快照根节点必须为 JSON 对象');
  }
  final ver = (decoded['schemaVersion'] as num?)?.toInt();
  if (ver == null || ver < 1 || ver > DragnetSnapshot.currentSchemaVersion) {
    return (snapshot: null, error: '不支持的快照版本：$ver');
  }
  final cfg = decoded['appConfig'] is Map<String, dynamic>
      ? decoded['appConfig'] as Map<String, dynamic>
      : const <String, dynamic>{};
  final dns = (decoded['dnsUpstream'] as String?)?.trim() ?? defaultDnsUp;
  if (!isValidDnsUpstream(dns)) {
    return (snapshot: null, error: '快照内出站 DNS 地址非法：$dns');
  }
  final rawSources = (decoded['sources'] as List?) ?? const [];
  final sources = <SourceConfig>[];
  for (final item in rawSources) {
    if (item is Map<String, dynamic>) {
      final s = SourceConfig.fromJson(item);
      if (s != null) sources.add(s);
    }
  }
  final userRules = <String>[
    for (final item in (decoded['userRules'] as List?) ?? const [])
      if (item is String) item,
  ];
  final bypassApps = <String>[
    for (final item in (decoded['bypassApps'] as List?) ?? const [])
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];

  return (
    snapshot: DragnetSnapshot(
      schemaVersion: ver,
      exportedAt: (decoded['exportedAt'] as String?) ?? '',
      appVersionTag: (decoded['appVersion'] as String?) ?? '',
      autoUpdateRules: cfg['autoUpdateRules'] as bool? ?? true,
      themeMode: (cfg['themeMode'] as String?) ?? 'system',
      glassMode: (cfg['glassMode'] as String?) ?? 'liquid',
      dnsUpstream: dns,
      sources: sources,
      userRules: userRules,
      bypassApps: bypassApps,
    ),
    error: null,
  );
}

/// 应用快照到本地配置、规则与外观，并在内核就绪时热切换用户规则。
Future<int> applySnapshot(
    DragnetSnapshot snap, AppController controller) async {
  final svc = SubscriptionService.instance;
  appThemeMode.value = themeModeFromKey(snap.themeMode);
  glassMaterialMode.value = glassModeFromKey(snap.glassMode);
  await svc.saveAppConfig(
    autoUpdateRules: snap.autoUpdateRules,
    themeMode: snap.themeMode,
    glassMode: snap.glassMode,
  );
  await svc.writeDnsUp(snap.dnsUpstream);
  if (snap.sources.isNotEmpty) {
    await svc.replaceSources(snap.sources);
  }
  await AppBypassService.instance.clearAll();
  if (snap.bypassApps.isNotEmpty) {
    await AppBypassService.instance.addAll(snap.bypassApps);
  }
  final rc = await controller.applyUserRules(snap.userRules);
  await controller.refreshRuleInfo();
  return rc;
}

/// 生成隐私脱敏排障诊断报告（不含个人敏感浏览历史与完整内网 IP，便于社区反馈定位问题）。
String buildSanitizedDiagnostics({
  required AppController controller,
  required String dnsUpstream,
  required List<SourceConfig> sources,
  required Map<String, SourceMeta> metas,
  required Map<String, String> lastErrors,
  required int bypassAppCount,
}) {
  final buf = StringBuffer();
  buf.writeln('# 罗网 Dragnet 脱敏诊断报告');
  buf.writeln('- 应用版本: v$appVersion+$appBuild');
  buf.writeln('- 运行状态: ${controller.running ? (controller.isPaused ? '临时暂停' : '运行中') : '未运行'}');
  if (controller.lastStartRc != 0) {
    buf.writeln('- 最近启动错误码: ${controller.lastStartRc}');
    if (controller.kernelLastError != null &&
        controller.kernelLastError!.isNotEmpty) {
      buf.writeln('- 内核错误信息: ${_redactIps(controller.kernelLastError!)}');
    }
  }
  final r = controller.ruleInfo;
  buf.writeln(
      '- 规则规模: ${r == null ? '空载' : '${r.lists} 列表 / ${r.ruleLines} 行 / ${formatBytes(r.ruleBytes)}'}');
  buf.writeln(
      '- 出站 DNS 协议: ${dnsUpstreamKindLabel(dnsUpstreamKindOf(dnsUpstream))} (${_redactIps(dnsUpstream)})');
  buf.writeln('- 应用分流绕过数: $bypassAppCount');
  buf.writeln(
      '- 系统私人 DNS: ${controller.health.privateDnsActive ? '已开启（潜在冲突）' : '未开启'}');
  buf.writeln(
      '- 电池优化豁免: ${controller.health.ignoringBatteryOpt ? '已豁免' : '未豁免'}');
  buf.writeln('- 订阅源 (${sources.length}):');
  for (final s in sources) {
    final m = metas[s.id];
    final err = lastErrors[s.id];
    buf.writeln('  * ${s.name} [${s.enabled ? '启用' : '停用'}]: '
        '${err != null ? '错误=$err' : (m == null ? '未更新' : '${m.lines} 行')}');
  }
  return buf.toString();
}

/// 隐藏文本中的具体 IPv4 末两段，保护局域网与个人节点隐私。
String _redactIps(String input) {
  return input.replaceAllMapped(
    RegExp(r'\b(\d{1,3}\.\d{1,3})\.\d{1,3}\.\d{1,3}\b'),
    (m) => '${m.group(1)}.*.*',
  );
}
