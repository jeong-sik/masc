(** The runs of internal jobs, in the words a person reads. *)

open Masc_tui_core
open Masc_tui_protocol

val name : Wire_runtime.exact_lane_run -> Say.t
val status : Wire_runtime.lane_run_status -> Say.t

val note : Wire_runtime.exact_lane_run -> string option
(** Why the run failed, or else what it was about. *)

val matching :
  query:string -> Wire_runtime.exact_lane_run list -> Wire_runtime.exact_lane_run list
