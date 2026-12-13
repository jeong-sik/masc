(** Passive observation after the connector has accepted a message or
    reported an actual send. Do not pass message text or transport errors. *)
val install : sw:Eio.Switch.t -> unit
(** The server's bounded metadata queue takes disk I/O off delivery fibers.
    Standalone calls without a server switch write their observations inline. *)

val room : Surface_ref.t -> string option
(** Only channel names on Slack and Discord, never DM addresses. *)

val post_channel :
  [ `Slack | `Discord ] -> channel_id:string ->
  Keeper_continuation_channel.t option -> External_activity.channel
(** A reply or explicit post can inherit a tenant only from a continuation
    on the exact same service and channel. No matching continuation or
    recorded workspace means an unattributed post on the target service. *)

val reply_key : operation_id:string -> first_seq:int -> string
(** One visible reply per journal segment. Resuming a pending operation
    starts a new segment, while a duplicate report keeps the same key. *)

val chat :
  base_path:string -> keeper:string -> ?room:string -> ?key:string ->
  External_activity.channel -> (External_activity.interaction -> unit)
(** Capture before admission or dispatch so reassignment during a send
    cannot attribute the result to a later owner. Without [key], a new
    observation identifies this one transport attempt. *)

val webhook :
  base_path:string -> connection:Lane_webhook_binding.connection ->
  key:string -> at:float ->
  ?receipt_id:string -> ?detail:External_activity.detail_code ->
  External_activity.webhook -> unit
