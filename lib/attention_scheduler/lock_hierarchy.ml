(* See lock_hierarchy.mli. *)

type unheld = Unheld_witness
type l1_intake = L1_intake_witness
type l2_lifecycle = L2_lifecycle_witness
type l3_storage_wal = L3_storage_wal_witness
type l4_cell_atomic = L4_cell_atomic_witness

type rank_name =
  | Rank_l1_intake
  | Rank_l2_lifecycle
  | Rank_l3_storage_wal
  | Rank_l4_cell_atomic

let rank_name_to_string = function
  | Rank_l1_intake -> "l1_intake"
  | Rank_l2_lifecycle -> "l2_lifecycle"
  | Rank_l3_storage_wal -> "l3_storage_wal"
  | Rank_l4_cell_atomic -> "l4_cell_atomic"
;;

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

type 'rank token = {
  depth : int;
  witness : 'rank;
  mutable active : bool;
}

type acquisition_step = {
  rank : rank_name;
  resource_id : string;
  depth : int;
}

let run_unheld f =
  let root = { depth = 0; witness = Unheld_witness; active = true } in
  Fun.protect ~finally:(fun () -> root.active <- false) (fun () -> f root)
;;

let check_active token =
  if not token.active then invalid_arg "Lock_hierarchy: inactive token"
;;

let current_depth token =
  check_active token;
  token.depth
;;

let target_of_proof : type h n. (h, n) can_acquire -> rank_name * n = function
  | From_unheld_to_l1 -> Rank_l1_intake, L1_intake_witness
  | From_unheld_to_l2 -> Rank_l2_lifecycle, L2_lifecycle_witness
  | From_unheld_to_l3 -> Rank_l3_storage_wal, L3_storage_wal_witness
  | From_unheld_to_l4 -> Rank_l4_cell_atomic, L4_cell_atomic_witness
  | L1_to_l2 -> Rank_l2_lifecycle, L2_lifecycle_witness
  | L1_to_l3 -> Rank_l3_storage_wal, L3_storage_wal_witness
  | L1_to_l4 -> Rank_l4_cell_atomic, L4_cell_atomic_witness
  | L2_to_l3 -> Rank_l3_storage_wal, L3_storage_wal_witness
  | L2_to_l4 -> Rank_l4_cell_atomic, L4_cell_atomic_witness
  | L3_to_l4 -> Rank_l4_cell_atomic, L4_cell_atomic_witness
;;

let with_lock ~held ~proof ~resource_id critical =
  let next_depth = current_depth held + 1 in
  let _held_witness = held.witness in
  let rank, next_witness = target_of_proof proof in
  let next_token = { depth = next_depth; witness = next_witness; active = true } in
  held.active <- false;
  Fun.protect
    ~finally:(fun () ->
      next_token.active <- false;
      held.active <- true)
    (fun () ->
      let outcome = critical next_token in
      let step = { rank; resource_id; depth = next_depth } in
      outcome, step)
;;

let step_to_yojson step =
  `Assoc
    [ "rank", `String (rank_name_to_string step.rank)
    ; "resource_id", `String step.resource_id
    ; "depth", `Int step.depth
    ]
;;
