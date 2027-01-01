// 全量 UI 与功能回归测试集（覆盖全部 8 个页面 × 深浅色 × 353/412/1024 多视口 × 初级/高级完整旅程）。
// 目标：作为发版前自动化 UI 走查哨兵，捕获任何溢出、断言异常、空指针、死控件或交互断链。

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dragnet_app/design/glass_scope.dart';
import 'package:dragnet_app/main.dart';
import 'package:dragnet_app/pages/activity_page.dart';
import 'package:dragnet_app/pages/app_bypass_page.dart';
import 'package:dragnet_app/pages/builtin_rules_page.dart';
import 'package:dragnet_app/pages/dashboard_page.dart';
import 'package:dragnet_app/pages/match_test_page.dart';
import 'package:dragnet_app/pages/rules_page.dart';
import 'package:dragnet_app/pages/settings_page.dart';
import 'package:dragnet_app/pages/user_rules_page.dart';
import 'package:dragnet_app/services/activity_store.dart';
import 'package:dragnet_app/services/app_bypass.dart';
import 'package:dragnet_app/services/builtin_rules.dart';
import 'package:dragnet_app/services/rule_source.dart';
import 'package:dragnet_app/state/app_controller.dart';

class _Ch {
  static MethodChannel get channel => const MethodChannel('dragnet/native');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  bool mockRunning = false;
  int mockPausedUntil = 0;

  const mockAppsJson = '['
      '{"pkg":"com.eg.android.AlipayGphone","label":"支付宝","system":false},'
      '{"pkg":"com.follow.clash","label":"FlClash","system":false},'
      '{"pkg":"com.tencent.mm","label":"微信","system":false},'
      '{"pkg":"com.android.settings","label":"系统设置","system":true}'
      ']';

  void seedRealisticSessionData() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    ActivityStore.instance.resetForTest();
    ActivityStore.instance.ingestEvents([
      LogEvent(
        id: 1,
        ts: nowMs - 8000,
        kind: 'dns',
        action: 'block',
        domain: 'doubleclick.net',
        rule: '||doubleclick.net^',
        list: 'anti-ad',
        dest: '',
        process: '',
      ),
      LogEvent(
        id: 2,
        ts: nowMs - 6000,
        kind: 'dns',
        action: 'block',
        domain: 'beacon.qq.com',
        rule: '||beacon.qq.com^',
        list: 'starter',
        dest: '',
        process: '',
      ),
      LogEvent(
        id: 3,
        ts: nowMs - 4000,
        kind: 'tcp',
        action: 'block',
        domain: 'tracking.miui.com',
        rule: '||tracking.miui.com^',
        list: 'awavenue',
        dest: '42.62.94.2:443',
        process: '',
      ),
      LogEvent(
        id: 4,
        ts: nowMs - 2000,
        kind: 'dns',
        action: 'allow',
        domain: 'alipay.com',
        rule: '@@||alipay.com^\$important',
        list: 'protected-allow',
        dest: '',
        process: '',
      ),
      LogEvent(
        id: 5,
        ts: nowMs - 1000,
        kind: 'tcp',
        action: 'relay',
        domain: 'api.github.com',
        rule: '',
        list: '',
        dest: '140.82.113.6:443',
        process: '',
      ),
    ], nextCursor: 5);

    BuiltInRulesService.instance
      ..rulesDir = 'fake'
      ..loaded = true
      ..entries = parseBuiltInRules(
            starterFileName,
            '! ---- Google 广告与跟踪 ----\n'
            '||doubleclick.net^\n'
            '||googlesyndication.com^\n'
            '! ---- 国内常见广告/统计 ----\n'
            '||umeng.com^\n'
            '! ||beacon.qq.com^\n',
          ) +
          parseBuiltInRules(
            protectedAllowFileName,
            '@@||alipay.com^\$important\n'
            '@@||msftconnecttest.com^\$important\n',
          );
  }

  setUp(() {
    mockRunning = false;
    mockPausedUntil = 0;
    appThemeMode.value = ThemeMode.system;
    glassMaterialMode.value = GlassMaterialMode.material;
    SubscriptionService.instance
      ..sources = defaultSources()
      ..appConfig = AppConfig.defaults()
      ..loaded = true;
    AppBypassService.instance.resetForTest();
    ActivityStore.instance.resetForTest();
    AppController.instance
      ..running = false
      ..starting = false
      ..startError = null
      ..lastStartRc = 0
      ..kernelLastError = null
      ..stats = null
      ..ruleInfo =
          const RuleInfo(lists: 4, ruleLines: 203161, ruleBytes: 4920320)
      ..health = const SystemHealth();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Ch.channel, (call) async {
      switch (call.method) {
        case 'startBlock':
          mockRunning = true;
          return true;
        case 'stopBlock':
          mockRunning = false;
          mockPausedUntil = 0;
          return true;
        case 'stats':
          if (!mockRunning) return null;
          return jsonEncode({
            'uptime_sec': 420,
            'dns_blocked': 64,
            'dns_forwarded': 256,
            'tcp_blocked': 8,
            'tcp_relayed': 120,
            'udp_blocked': 3,
            'udp_relayed': 45,
            'cache': 92,
            'paused_until': mockPausedUntil,
          });
        case 'setPause':
          final sec = (call.arguments as Map)['durationSec'] as int? ?? 0;
          mockPausedUntil = sec <= 0
              ? 0
              : DateTime.now().millisecondsSinceEpoch ~/ 1000 + sec;
          return mockPausedUntil;
        case 'ruleInfo':
          return '{"lists":4,"rule_lines":203161,"rule_bytes":4920320}';
        case 'rulesDir':
          return '';
        case 'match':
          final d = (call.arguments as Map)['domain'] as String? ?? '';
          return switch (d) {
            'doubleclick.net' ||
            'googlesyndication.com' ||
            'umeng.com' ||
            'beacon.qq.com' =>
              '{"action":"BLOCK","rule":"||$d^","list":"starter"}',
            'alipay.com' || 'msftconnecttest.com' =>
              '{"action":"ALLOW","rule":"@@||$d^\$important","list":"protected-allow"}',
            _ => '{"action":"NOMATCH","rule":"","list":""}',
          };
        case 'logs':
          return '{"cursor":5,"events":[]}';
        case 'reloadRules':
          return 0;
        case 'lastStartRc':
          return 0;
        case 'lastError':
          return null;
        case 'probeDns':
          return 23;
        case 'installedApps':
          return mockAppsJson;
        case 'systemHealth':
          return '{"private_dns_active":false,"private_dns_server":"","ignoring_battery_opt":true}';
        case 'openSystemSettings':
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    appThemeMode.value = ThemeMode.system;
    glassMaterialMode.value = GlassMaterialMode.liquid;
    ActivityStore.instance.resetForTest();
    AppBypassService.instance.resetForTest();
    AppController.instance
      ..running = false
      ..stats = null
      ..health = const SystemHealth();
  });

  group('全页面 × 多视口 × 深浅色零溢出矩阵', () {
    final viewports = <(String, Size, double)>[
      ('353dp窄屏', const Size(1077, 1920), 3.048),
      ('412dp标准', const Size(1236, 2745), 3.0),
      ('1024dp宽屏', const Size(1024, 768), 1.0),
    ];

    for (final (vpName, size, dpr) in viewports) {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final modeLabel = brightness == Brightness.dark ? '深色' : '浅色';
        testWidgets('$vpName · $modeLabel：全 8 页面渲染零异常零溢出', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = dpr;
          addTearDown(tester.view.reset);

          mockRunning = true;
          seedRealisticSessionData();
          AppController.instance
            ..running = true
            ..stats = const KernelStats(
              uptimeSec: 420,
              dnsBlocked: 64,
              dnsForwarded: 256,
              tcpBlocked: 8,
              tcpRelayed: 120,
              udpBlocked: 3,
              udpRelayed: 45,
              cache: 92,
            )
            ..health = const SystemHealth(
              privateDnsActive: true,
              privateDnsServer: 'dns.alidns.com',
              ignoringBatteryOpt: false,
            );

          final theme = ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF00696E),
              brightness: brightness,
            ),
          );

          final pages = <Widget>[
            DashboardPage(controller: AppController.instance),
            ActivityPage(controller: AppController.instance),
            RulesPage(controller: AppController.instance),
            BuiltInRulesPage(controller: AppController.instance),
            UserRulesPage(controller: AppController.instance),
            AppBypassPage(controller: AppController.instance),
            MatchTestPage(controller: AppController.instance),
            SettingsPage(controller: AppController.instance),
          ];

          for (final page in pages) {
            await tester.pumpWidget(GlassMaterialScope(
              child: MaterialApp(
                theme: theme,
                home: Scaffold(body: page),
              ),
            ));
            await tester.pump(const Duration(milliseconds: 250));
            expect(tester.takeException(), isNull,
                reason: '${page.runtimeType} 在 $vpName/$modeLabel 存在布局或渲染异常');
          }
          await tester.pump(const Duration(milliseconds: 350));
        });
      }
    }
  });

  group('端到端核心用户旅程回归', () {
    testWidgets('初级用户闭环：启动拦截 → 暂停 15 分钟 → 立即恢复 → 误杀急救 → 切动态页',
        (tester) async {
      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      seedRealisticSessionData();

      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      // 1) 初始已停止，点主开关图标启动拦截
      expect(find.text('拦截已停止'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.power_settings_new));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('拦截运行中'), findsOneWidget);

      // 2) 点暂停 15 分钟 → 切换临时暂停态
      await tester.tap(find.text('暂停 15 分钟'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('拦截已临时暂停'), findsOneWidget);
      expect(find.text('立即恢复拦截'), findsOneWidget);

      // 3) 点立即恢复拦截 → 恢复防护
      await tester.tap(find.text('立即恢复拦截'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('拦截运行中'), findsOneWidget);

      // 4) 点「刚被误杀了？」弹出近 60 秒拦截列表
      await tester.tap(find.text('刚被误杀了？'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('刚刚被拦截的域名'), findsOneWidget);
      expect(find.text('doubleclick.net'), findsOneWidget);

      // 5) 在急救抽屉中点「查看完整实时流水」自动切到「动态」Tab
      await tester.tap(find.text('查看完整实时流水'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('实时流水'), findsOneWidget);
      expect(find.text('拦截洞察'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('高级用户闭环：全局速查 → 实验室 7/7 体检 → 规则精选源/分流 → 设置备份快照',
        (tester) async {
      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      seedRealisticSessionData();

      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      // 1) 底栏速查圆钮呼出全局速查并进入自检实验室
      await tester.tap(find.bySemanticsLabel('速查'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('速查与自检'), findsOneWidget);

      await tester.tap(find.text('进入自检实验室（批量检测 / 7 项体检）'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('匹配自检实验室'), findsOneWidget);

      // 2) 运行 7 项回归体检全过
      await tester.tap(find.text('7 项体检'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await tester.tap(find.text('运行体检'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('7/7 全部通过'), findsOneWidget);

      // 返回主页
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      // 3) 切到规则 Tab：依次实测精选订阅弹窗、内置规则、用户规则、应用分流（全部经真实 Navigator.push）
      await tester.tap(find.text('规则').last);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      final rulesScroll = find
          .descendant(
            of: find.byType(RulesPage),
            matching: find.byType(Scrollable),
          )
          .first;

      // 3a) 精选订阅弹窗
      await tester.scrollUntilVisible(
        find.text('添加订阅源'),
        180,
        scrollable: rulesScroll,
      );
      await tester.tap(find.text('添加订阅源'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('精选推荐源（点击自动填入）'), findsOneWidget);
      expect(find.text('罗网聚合'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      // 3b) 展开内置规则卡片 → 进入内置规则分组检索页
      await tester.scrollUntilVisible(
        find.textContaining('内置规则'),
        180,
        scrollable: rulesScroll,
      );
      await tester.tap(find.textContaining('内置规则'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await tester.scrollUntilVisible(
        find.text('分组检索'),
        180,
        scrollable: rulesScroll,
      );
      await tester.tap(find.text('分组检索'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('Google 广告与跟踪'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      // 3c) 进入用户规则独立双模页
      await tester.scrollUntilVisible(
        find.text('用户规则'),
        180,
        scrollable: rulesScroll,
      );
      await tester.tap(find.text('用户规则'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('原文编辑'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      // 3d) 进入应用分流页
      await tester.scrollUntilVisible(
        find.text('应用分流'),
        180,
        scrollable: rulesScroll,
      );
      await tester.tap(find.text('应用分流'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('支付宝'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      // 4) 切到设置 Tab：打开配置快照导出弹窗与导入校验弹窗
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      final settingsScroll = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('导出配置快照'),
        200,
        scrollable: settingsScroll,
      );
      // 避开底部悬浮导航栏遮挡，再向上拖 200dp 至可视中央区域
      await tester.drag(settingsScroll, const Offset(0, -200));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await tester.tap(find.text('导出配置快照'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('复制快照'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      await tester.tap(find.text('导入配置快照'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('应用恢复'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      // 等待 ScrollActivityMonitor settle timer 结束
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    });

    testWidgets('左右横划切换四大主 Tab 并与底栏同步', (tester) async {
      tester.view.physicalSize = const Size(1236, 2745);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      seedRealisticSessionData();

      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      // 初始在「防护」页
      expect(find.text('拦截已停止'), findsOneWidget);

      // 左划 → 「动态」页
      await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('实时流水'), findsOneWidget);
      expect(find.text('拦截洞察'), findsOneWidget);

      // 再左划 → 「规则」页
      await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('已加载规则'), findsOneWidget);

      // 再左划 → 「设置」页
      await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('玻璃质感'), findsOneWidget);

      // 右划 → 返回「规则」页
      await tester.fling(find.byType(PageView), const Offset(320, 0), 1200);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('已加载规则'), findsOneWidget);

      // 等待 ScrollActivityMonitor settle timer 结束
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    });
  });
}
