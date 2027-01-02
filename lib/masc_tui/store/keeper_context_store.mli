(** Per-keeper Context & Turns Inspector + Tool Calls sub-store.

    Stores per-keeper turn records, turn stepper cursor, 6 context sub-tabs
    ([Ctx_composition | Ctx_flow | Ctx_exact_input | Ctx_input_map | Ctx_response
    | Ctx_prompt_blocks]),
    lazy caches for [provider-input], [provider-input/part], [cache-outcome],
    [next-request], [turn-transcript], [call_evidence], [turn_flow],
    [checkpoints], [operator_note], and per-keeper
    [tool-stats] / [tool-calls] / [tool-result] — ALL guarded against stale
    [(keeper, turn_ref)] or [(keeper, execution_id)] responses. *)

open Masc_tui_core
open Masc_tui_protocol

module String_map : Map.S with type key = string
module String_set : Set.S with type elt = string

type tool_result_fetch_params = {
  offset : int;
  max_bytes : int;
  source_id : string option;
}

type tool_result_page_error =
  | Page_continuation_failed of { reason : string; retryable : bool }
  | Page_source_changed of string

val is_binary_encoding : string -> bool
(** True when a [/tool-result] page encoding is [base64] (case-insensitive). *)

type trace_section =
  | Trace_context
  | Trace_tool_calls
  | Trace_metrics_logs
  | Trace_runtime
  | Trace_causal

type context_subtab =
  | Ctx_composition
  | Ctx_flow
  | Ctx_exact_input
  | Ctx_input_map
  | Ctx_response
  | Ctx_prompt_blocks
      (** The selected turn's prompt blocks, turn-indexed capture text,
          system prompt, extra context, and turn-to-turn unified diff. *)

type prompt_blocks_mode =
  | Prompt_mode_block_text
  | Prompt_mode_block_diff
  | Prompt_mode_system_prompt
  | Prompt_mode_assembled

type prompt_diff_line_tone =
  | Diff_tone_header
  | Diff_tone_hunk
  | Diff_tone_added
  | Diff_tone_removed
  | Diff_tone_context
  | Diff_tone_meta

type logs_subview =
  | Logs_metrics
  | Logs_sandbox

type github_login_session = {
  running : bool;
  device_url : External_url.t option;
  device_code : string option;
  output_lines : string list;
  error : string option;
}

type operator_note_writes =
  | No_note_writes
  | One_note_write
  | Overlapping_note_writes of int

type note_write_settlement = Isolated_note_write | Await_note_writes | Reread_note

(** When a pending login is read again without an announcement. *)
type oauth_reads = {
  window_end_ns : int64 option;
      (** The end of the consent window the server named. The server does not
          announce it, so the login is read then. *)
  retry_at_ns : int64 option;
      (** A read owed after a failed one. *)
  failed_reads : int;
      (** Failed reads in a row. Each one doubles the wait before the next,
          up to a cap; a read that answers resets it. *)
}

(** A login in progress and its read schedule. The schedule lives in the
    login, so a Keeper without a login has none. *)
type oauth_pending_login = {
  login : Wire_keeper_oauth.oauth_login_result;
  reads : oauth_reads;
}

(** A row of the identity tab, by what it names. Rows come and go as
    accounts are attached and detached, so a selection kept by position would
    slide onto another row. *)
type identity_row =
  | Identity_row_service of string
  | Identity_row_account of { provider : string; account : string }
  | Identity_row_github

type prompt_read =
  | Prompt_index
  | Prompt_detail of string
  | Prompt_comparison of string * string

type keeper_state = {
  trace_section : trace_section;
  runtime_trace_scroll_offset : int;
  causal_waterfall : (string * Wire_causal_waterfall.waterfall) Observed.t;
  causal_waterfall_generation : int;
  causal_waterfall_auth_denied : bool;
  causal_waterfall_scroll_offset : int;
  pinned_causal_turn_ref : string option;
      (** Explicit [turn_ref] pinned for [Trace_causal] (for example, jumped to
          from [Infra > Repos & Changes]). Overrides [selected_turn_ref] until
          cleared on turn step ([< >]), leaving [Keepers] / switching Keeper /
          normal Keeper jump, account switch, RBAC purge,
          {!clear_causal_waterfalls}, or {!clear_epoch_logins}. *)
  turn_records : Wire_turn_records.turn_records_page Observed.t;
  selected_turn_idx : int;
  subtab : context_subtab;
  provider_input : (string * Wire_turn_records.provider_input_manifest) Observed.t;
  provider_input_auth_denied : bool;
  absent_provider_input_ref : string option;
  selected_part_idx : int;
  part_content :
    (string * int * Wire_turn_records.provider_input_part_content) Observed.t;
  cache_outcome : (string * Keeper_cache_outcome_reading.reading) Observed.t;
  absent_cache_outcome_ref : string option;
  next_request : Wire_turn_forecast.next_request_forecast Observed.t;
  next_request_absent : bool;
  prompt_index_generation : int;
  prompt_detail_generation : int;
  prompt_diff_generation : int;
  prompt_captures : Wire_prompt_capture.prompt_capture_index Observed.t;
  prompt_captures_absent : bool;
  prompt_capture_auth_denied : bool;
  prompt_capture : (string * Wire_prompt_capture.prompt_capture) Observed.t;
  absent_prompt_capture_ref : string option;
  compare_turn_ref : string option;
      (** Explicit base [turn_ref] for diffing against [selected_turn_ref].
          [None] selects the immediately preceding captured turn. *)
  prompt_diff :
    (string * string * Wire_prompt_capture.prompt_diff) Observed.t;
  absent_prompt_diff_pair : (string * string) option;
  prompt_blocks_mode : prompt_blocks_mode;
  selected_block_idx : int;
  turn_transcript : (string * Wire_turn_records.turn_transcript) Observed.t;
  absent_transcript_ref : string option;
  call_evidence : (string * Wire_keeper_tool_calls.tool_call_entry list) Observed.t;
  call_evidence_auth_denied : bool;
  absent_call_evidence_ref : string option;
  turn_flow : (string * Wire_turn_records.turn_flow) Observed.t;
  absent_turn_flow_ref : string option;
  flow_generation : int;
  flow_cursor : string option;
  newer_flow_pages : (string option * (string * Wire_turn_records.turn_flow) Observed.t) list;
  checkpoints : Wire_keeper_checkpoints.keeper_checkpoints_inventory Observed.t;
  checkpoints_auth_denied : bool;
  checkpoints_absent : bool;
  last_purge_preview : Wire_keeper_checkpoints.checkpoint_purge_result option;
  operator_note : Wire_keeper_control.keeper_operator_note Observed.t;
  operator_note_absent : bool;
  operator_note_read_after : Clock.Mono.t;
  operator_note_writes : operator_note_writes;
  scroll_offset : int;
  tool_stats : Wire_keeper_tool_calls.keeper_tool_stats Observed.t;
  tool_stats_absent : bool;
  tool_calls : Wire_keeper_tool_calls.keeper_tool_calls_page Observed.t;
  tool_calls_auth_denied : bool;
  tool_calls_absent : bool;
  selected_call_idx : int;
  call_scroll_offset : int;
  call_detail_scroll_offset : int;
  tool_result : (string * Wire_keeper_tool_calls.tool_result_response) Observed.t;
  tool_results : Wire_keeper_tool_calls.tool_result_response Observed.t String_map.t;
  tool_result_cache_order : string list;
  tool_result_inflight : String_set.t;
  tool_result_page_errors : tool_result_page_error String_map.t;
  tool_result_auth_denied : bool;
  metrics : Wire_keeper_metrics.keeper_metrics_snapshot Observed.t;
  sandbox_logs : Wire_keeper_metrics.keeper_sandbox_logs Observed.t;
  logs_subview : logs_subview;
  logs_scroll_offset : int;
  oauth_attached : Wire_keeper_oauth.oauth_attached_tools_snapshot Observed.t;
  oauth_auth_denied : bool;
  oauth_pending_login : oauth_pending_login option;
  oauth_attempt_status : Wire_keeper_oauth.oauth_attempt_status option;
  github_identity : Wire_keeper_oauth.github_identity_observation Observed.t;
  github_auth_denied : bool;
  github_login : github_login_session;
  identity_selected : identity_row option;  (** [None]: the first row. *)
  identity_scroll_offset : int;
}

type t = {
  by_keeper : keeper_state String_map.t;
  oauth_providers : Wire_keeper_oauth.oauth_providers_snapshot Observed.t;
}

val empty : t
val empty_keeper_state : keeper_state
val get_keeper : keeper:string -> t -> keeper_state

(** Independent generations for the index, selected body and comparison.
    Reserve only requests admitted by the planner. A reply must still own
    an outstanding read for this selection, including on errors. *)
val next_prompt_generation : keeper_state -> prompt_read -> int
val reserve_prompt_read :
  keeper:string -> generation:int -> read:Observed.read -> prompt_read -> t -> t
val prompt_read_current :
  keeper:string -> generation:int -> prompt_read -> t -> bool

val equal_trace_section : trace_section -> trace_section -> bool
val all_trace_sections : trace_section list
val trace_section_label : trace_section -> Say.t
val set_trace_section : keeper:string -> trace_section -> t -> t
val cycle_trace_section : keeper:string -> delta:int -> t -> t
val move_runtime_trace_scroll :
  keeper:string -> ?max_scroll:int -> delta:int -> t -> t

val active_causal_turn_ref : keeper_state -> string option
(** [pinned_causal_turn_ref] when set, otherwise {!selected_turn_ref}. *)
val pin_causal_turn_ref : keeper:string -> string option -> t -> t
(** Pin or clear an explicit [turn_ref] for [Trace_causal] on [keeper].
    When [Some tr] is present in loaded [turn_records], syncs
    [selected_turn_idx] to that entry; otherwise keeps the pin so
    [Trace_causal] fetches [tr] directly without waiting on [turn_records]. *)
val clear_pinned_causal_turn_refs : ?except_keeper:string -> t -> t
(** Clear [pinned_causal_turn_ref] across all Keepers (except [except_keeper]
    when given). When unpinning changes {!active_causal_turn_ref} and the
    cached [causal_waterfall] does not match the restored selection, resets the
    slot and advances its generation so late replies are discarded. *)
val causal_waterfall_for_selected_turn :
  keeper_state -> Wire_causal_waterfall.waterfall option
val next_causal_waterfall_generation : keeper_state -> int
val reserve_causal_waterfall :
  keeper:string ->
  turn_ref:string ->
  generation:int ->
  read:Observed.read ->
  t ->
  t
val causal_waterfall_request_current :
  keeper:string -> turn_ref:string -> generation:int -> t -> bool
val apply_causal_waterfall :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Wire_causal_waterfall.waterfall ->
  t ->
  t
val mark_causal_waterfall_denied :
  at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  reason:string ->
  t ->
  t
val mark_causal_waterfall_failed :
  at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  reason:string ->
  retryable:bool ->
  t ->
  t
val move_causal_waterfall_scroll :
  keeper:string -> ?max_scroll:int -> delta:int -> t -> t
val clear_causal_waterfalls : t -> t
(** Wipe cached causal waterfalls and advance their request generations across
    all Keepers (used on RBAC demotion and account/session switch). *)

val equal_context_subtab : context_subtab -> context_subtab -> bool
val all_context_subtabs : context_subtab list
val context_subtab_label : context_subtab -> Say.t

val equal_prompt_blocks_mode : prompt_blocks_mode -> prompt_blocks_mode -> bool
val prompt_blocks_mode_label : prompt_blocks_mode -> Say.t

val selected_turn_entry :
  keeper_state -> Wire_turn_records.turn_record_entry option

val selected_turn_ref : keeper_state -> string option
val selected_turn_capture_indexed :
  keeper_state -> Wire_prompt_capture.prompt_index_entry option
val prompt_capture_for_selected_turn :
  keeper_state -> Wire_prompt_capture.prompt_capture option
val compare_turn_candidates : keeper_state -> string list
(** Captured base [turn_ref]s strictly older than [selected_turn_ref],
    newest first. Empty when the selected turn is not in the capture index or
    has no older captured turn. *)
val effective_compare_turn_ref : keeper_state -> string option
val prompt_diff_for_selected_turn :
  keeper_state -> Wire_prompt_capture.prompt_diff option
val selected_provider_part :
  keeper_state -> Wire_turn_records.provider_input_part option

val selected_prompt_block : keeper_state -> Turn_record.prompt_block option
(** The selected block of the selected turn's record, in assembly order. *)

val block_destination_for_selected :
  keeper_state -> Turn_record.prompt_block -> Wire_prompt_capture.prompt_block_destination option
(** A placement requires the same Keeper, turn, block id, size and digest.
    A matching id with different bytes has [Dest_unverified] placement.
    [None] means there is no such block in a matching capture. *)

type block_text =
  | Block_text of string
      (** The captured bytes match the selected record. *)
  | Block_text_capture_only of string
      (** The same turn has a capture for this id, with different bytes.
          The cause of the discrepancy has not been observed. *)
  | Block_capture_unrelated
      (** The capture belongs to another Keeper or turn. *)
  | Block_text_not_captured
      (** The capture has no block with this id. *)

val block_text_in_capture :
  Wire_prompt_capture.prompt_capture ->
  Turn_record.t ->
  Turn_record.prompt_block ->
  block_text
(** [block_text_in_capture capture record block] reads [block] of [record]. *)

val prompt_diff_lines :
  lang:Say.lang ->
  selected_block:Prompt_block_id.t option ->
  Wire_prompt_capture.prompt_diff ->
  (prompt_diff_line_tone * string * string) list
(** Logical diff lines as [(tone, line_number_gutter, text)]. *)

type prompt_blocks_layout = {
  pb_header : Rect.t;
  pb_blocks : Rect.t;
  pb_text : Rect.t;
}

val prompt_blocks_layout : Rect.t -> prompt_blocks_layout
(** The Prompt Blocks subtab's summary rows, block list and text pane within
    its padded content rect. The text pane's first row is its title. *)

val prompt_block_text_rect : Rect.t -> block_text -> Rect.t
(** Where a block's text is drawn inside the text pane [pb_text]: below the
    title, and below the note that marks a rewritten copy. *)

val selected_tool_call :
  keeper_state -> Wire_keeper_tool_calls.tool_call_entry option

val provider_input_for_selected_turn :
  keeper_state -> Wire_turn_records.provider_input_manifest option

val part_content_for_selected :
  keeper_state -> Wire_turn_records.provider_input_part_content option

val cache_outcome_for_selected_turn :
  keeper_state -> Keeper_cache_outcome_reading.reading option

val transcript_for_selected_turn :
  keeper_state -> Wire_turn_records.turn_transcript option

val call_evidence_for_selected_turn :
  keeper_state -> Wire_keeper_tool_calls.tool_call_entry list option

val turn_flow_for_selected_turn :
  keeper_state -> Wire_turn_records.turn_flow option

val tool_result_for_selected_call :
  keeper_state -> Wire_keeper_tool_calls.tool_result_response option

val tool_result_for_execution :
  execution_id:string ->
  keeper_state ->
  Wire_keeper_tool_calls.tool_result_response Observed.t
(** Look up the per-keeper cached [/tool-result] observation for
    [execution_id]. It is [Observed.unreported] until the first answer
    lands, in flight or not; {!is_tool_result_inflight} says whether a fetch
    is out. *)

val is_tool_result_inflight : execution_id:string -> keeper_state -> bool

val tool_result_page_error :
  execution_id:string -> keeper_state -> tool_result_page_error option
(** Continuation failure or source rotation error recorded while preserving an
    already-loaded [Tool_result_page] for [execution_id], or [None] when no
    continuation error is pending. *)

val next_tool_result_params :
  ?allow_non_retryable:bool ->
  allow_next_page:bool ->
  refetch_when_eof:bool ->
  execution_id:string ->
  keeper_state ->
  tool_result_fetch_params option
(** Plan the next [/tool-result] page request for [execution_id], returning
    [None] when already in-flight, binary-encoded, or when no further fetch is
    needed. [allow_non_retryable] defaults to [false] so automatic Chat
    hydration never loops on non-retryable continuation failures, while manual
    Tool Calls retries pass [true]. *)

val cycle_subtab : keeper:string -> t -> t
val set_subtab : keeper:string -> context_subtab -> t -> t
val cycle_prompt_blocks_mode : keeper:string -> t -> t
val set_prompt_blocks_mode : keeper:string -> prompt_blocks_mode -> t -> t
val cycle_compare_turn : keeper:string -> t -> t
val step_turn : keeper:string -> delta:int -> t -> t
val move_scroll : keeper:string -> ?max_scroll:int -> delta:int -> t -> t
val move_part_selection : keeper:string -> delta:int -> t -> t
val move_block_selection : keeper:string -> delta:int -> t -> t
val move_call_selection : keeper:string -> ?viewport_rows:int -> delta:int -> t -> t
val move_call_detail_scroll : keeper:string -> ?max_scroll:int -> delta:int -> t -> t

val apply_turn_records :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_turn_records.turn_records_page ->
  t ->
  t

val apply_provider_input :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Wire_turn_records.provider_input_manifest ->
  t ->
  t

val mark_provider_input_denied :
  at:Clock.Mono.t -> keeper:string -> ?turn_ref:string -> reason:string -> t -> t
val mark_provider_input_part_denied :
  at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  index:int ->
  reason:string ->
  t ->
  t
val mark_turn_records_failed :
  at:Clock.Mono.t -> keeper:string -> reason:string -> retryable:bool -> t -> t
val mark_provider_input_absent : keeper:string -> turn_ref:string -> t -> t
val mark_cache_outcome_absent : keeper:string -> turn_ref:string -> t -> t
val mark_turn_transcript_absent : keeper:string -> turn_ref:string -> t -> t
val mark_call_evidence_absent : keeper:string -> turn_ref:string -> t -> t
val mark_next_request_absent : keeper:string -> t -> t
val mark_prompt_captures_absent : keeper:string -> t -> t
val mark_prompt_capture_denied :
  at:Clock.Mono.t -> keeper:string -> reason:string -> t -> t
val mark_prompt_capture_absent : keeper:string -> turn_ref:string -> t -> t
val mark_prompt_capture_failed :
  at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  reason:string ->
  retryable:bool ->
  t ->
  t
val mark_prompt_diff_absent :
  keeper:string -> from_ref:string -> to_ref:string -> t -> t
val mark_prompt_diff_failed :
  at:Clock.Mono.t ->
  keeper:string ->
  from_ref:string ->
  to_ref:string ->
  reason:string ->
  retryable:bool ->
  t ->
  t
val mark_tool_calls_absent : keeper:string -> t -> t
val mark_tool_stats_absent : keeper:string -> t -> t
val mark_tool_result_denied :
  at:Clock.Mono.t ->
  keeper:string ->
  ?execution_id:string ->
  reason:string ->
  t ->
  t

val apply_provider_input_part :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  part:Wire_turn_records.provider_input_part ->
  Wire_turn_records.provider_input_part_content ->
  t ->
  t

val apply_cache_outcome :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Keeper_cache_outcome_reading.reading ->
  t ->
  t

val apply_next_request :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_turn_forecast.next_request_forecast ->
  t ->
  t

val apply_prompt_captures :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_prompt_capture.prompt_capture_index ->
  t ->
  t

val apply_prompt_capture :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Wire_prompt_capture.prompt_capture ->
  t ->
  t
(** A detail carrying a preparation id must agree with the selected
    index entry when one exists. Older details remain turn-scoped. *)

val apply_prompt_diff :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  from_ref:string ->
  to_ref:string ->
  Wire_prompt_capture.prompt_diff ->
  t ->
  t

val apply_turn_transcript :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Wire_turn_records.turn_transcript ->
  t ->
  t

val apply_call_evidence :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Wire_keeper_tool_calls.tool_call_entry list ->
  t ->
  t

val mark_call_evidence_denied :
  at:Clock.Mono.t -> keeper:string -> ?turn_ref:string -> reason:string -> t -> t

val apply_tool_stats :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_tool_calls.keeper_tool_stats ->
  t ->
  t

val apply_tool_calls :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_tool_calls.keeper_tool_calls_page ->
  t ->
  t

val mark_tool_calls_denied :
  at:Clock.Mono.t -> keeper:string -> reason:string -> t -> t

val mark_tool_result_inflight :
  keeper:string -> execution_id:string -> t -> t

val mark_tool_result_absent :
  keeper:string -> execution_id:string -> t -> t

val mark_tool_result_failed :
  at:Clock.Mono.t ->
  keeper:string ->
  execution_id:string ->
  reason:string ->
  retryable:bool ->
  t ->
  t

val mark_tool_result_conflict :
  at:Clock.Mono.t ->
  keeper:string ->
  execution_id:string ->
  reason:string ->
  t ->
  t
(** Record a [409 Conflict] (source rotated mid-pagination): preserves any
    already-loaded [Tool_result_page] with [Page_source_changed] so the next
    fetch restarts cleanly from [offset = 0, source_id = None], or records a
    retryable failure when no page was loaded yet. *)

val apply_tool_result :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  execution_id:string ->
  Wire_keeper_tool_calls.tool_result_response ->
  t ->
  t

val mark_stale_all : t -> t

val close_opened : t -> t
(** Go back to the newest page of every Keeper's turn flow. *)

val mark_keeper_context_stale : keeper:string -> t -> t
val mark_keeper_tool_calls_stale : keeper:string -> t -> t
val mark_metrics_stale : ?keeper:string -> t -> t

val flow_request_current : keeper:string -> turn_ref:string -> generation:int -> t -> bool
val move_flow_page : keeper:string -> older:bool -> t -> t
val restart_turn_flow : keeper:string -> t -> t

val apply_turn_flow :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  Wire_turn_records.turn_flow ->
  t ->
  t

val mark_turn_flow_absent : keeper:string -> turn_ref:string -> t -> t

val mark_turn_flow_failed :
  at:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  reason:string ->
  retryable:bool ->
  t ->
  t

val apply_checkpoints :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_checkpoints.keeper_checkpoints_inventory ->
  t ->
  t

val mark_checkpoints_denied :
  at:Clock.Mono.t -> keeper:string -> reason:string -> t -> t

val mark_checkpoints_absent : keeper:string -> t -> t

val mark_checkpoints_failed :
  at:Clock.Mono.t -> keeper:string -> reason:string -> retryable:bool -> t -> t

val flow_estimated_rows : keeper_state -> int

val apply_purge_result :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_checkpoints.checkpoint_purge_result ->
  t ->
  t

val start_operator_note_write : keeper:string -> t -> t

val settle_operator_note_write :
  now:Clock.Mono.t ->
  reread:Observed.read -> keeper:string -> t -> t * note_write_settlement

val apply_operator_note :
  observed_at:Clock.Mono.t ->
  requested_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_control.keeper_operator_note ->
  t ->
  t

val mark_operator_note_absent : requested_at:Clock.Mono.t -> keeper:string -> t -> t

val mark_operator_note_failed :
  at:Clock.Mono.t -> requested_at:Clock.Mono.t ->
  keeper:string -> reason:string -> retryable:bool -> t -> t

val equal_logs_subview : logs_subview -> logs_subview -> bool
val toggle_logs_subview : keeper:string -> t -> t
val move_logs_scroll : keeper:string -> ?max_scroll:int -> delta:int -> t -> t
val apply_metrics :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_metrics.keeper_metrics_snapshot ->
  t ->
  t
val mark_metrics_failed :
  at:Clock.Mono.t -> keeper:string -> reason:string -> retryable:bool -> t -> t
val apply_sandbox_logs :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_metrics.keeper_sandbox_logs ->
  t ->
  t
val mark_sandbox_logs_failed :
  at:Clock.Mono.t -> keeper:string -> reason:string -> retryable:bool -> t -> t
val apply_oauth_providers :
  observed_at:Clock.Mono.t ->
  Wire_keeper_oauth.oauth_providers_snapshot ->
  t ->
  t
val apply_oauth_attached_tools :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_oauth.oauth_attached_tools_snapshot ->
  t ->
  t
val mark_oauth_denied : at:Clock.Mono.t -> keeper:string -> reason:string -> t -> t
val set_oauth_pending_login :
  keeper:string -> Wire_keeper_oauth.oauth_login_result option -> t -> t
val set_oauth_attempt_status :
  keeper:string -> Wire_keeper_oauth.oauth_attempt_status option -> t -> t
(** Record a read that answered. It ends the run of failed reads and the
    retry; the window's end stays. *)
val is_oauth_attempt_settled : string -> bool
val arm_oauth_window_end : now:Clock.Mono.t -> keeper:string -> after_s:float -> t -> t
(** The consent window ends [after_s] seconds from [now]; the pending login is
    read then unless an announcement reads it first. *)

val record_oauth_read_error : now:Clock.Mono.t -> keeper:string -> t -> t
(** Count a failed read and owe another: 2 seconds after the first failure in
    a row, doubling up to 30 seconds. Every failure owes one, so a pending
    login always has a read ahead until a read answers. *)

val pending_oauth_reads : ?keeper:string -> t -> (string * string * string) list
(** [(keeper, provider, attempt_id)] of every pending login, or of [keeper]'s:
    what an announcement or a reconnect makes worth reading. *)

val take_due_oauth_reads :
  now:Clock.Mono.t -> t -> t * (string * string * string) list
(** The pending logins whose window end or retry has passed, with what passed
    cleared. *)

val next_oauth_read_deadline_ns : t -> int64 option
(** The earliest window end or retry of a pending login, or [None]. No
    deadline means no wakeup. *)

val apply_github_identity :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_oauth.github_identity_observation ->
  t ->
  t
val mark_github_denied : at:Clock.Mono.t -> keeper:string -> reason:string -> t -> t
val start_github_login : keeper:string -> t -> t
val append_github_login_output : keeper:string -> line:string -> t -> t
val finish_github_login :
  keeper:string -> error:string option -> t -> t
val clear_epoch_logins : t -> t
(** Drop process-local OAuth attempts and pending tool and note reads, and
    invalidate note write ordering when leaving the epoch. *)

val identity_row_index : rows:identity_row list -> identity_row option -> int option
(** Where the selected row stands among [rows]: the first row when none was
    picked, [None] when the picked row is not among them. *)

val move_identity_selection :
  keeper:string -> rows:identity_row list -> ?max_scroll:int -> delta:int -> t -> t
(** Moves from the selected row by [delta] within [rows], keeps the row it
    lands on, not its position, and scrolls by [delta] within [max_scroll]
    (default 0). From a row that went, a key lands on the first row and
    scrolls back to the top. *)

val select_identity_row : keeper:string -> identity_row -> t -> t
val move_identity_scroll :
  keeper:string -> ?max_scroll:int -> delta:int -> t -> t
