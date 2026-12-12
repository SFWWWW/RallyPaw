import 'dart:async';
import 'dart:convert';
import '../../platform/io.dart';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../domain/interfaces/onnx_session.dart';
import 'android_onnx_session.dart';
import 'native_onnx_session.dart';

/// 桌面端开发/联调专用 ONNX Runtime 真实推理会话：
/// 通过持久子进程调用本机 `onnxruntime`（支持 CUDA / CPU），并采用临时二进制文件
/// 交换张量数据（零 Base64 编解码开销、无 Windows 管道缓冲死锁），让桌面开发阶段
/// 可以直接运行真实的 `.onnx` 模型进行端到端算法精度验证。
/// 移动端生产构建使用 [NativeOnnxSession] (Dart FFI)。
class DesktopOnnxSession implements OnnxSession {
  DesktopOnnxSession({this.pythonExecutable = 'python'});

  final String pythonExecutable;
  Process? _process;
  StreamIterator<String>? _stdoutLines;
  StreamSubscription<String>? _stderrSub;
  Directory? _ipcDir;
  int _reqSeq = 0;
  bool _loaded = false;
  String _activeProvider = 'CPUExecutionProvider';
  final StringBuffer _stderrLog = StringBuffer();

  @override
  String get backendName => 'Desktop ONNX Runtime ($_activeProvider)';

  @override
  bool get isLoaded => _loaded && _process != null;

  static const String _workerScript = r'''
import sys, json, os
import numpy as np
import onnxruntime as ort

ort.set_default_logger_severity(3)
model_path = sys.argv[1]
pref = sys.argv[2]
avail = ort.get_available_providers()
if pref in ("gpuOrNpu", "auto") and "CUDAExecutionProvider" in avail:
    providers = ["CUDAExecutionProvider", "CPUExecutionProvider"]
else:
    providers = ["CPUExecutionProvider"]

sess = ort.InferenceSession(model_path, providers=providers)
sys.stdout.write(json.dumps({"ready": True, "provider": sess.get_providers()[0]}) + "\n")
sys.stdout.flush()

while True:
    line = sys.stdin.readline()
    if not line:
        break
    line = line.strip()
    if not line:
        continue
    req = json.loads(line)
    if req.get("cmd") == "exit":
        break
    feed = {}
    for name, info in req["inputs"].items():
        arr = np.fromfile(info["path"], dtype=np.float32).reshape(info["shape"])
        feed[name] = arr
    out_names = [o.name for o in sess.get_outputs()]
    outs = sess.run(out_names, feed)
    out_dir = req["outDir"]
    seq = req["seq"]
    resp = {"outputs": {}}
    for idx, (name, arr) in enumerate(zip(out_names, outs)):
        arr_f32 = np.ascontiguousarray(arr, dtype=np.float32)
        out_path = os.path.join(out_dir, f"out_{seq}_{idx}.bin")
        arr_f32.tofile(out_path)
        resp["outputs"][name] = {
            "shape": list(arr_f32.shape),
            "path": out_path,
        }
    sys.stdout.write(json.dumps(resp) + "\n")
    sys.stdout.flush()
''';

  @override
  Future<void> loadModel(
    String modelPath, {
    ExecutionProviderPreference provider = ExecutionProviderPreference.auto,
  }) async {
    await dispose();
    _stderrLog.clear();
    _ipcDir = await Directory.systemTemp.createTemp('gb_ort_ipc_');
    _process = await Process.start(
      pythonExecutable,
      ['-u', '-c', _workerScript, modelPath, provider.name],
    );
    _stderrSub = _process!.stderr.transform(utf8.decoder).listen(
          _stderrLog.write,
        );

    final lineStream = _process!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    _stdoutLines = StreamIterator<String>(lineStream);

    if (await _stdoutLines!.moveNext()) {
      final initJson =
          jsonDecode(_stdoutLines!.current) as Map<String, dynamic>;
      if (initJson['ready'] == true) {
        _activeProvider = (initJson['provider'] as String?) ?? 'CPU';
        _loaded = true;
        return;
      }
    }
    throw StateError('Failed to start DesktopOnnxSession: $_stderrLog');
  }

  @override
  Future<Map<String, TensorData>> run(Map<String, TensorData> inputs) async {
    if (!isLoaded || _ipcDir == null) {
      throw StateError('DesktopOnnxSession is not loaded');
    }

    final seq = ++_reqSeq;
    final encodedInputs = <String, dynamic>{};
    final createdFiles = <File>[];

    var idx = 0;
    for (final entry in inputs.entries) {
      final inPath = p.join(_ipcDir!.path, 'in_${seq}_${idx++}.bin');
      final inFile = File(inPath);
      final bytes = entry.value.floatData.buffer.asUint8List(
        entry.value.floatData.offsetInBytes,
        entry.value.floatData.lengthInBytes,
      );
      await inFile.writeAsBytes(bytes, flush: true);
      createdFiles.add(inFile);
      encodedInputs[entry.key] = {
        'shape': entry.value.shape,
        'path': inPath,
      };
    }

    _process!.stdin.writeln(jsonEncode({
      'seq': seq,
      'outDir': _ipcDir!.path,
      'inputs': encodedInputs,
    }));
    await _process!.stdin.flush();

    if (!await _stdoutLines!.moveNext()) {
      throw StateError(
        'DesktopOnnxSession worker terminated unexpectedly: $_stderrLog',
      );
    }

    final resp = jsonDecode(_stdoutLines!.current) as Map<String, dynamic>;
    final rawOuts = resp['outputs'] as Map<String, dynamic>;
    final result = <String, TensorData>{};

    for (final entry in rawOuts.entries) {
      final item = entry.value as Map<String, dynamic>;
      final shape = (item['shape'] as List<dynamic>)
          .map((e) => (e as num).toInt())
          .toList();
      final outFile = File(item['path'] as String);
      final bytes = await outFile.readAsBytes();
      createdFiles.add(outFile);

      final floats = bytes.buffer.asFloat32List(
        bytes.offsetInBytes,
        bytes.lengthInBytes ~/ 4,
      );
      result[entry.key] = TensorData(
        name: entry.key,
        shape: shape,
        floatData: Float32List.fromList(floats),
      );
    }

    for (final f in createdFiles) {
      try {
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
    return result;
  }

  @override
  Future<void> dispose() async {
    _loaded = false;
    try {
      _process?.stdin.writeln('{"cmd":"exit"}');
      await _process?.stdin.flush();
    } catch (_) {}
    await _stdoutLines?.cancel();
    _stdoutLines = null;
    await _stderrSub?.cancel();
    _stderrSub = null;
    _process?.kill();
    _process = null;
    if (_ipcDir != null && _ipcDir!.existsSync()) {
      try {
        await _ipcDir!.delete(recursive: true);
      } catch (_) {}
    }
    _ipcDir = null;
  }
}

/// 工厂方法：
/// - Android 使用原生 `onnxruntime-android` ([AndroidOnnxSession])
/// - iOS 使用 C++ FFI ([NativeOnnxSession])
/// - 桌面端优先尝试 Native 否则回退 [DesktopOnnxSession]
OnnxSession createDefaultOnnxSession({
  String defaultOutputName = 'output0',
  int? intraOpThreads,
}) {
  if (Platform.isAndroid) {
    return AndroidOnnxSession(intraOpThreads: intraOpThreads);
  }
  if (Platform.isIOS) {
    return NativeOnnxSession(defaultOutputName: defaultOutputName);
  }
  if (NativeOnnxSession.tryOpenLibrary() != null) {
    return NativeOnnxSession(defaultOutputName: defaultOutputName);
  }
  return DesktopOnnxSession();
}
