(** A [masc.lane_act] schedule (RFC operator-quiz §4.7) through the real
    schedule runner, the production consumer and a declared installation:
    TOML declaration, reconcile, action queue and receipts are real. Only the
    worker is replaced, and its start and its action can each be held on a
    barrier. *)
open Alcotest
open Masc
module Consumers = Server_schedule_consumers

let () = Mirage_crypto_rng_unix.use_default ()

let unwrap = function Ok value -> value | Error message -> fail message
let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes)

let obj fields = `Assoc fields
let str value = `String value
let object_schema properties =
  obj [ "type", str "object"; "properties", obj properties
      ; "required", `List (List.map (fun (name, _) -> str name) properties)
      ; "additionalProperties", `Bool false ]
let string_schema = obj [ "type", str "string" ]
let action_schema =
  object_schema
    [ "context", object_schema [ "instance_id", string_schema; "incarnation", string_schema ]
    ; "request_id", string_schema
    ; "action", object_schema [ "kind", obj [ "type", str "string"; "enum", `List [ str "compose" ] ] ] ]
let compose = obj [ "kind", str "compose" ]

let manifest = {|id="quiz-package"
revision="1"
title="Scheduled act fixture"
contributions=["observe","act"]
image="fixture/image"
command=["fixture"]
[world.actions]
tool="lane_act"
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=65536
|}
let declaration ?(enabled = true) ?(id = "quiz") ?(manifest = "../../package.toml") () =
  Printf.sprintf "id=%S\nenabled=%b\nrun_id=\"quiz-world\"\nmanifest_path=%S\n[binding]\nsources=[]\n"
    id enabled manifest

(* The worker: the actions it was called with, the instance that observed last,
   and the barriers its start and its action wait on. [image_asked] runs when a
   configuration pass asks the engine whether an image is ready. *)
type worker = { calls : string list ref; observed : string option ref;
                attach : unit Eio.Promise.t option ref; barrier : unit Eio.Promise.t option ref;
                image_asked : (unit -> unit) ref }

let output : Lane_addon_types.output = { rows = []; coverage = [] }

let backend worker : Lane_addon_runtime.For_testing.backend = {
  start = (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~package:_ ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
    Option.iter Eio.Promise.await !(worker.attach);
    let connection : Lane_addon_runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
      observe = (fun ~binding:_ ~sources:_ -> worker.observed := Some instance_id; Ok output);
      exported_tools = (fun () -> []);
      call_exported_tool = (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments:_ ->
        Error (Lane_addon_call_context.Transport_error "no exported tools"));
      explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
      operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
      call_operator=(fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable);
      action_schema = (fun () -> Some action_schema);
      act = (fun ~arguments ->
        worker.calls := text "request_id" arguments :: !(worker.calls);
        Option.iter Eio.Promise.await !(worker.barrier);
        Ok { Lane_addon_action.status = Package_confirmed; result = obj [ "composed", `Bool true ]; output = Some output });
      stop = (fun () -> Ok (Lane_addon_lifecycle.Released
        { engine = Lane_addon_lifecycle.Docker_engine "fixture-engine"; container_id = Some instance_id }));
      resource = Lane_addon_lifecycle.Container_resource instance_id; host = None } in
    ignore (on_authority (Lane_addon_lifecycle.Container_authority
      { runtime = Lane_addon_types.Docker; engine = Lane_addon_lifecycle.Docker_engine "fixture-engine" }));
    on_created connection; Ok connection);
  (* A package whose image is not ready never gets a worker: declared and
     enabled, with no live instance. *)
  package_ready = (fun ~(package : Lane_addon_types.package) ->
    !(worker.image_asked) ();
    if String.equal package.id "broken-package" then Error "image is not loaded" else Ok ());
  acquire = (fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ -> Ok (`List []));
  recover_stop = (fun ~state_owner:_ ~instance_id:_ ~authority ~resource ->
    match authority, resource with
    | Lane_addon_lifecycle.Container_authority { engine; _ }, None ->
      Ok (Lane_addon_lifecycle.Released { engine; container_id = None })
    | Lane_addon_lifecycle.Container_authority { engine; _ },
        Some (Lane_addon_lifecycle.Container_resource id) ->
      Ok (Lane_addon_lifecycle.Released { engine; container_id = Some id })
    | Lane_addon_lifecycle.Container_authority _, Some (Lane_addon_lifecycle.Native_resource _)
    | Lane_addon_lifecycle.Native_admission _, (None | Some _) ->
      Error (Lane_addon_lifecycle.Cleanup_unconfirmed "container fixture cannot release native resources"));
  condition_met = (fun ~runtime:_ _ -> true);
  sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok []) }

let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001; loop ()) in loop ()

let live_instance config =
  List.find_map (fun (instance : Lane_addon_inventory.inventory_instance) ->
    match instance.configuration with
    | Some owner when String.equal owner.id "quiz" -> Some instance.instance_id
    | Some _ | None -> None) (Lane_addon_inventory.live_instances ~config)

(* A worker observes first once its start is complete, and takes actions from
   then on. *)
let serving ~config worker =
  match live_instance config, !(worker.observed) with
  | Some live, Some observed -> String.equal live observed
  | Some _, None | None, (Some _ | None) -> false

let operator : Schedule_domain.actor = { id = "operator"; kind = Schedule_domain.Human_operator; display_name = None }

let lane_act_payload ?(installation_id = "quiz") () =
  obj [ "kind", str Schedule_supported_kinds.lane_act
      ; "body", obj [ "installation_id", str installation_id; "action", compose ] ]

let create_schedule ?installation_id ?(recurrence = Schedule_domain.Interval { interval_sec = 60 })
      ?(scheduled_by = operator) ?expires_at ~schedule_id config =
  Schedule_service.create config ~now:100. ~runner_tick_sec:1. ~schedule_id ~requested_at:100.
    ?expires_at ~requested_by:scheduled_by ~scheduled_by ~due_at:200.
    ~payload:(lane_act_payload ?installation_id ()) ~source:Schedule_domain.Operator_request ~recurrence ()
  |> Result.map_error Schedule_service.service_error_to_string |> unwrap

let stored config schedule_id =
  match Schedule_store.get_schedule config ~schedule_id with
  | Some request -> request
  | None -> failf "%s is missing" schedule_id

let status config schedule_id = Schedule_domain.schedule_status_to_string (stored config schedule_id).status

(* The request id of the act that the schedule's current occurrence names. *)
let current_request config schedule_id =
  Schedule_occurrence_id.to_string (Schedule_runner.occurrence_id (stored config schedule_id))

let tick config ~now =
  Schedule_runner.tick ~pending_settlements:[] ~consumer:Consumers.consumer config ~now
    ~retention_days:Schedule_store.terminal_schedule_retention_days
  |> Result.map_error Schedule_runner.tick_failure_to_string |> unwrap

(* The one dispatch of [schedule_id] in a tick. *)
let dispatch_of (result : Schedule_runner.tick_result) schedule_id =
  match List.filter (fun (d : Schedule_runner.dispatch_result) -> String.equal d.schedule_id schedule_id)
          result.dispatches with
  | [ dispatch ] -> dispatch
  | dispatches -> failf "expected one dispatch of %s, got %d" schedule_id (List.length dispatches)

(* What the occurrence of [schedule_id] waits for, when the tick held it. *)
let wait_of (result : Schedule_runner.tick_result) schedule_id =
  List.find_map (fun ({ signal; reason } : Schedule_runner.held) ->
    if not (String.equal signal.schedule_id schedule_id) then None else
    match reason with
    | Schedule_runner.Target_not_started { target = _; wait } -> Some (Schedule_runner.start_wait_to_string wait)
    | Schedule_runner.Consumption_unavailable _
    | Schedule_runner.Waiting_until _ | Schedule_runner.Previous_occurrence_unconsumed
    | Schedule_runner.Target_intake_fenced _ -> None) result.held

let check_waits config ~now schedule_id wait =
  check (option string) (Printf.sprintf "%s at %.0f" schedule_id now) (Some wait)
    (wait_of (tick config ~now) schedule_id);
  check string (schedule_id ^ " stays due") "due" (status config schedule_id)

let handed_over (dispatch : Schedule_runner.dispatch_result) =
  match dispatch.status, Option.map Consumers.dispatch_receipt_of_detail dispatch.detail with
  | Schedule_runner.Dispatch_succeeded, Some (Ok (Consumers.Lane_act_handed_over receipt)) ->
    receipt.instance_id, receipt.request_id
  | _, _ -> failf "expected a handed-over action, got %s %s"
              (Schedule_runner.dispatch_status_to_string dispatch.status)
              (Option.value ~default:"" dispatch.error)

let failure_of (dispatch : Schedule_runner.dispatch_result) =
  match dispatch.status, dispatch.error with
  | Schedule_runner.Dispatch_failed, Some error -> error
  | _, _ -> failf "expected a failed dispatch, got %s" (Schedule_runner.dispatch_status_to_string dispatch.status)

let receipt config ~instance_id ~request_id =
  Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
    ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Action_status
    (obj [ "instance_id", str instance_id; "request_id", str request_id ])
  |> Result.map_error Lane_addon_operation.error_to_string |> unwrap

let state config ~instance_id ~request_id = text "state" (receipt config ~instance_id ~request_id)

(* The occurrence due at [now] is handed to an idle worker, starts, and is
   accepted by the next tick. *)
let start_and_accept ~clock ~config ~worker ~now schedule_id =
  let started = List.length !(worker.calls) in
  check_waits config ~now schedule_id "in_queue";
  await clock (fun () -> List.length !(worker.calls) = started + 1);
  handed_over (dispatch_of (tick config ~now:(now +. 1.)) schedule_id)

let call_schedule_tool ~keeper_caller config ~caller ~name args =
  let context : Tool_schedule.context =
    { config; caller
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client } in
  match Tool_schedule.dispatch ~keeper_caller context ~name ~args:(obj args) with
  | Some result -> result
  | None -> failf "the %s tool is missing" name

let schedule_tool ~keeper_caller config ~caller ~name ~schedule_id timing =
  call_schedule_tool ~keeper_caller config ~caller ~name
    ([ "schedule_id", str schedule_id; "installation_id", str "quiz"; "action", compose ] @ timing)

(* An operator changes the schedule through the tool and names no due time. *)
let change config schedule_id =
  schedule_tool ~keeper_caller:Keeper_access.Operator_keeper_turn config
    ~caller:(Tool_schedule.Operator_caller operator.id)
    ~name:"masc_schedule_lane_act_update" ~schedule_id []

(* A declared installation [quiz] whose worker takes actions. [declare] writes
   a declaration and runs a configuration pass. [unread] runs before the first
   pass. [refuse_write] names the receipt writes that fail: all of them, as
   when a process dies before it writes, or those of one state. *)
let with_installation ?(unread = fun (_ : Workspace.config) -> ()) f =
  let root = Filename.temp_dir "lane-scheduled-act-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let config_root = Filename.concat root ".masc/config" in
    let directory = Filename.concat config_root "lane-addons" in
    write (Filename.concat root ".masc/package.toml") manifest;
    write (Filename.concat directory "quiz.toml") (declaration ());
    Masc_test_deps.with_workspace root (fun () ->
      Eio_main.run (fun env ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        let clock = Eio.Stdenv.clock env in
        Eio.Time.with_timeout_exn clock 20. (fun () -> Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
            ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              Lane_addon_runtime.For_testing.reset ();
              Lane_addon_instance.register_owed_scheduled_acts Consumers.owed_lane_acts;
              let config = Workspace.default_config root in
              ignore (Workspace.init config ~agent_name:(Some "test"));
              let worker = { calls = ref []; observed = ref None; attach = ref None; barrier = ref None
                           ; image_asked = ref ignore } in
              let refuse_write = ref (fun (_ : Yojson.Safe.t) -> false) in
              let writer ~store ~instance_id ~request_id json =
                if !refuse_write json then Error "the fixture refused this write"
                else Lane_addon_store.save_action store ~instance_id ~request_id json in
              let reconcile () = ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap) in
              Lane_addon_runtime.For_testing.with_action_writer writer (fun () ->
              Lane_addon_runtime.For_testing.with_backend (backend worker) (fun () ->
                unread config;
                reconcile ();
                await clock (fun () -> serving ~config worker);
                f ~clock ~config ~worker ~refuse_write
                  ~declare:(fun ?enabled ?id ?manifest name ->
                    write (Filename.concat directory name) (declaration ?enabled ?id ?manifest ());
                    reconcile ());
                List.iter (fun name -> Sys.remove (Filename.concat directory name))
                  (Array.to_list (Sys.readdir directory));
                reconcile ()))))))))

let test_an_occurrence_succeeds_once_its_action_started () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    let request = create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id:"quiz-morning" config in
    let instance_id, request_id = start_and_accept ~clock ~config ~worker ~now:201. "quiz-morning" in
    check string "the schedule is done" "succeeded" (status config "quiz-morning");
    check (option string) "the live instance" (live_instance config) (Some instance_id);
    await clock (fun () -> state config ~instance_id ~request_id = "confirmed");
    check (list string) "the worker ran it once" [ request_id ] !(worker.calls);
    check string "requested by the schedule's scheduler"
      ("schedule:" ^ request.schedule_id ^ ":operator")
      (text "requester" (receipt config ~instance_id ~request_id)))

let test_an_occurrence_waits_behind_a_busy_worker () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    let release, resolve = Eio.Promise.create () in
    worker.barrier := Some release;
    ignore (create_schedule ~schedule_id:"quiz-twice" config);
    let instance_id, first = start_and_accept ~clock ~config ~worker ~now:201. "quiz-twice" in
    List.iter (fun now -> check_waits config ~now "quiz-twice" "in_queue") [ 261.; 276.; 321. ];
    check (list string) "the worker still runs the first" [ first ] !(worker.calls);
    Eio.Promise.resolve resolve ();
    await clock (fun () -> List.length !(worker.calls) = 2);
    let same_instance, second = handed_over (dispatch_of (tick config ~now:336.) "quiz-twice") in
    check string "the same worker" instance_id same_instance;
    check (list string) "each ran once, in order" [ second; first ] !(worker.calls))

let test_an_act_waits_for_the_worker_that_replaces_its_own () =
  with_installation (fun ~clock ~config ~worker ~refuse_write ~declare ->
    let hold, _ = Eio.Promise.create () in
    worker.barrier := Some hold;
    ignore (create_schedule ~schedule_id:"quiz-replaced" config);
    let old_instance, running = start_and_accept ~clock ~config ~worker ~now:201. "quiz-replaced" in
    check_waits config ~now:261. "quiz-replaced" "in_queue";
    let queued = current_request config "quiz-replaced" in
    (* The process dies: no receipt says that its worker ended. *)
    refuse_write := (fun _ -> true);
    declare ~enabled:false "quiz.toml";
    await clock (fun () -> Option.is_none (live_instance config));
    refuse_write := (fun _ -> false);
    worker.barrier := None;
    let attach, attached = Eio.Promise.create () in
    worker.attach := Some attach;
    declare "quiz.toml";
    check_waits config ~now:276. "quiz-replaced" "no_worker";
    Eio.Promise.resolve attached ();
    await clock (fun () -> serving ~config worker);
    let instance_id, request_id = start_and_accept ~clock ~config ~worker ~now:291. "quiz-replaced" in
    check bool "the new worker" true (instance_id <> old_instance);
    check string "the act that waited" queued request_id;
    check (list string) "each act ran once" [ queued; running ] !(worker.calls);
    check string "its first receipt" "failed_before_effect" (state config ~instance_id:old_instance ~request_id:queued);
    check string "the act the old worker ran" "outcome_unknown" (state config ~instance_id:old_instance ~request_id:running))

(* The process dies after the start and before the schedule accepted it. *)
let test_a_started_act_is_not_started_by_the_next_worker () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare ->
    let hold, _ = Eio.Promise.create () in
    worker.barrier := Some hold;
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id:"quiz-lost" config);
    check_waits config ~now:201. "quiz-lost" "in_queue";
    await clock (fun () -> List.length !(worker.calls) = 1);
    let old_instance = match live_instance config with Some id -> id | None -> fail "the worker is gone" in
    let request_id = current_request config "quiz-lost" in
    declare ~enabled:false "quiz.toml";
    await clock (fun () -> Option.is_none (live_instance config));
    worker.barrier := None;
    declare "quiz.toml";
    await clock (fun () -> serving ~config worker);
    let old_binding = Filename.concat (Lane_addon_store.directory ~masc_dir:(Workspace.masc_dir config))
      (Lane_addon_store.binding_path old_instance) in
    (* The pass after the new worker's first observation is saved finds the
       old instance superseded. *)
    await clock (fun () -> declare "quiz.toml"; not (Sys.file_exists old_binding));
    check (pair string string) "accepted on the receipt of its start" (old_instance, request_id)
      (handed_over (dispatch_of (tick config ~now:216.) "quiz-lost"));
    check (list string) "started once" [ request_id ] !(worker.calls);
    (* No schedule owes the act now, so its receipt goes as well. *)
    declare "quiz.toml";
    match Lane_addon_action_dispatch.retained_action ~config ~instance_id:old_instance ~request_id with
    | Ok Lane_addon_action_dispatch.No_instance_record -> ()
    | Ok (Lane_addon_action_dispatch.Action_held _ | Lane_addon_action_dispatch.No_action_held) -> fail "the receipt outlived its occurrence"
    | Error detail -> fail detail)

let test_an_act_taken_back_while_it_waits_is_not_started () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    let release, resolve = Eio.Promise.create () in
    worker.barrier := Some release;
    ignore (create_schedule ~schedule_id:"quiz-busy" config);
    let instance_id, running = start_and_accept ~clock ~config ~worker ~now:201. "quiz-busy" in
    let recurrence = Schedule_domain.One_shot in
    ignore (create_schedule ~recurrence ~schedule_id:"quiz-cancelled" config);
    ignore (create_schedule ~recurrence ~expires_at:210. ~schedule_id:"quiz-expired" config);
    check_waits config ~now:203. "quiz-cancelled" "in_queue";
    check_waits config ~now:204. "quiz-expired" "in_queue";
    let waiting = List.map (current_request config) [ "quiz-cancelled"; "quiz-expired" ] in
    ignore (Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
        ~schedule_id:"quiz-cancelled" ~cancelled_by:operator ~reason:"fixture"
        ~withdraw_queued_wakes:(fun _ _ -> Ok ())
      |> Result.map_error Schedule_service.service_error_to_string |> unwrap);
    ignore (tick config ~now:216.);
    check string "it did not start in time" "expired" (status config "quiz-expired");
    Eio.Promise.resolve resolve ();
    List.iter (fun request_id ->
      await clock (fun () -> state config ~instance_id ~request_id = "failed_before_effect")) waiting;
    check (list string) "the worker ran only the first" [ running ] !(worker.calls))

let test_schedule_read_failure ~retire () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare ->
    let release, resolve = Eio.Promise.create () in
    worker.barrier := Some release;
    let schedule schedule_id =
      ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id config) in
    schedule "busy";
    let instance_id, running = start_and_accept ~clock ~config ~worker ~now:201. "busy" in
    schedule "withdrawn";
    check_waits config ~now:203. "withdrawn" "in_queue";
    schedule "owed";
    check_waits config ~now:204. "owed" "in_queue";
    let withdrawn = current_request config "withdrawn"
    and owed = current_request config "owed" in
    ignore (Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
        ~schedule_id:"withdrawn" ~cancelled_by:operator ~reason:"fixture"
        ~withdraw_queued_wakes:(fun _ _ -> Ok ())
      |> Result.map_error Schedule_service.service_error_to_string |> unwrap);
    let primary = Filename.concat (Workspace.masc_dir config) Schedule_store.schedules_filename in
    let saved = primary ^ ".saved" in
    Sys.rename primary saved;
    Fun.protect ~finally:(fun () -> Sys.rename saved primary) (fun () ->
      (match Schedule_store.read_state_observed config with
       | Ok (_, Schedule_store.Recovery_mirror _) -> ()
       | Ok _ | Error _ -> fail "expected the recovery mirror alone");
      Eio.Promise.resolve resolve ();
      let entry = Hashtbl.find (Lane_addon_instance.manager config).entries instance_id in
      await clock (fun () -> Queue.length entry.schedule_waiters = 2 || List.length !(worker.calls) > 1);
      check (list string) "no calls on recovery data" [running] !(worker.calls);
      List.iter (fun request_id ->
        check string "still queued" "queued" (state config ~instance_id ~request_id)) [withdrawn;owed]);
    if retire then (
      declare ~enabled:false "quiz.toml";
      await clock (fun () -> Option.is_none (live_instance config));
      List.iter (fun request_id ->
        check string "stopping a parked request records no effect" "failed_before_effect"
          (state config ~instance_id ~request_id)) [withdrawn;owed];
      check (list string) "stopping never starts either request" [running] !(worker.calls))
    else (
      let module Runner = Server_schedule_runner_loop in
      let next = Runner.run_tick ~clock:(fun () -> 205.) config ~state:Runner.initial_state in
      await clock (fun () -> state config ~instance_id ~request_id:withdrawn = "failed_before_effect"
                             && state config ~instance_id ~request_id:owed = "confirmed");
      ignore (Runner.run_tick ~clock:(fun () -> 206.) config ~state:next);
      check (list string) "only the surviving request ran, once" [owed;running] !(worker.calls)))

let test_an_act_that_started_in_time_does_not_expire () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~expires_at:210. ~schedule_id:"quiz-late" config);
    check_waits config ~now:201. "quiz-late" "in_queue";
    await clock (fun () -> List.length !(worker.calls) = 1);
    ignore (handed_over (dispatch_of (tick config ~now:216.) "quiz-late"));
    check string "done" "succeeded" (status config "quiz-late"))

(* The act started, and the schedule runner has not looked since. *)
let test_a_change_after_the_start_does_not_start_the_act_again () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    ignore (create_schedule ~schedule_id:"quiz-changed" config);
    check_waits config ~now:201. "quiz-changed" "in_queue";
    await clock (fun () -> List.length !(worker.calls) = 1);
    let request_id = current_request config "quiz-changed" in
    check string "the change is refused" "transition_refused"
      (text "error_kind" (Tool_result.data (change config "quiz-changed")));
    check string "the start is accepted" request_id
      (snd (handed_over (dispatch_of (tick config ~now:216.) "quiz-changed")));
    check bool "the change is taken now" true (Tool_result.is_success (change config "quiz-changed"));
    ignore (tick config ~now:217.);
    check string "it is due at its next time" "scheduled" (status config "quiz-changed");
    check (list string) "the act started once" [ request_id ] !(worker.calls))

let test_a_change_while_the_act_waits_replaces_it () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    let release, resolve = Eio.Promise.create () in
    worker.barrier := Some release;
    ignore (create_schedule ~schedule_id:"quiz-busy" config);
    let instance_id, running = start_and_accept ~clock ~config ~worker ~now:201. "quiz-busy" in
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id:"quiz-changed" config);
    check_waits config ~now:203. "quiz-changed" "in_queue";
    let replaced = current_request config "quiz-changed" in
    check bool "the change is taken" true (Tool_result.is_success (change config "quiz-changed"));
    check_waits config ~now:204. "quiz-changed" "in_queue";
    let changed = current_request config "quiz-changed" in
    Eio.Promise.resolve resolve ();
    await clock (fun () -> List.length !(worker.calls) = 2);
    check string "the replaced act" "failed_before_effect" (state config ~instance_id ~request_id:replaced);
    check (list string) "only the changed one started" [ changed; running ] !(worker.calls))

(* A change, a cancel and an expiry hold the schedule ledger from their look at
   the act to their write. *)
let test_an_act_does_not_start_while_the_ledger_is_held () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    let release, resolve = Eio.Promise.create () in
    worker.barrier := Some release;
    ignore (create_schedule ~schedule_id:"quiz-busy" config);
    let instance_id, running = start_and_accept ~clock ~config ~worker ~now:201. "quiz-busy" in
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id:"quiz-next" config);
    check_waits config ~now:203. "quiz-next" "in_queue";
    let next = current_request config "quiz-next" in
    Schedule_store.with_ledger_lock config (fun () ->
      Eio.Promise.resolve resolve ();
      await clock (fun () -> state config ~instance_id ~request_id:running = "confirmed");
      (* The turn of the next act has come. *)
      Eio.Time.sleep clock 0.1;
      check string "it has not started" "queued" (state config ~instance_id ~request_id:next));
    await clock (fun () -> List.length !(worker.calls) = 2);
    check (list string) "it started when the ledger was free" [ next; running ] !(worker.calls))

(* The receipt is in place, and its save reports a failure all the same. *)
let test_a_hand_over_whose_save_failed_is_made_again () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id:"quiz-unsynced" config);
    let unsynced ~store ~instance_id ~request_id json =
      Result.bind (Lane_addon_store.save_action store ~instance_id ~request_id json)
        (fun () -> Error "the fixture could not sync the folder") in
    ignore (Lane_addon_runtime.For_testing.with_action_writer unsynced (fun () -> tick config ~now:201.));
    check string "it stays due" "due" (status config "quiz-unsynced");
    ignore (start_and_accept ~clock ~config ~worker ~now:216. "quiz-unsynced");
    check string "the schedule is done" "succeeded" (status config "quiz-unsynced"))

let test_turning_the_installation_off_ends_the_act_that_waited () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare ->
    let hold, _ = Eio.Promise.create () in
    worker.barrier := Some hold;
    ignore (create_schedule ~schedule_id:"quiz-off" config);
    let instance_id, running = start_and_accept ~clock ~config ~worker ~now:201. "quiz-off" in
    check_waits config ~now:261. "quiz-off" "in_queue";
    let queued = current_request config "quiz-off" in
    declare ~enabled:false "quiz.toml";
    await clock (fun () -> Option.is_none (live_instance config));
    check string "the one it was running" "outcome_unknown" (state config ~instance_id ~request_id:running);
    check string "the one still queued" "failed_before_effect" (state config ~instance_id ~request_id:queued);
    check string "the occurrence ends with the reason" "lane_act declaration_disabled"
      (failure_of (dispatch_of (tick config ~now:276.) "quiz-off"));
    check (list string) "nothing was replayed" [ running ] !(worker.calls))

let test_an_act_that_cannot_start_ends_with_the_reason () =
  with_installation (fun ~clock ~config ~worker ~refuse_write ~declare:_ ->
    ignore (create_schedule ~installation_id:"nobody" ~schedule_id:"quiz-missing" config);
    check string "no declaration" "lane_act declaration_missing"
      (failure_of (dispatch_of (tick config ~now:201.) "quiz-missing"));
    let instance_id = match live_instance config with Some id -> id | None -> fail "the worker is gone" in
    refuse_write := (fun receipt -> String.equal (text "state" receipt) "running");
    ignore (create_schedule ~schedule_id:"quiz-unwritten" config);
    check_waits config ~now:203. "quiz-unwritten" "in_queue";
    let request_id = current_request config "quiz-unwritten" in
    await clock (fun () -> state config ~instance_id ~request_id = "failed_before_effect");
    check string "its worker could not record the start" "lane_act start_not_recorded"
      (failure_of (dispatch_of (tick config ~now:218.) "quiz-unwritten"));
    check (list string) "nothing ran" [] !(worker.calls))

let test_an_act_waits_while_nothing_can_take_it () =
  with_installation
    ~unread:(fun config ->
      ignore (create_schedule ~schedule_id:"quiz-early" config);
      check_waits config ~now:201. "quiz-early" "target_unread")
    (fun ~clock ~config ~worker ~refuse_write:_ ~declare ->
      ignore (start_and_accept ~clock ~config ~worker ~now:216. "quiz-early");
      write (Filename.concat (Env_config_core.base_path ()) ".masc/broken.toml")
        (Str.global_replace (Str.regexp_string "quiz-package") "broken-package" manifest);
      declare ~id:"broken" ~manifest:"../../broken.toml" "broken.toml";
      ignore (create_schedule ~installation_id:"broken" ~schedule_id:"quiz-broken" config);
      check_waits config ~now:218. "quiz-broken" "no_worker")

(* The runner asks the consumer again when an acceptance did not commit. *)
let test_a_start_accepted_twice_names_one_receipt () =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare:_ ->
    let request = create_schedule ~recurrence:Schedule_domain.One_shot ~schedule_id:"quiz-again" config in
    let signal = match (tick config ~now:201.).held with
      | [ { signal; reason = _ } ] -> signal
      | held -> failf "expected one held occurrence, got %d" (List.length held) in
    await clock (fun () -> List.length !(worker.calls) = 1);
    let deliver () =
      let committed = ref None in
      (match Consumers.consumer.dispatch config ~now:216. signal request ~commit_acceptance:(fun detail ->
         committed := Some detail;
         Error (Schedule_runner.Retryable_dispatch_failure "the acceptance did not commit")) with
       | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
       | Error (Schedule_runner.Occurrence_dispatch_rejection detail | Schedule_runner.Terminal_dispatch_rejection detail) ->
         fail detail
       | Ok _ -> fail "the fixture acceptance never commits");
      match !committed with Some detail -> detail | None -> fail "nothing was offered for acceptance" in
    let first = deliver () in
    let second = deliver () in
    check bool "the same receipt" true (Yojson.Safe.equal first second);
    check int "run once" 1 (List.length !(worker.calls)))

(* A pass that attaches a lane asks the engine about its image, and nothing else
   changes a lane until the engine answers. Every list of schedules and of
   Keepers asks whose an installation is, and does not wait for that answer.
   The guard is on, as in a running server: before that the records answer, and
   nothing waits. *)
let test_a_list_of_schedules_does_not_wait_for_a_pass () =
  with_installation (fun ~clock:_ ~config ~worker ~refuse_write:_ ~declare ->
    ignore (create_schedule ~schedule_id:"quiz-listed" config);
    let asked, ask = Eio.Promise.create () in
    let answered, answer = Eio.Promise.create () in
    worker.image_asked := (fun () ->
      ignore (Eio.Promise.try_resolve ask () : bool);
      Eio.Promise.await answered);
    Eio_guard.enable ();
    Fun.protect ~finally:Eio_guard.disable (fun () ->
      Eio.Fiber.both
        (fun () -> declare ~id:"second" "second.toml")
        (fun () ->
          Eio.Promise.await asked;
          let listed =
            call_schedule_tool ~keeper_caller:Keeper_access.Operator_keeper_turn config
              ~caller:(Tool_schedule.Operator_caller operator.id)
              ~name:"masc_schedule_list" [ "owner", str "all" ]
          in
          Eio.Promise.resolve answer ();
          check (list string) "the list answers while the pass waits" [ "quiz-listed" ]
            (member "schedules" (Tool_result.data listed) |> Yojson.Safe.Util.to_list
             |> List.map (text "schedule_id")))))

(* A Lane action acts with its scheduler's access, so removing a Keeper
   cancels the ones it scheduled. An operator's schedule stays, even under
   the same name. *)
let test_removing_a_keeper_cancels_the_lane_actions_it_scheduled () =
  with_installation (fun ~clock:_ ~config ~worker:_ ~refuse_write:_ ~declare:_ ->
    let keeper id : Schedule_domain.actor = { id; kind = Schedule_domain.Automated_actor; display_name = None } in
    ignore (create_schedule ~scheduled_by:(keeper "quiz-keeper") ~schedule_id:"by-keeper" config);
    ignore (create_schedule ~scheduled_by:(keeper "other-keeper") ~schedule_id:"by-other-keeper" config);
    ignore (create_schedule ~scheduled_by:{ operator with id = "quiz-keeper" } ~schedule_id:"by-operator" config);
    Consumers.cancel_keeper_schedules config ~keeper_name:"quiz-keeper"
    |> Result.map_error Schedule_store.store_error_to_string |> unwrap;
    check (list string) "only the removed Keeper's" [ "cancelled"; "scheduled"; "scheduled" ]
      (List.map (status config) [ "by-keeper"; "by-other-keeper"; "by-operator" ]);
    let result = tick config ~now:201. in
    check bool "the cancelled one never dispatches" true
      (List.for_all (fun (d : Schedule_runner.dispatch_result) -> d.schedule_id <> "by-keeper") result.dispatches);
    check (list (option string)) "and is not handed over" [ None; Some "in_queue" ]
      (List.map (wait_of result) [ "by-keeper"; "by-operator" ]))

(* Who may act on [quiz] when it is not everyone's: the callers of the Keeper
   whose webhook connection it is, or the operator, whose shared storage it
   reads. *)
type private_to = One_keeper of string | The_operator | Record_grants

let connection keeper = Printf.sprintf {|[[webhooks]]
id="send"
protocol="masc_v1"
direction="outbound"
action_id="lane_act"
destination="https://receiver.example.test/events"
secret_name="signing"
identity={ kind="keeper", keeper=%S }
|} keeper

(* Each reader is a run of its own: records of one revision that differ in who
   may read them settle nothing. *)
let private_declaration reader =
  let run_id, manifest_path, webhooks = match reader with
    | One_keeper keeper -> "for-" ^ keeper, "../../package.toml", connection keeper
    | The_operator -> "for-the-operator", "../../storage.toml", ""
    | Record_grants ->
      "with-record-grants", "../../package.toml", {|[[binding.records]]
source_id="board"
kind="board"
visibilities=["public"]
|} in
  Printf.sprintf "id=\"quiz\"\nrun_id=%S\noperator_authority=true\nmanifest_path=%S\n[binding]\nsources=[]\n%s"
    run_id manifest_path webhooks

(* The Keeper's owner approves the key of its connection. *)
let approve_connection ~config ~directory keeper =
  let packages = Lane_addon_instance.carried_packages (Lane_addon_instance.manager config) in
  let snapshot = Lane_addon_config.load ~packages ~workspace:config.Workspace.base_path ~directory in
  match List.find_opt (fun (d : Lane_addon_config.declaration) -> String.equal d.id "quiz") snapshot.declarations with
  | None -> fail "the private declaration was not read"
  | Some declaration ->
    Lane_webhook_grant.provision ~mode:Lane_webhook_grant.Set_key ~config ~caller:(Keeper_access.caller_of_keeper_turn keeper) ~keeper ~declaration
      ~binding_id:"send" ~expected_source_revision:declaration.source_revision ~key:"scheduled act fixture key"
    |> Result.map_error Lane_webhook_grant.error_to_string |> unwrap

(* A workspace with accounts: the operator's Keepers [planner] and [mailer],
   and a member with a Keeper of their own, [own]. [serve] declares [quiz]
   again for one reader and waits for its worker. *)
let with_accounts f =
  with_installation (fun ~clock ~config ~worker ~refuse_write:_ ~declare ->
    let root = config.Workspace.base_path in
    let directory = Filename.concat root ".masc/config/lane-addons" in
    write (Filename.concat root ".masc/storage.toml")
      (Str.global_replace (Str.regexp_string "[world.actions]")
         "[world]\nshared_storage=true\n[world.actions]" manifest);
    let switch_off () =
      declare ~enabled:false "quiz.toml";
      await clock (fun () -> Option.is_none (live_instance config)) in
    let serve reader =
      switch_off ();
      write (Filename.concat directory "quiz.toml") (private_declaration reader);
      (match reader with
       | The_operator | Record_grants -> ()
       | One_keeper keeper -> approve_connection ~config ~directory keeper);
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      await clock (fun () -> serving ~config worker) in
    Masc_test_rbac_fixture.with_fixture ~base_path:root ~operator_keepers:[ "planner"; "mailer" ]
      (fun accounts ->
        let own = "kp-" ^ String.make 32 'a' in
        Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
          ~keeper_id:"own" ~engine_name:own;
        f ~clock ~config ~worker ~accounts ~own ~serve;
        switch_off ()))

let test_inspection_follows_the_running_owner () =
  with_accounts (fun ~clock:_ ~config ~worker:_ ~accounts ~own ~serve ->
    let member = Lane_addon_visibility.reader_of_request
        { Auth_gate.principal = Authz_types.Principal.Human accounts.worker_user_id;
          binding = Auth_gate.Session (Authz_browser_session.Cookie.session_id accounts.worker_session);
          pat_binding = Authz_types.Pat_binding.Not_pat; role = Masc_domain.Worker;
          narrowing = Auth.Unnarrowed } in
    let declaration () =
      let manager = Lane_addon_instance.manager config in
      match manager.configuration_status with
      | None -> fail "missing configuration"
      | Some reading ->
          match List.find_opt (fun (d : Lane_addon_config.declaration) -> String.equal d.id "quiz")
              reading.snapshot.declarations with
          | Some d -> d | None -> fail "missing installation"
    in
    let inspected d = Option.map fst (Lane_addon_snapshot.current_output ~config ~reader:member d) in
    serve (One_keeper own);
    let mine = declaration () in
    let id = match live_instance config with Some id -> id | None -> fail "expected a ready worker" in
    check (option string) "the account can read the output of its own Keeper's worker"
      (Some id) (inspected mine);
    serve The_operator;
    check (option string) "the replacement cannot lend a page to the old settings" None (inspected mine);
    check (option string) "the same account cannot inspect the operator's worker"
      None (inspected (declaration ())))

let automated id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Automated_actor; display_name = None }

let starts ~clock ~config ~worker ~now ~scheduled_by schedule_id =
  ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~scheduled_by ~schedule_id config);
  ignore (start_and_accept ~clock ~config ~worker ~now schedule_id)

let is_refused ~config ~worker ~now ~scheduled_by schedule_id =
  let ran = List.length !(worker.calls) in
  ignore (create_schedule ~recurrence:Schedule_domain.One_shot ~scheduled_by ~schedule_id config);
  ignore (failure_of (dispatch_of (tick config ~now) schedule_id));
  check int (schedule_id ^ " reached no worker") ran (List.length !(worker.calls))

let test_an_act_on_a_keepers_installation_is_judged_as_its_scheduler () =
  with_accounts (fun ~clock ~config ~worker ~accounts ~own ~serve ->
    let member = Masc_test_rbac_fixture.worker_actor accounts in
    let administrator = { operator with id = Masc_test_rbac_fixture.admin_actor accounts } in
    serve (One_keeper "mailer");
    starts ~clock ~config ~worker ~now:201. ~scheduled_by:(automated "planner") "another-operator-keeper";
    starts ~clock ~config ~worker ~now:204. ~scheduled_by:administrator "the-operator";
    is_refused ~config ~worker ~now:207. ~scheduled_by:(automated member) "a-member";
    serve (One_keeper own);
    starts ~clock ~config ~worker ~now:210. ~scheduled_by:(automated member) "its-owner";
    is_refused ~config ~worker ~now:213. ~scheduled_by:administrator "the-operator-on-a-persons")

let test_an_act_on_the_operators_installation_needs_an_administrator_now () =
  with_accounts (fun ~clock ~config ~worker ~accounts ~own:_ ~serve ->
    let member = Masc_test_rbac_fixture.worker_actor accounts in
    let administrator = Masc_test_rbac_fixture.admin_actor accounts in
    serve The_operator;
    starts ~clock ~config ~worker ~now:201. ~scheduled_by:{ operator with id = administrator } "the-operator";
    starts ~clock ~config ~worker ~now:204. ~scheduled_by:(automated administrator) "the-operators-client";
    is_refused ~config ~worker ~now:207. ~scheduled_by:(automated "planner") "a-keeper";
    is_refused ~config ~worker ~now:208. ~scheduled_by:{ operator with id = member } "no-longer-an-administrator")

(* Authority can change between occurrences without anyone editing the schedule.
   Granting it must not replay the occurrence that already ended. *)
let test_only_the_next_occurrence_uses_a_new_grant () =
  with_accounts (fun ~clock ~config ~worker ~accounts ~own:_ ~serve ->
    let member = Masc_test_rbac_fixture.worker_actor accounts in
    let scheduled_by = { operator with id = member; display_name = Some "Planner" } in
    let schedule_id = "new-grant" in
    serve The_operator;
    let request = create_schedule ~scheduled_by ~schedule_id config in
    let first = current_request config schedule_id in
    let error = failure_of (dispatch_of (tick config ~now:201.) schedule_id) in
    check bool "the refusal identifies the scheduler by account" true
      (String.starts_with ~prefix:("lane_act scheduler_not_allowed: " ^ member ^ " ") error);
    (match Schedule_store.last_wake_for_schedule_instance (Schedule_store.read_state config)
             ~schedule_instance_id:request.schedule_instance_id ~schedule_id with
     | None -> fail "the failed occurrence has no rejection receipt"
     | Some wake ->
       check bool "the first occurrence failed" true (wake.status = Schedule_domain.Wake_failed);
       check bool "only this occurrence ended" true
         (wake.settlement_kind = Some Schedule_domain.Occurrence_rejected);
       check (option string) "the refusal is kept on the occurrence" (Some error) wake.error);
    check (list string) "the first occurrence reached no worker" [] !(worker.calls);
    let next = stored config schedule_id in
    check bool "the schedule survives" true (next.status = Schedule_domain.Scheduled);
    check (float 0.001) "the next interval is still scheduled" 260. next.due_at;
    let second = current_request config schedule_id in
    check bool "the occurrence changed" false (String.equal first second);
    (match Masc_test_rbac_fixture.grant_worker_admin accounts with
     | Ok _ -> ()
     | Error _ -> fail "could not grant the scheduler the administrator role");
    check int "the rejected occurrence is not retried" 0
      (List.length (tick config ~now:259.).dispatches);
    let _, started = start_and_accept ~clock ~config ~worker ~now:261. schedule_id in
    check string "only the next occurrence started" second started;
    check (list string) "the worker ran just once" [ second ] !(worker.calls))

let test_a_keeper_schedule_stops_when_the_quiz_gains_record_grants () =
  with_accounts (fun ~clock ~config ~worker ~accounts ~own:_ ~serve ->
    let old_schedule = "keeper-before-record-grants" in
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot
      ~scheduled_by:(automated "planner") ~schedule_id:old_schedule config);
    serve Record_grants;
    let ran = List.length !(worker.calls) in
    let failure = failure_of (dispatch_of (tick config ~now:201.) old_schedule) in
    let prefix = "lane_act scheduler_not_allowed:" in
    check bool "the existing schedule is refused by scheduler authority" true
      (String.starts_with ~prefix failure);
    check int "the old schedule reached no worker" ran (List.length !(worker.calls));
    let administrator = { operator with id = Masc_test_rbac_fixture.admin_actor accounts } in
    starts ~clock ~config ~worker ~now:204. ~scheduled_by:administrator "operator-replacement")

(* That nobody can tell who may act refuses nobody. *)
let test_an_act_waits_while_the_accounts_cannot_be_read () =
  with_accounts (fun ~clock ~config ~worker ~accounts ~own:_ ~serve ->
    serve The_operator;
    ignore (create_schedule ~recurrence:Schedule_domain.One_shot
        ~scheduled_by:{ operator with id = Masc_test_rbac_fixture.admin_actor accounts }
        ~schedule_id:"the-operator" config);
    ignore (Masc_test_rbac_fixture.with_unreadable_zone (fun () -> tick config ~now:201.));
    check string "it stays due" "due" (status config "the-operator");
    ignore (start_and_accept ~clock ~config ~worker ~now:216. "the-operator");
    check string "it is done once they can" "succeeded" (status config "the-operator"))

(* A schedule outlives the account of who made it. *)
let test_an_act_of_a_stopped_account_is_refused () =
  with_accounts (fun ~clock ~config ~worker ~accounts ~own ~serve ->
    let member = Masc_test_rbac_fixture.worker_actor accounts in
    serve (One_keeper own);
    ignore (create_schedule ~scheduled_by:(automated member) ~schedule_id:"its-owner" config);
    let _, ran = start_and_accept ~clock ~config ~worker ~now:201. "its-owner" in
    let stopped =
      match Authz_principal_event.to_body
              (Authz_principal_event.Disabled { user_id = accounts.worker_user_id }) with
      | Ok body -> body
      | Error _ -> fail "the record of the stop did not encode" in
    (match Authz_zone.commit accounts.zone
             { Authz_zone.author = Authz_records.Author.Authenticated
                 (Authz_types.Principal.Human accounts.admin_user_id)
             ; kind = Authz_record.Kind.Principal; body = stopped } with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error error -> fail (Authz_zone.error_detail error));
    let error = failure_of (dispatch_of (tick config ~now:261.) "its-owner") in
    check bool ("the refusal is about who scheduled it: " ^ error) true
      (String.starts_with ~prefix:("lane_act scheduler_not_allowed: " ^ member ^ " ") error);
    check (list string) "only the occurrence before the stop ran" [ ran ] !(worker.calls))

let test_an_act_its_maker_may_not_ask_for_is_not_scheduled () =
  with_accounts (fun ~clock:_ ~config ~worker:_ ~accounts ~own:_ ~serve ->
    let administrator = Masc_test_rbac_fixture.admin_actor accounts in
    (* Its scope is [All], which does not name the operator's Keepers. *)
    let token =
      let trusted = match Authz_zone.read accounts.zone with
        | Ok trusted -> trusted | Error _ -> fail "the accounts cannot be read" in
      match Authz_pat.authenticate trusted ~now_ms:(accounts.now_ms ()) accounts.admin_pat with
      | Error _ -> fail "the token was refused"
      | Ok { Authz_pat.user_id; pat_id; pat_scope } ->
        Keeper_access.Caller
          { Auth_gate.principal = Authz_types.Principal.Human user_id; binding = Auth_gate.Pat pat_id
          ; pat_binding = Authz_types.Pat_binding.Pat pat_scope; role = Masc_domain.Admin
          ; narrowing = Auth.Unnarrowed } in
    serve The_operator;
    let made ~caller ~keeper_caller schedule_id =
      Tool_result.is_success
        (schedule_tool ~keeper_caller config ~caller ~name:"masc_schedule_lane_act_create" ~schedule_id
           [ "due_at_unix", `Float 4_102_444_800. ]) in
    check bool "an administrator" true
      (made ~caller:(Tool_schedule.Operator_caller administrator)
         ~keeper_caller:(Keeper_access.caller_of_person administrator) "by-administrator");
    check bool "a Keeper's turn" false
      (made ~caller:(Tool_schedule.Named_caller "planner")
         ~keeper_caller:(Keeper_access.caller_of_keeper_turn "planner") "by-keeper");
    check bool "an administrator's token that may not act for the operator" false
      (made ~caller:(Tool_schedule.Named_caller administrator) ~keeper_caller:token "by-token"))

(* The row keeps its scheduler, so the act would run as them. *)
let test_a_change_is_refused_for_a_scheduler_who_may_not_act () =
  with_accounts (fun ~clock:_ ~config ~worker:_ ~accounts ~own:_ ~serve ->
    let administrator = Masc_test_rbac_fixture.admin_actor accounts in
    let changed schedule_id =
      Tool_result.is_success
        (schedule_tool ~keeper_caller:(Keeper_access.caller_of_person administrator) config
           ~caller:(Tool_schedule.Operator_caller administrator) ~name:"masc_schedule_lane_act_update"
           ~schedule_id []) in
    let make ~scheduled_by schedule_id =
      ignore (create_schedule ~installation_id:"elsewhere" ~scheduled_by ~schedule_id config) in
    make ~scheduled_by:(automated "planner") "by-keeper";
    make ~scheduled_by:{ operator with id = administrator } "by-administrator";
    serve The_operator;
    check bool "a Keeper's schedule" false (changed "by-keeper");
    check bool "an administrator's schedule" true (changed "by-administrator");
    let acts_on schedule_id =
      text "installation_id"
        (member "body" (Schedule_domain.payload_to_yojson (stored config schedule_id).payload)) in
    check (pair string string) "only the taken change is stored" ("elsewhere", "quiz")
      (acts_on "by-keeper", acts_on "by-administrator"))

let () =
  run "Lane_addon_scheduled_act"
    [ ( "masc.lane_act",
        [ test_case "an occurrence succeeds once its action started" `Quick
            test_an_occurrence_succeeds_once_its_action_started
        ; test_case "an occurrence waits behind a busy worker" `Quick
            test_an_occurrence_waits_behind_a_busy_worker
        ; test_case "an act waits for the worker that replaces its own" `Quick
            test_an_act_waits_for_the_worker_that_replaces_its_own
        ; test_case "a started act is not started by the next worker" `Quick
            test_a_started_act_is_not_started_by_the_next_worker
        ; test_case "an act taken back while it waits is not started" `Quick
            test_an_act_taken_back_while_it_waits_is_not_started
        ; test_case "an unreadable schedule parks the queue until a successful tick" `Quick
            (test_schedule_read_failure ~retire:false)
        ; test_case "stopping settles scheduled actions still awaiting a ledger read" `Quick
            (test_schedule_read_failure ~retire:true)
        ; test_case "an act that started in time does not expire" `Quick
            test_an_act_that_started_in_time_does_not_expire
        ; test_case "a change after the start does not start the act again" `Quick
            test_a_change_after_the_start_does_not_start_the_act_again
        ; test_case "a change while the act waits replaces it" `Quick
            test_a_change_while_the_act_waits_replaces_it
        ; test_case "an act does not start while the ledger is held" `Quick
            test_an_act_does_not_start_while_the_ledger_is_held
        ; test_case "a hand-over whose save failed is made again" `Quick
            test_a_hand_over_whose_save_failed_is_made_again
        ; test_case "turning the installation off ends the act that waited" `Quick
            test_turning_the_installation_off_ends_the_act_that_waited
        ; test_case "an act that cannot start ends with the reason" `Quick
            test_an_act_that_cannot_start_ends_with_the_reason
        ; test_case "an act waits while nothing can take it" `Quick
            test_an_act_waits_while_nothing_can_take_it
        ; test_case "a start accepted twice names one receipt" `Quick
            test_a_start_accepted_twice_names_one_receipt
        ; test_case "a list of schedules does not wait for a pass" `Quick
            test_a_list_of_schedules_does_not_wait_for_a_pass
        ; test_case "removing a Keeper cancels the Lane actions it scheduled" `Quick
            test_removing_a_keeper_cancels_the_lane_actions_it_scheduled
        ; test_case "a Keeper schedule stops when its quiz gains record grants" `Quick
            test_a_keeper_schedule_stops_when_the_quiz_gains_record_grants
        ; test_case "an act on a Keeper's installation is judged as its scheduler" `Quick
            test_an_act_on_a_keepers_installation_is_judged_as_its_scheduler
        ; test_case "the output behind an installation page follows its running owner" `Quick
            test_inspection_follows_the_running_owner
        ; test_case "an act on the operator's installation needs an administrator now" `Quick
            test_an_act_on_the_operators_installation_needs_an_administrator_now
        ; test_case "only the next occurrence uses a new grant" `Quick
            test_only_the_next_occurrence_uses_a_new_grant
        ; test_case "an act waits while the accounts cannot be read" `Quick
            test_an_act_waits_while_the_accounts_cannot_be_read
        ; test_case "an act of a stopped account is refused" `Quick
            test_an_act_of_a_stopped_account_is_refused
        ; test_case "an act its maker may not ask for is not scheduled" `Quick
            test_an_act_its_maker_may_not_ask_for_is_not_scheduled
        ; test_case "a change is refused for a scheduler who may not act" `Quick
            test_a_change_is_refused_for_a_scheduler_who_may_not_act ] ) ]
