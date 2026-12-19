import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'file_write_stub.dart' if (dart.library.io) 'file_write_io.dart';

bool get _isDesktop =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux);

/// Asks where to save [bytes] and returns the chosen path, or null if the
/// user cancelled. Phones and the web save through the picker; on desktop the
/// picker only returns a path, so the bytes are written to it here. Writing
/// the same bytes again is harmless if the picker already did.
Future<String?> saveBytesWithPicker({
  required String dialogTitle,
  required String fileName,
  required List<int> bytes,
  List<String>? allowedExtensions,
}) async {
  final data = Uint8List.fromList(bytes);
  final path = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    type: allowedExtensions == null ? FileType.any : FileType.custom,
    allowedExtensions: allowedExtensions,
    bytes: data,
  );
  if (path != null && _isDesktop) await writeFileBytes(path, data);
  return path;
}
