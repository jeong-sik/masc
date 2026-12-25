(** Where a live Keeper turn stands, its badges, and what an interrupt would stop. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

val waiting_words_already_persisted :
  Wire_chat_history.chat_message list -> Fleet_state.chat_stream_buffer -> bool
(** Whether the words this run said before it stopped for an approval are a
    row of their own. The run's stream is still open then. *)

val stream_reply_already_persisted :
  Wire_chat_history.chat_message list -> Fleet_state.chat_stream_buffer -> bool
(** Whether the operation's durable terminal transcript row has arrived. *)

type live_chat_phase =
  | Phase_idle
  | Phase_sending
  | Phase_queued of int
  | Phase_awaiting_turn
  | Phase_thinking
  | Phase_tool_running of string
  | Phase_tool_waiting of string
  | Phase_streaming
  | Phase_turn_running of {
      turn : Wire_keeper_turns.active_turn;
      queued_count : int;
    }
  | Phase_confirming
  | Phase_interrupting
  | Phase_failed of string

val equal_live_chat_phase : live_chat_phase -> live_chat_phase -> bool

val turn_lane_label : Wire_keeper_turns.turn_lane -> Say.t
(** Bilingual label for a Keeper turn lane. *)

val active_turn_short_activity : Wire_keeper_turns.active_turn -> Say.t
(** Concise live activity label for a running Owner-slot turn, derived from
    [turn.preview], and "Running" before the turn has one. *)

val live_turn_elapsed :
  model:Model.t -> keeper:string -> Wire_keeper_turns.active_turn -> Say.t option
(** How long [turn] has run in the chat view. The turn must be current or
    retained through a connected background read, and the wall clock must
    be comparable with its start. *)

type keeper_work_row =
  | Work_status of (Glyph.t * Theme.status_token * Say.t)
  | Work_detail of Say.t

val keeper_work_overview : model:Model.t -> keeper:string -> keeper_work_row list
val animation_frames_per_second : int
val reduce_motion : Model.t -> bool

val progress_glyph : Model.t -> Glyph.t
(** The current progress frame, with a steady glyph under reduced motion. *)

val active_turn_detail_summary : open_work_rendered:bool -> Wire_keeper_turns.active_turn -> Say.t
(** A single-line summary of the observed turn for its header.
    [open_work_rendered] omits activity already displayed in detail rows and
    keeps preparation and failure summaries. *)

val active_turn_preview_tail : Wire_keeper_turns.active_turn -> string option
(** Secret-scrubbed single-line preview snippet from [turn.preview.text_tail],
    or [None] when blank or absent. *)

val live_chat_phase : model:Model.t -> keeper:string -> live_chat_phase
(** Resolve the current chat phase from the Keeper's turn, stream and drafts. *)

val fresh_turn_state : model:Model.t -> keeper:string -> Wire_keeper_turns.keeper_turn_state option
(** Latest current turn observation for this Keeper. [None] means the turn
    dataset is stale, unavailable, or lacks a row for this Keeper. *)

val live_chat_phase_badge :
  model:Model.t -> keeper:string -> (Glyph.t * Theme.status_token * Say.t) option
(** Width-1 geometric glyph, status tone, and bilingual label for an active or
    failed {!live_chat_phase}, or the latest confirmed completion when idle. *)

val live_chat_phase_badges :
  model:Model.t -> keeper:string ->
  (Glyph.t * Theme.status_token * Say.t) option * (Glyph.t * Theme.status_token * Say.t) option
(** The detailed strip and compact header from the same phase and observation.
    Prior successes remain in the detail strip. *)

val show_active_turn_summary :
  model:Model.t -> keeper:string -> Wire_keeper_turns.active_turn -> bool
(** Retain an inline summary when it adds information to the status strip,
    records an attempt failure, or the operator has enabled chat details. *)

val composer_pending_tx_of_phase : live_chat_phase -> Composer.pending_tx
(** Project {!live_chat_phase} onto {!Composer.pending_tx}. *)

val is_phase_interruptible : live_chat_phase -> bool
(** True when {!live_chat_phase} represents an actively executing turn that the
    operator can interrupt. *)

val interrupt_target_pending :
  model:Model.t -> keeper:string -> Cmd.keeper_turn_interrupt_target -> bool

val escape_interrupt_target :
  model:Model.t -> keeper:string -> Cmd.keeper_turn_interrupt_target option
(** The target Esc is allowed to interrupt from the Keeper chat dive.
    [None] leaves Esc available for navigation. *)

val explicit_interrupt_target :
  model:Model.t ->
  keeper:string ->
  Wire_keeper_turns.active_turn option ->
  Cmd.keeper_turn_interrupt_target option

val active_turn_for_progress : model:Model.t -> keeper:String.t -> Masc_tui_protocol.Wire_keeper_turns.active_turn option

val history_msgs_for_keeper : model:Model.t -> keeper:Fleet_state.String_map.key -> Masc_tui_protocol.Wire_chat_history.chat_message list

val has_persisted_failure_for_op : Masc_tui_protocol.Wire_chat_history.chat_message list -> String.t -> bool

val has_persisted_user_for_op : Masc_tui_protocol.Wire_chat_history.chat_message list -> String.t -> body:String.t -> bool
