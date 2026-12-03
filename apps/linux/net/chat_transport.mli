(** chat/stream and the operation lookup against one masc server with a
    Worker bearer (RFC-native-keeper-chat-clients D3), as an
    [Operation_runner.transport]. A port of the Swift client's ChatServer. *)

type server = {
  base_uri : Uri.t;  (** The server's address, base path included. *)
  token : string;  (** The Worker bearer. *)
}

val stream_path : string list
(** [api/v1/keepers/chat/stream], by segment. *)

val endpoint : server -> string list -> Uri.t
(** The server's base path, then each segment percent-encoded (RFC 3986
    unreserved characters kept), so a Keeper or operation id with [/] or
    [?] stays one segment. *)

type timeouts = {
  idle_s : float;
      (** The longest wait for the next bytes of a chat/stream answer, the
          connection and its head included. *)
  read_s : float;  (** The longest wait for the lookup's connection and its whole answer. *)
}

val default_timeouts : timeouts
(** [idle_s] is twice the 30 s between the server's [: keepalive] comments
    (server_mcp_transport_http_headers.ml [sse_ping_interval_s]), so one
    late keepalive does not cut the stream; [read_s] is 30 s. Both as in
    the Swift client (ChatServer.idleTimeout, readTimeout). *)

val make :
  ?timeouts:timeouts -> Eio_unix.Stdenv.base -> server -> Masc_desktop_chat.Operation_runner.transport
(** [timeouts] defaults to [default_timeouts]. Each POST and lookup opens
    its own connection and closes it when done, even with the body unread.
    A POST's pull gives the frames of an event stream and ends when the
    body ends, breaks or stays quiet past [idle_s] (the runner takes that
    end as [Disconnected]); or it gives one input for an answer that is not
    an event stream or a connection that failed; or it ends after one
    [Malformed_event]. *)
