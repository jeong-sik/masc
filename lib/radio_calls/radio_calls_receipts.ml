module Database = Radio_store.Database
module Kinds = Radio_signals_laws
module Laws = Radio_calls_laws
module Names = Set.Make (String)
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

(* A disagreement is a transport observation, not a delivery status.
   Only the ledger says which attempts could still be acknowledged.
   Keep this set for the lifetime of the station sender. *)
type t = Names.t Atomic.t

let create () = Atomic.make Names.empty

let rec change t update =
  let old = Atomic.get t in
  let next = update old in
  if next != old && not (Atomic.compare_and_set t old next) then change t update

(* Prune only in a fresh snapshot in the sender, never in a reader's
   possibly older transaction. A concurrent observation invalidates
   this cleanup, not the newer evidence. *)
let prune t db =
  let before = Atomic.get t in
  let+ active = Database.snapshot db (fun reading -> Signals.watched reading (Names.elements before)) in
  let retain = List.fold_left (fun ids (id, _) -> Names.add id ids) Names.empty active in
  if Names.cardinal retain < Names.cardinal before then ignore (Atomic.compare_and_set t before retain)

let observe t db id ~settled = function
  | Laws.O_taken_for_another ->
    if Names.mem id (Atomic.get t) then Ok ()
    else begin
      change t (Names.add id);
      prune t db
    end
  | O_arrived when settled ->
    change t (Names.remove id);
    Ok ()
  | O_arrived | O_never_left | O_refused | O_unknown -> Ok ()

let count t db ~current =
  let ids = Names.elements (Atomic.get t) in
  let rec visit total = function
    | [] -> Ok total
    | ((item : Signal.kept), Kinds.Unconfirmed) :: rest when Kinds.waits item.signal ->
      let* relevant = current item in
      visit (if relevant then total + 1 else total) rest
    | (_, (Kinds.Unconfirmed | Paused | Forgotten)) :: rest -> visit total rest in
  match ids with
  | [] -> Ok 0
  | _ ->
    let* watching = Signals.watching db ids in
    visit 0 watching
