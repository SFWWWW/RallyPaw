import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/app_theme.dart';
import 'presentation/providers/app_providers.dart';
import 'presentation/router/app_router.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: GoodBadmintonApp()));
}

class GoodBadmintonApp extends ConsumerStatefulWidget {
  const GoodBadmintonApp({super.key});

  @override
  ConsumerState<GoodBadmintonApp> createState() => _GoodBadmintonAppState();
}

class _GoodBadmintonAppState extends ConsumerState<GoodBadmintonApp> {
  late final _router = createAppRouter();

  @override
  Widget build(BuildContext context) {
    final language = ref.watch(appLanguageProvider);
    final themeMode = ref.watch(themeModeProvider);
    final strings = ref.watch(appStringsProvider);

    return MaterialApp.router(
      title: strings.t('app_title'),
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      themeMode: themeMode,
      locale: language.locale,
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
        Locale('ja', 'JP'),
      ],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: _router,
    );
  }
}
