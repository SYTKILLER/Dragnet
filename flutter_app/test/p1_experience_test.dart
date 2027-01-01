// P1 体验质变测试集：
// - ActivityStore 纯函数（URL 域名提取、主域计算、生态归类、流暂停缓冲、Top 洞察、60s 误杀急救）
// - KernelStats.pausedUntil / SystemHealth / formatCountdown
// - 首页 Hero 防护核 + 原子暂停/恢复 + 系统健康提醒 + 误杀急救抽屉 + 353dp 窄屏无溢出
// - 动态页（实时流水搜索/筛选/暂停横幅/详情主域放行 + 拦截洞察 8 格无溢出）
// - 全局速查浮层（一框三用：URL 自检 + 最近日志 + 内置规则）

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dragnet_app/design/glass_scope.dart';
import 'package:dragnet_app/main.dart';
import 'package:dragnet_app/pages/activity_page.dart';
import 'package:dragnet_app/pages/common_cards.dart';
import 'package:dragnet_app/pages/dashboard_page.dart';
import 'package:dragnet_app/services/activity_store.dart';
import 'package:dragnet_app/services/builtin_rules.dart';
import 'package:dragnet_app/state/app_controller.dart';

class _Ch {
  static MethodChannel get channel => const MethodChannel('dragnet/native');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  int mockPausedUntil = 0;

  setUp(() {
    mockPausedUntil = 0;
    glassMaterialMode.value = GlassMaterialMode.material;
    ActivityStore.instance.resetForTest();
    BuiltInRulesService.instance
      ..rulesDir = 'fake'
      ..loaded = true
      ..entries = const [
        BuiltInRuleEntry(
          file: starterFileName,
          lineIndex: 1,
          domain: 'doubleclick.net',
          kind: BuiltInKind.block,
          enabled: true,
          raw: '||doubleclick.net^',
        ),
      ];
    AppController.instance
      ..running = false
      ..starting = false
      ..startError = null
      ..lastStartRc = 0
      ..kernelLastError = null
      ..stats = null
      ..health = const SystemHealth();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Ch.channel, (call) async {
      return switch (call.method) {
        'stats' => AppController.instance.running
            ? '{"uptime_sec":120,"dns_blocked":18,"dns_forwarded":82,'
                '"tcp_blocked":2,"tcp_relayed":40,"udp_blocked":1,'
                '"udp_relayed":12,"cache":55,"paused_until":$mockPausedUntil}'
            : null,
        'setPause' => () {
            final sec = (call.arguments as Map)['durationSec'] as int? ?? 0;
            mockPausedUntil = sec <= 0
                ? 0
                : DateTime.now().millisecondsSinceEpoch ~/ 1000 + sec;
            return mockPausedUntil;
          }(),
        'match' =>
          '{"action":"BLOCK","rule":"||doubleclick.net^","list":"starter"}',
        'ruleInfo' => '{"lists":3,"rule_lines":1234,"rule_bytes":40960}',
        'rulesDir' => '',
        'lastStartRc' => 0,
        'logs' => '{"cursor":0,"events":[]}',
        'lastError' => null,
        'reloadRules' => 0,
        'systemHealth' =>
          '{"private_dns_active":false,"private_dns_server":"","ignoring_battery_opt":true}',
        'openSystemSettings' => true,
        _ => null,
      };
    });
  });

  tearDown(() {
    glassMaterialMode.value = GlassMaterialMode.liquid;
    ActivityStore.instance.resetForTest();
    AppController.instance
      ..running = false
      ..stats = null
      ..health = const SystemHealth();
  });

  group('ActivityStore 与纯函数', () {
    test('extractDomainFromInput 支持完整 URL / 规则片段 / 尾随点', () {
      expect(
          extractDomainFromInput('https://Ad.DoubleClick.Net:443/path?a=1'),
          'ad.doubleclick.net');
      expect(extractDomainFromInput('||umeng.com^'), 'umeng.com');
      expect(extractDomainFromInput('@@||alipay.com^\$important'), 'alipay.com');
      expect(extractDomainFromInput('  gdt.qq.com.  '), 'gdt.qq.com');
    });

    test('registrableParentDomain 正确识别二级与多段后缀主域', () {
      expect(registrableParentDomain('ads.example.com'), 'example.com');
      expect(registrableParentDomain('a.b.example.com.cn'), 'example.com.cn');
      expect(registrableParentDomain('example.com'), isNull);
      expect(registrableParentDomain('gov.cn'), isNull);
    });

    test('classifyAdDomain 本地离线广告生态分类', () {
      expect(classifyAdDomain('pagead2.googlesyndication.com'), 'Google 广告与分析');
      expect(classifyAdDomain('gdt.qq.com'), '国内广告联盟');
      expect(classifyAdDomain('tracking.miui.com'), '系统与厂商遥测');
      expect(classifyAdDomain('appsflyer.com'), '统计与埋点追踪');
      expect(classifyAdDomain('unknown-tracker.xyz'), '其他广告与跟踪');
    });

    test('ActivityStore 流暂停缓冲、60s 误杀急救与 Top 洞察', () {
      final store = ActivityStore.instance;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      store.ingestEvents([
        LogEvent(
            id: 1,
            ts: nowMs - 120000, // 2 分钟前（不在 60s 急救窗口内）
            kind: 'dns',
            action: 'block',
            domain: 'old.ads.com',
            rule: '||old.ads.com^',
            list: 'anti-ad',
            dest: '',
            process: ''),
        LogEvent(
            id: 2,
            ts: nowMs - 5000,
            kind: 'dns',
            action: 'block',
            domain: 'gdt.qq.com',
            rule: '||gdt.qq.com^',
            list: 'starter',
            dest: '',
            process: ''),
        LogEvent(
            id: 3,
            ts: nowMs - 2000,
            kind: 'tcp',
            action: 'block',
            domain: 'gdt.qq.com',
            rule: '||gdt.qq.com^',
            list: 'starter',
            dest: '1.2.3.4:443',
            process: ''),
      ], nextCursor: 3);

      expect(store.cursor, 3);
      final recent = store.recentBlockedDomains(window: const Duration(seconds: 60));
      expect(recent.map((e) => e.domain).toList(), ['gdt.qq.com']);
      expect(recent.first.count, 2);

      final top = store.topBlockedDomains();
      expect(top.first.domain, 'gdt.qq.com');
      expect(top.first.count, 2);

      final lists = store.topHitLists();
      expect(lists.first.listName, 'starter');
      expect(lists.first.count, 2);

      // 暂停流刷新后事件入 pending，恢复后合并
      store.setStreamPaused(true);
      store.ingestEvents([
        LogEvent(
            id: 4,
            ts: nowMs,
            kind: 'dns',
            action: 'forward',
            domain: 'example.com',
            rule: '',
            list: '',
            dest: '',
            process: ''),
      ], nextCursor: 4);
      expect(store.events, hasLength(3));
      expect(store.pendingCount, 1);

      store.setStreamPaused(false);
      expect(store.events, hasLength(4));
      expect(store.pendingCount, 0);
    });

    test('KernelStats.pausedUntil / SystemHealth / formatCountdown', () {
      final future = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 300;
      final s = KernelStats.fromJsonString(
          '{"uptime_sec":10,"dns_blocked":1,"dns_forwarded":3,'
          '"tcp_blocked":0,"tcp_relayed":0,"udp_blocked":0,"udp_relayed":0,'
          '"cache":2,"paused_until":$future}')!;
      expect(s.isPaused, isTrue);
      expect(s.pauseRemainingSec, greaterThan(290));

      final h = SystemHealth.fromJsonString(
          '{"private_dns_active":true,"private_dns_server":"dns.alidns.com","ignoring_battery_opt":false}');
      expect(h.hasWarning, isTrue);
      expect(h.privateDnsServer, 'dns.alidns.com');

      expect(formatCountdown(905), '15:05');
      expect(formatCountdown(3661), '01:01:01');
    });
  });

  group('首页 Hero 防护核 + 暂停/恢复 + 系统提醒 + 误杀急救', () {
    testWidgets('353dp 窄屏运行态暂停 15 分钟 → 立即恢复全闭环零溢出', (tester) async {
      tester.view.physicalSize = const Size(1077, 1920);
      tester.view.devicePixelRatio = 3.048;
      addTearDown(tester.view.reset);

      AppController.instance
        ..running = true
        ..stats = const KernelStats(
          uptimeSec: 120,
          dnsBlocked: 18,
          dnsForwarded: 82,
          tcpBlocked: 2,
          tcpRelayed: 40,
          udpBlocked: 1,
          udpRelayed: 12,
          cache: 55,
        )
        ..health = const SystemHealth(
          privateDnsActive: true,
          privateDnsServer: 'dns.alidns.com',
          ignoringBatteryOpt: false,
        );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: DashboardPage(controller: AppController.instance)),
      ));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('拦截运行中'), findsOneWidget);
      expect(find.text('暂停 15 分钟'), findsOneWidget);
      expect(find.text('检测到系统已开启私人 DNS'), findsOneWidget);
      expect(find.text('建议允许后台无限制运行'), findsOneWidget);

      // 点暂停 15 分钟 → 切换临时暂停态
      await tester.tap(find.text('暂停 15 分钟'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('拦截已临时暂停'), findsOneWidget);
      expect(find.text('立即恢复拦截'), findsOneWidget);

      // 点立即恢复 → 回到防护运行中
      await tester.tap(find.text('立即恢复拦截'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('拦截运行中'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('刚被误杀了？抽屉列出近 60 秒拦截域', (tester) async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      ActivityStore.instance.ingestEvents([
        LogEvent(
          id: 10,
          ts: nowMs - 3000,
          kind: 'dns',
          action: 'block',
          domain: 'beacon.qq.com',
          rule: '||beacon.qq.com^',
          list: 'starter',
          dest: '',
          process: '',
        ),
      ], nextCursor: 10);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: DashboardPage(controller: AppController.instance)),
      ));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.ensureVisible(find.text('刚被误杀了？'));
      await tester.tap(find.text('刚被误杀了？'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      expect(find.text('刚刚被拦截的域名'), findsOneWidget);
      expect(find.text('beacon.qq.com'), findsOneWidget);
      expect(find.text('放行'), findsWidgets);
    });
  });

  group('动态页（实时流水 + 拦截洞察）与全局速查浮层', () {
    testWidgets('实时流水搜索/详情主域放行 + 切换拦截洞察 353dp 零溢出', (tester) async {
      tester.view.physicalSize = const Size(1077, 1920);
      tester.view.devicePixelRatio = 3.048;
      addTearDown(tester.view.reset);

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      AppController.instance
        ..running = true
        ..stats = const KernelStats(
          uptimeSec: 300,
          dnsBlocked: 20,
          dnsForwarded: 80,
          tcpBlocked: 4,
          tcpRelayed: 20,
          udpBlocked: 1,
          udpRelayed: 10,
          cache: 60,
        );
      ActivityStore.instance.ingestEvents([
        LogEvent(
          id: 1,
          ts: nowMs - 1000,
          kind: 'dns',
          action: 'block',
          domain: 'ads.example.com',
          rule: '||ads.example.com^',
          list: 'anti-ad',
          dest: '',
          process: '',
        ),
        LogEvent(
          id: 2,
          ts: nowMs - 500,
          kind: 'tcp',
          action: 'relay',
          domain: 'api.github.com',
          rule: '',
          list: '',
          dest: '140.82.113.6:443',
          process: '',
        ),
      ], nextCursor: 2);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ActivityPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      expect(find.text('ads.example.com'), findsOneWidget);
      expect(find.text('api.github.com'), findsOneWidget);

      // 点行打开完整归因详情抽屉，子域自动提供“放行主域（example.com）”
      await tester.tap(find.text('ads.example.com'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('判定详情'), findsOneWidget);
      expect(find.text('放行主域（example.com）'), findsOneWidget);
      // 关抽屉
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      // 切到拦截洞察子视图
      await tester.tap(find.text('拦截洞察'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.byType(StatTile), findsNWidgets(8));
      final listScroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
          find.text('广告生态归类'), 200, scrollable: listScroll);
      expect(find.text('广告生态归类'), findsOneWidget);
      await tester.scrollUntilVisible(
          find.text('Top 被拦截域名'), 200, scrollable: listScroll);
      expect(find.text('Top 被拦截域名'), findsOneWidget);
      await tester.scrollUntilVisible(
          find.text('命中规则源分布'), 200, scrollable: listScroll);
      expect(find.text('命中规则源分布'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('全局速查浮层：底栏独立圆钮呼出，粘贴完整 URL 一框三查', (tester) async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      ActivityStore.instance.ingestEvents([
        LogEvent(
          id: 9,
          ts: nowMs,
          kind: 'dns',
          action: 'block',
          domain: 'doubleclick.net',
          rule: '||doubleclick.net^',
          list: 'starter',
          dest: '',
          process: '',
        ),
      ], nextCursor: 9);

      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      // 点击底栏右侧速查圆钮
      await tester.tap(find.bySemanticsLabel('速查'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('速查与自检'), findsOneWidget);

      await tester.enterText(
          find.byType(TextField).first, 'https://doubleclick.net/ad?v=1');
      await tester.tap(find.text('检测'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      expect(find.text('BLOCK'), findsOneWidget);
      expect(find.text('命中阻断'), findsOneWidget);
      expect(find.textContaining('最近动态命中'), findsOneWidget);
      expect(find.textContaining('本地已有规则'), findsOneWidget);
      // 等待 ScrollActivityMonitor 300ms settle 计时器收尾
      await tester.pump(const Duration(milliseconds: 350));
    });
  });
}
