/// The NPS survey card.
library;

import 'dart:async';

// Flutter 3.47 deprecates this import (Material moves to its own package); the SDK still supports Flutter 3.22.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../core/nps.dart';
import '../core/rating.dart';
import 'look.dart';

/// Answers an NPS card; throws the controller's typed failures.
typedef GiovNpsCallback = Future<void> Function(
    String requestId, int score, String comment);

/// The NPS survey card (an `nps` block): the numbers 0 to 10, an optional comment and Send; after
/// an answer "Thanks" with the score. The pick stays on screen while the answer is on its way and
/// is taken back, with a short message, when it fails. The question itself is the message text above.
class GiovNpsCard extends StatefulWidget {
  const GiovNpsCard(
      {super.key, required this.block, this.onAnswer, this.now = DateTime.now});

  final GiovNpsBlock block;

  /// Without it the card is read-only.
  final GiovNpsCallback? onAnswer;

  /// The clock, for tests.
  final DateTime Function() now;

  @override
  State<GiovNpsCard> createState() => _GiovNpsCardState();
}

class _GiovNpsCardState extends State<GiovNpsCard> {
  final _comment = TextEditingController();
  Timer? _timer;
  int? _pick;
  bool _editing = false;
  ({int score, String comment})? _pending;
  String? _error;
  bool _locked = false;
  int _nowMs = 0;

  @override
  void initState() {
    super.initState();
    _nowMs = widget.now().millisecondsSinceEpoch;
    _arm();
  }

  @override
  void didUpdateWidget(GiovNpsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.block.closesAt != widget.block.closesAt) _arm();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _comment.dispose();
    super.dispose();
  }

  /// Read-only from `closesAt` on, without waiting for another build.
  void _arm() {
    _timer?.cancel();
    final wait = widget.block.closesAt - widget.now().millisecondsSinceEpoch;
    if (wait <= 0) return;
    _timer = Timer(Duration(milliseconds: wait.clamp(1, 0x7fffffff) + 1), () {
      if (!mounted) return;
      setState(() => _nowMs = widget.now().millisecondsSinceEpoch);
    });
  }

  Future<void> _submit() async {
    final onAnswer = widget.onAnswer;
    final pick = _pick;
    if (pick == null || _pending != null || onAnswer == null) return;
    final next = (score: pick, comment: _comment.text.trim());
    setState(() {
      _error = null;
      _pending = next;
      _editing = false;
    });
    final strings = GiovChatScope.of(context).strings;
    try {
      await onAnswer(widget.block.requestId, next.score, next.comment);
    } on GiovRatingException catch (failure) {
      if (!mounted) return;
      setState(() {
        switch (failure.problem) {
          case GiovRatingProblem.npsClosed || GiovRatingProblem.requestNotFound:
            _locked = true;
          default:
            _editing = true;
            _error = strings.ratingFailed;
        }
      });
    } on GiovRateLimitedException catch (failure) {
      if (!mounted) return;
      setState(() {
        _editing = true;
        _error = strings.ratingWait(failure.retryAfter.inSeconds);
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _editing = true;
        _error = strings.ratingFailed;
      });
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final look = GiovChatScope.of(context);
    final strings = look.strings;
    final block = widget.block;
    final closed = _locked || npsPhase(block, _nowMs) == GiovRatingPhase.closed;
    final score = _pending?.score ?? block.score;
    final text = _pending != null ? _pending!.comment : block.comment;
    final ink = look.onAgentBubble;
    final quiet = look.secondaryText;

    if (score != null && !_editing) {
      return Padding(
        key: const ValueKey('giov-nps-done'),
        padding: const EdgeInsets.only(top: 8),
        child: Semantics(
          container: true,
          label: '${strings.yourRating}: ${strings.npsScore(score)}',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(strings.npsThanks(score),
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600, color: ink)),
              if (text != null && text.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child:
                      Text(text, style: TextStyle(fontSize: 13, color: quiet)),
                ),
              if (!closed && widget.onAnswer != null)
                Semantics(
                  button: true,
                  enabled: _pending == null,
                  label: strings.ratingChange,
                  onTap: _pending != null
                      ? null
                      : () => setState(() {
                            _pick = score;
                            _comment.text = text ?? '';
                            _error = null;
                            _editing = true;
                          }),
                  excludeSemantics: true,
                  child: InkWell(
                    key: const ValueKey('giov-nps-change'),
                    onTap: _pending != null
                        ? null
                        : () => setState(() {
                              _pick = score;
                              _comment.text = text ?? '';
                              _error = null;
                              _editing = true;
                            }),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: 1,
                        child: Text(strings.ratingChange,
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: look.dark
                                    ? look.primary
                                    : look.buttonColor)),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    if (closed) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(strings.npsClosed,
            key: const ValueKey('giov-nps-closed'),
            style: TextStyle(fontSize: 13, color: quiet)),
      );
    }

    final canSend =
        _pick != null && _pending == null && widget.onAnswer != null;
    return Padding(
      key: const ValueKey('giov-nps-form'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            container: true,
            label: strings.npsScale,
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (var n = 0; n <= 10; n++)
                  Semantics(
                    inMutuallyExclusiveGroup: true,
                    checked: _pick == n,
                    label: strings.npsScore(n),
                    onTap: _pending != null
                        ? null
                        : () => setState(() => _pick = n),
                    excludeSemantics: true,
                    child: InkWell(
                      key: ValueKey('giov-nps-score-$n'),
                      customBorder: const CircleBorder(),
                      onTap: _pending != null
                          ? null
                          : () => setState(() => _pick = n),
                      child: Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color:
                                  _pick == n ? look.primary : look.inputBorder,
                              width: _pick == n ? 2 : 1),
                        ),
                        child: Text('$n',
                            style: TextStyle(
                                fontSize: 15,
                                color: ink,
                                fontWeight: _pick == n
                                    ? FontWeight.w700
                                    : FontWeight.w400)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          ExcludeSemantics(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                    child: Text(strings.npsLow,
                        style: TextStyle(fontSize: 12, color: quiet))),
                const SizedBox(width: 8),
                Flexible(
                    child: Text(strings.npsHigh,
                        textAlign: TextAlign.end,
                        style: TextStyle(fontSize: 12, color: quiet))),
              ],
            ),
          ),
          if (_pick != null) ...[
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('giov-nps-comment'),
              controller: _comment,
              maxLength: maxNpsComment,
              maxLines: 3,
              minLines: 1,
              style: TextStyle(fontSize: 14, color: ink),
              buildCounter: (_,
                      {required currentLength,
                      required isFocused,
                      required maxLength}) =>
                  null,
              decoration: InputDecoration(
                isDense: true,
                hintText: strings.ratingComment,
                hintStyle: look.hintStyle,
                semanticCounterText: '',
                filled: true,
                fillColor: look.inputFill,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: look.inputBorder)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: look.inputBorder)),
              ),
            ),
          ],
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_error!,
                    key: const ValueKey('giov-nps-error'),
                    style: TextStyle(fontSize: 13, color: look.error)),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                button: true,
                enabled: canSend,
                label: strings.ratingSend,
                onTap: canSend ? () => unawaited(_submit()) : null,
                excludeSemantics: true,
                child: Material(
                  color: look.buttonColor.withAlpha(canSend ? 255 : 100),
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    key: const ValueKey('giov-nps-send'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: canSend ? () => unawaited(_submit()) : null,
                    child: ConstrainedBox(
                      constraints:
                          const BoxConstraints(minHeight: 44, minWidth: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 18, vertical: 11),
                        child: Text(strings.ratingSend,
                            textAlign: TextAlign.center,
                            style: look.buttonTextStyle),
                      ),
                    ),
                  ),
                ),
              ),
              if (block.score != null)
                Semantics(
                  button: true,
                  label: strings.ratingCancel,
                  onTap: () => setState(() {
                    _editing = false;
                    _error = null;
                  }),
                  excludeSemantics: true,
                  child: InkWell(
                    key: const ValueKey('giov-nps-cancel'),
                    onTap: () => setState(() {
                      _editing = false;
                      _error = null;
                    }),
                    child: ConstrainedBox(
                      constraints:
                          const BoxConstraints(minHeight: 44, minWidth: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 11),
                        child: Text(strings.ratingCancel,
                            style: TextStyle(fontSize: 14, color: quiet)),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
