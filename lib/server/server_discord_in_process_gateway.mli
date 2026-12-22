(** Server_discord_in_process_gateway — the Discord gateway that runs inside
    the server process.

    Spawned once during server bootstrap. Forks a long-running fiber
    on the server-wide [Eio.Switch.t] that:

    1. Opens a WSS connection to Discord Gateway v10
       ({!Discord_gateway_client.run}).
    2. For each accepted [Message_create] event, looks up the
       channel→keeper binding
       ({!Channel_gate_discord_state.keeper_for_channel_result}), runs the
       message through the Channel Gate into a durable Keeper operation.
       Operation progress projects redacted text snapshots by posting/editing
       one Discord reply, then completes connector delivery before the
       operation becomes terminal.

    Always-on by design: there is no toggle and no fallback transport to
    switch to. If
    [DISCORD_BOT_TOKEN] is unset the gateway logs a warning and
    skips startup; the server still boots normally. *)

val default_trigger_policy : unit -> Discord_gateway_client.trigger_policy
(** Policy used when none is configured (empty/unset): the value this build's
    config/runtime.toml holds. Raises {!Env_config_core.Config_error} when
    that value does not parse, which is a broken build. *)

(** Typed trigger-policy loading, mirroring the Slack sibling. A missing
    runtime.toml or missing key is "unset"; unreadable/malformed
    TOML, a wrong field type, or a value the strict grammar rejects is an
    explicit load error — the gateway does not start on one (fail-closed,
    masc#25123). *)
type trigger_policy_toml_load =
  | Runtime_toml_missing
  | Trigger_policy_missing
  | Trigger_policy_loaded of Discord_gateway_client.trigger_policy

type trigger_policy_load_error =
  | Runtime_toml_unreadable of { path : string; detail : string }
  | Runtime_toml_invalid of { path : string; detail : string }
  | Trigger_policy_invalid of { path : string; detail : string }

val trigger_policy_load_error_to_string : trigger_policy_load_error -> string

val load_trigger_policy_from_toml :
  path:string -> (trigger_policy_toml_load, trigger_policy_load_error) result
(** Exposed for unit testing the config boundary. *)

val resolved_trigger_policy :
  unit -> (Discord_gateway_client.trigger_policy, trigger_policy_load_error) result
(** runtime.toml > default. The [discord.trigger_policy] key answers when
    present and valid; an invalid value is a load error (never a silent
    default); a missing file, missing key or blank value yields
    {!default_trigger_policy}. There is no env plane — which inbound messages
    start a turn is written in the config file. *)

val apply_trigger_policy :
  ?commit_order:Runtime.config_commit_order ->
  ?clear_override_for_base_path:string ->
  ?actor:string ->
  Discord_gateway_client.trigger_policy ->
  unit
(** Apply a new configured [discord.trigger_policy] under the shared
    cross-context policy lock and commit-order fence, optionally clearing any
    live runtime override for [clear_override_for_base_path]. Older
    [commit_order] calls are ignored so concurrent hot-enables or out-of-order
    [config/patch] syncs never roll back newer edits. *)

val request_directory_refresh :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  base_dir:string ->
  unit
(** Coalesce a refresh of names for configured Discord channels and their
    recent participants. Safe to call after READY and successful binding
    mutations. *)

val replay_pending_passive : base_dir:string -> unit
(** Recover pending passive receipts for current Keepers, including those with
    persisted metadata that have no running fiber. *)

type model_routing =
  { menu : Server_discord_model_menu.t
  ; select : model_choice:Keeper_chat_operation_payload.discord_selection ->
      delivery:Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn
  ; post : authorize:(unit -> bool) -> channel_id:string -> reply_to_message_id:string -> content:string ->
      (string, Channel_gate_discord_state.send_error) result
  }
(** Local menu, trusted submission and the send receipt for this gateway. *)

module For_testing : sig
  val discord_channel_directory_entry :
    Yojson.Safe.t -> (string * string, string) result

  val discord_channel_directory_entries :
    Yojson.Safe.t -> ((string * string) list, string) result

  val discord_member_directory_page :
    Yojson.Safe.t ->
    ((string * string) list * string option * int, string) result

  val discord_guild_role_entries :
    Yojson.Safe.t -> ((string * string) list, string) result

  val discord_message_people_entries :
    Yojson.Safe.t -> ((string * string) list, string) result

  val receipt_emoji : (Discord_rest_client.reaction_emoji, string) result
  (** The reaction a message gets when its Keeper's queue takes it. *)

  val submit_triggered_event :
    ?deliver:(unit -> unit) ->
    ?current_installation:(unit -> bool) ->
    ?react:(authorize:(unit -> bool) -> channel_id:string -> message_id:string ->
            (unit, string) result) ->
    ?models:model_routing ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:
      (Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    base_dir:string ->
    Discord_gateway_client.gateway_event ->
    unit
  (** An event whose message passed the connector policy. [deliver] replaces
      the admitted reply delivery. [react] replaces just the receipt request.
      Without [current_installation] no network attempt is authorized. *)

  val submit_ambient_event :
    ?deliver:(unit -> unit) ->
    ?models:model_routing ->
    Connector_ingress_lane.t ->
    dispatch_for_delivery:
      (Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
    base_dir:string ->
    Discord_gateway_client.gateway_event ->
    unit
  (** A message that failed the connector policy, or a reaction. The
      channel's binding may still start a turn for such a message; a reaction
      is only recorded. *)
end

val start :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  state:Mcp_server.server_state ->
  unit
(** Fork the supervised gateway fiber when enabled and configured. Returns
    immediately. Warnings and the eventual gateway crash (if any) are emitted
    via [Log.Server]. Cancellation propagates through [~sw]. Resolves and
    publishes the configured trigger policy before checking disabled state and
    transport credentials, so disconnected status retains the configured
    default and live overrides. *)

val set_enabled :
  ?commit_order:Runtime.config_commit_order ->
  enabled:bool ->
  unit ->
  (unit, string) result
(** In-process hot-enable / hot-disable for the Discord connector without
    restarting the server. Runs on the owner domain and serializes concurrent
    lifecycle transitions. When [commit_order] is supplied, any call older than
    an already-applied [runtime.toml] commit is treated as superseded and
    returns [Ok ()] without overwriting newer live state. *)

val reload_credentials : unit -> (unit, string) result
(** Live hot-reload after Discord [0o600] bot credentials are written or
    removed: stops any running gateway fiber and starts a fresh supervised
    fiber when Discord is enabled and a token is available. *)

type directory_rest_failure =
  | Directory_authentication_failed
  | Directory_permission_denied
  | Directory_channel_gone
  | Directory_operation_failed

val classify_directory_rest_failure :
  Discord_rest_client.error -> directory_rest_failure
(** Exposed for tests. [Directory_channel_gone] is the permanent verdict:
    Discord answers 10003 (Unknown Channel) for a deleted channel for as
    long as it is gone, so the refresh loop remembers the channel per
    process and stops re-asking every pass; a restart re-checks. *)
