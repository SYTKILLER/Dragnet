// P2 能力测试集：
// - DoH / DoT / UDP 校验与协议识别纯函数
// - AppBypass 推荐豁免分类、文本解析/序列化、状态服务
// - AppBypassPage 完整交互（推荐一键豁免、搜索、系统应用筛选、运行态重连横幅、353dp 无溢出）
// - SettingsPage DoH/DoT 切换与测速探针显示

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dragnet_app/design/glass_scope.dart';
import 'package:dragnet_app/pages/app_bypass_page.dart';
import 'package:dragnet_app/pages/settings_page.dart';
import 'package:dragnet_app/services/app_bypass.dart';
import 'package:dragnet_app/services/rule_source.dart';
import 'package:dragnet_app/state/app_controller.dart';

class _Ch {
  static MethodChannel get channel => const MethodChannel('dragnet/native');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const mockAppsJson = '['
      '{"pkg":"com.eg.android.AlipayGphone","label":"支付宝","system":false},'
      '{"pkg":"com.follow.clash","label":"FlClash","system":false},'
      '{"pkg":"com.example.reader","label":"阅读器","system":false},'
      '{"pkg":"com.android.settings","label":"系统设置","system":true}'
      ']';

  setUp(() {
    glassMaterialMode.value = GlassMaterialMode.material;
    AppBypassService.instance.resetForTest();
    AppController.instance
      ..running = false
      ..stats = null;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Ch.channel, (call) async {
      return switch (call.method) {
        'installedApps' => mockAppsJson,
        'probeDns' => 28,
        'stats' => null,
        'ruleInfo' => null,
        'rulesDir' => '',
        'lastStartRc' => 0,
        'logs' => '{"cursor":0,"events":[]}',
        'lastError' => null,
        'reloadRules' => 0,
        'systemHealth' =>
          '{"private_dns_active":false,"private_dns_server":"","ignoring_battery_opt":true}',
        _ => null,
      };
    });
  });

  tearDown(() {
    glassMaterialMode.value = GlassMaterialMode.liquid;
    AppBypassService.instance.resetForTest();
    AppController.instance
      ..running = false
      ..stats = null;
  });

  group('DoH / DoT / UDP 校验与协议识别', () {
    test('isValidDnsUpstream 支持三类协议并拒绝非法地址', () {
      expect(isValidDnsUpstream('223.5.5.5:53'), isTrue);
      expect(isValidDnsUpstream('udp://119.29.29.29:53'), isTrue);
      expect(isValidDnsUpstream('https://223.5.5.5/dns-query'), isTrue);
      expect(isValidDnsUpstream('https://dns.alidns.com/dns-query'), isTrue);
      expect(isValidDnsUpstream('tls://223.5.5.5:853'), isTrue);
      expect(isValidDnsUpstream('tls://dns.alidns.com'), isTrue);

      expect(isValidDnsUpstream(''), isFalse);
      expect(isValidDnsUpstream('http://223.5.5.5/dns-query'), isFalse);
      expect(isValidDnsUpstream('223.5.5.5'), isFalse);
      expect(isValidDnsUpstream('tls://223.5.5.5:0'), isFalse);
      expect(isValidDnsUpstream('https:///dns-query'), isFalse);
    });

    test('dnsUpstreamKindOf 准确识别协议标签', () {
      expect(dnsUpstreamKindOf('https://1.1.1.1/dns-query'), DnsUpstreamKind.doh);
      expect(dnsUpstreamKindOf('tls://223.5.5.5:853'), DnsUpstreamKind.dot);
      expect(dnsUpstreamKindOf('223.5.5.5:53'), DnsUpstreamKind.udp);
      expect(dnsUpstreamKindLabel(DnsUpstreamKind.doh), 'DoH 加密');
      expect(dnsUpstreamKindLabel(DnsUpstreamKind.dot), 'DoT 加密');
      expect(dnsUpstreamKindLabel(DnsUpstreamKind.udp), 'UDP 明文');
    });
  });

  group('AppBypass 纯函数与服务', () {
    test('recommendedBypassTag 识别支付/银行与代理应用', () {
      expect(recommendedBypassTag('com.eg.android.AlipayGphone', '支付宝'),
          '支付/银行');
      expect(recommendedBypassTag('com.follow.clash', 'FlClash'), '代理/VPN');
      expect(recommendedBypassTag('com.example.reader', '阅读器'), isNull);
    });

    test('parseBypassAppsText / formatBypassAppsText 往返排序去重', () {
      final parsed = parseBypassAppsText('# 注释\n\ncom.b\ncom.a\ncom.a\n! 注释2');
      expect(parsed, {'com.a', 'com.b'});
      expect(formatBypassAppsText(parsed), 'com.a\ncom.b\n');
    });

    test('parseInstalledAppsJson 解析应用与推荐标签', () {
      final apps = parseInstalledAppsJson(mockAppsJson);
      expect(apps, hasLength(4));
      expect(apps[0].recommendedTag, '支付/银行');
      expect(apps[1].recommendedTag, '代理/VPN');
      expect(apps[2].recommendedTag, isNull);
      expect(apps[3].isSystem, isTrue);
    });
  });

  group('Widget 交互与窄屏回归', () {
    testWidgets('AppBypassPage 一键豁免推荐应用、搜索过滤与运行态重连提示',
        (tester) async {
      tester.view.physicalSize = const Size(1077, 1920);
      tester.view.devicePixelRatio = 3.048;
      addTearDown(tester.view.reset);

      AppController.instance.running = true;

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: AppBypassPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      // 默认隐藏系统应用，展示 3 个用户应用与推荐豁免提示
      expect(find.text('支付宝'), findsOneWidget);
      expect(find.text('FlClash'), findsOneWidget);
      expect(find.text('阅读器'), findsOneWidget);
      expect(find.text('系统设置'), findsNothing);
      expect(find.textContaining('发现 2 个支付/银行/代理类应用'), findsOneWidget);

      // 一键豁免推荐应用 → 绕过数变 2 且运行态出现「立即重连生效」
      await tester.tap(find.textContaining('发现 2 个支付/银行/代理类应用'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(AppBypassService.instance.count, 2);
      expect(find.text('已绕过 2 个应用'), findsOneWidget);
      expect(find.text('立即重连生效'), findsOneWidget);

      // 开启「含系统应用」后可见系统设置
      await tester.tap(find.text('含系统应用'));
      await tester.pumpAndSettle(const Duration(milliseconds: 200));
      expect(find.text('系统设置'), findsOneWidget);

      // 搜索过滤
      await tester.enterText(find.byType(TextField).first, 'clash');
      await tester.pumpAndSettle(const Duration(milliseconds: 200));
      expect(find.text('FlClash'), findsOneWidget);
      expect(find.text('阅读器'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SettingsPage 支持 DoH/DoT 切换与实时测速显示', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SafeArea(child: SettingsPage(controller: AppController.instance)),
        ),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      // 滚动到 DNS 上游卡中部（避开顶部悬浮 GlassHeaderOverlay 遮挡）
      await tester.drag(find.byType(ListView).first, const Offset(0, -320));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('UDP 明文'), findsOneWidget);

      await tester.tap(find.text('阿里 DoH'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('DoH 加密'), findsOneWidget);
      expect(find.text('https://223.5.5.5/dns-query'), findsWidgets);

      await tester.tap(find.text('测速'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('28ms'), findsOneWidget);
    });
  });
}
