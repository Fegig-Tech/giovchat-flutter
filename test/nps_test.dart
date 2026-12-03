// Flutter 3.47 deprecates package:flutter/material.dart, and SemanticsData.hasFlag since 3.32;
// the replacements don't exist on Flutter 3.22, which the SDK still supports.
// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction, SemanticsFlag;

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:giovchat/giovchat.dart';
import 'package:giovchat/src/core/models.dart' show asMap;
import 'package:giovchat/src/core/nps.dart' show markNpsClosed, patchNps;
import 'package:http/http.dart' as http;

import 'support/fakes.dart';

/// Far in the future, whatever the clock.
const future = 4102444800000;

Map<String, Object?> card([Map<String, Object?> extra = const {}]) =>
    {'type': 'nps', 'requestId': 'n1', 'closesAt': future, ...extra};

Map<String, Object?> npsMessage(String id,
        {List<Object?>? blocks, int createdAt = 10}) =>
    {
      'id': id,
      'role': 'agent',
      'content': 'How likely are you to recommend Acme?',
      'createdAt': createdAt,
      'isAutomated': true,
      'blocks': blocks ?? [card()],
    };

GiovMessage message(Map<String, Object?> json) => GiovMessage.fromJson(json)!;

http.Response jsonResponse(Object? body,
        [int status = 200, Map<String, String> headers = const {}]) =>
    http.Response(jsonEncode(body), status,
        headers: {'content-type': 'application/json', ...headers});

class Rig {
  Rig(this.async) {
    now = () => epoch.add(async.elapsed);
    server = FakeServer(now);
    sockets = Sockets(async);
    client = GiovChatClient(
      tenantKey: 't',
      baseUrl: 'https://api.example.test',
      httpClient: server.client,
      socketFactory: sockets.create,
      now: now,
      random: NoJitter(),
    );
  }

  final FakeAsync async;
  late final DateTime Function() now;
  late final FakeServer server;
  late final Sockets sockets;
  late final GiovChatClient client;

  void connect([GiovSession? session]) {
    final done = client.connect(session ?? testSession);
    async.flushMicrotasks();
    sockets.last.accept();
    settle(async, done);
  }
}

void main() {
  test(
      'an nps block is read from a message; a score of 0 is an answer; malformed blocks are ignored',
      () {
    final answered = message(npsMessage('m1', blocks: [
      {'type': 'buttons', 'buttons': []},
      card({'score': 0, 'comment': 'Meh'}),
    ]));
    expect(answered.nps!.requestId, 'n1');
    expect(answered.nps!.closesAt, future);
    expect(answered.nps!.score, 0);
    expect(answered.nps!.comment, 'Meh');
    expect(answered.rating, isNull, reason: 'it is not a rating card');
    expect(
        message(npsMessage('m2', blocks: [
          {'type': 'nps', 'requestId': 'n1'}
        ])).nps,
        isNull,
        reason: 'closesAt is required');
    expect(
        message(npsMessage('m3', blocks: [
          card({'score': 11, 'comment': 'x'})
        ])).nps!.score,
        isNull,
        reason: 'an out-of-range score is no answer');
    expect(
        message(npsMessage('m4', blocks: [
          card({'score': 4.5})
        ])).nps!.score,
        isNull);
    expect(
        message(npsMessage('m5', blocks: [
          card({'comment': 'x'})
        ])).nps!.comment,
        isNull,
        reason: 'a comment without a score is dropped');
    expect(message({...npsMessage('m6'), 'blocks': 'nope'}).nps, isNull);
  });

  test('the answer patches only its own card; the closed rules; the phases',
      () {
    final messages = [
      message(npsMessage('m1')),
      message(npsMessage('m2', blocks: [
        card({'requestId': 'n2'})
      ])),
    ];
    final next = patchNps(
        messages,
        const GiovNpsResult(
            requestId: 'n1', score: 9, comment: 'Great', closesAt: future + 1));
    expect(next[0].nps!.score, 9);
    expect(next[0].nps!.comment, 'Great');
    expect(next[0].nps!.closesAt, future + 1);
    expect(identical(next[1], messages[1]), isTrue);
    final cleared = patchNps(next,
        const GiovNpsResult(requestId: 'n1', score: 3, closesAt: future + 2));
    expect(cleared[0].nps!.comment, isNull,
        reason: 'a new answer without a comment clears it');
    expect(npsPhase(const GiovNpsBlock(requestId: 'r', closesAt: 100), 99),
        GiovRatingPhase.open);
    expect(npsPhase(const GiovNpsBlock(requestId: 'r', closesAt: 100), 100),
        GiovRatingPhase.closed);
    expect(markNpsClosed(messages, 'n1', nowMs: 50)[0].nps!.closesAt, 50);
    expect(markNpsClosed(messages, 'n1', nowMs: 50)[1].nps!.closesAt, future);
    expect(
        GiovNpsResult.tryParse({'requestId': 'n1', 'score': 12, 'closesAt': 5}),
        isNull);
    expect(
        GiovNpsResult.tryParse({
          'requestId': 'n1',
          'score': 0,
          'comment': null,
          'closesAt': 5,
          'answeredAt': 4
        })!
            .score,
        0);
  });

  test('every language ships the NPS strings', () {
    for (final locale in ['en', 'fr', 'es', 'pt', 'de']) {
      final strings = resolveGiovStrings(locale: locale);
      expect(
          [strings.npsScale, strings.npsLow, strings.npsHigh, strings.npsClosed]
              .every((text) => text.trim().isNotEmpty),
          isTrue,
          reason: locale);
      expect(strings.npsScore(7), allOf(contains('7'), contains('10')),
          reason: locale);
      expect(strings.npsThanks(7), contains('7/10'), reason: locale);
    }
    expect(resolveGiovStrings(locale: 'en').npsThanks(9), 'Thanks · 9/10');
  });

  test(
      'submitNps sends the documented body, checks input first and maps the refusals',
      () {
    fakeAsync((async) {
      final rig = Rig(async);
      final posts = <Map<String, Object?>>[];
      var reply = jsonResponse({
        'requestId': 'n1',
        'score': 0,
        'comment': null,
        'closesAt': future,
        'answeredAt': 1
      });
      rig.server.ratingHandler = (request) {
        posts.add(jsonDecode(request.body) as Map<String, Object?>);
        return reply;
      };
      rig.connect();
      final result = settle(
          async, rig.client.submitNps(0, requestId: 'n1', comment: ' Meh '));
      expect(result.score, 0);
      expect(posts.single, {'score': 0, 'requestId': 'n1', 'comment': 'Meh'});
      expect(rig.server.requests.last.path, '/conversations/conv-1/nps');
      for (final bad in [-1, 11]) {
        expect(() => settle(async, rig.client.submitNps(bad)),
            throwsA(isA<GiovRatingException>()));
      }
      expect(() => settle(async, rig.client.submitNps(5, comment: 'x' * 1001)),
          throwsA(isA<GiovRatingException>()));
      expect(posts, hasLength(1), reason: 'nothing invalid is sent');
      GiovRatingProblem? problem(Object? error) =>
          error is GiovRatingException ? error.problem : null;
      Object? failure() {
        try {
          settle(async, rig.client.submitNps(5, requestId: 'n1'));
        } on Object catch (error) {
          return error;
        }
        return null;
      }

      reply = jsonResponse({'error': 'nps_closed'}, 409);
      expect(problem(failure()), GiovRatingProblem.npsClosed);
      reply = jsonResponse({'error': 'request_not_found'}, 404);
      expect(problem(failure()), GiovRatingProblem.requestNotFound);
      reply = jsonResponse({'error': 'invalid_nps'}, 400);
      expect(problem(failure()), GiovRatingProblem.invalidNps);
      reply = jsonResponse({'nonsense': true});
      expect(failure(), isA<GiovInvalidResponseException>());
    });
  });

  test('conformance: fixture 06-nps.json through the SDK client', () {
    final fixture =
        jsonDecode(File('test/fixtures/06-nps.json').readAsStringSync())
            as Map<String, Object?>;
    fakeAsync((async) {
      final rig = Rig(async);
      final vars = <String, String>{'tenantId': 't'};
      Object? sub(Object? value) =>
          jsonDecode(jsonEncode(value).replaceAllMapped(
              RegExp(r'\{\{(\w+)\}\}'), (match) => vars[match.group(1)]!));
      Object? concrete(Object? value) => switch (value) {
            '<number>' => future,
            '<nonempty>' => 'x',
            Map() => {
                for (final entry in value.entries)
                  entry.key: concrete(entry.value)
              },
            _ => value,
          };
      late Map<String, Object?> step;
      int? lastScore;
      rig.server.ratingHandler = (request) {
        final expected = asMap(step['expect']);
        var body =
            asMap(concrete(sub(expected['body'] ?? <String, Object?>{})));
        final status = expected['status']! as int;
        if (status == 200 && request.url.path.endsWith('/nps')) {
          body = {
            'requestId': vars['requestId'],
            'closesAt': future,
            'answeredAt': 1,
            ...body
          };
          lastScore = body['score'] as int?;
        }
        return jsonResponse(body, status);
      };
      final received = <GiovMessage>[];
      GiovSession? session;
      var exercised = 0;
      for (final raw in fixture['steps']! as List) {
        step = raw as Map<String, Object?>;
        final httpStep = step['http'] == null ? null : asMap(step['http']);
        if (httpStep != null && httpStep['auth'] == 'agent') {
          // The team closes the conversation (outside the visitor spec): the server pushes the card.
          if ((httpStep['path']! as String).endsWith('/close')) {
            vars['requestId'] = 'msg-nps-1';
            rig.sockets.last
                .receive(npsMessage('msg-nps-1', createdAt: 20, blocks: [
              card({'requestId': 'msg-nps-1'})
            ]));
            exercised++;
          }
          continue;
        }
        if (httpStep != null) {
          final path = sub(httpStep['path']) as String;
          final json = httpStep['json'] == null
              ? <String, Object?>{}
              : asMap(sub(httpStep['json']));
          if (path == '/conversations' && httpStep['method'] == 'POST') {
            final started = settle(async, rig.client.startConversation());
            session = started;
            vars['conversationId'] = started.conversationId;
            continue;
          }
          if (path == '/auth/widget-token' || httpStep['auth'] == null) {
            continue;
          }
          final before = rig.server.requests.length;
          final expected = asMap(step['expect']);
          final status = expected['status']! as int;
          Object? error;
          Object? value;
          try {
            value = settle(
                async,
                rig.client.submitNps(json['score']! as int,
                    comment: json['comment'] as String?,
                    requestId: json['requestId'] as String?));
          } on Object catch (caught) {
            error = caught;
          }
          if (status == 400) {
            expect((error! as GiovRatingException).code,
                asMap(expected['body'])['error']);
            expect(rig.server.requests.length, before,
                reason: 'nothing invalid is sent');
            continue;
          }
          final sent = rig.server.requests.skip(before).firstWhere(
              (r) => r.path == path,
              orElse: () =>
                  throw StateError('${step['note']}: the SDK called $path'));
          expect(sent.method, httpStep['method']);
          expect(sent.headers['Authorization'],
              startsWith('Bearer visitor-token-'));
          for (final entry in json.entries) {
            expect(sent.json[entry.key], entry.value,
                reason: '${step['note']}: body.${entry.key}');
          }
          if (status == 200) {
            expect(error, isNull, reason: '${step['note']}: $error');
            final wanted = asMap(concrete(sub(expected['body'])));
            final result = value! as GiovNpsResult;
            expect(result.score, wanted['score']);
            expect(result.comment, wanted['comment'] as String?);
          } else {
            expect(error, isA<GiovRatingException>());
            expect((error! as GiovRatingException).code,
                asMap(expected['body'])['error']);
          }
          exercised++;
          continue;
        }
        if (step['connect'] != null) {
          rig.client.messages.listen(received.add);
          rig.connect(session);
          continue;
        }
        if (step['send'] != null) {
          final content =
              asMap(asMap(step['send'])['frame'])['content']! as String;
          rig.client.send(content);
          async.flushMicrotasks();
          final sent = rig.sockets.last.messageFrames().last;
          rig.sockets.last.receive({
            'type': 'message_ack',
            'clientMessageId': sent['clientMessageId'],
            'message': {
              'id': 'v1',
              'role': 'visitor',
              'content': content,
              'createdAt': 15
            }
          });
        }
      }
      expect(lastScore, 0, reason: 'the card was answered, then changed to 0');
      expect(received.any((m) => m.nps?.requestId == 'msg-nps-1'), isTrue,
          reason: 'the card arrived as a chat message');
      expect(exercised, greaterThanOrEqualTo(5));
    });
  });

  // --- The chat screen -----------------------------------------------------------------------------

  testWidgets(
      'the card is drawn with 0 to 10, answered with Send, shown as Thanks, changed, then read-only when closed',
      (tester) async {
    final rig = WRig(tester);
    await rig.show();
    await rig.begin();
    rig.socket.receive(npsMessage('card-1',
        createdAt: DateTime.now().millisecondsSinceEpoch + 1000));
    await rig.settle();
    expect(
        find.text('How likely are you to recommend Acme?', findRichText: true),
        findsOneWidget,
        reason: 'the question is the bubble text');
    expect(find.byKey(const ValueKey('giov-nps-form')), findsOneWidget);
    for (var n = 0; n <= 10; n++) {
      expect(find.byKey(ValueKey('giov-nps-score-$n')), findsOneWidget);
    }
    final zero =
        tester.getSemantics(find.byKey(const ValueKey('giov-nps-score-0')));
    expect(zero.label, '0 out of 10');
    expect(zero.hasFlag(SemanticsFlag.isInMutuallyExclusiveGroup), isTrue);
    expect(zero.hasFlag(SemanticsFlag.hasCheckedState), isTrue);
    expect(
        tester
            .getSemantics(find.byKey(const ValueKey('giov-nps-send')))
            .hasFlag(SemanticsFlag.isEnabled),
        isFalse,
        reason: 'Send waits for a score');
    expect(find.byKey(const ValueKey('giov-nps-comment')), findsNothing);

    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-score-9')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-score-9')));
    await tester.pump();
    expect(
        tester
            .getSemantics(find.byKey(const ValueKey('giov-nps-score-9')))
            .hasFlag(SemanticsFlag.isChecked),
        isTrue);
    await tester.enterText(
        find.byKey(const ValueKey('giov-nps-comment')), 'Quick answer');
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-send')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-send')));
    await rig.settle();
    expect(rig.posts.last,
        {'score': 9, 'requestId': 'n1', 'comment': 'Quick answer'});
    expect(find.text('Thanks · 9/10'), findsOneWidget);
    expect(find.text('Quick answer'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-change')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-change')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-score-0')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-score-0')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-send')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-send')));
    await rig.settle();
    expect(rig.posts.last['score'], 0);
    expect(find.text('Thanks · 0/10'), findsOneWidget,
        reason: 'a score of 0 is an answer');

    // A failed change comes back with a message and the choice kept.
    rig.reply = () => jsonResponse({'error': 'boom'}, 500);
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-change')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-change')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-score-5')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-score-5')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-send')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-send')));
    await rig.settle();
    expect(find.byKey(const ValueKey('giov-nps-error')), findsOneWidget);
    expect(find.text("Couldn't send. Please try again."), findsOneWidget);

    // A closed refusal makes it read-only; the earlier answer stays.
    rig.reply = () => jsonResponse({'error': 'nps_closed'}, 409);
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-send')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-send')));
    await rig.settle();
    expect(find.byKey(const ValueKey('giov-nps-form')), findsNothing);
    expect(find.byKey(const ValueKey('giov-nps-change')), findsNothing);
    expect(find.text('Thanks · 0/10'), findsOneWidget);
    await rig.finish();
  });

  testWidgets(
      'a card past closesAt is read-only, and an answered one past it shows no Change',
      (tester) async {
    final rig = WRig(tester);
    await rig.show();
    await rig.begin();
    rig.socket.receive(npsMessage('card-1',
        createdAt: DateTime.now().millisecondsSinceEpoch + 1000,
        blocks: [
          card({'closesAt': 1})
        ]));
    await rig.settle();
    expect(find.byKey(const ValueKey('giov-nps-closed')), findsOneWidget);
    expect(find.text('This survey has closed.'), findsOneWidget);
    rig.socket.receive(npsMessage('card-2',
        createdAt: DateTime.now().millisecondsSinceEpoch + 2000,
        blocks: [
          card({'requestId': 'n2', 'closesAt': 1, 'score': 8})
        ]));
    await rig.settle();
    expect(find.byKey(const ValueKey('giov-nps-done')), findsOneWidget);
    expect(find.byKey(const ValueKey('giov-nps-change')), findsNothing);
    expect(find.text('Thanks · 8/10'), findsOneWidget);
    await rig.finish();
  });

  testWidgets(
      'score, Send and Change expose a tap action to TalkBack and Switch Access, on both cards',
      (tester) async {
    final rig = WRig(tester);
    await rig.show();
    await rig.begin();
    bool taps(String key) => tester
        .getSemantics(find.byKey(ValueKey(key)))
        .getSemanticsData()
        .hasAction(SemanticsAction.tap);
    rig.socket.receive(npsMessage('card-1',
        createdAt: DateTime.now().millisecondsSinceEpoch + 1000));
    rig.socket.receive({
      'id': 'rate-1',
      'role': 'agent',
      'content': 'How did we do?',
      'createdAt': DateTime.now().millisecondsSinceEpoch + 2000,
      'isAutomated': true,
      'blocks': [
        {'type': 'rating', 'requestId': 'r1', 'closesAt': future}
      ],
    });
    await rig.settle();
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-score-3')));
    expect(taps('giov-nps-score-3'), isTrue);
    await tester.tap(find.byKey(const ValueKey('giov-nps-score-3')));
    await tester.pump();
    expect(taps('giov-nps-send'), isTrue);
    await tester
        .ensureVisible(find.byKey(const ValueKey('giov-rating-face-4')));
    expect(taps('giov-rating-face-4'), isTrue);
    await tester.tap(find.byKey(const ValueKey('giov-rating-face-4')));
    await tester.pump();
    expect(taps('giov-rating-send'), isTrue);
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-send')));
    await tester.tap(find.byKey(const ValueKey('giov-nps-send')));
    await rig.settle();
    await tester.ensureVisible(find.byKey(const ValueKey('giov-nps-change')));
    expect(taps('giov-nps-change'), isTrue);
    await rig.finish();
  });

  testWidgets('the host can turn the cards off with ratingCard: false',
      (tester) async {
    final rig = WRig(tester, ratingCard: false);
    await rig.show();
    await rig.begin();
    rig.socket.receive(npsMessage('card-1',
        createdAt: DateTime.now().millisecondsSinceEpoch + 1000));
    await rig.settle();
    expect(
        find.text('How likely are you to recommend Acme?', findRichText: true),
        findsOneWidget);
    expect(find.byKey(const ValueKey('giov-nps-form')), findsNothing);
    await rig.finish();
  });
}

class WRig {
  WRig(this.tester, {this.ratingCard = true}) {
    server.ratingHandler = _answer;
    controller = GiovChatController(
      tenantKey: 't',
      baseUrl: 'https://api.example.test',
      locale: 'en',
      sessionStore: InMemoryGiovSessionStore(),
      httpClient: server.client,
      socketFactory: (url) {
        final socket = FakeSocket(url, Duration.zero);
        sockets.add(socket);
        return socket;
      },
    );
  }

  final WidgetTester tester;
  final bool ratingCard;
  final server = FakeServer(DateTime.now);
  final sockets = <FakeSocket>[];
  final posts = <Map<String, Object?>>[];
  late final GiovChatController controller;
  SemanticsHandle? _semantics;

  /// Overrides the answer (null: the normal one).
  http.Response Function()? reply;

  FakeSocket get socket => sockets.last;

  http.Response _answer(http.Request request) {
    final body = request.body.isEmpty
        ? <String, Object?>{}
        : jsonDecode(request.body) as Map<String, Object?>;
    posts.add(body);
    final custom = reply;
    if (custom != null) return custom();
    return jsonResponse({
      'requestId': body['requestId'] ?? 'n1',
      'score': body['score'],
      if (body['comment'] != null) 'comment': body['comment'],
      'closesAt': future,
      'answeredAt': 1
    });
  }

  Future<void> show() async {
    _semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GiovChat(controller: controller, ratingCard: ratingCard),
      ),
    ));
    await settle();
  }

  Future<void> settle([int rounds = 20]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump(const Duration(milliseconds: 5));
    }
  }

  Future<void> begin() async {
    await tester.enterText(find.byKey(const ValueKey('giov-input')), 'Hello');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('giov-send')));
    await settle();
    socket.accept();
    await settle();
    expect(controller.phase, GiovChatPhase.active);
  }

  Future<void> finish() async {
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await tester.pump(const Duration(seconds: 1));
    _semantics?.dispose();
  }
}
