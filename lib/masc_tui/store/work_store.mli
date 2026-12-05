(** Work domain sub-store: Goals, Tasks (with unlinked-task diagnostics),
    Verifications & Criterion reviews, Schedules, Inbox Asks/Approvals +
    Recent 24h Decisions audit trail, and Fleet Candle Ledger. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_set : Set.S with type elt = string

type decision_kind =
  | Decision_ask_answered
  | Decision_tool_approved
  | Decision_tool_denied
  | Decision_gate_approved
  | Decision_gate_rejected
  | Decision_goal_confirmed
  | Decision_verification_approved
  | Decision_verification_rejected

type decision_audit_entry = {
  at_unix : float;
  kind : decision_kind;
  target_id : string;
  keeper : string option;
  summary : string;
}

type verification_read_failure = {
  failure : Observed.failure;
  coverage : Wire_work.verification_coverage option;
}

type task_status_filter =
  | Status_all
  | Status_active
  | Status_awaiting_verification
  | Status_todo
  | Status_unlinked
  | Status_done
(** Tasks status filter chip on [2 Work > Tasks]. *)

type goal_phase_filter =
  | Goal_filter_all
  | Goal_filter_active
  | Goal_filter_verifying
  | Goal_filter_held
  | Goal_filter_closed
(** Goals phase filter chip on [2 Work > Goals]. *)

type goal_sort_mode =
  | Goal_sort_default
  | Goal_sort_phase
  | Goal_sort_progress
  | Goal_sort_recent
(** Goals sort order on [2 Work > Goals]. *)

type verification_dive_tab =
  | Verif_tab_evidence
  | Verif_tab_summary
  | Verif_tab_specs
  | Verif_tab_tlc

type inbox_subview =
  | Inbox_queue
  | Inbox_rules
  | Inbox_history

type receipt_book = {
  buyer : Wire_wardrobe.target;
  receipts : Wire_wardrobe.receipt list Observed.t;
  selected_receipt : int option;
  next_before_seq : int option;
}

type scene_frame = {
  edition : Wire_wardrobe.scene_edition;
  pixels : Masc_tui_term.Png_decode.rgba_image;
}

type scene_loading = Checking | Rechecking of string | Drawing of string | Fetching_image of Wire_wardrobe.scene_edition
type scene_attempt =
  | Submitted of string
  | Competing of string
  | Refused of { revision : string; reason : Say.t }
      (** The server refused this edition before dispatch. A passive reread
          that finds it missing shows [reason] again; only an explicit retry
          clears it. *)

type scene_phase =
  | Loading_scene of scene_loading
  | Empty_scene
  | Other_painter of string * Clock.Mono.t
  | Uncertain_scene
  | Retryable_scene
  | Scene_error of Say.t
  | Painted_scene

type scene_result = {
  phase : scene_phase;
  attempt : scene_attempt option;
  shown : scene_frame option;
  refresh_at : Clock.Mono.t option;
  rebased_after_eviction : bool;
}

type t = {
  active_tab : Nav.work_tab;
  inbox_subview : inbox_subview;
  planning : Wire_work.planning_snapshot Observed.t;
  planning_goals : Wire_work.goal list Observed.t;
  backlog_counts : Wire_work.task_backlog_counts option;
  verifications : Wire_work.verification_snapshot Observed.t;
  verification_failure : verification_read_failure option;
  harness_health : Wire_work.harness_health Observed.t;
  harness_read : unit Observed.t;
  harness_selected_index : int option;
  harness_scroll_offset : int;
  verification_evidence :
    (string * Wire_work.verification_evidence_bundle) Observed.t;
  verification_evidence_auth_denied : bool;
  verification_summary : Wire_work.verification_summary Observed.t;
  verification_specs : Wire_work.verification_specs Observed.t;
  verification_tlc_results : Wire_work.verification_tlc_results Observed.t;
  verification_dive_tab : verification_dive_tab;
  schedules : (Wire_work.schedule_row list * string option) Observed.t;
  schedule_query : Wire_work.schedule_page_query;
  schedule_previous : string option list;
  schedule_page : Wire_work.schedule_page Observed.t;
  schedule_history_generation : int;
  schedule_history : (Wire_work.schedule_history_query * Wire_work.schedule_row * Wire_work.schedule_history Observed.t) option;
  asks : Wire_work.ask_row list Observed.t;
  tool_approvals : Wire_work.held_tool_approval list Observed.t;
  gate_pending : Wire_work.gate_pending list Observed.t;
  gate_snapshot : Wire_work.gate_snapshot Observed.t;
  tool_approval_modes : Wire_work.tool_approval_modes_snapshot Observed.t;
  tool_approval_modes_absent : bool;
  late_approval_attempts : Wire_work.late_approval_attempt list Observed.t;
  late_approval_absent : bool;
  late_approval_auth_denied : bool;
  recent_decisions_24h : decision_audit_entry list;
  wardrobe : (Wire_wardrobe.target * Wire_wardrobe.t Observed.t) option;
  receipt_book : receipt_book option;
  receipt_generation : int;
  wardrobe_generation : int;
  preview_item : Keeper_portrait_item.t option;
  portrait_style : Keeper_portrait_style.t option;
  scene_generation : int;
  memory_scene : (Wire_wardrobe.scene_request * scene_result) option;
  wardrobe_scene : Keeper_portrait_scene.t option;
  candle_ledger : Wire_work.candle_ledger Observed.t;
  selected_index : int;
  scroll_offset : int;
  rule_selected_index : int;
  rule_scroll_offset : int;
  history_selected_index : int;
  history_scroll_offset : int;
  verif_selected_index : int;
  verif_scroll_offset : int;
  detail_scroll_offset : int;
  ledger_scroll_offset : int;
  goal_dive_task_index : int;
  goal_dive_task_scroll : int;
  goal_dive_verif_index : int;
  goal_dive_verif_scroll : int;
  task_dive_desc_scroll : int;
  task_dive_verif_scroll : int;
  pulse_goal_index : int;
  schedules_scroll_offset : int;
  filter_query : string;
  goal_phase_filter : goal_phase_filter;
  goal_sort_mode : goal_sort_mode;
  task_status_filter : task_status_filter;
  verification_view : [ `Pending | `All ];
  verification_generation : int;
  expanded_ids : String_set.t;
}

val empty : t

val set_tab : Nav.work_tab -> t -> t
val cycle_tab : Keymap.cycle_dir -> t -> t

val apply_planning :
  observed_at:Clock.Mono.t -> Wire_work.planning_snapshot -> t -> t

val start_planning_tasks : read:Observed.read -> t -> t

val await_planning_tasks : read:Observed.read -> t -> t
(** The tasks call that follows a Goals receipt went out with [read]. A tasks
    read already out keeps its start time and takes [read]'s deadline. *)

val apply_planning_tasks :
  observed_at:Clock.Mono.t -> Wire_work.planning_snapshot -> t -> t
(** Apply a Tasks receipt after an independent Goals receipt. *)

val apply_backlog_counts : Wire_work.task_backlog_counts -> t -> t
val apply_verifications :
  ?coverage:Wire_work.verification_coverage ->
  observed_at:Clock.Mono.t -> Wire_work.verification_request list -> t -> t
val invalidate_verifications : t -> t

val invalidate_gate : t -> t
(** A notice or a write changed the gate. The pending list and the snapshot,
    which one [Get_gate_pending] answers, turn stale. *)

val invalidate_planning : t -> t
(** A notice or a write changed goals or tasks. Both slots that one
    [Get_planning] answers turn stale. *)
val fail_verifications :
  ?coverage:Wire_work.verification_coverage ->
  Observed.failure -> t -> t
val apply_schedules :
  observed_at:Clock.Mono.t ->
  Wire_work.schedule_row list * string option ->
  t ->
  t
val apply_asks :
  observed_at:Clock.Mono.t -> Wire_work.ask_row list -> t -> t
val apply_tool_approvals :
  observed_at:Clock.Mono.t -> Wire_work.held_tool_approval list -> t -> t
val receipt_book_for : Wire_wardrobe.target -> t -> receipt_book option
val selected_receipt : receipt_book -> Wire_wardrobe.receipt option
val wardrobe_for : Wire_wardrobe.target -> t -> Wire_wardrobe.t Observed.t
val cycle_wardrobe_scene : Wire_wardrobe.target -> t -> t
val wardrobe_request : Wire_wardrobe.target -> t -> Say.t option
val cycle_wardrobe_style : Wire_wardrobe.target -> t -> t
val older_receipt_cursor : receipt_book -> int option
(** Older page to request when browsing from the oldest loaded receipt. *)

val settle_receipt_page :
  observed_at:Clock.Mono.t ->
  before_seq:int option ->
  Wire_wardrobe.receipt_page ->
  receipt_book ->
  receipt_book

val step_wardrobe_preview : Wire_wardrobe.target -> Keymap.cycle_dir -> t -> t

val apply_candle_ledger :
  observed_at:Clock.Mono.t -> Wire_work.candle_ledger -> t -> t

val effective_task_counts : t -> Wire_work.task_backlog_counts option
(** Aggregate task status counts from [backlog_counts] or decoded [tasks]. *)

type verification_evidence_row =
  | Required_artifact of string
  | Submitted_reference of string
  | Submission_issue of Wire_work.submission_gap
  | Projection_issue of string

val verification_evidence_rows : Wire_work.verification_request -> verification_evidence_row list
(** Requirements and submitted references are display values. Neither contains
    a per-artifact verification decision. *)

val submission_gap_text : lang:Say.lang -> Wire_work.submission_gap -> string

val verification_diff_text : lang:Say.lang -> Wire_work.verification_request -> string * string
(** Expected and observed text shared by the inspector and its scroll model. *)

type verification_counts = {
  passed : int;
  rejected : int;
  pending : int;
  without_verdict : int;
      (** Reviews that stopped before a decision was committed. *)
  superseded : int;
      (** Reviews whose verdict arrived after another authority had closed the
          Task. No summary shows this count; it keeps the five a partition. *)
}
(** What the loaded reviews came to. A count describes review attempts, not
    Tasks: the list holds history, and an operator may since have closed a
    Task whose review is counted here. *)

val no_verifications : verification_counts

val count_verification_outcomes : Wire_work.verification_request list -> verification_counts
(** One count per {!Wire_work.verification_outcome}. The five add up to the
    number of requests. *)

val verification_pass_summary : t -> verification_counts
(** {!count_verification_outcomes} of the loaded verifications, or
    {!no_verifications} when none are loaded. *)

(** The counts one summary line carries. *)
type verification_summary_form =
  | Decided_counts  (** Passed, rejected and pending. *)
  | Decided_and_stopped_counts
      (** Those three and the reviews that stopped before a decision. *)

val verification_summary_forms :
  verification_counts -> verification_summary_form list
(** The forms a screen may draw for these counts, the fullest first. A screen
    draws the first that fits its room and nothing when none does. The list
    is empty when no count is above zero.

    [Decided_counts] is offered only when one of its three counts is above
    zero: where every loaded review stopped, three zeroes would read as if
    nothing had been reviewed. *)

val record_decision :
  at_unix:float ->
  kind:decision_kind ->
  target_id:string ->
  keeper:string option ->
  summary:string ->
  t ->
  t

val goals_read : t -> Wire_work.goal list Observed.t
val goals : t -> Wire_work.goal list
val filtered_goals : t -> Wire_work.goal list
val tasks : t -> Wire_work.task list
val task_matches_status : task_status_filter -> Wire_work.task -> bool
(** Whether a task row belongs under a status chip. [filtered_tasks] and the
    chip counts both use it, so a chip shows as many rows as it says. *)

val task_state_since_unix : Wire_work.task -> float option
(** The instant the Task's state began, in Unix seconds. For a Task whose
    rejection nobody has answered it is when the rejection was committed: such
    a Task is InProgress with the instant its work first began, and that is
    not when it came to wait on its producer again. Otherwise it is the
    instant the status carries: when the Task was claimed, started,
    submitted, completed or cancelled. Todo carries none and reads as the
    creation, also after a release has put the Task back. [None] when the row
    names no instant, one that is not RFC 3339, or one at or before the epoch,
    for which the age cell draws nothing. *)

val tasks_ordered_by_time_in_state : t -> bool
(** Whether [task_status_filter] is one of the two chips that list work in
    flight, [Status_active] and [Status_awaiting_verification]. Those chips
    order their rows by [task_state_since_unix], and the Tasks table shows
    that time as a column under them. *)

val filtered_tasks : t -> Wire_work.task list
(** Tasks in [task_status_filter] whose title or id contains [filter_query].

    When [tasks_ordered_by_time_in_state], the Task longest in its state is
    first, and a Task with no instant comes after those, in the place it had.
    The other chips keep the backlog's order. [selected_task] reads the same
    order, so the row under the cursor is the Task an action is sent for.

    A Tasks reply moves rows. On the Tasks tab [apply_planning] and
    [apply_planning_tasks] keep the cursor on the Task it was on while that
    Task is listed, and leave the index alone when it is not. *)
val verifications_list : t -> Wire_work.verification_request list
val verification_read_allows_verdict : t -> (unit, Say.t) result
(** The current awaiting join must confirm the request from the primary backlog. *)
val verification_read_notices : t -> Say.t list
val verification_notice_rows : max_rows:int -> t -> int
val filtered_verifications : t -> Wire_work.verification_request list
val schedules_list : t -> Wire_work.schedule_row list
val schedule_rows : t -> Wire_work.schedule_row list
val update_schedule_scope : active_only:bool -> keeper:string option -> t -> t
val step_schedule_page : [ `Next | `Previous ] -> t -> t option
val start_schedule_history :
  read:(Wire_work.schedule_history_query -> Observed.read) ->
  Wire_work.schedule_row -> t -> t
val schedule_history_for :
  Wire_work.schedule_row -> t -> Wire_work.schedule_history Observed.t option
val invalidate_schedule_observations : t -> t
val filtered_schedules : t -> Wire_work.schedule_row list
val filtered_candle_balances : t -> Wire_work.candle_balance_row list
val pulse_active_goals : t -> Wire_work.goal list
val selected_pulse_goal : t -> Wire_work.goal option
val move_pulse_goal : ?viewport_rows:int -> delta:int -> t -> t
val asks_list : t -> Wire_work.ask_row list
val open_asks : t -> Wire_work.ask_row list
val tool_approvals_list : t -> Wire_work.held_tool_approval list
val gate_pending_list : t -> Wire_work.gate_pending list

val unlinked_task_count : t -> int
val awaiting_confirmation_goals : t -> Wire_work.goal list

val apply_planning_goals :
  observed_at:Clock.Mono.t -> Wire_work.goal list -> t -> t

val selected_goal : t -> Wire_work.goal option
val selected_task : t -> Wire_work.task option
val selected_verification : t -> Wire_work.verification_request option
val selected_schedule : t -> Wire_work.schedule_row option
val schedule_detail_row : history:bool -> t -> Wire_work.schedule_row option
val selected_open_ask : t -> Wire_work.ask_row option

val move_selection :
  ?pane_index:int ->
  ?has_linked_card:bool ->
  ?viewport_rows:int ->
  ?max_detail_scroll:int ->
  delta:int ->
  t ->
  t
val reset_detail_scroll : t -> t
val set_filter : string -> t -> t
val equal_task_status_filter : task_status_filter -> task_status_filter -> bool
val all_task_status_filters : task_status_filter list
(** Chip order on the Tasks tab. *)

val set_task_status_filter : task_status_filter -> t -> t
val cycle_task_status_filter : t -> t
(** Next chip in {!all_task_status_filters} order, wrapping to [Status_all]. *)

val equal_goal_phase_filter : goal_phase_filter -> goal_phase_filter -> bool
val all_goal_phase_filters : goal_phase_filter list
val set_goal_phase_filter : goal_phase_filter -> t -> t
val cycle_goal_phase_filter : t -> t

val equal_goal_sort_mode : goal_sort_mode -> goal_sort_mode -> bool
val set_goal_sort_mode : goal_sort_mode -> t -> t
val cycle_goal_sort_mode : t -> t

val goal_linked_tasks : goal_id:string -> t -> Wire_work.task list
val linked_task_completion : t -> Wire_work.task list -> (int * int) option
(** Completed and total counts among the currently observed linked rows.
    The Execution snapshot includes only a bounded history of terminal tasks. *)

val goal_linked_verifications :
  goal_id:string -> t -> Wire_work.verification_request list
val selected_goal_dive_task : goal_id:string -> t -> Wire_work.task option
val selected_goal_dive_verification :
  goal_id:string -> t -> Wire_work.verification_request option
val reset_goal_dive_state : t -> t
val select_goal_by_id : goal_id:string -> t -> (t, [ `Not_listed ]) result
(** Select a goal on the Pipeline tab, clearing the text and phase filters only
    as far as needed to list it. [Error `Not_listed] when no filter setting
    lists the goal (for example before planning data loads); the caller must
    not act as if it were selected. *)

val select_task_by_id : task_id:string -> t -> (t, [ `Not_listed ]) result
(** As {!select_goal_by_id}, for a task on the Tasks tab. *)
val move_goal_dive_task :
  goal_id:string -> ?viewport_rows:int -> delta:int -> t -> t
val move_goal_dive_verif :
  goal_id:string -> ?viewport_rows:int -> delta:int -> t -> t

val verification_for_task :
  task:Wire_work.task -> t -> Wire_work.verification_request option
(** A pending Task refers to exactly one submission. Older rows are retained as history. *)
val reset_task_dive_scroll : t -> t
val scroll_task_dive_desc : max_scroll:int -> delta:int -> t -> t
val scroll_task_dive_verif : max_scroll:int -> delta:int -> t -> t

val harness_verdicts_list : t -> Wire_work.harness_verdict_row list

val toggle_verification_view : t -> t
val mark_stale_all : t -> t

val equal_verification_dive_tab :
  verification_dive_tab -> verification_dive_tab -> bool
val cycle_verification_dive_tab : t -> t
val set_verification_dive_tab : verification_dive_tab -> t -> t
val apply_harness_health :
  observed_at:Clock.Mono.t -> Wire_work.harness_health -> t -> t
val start_harness_read : read:Observed.read -> t -> t
val fail_harness_read : Observed.failure -> t -> t
val invalidate_harness : t -> t
val detach_harness : t -> t
val filtered_harness_verdicts : t -> Wire_work.harness_verdict_row list
val selected_harness_verdict : t -> Wire_work.harness_verdict_row option
val apply_verification_evidence :
  observed_at:Clock.Mono.t ->
  verification_id:string ->
  Wire_work.verification_evidence_bundle ->
  t ->
  t
val mark_verification_evidence_denied :
  at:Clock.Mono.t -> reason:string -> t -> t
val verification_evidence_for :
  verification_id:string -> t -> Wire_work.verification_evidence_bundle option
val apply_verification_summary :
  observed_at:Clock.Mono.t -> Wire_work.verification_summary -> t -> t
val apply_verification_specs :
  observed_at:Clock.Mono.t -> Wire_work.verification_specs -> t -> t
val apply_verification_tlc_results :
  observed_at:Clock.Mono.t -> Wire_work.verification_tlc_results -> t -> t

val equal_inbox_subview : inbox_subview -> inbox_subview -> bool
val inbox_subview_rects : Rect.t -> Rect.t * Rect.t

type inbox_source = Inbox_approvals | Inbox_asks | Inbox_gate | Inbox_goals

val inbox_queue_reads : t -> (inbox_source * unit Observed.t) list
(** The four reads the rows of the attention queue are built from
    ([Model.rebuild_attention]), each with the kind of row it answers for. *)

val attention_queue_reads : epoch:Epoch.t -> now:Clock.Mono.t -> t -> Attention_reads.t
(** [inbox_queue_reads] taken together: whether the rows the attention queue
    lists can be taken as all there is. A read outside those four, such as the
    schedules, does not change it. [epoch] and [now] are the model's
    ([Attention_reads.source]). *)

val inbox_queue_rects : Rect.t -> t -> Rect.t * Rect.t
(** The Queue/Rules/History tab bar and the content viewport beneath it. *)

val set_inbox_subview : inbox_subview -> t -> t
val cycle_inbox_subview : t -> t

val apply_gate_snapshot :
  observed_at:Clock.Mono.t -> Wire_work.gate_snapshot -> t -> t
val apply_tool_approval_modes :
  observed_at:Clock.Mono.t -> Wire_work.tool_approval_modes_snapshot -> t -> t
val apply_late_approval_attempts :
  observed_at:Clock.Mono.t -> Wire_work.late_approval_attempt list -> t -> t

val gate_rules_list : t -> Wire_work.gate_rule list
val filtered_gate_rules : t -> Wire_work.gate_rule list
val selected_gate_rule : t -> Wire_work.gate_rule option
val gate_resolved_list : t -> Wire_work.gate_resolved_row list
val filtered_gate_resolved : t -> Wire_work.gate_resolved_row list
val late_approval_attempts_list : t -> Wire_work.late_approval_attempt list
val retry_meta_for_id : id:string -> t -> Wire_work.gate_retry_meta option
val hitl_status : t -> Wire_work.hitl_status option
