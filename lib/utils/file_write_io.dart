import 'dart:io';

Future<void> writeFileBytes(String path, List<int> bytes) =>
    File(path).writeAsBytes(bytes, flush: true);
