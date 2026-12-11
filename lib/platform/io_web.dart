import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// Web 端最小 io 兼容层：内存文件表 + 空进程。
/// 仅用于在浏览器中调试 UI/路由；原生文件、ffmpeg、ONNX Runtime 能力不可用。
const Encoding systemEncoding = utf8;

class Platform {
  static const bool isAndroid = false;
  static const bool isIOS = false;
  static const bool isWindows = false;
  static const bool isLinux = false;
  static const bool isMacOS = false;
  static const bool isWeb = true;
  static const String pathSeparator = '/';
  static const String lineSeparator = '\n';
  static const String localeName = 'en_US';
  static const String operatingSystem = 'web';
  static const String version = 'web';
  static bool get isFuchsia => false;
}

class _MemoryFiles {
  static final Map<String, Uint8List> files = <String, Uint8List>{};
  static final Set<String> dirs = <String>{'/', '.'};

  static void ensureParent(String path) {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    if (i <= 0) return;
    final parent = path.substring(0, i);
    dirs.add(parent);
    ensureParent(parent);
  }
}

String _dirName(String path) {
  final match = RegExp(r'[\\/]').allMatches(path).lastOrNull;
  if (match == null) return '.';
  if (match.start == 0) return '/';
  return path.substring(0, match.start);
}

String _baseName(String path) {
  final match = RegExp(r'[\\/]').allMatches(path).lastOrNull;
  return match == null ? path : path.substring(match.end);
}

enum FileMode { read, write, append, writeOnly, appendOnly }

class FileSystemEntity {
  const FileSystemEntity(this.path);
  final String path;
  bool existsSync() => false;
}

class File extends FileSystemEntity {
  File(super.path);

  @override
  bool existsSync() => _MemoryFiles.files.containsKey(path);

  Future<bool> exists() async => existsSync();

  Directory get parent => Directory(_dirName(path));

  String get basename => _baseName(path);

  int lengthSync() => _MemoryFiles.files[path]?.length ?? 0;

  Future<int> length() async => lengthSync();

  DateTime lastModifiedSync() => DateTime.fromMillisecondsSinceEpoch(0);

  Future<DateTime> lastModified() async => lastModifiedSync();

  Future<File> writeAsString(
    String contents, {
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    return writeAsBytes(encoding.encode(contents), flush: flush);
  }

  void writeAsStringSync(
    String contents, {
    Encoding encoding = utf8,
    bool flush = false,
  }) {
    _MemoryFiles.ensureParent(path);
    _MemoryFiles.files[path] = Uint8List.fromList(encoding.encode(contents));
  }

  Future<File> writeAsBytes(List<int> bytes, {bool flush = false}) async {
    _MemoryFiles.ensureParent(path);
    _MemoryFiles.files[path] = Uint8List.fromList(bytes);
    return this;
  }

  void writeAsBytesSync(List<int> bytes, {bool flush = false}) {
    _MemoryFiles.ensureParent(path);
    _MemoryFiles.files[path] = Uint8List.fromList(bytes);
  }

  Future<String> readAsString({Encoding encoding = utf8}) async {
    return encoding.decode(_MemoryFiles.files[path] ?? const <int>[]);
  }

  String readAsStringSync({Encoding encoding = utf8}) {
    return encoding.decode(_MemoryFiles.files[path] ?? const <int>[]);
  }

  Future<List<String>> readAsLines({Encoding encoding = utf8}) async {
    return LineSplitter.split(await readAsString(encoding: encoding)).toList();
  }

  Future<Uint8List> readAsBytes() async {
    return Uint8List.fromList(_MemoryFiles.files[path] ?? const <int>[]);
  }

  Uint8List readAsBytesSync() {
    return Uint8List.fromList(_MemoryFiles.files[path] ?? const <int>[]);
  }

  Stream<List<int>> openRead([int? start, int? end]) async* {
    final bytes = _MemoryFiles.files[path] ?? Uint8List(0);
    final from = (start ?? 0).clamp(0, bytes.length);
    final to = (end ?? bytes.length).clamp(from, bytes.length);
    yield Uint8List.sublistView(bytes, from, to);
  }

  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    return RandomAccessFile._(path);
  }

  IOSink openWrite({
    Encoding encoding = utf8,
    FileMode mode = FileMode.write,
  }) {
    return _WebIOSink(path, encoding, mode);
  }

  Future<File> create({bool recursive = false}) async {
    _MemoryFiles.ensureParent(path);
    _MemoryFiles.files.putIfAbsent(path, () => Uint8List(0));
    return this;
  }

  void createSync({bool recursive = false}) {
    _MemoryFiles.ensureParent(path);
    _MemoryFiles.files.putIfAbsent(path, () => Uint8List(0));
  }

  Future<File> rename(String newPath) async {
    final bytes = _MemoryFiles.files.remove(path);
    if (bytes != null) {
      _MemoryFiles.ensureParent(newPath);
      _MemoryFiles.files[newPath] = bytes;
    }
    return File(newPath);
  }

  Future<void> delete() async {
    _MemoryFiles.files.remove(path);
  }

  void deleteSync() {
    _MemoryFiles.files.remove(path);
  }
}

class Directory extends FileSystemEntity {
  Directory(super.path);

  @override
  bool existsSync() =>
      _MemoryFiles.dirs.contains(path) ||
      _MemoryFiles.files.keys.any((k) => k.startsWith('$path/'));

  Future<bool> exists() async => existsSync();

  static Directory get current => Directory('.');
  static Directory get systemTemp => Directory('/tmp');

  Future<Directory> create({bool recursive = false}) async {
    _MemoryFiles.dirs.add(path);
    if (recursive) _MemoryFiles.ensureParent(path);
    return this;
  }

  void createSync({bool recursive = false}) {
    _MemoryFiles.dirs.add(path);
    if (recursive) _MemoryFiles.ensureParent(path);
  }

  Future<Directory> createTemp([String? prefix]) async {
    final name = '${prefix ?? 'tmp'}_${DateTime.now().microsecondsSinceEpoch}';
    final dir = Directory('${systemTemp.path}/$name');
    await dir.create(recursive: true);
    return dir;
  }

  Future<List<FileSystemEntity>> list({bool recursive = false}) async =>
      listSync(recursive: recursive);

  List<FileSystemEntity> listSync({bool recursive = false}) {
    final out = <FileSystemEntity>[];
    for (final key in _MemoryFiles.files.keys) {
      if (key.startsWith('$path/')) out.add(File(key));
    }
    for (final key in _MemoryFiles.dirs) {
      if (key != path && key.startsWith('$path/')) out.add(Directory(key));
    }
    return out;
  }

  Future<void> delete({bool recursive = false}) async {
    _MemoryFiles.dirs.remove(path);
    if (recursive) {
      _MemoryFiles.files.removeWhere((k, _) => k.startsWith('$path/'));
      _MemoryFiles.dirs.removeWhere((k) => k.startsWith('$path/'));
    }
  }
}

class RandomAccessFile {
  RandomAccessFile._(this.path);

  final String path;
  int _position = 0;

  Future<int> setPosition(int position) async {
    _position = position;
    return position;
  }

  Future<Uint8List> read(int count) async {
    final bytes = _MemoryFiles.files[path] ?? Uint8List(0);
    final start = _position.clamp(0, bytes.length);
    final end = (start + count).clamp(start, bytes.length);
    _position = end;
    return Uint8List.sublistView(bytes, start, end);
  }

  Future<void> close() async {}
}

abstract class IOSink {
  Encoding get encoding;
  void add(List<int> data);
  void addError(Object error, [StackTrace? stackTrace]);
  Future<void> addStream(Stream<List<int>> stream);
  void write(Object? obj);
  void writeAll(Iterable objects, [String separator = '']);
  void writeln([Object? obj = '']);
  void writeCharCode(int charCode);
  Future<void> flush();
  Future<void> close();
  Future<void> get done;
}

class _WebIOSink implements IOSink {
  _WebIOSink(this._path, this._encoding, this._mode) {
    if (_mode != FileMode.append && _mode != FileMode.appendOnly) {
      _buffer.clear();
    }
  }

  final String _path;
  final Encoding _encoding;
  final FileMode _mode;
  final BytesBuilder _buffer = BytesBuilder(copy: false);

  @override
  Encoding get encoding => _encoding;

  @override
  void add(List<int> data) {
    _buffer.add(data);
    _persist();
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      add(chunk);
    }
  }

  @override
  void write(Object? obj) => add(_encoding.encode('$obj'));

  @override
  void writeAll(Iterable objects, [String separator = '']) {
    write(objects.join(separator));
  }

  @override
  void writeln([Object? obj = '']) {
    write('$obj\n');
  }

  @override
  void writeCharCode(int charCode) => add(_encoding.encode(String.fromCharCode(charCode)));

  @override
  Future<void> get done => Future<void>.value();

  @override
  Future<void> flush() async {
    _persist();
  }

  @override
  Future<void> close() async {
    _persist();
  }

  void _persist() {
    _MemoryFiles.ensureParent(_path);
    _MemoryFiles.files[_path] = _buffer.takeBytes();
  }
}

enum ProcessSignal {
  sigterm,
  sigkill,
  sigint,
  sighup,
  sigusr1,
  sigusr2,
}

class ProcessResult {
  const ProcessResult(this.pid, this.exitCode, this.stdout, this.stderr);

  final int pid;
  final int exitCode;
  final dynamic stdout;
  final dynamic stderr;
}

class Process {
  Process._();

  IOSink get stdin => _WebIOSink('/dev/null', utf8, FileMode.write);

  static Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    bool includeParentEnvironment = true,
    String? workingDirectory,
    Encoding? stdoutEncoding = systemEncoding,
    Encoding? stderrEncoding = systemEncoding,
  }) async {
    final out = stdoutEncoding == null
        ? const <int>[]
        : stdoutEncoding.encode('');
    final err = stderrEncoding == null
        ? const <int>[]
        : stderrEncoding.encode('');
    return ProcessResult(0, 1, out, err);
  }

  static Future<Process> start(
    String executable,
    List<String> arguments, {
    bool includeParentEnvironment = true,
    String? workingDirectory,
    Encoding stdoutEncoding = systemEncoding,
    Encoding stderrEncoding = systemEncoding,
  }) async {
    return Process._();
  }

  Stream<List<int>> get stdout => const Stream<List<int>>.empty();
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();
  Future<int> get exitCode => Future<int>.value(0);
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}
