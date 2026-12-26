module Wire = Keeper_process_wire
module Channel = Keeper_process_channel
module Lease = Keeper_process_lease
module Paths = Server_keeper_process_paths
module Calls = Server_keeper_process_calls
module Tools = Server_keeper_process_tools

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

type running =
  | Keep_running
  | Stop_asked

type t =
  { config : Workspace.config
  ; keeper_name : string
  ; executable : string
  ; calls : Calls.t
  ; mutable channel : (Wire.to_keeper, Wire.to_server) Channel.t option
  ; mutable pid : int option
  ; mutable projection : Wire.projection option
  ; mutable next_request : Wire.request_id
  ; mutable requests : request Requests.t
        (** In the order they were made. A stimulus stays until it is answered,
            an operation until it ends, and each new connection gets them all:
            the process answers what it already has. *)
  ; mutable running : running
  ; finished : unit Eio.Promise.t
  ; finish : unit Eio.Promise.u
  }

let base_path t = t.config.Workspace.base_path
let lease_path t = Paths.lease ~base_path:(base_path t) ~keeper_name:t.keeper_name
let projection t = t.projection
let pid t = t.pid

let send t channel message =
  match Channel.send channel message with
  | Ok () -> ()
  | Error closed ->
    Log.Server.debug "keeper process %s: not sent: %s" t.keeper_name
      (Channel.closed_to_string closed)
;;

let say t message = Option.iter (fun channel -> send t channel message) t.channel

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

let run_registered_tool t ~agent_name ~name ~args : Wire.call_answer =
  match Tool_dispatch.lookup_tag name with
  | None -> Call_refused (Printf.sprintf "the server registers no tool %S" name)
  | Some tag ->
    (match
       Keeper_tag_dispatch.dispatch ~config:t.config ~keeper_name:t.keeper_name ~agent_name ~tag
         ~name ~args
     with
     | Some result -> Answered (Tools.result_to_wire result)
     | None -> Call_refused (Printf.sprintf "the module of %S does not know it" name))
;;

let run_call t : Wire.server_call -> Wire.call_answer = function
  | Board_tool { board_name; turn_ref; result_projection; args } ->
    run_board_tool t ~board_name ~turn_ref ~result_projection ~args
  | Registered_tool { agent_name; name; args } -> run_registered_tool t ~agent_name ~name ~args
;;

let answer_call t ~call_id call =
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
  Calls.answer t.calls call_id answer;
  say t (Call_answer { call_id; answer })
;;

let take_call t ~sw ~call_id call =
  match Calls.ask t.calls call_id with
  | Under_way -> ()
  | Known answer -> say t (Call_answer { call_id; answer })
  | Not_a_call_id detail ->
    say t (Call_answer { call_id; answer = Call_refused ("no call id: " ^ detail) })
  | Run_it -> Eio.Fiber.fork ~sw (fun () -> answer_call t ~call_id call)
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

type conversation =
  | Process_unusable of string
  | Process_ending  (** It took the connection to its end. *)
  | Connection_lost

(* Ends only when the Keeper is no longer the operator's. *)
let tell_standing t channel =
  let changed = Eio.Stream.create 1 in
  let unsubscribe =
    Authz_zone.subscribe (fun (_ : Authz_zone.publication) ->
      if Eio.Stream.is_empty changed then Eio.Stream.add changed ())
  in
  Fun.protect ~finally:unsubscribe (fun () ->
    let rec loop told =
      match operator_standing t with
      | Not_operators reason -> Process_unusable reason
      | Not_known reason ->
        Log.Server.warn "keeper process %s: %s" t.keeper_name reason;
        Eio.Stream.take changed;
        loop told
      | Operators ->
        let told =
          match person_runtimes () with
          | Ok person_runtimes when told = Some person_runtimes -> told
          | Ok person_runtimes ->
            send t channel (Wire.Standing { person_runtimes });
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

let take_message t ~sw : Wire.to_server -> unit = function
  | Hello { keeper_name = _; pid; projection } ->
    Log.Server.info "keeper process %s: pid %d is up" t.keeper_name pid;
    t.pid <- Some pid;
    t.projection <- Some projection
  | Projection projection -> t.projection <- Some projection
  | Stimulus_answer { request; outcome } -> stimulus_answered t request outcome
  | Operation_answer { request; outcome } -> operation_answered t request outcome
  | Operation_state { operation_id; state } -> operation_moved t operation_id state
  | Call_server { call_id; call } -> take_call t ~sw ~call_id call
  | Read_board { read_id; read } ->
    Eio.Fiber.fork ~sw (fun () ->
      let answer =
        Server_keeper_process_board.answer ~config:t.config ~keeper_name:t.keeper_name read
      in
      say t (Board_answer { read_id; answer }))
  | Call_answer_kept { call_id } -> Calls.kept t.calls call_id
;;

(* [sw] is the server's: a call goes on when the connection it came on ends. *)
let converse t ~sw flow =
  match Channel.greet flow with
  | No_greeting Peer_closed -> Process_ending
  | No_greeting (Frame_refused _ as closed) -> Process_unusable (Channel.closed_to_string closed)
  | Other_wire (_ : string) -> Process_unusable "it speaks another wire"
  | Same_wire ->
    let channel = Channel.server_end flow in
    let rec read () =
      match Channel.receive channel with
      | Ok message ->
        take_message t ~sw message;
        read ()
      | Error Channel.Peer_closed -> Connection_lost
      | Error (Channel.Frame_refused _ as closed) ->
        Process_unusable (Channel.closed_to_string closed)
    in
    Fun.protect
      ~finally:(fun () -> t.channel <- None; t.pid <- None)
      (fun () ->
         Eio.Fiber.first read (fun () ->
           t.channel <- Some channel;
           Requests.iter (fun id request -> send t channel (message_of_request id request))
             t.requests;
           (match t.running with
            | Keep_running -> ()
            | Stop_asked -> send t channel Stop);
           tell_standing t channel))
;;

let speak_to t ~sw ~net socket =
  Eio.Switch.run ~name:"keeper-process-connection" (fun connection ->
    match Eio.Net.connect ~sw:connection net (`Unix socket) with
    | flow -> converse t ~sw flow
    (* The socket was there before the process was, so only an end closes it. *)
    | exception Eio.Io (Eio.Net.E (Connection_failure (Refused _)), _) -> Process_ending
    | exception ((Eio.Io _ | Unix.Unix_error _) as exn) ->
      Process_unusable (Printexc.to_string exn))
;;

(* {1 The process} *)

exception Process_failed of string

let or_fail = function
  | Ok value -> value
  | Error detail -> raise (Process_failed detail)
;;

(* sockaddr_un holds about a hundred bytes, which a workspace path can pass, so
   the socket has a short directory of its own. *)
let socket_name = "s"

let remove_socket socket =
  let quietly run = try run () with Unix.Unix_error _ -> () in
  quietly (fun () -> Unix.unlink socket);
  quietly (fun () -> Unix.rmdir (Filename.dirname socket))
;;

let remove_last_socket t =
  Option.iter remove_socket (or_fail (Lease.recorded_socket ~path:(lease_path t)))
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

(* The process listens on a socket that was made for it here, so the server can
   connect before the process runs its first line, and a connection that breaks
   without an answer means the process is gone. *)
let start_process t ~sw =
  (match operator_standing t with
   | Operators -> ()
   | Not_operators reason | Not_known reason ->
     raise (Process_failed ("not started: " ^ reason)));
  Paths.prepare ~base_path:(base_path t) ~keeper_name:t.keeper_name;
  Calls.forget_all t.calls;
  remove_last_socket t;
  let socket = Filename.concat (Filename.temp_dir "masc-keeper" "") socket_name in
  let child =
    with_descriptor (Unix.socket ~cloexec:true PF_UNIX SOCK_STREAM 0) (fun listening ->
      Unix.bind listening (ADDR_UNIX socket);
      Unix.listen listening 1;
      or_fail (Lease.record_socket ~path:(lease_path t) ~socket);
      with_descriptor (open_output t) (fun output ->
        or_fail
          (Posix_spawn_detached.spawn ~sw
             ~argv:
               (Server_keeper_process_command.to_argv ~executable:t.executable
                  { base_path = base_path t; keeper_name = t.keeper_name })
             ~env:(Unix.environment ()) ~input:(Some listening) ~output)))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (match Eio.Promise.await child.exited with
     | Some (WEXITED 0) -> Log.Server.info "keeper process %s: pid %d ended" t.keeper_name child.pid
     | Some (WEXITED code) ->
       Log.Server.error "keeper process %s: pid %d exited with %d" t.keeper_name child.pid code
     | Some (WSIGNALED signal | WSTOPPED signal) ->
       Log.Server.error "keeper process %s: pid %d ended by signal %d" t.keeper_name child.pid
         signal
     | None -> Log.Server.warn "keeper process %s: pid %d ended" t.keeper_name child.pid);
    `Stop_daemon);
  socket
;;

let await_end t =
  or_fail
    (Eio_unix.run_in_systhread ~label:"keeper-process-end" (fun () ->
       Lease.await_free ~path:(lease_path t)))
;;

let supervise t ~sw ~clock ~net =
  let wait_before_retry () = Eio.Time.sleep clock (float_of_int File_setting.(read keeper_retry_sec)) in
  let rec loop () =
    let socket =
      match or_fail (Lease.owner ~path:(lease_path t)), t.running with
      | Some { socket; pid = _ }, (Keep_running | Stop_asked) -> Some socket
      | None, Keep_running -> Some (start_process t ~sw)
      | None, Stop_asked -> None
    in
    match socket with
    | None -> remove_last_socket t
    | Some socket ->
      t.projection <- None;
      (match speak_to t ~sw ~net socket with
       | Connection_lost -> ()
       | Process_ending -> await_end t
       | Process_unusable reason ->
         Log.Server.warn "keeper process %s: %s; it is ended" t.keeper_name reason;
         or_fail (Lease.ask_holder_to_end ~path:(lease_path t));
         await_end t);
      (* A process that never came up would do the same at once. *)
      (match t.projection, t.running with
       | Some _, (Keep_running | Stop_asked) | None, Stop_asked -> ()
       | None, Keep_running -> wait_before_retry ());
      loop ()
  in
  let rec persist () =
    match loop () with
    | () -> ()
    | exception Process_failed detail ->
      Log.Server.error "keeper process %s: %s" t.keeper_name detail;
      wait_before_retry ();
      persist ()
  in
  persist ();
  Eio.Promise.resolve t.finish ()
;;

let start ~sw ~clock ~net ~executable ~config ~keeper_name =
  let finished, finish = Eio.Promise.create () in
  let base_path = config.Workspace.base_path in
  Paths.prepare ~base_path ~keeper_name;
  let t =
    { config
    ; keeper_name
    ; executable
    ; calls = Calls.open_ ~base_path ~keeper_name
    ; channel = None
    ; pid = None
    ; projection = None
    ; next_request = 0
    ; requests = Requests.empty
    ; running = Keep_running
    ; finished
    ; finish
    }
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    supervise t ~sw ~clock ~net;
    `Stop_daemon);
  t
;;

let stop t =
  t.running <- Stop_asked;
  say t Stop;
  Eio.Promise.await t.finished
;;
