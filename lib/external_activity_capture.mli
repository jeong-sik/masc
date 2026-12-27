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
  External_activity.channel ->
  (?source:External_activity.chat_source -> ?uploads:Connector_upload.t list ->
   External_activity.interaction -> unit)
(** Capture before admission or dispatch so reassignment during a send
    cannot attribute the result to a later owner. Without [key], a new
    observation identifies this one transport attempt. [source] names where
    the Keeper's own record keeps the message, never the message itself. It
    is given with the result because a post's record exists only after the
    send. [uploads] are the final reports in request order. *)

val webhook :
  base_path:string -> connection:Lane_webhook_binding.connection ->
  key:string -> at:float ->
  ?receipt_id:string -> ?arrival:External_activity_arrival.t ->
  ?detail:External_activity.detail_code -> External_activity.webhook -> unit

val decision :
  base_path:string -> keeper:string -> approval_id:string -> tool:string ->
  (asked_at:float -> at:float -> Keeper_chat_events.approval_settlement -> unit)
(** Capture the private principal before consulting a prior decision.
    [asked_at] is the prompt time, or the start of the retry when a spent
    answer was withheld before the gate could publish a prompt. *)

val gate_identity :
  base_path:string -> keeper:string -> provider_id:string -> remote_name:string ->
  (approval_id:string -> unit)
(** Bind the owner before an identity call. Observe only a deferred Gate ID. *)
