module Lending = Keeper_process_lending_wire
module Codec = Server_keeper_lending_codec
module Slot_scheduler = Llm_provider.Slot_scheduler
module Provider_admission = Llm_provider.Provider_admission
open Result.Syntax

(* {1 Until every living process is known} *)

type reserved =
  { still_unknown : string list
  ; grant : unit -> unit
  }

let reserve ~living =
  { still_unknown = living
  ; grant = (if List.is_empty living then Fun.id else Slot_scheduler.hold_back_grants ())
  }
;;

let living ~base_path =
  List.filter
    (fun keeper_name ->
       match
         Keeper_process_lease.is_held
           ~path:(Server_keeper_process_paths.lease ~base_path ~keeper_name)
       with
       | Ok held -> held
       (* Nobody can say that it holds nothing. *)
       | Error error ->
         Log.Server.error "keeper process %s: its lease: %s" keeper_name
           (Keeper_process_lease.error_to_string error);
         true)
    (Server_keeper_process_paths.keepers ~base_path)
;;

(* {1 Loans} *)

type loan =
  { mutable said : Lending.to_keeper option  (** The last word on the request. *)
  ; return : unit Eio.Promise.u
  }

type process =
  { lending : t
  ; keeper_name : string
  ; loans : (Lending.lease_id, loan) Hashtbl.t
  ; mutable say : (Lending.to_keeper -> unit) option
  }

(* The server's own domain runs every change of these fields, and none spans a
   suspension point. Only [notes] is added to from elsewhere. *)
and t =
  { sw : Eio.Switch.t
  ; processes : (string, process) Hashtbl.t
  ; mutable still_unknown : string list
  ; all_known : unit Eio.Promise.t
  ; tell_all_known : unit Eio.Promise.u
  ; grant : unit -> unit
  }

let say process message = Option.iter (fun say -> say message) process.say

(* {2 Notes} *)

let tell_others t ?from notes =
  Hashtbl.to_seq_values t.processes
  |> List.of_seq
  |> List.iter (fun process ->
    if not (Option.equal String.equal from (Some process.keeper_name))
    then say process (Lending.Told notes))
;;

let take_notes process notes =
  let applied note =
    match Codec.note_of_wire note with
    | Ok noted ->
      Runtime_shared_standing.apply noted;
      true
    | Error detail ->
      Log.Server.error "keeper process %s: a note does not decode: %s" process.keeper_name detail;
      false
  in
  match List.filter applied notes with
  | [] -> ()
  | _ :: _ as notes -> tell_others process.lending ~from:process.keeper_name notes
;;

let start ~sw ({ still_unknown; grant } : reserved) =
  let all_known, tell_all_known = Eio.Promise.create () in
  if List.is_empty still_unknown then Eio.Promise.resolve tell_all_known ();
  let t =
    { sw; processes = Hashtbl.create 16; still_unknown; all_known; tell_all_known; grant }
  in
  (* Notes come from any domain, and only this one writes to a connection. *)
  let notes = Eio.Stream.create max_int in
  Runtime_shared_standing.observe (Eio.Stream.add notes);
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec pass_on () =
      tell_others t [ Codec.note_to_wire (Eio.Stream.take notes) ];
      pass_on ()
    in
    pass_on ());
  t
;;

let process t ~keeper_name =
  match Hashtbl.find_opt t.processes keeper_name with
  | Some process -> process
  | None ->
    let process = { lending = t; keeper_name; loans = Hashtbl.create 8; say = None } in
    Hashtbl.replace t.processes keeper_name process;
    process
;;

let known { lending = t; keeper_name; _ } =
  match t.still_unknown with
  | [] -> ()
  | _ :: _ ->
    t.still_unknown <-
      List.filter (fun unknown -> not (String.equal unknown keeper_name)) t.still_unknown;
    if List.is_empty t.still_unknown
    then (
      t.grant ();
      Eio.Promise.resolve t.tell_all_known ())
;;

(* {2 What a request counts against} *)

let account_refused refusal = Lending.Account_refused (Keeper_account_refusal.to_wire refusal)

(* The turn must be one of the Keeper this process runs. *)
let turn_of_process { keeper_name; _ } turn =
  let not_its_own detail =
    Log.Server.error "keeper process %s: the call of an account: %s" keeper_name detail;
    account_refused Keeper_account_refusal.Caller_not_authorized
  in
  let* request = Codec.turn_of_wire ~keeper_name turn |> Result.map_error not_its_own in
  let of_person ~owner ~keeper_id =
    match Runtime_account_access.engine_keeper_admission keeper_name with
    | Active_person_keeper own
      when Authz_types.User_id.equal own.owner owner
           && Authz_types.Keeper_id.equal own.keeper_id keeper_id -> Ok request
    | Active_person_keeper _ | Registered_operator_keeper | Owner_disabled _ | Unregistered_keeper
    | Authz_uncertain -> Error (not_its_own "the turn is another Keeper's")
  in
  match request with
  | Keeper_turn { owner; keeper_id; _ } | Guest_turn { owner; keeper_id; _ } ->
    of_person ~owner ~keeper_id
  | Operator_keeper_turn _ -> Ok request
  | Own_account _ | Operator_call -> Error (not_its_own "the turn is no Keeper's")
;;

(* Judged when the call is lent, as a turn in the server is judged inside it. *)
let grant_of process turn provider_account_id =
  let* request = turn_of_process process turn in
  Runtime_account_access.grant_for request provider_account_id
  |> Result.map_error (fun refusal ->
    Keeper_turn_account.account_refused refusal
    |> Keeper_account_refusal.of_core_error
    |> Option.value ~default:Keeper_account_refusal.Provider_account_unavailable
    |> account_refused)
;;

type counted =
  { scheduler : Slot_scheduler.t option  (** [None] when nothing limits it. *)
  ; conflict : string option
  ; grant : unit -> (Lending.grant option, Lending.refusal) result
  }

let nothing_granted () = Ok None

(* [Error] is a resource this build cannot name. *)
let counted process : Lending.resource -> (counted, string) result = function
  | Provider_permit { pool; max; priority_run_limit } ->
    let+ key = Codec.pool_of_wire pool in
    let scheduler, conflict =
      Provider_admission.lend key ~declared:{ max; priority_run_limit }
    in
    { scheduler = Some scheduler; conflict; grant = nothing_granted }
  | Official_client_seat { provider_id } ->
    Ok
      { scheduler = Runtime_official_client_seats.scheduler ~provider_id
      ; conflict = None
      ; grant = nothing_granted
      }
  | Account_call { provider_account_id; turn } ->
    let+ account =
      Authz_types.Provider_account_id.of_string provider_account_id
      |> Result.map_error Authz_id.error_to_string
    in
    { scheduler = Some (Runtime_account_call.lend account)
    ; conflict = None
    ; grant =
        (fun () ->
          grant_of process turn account
          |> Result.map (fun grant -> Some (Codec.grant_to_wire grant)))
    }
;;

(* {2 Lending} *)

let give_back loan = ignore (Eio.Promise.try_resolve loan.return () : bool)

(* [run] holds a slot for as long as it runs, so the slot is free the moment
   the loan is returned. *)
let open_loan process lease run =
  let returned, return = Eio.Promise.create () in
  let loan = { said = None; return } in
  Hashtbl.replace process.loans lease loan;
  Eio.Fiber.fork ~sw:process.lending.sw (fun () ->
    Fun.protect
      (fun () -> Eio.Fiber.first (fun () -> Eio.Promise.await returned) (fun () -> run loan))
      ~finally:(fun () -> Hashtbl.remove process.loans lease))
;;

let answer process loan message =
  loan.said <- Some message;
  say process message
;;

let lend process ({ lease; resource; patience } : Lending.wanted) loan =
  let refuse refusal = answer process loan (Refused { lease; refusal }) in
  let hold_with grant =
    match grant () with
    | Error refusal -> refuse refusal
    | Ok grant ->
      answer process loan (Lent { lease; grant });
      Eio.Fiber.await_cancel ()
  in
  match counted process resource with
  | Error detail | Ok { conflict = Some detail; _ } -> refuse (Allowances_conflict detail)
  | Ok { scheduler = None; conflict = None; grant } -> hold_with grant
  | Ok { scheduler = Some scheduler; conflict = None; grant } ->
    (match patience with
     | In_line admission_class ->
       Slot_scheduler.with_permit
         ~on_queue:(fun () ->
           answer process loan (Queued { lease });
           ignore)
         ~admission_class:(Codec.class_of_wire admission_class)
         scheduler
         (fun () -> hold_with grant)
     | Only_if_free ->
       (* Before that no slot is free for anybody. *)
       Eio.Promise.await process.lending.all_known;
       if Slot_scheduler.try_acquire scheduler
       then
         Fun.protect
           (fun () -> hold_with grant)
           ~finally:(fun () -> Slot_scheduler.release scheduler)
       else answer process loan (Busy { lease }))
;;

let take_wanted process (wanted : Lending.wanted) =
  match Hashtbl.find_opt process.loans wanted.lease with
  (* Asked before the connection broke: it kept its place. *)
  | Some { said; _ } -> Option.iter (say process) said
  | None -> open_loan process wanted.lease (lend process wanted)
;;

let take_held process ({ lease; resource } : Lending.held) =
  if not (Hashtbl.mem process.loans lease)
  then (
    match counted process resource with
    | Error detail ->
      Log.Server.error "keeper process %s holds what this server cannot name: %s"
        process.keeper_name detail
    | Ok { scheduler = None; _ } -> ()
    | Ok { scheduler = Some scheduler; _ } ->
      Slot_scheduler.count_held scheduler;
      open_loan process lease (fun (_ : loan) ->
        Fun.protect Eio.Fiber.await_cancel ~finally:(fun () -> Slot_scheduler.release scheduler)))
;;

(* {1 One process} *)

let connected process ~say:tell =
  tell (Lending.Told (List.map Codec.note_to_wire (Runtime_shared_standing.all ())));
  process.say <- Some tell
;;

let disconnected process = process.say <- None

let said_hello process ({ held; wanted; notes } : Lending.declaration) =
  let named = Hashtbl.create 8 in
  List.iter (fun ({ lease; _ } : Lending.held) -> Hashtbl.replace named lease ()) held;
  List.iter (fun ({ lease; _ } : Lending.wanted) -> Hashtbl.replace named lease ()) wanted;
  Hashtbl.iter
    (fun lease loan -> if not (Hashtbl.mem named lease) then give_back loan)
    process.loans;
  List.iter (take_held process) held;
  List.iter (take_wanted process) wanted;
  take_notes process notes;
  known process
;;

let receive process : Lending.to_server -> unit = function
  | Wanted wanted -> take_wanted process wanted
  | Given_back { lease } -> Option.iter give_back (Hashtbl.find_opt process.loans lease)
  | Noted note -> take_notes process [ note ]
;;

let ended process =
  Hashtbl.iter (fun (_ : Lending.lease_id) loan -> give_back loan) process.loans;
  known process
;;
