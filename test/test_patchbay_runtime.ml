(** Stage 2 live runtime unit tests for [Masc.Patchbay_runtime]. *)

module Patchbay_runtime = Masc.Patchbay_runtime
module Cable_wakes = Masc.Graphql_patchbay_cable_wakes
module Queued_wakes = Masc.Graphql_patchbay_queued_wakes
module Schedule_payload_projection = Masc.Schedule_payload_projection
module Workspace = Masc.Workspace

let temp_dir () =
  let dir = Filename.temp_file "test_patchbay_runtime_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_raw path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_raw path =
  In_channel.with_open_bin path In_channel.input_all

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      let config_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path
      in
      f ~env ~base_path ~config_root ~config)

let with_workspace f =
  with_workspace_env (fun ~env:_ ~base_path ~config_root ~config -> f ~base_path ~config_root ~config)

let json_member key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with Some v -> v | None -> `Null)
  | other ->
      Alcotest.failf "expected JSON object for %S, got %s" key
        (Yojson.Safe.to_string other)

let json_string = function
  | `String s -> s
  | other ->
      Alcotest.failf "expected JSON string, got %s"
        (Yojson.Safe.to_string other)

let json_list = function
  | `List items -> items
  | other ->
      Alcotest.failf "expected JSON list, got %s" (Yojson.Safe.to_string other)

(* A submission as a backlog commit reports it to the Task observer. *)
let submitted_move ?notes ?duration_ms ~agent_name ~task_id () =
  let started_at = "2026-12-08T00:00:00Z" in
  Workspace_hooks.Task_moved
    {
      task_id;
      agent_name;
      action = Masc_domain.Submit_for_verification;
      from_status = Masc_domain.InProgress { assignee = agent_name; started_at };
      to_status =
        Masc_domain.AwaitingVerification
          {
            assignee = agent_name;
            started_at;
            submitted_at = started_at;
            verification_id = "ver-" ^ task_id;
          };
      notes;
      reason = None;
      handoff = None;
      duration_ms;
      authority = None;
    }

let publish_committed_move config observation () =
  let backlog = Workspace_backlog.read_backlog config in
  let committed, after_primary_commit = Workspace_task_observation.stage_source config backlog observation in
  ignore (Result.get_ok (Workspace_backlog.write_backlog_result ?after_primary_commit config committed));
  Workspace_hooks.prepare_task_observation config observation ()

let read_schedules config =
  match Schedule_store.read_state_result config with
  | Ok st -> st.schedules
  | Error err ->
      Alcotest.failf "Schedule_store.read_state_result failed: %s"
        (Schedule_store.read_error_to_string err)

module Keepalive = Env_config_keeper.KeeperKeepalive
module Signal = Masc.Keeper_keepalive_signal

(* Sets the tick length for [f] and puts the default back, so a later test
   reads the runtime.toml again. *)
let with_turn_tick tick f =
  let param = Masc.Runtime_settings.keeper_turn_tick_sec in
  Fun.protect
    ~finally:(fun () -> Runtime_params.clear param)
    (fun () ->
       (match Runtime_params.set param tick with
        | Ok () -> ()
        | Error detail -> Alcotest.failf "the turn tick was refused: %s" detail);
       f ())
;;

let test_turn_tick_boundary_and_carry_path () =
  (* An at_tick wake is due at the receiving Keeper's next tick boundary on
     the tick the setting names, and at once when the tick is off. *)
  with_turn_tick (Keepalive.Every 60.0) (fun () ->
      let boundary = Signal.next_turn_tick ~now:601.5 ~keeper_name:"beta" in
      Alcotest.(check bool) "sixty second tick: the boundary is after now"
        true (boundary > 601.5);
      Alcotest.(check bool) "sixty second tick: the boundary is within sixty seconds"
        true (boundary <= 661.5);
      let offset = Signal.stagger_offset_sec ~keeper_name:"beta" ~tick_interval_sec:60.0 in
      Alcotest.(check (float 0.001))
        "sixty second tick: the boundary is a whole number of ticks past the offset"
        0.0 (Float.rem (boundary -. offset) 60.0));
  with_turn_tick Keepalive.Off (fun () ->
      Alcotest.(check (float 0.001)) "no tick: the wake is due now" 601.5
        (Signal.next_turn_tick ~now:601.5 ~keeper_name:"beta"));
  (match
     Patchbay_runtime.carry_file_path ~config_root:"/tmp/cfg"
       ~keeper_name:"../escape"
   with
  | Error _ -> ()
  | Ok p -> Alcotest.failf "expected traversal rejection, got %s" p);
  match
    Patchbay_runtime.carry_file_path ~config_root:"/tmp/cfg"
      ~keeper_name:"alpha"
  with
  | Ok p ->
      Alcotest.(check string)
        "valid carry path" "/tmp/cfg/patchbay-carry/alpha.json" p
  | Error err -> Alcotest.fail err

let test_emit_trigger_wake_modes_and_persistence () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let patch_path = Filename.concat (Filename.concat config_root "patches") "wakes.toml" in
  write_raw patch_path
    "[patch]\nname = \"Wake Modes\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-now\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-tick\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:beta.in.inbox\"\nwake = \"at_tick\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-carry\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:gamma.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let now = 1_700_000_050.0 in
  let env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ev-wake-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-42";
      fact = Patchbay_signal.Task_submitted;
      refs =
        [
          {
            Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
            id = "task-42";
            revision_digest = "rev-1";
          };
        ];
      actor = Some "submitter";
    }
  in
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  let refuses = function
    | Error { Patchbay_runtime.refusal = State_malformed; _ } -> ()
    | Error err -> Alcotest.fail (Patchbay_runtime.emit_error_to_string err)
    | Ok _ -> Alcotest.fail "invalid times cannot be checkpointed" in
  List.iter (fun now -> refuses (Patchbay_runtime.emit_trigger ~config ~now env))
    [Float.infinity; -1.; 1_700_000_000_000.];
  Runtime_account_access.For_testing.with_published (Host_tool {base_path}) (fun () ->
    let private_input = { env with event_id = "webhook:" ^ String.make 64 'a' } in
    List.iter (fun now -> refuses (Patchbay_runtime.emit_trigger ~config ~now private_input))
      [Float.infinity; -1.; 1_700_000_000_000.]);
  Alcotest.(check bool) "a failed plan leaves no corrupt checkpoint" false (Sys.file_exists state_path);
  Alcotest.(check int) "a failed plan cannot schedule a Keeper" 0 (List.length (read_schedules config));
  let effects =
    match Patchbay_runtime.emit_trigger ~config ~now env with
    | Ok effs -> effs
    | Error err ->
        Alcotest.failf "emit_trigger failed: %s"
          (Patchbay_runtime.emit_error_to_string err)
  in
  Alcotest.(check int) "3 Wake_keeper effects dispatched" 3 (List.length effects);
  (* Durable patchbay-state.json exists and records cable_last_activity with now_unix. *)
  Alcotest.(check bool) "state file created" true (Sys.file_exists state_path);
  let before = read_raw state_path in
  List.iter (fun now ->
      let pending = Patchbay_runtime.prepare_turn_closure ~now ~keeper_name:"alpha" ~started:None in
      refuses (Patchbay_runtime.admit_turn_closure ~config pending))
    [Float.nan; -1.; 1_700_000_000_000.];
  Alcotest.(check string) "an invalid deferred source preserves the checkpoint" before (read_raw state_path);
  let persisted =
    match Patchbay_engine.state_of_yojson (Yojson.Safe.from_string (read_raw state_path)) with
    | Ok st -> st
    | Error err -> Alcotest.failf "state_of_yojson failed: %s" err
  in
  (match
     Patchbay_engine.cable_last_activity persisted ~patch_id:"wakes"
       ~cable_id:"c-now"
   with
  | Some (subj, _digest, Some fired_at) ->
      Alcotest.(check string) "activity subject" "task-42" subj;
      Alcotest.(check (float 0.001)) "activity fired_at" now fired_at
  | Some (_, _, None) -> Alcotest.fail "expected Some fired_at"
  | None -> Alcotest.fail "expected cable_last_activity for c-now");
  (* Only Wake_now and Wake_at_tick create durable schedules (Wake_carry does not). *)
  let schedules = read_schedules config in
  Alcotest.(check int) "2 schedules created (no schedule for Wake_carry)" 2
    (List.length schedules);
  let due_times =
    List.map (fun (r : Schedule_domain.schedule_request) -> r.due_at) schedules
    |> List.sort Float.compare
  in
  let expected_tick = Signal.next_turn_tick ~now ~keeper_name:"beta" in
  (* The shipped tick is 300 seconds, so the wake is within one tick. *)
  Alcotest.(check bool) "the at_tick wake is after now" true (expected_tick > now);
  (match Runtime_params.get Masc.Runtime_settings.keeper_turn_tick_sec with
   | Keepalive.Every seconds ->
       Alcotest.(check bool) "the at_tick wake is within one tick" true
         (expected_tick <= now +. seconds)
   | Keepalive.Off -> Alcotest.fail "the shipped tick is 300 seconds, not off");
  Alcotest.(check (list (float 0.001)))
    "Wake_now = now, Wake_at_tick = the Keeper's next tick boundary"
    [ now; expected_tick ] due_times;
  List.iter
    (fun (r : Schedule_domain.schedule_request) ->
      Alcotest.(check bool)
        "source is System_request" true
        (r.source = Schedule_domain.System_request);
      Alcotest.(check bool)
        "recurrence is One_shot" true
        (r.recurrence = Schedule_domain.One_shot))
    schedules;
  (* Wake_carry wrote durable receipt under patchbay-carry/gamma.json. *)
  let carry_path =
    match Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"gamma" with
    | Ok p -> p
    | Error err -> Alcotest.fail err
  in
  Alcotest.(check bool) "carry file created" true (Sys.file_exists carry_path);
  let carry_doc = Yojson.Safe.from_string (read_raw carry_path) in
  let items = json_list (json_member "items" carry_doc) in
  Alcotest.(check int) "1 carry item persisted" 1 (List.length items);
  Alcotest.(check string)
    "carry item cable_id" "c-carry"
    (json_string (json_member "cable_id" (List.hd items)));
  (* Each wake is read back by the patch and cable that asked for it. The carry
     cable and a cable of the same id in another patch have none. *)
  let ledger =
    match Schedule_store.read_state_result config with
    | Ok st -> st
    | Error err -> Alcotest.fail (Schedule_store.read_error_to_string err)
  in
  let keepers_of ~patch_id ~cable_id =
    let read =
      Cable_wakes.wakes_of_state ~readable:(fun _ -> true) ledger ~patch_id ~cable_id ~limit:10
    in
    (read.total, List.map (fun (w : Cable_wakes.wake) -> w.keeper_name) read.newest)
  in
  Alcotest.(check (pair int (list (option string))))
    "c-now woke alpha" (1, [ Some "alpha" ])
    (keepers_of ~patch_id:"wakes" ~cable_id:"c-now");
  Alcotest.(check (pair int (list (option string))))
    "c-tick asked for beta at its tick" (1, [ Some "beta" ])
    (keepers_of ~patch_id:"wakes" ~cable_id:"c-tick");
  Alcotest.(check (pair int (list (option string))))
    "carry writes no schedule" (0, [])
    (keepers_of ~patch_id:"wakes" ~cable_id:"c-carry");
  Alcotest.(check (pair int (list (option string))))
    "another patch's cable of the same id" (0, [])
    (keepers_of ~patch_id:"other" ~cable_id:"c-now")

(* A cable's wakes come newest first, at most [limit] of them, and the total
   counts every one. *)
let test_cable_wakes_newest_first () =
  let actor id : Schedule_domain.actor =
    { id; kind = Schedule_domain.System; display_name = None }
  in
  let request ~schedule_id ~requester ~requested_at =
    let payload =
      `Assoc
        [ ("kind", `String Schedule_supported_kinds.keeper_wake)
        ; ( "body"
          , `Assoc
              [ ("keeper_name", `String "alpha")
              ; ("title", `String "Task task-1")
              ; ("message", `String "Task task-1 was submitted.")
              ] )
        ]
    in
    match
      Schedule_domain.create_request ~schedule_id ~requested_by:(actor requester)
        ~scheduled_by:(actor requester) ~requested_at ~due_at:requested_at
        ~payload ~source:Schedule_domain.System_request ()
    with
    | Ok r -> r
    | Error err -> Alcotest.failf "request %s: %s" schedule_id err
  in
  let mine = Patchbay_runtime.wake_requester_id ~patch_id:"p" ~cable_id:"c" in
  let first = request ~schedule_id:"s-first" ~requester:mine ~requested_at:1_700_000_100.0 in
  let ledger : Schedule_store.state =
    { version = 1
    ; updated_at = 0.0
    ; schedules =
        [ first
        ; { (request ~schedule_id:"s-last" ~requester:mine
               ~requested_at:1_700_000_300.0)
            with
            status = Schedule_domain.Succeeded
          }
        ; request ~schedule_id:"s-tie" ~requester:mine ~requested_at:1_700_000_100.0
        ; request ~schedule_id:"s-other-cable"
            ~requester:(Patchbay_runtime.wake_requester_id ~patch_id:"p" ~cable_id:"c2")
            ~requested_at:1_700_000_400.0
        ]
    ; wakes = []
    }
  in
  let ids (read : Cable_wakes.wakes) =
    List.map (fun (w : Cable_wakes.wake) -> w.schedule_id) read.newest
  in
  let all = Cable_wakes.wakes_of_state ~readable:(fun _ -> true) ledger ~patch_id:"p" ~cable_id:"c" ~limit:10 in
  Alcotest.(check (list string)) "newest first, a tie by id"
    [ "s-last"; "s-first"; "s-tie" ] (ids all);
  Alcotest.(check int) "total" 3 all.total;
  Alcotest.(check bool) "the newest one's status" true
    (List.map (fun (w : Cable_wakes.wake) -> w.status) all.newest
     = Schedule_domain.[ Succeeded; Scheduled; Scheduled ]);
  let two = Cable_wakes.wakes_of_state ~readable:(fun _ -> true) ledger ~patch_id:"p" ~cable_id:"c" ~limit:2 in
  Alcotest.(check (list string)) "at most limit" [ "s-last"; "s-first" ] (ids two);
  Alcotest.(check int) "total counts every one" 3 two.total

(* A cable's wake is listed while the Keeper it names still holds it in its
   queue. A succeeded schedule says the wake was handed over, not that a turn
   read it. *)
let test_scheduled_cable_wakes () =
  let module R = Masc.Schedule_dispatch_receipt in
  let actor : Schedule_domain.actor =
    { id = Patchbay_runtime.wake_requester_id ~patch_id:"p" ~cable_id:"spoof"
    ; kind = Human_operator; display_name = None }
  in
  let payload =
    `Assoc [ "kind", `String Schedule_supported_kinds.keeper_wake
           ; "body", `Assoc [ "keeper_name", `String "alpha"; "message", `String "prepare"
                            ; "delivery", `String "patchbay" ] ]
  in
  let request =
    Schedule_domain.create_request ~schedule_id:"radio.am" ~requested_by:actor
      ~scheduled_by:actor ~requested_at:100. ~due_at:400. ~payload
      ~recurrence:(Interval { interval_sec = 100 }) ~source:Operator_request ()
    |> Result.get_ok
  in
  let schedule_id = request.schedule_id and schedule_instance_id = request.schedule_instance_id in
  let payload_digest = Schedule_domain.payload_digest request.payload in
  let occurrence due_at =
    Schedule_occurrence_id.make ~schedule_instance_id ~schedule_id ~due_at ~payload_digest
    |> Schedule_occurrence_id.to_string
  in
  let cable ref_cable_id : Patchbay_engine.cable_ref = { ref_patch_id = "p"; ref_cable_id } in
  let route due_at primary : Patchbay_engine.schedule_wake =
    { primary_cable = cable primary; other_cables = [cable "shared"]
    ; active_cables = [cable "shared"]; wake_at = due_at }
  in
  let accepted ?(keeper_name = "alpha") due_at primary : Schedule_domain.wake_record =
    let post_id = occurrence due_at in
    let patchbay_route = route due_at primary in
    let detail =
      R.dispatch_receipt_to_yojson
        (Keeper_wake_enqueued
           { keeper_name; schedule_id; schedule_instance_id; post_id; stimulus_id = Some post_id
           ; queue = R.keeper_event_queue_label; stimulus = "schedule_due"; urgency = "normal"
           ; reaction_ledger_status = Some Keeper_wake_reaction_ledger_recorded
           ; result_delivery_policy = Keeper_wake_result_delivery_none
           ; occurrence_status = Keeper_wake_awaiting_ack
           ; activation_outcome = Keeper_wake_activation_signaled
           ; patchbay_route = Some patchbay_route })
    in
    { schedule_id; schedule_instance_id; payload_digest; due_at; started_at = due_at
    ; finished_at = Some (due_at +. 1.); detail = Some detail; error = None
    ; attempt_identity = Identified (Schedule_domain.fresh_wake_attempt_id ())
    ; status = Wake_succeeded; settlement_kind = Some Accepted }
  in
  let state : Schedule_store.state =
    { version = 1; updated_at = 302.; schedules = [request]
    ; wakes =
        [ { (accepted 300. "failed") with status = Wake_failed; settlement_kind = Some Retryable_failure }
        ; accepted 300. "current"; accepted 200. "old"
        ; accepted ~keeper_name:"beta" 300. "wrong-owner"
        ; { (accepted 300. "wrong-instance") with schedule_instance_id = "other" }
        ; { (accepted 300. "wrong-occurrence") with due_at = 200. }
        ] }
  in
  let readable _ = false in
  let hidden_history = Cable_wakes.wakes_of_state ~readable state ~patch_id:"p" ~cable_id:"current" ~limit:10 in
  Alcotest.(check int) "private schedules do not contribute to the total" 0 hidden_history.total;
  let hidden_queue = Queued_wakes.queued_of_state ~readable ~cables:["p", "current"]
      ~read_queue:(fun _ -> Alcotest.fail "read an inaccessible Keeper queue") state in
  Alcotest.(check bool) "no inaccessible queue or diagnosis"
    true (hidden_queue.queued = [] && hidden_queue.unread_queues = []);
  let history cable_id =
    let wakes = Cable_wakes.wakes_of_state ~readable:(fun _ -> true) state ~patch_id:"p" ~cable_id ~limit:10 in
    List.map (fun (row : Cable_wakes.wake) ->
      Alcotest.(check bool) "accepted wake" true (row.status = Succeeded);
      row.schedule_id, row.requested_at, row.due_at) wakes.newest
  in
  let excluded = ["spoof"; "failed"; "wrong-instance"; "wrong-owner"; "wrong-occurrence"] in
  let rows = Alcotest.(list (triple string (float 0.001) (float 0.001))) in
  List.iter (fun id -> Alcotest.check rows id [] (history id)) excluded;
  List.iter (fun (id, due) -> Alcotest.check rows id [schedule_id, due, due] (history id))
    ["old", 200.; "current", 300.; "shared", 300.];
  let queued ?(ledger = state) due_at =
    let occurrence_id = occurrence due_at in
    let pending : Keeper_event_queue.stimulus =
      { post_id = occurrence_id; urgency = Normal; arrived_at = 303.
      ; payload = Schedule_due
          { occurrence_id; schedule_instance_id; schedule_id; due_at; payload_digest
          ; title = None; message = "prepare"; result_delivery = None; patchbay = None } }
    in
    let read_queue keeper =
      Alcotest.(check string) "only the original Keeper" "alpha" keeper;
      Ok (Keeper_event_queue.enqueue Keeper_event_queue.empty pending)
    in
    let cables = List.map (fun id -> "p", id) ("old" :: "current" :: "shared" :: excluded) in
    let result = Queued_wakes.queued_of_state ~readable:(fun _ -> true) ~cables ~read_queue ledger in
    List.map (fun (row : Queued_wakes.queued_wake) -> row.cable_id) result.queued
    |> List.sort String.compare
  in
  Alcotest.(check (list string)) "only queued occurrence's cables" ["current"; "shared"] (queued 300.);
  Alcotest.(check (list string)) "unrouted occurrence of the same instance" [] (queued 400.);
  let edited = {request with schedule_instance_id = "edited"; prior_instance_ids = [schedule_instance_id]} in
  Alcotest.(check (list string)) "a content edit retains the previous pending occurrence"
    ["current"; "shared"] (queued ~ledger:{state with schedules = [edited]} 300.);
  (* Replacing an old system definition can keep its requester while
     removing its routing receipt. Only a real prior dispatch names cables. *)
  let rerouted keeper_name =
    let payload = Schedule_domain.payload_of_yojson
        (`Assoc ["kind", `String Schedule_supported_kinds.keeper_wake;
                 "body", `Assoc ["keeper_name", `String keeper_name; "message", `String "now direct"]])
      |> Result.get_ok in
    { edited with payload; requested_by = {actor with kind=System};
      source=System_request; edited_at=Some 350. } in
  let direct = rerouted "alpha" in
  let ledger = {state with schedules=[direct]} in
  Alcotest.(check (list string)) "a new system definition keeps accepted earlier routes"
    ["current"; "shared"] (queued ~ledger 300.);
  let history_count ledger cable_id =
    (Cable_wakes.wakes_of_state ~readable:(fun _ -> true) ledger ~patch_id:"p" ~cable_id ~limit:10).total in
  Alcotest.(check int) "the old requester is no evidence" 0 (history_count ledger "spoof");
  Alcotest.(check int) "the accepted dispatch is evidence" 1 (history_count ledger "current");
  Alcotest.(check (list string)) "the edited request itself has no cable" []
    (Cable_wakes.cable_requester_ids direct);
  Alcotest.(check int) "unreadable prior dispatches have no visible history" 0
    (Cable_wakes.wakes_of_state ~readable:(fun _ -> false) ledger ~patch_id:"p" ~cable_id:"current" ~limit:10).total;
  Alcotest.(check int) "editing the target drops other recipients"
    0 (history_count {state with schedules=[rerouted "beta"]} "current");
  (* The queue persisted before settlement and there is no time to retry. *)
  let expired = {request with status = Expired; expires_at = Some 401.} in
  let pending due_at =
    Masc.Keeper_schedule_input.for_routed_occurrence
      ~patchbay_route:(Some (route due_at "current")) ~request
      ~occurrence_id:(occurrence due_at) ~due_at ~arrived_at:due_at
    |> Result.get_ok |> snd
  in
  let cables = ["p", "current"; "p", "shared"; "p", "spoof"] in
  let waiting ?(visible = true) ledger queue =
    let read_queue keeper =
      if not visible then Alcotest.fail "read a hidden Keeper queue";
      Alcotest.(check string) "only the recipient" "alpha" keeper;
      Ok queue
    in
    let result = Queued_wakes.queued_of_state ~readable:(fun _ -> visible) ~cables ~read_queue ledger in
    List.map (fun (row : Queued_wakes.queued_wake) -> row.cable_id) result.queued
    |> List.sort String.compare
  in
  List.iter (fun settlement ->
    let attempt = { (accepted 400. "spoof") with status = Wake_failed;
      settlement_kind = Some settlement; detail = None } in
    let ledger = { state with schedules = [expired]; wakes = [attempt]; updated_at = 402. } in
    let queue due_at = Keeper_event_queue.enqueue Keeper_event_queue.empty (pending due_at) in
    let check = Alcotest.(check (list string)) in
    check "the pending receipt identifies both cables" ["current"; "shared"] (waiting ledger (queue 400.));
    check "the failed attempt alone is insufficient" [] (waiting ledger Keeper_event_queue.empty);
    check "the queue must prove this occurrence" [] (waiting ledger (queue 300.));
    check "hidden after expiry" [] (waiting ~visible:false ledger (queue 400.));
    check "a cancellation withdraws the wake" []
      (waiting {ledger with schedules = [{expired with status = Cancelled}]} (queue 400.));
    let history = Cable_wakes.wakes_of_state ~readable:(fun _ -> true) ledger
        ~patch_id:"p" ~cable_id:"current" ~limit:10 in
    Alcotest.(check int) "no successful dispatch was recorded" 0 history.total)
    [Schedule_domain.Process_interrupted; Retryable_failure]

let test_queued_wakes_follow_the_keeper_queue () =
  let request ?(kind = Schedule_domain.System) ~schedule_id ~requester ~keeper () =
    let actor : Schedule_domain.actor = { id = requester; kind; display_name = None } in
    let payload =
      `Assoc
        [ ("kind", `String Schedule_supported_kinds.keeper_wake)
        ; ( "body"
          , `Assoc
              [ ("keeper_name", `String keeper)
              ; ("title", `String "Task task-1")
              ; ("message", `String "Task task-1 was submitted.")
              ] )
        ]
    in
    match
      Schedule_domain.create_request ~schedule_id ~requested_by:actor
        ~scheduled_by:actor ~requested_at:1_700_000_000.0
        ~due_at:1_700_000_000.0 ~payload ~source:Schedule_domain.System_request ()
    with
    | Ok r -> { r with status = Schedule_domain.Succeeded }
    | Error err -> Alcotest.failf "request %s: %s" schedule_id err
  in
  let pending ?instance (r : Schedule_domain.schedule_request) ~arrived_at :
      Keeper_event_queue.stimulus =
    let occurrence_id = Printf.sprintf "occurrence-%s-%.0f" r.schedule_id arrived_at in
    { Keeper_event_queue.post_id = occurrence_id
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at
    ; payload =
        Keeper_event_queue.Schedule_due
          { occurrence_id
          ; schedule_instance_id = Option.value instance ~default:r.schedule_instance_id
          ; schedule_id = r.schedule_id
          ; due_at = r.due_at
          ; payload_digest = "digest"
          ; title = None
          ; message = "a cable's wake"
          ; result_delivery = None
          ; patchbay = None
          }
    }
  in
  let cable c = Patchbay_runtime.wake_requester_id ~patch_id:"p" ~cable_id:c in
  let waiting = request ~schedule_id:"s-waiting" ~requester:(cable "c") ~keeper:"alpha" () in
  let edited = { waiting with schedule_instance_id = "edited"; edited_at = Some 1_700_000_101. } in
  Alcotest.(check (list string)) "an edited definition cannot reuse the old requester" []
    (Cable_wakes.cable_requester_ids edited);
  let longer = request ~schedule_id:"s-longer" ~requester:(cable "c2") ~keeper:"alpha" () in
  let taken = request ~schedule_id:"s-taken" ~requester:(cable "c") ~keeper:"alpha" () in
  let withdrawn =
    { (request ~schedule_id:"s-withdrawn" ~requester:(cable "c") ~keeper:"alpha" ()) with
      status = Schedule_domain.Cancelled
    }
  in
  let unsaved =
    request ~schedule_id:"s-unsaved"
      ~requester:(Patchbay_runtime.wake_requester_id ~patch_id:"gone" ~cable_id:"c")
      ~keeper:"alpha" ()
  in
  let by_person =
    request ~kind:Schedule_domain.Human_operator ~schedule_id:"s-person"
      ~requester:(cable "c") ~keeper:"alpha" ()
  in
  let unread = request ~schedule_id:"s-unread" ~requester:(cable "c") ~keeper:"beta" () in
  let ledger : Schedule_store.state =
    { version = 1
    ; updated_at = 0.0
    ; schedules = [ waiting; edited; longer; taken; withdrawn; unsaved; by_person; unread ]
    ; wakes = []
    }
  in
  let alpha_queue =
    List.fold_left Keeper_event_queue.enqueue Keeper_event_queue.empty
      [ pending waiting ~arrived_at:1_700_000_200.0
      ; pending edited ~arrived_at:1_700_000_050.0
      ; pending longer ~arrived_at:1_700_000_100.0
        (* The same public id under another instance is not [taken]'s wake. *)
      ; pending taken ~instance:"another-instance" ~arrived_at:1_700_000_300.0
      ; pending withdrawn ~arrived_at:1_700_000_400.0
      ; pending unsaved ~arrived_at:1_700_000_500.0
      ; pending by_person ~arrived_at:1_700_000_600.0
      ]
  in
  let asked = ref [] in
  let read_queue keeper =
    asked := keeper :: !asked;
    match keeper with
    | "alpha" -> Ok alpha_queue
    | _ -> Error "the queue file does not decode"
  in
  let reading =
    Queued_wakes.queued_of_state ~readable:(fun _ -> true)
      ~cables:[ ("p", "c"); ("p", "c2") ]
      ~read_queue ledger
  in
  Alcotest.(check (list (pair string (pair string string))))
    "the wakes still in the queue, longest waiting first"
    [ ("s-longer", ("p", "c2")); ("s-waiting", ("p", "c")) ]
    (List.map
       (fun (w : Queued_wakes.queued_wake) -> (w.schedule_id, (w.patch_id, w.cable_id)))
       reading.queued);
  Alcotest.(check (list (pair string (float 0.0))))
    "each names its Keeper and when it entered the queue"
    [ ("alpha", 1_700_000_100.0); ("alpha", 1_700_000_200.0) ]
    (List.map
       (fun (w : Queued_wakes.queued_wake) -> (w.keeper_name, w.queued_at))
       reading.queued);
  Alcotest.(check (list (pair string string)))
    "a queue that cannot be read is said, not counted as empty"
    [ ("beta", "the queue file does not decode") ]
    (List.map
       (fun (u : Queued_wakes.unread_queue) -> (u.unread_keeper, u.detail))
       reading.unread_queues);
  Alcotest.(check (list string))
    "each Keeper's queue is read once" [ "alpha"; "beta" ]
    (List.sort String.compare !asked)

(* Carry: a receipt rides the target Keeper's next turn context and never
   makes a turn or a schedule (stages RFC §7.7). *)

module Audit = Masc.Keeper_transition_audit

let carry_cable ~id ~from ~to_ =
  Printf.sprintf
    "[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
    id from to_

let write_carry_patch ~config_root ~name cables =
  write_raw
    (Filename.concat (Filename.concat config_root "patches") (name ^ ".toml"))
    ("[patch]\nname = \"" ^ name
   ^ "\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n"
    ^ String.concat "\n" cables)

let task_carry_cable =
  carry_cable ~id:"c-carry" ~from:"domain:tasks.out.task_submitted"
    ~to_:"keeper:gamma.in.inbox"

let task_submitted ~event_id ~task_id : Patchbay_signal.trigger_envelope =
  { causes = [];
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key = task_id;
    fact = Patchbay_signal.Task_submitted;
    refs =
      [
        {
          Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
          id = task_id;
          revision_digest = "rev-1";
        };
      ];
    actor = Some "submitter";
  }

let emit ~config ~now envelope =
  match Patchbay_runtime.emit_trigger ~config ~now envelope with
  | Ok (_ : Patchbay_engine.dispatched_effect list) -> ()
  | Error err ->
      Alcotest.failf "emit_trigger failed: %s"
        (Patchbay_runtime.emit_error_to_string err)

(* The line a Keeper reads for a task "submitter" submitted. *)
let task_line task_id =
  Printf.sprintf "- Task %s was submitted for verification by submitter."
    task_id

(* The lines of a carry block, without its heading. *)
let carry_lines = function
  | None -> []
  | Some block -> (
      match String.split_on_char '\n' block with
      | "--- Since your last turn ---" :: lines -> lines
      | _ -> Alcotest.failf "carry block without its heading: %S" block)

let read_carry_items path =
  match Yojson.Safe.from_string (read_raw path) |> json_member "items" with
  | `List items -> items
  | other ->
      Alcotest.failf "expected carry items array, got %s"
        (Yojson.Safe.to_string other)

let carry_path ~config_root keeper_name =
  match Patchbay_runtime.carry_file_path ~config_root ~keeper_name with
  | Ok path -> path
  | Error err -> Alcotest.fail err

(* The cable and event ids of [keeper_name]'s pending receipts, in recorded
   order. The Keeper's text names neither; the receipt keeps both. *)
let pending_receipt_ids ~config_root keeper_name =
  read_carry_items (carry_path ~config_root keeper_name)
  |> List.filter (fun item -> json_member "consumed_at" item = `Null)
  |> List.map (fun item ->
         ( json_string (json_member "cable_id" item),
           json_string (json_member "event_id" item) ))

let check_receipt_ids label expected ids =
  Alcotest.(check (list (pair string string))) label expected ids

(* A receipt as [Patchbay_runtime] writes one, on cable [c-every]. Its source
   is not read for the Keeper's text. *)
let receipt ~event_id ~fact ~subject ~refs ~actor : Yojson.Safe.t =
  `Assoc
    [ ("cable_id", `String "c-every")
    ; ("event_id", `String event_id)
    ; ("source", `String "domain:tasks")
    ; ("subject_key", `String subject)
    ; ("fact", `String fact)
    ; ("revision_digest", `String "rev")
    ; ( "refs"
      , `List
          (List.map
             (fun (kind, id) ->
               `Assoc
                 [ ( "kind"
                   , `String
                       (Patchbay_first_class.payload_ref_kind_to_string kind) )
                 ; ("id", `String id)
                 ; ("revision_digest", `String "rev")
                 ])
             refs) )
    ; ("actor", match actor with Some actor -> `String actor | None -> `Null)
    ; ("recorded_at", `Float 1_700_000_100.0)
    ]

let write_receipts ~config_root keeper_name receipts =
  write_raw
    (carry_path ~config_root keeper_name)
    (Yojson.Safe.to_string
       (`Assoc
          [ ("version", `Int 1)
          ; ("keeper_name", `String keeper_name)
          ; ("items", `List receipts)
          ]))

(* The ref of a turn of [keeper_name]: the Keeper's trace and the turn's
   number, as the turn paths build it. *)
let turn_ref keeper_name =
  Ids.Turn_ref.make ~trace_id:("trace-" ^ keeper_name) ~absolute_turn:1

(* A turn of [keeper_name] starting: what it carries, and its pointer lines. *)
let start ~config keeper_name =
  let started, block =
    Patchbay_runtime.on_keeper_turn_started ~config ~keeper_name
      ~turn:(turn_ref keeper_name)
  in
  (started, carry_lines block)

(* The pointer lines a turn starting now would carry. *)
let pending_lines ~config keeper_name = snd (start ~config keeper_name)

let finish ~config keeper_name outcome started =
  Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name
    ~started:(Some started) ~outcome

let check_lines label expected lines =
  Alcotest.(check (list string)) label expected lines

let schedule_count config = List.length (read_schedules config)

(* Runs [f] with the runtime installed for [config] and an Eio root switch, so
   a finished turn's routing runs, and returns once that routing finished.
   Puts back the Eio context, and the hooks as [install] left them: the
   runtime stays installed for the rest of this executable. *)
let with_installed_runtime ~config f =
  let eio_snap = Eio_context.snapshot_state () in
  let saved_task = ref None in
  let saved_created = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state eio_snap;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_created_fn)
        !saved_created;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_fn);
      saved_created := Some (Atomic.get Workspace_hooks.observe_task_created_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      Eio.Switch.run (fun sw ->
          Eio_context.set_switch sw;
          f ()))

(* Recorded-at times for these tests. *)
let t0 = 1_700_000_100.0

let test_invalid_deadline_holds_only_its_source () =
  let module E = Patchbay_engine in
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  with_turn_tick (Keepalive.Every 60.) @@ fun () ->
  write_carry_patch ~config_root ~name:"stagger"
    [{|[[cables]]
id="reader"
from="domain:tasks.out.task_submitted"
to="keeper:gamma.in.inbox"
wake="at_tick"
|}];
  let add event_id now st =
    E.enqueue_source st ~now ~owner:Owner_in_backlog (task_submitted ~event_id ~task_id:event_id) in
  let original = E.empty_state
      |> add "before-epoch" (-1.)
      |> add "unreachable-tick" Schedule_domain.max_unix_seconds
      |> add "independent" t0 in
  let path = Patchbay_runtime.state_file_path ~config_root in
  write_raw path (E.state_to_yojson original |> Yojson.Safe.to_string);
  let held st =
    let first = Option.get (E.first_ready_source st) in
    let second = Option.get (E.first_ready_source ~deferred:[first.sequence] st) in
    [first; second] in
  let expected = held original in
  let check () =
    let result = Patchbay_runtime.retry_pending_deliveries ~config in
    let after = read_raw path |> Yojson.Safe.from_string |> E.state_of_yojson |> Result.get_ok in
    Alcotest.(check bool) "both exact observations remain in custody" true (held after = expected);
    let deferred = List.map (fun (row:E.pending_source) -> row.sequence) expected in
    Alcotest.(check bool) "the independent source advanced" true
      (Option.is_none (E.first_ready_source ~deferred after));
    let events = read_schedules config |> List.map (fun req ->
        let receipt = Schedule_payload_projection.patchbay_wake_receipt req |> Result.get_ok |> Option.get in
        receipt.event.event_id) in
    Alcotest.(check (list string)) "independent schedule appears once" ["independent"] events;
    match result with
    | Error { Patchbay_runtime.refusal = Routing_inputs_unavailable; _ } -> ()
    | Error error -> Alcotest.fail (Patchbay_runtime.emit_error_to_string error)
    | Ok () -> Alcotest.fail "the held observations must be reported"
  in
  check ();
  check ()

let enqueue_causal_schedule ~base_path ~keeper_name (request : Schedule_domain.schedule_request) =
    let occurrence_id = Schedule_occurrence_id.make ~schedule_instance_id:request.schedule_instance_id
        ~schedule_id:request.schedule_id ~due_at:request.due_at
        ~payload_digest:(Schedule_domain.payload_digest request.payload) |> Schedule_occurrence_id.to_string in
    let stimulus request = Result.get_ok (Masc.Keeper_schedule_input.for_occurrence
        ~request ~occurrence_id ~due_at:request.Schedule_domain.due_at ~arrived_at:t0) |> snd in
    let untrusted = stimulus { request with source = Operator_request } in
    Alcotest.(check bool) "an operator payload has no system cable authority" true
      (Option.bind (Keeper_event_queue.scheduled_wake untrusted) (fun sw -> sw.patchbay) = None);
    match Masc.Keeper_registry_event_queue.enqueue_stimulus_durable_result ~base_path keeper_name (stimulus request) with
    | Masc.Keeper_registry_event_queue.Stimulus_enqueued -> ()
    | Stimulus_already_present -> Alcotest.fail "new occurrence was already admitted"
    | Stimulus_shutdown_reserved _ -> Alcotest.fail "unexpected shutdown reservation"
    | Stimulus_storage_error detail -> Alcotest.fail detail


let test_steer_is_a_property_of_the_selected_output () =
  let module Arrived = Masc.Keeper_arrived_stimuli in
  let module Q = Keeper_event_queue in
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let cable keeper wake =
    Printf.sprintf
      "[[cables]]\nid=%S\nfrom=\"addon:show/live.out.return\"\nto=%S\nwake=%S\n"
      keeper ("keeper:" ^ keeper ^ ".in.inbox") wake
  in
  write_carry_patch ~config_root ~name:"live"
    [cable "host" "steer"; cable "producer" "now"];
  let event = Patchbay_producer.envelope (Addon_output_committed {
    event_id = "cue-1"; run_id = "show"; installation_id = "live";
    parents = None; output_id = "return";
    output_ref = { Patchbay_first_class.kind = Addon_output_ref;
                   id = "show/live:return"; revision_digest = "break-1" } }) in
  emit ~config ~now:t0 event;
  let requests = read_schedules config in
  Alcotest.(check int) "one durable request per recipient" 2 (List.length requests);
  let find name = List.find (fun request ->
      Schedule_payload_projection.wake_keeper_name request = Some name) requests in
  let intake ?deadline (request : Schedule_domain.schedule_request) =
    let due_at = Option.value deadline ~default:request.due_at in
    let occurrence_id = Schedule_occurrence_id.make
        ~schedule_id:request.schedule_id ~schedule_instance_id:request.schedule_instance_id
        ~due_at ~payload_digest:(Schedule_domain.payload_digest request.payload)
      |> Schedule_occurrence_id.to_string in
    Masc.Keeper_schedule_input.for_occurrence ~request ~occurrence_id ~due_at ~arrived_at:(t0 +. 0.5)
  in
  let stimulus request =
    let _, row = Result.get_ok (intake request) in
    Q.stimulus_to_yojson row |> Q.stimulus_of_yojson |> Result.get_ok
  in
  let mode row = Arrived.inbound_mode_of_stimulus row |> Arrived.inbound_queue_mode_to_string in
  let host = find "host" in
  Alcotest.(check (float 0.001)) "due immediately" t0 host.due_at;
  let row = stimulus host in
  Alcotest.(check string) "a routed cue survives queue recovery" "steer" (mode row);
  let queued rows =
    let read_queue _ = Ok (List.fold_left Q.enqueue Q.empty rows) in
    let ledger = Result.get_ok (Schedule_store.read_state_result config) in
    let result = Queued_wakes.queued_of_state ~readable:(fun _ -> true)
        ~cables:["live", "host"] ~read_queue ledger in
    List.map (fun (w : Queued_wakes.queued_wake) -> w.queued_at) result.queued in
  let check = Alcotest.(check (list (float 0.))) in
  check "the original queued cue belongs to its cable" [row.arrived_at] (queued [row]);
  let old = { row with post_id = "different"; arrived_at = t0 -. 30. } in
  check "a stale post is not a pending wake" [] (queued [old]);
  check "an earlier stale post cannot move the pending time" [row.arrived_at] (queued [old; row]);
  let wake = Option.get (Q.scheduled_wake row) in
  let changed (w : Q.scheduled_wake) =
    let occurrence_id = Schedule_occurrence_id.make ~schedule_id:w.schedule_id
        ~schedule_instance_id:w.schedule_instance_id ~due_at:w.due_at ~payload_digest:w.payload_digest
      |> Schedule_occurrence_id.to_string in
    {row with post_id=occurrence_id; payload=Q.Schedule_due {w with occurrence_id}} in
  check "a different receipt" [] (queued [changed {wake with patchbay=None}]);
  check "even a consistent ID must use the original digest" []
    (queued [changed {wake with payload_digest="replaced"}]);
  check "even a consistent ID must use the original deadline" []
    (queued [changed {wake with due_at=t0 +. 1.}]);
  Alcotest.(check bool) "intake cannot move a cue to a different occurrence" true
    (Result.is_error (intake ~deadline:(t0 +. 1.) host));
  let normal = stimulus (find "producer") in
  Alcotest.(check string) "immediate priority alone remains a follow-up" "follow_up"
    (mode { normal with urgency = Q.Immediate });
  let external_copy request =
    Alcotest.(check string) "a copied external payload has no cable authority" "follow_up"
      (mode (stimulus request));
    Alcotest.(check (list string)) "no cable attributed in history" []
      (Cable_wakes.cable_requester_ids request)
  in
  List.iter external_copy
    [ { host with source = Operator_request }; { host with source = Automated_request };
      { host with requested_by = { host.requested_by with kind = Human_operator } };
      { host with requested_by = { host.requested_by with kind = Automated_actor } } ];
  let conflict label request =
    Alcotest.(check bool) label true (Result.is_error (intake request));
    Alcotest.(check (list string)) "history refuses the same conflicting receipt" []
      (Cable_wakes.cable_requester_ids request)
  in
  Alcotest.(check (list string)) "the original cable is attributed" [host.requested_by.id]
    (Cable_wakes.cable_requester_ids host);
  conflict "a different cable" { host with requested_by = (find "producer").requested_by };
  conflict "the same requester under a different schedule"
    { host with schedule_id = (find "producer").schedule_id };
  conflict "a delayed cue inside the same due second" { host with due_at = host.due_at +. 0.125 };
  conflict "a recurring request cannot replay one cue"
    { host with recurrence = Interval {interval_sec = 60} }

(* Four events reach the Keeper before it turns. None of them makes a turn or
   a schedule. The one next turn carries all four, in arrival order, and a
   turn that did its work consumes them as it finishes. The settle runs on the
   finishing turn's fiber, so it needs no patchbay routing running: this test
   sets no root switch. *)
let test_carry_receipts_ride_one_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  let tasks = [ "task-1"; "task-2"; "task-3"; "task-4" ] in
  List.iteri
    (fun i task_id ->
      emit ~config ~now:(t0 +. float_of_int i)
        (task_submitted ~event_id:(Printf.sprintf "ev-%d" (i + 1)) ~task_id))
    tasks;
  Alcotest.(check int) "carry makes no schedule" 0 (schedule_count config);
  let turn, lines = start ~config "gamma" in
  check_lines "the next turn carries all four, in order"
    (List.map task_line tasks) lines;
  check_receipt_ids "the receipts keep the cable and event ids"
    (List.mapi (fun i _ -> ("c-carry", Printf.sprintf "ev-%d" (i + 1))) tasks)
    (pending_receipt_ids ~config_root "gamma");
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  check_lines "the finished turn consumed all four" []
    (pending_lines ~config "gamma");
  Alcotest.(check int) "settling makes no schedule" 0 (schedule_count config)

(* A turn that rested on a provider limit did not do the work, nor did a
   deferred turn or one with no outcome. The receipt waits, and the next turn
   carries it once. *)
let test_carry_rested_turn_leaves_the_receipt () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  List.iter
    (fun (label, outcome) ->
      let turn, _ = start ~config "gamma" in
      finish ~config "gamma" outcome turn;
      check_lines label
        [ task_line "task-1" ]
        (pending_lines ~config "gamma"))
    [
      ("a rested turn leaves it for the next turn once", Some Audit.Turn_rested);
      ("a deferred turn leaves it", Some Audit.Turn_deferred);
      ("a turn with no outcome leaves it", None);
    ];
  let next, _ = start ~config "gamma" in
  finish ~config "gamma" (Some Audit.Turn_substantive) next;
  check_lines "the turn that did the work consumes it" []
    (pending_lines ~config "gamma")

(* After a failed turn the receipt rides the next turn exactly once, and once
   that turn consumes it, it does not come back. *)
let test_carry_failed_turn_rides_again_once () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let failed, _ = start ~config "gamma" in
  finish ~config "gamma" (Some Audit.Turn_failed) failed;
  let next, lines = start ~config "gamma" in
  check_lines "the next turn carries it once"
    [ task_line "task-1" ]
    lines;
  finish ~config "gamma" (Some Audit.Turn_substantive) next;
  check_lines "a consumed receipt does not ride again" []
    (pending_lines ~config "gamma");
  (* Without engine state the engine routes the same event again. The carry
     file still holds the consumed receipt, so it is not recorded twice. *)
  Sys.remove (Patchbay_runtime.state_file_path ~config_root);
  emit ~config ~now:(t0 +. 2.0)
    (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  check_lines "routing the same event again adds no receipt" []
    (pending_lines ~config "gamma")

(* Which receipts a turn carried lives only in that turn's memory. A restart
   drops the turn before it finishes, which leaves what this test leaves: a
   started turn that never finishes. The receipt is still pending, and the
   first turn after the restart carries it. *)
let test_carry_unsettled_turn_leaves_the_receipt () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let (_cut_off : Patchbay_runtime.started_turn), (_ : string list) =
    start ~config "gamma"
  in
  let after_restart, lines = start ~config "gamma" in
  check_lines "the first turn after the restart carries it"
    [ task_line "task-1" ] lines;
  finish ~config "gamma" (Some Audit.Turn_substantive) after_restart;
  check_lines "that turn consumes it" [] (pending_lines ~config "gamma")

(* A carry cable from a Keeper's own turn_closed back to its inbox. Finishing
   the turn settles what the turn carried and records one receipt for the
   next turn, and makes no turn: no schedule. *)
let test_carry_turn_closed_to_self_makes_no_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      task_carry_cable;
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let turn, _ = start ~config "gamma" in
  (* The settle runs before [on_keeper_turn_finished] returns. *)
  with_installed_runtime ~config (fun () ->
      finish ~config "gamma" (Some Audit.Turn_substantive) turn);
  Alcotest.(check int) "finishing the turn makes no schedule" 0
    (schedule_count config);
  check_lines "only the turn_closed receipt waits for the next turn"
    [ "- gamma finished a turn. Check whether there is work for you." ]
    (pending_lines ~config "gamma");
  check_receipt_ids "its receipt names the event by the turn's ref"
    [ ("c-self", "trace-gamma#1") ]
    (pending_receipt_ids ~config_root "gamma")

(* A turn that ended before it built its first request passed no ref, so its
   turn_closed event gets a minted id. *)
let test_turn_closed_before_the_first_request_gets_a_minted_id () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~started:None ~outcome:None);
  check_lines "the Keeper reads that the turn finished"
    [ "- gamma finished a turn. Check whether there is work for you." ]
    (pending_lines ~config "gamma");
  let minted = Printf.sprintf "pb-%s-turn-" Patchbay_runtime.boot_nonce in
  match pending_receipt_ids ~config_root "gamma" with
  | [ ("c-self", event_id) ] ->
      Alcotest.(check bool) "the turn_closed event has a minted id" true
        (String.starts_with ~prefix:minted event_id)
  | ids ->
      Alcotest.failf "expected only the turn_closed receipt, got %d"
        (List.length ids)

let submit_for_review config ~producer ~task_id =
  let moved result = result |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore in
  moved (Workspace_task.claim_task_r config ~agent_name:producer ~task_id ~auto_start:true ());
  moved (Workspace_task.transition_task_r config ~task_id ~agent_name:producer
    ~action:Masc_domain.Submit_for_verification ~notes:"note:committed-output"
    ~prepare_verification_request:(Masc.Verification_protocol.create_submit_request ~config) ());
  match Workspace_backlog.find_task_in_backlog_opt (Workspace_backlog.read_backlog config) task_id with
  | Some { task_status=Masc_domain.AwaitingVerification row; _ } -> row.verification_id
  | Some { task_status=(Todo | Claimed _ | InProgress _ | Done _ | Cancelled _); _ } | None ->
      Alcotest.fail "the Task did not enter verification"

let decide_task config ~task_id ~verification_id ~verdict =
  Workspace_task.commit_verdict_r config ~task_id ~verification_id ~verdict
    ~authority:(Masc_domain.System_llm_agent {agent_run_id="judge-9"}) ~notes:"shipped" ()
  |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore

let review_task ?goal_id config =
  let created = Workspace.add_task_with_result ?goal_id config ~title:"verify the output"
      ~priority:2 ~description:"" |> Result.map_error Workspace.add_task_error_to_string |> Result.get_ok in
  let task_id = created.Workspace.task_id in
  task_id, submit_for_review config ~producer:"builder-a" ~task_id

(* A verification is answered once, so the verdict event is named by the
   verification's id. *)
let test_verdict_event_is_named_by_its_verification () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"verdict"
    [
      carry_cable ~id:"c-verdict" ~from:"domain:verifier.out.verdict_approved"
        ~to_:"keeper:lead.in.inbox";
    ];
  let task_id, verification_id = with_installed_runtime ~config (fun () ->
      let task_id, verification_id = review_task config in
      decide_task config ~task_id ~verification_id ~verdict:Masc_domain.Verdict_approved;
      task_id, verification_id) in
  check_lines "the lead reads which task was approved, and by whom"
    [ Printf.sprintf "- Task %s was approved in verification by judge-9." task_id ]
    (pending_lines ~config "lead");
  check_receipt_ids "the verdict's receipt names the verification"
    [ ("c-verdict", verification_id) ]
    (pending_receipt_ids ~config_root "lead")

(* A wake's title and message and a carry line come from one renderer: the
   Keeper woken for a group member's task submission and the Keeper that
   carries it read the same sentence, which names the task, what happened to
   it and who did it. *)
let test_wake_and_carry_read_one_event_the_same () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  write_raw (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\ninstructions = \"build\"\n";
  write_carry_patch ~config_root ~name:"heard"
    [
      "[[cables]]\nid = \"c-wake\"\nfrom = \"group:builders.out.task_submitted\"\n\
       to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n";
      carry_cable ~id:"c-carry" ~from:"group:builders.out.task_submitted"
        ~to_:"keeper:lead.in.inbox";
      carry_cable ~id:"reviewer-direct" ~from:"keeper:builder-a.out.all"
        ~to_:"keeper:reviewer.in.inbox";
      carry_cable ~id:"lead-direct" ~from:"keeper:builder-a.out.all"
        ~to_:"keeper:lead.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      publish_committed_move
        config
        (submitted_move ~notes:"ship" ~agent_name:"builder-a"
           ~task_id:"task-g1" ()) ());
  let schedule = match read_schedules config with
    | [request] -> request
    | requests -> Alcotest.failf "expected one wake, got %d" (List.length requests) in
  let wake_body = Schedule_domain.payload_to_yojson schedule.payload |> json_member "body" in
  let wake_receipt =
    match Patchbay_engine.wake_receipt_of_yojson (json_member "patchbay" wake_body) with
    | Ok receipt -> receipt
    | Error detail -> Alcotest.fail detail
  in
  let cable_pair (ref_ : Patchbay_engine.cable_ref) = ref_.ref_patch_id, ref_.ref_cable_id in
  Alcotest.(check (list (pair string string))) "strongest cable and all matching addresses"
    [ "heard", "c-wake"; "heard", "reviewer-direct" ]
    (List.map cable_pair (wake_receipt.primary :: wake_receipt.also_via));
  let ledger = Result.get_ok (Schedule_store.read_state_result config) in
  let ids cable =
    (Cable_wakes.wakes_of_state ~readable:(fun _ -> true) ledger ~patch_id:"heard" ~cable_id:cable ~limit:10).newest
    |> List.map (fun (w : Cable_wakes.wake) -> w.schedule_id)
  in
  let cable_ids = ["c-wake"; "reviewer-direct"] in
  List.iter (fun cable -> Alcotest.(check (list string)) "both cable logs show the original schedule"
    [schedule.schedule_id] (ids cable)) cable_ids;
  List.iter (fun cable -> Alcotest.(check (list string)) "standalone carry has no Keeper schedule" [] (ids cable))
    ["c-carry"; "lead-direct"];
  Alcotest.(check int) "the carry contributor adds no active causal visit" 0 (List.length wake_receipt.active_via);
  enqueue_causal_schedule ~base_path ~keeper_name:"reviewer" schedule;
  let module Queue = Masc.Keeper_registry_event_queue in
  let pairs (reading : Queued_wakes.reading) =
    Alcotest.(check int) "the concrete Keeper queue was readable" 0 (List.length reading.unread_queues);
    List.map (fun (wake : Queued_wakes.queued_wake) -> wake.cable_id, wake.schedule_id) reading.queued
    |> List.sort Stdlib.compare in
  let live_queue () = match Queued_wakes.read config ~readable:(fun _ -> true) with
    | Queued_wakes.Reading reading -> pairs reading
    | Ledger_unreadable detail -> Alcotest.fail detail in
  let by_cable = Alcotest.(list (pair string string)) in
  let contributions = List.map (fun cable -> cable, schedule.schedule_id) cable_ids in
  Alcotest.check by_cable "the actual shared wake is pending in both cable views" contributions (live_queue ());
  let read_queue = Queue.snapshot_result ~base_path in
  let query cables request =
    Queued_wakes.queued_of_state ~readable:(fun _ -> true) ~read_queue ~cables:(List.map (fun cable -> "heard", cable) cables)
      {ledger with schedules=[request]} |> pairs in
  Alcotest.check by_cable "a surviving contributor still names the wake after the primary cable is removed"
    ["reviewer-direct", schedule.schedule_id] (query ["reviewer-direct"] schedule);
  let false_requester = {schedule.requested_by with
    id=Patchbay_runtime.wake_requester_id ~patch_id:"heard" ~cable_id:"reviewer-direct"} in
  List.iter (fun (request : Schedule_domain.schedule_request) ->
    Alcotest.check by_cable "an unauthorised schedule cannot claim the queued wake" [] (query cable_ids request);
    List.iter (fun cable -> Alcotest.(check int) "its payload cannot attach either cable's history" 0
      (Cable_wakes.wakes_of_state ~readable:(fun _ -> true) {ledger with schedules=[request]} ~patch_id:"heard" ~cable_id:cable ~limit:10).total) cable_ids)
    [{schedule with requested_by=false_requester}; {schedule with source=Operator_request}];
  Alcotest.check by_cable "a reused public schedule ID cannot claim an earlier instance's queue item" []
    (query cable_ids {schedule with schedule_instance_id="another-instance"});
  let queue = match Queue.durable_state_result ~base_path "reviewer" with
    | Ok state -> state | Error detail -> Alcotest.fail detail in
  (match Keeper_event_queue_state.intake_ordered_selections queue with
   | [selection] ->
       (match Queue.ack_pending_result ~base_path "reviewer" ~selection with
        | Ok () -> () | Error detail -> Alcotest.fail detail)
   | selections -> Alcotest.failf "two cable matches should dispatch one occurrence, got %d" (List.length selections));
  Alcotest.check by_cable "acknowledging the one queue item clears both cable badges" [] (live_queue ());
  let carry = match read_carry_items (carry_path ~config_root "lead") with
    | [entry] -> entry
    | items -> Alcotest.failf "expected one carried event, found %d" (List.length items)
  in
  let carry_cables = json_list (json_member "cables" carry)
    |> List.map (fun cable -> json_string (json_member "patch_id" cable),
                              json_string (json_member "cable_id" cable))
    |> List.sort compare in
  Alcotest.(check (list (pair string string))) "one carry receipt names both source cables"
    [ "heard", "c-carry"; "heard", "lead-direct" ] carry_cables;
  Alcotest.(check string) "wake and carry keep the same occurrence ID"
    wake_receipt.event.event_id (json_string (json_member "event_id" carry));
  let refs = List.map (fun (ref_ : Patchbay_first_class.payload_ref) ->
      Patchbay_first_class.payload_ref_kind_to_string ref_.kind, ref_.id, ref_.revision_digest)
      wake_receipt.event.refs in
  let carry_refs = json_list (json_member "refs" carry)
    |> List.map (fun ref_ -> json_string (json_member "kind" ref_),
        json_string (json_member "id" ref_), json_string (json_member "revision_digest" ref_)) in
  Alcotest.(check (list (triple string string string))) "both receipts retain every revision"
    refs carry_refs;
  let sentence = "Task task-g1 was submitted for verification by builder-a." in
  Alcotest.(check string) "the wake's title names the task" "Task task-g1"
    (json_string (json_member "title" wake_body));
  Alcotest.(check string) "the wake's message says what happened and who"
    sentence
    (json_string (json_member "message" wake_body));
  check_lines "the carry line reads the same sentence" [ "- " ^ sentence ]
    (pending_lines ~config "lead")

module S = Patchbay_signal
module FC = Patchbay_first_class

(* A new trigger_fact constructor stops this match from compiling. Give it a
   row in [cases] below: the row checks that its label reads back and how
   the Keeper reads it. *)
let _every_fact_has_a_row : S.trigger_fact -> unit = function
  | S.Tool_called _ | S.Tool_succeeded _ | S.Tool_failed _
  | S.Turn_closed | S.Task_submitted | S.Task_created | S.Task_transitioned _
  | S.Goal_phase_changed _ | S.Goal_criterion_reviewed
  | S.Verification_verdict _
  | S.Addon_output_committed _ | S.Addon_action_completed _ | S.Fusion_finished _ | S.Group_all_idle
  | S.Patch_stalled _ | S.Barrier_released _ | S.Schedule_tick _ ->
      ()

(* Every fact as a Keeper reads it, from a receipt the runtime wrote: the
   Work it is about, what happened and who did it. A Task or Goal change says
   what changed; any other event says what happened and asks the Keeper to
   look for work. The Work is the Task or Goal a ref names, else the event's
   subject as it is. Each receipt's fact is the label
   [Patchbay_signal.trigger_fact_to_string] writes, so every label also reads
   back here. *)
let test_every_fact_reads_as_work () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let look = " Check whether there is work for you." in
  let task = [ (FC.Task_ref, "task-1") ] in
  let cases =
    [ (S.Task_submitted, "task-1", task, Some "ana",
       "Task task-1 was submitted for verification by ana.")
    ; (S.Task_submitted, "task-9", [], Some "ana",
       "task-9 was submitted for verification by ana.")
    ; (S.Task_created, "task-1", task @ [ (FC.Goal_ref, "goal-1") ], Some "ana",
       "Task task-1 was created by ana.")
    ; (S.Task_transitioned S.Task_claimed, "task-1", task, Some "ana",
       "Task task-1 was claimed by ana.")
    ; (S.Task_transitioned S.Task_started, "task-1", task, Some "ana",
       "Task task-1 was started by ana.")
    ; (S.Task_transitioned S.Task_done, "task-1", task, Some "ana",
       "Task task-1 was marked done by ana.")
    ; (S.Task_transitioned S.Task_cancelled, "task-1", task, None,
       "Task task-1 was cancelled.")
    ; (S.Task_transitioned S.Task_released, "task-1", task, Some "ana",
       "Task task-1 was released back to todo by ana.")
    ; (S.Verification_verdict { verdict = S.Verdict_approved; producer = Some "ana" },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-1") ],
       Some "judge", "Task task-1 was approved in verification by judge.")
    ; (S.Verification_verdict { verdict = S.Verdict_rejected; producer = None },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-2") ],
       Some "judge", "Task task-1 was rejected in verification by judge.")
    ]
    @ List.map
        (fun (phase, words) ->
          (S.Goal_phase_changed phase, "goal-1", [ (FC.Goal_ref, "goal-1") ],
           Some "ana", "Goal goal-1 moved to " ^ words ^ " by ana."))
        [ (S.Goal_executing, "executing")
        ; (S.Goal_verifying, "verifying")
        ; (S.Goal_awaiting_confirmation, "awaiting confirmation")
        ; (S.Goal_completed, "completed")
        ; (S.Goal_dropped, "dropped")
        ; (S.Goal_paused, "paused")
        ; (S.Goal_blocked, "blocked")
        ]
    @ [ (S.Goal_criterion_reviewed, "goal-1", [ (FC.Goal_ref, "goal-1") ], None,
         "Goal goal-1 had its criterion reviewed.")
      ; (S.Turn_closed, "gamma", [], Some "gamma", "gamma finished a turn." ^ look)
      ; (S.Tool_called { tool_name = "masc_transition" }, "masc_transition", [],
         Some "ana", "A masc_transition call by ana started." ^ look)
      ; (S.Tool_succeeded { tool_name = "masc_transition" }, "masc_transition",
         [], Some "ana", "A masc_transition call by ana succeeded." ^ look)
      ; (S.Tool_failed { tool_name = "masc_transition" }, "masc_transition", [],
         None, "A masc_transition call failed." ^ look)
      ; (S.Addon_output_committed { output_id = "summary" },
         "run-1/inst-1:summary", [ (FC.Addon_output_ref, "run-1/inst-1:summary") ],
         None, "Add-on output summary was updated." ^ look)
      ; (S.Addon_action_completed { action_id = "lint" }, "task-42",
         [ (FC.Addon_output_ref, "run-1/inst-1:act:lint") ], None,
         "Add-on action lint finished for task-42." ^ look)
      ; (S.Fusion_finished {result=Fusion_settled;subject=None}, "task-42",
         [ (FC.Fusion_run_ref, "result-1") ], None, "Fusion settled for task-42." ^ look)
      ; (S.Fusion_finished {result=Fusion_degraded;subject=None}, "task-42",
         [ (FC.Fusion_run_ref, "result-2") ], None, "Fusion finished degraded for task-42." ^ look)
      ; (S.Group_all_idle, "builders", [], None,
         "Every Keeper in group builders is idle." ^ look)
      ; (S.Patch_stalled None, "task-1", task, Some "ana",
         "No progress on Task task-1 by ana." ^ look)
      ; (S.Barrier_released None, "task-1", task @ [ (FC.Task_ref, "task-2") ],
         Some "ana", "Everything Task task-1 was waiting for has arrived." ^ look)
      ]
  in
  write_receipts ~config_root "gamma"
    (List.mapi
       (fun i (fact, subject, refs, actor, _) ->
         receipt ~event_id:(Printf.sprintf "ev-%d" i)
           ~fact:(S.trigger_fact_to_string fact) ~subject ~refs ~actor)
       cases);
  let connect id =
    write_carry_patch ~config_root ~name:"scheduled-read"
      [ carry_cable ~id ~from:"schedule:radio-clock.out.all"
          ~to_:"keeper:gamma.in.inbox" ]
  in
  let message = "Start the jazz edition." in
  let emit occurrence_id =
    match Patchbay_runtime.emit_schedule_tick ~config ~pass:Claimed ~now:1_700_000_101.0
       ~due_at:1_700_000_100.0 ~needs_reply:false
       ~schedule_id:"radio-clock" ~occurrence_id ~keeper_name:"gamma" ~message with
    | Ok { decision = Patchbay_engine.Tick_only; _ } -> ()
    | Ok { decision = Wake_scheduled_keeper _; _ } -> Alcotest.fail "a passive tick must not wake a Keeper"
    | Error detail -> Alcotest.fail detail
  in
  emit "before-cabling";
  connect "c-schedule";
  emit "before-cabling";
  emit "occ-1";
  connect "c-rewired";
  emit "occ-1";
  emit "occ-2";
  check_lines "each receipt reads as its sentence, in recorded order"
    (List.map (fun (_, _, _, _, sentence) -> "- " ^ sentence) cases
     @ [ "- Patchbay schedule occurrence occ-1 is due. " ^ message
       ; "- Patchbay schedule occurrence occ-2 is due. " ^ message ])
    (pending_lines ~config "gamma")

let test_schedule_reply_waits_for_active_cable () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let emit ?(now=1_700_000_101.) ?(due_at=1_700_000_100.) pass =
    Patchbay_runtime.emit_schedule_tick ~config ~pass ~now ~due_at
      ~schedule_id:"radio.am" ~occurrence_id:"clock-1" ~keeper_name:"gamma"
      ~message:"Prepare jazz." ~needs_reply:true in
  let expect_retry label = Alcotest.(check bool) label true (Result.is_error (emit Claimed)) in
  expect_retry "without a cable the scheduler retains the request";
  let connect wake =
    write_carry_patch ~config_root ~name:"scheduled-reply"
      [ Printf.sprintf {|[[cables]]
id = "prepare"
from = "schedule:.radio%%2Eam.out.tick"
to = "keeper:gamma.in.inbox"
wake = "%s"
when = "any"
|} wake ]
  in
  connect "carry";
  expect_retry "a carry receipt cannot own a reply";
  check_lines "a private request is not left in general carry" [] (pending_lines ~config "gamma");
  connect "at_tick";
  let deliver pass ~fresh = match emit pass with
    | Ok { decision = Patchbay_engine.Wake_scheduled_keeper route; newly_routed } ->
        Alcotest.(check bool) "only a new claim records activity" fresh newly_routed;
        route
    | Ok { decision = Tick_only; _ } -> Alcotest.fail "an active inbox is required"
    | Error detail -> Alcotest.fail detail in
  ignore (deliver Preview ~fresh:false);
  connect "carry";
  expect_retry "a preview never freezes an unclaimed route";
  connect "now";
  List.iter (fun pass ->
      Alcotest.(check bool) "invalid observation never takes a claim" true
        (Result.is_error (emit ~now:Float.nan pass));
      Alcotest.(check bool) "invalid due time never takes a claim" true
        (Result.is_error (emit ~due_at:Float.infinity pass)))
    [Patchbay_runtime.Preview; Claimed];
  let original = deliver Claimed ~fresh:true in
  Alcotest.(check (float 0.)) "dispatch may run after its planned deadline" 1_700_000_100. original.wake_at;
  Alcotest.(check bool) "a frozen wake cannot predate its occurrence" true
    (Result.is_error (emit ~due_at:1_700_000_101. Claimed));
  connect "carry";
  Alcotest.(check bool) "a claimed route survives rewiring" true (deliver Claimed ~fresh:false = original);
  Alcotest.(check int) "no derived schedule escapes the original" 0 (schedule_count config)

(* Only a row actually rendered into this turn may be consumed, including
   when two rows name the same event and cable. *)
let test_carry_unreadable_receipt_is_left_out () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let receipt_for ~event_id ~fact =
    receipt ~event_id ~fact ~subject:"task-1" ~refs:[ (FC.Task_ref, "task-1") ]
      ~actor:(Some "submitter")
  in
  let primary = `Assoc ["patch_id", `String "carry"; "cable_id", `String "c-every"] in
  let scoped event_id cables =
    match receipt_for ~event_id ~fact:"task_submitted" with
    | `Assoc fields -> `Assoc (("cables", `List cables) :: fields)
    | _ -> Alcotest.fail "expected an object receipt"
  in
  write_receipts ~config_root "gamma"
    [ receipt_for ~event_id:"ev-1" ~fact:"task_teleported"
    ; scoped "ev-null" [primary; `Null]
    ; scoped "ev-duplicate" [primary; primary]
    ; receipt_for ~event_id:"ev-1" ~fact:"task_submitted"
    ];
  let turn, lines = start ~config "gamma" in
  check_lines "only the readable receipt rides" [ task_line "task-1" ] lines;
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  check_receipt_ids "all unreadable receipts stay pending"
    [ "c-every", "ev-1"; "c-every", "ev-null"; "c-every", "ev-duplicate" ]
    (pending_receipt_ids ~config_root "gamma")

(* A server always installs the patchbay. With no patch written, a Keeper
   turn's start and finish carry nothing, route nothing and write no
   patchbay file. *)
let test_installed_runtime_without_patches_writes_nothing () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  with_installed_runtime ~config (fun () ->
      let turn, lines = start ~config "gamma" in
      check_lines "the turn carries nothing" [] lines;
      finish ~config "gamma" (Some Audit.Turn_substantive) turn);
  Alcotest.(check bool) "no patchbay state is written" false
    (Sys.file_exists (Patchbay_runtime.state_file_path ~config_root));
  Alcotest.(check bool) "no carry directory is made" false
    (Sys.file_exists (Filename.concat config_root "patchbay-carry"));
  Alcotest.(check int) "no wake is scheduled" 0 (schedule_count config)

(* A carry cable into a group's broadcast jack gives each member a receipt of
   its own. Each member's next turn carries it, and one member's turn
   consumes only that member's receipt. *)
let test_carry_group_broadcast_rides_each_member () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        ("[keeper]\nname = \"" ^ name
       ^ "\"\ngroup = \"builders\"\ninstructions = \"build\"\n"))
    [ "builder-a"; "builder-b" ];
  write_carry_patch ~config_root ~name:"broadcast"
    [
      carry_cable ~id:"c-all" ~from:"domain:tasks.out.task_submitted"
        ~to_:"group:builders.in.broadcast";
    ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  Alcotest.(check int) "a carry broadcast makes no schedule" 0
    (schedule_count config);
  let pointer = task_line "task-1" in
  let turn_a, lines_a = start ~config "builder-a" in
  check_lines "builder-a's next turn carries it" [ pointer ] lines_a;
  check_lines "builder-b's next turn carries it" [ pointer ]
    (pending_lines ~config "builder-b");
  finish ~config "builder-a" (Some Audit.Turn_substantive) turn_a;
  check_lines "builder-a's turn consumed its own receipt" []
    (pending_lines ~config "builder-a");
  check_lines "builder-b's receipt still waits for builder-b's turn" [ pointer ]
    (pending_lines ~config "builder-b")

(* A receipt recorded while a turn runs is not in that turn's context. The
   turn consumes only what it carried, so the newer receipt rides the next
   turn. *)
let test_carry_receipt_arriving_mid_turn_waits () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let turn, _ = start ~config "gamma" in
  emit ~config ~now:(t0 +. 1.0)
    (task_submitted ~event_id:"ev-2" ~task_id:"task-2");
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  check_lines "the turn consumed only what it carried"
    [ task_line "task-2" ] (pending_lines ~config "gamma")

(* Match a fresh server's configuration creation authority. Bare Workspace.init
   owns state/runtime directories, not configuration provisioning. The normal
   refilled root establishes an empty declaration roster without seeding Keepers. *)
let bootstrap_empty_keeper_roster ~base_path =
  match Server_bootstrap_maintenance.with_initial_configuration ~base_path
      ~fresh_root:Server_bootstrap_maintenance.Refilled
      (fun ~runtime_config_path:_ ->
        ignore (Workspace.init (Workspace.default_config base_path) ~agent_name:None);
        match Masc.Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path with
        | None -> Alcotest.fail "server bootstrap did not establish a readable fleet directory"
        | Some snapshot ->
            Alcotest.(check (list string)) "the bootstrapped fleet is authoritatively empty" []
              (Masc.Keeper_types_profile.snapshot_configured_keeper_names snapshot)) with
  | Ok () -> ()
  | Error detail -> Alcotest.fail detail

let test_delayed_carry_on_same_named_cable_in_another_patch () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  bootstrap_empty_keeper_roster ~base_path;
  let keeper = "reviewer" in
  let cable to_ = carry_cable ~id:"review" ~from:"domain:tasks.out.task_submitted" ~to_ in
  write_raw (Filename.concat (Filename.concat config_root "groups") "reviewers.toml")
    "[group]\nname = \"Reviewers\"\n";
  write_carry_patch ~config_root ~name:"direct" [cable "keeper:reviewer.in.inbox"];
  write_carry_patch ~config_root ~name:"group" [cable "group:reviewers.in.dispatch_one"];
  let receipts () =
    read_carry_items (carry_path ~config_root keeper)
    |> List.map (fun row ->
        match json_list (json_member "cables" row) with
        | [primary] -> json_string (json_member "patch_id" primary),
            json_member "consumed_at" row <> `Null
        | _ -> Alcotest.fail "expected one contributing cable per delivery")
  in
  let check = Alcotest.(check (list (pair string bool))) in
  emit ~config ~now:t0 (task_submitted ~event_id:"submission" ~task_id:"task-1");
  let first, lines = start ~config keeper in
  check_lines "first turn reads the direct delivery" [task_line "task-1"] lines;
  check "group delivery is still queued" ["direct", false] (receipts ());
  let queued = read_raw (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> Result.get_ok in
  let group_id = Result.get_ok (Patchbay_first_class.validate_slug "reviewers") in
  Alcotest.(check (list string)) "the empty group retained the exact original event" ["submission"]
    (Patchbay_engine.group_inbox queued ~group_id
     |> List.map (fun (item : Patchbay_engine.group_inbox_item) -> item.envelope.event_id));
  write_raw (Filename.concat (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      (keeper ^ ".toml"))
    "[keeper]\nname = \"reviewer\"\ngroup = \"reviewers\"\ninstructions = \"Review\"\n";
  Patchbay_runtime.on_keeper_idle ~config ~now:t0 ~keeper_name:keeper ();
  check "both patches retained the same event" ["direct", false; "group", false] (receipts ());
  finish ~config keeper (Some Audit.Turn_substantive) first;
  check "the first turn consumed only its original receipt"
    ["direct", true; "group", false] (receipts ());
  let second, lines = start ~config keeper in
  check_lines "the delayed receipt reaches the next turn" [task_line "task-1"] lines;
  finish ~config keeper (Some Audit.Turn_substantive) second;
  check "both deliveries settled under their own patch" ["direct", true; "group", true]
    (receipts ())

(* A Keeper with no carry file has nothing pending, and reading it makes no
   directory. A carry file that cannot be read carries nothing, and settling
   and routing refuse it instead of writing over it. *)
let test_carry_file_missing_or_unreadable () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  check_lines "no carry file: nothing pending" [] (pending_lines ~config "gamma");
  Alcotest.(check bool) "reading made no carry directory" false
    (Sys.file_exists (Filename.concat config_root "patchbay-carry"));
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let turn, lines = start ~config "gamma" in
  check_lines "the receipt is pending"
    [ task_line "task-1" ]
    lines;
  let path =
    match Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"gamma" with
    | Ok path -> path
    | Error err -> Alcotest.fail err
  in
  let unreadable = "{\"items\": [" in
  write_raw path unreadable;
  check_lines "an unreadable file carries nothing" []
    (pending_lines ~config "gamma");
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  emit ~config ~now:(t0 +. 1.0)
    (task_submitted ~event_id:"ev-2" ~task_id:"task-2");
  Alcotest.(check string) "neither settling nor routing wrote over it"
    unreadable (read_raw path)

let test_two_tasks_wait_for_group_and_survive_a_failed_carry_turn () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  bootstrap_empty_keeper_roster ~base_path;
  write_raw (Filename.concat (Filename.concat config_root "groups") "reviewers.toml")
    {|[group]
name = "Reviewers"
description = ""
instructions = ""
goals = []
|};
  write_carry_patch ~config_root ~name:"review" [
    carry_cable ~id:"submitted" ~from:"domain:tasks.out.task_submitted"
      ~to_:"group:reviewers.in.dispatch_one" ];
  let submit task_id =
    Patchbay_producer.Task_moved
      { event_id = "submission-" ^ task_id; task_id; move = Submitted;
        goal_ids = ["shared-goal"]; revision_digest = "r1"; actor = Some "maker" }
    |> Patchbay_producer.envelope |> emit ~config ~now:t0
  in
  submit "task-1";
  submit "task-2";
  let gid = Result.get_ok (Patchbay_first_class.validate_slug "reviewers") in
  let state = read_raw (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> Result.get_ok in
  Alcotest.(check (list string)) "the group persisted both submitted tasks in order"
    ["task-1"; "task-2"]
    (List.map (fun (item : Patchbay_engine.group_inbox_item) -> item.envelope.subject_key)
       (Patchbay_engine.group_inbox state ~group_id:gid));
  let keeper = "reviewer" in
  write_raw (Filename.concat (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      (keeper ^ ".toml"))
    {|[keeper]
name = "reviewer"
group = "reviewers"
instructions = "Review"
|};
  let drain () = Patchbay_runtime.on_keeper_idle ~config ~now:t0 ~keeper_name:keeper () in
  drain ();
  drain ();
  let receipts = ["submitted", "submission-task-1"; "submitted", "submission-task-2"] in
  check_receipt_ids "two distinct inputs leave the same cable for one actual member" receipts
    (pending_receipt_ids ~config_root keeper);
  let first, lines = start ~config keeper in
  Alcotest.(check int) "both ride the turn" 2 (List.length lines);
  finish ~config keeper (Some Audit.Turn_failed) first;
  let retry, retried = start ~config keeper in
  check_lines "failed work leaves both inputs for the following turn" lines retried;
  finish ~config keeper (Some Audit.Turn_substantive) retry;
  check_receipt_ids "substantive turn consumed exactly both inputs" []
    (pending_receipt_ids ~config_root keeper);
  Alcotest.(check int) "group carry produced no active wake" 0 (schedule_count config)
;;

let test_runtime_only_bootstrap_routes_empty_registered_fleet () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let runtime_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  (match Server_runtime_config_root_bootstrap.place_embedded_runtime_toml ~path:runtime_path with
   | Ok _ -> () | Error _ -> Alcotest.fail "the auth-bootstrap runtime declaration was not placed");
  let declarations = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  (match Server_bootstrap_maintenance.with_initial_configuration ~base_path
      ~fresh_root:Server_bootstrap_maintenance.Refilled
      (fun ~runtime_config_path:_ -> ignore (Workspace.init config ~agent_name:None)) with
   | Ok () -> () | Error detail -> Alcotest.fail detail);
  Alcotest.(check bool) "an existing runtime-only root is not silently scaffolded" false
    (Sys.file_exists declarations);
  write_raw (Filename.concat (Filename.concat config_root "groups") "reviewers.toml")
    "[group]\nname=\"Reviewers\"\n";
  write_carry_patch ~config_root ~name:"empty-registration" [
    carry_cable ~id:"created" ~from:"domain:tasks.out.task_created"
      ~to_:"group:reviewers.in.dispatch_one" ];
  let gid = Result.get_ok (Patchbay_first_class.validate_slug "reviewers") in
  let state () = read_raw (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> Result.get_ok in
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[] (fun accounts ->
    let trusted = Result.get_ok (Authz_zone.read accounts.zone) in
    let keepers = (trusted :> Authz_zone.snapshot).state.keepers in
    Alcotest.(check bool) "both registration namespaces are empty" true
      (Authz_keeper_state.operator_engine_names keepers = [] && Authz_keeper_state.all keepers = []);
    Patchbay_runtime.install ();
    let previous = Atomic.get Workspace_hooks.observe_task_created_fn in
    Atomic.set Workspace_hooks.observe_task_created_fn
      (Patchbay_runtime.chain_task_created (fun _ ~created_by:_ ~task_id:_ ~goal_id:_ -> ()));
    Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.observe_task_created_fn previous) (fun () ->
      let create title = match Workspace.add_task_with_result config ~title ~priority:2 ~description:"" with
        | Ok task -> task.Workspace.task_id | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error) in
      let first = create "Wait for the installation's first Keeper" in
      Alcotest.(check (list string)) "the real Task reaches known-empty group custody" [first]
        (Patchbay_engine.group_inbox (state ()) ~group_id:gid
         |> List.map (fun (item : Patchbay_engine.group_inbox_item) -> item.envelope.subject_key));
      Alcotest.(check bool) "empty registration required no invented directory" false (Sys.file_exists declarations);
      Masc_test_rbac_fixture.register_operator_keeper accounts "reviewer";
      write_raw (Filename.concat declarations "reviewer.toml")
        "[keeper]\nname=\"reviewer\"\ngroup=\"reviewers\"\ninstructions=\"Review\"\n";
      Patchbay_runtime.on_keeper_idle ~config ~now:t0 ~keeper_name:"reviewer" ();
      let delivered_tasks () = read_carry_items (carry_path ~config_root "reviewer")
        |> List.map (fun entry -> json_string (json_member "subject_key" entry)) in
      Alcotest.(check (list string)) "the first registered Keeper receives the original Task" [first] (delivered_tasks ());
      Alcotest.(check bool) "the original group item was handed off" true
        (Patchbay_engine.group_inbox (state ()) ~group_id:gid = []);
      let saved = declarations ^ ".saved" in
      Unix.rename declarations saved;
      let second = Fun.protect ~finally:(fun () -> Unix.rename saved declarations) (fun () ->
        ignore (Workspace.init config ~agent_name:None);
        Alcotest.(check bool) "reinit does not recreate an established missing fleet" false (Sys.file_exists declarations);
        let second = create "Retain work while the registered fleet is unavailable" in
        (match Patchbay_engine.first_source (state ()) with
         | Some source -> Alcotest.(check string) "registered membership uncertainty preserves the actual source" second source.envelope.subject_key
         | None -> Alcotest.fail "a disappeared registered fleet was treated as empty");
        second) in
      Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config);
      Alcotest.(check (list string)) "restoring the established roster delivers the exact held Task once"
        [first;second] (delivered_tasks ())))

let test_membership_change_releases_exhausted_group () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module E = Patchbay_engine in
  let gid = Result.get_ok (Patchbay_first_class.validate_slug "reviewers") in
  write_raw (Filename.concat (Filename.concat config_root "groups") "reviewers.toml")
    "[group]\nname=\"Reviewers\"\n";
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let set_member name assigned =
    let group = if assigned then "group=\"reviewers\"\n" else "" in
    write_raw (Filename.concat keepers (name ^ ".toml"))
      (Printf.sprintf "[keeper]\nname=%S\n%sinstructions=\"Review\"\n" name group) in
  set_member "rev-a" true;
  set_member "rev-b" true;
  let toml = {|[patch]
name = "Review"
[[cables]]
id = "read"
from = "tool:inspect.out.succeeded"
to = "group:reviewers.in.dispatch_one"
exclude_actor = false
[[cables]]
id = "stalled"
from = "group:reviewers.out.stalled"
to = "keeper:stall-reader.in.inbox"
wake = "carry"
[[cables]]
id = "idle"
from = "group:reviewers.out.all_idle"
to = "keeper:idle-reader.in.inbox"
wake = "carry"
|} in
  write_raw (Patchbay_toml.patch_file_path ~config_root ~id:"review") toml;
  let patch = Result.get_ok (Patchbay_toml.parse_toml ~id:"review" toml) in
  let event = Patchbay_producer.envelope
      (Tool_settled {event_id="independent"; tool_name="inspect"; outcome=Succeeded; actor=None}) in
  let step st env =
    E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true)
      ~rosters:[{group_id=gid; members=["rev-a", E.Member_idle; "rev-b", E.Member_busy]}]
      ~owner_of_subject:(fun ~subject_key:_ -> None) st env in
  let st, effects = step E.empty_state event in
  let causes = match effects with
    | [E.Wake_keeper w] -> E.admitted_causes ~keeper_name:"rev-a" ~active:true (E.receipt_of_wake w)
    | _ -> Alcotest.fail "expected the first wake for rev-a" in
  let pending, _ = step st {event with event_id="after-a"; causes} in
  Alcotest.(check int) "B is busy so its input waits" 1 (List.length (E.group_inbox ~group_id:gid pending));
  write_raw (Patchbay_runtime.state_file_path ~config_root) (Yojson.Safe.to_string (E.state_to_yojson pending));
  set_member "rev-b" false;
  Patchbay_runtime.on_group_membership_changed ~config;
  Patchbay_runtime.on_group_membership_changed ~config;
  let after = read_raw (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string
    |> E.state_of_yojson |> Result.get_ok in
  Alcotest.(check int) "the current group's inbox emptied" 0 (List.length (E.group_inbox ~group_id:gid after));
  List.iter (fun name -> Alcotest.(check int) (name ^ " retained exactly one receipt") 1
      (List.length (pending_lines ~config name))) ["stall-reader";"idle-reader"];
  Alcotest.(check int) "the already visited A was never scheduled again" 0 (List.length (read_schedules config))

let test_on_keeper_idle_drains_group_inbox () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "rev-a.toml")
    "[keeper]\nname = \"rev-a\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  write_raw state_path
    {|{
        "version": 3,
        "goal_inputs": [],
        "last_goal_event": null,
        "task_outputs": [],
        "routed_task_sequence": 0,
        "last_task_input": null,
        "pending_sources": [],
        "code_sources": [],
        "code_turns": [],
        "pending_deliveries": [],
        "next_seq": 2,
        "join_arrivals": [],
        "sample_hold_digests": [],
        "stall_announcements": [],
        "cable_activity": [],
        "group_rr_cursor": [],
        "group_inboxes": [
          {
            "group_id": "reviewers",
            "items": [
              {
                "item_id": "item-1",
                "group_id": "reviewers",
                "envelope": {
                  "event_id": "ev-inbox-1",
                  "source": "domain:tasks",
                  "subject_key": "task-99",
                  "fact": { "kind": "task_submitted" },
                  "refs": [],
                  "actor": "author-b"
                },
                "wake": "now",
                "exclude_actor": "author-b",
                "patch_id": "review-loop",
                "cable_id": "c-rev"
              }
            ]
          }
        ]
      }|};
  let now = 1_700_000_600.0 in
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
  let schedules = read_schedules config in
  Alcotest.(check int) "drained inbox item enqueues 1 wake" 1
    (List.length schedules);
  let gid =
    match Patchbay_first_class.validate_slug "reviewers" with
    | Ok g -> g
    | Error e -> Alcotest.fail e
  in
  let after_state =
    match Patchbay_engine.state_of_yojson (Yojson.Safe.from_string (read_raw state_path)) with
    | Ok st -> st
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int)
    "group inbox empty after drain" 0
    (List.length (Patchbay_engine.group_inbox after_state ~group_id:gid))

let test_corrupt_state_refused_without_overwrite () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  let corrupt = "{corrupt-patchbay-state" in
  write_raw state_path corrupt;
  let env : Patchbay_signal.trigger_envelope =
    { causes = [];
      event_id = "ev-corrupt";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [];
      actor = None;
    }
  in
  (* Fast path: with 0 enabled patches, emit_trigger skips locking/reading
     patchbay-state.json and returns Ok [] without touching the corrupt file. *)
  (match Patchbay_runtime.emit_trigger ~config ~now:1_700_000_100.0 env with
  | Ok [] -> ()
  | Ok (_ :: _) -> Alcotest.fail "expected empty effects with 0 enabled patches"
  | Error error ->
      Alcotest.failf "expected fast-path Ok [] with 0 enabled patches, got %s"
        (Patchbay_runtime.emit_error_to_string error));
  Alcotest.(check string)
    "corrupt file untouched on fast path" corrupt (read_raw state_path);
  (* Once at least one enabled patch exists, corrupt state is refused without
     overwriting patchbay-state.json. *)
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "corrupt-check.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Corrupt Check\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n";
  (match Patchbay_runtime.emit_trigger ~config ~now:1_700_000_100.0 env with
  | Error { refusal = Patchbay_runtime.State_malformed; _ } -> ()
  | Error
      {
        refusal =
          ( Patchbay_runtime.State_lock_failed | Patchbay_runtime.State_unreadable
          | Patchbay_runtime.State_unsaved | Patchbay_runtime.Task_input_unavailable
          | Patchbay_runtime.Routing_inputs_unavailable | Patchbay_runtime.Webhook_input_unavailable
          | Patchbay_runtime.Terminal_routes_unavailable | Patchbay_runtime.Addon_output_unavailable
          | Patchbay_runtime.Keeper_recipient_unavailable ) as refusal;
        _;
      } ->
      Alcotest.failf "expected state_malformed, got %s"
        (Patchbay_runtime.emit_refusal_to_string refusal)
  | Ok _ -> Alcotest.fail "expected Error on corrupt patchbay-state.json");
  Alcotest.(check string) "corrupt file untouched" corrupt (read_raw state_path)

let test_concurrent_emit_trigger_fibers () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "concurrent.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Concurrent\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-conc\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let tasks =
    List.init 4 (fun i () ->
        let task_id = Printf.sprintf "task-conc-%d" i in
        let env : Patchbay_signal.trigger_envelope =
          { causes = [];
            event_id = Printf.sprintf "ev-conc-%d" i;
            source = Patchbay_first_class.Mod_tasks;
            subject_key = task_id;
            fact = Patchbay_signal.Task_submitted;
            refs =
              [
                {
                  Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
                  id = task_id;
                  revision_digest = "rev-1";
                };
              ];
            actor = Some "worker-1";
          }
        in
        match
          Patchbay_runtime.emit_trigger ~config
            ~now:(1_700_000_200.0 +. float_of_int i)
            env
        with
        | Ok (_ :: _) -> ()
        | Ok [] -> Alcotest.failf "expected dispatched effect for %s" task_id
        | Error error ->
            Alcotest.failf "concurrent emit_trigger failed for %s: %s" task_id
              (Patchbay_runtime.emit_error_to_string error))
  in
  Eio.Fiber.all tasks;
  let carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"watcher"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int)
    "all 4 concurrent carry receipts preserved without lost update" 4
    (List.length (read_carry_items carry_path))

let test_install_chains_prior_task_transition_hook () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path = Filename.concat (Filename.concat config_root "patches") "hook.toml" in
  write_raw patch_path
    "[patch]\nname = \"Hook\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-hook\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-tool\"\nfrom = \"tool:demo_tool.out.succeeded\"\n\
     to = \"keeper:toolwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let prior_calls = ref 0 in
  let hook config observation =
    let prior = Atomic.exchange Workspace_hooks.observe_task_fn (fun _ _ -> incr prior_calls) in
    Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.observe_task_fn prior)
      (publish_committed_move config observation)
  in
  (* [install] chains once per process: a second call changes no hook and
     registers no second tool observer (one receipt per tool call below). *)
  Patchbay_runtime.register_active_config config;
  Patchbay_runtime.install ();
  let installed_hook = Atomic.get Workspace_hooks.prepare_task_publication_fn in
  Patchbay_runtime.install ();
  Alcotest.(check bool) "a second install changes no hook" true
    (Atomic.get Workspace_hooks.prepare_task_publication_fn == installed_hook);
  let move ~notes ~duration_ms =
    submitted_move ~notes ~duration_ms ~agent_name:"worker-1" ~task_id:"task-7"
      ()
  in
  hook config (move ~notes:"rev-1" ~duration_ms:120);
  Alcotest.(check int) "prior hook invoked once" 1 !prior_calls;
  let carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"watcher"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  let items1 = read_carry_items carry_path in
  Alcotest.(check int) "initial submission wrote 1 receipt" 1
    (List.length items1);
  (* Held revisions are digests of a move's details JSON. For this move that
     JSON is {"from_status":"in_progress","to_status":"awaiting_verification",
     "from_performer":"worker-1","to_performer":"worker-1","notes":"rev-1",
     "duration_ms":120}, and its digest is the action tag, then the SHA-256 of
     the length-prefixed task id, action tag and canonical JSON (keys sorted,
     duration_ms dropped). *)
  let digest_of_json_details =
    "submit_for_verification:\
     6232378eb34fedaa8b3a4e451f011b8d2a0d5f3a2252fec1fc5ebb03cdd0b7aa"
  in
  (match items1 with
  | [ receipt ] -> (
      match json_list (json_member "refs" receipt) with
      | [ task_ref ] ->
          Alcotest.(check string)
            "a typed move digests to what its JSON details digested to"
            digest_of_json_details
            (json_string (json_member "revision_digest" task_ref))
      | refs ->
          Alcotest.failf "expected one task ref, got %d" (List.length refs))
  | items -> Alcotest.failf "expected one receipt, got %d" (List.length items));
  (* The same move with another duration must yield the exact same
     revision_digest so Sample & Hold suppresses duplicate wakes. *)
  hook config (move ~notes:"rev-1" ~duration_ms:999);
  Alcotest.(check int) "prior hook invoked twice" 2 !prior_calls;
  Alcotest.(check int)
    "duplicate task transition suppressed by Sample & Hold" 1
    (List.length (read_carry_items carry_path));
  (* Changed semantic notes must advance revision_digest and deliver. *)
  hook config (move ~notes:"rev-2" ~duration_ms:150);
  Alcotest.(check int) "prior hook invoked thrice" 3 !prior_calls;
  let items2 = read_carry_items carry_path in
  Alcotest.(check int)
    "updated task transition advances Sample & Hold" 2 (List.length items2);
  let d1 = json_string (json_member "revision_digest" (List.nth items2 0)) in
  let d2 = json_string (json_member "revision_digest" (List.nth items2 1)) in
  Alcotest.(check bool)
    "distinct semantic details yield distinct digests" true
    (not (String.equal d1 d2));
  (* Tool_result.Deferred must NOT collapse into Tool_succeeded. *)
  let tool_carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"toolwatch"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  let deferred_res =
    Tool_result.make_deferred ~tool_name:"demo_tool"
      ~start_time:(Tool_timing.start ()) ()
  in
  Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
    (Some deferred_res);
  Alcotest.(check bool)
    "Deferred tool result does not trigger out.succeeded" false
    (Sys.file_exists tool_carry_path);
  let ok_res =
    Tool_result.make_ok ~tool_name:"demo_tool"
      ~start_time:(Tool_timing.start ()) ()
  in
  Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled (Some ok_res);
  Alcotest.(check int)
    "Completed tool result triggers out.succeeded" 1
    (List.length (read_carry_items tool_carry_path))

let test_tool_dispatch_async_under_root_switch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "async-tool.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Async Tool\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-async-tool\"\nfrom = \"tool:async_tool.out.succeeded\"\n\
     to = \"keeper:asyncwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"asyncwatch"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  let eio_snap = Eio_context.snapshot_state () in
  (* Capture after [install]: it chains once per process, so putting back
     hooks captured before it could unchain the cases after this one. *)
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state eio_snap;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      Eio.Switch.run (fun sw ->
          Eio_context.set_switch sw;
          let ok_res =
            Tool_result.make_ok ~tool_name:"async_tool"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res);
          (* Drainer yields before running file I/O, so caller returns first. *)
          Alcotest.(check bool)
            "observer returns before background carry write" false
            (Sys.file_exists carry_path));
      Alcotest.(check int)
        "background drainer persisted first carry receipt" 1
        (List.length (read_carry_items carry_path));
      (* A subsequent root switch spawns a fresh drainer cleanly. *)
      Eio.Switch.run (fun sw2 ->
          Eio_context.set_switch sw2;
          let ok_res2 =
            Tool_result.make_ok ~tool_name:"async_tool"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res2));
      Alcotest.(check int)
        "fresh switch drainer persisted second carry receipt" 2
        (List.length (read_carry_items carry_path)))

let test_runtime_heard_at_keeper_and_group_jacks () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\ninstructions = \"build\"\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "heard-live.toml")
    "[patch]\nname = \"Live Heard-At\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-k-sub\"\nfrom = \"keeper:builder-a.out.task_submitted\"\n\
     to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-g-sub\"\nfrom = \"group:builders.out.task_submitted\"\n\
     to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-g-verdict\"\n\
     from = \"group:builders.out.verdict_approved\"\n\
     to = \"keeper:lead.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      let task_id, verification_id = review_task config in
      (* Both keeper:builder-a and group:builders cables match, but reviewer is
         woken at most once for that event_id. *)
      Alcotest.(check int)
        "reviewer woken once across keeper+group cables" 1
        (List.length (read_schedules config));
      decide_task config ~task_id ~verification_id ~verdict:Masc_domain.Verdict_approved;
      let lead_carry =
        match
          Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"lead"
        with
        | Ok p -> p
        | Error e -> Alcotest.fail e
      in
      Alcotest.(check int)
        "verdict producer fires group:builders.out.verdict_approved" 1
        (List.length (read_carry_items lead_carry)))

(* Task creation tells its observers after every lock it held is released.
   The patchbay is one observer, and it never decides whether a Task is
   created. *)

let task_ids_in_backlog config =
  List.map (fun (t : Masc_domain.task) -> t.id) (Workspace.read_backlog config).tasks

let create_one ?created_by config title =
  match
    Workspace.add_task_with_result ?created_by config ~title ~priority:2
      ~description:""
  with
  | Ok created -> created.Workspace.task_id
  | Error err ->
      Alcotest.failf "add_task_with_result: %s"
        (Workspace.add_task_error_to_string err)

let create_batch ?created_by config titles =
  match
    Workspace.batch_add_tasks_with_contracts_result ?created_by config
      (List.map (fun title -> (title, 2, "", None, None)) titles)
  with
  | Ok created -> created.Workspace.task_ids
  | Error err ->
      Alcotest.failf "batch_add_tasks_with_contracts_result: %s"
        (Workspace.batch_add_tasks_error_to_string err)

(* The Keepers the schedule store holds a wake for, sorted. *)
let woken_keepers config =
  read_schedules config
  |> List.map (fun (r : Schedule_domain.schedule_request) ->
         Schedule_domain.payload_to_yojson r.payload
         |> json_member "body" |> json_member "keeper_name" |> json_string)
  |> List.sort String.compare

(* A Task move goes to the owner the move committed. The backlog here
   already names another owner, as it does when a later move of the Task
   committed before this one was observed. *)
let test_a_move_goes_to_the_owner_it_committed () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        (Printf.sprintf
           "[keeper]\nname = \"%s\"\ngroup = \"builders\"\ninstructions = \"build\"\n"
           name))
    [ "builder-a"; "builder-b" ];
  let task_id = create_one config "owned task" in
  (match Workspace.claim_task_r config ~agent_name:"builder-b" ~task_id () with
  | Ok _ -> ()
  | Error err ->
      Alcotest.failf "claim: %s" (Masc_domain.masc_error_to_string err));
  write_carry_patch ~config_root ~name:"owner"
    [
      "[[cables]]\nid = \"c-owner\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"group:builders.in.route_owner\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n";
    ];
  with_installed_runtime ~config (fun () ->
      publish_committed_move
        config
        (submitted_move ~agent_name:"builder-a" ~task_id ()) ());
  Alcotest.(check (list string))
    "the wake goes to the submitter the move names, not to the owner the \
     backlog names now"
    [ "builder-a" ] (woken_keepers config)

let with_created_observer observer f =
  let saved = Atomic.get Workspace_hooks.observe_task_created_fn in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.observe_task_created_fn saved)
    (fun () ->
      Atomic.set Workspace_hooks.observe_task_created_fn observer;
      f ())

(* What runs when the patchbay is not installed: an observer that only
   counts. *)
let test_a_task_is_created_with_no_patchbay () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let calls = ref 0 in
  with_created_observer
    (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ -> incr calls)
    (fun () ->
      let single = create_one ~created_by:"coordinator" config "one" in
      let batch = create_batch ~created_by:"coordinator" config [ "two"; "three" ] in
      Alcotest.(check (list string))
        "backlog" (single :: batch) (task_ids_in_backlog config);
      Alcotest.(check int) "one observer call per Task" 3 !calls)

let test_a_task_is_created_when_its_observer_raises () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let heard = ref [] in
  with_created_observer
    (fun _config ~created_by:_ ~task_id ~goal_id:_ ->
      heard := task_id :: !heard;
      failwith "observer down")
    (fun () ->
      let single = create_one ~created_by:"coordinator" config "one" in
      let batch = create_batch ~created_by:"coordinator" config [ "two"; "three" ] in
      Alcotest.(check (list string))
        "backlog" (single :: batch) (task_ids_in_backlog config);
      Alcotest.(check (list string))
        "every Task reached the observer once" (single :: batch)
        (List.rev !heard))

let test_a_cancellation_from_the_observer_propagates () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  with_created_observer
    (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ ->
      raise (Eio.Cancel.Cancelled Exit))
    (fun () ->
      (match
         Workspace.add_task_with_result config ~title:"one" ~priority:2
           ~description:""
       with
      | exception Eio.Cancel.Cancelled _ -> ()
      | Ok _ | Error _ -> Alcotest.fail "the cancellation did not propagate");
      Alcotest.(check int)
        "the Task was committed before its observer ran" 1
        (List.length (task_ids_in_backlog config)))

(* Two workers in group [workers], and a patch whose cable wakes one of them
   when [coordinator] creates a Task. *)
let write_hand_out ~base_path ~config_root =
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "workers.toml")
    "[group]\nname = \"Workers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        (Printf.sprintf
           "[keeper]\nname = \"%s\"\ngroup = \"workers\"\ninstructions = \"work\"\n"
           name))
    [ "worker-a"; "worker-b" ];
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "hand-out.toml")
    "[patch]\nname = \"Hand Out\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"created-to-workers\"\n\
     from = \"keeper:coordinator.out.task_created\"\n\
     to = \"group:workers.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n"

let test_a_task_the_coordinator_creates_wakes_one_worker () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  (* The hook [install] puts in place, on a counting hook. Setting it directly
     checks the chaining whichever test installed first. *)
  let prior_calls = ref 0 in
  Patchbay_runtime.install ();
  with_created_observer
    (Patchbay_runtime.chain_task_created
       (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ -> incr prior_calls))
    (fun () ->
      let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
      Alcotest.(check int) "one worker woken" 1 (List.length (woken_keepers config));
      let (_ : string) = create_one ~created_by:"worker-a" config "own work" in
      let (_ : string) = create_one config "no creator" in
      Alcotest.(check int) "no one else woken" 1 (List.length (woken_keepers config));
      let (_ : string list) =
        create_batch ~created_by:"coordinator" config [ "first"; "second" ]
      in
      let woke = woken_keepers config in
      Alcotest.(check int)
        "each Task of a batch wakes a worker" 3 (List.length woke);
      Alcotest.(check (list string))
        "the workers take turns" [ "worker-a"; "worker-b" ]
        (List.sort_uniq String.compare woke);
      Alcotest.(check int) "the replaced hook ran once per Task" 5 !prior_calls)

(* [install] puts the creation hook in place: with nothing else set, a Task
   the coordinator creates wakes a worker. *)
let test_install_routes_a_created_task () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  with_installed_runtime ~config (fun () ->
      let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
      Alcotest.(check int) "one worker woken" 1 (List.length (woken_keepers config)))

(* A worker the engine does not admit by its owner, such as a definition
   nobody owns, never runs. Under a host-tool access the engine admits no
   name: the Task the coordinator creates wakes no worker and waits in the
   group inbox for one that runs. *)
let test_a_worker_the_engine_does_not_admit_takes_no_work () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  with_installed_runtime ~config (fun () ->
      Runtime_account_access.For_testing.with_published
        (Runtime_account_access.Host_tool { base_path })
        (fun () ->
          let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
          ()));
  Alcotest.(check (list string)) "no worker woken" [] (woken_keepers config);
  let workers =
    match Patchbay_first_class.validate_slug "workers" with
    | Ok g -> g
    | Error e -> Alcotest.fail e
  in
  let state =
    match
      Patchbay_engine.state_of_yojson
        (Yojson.Safe.from_string
           (read_raw (Patchbay_runtime.state_file_path ~config_root)))
    with
    | Ok st -> st
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int) "the Task waits in the group inbox" 1
    (List.length (Patchbay_engine.group_inbox state ~group_id:workers))

(* An authorization zone whose log another writer moved: the next commit
   finds the end moved and stops the log, so the zone cannot be trusted. *)
let stopped_zone ~root ~config_dir =
  let ok what = function
    | Ok value -> value
    | Error (_ : Authz_id.error) -> Alcotest.failf "%s refused" what
  in
  let base = Filename.concat root "zone" in
  mkdir_p base;
  let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
  let now_ms () = 1_700_000_000_000 in
  (match
     Authz_bootstrap.fresh_bootstrap
       { Authz_bootstrap.base_path = base
       ; config_dir = Some config_dir
       ; external_store = store
       ; workspace_id = ok "workspace id" (Authz_types.Workspace_id.of_string "workspace-1")
       ; now_ms
       }
   with
   | Ok (_ : Authz_bootstrap.completed) -> ()
   | Error error ->
       Alcotest.failf "bootstrap refused: %s" (Authz_bootstrap.error_to_string error));
  let log_path = Authz_log.path_of_base_path ~base_path:base in
  let zone =
    match Authz_zone.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store with
    | Ok zone -> zone
    | Error error ->
        Alcotest.failf "zone not opened: %s" (Authz_zone.open_error_to_string error)
  in
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 log_path (fun oc ->
      output_string oc "{}\n");
  let body =
    match
      Authz_invite_event.to_body
        (Authz_invite_event.Issued
           { invite_id = ok "invite id" (Authz_types.Invite_id.of_string "invite-late")
           ; token_digest = Authz_invite_event.Token_digest.of_token "late-token"
           ; expires_at_ms = now_ms () + 60_000
           ; role = Authz_invite_event.Admin
           })
    with
    | Ok body -> body
    | Error (_ : Authz_body.error) -> Alcotest.fail "invitation body refused"
  in
  (match
     Authz_zone.commit zone
       { Authz_zone.author = Authz_records.Author.Local_operator
       ; kind = Authz_record.Kind.Invite
       ; body
       }
   with
   | Ok (_ : Authz_zone.committed) ->
       Alcotest.fail "the zone wrote over a log another writer moved"
   | Error (_ : Authz_zone.error) -> ());
  (match Authz_zone.read zone with
   | Error (_ : Authz_zone.uncertain) -> ()
   | Ok (_ : Authz_zone.trusted) -> Alcotest.fail "the zone is trusted after its log moved");
  (zone, base)

(* While the zone cannot be trusted the engine refuses every turn, and a
   Keeper may turn out unowned once it can be trusted again. A member whose
   turn ends then takes nothing from the group inbox: the item stays for a
   member that runs, and no wake is queued. *)
let test_an_uncertain_zone_leaves_the_group_inbox () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "rev-a.toml")
    "[keeper]\nname = \"rev-a\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  let module E = Patchbay_engine in
  let gid = Result.get_ok (Patchbay_first_class.validate_slug "reviewers") in
  let inboxes = Yojson.Safe.from_string {|[
          {
            "group_id": "reviewers",
            "items": [
              {
                "item_id": "item-1",
                "group_id": "reviewers",
                "envelope": {
                  "event_id": "ev-inbox-1",
                  "source": "domain:tasks",
                  "subject_key": "task-99",
                  "fact": { "kind": "task_submitted" },
                  "refs": [],
                  "actor": "author-b"
                },
                "wake": "now",
                "exclude_actor": "author-b",
                "patch_id": "review-loop",
                "cable_id": "c-rev"
              }
            ]
          }
        ]|} in
  let fields = E.state_to_yojson E.empty_state |> Yojson.Safe.Util.to_assoc in
  let state = E.state_of_yojson (`Assoc (("group_inboxes", inboxes) :: ("next_seq", `Int 2)
      :: (fields |> List.remove_assoc "group_inboxes" |> List.remove_assoc "next_seq"))) |> Result.get_ok in
  let close = Patchbay_producer.envelope (Keeper_turn_closed {event_id="zone-close";keeper_name="rev-a"}) in
  let check : E.group_idle_check = {group=gid;keeper="rev-a";close_id=close.event_id} in
  let state = E.enqueue_idle_check state check ~now:1. ~order:E.Independent_source
      ~required_board:[] ~required_measurements:[] ~code_turn_ref:None close in
  write_raw state_path (Yojson.Safe.to_string (E.state_to_yojson state));
  let private_root = Unix.realpath base_path in
  let home = Filename.concat private_root "owner-home" in
  (* Test writes under HOME are refused, even when HOME is private. XDG
     configuration is independently writable in the same isolated workspace. *)
  let xdg = Filename.concat private_root "owner-config" in
  Unix.mkdir home 0o700;
  Unix.mkdir xdg 0o700;
  let zone, zone_base =
    Masc_test_deps.with_process_env "HOME" (Some home) (fun () ->
      Masc_test_deps.with_process_env "XDG_CONFIG_HOME" (Some xdg) (fun () ->
        (* Bootstrap receives the resolved installation directory, just as
           server startup does; [None] does not ask it to read HOME/XDG. *)
        let config_dir = match Env_config_core.masc_config_dir_opt () with
          | Some dir -> dir
          | None -> Alcotest.fail "the private config home did not resolve" in
        Alcotest.(check string) "bootstrap uses only the private config home"
          (Filename.concat xdg "masc") config_dir;
        stopped_zone ~root:base_path ~config_dir)) in
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Multi_account
       { zone; base_path = zone_base; now = (fun () -> 1_700_000_600.0) })
    (fun () ->
      Patchbay_runtime.on_keeper_idle ~config ~now:1_700_000_600.0
        ~keeper_name:"rev-a" ();
      Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
  Alcotest.(check int) "no wake is queued" 0 (List.length (read_schedules config));
  let after_state =
    match Patchbay_engine.state_of_yojson (Yojson.Safe.from_string (read_raw state_path)) with
    | Ok st -> st
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int) "the original idle check awaits an authoritative owner"
    1 (List.length (E.pending_idle_checks after_state));
  Alcotest.(check int)
    "the item stays in the group inbox" 1
    (List.length (Patchbay_engine.group_inbox after_state ~group_id:gid));
  write_raw (Filename.concat keepers_dir "rev-b.toml")
    "[keeper]\nname=\"rev-b\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n";
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:["rev-b"] (fun _ ->
    Patchbay_runtime.on_group_membership_changed ~config;
    Alcotest.(check (list string)) "the membership change itself dispatches the waiting item"
      ["rev-b"] (woken_keepers config);
    Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
  Alcotest.(check (list string)) "after an authoritative roster returns the original item wakes its live member"
    ["rev-b"] (woken_keepers config)

(* The dataset frames an observer hears while [f] runs, oldest first. *)
let observed_dataset_frames ~id f =
  let heard = ref [] in
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Masc.Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields
             = Some (`String Masc.Workspace_dataset_event.event_type) ->
          heard := fields :: !heard
      | _ -> ())
    ();
  Fun.protect
    ~finally:(fun () -> Masc.Sse.unsubscribe_external id)
    (fun () ->
      f ();
      List.rev !heard)

let task_submitted_envelope ~event_id : Patchbay_signal.trigger_envelope =
  { causes = [];
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key = "task-7";
    fact = Patchbay_signal.Task_submitted;
    refs = [];
    actor = None;
  }

(* A pass that fires tells the observers to read the patchbay again, in the
   frame every observer reader admits. A pass with no patch tells nothing. *)
let test_a_pass_that_fires_announces_the_patchbay () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let now = 1_700_000_200.0 in
  let quiet =
    observed_dataset_frames ~id:"patchbay-announce-quiet" (fun () ->
        match
          Patchbay_runtime.emit_trigger ~config ~now
            (task_submitted_envelope ~event_id:"ev-quiet")
        with
        | Ok [] -> ()
        | Ok (_ :: _) -> Alcotest.fail "no patch, yet the pass fired"
        | Error err ->
            Alcotest.failf "emit_trigger failed: %s"
              (Patchbay_runtime.emit_error_to_string err))
  in
  Alcotest.(check int) "no patch: nothing announced" 0 (List.length quiet);
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "announce.toml")
    "[patch]\nname = \"Announce\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-carry\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let fired =
    observed_dataset_frames ~id:"patchbay-announce-fired" (fun () ->
        match
          Patchbay_runtime.emit_trigger ~config ~now
            (task_submitted_envelope ~event_id:"ev-fired")
        with
        | Ok [ _ ] -> ()
        | Ok effects ->
            Alcotest.failf "expected one wake, got %d" (List.length effects)
        | Error err ->
            Alcotest.failf "emit_trigger failed: %s"
              (Patchbay_runtime.emit_error_to_string err))
  in
  match fired with
  | [ fields ] ->
      Alcotest.(check bool)
        "the frame names the patchbay dataset" true
        (Masc.Workspace_dataset_event.of_fields fields
         = Ok Masc.Workspace_dataset_event.Patchbay);
      Alcotest.(check bool)
        "every observer reader admits it" true
        (Masc.Sse.event_visibility (`Assoc fields) = Masc.Sse.Unrestricted)
  | frames ->
      Alcotest.failf "expected one announcement, heard %d" (List.length frames)

let test_delivery_retry_announcements () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let module E = Patchbay_engine in
  let keepers = [ "alpha"; "beta" ] in
  let envelope = task_submitted_envelope ~event_id:"retry-event" in
  let wake keeper_name =
    E.Wake_keeper
      { keeper_name; wake = Patchbay_first_class.Wake_carry; envelope;
        patch_id = "retry"; cable_id = keeper_name; endpoints = None; also_via = []; active_via = [] }
  in
  let staged, _ =
    E.stage_deliveries ~now:1. ~due_for:(fun _ -> None) E.empty_state
      (List.map wake keepers)
  in
  let path = Patchbay_runtime.state_file_path ~config_root in
  write_raw path (Yojson.Safe.to_string (E.state_to_yojson staged));
  let pending () =
    read_raw path |> Yojson.Safe.from_string |> E.state_of_yojson
    |> Result.get_ok |> E.pending_deliveries
  in
  let retry label count =
    let frames =
      observed_dataset_frames ~id:"patchbay-retry" (fun () ->
          match Patchbay_runtime.retry_pending_deliveries ~config with
          | Ok () -> ()
          | Error err -> Alcotest.fail (Patchbay_runtime.emit_error_to_string err))
      |> List.filter (fun fields ->
          Masc.Workspace_dataset_event.of_fields fields
          = Ok Masc.Workspace_dataset_event.Patchbay)
    in
    Alcotest.(check int) label count (List.length frames)
  in
  List.iter (fun name -> write_raw (carry_path ~config_root name) "{}") keepers;
  retry "two refusals share one announcement" 1;
  Alcotest.(check (list bool)) "both refusals are durable" [ true; true ]
    (List.map (fun (row : E.pending_delivery) ->
         match row.status with
         | E.Receiver_refused _ -> true
         | Ready | Addon_act_held _ | Awaiting_receipt _ | Outcome_unknown _ -> false) (pending ()));
  retry "same refusals stay quiet" 0;
  List.iter (fun name -> Sys.remove (carry_path ~config_root name)) keepers;
  retry "two acknowledgements share one announcement" 1;
  Alcotest.(check int) "acknowledged rows leave the queue" 0 (List.length (pending ()));
  retry "empty queue stays quiet" 0;
  List.iter (fun name ->
      check_receipt_ids "each receiver took custody once" [ name, envelope.event_id ]
        (pending_receipt_ids ~config_root name)) keepers

(* A batch hears each Task's Goal as the link stores it: trimmed, and none for
   a blank id. *)
let test_a_batch_announces_each_goal_trimmed () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let heard = ref [] in
  with_created_observer
    (fun _config ~created_by:_ ~task_id:_ ~goal_id ->
      heard := goal_id :: !heard)
    (fun () ->
      match
        Workspace.batch_add_tasks_with_contracts_result config
          [
            ("padded", 2, "", None, Some " goal-a ");
            ("blank", 2, "", None, Some "  ");
            ("loose", 2, "", None, None);
          ]
      with
      | Ok (_ : Workspace.batch_add_tasks_success) ->
          Alcotest.(check (list (option string)))
            "goals heard" [ Some "goal-a"; None; None ] (List.rev !heard)
      | Error err ->
          Alcotest.failf "batch_add_tasks_with_contracts_result: %s"
            (Workspace.batch_add_tasks_error_to_string err))

(* A Task created under a Goal carries a pointer at it, so a goal filter on
   task_created hears the Tasks created under that Goal and no others. *)
let test_a_goal_filter_hears_tasks_created_under_its_goal () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "goal-watch.toml")
    "[patch]\nname = \"Goal Watch\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"goal-1-created\"\n\
     from = \"domain:tasks.out.task_created\"\n\
     to = \"keeper:planner.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-1\"\n\
     exclude_actor = false\n";
  let create ?goal_id title =
    match
      Workspace.add_task_with_result ?goal_id config ~title ~priority:2
        ~description:""
    with
    | Ok _ -> ()
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  Patchbay_runtime.install ();
  with_created_observer
    (Patchbay_runtime.chain_task_created
       (fun _config ~created_by:_ ~task_id:_ ~goal_id:_ -> ()))
    (fun () ->
      create ~goal_id:"goal-1" "under goal-1";
      Alcotest.(check (list string))
        "a Task created under goal-1 wakes the planner" [ "planner" ]
        (woken_keepers config);
      create ~goal_id:"goal-2" "under goal-2";
      create "under no Goal";
      Alcotest.(check (list string))
        "no other creation wakes the planner" [ "planner" ]
        (woken_keepers config))

(* A submission reads its Task's Goals from the link registry, so a goal
   filter on task_submitted hears a Task linked to that Goal, and a filter on
   another Goal does not. *)
let test_a_goal_filter_hears_a_submitted_task_linked_to_its_goal () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "goal-watch.toml")
    "[patch]\nname = \"Goal Watch\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"goal-1-submitted\"\n\
     from = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:planner.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-1\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"goal-2-submitted\"\n\
     from = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:auditor.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-2\"\n\
     exclude_actor = false\n";
  let task_id =
    match
      Workspace.add_task_with_result ~goal_id:"goal-1" config
        ~title:"under goal-1" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  with_installed_runtime ~config (fun () ->
      ignore (submit_for_review config ~producer:"builder" ~task_id));
  Alcotest.(check (list string))
    "only the goal-1 cable wakes its Keeper" [ "planner" ]
    (woken_keepers config)

(* A verdict reads its Task's Goals from the link registry too, so a goal
   filter on verdict_approved hears the approval of a Task linked to that
   Goal, and a filter on another Goal does not. *)
let test_a_goal_filter_hears_an_approved_task_linked_to_its_goal () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "goal-watch.toml")
    "[patch]\nname = \"Goal Watch\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"goal-1-approved\"\n\
     from = \"domain:verifier.out.verdict_approved\"\n\
     to = \"keeper:approver.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-1\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"goal-2-approved\"\n\
     from = \"domain:verifier.out.verdict_approved\"\n\
     to = \"keeper:auditor.in.inbox\"\nwake = \"now\"\nwhen = \"goal:goal-2\"\n\
     exclude_actor = false\n";
  let task_id =
    match
      Workspace.add_task_with_result ~goal_id:"goal-1" config
        ~title:"under goal-1" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  with_installed_runtime ~config (fun () ->
      let verification_id = submit_for_review config ~producer:"builder" ~task_id in
      decide_task config ~task_id ~verification_id ~verdict:Masc_domain.Verdict_approved);
  Alcotest.(check (list string))
    "only the goal-1 cable wakes its Keeper" [ "approver" ]
    (woken_keepers config)

let test_boot_nonce_event_ids_and_group_all_idle () =
  let is_lower_hex16 s =
    String.length s = 16
    && String.for_all
         (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
         s
  in
  Alcotest.(check bool)
    "boot_nonce is 16 lowercase hex chars" true
    (is_lower_hex16 Patchbay_runtime.boot_nonce);
  let n1 = Patchbay_runtime.fresh_boot_nonce () in
  let n2 = Patchbay_runtime.fresh_boot_nonce () in
  Alcotest.(check bool) "fresh nonce 1 is 16-hex" true (is_lower_hex16 n1);
  Alcotest.(check bool) "fresh nonce 2 is 16-hex" true (is_lower_hex16 n2);
  Alcotest.(check bool) "fresh nonces differ" false (String.equal n1 n2);
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "rev-a.toml")
    "[keeper]\nname = \"rev-a\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  write_raw (Filename.concat keepers_dir "rev-b.toml")
    "[keeper]\nname = \"rev-b\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "idle-watch.toml")
    "[patch]\nname = \"Group All Idle\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-all-idle\"\nfrom = \"group:reviewers.out.all_idle\"\n\
     to = \"keeper:coordinator.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let coord_carry =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"coordinator"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  (* Seed 1 pending work-stealing item excluded for rev-a. *)
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  write_raw state_path
    {|{
        "version": 3,
        "goal_inputs": [],
        "last_goal_event": null,
        "task_outputs": [],
        "routed_task_sequence": 0,
        "last_task_input": null,
        "pending_sources": [],
        "code_sources": [],
        "code_turns": [],
        "pending_deliveries": [],
        "next_seq": 2,
        "join_arrivals": [],
        "sample_hold_digests": [],
        "stall_announcements": [],
        "cable_activity": [],
        "group_rr_cursor": [],
        "group_inboxes": [
          {
            "group_id": "reviewers",
            "items": [
              {
                "item_id": "item-1",
                "group_id": "reviewers",
                "envelope": {
                  "event_id": "ev-q-1",
                  "source": "domain:tasks",
                  "subject_key": "task-101",
                  "fact": { "kind": "task_submitted" },
                  "refs": [],
                  "actor": "rev-a"
                },
                "wake": "now",
                "exclude_actor": "rev-a",
                "patch_id": "idle-watch",
                "cable_id": "c-rev"
              }
            ]
          }
        ]
      }|};
  let now = 1_700_000_900.0 in
  (* 1. rev-a is excluded from draining item-1, so inbox is non-empty -> no all_idle. *)
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
  Alcotest.(check bool)
    "non-empty inbox suppresses group all_idle" false
    (Sys.file_exists coord_carry);
  (* 2. rev-b drains item-1 and is woken for it -> still no all_idle on drain pass. *)
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
  Alcotest.(check bool)
    "draining inbox item suppresses group all_idle" false
    (Sys.file_exists coord_carry);
  (* 3. Now inbox is empty and both rev-a & rev-b are Member_idle -> emits Group_all_idle! *)
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
  Alcotest.(check bool)
    "empty inbox + all members idle emits Group_all_idle" true
    (Sys.file_exists coord_carry);
  match read_carry_items coord_carry with
  | [ row ] ->
      let ev_id = json_string (json_member "event_id" row) in
      let expected_prefix = "pb-" ^ Patchbay_runtime.boot_nonce ^ "-idle-" in
      Alcotest.(check bool)
        "event_id carries pb-<boot_nonce>-idle-<n> prefix" true
        (String.starts_with ~prefix:expected_prefix ev_id);
      Alcotest.(check string)
        "source is group:reviewers" "group:reviewers"
        (json_string (json_member "source" row));
      Alcotest.(check string)
        "fact is group_all_idle" "group_all_idle"
        (json_string (json_member "fact" row))
  | items ->
      Alcotest.failf "expected 1 carry item for coordinator, got %d"
        (List.length items)

let selected_origin selection =
  let source = selection.Keeper_event_queue_state.source in
  match Keeper_event_queue.scheduled_wake source with
  | Some { patchbay = Some receipt; _ } -> Some receipt.event.event_id
  | None | Some _ -> None

let submit_domain_task config ~keeper_name task_id =
  match Workspace_task.transition_task_r config ~agent_name:keeper_name ~task_id
      ~action:Masc_domain.Submit_for_verification
      ~prepare_verification_request:(fun ~task:_ ~assignee:_ ~verification_id:_ ~claim:_ -> Ok ())
      ~notes:"note:committed-output" () with
  | Ok _ -> () | Error e -> failwith (Masc_domain.masc_error_to_string e)

let crash_causal_turn base_path task_id =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config base_path in
  let keeper_name = "worker" in
  let call tool_name =
    Dispatch_caller.with_keeper keeper_name (fun () ->
      let result = Tool_dispatch.guarded_external_dispatch ~name:tool_name
          ~schema:(`Assoc ["type", `String "object"]) ~args:(`Assoc [])
          ~handler:(fun ~name ~args:_ -> Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ()) () in
      assert (Tool_result.is_success result)) in
  with_installed_runtime ~config (fun () ->
    let selections = Result.get_ok (Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name) in
    let input = List.filter (fun s -> selected_origin s = Some "admitted-origin") selections in
    assert (List.length selections = 2 && List.length input = 1);
    let batch = Masc.Keeper_heartbeat_source_batch.of_selections input in
    let batch, _withdrawn = Result.get_ok (Masc.Keeper_heartbeat_source_batch.validate ~diagnostic:None
          ~standing:(fun selection -> Keeper_event_queue_persistence.admitted_selection_standing_result ~base_path ~keeper_name ~selection)
          batch) in
    Patchbay_runtime.with_turn_causality ~keeper_name (fun () ->
      let turn, _ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name
          ~turn:(turn_ref keeper_name) (Masc.Keeper_heartbeat_source_batch.selections batch) in
      assert (Patchbay_runtime.started_by_active_cable turn);
      call "before_task";
      ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
      let state_path = Patchbay_runtime.state_file_path
          ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path) in
      let saved = read_raw state_path in
      write_raw state_path "{broken";
      submit_domain_task config ~keeper_name task_id;
      let row = Option.get (Patchbay_task_input.head (Workspace_backlog.read_backlog config).patchbay_task_inputs) in
      assert (row.changed && row.input.actor = Some keeper_name
              && row.input.turn_ref = Some (Ids.Turn_ref.to_string (turn_ref keeper_name))
              && List.exists (fun r -> r.Patchbay_signal.root_event_id = "admitted-origin") row.input.causes);
      write_raw state_path saved;
      call "after_task";
      finish ~config keeper_name (Some Audit.Turn_substantive) turn;
      (* No switch finalizers, queue drain, or process-local continuation. *)
      Unix._exit 0))

let fusion_fixture_result ~keeper operation = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s for %s: %s" operation keeper detail

let with_fusion_fixture_reader ~config ~env ~sw keeper_name f =
  let module Registry = Masc.Keeper_registry.For_testing in
  let module Intake = Masc.Keeper_heartbeat_stimulus_intake in
  let ctx : _ Masc.Keeper_types_profile.context =
    {config; agent_name="fusion-fixture"; sw; clock=Eio.Stdenv.clock env; proc_mgr=None; net=None;
     publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider} in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String keeper_name])
    |> fusion_fixture_result ~keeper:keeper_name "read Keeper metadata" in
  (* Register in the process doing the intake. Registration restores the
     durable queue cell; authorization still comes from the account zone. *)
  ignore (Registry.register ~base_path:config.base_path keeper_name meta);
  Fun.protect ~finally:(fun () -> Registry.unregister ~base_path:config.base_path keeper_name) (fun () ->
    let intake () =
      let observed = Intake.heartbeat_event_intake ~ctx ~meta_after_triage:meta ~pending_board_events:[] in
      match observed.event_queue_intake_error with
      | Some reason -> Alcotest.failf "heartbeat intake for %s: %s" keeper_name (Intake.event_queue_intake_error_to_string reason)
      | None -> Masc.Keeper_heartbeat_source_batch.selections observed.source_batch in
    f intake)

let test_fusion_return_preserves_visited_work work () =
  let module R = Patchbay_fusion_receipt in
  let module Host = Masc.Patchbay_fusion_host in
  let module Intake = Masc.Keeper_heartbeat_stimulus_intake in
  with_workspace_env @@ fun ~env ~base_path ~config_root ~config ->
  Masc_test_deps.with_server_eio_ready @@ fun () ->
  let prior = Eio_context.snapshot_state () in
  let prior_clock = if Time_compat.has_clock () then Eio_context.get_clock_opt () else None in
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state prior;
    match prior_clock with Some clock -> Time_compat.set_clock clock | None -> Time_compat.clear_clock ()) (fun () ->
  Masc_test_deps.init_eio_clock env;
  let keeper_name = "worker" in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:[keeper_name; "observer"; "stall-reader"] @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  with_fusion_fixture_reader ~config ~env ~sw keeper_name @@ fun intake ->
  let task = create_one config "a real independent submission" in
  (match Workspace_task.claim_task_r config ~agent_name:keeper_name ~task_id:task ~auto_start:true () with
   | Ok _ -> () | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
  let goal,_,_ = Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "planner")
      ~title:"independent measurement" ~measure:Goal_measure_fixture.measure ~procedure:"observe" () |> Result.get_ok in
  ignore (Goal_store.flush_pending_events config |> Result.get_ok);
  let cable id from target = Printf.sprintf
      "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"now\"\nexclude_actor=false\n" id from target in
  let routes ~extra =
    write_raw (Filename.concat (Patchbay_toml.patches_dir ~config_root) "fusion-return.toml")
      ("[patch]\nname=\"Fusion return\"\ndescription=\"\"\nenabled=true\noperator_authority=true\n" ^
       cable "deliberate" "keeper:worker.out.turn_closed" "fusion:review.in.deliberate" ^
       cable "return" "fusion:review.out.degraded" "keeper:worker.in.inbox" ^
       (if extra then
          cable "new-return" "fusion:review.out.degraded" "keeper:worker.in.inbox" ^
          cable "one-way" "fusion:review.out.degraded" "keeper:observer.in.inbox"
        else "") ^
       carry_cable ~id:"stalled" ~from:"keeper:worker.out.stalled" ~to_:"keeper:stall-reader.in.inbox") in
  routes ~extra:false;
  let masc_dir = Workspace.masc_dir config in
  let requests () = R.request_ids ~masc_dir |> Result.get_ok in
  let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ =
    Alcotest.fail "an empty turn must degrade before a model is called" in
  let schedules_for keeper = read_schedules config |> List.filter (fun schedule ->
    Schedule_payload_projection.wake_keeper_name schedule = Some keeper) in
  let receipt schedule = Schedule_payload_projection.patchbay_wake_receipt schedule |> Result.get_ok |> Option.get in
  let roots_after_close = ref [] in
  let close ~number ~selected ~produce =
    let before = requests () in
    let turn = Ids.Turn_ref.make ~trace_id:"fusion-return" ~absolute_turn:number in
    Host.For_testing.with_compute compute (fun () ->
    with_installed_runtime ~config (fun () ->
      Patchbay_runtime.with_turn_causality ~keeper_name (fun () ->
        let started,block = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name ~turn selected in
        if selected <> [] then Alcotest.(check bool) "the selected Keeper sees its native degradation" true
          (Option.fold ~none:false ~some:(fun text -> String_util.contains_substring text "empty_payload_refs") block);
        (match produce with
         | `None -> ()
         | `Task -> submit_domain_task config ~keeper_name task
         | `Measurement ->
             ignore (Goal_measurement.record config ~goal_id:goal.id ~criterion_revision:goal.criterion_revision
               ~observed_value:"observed" ~evidence:"note:new observation" ~actor:(Goal_event_row.Keeper keeper_name) |> Result.get_ok));
        Alcotest.(check bool) "only a real domain commit creates new turn progress" (produce <> `None)
          (Patchbay_runtime.turn_has_committed_progress started);
        finish ~config keeper_name (Some Audit.Turn_substantive) started)));
    List.iter (fun selection ->
      match Intake.complete_selected_source ~config ~keeper_name ~selection |> Result.get_ok with
      | Some _ -> () | None -> Alcotest.fail "the original Fusion selection was not consumed") selected;
    let id = match List.filter (fun id -> not (List.mem id before)) (requests ()) with
      | [id] -> id | _ -> Alcotest.fail "one real close must retain one new native Fusion request" in
    let row = R.read_receipt ~masc_dir ~request_id:id |> Result.get_ok |> Option.get in
    let original = Option.get row.source_event in
    Alcotest.(check string) "the native request retains the actual closed turn" (Ids.Turn_ref.to_string turn) original.event_id;
    Alcotest.(check bool) "close has no fabricated content reference" true (original.refs=[]);
    roots_after_close := original.causes;
    id in
  let publish id =
    Host.For_testing.with_compute compute (fun () ->
      with_installed_runtime ~config (fun () -> Eio.Switch.run (fun sw ->
        Host.For_testing.run_once ~config ~sw ~net:(Eio.Stdenv.net env) ~compute ~request_id:id |> Result.get_ok)));
    Patchbay_runtime.retry_pending_deliveries ~config |> Result.get_ok;
    let stored = Fusion_evidence_store.read_terminal ~masc_dir ~run_id:id () |> Result.get_ok in
    Alcotest.(check bool) "the genuine native failure is retained" true
      (stored.record.body=Fusion_evidence_store.Degraded_terminal Empty_payload_refs);
    let row = R.read_receipt ~masc_dir ~request_id:id |> Result.get_ok |> Option.get in
    Alcotest.(check bool) "routing acknowledges the original native terminal" true
      (match row.phase with
       | Emitted {port=Emit_degraded;_} -> true
       | Emitted {port=Emit_settled;_} | Queued _ | Dispatched | Terminal_pending_emit _ -> false) in
  let select schedule =
    enqueue_causal_schedule ~base_path ~keeper_name schedule;
    let selected = intake () in
    Alcotest.(check int) "the real scheduled occurrence reaches Keeper intake" 1 (List.length selected);
    selected in
  let first = close ~number:1 ~selected:[] ~produce:`None in
  publish first;
  let first_schedule = match schedules_for keeper_name with [one] -> one | _ -> Alcotest.fail "first Fusion result did not wake its Keeper once" in
  let first_receipt = receipt first_schedule in
  let first_roots = Patchbay_engine.admitted_causes ~keeper_name ~active:true first_receipt in
  let selected = select first_schedule in
  if work = `New_route then routes ~extra:true;
  let produce = match work with `Empty | `New_route -> `None | `Task -> `Task | `Measurement -> `Measurement in
  let second = close ~number:2 ~selected ~produce in
  let return_visit : S.cable_visit = {patch_id="fusion-return";cable_id="return";recipient=Keeper_visit keeper_name} in
  Alcotest.(check bool) "the close preserves every admitted root and its exact recipient visits" true
    (List.for_all (fun root -> List.mem root !roots_after_close) first_roots);
  Alcotest.(check bool) "only committed work adds an unvisited root to the close" (produce <> `None)
    (List.exists (fun (root:S.causal_root) -> not (List.mem return_visit root.visits)) !roots_after_close);
  publish second;
  let expected_count = if work=`Empty then 1 else 2 in
  Alcotest.(check int) "empty feedback stops but independent work or a new route still arrives" expected_count
    (List.length (schedules_for keeper_name));
  if work <> `Empty then begin
    let next = schedules_for keeper_name |> List.find (fun schedule -> (receipt schedule).event.event_id=R.terminal_event_id second) in
    let next_receipt = receipt next in
    if work=`New_route then begin
      Alcotest.(check string) "the old return is held while the distinct cable delivers" "new-return" next_receipt.primary.ref_cable_id;
      Alcotest.(check int) "the old return is not smuggled in as another cable" 0 (List.length next_receipt.also_via);
      Alcotest.(check int) "a one-way result still reaches another recipient" 1 (List.length (schedules_for "observer"))
    end;
    let third = close ~number:3 ~selected:(select next) ~produce:`None in
    publish third;
    Alcotest.(check int) "the next empty close cannot create another wake through either visited return" 2
      (List.length (schedules_for keeper_name));
    if work=`New_route then Alcotest.(check int) "another recipient's unvisited one-way path remains deliverable" 2
      (List.length (schedules_for "observer"))
  end;
  let state = read_raw (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> Result.get_ok in
  Alcotest.(check bool) "no source is left spinning in the engine" true
    (Option.is_none (Patchbay_engine.first_source state));
  Alcotest.(check bool) "a returning result emits the Keeper's real stalled output" true
    (Sys.file_exists (carry_path ~config_root "stall-reader"));
  let before = schedules_for keeper_name |> List.length in
  List.iter publish (requests ());
  Alcotest.(check int) "recovery reuses the same retained results without another Keeper wake" before
    (List.length (schedules_for keeper_name)))

let read_selected_fusion base_path expected run_id =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let config = Workspace_utils.default_config base_path in
  let module Intake = Masc.Keeper_heartbeat_stimulus_intake in
  let module Queue = Masc.Keeper_registry_event_queue in
  let keeper_name = "active-reader" in
  with_fusion_fixture_reader ~config ~env ~sw keeper_name @@ fun intake ->
  let pending () = Queue.pending_selections_result ~base_path keeper_name
      |> fusion_fixture_result ~keeper:keeper_name "read pending selections" in
  let complete selection = Intake.complete_selected_source ~config ~keeper_name ~selection
      |> fusion_fixture_result ~keeper:keeper_name "complete selected source" in
  let ids rows = List.map (fun (row:Keeper_event_queue_state.pending_selection) -> row.source.post_id) rows in
  let selected = intake () in
  Alcotest.(check int) "one real schedule occurrence for the recipient" 1 (List.length selected);
  let original = List.hd selected in
  let context keeper sources =
    Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name:keeper ~turn:(turn_ref keeper) sources in
  let contains text key = Option.fold ~none:false ~some:(fun body -> String_util.contains_substring body key) text in
  let check_visible label visible text =
    Alcotest.(check bool) (label ^ " decision") visible (contains text expected);
    Alcotest.(check bool) (label ^ " request ID") visible (contains text run_id);
    Alcotest.(check bool) (label ^ " no source diagnostics") false (contains text "private-fusion-source") in
  check_visible "an earlier independent turn" false (snd (context "active-reader" []));
  check_visible "a different Keeper handed the selected occurrence" false (snd (context "outsider" selected));
  let failed,view = context keeper_name selected in
  check_visible "the original selected occurrence" true view;
  finish ~config keeper_name (Some Audit.Turn_failed) failed;
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let path = carry_path ~config_root keeper_name in
  let backup = path ^ ".original" in
  Unix.rename path backup;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename backup path) (fun () ->
    let unread,view = context keeper_name selected in
    check_visible "carry read failed after this exact occurrence was admitted" false view;
    finish ~config keeper_name (Some Audit.Turn_substantive) unread;
    Alcotest.(check bool) "a turn that missed its private result cannot ACK its selection" true
      (Option.is_none (complete original));
    let independent : Keeper_event_queue.stimulus =
      {post_id="independent-fusion-fixture"; payload=Bootstrap; urgency=Normal; arrived_at=t0} in
    Queue.enqueue_durable_result ~base_path keeper_name independent
    |> fusion_fixture_result ~keeper:keeper_name "enqueue independent work";
    let other = intake () in
    Alcotest.(check (list string)) "unrelated work can proceed while that result is unreadable"
      [independent.post_id] (ids other);
    (match complete (List.hd other) with
     | Some (Queue.Turn_source_acked (Queue.Acked _)) -> ()
     | Some (Queue.Turn_source_acked (Already_acked _ | Ack_committed_followup_failed _) | Turn_selection_withdrawn)
     | None -> Alcotest.fail "the independent input was not acknowledged");
    Alcotest.(check (list string)) "only the original occurrence remains pending" (ids selected) (ids (pending ())));
  let original_bytes = read_raw path in
  let doc = Yojson.Safe.from_string original_bytes in
  let set_field key value json =
    `Assoc ((key, value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc json)) in
  let row = match json_list (json_member "items" doc) with
    | [row] -> row
    | _ -> Alcotest.fail "the active occurrence should own exactly one result grant" in
  let primary = match json_list (json_member "cables" row) with
    | [primary] -> primary
    | _ -> Alcotest.fail "the active result should name its single cable" in
  let held label rows =
    write_raw path (Yojson.Safe.to_string (set_field "items" (`List rows) doc));
    Alcotest.(check (list string)) (label ^ " cannot start a turn") [] (ids (intake ()));
    Alcotest.(check bool) (label ^ " cannot settle the selection") true (Option.is_none (complete original));
    Alcotest.(check (list string)) (label ^ " retains the original occurrence") (ids selected) (ids (pending ())) in
  Fun.protect ~finally:(fun () -> write_raw path original_bytes) (fun () ->
    held "same local cable in a different patch"
      [set_field "cables" (`List [set_field "patch_id" (`String "another-patch") primary]) row];
    held "different carrier event" [set_field "event_id" (`String "another-event") row];
    held "different public references" [set_field "refs" (`List []) row];
    held "unreadable carrier fact" [set_field "fact" (`String "unknown") row];
    held "two copies claiming the same selection" [row; row]);
  let recovered = intake () in
  Alcotest.(check (list string)) "repair admits the same occurrence" (ids selected) (ids recovered);
  let turn,received = context "active-reader" recovered in
  check_visible "the repaired selection projects the result on its successful turn" true received;
  finish ~config "active-reader" (Some Audit.Turn_substantive) turn;
  check_visible "substantive turn acknowledged that grant" false (snd (context "active-reader" selected));
  Alcotest.(check (list string)) "intake recovers the completed grant without offering another turn" [] (ids (intake ()));
  Alcotest.(check (list string)) "the recovered completion consumes its original queue entry" [] (ids (pending ()));
  let passive,received = context "carry-reader" [] in
  check_visible "the selected carry recipient" true received;
  finish ~config "carry-reader" (Some Audit.Turn_substantive) passive;
  check_visible "carry consumption" false (snd (context "carry-reader" []))

let acquire_task_review ~masc_dir origin =
  let module F = Patchbay_fusion_receipt in
  let revision = S.envelope_revision_digest origin in
  let native = F.enqueue ~masc_dir ~patch_id:"input" ~cable_id:"deliberate" ~preset_slug:"review"
    ~subject_key:origin.subject_key ~input_revision_digest:revision ~inputs:[] ~event:origin |> Result.get_ok |> Option.get in
  ignore (Result.get_ok (F.acquire_dispatch ~masc_dir ~patch_id:native.patch_id ~cable_id:native.cable_id
    ~preset_slug:native.preset_slug ~subject_key:native.subject_key ~input_revision_digest:revision));
  native

let test_fusion_result_reaches_only_selected_keepers () =
  let module F = Patchbay_fusion_receipt in
  let module Evidence = Fusion_evidence_store in
  List.iter (fun settled -> with_workspace_env (fun ~env ~base_path ~config_root ~config ->
    let masc_dir = Workspace.masc_dir config in
    let origin = task_submitted ~event_id:"reviewed-input" ~task_id:"task-result" in
    let native = acquire_task_review ~masc_dir origin in
    let port,expected,stored = if settled then
      let open Fusion_types in
      let answer = "Keep the original conclusion." in
      let synthesis = {consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];
        blind_spots=[];resolved_answer=answer; decision=Answer answer} in
      let evidence : deliberation_evidence = {question="private-fusion-source question";
        panel=[Answered {model="panel";answer="private-fusion-source panel answer";usage=zero_usage}];
        judges=[Synthesized {role=Single;synthesis;usage=zero_usage}]; judge=Ok synthesis;
        judge_usage=zero_usage; tool_trace=empty_tool_trace; seat_routes=[]} in
      let _,stored = F.record_settled ~masc_dir ~request_id:native.request_id ~evidence |> Result.get_ok in
      "settled",answer,stored
    else
      let _,stored = F.record_degraded ~masc_dir ~request_id:native.request_id
        ~reason:(Evidence.Ref_resolution_failed {ref_kind="task";ref_id="private-fusion-source id";
                 detail="private-fusion-source diagnostics"}) |> Result.get_ok in
      "degraded","ref_resolution_failed",stored in
    let from = "fusion:review.out." ^ port in
    let active keeper = Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"now\"\n"
        keeper from ("keeper:" ^ keeper ^ ".in.inbox") in
    write_carry_patch ~config_root ~name:"result" [active "active-reader"; active "reassigned-reader";
      carry_cable ~id:"passive" ~from ~to_:"keeper:carry-reader.in.inbox"];
    with_installed_runtime ~config (fun () -> Eio.Switch.run (fun sw ->
      let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = Alcotest.fail "the persisted result was recomputed" in
      let publish () = Masc.Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net:(Eio.Stdenv.net env)
          ~compute ~request_id:native.request_id |> Result.get_ok in
      publish (); publish ()));
    Alcotest.(check (list string)) "both configured active recipients got a schedule"
      ["active-reader";"reassigned-reader"] (woken_keepers config);
    List.iter (fun (schedule:Schedule_domain.schedule_request) ->
      let payload = Schedule_domain.payload_to_yojson schedule.payload in
      Alcotest.(check bool) "the shared schedule contains no private result" false
        (String_util.contains_substring (Yojson.Safe.to_string payload) expected);
      enqueue_causal_schedule ~base_path ~keeper_name:(payload |> json_member "body" |> json_member "keeper_name" |> json_string) schedule)
      (read_schedules config);
    let active_file = carry_path ~config_root "active-reader" in
    Alcotest.(check int) "result bytes are published owner-only" 0o600 ((Unix.stat active_file).st_perm land 0o777);
    Alcotest.(check bool) "the private receipt also excludes raw responses and diagnostics" false
      (String_util.contains_substring (read_raw active_file) "private-fusion-source");
    Masc_test_rbac_fixture.with_fixture ~base_path (fun accounts ->
      Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
        ~keeper_id:"new-owner" ~engine_name:"carry-reader";
      let _,view = Patchbay_runtime.on_keeper_turn_started ~config ~keeper_name:"carry-reader" ~turn:(turn_ref "carry-reader") in
      Alcotest.(check bool) "the same name under another principal cannot consume the stored result" true (view=None);
      let keeper_name = "reassigned-reader" in
      Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id ~keeper_id:"replacement" ~engine_name:keeper_name;
      Eio.Switch.run @@ fun sw ->
      with_fusion_fixture_reader ~config ~env ~sw keeper_name @@ fun intake ->
      let pending () = Masc.Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name
        |> fusion_fixture_result ~keeper:keeper_name "read reassigned Keeper queue" in
      let old = pending () in
      Alcotest.(check int) "the old principal's original occurrence exists" 1 (List.length old);
      let _, view = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name ~turn:(turn_ref keeper_name) old in
      Alcotest.(check bool) "the reused name cannot read the prior principal's decision" true (view=None);
      Alcotest.(check int) "the new owner is free of the old schedule" 0 (List.length (intake ()));
      Alcotest.(check int) "a confirmed recipient change retires only the original occurrence" 0 (List.length (pending ())));
    write_raw (carry_path ~config_root "outsider") (read_raw active_file);
    let exe = Unix.realpath Sys.executable_name in
    let child = Unix.create_process exe [|exe;"--read-selected-fusion";base_path;expected;native.request_id|]
        Unix.stdin Unix.stdout Unix.stderr in
    (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED 0 -> () | _ -> Alcotest.fail "Keeper restart lost or disclosed the decision");
    write_carry_patch ~config_root ~name:"result" [carry_cable ~id:"forged" ~from ~to_:"keeper:forged-reader.in.inbox"];
    let preset = FC.validate_slug "review" |> Result.get_ok in
    let forged = Patchbay_producer.envelope (Fusion_finished {
      event_id="unrelated-occurrence";preset;subject_key=origin.subject_key;
      result=(if settled then S.Fusion_settled else S.Fusion_degraded);
      subject_ref=None;output_ref={kind=FC.Fusion_run_ref;id=native.request_id;revision_digest=stored.revision_digest};causes=[]}) in
    emit ~config ~now:t0 forged;
    Alcotest.(check bool) "reusing a genuine pointer on an unrelated terminal grants no result" false
      (Sys.file_exists (carry_path ~config_root "forged-reader")))) [true;false]

let test_repeated_submission_in_one_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let module E = Patchbay_engine in
  let keeper_name = "maker" in
  let start_task title =
    let task_id = create_one config title in
    Workspace_task.claim_task_r config ~agent_name:keeper_name ~task_id ~auto_start:true ()
    |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
    task_id in
  let original = start_task "submitted work" and other = start_task "fresh cause" in
  write_carry_patch ~config_root ~name:"review" [
    {|[[cables]]
id="submission"
from="domain:tasks.out.task_submitted"
to="keeper:reviewer.in.inbox"
wake="now"
|};
    carry_cable ~id:"notice" ~from:"keeper:reviewer.out.stalled" ~to_:"keeper:audit.in.inbox"];
  let read_state () = read_raw (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> E.state_of_yojson |> Result.get_ok |> E.state_to_yojson in
  let submitted () =
    submit_domain_task config ~keeper_name original;
    match Workspace_backlog.find_task_in_backlog_opt (Workspace_backlog.read_backlog config) original with
    | Some {task_status=Masc_domain.AwaitingVerification row;_} -> row.verification_id
    | _ -> Alcotest.fail "the Task did not enter verification" in
  let reject verification_id =
    Workspace.commit_verdict_r config ~task_id:original ~verification_id
      ~authority:(Masc_domain.Human_operator {operator_id="operator"})
      ~verdict:(Masc_domain.Verdict_rejected {reason="missing evidence"}) ()
    |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore in
  with_installed_runtime ~config (fun () ->
    Patchbay_runtime.with_turn_causality ~keeper_name (fun () ->
      let started,_ = start ~config keeper_name in
      let first = submitted () in
      Alcotest.(check int) "one selected reviewer" 1 (schedule_count config);
      ignore (read_state ());
      reject first;
      let second = submitted () in
      Alcotest.(check bool) "a new verification exists" true (first <> second);
      Alcotest.(check int) "the same roots cannot wake that reviewer twice" 1 (schedule_count config);
      Alcotest.(check int) "the hold is announced once" 1 (List.length (pending_receipt_ids ~config_root "audit"));
      reject second;
      submit_domain_task config ~keeper_name other;
      Alcotest.(check int) "another Task has its own cable sample" 2 (schedule_count config);
      let third = submitted () in
      Alcotest.(check int) "a new cause can carry the same result to the same reviewer" 3 (schedule_count config);
      reject third;
      ignore (submitted ());
      Alcotest.(check int) "the replacement sample holds its own repeat" 3 (schedule_count config);
      finish ~config keeper_name (Some Audit.Turn_cancelled) started));
  let state = read_state () in
  Alcotest.(check bool) "no turn stays open for Task receipts" true (json_member "code_turns" state = `List []);
  Alcotest.(check int) "only the latest submission per subject remains" 2
    (json_member "sample_hold_digests" state |> json_list |> List.length)

let test_submission_visits_only_selected_members () =
  let module E = Patchbay_engine in
  let patch = Patchbay_toml.parse_toml ~id:"review" {|[patch]
name="Review"
[[cables]]
id="read"
from="domain:tasks.out.task_submitted"
to="group:reviewers.in.dispatch_one"
|} |> Result.get_ok in
  let group_id = FC.validate_slug "reviewers" |> Result.get_ok in
  let input = task_submitted ~event_id:"first" ~task_id:"work" in
  let step event_id causes expected state =
    let state, effects = E.step_trigger ~patches:[patch] ~eval_gate:(fun _ -> true)
      ~rosters:[{group_id;members=["alice",E.Member_idle;"bob",E.Member_idle]}]
      ~owner_of_subject:(fun ~subject_key:_ -> None) state {input with event_id;causes} in
    let state, staged = E.stage_deliveries ~now:t0 ~due_for:(fun _ -> Some t0) state effects in
    Alcotest.(check (list string)) event_id expected
      (List.filter_map (function E.Wake_keeper wake -> Some wake.keeper_name | _ -> None) effects);
    List.fold_left (fun st (row:E.pending_delivery) -> E.settle_delivery st ~id:row.id None)
      state staged |> E.state_to_yojson |> E.state_of_yojson |> Result.get_ok in
  let roots = E.roots_of_event input in
  let fresh = E.roots_of_event {input with event_id="other-origin"} in
  ignore (E.empty_state |> step "first" roots ["alice"] |> step "second" roots ["bob"]
    |> step "both already selected" roots [] |> step "independent work" fresh ["alice"])

let test_unscoped_task_dependencies () =
  let module E = Patchbay_engine in
  let module I = Patchbay_task_input in
  let reopen state = E.state_to_yojson state |> E.state_of_yojson |> Result.get_ok in
  let move sequence keeper turn_ref state =
    let event_id = Printf.sprintf "move-%d" sequence and task_id = Printf.sprintf "task-%d" sequence in
    let actor = Some keeper and revision_digest = "rev-" ^ event_id in
    let _,row = I.record ~sequence {event_id;task_id;actor;owner=actor;work=Submitted;turn_ref;
      revision_digest;goal_ids=Known [];canonical_details=None;observed_at=t0;causes=[]} I.empty in
    let event = Patchbay_producer.task_event ~event_id ~task_id ~actor ~work:Submitted
      ~revision_digest ~goal_ids:[] in
    E.accept_task_input state row event |> Result.get_ok in
  let close keeper_name revision state =
    let event = Patchbay_producer.envelope (Keeper_turn_closed {keeper_name;event_id="close-" ^ keeper_name}) in
    E.enqueue_source state ~now:t0 ~order:(E.Follows_task revision) ~owner:Owner_in_backlog event in
  let take deferred expected state =
    let selected = E.first_ready_source ~deferred state |> Option.get in
    Alcotest.(check string) "the first independently routable source" expected selected.envelope.event_id;
    E.take_source ~deferred state selected.sequence |> Option.get |> reopen in
  let held = move 1 "alice" None E.empty_state in
  let deferred = [(Option.get (E.first_source held)).sequence] in
  let other_turn state = state |> move 3 "bob" (Some "bob#1")
    |> close "alice" 2 |> close "bob" 3 |> reopen
    |> take deferred "move-3" |> take deferred "close-bob" in
  List.iter (fun turn ->
    let state = held |> move 2 "alice" turn |> other_turn in
    Alcotest.(check bool) "a second Task cannot pass the same actor's unscoped move" true
      (Option.is_none (E.first_ready_source ~deferred state));
    ignore (state |> take [] "move-1" |> take [] "move-2" |> take [] "close-alice"))
    [None; Some "alice#1"];
  (* A saved v3 queue may already have routed Alice's second move. Its
     absent row and the high watermark cannot clear her earlier move. *)
  let state = other_turn held in
  Alcotest.(check bool) "an earlier ambiguous move still holds Alice's close" true
    (Option.is_none (E.first_ready_source ~deferred state));
  ignore (state |> take [] "move-1" |> take [] "close-alice");
  ignore (E.empty_state |> move 1 "alice" (Some "alice#1")
    |> move 2 "alice" (Some "alice#2") |> close "alice" 2
    |> take deferred "move-2" |> take deferred "close-alice")

let test_private_join_defers_only_its_closing_task () =
  with_workspace_env @@ fun ~env ~base_path ~config_root ~config ->
  let module E = Patchbay_engine in
  let held = create_one config "needs the private result" in
  let other = create_one config "independent claim" in
  let masc_dir = Workspace.masc_dir config in
  let origin = task_submitted ~event_id:"reviewed-input" ~task_id:held in
  let native = acquire_task_review ~masc_dir origin in
  ignore (Patchbay_fusion_receipt.record_degraded ~masc_dir ~request_id:native.request_id
    ~reason:(Fusion_evidence_store.Ref_resolution_failed {ref_kind="task";ref_id=held;detail="unavailable"})
    |> Result.get_ok);
  write_carry_patch ~config_root ~name:"joined" [
    {|[[utilities]]
id="both"
kind="join"
slots=["result","task"]
[[cables]]
id="result-slot"
from="fusion:review.out.degraded"
to="utility:both.in.slot:result"
[[cables]]
id="task-slot"
from="domain:tasks.out.task_claimed"
to="utility:both.in.slot:task"
|};
    carry_cable ~id:"private" ~from:"utility:both.out.fire" ~to_:"keeper:private-reader.in.inbox";
    carry_cable ~id:"public" ~from:"domain:tasks.out.task_claimed" ~to_:"keeper:public-reader.in.inbox"];
  let subjects keeper = read_carry_items (carry_path ~config_root keeper)
    |> List.map (fun item -> json_member "subject_key" item |> json_string) in
  let pending () = read_raw (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> E.state_of_yojson |> Result.get_ok |> E.first_source in
  let claim agent_name task_id =
    Workspace_task.claim_task_r config ~agent_name ~task_id ()
    |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore in
  let retry () = Patchbay_runtime.retry_pending_deliveries ~config
    |> Result.map_error Patchbay_runtime.emit_error_to_string |> Result.get_ok in
  with_installed_runtime ~config (fun () ->
    Eio.Switch.run (fun sw ->
      let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = Alcotest.fail "unexpected computation" in
      Masc.Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net:(Eio.Stdenv.net env)
        ~compute ~request_id:native.request_id |> Result.get_ok);
    Runtime_account_access.For_testing.with_published (Runtime_account_access.Host_tool {base_path}) (fun () ->
      claim "maker-a" held;
      claim "maker-b" other;
      retry ();
      let source = Option.get (pending ()) in
      Alcotest.(check string) "only the closing Task waits for a Keeper principal" held source.envelope.subject_key;
      Alcotest.(check bool) "no private delivery before identity resolution" false
        (Sys.file_exists (carry_path ~config_root "private-reader"));
      Alcotest.(check (list string)) "only the other claim was delivered" [other] (subjects "public-reader"));
    retry ();
    retry ());
  Alcotest.(check bool) "the original Join closed after recovery" true (Option.is_none (pending ()));
  Alcotest.(check (list string)) "the private result reached its original Task once"
    [held] (subjects "private-reader");
  Alcotest.(check (list string)) "each public claim arrived once"
    (List.sort String.compare [held;other]) (List.sort String.compare (subjects "public-reader"))

let test_causal_revisions_survive_process_exit () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keeper_name = "worker" in
  ignore (Workspace.init config ~agent_name:(Some keeper_name));
  let task_id = create_one config "actual work" in
  (match Workspace_task.claim_task_r config ~agent_name:keeper_name ~task_id ~auto_start:true () with
   | Ok _ -> () | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
  write_carry_patch ~config_root ~name:"causal"
    [ "[[cables]]\nid = \"entry\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:worker.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\nexclude_actor = false\n";
      carry_cable ~id:"before" ~from:"tool:before_task.out.succeeded" ~to_:"keeper:audit-before.in.inbox";
      carry_cable ~id:"after" ~from:"tool:after_task.out.succeeded" ~to_:"keeper:audit-after.in.inbox";
      carry_cable ~id:"close" ~from:"keeper:worker.out.turn_closed" ~to_:"keeper:audit-close.in.inbox" ];
  List.iter (fun id -> emit ~config ~now:t0 (task_submitted ~event_id:id ~task_id:id))
    ["admitted-origin"; "unselected-neighbor"];
  List.iter (enqueue_causal_schedule ~base_path ~keeper_name) (read_schedules config);
  List.iter (fun name -> write_raw (carry_path ~config_root name) "unavailable receiver")
    ["audit-after"; "audit-close"];
  let exe = Unix.realpath Sys.executable_name in
  let child = Unix.create_process exe [|exe; "--crash-patchbay-turn"; base_path; task_id|]
      Unix.stdin Unix.stdout Unix.stderr in
  (match snd (Masc_test_deps.waitpid_nointr child) with
   | Unix.WEXITED 0 -> () | Unix.WEXITED n | Unix.WSIGNALED n | Unix.WSTOPPED n ->
       Alcotest.failf "isolated producer exited %d" n);
  let snapshot () = read_raw (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string
      |> Patchbay_engine.state_of_yojson |> Result.get_ok in
  let state = snapshot () in
  Alcotest.(check bool) "work is owed on disk when the producer exits" true
    (Patchbay_engine.first_source state <> None || Patchbay_engine.pending_deliveries state <> []);
  List.iter (fun name -> Sys.remove (carry_path ~config_root name)) ["audit-after"; "audit-close"];
  let recover () = match Patchbay_runtime.retry_pending_deliveries ~config with
    | Ok () -> () | Error e -> Alcotest.fail (Patchbay_runtime.emit_error_to_string e) in
  recover (); recover ();
  let roots keeper = match read_carry_items (carry_path ~config_root keeper) with
    | [ row ] -> json_member "causes" row |> Patchbay_engine.causal_roots_of_yojson |> Result.get_ok
    | rows -> Alcotest.failf "%s has %d receipts" keeper (List.length rows) in
  let before = roots "audit-before" and after = roots "audit-after" and closed = roots "audit-close" in
  Alcotest.(check (list string)) "only the admitted occurrence reaches the earlier tool"
    ["admitted-origin"] (List.map (fun (x : Patchbay_signal.causal_root) -> x.root_event_id) before);
  Alcotest.(check (list (triple string string string))) "origin cable and actual recipient"
    ["causal", "entry", keeper_name] (List.concat_map (fun (x : Patchbay_signal.causal_root) ->
      List.map (fun (v : Patchbay_signal.cable_visit) -> v.patch_id, v.cable_id, (match v.recipient with Keeper_visit name -> name | Stall_visit _ -> Alcotest.fail "unexpected stall")) x.visits) before);
  let receipt = read_schedules config |> List.filter_map (fun req ->
      match Masc.Schedule_payload_projection.patchbay_wake_receipt req with
      | Ok (Some r) when String.equal r.event.subject_key task_id -> Some r
      | Ok None | Ok (Some _) | Error _ -> None) |> List.hd in
  Alcotest.(check (list string)) "later tool keeps its admitted source and adds the committed Task event"
    (List.sort String.compare ["admitted-origin"; receipt.event.event_id])
    (List.map (fun (x : Patchbay_signal.causal_root) -> x.root_event_id) after |> List.sort String.compare);
  Alcotest.(check bool) "tool and close retained the same committed revision across process death" true
    (after = closed && after = receipt.event.causes && before <> after);
  Alcotest.(check bool) "source queue and staged deliveries drained" true
    (Patchbay_engine.first_source (snapshot ()) = None && Patchbay_engine.pending_deliveries (snapshot ()) = [])

let test_preprompt_failure_preserves_selected_root () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keeper_name = "worker" in
  write_carry_patch ~config_root ~name:"early"
    [ "[[cables]]\nid = \"active\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:worker.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\nexclude_actor = false\n";
      carry_cable ~id:"passive" ~from:"domain:tasks.out.task_submitted" ~to_:"keeper:worker.in.inbox";
      carry_cable ~id:"after-early" ~from:"keeper:worker.out.turn_closed" ~to_:"keeper:audit-early.in.inbox" ];
  emit ~config ~now:t0 (task_submitted ~event_id:"actual-root" ~task_id:"next");
  List.iter (enqueue_causal_schedule ~base_path ~keeper_name) (read_schedules config);
  let selected = Result.get_ok (Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name) in
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.with_selected_turn_causality ~keeper_name selected (fun () ->
          Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name ~started:None ~outcome:(Some Audit.Turn_failed)));
  let rows = read_carry_items (carry_path ~config_root "audit-early") in
  match rows with
  | [r] ->
      let roots = Result.get_ok (Patchbay_engine.causal_roots_of_yojson (json_member "causes" r)) in
      Alcotest.(check (list (pair string (list string)))) "failure uses the admitted root and active cable only"
        ["actual-root", ["active"]] (List.map (fun (root : Patchbay_signal.causal_root) ->
          root.root_event_id, List.map (fun (v : Patchbay_signal.cable_visit) -> v.cable_id) root.visits) roots)
  | _ -> Alcotest.fail "missing pre-prompt close"

let test_board_and_measure_content_are_attributable () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keeper_name = "worker" in
  let module B = Masc.Board_dispatch in
  let module Board = Masc_board_handlers.Board in
  let goal, _, _ = Result.get_ok (Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "planner")
      ~title:"Observe work" ~measure:Goal_measure_fixture.measure ~procedure:"count" ()) in
  let measure () =
    let result = Masc.Workspace_goals.handle_goal_measure ~actor:(Goal_event_row.Keeper keeper_name)
        ~tool_name:"masc_goal_measure" ~start_time:(Tool_timing.start ())
        { Masc.Workspace_types.config; agent_name = keeper_name }
        (`Assoc [ "goal_id", `String goal.id; "criterion_revision", `String goal.criterion_revision;
                  "observed_value", `String "1"; "evidence", `String "note:seen" ]) in
    Alcotest.(check bool) "measurement committed" true (Tool_result.is_success result);
    match Goal_measurement.latest_for_goal (Goal_measurement.load config) goal with
    | Ok (Some item) -> item | _ -> Alcotest.fail "missing measured row" in
  B.reset_for_test ();
  Fun.protect ~finally:B.reset_for_test (fun () ->
    ignore (Result.get_ok (B.init_jsonl ~base_path ~recipient_lookup:Masc_board_handlers.Recipient_lookup.none_declared ()));
    write_carry_patch ~config_root ~name:"committed"
      [ {|[[cables]]
id = "measuring"
from = "domain:tasks.out.task_submitted"
to = "keeper:worker.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
|}; carry_cable ~id:"watch" ~from:"keeper:worker.out.turn_closed" ~to_:"keeper:audit.in.inbox"];
    List.iter (fun id -> emit ~config ~now:t0 (task_submitted ~event_id:id ~task_id:id))
      ["selected-for-measurement"; "other-queued-work"];
    List.iter (enqueue_causal_schedule ~base_path ~keeper_name) (read_schedules config);
    let queue = Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name |> Result.get_ok in
    let chosen = List.filter (fun sel -> selected_origin sel = Some "selected-for-measurement") queue in
    Alcotest.(check int) "one of the two occurrences was actually selected" 1 (List.length chosen);
    let first_ids = ref [] and measurement_ids = ref [] in
    let run selections n work =
      with_installed_runtime ~config (fun () ->
        Patchbay_runtime.with_selected_turn_causality ~keeper_name selections (fun () ->
          let turn = Ids.Turn_ref.make ~trace_id:"captured" ~absolute_turn:n in
          let started, _ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name ~turn selections in
          work (); finish ~config keeper_name (Some Audit.Turn_substantive) started)) in
    run chosen 1 (fun () ->
      let post = Result.get_ok (B.create_post ~author:keeper_name ~content:"committed evidence"
          ~post_kind:Board.Automation_post ~visibility:Board.Public ()) in
      let post_id = Board.Post_id.to_string post.id in
      let reply author = Result.get_ok (B.add_comment ~reader:(Masc_board_handlers.Board_access.named author)
          ~post_id ~author ~content:"another observation" ()) in
      let own = reply keeper_name in ignore (reply "different-author");
      let m = measure () in
      first_ids := ["selected-for-measurement"; post_id; Board.Comment_id.to_string own.id; m.id];
      measurement_ids := [m.id]);
    run [] 2 (fun () -> let m = measure () in measurement_ids := !measurement_ids @ [m.id]);
    let roots row = Result.get_ok (Patchbay_engine.causal_roots_of_yojson (json_member "causes" row))
      |> List.map (fun (r : Patchbay_signal.causal_root) -> r.root_event_id) |> List.sort String.compare in
    (match read_carry_items (carry_path ~config_root "audit") with
     | [first; second] ->
       Alcotest.(check (list string)) "only this Keeper's accepted post, comment, measurement" (List.sort String.compare !first_ids) (roots first);
       Alcotest.(check (list string)) "same value and evidence earn no new result" ["captured#2"] (roots second)
     | _ -> Alcotest.fail "missing committed turn receipts");
    let measured = read_raw (Goal_store.goal_events_path config) |> String.split_on_char '\n'
      |> List.filter_map (fun l -> if String.trim l = "" then None else
        let row = Yojson.Safe.from_string l in
        if json_member "event_type" row = `String "measured" then
          Some (Goal_event_row.ledger_row_of_line l |> Result.get_ok) else None) in
    Alcotest.(check (list string)) "each distinct measured row retained its recorded ID" !measurement_ids
      (List.map (fun (row : Goal_event_row.ledger_row) -> row.event_id) measured);
    let work = List.map (fun (row : Goal_event_row.ledger_row) -> Option.get row.measurement_work) measured in
    match work with
    | [first; repeated] ->
      Alcotest.(check (list (triple string string string))) "the original selected receipt survives in Goal history"
        ["selected-for-measurement","measuring","worker"]
        (List.concat_map (fun (r : Patchbay_signal.causal_root) ->
          List.map (fun (v : Patchbay_signal.cable_visit) -> r.root_event_id,v.cable_id,(match v.recipient with Keeper_visit name -> name | Stall_visit _ -> Alcotest.fail "unexpected stall")) r.visits)
          first.origin.prior_roots);
      Alcotest.(check (pair int bool)) "the original changed measurement" (1,true)
        (Ids.Turn_ref.absolute_turn first.origin.turn, first.changed_content);
      Alcotest.(check (pair int bool)) "an independent later turn repeated the observation" (2,false)
        (Ids.Turn_ref.absolute_turn repeated.origin.turn, repeated.changed_content)
    | _ -> Alcotest.fail "two canonical measured rows required")

let test_board_confirmation cut () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module Board = Masc_board_handlers.Board in
  let lookup = Masc_board_handlers.Recipient_lookup.none_declared in
  let keeper_name = "worker" in
  let initial = Board.create_store ~base_path () in
  Result.get_ok (Board.initialize_store initial);
  let parent = Result.get_ok (Board.create_post initial ~lookup ~author:"planner"
      ~content:"watch the closing turn" ~post_kind:Board.Human_post ~ttl_hours:0 ()) in
  let post_id = Board.Post_id.to_string parent.id in
  let reply store author content =
    Board.add_comment store ~reader:Masc_board_handlers.Board_access.Operator
      ~lookup ~post_id ~author ~content ~ttl_hours:0 () in
  let seed = Result.get_ok (reply initial "other" "existing row") in
  let foreign = {seed with id = Board.Comment_id.generate (); content = "concurrent row"} in
  let suffix = Yojson.Safe.to_string (Board.comment_to_yojson foreign) ^ "\n" in
  let path = Board.comments_path initial in
  let lock = Unix.stat (Fs_compat.private_jsonl_lock_path path) in
  let after_unlock = Atomic.make (fun () -> ()) in
  let io : Fs_compat.private_jsonl_transaction_io_for_testing = {
    before_sync_parent = ignore;
    close_fd = (fun fd ->
      let stat = Unix.fstat fd in
      Unix.close fd;
      if stat.st_dev = lock.st_dev && stat.st_ino = lock.st_ino then
        (Atomic.exchange after_unlock ignore) ()) } in
  let store = Board.create_store_with_comments_io_for_testing ~base_path ~io () in
  Result.get_ok (Board.initialize_store store);
  write_carry_patch ~config_root ~name:"board-confirmation"
    [carry_cable ~id:"watch" ~from:"keeper:worker.out.turn_closed" ~to_:"keeper:audit.in.inbox"];
  let expected = with_installed_runtime ~config (fun () ->
    Patchbay_runtime.with_turn_causality ~keeper_name (fun () ->
      let started, _ = start ~config keeper_name in
      (* Both cuts are after a durable append, once its sibling lock is free.
         Change the cursor after the provisional row or lose the reply to the
         final append. The two cases must give the close different causes. *)
      Atomic.set after_unlock (fun () ->
        match cut with
        | `Competing_writer ->
            Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path
              (fun channel -> output_string channel suffix; flush channel;
                Unix.fsync (Unix.descr_of_out_channel channel))
        | `Lost_reply ->
            Atomic.set after_unlock (fun () -> raise (Eio.Cancel.Cancelled (Failure "lost reply"))));
      let expected = match cut with
        | `Competing_writer ->
            (match reply store keeper_name "refused confirmation" with
             | Error (Board.Io_error _) -> ()
             | Error error -> Alcotest.fail (Board.show_board_error error)
             | Ok _ -> Alcotest.fail "stale confirmation succeeded");
            (match store.comments_source with
             | Board.Comments_refused {failure = Comments_transaction_failed (Cursor_mismatch _); _} -> ()
             | _ -> Alcotest.fail "the competing append did not invalidate the original cursor");
            Ids.Turn_ref.to_string (turn_ref keeper_name)
        | `Lost_reply ->
            (match reply store keeper_name "committed before cancellation" with
             | exception Eio.Cancel.Cancelled _ -> ()
             | _ -> Alcotest.fail "confirmation cancellation was lost");
            match Patchbay_runtime.required_board_work started with
            | [w] -> Board_work_ref.event_id w
            | _ -> Alcotest.fail "uncertain confirmation lost its witness" in
      Alcotest.(check bool) "the live turn claimed no unverified progress" false
        (Patchbay_runtime.turn_has_committed_progress started);
      finish ~config keeper_name (Some Audit.Turn_failed) started;
      expected)) in
  (match cut with
   | `Competing_writer ->
       let fresh = Board.create_store ~base_path () in
       Result.get_ok (Board.initialize_store fresh);
       let comment_id = Board.Comment_id.to_string foreign.id in
       let retained = Result.get_ok (Board.get_comment fresh ~comment_id) in
       Alcotest.(check string) "the other writer kept its row" foreign.content retained.content
   | `Lost_reply -> ());
  let delivered = carry_path ~config_root "audit" in
  Alcotest.(check bool) "the original turn reached its receiver" true (Sys.file_exists delivered);
  match read_carry_items delivered with
  | [row] ->
      let roots = json_member "causes" row |> Patchbay_engine.causal_roots_of_yojson |> Result.get_ok in
      Alcotest.(check (list string)) "the receiver saw exactly the confirmed work or the original close"
        [expected] (List.map (fun (r : Patchbay_signal.causal_root) -> r.root_event_id) roots)
  | _ -> Alcotest.fail "the original turn must reach its receiver once"

type idle_profile_cut = Readable_profile | Unreadable_member | Unavailable_roster

let profile_cut_arg = function
  | Readable_profile -> "readable"
  | Unreadable_member -> "unreadable-member"
  | Unavailable_roster -> "unavailable-roster"

let profile_cut_of_arg = function
  | "readable" -> Readable_profile
  | "unreadable-member" -> Unreadable_member
  | "unavailable-roster" -> Unavailable_roster
  | other -> Alcotest.failf "unknown idle fixture %S" other

let idle_fixture_paths ~base_path =
  let dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let expected = Filename.concat base_path ".masc/config/keepers" in
  if not (String.equal dir expected) then Alcotest.fail "idle fixture requires workspace-owned declarations";
  dir, Filename.concat dir "maker.toml"

let cut_after_idle_egress ~recover_code ~profile_cut base_path =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config base_path in
  with_installed_runtime ~config (fun () ->
    let keeper_name = "maker" in
    Patchbay_runtime.with_turn_causality ~keeper_name (fun () ->
      let dir, keeper = idle_fixture_paths ~base_path in
      let profile = Masc.Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper_name
        |> Result.get_ok in
      Patchbay_runtime.note_turn_profile_group ~keeper_name profile.group;
      let before_prompt = Patchbay_runtime.prepare_turn_closure ~now:t0 ~keeper_name ~started:None in
      Alcotest.(check (option string)) "the materialized profile is known before the first request"
        (Some "builders") (Option.map Patchbay_first_class.slug_to_string before_prompt.profile_group);
      let turn = Ids.Turn_ref.make ~trace_id:"idle-origin" ~absolute_turn:7 in
      let started,_ = Patchbay_runtime.on_keeper_turn_started ~config ~keeper_name ~turn in
      Patchbay_runtime.record_turn_progress started ~event_id:"committed-origin" ~revision_digest:"code-change";
      (match profile_cut with
       | Readable_profile -> ()
       | Unreadable_member -> Unix.unlink keeper; Unix.mkdir keeper 0o700
       | Unavailable_roster -> Unix.rename dir (dir ^ ".saved"); write_raw dir "roster temporarily unavailable");
      let closed = Patchbay_runtime.prepare_turn_closure ~now:t0 ~keeper_name ~started:(Some started) in
      if recover_code then begin
        let descriptor : Patchbay_code_obligation.descriptor = {
          keeper_name;turn_ref=Ids.Turn_ref.to_string turn; began_at=t0;ended_at=t0;baseline_unknown=[];git=[];pulls=[]} in
        ignore (Result.get_ok (Patchbay_runtime.park_code_source ~config closed
            {descriptor;status=Waiting_on_source [Source_unreadable "original provider"]}));
        let row = List.hd (Result.get_ok (Patchbay_runtime.pending_code_sources ~config)) in
        ignore (Result.get_ok (Patchbay_runtime.resolve_code_source ~config ~expected:row Code_proven_empty));
        Unix._exit 47
      end else
        Patchbay_runtime.on_keeper_turn_finished_with ~config ~keeper_name ~started:(Some started) ~outcome:None
          ~publish:(fun original ->
            ignore (Result.get_ok (Patchbay_runtime.admit_turn_closure ~config original));
            Unix._exit 47)))

let test_idle_egress_survives_process_exit () =
  List.iter (fun (recover_code,profile_cut,move_member) -> with_workspace (fun ~base_path ~config_root ~config ->
    let dir, keeper = idle_fixture_paths ~base_path in
    ignore (Workspace.init config ~agent_name:(Some "maker"));
    let groups = Filename.concat config_root "groups" in
    let classify group = write_raw keeper ("[keeper]\nname=\"maker\"\ngroup=\"" ^ group ^ "\"\ninstructions=\"work\"\n") in
    List.iter (fun group -> write_raw (Filename.concat groups (group ^ ".toml")) ("[group]\nname=\"" ^ group ^ "\"\n"))
      ["builders";"other"];
    classify "builders";
    write_carry_patch ~config_root ~name:"close-idle"
      [carry_cable ~id:"close" ~from:"keeper:maker.out.turn_closed" ~to_:"keeper:close-audit.in.inbox";
       carry_cable ~id:"idle" ~from:"group:builders.out.all_idle" ~to_:"keeper:idle-audit.in.inbox";
       carry_cable ~id:"other" ~from:"group:other.out.all_idle" ~to_:"keeper:wrong-group.in.inbox"];
    let mode = if recover_code then "--cut-recovered-idle-egress" else "--cut-idle-egress" in
    let exe = Unix.realpath Sys.executable_name in
    let child = Unix.create_process exe [|exe;mode;base_path;profile_cut_arg profile_cut|] Unix.stdin Unix.stdout Unix.stderr in
    (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED 47 -> ()
     | _ -> Alcotest.fail "the publisher did not exit immediately after close commitment");
    let state () = read_raw (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string
      |> Patchbay_engine.state_of_yojson |> Result.get_ok in
    let check = match Patchbay_engine.pending_idle_checks (state ()) with
      | [{idle_check=Some check;_}] -> check
      | _ -> Alcotest.fail "close did not retain exactly one group idle evaluation" in
    Alcotest.(check string) "the observation belongs to the actual close" "idle-origin#7" check.close_id;
    let recover () = ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config)) in
    if profile_cut <> Readable_profile then begin
      recover ();
      Alcotest.(check int) "an unobservable roster leaves the original check pending" 1
        (List.length (Patchbay_engine.pending_idle_checks (state ())));
      Alcotest.(check bool) "incomplete membership emits no group pulse" false
        (Sys.file_exists (carry_path ~config_root "idle-audit"))
    end;
    (match profile_cut with
     | Readable_profile -> ()
     | Unreadable_member -> Unix.rmdir keeper
     | Unavailable_roster -> Unix.unlink dir; Unix.rename (dir ^ ".saved") dir);
    classify (if move_member then "other" else "builders");
    Runtime_account_access.For_testing.with_published (Host_tool {base_path}) (fun () ->
      recover ();
      Alcotest.(check bool) "a host CLI preserves the exact engine decision"
        true (List.exists (fun (source:Patchbay_engine.pending_source) -> source.idle_check = Some check)
          (Patchbay_engine.pending_idle_checks (state ())));
      Alcotest.(check bool) "a CLI cannot publish the group's idle event" false
        (Sys.file_exists (carry_path ~config_root "idle-audit")));
    recover (); recover ();
    Alcotest.(check int) "one close after two recoveries" 1 (List.length (read_carry_items (carry_path ~config_root "close-audit")));
    Alcotest.(check int) "the original idle decision is terminal" 0 (List.length (Patchbay_engine.pending_idle_checks (state ())));
    Alcotest.(check bool) "cannot assign an older close to the new group" false (Sys.file_exists (carry_path ~config_root "wrong-group"));
    if move_member then
      Alcotest.(check bool) "the old group lost its member" false (Sys.file_exists (carry_path ~config_root "idle-audit"))
    else match read_carry_items (carry_path ~config_root "idle-audit") with
      | [row] ->
        Alcotest.(check string) "stable id across processes" (Patchbay_engine.idle_event_id check) (json_member "event_id" row |> json_string);
        let roots = json_member "causes" row |> Patchbay_engine.causal_roots_of_yojson |> Result.get_ok in
        Alcotest.(check bool) "idle retained the real work of its source turn" true
          (List.exists (fun (r:Patchbay_signal.causal_root) -> r.root_event_id="committed-origin" && r.revision_digest="code-change") roots)
      | _ -> Alcotest.fail "expected exactly one original group idle"))
    [false,Readable_profile,false; true,Readable_profile,true;
     false,Unreadable_member,false; true,Unreadable_member,true;
     true,Unavailable_roster,false; false,Unavailable_roster,true]

let test_group_survives_departing_closer () =
  let module E = Patchbay_engine in
  List.iter (fun boundary -> with_workspace (fun ~base_path ~config_root ~config ->
    let gid = Result.get_ok (Patchbay_first_class.validate_slug "builders") in
    let keepers, _ = idle_fixture_paths ~base_path in
    write_raw (Filename.concat (Filename.concat config_root "groups") "builders.toml")
      "[group]\nname=\"Builders\"\n";
    List.iter (fun name -> write_raw (Filename.concat keepers (name ^ ".toml"))
      (Printf.sprintf "[keeper]\nname=%S\ngroup=\"builders\"\ninstructions=\"work\"\n" name))
      ["maker"; "first-peer"; "next-peer"];
    write_carry_patch ~config_root ~name:"handoff" [
      Printf.sprintf "[[cables]]\nid=\"submitted\"\nfrom=\"domain:tasks.out.task_submitted\"\nto=\"group:builders.in.dispatch_one\"\nwake=%S\nexclude_actor=true\n"
        (if boundary = `Tick_limit then "at_tick" else "now");
      carry_cable ~id:"closed" ~from:"keeper:maker.out.turn_closed" ~to_:"keeper:close-audit.in.inbox";
      carry_cable ~id:"idle" ~from:"group:builders.out.all_idle" ~to_:"keeper:idle-reader.in.inbox"];
    let event = task_submitted ~event_id:"work-before-close" ~task_id:"original-task" in
    Runtime_account_access.For_testing.with_published (Host_tool {base_path}) (fun () ->
      emit ~config ~now:t0 {event with actor=Some "first-peer"});
    let state () = read_raw (Patchbay_runtime.state_file_path ~config_root)
      |> Yojson.Safe.from_string |> E.state_of_yojson |> Result.get_ok in
    let inbox () = E.group_inbox (state ()) ~group_id:gid in
    let original = match inbox () with
      | [item] -> item | _ -> Alcotest.fail "the Task did not enter group custody" in
    let account_names = match boundary with
      | `Nobody_left -> ["first-peer"]
      | `Tick_limit | `Disabled_restart | `Unregistered | `Busy_restart -> ["first-peer";"next-peer"] in
    Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:account_names (fun accounts ->
      let recover () = Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config) in
      (match boundary with
       | `Tick_limit ->
           with_turn_tick (Keepalive.Every 60.) (fun () ->
             let close = Patchbay_runtime.prepare_turn_closure
                 ~now:Schedule_domain.max_unix_seconds ~keeper_name:"maker" ~started:None in
             Result.get_ok (Patchbay_runtime.admit_turn_closure ~config close);
             let retry () =
               (match Patchbay_runtime.retry_pending_deliveries ~config with
                | Error {refusal = Routing_inputs_unavailable; _} -> ()
                | Error error -> Alcotest.fail (Patchbay_runtime.emit_error_to_string error)
                | Ok () -> Alcotest.fail "idle deadline hold was not reported");
               Alcotest.(check int) "the same idle check remains" 1
                 (List.length (E.pending_idle_checks (state ())));
               Alcotest.(check bool) "the original waiting item remains" true (inbox () = [original]);
               Alcotest.(check int) "the close remains independent of its idle check" 1
                 (List.length (read_carry_items (carry_path ~config_root "close-audit")));
               Alcotest.(check (list string)) "no premature group schedule" [] (woken_keepers config)
             in
             retry (); retry ());
           with_turn_tick Keepalive.Off recover
       | `Unregistered | `Nobody_left ->
           let close = Patchbay_runtime.prepare_turn_closure ~now:t0 ~keeper_name:"maker" ~started:None in
           Result.get_ok (Patchbay_runtime.admit_turn_closure ~config close)
       | `Disabled_restart | `Busy_restart ->
           if boundary = `Disabled_restart then
             Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
               ~keeper_id:"departing" ~engine_name:"maker";
           let exe = Unix.realpath Sys.executable_name in
           let child = Unix.create_process exe [|exe;"--cut-idle-egress";base_path;"readable"|]
               Unix.stdin Unix.stdout Unix.stderr in
           (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED 47 -> ()
            | _ -> Alcotest.fail "the publisher did not stop after the durable close");
           (match E.pending_idle_checks (state ()) with
            | [{idle_check=Some check;_}] ->
                Alcotest.(check string) "the exact close survived the process" "idle-origin#7" check.close_id
            | _ -> Alcotest.fail "the original close lost its group obligation");
           if boundary = `Disabled_restart then begin
             let body = Authz_principal_event.to_body (Disabled {user_id=accounts.worker_user_id}) |> Result.get_ok in
             ignore (Result.get_ok (Authz_zone.commit accounts.zone
               {author=Authz_records.Author.Authenticated (Authz_types.Principal.Human accounts.admin_user_id);
                kind=Authz_record.Kind.Principal; body}))
           end);
      if boundary = `Busy_restart then begin
        let meta = Result.get_ok (Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String "next-peer"])) in
        let entry = Masc.Keeper_registry.For_testing.register ~base_path "next-peer" meta in
        Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.unregister ~base_path "next-peer") (fun () ->
          Atomic.set entry.waiting_for_inference true;
          recover ();
          Alcotest.(check bool) "a busy eligible peer retains the original input" true (inbox ()=[original]);
          Alcotest.(check int) "the missing closer's check awaits its actual eligible peer" 1
            (List.length (E.pending_idle_checks (state ())));
          Alcotest.(check (list string)) "no busy or excluded peer is scheduled" [] (woken_keepers config);
          Atomic.set entry.waiting_for_inference false;
          Patchbay_runtime.on_keeper_idle ~config ~now:t0 ~keeper_name:"next-peer" ())
      end;
      recover (); recover ();
      Alcotest.(check int) "the original close has one terminal group decision" 0
        (List.length (E.pending_idle_checks (state ())));
      Alcotest.(check bool) "the departed closer produced no group idle pulse" false
        (Sys.file_exists (carry_path ~config_root "idle-reader"));
      if boundary = `Nobody_left then begin
        Alcotest.(check (list string)) "nobody may take the actor's own item" [] (woken_keepers config);
        Alcotest.(check bool) "the group still owns the original item for future members" true (inbox ()=[original])
      end else begin
        Alcotest.(check (list string)) "only the next eligible peer receives the Task" ["next-peer"] (woken_keepers config);
        Alcotest.(check int) "the one delivered item leaves the group" 0 (List.length (inbox ()));
        match read_schedules config with
        | [schedule] ->
            let receipt = Schedule_payload_projection.patchbay_wake_receipt schedule
              |> Result.get_ok |> Option.get in
            Alcotest.(check string) "the receiver retained the original Task event"
              original.envelope.event_id receipt.event.event_id
        | _ -> Alcotest.fail "expected exactly one original group delivery"
      end))) [`Tick_limit;`Unregistered;`Disabled_restart;`Busy_restart;`Nobody_left]

let cut_after_group_wake_reservation base_path =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config base_path in
  let maker = "maker" and reviewer = "reviewer" in
  let meta name = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name]) |> Result.get_ok in
  Masc.Keeper_meta_store.replace_snapshot config (meta maker) |> Result.get_ok;
  let maker_meta = match Masc.Keeper_meta_store.read_effective_meta_presence config maker |> Result.get_ok with
    | Meta_present meta -> meta
    | Meta_absent -> Alcotest.fail "the source Keeper has no effective profile"
    | Meta_not_current reason -> Alcotest.fail reason in
  mkdir_p (Masc.Keeper_sandbox.host_root_abs_of_meta ~config maker_meta);
  let reviewer_entry = Masc.Keeper_registry.For_testing.register ~base_path reviewer (meta reviewer) in
  Atomic.set reviewer_entry.waiting_for_inference true;
  with_installed_runtime ~config (fun () ->
    ignore (create_one ~created_by:"originator" config "Start the observed Keeper turn");
    (match read_schedules config with
     | [request] -> enqueue_causal_schedule ~base_path ~keeper_name:maker request
     | _ -> Alcotest.fail "Task creation must wake only the maker");
    let selections = Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name:maker
      |> Result.get_ok in
    Patchbay_runtime.with_selected_turn_causality ~keeper_name:maker selections (fun () ->
      let started,_ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name:maker
        ~turn:(turn_ref maker) selections in
      let observed = Masc.Keeper_code_progress.begin_turn ~config ~meta:maker_meta started in
      Alcotest.(check bool) "the actual selected turn observes code output" true (Option.is_some observed);
      let inspect () = Dispatch_caller.with_keeper maker (fun () ->
        let outcome = Tool_dispatch.guarded_external_dispatch ~name:"inspect"
          ~schema:(`Assoc ["type", `String "object"]) ~args:(`Assoc [])
          ~handler:(fun ~name ~args:_ -> Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ()) () in
        Alcotest.(check bool) "the subscribed inspection completed" true (Tool_result.is_success outcome)) in
      inspect ();
      inspect ();
      Patchbay_runtime.on_keeper_turn_finished_with ~config ~keeper_name:maker ~started:(Some started)
        ~outcome:(Some Audit.Turn_substantive) ~publish:(Masc.Keeper_code_progress.close_turn ~config observed));
    Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config);
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    let state = read_raw (Patchbay_runtime.state_file_path ~config_root)
      |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> Result.get_ok in
    let group_id = Patchbay_first_class.validate_slug "reviewers" |> Result.get_ok in
    (match Patchbay_engine.group_inbox state ~group_id with
     | [first;second] ->
         Alcotest.(check bool) "two distinct tool occurrences wait with the same original causes" true
           (first.envelope.event_id <> second.envelope.event_id && first.envelope.causes <> []
            && first.envelope.causes = second.envelope.causes)
     | _ -> Alcotest.fail "expected two queued tool completions while the reviewer was busy");
    Atomic.set reviewer_entry.waiting_for_inference false;
    Patchbay_runtime.on_keeper_idle ~config ~now:t0 ~keeper_name:reviewer ();
    Unix._exit 47)

let test_group_settles_reserved_sibling_after_restart () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module E = Patchbay_engine in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat keepers "maker.toml")
    "[keeper]\nname=\"maker\"\ninstructions=\"Inspect\"\nsandbox_profile=\"docker\"\nsandbox_image=\"base\"\n";
  write_raw (Filename.concat keepers "reviewer.toml")
    "[keeper]\nname=\"reviewer\"\ngroup=\"reviewers\"\ninstructions=\"Review\"\n";
  write_raw (Filename.concat (Filename.concat config_root "groups") "reviewers.toml") "[group]\nname=\"Reviewers\"\n";
  write_carry_patch ~config_root ~name:"dispatch" [
    "[[cables]]\nid=\"entry\"\nfrom=\"keeper:originator.out.task_created\"\nto=\"keeper:maker.in.inbox\"\nwake=\"now\"\n";
    "[[cables]]\nid=\"inspect\"\nfrom=\"tool:inspect.out.succeeded\"\nto=\"group:reviewers.in.dispatch_one\"\nwake=\"now\"\n";
    carry_cable ~id:"held" ~from:"group:reviewers.out.stalled" ~to_:"keeper:stall-reader.in.inbox";
    carry_cable ~id:"idle" ~from:"group:reviewers.out.all_idle" ~to_:"keeper:idle-reader.in.inbox" ];
  let exe = Unix.realpath Sys.executable_name in
  let child = Unix.create_process exe [|exe;"--cut-after-group-reservation";base_path|] Unix.stdin Unix.stdout Unix.stderr in
  (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED 47 -> ()
   | _ -> Alcotest.fail "the publisher did not stop after handing off the first group wake");
  let group_id = Patchbay_first_class.validate_slug "reviewers" |> Result.get_ok in
  let inbox () = read_raw (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> E.state_of_yojson |> Result.get_ok |> fun state -> E.group_inbox state ~group_id in
  let root = match inbox () with
    | [{ envelope={ causes=[root]; _ }; _ }] -> root
    | _ -> Alcotest.fail "one sibling with the original input must survive the publisher" in
  let task_event = read_schedules config |> List.find_map (fun request ->
      match Schedule_payload_projection.patchbay_wake_receipt request |> Result.get_ok with
      | Some receipt when receipt.primary.ref_cable_id = "entry" -> Some receipt.event
      | Some _ | None -> None) |> Option.get in
  Alcotest.(check (pair string string)) "the surviving root is the Task that actually woke the maker"
    (task_event.event_id, Patchbay_signal.envelope_revision_digest task_event)
    (root.root_event_id, root.revision_digest);
  let visit : Patchbay_signal.cable_visit = { patch_id="dispatch"; cable_id="inspect"; recipient=Keeper_visit "reviewer" } in
  Alcotest.(check bool) "the queued snapshot predates its sibling's reservation" false (List.mem visit root.visits);
  let recover () = Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config) in
  let uncertain = Filename.concat keepers "unreadable.toml" in
  write_raw uncertain "[keeper\n";
  recover ();
  Alcotest.(check int) "a possible unreadable group member keeps the work pending" 1 (List.length (inbox ()));
  List.iter (fun name ->
    Alcotest.(check bool) (name ^ " has no receipt while group membership is uncertain")
      false (Sys.file_exists (carry_path ~config_root name))) ["stall-reader"; "idle-reader"];
  Sys.remove uncertain;
  recover ();
  recover ();
  Alcotest.(check int) "the fully visited group input was retired" 0 (List.length (inbox ()));
  Alcotest.(check (list string)) "only the original maker and first group dispatch were scheduled"
    ["maker"; "reviewer"] (woken_keepers config);
  List.iter (fun observer ->
    match read_carry_items (carry_path ~config_root observer) with
    | [entry] ->
        let causes = json_member "causes" entry |> E.causal_roots_of_yojson |> Result.get_ok in
        Alcotest.(check bool) (observer ^ " received the original revision and its reserved visit") true
          (match causes with [cause] -> cause.root_event_id = root.root_event_id
             && cause.revision_digest = root.revision_digest && List.mem visit cause.visits
           | _ -> false)
    | _ -> Alcotest.failf "%s should have exactly one receipt across recovery" observer)
    ["stall-reader"; "idle-reader"]

let crash_between_goal_primary_and_callback ~before_primary base_path goal_id criterion_revision =
  Eio_main.run @@ fun env ->
  (* The source worker can contend with the still-running Goal writer's
     lease. Its sleep must yield on this child's actual scheduler clock. *)
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config base_path in
  let keeper_name = "worker" in
  with_installed_runtime ~config (fun () ->
    Patchbay_runtime.with_turn_causality ~keeper_name (fun () ->
      let turn = Ids.Turn_ref.make ~trace_id:"durable-goal" ~absolute_turn:4 in
      let started, _ = Patchbay_runtime.on_keeper_turn_started ~config ~keeper_name ~turn in
      let prepared, send_prepared = Eio.Promise.create () in
      let on_disk, send_on_disk = Eio.Promise.create () in
      Goal_measurement.set_work_observer (function
        | Goal_measurement.Preparing _ as notice ->
            Patchbay_runtime.observe_measurement_work notice;
            Eio.Promise.resolve send_prepared ();
            Eio.Promise.await on_disk;
            if before_primary then Unix._exit 42
        | Committed _ ->
            (* The domain has persisted goals.json. No runtime callback, latest
               snapshot update or ledger append is allowed to run first. *)
            Unix._exit 41
        | Uncommitted _ -> Alcotest.fail "unexpected refused source before the requested cut");
      Eio.Fiber.both
        (fun () ->
          ignore (Goal_measurement.record config ~goal_id ~criterion_revision ~observed_value:"seen"
            ~evidence:"note:Goal primary survives" ~actor:(Goal_event_row.Keeper keeper_name));
          Alcotest.fail "Goal returned after the reserved crash")
        (fun () ->
          Eio.Promise.await prepared;
          let closed = Patchbay_runtime.prepare_turn_closure ~now:t0 ~keeper_name ~started:(Some started) in
          Alcotest.(check int) "only the prepared Goal commit can affect this close" 1 (List.length closed.required_measurements);
          ignore (Result.get_ok (Patchbay_runtime.admit_turn_closure ~config closed));
          Eio.Promise.resolve send_on_disk ())))

(* Both process cuts occur inside the original writer's distributed Goal
   lease. Drive its actual recorded expiry on an isolated clock. *)
let after_crashed_goal_lease config f =
  let path = Goal_store.goals_path config in
  let key = match Workspace_utils.key_of_path config path with
    | Some key -> key | None -> Alcotest.fail "the Goal primary is outside the fixture's backend" in
  let lease = match Workspace_utils.backend_get config ~key:("locks:" ^ key) with
    | Error error -> Alcotest.fail (Backend_types.show_error error)
    | Ok None -> Alcotest.fail "the child exited without holding the original Goal lease"
    | Ok (Some body) ->
        (match Backend.FileSystem.lock_info_of_json body with
         | Some lease -> lease | None -> Alcotest.fail "the crashed writer left an unreadable Goal lease") in
  let clock = Eio_mock.Clock.make () in
  let prior = Eio_context.snapshot_state () in
  let old_clock = if Time_compat.has_clock () then Eio_context.get_clock_opt () else None in
  Fun.protect ~finally:(fun () ->
      Eio_context.restore_state prior;
      match old_clock with Some clock -> Time_compat.set_clock clock | None -> Time_compat.clear_clock ())
    (fun () ->
      Eio_mock.Clock.set_time clock lease.expires_at;
      Time_compat.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
      Eio_context.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
      (match Workspace_utils.try_with_file_lock config path (fun () -> ()) with
       | Lock_contended -> ()
       | Lock_unavailable why -> Alcotest.fail why
       | Lock_acquired () -> Alcotest.fail "the crashed writer's unexpired lease was taken");
      Eio_mock.Clock.set_time clock (Float.next_after lease.expires_at Float.infinity);
      f ())

let test_goal_work_recovers_without_the_commit_callback () =
  List.iter (fun boundary -> with_workspace (fun ~base_path ~config_root ~config ->
    ignore (Workspace.init config ~agent_name:(Some "worker"));
    let goal, _, _ = Result.get_ok (Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "planner")
       ~title:"Recover committed Keeper measurements" ~measure:Goal_measure_fixture.measure ~procedure:"count" ()) in
    if not (List.mem boundary [`Rival_ack;`Rival_ack_then_measure]) then
      ignore (Result.get_ok (Goal_store.flush_pending_events config));
    write_carry_patch ~config_root ~name:"goal-durable"
      [carry_cable ~id:"close" ~from:"keeper:worker.out.turn_closed" ~to_:"keeper:audit.in.inbox"];
    let committed = match boundary with
      | `Before_primary | `Rival_commit | `Rival_review | `Rival_create | `Rival_ack | `Rival_ack_then_measure
      | `Primary_unavailable -> false
      | `Primary_only | `In_ledger | `Torn_ledger | `Lost_history | `Lost_outbox -> true in
    let mode = if committed then "--cut-goal-primary" else "--cut-before-goal-primary" in
    let exe = Unix.realpath Sys.executable_name in
    let child = Unix.create_process exe [|exe;mode;base_path;goal.id;goal.criterion_revision|]
        Unix.stdin Unix.stdout Unix.stderr in
    (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED code when code=(if committed then 41 else 42) -> ()
     | _ -> Alcotest.fail "Goal writer did not stop at the requested primary boundary");
    after_crashed_goal_lease config (fun () ->
    let engine () = read_raw (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string
        |> Patchbay_engine.state_of_yojson |> Result.get_ok in
    let witness = match Patchbay_engine.measurement_witnesses (engine ()) with
      | [w] -> w | _ -> Alcotest.fail "missing original witness in the dependent source" in
    let receiver = carry_path ~config_root "audit" in
    let recover () = Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config) in
    let remains_parked () =
      Alcotest.(check bool) "the one unresolved Goal remains in durable state" true
        (Patchbay_engine.measurement_witnesses (engine ()) = [witness]);
      Alcotest.(check bool) "a source with indeterminate evidence cannot fire" false (Sys.file_exists receiver) in
    let replace key value json =
      `Assoc ((key,value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc json)) in
    let unresolved label =
      let answers,issue = Goal_measurement.resolve_work config [witness] in
      Alcotest.(check bool) label true (answers = [] && Option.is_some issue);
      recover (); remains_parked () in
    remains_parked ();
    (match boundary with
     | `Primary_only | `Before_primary -> ()
     | `Rival_commit ->
         ignore (Result.get_ok (Goal_measurement.record config ~goal_id:goal.id ~criterion_revision:goal.criterion_revision
             ~observed_value:"different transaction" ~evidence:"note:confirmed by operator" ~actor:(Person "planner")))
     | `Rival_review ->
         let ledger = Goal_store.goal_events_path config in
         let prefix = read_raw ledger in
         let effects _ () = [Goal_event_row.Criterion_reviewed
           {request_id="other-review";criterion_revision=goal.criterion_revision; verdict=Deferred}] in
         ignore (Result.get_ok (Goal_store.transact_goal config ~goal_id:goal.id ~effects
           (fun current -> Ok (current,()))));
         ignore (Result.get_ok (Goal_store.flush_pending_events config));
         (* Reproduce an interrupted turn whose primary predates the optional
            interval certificate. Only the real review row can settle it. *)
         let path = Goal_store.goals_path config in
         let fields = read_raw path |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_assoc in
         write_raw path (Yojson.Safe.to_string (`Assoc (List.remove_assoc "measurement_revision_bound" fields)));
         let whole = read_raw ledger in
         let reviewed = String.sub whole (String.length prefix) (String.length whole - String.length prefix)
             |> Yojson.Safe.from_string in
         let payload = json_member "payload" reviewed in
         List.iter (fun (label,invalid) ->
           let line = replace "payload" invalid reviewed |> Yojson.Safe.to_string in
           Alcotest.(check bool) "the ledger refuses a malformed review" true
             (Result.is_error (Goal_event_row.ledger_row_of_line line));
           write_raw ledger (prefix ^ line ^ "\n");
           unresolved label)
           ["a viable review needs a reason", replace "verdict" (`String "viable") payload;
            "a revision request needs a nonblank reason",
              (replace "verdict" (`String "needs_revision") payload |> replace "reason" (`String " "));
            "a deferred review cannot carry a reason", replace "reason" (`String "wait") payload;
            "a deferred review rejects unexpected fields", replace "other" (`Bool true) payload];
         write_raw ledger whole
     | `Rival_create ->
         ignore (Result.get_ok (Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "planner")
           ~title:"A different Goal owns this revision" ~measure:Goal_measure_fixture.measure ~procedure:"count" ()))
     | `Rival_ack -> ignore (Result.get_ok (Goal_store.flush_pending_events config))
     | `In_ledger ->
         ignore (Result.get_ok (Goal_store.flush_pending_events config));
         let path = Goal_store.goals_path config and ledger = Goal_store.goal_events_path config in
         let primary = read_raw path and complete = read_raw ledger in
         let false_bound = `Int (witness.store_revision - 1) in
         let tampered = replace "measurement_revision_bound" false_bound (Yojson.Safe.from_string primary) in
         write_raw path (Yojson.Safe.to_string tampered);
         unresolved "the primary cannot exclude an actual ledger commit";
         (* The ACK of the initial creation took the preceding revision.
            The real receipt certifies that gap independently of the primary. *)
         let earlier = {witness with measurement_id="prepared-before-ack";
                            store_revision=witness.store_revision - 1} in
         let answers,issue = Goal_measurement.resolve_work config [witness;earlier] in
         Alcotest.(check bool) "the conflict suspends only the affected turn" true
           (answers = [earlier,Patchbay_causes.Measurement.Aborted] && Option.is_some issue);
         Sys.remove ledger;
         unresolved "a missing ledger cannot corroborate an exclusion";
         write_raw ledger "";
         unresolved "an empty ledger cannot corroborate an exclusion";
         write_raw ledger (String.sub complete 0 (String.length complete - 1));
         unresolved "a torn receipt cannot corroborate an exclusion";
         write_raw path primary;
         write_raw ledger (complete ^ "{broken\n");
         let answers,issue = Goal_measurement.resolve_work config [witness] in
         Alcotest.(check bool) "a damaged later line preserves an exact confirmation" true
           (answers = [witness,Patchbay_causes.Measurement.Recorded] && Option.is_some issue);
         write_raw ledger complete;
         let effects _ () = [Goal_event_row.Measured {
           measurement_id="another-observation"; criterion_revision=goal.criterion_revision;
           observed_value="later"; evidence="note:after the original"; by=Person "planner";
           recorded_at=goal.updated_at; work=None}] in
         ignore (Result.get_ok (Goal_store.transact_goal ~effects config ~goal_id:goal.id
           (fun current -> Ok (current,()))));
         let intact = read_raw path in
         let state = Yojson.Safe.from_string intact in
         let later = match json_list (json_member "pending_events" state) with
           | [later] -> later | _ -> Alcotest.fail "expected only the later measurement" in
         let payload = json_member "payload" later in
         let change_later value =
           let pending = replace "payload" value later in
           write_raw path (Yojson.Safe.to_string (replace "pending_events" (`List [pending]) state)) in
         change_later (replace "previous_measurement_bound" false_bound payload);
         unresolved "an outbox interval cannot cross the original ledger receipt";
         change_later (replace "evidence" (`String "not a reference") payload);
         let answers,issue = Goal_measurement.resolve_work config [witness] in
         Alcotest.(check bool) "a disjoint later interval does not obstruct the receipt" true
           (answers = [witness,Patchbay_causes.Measurement.Recorded] && Option.is_none issue);
         write_raw path intact
     | `Rival_ack_then_measure ->
         ignore (Result.get_ok (Goal_store.flush_pending_events config));
         let path = Goal_store.goal_events_path config in
         let prefix = read_raw path in
         ignore (Result.get_ok (Goal_measurement.record config ~goal_id:goal.id ~criterion_revision:goal.criterion_revision
             ~observed_value:"new observation" ~evidence:"note:after ACK" ~actor:(Person "planner")));
         let whole = read_raw path in
         let later = String.sub whole (String.length prefix) (String.length whole - String.length prefix)
           |> Yojson.Safe.from_string in
         let payload = json_member "payload" later in
         List.iter (fun (label,invalid) ->
           let line = replace "payload" invalid later |> Yojson.Safe.to_string in
           Alcotest.(check bool) "the ledger projection rejects the malformed measurement" true
             (Result.is_error (Goal_event_row.ledger_row_of_line line));
           write_raw path (prefix ^ line ^ "\n");
           unresolved label)
           ["a malformed evidence reference cannot prove the ACK gap",
             replace "evidence" (`String "not a reference") payload;
            "an unexpected measurement field cannot prove the ACK gap",
             replace "unexpected" (`Bool true) payload];
         write_raw path whole
     | `Lost_outbox ->
         let path = Goal_store.goals_path config in
         let whole = read_raw path in
         let fields = Yojson.Safe.from_string whole |> Yojson.Safe.Util.to_assoc in
         write_raw path (Yojson.Safe.to_string (`Assoc (List.remove_assoc "pending_events" fields)));
         recover (); remains_parked ();
         write_raw path whole
     | `Lost_history ->
         let path = Goal_store.goal_events_path config in
         let before = read_raw path in
         ignore (Result.get_ok (Goal_store.flush_pending_events config));
         let whole = read_raw path in
         write_raw path before;
         recover (); remains_parked ();
         let line event_id (kind,payload) =
           let event : Goal_store.pending_event = {event_id;goal_id=goal.id;store_revision=witness.store_revision;
                                                  recorded_at=goal.updated_at;kind;payload} in
           Yojson.Safe.to_string (Goal_store.pending_event_to_yojson event) ^ "\n" in
         let proves label history =
           write_raw path (before ^ history);
           let answers,issue = Goal_measurement.resolve_work config [witness] in
           Alcotest.(check bool) label true
             (answers = [witness,Patchbay_causes.Measurement.Aborted] && Option.is_none issue) in
         let by = Goal_event_row.Person "planner" in
         let updated = {goal with priority=Goal_store.min_priority} in
         let edit = Goal_event_row.edited ~by ~previous:goal updated |> Option.get |> line "edit" in
         let snapshot = Goal_event_row.updated ~by ~store_version:witness.store_revision updated
             |> line "updated" in
         let previous = {goal with phase=Goal_phase.Completed} in
         let archive = Goal_event_row.encode ~previous_measurement_bound:(witness.store_revision - 1)
             ~previous goal (Proof_reopened {by;previous_completion=`Assoc ["state",`String "unknown"]})
             |> Result.get_ok |> line "archive" in
         let reopen = Goal_event_row.phase_changed ~previous goal (Public_action {action=Reopen;by})
             |> Option.get |> line "reopen" in
         write_raw path (before ^ line "unverified" (Goal_store.Edited,`Assoc []));
         unresolved "a bare edit envelope cannot prove a competing write";
         write_raw path (before ^ edit);
         unresolved "the priority change requires its full updated Goal";
         proves "the updated snapshot owns the edit revision" (snapshot ^ edit);
         write_raw path (before ^ archive);
         unresolved "an unknown archived proof alone cannot prove a reopen";
         proves "the actual reopen transition owns the archive revision" (archive ^ reopen);
         write_raw path whole
     | `Torn_ledger ->
         ignore (Result.get_ok (Goal_store.flush_pending_events config));
         let path = Goal_store.goal_events_path config in
         let whole = read_raw path in
         assert (String.ends_with ~suffix:"\n" whole);
         write_raw path (String.sub whole 0 (String.length whole - 1));
         recover (); remains_parked ();
         write_raw path whole
     | `Primary_unavailable ->
         let path = Goal_store.goals_path config in
         let whole = read_raw path in
         write_raw path "{";
         recover (); remains_parked ();
         write_raw path whole);
    recover (); recover ();
    match read_carry_items receiver with
    | [row] ->
        let roots = json_member "causes" row |> Patchbay_engine.causal_roots_of_yojson |> Result.get_ok in
        Alcotest.(check bool) "the original work advances only if it actually committed" committed
          (List.exists (fun (r : Patchbay_signal.causal_root) ->
             String.equal r.root_event_id witness.measurement_id && String.equal r.revision_digest witness.revision) roots);
        Alcotest.(check int) "the original waiting source has a terminal result" 0
          (List.length (Patchbay_engine.measurement_witnesses (engine ())))
    | _ -> Alcotest.fail "expected one recovered original close")))
    [`Primary_only;`In_ledger;`Torn_ledger;`Lost_history;`Before_primary;`Rival_commit;
     `Rival_review;`Rival_create;`Rival_ack;`Rival_ack_then_measure;`Lost_outbox;`Primary_unavailable]

let run_task_recovery_child operation base_path task_id =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config base_path in
  Patchbay_runtime.register_active_config config;
  Patchbay_runtime.install ();
  (match operation with
   | `Commit -> submit_domain_task config ~keeper_name:"worker" task_id
   | `Recover ->
       ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config));
       ignore (Result.get_ok (Patchbay_runtime.retry_pending_deliveries ~config)));
  Unix._exit 0

let run_task_child ~base_path ~task_id mode =
  let exe = Unix.realpath Sys.executable_name in
  let pid = Unix.create_process exe [|exe; mode; base_path; task_id|] Unix.stdin Unix.stdout Unix.stderr in
  match snd (Masc_test_deps.waitpid_nointr pid) with
  | Unix.WEXITED 0 -> () | _ -> Alcotest.fail ("child failed " ^ mode)

let outbox_rows config =
  let module I = Patchbay_task_input in
  let rec collect state = match I.head state with
    | None -> []
    | Some row -> row :: collect (I.acknowledge row state) in
  collect (Workspace_backlog.read_backlog_r config |> Result.get_ok).patchbay_task_inputs

let reject_rewritten_task_input label (row:Patchbay_task_input.committed) input =
  let module I = Patchbay_task_input in
  let state, _ = I.record ~sequence:row.sequence input I.empty in
  Alcotest.(check bool) label true (Result.is_error (I.of_yojson (I.to_yojson state)))

let reject_rewritten_task_details label (row:Patchbay_task_input.committed) edit =
  let module I = Patchbay_task_input in
  let evidence = I.evidence row.input |> Result.get_ok |> Option.get in
  let fields = Yojson.Safe.from_string evidence.details |> Yojson.Safe.Util.to_assoc in
  let details = Yojson.Safe.to_string (`Assoc (edit fields)) in
  reject_rewritten_task_input (label ^ " in the outbox")
    row {row.input with canonical_details=Some details};
  let retained = I.evidence_to_yojson evidence |> Yojson.Safe.Util.to_assoc in
  let rewritten = `Assoc (("details", `String details) :: List.remove_assoc "details" retained) in
  Alcotest.(check bool) (label ^ " in retained evidence") true
    (Result.is_error (I.evidence_of_yojson rewritten))

let cut_task_ack config event_id =
  let interrupted = Workspace_patchbay_task_outbox.drain config ~accept:(fun row ->
    Result.get_ok (Patchbay_runtime.receive_committed_task ~config row);
    if row.input.event_id = event_id then Error "the process stopped before acknowledging this row"
    else Ok ()) in
  Alcotest.(check bool) "engine acceptance precedes the outstanding acknowledgement" true
    (Result.is_error interrupted && (List.hd (outbox_rows config)).input.event_id = event_id)

let test_task_outbox_after_engine_and_ack_failure () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  ignore (Workspace.init config ~agent_name:(Some "worker"));
  let task_id = create_one config "keep the original submission" in
  (match Workspace_task.claim_task_r config ~agent_name:"worker" ~task_id ~auto_start:true () with
   | Ok _ -> () | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
  write_carry_patch ~config_root ~name:"source"
    [carry_cable ~id:"one" ~from:"domain:tasks.out.task_submitted" ~to_:"keeper:audit.in.inbox"];
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  let child = run_task_child ~base_path ~task_id in
  write_raw state_path "{invalid engine";
  child "--commit-patchbay-task";
  let pending () = Patchbay_task_input.head (Workspace_backlog.read_backlog config).patchbay_task_inputs in
  let row = Option.get (pending ()) in
  Alcotest.(check string) "the backlog commit kept the immutable original Task" task_id row.input.task_id;
  Alcotest.(check (option string)) "committed owner survived producer death" (Some "worker") row.input.owner;
  Alcotest.(check bool) "no receiver while the engine is unusable" false
    (Sys.file_exists (carry_path ~config_root "audit"));
  write_raw state_path (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson Patchbay_engine.empty_state));
  cut_task_ack config row.input.event_id;
  Alcotest.(check bool) "source survives the acknowledgement cut" true (pending () = Some row);
  child "--recover-patchbay-task";
  Alcotest.(check bool) "backlog source acknowledged after process replay" true (pending () = None);
  match read_carry_items (carry_path ~config_root "audit") with
  | [receipt] ->
      Alcotest.(check string) "the exact source was delivered once" row.input.event_id (json_member "event_id" receipt |> json_string);
      Alcotest.(check string) "the committed Task revision survived" row.input.revision_digest
        (List.hd (json_member "refs" receipt |> json_list) |> json_member "revision_digest" |> json_string)
  | rows -> Alcotest.failf "expected one source receipt after two recoveries, got %d" (List.length rows)

let link_cable ~id ~from ~keeper ~goal_id =
  Printf.sprintf
    "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"carry\"\nwhen=%S\nexclude_actor=false\n"
    id from ("keeper:" ^ keeper ^ ".in.inbox") ("goal:" ^ goal_id)

let test_creation_outbox_recovery () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module I = Patchbay_task_input in
  write_carry_patch ~config_root ~name:"source"
    [carry_cable ~id:"all" ~from:"keeper:planner.out.task_created" ~to_:"keeper:audit.in.inbox";
     link_cable ~id:"linked" ~from:"domain:tasks.out.task_created" ~keeper:"linked" ~goal_id:"goal-b"];
  let path = Patchbay_runtime.state_file_path ~config_root in
  write_raw path "{invalid";
  let task_id, batch = with_installed_runtime ~config (fun () ->
    let single = create_one ~created_by:"planner" config "first" in
    let result = Workspace.batch_add_tasks_with_contracts_result ~created_by:"planner" config
        ["second",2,"",None,Some "goal-b"; "third",2,"",None,None]
      |> Result.map_error Workspace.batch_add_tasks_error_to_string |> Result.get_ok in
    single, result.Workspace.task_ids) in
  let rows = outbox_rows config in
  Alcotest.(check (list string)) "each Task in the same primary batch has its own ordered source"
    (task_id :: batch) (List.map (fun (row:I.committed) -> row.input.task_id) rows);
  let ids = List.map (fun (row:I.committed) ->
      Alcotest.(check bool) "creation retains the creator and never counts as progress" true
        (row.input.work = Created && not row.changed && row.input.actor = Some "planner");
      reject_rewritten_task_input "a different creator cannot acquire the original creation"
        row {row.input with actor=Some "impostor"};
      let goal_ids = if row.input.goal_ids = Known [] then I.Known ["goal-b"] else I.Known [] in
      reject_rewritten_task_input "a stored creation cannot gain or lose a Goal"
        row {row.input with goal_ids};
      reject_rewritten_task_details "creation without title" row (List.remove_assoc "title");
      reject_rewritten_task_details "creation without explicit predecessor" row (List.remove_assoc "predecessor_task_id");
      reject_rewritten_task_details "creation with unexpected fields" row
        (fun fields -> ("notes", `String "added later") :: fields);
      reject_rewritten_task_details "creation with string priority" row
        (fun fields -> ("priority", `String "2") :: List.remove_assoc "priority" fields);
      row.input.event_id) rows in
  Alcotest.(check int) "the three creation IDs are distinct" 3 (List.length (List.sort_uniq String.compare ids));
  Unix.unlink path;
  cut_task_ack config (List.hd ids);
  run_task_child ~base_path ~task_id "--recover-patchbay-task";
  check_receipt_ids "the actual creator's cable replayed the original batch in order"
    (List.map (fun id -> "all", id) ids) (pending_receipt_ids ~config_root "audit");
  check_receipt_ids "the Goal filter receives only its original creation"
    ["linked", List.nth ids 1] (pending_receipt_ids ~config_root "linked");
  Alcotest.(check bool) "every creation is acknowledged" true (outbox_rows config = [])

let test_verdict_outbox_recovery () =
  List.iter (fun verdict ->
    with_workspace @@ fun ~base_path ~config_root ~config ->
    let module I = Patchbay_task_input in
    let expected, port = match verdict with
      | Masc_domain.Verdict_approved -> I.Approved "builder-a", "verdict_approved"
      | Verdict_rejected _ -> I.Rejected "builder-a", "verdict_rejected" in
    write_carry_patch ~config_root ~name:"source"
      [link_cable ~id:"decision" ~from:("keeper:builder-a.out." ^ port) ~keeper:"reviewer" ~goal_id:"goal-a";
       carry_cable ~id:"done" ~from:"domain:tasks.out.task_done" ~to_:"keeper:done-reader.in.inbox"];
    let path = Patchbay_runtime.state_file_path ~config_root in
    let task_id, verification_id, prior = with_installed_runtime ~config (fun () ->
      let task_id, verification_id = review_task ~goal_id:"goal-a" config in
      let prior = read_raw path in
      write_raw path "{invalid";
      decide_task config ~task_id ~verification_id ~verdict;
      task_id, verification_id, prior) in
    let rows = outbox_rows config in
    let decision = match verdict, rows with
      | Verdict_approved, [done_row; decision] when done_row.input.work=Completed -> decision
      | Verdict_rejected _, [decision] -> decision
      | (Verdict_approved | Verdict_rejected _), _ -> Alcotest.fail "wrong set of facts for the verdict" in
    Alcotest.(check bool) "the verdict has its own durable producer, authority, Goal and original ID" true
      (decision.input.event_id = verification_id && decision.input.work = expected && not decision.changed
       && decision.input.actor = Some "judge-9" && decision.input.owner = Some "builder-a"
       && decision.input.goal_ids = Known ["goal-a"]);
    reject_rewritten_task_input "a verdict cannot exchange its deciding authority for the producer"
      decision {decision.input with actor=decision.input.owner};
    reject_rewritten_task_input "an evaluator cannot inherit the producer's work"
      decision {decision.input with owner=decision.input.actor};
    reject_rewritten_task_details "missing verdict authority kind" decision (List.remove_assoc "authority_kind");
    reject_rewritten_task_details "unknown verdict authority kind" decision
      (fun fields -> ("authority_kind", `String "reviewer") :: List.remove_assoc "authority_kind" fields);
    reject_rewritten_task_details "untyped evaluator runtime" decision
      (fun fields -> ("evaluator_runtime", `Int 1) :: List.remove_assoc "evaluator_runtime" fields);
    (match verdict with
     | Verdict_approved ->
         reject_rewritten_task_details "approval with empty notes" decision
           (fun fields -> ("notes", `String "") :: List.remove_assoc "notes" fields);
         reject_rewritten_task_details "approval carrying a rejection reason" decision
           (fun fields -> ("reason", `String "missing output") :: fields)
     | Verdict_rejected _ ->
         reject_rewritten_task_details "rejection without reason" decision (List.remove_assoc "reason");
         reject_rewritten_task_details "rejection carrying approval notes" decision
           (fun fields -> ("notes", `String "accepted") :: fields));
    Workspace_goal_index.write_goal_task_links config [];
    write_raw path prior;
    cut_task_ack config verification_id;
    run_task_child ~base_path ~task_id "--recover-patchbay-task";
    check_receipt_ids "only the producer's original approval or rejection is routed"
      ["decision", verification_id] (pending_receipt_ids ~config_root "reviewer");
    Alcotest.(check bool) "only approval publishes task_done" (verdict=Masc_domain.Verdict_approved)
      (Sys.file_exists (carry_path ~config_root "done-reader"));
    Alcotest.(check bool) "the verdict was acknowledged" true (outbox_rows config = []))
    [Masc_domain.Verdict_approved; Verdict_rejected {reason="missing output"}]

let test_unreadable_task_links_wait_for_primary () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let goal_id = "goal-a" in
  write_carry_patch ~config_root ~name:"source"
    [link_cable ~id:"submission" ~from:"domain:tasks.out.task_submitted" ~keeper:"planner" ~goal_id];
  let task_id, original = with_installed_runtime ~config (fun () ->
    let created = Workspace.add_task_with_result ~goal_id config ~title:"linked work"
        ~priority:2 ~description:"" |> Result.map_error Workspace.add_task_error_to_string |> Result.get_ok in
    let task_id = created.Workspace.task_id in
    Workspace_task.claim_task_r config ~agent_name:"worker" ~task_id ~auto_start:true ()
      |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
    let links = Workspace_goal_index.goal_task_links_path config in
    let original = read_raw links in
    write_raw links "{unreadable";
    submit_domain_task config ~keeper_name:"worker" task_id;
    task_id,original) in
  let row = match outbox_rows config with
    | [row] when row.input.goal_ids = Awaiting_index -> row
    | _ -> Alcotest.fail "a damaged registry was accepted as an authoritative Goal snapshot" in
  Alcotest.(check bool) "the recovery link copy cannot authorize routing" false
    (Sys.file_exists (carry_path ~config_root "planner"));
  write_raw (Workspace_goal_index.goal_task_links_path config) original;
  cut_task_ack config row.input.event_id;
  Workspace_goal_index.write_goal_task_links config [];
  run_task_child ~base_path ~task_id "--recover-patchbay-task";
  check_receipt_ids "the recovered binding was frozen before the cut"
    ["submission", row.input.event_id] (pending_receipt_ids ~config_root "planner")

let test_goal_deletion_freezes_pending_task_links () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module I = Patchbay_task_input in
  let create_goal title =
    let goal,_,_ = Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "planner")
        ~title ~measure:Goal_measure_fixture.measure ~procedure:"observe" () |> Result.get_ok in
    goal.id in
  let goal_id = create_goal "Delete after repair" and shared = create_goal "Retain this Goal" in
  write_carry_patch ~config_root ~name:"source"
    [link_cable ~id:"before" ~from:"domain:tasks.out.task_submitted" ~keeper:"original" ~goal_id;
     link_cable ~id:"shared" ~from:"domain:tasks.out.task_submitted" ~keeper:"other" ~goal_id:shared];
  let links = Workspace_goal_index.goal_task_links_path config in
  let task_id, original = with_installed_runtime ~config (fun () ->
    let created = Masc.Task.Goal_assignment.add_task_with_result config ~goal_id ~title:"linked"
        ~priority:2 ~description:"" |> Result.map_error Workspace_task.add_task_error_to_string |> Result.get_ok in
    let task_id = created.task_id in
    Workspace_goal_index.write_goal_task_links_result config [goal_id,[task_id]; shared,[task_id]] |> Result.get_ok;
    let original = read_raw links in
    write_raw links "{unreadable";
    Workspace_task.claim_task_r config ~agent_name:"worker" ~task_id ~auto_start:true ()
      |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
    submit_domain_task config ~keeper_name:"worker" task_id;
    task_id,original) in
  let rows = outbox_rows config in
  let submission = match rows with
    | [claim;start;submit] when claim.input.work=Claimed && start.input.work=Started && submit.input.work=Submitted
        && List.for_all (fun (row:I.committed) -> row.input.goal_ids=Awaiting_index) rows -> submit
    | _ -> Alcotest.fail "the three original moves did not wait for the primary links" in
  write_raw links original;
  (match Goal_store.delete_goal config ~goal_id with
   | Ok Deleted -> ()
   | Ok (Deleted_with_orphaned_links detail) -> Alcotest.fail detail
   | Error e -> Alcotest.fail (Goal_store.delete_goal_error_to_string e));
  Alcotest.(check (list string)) "the live registry has already been pruned" [shared]
    (Workspace_goal_index.task_goals_authoritative_r config ~task_id |> Result.get_ok);
  let frozen = outbox_rows config in
  Alcotest.(check bool) "every original move retained its full pre-prune membership" true
    (List.map (fun (row:I.committed) -> row.input.event_id) rows =
     List.map (fun (row:I.committed) -> row.input.event_id) frozen
     && List.for_all (fun (row:I.committed) ->
          row.input.goal_ids=Known (List.sort String.compare [goal_id;shared])) frozen);
  cut_task_ack config submission.input.event_id;
  run_task_child ~base_path ~task_id "--recover-patchbay-task";
  check_receipt_ids "the removed Goal's cable sees the pre-deletion fact exactly once"
    ["before",submission.input.event_id] (pending_receipt_ids ~config_root "original");
  check_receipt_ids "the surviving Goal also receives the same occurrence once"
    ["shared",submission.input.event_id] (pending_receipt_ids ~config_root "other")

let test_unlinked_creations_pass_waiting_moves () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module I = Patchbay_task_input in
  (* Three claim+start commits allocate six sequences. Until they are
     acknowledged, the last sequence can exceed the backlog revision. *)
  let tasks = List.map (create_one config) ["first";"second";"third"] in
  Workspace_goal_index.write_goal_task_links_result config [] |> Result.get_ok;
  let links = Workspace_goal_index.goal_task_links_path config in
  let original = read_raw links in
  write_carry_patch ~config_root ~name:"source"
    [carry_cable ~id:"created" ~from:"keeper:planner.out.task_created" ~to_:"keeper:observer.in.inbox";
     carry_cable ~id:"started" ~from:"domain:tasks.out.task_started" ~to_:"keeper:audit.in.inbox"];
  let path = Patchbay_runtime.state_file_path ~config_root in
  let waiting, early, last = with_installed_runtime ~config (fun () ->
    write_raw links "{unreadable";
    List.iteri (fun i task_id ->
      Workspace_task.claim_task_r config ~agent_name:("worker-" ^ string_of_int i) ~task_id ~auto_start:true ()
      |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore) tasks;
    let waiting = outbox_rows config in
    Alcotest.(check int) "all moves remain in the Task authority" 6 (List.length waiting);
    let create title = create_one ~created_by:"planner" config title in
    ignore (create "ready one");
    ignore (create "ready two");
    let early = pending_receipt_ids ~config_root "observer" in
    Alcotest.(check int) "both independent creations reached their receiver before repair" 2 (List.length early);
    Alcotest.(check bool) "the two ACKs retained every blocked move" true (outbox_rows config=waiting);
    let snapshot = read_raw path in
    Alcotest.(check bool) "creations did not satisfy a turn's Task barrier" true
      (json_member "routed_task_sequence" (Yojson.Safe.from_string snapshot) = `Int 0);
    write_raw path "{invalid engine";
    let task_id = create "interrupted" in
    write_raw path snapshot;
    let last = match List.rev (outbox_rows config) with
      | row :: prior when row.input.task_id=task_id && row.input.work=Created
          && row.input.goal_ids=Known [] && List.rev prior=waiting -> row
      | _ -> Alcotest.fail "the interrupted creation was not committed behind the blocked moves" in
    waiting,early,last) in
  let interrupted = Workspace_patchbay_task_outbox.drain config ~accept:(fun row ->
    Alcotest.(check bool) "only the independent creation can cross the blocked head" true (row=last);
    Patchbay_runtime.receive_committed_task ~config row |> Result.get_ok;
    Error "exit after engine admission, before backlog ACK") in
  Alcotest.(check bool) "the lost ACK leaves both streams intact" true
    (Result.is_error interrupted && outbox_rows config=waiting @ [last]);
  let queued () = json_member "pending_sources" (Yojson.Safe.from_string (read_raw path)) |> json_list in
  let before_retry = queued () in
  Patchbay_runtime.receive_committed_task ~config last |> Result.get_ok;
  Alcotest.(check bool) "reaccepting the exact creation cannot allocate a second engine source" true
    (List.length before_retry=1 && queued ()=before_retry);
  write_raw links original;
  run_task_child ~base_path ~task_id:last.input.task_id "--recover-patchbay-task";
  check_receipt_ids "the earlier moves recover in order without losing the creation checkpoint"
    (List.filter_map (fun (row:I.committed) ->
         if row.input.work=Started then Some ("started",row.input.event_id) else None) waiting)
    (pending_receipt_ids ~config_root "audit");
  check_receipt_ids "the replayed creation fired once across the lost ACK"
    (early @ ["created",last.input.event_id]) (pending_receipt_ids ~config_root "observer");
  Alcotest.(check bool) "both streams finished" true (outbox_rows config=[])

let test_later_assignment_does_not_rewrite_a_pending_submission () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let goal,_,_ = Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "planner")
      ~title:"Link after submission" ~measure:Goal_measure_fixture.measure ~procedure:"observe" () |> Result.get_ok in
  write_carry_patch ~config_root ~name:"source"
    [carry_cable ~id:"all" ~from:"domain:tasks.out.task_submitted" ~to_:"keeper:audit.in.inbox";
     link_cable ~id:"later" ~from:"domain:tasks.out.task_submitted" ~keeper:"planner" ~goal_id:goal.id];
  let task_id = with_installed_runtime ~config (fun () ->
    let task_id = create_one config "originally unlinked" in
    Workspace_task.claim_task_r config ~agent_name:"worker" ~task_id ~auto_start:true ()
      |> Result.map_error Masc_domain.masc_error_to_string |> Result.get_ok |> ignore;
    let links = Workspace_goal_index.goal_task_links_path config in
    Workspace_goal_index.write_goal_task_links_result config [] |> Result.get_ok;
    let original = read_raw links in
    write_raw links "{unreadable";
    submit_domain_task config ~keeper_name:"worker" task_id;
    write_raw links original;
    Masc.Task.Goal_assignment.set_task_goal config ~task_id ~goal_id:goal.id
      |> Result.map_error Masc.Task.Goal_assignment.set_task_goal_error_to_string |> Result.get_ok;
    task_id) in
  let row = match outbox_rows config with
    | [row] when row.input.goal_ids = Known [] -> row
    | _ -> Alcotest.fail "the original goalless source lost its identity" in
  run_task_child ~base_path ~task_id "--recover-patchbay-task";
  check_receipt_ids "the original submission reached its audience"
    ["all", row.input.event_id] (pending_receipt_ids ~config_root "audit");
  Alcotest.(check bool) "the later assignment cannot wake the Goal cable retroactively"
    false (Sys.file_exists (carry_path ~config_root "planner"))

let () =
  match Array.to_list Sys.argv with
  | [_; "--cut-after-group-reservation"; base_path] -> cut_after_group_wake_reservation base_path
  | [_; "--read-selected-fusion"; base_path; expected; run_id] -> read_selected_fusion base_path expected run_id
  | [_; "--cut-idle-egress"; base_path; profile] ->
      cut_after_idle_egress ~recover_code:false ~profile_cut:(profile_cut_of_arg profile) base_path
  | [_; "--cut-recovered-idle-egress"; base_path; profile] ->
      cut_after_idle_egress ~recover_code:true ~profile_cut:(profile_cut_of_arg profile) base_path
  | [_; "--cut-goal-primary"; base_path; goal_id; revision] -> crash_between_goal_primary_and_callback ~before_primary:false base_path goal_id revision
  | [_; "--cut-before-goal-primary"; base_path; goal_id; revision] -> crash_between_goal_primary_and_callback ~before_primary:true base_path goal_id revision
  | [_; "--commit-patchbay-task"; base_path; task_id] -> run_task_recovery_child `Commit base_path task_id
  | [_; "--recover-patchbay-task"; base_path; task_id] -> run_task_recovery_child `Recover base_path task_id
  | [_; "--crash-patchbay-turn"; base_path; task_id] -> crash_causal_turn base_path task_id
  | _ -> Alcotest.run "Patchbay_runtime"
    [ ( "helpers"
      , [ Alcotest.test_case "tick boundary and carry path validation" `Quick
            test_turn_tick_boundary_and_carry_path
        ] )
    ; ( "causality", [Alcotest.test_case "admitted revisions survive source reordering and process exit" `Quick test_causal_revisions_survive_process_exit;
        Alcotest.test_case "normal and recovered close preserve one actual group idle across process exit" `Quick test_idle_egress_survives_process_exit;
        Alcotest.test_case "Goal primary without its commit callback resolves only the original waiting source" `Quick test_goal_work_recovers_without_the_commit_callback;
          Alcotest.test_case "failure before the prompt retains the selected source" `Quick test_preprompt_failure_preserves_selected_root;
          Alcotest.test_case "Board and Goal output is attributed by committed content" `Quick test_board_and_measure_content_are_attributable;
          Alcotest.test_case "Task backlog retains the source through admission and acknowledgement failures" `Quick test_task_outbox_after_engine_and_ack_failure;
          Alcotest.test_case "a private Join holds its closing Task and lets another claim through" `Quick test_private_join_defers_only_its_closing_task;
          Alcotest.test_case "unscoped v3 Task moves preserve their actor's order" `Quick test_unscoped_task_dependencies;
          Alcotest.test_case "a repeated submission in the same turn remembers the selected reviewer" `Quick test_repeated_submission_in_one_turn;
          Alcotest.test_case "dispatch_one reserves only the selected member for a submission" `Quick test_submission_visits_only_selected_members;
          Alcotest.test_case "single and batch creation survive admission failure and replay" `Quick test_creation_outbox_recovery;
          Alcotest.test_case "approval and rejection survive a lost acknowledgement" `Quick test_verdict_outbox_recovery;
          Alcotest.test_case "an unreadable Task link waits for the authoritative primary" `Quick test_unreadable_task_links_wait_for_primary;
          Alcotest.test_case "Goal deletion freezes repaired Task links before pruning" `Quick test_goal_deletion_freezes_pending_task_links;
          Alcotest.test_case "goalless creations pass blocked moves and survive a lost ACK" `Quick test_unlinked_creations_pass_waiting_moves;
          Alcotest.test_case "a later assignment cannot change a pending Task occurrence" `Quick test_later_assignment_does_not_rewrite_a_pending_submission;
          Alcotest.test_case "a departed closer's group hands its original input to a live peer" `Quick test_group_survives_departing_closer;
          Alcotest.test_case "a group settles its queued sibling after a reserved wake and restart" `Quick
            test_group_settles_reserved_sibling_after_restart;
          Alcotest.test_case "a competing Board write releases the refused comment's turn" `Quick
            (test_board_confirmation `Competing_writer);
          Alcotest.test_case "lost Board confirmation recovers the committed comment before closing" `Quick
            (test_board_confirmation `Lost_reply)] )
    ; ( "routing"
      , [ Alcotest.test_case "emit_trigger wake modes, schedule, carry, activity"
            `Quick test_emit_trigger_wake_modes_and_persistence
        ; Alcotest.test_case "queued wakes: what the Keeper's queue still holds"
            `Quick test_queued_wakes_follow_the_keeper_queue
        ; Alcotest.test_case "a cable's wakes: newest first, at most limit"
            `Quick test_cable_wakes_newest_first
        ; Alcotest.test_case "cable history and queues follow the original scheduled occurrence"
            `Quick test_scheduled_cable_wakes
        ; Alcotest.test_case "carry: four receipts ride one turn, no schedule"
            `Quick test_carry_receipts_ride_one_turn
        ; Alcotest.test_case "carry: a rested turn leaves the receipt" `Quick
            test_carry_rested_turn_leaves_the_receipt
        ; Alcotest.test_case "carry: after a failed turn it rides once more"
            `Quick test_carry_failed_turn_rides_again_once
        ; Alcotest.test_case
            "carry: a turn dropped before it settles (a restart) leaves it"
            `Quick test_carry_unsettled_turn_leaves_the_receipt
        ; Alcotest.test_case "carry: turn_closed to the same Keeper makes no turn"
            `Quick test_carry_turn_closed_to_self_makes_no_turn
        ; Alcotest.test_case
            "a turn closed before its first request gets a minted id" `Quick
            test_turn_closed_before_the_first_request_gets_a_minted_id
        ; Alcotest.test_case "a verdict event is named by its verification"
            `Quick test_verdict_event_is_named_by_its_verification
        ; Alcotest.test_case "one invalid deadline holds only its source"
            `Quick test_invalid_deadline_holds_only_its_source
        ; Alcotest.test_case "a direct add-on cue steers only the selected recipient"
            `Quick test_steer_is_a_property_of_the_selected_output
        ; Alcotest.test_case "a wake and a carry line read one event the same"
            `Quick test_wake_and_carry_read_one_event_the_same
        ; Alcotest.test_case "a move goes to the owner it committed" `Quick
            test_a_move_goes_to_the_owner_it_committed
        ; Alcotest.test_case "carry: every event reads as the Work it is about"
            `Quick test_every_fact_reads_as_work
        ; Alcotest.test_case "scheduled replies wait for a wake and survive rewiring"
            `Quick test_schedule_reply_waits_for_active_cable
        ; Alcotest.test_case
            "carry: a receipt that does not read back is left out and waits"
            `Quick test_carry_unreadable_receipt_is_left_out
        ; Alcotest.test_case
            "carry: an installed runtime with no patch writes nothing"
            `Quick test_installed_runtime_without_patches_writes_nothing
        ; Alcotest.test_case "carry: a group broadcast rides each member" `Quick
            test_carry_group_broadcast_rides_each_member
        ; Alcotest.test_case "carry: a receipt arriving mid-turn waits" `Quick
            test_carry_receipt_arriving_mid_turn_waits
        ; Alcotest.test_case "carry: a delayed matching cable ID belongs to its own patch"
            `Quick test_delayed_carry_on_same_named_cable_in_another_patch
        ; Alcotest.test_case "carry: a missing or unreadable file" `Quick
            test_carry_file_missing_or_unreadable
        ; Alcotest.test_case "different tasks on one cable survive a failed carry turn"
            `Quick test_two_tasks_wait_for_group_and_survive_a_failed_carry_turn
        ; Alcotest.test_case "runtime-only bootstrap uses the trusted empty Keeper registration"
            `Quick test_runtime_only_bootstrap_routes_empty_registered_fleet
        ; Alcotest.test_case "membership change settles an exhausted group through the real receivers" `Quick
            test_membership_change_releases_exhausted_group
        ; Alcotest.test_case "on_keeper_idle drains durable group inbox" `Quick
            test_on_keeper_idle_drains_group_inbox
        ; Alcotest.test_case "corrupt patchbay-state.json refused without overwrite"
            `Quick test_corrupt_state_refused_without_overwrite
        ; Alcotest.test_case "concurrent Eio fibers serialize without deadlock"
            `Quick test_concurrent_emit_trigger_fibers
        ; Alcotest.test_case
            "install chains hooks, deduplicates task digests, ignores Deferred"
            `Quick test_install_chains_prior_task_transition_hook
        ; Alcotest.test_case
            "observe_tool_dispatch drains asynchronously under Eio root switch"
            `Quick test_tool_dispatch_async_under_root_switch
        ; Alcotest.test_case
            "live task_submitted and verdict producer heard at keeper and group"
            `Quick test_runtime_heard_at_keeper_and_group_jacks
        ; Alcotest.test_case "a Fusion decision survives only in its selected Keeper contexts" `Quick
            test_fusion_result_reaches_only_selected_keepers
        ; Alcotest.test_case "native Fusion degradation cannot refresh an empty returning turn" `Quick
            (test_fusion_return_preserves_visited_work `Empty)
        ; Alcotest.test_case "a real Task submission permits one new Fusion return" `Quick
            (test_fusion_return_preserves_visited_work `Task)
        ; Alcotest.test_case "a real Goal measurement permits one new Fusion return" `Quick
            (test_fusion_return_preserves_visited_work `Measurement)
        ; Alcotest.test_case "a held Fusion return still crosses a new cable and a one-way recipient" `Quick
            (test_fusion_return_preserves_visited_work `New_route)
        ; Alcotest.test_case
            "16-hex boot_nonce event_ids and group out.all_idle emission"
            `Quick test_boot_nonce_event_ids_and_group_all_idle
        ] )
    ; ( "task creation"
      , [ Alcotest.test_case "a Task is created with no patchbay" `Quick
            test_a_task_is_created_with_no_patchbay
        ; Alcotest.test_case "a Task is created when its observer raises"
            `Quick test_a_task_is_created_when_its_observer_raises
        ; Alcotest.test_case "a cancellation from the observer propagates"
            `Quick test_a_cancellation_from_the_observer_propagates
        ; Alcotest.test_case "a Task the coordinator creates wakes one worker"
            `Quick test_a_task_the_coordinator_creates_wakes_one_worker
        ; Alcotest.test_case
            "a goal filter hears Tasks created under its Goal" `Quick
            test_a_goal_filter_hears_tasks_created_under_its_goal
        ; Alcotest.test_case
            "a goal filter hears a submitted Task linked to its Goal" `Quick
            test_a_goal_filter_hears_a_submitted_task_linked_to_its_goal
        ; Alcotest.test_case
            "a goal filter hears an approved Task linked to its Goal" `Quick
            test_a_goal_filter_hears_an_approved_task_linked_to_its_goal
        ; Alcotest.test_case "install routes a created Task" `Quick
            test_install_routes_a_created_task
        ; Alcotest.test_case
            "a worker the engine does not admit takes no work" `Quick
            test_a_worker_the_engine_does_not_admit_takes_no_work
        ; Alcotest.test_case
            "an uncertain zone leaves the group inbox" `Quick
            test_an_uncertain_zone_leaves_the_group_inbox
        ; Alcotest.test_case "a batch announces each Goal trimmed" `Quick
            test_a_batch_announces_each_goal_trimmed
        ] )
    ; ( "observers"
      , [ Alcotest.test_case "a pass that fires announces the patchbay" `Quick
            test_a_pass_that_fires_announces_the_patchbay
        ; Alcotest.test_case "retry announces only committed delivery changes" `Quick
            test_delivery_retry_announcements
        ] )
    ]
