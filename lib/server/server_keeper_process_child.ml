module Wire = Keeper_process_wire
module Link = Server_keeper_process_link
module Bootstrap = Server_runtime_bootstrap
module Borrowing = Server_keeper_borrowing

(* What this process cannot go on without. The server starts another. *)
exception Failed of string

let fail fmt = Printf.ksprintf (fun detail -> raise (Failed detail)) fmt
let required ~what render = function
  | Ok value -> value
  | Error error -> fail "%s: %s" what (render error)
;;

let nothing_on descriptor flags =
  let nothing = Unix.openfile "/dev/null" (Unix.O_CLOEXEC :: flags) 0 in
  Unix.dup2 ~cloexec:false nothing descriptor;
  Unix.close nothing
;;

(* The server started this process with the Keeper's lease and the socket it
   listens on as standard input and output. Both move to descriptors that
   nothing this process starts inherits. *)
let take_what_the_server_gave ~base_path ~keeper_name =
  let path = Server_keeper_process_paths.lease ~base_path ~keeper_name in
  match Keeper_process_lease.receive ~path Unix.stdin with
  | Error error -> fail "the Keeper's lease: %s" (Keeper_process_lease.error_to_string error)
  | Ok Not_the_lease -> fail "it was not started with the Keeper's lease"
  | Ok (Received lease) ->
    let socket = Unix.dup ~cloexec:true Unix.stdout in
    nothing_on Unix.stdin [ Unix.O_RDONLY ];
    Unix.dup2 ~cloexec:false Unix.stderr Unix.stdout;
    lease, socket
;;

(* {1 What the Keeper reports} *)

type watched =
  { operation_id : Keeper_chat_operation.Operation_id.t
  ; mutable last : Wire.operation_state option
  }

type t =
  { base_path : string
  ; keeper_name : string
  ; link : Link.t
  ; changed : unit Eio.Stream.t  (** Holds one: a burst of changes is one report. *)
  ; mutable reported : Wire.projection option  (** What the server was told last. *)
  ; watched : (string, watched) Hashtbl.t
      (** The operations the server handed to this process that have not ended. *)
  }

let note_change t = if Eio.Stream.is_empty t.changed then Eio.Stream.add t.changed ()

let projection t : Wire.projection =
  let phase =
    match Keeper_registry.get ~base_path:t.base_path t.keeper_name with
    | Some entry -> Keeper_state_machine.phase_to_string entry.phase
    | None -> fail "the Keeper left this process's registry"
  in
  let owner =
    Keeper_owner_registry.get ~base_path:t.base_path ~keeper_name:t.keeper_name
    |> required ~what:"the Keeper's owner" Keeper_owner_registry.lookup_error_to_string
  in
  let operations = Keeper_owner.operation_projection owner in
  let pending =
    Keeper_registry_event_queue.snapshot_result ~base_path:t.base_path t.keeper_name
    |> required ~what:"the Keeper's event queue" Fun.id
  in
  { phase
  ; turn_in_flight = Option.is_some (Keeper_owner.turn_in_flight owner)
  ; queued_operations = operations.queued_count
  ; running_operation =
      Option.map Keeper_chat_operation.Operation_id.to_string operations.running_operation_id
  ; pending_stimuli = Keeper_event_queue.length pending
  }
;;

let wire_state : Keeper_chat_operation.state -> Wire.operation_state = function
  | Queued -> Queued
  | Running { started_at } -> Running { started_at }
  | Succeeded { completed_at; outcome_ref = _ } -> Succeeded { completed_at }
  | Failed { completed_at; failure } -> Failed { completed_at; detail = failure.detail }
  | Cancelled { completed_at } -> Cancelled { completed_at }
;;

let report_operation t watched =
  match
    Keeper_owner_registry.exact_operation ~base_path:t.base_path ~keeper_name:t.keeper_name
      watched.operation_id
  with
  | Error error ->
    Log.Keeper.warn "keeper process: operation %s not read: %s"
      (Keeper_chat_operation.Operation_id.to_string watched.operation_id)
      (Keeper_owner_registry.command_error_to_string error)
  | Ok None -> ()
  | Ok (Some operation) ->
    let state = wire_state operation.state in
    let operation_id = Keeper_chat_operation.Operation_id.to_string watched.operation_id in
    if watched.last <> Some state
    then (
      watched.last <- Some state;
      Link.say t.link (Wire.Operation_state { operation_id; state }));
    (match state with
     | Queued | Running _ -> ()
     | Succeeded _ | Failed _ | Cancelled _ -> Hashtbl.remove t.watched operation_id)
;;

let rec report_changes t =
  Eio.Stream.take t.changed;
  let now = projection t in
  if t.reported <> Some now
  then (
    t.reported <- Some now;
    Link.say t.link (Wire.Projection now));
  List.iter (report_operation t) (List.of_seq (Hashtbl.to_seq_values t.watched));
  report_changes t
;;

(* A change that was reported while this projection was read came before the
   hello on the wire, so what stands now is looked at once more. *)
let hello t ~lending : Wire.to_server =
  let projection = projection t in
  t.reported <- Some projection;
  note_change t;
  Hello { keeper_name = t.keeper_name; pid = Unix.getpid (); projection; lending }
;;

(* {1 What the server asks} *)

let take_stimulus t json : Wire.stimulus_outcome =
  match Keeper_event_queue.stimulus_of_yojson json with
  | Error detail -> Stimulus_storage_error ("the stimulus does not decode: " ^ detail)
  | Ok stimulus ->
    (match
       Keeper_registry_event_queue.enqueue_stimulus_durable_result ~base_path:t.base_path
         t.keeper_name stimulus
     with
     | Stimulus_enqueued ->
       Keeper_keepalive_signal.wakeup_keeper ~base_path:t.base_path ~stimulus t.keeper_name;
       Stimulus_queued
     | Stimulus_already_present -> Stimulus_already_present
     | Stimulus_shutdown_reserved operation ->
       Stimulus_shutdown_reserved (Keeper_shutdown_types.Operation_id.to_string operation)
     | Stimulus_storage_error detail -> Stimulus_storage_error detail)
;;

let take_operation t ~operation_id ~source ~input : Wire.operation_outcome =
  match Keeper_chat_operation.Operation_id.of_string operation_id with
  | Error detail -> Operation_refused detail
  | Ok id ->
    (match
       Keeper_owner_registry.submit_operation ~base_path:t.base_path ~keeper_name:t.keeper_name
         ~operation_id:id ~source ~input
     with
     | Error error -> Operation_refused (Keeper_owner_registry.command_error_to_string error)
     | Ok { operation = _; existing; queued_count } ->
       Hashtbl.replace t.watched operation_id { operation_id = id; last = None };
       note_change t;
       Operation_accepted { existing; queued_count })
;;

type delivery =
  | Stimulus of
      { request : Wire.request_id
      ; stimulus : Yojson.Safe.t
      }
  | Operation of
      { request : Wire.request_id
      ; operation_id : string
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      }

let take_delivery t = function
  | Stimulus { request; stimulus } ->
    Link.say t.link (Stimulus_answer { request; outcome = take_stimulus t stimulus })
  | Operation { request; operation_id; source; input } ->
    Link.say t.link
      (Operation_answer { request; outcome = take_operation t ~operation_id ~source ~input })
;;

(* {1 What the Keeper asks the server} *)

let install_server_tools link ~keeper_name =
  Board_dispatch.hold_elsewhere ();
  Keeper_board_reads.install (Server_keeper_process_board.reads (Link.read_board link));
  let ask ~tool_name call =
    Server_keeper_process_tools.result_of_answer ~tool_name (Link.ask link call)
  in
  Keeper_tool_board_runtime.set_on_board
    (fun ~meta:_ ~turn_ref ~result_projection board_name args ->
      let tool_name = Tool_name.Board_name.to_string board_name in
      ask ~tool_name
        (Board_tool
           { board_name = tool_name
           ; turn_ref = Option.map Ids.Turn_ref.to_string turn_ref
           ; result_projection =
               Server_keeper_process_tools.projection_to_wire result_projection
           ; args
           }));
  Keeper_tool_shared_runtime.tag_dispatch_fn
  := fun ~config:_ ~keeper_name:caller ~agent_name:_ ~tag:_ ~name ~args ->
       if String.equal caller keeper_name
       then Some (ask ~tool_name:name (Registered_tool { name; args }))
       else fail "a tool call of %s reached the process of %s" caller keeper_name
;;

(* {1 Starting the Keeper} *)

let load_configuration ~base_path =
  (match Runtime_model_catalog_boot.select_standalone () with
   | Ok (_ : Llm_provider.Catalog_snapshot.t) -> ()
   | Error detail -> fail "the model catalog: %s" detail);
  Bootstrap.apply_runtime_toml ~base_path;
  Keeper_runtime_resolved.init ();
  let observation =
    match Runtime_config_file.config_path () with
    | None -> fail "%s" Runtime_config_file.runtime_config_path_missing_message
    | Some runtime_config_path ->
      Runtime_config_file.load_config_observation ~runtime_config_path ()
      |> required ~what:"runtime.toml" Fun.id
  in
  Runtime.init_default_degraded_observation observation |> required ~what:"runtime.toml" Fun.id;
  ignore
    (Server_skill_snapshot_runtime.refresh_from_observation ~base_path observation
     |> required ~what:"the Skill snapshot" Server_skill_snapshot_runtime.error_to_string
     : Skill_catalog_snapshot_service.publication);
  (* A job without a lane is off, as in the server, and its reason is logged. *)
  ignore (Bootstrap.first_registry.publish () : (unit, string) result)
;;

let start_keepalive ~sw ~clock ~proc_mgr ~net ~state ~config ~keeper_name =
  let context : _ Keeper_types_profile.context =
    { config
    ; agent_name = keeper_name
    ; sw
    ; clock
    ; proc_mgr = Some proc_mgr
    ; net = Some net
    ; publication_recovery_provider =
        Mcp_server.publication_recovery_availability_provider state
    }
  in
  let { Keeper_runtime.meta; materialized = _ } =
    Keeper_runtime.load_or_materialize_boot_meta context keeper_name
    |> required ~what:"the Keeper's meta" Fun.id
  in
  match
    Keeper_keepalive.start_keepalive ~first_self_wake:Keeper_keepalive_signal.At_next_tick
      context meta
  with
  | Keepalive_started entry | Keepalive_already_registered entry -> entry
  | ( Keepalive_lane_ownership_lost | Keepalive_lifecycle_denied _
    | Keepalive_registration_rejected _ | Keepalive_fiber_start_rejected _
    | Keepalive_launch_callback_failed _ | Keepalive_fork_rejected _
    | Keepalive_account_refused _ ) as refused ->
    fail "%s" (Keeper_keepalive.start_keepalive_outcome_to_string refused)
;;

let start_keeper ~sw ~env ~base_path ~keeper_name ~borrowing =
  let clock, mono_clock, net, domain_mgr, proc_mgr, fs = Bootstrap.init_runtime_context env in
  Fs_compat.set_fs fs;
  Eio_context.set_switch sw;
  Eio_context.set_net net;
  Eio_context.set_clock clock;
  Eio_context.set_mono_clock mono_clock;
  Eio_context.set_env env;
  Masc_eio_env.init ~sw ~net ~clock ();
  Process_eio.init ~cwd_default:Eio.Path.(fs / base_path) ~proc_mgr ~clock;
  Runtime_log_sink.install ();
  load_configuration ~base_path;
  Borrowing.configured borrowing;
  Keeper_memory_lane.init ~sw;
  Keeper_working_context_pass.install ();
  Keeper_task_owner_backend.install_hooks ();
  let config = Workspace.default_config base_path in
  let state =
    Mcp_server.runtime_state ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~config
  in
  let prompt_markdown_dir =
    Prompt_defaults.bootstrap_runtime ~workspace_path:config.workspace_path
      ~base_path:config.base_path
  in
  Keeper_working_context_pass.prompts_ready ~prompt_markdown_dir;
  Keeper_tool_call_log.init ~base_path ();
  Keeper_tool_call_log.start_flush_fiber ~sw ~clock;
  Keeper_transition_audit.start_flush_fiber ~sw ~clock;
  let operation_runner =
    Server_keeper_chat_operation_runner.operation_runner ~state ~clock
      ~turn_reactions:(Server_slack_turn_reactions.start ~sw ~clock)
  in
  ignore
    (Keeper_owner_registry.install_one_from_store ~sw ~operation_runner:(Some operation_runner)
       ~keeper_name config
     |> required ~what:"the Keeper's owner" Keeper_owner_registry.install_error_to_string
     : int);
  (* One Keeper gives a second domain nothing to do beside it. *)
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr ~domain_count:0
  |> required ~what:"the execution runtime"
       Runtime_agent_execution_runtime.initialization_error_to_string;
  (match Runtime_agent_execution_runtime.get () with
   | None -> fail "the execution runtime is absent after it started"
   | Some runtime ->
     ignore
       (Keeper_direct_native_continuation.complete_restart_settlements ~runtime ~base_path
        |> required ~what:"the turns of the last process"
             Keeper_owner_registry.install_error_to_string
        : int));
  let turn_events = Agent_core.Event_bus.create () in
  let masc_events = Agent_core.Event_bus.create () in
  Keeper_keepalive.set_bus turn_events;
  Event_bus_slots.set_masc masc_events;
  List.iter (fun bus -> Keeper_event_bridge.start ~sw ~clock ~config ~bus) [ turn_events; masc_events ];
  start_keepalive ~sw ~clock ~proc_mgr ~net ~state ~config ~keeper_name
;;

(* {1 The process} *)

let publish_access ~base_path ~keeper_name person_runtimes =
  Runtime_account_access.publish
    (Runtime_account_access.Operator_keeper_process
       { base_path; keeper_name; person_runtimes = (fun () -> Atomic.get person_runtimes) })
  |> required ~what:"the account access" Runtime_account_access.publish_error_to_string
  |> ignore
;;

let runtime_ids names =
  List.map
    (fun name ->
      Authz_types.Runtime_id.of_string name
      |> required ~what:("the person's Runtime " ^ name) Authz_id.error_to_string)
    names
;;

(* What the process learns outside a fiber's own run: the first standing, and
   that it is to stop. *)
type standing =
  { person_runtimes : Authz_types.Runtime_id.t list Atomic.t
  ; known : unit Eio.Promise.t
  ; tell : unit Eio.Promise.u
  }

let observe_changes t =
  ignore (Sse.subscribe_publication_inputs (fun (_ : Sse.external_event) -> note_change t)
          : unit -> unit);
  Keeper_event_queue_persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ ->
    note_change t);
  Keeper_registry.install_state_change_observer (fun ~base_path:_ -> note_change t)
;;

type ending =
  | Asked_to_stop
  | No_common_wire of string
  | Keeper_ended of Keeper_registry.done_resolution

(* Why the process is to end, said once. A signal handler may only set it and
   broadcast. *)
type end_request =
  { reason : ending option Atomic.t
  ; asked : Eio.Condition.t
  }

let ask_to_end request reason =
  ignore (Atomic.compare_and_set request.reason None (Some reason) : bool);
  Eio.Condition.broadcast request.asked
;;

let await_end_request request =
  Eio.Condition.loop_no_mutex request.asked (fun () -> Atomic.get request.reason)
;;

(* The lease keeps others out only while it is the file at its path, and the
   server finds the process only by the socket at its own. Somebody who removed
   them, the workspace with them perhaps, leaves nothing to end or save for, and
   saving would put a removed directory back. So the process is gone at once. *)
let end_if_removed ~lease ~base_path ~keeper_name =
  let path = Server_keeper_process_paths.lease ~base_path ~keeper_name in
  let socket = Server_keeper_process_paths.socket ~base_path ~keeper_name in
  let gone detail =
    prerr_endline (Printf.sprintf "keeper process: %s ends: %s" keeper_name detail);
    Unix._exit 1
  in
  match Keeper_process_lease.is_at lease ~path with
  | Ok true -> if not (Sys.file_exists socket) then gone (socket ^ " was removed")
  | Ok false -> gone (path ^ " was removed or replaced")
  | Error error ->
    Log.Keeper.warn "keeper process: %s" (Keeper_process_lease.error_to_string error)
;;

let watch_for_removal ~clock check =
  let rec loop () =
    Eio.Time.sleep clock (float_of_int File_setting.(read keeper_retry_sec));
    check ();
    loop ()
  in
  loop ()
;;

let serve ~sw ~env ~base_path ~keeper_name ~lease ~socket ~end_request =
  let listening = Eio_unix.Net.import_socket_listening ~sw ~close_unix:true socket in
  let link = Link.create () in
  let known, tell = Eio.Promise.create () in
  let standing = { person_runtimes = Atomic.make []; known; tell } in
  let ready, set_ready = Eio.Promise.create () in
  let deliveries = Eio.Stream.create max_int in
  let borrowing =
    Borrowing.install ~sw ~say:(fun message -> Link.say_after_hello link (Lending message))
  in
  let receive : Wire.to_keeper -> unit = function
    | Standing { person_runtimes } ->
      Atomic.set standing.person_runtimes (runtime_ids person_runtimes);
      ignore (Eio.Promise.try_resolve standing.tell () : bool)
    | Deliver_stimulus { request; stimulus } ->
      Eio.Stream.add deliveries (Stimulus { request; stimulus })
    | Submit_operation { request; operation_id; source; input } ->
      Eio.Stream.add deliveries (Operation { request; operation_id; source; input })
    | Call_answer { call_id; answer } -> Link.answered link ~call_id answer
    | Board_answer { read_id; answer } -> Link.board_read link ~read_id answer
    | Lending message -> Borrowing.receive borrowing message
    | Stop -> ask_to_end end_request Asked_to_stop
  in
  let hello () =
    let ready = Eio.Promise.await ready in
    hello ready ~lending:(Borrowing.declaration borrowing)
  in
  let end_if_removed () = end_if_removed ~lease ~base_path ~keeper_name in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Link.serve link ~sw ~listening ~hello ~receive ~connection_ended:end_if_removed
      ~no_common_wire:(fun detail -> ask_to_end end_request (No_common_wire detail)));
  Eio.Fiber.fork_daemon ~sw (fun () ->
    watch_for_removal ~clock:(Eio.Stdenv.clock env) end_if_removed);
  Eio.Promise.await standing.known;
  publish_access ~base_path ~keeper_name standing.person_runtimes;
  install_server_tools link ~keeper_name;
  let entry = start_keeper ~sw ~env ~base_path ~keeper_name ~borrowing in
  let t =
    { base_path
    ; keeper_name
    ; link
    ; changed = Eio.Stream.create 1
    ; reported = None
    ; watched = Hashtbl.create 8
    }
  in
  observe_changes t;
  (* Starting reads the whole configuration once, and a Keeper that waits
     collects nothing for a long time after it. *)
  Gc.compact ();
  Eio.Promise.resolve set_ready t;
  let rec take_deliveries () =
    take_delivery t (Eio.Stream.take deliveries);
    take_deliveries ()
  in
  (* Beside the Keeper and not on [sw]: a process that is asked to stop reports
     nothing more and takes nothing in. *)
  Eio.Fiber.any
    [ (fun () -> Eio.Promise.await entry.Keeper_registry.done_p)
    ; (fun () -> report_changes t)
    ; take_deliveries
    ]
;;

(* The turn under way ends as it does when the server stops: cancelled, with
   what it had committed kept for the next process to resume from. *)
let stop_keeper ~base_path =
  match Keeper_owner_registry.begin_stopping_all ~base_path with
  | Ok results ->
    List.iter
      (Result.iter_error (fun error ->
         Log.Keeper.error "keeper process: the owner did not stop: %s"
           (Keeper_owner_error.error_to_string error)))
      results
  | Error Keeper_owner_registry.(Inventory_not_installed _ | Inventory_stopping) -> ()
  | Error
      Keeper_owner_registry.(
        (Owner_not_found _ | Owner_unavailable _ | Owner_initialization_failed _) as error) ->
    Log.Keeper.error "keeper process: the owner did not stop: %s"
      (Keeper_owner_registry.lookup_error_to_string error)
;;

(* Fails the process's switch, which ends the fibers that have no end of their
   own. *)
exception Ended

let exit_code = function
  | Asked_to_stop | Keeper_ended `Stopped -> 0
  | No_common_wire detail ->
    Log.Keeper.info "keeper process: it ends: %s" detail;
    0
  | Keeper_ended (`Crashed reason) ->
    Log.Keeper.error "keeper process: the Keeper crashed: %s" reason;
    1
;;

let run ~env ~base_path ~keeper_name =
  Printexc.record_backtrace true;
  let end_request = { reason = Atomic.make None; asked = Eio.Condition.create () } in
  Sys.set_signal Sys.sigterm
    (Sys.Signal_handle (fun (_ : int) -> ask_to_end end_request Asked_to_stop));
  Log.init_from_env ();
  Adopted_workspace.adopt base_path;
  Crypto_rng.ensure_default ();
  Eio_guard.enable ();
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let ended = ref None in
  match
    let lease, socket = take_what_the_server_gave ~base_path ~keeper_name in
    Eio.Switch.run ~name:"keeper-process" (fun sw ->
      let ending =
        Eio.Fiber.first
          (fun () -> await_end_request end_request)
          (fun () ->
             Keeper_ended (serve ~sw ~env ~base_path ~keeper_name ~lease ~socket ~end_request))
      in
      stop_keeper ~base_path;
      ended := Some (exit_code ending);
      raise Ended)
  with
  | () -> 0
  | exception Failed detail ->
    Log.Keeper.error "keeper process: %s ends: %s" keeper_name detail;
    1
  | exception exn ->
    (* A fiber that fails while it is being ended is added to [Ended]. *)
    (match !ended with
     | Some code -> code
     | None -> raise exn)
;;
