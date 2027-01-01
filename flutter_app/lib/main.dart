import 'dart:async';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';

import 'design/glass_reveal.dart';
import 'design/glass_scope.dart';
import 'pages/activity_page.dart';
import 'pages/home_shell.dart';
import 'pages/dashboard_page.dart';
import 'pages/quick_lookup_sheet.dart';
import 'pages/rules_page.dart';
import 'pages/settings_page.dart';
import 'state/app_controller.dart';

void main() {
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    // ⭐ shader 预热（fire-and-forget）：不预热的话冷启动首屏第一块玻璃先
    // 渲染成磨砂、shader 异步加载完再切成折射——肉眼可见的材质跳变。
    if (glassMaterialMode.value == GlassMaterialMode.liquid) {
      unawaited(warmUpLiquidGlassShaders());
    }
    final controller = AppController.instance;
    unawaited(controller.refreshStats());
    unawaited(controller.refreshRuleInfo());
    controller.startPolling();
    // 方向1：种子规则写入 + 订阅 6h / App 24h 自动检查（内部全程 try/catch 静默）
    unawaited(controller.startBackgroundServices());
    runApp(const DragnetApp());
  }, (error, stack) {
    debugPrint('未捕获异常: $error\n$stack');
  });
}

/// 主题种子色：深青（对齐鸿蒙端主色口径）。
const _seedColor = Color(0xFF00696E);

class DragnetApp extends StatefulWidget {
  const DragnetApp({super.key});

  @override
  State<DragnetApp> createState() => _DragnetAppState();
}

class _DragnetAppState extends State<DragnetApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    AppController.instance.handleAppLifecycleState(state);
  }

  @override
  Widget build(BuildContext context) {
    return GlassMaterialScope(
      child: NotificationListener<ScrollNotification>(
        onNotification: ScrollActivityMonitor.instance.handle,
        child: ValueListenableBuilder<ThemeMode>(
          valueListenable: appThemeMode,
          builder: (context, mode, _) {
            return DynamicColorBuilder(
              builder: (lightDynamic, darkDynamic) {
                final lightScheme = lightDynamic ??
                    ColorScheme.fromSeed(seedColor: _seedColor);
                final darkScheme = darkDynamic ??
                    ColorScheme.fromSeed(
                        seedColor: _seedColor, brightness: Brightness.dark);
                return MaterialApp(
                  title: '罗网 Dragnet',
                  debugShowCheckedModeBanner: false,
                  themeMode: mode,
                  theme: _theme(lightScheme),
                  darkTheme: _theme(darkScheme),
                  home: const _Home(),
                );
              },
            );
          },
        ),
      ),
    );
  }

  ThemeData _theme(ColorScheme scheme) {
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      // ⛔ 触屏关长按 tooltip：玻璃手感全建立在"按住不放"上（500ms 后会弹
      // 黑条并判 tap 负）。主题钉死，所有 Tooltip 的共同上游。
      tooltipTheme: const TooltipThemeData(
          triggerMode: TooltipTriggerMode.manual),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        },
      ),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  final ValueNotifier<int> _tabIndex = ValueNotifier<int>(0);

  @override
  void dispose() {
    _tabIndex.dispose();
    super.dispose();
  }

  void _openQuickLookup(BuildContext context) {
    unawaited(showQuickLookupSheet(context, AppController.instance));
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppController.instance;
    return HomeShell(
      tabs: const ['防护', '动态', '规则', '设置'],
      tabIcons: const [
        Icons.shield_outlined,
        Icons.bolt_outlined,
        Icons.rule_outlined,
        Icons.settings_outlined,
      ],
      tabIndexNotifier: _tabIndex,
      extraLabel: '速查',
      extraIcon: Icons.manage_search,
      extraOnTap: () => _openQuickLookup(context),
      pages: [
        DashboardPage(
          controller: controller,
          onOpenActivity: () => _tabIndex.value = 1,
        ),
        ActivityPage(
          controller: controller,
          onOpenDashboard: () => _tabIndex.value = 0,
        ),
        RulesPage(controller: controller),
        SettingsPage(controller: controller),
      ],
    );
  }
}
