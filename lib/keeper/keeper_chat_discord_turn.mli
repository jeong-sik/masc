(** One turn read from its event bus and shown in Discord.

    {!Keeper_chat_discord_message} holds the message that shows the draft and
    then the answer, and {!Keeper_chat_discord_files} what follows it. This
    module decides which event reaches which of them, and how the turn ends. The
    Discord calls are all given. {!Keeper_chat_discord.adapter_loop} gives the
    real ones, and documents what the channel sees. *)

val run :
  ?authorize:Discord_rest_client.authorization ->
  ?reply_to_message_id:string ->
  events:Keeper_chat_events.t ->
  post_message:
    (reply_to_message_id:string option ->
     nonce:Discord_rest_client.nonce ->
     content:string ->
     (string, Discord_rest_client.error) result) ->
  edit_message:
    (message_id:string -> content:string -> (unit, Discord_rest_client.error) result) ->
  delete_message:(message_id:string -> (unit, Discord_rest_client.error) result) ->
  send_message:
    (reply_to_message_id:string option ->
     content:string ->
     (unit, Discord_rest_client.error) result) ->
  send_embed:
    (reply_to_message_id:string option ->
     Discord_rest_client.embed ->
     (unit, Discord_rest_client.error) result) ->
  ?destination:Keeper_chat_discord_media.destination ->
  ?prepare_files:
    (reply_to_message_id:string option ->
     files:(Discord_rest_client.upload * Discord_rest_client.upload list) ->
     (unit -> (string, Discord_rest_client.error) result, string) result) ->
  ?show_activity:(unit -> (unit, Discord_rest_client.error) result) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?base_url:string ->
  ?release_reply:(draft:string -> (unit, string) result) ->
  ?now:(unit -> float) ->
  ?sleep:(float -> unit) ->
  ?fresh_nonce:(unit -> Discord_rest_client.nonce) ->
  ?on_upload:(Connector_upload.t -> unit) ->
  ?on_visible_reply:
    (answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
  ?on_send_result:((unit, Discord_rest_client.error) result -> unit) ->
  unit ->
  unit
(** Read [events] until the run finishes or fails, or the bus closes.

    [authorize] guards every write but [delete_message]. [show_activity] is one
    native typing refresh; its failure is observational and never settles
    [on_send_result]. [now] and [sleep] stand in for the clock in the pace of
    edits and the wait after a 429. Without [sleep] or [clock], a required
    write during a provider pause returns the refusal. [fresh_nonce] names the
    message of each reply. *)
