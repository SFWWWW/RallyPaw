import 'dart:convert';
import '../../platform/io.dart';

import 'package:path/path.dart' as p;
import '../../platform/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../../domain/interfaces/media_and_history.dart';
import '../../domain/models/analysis_history.dart';

/// 分析历史记录仓库：
/// - Android / iOS 使用原生 SQLite (`sqflite`) 持久化；
/// - Windows / Linux / 单元测试环境自动回退到应用沙盒 JSON 文件持久化，零外部驱动依赖。
class HistoryRepositoryImpl implements HistoryRepository {
  HistoryRepositoryImpl({this.dirProvider});

  final Future<Directory> Function()? dirProvider;
  Database? _db;

  bool get _useSqflite => Platform.isAndroid || Platform.isIOS;

  Future<Database> _getDb() async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    _db = await openDatabase(
      p.join(dbPath, 'good_badminton_history.db'),
      version: 5,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE analysis_history (
            id TEXT PRIMARY KEY,
            video_name TEXT NOT NULL,
            video_path TEXT NOT NULL,
            output_dir TEXT NOT NULL,
            created_at TEXT NOT NULL,
            duration_sec REAL NOT NULL,
            fps REAL NOT NULL,
            total_frames INTEGER NOT NULL,
            rally_count INTEGER NOT NULL,
            pose_family TEXT NOT NULL,
            annotated_video_path TEXT,
            detections_path TEXT,
            metadata_path TEXT,
            heatmap_path TEXT,
            scatter_path TEXT,
            shuttle_landing_path TEXT,
            landing_zones_path TEXT,
            hit_points_path TEXT,
            player_hit_positions_path TEXT,
            shuttle_speed_path TEXT,
            shuttle_elevation_3d_path TEXT,
            shot_analytics_path TEXT,
            thumbnail_path TEXT,
            upper_total_distance REAL DEFAULT 0,
            lower_total_distance REAL DEFAULT 0,
            upper_max_speed REAL DEFAULT 0,
            lower_max_speed REAL DEFAULT 0
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          for (final col in const [
            'shuttle_landing_path',
            'hit_points_path',
            'player_hit_positions_path',
            'shot_analytics_path',
          ]) {
            try {
              await db.execute(
                'ALTER TABLE analysis_history ADD COLUMN $col TEXT',
              );
            } catch (_) {}
          }
        }
        if (oldVersion < 3) {
          try {
            await db.execute(
              'ALTER TABLE analysis_history ADD COLUMN landing_zones_path TEXT',
            );
          } catch (_) {}
        }
        if (oldVersion < 4) {
          try {
            await db.execute(
              'ALTER TABLE analysis_history ADD COLUMN shuttle_speed_path TEXT',
            );
          } catch (_) {}
        }
        if (oldVersion < 5) {
          try {
            await db.execute(
              'ALTER TABLE analysis_history ADD COLUMN shuttle_elevation_3d_path TEXT',
            );
          } catch (_) {}
        }
      },
    );
    return _db!;
  }

  Future<File> _jsonFile() async {
    final dir = dirProvider != null
        ? await dirProvider!()
        : await getApplicationSupportDirectory();
    if (!dir.existsSync()) await dir.create(recursive: true);
    return File(p.join(dir.path, 'analysis_history.json'));
  }

  @override
  Future<List<AnalysisHistoryItem>> getAll() async {
    if (_useSqflite) {
      final db = await _getDb();
      final rows = await db.query(
        'analysis_history',
        orderBy: 'created_at DESC',
      );
      return rows.map(AnalysisHistoryItem.fromMap).toList();
    }

    final file = await _jsonFile();
    if (!file.existsSync()) return [];
    final raw = jsonDecode(await file.readAsString()) as List<dynamic>;
    final items = raw
        .map((e) => AnalysisHistoryItem.fromMap(e as Map<String, dynamic>))
        .toList();
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return items;
  }

  @override
  Future<void> upsert(AnalysisHistoryItem item) async {
    if (_useSqflite) {
      final db = await _getDb();
      await db.insert(
        'analysis_history',
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return;
    }

    final items = await getAll();
    items.removeWhere((e) => e.id == item.id);
    items.insert(0, item);
    final file = await _jsonFile();
    await file.writeAsString(
      const JsonEncoder.withIndent('  ')
          .convert(items.map((e) => e.toMap()).toList()),
      flush: true,
    );
  }

  @override
  Future<void> deleteById(String id) async {
    if (_useSqflite) {
      final db = await _getDb();
      await db.delete('analysis_history', where: 'id = ?', whereArgs: [id]);
      return;
    }

    final items = await getAll();
    items.removeWhere((e) => e.id == id);
    final file = await _jsonFile();
    await file.writeAsString(
      const JsonEncoder.withIndent('  ')
          .convert(items.map((e) => e.toMap()).toList()),
      flush: true,
    );
  }

  @override
  Future<void> clearAll() async {
    if (_useSqflite) {
      final db = await _getDb();
      await db.delete('analysis_history');
      return;
    }
    final file = await _jsonFile();
    if (file.existsSync()) await file.delete();
  }
}
