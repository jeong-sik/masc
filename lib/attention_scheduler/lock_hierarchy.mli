(** Compile-time lock-order hierarchy for Sync-Async-Storage-Cell coordination.

    Every mutating path across Keepers, Multi-Queues, SQLite WAL commits and
    in-memory atomic cells acquires locks strictly from outer to inner rank:
    [unheld -> l1_intake -> l2_lifecycle -> l3_storage_wal -> l4_cell_atomic].

    Holding an ['a token] allows acquiring a ['b token] only when a value of
    [('a, 'b) can_acquire] exists. Reverse transitions have no constructor, so
    lock-order inversion is rejected by the OCaml type checker before any
    fiber runs. Under a future OxCaml switch, ['rank token] maps directly to
    ['rank token @ unique local]. *)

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

val root : unheld token
(** Entry capability held by a fiber that currently holds no MASC lock. *)

val current_depth : _ token -> int

val with_lock :
  held:'held token ->
  proof:('held, 'next) can_acquire ->
  resource_id:string ->
  ('next token -> 'a) ->
  'a * acquisition_step
(** Runs a critical section at rank ['next] and returns the audit step alongside
    the section's result. *)

val step_to_yojson : acquisition_step -> Yojson.Safe.t
