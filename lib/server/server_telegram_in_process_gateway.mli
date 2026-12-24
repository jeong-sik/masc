(** Switch-owned native Telegram polling. The cursor module owns receipt and
    persistence admission; this module binds it to real Keeper operations. *)
val start : sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> state:Mcp_server.server_state -> unit

val set_enabled :
  ?commit_order:Runtime_config_projection.config_commit_order ->
  enabled:bool ->
  unit ->
  (unit, string) result
(** In-process hot-enable / hot-disable for the Telegram connector without
    restarting the server. Runs on the owner domain and serializes concurrent
    lifecycle transitions. When [commit_order] is supplied, any call older than
    an already-applied [runtime.toml] commit is treated as superseded and
    returns [Ok ()] without overwriting newer live state. *)

val reload_credentials : unit -> (unit, string) result
(** Live hot-reload after Telegram [0o600] bot credentials are written or
    removed: stops any running polling fiber and starts a fresh supervised
    polling fiber when Telegram is enabled and a token is available. *)

module For_testing : sig
  val accept_update :
    ?base_dir:string ->
    claim_root:string ->
    resolve:(channel_id:string -> (string option, string) result) ->
    dispatch_for_delivery:(Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    bot_user_id:int64 -> operation_id:string -> Telegram_rest_client.update ->
    (Telegram_poll_custody.disposition, string) result
end
