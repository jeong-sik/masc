(** Identities used to admit stimuli and to deduplicate queued work. *)

type stimulus_identity

val compare_stimulus_identity : stimulus_identity -> stimulus_identity -> int

val stimulus_identity : Keeper_event_stimulus.stimulus -> stimulus_identity

module Stimulus_identity_set : Set.S with type elt = stimulus_identity
module Stimulus_identity_map : Map.S with type key = stimulus_identity

val stimulus_identity_equal :
  Keeper_event_stimulus.stimulus -> Keeper_event_stimulus.stimulus -> bool

val admission_identity : Keeper_event_stimulus.stimulus -> stimulus_identity

val admission_identity_equal :
  Keeper_event_stimulus.stimulus -> Keeper_event_stimulus.stimulus -> bool
