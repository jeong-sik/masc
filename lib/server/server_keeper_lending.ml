module Lending = Keeper_process_lending_wire
module Codec = Server_keeper_lending_codec
module Record = Server_keeper_lending_record
module Shared = Runtime_shared_standing
module Slot_scheduler = Llm_provider.Slot_scheduler
open Result.Syntax

type loan =
  { resource : Lending.resource
  ; return : unit Eio.Promise.u
  ; mutable said : Lending.to_keeper option  (** The last word on the request. *)
  ; mutable recorded : bool  (** The process has it, or is about to hear so. *)
  }

module Subjects = Set.Make (struct
    type t = Shared.subject

    let compare = Stdlib.compare
  end)

type connection =
  { say : Lending.to_keeper -> unit
  ; mutable listens : bool  (** It has taken what it was told last. *)
  ; mutable untold : Subjects.t
  }

type process =
  { lending : t
  ; keeper_name : string
  ; record : Record.t
  ; loans : (Lending.lease_id, loan) Hashtbl.t
  ; mutable connection : connection option
  }

(* The server's own domain runs every change of these fields, and none spans a
   suspension point. *)
and t =
  { sw : Eio.Switch.t
  ; base_path : string
  ; processes : (string, process) Hashtbl.t
  }

let say process message = Option.iter (fun { say; _ } -> say message) process.connection

(* {1 Standings}

   A process is told what the server holds of a subject and not what happened,
   so what waits for a slow one is at most a name for each subject. *)

let tell_untold connection =
  if connection.listens && not (Subjects.is_empty connection.untold)
  then (
    let standings = List.filter_map Shared.standing_of (Subjects.elements connection.untold) in
    connection.untold <- Subjects.empty;
    connection.listens <- false;
    connection.say (Told (List.map Codec.standing_to_wire standings)))
;;

let tell process subject =
  Option.iter
    (fun connection ->
       connection.untold <- Subjects.add subject connection.untold;
       tell_untold connection)
    process.connection
;;

let tell_all t subject = Hashtbl.iter (fun _ process -> tell process subject) t.processes

let not_decoded process what detail =
  Log.Server.error "keeper process %s: %s does not decode: %s" process.keeper_name what detail
;;

(* A process applied its note before it told it, by what it knew then. Where
   the note changed nothing here, only one that speaks against its subject can
   have left the process with another view. *)
let take_note process note =
  match Codec.note_of_wire note with
  | Error detail -> not_decoded process "a note" detail
  | Ok noted ->
    if Shared.apply noted
    then tell_all process.lending (Shared.subject_of noted)
    else if Shared.speaks_against noted
    then tell process (Shared.subject_of noted)
;;

let take_standing process standing =
  match Codec.standing_of_wire standing with
  | Error detail -> not_decoded process "a standing" detail
  | Ok declared ->
    let subject = Shared.subject_of_standing declared in
    if Shared.join declared then tell_all process.lending subject;
    (match Shared.standing_of subject with
     | Some here when here <> declared -> tell process subject
     | Some _ | None -> ())
;;

(* {2 What a request counts against} *)

type refused =
  { refusal : Keeper_account_refusal.t
  ; ends_a_call : bool  (** Also of a call that runs already. *)
  }

(* A log that cannot be read now says nothing of the turn, and a Keeper that was
   given another Runtime starts its next call there. *)
let ends_a_call : Runtime_account_access.refusal -> bool = function
  | Not_published | Zone_uncertain _ | Not_the_assigned_runtime _
  | Turn_refused (Denied Authorization_uncertain) -> false
  | No_operator | No_operator_keeper _ | Operator_cannot_use_person_home
  | Operator_cannot_use_person_runtime _
  | Turn_refused
      ( Not_bootstrapped | Keeper_not_made _ | No_authorized_runtime _
      | Denied
          ( Principal_inactive _ | Auth_binding_inactive | Membership_inactive _ | Pat_expired
          | Pat_scope_not_explicit | Invocation_not_allowed | Initiator_grant_not_current _
          | Executor_grant_not_current _ | Runtime_unavailable _ | Provider_account_unavailable _
          | Runtime_out_of_scope _ | Channel_out_of_scope _ | Effects_out_of_scope _
          | Revocation_pending _ | Dependencies_not_cleared ) )
  | Runtime_lent | Not_active _
  | No_membership _ | Home_unresolved _ | Not_a_declared_home | Not_the_account_home _
  | Not_the_account_integration _ | Not_the_account_key _ | Account_key_unusable _
  | Home_asks_for_environment _ | Account_unavailable _ | Account_unread _ | Host_account _ -> true
;;

(* The turn must be one of the Keeper this process runs. *)
let turn_of_process { keeper_name; _ } turn =
  let not_its_own detail =
    Log.Server.error "keeper process %s: the call of an account: %s" keeper_name detail;
    { refusal = Keeper_account_refusal.Caller_not_authorized; ends_a_call = true }
  in
  let* request = Codec.turn_of_wire ~keeper_name turn |> Result.map_error not_its_own in
  let of_person ~owner ~keeper_id =
    match Runtime_account_access.engine_keeper_admission keeper_name with
    | Active_person_keeper own
      when Authz_types.User_id.equal own.owner owner
           && Authz_types.Keeper_id.equal own.keeper_id keeper_id -> Ok request
    | Owner_disabled _ ->
      Error { refusal = Keeper_account_refusal.Owner_inactive; ends_a_call = true }
    | Authz_uncertain ->
      Error
        { refusal = Keeper_account_refusal.Authorization_zone_uncertain; ends_a_call = false }
    | Active_person_keeper _ | Registered_operator_keeper | Unregistered_keeper ->
      Error (not_its_own "the turn is another Keeper's")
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
    { refusal =
        Keeper_turn_account.account_refused refusal
        |> Keeper_account_refusal.of_core_error
        |> Option.value ~default:Keeper_account_refusal.Provider_account_unavailable
    ; ends_a_call = ends_a_call refusal
    })
;;

type counted =
  { scheduler : Slot_scheduler.t option  (** [None] when nothing limits it. *)
  ; grant : unit -> (Lending.grant option, Lending.refusal) result
  }

let nothing_granted () = Ok None
let account_of_wire id =
  Authz_types.Provider_account_id.of_string id |> Result.map_error Authz_id.error_to_string
;;

(* [Error] is a resource this build cannot name. *)
let counted process : Lending.resource -> (counted, string) result = function
  | Provider_permit { pool } ->
    let+ key = Codec.pool_of_wire pool in
    { scheduler = Llm_provider.Provider_admission.lend key; grant = nothing_granted }
  | Official_client_seat { provider_id } ->
    Ok
      { scheduler = Runtime_official_client_seats.scheduler ~provider_id
      ; grant = nothing_granted
      }
  | Account_call { provider_account_id; turn } ->
    let+ account = account_of_wire provider_account_id in
    { scheduler = Some (Runtime_account_call.lend account)
    ; grant =
        (fun () ->
          grant_of process turn account
          |> Result.map (fun grant -> Some (Codec.grant_to_wire grant))
          |> Result.map_error (fun { refusal; ends_a_call = _ } ->
            Lending.Account_refused (Keeper_account_refusal.to_wire refusal)))
    }
;;

(* {1 Lending} *)

let give_back loan = ignore (Eio.Promise.try_resolve loan.return () : bool)

let answer process loan message =
  loan.said <- Some message;
  say process message
;;

let refuse process loan lease refusal = answer process loan (Refused { lease; refusal })

(* [run] holds a slot for as long as it runs, so the slot is free the moment
   the loan is returned. A server that ends cancels it, and the record stays:
   the process still holds what it was lent. *)
let open_loan process lease resource ~recorded run =
  let returned, return = Eio.Promise.create () in
  let loan = { resource; return; said = None; recorded } in
  let over () =
    Hashtbl.remove process.loans lease;
    if loan.recorded then Record.remove process.record lease
  in
  Hashtbl.replace process.loans lease loan;
  Eio.Fiber.fork ~sw:process.lending.sw (fun () ->
    match Eio.Fiber.first (fun () -> Eio.Promise.await returned) (fun () -> run loan) with
    | () -> over ()
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    (* What goes wrong with one loan ends that request, not the server. *)
    | exception exn ->
      let detail = Printexc.to_string exn in
      Log.Server.error "keeper process %s: a loan failed: %s" process.keeper_name detail;
      over ();
      refuse process loan lease (Not_counted detail))
;;

let hand_over process loan lease grant =
  match grant () with
  | Error refusal -> refuse process loan lease refusal
  | Ok grant ->
    (match Record.add process.record { lease; resource = loan.resource } with
     | Error detail ->
       refuse process loan lease (Not_counted ("the loan could not be recorded: " ^ detail))
     | Ok () ->
       loan.recorded <- true;
       answer process loan (Lent { lease; grant });
       Eio.Fiber.await_cancel ())
;;

let holding scheduler run =
  Fun.protect run ~finally:(fun () -> Slot_scheduler.release scheduler)
;;

let lend process lease (patience : Lending.patience) loan =
  match counted process loan.resource with
  | Error detail -> refuse process loan lease (Not_counted detail)
  | Ok { scheduler = None; grant } -> hand_over process loan lease grant
  | Ok { scheduler = Some scheduler; grant } ->
    (match patience with
     | In_line admission_class ->
       Slot_scheduler.with_permit
         ~on_queue:(fun () ->
           answer process loan (Queued { lease });
           ignore)
         ~admission_class:(Codec.class_of_wire admission_class)
         scheduler
         (fun () -> hand_over process loan lease grant)
     | Only_if_free ->
       if Slot_scheduler.try_acquire scheduler
       then holding scheduler (fun () -> hand_over process loan lease grant)
       else answer process loan (Busy { lease }))
;;

(* The server before this one recorded the loan and died before the process
   heard of it. The slot is counted; whether the turn may still have the account
   is judged now. *)
let say_again process loan lease =
  match counted process loan.resource with
  | Error detail -> refuse process loan lease (Not_counted detail)
  | Ok { grant; scheduler = _ } ->
    (match grant () with
     | Ok grant -> answer process loan (Lent { lease; grant })
     | Error refusal ->
       refuse process loan lease refusal;
       give_back loan)
;;

let take_wanted process ({ lease; resource; patience } : Lending.wanted) =
  match Hashtbl.find_opt process.loans lease with
  (* Asked before the connection broke: it kept its place. *)
  | Some { said = Some said; _ } -> say process said
  | Some ({ said = None; _ } as loan) -> say_again process loan lease
  | None -> open_loan process lease resource ~recorded:false (lend process lease patience)
;;

(* A server lends nothing without a record, so its successor knows of every
   loan before the process says a word. *)
let check_held process ({ lease; resource = _ } : Lending.held) =
  if not (Hashtbl.mem process.loans lease)
  then
    Log.Server.error "keeper process %s says it holds the loan %s, of which there is no record"
      process.keeper_name lease
;;

let count_recorded process ({ lease; resource } : Lending.held) =
  match counted process resource with
  | Error detail ->
    Log.Server.error "keeper process %s holds what this server cannot name: %s"
      process.keeper_name detail
  | Ok { scheduler; grant = _ } ->
    Option.iter Slot_scheduler.count_held scheduler;
    open_loan process lease resource ~recorded:true (fun (_ : loan) ->
      match scheduler with
      | None -> Eio.Fiber.await_cancel ()
      | Some scheduler -> holding scheduler Eio.Fiber.await_cancel)
;;

(* {2 Calls of an account that run} *)

let judge_again process (lease, loan) =
  match loan.resource with
  | Provider_permit _ | Official_client_seat _ -> ()
  | Account_call { provider_account_id; turn } ->
    (match
       let* account = account_of_wire provider_account_id in
       Ok (grant_of process turn account)
     with
     | Ok (Ok (_ : Runtime_account_access.grant) | Error { ends_a_call = false; refusal = _ }) ->
       ()
     | Ok (Error { refusal; ends_a_call = true }) ->
       answer process loan
         (Recalled { lease; refusal = Keeper_account_refusal.to_wire refusal })
     | Error detail -> not_decoded process "an account" detail
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       Log.Server.error "keeper process %s: a call was not judged again: %s" process.keeper_name
         (Printexc.to_string exn))
;;

let judge_lent process =
  Hashtbl.to_seq process.loans
  |> Seq.filter (fun (_, loan) -> loan.recorded)
  |> List.of_seq
  |> List.iter (judge_again process)
;;

(* {1 The processes} *)

let process t ~keeper_name =
  match Hashtbl.find_opt t.processes keeper_name with
  | Some process -> process
  | None ->
    let process =
      { lending = t
      ; keeper_name
      ; record = Record.of_keeper ~base_path:t.base_path ~keeper_name
      ; loans = Hashtbl.create 8
      ; connection = None
      }
    in
    Hashtbl.replace t.processes keeper_name process;
    process
;;

let runs ~base_path ~keeper_name =
  match
    Keeper_process_lease.is_held ~path:(Server_keeper_process_paths.lease ~base_path ~keeper_name)
  with
  | Ok held -> held
  (* Nobody can say that it has ended. *)
  | Error error ->
    Log.Server.error "keeper process %s: its lease: %s" keeper_name
      (Keeper_process_lease.error_to_string error);
    true
;;

let take_over t keeper_name =
  let process = process t ~keeper_name in
  if runs ~base_path:t.base_path ~keeper_name
  then List.iter (count_recorded process) (Record.all process.record)
  else Record.clear process.record
;;

(* [heard] of either runs on any domain, and only this one writes to a
   connection. *)
let follow_standings t =
  let changed = Eio.Stream.create max_int in
  Shared.observe (fun noted ~changed:did ->
    if did then Eio.Stream.add changed (Shared.subject_of noted));
  let rec pass_on () =
    tell_all t (Eio.Stream.take changed);
    pass_on ()
  in
  Eio.Fiber.fork_daemon ~sw:t.sw pass_on
;;

let follow_authorization t =
  let changed = Eio.Stream.create 1 in
  let unsubscribe =
    Authz_zone.subscribe (fun (_ : Authz_zone.publication) ->
      if Eio.Stream.is_empty changed then Eio.Stream.add changed ())
  in
  Eio.Switch.on_release t.sw unsubscribe;
  let rec judge () =
    Eio.Stream.take changed;
    List.iter judge_lent (List.of_seq (Hashtbl.to_seq_values t.processes));
    judge ()
  in
  Eio.Fiber.fork_daemon ~sw:t.sw judge
;;

let start ~sw ~base_path =
  let t = { sw; base_path; processes = Hashtbl.create 16 } in
  List.iter (take_over t) (Server_keeper_process_paths.keepers ~base_path);
  follow_standings t;
  follow_authorization t;
  t
;;

(* {1 One process} *)

let connected process ~say =
  say (Lending.Known_here (List.map Codec.standing_to_wire (Shared.all ())));
  process.connection <- Some { say; listens = false; untold = Subjects.empty }
;;

let disconnected process = process.connection <- None

let listens process =
  Option.iter
    (fun connection ->
       connection.listens <- true;
       tell_untold connection)
    process.connection
;;

let said_hello process ({ held; wanted; standings } : Lending.declaration) =
  let named = Hashtbl.create 8 in
  List.iter (fun ({ lease; _ } : Lending.held) -> Hashtbl.replace named lease ()) held;
  List.iter (fun ({ lease; _ } : Lending.wanted) -> Hashtbl.replace named lease ()) wanted;
  Hashtbl.iter
    (fun lease loan -> if not (Hashtbl.mem named lease) then give_back loan)
    process.loans;
  List.iter (check_held process) held;
  List.iter (take_wanted process) wanted;
  judge_lent process;
  List.iter (take_standing process) standings;
  listens process
;;

let receive process : Lending.to_server -> unit = function
  | Wanted wanted -> take_wanted process wanted
  | Given_back { lease } -> Option.iter give_back (Hashtbl.find_opt process.loans lease)
  | Noted note -> take_note process note
  | Heard -> listens process
;;

let ended process =
  Hashtbl.iter (fun (_ : Lending.lease_id) loan -> give_back loan) process.loans;
  Record.clear process.record
;;
