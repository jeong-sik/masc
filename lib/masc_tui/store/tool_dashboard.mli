(** Request order for the common catalog and optional Keeper surface.
    An answer may still own one part after another GET replaced the other. *)
open Masc_tui_core
open Masc_tui_protocol

type t
val empty : t
val catalog : t -> Wire_runtime.tools_dashboard_snapshot Observed.t
(** The common catalog never contains a Keeper-specific projection. *)

val surface : keeper:string -> t -> Wire_runtime.effective_keeper_surface Observed.t
val current_surface : t -> Wire_runtime.effective_keeper_surface Observed.t
(** The slot held for local selection movement, without a fleet model. *)

val summaries : t -> string option * string option
(** The latest published volume GC and Keeper cleanup summaries. *)

val invalidate : now:Clock.Mono.t -> t -> t
val select : keeper:string option -> t -> t
val reserve : keeper:string option -> read:Observed.read -> t -> t

val apply_snapshot :
  observed_at:Clock.Mono.t -> Wire_runtime.tools_dashboard_snapshot -> t -> t
(** Install a complete local observation, including its named Keeper. *)

val receive :
  keeper:string option -> selected:string option ->
  started_at:Clock.Mono.t -> observed_at:Clock.Mono.t ->
  (Wire_runtime.tools_dashboard_snapshot, Observed.failure * [ `Denied | `Failure ]) result ->
  t -> t
(** Compare executor start times with both the outstanding and settled
    reads. Equal URLs coalesce, different URLs can overtake one another.
    A scoped answer requires a slot from a request for the selected Keeper.
    A denied Keeper read discards the protected surface. *)
