(** The private concurrent transport of one browser worker. This is not an HTTP
    route or a Keeper tool. Each connection carries one JSON line and one reply;
    callers must never retry issued work after losing the connection. For a
    selected live request, the caller must leave its sending side open and send
    no more bytes while awaiting the reply. EOF or reset cancels the host wait,
    but does not undo or establish the outcome of a delivered browser effect. *)
val serve :
  net:_ Eio.Net.t -> owner:Browser_addon_owner.t ->
  socket_path:string -> max_message_bytes:int -> unit
(** [socket_path] is host-selected, absolute, canonical, absent, and inside a
    directory owned by the worker's UID with mode 0700. Existing paths are never
    unlinked or reused. [max_message_bytes] is the installation's existing native
    reply bound, applied also to this private channel. No global execution lock
    is held during request handling. The service owns a nested switch for its listener and every accepted flow;
    cancellation joins their cleanup. Invalid JSON and unexpected failures use
    fixed replies/log messages; private frame or exception text is not echoed. *)
val mcp : max_reply_bytes:int -> Browser_addon_owner.t -> Mcp_protocol_eio.Server.t
(** Snapshot observation, the browser command tool and, when selected, the
    two private model request/result ports. [max_reply_bytes] is the
    installation's bound on one reply line. Execution requires the
    host-owned caller-context control port; model arguments supply no identity.
    Poll/results remain on the independent concurrent private transport. *)

module For_testing : sig
  val read_request :
    dispatch:(Browser_addon_wire.request -> Browser_addon_wire.reply) ->
    reader:Eio.Buf_read.t -> max_message_bytes:int -> Browser_addon_wire.reply option
  val handle_watched :
    dispatch:(Browser_addon_wire.request -> Browser_addon_wire.reply) ->
    Eio.Buf_read.t -> Browser_addon_wire.request -> Browser_addon_wire.reply option
  val handle_watched_with_hook :
    before_observation:(unit -> unit) ->
    dispatch:(Browser_addon_wire.request -> Browser_addon_wire.reply) ->
    Eio.Buf_read.t -> Browser_addon_wire.request -> Browser_addon_wire.reply option
  val handle_dispatch :
    dispatch:(Browser_addon_wire.request -> Browser_addon_wire.reply) ->
    Browser_addon_wire.request -> Browser_addon_wire.reply
  val serve_with_dispatch :
    net:_ Eio.Net.t ->
    dispatch:(Browser_addon_wire.request -> Browser_addon_wire.reply) ->
    on_error:(exn -> unit) ->
    before_write:(unit -> unit) ->
    socket_path:string -> max_message_bytes:int -> unit
end
