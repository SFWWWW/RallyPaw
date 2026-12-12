import '../../domain/interfaces/onnx_session.dart';

/// Web 占位：浏览器中没有本地 Python/ONNX Runtime 子进程可用。
class DesktopOnnxSession implements OnnxSession {
  DesktopOnnxSession({this.pythonExecutable = 'python'});

  final String pythonExecutable;

  @override
  String get backendName => 'Desktop ONNX Runtime (Web unavailable)';

  @override
  bool get isLoaded => false;

  @override
  Future<void> loadModel(
    String modelPath, {
    ExecutionProviderPreference provider = ExecutionProviderPreference.auto,
  }) async {
    throw UnsupportedError('Desktop ONNX Runtime is not available on web');
  }

  @override
  Future<Map<String, TensorData>> run(Map<String, TensorData> inputs) async {
    throw UnsupportedError('Desktop ONNX Runtime is not available on web');
  }

  @override
  Future<void> dispose() async {}
}

OnnxSession createDefaultOnnxSession({
  String defaultOutputName = 'output0',
  int? intraOpThreads,
}) {
  return DesktopOnnxSession();
}
