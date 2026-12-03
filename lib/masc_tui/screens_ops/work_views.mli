(** Sub-tabs of [[2] Work], numbered in [Nav.all_work_tabs] order:
    1. [render_pipeline]: Goals Master-Detail with closed-sum [Goal_phase] badge,
       measure ratio gauge, unlinked-task/unattributed-Candle callout, rich
       Markdown measure & procedure (OSC 8 links, zero raw [board:p-...]),
       Pipeline Stage Stepper, linked tasks, criterion review, and structured
       Rejection Diff.
    2. [render_tasks]: Filterable status pills and Task detail pane
       ([started_at], verification evidence, goal link status, [[x]] cancel,
       [[h]] harness overrule).
    3. [render_schedules]: Dedicated Schedules table with last wake disposition,
       output summary, detail inspector, and [[n]] creation on host runtimes.
    4. Inbox: drawn by [Work_inbox_view.render_inbox].
    5. Candle scorecard: drawn by [Work_candle_view.render_candle_scorecard].
    6. [render_harness]: Harness Health & Verdicts table (verdict, task, Keeper,
       eval) and the selected verdict's Detail & Calibration card. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

val draw_goal_pipeline_stepper :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  Wire_work.goal_phase ->
  int
(** Paint the 5-stage Goal completion stepper ([Executing -> Verifying ->
    Awaiting Confirmation -> Completed -> Candle Mint]) inside [rect] and return
    rows used. *)

val build_rejection_diff_rows :
  model:Model.t ->
  Wire_work.verification_request ->
  Diff.numbered list
(** Build a structured rejection diff comparing expected contract/required
    artifacts against observed evidence and verifier critique. *)

val split_dive_with_json : model:Model.t -> Rect.t -> Rect.t * Rect.t
(** Split [rect] into peer main + Raw JSON cards when [show_raw_json] is active
    (side-by-side 58/42 at [w >= 88], full-width JSON when narrow). *)

val render_opt_in_json_tree :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  cache:Card.Cache.t ->
  Yojson.Safe.t ->
  unit
(** Render the opt-in [[Space]] scrubbed [Json_tree] inspector card. *)

val verification_notice : Model.t -> Say.t option
(** The first notice of [Work_store.verification_read_notices], if any.
    Exported for [Work_inbox_view]. *)

val render_pipeline :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit

val render_tasks :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit

val render_schedules :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit

val render_harness :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit

val json_of_goal : Wire_work.goal -> Yojson.Safe.t
(** Project a [Wire_work.goal] onto the raw JSON card: id, title, phase,
    priority, due_date, measure, procedure, criterion_revision,
    criterion_verdict (pending/valid as plain strings, invalid/unavailable as
    single-key assocs carrying the reason) and last_review_note. Exported for
    the [test_work_views_pure] deterministic suite. *)

val json_of_task : Wire_work.task -> Yojson.Safe.t
(** Project a [Wire_work.task] onto the raw JSON card, including the full
    [status] variant (state, assignee, timestamps, verification id, completion
    notes) and the goal link as [goal_id] (null when unlinked). Exported for
    the [test_work_views_pure] deterministic suite. *)
