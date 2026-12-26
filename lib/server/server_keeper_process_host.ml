module Wire = Keeper_process_wire
module Own = Keeper_own_process
module Owner_wire = Server_keeper_process_owner
module Channel = Keeper_process_channel
module Lease = Keeper_process_lease
module Paths = Server_keeper_process_paths
module Socket = Server_keeper_process_socket
module Calls = Server_keeper_process_calls
module Tools = Server_keeper_process_tools
module Memory = Server_keeper_process_memory
module Questions = Server_keeper_process_questions
module Registry = Keeper_tool_approval_registry
module Approval_mode = Keeper_tool_approval_mode
module Lending = Server_keeper_lending

type request =
  | Stimulus of
      { admission : Wire.stimulus_admission
      ; stimulus : Yojson.Safe.t
      ; answer : Keeper_stimulus_delivery.answer option Eio.Promise.u
      }
  | Command of
      { command : Wire.owner_command
      ; answer : Wire.owner_outcome option Eio.Promise.u
      }
  | Settlement of
      { asked : Wire.answer
      ; settled : Wire.question_settlement Eio.Promise.u
      }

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

(** One process this server started. *)
type run =
  { started : float
  ; turns : int option  (** That the Keeper had ended by then, as its meta has them. *)
  ; after_no_progress : bool  (** The process before it ended without a turn. *)
  }

type t =
  { config : Workspace.config
  ; keeper_name : string
  ; executable : string
  ; borrower : Lending.process
  ; publication_recovery_provider : Keeper_publication_recovery_availability.provider
  ; mutable channel : (Wire.to_keeper, Wire.to_server) Channel.t option
  ; mutable pid : int option
  ; mutable observation : Own.observation option
  ; mutable questions : Keeper_tool_question.t list
  ; observed : Own.observation -> unit
  ; meta_committed : unit -> unit
  ; mutable wake_missed : bool  (** One came while no process was spoken to. *)
  ; mutable fault : fault option
  ; mutable last_run : run option
  ; mutable next_request : Wire.request_id
  ; mutable requests : request Requests.t
        (** Those without an answer, in the order they were made. *)
  ; stop_asked : unit Eio.Promise.t
  ; ask_stop : unit Eio.Promise.u
  ; finished : Own.ending Eio.Promise.t
  ; finish : Own.ending Eio.Promise.u
  }

let base_path t = t.config.Workspace.base_path
let observation t = t.observation
let pid t = t.pid
let fault t = t.fault

let failed t fault =
  t.fault <- Some fault;
  Log.Server.error "keeper process %s: %s" t.keeper_name (fault_to_string fault)
;;

let say t message = Option.iter (fun channel -> Channel.send channel message) t.channel

(* {1 Requests} *)

let message_of_request request : request -> Wire.to_keeper = function
  | Stimulus { admission; stimulus; answer = _ } -> Deliver_stimulus { request; admission; stimulus }
  | Command { command; answer = _ } -> Command_owner { request; command }
  | Settlement { asked; settled = _ } -> Answer_question { request; answer = asked }
;;

let resolve promise value = ignore (Eio.Promise.try_resolve promise value : bool)

let ask t request =
  let id = t.next_request in
  t.next_request <- id + 1;
  t.requests <- Requests.add id request t.requests;
  say t (message_of_request id request)
;;

let away = "its process went away before it answered"

(* What is left of a request when the process it was sent to is gone. Asking
   again does no harm where the Owner or the queue knows the same request for
   the one it had; elsewhere it could do a thing twice. *)
let keep_or_refuse (request : request) =
  match request with
  | Stimulus
      { admission = Any | Never_delivered_since _ | Board_event _ | External_decision; _ }
  | Command
      { command =
          ( Submit_operation _ | Submit_interactive_operation _ | Edit_queued_operation _
          | Wake_operation_drain | Take_tool_results
          | Apply_meta (Pause _ | Resume _) )
      ; answer = _
      }
  (* The process may be there still. Once it has ended, {!process_ended} says so. *)
  | Settlement _ -> true
  | Stimulus { admission = Verdict; answer; stimulus = _ } ->
    resolve answer (Some (Keeper_stimulus_delivery.Storage_error away));
    false
  | Command
      { command =
          ( Move_queued_operation_to_end _ | Cancel_queued_operation _ | Run_next_operation _
          | Retry_direct_preparation _
          | Pause_observed_turn _ | Pause_running_operation _
          | Interrupt_current_turn
          | Apply_meta (Reset_latch _ | Set_current_task _) )
      ; answer
      } ->
    resolve answer (Some (Refused (Not_taken away)));
    false
;;

let refuse_all t =
  Requests.iter
    (fun _ -> function
       | Stimulus { answer; _ } -> resolve answer None
       | Command { answer; _ } -> resolve answer None
       | Settlement { settled; _ } -> resolve settled Wire.No_waiter)
    t.requests;
  t.requests <- Requests.empty
;;

let is_finished t = Eio.Promise.is_resolved t.finished

let deliver_stimulus t : Keeper_stimulus_delivery.t =
  fun admission stimulus ->
  match admission with
  | Verdict when Option.is_none t.channel ->
    Some (Storage_error "the Keeper's process is not up now")
  | Any | Never_delivered_since _ | Board_event _ | External_decision | Verdict ->
    if is_finished t
    then None
    else (
      let answered, answer = Eio.Promise.create () in
      ask t
        (Stimulus
           { admission = Owner_wire.admission_to_wire admission
           ; stimulus = Keeper_event_queue.stimulus_to_yojson stimulus
           ; answer
           });
      Eio.Promise.await answered)
;;

let command : type a. t -> a Own.command -> (a, Own.refusal) result =
  fun t command ->
  match Owner_wire.command_to_wire command with
  | Error detail -> Error (Not_taken detail)
  | Ok (_ : Wire.owner_command) when is_finished t -> Error Ended_without_it
  | Ok sent ->
    let answered, answer = Eio.Promise.create () in
    ask t (Command { command = sent; answer });
    (match Eio.Promise.await answered with
     | None -> Error Ended_without_it
     | Some outcome -> Owner_wire.answer_of_wire command outcome)
;;

(* {1 Questions of its Tool calls} *)

let settle_question t ~reviewer ~tool_call_id ~approval_id decision =
  let settlement, settled = Eio.Promise.create () in
  let asked : Wire.answer =
    { tool_call_id
    ; approval_id
    ; decision = Questions.decision_to_wire decision
    ; reviewer = Option.map Outside_text_writer.identity_to_json reviewer
    }
  in
  ask t (Settlement { asked; settled });
  Questions.settlement_of_wire (Eio.Promise.await settlement)
;;

let questions_changed t = Keeper_tool_approval_broadcast.waits_changed ~keeper_name:t.keeper_name

let take_questions t questions =
  let approval_id (question : Keeper_tool_question.t) = question.ask.approval_id in
  let held question =
    List.exists
      (fun earlier -> String.equal (approval_id earlier) (approval_id question))
      t.questions
  in
  let fresh = List.filter (fun question -> not (held question)) questions in
  let changed = fresh <> [] || List.compare_lengths questions t.questions <> 0 in
  t.questions <- questions;
  List.iter (Questions.asked ~base_path:(base_path t) ~keeper_name:t.keeper_name) fresh;
  if changed then questions_changed t
;;

(* The process that asked has ended and its next one asks again. An answer given
   in between is kept for that. One that was on its way when the process ended may
   have been taken, so its question is not kept: being asked twice does less harm
   than one answer used twice. *)
let process_ended t =
  let on_the_way =
    Requests.fold
      (fun _ request on_the_way ->
         match request with
         | Settlement { asked; settled = _ } -> asked.approval_id :: on_the_way
         | Stimulus _ | Command _ -> on_the_way)
      t.requests []
  in
  List.iter
    (fun ({ ask; pending = _ } : Keeper_tool_question.t) ->
       if not (List.mem ask.approval_id on_the_way)
       then Questions.keep ~base_path:(base_path t) ~keeper_name:t.keeper_name ask)
    t.questions;
  take_questions t [];
  t.requests <-
    Requests.filter
      (fun _ -> function
         | Settlement { settled; asked = _ } ->
           resolve settled Wire.No_waiter;
           false
         | Stimulus _ | Command _ -> true)
      t.requests
;;

let take_answer t id outcome =
  match Requests.find_opt id t.requests, outcome with
  | Some (Stimulus { answer; _ }), `Stimulus outcome ->
    t.requests <- Requests.remove id t.requests;
    resolve answer (Some (Owner_wire.stimulus_answer_of_wire outcome))
  | Some (Command { answer; _ }), `Command outcome ->
    let answered () =
      t.requests <- Requests.remove id t.requests;
      resolve answer (Some outcome)
    in
    (match (outcome : Wire.owner_outcome) with
     | Refused Owner_ending ->
       (* The next process has it, or the server when there is none. *)
       ()
     | Refused
         ( Operation_rejected _ | Owner_store_unavailable _ | Owner_store_fenced _
         | Not_taken _ )
     | Done _ -> answered ())
  | Some (Settlement { settled; asked }), `Settlement outcome ->
    t.requests <- Requests.remove id t.requests;
    (match (outcome : Wire.question_settlement) with
     | Settled | Question_obsolete ->
       take_questions t
         (List.filter
            (fun (question : Keeper_tool_question.t) ->
               not (String.equal question.ask.approval_id asked.approval_id))
            t.questions)
     | Reviewer_unauthorized | Review_pending | Claim_lost | No_waiter -> ());
    resolve settled outcome
  | ( (Some (Stimulus _ | Command _ | Settlement _) | None)
    , (`Stimulus _ | `Command _ | `Settlement _) ) ->
    Log.Server.warn "keeper process %s: an answer to request %d, which is not waiting"
      t.keeper_name id
;;

let wake t = if Option.is_some t.channel then say t Wake else t.wake_missed <- true

(* {1 What the Keeper asks of the server} *)

let memory_writers t = Keeper_memory_writers.for_turns ~base_path:t.config.base_path

(* As a turn in the server gives its Tools. What a call starts goes on after its
   answer, on [sw], which is this Keeper's. *)
let tool_resources t ~sw : Keeper_server_tool.resources =
  { sw = Some sw
  ; clock = Eio_context.get_clock_opt ()
  ; proc_mgr = Result.to_option (Process_eio.get_proc_mgr ())
  ; net = Eio_context.get_net_opt ()
  ; publication_recovery_provider = t.publication_recovery_provider
  ; turn_sandbox_factory = None
  }
;;

let answer_call t ~sw ~calls ~call_id call =
  let answer =
    match
      match (call : Wire.server_call) with
      | Keeper_tool call ->
        Tools.run (tool_resources t ~sw) ~config:t.config ~keeper_name:t.keeper_name call
      | Spend_approval question ->
        Server_keeper_process_approvals.spend ~base_path:(base_path t)
          ~keeper_name:t.keeper_name question
      | Take_late_approval call ->
        Questions.take ~base_path:(base_path t) ~keeper_name:t.keeper_name call
    with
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
  say t (Call_answer { call_id; answer })
;;

let take_call t ~sw ~calls ~call_id call =
  match Calls.ask calls call_id with
  | Under_way -> ()
  | Known answer -> say t (Call_answer { call_id; answer })
  | Run_it -> Eio.Fiber.fork ~sw (fun () -> answer_call t ~sw ~calls ~call_id call)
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
  let note_change () = if Eio.Stream.is_empty changed then Eio.Stream.add changed () in
  let modes = Approval_mode.shared () in
  let unsubscribe_accounts =
    Authz_zone.subscribe (fun (_ : Authz_zone.publication) -> note_change ())
  in
  let unsubscribe_modes = Approval_mode.subscribe modes note_change in
  let unsubscribe () =
    unsubscribe_accounts ();
    unsubscribe_modes ()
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
          | Ok person_runtimes ->
            let tool_approval_mode =
              Approval_mode.mode_to_string
                (Approval_mode.resolve modes ~keeper_name:t.keeper_name)
            in
            let standing = person_runtimes, tool_approval_mode in
            if told <> Some standing
            then Channel.send channel (Wire.Standing { person_runtimes; tool_approval_mode });
            Some standing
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

let take_projection t (projection : Wire.projection) =
  match Owner_wire.observation_of_wire projection with
  | Error detail -> failed t (Not_understood ("what it says of itself: " ^ detail))
  | Ok observation ->
    t.observation <- Some observation;
    t.observed observation;
    (match Questions.of_wire projection.questions with
     | Ok questions -> take_questions t questions
     | Error detail -> failed t (Not_understood ("what its Tool calls ask: " ^ detail)))
;;

let show_chat_frame t ~operation_id ~position frame =
  match Ag_ui.event_of_json frame with
  | Error detail -> failed t (Not_understood ("a chat frame: " ^ detail))
  | Ok event ->
    Server_keeper_chat_live_sinks.publish_operation_live_event ~base_path:(base_path t)
      ~keeper_name:t.keeper_name ~operation_id
      ~position:
        (Option.map
           (fun ({ seq; index } : Wire.position) : Chat_frame_position.t -> { seq; index })
           position)
      event
;;

let broadcast t ~about event =
  let about =
    match (about : Wire.about) with
    | Workspace -> Ok Sse.About.Workspace
    | Operators -> Ok Sse.About.Operators
    | Keeper name ->
      Authz_types.Engine_name.of_string name
      |> Result.map (fun name -> Sse.About.Keeper name)
      |> Result.map_error Authz_id.error_to_string
  in
  match about with
  | Ok about -> Sse.broadcast ~about event
  | Error detail -> failed t (Not_understood ("whom an event is about: " ^ detail))
;;

let take_message t ~sw ~calls channel : Wire.to_server -> unit = function
  | Hello { keeper_name; pid; projection; lending } when String.equal keeper_name t.keeper_name ->
    Log.Server.info "keeper process %s: pid %d is up" t.keeper_name pid;
    t.pid <- Some pid;
    t.fault <- None;
    take_projection t projection;
    Lending.said_hello t.borrower lending
  | Hello { keeper_name; pid = _; projection = _; lending = _ } ->
    failed t (Not_understood (Printf.sprintf "it says it runs %S" keeper_name));
    say t Stop
  | Lending message -> Lending.receive t.borrower message
  | Projection projection -> take_projection t projection
  | Meta_committed -> t.meta_committed ()
  | Chat_frame { operation_id; position; frame } ->
    show_chat_frame t ~operation_id ~position frame
  | Broadcast { about; event } -> broadcast t ~about event
  | Stimulus_answer { request; outcome } -> take_answer t request (`Stimulus outcome)
  | Owner_answer { request; outcome } -> take_answer t request (`Command outcome)
  | Question_settled { request; settlement } -> take_answer t request (`Settlement settlement)
  | Call_server { call_id; call } -> take_call t ~sw ~calls ~call_id call
  | Read { read_id; read } ->
    Eio.Fiber.fork ~sw (fun () ->
      let answer : Wire.read_answer =
        match read with
        | Board read ->
          Board_answer
            (Server_keeper_process_board.answer ~config:t.config ~keeper_name:t.keeper_name read)
        | Memory ->
          Memory_answer
            (Memory.view_to_wire
               (Option.fold ~none:(Error `No_writer) ~some:(fun writers ->
                  writers.Keeper_memory_writers.view t.keeper_name)
                  (memory_writers t)))
        | Approval question ->
          Server_keeper_process_approvals.read ~base_path:(base_path t)
            ~keeper_name:t.keeper_name question
        | Question_timed_out ask ->
          Questions.timed_out ~base_path:(base_path t) ~keeper_name:t.keeper_name ask
      in
      (* Another connection can be another process's, with numbers of its own. *)
      match t.channel with
      | Some current when current == channel -> Channel.send channel (Read_answer { read_id; answer })
      | Some _ | None -> ())
  | Memory_asked_soon ->
    Option.iter
      (fun writers -> writers.Keeper_memory_writers.prepare_view t.keeper_name)
      (memory_writers t)
  | Memory_turn_closed ->
    Option.iter
      (fun writers -> writers.Keeper_memory_writers.turn_closed t.keeper_name)
      (memory_writers t)
  | Call_settled { call_id } -> Calls.settled calls call_id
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
        Lending.disconnected t.borrower;
        t.requests <- Requests.filter (fun _ request -> keep_or_refuse request) t.requests)
      (fun () ->
         t.channel <- Some channel;
         Lending.connected t.borrower ~say:(fun message -> send (Lending message));
         Requests.iter (fun id request -> send (message_of_request id request)) t.requests;
         if t.wake_missed
         then (
           t.wake_missed <- false;
           send Wake);
         if Eio.Promise.is_resolved t.stop_asked then send Wire.Stop;
         let ended =
           Eio.Fiber.first
             (fun () -> Channel.run channel ~receive:(take_message t ~sw ~calls channel))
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

let keep_calls_of_resumable_runs t calls =
  match Calls.resumable_runs ~base_path:(base_path t) ~keeper_name:t.keeper_name with
  | Ok runs -> Calls.keep_only calls ~runs
  | Error error ->
    Log.Server.error "keeper process %s: every record of its calls is kept: %s" t.keeper_name
      (Keeper_chat_operation_store.error_to_string error)
;;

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

(* Asked before each start: the Keeper may have been paused or deleted, or have
   been given a Runtime that a process does not run yet. *)
type next =
  | Start
  | End_with of Own.ending

let next t =
  if Eio.Promise.is_resolved t.stop_asked
  then End_with Ended
  else (
    match operator_standing t with
    | Not_known reason -> raise (Fault (Not_run reason))
    | Not_operators _ -> End_with Place_changed
    | Operators ->
      (match Own.place_of ~keeper_name:t.keeper_name with
       | In_the_server _ -> End_with Place_changed
       | In_a_process_of_its_own ->
         (match Keeper_meta_store.read_effective_meta t.config t.keeper_name with
          | Ok (Some { paused = false; _ }) -> Start
          | Ok (Some { paused = true; _ } | None) -> End_with Ended
          | Error detail -> raise (Fault (Not_run detail)))))
;;

let retry_seconds () = float_of_int File_setting.(read keeper_retry_sec)

let wait t ~clock seconds =
  Eio.Fiber.first
    (fun () -> Eio.Time.sleep clock seconds)
    (fun () -> Eio.Promise.await t.stop_asked)
;;

(* Only a turn that ended adds to it, and the Keeper's file keeps it. *)
let turns_ended t =
  match Keeper_meta_store.read_effective_meta t.config t.keeper_name with
  | Ok (Some { runtime = { usage = { total_turns; _ }; _ }; _ }) -> Some total_turns
  (* {!next} tells it on the Keeper. *)
  | Ok None | Error _ -> None
;;

(* The lease went free, which is how a process's end is known, so the next one
   starts at once. It waits only when two in a row ended before a turn of theirs
   did: the work they took up is then likely what ended them, and starting a
   third at once would use a processor to end the same way. What a process does
   on the way to that end, a tool call for one, says nothing against it: each
   does it again. *)
let wait_for_next_start t ~clock =
  let turns = turns_ended t in
  let without_a_turn { turns = before; _ } =
    match before, turns with
    | Some before, Some now -> now <= before
    | None, _ | _, None -> true
  in
  let after_no_progress =
    match t.last_run with
    | None -> false
    | Some last ->
      let no_progress = without_a_turn last in
      if no_progress && last.after_no_progress
      then (
        let interval = retry_seconds () in
        let left = last.started +. interval -. Eio.Time.now clock in
        if left > 0. then wait t ~clock (Float.min left interval));
      no_progress
  in
  t.last_run <- Some { started = Eio.Time.now clock; turns; after_no_progress }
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
   the process has ended and no other is to run. *)
let supervise t ~server ~sw ~clock ~net =
  let path = Paths.lease ~base_path:(base_path t) ~keeper_name:t.keeper_name in
  Paths.prepare ~base_path:(base_path t) ~keeper_name:t.keeper_name;
  let calls = Calls.open_ ~base_path:(base_path t) ~keeper_name:t.keeper_name in
  let rec loop () =
    match on_lease (Lease.take ~path) with
    | Taken lease ->
      (* The process that held it has ended. *)
      Lending.ended t.borrower;
      process_ended t;
      let next =
        Fun.protect
          ~finally:(fun () -> Lease.drop lease)
          (fun () ->
             if not (Eio.Promise.is_resolved t.stop_asked) then wait_for_next_start t ~clock;
             match next t with
             | End_with ending ->
               Socket.remove
                 ~path:(Paths.socket ~base_path:(base_path t) ~keeper_name:t.keeper_name);
               Error ending
             | Start ->
               keep_calls_of_resumable_runs t calls;
               start_process t ~sw:server ~lease;
               Ok ())
      in
      (match next with
       | Ok () -> loop ()
       | Error ending -> ending)
    | Held_by_another ->
      t.observation <- None;
      (match speak_to t ~sw ~net ~calls with
       | Spoken_to -> ()
       (* It is on its last lines: the lease goes when the process has. *)
       | Nobody_listens -> File_lock_eio.wait_after_contention ()
       | Unreachable detail ->
         failed t (Not_reached detail);
         Eio.Time.sleep clock (retry_seconds ()));
      loop ()
  in
  loop ()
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
  | ending -> ending
  | exception exn ->
    Eio.Fiber.check ();
    failed t (fault_of_exn exn);
    Eio.Time.sleep clock (retry_seconds ());
    persist t ~server ~clock ~net
;;

let create ~executable ~config ~lending ~publication_recovery_provider ~keeper_name
      ~observed ~meta_committed =
  let stop_asked, ask_stop = Eio.Promise.create () in
  let finished, finish = Eio.Promise.create () in
  { config
  ; keeper_name
  ; executable
  ; borrower = Lending.process lending ~keeper_name
  ; publication_recovery_provider
  ; channel = None
  ; pid = None
  ; observation = None
  ; questions = []
  ; observed
  ; meta_committed
  ; wake_missed = false
  ; fault = None
  ; last_run = None
  ; next_request = 0
  ; requests = Requests.empty
  ; stop_asked
  ; ask_stop
  ; finished
  ; finish
  }
;;

let start t ~sw ~clock ~net =
  Fact_cell.another_process_writes ();
  let shown : Registry.elsewhere =
    { questions =
        (fun () ->
           List.map (fun ({ pending; ask = _ } : Keeper_tool_question.t) -> pending) t.questions)
    ; settle = settle_question t
    }
  in
  let no_longer_shown =
    Registry.ask_elsewhere (Registry.shared ()) ~base_path:(base_path t)
      ~keeper_name:t.keeper_name shown
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let ending =
      Fun.protect ~finally:no_longer_shown (fun () -> persist t ~server:sw ~clock ~net)
    in
    Eio.Promise.resolve t.finish ending;
    refuse_all t;
    `Stop_daemon)
;;

let ask_to_stop t = if Eio.Promise.try_resolve t.ask_stop () then say t Stop
let await t = Eio.Promise.await t.finished

let stop t =
  ask_to_stop t;
  ignore (await t : Own.ending)
;;

(* The Keepers whose process is being ended for good, each until the server has
   the Keeper back. *)
let leaving : (string * string, unit Eio.Promise.t) Hashtbl.t = Hashtbl.create 8

let install ~clock ~net ~executable ~lending ~publication_recovery_provider ~end_all_but =
  let prepare ~sw ~config ~keeper_name ~observed ~meta_committed : Own.t =
    Option.iter Eio.Promise.await
      (Hashtbl.find_opt leaving (config.Workspace.base_path, keeper_name));
    let t =
      create ~executable ~config ~lending ~publication_recovery_provider ~keeper_name ~observed
        ~meta_committed
    in
    let given_back, give_back = Eio.Promise.create () in
    { command = (fun asked -> command t asked)
    ; deliver_stimulus = deliver_stimulus t
    ; wake = (fun () -> wake t)
    ; observation = (fun () -> observation t)
    ; start = (fun () -> start t ~sw ~clock ~net)
    ; end_ = (fun () -> ask_to_stop t)
    ; await = (fun () -> await t)
    ; given_back
    ; give_back
    }
  in
  Own.install_host
    { prepare
    ; is_running =
        (fun ~base_path ~keeper_name ->
          match Lease.is_held ~path:(Paths.lease ~base_path ~keeper_name) with
          | Ok held -> held
          | Error error ->
            (* Not known to be free, so it is not opened here. *)
            Log.Server.error "keeper process %s: its lease: %s" keeper_name
              (Lease.error_to_string error);
            true)
    ; end_all_but
    }
;;

let end_all_but ~sw ~clock ~net ~executable ~config ~lending ~publication_recovery_provider
      ~keep ~ended =
  let base_path = config.Workspace.base_path in
  Paths.keepers ~base_path
  |> List.iter (fun keeper_name ->
    let key = base_path, keeper_name in
    if not (keep keeper_name || Hashtbl.mem leaving key)
    then (
      match Lease.is_held ~path:(Paths.lease ~base_path ~keeper_name) with
      | Ok false -> ()
      | Ok true ->
        Log.Server.info "keeper process %s: it is not to run any more; it is ended" keeper_name;
        let t =
          create ~executable ~config ~lending ~publication_recovery_provider ~keeper_name
            ~observed:ignore ~meta_committed:Fun.id
        in
        let left, leave = Eio.Promise.create () in
        Hashtbl.replace leaving key left;
        start t ~sw ~clock ~net;
        Eio.Fiber.fork ~sw (fun () ->
          Fun.protect
            (fun () ->
               stop t;
               ended keeper_name)
            ~finally:(fun () ->
              Hashtbl.remove leaving key;
              Eio.Promise.resolve leave ()))
      | Error error ->
        Log.Server.error "keeper process %s: its lease: %s" keeper_name
          (Lease.error_to_string error)))
;;
