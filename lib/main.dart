import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import 'core/services/database_service.dart';
import 'core/services/knowledge_index_service.dart';
import 'core/services/local_config_service.dart';
import 'core/services/storage_service.dart';
import 'core/services/system_notification_service.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/custom_window_frame.dart';
import 'providers/app_update_provider.dart';
import 'providers/auth_provider.dart';
import 'providers/chat_provider.dart';
import 'providers/gateway_provider.dart';
import 'providers/logs_provider.dart';
import 'providers/metrics_provider.dart';
import 'providers/server_provider.dart';
import 'providers/terminal_provider.dart';
import 'screens/auth/login_screen.dart';
import 'screens/main_navigation_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Window Manager on Desktop (Linux, Windows, macOS)
  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    try {
      await windowManager.ensureInitialized();
      WindowOptions windowOptions = const WindowOptions(
        size: Size(1280, 800),
        minimumSize: Size(900, 600),
        center: true,
        backgroundColor: Colors.transparent,
        skipTaskbar: false,
        titleBarStyle: TitleBarStyle.hidden,
      );
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        await windowManager.show();
        await windowManager.focus();
      });
    } catch (_) {}
  }

  // Initialize Storage Service
  await StorageService().init();

  // Initialize Database and Local Config (Desktop & Mobile)
  try {
    await DatabaseService().init();
    await LocalConfigService().loadConfig();
  } catch (_) {}

  // Khoi dong vong lap dong bo tai lieu phan tich o nen (im lang tuyet doi).
  KnowledgeIndexService.instance.startBackgroundLoop();

  // Setup System UI Overlay styles
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: AppColors.sidebarBg,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const AiTypeAgentApp());
}

class AiTypeAgentApp extends StatelessWidget {
  const AiTypeAgentApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => GatewayProvider()),
        ChangeNotifierProvider(create: (_) => AppUpdateProvider()),
        ChangeNotifierProvider(create: (_) => ServerProvider()),
        ChangeNotifierProvider(create: (_) => MetricsProvider()),
        ChangeNotifierProvider(create: (_) => ChatProvider()),
        ChangeNotifierProvider(create: (_) => LogsProvider()),
        ChangeNotifierProvider(create: (_) => TerminalProvider()..init()),
      ],
      child: MaterialApp(
        navigatorKey: SystemNotificationService.navigatorKey,
        title: 'AI Type Agent',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          scrollbars: true,
        ),
        home: CustomWindowFrame(
          title: 'AI Type Agent - Coding & Infrastructure Management',
          child: Consumer<AuthProvider>(
            builder: (context, auth, _) {
              if (auth.isCheckingAuth) {
                return const Scaffold(
                  backgroundColor: AppColors.bgDark,
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: AppColors.primaryLight,
                          ),
                        ),
                        SizedBox(height: 14),
                        Text(
                          'Đang xác thực tài khoản type.vn...',
                          style: TextStyle(fontSize: 13, color: AppColors.textMuted),
                        ),
                      ],
                    ),
                  ),
                );
              }
              if (!auth.isAuthenticated) {
                return const LoginScreen();
              }
              return const MainNavigationScreen();
            },
          ),
        ),
      ),
    );
  }
}

