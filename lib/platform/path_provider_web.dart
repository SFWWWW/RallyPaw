import 'io.dart' as io;

/// Web 端使用内存目录占位，避免 path_provider 的平台通道不可用。
Future<io.Directory> getApplicationSupportDirectory() async =>
    io.Directory('/web_storage');

Future<io.Directory> getTemporaryDirectory() async => io.Directory('/tmp');

Future<io.Directory> getApplicationDocumentsDirectory() async =>
    io.Directory('/web_storage/documents');

Future<io.Directory> getApplicationCacheDirectory() async =>
    io.Directory('/tmp/cache');
