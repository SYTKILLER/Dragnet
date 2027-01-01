import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'rule_source.dart' show dirnameOf, joinPath;

/// 已安装应用信息（由 MainActivity 'installedApps' 通道返回）。
class InstalledAppInfo {
  const InstalledAppInfo({
    required this.packageName,
    required this.label,
    required this.isSystem,
    this.recommendedTag,
  });

  final String packageName;
  final String label;
  final bool isSystem;

  /// 若命中推荐豁免类（支付/银行、代理/VPN），附带短标签，否则为 null。
  final String? recommendedTag;

  bool get isRecommended => recommendedTag != null;
}

/// 纯本地离线推荐豁免分类器：标记常见银行/支付/政务/代理应用，
/// 帮助初级用户一键绕过易因 VPN/DNS 策略产生冲突的应用。
String? recommendedBypassTag(String packageName, String label) {
  final p = packageName.toLowerCase();
  final l = label.toLowerCase();
  const proxyKeys = [
    'clash',
    'flclash',
    'v2ray',
    'singbox',
    'sing_box',
    'nekobox',
    'shadowsocks',
    'wireguard',
    'tailscale',
    'hiddify',
    'karing',
    'surfboard',
    'ssr',
    'vpn',
  ];
  for (final k in proxyKeys) {
    if (p.contains(k) || l.contains(k)) return '代理/VPN';
  }
  const financeKeys = [
    'alipay',
    'unionpay',
    'icbc',
    'cmbchina',
    'chinamworld', // 建行
    'abchina',
    'boc.',
    'bankcomm',
    'psbc',
    'citicbank',
    'pingan',
    '12306',
    '支付宝',
    '云闪付',
    '银行',
    '税务',
    '医保',
    '政务',
  ];
  for (final k in financeKeys) {
    if (p.contains(k) || l.contains(k)) return '支付/银行';
  }
  return null;
}

/// 解析原生通道返回的已安装应用 JSON 数组。
List<InstalledAppInfo> parseInstalledAppsJson(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final list = jsonDecode(raw) as List<dynamic>;
    final out = <InstalledAppInfo>[];
    for (final item in list) {
      if (item is! Map<String, dynamic>) continue;
      final pkg = (item['pkg'] as String?)?.trim() ?? '';
      if (pkg.isEmpty) continue;
      final label = (item['label'] as String?)?.trim();
      final display = (label == null || label.isEmpty) ? pkg : label;
      final isSystem = item['system'] as bool? ?? false;
      out.add(InstalledAppInfo(
        packageName: pkg,
        label: display,
        isSystem: isSystem,
        recommendedTag: recommendedBypassTag(pkg, display),
      ));
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// 解析 bypass-apps.txt（忽略空行与 # / ! 注释）。
Set<String> parseBypassAppsText(String text) {
  final out = <String>{};
  for (final line in text.split('\n')) {
    final s = line.trim();
    if (s.isEmpty || s.startsWith('#') || s.startsWith('!')) continue;
    out.add(s);
  }
  return out;
}

/// 序列化 bypass-apps.txt（排序稳定输出，便于 diff 与备份）。
String formatBypassAppsText(Iterable<String> packages) {
  final sorted = packages.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList()
    ..sort();
  if (sorted.isEmpty) return '';
  return '${sorted.join('\n')}\n';
}

/// 分应用绕过配置服务（落盘 filesDir/config/bypass-apps.txt，VPN 启动时
/// 由 DragnetVpnService 通过 VpnService.Builder.addDisallowedApplication 生效）。
class AppBypassService extends ChangeNotifier {
  static final AppBypassService instance = AppBypassService._();

  AppBypassService._();

  Set<String> _bypassed = {};
  String _configDir = '';
  bool loaded = false;
  bool hasPendingChanges = false;

  bool get _canWrite => Platform.isAndroid;
  String get _filePath => joinPath(_configDir, 'bypass-apps.txt');

  Set<String> get bypassed => Set.unmodifiable(_bypassed);
  int get count => _bypassed.length;
  bool isBypassed(String pkg) => _bypassed.contains(pkg);

  Future<void> ensureLoaded(String rulesDir) async {
    if (rulesDir.isEmpty) return;
    final dir = joinPath(dirnameOf(rulesDir), 'config');
    if (loaded && _configDir == dir) return;
    _configDir = dir;
    if (!_canWrite) {
      loaded = true;
      notifyListeners();
      return;
    }
    try {
      final f = File(_filePath);
      if (await f.exists()) {
        _bypassed = parseBypassAppsText(await f.readAsString());
      } else {
        _bypassed = {};
      }
    } catch (e) {
      debugPrint('bypass-apps 读取失败: $e');
      _bypassed = {};
    }
    loaded = true;
    notifyListeners();
  }

  Future<void> toggle(String packageName) async {
    final pkg = packageName.trim();
    if (pkg.isEmpty) return;
    if (_bypassed.contains(pkg)) {
      _bypassed.remove(pkg);
    } else {
      _bypassed.add(pkg);
    }
    hasPendingChanges = true;
    await _persist();
    notifyListeners();
  }

  Future<void> addAll(Iterable<String> packages) async {
    var changed = false;
    for (final p in packages) {
      final pkg = p.trim();
      if (pkg.isNotEmpty && _bypassed.add(pkg)) {
        changed = true;
      }
    }
    if (!changed) return;
    hasPendingChanges = true;
    await _persist();
    notifyListeners();
  }

  Future<void> clearAll() async {
    if (_bypassed.isEmpty) return;
    _bypassed.clear();
    hasPendingChanges = true;
    await _persist();
    notifyListeners();
  }

  void markApplied() {
    if (!hasPendingChanges) return;
    hasPendingChanges = false;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _bypassed = {};
    _configDir = '';
    loaded = false;
    hasPendingChanges = false;
    notifyListeners();
  }

  Future<void> _persist() async {
    if (!_canWrite || _configDir.isEmpty) return;
    try {
      final dir = Directory(_configDir);
      if (!await dir.exists()) await dir.create(recursive: true);
      final tmp = File('$_filePath.tmp');
      await tmp.writeAsString(formatBypassAppsText(_bypassed), flush: true);
      await tmp.rename(_filePath);
    } catch (e) {
      debugPrint('bypass-apps 写盘失败: $e');
    }
  }
}
