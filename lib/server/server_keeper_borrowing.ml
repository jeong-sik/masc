module Lending = Keeper_process_lending_wire
module Codec = Server_keeper_lending_codec
module Slot_scheduler = Llm_provider.Slot_scheduler
module Account_call = Runtime_account_call

exception Not_counted of string

let () =
  Printexc.register_printer (function
    | Not_counted detail -> Some ("the server lent no slot: " ^ detail)
    | _ -> None)
;;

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

type held =
  { loan : Lending.held
  ; recall : exn -> unit
  }

(* One domain runs the whole process, and no change of these fields spans a
   suspension point. *)
type t =
  { say : Lending.to_server -> unit
  ; mutable waiting : waiting list  (** The last asked first. *)
  ; mutable held : held list
  ; mutable early : Lending.standing list option
      (** What the server knew before the configuration was loaded here.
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

let lender t resource ~on_grant ~recall : Slot_scheduler.lender =
  (* The slots of one scheduler are alike, so any of them is given back. *)
  let mine = ref [] in
  let ask patience ~line_joined ended =
    let lease = Random_id.uuid_v7 () in
    let wanted : Lending.wanted = { lease; resource; patience } in
    let reply reply =
      (match reply with
       | Slot_lent grant ->
         mine := lease :: !mine;
         t.held <- { loan = { lease; resource }; recall } :: t.held;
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
      t.held <- List.filter (fun { loan; _ } -> not (String.equal loan.lease lease)) t.held;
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

(* Only the call of an account comes with a grant, and can lose it. *)
let slot_lender t = lender t ~on_grant:ignore ~recall:ignore
let permit_lender t key = slot_lender t (Provider_permit { pool = Codec.pool_to_wire key })

let account_call t request provider_account_id : Account_call.loan =
  match Codec.turn_to_wire request with
  | Error detail -> invalid_arg ("Server_keeper_borrowing: " ^ detail)
  | Ok turn ->
    let grant = ref None in
    let recalled, recall = Eio.Promise.create () in
    { lender =
        lender t
          ~on_grant:(fun given -> grant := given)
          ~recall:(fun exn -> ignore (Eio.Promise.try_resolve recall exn : bool))
          (Account_call
             { provider_account_id =
                 Authz_types.Provider_account_id.to_string provider_account_id
             ; turn
             })
    ; granted = (fun () -> !grant)
    ; recalled
    }
;;

let install ~sw ~say =
  let t = { say; waiting = []; held = []; early = Some [] } in
  Llm_provider.Provider_admission.borrow_from (permit_lender t);
  Runtime_official_client_seats.borrow_from (fun provider_id ->
    slot_lender t (Official_client_seat { provider_id }));
  Account_call.borrow_from (account_call t);
  (* A note comes from any thread, and only this one writes to the connection. *)
  let notes = Eio.Stream.create max_int in
  Runtime_shared_standing.observe (fun noted ~changed:_ -> Eio.Stream.add notes noted);
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec pass_on () =
      t.say (Noted (Codec.note_to_wire (Eio.Stream.take notes)));
      pass_on ()
    in
    pass_on ());
  t
;;

(* {1 What the server says} *)

let account_refused refusal =
  match Keeper_account_refusal.of_wire refusal with
  | Ok refusal -> Account_call.Not_lent refusal
  | Error detail -> Failure detail
;;

let refusal_to_exn : Lending.refusal -> exn = function
  | Not_counted detail -> Not_counted detail
  | Account_refused refusal -> account_refused refusal
;;

(* An answer to a request that left says nothing: its [Given_back] is on the
   way. The same holds for one that was said before. *)
let ended t lease reply = Option.iter (fun waiting -> waiting.reply reply) (take_waiting t lease)

let take_standing take standing =
  match Codec.standing_of_wire standing with
  | Ok standing -> take standing
  | Error detail -> Log.Keeper.error "keeper process: a standing does not decode: %s" detail
;;

let join standing = ignore (Runtime_shared_standing.join standing : bool)

(* The server counts it until it is given back, whichever side of the grant the
   request is on. *)
let recall t lease exn =
  match take_waiting t lease with
  | Some waiting ->
    waiting.reply (Not_lent exn);
    t.say (Given_back { lease })
  | None ->
    List.iter
      (fun { loan; recall } -> if String.equal loan.lease lease then recall exn)
      t.held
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
  | Recalled { lease; refusal } -> recall t lease (account_refused refusal)
  | Known_here standings ->
    (match t.early with
     | Some early -> t.early <- Some (early @ standings)
     | None -> List.iter (take_standing join) standings)
  (* It follows this process's hello, so the configuration is loaded. *)
  | Told standings ->
    List.iter (take_standing Runtime_shared_standing.adopt) standings;
    t.say Heard
;;

let configured t =
  Option.iter (List.iter (take_standing join)) t.early;
  t.early <- None
;;

let declaration t : Lending.declaration =
  { held = List.map (fun { loan; _ } -> loan) t.held
  ; wanted = List.rev_map (fun { wanted; _ } -> wanted) t.waiting
  ; standings = List.map Codec.standing_to_wire (Runtime_shared_standing.all ())
  }
;;
