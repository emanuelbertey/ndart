/// Handler for the CLOSE message (NIP-01): drops the
/// subscription named by the client, so the relay stops
/// sending it stored and live events.
library;

import '../ws_connection.dart';

import '../session.dart';

/// Handles one CLOSE message from a client.
///
/// [message] is the decoded client message; its second element
/// must be the subscription id string given in the earlier REQ.
/// The subscription is removed from [session] for connection
/// [ws], along with its diffusion index entries. A malformed
/// message (missing or non-string id) and an unknown
/// subscription id are silently ignored: NIP-01 defines no
/// reply for CLOSE.
void handleClose(Session session, WsConnection ws, List<dynamic> message) {
  if (message.length >= 2 && message[1] is String) {
    session.removeSubscription(ws, message[1] as String);
  }
}
