import '../models/analysis_config.dart';

enum ModelAssetType {
  ball('ball'),
  pose('pose'),
  personDet('person_det');

  const ModelAssetType(this.id);
  final String id;

  static ModelAssetType fromId(String id) => ModelAssetType.values.firstWhere(
        (e) => e.id == id,
        orElse: () => ModelAssetType.pose,
      );
}

/// 单个模型资产元数据（统一描述方案 A 内置与方案 B 云端模型）。
class ModelAssetDescriptor {
  const ModelAssetDescriptor({
    required this.id,
    required this.fileName,
    required this.type,
    required this.tier,
    required this.family,
    required this.inputShape,
    required this.sizeBytes,
    required this.md5,
    required this.bundled,
    this.assetPath,
    this.downloadUrl,
  });

  final String id;
  final String fileName;
  final ModelAssetType type;
  final ModelTier tier;
  final String family;
  final List<int> inputShape;
  final int sizeBytes;
  final String md5;
  final bool bundled;
  final String? assetPath;
  final String? downloadUrl;

  double get sizeMb => sizeBytes / (1024 * 1024);

  factory ModelAssetDescriptor.fromJson(Map<String, dynamic> json) {
    return ModelAssetDescriptor(
      id: json['id'] as String,
      fileName: json['fileName'] as String,
      type: ModelAssetType.fromId(json['type'] as String),
      tier: ModelTier.fromId(json['tier'] as String),
      family: json['family'] as String,
      inputShape: (json['inputShape'] as List<dynamic>)
          .map((e) => (e as num).toInt())
          .toList(),
      sizeBytes: (json['sizeBytes'] as num).toInt(),
      md5: (json['md5'] as String?) ?? '',
      bundled: (json['bundled'] as bool?) ?? false,
      assetPath: json['assetPath'] as String?,
      downloadUrl: json['downloadUrl'] as String?,
    );
  }
}

/// 方案 B 模型远程下载进度事件。
class ModelDownloadProgress {
  const ModelDownloadProgress({
    required this.modelId,
    required this.receivedBytes,
    required this.totalBytes,
    required this.status,
    this.localPath,
    this.error,
  });

  final String modelId;
  final int receivedBytes;
  final int totalBytes;
  final String status; // downloading, verifying, completed, failed
  final String? localPath;
  final String? error;

  double get progress =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;
}

/// 混合模型资产仓储（方案 A 内置资产自动释放 + 方案 B 按需远程下载与 MD5 校验）。
abstract class ModelAssetRepository {
  Future<List<ModelAssetDescriptor>> listModels();
  Future<bool> isModelReady(String modelId);

  /// 获取可供 ONNX Runtime 直接加载的本地文件绝对路径；
  /// 若为方案 A 内置模型，则自动从 Flutter Bundle 解压到应用沙盒目录。
  Future<String> resolveLocalModelPath(String modelId);

  /// 方案 B 预留：从远程 URL 流式下载模型并校验 MD5。
  Stream<ModelDownloadProgress> downloadModel(String modelId);

  Future<void> clearDownloadedModels();
}
