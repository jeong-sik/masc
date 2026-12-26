type 'a slot = 'a Fact_cell_laws.slot =
  | Unfilled
  | Filled of 'a

(* A state is never put back. Physical identity is the unbounded epoch
   in RowFactsLaws. The diagnostic integer can reach its ceiling without
   two states becoming the same block. *)
type 'a seen =
  { generation : int
  ; slot : 'a slot
  }

type 'a t = 'a seen Atomic.t

let slot seen = seen.slot
let generation seen = seen.generation
let make () = Atomic.make { generation = 0; slot = Unfilled }
let see = Atomic.get

let held cell =
  match (Atomic.get cell).slot with
  | Filled value -> Some value
  | Unfilled -> None
;;

let moved cell seen slot =
  let generation = Fact_cell_laws.display_next max_int seen.generation in
  Atomic.compare_and_set cell seen { generation; slot }
;;

let rec forget cell =
  let seen = Atomic.get cell in
  if not (moved cell seen Unfilled) then forget cell
;;

let settle cell seen ~step =
  match Fact_cell_laws.settle_slot seen.slot step with
  | next -> if not (moved cell seen next) then forget cell
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    forget cell;
    Printexc.raise_with_backtrace exn backtrace
;;

type ('a, 'e) filled =
  | Held of 'a
  | Read_and_kept of 'a
  | Read_not_kept of 'a
  | Read_failed of 'e

(* Whether this process holds the lease under which the files are written. A
   cell follows the changes of the process it lives in and no other's. *)
let keeping = Atomic.make false
let keep_in_this_process () = Atomic.set keeping true
let others_write = Atomic.make false
let another_process_writes () = Atomic.set others_write true
let kept_in_this_process () = Atomic.get keeping && not (Atomic.get others_write)

let fill cell ~read =
  let seen = Atomic.get cell in
  match seen.slot with
  | Filled value -> Held value
  | Unfilled ->
    (match read () with
     | Error error -> Read_failed error
     | Ok value ->
       if moved cell seen (Filled value) then Read_and_kept value else Read_not_kept value)
;;
