import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Flutter 3.47 deprecates this import (Material moves to its own package); the SDK still supports Flutter 3.22.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:giovchat/giovchat.dart';
import 'package:giovchat_pickers/giovchat_pickers.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Driver extends GiovPickerDriver {
  _Driver(this.result);

  final List<GiovPickedFile> result;
  int? photosFor;
  List<String>? filesFor;
  int? filesMax;

  @override
  Future<List<GiovPickedFile>> pickPhotos(int maxFiles) async {
    photosFor = maxFiles;
    return result;
  }

  @override
  Future<List<GiovPickedFile>> pickFiles(
      List<String> extensions, int maxFiles) async {
    filesFor = extensions;
    filesMax = maxFiles;
    return result;
  }
}

GiovPickedFile _file(String name, String type, [int size = 3]) =>
    GiovPickedFile.bytes(name: name, mimeType: type, bytes: Uint8List(size));

GiovPickerRequest _request(List<String> types, [int max = 5]) =>
    GiovPickerRequest(allowedTypes: types, maxFiles: max, maxSizeMb: 10);

/// A socket that opens at once and never says anything.
class _QuietSocket implements GiovSocket {
  _QuietSocket() {
    scheduleMicrotask(() => onOpen?.call());
  }

  @override
  void Function()? onOpen;
  @override
  void Function(String data)? onMessage;
  @override
  void Function(Object error)? onError;
  @override
  void Function(int? code, String? reason)? onClose;
  @override
  bool get isOpen => true;
  @override
  void send(String frame) {}
  @override
  void close([int? code, String? reason]) {}
}

void main() {
  test('photos fit when an image type is allowed, files for anything', () {
    var kinds = giovPickerKinds(['image/png', 'image/jpeg']);
    expect([kinds.photos, kinds.files, kinds.photosOnly], [true, true, true]);
    kinds = giovPickerKinds(['image/png', 'application/pdf']);
    expect([kinds.photos, kinds.files, kinds.photosOnly], [true, true, false]);
    kinds = giovPickerKinds(['application/pdf']);
    expect([kinds.photos, kinds.files, kinds.photosOnly], [false, true, false]);
    kinds = giovPickerKinds([]);
    expect(
        [kinds.photos, kinds.files, kinds.photosOnly], [false, false, false]);
  });

  test(
      'extensions and MIME types map both ways, audio/webm as the server names it',
      () {
    expect(giovExtensionsFor(['image/jpeg', 'application/pdf', 'x/unknown']),
        ['jpg', 'jpeg', 'pdf']);
    expect(giovExtensionsFor(['audio/webm']), ['webm']);
    expect(giovMimeTypeFor('clip.webm'), 'audio/webm');
    expect(giovMimeTypeFor('Scan.JPEG'), 'image/jpeg');
    expect(giovMimeTypeFor('report.pdf'), 'application/pdf');
    expect(giovMimeTypeFor('setup.exe'), '',
        reason: 'unknown stays empty and the policy refuses it');
    expect(giovMimeTypeFor('noextension'), '');
  });

  test('images only go straight to the photo library; the result is not cut',
      () async {
    final driver =
        _Driver([_file('a.png', 'image/png'), _file('b.png', 'image/png')]);
    final picked = await giovPickAttachments(
        _request(['image/png', 'image/jpeg'], 1),
        choose: () async => fail('no menu for images only'),
        driver: driver);
    expect(driver.photosFor, 1);
    expect(picked, hasLength(2),
        reason: 'the chat tells the visitor "up to N files"');
    final check = GiovChatController(tenantKey: 't');
    addTearDown(check.dispose);
    expect(check.checkFiles(picked).accepted, hasLength(2));
    final many = check
        .checkFiles([for (var i = 0; i < 6; i++) _file('$i.png', 'image/png')]);
    expect(many.problems.single, isA<TooManyAttachments>());
  });

  test('a mix asks; dismissing the menu picks nothing', () async {
    final driver = _Driver([_file('a.pdf', 'application/pdf')]);
    final types = ['image/png', 'application/pdf'];
    expect(
        await giovPickAttachments(_request(types),
            choose: () async => null, driver: driver),
        isEmpty);
    expect(driver.photosFor, isNull);
    expect(driver.filesFor, isNull);
    final files = await giovPickAttachments(_request(types),
        choose: () async => GiovPickSource.files, driver: driver);
    expect(files.single.name, 'a.pdf');
    expect(driver.filesFor, ['png', 'pdf']);
    await giovPickAttachments(_request(types),
        choose: () async => GiovPickSource.photos, driver: driver);
    expect(driver.photosFor, 5);
  });

  test('documents only open the document picker with their extensions',
      () async {
    final driver = _Driver([]);
    await giovPickAttachments(_request(['application/pdf', 'text/csv'], 3),
        choose: () async => fail('no menu'), driver: driver);
    expect(driver.filesFor, ['pdf', 'csv']);
    expect(driver.filesMax, 3);
  });

  test('a policy with no types opens nothing', () async {
    final driver = _Driver([_file('a.png', 'image/png')]);
    expect(
        await giovPickAttachments(_request([]),
            choose: () async => null, driver: driver),
        isEmpty);
    expect(driver.photosFor, isNull);
  });

  test(
      'what the picker returns is checked against the policy: type, size and count',
      () {
    final controller = GiovChatController(tenantKey: 't');
    addTearDown(controller.dispose);
    final result = controller.checkFiles([
      _file('big.jpg', 'image/jpeg', 11 * 1024 * 1024),
      _file('setup.exe', ''),
      for (var i = 0; i < 5; i++) _file('$i.jpg', 'image/jpeg'),
    ], alreadyAttached: 1);
    expect(result.accepted, hasLength(4));
    expect(result.problems.map((p) => p.runtimeType.toString()), [
      'AttachmentTooLarge',
      'AttachmentTypeNotAllowed',
      'TooManyAttachments'
    ]);
  });

  test('a document is read again from its path, so a retry and a re-Send work',
      () async {
    final dir = await Directory.systemTemp.createTemp('giovchat_pickers');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/note.txt';
    File(path).writeAsStringSync('hello');
    final picked = giovFileFromPlatform(name: 'note.txt', size: 5, path: path)!;
    expect(picked.mimeType, 'text/plain');
    for (var i = 0; i < 3; i++) {
      final bytes = await picked.openRead().expand((chunk) => chunk).toList();
      expect(utf8.decode(bytes), 'hello', reason: 'read number ${i + 1}');
    }
    final web =
        giovFileFromPlatform(name: 'a.pdf', size: 2, bytes: const [1, 2]);
    expect(web!.mimeType, 'application/pdf');
    expect(await web.openRead().expand((chunk) => chunk).toList(), [1, 2]);
    expect(await web.openRead().expand((chunk) => chunk).toList(), [1, 2]);
    expect(giovFileFromPlatform(name: 'x.pdf', size: 1), isNull,
        reason: 'neither a path nor bytes: nothing to upload');
  });

  test('upload, 401, retry: the picked document is sent twice and succeeds',
      () async {
    final dir = await Directory.systemTemp.createTemp('giovchat_pickers');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/note.txt';
    File(path).writeAsStringSync('hello');
    final picked = giovFileFromPlatform(name: 'note.txt', size: 5, path: path)!;

    final bodies = <String>[];
    var uploads = 0;
    final jsonHeaders = {'content-type': 'application/json'};
    http.StreamedResponse reply(Object? body, int status) =>
        http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(body))), status,
            headers: jsonHeaders);
    final client = MockClient.streaming((request, body) async {
      if (request.url.path.endsWith('/auth/widget-token')) {
        await body.drain<void>();
        return reply({
          'token': 'visitor-token-${uploads + 1}',
          'expiresAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 900,
        }, 200);
      }
      if (request.url.path.endsWith('/upload-visitor')) {
        uploads++;
        bodies.add(utf8.decode(await body.expand((c) => c).toList(),
            allowMalformed: true));
        if (uploads == 1) return reply({'error': 'invalid_token'}, 401);
        return reply({
          'url':
              'https://api.example.test/conversations/conv-1/attachments/note.txt',
          'filename': 'note.txt'
        }, 200);
      }
      await body.drain<void>();
      return http.StreamedResponse(const Stream.empty(), 404);
    });
    final giov = GiovChatClient(
      tenantKey: 't',
      baseUrl: 'https://api.example.test',
      httpClient: client,
      socketFactory: (url) => _QuietSocket(),
    );
    addTearDown(giov.dispose);
    await giov.connect(
        const GiovSession(conversationId: 'conv-1', sessionToken: 'a'));
    final result = await giov.uploadAttachment(picked);
    expect(result.filename, 'note.txt');
    expect(uploads, 2, reason: 'one refused with 401, then the retry');
    expect(bodies.every((text) => text.contains('hello')), isTrue,
        reason: 'the retry carried the whole file again');
  });

  testWidgets('the sheet asks Image or Attachment when both are allowed',
      (tester) async {
    final driver = _Driver([_file('a.pdf', 'application/pdf')]);
    late GiovAttachmentPicker picker;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        picker = giovSystemPicker(context,
            strings: resolveGiovStrings(locale: 'en'), driver: driver);
        return const Scaffold(body: SizedBox());
      }),
    ));
    final pending = picker(_request(['image/png', 'application/pdf']));
    await tester.pumpAndSettle();
    expect(find.text('Image'), findsOneWidget);
    expect(find.text('Attachment'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('giov-pick-files')));
    await tester.pumpAndSettle();
    expect((await pending).single.name, 'a.pdf');
    expect(driver.filesFor, ['png', 'pdf']);
  });
}
