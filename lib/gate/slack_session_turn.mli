(** In-process lifetime of a Slack thread's agent status. Only writes that
    set session status share a lock. Threads of different installations are
    independent. No bot token is stored. *)

type t

val with_turn :
  keeper_name:string ->
  token:string ->
  channel_id:string ->
  thread_ts:string option ->
  (t option -> 'a) ->
  'a
(** Register for the duration of the adapter. No verified thread gives
    [None]. Every actual delivery still checks the live installation. *)

val update :
  t option ->
  previous:Slack_chat_stream.session_status option ->
  requested:Slack_chat_stream.session_status ->
  (status:Slack_chat_stream.session_status -> (unit, 'e) result) ->
  (unit, 'e) result
(** Suppress duplicate updates and updates by retired turns. Decide and send
    under the same thread lock as [close], including a rate-limit retry. *)

val stop :
  t option ->
  requested:Slack_chat_stream.session_status ->
  (status:Slack_chat_stream.session_status -> (unit, 'e) result) ->
  (unit, 'e) result
(** A retired turn must still end its own stream, preserving the close or a
    newer turn's acknowledged state. *)

val close :
  keeper_name:string ->
  token:string ->
  channel_id:string ->
  thread_ts:string ->
  (unit -> (unit, Slack_chat_stream.error) result) ->
  (unit, Slack_chat_stream.error) result
(** Only a confirmed close affects turns, and only the ones already
    registered when close was requested. *)
