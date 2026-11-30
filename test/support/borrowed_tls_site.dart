import 'dart:io';

/// A borrowed relay opens and closes a plain TCP connection to check that
/// its site is reachable. That aborts TLS before SecureServerSocket can emit
/// a socket, so the error belongs to the accept stream, not a socket stream.
void handleBorrowedSiteAcceptError(Object error, StackTrace stack) {
  if (error is HandshakeException &&
      error.message == 'Connection terminated during handshake') {
    return;
  }
  Error.throwWithStackTrace(error, stack);
}
