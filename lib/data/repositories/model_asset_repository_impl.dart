import 'dart:convert';
import '../../platform/io.dart';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import '../../platform/path_provider.dart';

import '../../domain/interfaces/model_asset_repository.dart';

/// 混合模型资产仓库实现：
/// - 方案 A（当前默认）：随 App 打包 `yolo11n-pose.onnx` & `yolo11s-ball.onnx`，
///   首次调用时自动从 Flutter AssetBundle 解压至应用文档目录供 ONNX Runtime 读取；
/// - 方案 B（完整预留）：支持从 `manifest.json` 中的 `downloadUrl` 流式下载
///   RTMPose / RTMO / Performance 模型并进行 MD5 完整性校验。
class ModelAssetRepositoryImpl implements ModelAssetRepository {
  ModelAssetRepositoryImpl({
    AssetBundle? assetBundle,
    this.storageDirProvider,
    http.Client? httpClient,
  })  : _bundle = assetBundle ?? rootBundle,
        _httpClient = httpClient ?? http.Client();

  final AssetBundle _bundle;
  final Future<Directory> Function()? storageDirProvider;
  final http.Client _httpClient;

  List<ModelAssetDescriptor>? _cachedDescriptors;

  Future<Directory> _modelsRootDir() async {
    final base = storageDirProvider != null
        ? await storageDirProvider!()
        : await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'models'));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<List<ModelAssetDescriptor>> listModels() async {
    if (_cachedDescriptors != null) return _cachedDescriptors!;
    final raw = await _bundle.loadString('assets/models/manifest.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final list = (decoded['models'] as List<dynamic>)
        .map((e) => ModelAssetDescriptor.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
    _cachedDescriptors = list;
    return list;
  }

  Future<ModelAssetDescriptor> _findDescriptor(String modelId) async {
    final models = await listModels();
    return models.firstWhere(
      (m) => m.id == modelId || m.fileName == modelId,
      orElse: () => throw ArgumentError('Unknown model asset id: $modelId'),
    );
  }

  @override
  Future<bool> isModelReady(String modelId) async {
    final desc = await _findDescriptor(modelId);
    if (desc.bundled) return true;
    final dir = await _modelsRootDir();
    final file = File(p.join(dir.path, desc.fileName));
    return file.existsSync() && file.lengthSync() > 0;
  }

  @override
  Future<String> resolveLocalModelPath(String modelId) async {
    final desc = await _findDescriptor(modelId);
    final dir = await _modelsRootDir();
    final target = File(p.join(dir.path, desc.fileName));

    if (target.existsSync() && target.lengthSync() > 0) {
      return target.path;
    }

    if (desc.bundled && desc.assetPath != null) {
      final data = await _bundle.load(desc.assetPath!);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await target.writeAsBytes(bytes, flush: true);
      return target.path;
    }

    throw StateError(
      'Model "${desc.fileName}" is not bundled (Plan B). '
      'Call downloadModel("${desc.id}") first.',
    );
  }

  @override
  Stream<ModelDownloadProgress> downloadModel(String modelId) async* {
    final desc = await _findDescriptor(modelId);
    final url = desc.downloadUrl;
    if (url == null || url.isEmpty) {
      yield ModelDownloadProgress(
        modelId: desc.id,
        receivedBytes: 0,
        totalBytes: desc.sizeBytes,
        status: 'failed',
        error: 'No remote download URL configured for ${desc.id}',
      );
      return;
    }

    final dir = await _modelsRootDir();
    final finalPath = p.join(dir.path, desc.fileName);
    final tempFile = File('$finalPath.part');

    try {
      final request = http.Request('GET', Uri.parse(url));
      final response = await _httpClient.send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        yield ModelDownloadProgress(
          modelId: desc.id,
          receivedBytes: 0,
          totalBytes: desc.sizeBytes,
          status: 'failed',
          error: 'HTTP ${response.statusCode}',
        );
        return;
      }

      final total = response.contentLength ?? desc.sizeBytes;
      final sink = tempFile.openWrite();
      var received = 0;

      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        yield ModelDownloadProgress(
          modelId: desc.id,
          receivedBytes: received,
          totalBytes: total,
          status: 'downloading',
        );
      }
      await sink.flush();
      await sink.close();

      yield ModelDownloadProgress(
        modelId: desc.id,
        receivedBytes: received,
        totalBytes: total,
        status: 'verifying',
      );

      if (desc.md5.isNotEmpty) {
        final digest = await md5.bind(tempFile.openRead()).first;
        if (digest.toString().toLowerCase() != desc.md5.toLowerCase()) {
          if (tempFile.existsSync()) await tempFile.delete();
          yield ModelDownloadProgress(
            modelId: desc.id,
            receivedBytes: received,
            totalBytes: total,
            status: 'failed',
            error: 'MD5 checksum mismatch (expected ${desc.md5}, got $digest)',
          );
          return;
        }
      }

      await tempFile.rename(finalPath);
      yield ModelDownloadProgress(
        modelId: desc.id,
        receivedBytes: received,
        totalBytes: total,
        status: 'completed',
        localPath: finalPath,
      );
    } catch (e) {
      if (tempFile.existsSync()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      yield ModelDownloadProgress(
        modelId: desc.id,
        receivedBytes: 0,
        totalBytes: desc.sizeBytes,
        status: 'failed',
        error: e.toString(),
      );
    }
  }

  @override
  Future<void> clearDownloadedModels() async {
    final models = await listModels();
    final dir = await _modelsRootDir();
    for (final m in models) {
      if (m.bundled) continue;
      final file = File(p.join(dir.path, m.fileName));
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }
}
