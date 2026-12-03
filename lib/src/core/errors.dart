/// Typed failures. The SDK never shows a server's `error` code to people; the UI maps each type
/// to a translated sentence (see `GiovChatStrings`).
library;

sealed class GiovChatException implements Exception {
  const GiovChatException(this.message, {this.status, this.code});

  /// For logs, in English. Not for people.
  final String message;

  /// The HTTP status, when the failure came from a response.
  final int? status;

  /// The server's `error` code, when it sent one.
  final String? code;

  @override
  String toString() =>
      '$runtimeType: $message${status != null ? ' ($status${code != null ? ' $code' : ''})' : ''}';
}

/// The network could not be reached, or a request timed out.
class GiovNetworkException extends GiovChatException {
  const GiovNetworkException(super.message, {this.timedOut = false});
  final bool timedOut;
}

/// The stored session is gone (expired, foreign, deleted). The SDK forgets it; the next message
/// starts a new conversation.
class GiovSessionExpiredException extends GiovChatException {
  const GiovSessionExpiredException(super.message, {super.status, super.code});
}

/// The team closed the conversation. The next message starts a new one.
class GiovConversationClosedException extends GiovChatException {
  const GiovConversationClosedException(super.message,
      {super.status, super.code});
}

/// `429 rate_limited`: wait [retryAfter] before trying again.
class GiovRateLimitedException extends GiovChatException {
  const GiovRateLimitedException(super.message,
      {required this.retryAfter,
      super.status = 429,
      super.code = 'rate_limited'});
  final Duration retryAfter;
}

/// `503 workspace_busy`: the workspace is at its plan's limit of open conversations.
class GiovWorkspaceBusyException extends GiovChatException {
  const GiovWorkspaceBusyException(super.message,
      {required this.retryAfter,
      super.status = 503,
      super.code = 'workspace_busy'});
  final Duration retryAfter;
}

/// `401 invalid_user_hash`: the workspace requires a signed identity and the one given is wrong.
class GiovIdentityRejectedException extends GiovChatException {
  const GiovIdentityRejectedException(super.message,
      {super.status = 401, super.code = 'invalid_user_hash'});
}

/// An upload was refused (type, size, or the bot's attachment policy).
class GiovAttachmentRejectedException extends GiovChatException {
  const GiovAttachmentRejectedException(super.message,
      {super.status, super.code});
}

/// A message could not be delivered (refused frame, or three failed saves).
class GiovSendFailedException extends GiovChatException {
  const GiovSendFailedException(super.message, {super.code});
}

/// Why a rating or an answer vote was refused (docs/protocol, "Conversation ratings").
enum GiovRatingProblem {
  /// `400 invalid_rating`: the score is not 1 to 5, or the comment is over 1,000 characters.
  invalidRating,

  /// `400 invalid_feedback`: the vote is not up, down or none, or the reason is over 300 characters.
  invalidFeedback,

  /// `404 request_not_found`: there is no such card.
  requestNotFound,

  /// `404 message_not_found`: the message is not a GiovBot answer of this conversation.
  messageNotFound,

  /// `409 request_replaced`: a newer card took its place; hide the card.
  requestReplaced,

  /// `409 rating_closed`: past `closesAt`; show the card read-only.
  ratingClosed,

  /// `429 too_many_changes`: the card was changed 20 times.
  tooManyChanges,

  /// `400 invalid_nps`: the NPS score is not 0 to 10, or the comment is over 1,000 characters.
  invalidNps,

  /// `409 nps_closed`: the survey is past `closesAt`; show the card read-only.
  npsClosed,

  /// A 404 with no error code: an older server without these routes. Hide the controls.
  unsupported,
}

/// A rating or an answer vote was refused. A `429 rate_limited` is a [GiovRateLimitedException]
/// and a dead session a [GiovSessionExpiredException], as everywhere else.
class GiovRatingException extends GiovChatException {
  const GiovRatingException(this.problem, super.message,
      {super.status, super.code});

  final GiovRatingProblem problem;
}

/// The server answered something the protocol does not allow.
class GiovInvalidResponseException extends GiovChatException {
  const GiovInvalidResponseException(super.message, {super.status});
}

/// The chat was closed (or the client disposed) while a call was in flight.
class GiovDisconnectedException extends GiovChatException {
  const GiovDisconnectedException([super.message = 'Chat closed.']);
}

/// The [GiovSessionStore] failed to read, write or delete the stored session.
class GiovStorageException extends GiovChatException {
  const GiovStorageException(super.message);
}

/// Any other refusal (`404 tenant_not_found`, `403 origin_not_allowed`, `5xx`, …).
class GiovServerException extends GiovChatException {
  const GiovServerException(super.message, {super.status, super.code});
}
