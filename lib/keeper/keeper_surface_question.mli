(** masc's own post of a recorded question. The question record decides
    whether it still goes. *)

val discord_question_valid :
  base_path:string ->
  keeper_name:string ->
  ask_id:string ->
  channel_id:string ->
  reply_to_message_id:string option ->
  input:Yojson.Safe.t ->
  ((string * Discord_question.t) option, Discord_rest_client.denial * string) result
(** The question with its controls, or [None] when the approved request
    carries none. *)

val slack_question :
  redaction:Keeper_secret_redaction.t ->
  app_team_id:string ->
  channel_id:string ->
  thread_ts:string option ->
  Keeper_ask.ask ->
  (string * Yojson.Safe.t list, string) result

val slack_question_target :
  base_path:string ->
  keeper_name:string ->
  ask_id:string option ->
  channel_id:string ->
  thread_ts:string option ->
  content:string ->
  blocks:Yojson.Safe.t list ->
  ((string * Keeper_continuation_channel.t) option, string) result
(** The app token to post with and where the answer returns to. [None] for a
    post that is no question. *)
