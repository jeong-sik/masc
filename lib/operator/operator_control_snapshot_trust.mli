(** Runtime-trust JSON helpers for operator control snapshots. *)

(** Result of reading a Keeper's compact runtime trust summary. *)
type read =
  | Read of Yojson.Safe.t
  | Timed_out of string

val compact_runtime_trust_cache_key :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> string

val read_compact_keeper_runtime_trust :
  read_policy:Dashboard_projection_read.t ->
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> read
(** [Current] reads the actual uncached summary. [Reuse] permits the compact
    projection cache for ordinary requests and distinguishes cache timeout
    envelopes from empty trust summaries. *)

val keeper_runtime_trust_observation :
  read_policy:Dashboard_projection_read.t ->
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  Dashboard_projection_read.observation
(** Observation for Keeper rows under [read_policy]; timed-out cache reads
    yield [`Null] and [Partial]. *)

val observe_row :
  source:(meta:Keeper_meta_contract.keeper_meta -> Keeper_runtime_trust_snapshot.summary_source) ->
  read_policy:Dashboard_projection_read.t -> config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Dashboard_projection_read.observation * Keeper_status_bridge.runtime_reading
(** Pair the two projections of one registration. A lane change discards both
    and samples a fresh source once, bypassing caches. *)

val fleet_rows :
  keeper_names:string list ->
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  read_policy:Dashboard_projection_read.t -> config:Workspace.config ->
  (meta:Keeper_meta_contract.keeper_meta ->
   Dashboard_projection_read.observation * Keeper_status_bridge.runtime_reading) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)
(** Current rows take the summary and blocker from one runtime sample.
    Reuse can retain an earlier compact summary only within its registration
    while the live blocker and observed receipt actions match. *)

val fleet_readers :
  keeper_names:string list ->
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  read_policy:Dashboard_projection_read.t -> config:Workspace.config ->
  (meta:Keeper_meta_contract.keeper_meta -> Dashboard_projection_read.observation) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)
(** Read the rows of one projection with one pending-store observation.
    Reuse may serve cached trust, while row attention uses this projection's
    pending state. Rows share the same indexed calls for [keeper_names]. Current rows
    also share one approval audit observation. *)
