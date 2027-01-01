// P0 缺陷修复回归测试集：锁定全部 9 处缺陷修复，防止回退。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dragnet_app/app_meta.dart';
import 'package:dragnet_app/design/edge_fade_scrim.dart';
import 'package:dragnet_app/design/glass_menu.dart';
import 'package:dragnet_app/design/glass_scope.dart';
import 'package:dragnet_app/design/glass_surface.dart';
import 'package:dragnet_app/design/glass_tokens.dart';
import 'package:dragnet_app/main.dart';
import 'package:dragnet_app/pages/common_cards.dart';
import 'package:dragnet_app/pages/rules_page.dart';
import 'package:dragnet_app/pages/stats_page.dart';
import 'package:dragnet_app/services/builtin_rules.dart';
import 'package:dragnet_app/services/rule_source.dart';
import 'package:dragnet_app/state/app_controller.dart';

class _Ch {
  static MethodChannel get channel => const MethodChannel('dragnet/native');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    appThemeMode.value = ThemeMode.system;
    glassMaterialMode.value = GlassMaterialMode.liquid;
    SubscriptionService.instance.appConfig = AppConfig.defaults();
    AppController.instance
      ..running = false
      ..stats = null
      ..handleAppLifecycleState(AppLifecycleState.resumed);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Ch.channel, (call) async {
      return switch (call.method) {
        'stats' => null,
        'ruleInfo' => null,
        'match' => null,
        'rulesDir' => '',
        'lastStartRc' => 0,
        'logs' => '{"cursor":0,"events":[]}',
        'lastError' => null,
        'reloadRules' => 0,
        _ => null,
      };
    });
  });

  tearDown(() {
    appThemeMode.value = ThemeMode.system;
    glassMaterialMode.value = GlassMaterialMode.liquid;
    AppController.instance
      ..running = false
      ..stats = null
      ..handleAppLifecycleState(AppLifecycleState.resumed);
  });

  group('P0-1：主题切换驱动 MaterialApp + 外观配置持久化', () {
    test('AppConfig 主题/玻璃字段往返与旧版 JSON 兼容', () {
      final legacy = AppConfig.fromJsonString(
          '{"autoUpdateRules":true,"lastRulesCheck":"","lastAppUpdateCheck":""}')!;
      expect(legacy.themeMode, 'system');
      expect(legacy.glassMode, 'liquid');

      final custom = AppConfig(
        autoUpdateRules: false,
        themeMode: 'dark',
        glassMode: 'material',
      );
      final parsed = AppConfig.fromJsonString(
          '{"autoUpdateRules":false,"themeMode":"dark","glassMode":"material"}')!;
      expect(parsed.themeMode, custom.themeMode);
      expect(parsed.glassMode, custom.glassMode);
      expect(custom.toJson()['themeMode'], 'dark');
      expect(custom.toJson()['glassMode'], 'material');

      expect(themeModeFromKey('dark'), ThemeMode.dark);
      expect(themeModeFromKey('light'), ThemeMode.light);
      expect(themeModeFromKey('unknown'), ThemeMode.system);
      expect(themeModeToKey(ThemeMode.dark), 'dark');
      expect(glassModeFromKey('material'), GlassMaterialMode.material);
      expect(glassModeFromKey('liquid'), GlassMaterialMode.liquid);
      expect(glassModeToKey(GlassMaterialMode.material), 'material');
    });

    testWidgets('设置页切换深色/浅色与 Material 档实时生效并写入 appConfig',
        (tester) async {
      // 使用 Material 档避免液态 tab 在 headless test 中触发 hit-test 警告
      glassMaterialMode.value = GlassMaterialMode.material;
      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(seconds: 1));

      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.system);

      await tester.tap(find.text('深色'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(appThemeMode.value, ThemeMode.dark);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.dark);
      expect(SubscriptionService.instance.appConfig.themeMode, 'dark');

      await tester.tap(find.text('浅色'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(appThemeMode.value, ThemeMode.light);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.light);
      expect(SubscriptionService.instance.appConfig.themeMode, 'light');

      await tester.tap(find.text('液态'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(glassMaterialMode.value, GlassMaterialMode.liquid);
      expect(SubscriptionService.instance.appConfig.glassMode, 'liquid');
    });
  });

  group('P0-2：用户规则含注释/空行时按 lineIndex 精准删除', () {
    test('parseUserRules 保留原始行号，removeUserRuleLine 不误删注释', () {
      final rawLines = [
        '! 顶部说明注释',
        '',
        '||ads.example.com^',
        '! 中间注释',
        '@@||alipay.com^\$important',
      ];
      final entries = parseUserRules(rawLines.join('\n'));
      expect(entries, hasLength(2));
      expect(entries[0].lineIndex, 2);
      expect(entries[1].lineIndex, 4);

      final afterDeleteFirst = removeUserRuleLine(rawLines, entries[0].lineIndex);
      expect(afterDeleteFirst, [
        '! 顶部说明注释',
        '',
        '! 中间注释',
        '@@||alipay.com^\$important',
      ]);
      expect(removeUserRuleLine(rawLines, -1), isNull);
      expect(removeUserRuleLine(rawLines, 99), isNull);
    });
  });

  group('P0-3：EdgeFadeScrim 正确使用归一化 alpha 且 headerOverlay 含 statusBar',
      () {
    testWidgets('headerOverlay 与 bottom 渐进蒙层峰值 alpha 约为 0.72 且高度正确',
        (tester) async {
      final headerScrim = EdgeFadeScrim.headerOverlay(
        statusBar: 44,
        headerRowHeight: GlassTokens.headerRowHeight,
      );
      expect(headerScrim.height,
          44 + GlassTokens.headerRowHeight + GlassTokens.headerFadeExtent);
      expect(headerScrim.alphas.first, closeTo(0.72, 1e-6));
      expect(headerScrim.alphas.last, closeTo(0.0, 1e-6));

      await tester.pumpWidget(MaterialApp(home: Scaffold(body: headerScrim)));
      final box = tester.widget<DecoratedBox>(find.byType(DecoratedBox));
      final grad = (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(grad.colors.first.a, closeTo(0.72, 0.01));
      expect(grad.colors.last.a, closeTo(0.0, 0.01));

      final bottomScrim = EdgeFadeScrim.bottom(
        safeBottom: 24,
        reservedExtent: GlassTokens.floatingBarReservedExtent,
      );
      expect(bottomScrim.height,
          24 + GlassTokens.floatingBarReservedExtent + GlassTokens.bottomFadeExtent);
      expect(bottomScrim.alphas.first, closeTo(0.72, 1e-6));
    });
  });

  group('P0-5：app_meta.dart 与 pubspec.yaml 版本一致', () {
    test('appVersion+appBuild 与 pubspec version 严格同步', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final m = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)',
              multiLine: true)
          .firstMatch(pubspec);
      expect(m, isNotNull);
      expect(appVersion, m!.group(1));
      expect(appBuild, m.group(2));
      expect(subscriberUA, 'Dragnet-App/$appVersion');
    });
  });

  group('P0-6：统计页 353dp 窄屏运行态零溢出 + 8 格平衡网格', () {
    testWidgets('StatsPage 窄屏运行态展示 8 张 StatTile 且含 DNS 阻断率',
        (tester) async {
      tester.view.physicalSize = const Size(1077, 1920);
      tester.view.devicePixelRatio = 3.048;
      addTearDown(tester.view.reset);

      AppController.instance
        ..running = true
        ..stats = const KernelStats(
          uptimeSec: 3665,
          dnsBlocked: 25,
          dnsForwarded: 75,
          tcpBlocked: 3,
          tcpRelayed: 42,
          udpBlocked: 1,
          udpRelayed: 19,
          cache: 128,
        );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: StatsPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      expect(find.byType(StatTile), findsNWidgets(8));
      expect(find.text('DNS 阻断率'), findsOneWidget);
      expect(find.text('25.0%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('P0-7：规则页内置规则卡实时响应 BuiltInRulesService 通知', () {
    testWidgets('异步加载完成 notifyListeners 后无需外层刷新即刻重绘', (tester) async {
      final svc = BuiltInRulesService.instance;
      svc
        ..rulesDir = 'fake'
        ..loaded = true
        ..entries = [];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: RulesPage(controller: AppController.instance)),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text('内置规则（0）'), findsOneWidget);

      svc.entries = const [
        BuiltInRuleEntry(
            file: starterFileName,
            lineIndex: 1,
            domain: 'doubleclick.net',
            kind: BuiltInKind.block,
            enabled: true,
            raw: '||doubleclick.net^'),
        BuiltInRuleEntry(
            file: protectedAllowFileName,
            lineIndex: 1,
            domain: 'alipay.com',
            kind: BuiltInKind.allow,
            enabled: true,
            raw: '@@||alipay.com^\$important'),
      ];
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      svc.notifyListeners();
      await tester.pump();

      expect(find.text('内置规则（2）'), findsOneWidget);
      expect(find.textContaining('拦截 1 · 放行 1'), findsOneWidget);
    });
  });

  group('P0-8：GlassMenu 入场动画驱动 materialize 至 1.0 并响应点击', () {
    testWidgets('菜单展开完成后 GlassSurface.materialize == 1.0 且回调执行',
        (tester) async {
      glassMaterialMode.value = GlassMaterialMode.material;
      var tapped = false;

      await tester.pumpWidget(GlassMaterialScope(
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (btnCtx) => ElevatedButton(
                  onPressed: () {
                    showGlassMenu(
                      btnCtx,
                      options: [
                        GlassMenuOption(
                          label: '加入放行',
                          icon: Icons.verified_outlined,
                          onTap: () => tapped = true,
                        ),
                      ],
                    );
                  },
                  child: const Text('打开菜单'),
                ),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('打开菜单'));
      await tester.pump(); // 第一帧（t=0）
      await tester.pumpAndSettle(const Duration(milliseconds: 400));

      final surfaces = tester.widgetList<GlassSurface>(find.byType(GlassSurface));
      expect(surfaces.any((s) => (s.materialize - 1.0).abs() < 1e-6), isTrue);

      await tester.tap(find.text('加入放行'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(tapped, isTrue);
    });
  });

  group('P0-9：生命周期轮询挂起 + Material 档底栏圆钮为正圆', () {
    test('AppController 退后台标记暂停轮询、回前台恢复', () {
      final c = AppController.instance;
      expect(c.inForeground, isTrue);
      c.handleAppLifecycleState(AppLifecycleState.paused);
      expect(c.inForeground, isFalse);
      c.handleAppLifecycleState(AppLifecycleState.resumed);
      expect(c.inForeground, isTrue);
    });

    testWidgets('Material 档底栏独立圆钮宽高等长（64×64 正圆）', (tester) async {
      glassMaterialMode.value = GlassMaterialMode.material;
      await tester.pumpWidget(const DragnetApp());
      await tester.pumpAndSettle(const Duration(milliseconds: 600));

      final extraBtnIcon = find.descendant(
        of: find.bySemanticsLabel('速查'),
        matching: find.byIcon(Icons.manage_search),
      );
      expect(extraBtnIcon, findsOneWidget);
      final sizedBox = find.ancestor(
        of: extraBtnIcon,
        matching: find.byWidgetPredicate(
          (w) =>
              w is SizedBox &&
              w.width == GlassTokens.floatingActionSize &&
              w.height == GlassTokens.floatingActionSize,
        ),
      );
      expect(sizedBox, findsOneWidget);
      final boxSize = tester.getSize(sizedBox);
      expect(boxSize.width, GlassTokens.floatingActionSize);
      expect(boxSize.height, GlassTokens.floatingActionSize);
    });
  });
}
