import 'package:go_router/go_router.dart';

import '../screens/analysis_config_screen.dart';
import '../screens/analysis_progress_screen.dart';
import '../screens/court_annotation_screen.dart';
import '../screens/data_export_screen.dart';
import '../screens/home_screen.dart';
import '../screens/result_viewer_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/video_select_screen.dart';

/// 覆盖需求文档 4.2 全部 8 大页面的声明式路由配置。
GoRouter createAppRouter() {
  return GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const HomeScreen(),
      ),
      GoRoute(
        path: '/video-select',
        builder: (context, state) => const VideoSelectScreen(),
      ),
      GoRoute(
        path: '/court-annotation',
        builder: (context, state) => const CourtAnnotationScreen(),
      ),
      GoRoute(
        path: '/analysis-config',
        builder: (context, state) => const AnalysisConfigScreen(),
      ),
      GoRoute(
        path: '/analysis-progress',
        builder: (context, state) => const AnalysisProgressScreen(),
      ),
      GoRoute(
        path: '/result-viewer',
        builder: (context, state) => const ResultViewerScreen(),
      ),
      GoRoute(
        path: '/data-export',
        builder: (context, state) => const DataExportScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
    ],
  );
}
