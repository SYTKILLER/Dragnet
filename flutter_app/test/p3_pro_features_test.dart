// P3 极客高阶与多端适配测试集：
// - 内置规则分组注释解析 + BuiltInRulesPage 分组检索
// - 用户规则启停、实时语法守卫（捕获行尾注释防静默丢行）、Clash 导出 + UserRulesPage 双模交互
// - 匹配自检实验室（多行 URL 批量检测 + 7/7 回归体检）
// - 配置快照 JSON 往返校验 + 脱敏诊断 IP 隐藏
// - HomeShell ≥840dp 宽屏侧边导航栏自适应

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dragnet_app/design/glass_scope.dart';
import 'package:dragnet_app/main.dart';
import 'package:dragnet_app/pages/builtin_rules_page.dart';
import 'package:dragnet_app/pages/match_test_page.dart';
import 'package:dragnet_app/pages/user_rules_page.dart';
import 'package:dragnet_app/services/app_bypass.dart';
import 'package:dragnet_app/services/builtin_rules.dart';
import 'package:dragnet_app/services/config_snapshot.dart';
import 'package:dragnet_app/services/rule_source.dart';
import 'package:dragnet_app/state/app_controller.dart';

class _Ch {
  static MethodChannel get channel => const MethodChannel('dragnet/native');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    glassMaterialMode.value = GlassMaterialMode.material;
    AppBypassService.instance.resetForTest();
    BuiltInRulesService.instance
      ..rulesDir = 'fake'
      ..loaded = true
      ..entries = parseBuiltInRules(
        starterFileName,
        '! ---- Google 广告与跟踪 ----\n'
        '||doubleclick.net^\n'
        '! ---- 国内广告联盟 ----\n'
        '! ||umeng.com^\n',
      ) +
          parseBuiltInRules(
            protectedAllowFileName,
            '@@||alipay.com^\$important\n',
          );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Ch.channel, (call) async {
      if (call.method == 'match') {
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
      }
      return switch (call.method) {
        'stats' => null,
        'ruleInfo' => '{"lists":2,"rule_lines":89,"rule_bytes":2400}',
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
  });

  group('内置规则分组解析 + 用户规则语法守卫 + 快照/诊断', () {
    test('parseBuiltInRules 提取分组名且保护清单默认归入防误杀保护清单', () {
      final entries = BuiltInRulesService.instance.entries;
      expect(entries, hasLength(3));
      expect(entries[0].group, 'Google 广告与跟踪');
      expect(entries[1].group, '国内广告联盟');
      expect(entries[1].enabled, isFalse);
      expect(entries[2].group, '防误杀保护清单');
    });

    test('用户规则启停、语法守卫（拦截行尾注释）与 Clash 导出', () {
      final raw = [
        '! 顶部注释',
        '||ads.example.com^',
        '@@||alipay.com^\$important',
      ];
      final toggled = toggleUserRuleLine(raw, 1)!;
      expect(toggled[1], '! ||ads.example.com^');
      final parsed = parseUserRules(toggled.join('\n'));
      expect(parsed, hasLength(2));
      expect(parsed[0].enabled, isFalse);
      expect(parsed[1].enabled, isTrue);

      final back = toggleUserRuleLine(toggled, 1)!;
      expect(back[1], '||ads.example.com^');

      // 语法守卫：捕获行尾注释防引擎静默丢行
      final issues = validateUserRulesText(
          '! 正常独立注释\n||ads.com^ ! 行尾注释会被丢弃\n@@||alipay.com^\$important\n');
      expect(issues, hasLength(1));
      expect(issues.first.lineNumber, 2);
      expect(issues.first.reason, contains('行尾含注释'));

      // Clash 导出：放行 DIRECT 在前，拦截 REJECT 在后
      final clash = exportUserRulesAsClash(raw.join('\n'));
      expect(clash.indexOf('alipay.com,DIRECT'),
          lessThan(clash.indexOf('ads.example.com,REJECT')));
    });

    test('配置快照往返解析与脱敏诊断 IP 隐藏', () async {
      await AppBypassService.instance.addAll(['com.eg.android.AlipayGphone']);
      final snap = await captureCurrentSnapshot();
      final jsonStr = snap.toPrettyJson();
      final parsed = parseSnapshotJson(jsonStr);
      expect(parsed.error, isNull);
      expect(parsed.snapshot!.schemaVersion, 1);
      expect(parsed.snapshot!.bypassApps, ['com.eg.android.AlipayGphone']);

      expect(parseSnapshotJson('{bad').error, isNotNull);
      expect(
          parseSnapshotJson('{"schemaVersion":99,"dnsUpstream":"223.5.5.5:53"}')
              .error,
          isNotNull);

      final report = buildSanitizedDiagnostics(
        controller: AppController.instance,
        dnsUpstream: '192.168.1.53:53',
        sources: defaultSources(),
        metas: const {},
        lastErrors: const {},
        bypassAppCount: 1,
      );
      expect(report, contains('192.168.*.*'));
      expect(report, isNot(contains('192.168.1.53')));
    });
  });

  group('P3 页面交互与宽屏自适应', () {
    testWidgets('BuiltInRulesPage 分组渲染与搜索过滤', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: BuiltInRulesPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      expect(find.text('Google 广告与跟踪'), findsOneWidget);
      expect(find.text('防误杀保护清单'), findsOneWidget);
      expect(find.text('doubleclick.net'), findsOneWidget);
      expect(find.text('alipay.com'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'alipay');
      await tester.pumpAndSettle(const Duration(milliseconds: 200));
      expect(find.text('alipay.com'), findsOneWidget);
      expect(find.text('doubleclick.net'), findsNothing);
    });

    testWidgets('UserRulesPage 原文模式实时语法守卫捕获行尾注释', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: UserRulesPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      await tester.tap(find.text('原文编辑'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.textContaining('实时语法守卫'), findsOneWidget);

      await tester.enterText(
          find.byType(TextField).first, '||bad.com^ ! 行尾注释');
      await tester.pumpAndSettle(const Duration(milliseconds: 200));
      expect(find.textContaining('发现 1 处语法风险'), findsOneWidget);
      expect(find.textContaining('行尾含注释'), findsOneWidget);
    });

    testWidgets('MatchTestPage 支持多行批量检测与 7/7 回归体检', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: MatchTestPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      await tester.enterText(
        find.byType(TextField).first,
        'doubleclick.net\nhttps://alipay.com/pay\nexample.com',
      );
      await tester.tap(find.text('开始检测'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      expect(find.text('BLOCK'), findsOneWidget);
      expect(find.text('ALLOW'), findsOneWidget);
      expect(find.textContaining('命中高优白名单'), findsOneWidget);
      final listScroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
          find.text('NOMATCH'), 160, scrollable: listScroll);
      expect(find.text('NOMATCH'), findsOneWidget);

      // 滚回顶部切换 7 项回归体检并执行
      await tester.drag(find.byType(ListView).first, const Offset(0, 400));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await tester.tap(find.text('7 项体检'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await tester.tap(find.text('运行体检'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('7/7 全部通过'), findsOneWidget);
    });

    testWidgets('HomeShell 在 ≥840dp 宽屏切换侧边导航栏并正常切页', (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      // 宽屏下左侧导航栏图标与速查圆钮就位，点「规则」切页生效
      expect(find.text('防护'), findsWidgets);
      expect(find.bySemanticsLabel('速查'), findsOneWidget);
      await tester.tap(find.text('规则').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('订阅源'), findsOneWidget);
    });
  });
}
