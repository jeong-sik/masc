(** The runs of internal jobs, in the words a person reads. *)

open Masc_tui_core
open Masc_tui_protocol

val name : Wire_lane_runs.exact_lane_run -> Say.t
val status : Wire_lane_runs.lane_run_status -> Say.t

val note : Wire_lane_runs.exact_lane_run -> string option
(** Why the run failed, or else what it was about. *)

val matching :
  query:string -> Wire_lane_runs.exact_lane_run list -> Wire_lane_runs.exact_lane_run list
