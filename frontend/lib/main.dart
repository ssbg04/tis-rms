import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:firebase_core/firebase_core.dart';
import 'package:window_manager/window_manager.dart';

// UI Imports
import 'ui/screens/splash/splash_screen.dart';
import 'core/navigation/navigation_service.dart';
// Core Imports
import 'core/network/api_constants.dart';
import 'core/theme/app_theme.dart'; // Add this import
import 'core/services/notification_service.dart';
import 'core/services/background_sync_service.dart';
import 'core/services/foreground_sync_service.dart';
import 'core/services/fcm_service.dart';
import 'ui/providers/theme_provider.dart';
import 'ui/shared/widgets/inactivity_wrapper.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';
import 'core/services/sound_service.dart';
import 'core/services/haptic_service.dart';
import 'core/services/windows_desktop_service.dart';

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Cap decoded image bitmap cache to keep RAM flat on low/midrange devices
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    PaintingBinding.instance.imageCache.maximumSizeBytes = 60 << 20;
    PaintingBinding.instance.imageCache.maximumSize = 80;
  } else if (!kIsWeb &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    PaintingBinding.instance.imageCache.maximumSizeBytes = 100 << 20;
    PaintingBinding.instance.imageCache.maximumSize = 120;
  }

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await windowManager.ensureInitialized();
    final startMinimized = args.contains('--minimized');

    WindowOptions windowOptions = const WindowOptions(
      size: Size(1280, 720),
      minimumSize: Size(800, 600),
      center: true,
      backgroundColor: Colors.transparent,
      skipTaskbar: false,
      titleBarStyle: TitleBarStyle.hidden,
    );
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      if (!startMinimized) {
        await windowManager.show();
        await windowManager.focus();
      }
    });

    if (Platform.isWindows) {
      await WindowsDesktopService.instance.initialize(
        startMinimized: startMinimized,
      );
    }
  }

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent,
      statusBarColor: Colors.transparent,
    ),
  );
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  await NotificationService().initialize();
  await ForegroundSyncService.stop();
  await ApiConstants.initDeviceInfo();

  // Initialize user preferences for sound and vibration (both default to disabled)
  try {
    final prefs = await SharedPreferences.getInstance();
    final soundEnabled = prefs.getBool('pref_sound_enabled') ?? false;
    final vibrationEnabled = prefs.getBool('pref_vibration_enabled') ?? false;
    SoundService.isMuted = !soundEnabled;
    HapticService.isEnabled = vibrationEnabled;
  } catch (_) {}

  // Firebase / FCM — only on Android/iOS mobile devices
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    try {
      await Firebase.initializeApp();
      await FcmService.initialize();
    } catch (_) {}
  }

  // Periodic background sync via Workmanager — Android only
  // (iOS throws on registerPeriodicTask without BGTaskScheduler identifiers)
  if (!kIsWeb && Platform.isAndroid) {
    try {
      Workmanager().initialize(callbackDispatcher);
      // Register periodic background sync task
      Workmanager().registerPeriodicTask(
        "tis_rms_background_sync",
        "background_sync_task",
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      );
    } catch (_) {}
  }

  runApp(const ProviderScope(child: TisRmsApp()));
}

final GlobalKey<NavigatorState> navigatorKey = NavigationService.navigatorKey;

class TisRmsApp extends ConsumerWidget {
  const TisRmsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final isHighContrast = ref.watch(highContrastProvider);

    return InactivityWrapper(
      navigatorKey: navigatorKey,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        title: 'TIS RMS',
        debugShowCheckedModeBanner: false,
        scrollBehavior: const AppleScrollBehavior(),

        theme: isHighContrast
            ? AppTheme.highContrastLightTheme
            : AppTheme.lightTheme,
        darkTheme: isHighContrast
            ? AppTheme.highContrastDarkTheme
            : AppTheme.darkTheme,
        themeMode: themeMode,
        themeAnimationDuration: const Duration(milliseconds: 300),
        themeAnimationCurve: Curves.easeInOutCubic,

        builder: (context, child) {
          final isDark = Theme.of(context).brightness == Brightness.dark;
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness:
                  isDark ? Brightness.light : Brightness.dark,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness:
                  isDark ? Brightness.light : Brightness.dark,
              systemNavigationBarDividerColor: Colors.transparent,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOutCubic,
              color: Theme.of(context).scaffoldBackgroundColor,
              child: SafeArea(
                child: child!,
              ),
            ),
          );
        },

        home: const SplashScreen(),
      ),
    );
  }
}
