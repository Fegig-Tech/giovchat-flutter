/// The system photo picker and document picker for the Giov chat, ready to pass as
/// `GiovChat(attachmentPicker: ...)`.
///
/// ```dart
/// GiovChat(tenantKey: '...', attachmentPicker: giovSystemPicker(context))
/// ```
///
/// It uses the `image_picker` plugin (photos, through the system photo picker) and the `file_picker`
/// plugin (documents). Flutter has no picker of its own, so plugins are the only way to reach these
/// system screens; they live in this add-on so the core `giovchat` package has no plugin
/// dependencies. The chat checks the files against the agent's policy (type, size, count) and says
/// what it refused; this layer only offers the right source and describes what came back. See the
/// README for the iOS and Android setup the plugins need.
library;

import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
// Flutter 3.47 deprecates this import (Material moves to its own package); the SDK still supports Flutter 3.22.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:giovchat/giovchat.dart';
import 'package:image_picker/image_picker.dart';

/// The file extensions of every MIME type the visitor upload accepts.
const giovAttachmentExtensions = <String, List<String>>{
  'image/jpeg': ['jpg', 'jpeg'],
  'image/png': ['png'],
  'image/gif': ['gif'],
  'image/webp': ['webp'],
  'application/pdf': ['pdf'],
  'text/plain': ['txt'],
  'text/csv': ['csv'],
  'application/msword': ['doc'],
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': [
    'docx'
  ],
  'application/vnd.ms-excel': ['xls'],
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': ['xlsx'],
  'application/vnd.ms-powerpoint': ['ppt'],
  'application/vnd.openxmlformats-officedocument.presentationml.presentation': [
    'pptx'
  ],
  'audio/mpeg': ['mp3'],
  'audio/mp4': ['m4a'],
  'audio/ogg': ['ogg'],
  'audio/webm': ['webm'],
  'audio/wav': ['wav'],
};

/// The extensions the document picker should offer for [mimeTypes].
List<String> giovExtensionsFor(List<String> mimeTypes) => [
      for (final type in mimeTypes)
        ...?giovAttachmentExtensions[type.toLowerCase()]
    ];

/// The MIME type of [fileName] from its extension, or an empty string when unknown (the policy check
/// then refuses the file with the usual message).
String giovMimeTypeFor(String fileName) {
  final match = RegExp(r'\.([A-Za-z0-9]+)$').firstMatch(fileName);
  final extension = match?.group(1)?.toLowerCase();
  if (extension == null) return '';
  for (final entry in giovAttachmentExtensions.entries) {
    if (entry.value.contains(extension)) return entry.key;
  }
  return '';
}

/// Which sources the attach button offers for the allowed types.
class GiovPickerKinds {
  const GiovPickerKinds(
      {required this.photos, required this.files, required this.photosOnly});

  /// An image type is allowed: the photo library fits.
  final bool photos;

  /// Anything is allowed: the document picker fits.
  final bool files;

  /// Only images are allowed: go straight to the photo library.
  final bool photosOnly;
}

GiovPickerKinds giovPickerKinds(List<String> allowedTypes) {
  final photos = allowedTypes.any((type) => type.startsWith('image/'));
  return GiovPickerKinds(
    photos: photos,
    files: allowedTypes.isNotEmpty,
    photosOnly:
        photos && allowedTypes.every((type) => type.startsWith('image/')),
  );
}

enum GiovPickSource { photos, files }

/// Reaches the platform pickers. Replaceable so the choice logic can be tested without a device.
abstract class GiovPickerDriver {
  const GiovPickerDriver();

  /// The photo library; an empty list when the visitor cancels.
  Future<List<GiovPickedFile>> pickPhotos(int maxFiles);

  /// The document picker for [extensions]; an empty list when the visitor cancels.
  Future<List<GiovPickedFile>> pickFiles(List<String> extensions, int maxFiles);
}

/// The real pickers.
class GiovPluginPickerDriver extends GiovPickerDriver {
  const GiovPluginPickerDriver();

  @override
  Future<List<GiovPickedFile>> pickPhotos(int maxFiles) async {
    final picker = ImagePicker();
    // pickMultiImage needs a limit of at least 2; quality 85 also turns HEIC into JPEG.
    final images = maxFiles < 2
        ? [
            if (await picker.pickImage(
                    source: ImageSource.gallery, imageQuality: 85)
                case final image?)
              image
          ]
        : await picker.pickMultiImage(limit: maxFiles, imageQuality: 85);
    return [
      for (final image in images)
        GiovPickedFile.stream(
          name: image.name,
          mimeType: giovMimeTypeFor(image.name).isNotEmpty
              ? giovMimeTypeFor(image.name)
              : (image.mimeType ?? ''),
          size: await image.length(),
          openRead: () => image.openRead(),
        ),
    ];
  }

  @override
  Future<List<GiovPickedFile>> pickFiles(
      List<String> extensions, int maxFiles) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: extensions,
      allowMultiple: maxFiles > 1,
      // On the web there is no path: the bytes are kept, so a retry can read them again.
      withData: kIsWeb,
    );
    if (result == null) return const [];
    return [
      for (final file in result.files)
        if (giovFileFromPlatform(
                name: file.name,
                size: file.size,
                path: kIsWeb ? null : file.path,
                bytes: file.bytes)
            case final picked?)
          picked,
    ];
  }
}

/// A [GiovPickedFile] for a file the document picker returned, or null when it cannot be read.
///
/// The upload opens the file once per attempt and again for a retry (after a 401, or when the visitor
/// sends again), so the file must be readable more than once: a path is opened afresh each time and
/// bytes are replayed. A picker's `readStream` is single-listen and would fail the second time, so it
/// is never used.
GiovPickedFile? giovFileFromPlatform({
  required String name,
  required int size,
  String? path,
  List<int>? bytes,
}) {
  final type = giovMimeTypeFor(name);
  if (path != null) {
    return GiovPickedFile.stream(
        name: name,
        mimeType: type,
        size: size,
        openRead: () => File(path).openRead());
  }
  if (bytes != null) {
    return GiovPickedFile.bytes(
        name: name, mimeType: type, bytes: Uint8List.fromList(bytes));
  }
  return null;
}

/// Asks which source to use when photos and other files both fit; null when the visitor dismisses it.
typedef GiovSourceChooser = Future<GiovPickSource?> Function();

/// The picker behind [giovSystemPicker]: images only open the photo library, other types open the
/// document picker, a mix asks with [choose].
Future<List<GiovPickedFile>> giovPickAttachments(
  GiovPickerRequest request, {
  required GiovSourceChooser choose,
  GiovPickerDriver driver = const GiovPluginPickerDriver(),
}) async {
  final kinds = giovPickerKinds(request.allowedTypes);
  final GiovPickSource? source;
  if (kinds.photosOnly) {
    source = GiovPickSource.photos;
  } else if (kinds.photos && kinds.files) {
    source = await choose();
  } else if (kinds.files) {
    source = GiovPickSource.files;
  } else {
    source = null;
  }
  if (source == null) return const [];
  final room = math.max(1, request.maxFiles);
  final picked = source == GiovPickSource.photos
      ? await driver.pickPhotos(room)
      : await driver.pickFiles(giovExtensionsFor(request.allowedTypes), room);
  // Not cut to `room`: the chat says "up to N files" when a pick holds too many.
  return picked;
}

/// The ready picker for `GiovChat(attachmentPicker: ...)`. [context] shows the small sheet that asks
/// "Image or Attachment" when both are allowed; [strings] names its two rows (default: the device
/// language, pass `resolveGiovStrings(locale: ...)` to match the chat's `locale`).
GiovAttachmentPicker giovSystemPicker(BuildContext context,
    {GiovChatStrings? strings,
    GiovPickerDriver driver = const GiovPluginPickerDriver()}) {
  return (request) => giovPickAttachments(request, driver: driver, choose: () {
        if (!context.mounted) return Future.value();
        final labels = strings ?? resolveGiovStrings();
        return showModalBottomSheet<GiovPickSource>(
          context: context,
          builder: (sheet) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  key: const ValueKey('giov-pick-photos'),
                  leading: const Icon(Icons.photo_library_outlined),
                  title: Text(labels.image),
                  onTap: () => Navigator.of(sheet).pop(GiovPickSource.photos),
                ),
                ListTile(
                  key: const ValueKey('giov-pick-files'),
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: Text(labels.attachment),
                  onTap: () => Navigator.of(sheet).pop(GiovPickSource.files),
                ),
              ],
            ),
          ),
        );
      });
}
