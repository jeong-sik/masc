(* An answer that is only charts has no text to stream. *)
let text_chunks wire =
  if String.equal wire "" then [] else [ Slack_chat_stream.Markdown_text wire ]

(* Slack keeps at most this many distinct task cards on one message and drops
   the rest with only a warning (chat.startStream, Limits). *)
let max_cards_per_message = 50

(* What a failed stream call left on Slack. *)
type stream_refusal =
  | Ended_by_slack
      (* Slack ends a stream 10 minutes after it starts, however often it was
         appended to. *)
  | Method_paused
      (* Slack applied nothing and a smaller payload cannot lift a 429. *)
  | Applied_nothing
      (* Slack refused the call and applied none of it, so what it carried can
         still go out another way. *)
  | Stop_delivery of Keeper_chat_slack_post.error
      (* Rechecking access has already stopped this delivery. *)
  | Maybe_applied of Keeper_chat_slack_post.error
      (* Slack may have applied part of the call, so it is not sent again. *)

let stream_refusal = function
  | Slack_chat_stream.Not_in_streaming_state -> Ended_by_slack
  | Slack_chat_stream.Rate_limited _ -> Method_paused
  | Slack_chat_stream.Stopped_by_user
  | Slack_chat_stream.Streaming_mode_mismatch
  | Slack_chat_stream.Rejected _ -> Applied_nothing
  | Slack_chat_stream.Transport (Slack_rest_client.Delivery_withdrawn as error) ->
    Stop_delivery error
  | Slack_chat_stream.Transport
      ((Slack_rest_client.Network _ | Keeper_chat_slack_post.Http_status _ | Keeper_chat_slack_post.Slack_api _ | Keeper_chat_slack_post.Other _) as error) ->
    (match Slack_rest_client.send_effect error with
     | Not_sent | Refused _ -> Applied_nothing
     | Maybe_sent -> Maybe_applied error)
  | Slack_chat_stream.Server_error _ as error -> Maybe_applied (Keeper_chat_slack_post.error_of_stream error)

type stream_transport =
  { start_stream :
      chunks:Slack_chat_stream.chunk list -> (string, Slack_chat_stream.error) result
  ; append_stream :
      ts:string ->
      chunks:Slack_chat_stream.chunk list ->
      (unit, Slack_chat_stream.error) result
  ; stop_stream :
      wait:Slack_chat_stream.rate_limit_wait ->
      ts:string ->
      chunks:Slack_chat_stream.chunk list ->
      blocks:Yojson.Safe.t list ->
      session_status:Keeper_chat_slack_post.session_status ->
      (unit, Slack_chat_stream.error) result
  ; delete_stream : ts:string -> (unit, Keeper_chat_slack_post.error) result
  }

(* What the turn has on Slack. [card_ids]: the distinct cards a message
   holds; [has_plan] records whether [chat.startStream] opened the message in
   [Task_display_plan] mode; [text_state] tracks the exact markdown wire prefix
   already sent on this message so [Run_finished] can append only the suffix or
   replace on divergence. *)
type plan_phase =
  | Plan_working
  | Plan_awaiting_approval
  | Plan_awaiting_dashboard_approval
  | Plan_completed

let plan_title = function
  | Plan_working -> "Working on tools"
  | Plan_awaiting_approval -> "Waiting for approval"
  | Plan_awaiting_dashboard_approval -> "Waiting for approval in the dashboard"
  | Plan_completed -> "Completed"

let plan_chunk phase = Slack_chat_stream.Plan_update { title = plan_title phase }

type stream_text_state =
  | No_text
  | Streaming_text of
      { response : Keeper_chat_events.text_response
      ; wire : string
      }
  | Text_uncertain of
      { response : Keeper_chat_events.text_response
      ; wire : string
      ; confirmed : string option
      ; error : Keeper_chat_slack_post.error
      }

type open_stream =
  { ts : string
  ; card_ids : string list
  ; has_plan : bool
  ; plan_phase : plan_phase option
  ; text_state : stream_text_state
  }

type stream =
  | Not_started
  | Open of open_stream
  | Stopped_by_user of
      { ts : string
      ; has_plan : bool
      ; plan_phase : plan_phase option
      ; text_state : stream_text_state
      }
      (* The person pressed stop, and Slack takes no more appends. Stopping
         the stream still works; it carries no card (RFC §3.3). *)
  | Finished
      (* The run ended its stream, or deleted it. *)
  | Unconfirmed_preview of
      { response : Keeper_chat_events.text_response option
      ; wire : string
      ; before_append : string option
      ; error : Keeper_chat_slack_post.error
      }
      (* The text may remain in Slack after a lost start or failed deletion.
         Retiring a response removes its claim to a prefix. If Slack did
         not acknowledge the append, either version may still be visible. *)
  | Unavailable
      (* Slack refused to start a stream, or the turn has no thread or
         recipient to stream to: the reply goes out as a plain message. *)

let stream_response = function
  | Unconfirmed_preview { response; _ } -> response
  | Open { text_state = Streaming_text { response; _ } | Text_uncertain { response; _ }; _ }
  | Stopped_by_user { text_state = Streaming_text { response; _ } | Text_uncertain { response; _ }; _ } ->
    Some response
  | Open { text_state = No_text; _ }
  | Stopped_by_user { text_state = No_text; _ }
  | Not_started | Finished | Unavailable -> None

let stream_has_markdown stream = Option.is_some (stream_response stream)

let stopped_by_person { ts; card_ids = _; has_plan; plan_phase; text_state } =
  Stopped_by_user { ts; has_plan; plan_phase; text_state }

let same_preview_wire ~target_wire wire =
  String.equal wire (Keeper_chat_slack_text.without_trailing_space target_wire)

(* Capture both possible renderings before file transfer or retirement.
   A confirmed deletion retracts the provisional evidence at the call site. *)
let preview_observation stream ~target_wire ~same_wire =
  let prefix wire = String.starts_with ~prefix:wire target_wire in
  let uncertain wire before_append =
    let accepted_prefix = Option.exists prefix before_append in
    let accepted_exact = Option.exists same_wire before_append in
    Connector_laws.Uncertain_preview (accepted_prefix, prefix wire, accepted_exact, same_wire wire)
  in
  match stream with
  | Open { text_state = Streaming_text { wire; _ }; _ }
  | Stopped_by_user { text_state = Streaming_text { wire; _ }; _ } ->
    Connector_laws.Accepted_preview (prefix wire, same_wire wire)
  | Unconfirmed_preview { wire; before_append; _ } -> uncertain wire before_append
  | Open { text_state = Text_uncertain { wire; confirmed; _ }; _ }
  | Stopped_by_user { text_state = Text_uncertain { wire; confirmed; _ }; _ } ->
    uncertain wire confirmed
  | Open { text_state = No_text; _ }
  | Stopped_by_user { text_state = No_text; _ }
  | Not_started | Finished | Unavailable -> No_preview

(* How the run's last call on its stream went. *)
type stream_end =
  | Ended_as_asked
  | Refused
      (* None of the final payload landed. The transport tracks closure. *)
  | Withdrawn of Keeper_chat_slack_post.error
      (* The rest cannot be sent. Cleanup has accounted for any preview
         that may still be visible. *)
  | Failed of Keeper_chat_slack_post.error

(* Whether the reply's first piece went out on the stream. *)
(* Why the reply's first piece goes as a plain message. *)
type plain_reason =
  | No_stream
  | After_refusal
      (* Slack refused a stream call that may have carried the feedback
         buttons, so the message goes without them. *)

type head_delivery =
  | Head_sent of (unit, Keeper_chat_slack_post.error) result
  | Head_unconfirmed of Keeper_chat_slack_post.error
      (* The preview may have delivered the first piece. Independent
         blocks and later pieces have not been attempted yet. *)
  | Head_not_sent of plain_reason

let task_chunks tasks =
  List.map (fun task -> Slack_chat_stream.Task_update task) tasks

let card_is_open (task : Slack_chat_stream.task) =
  match task.status with
  | Slack_chat_stream.Task_in_progress -> true
  | Slack_chat_stream.Task_complete | Slack_chat_stream.Task_error -> false

let card_id (task : Slack_chat_stream.task) = task.id

let closed_cards tasks = List.filter (fun task -> not (card_is_open task)) tasks

let task_display_mode_of_chunks chunks =
  if
    List.exists
      (function
        | Slack_chat_stream.Task_update _ | Slack_chat_stream.Plan_update _ -> true
        | Slack_chat_stream.Markdown_text _ -> false)
      chunks
  then Some Slack_chat_stream.Task_display_plan
  else None

let log_failed_call method_name error =
  Log.Keeper.warn "keeper_chat_slack: %s failed: %s" method_name
    (Format.asprintf "%a" Slack_chat_stream.pp_error error)

let log_failed_delete ~what ts error =
  Log.Keeper.warn "keeper_chat_slack: chat.delete of %s %s failed: %s" what ts
    (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error)
