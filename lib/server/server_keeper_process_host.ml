module Wire = Keeper_process_wire
module Channel = Keeper_process_channel
module Lease = Keeper_process_lease
module Paths = Server_keeper_process_paths
module Socket = Server_keeper_process_socket
module Calls = Server_keeper_process_calls
module Tools = Server_keeper_process_tools
module Lending = Server_keeper_lending

type operation =
  { accepted : Wire.operation_outcome Eio.Promise.t
  ; ended : Wire.operation_state Eio.Promise.t
  }

type stimulus_request =
  { stimulus : Yojson.Safe.t
  ; answer : Wire.stimulus_outcome Eio.Promise.u
  }

type operation_request =
  { operation_id : string
  ; source : Yojson.Safe.t
  ; input : Yojson.Safe.t
  ; accept : Wire.operation_outcome Eio.Promise.u
  ; end_ : Wire.operation_state Eio.Promise.u
  }

type request =
  | Stimulus of stimulus_request
  | Operation of operation_request

module Requests = Map.Make (Int)

type fault =
  | Not_run of string
  | Lease_refused of Lease.error
  | Not_started of string
  | Not_reached of string
  | Not_understood of string
  | System of
      { call : string
      ; argument : string
      ; cause : Unix.error
      }
  | Raised of string

let fault_to_string = function
  | Not_run reason -> "it is not run: " ^ reason
  | Lease_refused error -> "its lease: " ^ Lease.error_to_string error
  | Not_started detail -> "it did not start: " ^ detail
  | Not_reached detail -> "it holds its lease and is not reached: " ^ detail
  | Not_understood detail -> "it and the server do not understand each other: " ^ detail
  | System { call; argument; cause } ->
    Printf.sprintf "%s %s: %s" call argument (Unix.error_message cause)
  | Raised detail -> "raised: " ^ detail
;;

exception Fault of fault

type t =
  { config : Workspace.config
  ; keeper_name : string
  ; executable : string
  ; borrower : Lending.process
  ; mutable channel : (Wire.to_keeper, Wire.to_server) Channel.t option
  ; mutable pid : int option
  ; mutable projection : Wire.projection option
  ; mutable fault : fault option
  ; mutable last_start : float option
  ; mutable next_request : Wire.request_id
  ; mutable requests : request Requests.t
        (** In the order they were made. A stimulus stays until it is answered,
            an operation until it ends, and each new connection gets them all:
            the process answers what it already has. *)
  ; stop_asked : unit Eio.Promise.t
  ; ask_stop : unit Eio.Promise.u
  ; finished : unit Eio.Promise.t
  }

let base_path t = t.config.Workspace.base_path
let projection t = t.projection
let pid t = t.pid
let fault t = t.fault

let failed t fault =
  t.fault <- Some fault;
  Log.Server.error "keeper process %s: %s" t.keeper_name (fault_to_string fault)
;;

let say t message = Option.iter (fun channel -> Channel.send channel message) t.channel

(* {1 Requests} *)

let message_of_request request : request -> Wire.to_keeper = function
  | Stimulus { stimulus; answer = _ } -> Deliver_stimulus { request; stimulus }
  | Operation { operation_id; source; input; accept = _; end_ = _ } ->
    Submit_operation { request; operation_id; source; input }
;;

let ask t request =
  let id = t.next_request in
  t.next_request <- id + 1;
  t.requests <- Requests.add id request t.requests;
  say t (message_of_request id request)
;;

let deliver_stimulus t stimulus =
  let answered, answer = Eio.Promise.create () in
  ask t (Stimulus { stimulus = Keeper_event_queue.stimulus_to_yojson stimulus; answer });
  Eio.Promise.await answered
;;

let submit_operation t ~operation_id ~source ~input =
  let accepted, accept = Eio.Promise.create () in
  let ended, end_ = Eio.Promise.create () in
  let operation_id = Keeper_chat_operation.Operation_id.to_string operation_id in
  ask t (Operation { operation_id; source; input; accept; end_ });
  { accepted; ended }
;;

let resolve promise value = ignore (Eio.Promise.try_resolve promise value : bool)

let stimulus_answered t id outcome =
  match Requests.find_opt id t.requests with
  | Some (Stimulus { answer; stimulus = _ }) ->
    t.requests <- Requests.remove id t.requests;
    resolve answer outcome
  | Some (Operation _) | None ->
    Log.Server.warn "keeper process %s: an answer to stimulus %d, which is not waiting"
      t.keeper_name id
;;

let operation_answered t id (outcome : Wire.operation_outcome) =
  match Requests.find_opt id t.requests with
  | Some (Operation { accept; _ }) ->
    (match outcome with
     | Operation_accepted _ -> ()
     | Operation_refused _ -> t.requests <- Requests.remove id t.requests);
    resolve accept outcome
  | Some (Stimulus _) | None ->
    Log.Server.warn "keeper process %s: an answer to operation %d, which is not waiting"
      t.keeper_name id
;;

let operation_moved t operation_id (state : Wire.operation_state) =
  match state with
  | Queued | Running _ -> ()
  | Succeeded _ | Failed _ | Cancelled _ ->
    let ended, waiting =
      Requests.partition
        (fun _ -> function
           | Operation operation -> String.equal operation.operation_id operation_id
           | Stimulus _ -> false)
        t.requests
    in
    t.requests <- waiting;
    Requests.iter
      (fun _ -> function
         | Operation { end_; _ } -> resolve end_ state
         | Stimulus _ -> ())
      ended
;;

(* {1 What the Keeper asks of the server} *)

let run_board_tool t ~board_name ~turn_ref ~result_projection ~args : Wire.call_answer =
  let turn_ref =
    match turn_ref with
    | None -> Ok None
    | Some text ->
      (match Ids.Turn_ref.of_string text with
       | Some turn_ref -> Ok (Some turn_ref)
       | None -> Error (Printf.sprintf "%S names no turn" text))
  in
  match
    ( Tool_name.Board_name.of_string board_name
    , turn_ref
    , Keeper_meta_store.read_effective_meta t.config t.keeper_name )
  with
  | None, _, _ -> Call_refused (Printf.sprintf "%S is no Board tool" board_name)
  | Some _, Error detail, _ | Some _, Ok _, Error detail -> Call_refused detail
  | Some _, Ok _, Ok None -> Call_refused "the Keeper has no meta"
  | Some board_name, Ok turn_ref, Ok (Some meta) ->
    Answered
      (Tools.result_to_wire
         (Keeper_tool_board_runtime.run_on_board ~meta ~turn_ref
            ~result_projection:(Tools.projection_of_wire result_projection)
            board_name args))
;;

let run_registered_tool t ~name ~args : Wire.call_answer =
  match
    ( Tool_dispatch.lookup_tag name
    , Keeper_meta_store.read_effective_meta t.config t.keeper_name )
  with
  | None, _ -> Call_refused (Printf.sprintf "the server registers no tool %S" name)
  | Some _, Error detail -> Call_refused detail
  | Some _, Ok None -> Call_refused "the Keeper has no meta"
  | Some tag, Ok (Some meta) ->
    (match
       Keeper_tag_dispatch.dispatch ~config:t.config ~keeper_name:meta.name
         ~agent_name:(Keeper_tool_shared_runtime.keeper_agent_sender ~meta)
         ~tag ~name ~args
     with
     | Some result -> Answered (Tools.result_to_wire result)
     | None -> Call_refused (Printf.sprintf "the module of %S does not know it" name))
;;

let run_call t : Wire.server_call -> Wire.call_answer = function
  | Board_tool { board_name; turn_ref; result_projection; args } ->
    run_board_tool t ~board_name ~turn_ref ~result_projection ~args
  | Registered_tool { name; args } -> run_registered_tool t ~name ~args
;;

let answer_call t ~calls ~call_id call =
  let answer =
    match run_call t call with
    | answer -> answer
    (* A call the server is stopping under stays recorded as started, which is
       what the next server says of it. *)
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
      Log.Server.error "keeper process %s: a call raised: %s" t.keeper_name
        (Printexc.to_string exn);
      Outcome_unknown
  in
  Calls.answer calls call_id answer;
  if Calls.of_running_process calls then say t (Call_answer { call_id; answer })
;;

let take_call t ~sw ~calls ~call_id call =
  match Calls.ask calls call_id with
  | Under_way -> ()
  | Known answer -> say t (Call_answer { call_id; answer })
  | Settled ->
    Log.Server.error "keeper process %s: call %d was asked after it was settled; it is not run"
      t.keeper_name call_id
  | Run_it -> Eio.Fiber.fork ~sw (fun () -> answer_call t ~calls ~call_id call)
;;

(* {1 The conversation} *)

(* What the authorization log says of this process's Keeper. *)
let person_runtimes () =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Ok []
  | Some (zone, _) ->
    Authz_zone.read zone
    |> Result.map_error Authz_zone.uncertain_to_string
    |> Result.map (fun (trusted : Authz_zone.trusted) ->
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      List.map Authz_types.Runtime_id.to_string
        (Authz_runtime_state.ids state.Authz_state.runtimes))
;;

type operator_standing =
  | Operators
  | Not_operators of string
  | Not_known of string

(* The process takes itself for the operator's, so whether it is, is judged
   here: before it starts and at every change of the authorization log. *)
let operator_standing t =
  match Runtime_account_access.engine_keeper_admission t.keeper_name with
  | Registered_operator_keeper -> Operators
  | Active_person_keeper _ | Owner_disabled _ -> Not_operators "the Keeper is a person's"
  | Unregistered_keeper -> Not_operators "the Keeper is not registered"
  | Authz_uncertain -> Not_known "the authorization log cannot be read"
;;

(* Ends only when the Keeper is no longer the operator's, and says why. *)
let tell_standing t channel =
  let changed = Eio.Stream.create 1 in
  let unsubscribe =
    Authz_zone.subscribe (fun (_ : Authz_zone.publication) ->
      if Eio.Stream.is_empty changed then Eio.Stream.add changed ())
  in
  Fun.protect ~finally:unsubscribe (fun () ->
    let rec loop told =
      match operator_standing t with
      | Not_operators reason -> reason
      | Not_known reason ->
        Log.Server.warn "keeper process %s: %s" t.keeper_name reason;
        Eio.Stream.take changed;
        loop told
      | Operators ->
        let told =
          match person_runtimes () with
          | Ok person_runtimes when told = Some person_runtimes -> told
          | Ok person_runtimes ->
            Channel.send channel (Wire.Standing { person_runtimes });
            Some person_runtimes
          | Error detail ->
            Log.Server.warn "keeper process %s: people's Runtimes not read: %s" t.keeper_name
              detail;
            told
        in
        Eio.Stream.take changed;
        loop told
    in
    loop None)
;;

let take_message t ~sw ~calls : Wire.to_server -> unit = function
  | Hello { keeper_name; pid; projection; lending } when String.equal keeper_name t.keeper_name ->
    Log.Server.info "keeper process %s: pid %d is up" t.keeper_name pid;
    t.pid <- Some pid;
    t.projection <- Some projection;
    t.fault <- None;
    Lending.said_hello t.borrower lending
  | Hello { keeper_name; pid = _; projection = _; lending = _ } ->
    failed t (Not_understood (Printf.sprintf "it says it runs %S" keeper_name));
    say t Stop
  | Lending message -> Lending.receive t.borrower message
  | Projection projection -> t.projection <- Some projection
  | Stimulus_answer { request; outcome } -> stimulus_answered t request outcome
  | Operation_answer { request; outcome } -> operation_answered t request outcome
  | Operation_state { operation_id; state } -> operation_moved t operation_id state
  | Call_server { call_id; call } -> take_call t ~sw ~calls ~call_id call
  | Read_board { read_id; read } ->
    Eio.Fiber.fork ~sw (fun () ->
      let answer =
        Server_keeper_process_board.answer ~config:t.config ~keeper_name:t.keeper_name read
      in
      if Calls.of_running_process calls then say t (Board_answer { read_id; answer }))
  | Calls_settled { below } -> Calls.settled calls ~below
;;

(* A process that is to end is asked on the wire and stays connected until it
   has: a signal needs a pid, which can have become another process's. *)
let converse t ~sw ~calls flow =
  match Channel.greet flow with
  | No_greeting closed ->
    Log.Server.debug "keeper process %s: no greeting: %s" t.keeper_name
      (Channel.closed_to_string closed)
  | Other_wire (_ : string) ->
    Log.Server.info "keeper process %s: it is of a build with another wire, and ends itself"
      t.keeper_name;
    Channel.run_out (Channel.server_end flow)
  | Same_wire ->
    let channel = Channel.server_end flow in
    let send = Channel.send channel in
    Fun.protect
      ~finally:(fun () ->
        t.channel <- None;
        t.pid <- None;
        Lending.disconnected t.borrower)
      (fun () ->
         t.channel <- Some channel;
         Lending.connected t.borrower ~say:(fun message -> send (Lending message));
         Requests.iter (fun id request -> send (message_of_request id request)) t.requests;
         if Eio.Promise.is_resolved t.stop_asked then send Wire.Stop;
         let ended =
           Eio.Fiber.first
             (fun () -> Channel.run channel ~receive:(take_message t ~sw ~calls))
             (fun () ->
                failed t (Not_run (tell_standing t channel));
                send Stop;
                Eio.Fiber.await_cancel ())
         in
         match ended with
         | Channel.Peer_closed -> ()
         | Channel.Frame_refused detail ->
           failed t (Not_understood detail);
           send Stop;
           Channel.run_out channel)
;;

(* {1 The process} *)

let on_lease = function
  | Ok value -> value
  | Error error -> raise (Fault (Lease_refused error))
;;

let with_descriptor descriptor run =
  Fun.protect ~finally:(fun () -> Unix.close descriptor) (fun () -> run descriptor)
;;

let open_output t =
  let base_path = base_path t and keeper_name = t.keeper_name in
  let output = Paths.output ~base_path ~keeper_name in
  (match Unix.rename output (Paths.previous_output ~base_path ~keeper_name) with
   | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ());
  Unix.openfile output [ O_WRONLY; O_CREAT; O_APPEND; O_CLOEXEC ] 0o600
;;

let report_exit t (child : Posix_spawn_detached.t) =
  match Eio.Promise.await child.exited with
  | Some (WEXITED 0) -> Log.Server.info "keeper process %s: pid %d ended" t.keeper_name child.pid
  | Some (WEXITED code) ->
    Log.Server.error "keeper process %s: pid %d exited with %d" t.keeper_name child.pid code
  | Some (WSIGNALED signal | WSTOPPED signal) ->
    Log.Server.error "keeper process %s: pid %d ended by signal %d" t.keeper_name child.pid signal
  | None -> Log.Server.warn "keeper process %s: pid %d ended" t.keeper_name child.pid
;;

(* The process gets its lease and a socket that already listens as descriptors
   0 and 1. The lease is held from before the process exists, so whichever of
   the two dies when, the next server finds either a free lease or a process
   that answers. [sw] is the server's: the process outlives what goes wrong
   with one conversation. *)
let start_process t ~sw ~lease =
  (match operator_standing t with
   | Operators -> ()
   | Not_operators reason | Not_known reason -> raise (Fault (Not_run reason)));
  let base_path = base_path t and keeper_name = t.keeper_name in
  with_descriptor (Socket.listen ~path:(Paths.socket ~base_path ~keeper_name)) (fun listening ->
    with_descriptor (open_output t) (fun output ->
      match
        Posix_spawn_detached.spawn ~sw
          ~argv:
            (Server_keeper_process_command.to_argv ~executable:t.executable
               { base_path; keeper_name })
          ~env:(Unix.environment ())
          ~stdin:(Some (Lease.descriptor lease))
          ~stdout:listening ~stderr:output
      with
      | Error detail -> raise (Fault (Not_started detail))
      | Ok child ->
        Eio.Fiber.fork_daemon ~sw (fun () ->
          report_exit t child;
          `Stop_daemon)))
;;

let retry_seconds () = float_of_int File_setting.(read keeper_retry_sec)

let wait t ~clock seconds =
  Eio.Fiber.first
    (fun () -> Eio.Time.sleep clock seconds)
    (fun () -> Eio.Promise.await t.stop_asked)
;;

(* A process that ran for a while is replaced at once, and one that keeps ending
   as soon as it runs is started once in the retry interval. *)
let wait_for_next_start t ~clock =
  Option.iter
    (fun last ->
       let left = last +. retry_seconds () -. Eio.Time.now clock in
       if left > 0. then wait t ~clock (Float.min left (retry_seconds ())))
    t.last_start;
  t.last_start <- Some (Eio.Time.now clock)
;;

type reached =
  | Spoken_to
  | Nobody_listens
  | Unreachable of string

let speak_to t ~sw ~net ~calls =
  let path = Paths.socket ~base_path:(base_path t) ~keeper_name:t.keeper_name in
  Eio.Switch.run ~name:"keeper-process-connection" (fun connection ->
    match Socket.connect ~sw:connection ~net ~path with
    | flow ->
      converse t ~sw ~calls flow;
      Spoken_to
    | exception Eio.Io (Eio.Net.E (Connection_failure (Refused _)), _) -> Nobody_listens
    | exception ((Eio.Io _ | Unix.Unix_error _ | Sys_error _) as exn) ->
      Unreachable (Printexc.to_string exn))
;;

(* [server] is the server's switch and [sw] this Keeper's part of it, on which
   the calls run: one goes on when the connection it came on ends. Returns when
   the process was asked to stop and has ended. *)
let supervise t ~server ~sw ~clock ~net =
  let path = Paths.lease ~base_path:(base_path t) ~keeper_name:t.keeper_name in
  Paths.prepare ~base_path:(base_path t) ~keeper_name:t.keeper_name;
  let rec loop calls =
    match on_lease (Lease.take ~path) with
    | Taken lease ->
      (* The process that held it has ended. *)
      Lending.ended t.borrower;
      let next =
        Fun.protect
          ~finally:(fun () -> Lease.drop lease)
          (fun () ->
             if not (Eio.Promise.is_resolved t.stop_asked) then wait_for_next_start t ~clock;
             if Eio.Promise.is_resolved t.stop_asked
             then (
               Socket.remove ~path:(Paths.socket ~base_path:(base_path t) ~keeper_name:t.keeper_name);
               None)
             else (
               let calls = Calls.start_over calls in
               start_process t ~sw:server ~lease;
               Some calls))
      in
      Option.iter loop next
    | Held_by_another ->
      t.projection <- None;
      (match speak_to t ~sw ~net ~calls with
       | Spoken_to -> ()
       (* It is on its last lines: the lease goes when the process has. *)
       | Nobody_listens -> File_lock_eio.wait_after_contention ()
       | Unreachable detail ->
         failed t (Not_reached detail);
         Eio.Time.sleep clock (retry_seconds ()));
      loop calls
  in
  loop (Calls.open_ ~base_path:(base_path t) ~keeper_name:t.keeper_name)
;;

let fault_of_exn = function
  | Fault fault -> fault
  | Unix.Unix_error (cause, call, argument) -> System { call; argument; cause }
  | exn -> Raised (Printexc.to_string exn)
;;

(* What goes wrong with one Keeper ends here: it is told on that Keeper, and the
   server and the other Keepers go on. *)
let rec persist t ~server ~clock ~net =
  match
    Eio.Switch.run ~name:"keeper-process" (fun sw -> supervise t ~server ~sw ~clock ~net)
  with
  | () -> ()
  | exception exn ->
    Eio.Fiber.check ();
    failed t (fault_of_exn exn);
    Eio.Time.sleep clock (retry_seconds ());
    persist t ~server ~clock ~net
;;

let start ~sw ~clock ~net ~executable ~config ~lending ~keeper_name =
  let stop_asked, ask_stop = Eio.Promise.create () in
  let finished, finish = Eio.Promise.create () in
  let t =
    { config
    ; keeper_name
    ; executable
    ; borrower = Lending.process lending ~keeper_name
    ; channel = None
    ; pid = None
    ; projection = None
    ; fault = None
    ; last_start = None
    ; next_request = 0
    ; requests = Requests.empty
    ; stop_asked
    ; ask_stop
    ; finished
    }
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    persist t ~server:sw ~clock ~net;
    Eio.Promise.resolve finish ();
    `Stop_daemon);
  t
;;

let stop t =
  if Eio.Promise.try_resolve t.ask_stop () then say t Stop;
  Eio.Promise.await t.finished
;;

let end_all_but ~sw ~clock ~net ~executable ~config ~lending ~keep =
  Paths.keepers ~base_path:config.Workspace.base_path
  |> List.filter (fun keeper_name -> not (List.mem keeper_name keep))
  |> Eio.Fiber.List.iter (fun keeper_name ->
    match
      Lease.is_held ~path:(Paths.lease ~base_path:config.Workspace.base_path ~keeper_name)
    with
    | Ok false -> ()
    | Ok true ->
      Log.Server.info "keeper process %s: there is no such Keeper any more; it is ended"
        keeper_name;
      stop (start ~sw ~clock ~net ~executable ~config ~lending ~keeper_name)
    | Error error ->
      Log.Server.error "keeper process %s: its lease: %s" keeper_name
        (Lease.error_to_string error))
;;
