(** chat/stream and the operation lookup against one masc server with a
    Worker bearer (RFC-native-keeper-chat-clients D3), as an
    [Operation_runner.transport]. A port of the Swift client's ChatServer. *)

type server = {
  base_uri : Uri.t;  (** The server's address, base path included. *)
  token : string;  (** The Worker bearer. *)
}

val stream_path : string list
(** [api/v1/keepers/chat/stream], by segment. *)

val lookup_path : keeper:string -> request_id:string -> string list
(** [api/v1/keepers/:k/chat/operations/:id], by segment. *)

val target : server -> string list -> string
(** The request target: the server's base path, then each segment with
    every byte outside RFC 3986's unreserved set percent-encoded, so a
    Keeper or operation id with [/], [?], [:] or [%] stays one segment. *)

type timeouts = {
  idle_s : float;
      (** The longest wait for the connection and the chat/stream answer's
          head together, then for each next bytes of its body. *)
  read_s : float;  (** The longest wait for the lookup's connection and its whole answer together. *)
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
    A POST's pull gives the frames of an event stream and ends after its
    body: with nothing when the body ended cleanly (the runner takes that
    as [Disconnected Stream_ended]), with [Disconnected] when it broke or
    stayed quiet past [idle_s], or after one [Malformed_event]. An answer
    that is not an event stream, or a connection that failed, gives one
    input. Redirects are not followed: a 3xx is [Refused], so the bearer
    goes only to the address the user gave. An exception raised while a
    connection closes reaches the caller; the record stays saved, and
    restoring it looks the operation up. *)
