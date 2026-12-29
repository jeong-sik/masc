(** Telegram connector state owned by the native poll loop; no sidecar status
    file or heartbeat age is used as liveness. Bindings use the shared store. *)
include Channel_gate_connector.ROWS

val bind_if :
  still:(Channel_gate_binding_store.binding option -> bool) ->
  channel_id:string ->
  keeper_name:string ->
  actor_name:string ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** {!bind} when [still] holds for the channel's row, as
    {!Channel_gate_binding_store.bind} asks it. *)
val resolve_keeper_for_channel_result : channel_id:string -> (string option, Channel_gate_binding_store.binding_store_error) result
val current_bot_user_id : unit -> int64 option
(** The authenticated bot which owns the current polling cursor, when polling. *)

val record_poll_ok : bot_user_id:int64 -> next_offset:int64 option -> unit
val record_error : string -> unit
val record_not_configured : unit -> unit
val record_starting : unit -> unit
(** The poll-state setters call [Gate_connector_announce.changed] when
    the state changes in what the connector list draws: polling or not, the
    bot, the error. A new offset alone does not. *)
val chunks : string -> (string list, Telegram_rest_client.error) result
(** Lossless UTF-8 chunks within Telegram's documented text limit. *)
type send_error =
  | Api_failure of Telegram_rest_client.error
  | Partial_delivery of {sent_messages:(int64 * int) list;cause:Telegram_rest_client.error}


type delivery_delay =
  { retry_at : float
  ; retry_after : int
  ; sent_messages : (int64 * int) list
  ; remaining_parts : int
  }
(** A provider-directed pause. [retry_at] is on the supplied clock.
    Confirmed receipts are in delivery order. The refused part is still
    included in [remaining_parts]. *)

val pp_send_error : Format.formatter -> send_error -> unit
val send_message :
  ?post:Telegram_rest_client.post -> clock:[> float Eio.Time.clock_ty] Eio.Resource.t ->
  bot_user_id:int64 -> chat_id:int64 -> message_thread_id:int option -> direct_messages_topic_id:int64 option ->
  reply_to_message_id:int option -> html:bool -> messages:string list ->
  check_resume:(unit -> (unit, string) result) -> ?on_delayed:(delivery_delay -> unit) ->
  ?on_posted:(string -> unit) -> unit -> (unit, send_error) result
(** Resolve the current credential and verify getMe against the persisted bot
    route before any send. [messages] are prepared chunks with complete formatting;
    an empty list is refused. Partial successes retain their message IDs.
    [on_posted] gets each message's text once Telegram has placed it at the route
    asked for and before the next one is sent; a message placed elsewhere is only
    in the error. A confirmed flood refusal parks this fiber until the
    requested time. [check_resume] must recheck the original binding. The
    credential and bot are read again before the unsent suffix resumes.
    Cancellation ends the wait. No detached worker outlives the caller and
    an uncertain transport error never causes a replay. *)
