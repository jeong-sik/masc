(** Scoped ordering and audit for
    [unheld -> l1_intake -> l2_lifecycle -> l3_storage_wal -> l4_cell_atomic].

    The GADT admits only increasing rank transitions from the supplied token.
    Runtime checks require the innermost live token of that scope. This module
    acquires no physical locks and does not track locks held outside the
    scope. Callers must keep tokens within one domain and one sequential
    control flow. *)

type unheld = private Unheld_witness
type l1_intake = private L1_intake_witness
type l2_lifecycle = private L2_lifecycle_witness
type l3_storage_wal = private L3_storage_wal_witness
type l4_cell_atomic = private L4_cell_atomic_witness

type rank_name =
  | Rank_l1_intake
  | Rank_l2_lifecycle
  | Rank_l3_storage_wal
  | Rank_l4_cell_atomic

val rank_name_to_string : rank_name -> string

(** GADT proof that acquiring ['next] while holding ['held] strictly advances
    down the lock hierarchy. *)
type ('held, 'next) can_acquire =
  | From_unheld_to_l1 : (unheld, l1_intake) can_acquire
  | From_unheld_to_l2 : (unheld, l2_lifecycle) can_acquire
  | From_unheld_to_l3 : (unheld, l3_storage_wal) can_acquire
  | From_unheld_to_l4 : (unheld, l4_cell_atomic) can_acquire
  | L1_to_l2 : (l1_intake, l2_lifecycle) can_acquire
  | L1_to_l3 : (l1_intake, l3_storage_wal) can_acquire
  | L1_to_l4 : (l1_intake, l4_cell_atomic) can_acquire
  | L2_to_l3 : (l2_lifecycle, l3_storage_wal) can_acquire
  | L2_to_l4 : (l2_lifecycle, l4_cell_atomic) can_acquire
  | L3_to_l4 : (l3_storage_wal, l4_cell_atomic) can_acquire

type 'rank token

type acquisition_step = {
  rank : rank_name;
  resource_id : string;
  depth : int;
}

val run_unheld : (unheld token -> 'a) -> 'a
(** Starts an independent scope. Call only when no lock in this hierarchy is
    held. The root expires when the callback returns or raises. Separate
    scopes are not checked against each other. *)

val current_depth : _ token -> int
(** Raises [Invalid_argument] for a suspended or expired token. *)

val with_lock :
  held:'held token ->
  proof:('held, 'next) can_acquire ->
  resource_id:string ->
  ('next token -> 'a) ->
  'a * acquisition_step
(** Runs the callback with a logical token at rank ['next] and returns its
    result with an audit step. Raises [Invalid_argument] before invoking the
    callback if [held] is suspended or expired. During the callback, [held]
    is suspended. On return or exception, the child token expires and [held]
    becomes usable again. *)

val step_to_yojson : acquisition_step -> Yojson.Safe.t
