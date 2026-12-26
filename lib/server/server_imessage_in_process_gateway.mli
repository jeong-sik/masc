(** Server_imessage_in_process_gateway — in-process iMessage connector.

    The iMessage sibling of {!Server_discord_in_process_gateway} and
    {!Server_slack_in_process_gateway}. Spawned once during server bootstrap,
    it forks a long-running fiber on the server-wide [Eio.Switch.t] that polls
    Messages.app's SQLite store ({!Imessage_chat_db}) and, for each new inbound
    message in a bound conversation, durably accepts a keeper turn through
    {!Channel_gate.handle_inbound}. Replies go out through
    {!Imessage_applescript}. A message's address carries [service] for text
    services. An absent [service] means iMessage or an unknown service.

    There is no third process. Liveness is the poll itself, published into
    {!Channel_gate_imessage_state} — the sidecar this replaces kept liveness in
    a file, and every one of its four defects on 2026-08-16 came from that.

    Off unless Messages.app's store is readable: on a machine with no chat.db,
    or without Full Disk Access, [start] records the reason, logs it, and skips.
    The server boots normally. That is also what keeps this harmless on Linux,
    where the file never exists.

    Unlike the other two connectors this one cannot edit a sent message, so a
    keeper reply is delivered once, whole, at the end of the run rather than
    streamed. *)

(** What to do with the cursor after one row has been handled. *)
type disposition =
  | Consume
      (** The row reached a terminal state — accepted, permanently invalid, or
          addressed to no keeper. The cursor advances past it. *)
  | Retry of string
      (** The accept could not be attempted. The cursor stays put and the rest
          of the batch is left for the next poll, because rows are delivered in
          [ROWID] order and skipping one would reorder the conversation. *)

module For_testing : sig
  val cursor_to_json : int -> string
  val cursor_of_json : string -> (int, string) result
  (** Codec for the durable [ROWID] cursor. A malformed file is an error, not a
      silent restart from zero — that would redeliver the whole history. *)

  val read_cursor : unit -> (int, string) result
  (** Read the configured cursor through the same boundary used at startup. *)

  val conversation_id : chat_identifier:string -> string

  val inbound_message_of_row :
    keeper_name:string -> Imessage_chat_db.inbound_row -> Channel_gate.inbound_message
  (** Pure projection from a chat.db row to the gate's wire type. *)

  val disposition_of_outcome :
    (Channel_gate.outbound_message, Channel_gate.gate_error) result -> disposition
  (** Pure cursor decision. This is the at-least-once boundary: the mapping
      from a gate outcome to "advance" or "leave it" is the whole delivery
      guarantee, so it is a function that can be tested rather than a shape
      buried in the loop. *)

  val handle_row :
    dispatch_for_delivery:
      (Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    row:Imessage_chat_db.inbound_row ->
    disposition
  (** One row of a poll: find the Keeper bound to its conversation, hand the
      message to [dispatch_for_delivery], and say whether the cursor may pass
      it. A row of an unbound conversation is dropped without a trace. *)
end

val start :
  sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> state:Mcp_server.server_state -> unit
(** Fork the supervised gateway fiber when enabled and readable. Returns
    immediately. Cancellation propagates through [~sw]. *)

val set_enabled :
  ?commit_order:Runtime_config_projection.config_commit_order ->
  ?base_path:string ->
  enabled:bool ->
  unit ->
  (unit, string) result
(** In-process hot-enable / hot-disable for the iMessage connector without
    restarting the server. Runs on the owner domain and serializes concurrent
    lifecycle transitions. When [commit_order] is supplied, any call older than
    an already-applied [runtime.toml] commit is treated as superseded and
    returns [Ok ()]. On hot-enable, re-validates and installs [[imessage]]
    settings from [runtime.toml] (via [base_path] or the active host state)
    fail-closed before transitioning to [Enabled]. *)

val reload_config :
  ?commit_order:Runtime_config_projection.config_commit_order ->
  ?base_path:string ->
  ?runtime_config:Env_config_imessage.runtime_config ->
  unit ->
  (unit, string) result
(** Live hot-reload after [[imessage]] settings are saved to [runtime.toml]:
    installs [runtime_config] when supplied (fenced by [commit_order]),
    recovers from [Invalid_configuration] when committed [runtime.toml] is now
    valid, stops any running poll fiber, and restarts the supervised poll fiber
    when iMessage is enabled and readable. *)
