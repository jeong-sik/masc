(** Per-Keeper persistent Composer draft map, honest pending transmission
    lifecycle ([tui-chat-design/SKILL.md]), [Steer | Follow_up] delivery mode,
    Voice PTT state, and [/btw] ephemeral side-query state.

    Drafts are preserved across every workspace, dive, and overlay switch. *)

open Masc_tui_core
open Masc_tui_protocol

module String_map : Map.S with type key = string

type delivery_mode =
  | Mode_direct
  | Mode_follow_up
  | Mode_steer

type tx_state =
  | Queued
  | Sending
  | Pending_processing
  | Confirming_delivery
  | No_operation_record
  | Interrupting
  | Delivered
  | Failed_retryable of { reason : string }

type returned_message = {
  request_id : string;
  body : string;
  files : Wire_attachment.t list;
}

type pending_message = {
  request_id : string;
  keeper : string;
  body : string;
  attachments : Wire_attachment.t list;
  mode : delivery_mode;
  pending_control_token : string option;
  operation_id : string option;
  batch_execution_id : Keeper_chat_operation.Operation_id.t option;
  state : tx_state;
  created_at : Clock.Mono.t;
  updated_at : Clock.Mono.t;
}
(** Session-owned transmission. The operation id from acceptance identifies
    it on the server. Visible history rows own their own delivery evidence. *)

type keeper_draft = {
  text : string;
  cursor : int;
  preferred_mode : delivery_mode;
  attachments : Wire_attachment.t list;
  uploading_count : int;
  returned : returned_message option;
      (** The message that {!take_back} put here, as it was. While nobody
          changes it, sending it again is the same request, so the server
          cannot run it twice. *)
}

type voice_phase =
  | Voice_off
  | Voice_recording of {
      started_at : Clock.Mono.t;
      levels : float list;
      elapsed_s : float;
    }
  | Voice_transcribing
  | Voice_error of string

type voice_capabilities = {
  recorder_available : bool;
  recorder_cmd : string option;
  stt_available : bool;
}

type btw_status =
  | Btw_idle
  | Btw_sending of {
      request_id : string;
      keeper : string;
      prompt : string;
      started_at : Clock.Mono.t;
      last_position : Chat_frame_position.t option;
    }
  | Btw_streaming of {
      request_id : string;
      keeper : string;
      prompt : string;
      buffer : string;
      ownership : Cut_reply.ownership;
      last_position : Chat_frame_position.t option;
    }
  | Btw_answered of { keeper : string; prompt : string; reply : string }
  | Btw_failed of { keeper : string; prompt : string; reason : string }

type popup_context =
  | Slash_command of string
  | Slash_argument of { command : string; query : string }
  | Mention of { start : int; query : string }

type board_attachments = private {
  files : Wire_attachment.t list;
  pending_uploads : int list;
}

type t = {
  active_keeper : string option;
  focused : bool;
  by_keeper : keeper_draft String_map.t;
  pending_txs : pending_message list;
  next_request_seq : int;
  voice : voice_phase;
  voice_target_keeper : string option;
  voice_cancels_unanswered : int;
      (** Until the runner answers a cancel, what it reports is about a
          recording that is over. *)
  voice_caps : voice_capabilities option;
  btw : btw_status;
  popup_choice : (popup_context * string) option;
  popup_dismissed : bool;
}

val empty_keeper_draft : keeper_draft
val empty : t

val equal_delivery_mode : delivery_mode -> delivery_mode -> bool
val equal_tx_state : tx_state -> tx_state -> bool
val absence_notice : pending_message -> Say.t

val unsent_notice : pending_message -> Say.t option
(** What became of a message that nobody works on any more: why it failed, or
    that the server has no status record of it. *)

val tx_state_label : tx_state -> Say.t option
(** Pending-turn label for a draft transmission state. Delegates shared states
    to {!Masc_tui_ui.Composer.pending_tx_label} (SSOT) and defines only the
    {!Drafts}-specific {!No_operation_record} label locally. *)

val target_keeper_key : t -> string
val draft_for : keeper:string -> t -> keeper_draft
val current_draft : t -> keeper_draft

val set_active_keeper : string -> t -> t
(** Switch active composer target while preserving the previous keeper's draft. *)

val set_focus : bool -> t -> t
val is_focused : t -> bool
val has_non_empty_draft : t -> bool
val current_draft_is_multiline : t -> bool
val other_keepers_draft_count : t -> int

val insert_text : string -> t -> t
val set_current_text : string -> t -> t
val set_current_text_and_cursor : text:string -> cursor:int -> t -> t
val insert_newline : t -> t

val edit : Masc_tui_term.Text_cursor.edit -> t -> t
(** Edits the active keeper's draft at its cursor. With nothing typed,
    [Backspace] takes the last attachment. *)

val clear_current_draft_text : t -> t
(** Clear only the active keeper's draft text and cursor, preserving draft
    attachments and [uploading_count]. Use for slash-command dispatch, bare
    [@mention] target switching, and popup completion. *)
val clear_current_draft_all : t -> t
(** Clear the active keeper's draft text, cursor, and draft attachments
    (preserving [uploading_count] so in-flight uploads remain tracked). Use
    only for explicit [/clear] or full draft consumption. *)
val set_keeper_draft_slot :
  ?returned:returned_message ->
  keeper:string ->
  text:string ->
  cursor:int ->
  attachments:Wire_attachment.t list ->
  uploading_count:int ->
  t ->
  t
(** Atomically set a keeper's draft text, cursor, attachments, upload count and
    the message it is, while preserving [preferred_mode]. Used by [@keeper msg]
    routing to move sender attachments without losing the target keeper's
    existing draft. *)

val add_attachment : keeper:string -> Wire_attachment.t -> t -> t
val remove_last_attachment : t -> t * Wire_attachment.t option
val remove_attachment_at : int -> t -> t * Wire_attachment.t option
val clear_attachments : t -> t * int
val inc_uploading : keeper:string -> t -> t
val dec_uploading : keeper:string -> t -> t

val empty_board_attachments : board_attachments
val begin_board_upload : upload_id:int -> board_attachments -> board_attachments
val finish_board_upload :
  upload_id:int -> (Wire_attachment.t, string) result ->
  board_attachments -> board_attachments option
(** A result belongs to its open form only while this upload is pending. *)
val clear_pending_board_uploads : board_attachments -> board_attachments * int
(** Drop pending board upload IDs whose replies belonged to a closed epoch
    while keeping already attached [files]. Returns the updated attachments and
    the number of pending uploads cleared. *)

val popup_choice : context:popup_context -> t -> string option
(** The trigger explicitly chosen in this context, if any. *)
val choose_popup : context:popup_context -> trigger:string -> t -> t
val dismiss_popup : t -> t

val enqueue_submission :
  now:Clock.Mono.t ->
  keeper:string ->
  mode:delivery_mode ->
  t ->
  (t * pending_message) option
(** Atomically consume the non-blank draft for [keeper] and create a
    {!Queued} transmission record. Its [request_id] is a new one, or the one the
    message had when it comes back unchanged from {!take_back}. Returns [None]
    when the draft is blank. *)

val mark_sending : ?control_token:string -> now:Clock.Mono.t -> request_id:string -> t -> t

val pending_steer_control : keeper:string -> operation_id:string -> t -> string option
(** Only the unacknowledged Steer from this transmission holds the token
    captured for its admission. Never substitute the latest Keeper token. *)

val mark_queued :
  now:Clock.Mono.t ->
  request_id:string ->
  operation_id:string option ->
  t ->
  t
(** Record a queued receipt for a submission awaiting acceptance or confirmation.
    Later queued receipts preserve an observed start, interrupt or terminal state. *)

val mark_accepted :
  now:Clock.Mono.t ->
  request_id:string ->
  operation_id:string option ->
  t ->
  t
(** Transition a submission to {!Pending_processing} on server acceptance/run. *)

val recover_queued_operations :
  now:Clock.Mono.t ->
  requested_at:Clock.Mono.t ->
  keeper:string ->
  is_queued:(string -> bool) ->
  t ->
  t
(** Recover this Keeper's absent submissions whose exact IDs appear in a
    queue observation started at or after their last local update. *)

val mark_operation_absent :
  now:Clock.Mono.t -> requested_at:Clock.Mono.t -> keeper:string -> operation_id:string -> t -> t
(** Retain a scoped absence observation for a nonterminal send. A receipt
    started before newer local acceptance cannot displace it. *)

val mark_confirming : now:Clock.Mono.t -> request_id:string -> t -> t
(** Transition a submission to {!Confirming_delivery} while awaiting persisted
    history confirmation. *)

val set_operation_interrupting :
  now:Clock.Mono.t ->
  keeper:string ->
  operation_id:string ->
  interrupting:bool ->
  t ->
  t
(** Mark or release the submission identified by the interrupt POST. *)

val is_operation_interrupting : keeper:string -> operation_id:string -> t -> bool

val downgrade_mode_to_follow_up : request_id:string -> t -> t
(** Downgrade a [Mode_steer] submission to [Mode_follow_up] when server
    acceptance reports stale control token queueing. *)

val mark_delivered :
  now:Clock.Mono.t ->
  request_id:string ->
  keeper:string ->
  body:string ->
  t ->
  t
(** Transition only the entry matching exact [(request_id, keeper, body)]
    identity to {!Delivered}. *)

val mark_failed_retryable :
  now:Clock.Mono.t -> request_id:string -> reason:string -> t -> t

val remove_tx : request_id:string -> t -> t
(** Remove a settled transmission entry (e.g. once both user prompt and
    [Role_request_failure] are durably persisted in history). *)

val dismiss_notices_for_keeper : keeper:string -> t -> t * int
(** Dismiss failure and absent-status notices for the Keeper and return their count. *)

val newest_unsent : keeper:string -> t -> pending_message option
(** The Keeper's last message with an {!unsent_notice}. *)

val take_back : keeper:string -> t -> t option
(** Puts {!newest_unsent} into the Keeper's message box, in front of what is
    written there, and drops its notice. [None] when there is no such message. *)

val active_tx_for_keeper : keeper:string -> t -> pending_message option
(** Return the oldest executing transmission for [keeper] prioritized by
    [Interrupting > Pending_processing > Sending > Confirming_delivery > Queued]. *)

val has_active_tx_for : keeper:string -> t -> bool
val has_unreconciled_tx_for : keeper:string -> t -> bool
val queued_count_for_keeper : keeper:string -> t -> int

val pending_txs_for_keeper : keeper:string -> t -> pending_message list
(** Return pending transmissions for [keeper] in chronological (oldest-first)
    order. *)

val tx_position_for_keeper : keeper:string -> request_id:string -> t -> int option
(** Return the 0-based chronological index of [request_id] among [keeper]'s
    retained transmissions, or [None] if absent. *)

val note_batch_execution :
  request_id:string -> Keeper_chat_operation.Operation_id.t -> t -> t

val is_voice_active : t -> bool

val voice_target : t -> string
(** The Keeper whose draft takes the words. *)

val voice_start_recording : now:Clock.Mono.t -> t -> t
val voice_push_level : float -> t -> t
val voice_tick_elapsed : now:Clock.Mono.t -> t -> t
val voice_set_transcribing : t -> t
val voice_cancel : t -> t
val voice_cancel_answered : t -> t
val voice_set_error : string -> t -> t
val voice_apply_transcript : string -> t -> t
val set_voice_capabilities : voice_capabilities -> t -> t

val start_btw :
  now:Clock.Mono.t -> keeper:string -> prompt:string -> t -> t * string
(** Start an ephemeral [/btw] side-query, returning the updated store and fresh
    [request_id] without touching the keeper's main composer draft. *)

val reset_btw_run : request_id:string -> t -> t
val retire_btw_attempt : request_id:string -> t -> t
val btw_already_applied : request_id:string -> position:Chat_frame_position.t option -> t -> bool
(** [true] when [position] is at or below the last frame the [/btw] path
    applied for [request_id]; resume re-sends from the seq it names. *)
val record_btw_position : request_id:string -> position:Chat_frame_position.t option -> t -> t
val append_btw_delta :
  owner:Wire_chat_journal.text_owner ->
  request_id:string ->
  delta:string ->
  t ->
  t
val set_btw_reply : request_id:string -> reply:string -> t -> t
(** Retain a turn's complete reply while the operation is still open. *)

val finish_btw : request_id:string -> reply:string -> t -> t
val finish_btw_buffered : request_id:string -> t -> t
(** Settle a successful operation with its latest turn's buffered reply. *)

val fail_btw : request_id:string -> reason:string -> t -> t
val clear_btw : t -> t

val detach_streams : now:Clock.Mono.t -> t -> t
(** For a new epoch, whose guard drops the earlier epoch's stream frames:
    every transmission still waiting on its stream ({!Queued}, {!Sending},
    {!Pending_processing}, {!Interrupting}) moves to {!Confirming_delivery} and
    is settled from chat history, and an unanswered [/btw] fails. *)
