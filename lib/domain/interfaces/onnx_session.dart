import 'dart:typed_data';

/// 张量数据容器（Float32 / Int64），用于解耦上层算法与底层 ONNX / TFLite / CoreML 引擎。
class TensorData {
  const TensorData({
    required this.name,
    required this.shape,
    required this.floatData,
  });

  final String name;
  final List<int> shape;
  final Float32List floatData;

  int get elementCount => shape.fold<int>(1, (acc, dim) => acc * dim);
}

/// 硬件执行后端偏好。
enum ExecutionProviderPreference {
  auto,
  cpu,
  gpuOrNpu,
}

/// 可插拔推理会话接口：
/// - 移动端使用 [NativeOnnxSession] (Dart FFI -> ONNX Runtime Mobile C++ 封装)
/// - 桌面开发期可使用 [DesktopOnnxSession] (本地 ORT Worker 真实推理)
/// - 未来可无缝替换为 TFLite / CoreML / MediaPipe 实现
abstract class OnnxSession {
  String get backendName;
  bool get isLoaded;

  Future<void> loadModel(
    String modelPath, {
    ExecutionProviderPreference provider = ExecutionProviderPreference.auto,
  });

  /// 执行一次前向推理，返回输出名称到张量的映射。
  Future<Map<String, TensorData>> run(Map<String, TensorData> inputs);

  Future<void> dispose();
}
