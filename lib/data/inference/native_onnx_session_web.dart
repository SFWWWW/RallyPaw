import '../../domain/interfaces/onnx_session.dart';

/// Web 占位：浏览器环境无法加载 FFI 原生 ONNX Runtime 库。
class NativeOnnxSession implements OnnxSession {
  NativeOnnxSession({this.defaultOutputName = 'output0'});

  final String defaultOutputName;

  static Object? tryOpenLibrary() => null;

  @override
  String get backendName => 'ONNX Runtime Mobile (Web unavailable)';

  @override
  bool get isLoaded => false;

  @override
  Future<void> loadModel(
    String modelPath, {
    ExecutionProviderPreference provider = ExecutionProviderPreference.auto,
  }) async {
    throw UnsupportedError('Native ONNX Runtime is not available on web');
  }

  @override
  Future<Map<String, TensorData>> run(Map<String, TensorData> inputs) async {
    throw UnsupportedError('Native ONNX Runtime is not available on web');
  }

  @override
  Future<void> dispose() async {}
}
