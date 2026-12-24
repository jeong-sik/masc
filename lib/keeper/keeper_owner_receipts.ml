module Actor = Keeper_owner_actor
module Receipts = Keeper_chat_receipts
module Store = Keeper_owner_store

type answer = (Receipts.receipt_resolution_outcome, Keeper_owner_error.error) result -> unit

(* A task whose last pending receipt arrived is claimable now. Any
   other outcome changed nothing, so no claim is newly possible. *)
let conclude a response ~answer =
  answer response;
  match response with
  | Ok Receipts.Receipt_resolved -> Keeper_owner_slot.start_next_turn a
  | Ok (Receipts.Receipt_already_arrived | Receipts.Receipt_without_owner) | Error _ -> ()
;;

let resolve (a : Actor.t) ~label ~request_id resolution =
  Store.write a ~label (fun store ->
    Receipts.resolve_receipt store ~now:(a.now ()) ~request_id ~resolution)
;;

let arrived a ~request_id ~resolution ~answer =
  conclude a ~answer (resolve a ~label:"record a retained receipt arrival" ~request_id resolution)
;;

(* The entry is read, the receipt written and the entry resolved in
   this one command, so no arrival, claim or second settlement runs
   between the read and the write. The write is outside the store's
   transaction, and a failed write is not a store fault. *)
let settle_lost a ~request_id ~retain ~answer =
  let open Result.Syntax in
  conclude a ~answer
    (let* entry = Store.read a ~label:"read a receipt wait" (fun store ->
       Receipts.receipt_entry store ~request_id) in
     match entry with
     | Receipts.Receipt_entry_absent -> Ok Receipts.Receipt_without_owner
     | Receipts.Receipt_entry_arrived -> Ok Receipts.Receipt_already_arrived
     | Receipts.Receipt_entry_pending ->
       (* An exception from the caller's write must not leave the loop:
          the Owner would answer no later command. *)
       let written =
         try retain () with
         | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
         | exn ->
           Error (Printf.sprintf "writing the lost receipt raised: %s" (Printexc.to_string exn)) in
       let* () = Result.map_error (fun detail -> Keeper_owner_error.Store_unavailable detail) written in
       resolve a ~label:"record a lost receipt source" ~request_id Keeper_semantic_execution.Source_lost)
;;
