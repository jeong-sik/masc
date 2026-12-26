module Lending = Keeper_process_lending_wire
module Codec = Server_keeper_lending_codec
module Slot_scheduler = Llm_provider.Slot_scheduler
module Account_call = Runtime_account_call

(* How a request ends. *)
type reply =
  | Slot_lent of Runtime_account_access.grant option
  | No_slot_free
  | Not_lent of exn

type waiting =
  { wanted : Lending.wanted
  ; line_joined : unit -> unit
  ; reply : reply -> unit
  }

(* One domain runs the whole process, and no change of these fields spans a
   suspension point. *)
type t =
  { say : Lending.to_server -> unit
  ; mutable waiting : waiting list  (** The last asked first. *)
  ; mutable held : Lending.held list
  ; mutable early_notes : Lending.note list option
      (** The notes told before the configuration was loaded, the last first.
          [None] once it is. *)
  }

let take_waiting t lease =
  let ours, others =
    List.partition (fun { wanted; _ } -> String.equal wanted.lease lease) t.waiting
  in
  t.waiting <- others;
  List.nth_opt ours 0
;;

(* {1 Asking} *)

let lender t resource ~on_grant : Slot_scheduler.lender =
  (* The slots of one scheduler are alike, so any of them is given back. *)
  let mine = ref [] in
  let ask patience ~line_joined ended =
    let lease = Random_id.uuid_v7 () in
    let wanted : Lending.wanted = { lease; resource; patience } in
    let reply reply =
      (match reply with
       | Slot_lent grant ->
         mine := lease :: !mine;
         t.held <- { lease; resource } :: t.held;
         on_grant grant
       | No_slot_free | Not_lent _ -> ());
      ended reply
    in
    t.waiting <- { wanted; line_joined; reply } :: t.waiting;
    t.say (Wanted wanted);
    lease
  in
  (* A request that has its answer was taken out of the line by it. *)
  let leave lease =
    match take_waiting t lease with
    | Some _ ->
      t.say (Given_back { lease });
      `Left_queue
    | None -> if List.exists (String.equal lease) !mine then `Owns_slot else `Left_queue
  in
  let give_back () =
    match !mine with
    | [] -> invalid_arg "Server_keeper_borrowing: a slot was given back that was not lent"
    | lease :: others ->
      mine := others;
      t.held <-
        List.filter (fun (held : Lending.held) -> not (String.equal held.lease lease)) t.held;
      t.say (Given_back { lease })
  in
  let ask_in_line admission_class : Slot_scheduler.loan =
    let answer, tell = Eio.Promise.create () in
    let settled, settle = Eio.Promise.create () in
    (* Before the request joined the line its end is the first answer. *)
    let finish first later =
      if not (Eio.Promise.try_resolve tell first) then Eio.Promise.resolve settle later
    in
    let refuse exn = finish (Slot_scheduler.Refused exn) (Error exn) in
    let lease =
      ask
        (In_line (Codec.class_to_wire admission_class))
        ~line_joined:(fun () ->
          ignore (Eio.Promise.try_resolve tell Slot_scheduler.Queued : bool))
        (function
          | Slot_lent _ -> finish Slot_scheduler.Lent (Ok ())
          | Not_lent exn -> refuse exn
          | No_slot_free -> refuse (Failure "the server put a request in line that did not wait"))
    in
    { answer; settled; leave = (fun () -> leave lease) }
  in
  let ask_free () =
    let answer, tell = Eio.Promise.create () in
    let lease = ask Only_if_free ~line_joined:ignore (Eio.Promise.resolve tell) in
    match Eio.Promise.await answer with
    | Slot_lent _ -> true
    | No_slot_free -> false
    | Not_lent exn -> raise exn
    | exception exn ->
      (match leave lease with
       | `Left_queue -> ()
       | `Owns_slot -> give_back ());
      raise exn
  in
  { ask = ask_in_line; ask_free; give_back }
;;

let without_grant (_ : Runtime_account_access.grant option) = ()

let permit_lender t key (allowance : Llm_provider.Provider_admission_state.allowance) =
  lender t ~on_grant:without_grant
    (Provider_permit
       { pool = Codec.pool_to_wire key
       ; max = allowance.max
       ; priority_run_limit = allowance.priority_run_limit
       })
;;

let account_call t request provider_account_id : Account_call.loan =
  match Codec.turn_to_wire request with
  | Error detail -> invalid_arg ("Server_keeper_borrowing: " ^ detail)
  | Ok turn ->
    let grant = ref None in
    { lender =
        lender t
          ~on_grant:(fun given -> grant := given)
          (Account_call
             { provider_account_id =
                 Authz_types.Provider_account_id.to_string provider_account_id
             ; turn
             })
    ; granted = (fun () -> !grant)
    }
;;

let install ~sw ~say =
  let t = { say; waiting = []; held = []; early_notes = Some [] } in
  Llm_provider.Provider_admission.borrow_from (permit_lender t);
  Runtime_official_client_seats.borrow_from (fun provider_id ->
    lender t ~on_grant:without_grant (Official_client_seat { provider_id }));
  Account_call.borrow_from (account_call t);
  (* A note comes from any thread, and only this one writes to the connection. *)
  let notes = Eio.Stream.create max_int in
  Runtime_shared_standing.observe (Eio.Stream.add notes);
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec pass_on () =
      t.say (Noted (Codec.note_to_wire (Eio.Stream.take notes)));
      pass_on ()
    in
    pass_on ());
  t
;;

(* {1 What the server says} *)

let refusal_to_exn : Lending.refusal -> exn = function
  | Allowances_conflict detail -> Invalid_argument detail
  | Account_refused refusal ->
    (match Keeper_account_refusal.of_wire refusal with
     | Ok refusal -> Account_call.Not_lent refusal
     | Error detail -> Failure detail)
;;

(* An answer to a request that left says nothing: its [Given_back] is on the
   way. The same holds for one that was said before. *)
let ended t lease reply = Option.iter (fun waiting -> waiting.reply reply) (take_waiting t lease)

let take_note note =
  match Codec.note_of_wire note with
  | Ok noted -> Runtime_shared_standing.apply noted
  | Error detail -> Log.Keeper.error "keeper process: a note does not decode: %s" detail
;;

let receive t : Lending.to_keeper -> unit = function
  | Queued { lease } ->
    List.iter
      (fun { wanted; line_joined; reply = _ } ->
         if String.equal wanted.lease lease then line_joined ())
      t.waiting
  | Lent { lease; grant } ->
    (match Option.map Codec.grant_of_wire grant with
     | None -> ended t lease (Slot_lent None)
     | Some (Ok grant) -> ended t lease (Slot_lent (Some grant))
     | Some (Error detail) ->
       ended t lease (Not_lent (Failure ("the grant does not decode: " ^ detail)));
       t.say (Given_back { lease }))
  | Busy { lease } -> ended t lease No_slot_free
  | Refused { lease; refusal } -> ended t lease (Not_lent (refusal_to_exn refusal))
  | Told notes ->
    (match t.early_notes with
     | Some early -> t.early_notes <- Some (List.rev_append notes early)
     | None -> List.iter take_note notes)
;;

let configured t =
  Option.iter (fun early -> List.iter take_note (List.rev early)) t.early_notes;
  t.early_notes <- None
;;

let declaration t : Lending.declaration =
  { held = t.held
  ; wanted = List.rev_map (fun { wanted; _ } -> wanted) t.waiting
  ; notes = List.map Codec.note_to_wire (Runtime_shared_standing.all ())
  }
;;
