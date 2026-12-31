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

val patchbay_groups : Runtime_state.t -> Wire_patchbay_runs.group_runs list
(** Patchbay groups whose check runs or group name match the current filter. *)
