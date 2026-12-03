/// Pure rules for the NPS survey card (an `nps` block, docs/protocol "NPS survey"): a score from 0
/// to 10 and an optional comment, answered with `POST /conversations/{id}/nps`. A card takes
/// answers for 7 days after it was sent; after the first answer it can be changed for 24 hours.
/// The server decides and sends `closesAt`.
library;

import 'models.dart';
import 'rating.dart' show GiovRatingPhase;

/// The comment of an NPS answer is at most this long (characters).
const maxNpsComment = 1000;

/// How the card looks at [nowMs]: open (can be answered or changed) or closed (read-only).
GiovRatingPhase npsPhase(GiovNpsBlock block, int nowMs) =>
    nowMs < block.closesAt ? GiovRatingPhase.open : GiovRatingPhase.closed;

/// Puts the answer and the new deadline on the card [result] names; other messages are returned
/// unchanged.
List<GiovMessage> patchNps(List<GiovMessage> messages, GiovNpsResult result) {
  var changed = false;
  final next = [
    for (final message in messages)
      if (message.nps?.requestId != result.requestId)
        message
      else
        () {
          changed = true;
          return message.withNps(message.nps!.copyWith(
            closesAt: result.closesAt,
            clearAnswer: true,
            score: result.score,
            comment: result.comment,
          ));
        }(),
  ];
  return changed ? next : messages;
}

/// Makes one card read-only now (the server refused an answer as closed).
List<GiovMessage> markNpsClosed(List<GiovMessage> messages, String requestId,
    {required int nowMs}) {
  return [
    for (final message in messages)
      if (message.nps?.requestId != requestId)
        message
      else
        message.withNps(message.nps!.copyWith(
            closesAt:
                message.nps!.closesAt < nowMs ? message.nps!.closesAt : nowMs)),
  ];
}
