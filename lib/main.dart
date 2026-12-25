import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'app_shell.dart';
import 'core/app/app_startup_controller.dart';
import 'core/database/database.dart';
import 'core/theme/wisteria_theme.dart';
import 'core/workspace/workspace_scope.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WisteriaThemeController.init();

  final startupController = AppStartupController();
  await startupController.initialize();

  runApp(WisteriaApp(startupController: startupController));
}

class WisteriaApp extends StatefulWidget {
  final WisteriaDatabase? database;
  final AppStartupController? startupController;

  const WisteriaApp({
    super.key,
    this.database,
    this.startupController,
  }) : assert(
         database != null || startupController != null,
         'Either database or startupController must be provided.',
       );

  @override
  State<WisteriaApp> createState() => _WisteriaAppState();
}

class _WisteriaAppState extends State<WisteriaApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  AppStartupState? _lastState;

  @override
  void initState() {
    super.initState();
    final controller = widget.startupController;
    if (controller != null) {
      _lastState = controller.state;
      controller.addListener(_onStartupStateChanged);
      HardwareKeyboard.instance.addHandler(_onGlobalKeyEvent);
    }
  }

  @override
  void didUpdateWidget(covariant WisteriaApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.startupController != widget.startupController) {
      oldWidget.startupController?.removeListener(_onStartupStateChanged);
      final next = widget.startupController;
      if (next != null) {
        _lastState = next.state;
        next.addListener(_onStartupStateChanged);
        if (oldWidget.startupController == null) {
          HardwareKeyboard.instance.addHandler(_onGlobalKeyEvent);
        }
      } else {
        _lastState = null;
        if (oldWidget.startupController != null) {
          HardwareKeyboard.instance.removeHandler(_onGlobalKeyEvent);
        }
      }
    }
  }

  @override
  void dispose() {
    widget.startupController?.removeListener(_onStartupStateChanged);
    if (widget.startupController != null) {
      HardwareKeyboard.instance.removeHandler(_onGlobalKeyEvent);
    }
    super.dispose();
  }

  bool _onGlobalKeyEvent(KeyEvent event) {
    widget.startupController?.recordUserActivity();
    return false;
  }

  void _dismissRoutesAndFocus() {
    FocusManager.instance.primaryFocus?.unfocus();
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
  }

  void _onStartupStateChanged() {
    final controller = widget.startupController;
    if (controller == null) return;
    final nextState = controller.state;
    final leftReady =
        _lastState == AppStartupState.ready &&
        nextState != AppStartupState.ready;
    _lastState = nextState;

    // Immediately tear down all pushed medical screens, dialogs, and active
    // focus so nothing stays accessible above PinLockPage/Welcome/Auth/Restore.
    if (leftReady) {
      final phase = SchedulerBinding.instance.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _dismissRoutesAndFocus();
        });
      } else {
        _dismissRoutesAndFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: WisteriaThemeController.themeModeNotifier,
      builder: (context, themeMode, _) {
        final controller = widget.startupController;
        final materialApp = MaterialApp(
          navigatorKey: _navigatorKey,
          debugShowCheckedModeBanner: false,
          title: 'Wisteria — Clinical AI Workstation',
          theme: buildWisteriaTheme(brightness: Brightness.light),
          darkTheme: buildWisteriaTheme(brightness: Brightness.dark),
          themeMode: themeMode,
          builder: controller == null
              ? null
              : (context, child) => Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => controller.recordUserActivity(),
                  onPointerMove: (_) => controller.recordUserActivity(),
                  onPointerHover: (_) => controller.recordUserActivity(),
                  onPointerSignal: (_) => controller.recordUserActivity(),
                  child: child ?? const SizedBox.shrink(),
                ),
          home: WisteriaAppShell(
            database: widget.database,
            startupController: widget.startupController,
          ),
        );

        if (controller == null) return materialApp;

        // Place WorkspaceScope ABOVE MaterialApp so its Navigator, pushed
        // routes, dialogs, and overlays always receive the live workspace,
        // isolated storage root, PinSecurityService, and CloudAuthService.
        return AnimatedBuilder(
          animation: controller,
          builder: (context, _) => WorkspaceScope.fromController(
            controller: controller,
            child: materialApp,
          ),
        );
      },
    );
  }
}
