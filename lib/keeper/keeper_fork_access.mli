(** Access to the original Keeper. None of the evidence in a fork input
    grants the right to read or act as a different Keeper. *)
type t = private
  { meta : Keeper_meta_contract.keeper_meta
  ; profile : Keeper_types_profile.keeper_profile_defaults
  ; lane : Keeper_lane.Id.t
  ; same_owner : unit -> bool
  ; trace : string
  ; route : string
  ; policy : Keeper_fork_policy.t
  ; basis : string option
  }

val current_entry : base_path:string -> keeper:string -> (Keeper_registry.registry_entry, string) result
val observe_owner : base_path:string -> keeper:string ->
  (Keeper_registry.registry_entry * (unit -> bool), string) result
(** Check an active operator and retain a non-yielding check for the
    original lifetime and uninterrupted lifecycle generation. *)

val current_trace : base_path:string -> keeper:string -> (string, string) result
(** Requires a live, active operator Keeper. Result delivery stays available
    after the operator stops new starts. *)

val current_profile : base_path:string -> keeper:string ->
  (Keeper_meta_contract.keeper_meta * Keeper_types_profile.keeper_profile_defaults, string) result
(** Current tool authority without permission to start a new fork. *)

val capture : base_path:string -> keeper:string -> (t, string) result
val offer_dialogue :
  base_path:string -> keeper:string -> address:Keeper_fork_dialogue.address ->
  source:Yojson.Safe.t -> message:string -> (Keeper_fork_admission.offer option, string) result
(** Only the native connector can offer its original typed delivery.
    No private execution basis or task is read into this snapshot. *)
val allows_panel : t -> installation:string -> output:string -> bool
val recheck : base_path:string -> Keeper_fork.input -> (t, string) result
(** Check the current owner, lifetime, policy, assigned lane and instructions
    before entering the model or issuing a scoped effect. *)

val input :
  t -> parent:string -> subject:string -> context:string -> source:Keeper_fork.source ->
  Keeper_fork.input
