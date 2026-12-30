(** Pure immutable TEA sub-store for Multi-Account Personal Keepers
    ([/api/v1/auth/keepers*], [Manage_own_keeper]).

    An epoch change discards pending mutations whose replies can no longer be
    applied. Token swaps/clears and logout also purge the cached personal data.
    HTTP 403 scope denials
    ([Pat_scope_lacks_own_keeper]) arm a non-retryable guard so background view
    fetches never loop. *)

open Masc_tui_core
open Masc_tui_protocol

type ephemeral_turn = {
  keeper_id : string;
  message : string;
  answer : Wire_personal_keepers.turn_answer;
}

type conversation_listing = {
  listed_keeper_id : string;
  current_id : string option;
  summaries : Wire_personal_keepers.conversation_summary list;
}
(** The conversations a Keeper had at the last answered read. Kept apart from
    [conversation] so that one conversation that cannot be read leaves the way
    to the others. *)

type t = {
  keepers : Wire_personal_keepers.personal_keeper list Observed.t;
  own_keeper_forbidden : string option;
  selected_keeper_idx : int;
  selected_keeper_id : string option;
  conversation : (string * Wire_personal_keepers.conversation_snapshot) Observed.t;
  conversation_listing : conversation_listing option;
  requested_conversation_id : string option;
  selected_conv_idx : int;
  conversation_forbidden : string option;
  ephemeral_turns : ephemeral_turn list;
  turn_in_flight : (string * string) option;
  last_turn_error : (string * string) option;
  turn_retry_drafts : (string * string) list;
  delete_armed_conv_id : string option;
  delete_in_flight : string option;
  (** [Some cid] while a [DELETE /api/v1/auth/keepers/conversation/<cid>]
      request is in flight; [None] when no conversation deletion is pending. *)
  last_delete_notice : string option;
  transcript_scroll : int;
}

val empty : t
val purge : t -> t
val mark_stale : t -> t

val keepers_list : t -> Wire_personal_keepers.personal_keeper list
val selected_keeper : t -> Wire_personal_keepers.personal_keeper option
val selected_keeper_id : t -> string option
val conversation_for_selected : t -> Wire_personal_keepers.conversation_snapshot option
val listing_for_selected : t -> conversation_listing option
(** The list to draw and to step through with [[] and []]. It stays when
    {!conversation_for_selected} is [None] after a failed read, and goes when
    the Keeper changes or the read is refused for lack of permission. *)

type turn_target = Refresh_current | Compose_with of string option

val turn_target_for_selected : t -> turn_target
(** A fresh snapshot for the selected Keeper can bind a turn to its displayed
    current conversation, or to the confirmed absence of a current conversation
    even while history is displayed. *)

val turn_retry_draft : keeper_id:string -> t -> string option
val delete_target_conversation_id : t -> string option
val fallback_history_conversation_id : t -> string option
(** When the selected keeper's conversation snapshot has no active conversation
    ([conversation_id = None] and [current_conversation_id = None]) but retains
    at least one readable ([Deletion_kept]) conversation, return the selected
    (or first) readable conversation ID so the TUI can auto-load its turns
    instead of rendering an empty pane. Never returns a [Deletion_failed] ID. *)
val ephemeral_turns_for : keeper_id:string -> t -> ephemeral_turn list

val apply_keepers :
  observed_at:Clock.Mono.t ->
  Wire_personal_keepers.personal_keeper list ->
  t ->
  t

val apply_conversation :
  observed_at:Clock.Mono.t ->
  keeper_id:string ->
  Wire_personal_keepers.conversation_snapshot ->
  t ->
  t
val reserve_conversation :
  keeper_id:string ->
  conversation_id:string option ->
  read:Observed.read ->
  t ->
  t
(** Record an in-flight conversation GET for [(keeper_id, conversation_id)]
    when it matches the current selection. Preserves a cached snapshot for the
    same Keeper while transitioning failed/empty slots to {!Observed.Loading}. *)

val mark_own_keeper_forbidden : at:Clock.Mono.t -> reason:string -> t -> t
val mark_conversation_forbidden : at:Clock.Mono.t -> reason:string -> t -> t
val clear_forbidden : t -> t

type conv_fetch_target =
  | Fetch_none
  | Fetch_current
  | Fetch_conversation of string

val select_keeper_by_id : string -> t -> t
val move_keeper_selection : delta:int -> t -> t
val select_conversation_by_delta : delta:int -> t -> t * conv_fetch_target
val set_requested_conversation : string option -> t -> t
val you_prefix : Say.t
(** What stands in front of the operator's own message in a transcript. *)

val wrap_transcript_text :
  width:int -> prefix:string -> cont_prefix:string -> string -> string list
(** Scrub secrets, strip control/escape sequences once, and wrap text on UAX #29
    grapheme boundaries with [prefix] on the first row and [cont_prefix] on
    continuation rows. Shared by transcript rendering and scroll bounds. *)
val keeper_list_window : total:int -> avail:int -> selected:int -> int * int
(** Compute [(start_idx, visible_count)] keeping [selected] in view when drawing
    [total] personal Keepers in [avail] rows. *)
val max_transcript_scroll : lang:Say.lang -> pane_w:int -> pane_h:int -> t -> int
val scroll_transcript : ?max_scroll:int -> delta:int -> t -> t

val start_turn_in_flight : keeper_id:string -> preview:string -> t -> t
val finish_turn_ok :
  keeper_id:string ->
  message:string ->
  Wire_personal_keepers.turn_answer ->
  t ->
  t
val finish_turn_error : keeper_id:string -> reason:string -> t -> t

val finish_turn_conflict : keeper_id:string -> message:string -> reason:string -> t -> t

val arm_delete : conversation_id:string -> t -> t
val disarm_delete : t -> t
(** Release mutation guards when the HTTP reply epoch changes and mark the
    conversation for reread during the next authorized view fetch. *)
val detach_epoch_mutations : t -> t
val start_delete_in_flight : conversation_id:string -> t -> t
val finish_delete_in_flight : t -> t
val set_delete_notice : string option -> t -> t
