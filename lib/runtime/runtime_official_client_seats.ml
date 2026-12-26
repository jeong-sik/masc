module Slot_scheduler = Llm_provider.Slot_scheduler
module String_map = Map.Make (String)

type account_seats =
  { scheduler : Slot_scheduler.t
  ; number : int
  }

(* Read on every walk, written by a publish. A publish builds the whole next
   table under [publish_mutex] and swaps it in, so a reader sees one table or
   the other. *)
let published_seats : account_seats String_map.t Atomic.t = Atomic.make String_map.empty
let publish_mutex = Stdlib.Mutex.create ()

(* Set once, in a process whose seats another process counts. *)
let lenders : (string -> Slot_scheduler.lender) option Atomic.t = Atomic.make None

let borrow_from lender_of =
  Slot_scheduler.hold_elsewhere ();
  Atomic.set lenders (Some lender_of)
;;

let new_scheduler account number =
  match Atomic.get lenders with
  | Some lender_of -> Slot_scheduler.borrowed (lender_of account)
  | None -> Slot_scheduler.create ~max_slots:number ~priority_run_limit:None
;;

let publish numbers =
  Stdlib.Mutex.protect publish_mutex (fun () ->
    let next =
      List.fold_left
        (fun seats (account, number) ->
           match String_map.find_opt account seats with
           | Some existing when Int.equal existing.number number -> seats
           | Some existing ->
             (* The process that counts the seats publishes its own number. *)
             if Option.is_none (Atomic.get lenders)
             then
               Slot_scheduler.reconfigure
                 existing.scheduler
                 ~max_slots:number
                 ~priority_run_limit:None;
             String_map.add account { existing with number } seats
           | None ->
             String_map.add
               account
               { scheduler = new_scheduler account number; number }
               seats)
        (Atomic.get published_seats)
        numbers
    in
    Atomic.set published_seats next)
;;

let scheduler ~provider_id =
  Option.map
    (fun seats -> seats.scheduler)
    (String_map.find_opt provider_id (Atomic.get published_seats))
;;

let limiting ~provider_id =
  match scheduler ~provider_id, Atomic.get lenders with
  | (Some _ as published), (Some _ | None) -> published
  | None, Some lender_of -> Some (Slot_scheduler.borrowed (lender_of provider_id))
  | None, None -> None
;;
