(** The raw JSON card beside an open Goal, Task or verification: where it goes, how it is drawn, and what it holds. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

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

val json_of_goal : Wire_goals.goal -> Yojson.Safe.t
(** Project a [Wire_goals.goal] onto the raw JSON card: id, title, phase,
    priority, due_date, measure, procedure, criterion_revision,
    criterion_verdict (pending/valid as plain strings, invalid/unavailable as
    single-key assocs carrying the reason) and last_review_note. Exported for
    the [test_work_views_pure] deterministic suite. *)

val json_of_task : Wire_tasks.task -> Yojson.Safe.t
(** Project a [Wire_tasks.task] onto the raw JSON card, including the full
    [status] variant (state, assignee, timestamps, verification id, completion
    notes) and the goal link as [goal_id] (null when unlinked). Exported for
    the [test_work_views_pure] deterministic suite. *)
