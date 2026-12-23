import 'dart:async';

import 'package:http/http.dart' as http;

import 'network_gate.dart';
import 'sync_planner.dart';

/// Experimental client for buffered requests. The underlying client must
/// support AbortableRequest (the Android IO client does). Network events are
/// best effort: the OS may report a transition after it has occurred.
class PolicyHttpClient extends http.BaseClient {
  PolicyHttpClient(
    this._inner,
    this._gate,
    this._global,
    this._pair, {
    Future<void>? abortSignal,
  }) {
    abortSignal?.then(
      (_) => _cancel(),
      onError: (Object _, StackTrace __) => _cancel(),
    );
  }

  final http.Client _inner;
  final NetworkGate _gate;
  final NetworkPolicy _global;
  final NetworkPolicy? _pair;
  final _active = <Completer<void>, StreamSubscription<NetworkKind>>{};
  bool _closed = false;
  bool _cancelled = false;

  void _cancel() {
    _cancelled = true;
    for (final entry in _active.entries.toList()) {
      if (!entry.key.isCompleted) entry.key.complete();
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed || _cancelled) throw StateError('Client chiuso o interrotto');
    if (request is! http.Request || request is http.Abortable) {
      throw UnsupportedError('Richiesta HTTP non supportata');
    }
    if (!_gate.allows(_global, _pair)) throw StateError('Rete non consentita');

    final abort = Completer<void>();
    final subscription = _gate.changes.listen((_) {
      if (!_gate.allows(_global, _pair) && !abort.isCompleted) abort.complete();
    });
    _active[abort] = subscription;
    void cleanup() {
      _active.remove(abort)?.cancel();
    }

    final copy =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: abort.future,
          )
          ..headers.addAll(request.headers)
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..persistentConnection = request.persistentConnection
          ..bodyBytes = request.bodyBytes;

    try {
      // Some clients or providers can take time to react to cancellation.
      // Release the caller promptly while still disposing of a late response.
      final readOnly = request.method == 'GET' || request.method == 'HEAD';
      final pending = _inner.send(copy).then((response) async {
        if (abort.isCompleted) {
          final cancellation = response.stream.listen(null).cancel();
          if (readOnly) {
            unawaited(cancellation.catchError((_) {}));
          } else {
            await cancellation;
          }
          throw http.RequestAbortedException(request.url);
        }
        return response;
      });
      // Mutating requests retain their caller until the client settles: an
      // abandoned write could still complete after a new operation starts.
      final response = readOnly
          ? await Future.any([
              pending,
              abort.future.then<http.StreamedResponse>(
                (_) => throw http.RequestAbortedException(request.url),
              ),
            ])
          : await pending;
      if (abort.isCompleted) {
        final cancellation = response.stream.listen(null).cancel();
        if (readOnly) {
          unawaited(cancellation.catchError((_) {}));
        } else {
          await cancellation;
        }
        throw http.RequestAbortedException(request.url);
      }
      Stream<List<int>> forward() async* {
        final iterator = StreamIterator<List<int>>(response.stream);
        try {
          while (true) {
            final next = iterator.moveNext();
            final hasNext = readOnly
                ? await Future.any([
                    next,
                    abort.future.then<bool>(
                      (_) => throw http.RequestAbortedException(request.url),
                    ),
                  ])
                : await next;
            if (!hasNext) break;
            if (abort.isCompleted) {
              throw http.RequestAbortedException(request.url);
            }
            yield iterator.current;
          }
          if (abort.isCompleted) {
            throw http.RequestAbortedException(request.url);
          }
        } finally {
          if (readOnly) {
            unawaited(iterator.cancel().catchError((_) {}));
          } else {
            await iterator.cancel();
          }
          cleanup();
        }
      }

      return http.StreamedResponse(
        forward(),
        response.statusCode,
        contentLength: response.contentLength,
        request: request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } catch (_) {
      cleanup();
      rethrow;
    }
  }

  @override
  void close() {
    _closed = true;
    _cancel();
    for (final entry in _active.entries.toList()) {
      if (!entry.key.isCompleted) entry.key.complete();
      entry.value.cancel();
    }
    _active.clear();
    _inner.close();
  }
}
