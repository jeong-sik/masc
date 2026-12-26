(** What a turn has on Slack while it streams: the open message, its cards and text, and how each call on it ended. *)

val text_chunks : String.t -> Slack_chat_stream.chunk list

val max_cards_per_message : int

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

val stream_refusal : Slack_chat_stream.error -> stream_refusal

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

type plan_phase =
  | Plan_working
  | Plan_awaiting_approval
  | Plan_awaiting_dashboard_approval
  | Plan_completed

val plan_chunk : plan_phase -> Slack_chat_stream.chunk
(** The title of the plan block for this phase. *)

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

val stream_response : stream -> Keeper_chat_events.text_response option

val stream_has_markdown : stream -> bool

val stopped_by_person : open_stream -> stream
(** The same message, now that Slack takes no more appends to it. *)

val same_preview_wire : target_wire:string -> String.t -> bool

val preview_observation : stream -> target_wire:string -> same_wire:(string -> bool) -> Connector_laws.preview_observation

type stream_end =
  | Ended_as_asked
  | Refused
      (* None of the final payload landed. The transport tracks closure. *)
  | Withdrawn of Keeper_chat_slack_post.error
      (* The rest cannot be sent. Cleanup has accounted for any preview
         that may still be visible. *)
  | Failed of Keeper_chat_slack_post.error

type plain_reason =
  | No_stream
  | After_refusal

type head_delivery =
  | Head_sent of (unit, Keeper_chat_slack_post.error) result
  | Head_unconfirmed of Keeper_chat_slack_post.error
      (* The preview may have delivered the first piece. Independent
         blocks and later pieces have not been attempted yet. *)
  | Head_not_sent of plain_reason

val task_chunks : Slack_chat_stream.task list -> Slack_chat_stream.chunk list

val card_is_open : Slack_chat_stream.task -> bool

val card_id : Slack_chat_stream.task -> string

val closed_cards : Slack_chat_stream.task list -> Slack_chat_stream.task list

val task_display_mode_of_chunks : Slack_chat_stream.chunk list -> Slack_chat_stream.task_display_mode option

val log_failed_call : string -> Slack_chat_stream.error -> unit
(** Given the Slack method. *)

val log_failed_delete : what:string -> string -> Keeper_chat_slack_post.error -> unit
(** Given what the message was, and its [ts]. *)
