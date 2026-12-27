import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class ObdTcpClient {
  Socket? _socket;
  StreamSubscription<Uint8List>? _sub;
  final StreamController<String> _responsesController =
      StreamController<String>.broadcast();
  final List<int> _byteBuffer = <int>[];

  Future<void> _ioLock = Future<void>.value();
  bool _isDisposed = false;

  Stream<String> get responses => _responsesController.stream;
  bool get isConnected => _socket != null;

  Future<void> connect(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    await disconnect();

    final socket = await Socket.connect(host, port, timeout: timeout);
    _socket = socket;
    _byteBuffer.clear();

    // اشتراك واحد فقط طوال عمر الجلسة، وتقسيم الردود حسب رمز '>'
    _sub = socket.listen(
      (Uint8List chunk) {
        _byteBuffer.addAll(chunk);
        while (true) {
          final promptIndex = _byteBuffer.indexOf(0x3E); // '>'
          if (promptIndex == -1) break;

          final frameBytes = _byteBuffer.sublist(0, promptIndex);
          _byteBuffer.removeRange(0, promptIndex + 1);

          final text = utf8.decode(frameBytes, allowMalformed: true).trim();
          if (text.isNotEmpty && !_responsesController.isClosed) {
            _responsesController.add(text);
          }
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!_responsesController.isClosed) {
          _responsesController.addError(error, stack);
        }
        unawaited(disconnect());
      },
      onDone: () {
        unawaited(disconnect());
      },
      cancelOnError: true,
    );
  }

  Future<String> sendCommand(
    String cmd, {
    Duration timeout = const Duration(seconds: 4),
  }) {
    final completer = Completer<String>();

    _ioLock = _ioLock.then((_) async {
      final socket = _socket;
      if (socket == null) {
        completer.completeError(
          const SocketException('Socket is not connected'),
        );
        return;
      }

      late final StreamSubscription<String> sub;
      final timer = Timer(timeout, () {
        if (!completer.isCompleted) {
          unawaited(sub.cancel());
          completer.completeError(
            TimeoutException('Timeout waiting for OBD reply to $cmd'),
          );
        }
      });

      sub = responses.listen(
        (String reply) {
          timer.cancel();
          unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.complete(reply);
          }
        },
        onError: (Object err, StackTrace st) {
          timer.cancel();
          unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.completeError(err, st);
          }
        },
      );

      try {
        socket.write('${cmd.trim()}\r');
        await socket.flush();
      } catch (e) {
        timer.cancel();
        unawaited(sub.cancel());
        if (!completer.isCompleted) {
          completer.completeError(e);
        }
      }
    });

    return completer.future;
  }

  Future<void> disconnect() async {
    await _sub?.cancel();
    _sub = null;
    _byteBuffer.clear();

    final socket = _socket;
    _socket = null;
    if (socket != null) {
      socket.destroy();
    }
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await disconnect();
    await _responsesController.close();
  }
}
