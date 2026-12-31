(** Internal job runs, and the one opened in full. *)

open Masc_tui_core
open Masc_tui_protocol

val apply_exact_lane_runs :
  observed_at:Clock.Mono.t -> Wire_lane_runs.exact_lane_run list -> Runtime_state.t -> Runtime_state.t

val job_runs : Runtime_state.t -> Wire_lane_runs.exact_lane_run list
(** The runs of internal jobs that match the filter, as the server lists them. *)

val selected_job_run : Runtime_state.t -> Wire_lane_runs.exact_lane_run option

val apply_exact_run_detail :
  observed_at:Clock.Mono.t ->
  run_id:string ->
  Wire_lane_runs.exact_lane_run_detail ->
  Runtime_state.t ->
  Runtime_state.t

val exact_run_detail_for :
  run_id:string -> Runtime_state.t -> Wire_lane_runs.exact_lane_run_detail option

val apply_patchbay_runs :
  observed_at:Clock.Mono.t ->
  Wire_patchbay_runs.snapshot ->
  Runtime_state.t ->
  Runtime_state.t

type patchbay_group_entry =
  | Patchbay_group_full of Wire_patchbay_runs.group_runs
  | Patchbay_group_truncated of {
      group : Wire_patchbay_runs.group_runs;
      shown_runs : Wire_patchbay_runs.check_run list;
      omitted_runs : int;
    }

type patchbay_overflow = {
  hidden_groups : int;
  hidden_runs : int;
  hidden_failed : int;
  hidden_warnings : int;
  hidden_running : int;
}

type patchbay_window = {
  visible : patchbay_group_entry list;
  overflow : patchbay_overflow option;
}

val patchbay_groups : Runtime_state.t -> Wire_patchbay_runs.group_runs list
(** Patchbay groups whose check runs or group name match the current filter,
    ordered by urgency (failed or unavailable first, then warning/unreadable,
    then running, then settled, then idle) while preserving server order within
    each tier. *)

val patchbay_window :
  max_lines:int -> Wire_patchbay_runs.group_runs list -> patchbay_window
(** Fit prioritized Patchbay [groups] into [max_lines] terminal rows.
    Returns [overflow = None] when every group fits. When groups exceed
    [max_lines], reserves one line for an explicit overflow summary naming
    hidden groups, omitted runs, and hidden failure/warning/running counts so
    later failures are never silently dropped. *)
