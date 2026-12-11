import 'dart:ffi' as ffi;
import '../../platform/io.dart';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../domain/interfaces/onnx_session.dart';

typedef _OrtIsAvailableNative = ffi.Int32 Function();
typedef _OrtIsAvailableDart = int Function();

typedef _OrtCreateSessionNative = ffi.Int64 Function(
    ffi.Pointer<Utf8>, ffi.Int32);
typedef _OrtCreateSessionDart = int Function(ffi.Pointer<Utf8>, int);

typedef _OrtRunSingleNative = ffi.Int32 Function(
  ffi.Int64,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Float>,
  ffi.Pointer<ffi.Int64>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Float>,
  ffi.Int32,
  ffi.Pointer<ffi.Int64>,
  ffi.Pointer<ffi.Int32>,
);
typedef _OrtRunSingleDart = int Function(
  int,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Float>,
  ffi.Pointer<ffi.Int64>,
  int,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Float>,
  int,
  ffi.Pointer<ffi.Int64>,
  ffi.Pointer<ffi.Int32>,
);

typedef _OrtReleaseSessionNative = ffi.Void Function(ffi.Int64);
typedef _OrtReleaseSessionDart = void Function(int);

/// 通过 Dart FFI 调用跨平台 C++ 底座（libbadminton_native.so / .framework / .dll）
/// 执行移动端 ONNX Runtime 推理。
class NativeOnnxSession implements OnnxSession {
  NativeOnnxSession({this.defaultOutputName = 'output0'});

  final String defaultOutputName;

  ffi.DynamicLibrary? _lib;
  int? _sessionHandle;
  bool _loaded = false;

  _OrtIsAvailableDart? _isAvailable;
  _OrtCreateSessionDart? _createSession;
  _OrtRunSingleDart? _runSingle;
  _OrtReleaseSessionDart? _releaseSession;

  @override
  String get backendName => 'ONNX Runtime Mobile (FFI)';

  @override
  bool get isLoaded => _loaded && _sessionHandle != null;

  static ffi.DynamicLibrary? tryOpenLibrary() {
    try {
      if (Platform.isAndroid || Platform.isLinux) {
        return ffi.DynamicLibrary.open('libbadminton_native.so');
      } else if (Platform.isIOS || Platform.isMacOS) {
        return ffi.DynamicLibrary.process();
      } else if (Platform.isWindows) {
        return ffi.DynamicLibrary.open('badminton_native.dll');
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  void _bindSymbols() {
    _lib ??= tryOpenLibrary();
    final lib = _lib;
    if (lib == null) {
      throw StateError(
        'Native library badminton_native not found. '
        'Build native/CMakeLists.txt with ONNX Runtime Mobile SDK for this target.',
      );
    }

    _isAvailable = lib.lookupFunction<_OrtIsAvailableNative, _OrtIsAvailableDart>(
      'gb_ort_is_available',
    );
    _createSession =
        lib.lookupFunction<_OrtCreateSessionNative, _OrtCreateSessionDart>(
      'gb_ort_create_session',
    );
    _runSingle = lib.lookupFunction<_OrtRunSingleNative, _OrtRunSingleDart>(
      'gb_ort_run_single',
    );
    _releaseSession =
        lib.lookupFunction<_OrtReleaseSessionNative, _OrtReleaseSessionDart>(
      'gb_ort_release_session',
    );
  }

  @override
  Future<void> loadModel(
    String modelPath, {
    ExecutionProviderPreference provider = ExecutionProviderPreference.auto,
  }) async {
    _bindSymbols();
    if (_isAvailable!() != 1) {
      throw StateError(
        'badminton_native was built without GOOD_BADMINTON_HAS_ORT=1.',
      );
    }

    final pathPtr = modelPath.toNativeUtf8();
    try {
      final handle = _createSession!(pathPtr, provider.index);
      if (handle <= 0) {
        throw StateError('Failed to create ORT session (code=$handle) for $modelPath');
      }
      _sessionHandle = handle;
      _loaded = true;
    } finally {
      malloc.free(pathPtr);
    }
  }

  @override
  Future<Map<String, TensorData>> run(Map<String, TensorData> inputs) async {
    if (!isLoaded || inputs.isEmpty) {
      throw StateError('NativeOnnxSession is not loaded or inputs are empty');
    }

    final entry = inputs.entries.first;
    final inNamePtr = entry.key.toNativeUtf8();
    final outNamePtr = defaultOutputName.toNativeUtf8();
    final inTensor = entry.value;

    final inDataPtr = calloc<ffi.Float>(inTensor.floatData.length);
    final inShapePtr = calloc<ffi.Int64>(inTensor.shape.length);
    const outCapacity = 1 * 56 * 8400 + 4096;
    final outDataPtr = calloc<ffi.Float>(outCapacity);
    final outShapePtr = calloc<ffi.Int64>(8);
    final outRankPtr = calloc<ffi.Int32>(1);

    try {
      inDataPtr.asTypedList(inTensor.floatData.length).setAll(0, inTensor.floatData);
      for (var i = 0; i < inTensor.shape.length; i++) {
        inShapePtr[i] = inTensor.shape[i];
      }

      final written = _runSingle!(
        _sessionHandle!,
        inNamePtr,
        inDataPtr,
        inShapePtr,
        inTensor.shape.length,
        outNamePtr,
        outDataPtr,
        outCapacity,
        outShapePtr,
        outRankPtr,
      );

      if (written < 0) {
        throw StateError('Native ORT inference failed with error code $written');
      }

      final rank = outRankPtr.value;
      final outShape = List<int>.generate(rank, (i) => outShapePtr[i]);
      final outCopy = Float32List.fromList(outDataPtr.asTypedList(written));

      return {
        defaultOutputName: TensorData(
          name: defaultOutputName,
          shape: outShape,
          floatData: outCopy,
        ),
      };
    } finally {
      malloc.free(inNamePtr);
      malloc.free(outNamePtr);
      calloc.free(inDataPtr);
      calloc.free(inShapePtr);
      calloc.free(outDataPtr);
      calloc.free(outShapePtr);
      calloc.free(outRankPtr);
    }
  }

  @override
  Future<void> dispose() async {
    if (_sessionHandle != null && _releaseSession != null) {
      _releaseSession!(_sessionHandle!);
    }
    _sessionHandle = null;
    _loaded = false;
  }
}
