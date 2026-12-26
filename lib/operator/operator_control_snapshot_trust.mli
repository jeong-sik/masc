(** The runtime trust of the Keeper rows in the operator snapshot. [words] is
    whether the reader of a row may read its Keeper
    ({!Keeper_runtime_trust_snapshot.summary_json}). *)

val failure_class_of_exn : exn -> string
(** Stable classification of an exception for shared dashboard logs: returns a
    {!System_error_class.to_short_tag} for classified OS/runtime errors and
    {!Printexc.exn_slot_name} otherwise, without quoting exception payloads. *)

val keeper_runtime_trust_observation :
  words:bool ->
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  Dashboard_projection_read.observation
(** One Keeper's compact trust summary. A read that raises yields [`Null] and
    [Partial]. *)

val observe_row :
  words:bool ->
  source:(meta:Keeper_meta_contract.keeper_meta -> Keeper_runtime_trust_snapshot.summary_source) ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Dashboard_projection_read.observation * Keeper_status_bridge.runtime_reading
(** Pair the two projections of one registration. A lane change discards both
    and samples a fresh source once. *)

val fleet_rows :
  keeper_names:string list ->
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  config:Workspace.config ->
  (words:bool ->
   meta:Keeper_meta_contract.keeper_meta ->
   Dashboard_projection_read.observation * Keeper_status_bridge.runtime_reading) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)
(** The rows of one snapshot, read with one pending-store observation, one
    approval audit index and one tool-call index of [keeper_names]. A row takes
    its summary and its blocker from one runtime sample. *)
