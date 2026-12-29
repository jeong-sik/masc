(** Which channel a surface tool call may read or write, and whether that is
    still so at the moment of the request. *)

open Keeper_meta_contract

type channel_selection_error =
  | Invalid_channel_request of string
  | Binding_lookup_failed of string
  | No_channel_binding of string

val channel_selection_failure : channel_selection_error -> Keeper_tool_execution.t

val channel_selection_refusal : channel_selection_error -> Keeper_tool_execution.t
(** For a write: the same refusal, marked as made before any effect. *)

val discord_binding_failure : Channel_gate_discord_state.binding_lookup_error -> string
(** Logs the cause. The text is what the Keeper reads. *)

val discord_bound_channel_of :
  ?conversation:string * string -> meta:keeper_meta -> string option ->
  (string, channel_selection_error) result
(** The channel asked for, when this Keeper is bound to it, else the only bound
    one. [conversation] is a (thread, parent) pair the gateway may not have
    registered yet. *)

val normalize_discord_continuation_channel :
  Keeper_continuation_channel.t -> Keeper_continuation_channel.t
(** Adds the parent of a Discord thread the route names only by its id. *)

val discord_recipient :
  base_path:string ->
  keeper_name:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  channel_id:string ->
  Discord_rest_client.authorization

type discord_read = private {
  channel_id : Discord_rest_client.snowflake;
  authorize : token:string -> Discord_rest_client.authorization;
}

val discord_read :
  base_path:string -> meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  requested:string option -> (discord_read, channel_selection_error) result
(** A live read uses the same recipient at selection and at each request.
    Learn an unrecorded thread parent before selecting. An exact channel
    takes precedence over its parent and the parent over its server. *)

val checked_discord_read :
  discord_read -> token:string ->
  (unit -> ('a, Discord_rest_client.error) result) ->
  ('a, Discord_rest_client.error) result
(** Check the recipient and current bot again before releasing a response. *)

val discord_reaction_channel :
  meta:keeper_meta -> ?continuation_channel:Keeper_continuation_channel.t -> string option ->
  (string, channel_selection_error) result

val slack_reaction_channel :
  meta:keeper_meta -> ?continuation_channel:Keeper_continuation_channel.t -> string option ->
  (string, channel_selection_error) result

val authorize_slack_tool :
  ?check:
    (keeper:string -> token:string -> Keeper_continuation_channel.t -> unit -> bool) ->
  keeper:string ->
  token:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  unit ->
  bool
