module Slot_scheduler = Llm_provider.Slot_scheduler
module Id = Authz_types.Provider_account_id

type t =
  { of_account : Id.t
  ; grant : Runtime_account_access.grant option
  }

let account call = call.of_account
let grant call = call.grant

exception Not_lent of Keeper_account_refusal.t

type loan =
  { lender : Slot_scheduler.lender
  ; granted : unit -> Runtime_account_access.grant option
  ; recalled : exn Eio.Promise.t
  }

(* Set once, in a process whose calls another process counts. *)
let lenders : (Runtime_account_access.request -> Id.t -> loan) option Atomic.t = Atomic.make None

let borrow_from lender_of =
  Slot_scheduler.hold_elsewhere ();
  Atomic.set lenders (Some lender_of)
;;

(* This keeps two official clients off the credential of one home: a scheduler
   of one slot for each account a call was made of. *)
let schedulers : (string, Slot_scheduler.t) Hashtbl.t = Hashtbl.create 8
let schedulers_mutex = Mutex.create ()

let lend provider_account_id =
  let key = Id.to_string provider_account_id in
  Mutex.protect schedulers_mutex (fun () ->
    match Hashtbl.find_opt schedulers key with
    | Some scheduler -> scheduler
    | None ->
      let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:None in
      Hashtbl.replace schedulers key scheduler;
      scheduler)
;;

type counted =
  { scheduler : Slot_scheduler.t
  ; run : 'a. (t -> 'a) -> 'a  (** Runs in the call that has the slot. *)
  }

let counted_of ?turn provider_account_id =
  match Atomic.get lenders, turn with
  | None, (Some (_ : Runtime_account_access.request) | None) ->
    { scheduler = lend provider_account_id
    ; run = (fun f -> f { of_account = provider_account_id; grant = None })
    }
  | Some lender_of, Some turn ->
    let { lender; granted; recalled } = lender_of turn provider_account_id in
    { scheduler = Slot_scheduler.borrowed lender
    ; run =
        (fun f ->
          Eio.Fiber.first
            (fun () -> f { of_account = provider_account_id; grant = granted () })
            (fun () -> raise (Eio.Promise.await recalled)))
    }
  | Some _, None -> raise Slot_scheduler.Slots_held_elsewhere
;;

(* All calls wait in one line, so in the order they came. *)
let admission_class = Llm_provider.Admission_class.Standard

(* Runs [f] in the call that took the slot, and gives it on. *)
let holding { scheduler; run } f =
  Fun.protect (fun () -> run f) ~finally:(fun () -> Slot_scheduler.release scheduler)
;;

type 'a acquire_result =
  | Acquired of 'a
  | Account_busy of Id.t
  | Not_authorized of Keeper_account_refusal.t

let try_acquire ?turn provider_account_id f =
  let counted = counted_of ?turn provider_account_id in
  match
    if Slot_scheduler.try_acquire counted.scheduler then Some (holding counted f) else None
  with
  | Some value -> Acquired value
  | None -> Account_busy provider_account_id
  | exception Not_lent refusal -> Not_authorized refusal
;;

let one_call_of provider_account_id ~busy f =
  let counted = counted_of provider_account_id in
  if Slot_scheduler.try_acquire counted.scheduler
  then holding counted f
  else Error busy
;;

(* A fiber that was cancelled after the slot was handed to it does not run the
   work, and outside a fiber the check raises. *)
let run_uncancelled { run; scheduler = _ } f () =
  Eio.Fiber.check ();
  run f
;;

let call_in_turn_of provider_account_id f =
  Eio.Fiber.check ();
  let counted = counted_of provider_account_id in
  Slot_scheduler.with_permit ~admission_class counted.scheduler (run_uncancelled counted f)
;;

let call_in_turn_of_with_timeout ?turn ~clock ~timeout_s provider_account_id f =
  if not (Float.is_finite timeout_s) || timeout_s <= 0.0
  then try_acquire ?turn provider_account_id f
  else (
    Eio.Fiber.check ();
    let counted = counted_of ?turn provider_account_id in
    match
      Slot_scheduler.with_permit_until
        ~clock
        ~deadline_at:(Eio.Time.now clock +. timeout_s)
        ~admission_class
        counted.scheduler
        (run_uncancelled counted f)
    with
    | Ok value -> Acquired value
    | Error `Permit_wait_expired -> Account_busy provider_account_id
    | exception Not_lent refusal -> Not_authorized refusal)
;;
