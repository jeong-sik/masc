(** Stage 2 live runtime unit tests for [Masc.Patchbay_runtime]. *)

module Patchbay_event_words = Masc.Patchbay_event_words
module Patchbay_group_rosters = Masc.Patchbay_group_rosters
module Patchbay_keeper_delivery = Masc.Patchbay_keeper_delivery
module Patchbay_routing = Masc.Patchbay_routing
module Patchbay_kept_sources = Masc.Patchbay_kept_sources
module Patchbay_runtime = Masc.Patchbay_runtime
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

(* The Keepers the cables of this file deliver to. A cable delivers only to a
   declared Keeper, so each is declared in every workspace. A test that puts
   one in a group writes its own declaration over this one. *)
let receivers =
  [ "alpha"; "beta"; "gamma"; "watcher"; "lead"; "reviewer"; "coordinator"
  ; "planner"; "toolwatch"; "asyncwatch"; "builder-a"; "builder-b"; "rev-a"
  ; "rev-b"; "worker-a"; "worker-b"; "approver"; "auditor" ]

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  (* A fiber that finds the backlog lock held sleeps before it tries again.
     With no clock in the Eio context, as here, that sleep is
     Time_compat.sleep, which fails when no clock is set. *)
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Time_compat.clear_clock ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      List.iter
        (fun name ->
          Masc_test_deps.declare_fixture_keeper ~base_path
            ~sandbox_profile:None name)
        receivers;
      let config_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path
      in
      f ~env ~base_path ~config_root ~config)

let with_workspace f =
  with_workspace_env (fun ~env:_ ~base_path ~config_root ~config -> f ~base_path ~config_root ~config)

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

(* Writes the outbox row of [observation] and records the move under the
   backlog lock, as a task tool's commit does, and the move is observed once
   the lock is released. The Task itself is left as it is: a test that
   publishes a move by another agent keeps the owner it set up. A routing
   pass removing a row never writes the backlog between this read and this
   write. *)
let publish_committed_move config observation () =
  match
    Workspace_task_observation.with_backlog_lock config (fun ~record ->
        let backlog = Workspace_backlog.read_backlog config in
        let committed, after_primary_commit =
          Workspace_task_observation.stage_source config backlog observation
        in
        match
          Workspace_backlog.write_backlog_result ?after_primary_commit config
            committed
        with
        | Ok _ -> Ok (record observation)
        | Error msg -> Alcotest.failf "write_backlog_result: %s" msg)
  with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "with_backlog_lock: %s"
        (Masc_domain.masc_error_to_string err)

let read_schedules config =
  match Schedule_store.read_state_result config with
  | Ok st -> st.schedules
  | Error err ->
      Alcotest.failf "Schedule_store.read_state_result failed: %s"
        (Schedule_store.read_error_to_string err)

module Keepalive = Env_config_keeper.KeeperKeepalive
module Signal = Masc.Keeper_keepalive_signal

(* The patchbay rows waiting in [keeper_name]'s event queue: each one's event
   id, urgency and sentence. *)
let queued_events ~(config : Workspace.config) keeper_name =
  Masc_test_deps.queued_patchbay_events ~base_path:config.base_path
    ~keeper_name
  |> List.map (fun (event_id, urgency, sentence) ->
         (event_id, Keeper_event_queue.urgency_to_string urgency, sentence))

let check_rows label expected rows =
  Alcotest.(check (list (triple string string string))) label expected rows

(* The same rows by event id, each with its sentence and with the words that
   came beside it. *)
let check_told label expected ~base_path keeper_name =
  let told =
    match
      Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
    with
    | Error detail -> Alcotest.fail detail
    | Ok queue ->
        List.filter_map
          (fun stimulus ->
            Option.map
              (fun (event : Keeper_event_queue.patchbay_event) ->
                (event.pe_event_id, (event.pe_sentence, event.pe_outcome)))
              (Keeper_event_queue.patchbay_event stimulus))
          (Keeper_event_queue.to_list queue)
  in
  Alcotest.(check (list (pair string (pair string (option string)))))
    label expected
    (List.sort compare told)

(* Where the passage record is kept. *)
let passage_record_dir (config : Workspace.config) =
  Filename.concat (Workspace.masc_dir config) "patchbay-passages"

(* A running Keeper as the registry holds one, so a wake has a fiber flag and
   a tick deadline to land on. *)
let register_running ~(config : Workspace.config) name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ ("name", `String name); ("trace_id", `String ("trace-" ^ name)) ])
  with
  | Error detail -> Alcotest.failf "keeper meta for %s: %s" name detail
  | Ok meta ->
      ignore
        (Masc.Keeper_registry.For_testing.register
           ~base_path:config.base_path name meta
          : Masc.Keeper_registry.registry_entry)

(* Whether the running Keeper [name] was told to wake now. *)
let woken_now ~(config : Workspace.config) name =
  match Masc.Keeper_registry.get ~base_path:config.base_path name with
  | Some entry -> Masc.Keeper_wake_flag.get entry.fiber_wakeup
  | None -> Alcotest.failf "%s is not registered" name

(* Each wake leaves one row in its Keeper's queue and no schedule. The row's
   urgency records the wake, and the wake decides how a running Keeper is
   told: [now] sets its wake flag, [at_tick] sets its next tick boundary as a
   deadline, [carry] tells it nothing. *)
let test_emit_trigger_wake_modes () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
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
    {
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
  let keepers = [ "alpha"; "beta"; "gamma" ] in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun keeper_name ->
          Signal.clear_at_tick_pending ~base_path:config.base_path ~keeper_name)
        keepers;
      Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) keepers;
      let effects = Patchbay_routing.emit_trigger ~config ~now env in
      Alcotest.(check int) "3 Wake_keeper effects dispatched" 3 (List.length effects);
      Alcotest.(check int) "no wake makes a schedule" 0
        (List.length (read_schedules config));
      let sentence = "Task task-42 was submitted for verification by submitter." in
      List.iter
        (fun (keeper_name, urgency) ->
          check_rows
            (keeper_name ^ " holds one row of its wake's urgency")
            [ ("ev-wake-1", urgency, sentence) ]
            (queued_events ~config keeper_name))
        [ ("alpha", "immediate"); ("beta", "normal"); ("gamma", "low") ];
      Alcotest.(check (list bool))
        "only the now wake sets the running Keeper's wake flag"
        [ true; false; false ]
        (List.map (woken_now ~config) keepers);
      let expected_tick = Signal.next_turn_tick ~now ~keeper_name:"beta" in
      (* The shipped tick is 300 seconds, so the wake is within one tick. *)
      Alcotest.(check bool) "the at_tick wake is after now" true (expected_tick > now);
      (match Keepalive.turn_tick_sec () with
       | Ok (Keepalive.Every seconds) ->
           Alcotest.(check bool) "the at_tick wake is within one tick" true
             (expected_tick <= now +. seconds)
       | Ok Keepalive.Off -> Alcotest.fail "the shipped tick is 300 seconds, not off"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check (list (option (float 0.001))))
        "only the at_tick wake sets a deadline, at the Keeper's next tick boundary"
        [ None; Some expected_tick; None ]
        (List.map
           (fun keeper_name ->
             Signal.at_tick_deadline_opt ~base_path:config.base_path
               ~keeper_name)
           keepers))

(* Keeper delivery: whatever its wake, a cable leaves one row in the receiving
   Keeper's event queue (stages RFC §7.7). *)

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
  {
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
  let (_ : Patchbay_engine.dispatched_effect list) =
    Patchbay_routing.emit_trigger ~config ~now envelope
  in
  ()

(* The sentence a Keeper reads for a task "submitter" submitted. *)
let task_sentence task_id =
  Printf.sprintf "Task %s was submitted for verification by submitter." task_id

(* The ref of a turn of [keeper_name]: the Keeper's trace and the turn's
   number, as the turn paths build it. *)
let turn_ref keeper_name =
  Ids.Turn_ref.make ~trace_id:("trace-" ^ keeper_name) ~absolute_turn:1

(* Runs [f] with the runtime installed for [config] under an Eio root switch,
   as the server runs it. Routing runs on fibers of that switch after the
   caller's next pause, and this returns only once they have ended, so a test
   reads what was delivered after it returns. Puts back the Eio context, and
   the hooks as [install] left them: the runtime stays installed for the rest
   of this executable. *)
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

(* Routing times for these tests. *)
let t0 = 1_700_000_100.0

(* A [steer] cable and a [now] cable take one add-on output to two Keepers.
   Read back from the queue file, the two rows are as urgent, and only the
   [steer] cable's row is shown to a turn that runs; the other follows it. *)
let test_only_a_steer_cable_row_steers_a_running_turn () =
  let module Arrived = Masc.Keeper_arrived_stimuli in
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let cable keeper wake =
    Printf.sprintf
      "[[cables]]\nid = %S\nfrom = \"addon:show/live.out.return\"\n\
       to = \"keeper:%s.in.inbox\"\nwake = %S\n"
      keeper keeper wake
  in
  write_carry_patch ~config_root ~name:"live"
    [ cable "alpha" "steer"; cable "beta" "now" ];
  emit ~config ~now:t0
    (Patchbay_producer.envelope
       (Patchbay_producer.Addon_output_committed
          {
            event_id = "cue-1";
            run_id = "show";
            installation_id = "live";
            output_id = "return";
            output_ref =
              {
                Patchbay_first_class.kind = Patchbay_first_class.Addon_output_ref;
                id = "show/live:return";
                revision_digest = "break-1";
              };
          }));
  let row keeper_name =
    match
      Keeper_event_queue_persistence.load_result ~base_path:config.base_path
        ~keeper_name
    with
    | Error detail -> Alcotest.failf "the queue of %s: %s" keeper_name detail
    | Ok queue -> (
        match Keeper_event_queue.to_list queue with
        | [ stimulus ] -> stimulus
        | rows ->
            Alcotest.failf "%s holds %d rows" keeper_name (List.length rows))
  in
  let urgency (stimulus : Keeper_event_queue.stimulus) =
    Keeper_event_queue.urgency_to_string stimulus.urgency
  in
  let mode stimulus =
    Arrived.inbound_queue_mode_to_string
      (Arrived.inbound_mode_of_stimulus stimulus)
  in
  let steered = row "alpha" and followed = row "beta" in
  Alcotest.(check (pair string string))
    "the steer cable's row is immediate and steers" ("immediate", "steer")
    (urgency steered, mode steered);
  Alcotest.(check (pair string string))
    "the now cable's row is as urgent and follows the turn"
    ("immediate", "follow_up")
    (urgency followed, mode followed)

(* One event is one row per Keeper. Routed again, or delivered by another
   cable, it finds the row already there, and the row keeps the wake it first
   came with. *)
let test_an_event_delivered_twice_is_one_row () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  let envelope = task_submitted ~event_id:"ev-1" ~task_id:"task-1" in
  let one_row = [ ("ev-1", "low", task_sentence "task-1") ] in
  emit ~config ~now:t0 envelope;
  check_rows "the event is queued once" one_row (queued_events ~config "gamma");
  emit ~config ~now:(t0 +. 2.0) envelope;
  check_rows "routing the same event again adds no row" one_row
    (queued_events ~config "gamma");
  (match
     Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:(t0 +. 3.0)
       ~keeper_name:"gamma" ~wake:Patchbay_first_class.Wake_now
       ~cable_id:"c-other" ~operator_authority:false envelope
   with
  | Patchbay_passage.Already_held _ -> ()
  | Patchbay_passage.Delivered _ ->
      Alcotest.fail "another cable queued the same event again"
  | Patchbay_passage.Refused { detail } ->
      Alcotest.failf "the queue refused the second delivery: %s" detail
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "the second delivery was not made");
  check_rows "another cable's delivery adds no row and keeps the first wake"
    one_row
    (queued_events ~config "gamma")

(* A carry cable from a Keeper's own turn_closed back to its inbox. The event
   is named by the closed turn's ref, and its row waits in the queue without
   waking the Keeper. *)
let test_turn_closed_event_is_named_by_its_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~turn:(Some (turn_ref "gamma")));
  check_rows "the row is named by the turn's ref and wakes no one"
    [
      ( "trace-gamma#1",
        "low",
        "gamma finished a turn. Check whether there is work for you." );
    ]
    (queued_events ~config "gamma")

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
        ~turn:None);
  let minted = Printf.sprintf "pb-%s-turn-" Patchbay_routing.boot_nonce in
  match queued_events ~config "gamma" with
  | [ (event_id, _urgency, sentence) ] ->
      Alcotest.(check string) "the Keeper reads that the turn finished"
        "gamma finished a turn. Check whether there is work for you." sentence;
      Alcotest.(check bool) "the turn_closed event has a minted id" true
        (String.starts_with ~prefix:minted event_id)
  | rows ->
      Alcotest.failf "expected only the turn_closed row, got %d"
        (List.length rows)

let task_moved result =
  result
  |> Result.map_error Masc_domain.masc_error_to_string
  |> Result.get_ok |> ignore

(* [producer] submits [task_id], which it holds in progress, for
   verification, through the backlog's own writes. Returns the verification
   it opened. *)
let resubmit config ~producer ~task_id =
  task_moved
    (Workspace_task.transition_task_r config ~task_id ~agent_name:producer
       ~action:Masc_domain.Submit_for_verification
       ~notes:"note:committed-output"
       ~prepare_verification_request:
         (Masc.Verification_protocol.prepare_submit_request ~config)
       ());
  match
    Workspace_backlog.find_task_in_backlog_opt
      (Workspace_backlog.read_backlog config)
      task_id
  with
  | Some { task_status = Masc_domain.AwaitingVerification row; _ } ->
      row.verification_id
  | Some
      { task_status = Todo | Claimed _ | InProgress _ | Done _ | Cancelled _; _ }
  | None ->
      Alcotest.fail "the Task did not enter verification"

(* [producer] claims [task_id], starts it and submits it for verification.
   Returns the verification it opened. *)
let submit_for_review config ~producer ~task_id =
  task_moved
    (Workspace_task.claim_task_r config ~agent_name:producer ~task_id
       ~auto_start:true ());
  resubmit config ~producer ~task_id

(* The verdict on [task_id], committed as the completion authority commits
   it. *)
let decide_task config ~task_id ~verification_id ~verdict =
  Workspace_task.commit_verdict_r config ~task_id ~verification_id ~verdict
    ~authority:(Masc_domain.System_llm_agent { agent_run_id = "judge-9" })
    ~notes:"shipped" ()
  |> Result.map_error Masc_domain.masc_error_to_string
  |> Result.get_ok |> ignore

(* A Task builder-a submitted for verification, and the verification. *)
let review_task ?goal_id config =
  let created =
    Workspace.add_task_with_result ?goal_id config ~title:"verify the output"
      ~priority:2 ~description:""
    |> Result.map_error Workspace.add_task_error_to_string
    |> Result.get_ok
  in
  let task_id = created.Workspace.task_id in
  (task_id, submit_for_review config ~producer:"builder-a" ~task_id)

(* A verification is answered once, so the verdict event is named by the
   verification's id. The verdict is routed from the backlog's outbox, as
   every other fact of a Task is. *)
let test_verdict_event_is_named_by_its_verification () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"verdict"
    [
      carry_cable ~id:"c-verdict" ~from:"domain:verifier.out.verdict_approved"
        ~to_:"keeper:lead.in.inbox";
    ];
  let task_id, verification_id =
    with_installed_runtime ~config (fun () ->
        let task_id, verification_id = review_task config in
        decide_task config ~task_id ~verification_id
          ~verdict:Masc_domain.Verdict_approved;
        (task_id, verification_id))
  in
  check_rows
    "the lead's row names the verification and says which task was approved, \
     and by whom"
    [
      ( verification_id,
        "low",
        Printf.sprintf "Task %s was approved in verification by judge-9."
          task_id );
    ]
    (queued_events ~config "lead")

(* A rejection whose flaws did not shrink rings [verdict_rejected] and
   [verdict_stopped] together. A rejection without flaws, a first one and a
   shrunk one ring [verdict_rejected] alone (RFC
   a-production-template-brings-qualified-desks-and-typed-checks, layer 5). *)
let test_a_rejection_whose_flaws_did_not_shrink_rings_verdict_stopped () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"stopped"
    [
      carry_cable ~id:"c-rejected" ~from:"domain:verifier.out.verdict_rejected"
        ~to_:"keeper:lead.in.inbox";
      carry_cable ~id:"c-stopped" ~from:"domain:verifier.out.verdict_stopped"
        ~to_:"keeper:auditor.in.inbox";
    ];
  let reject ~task_id ~verification_id ids =
    let flaws =
      Option.map
        (fun ids ->
          Rejection_flaws.of_list
            (List.map
               (fun id -> { Rejection_flaws.id; description = "fix " ^ id })
               ids)
          |> Result.map_error Rejection_flaws.refusal_to_string
          |> Result.get_ok)
        ids
    in
    decide_task config ~task_id ~verification_id
      ~verdict:(Masc_domain.Verdict_rejected { reason = "not yet"; flaws })
  in
  let task_id, verifications =
    with_installed_runtime ~config (fun () ->
        let task_id, without_flaws = review_task config in
        let next ids verification_id =
          reject ~task_id ~verification_id ids;
          resubmit config ~producer:"builder-a" ~task_id
        in
        let first = next None without_flaws in
        let shrunk = next (Some [ "alt-text"; "contrast" ]) first in
        let stopped = next (Some [ "alt-text" ]) shrunk in
        reject ~task_id ~verification_id:stopped
          (Some [ "alt-text"; "focus-order" ]);
        (task_id, [ without_flaws; first; shrunk; stopped ]))
  in
  let rejected verification_id =
    ( verification_id,
      "low",
      Printf.sprintf "Task %s was rejected in verification by judge-9." task_id )
  in
  let did_not_shrink verification_id =
    ( verification_id,
      "low",
      Printf.sprintf
        "Task %s was rejected in verification by judge-9, and its flaws did \
         not shrink."
        task_id )
  in
  match verifications with
  | [ without_flaws; first; shrunk; stopped ] ->
      check_rows "verdict_rejected hears every rejection"
        [
          rejected without_flaws;
          rejected first;
          rejected shrunk;
          did_not_shrink stopped;
        ]
        (queued_events ~config "lead");
      check_rows "verdict_stopped hears only the one whose flaws did not shrink"
        [ did_not_shrink stopped ]
        (queued_events ~config "auditor")
  | _ -> Alcotest.fail "four verifications were opened"

(* The Board's signal hook into the patchbay, as the server sets it. A post,
   a comment under it and an upvote of it each leave one row for a Keeper
   wired to domain:board, and a downvote leaves none. A Direct post, a comment
   under it and an upvote of it leave none: a cable tells no Keeper of a post
   it cannot open. An Unlisted post and a comment under it leave none: the
   Board keeps such a post out of every Keeper's feed. A post in a sub-board
   is heard at that sub-board's jack and at domain:board. *)
let test_board_writes_ring_the_board_jacks () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module Board = Masc.Board in
  let module Board_dispatch = Masc.Board_dispatch in
  let module Recipient_lookup = Masc.Recipient_lookup in
  Mirage_crypto_rng_unix.use_default ();
  write_carry_patch ~config_root ~name:"board"
    (carry_cable ~id:"c-dev" ~from:"board:dev.out.post_published"
       ~to_:"keeper:watcher.in.inbox"
    :: List.map
         (fun port ->
           carry_cable ~id:("c-" ^ port) ~from:("domain:board.out." ^ port)
             ~to_:"keeper:lead.in.inbox")
         [ "post_published"; "comment_published"; "upvoted" ]);
  let every_name_declared =
    Recipient_lookup.make (fun candidate ->
        Ok
          (Result.to_option
             (Board.Agent_id.parse
                (Recipient_lookup.Candidate.to_string candidate))))
  in
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok
    (Board_dispatch.init_jsonl ~base_path
       ~recipient_lookup:every_name_declared ());
  Board_dispatch.set_board_signal_hook
    (Patchbay_runtime.observe_board_signal ~config);
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.set_board_signal_hook (fun _ -> ());
      Board_dispatch.reset_for_test ())
    (fun () ->
      let reader = Masc_board_handlers.Board_access.Operator in
      let written = function
        | Ok value -> value
        | Error error -> Alcotest.fail (Board.show_board_error error)
      in
      let post ?visibility ?hearth content =
        match
          Board_dispatch.create_post ~author:"poster" ~content
            ~post_kind:Board.Human_post ?visibility ?hearth ()
        with
        | Ok (post : Board.post) -> Board.Post_id.to_string post.id
        | Error failure ->
            Alcotest.fail (Board.Post_publication_failure.to_string failure)
      in
      let reply post_id =
        let (_ : Board.comment) =
          written
            (Board_dispatch.add_comment ~reader ~post_id ~author:"replier"
               ~content:"a reply" ())
        in
        ()
      in
      let vote post_id ~voter direction =
        let (_ : int) =
          written (Board_dispatch.vote ~reader ~voter ~post_id ~direction)
        in
        ()
      in
      let open_post = post "an open post" in
      reply open_post;
      vote open_post ~voter:"upvoter" Board.Up;
      vote open_post ~voter:"downvoter" Board.Down;
      let direct_post = post ~visibility:Board.Direct "@lead a direct post" in
      reply direct_post;
      vote direct_post ~voter:"upvoter" Board.Up;
      let unlisted_post = post ~visibility:Board.Unlisted "a receipt" in
      reply unlisted_post;
      let dev_post = post ~hearth:"dev" "a post in the dev sub-board" in
      let look = " Check whether there is work for you." in
      let sentences keeper_name =
        queued_events ~config keeper_name
        |> List.map (fun ((_ : string), (_ : string), sentence) -> sentence)
        |> List.sort String.compare
      in
      let published post_id =
        Printf.sprintf "Board post %s was published by poster.%s" post_id look
      in
      Alcotest.(check (list string))
        "a row for each open post, the comment and the upvote, and no other"
        (List.sort String.compare
           [
             published open_post;
             Printf.sprintf "A comment was added to Board post %s by replier.%s"
               open_post look;
             Printf.sprintf "Board post %s was upvoted by upvoter.%s" open_post
               look;
             published dev_post;
           ])
        (sentences "lead");
      Alcotest.(check (list string))
        "the sub-board's jack hears the post in it and no other"
        [ published dev_post ] (sentences "watcher"))

module S = Patchbay_signal
module FC = Patchbay_first_class

(* A new trigger_fact constructor stops this match from compiling. Give it a
   row in [cases] below: the row checks how the Keeper reads it. A schedule
   tick has none: it is queued as the scheduled work it carries, with the
   schedule's own message, and not as a sentence about an event. A guest's
   message and the answer to it have none either: no cable of theirs ends in
   a Keeper's inbox. A post that calls the owner is queued as the post itself. *)
let _every_fact_has_a_row : S.trigger_fact -> unit = function
  | S.Tool_called _ | S.Tool_succeeded _ | S.Tool_failed _
  | S.Turn_closed | S.Approval _ | S.Task_submitted | S.Task_created
  | S.Task_transitioned _
  | S.Goal_phase_changed _ | S.Goal_criterion_reviewed
  | S.Verification_verdict _
  | S.Addon_output_committed _ | S.Addon_action_completed _ | S.Schedule_tick _
  | S.Group_all_idle
  | S.Board_post_published | S.Board_comment_published | S.Board_upvoted
  | S.Fusion_settled | S.Fusion_degraded | S.Walk_ended _ | S.Check_ended _
  | S.Connector_message _ | S.Owner_mentioned _ | S.Connector_answer _ ->
      ()

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

(* Every fact as a Keeper reads it, in the row the runtime queues: the Work it
   is about, what happened and who did it. A Task or Goal change says what
   changed; any other event says what happened and asks the Keeper to look
   for work. The Work is the Task or Goal a ref names, else the event's
   subject as it is. A deliberation's end is read with its stored outcome,
   in [test_a_deliberation_end_tells_the_keeper_its_outcome]. *)
let test_every_fact_reads_as_work () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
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
    ; (S.Verification_verdict
         { verdict = S.Verdict_approved; producer = Some "ana"; flaw_progress = None },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-1") ],
       Some "judge", "Task task-1 was approved in verification by judge.")
    ; (S.Verification_verdict
         { verdict = S.Verdict_rejected; producer = None; flaw_progress = None },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-2") ],
       Some "judge", "Task task-1 was rejected in verification by judge.")
    ; (S.Verification_verdict
         {
           verdict = S.Verdict_rejected;
           producer = Some "ana";
           flaw_progress = Some S.Flaw_progress.Shrunk;
         },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-3") ],
       Some "judge", "Task task-1 was rejected in verification by judge.")
    ; (S.Verification_verdict
         {
           verdict = S.Verdict_rejected;
           producer = Some "ana";
           flaw_progress = Some S.Flaw_progress.Not_shrinking;
         },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-4") ],
       Some "judge",
       "Task task-1 was rejected in verification by judge, and its flaws did \
        not shrink.")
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
      ; (S.Approval { moment = S.Approval_requested; tool_name = "tool_execute" },
         "appr-1", task, Some "ana",
         "A tool_execute call by ana for Task task-1 is waiting for approval." ^ look)
      ; (S.Approval { moment = S.Approval_approved; tool_name = "tool_execute" },
         "appr-1", [], Some "ana", "A tool_execute call by ana was approved." ^ look)
      ; (S.Approval { moment = S.Approval_rejected; tool_name = "tool_execute" },
         "appr-1", task, Some "ana",
         "A tool_execute call by ana for Task task-1 was rejected." ^ look)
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
      ; (S.Group_all_idle, "builders", [], None,
         "Every Keeper in group builders is idle." ^ look)
      ; (S.Board_post_published, "post-1", [ (FC.Board_post_ref, "post-1") ],
         Some "ana", "Board post post-1 was published by ana." ^ look)
      ; (S.Board_comment_published, "post-1",
         [ (FC.Board_post_ref, "post-1#c:c-1") ], Some "ana",
         "A comment was added to Board post post-1 by ana." ^ look)
      ; (S.Board_upvoted, "post-1", [ (FC.Board_post_ref, "post-1#v:ana") ],
         Some "ana", "Board post post-1 was upvoted by ana." ^ look)
      ; (S.Walk_ended S.Walk_answered, "task-1",
         [ (FC.Walk_result_ref, "patch-walk:1") ], None,
         "A walk about task-1 answered." ^ look)
      ; (S.Walk_ended (S.Walk_blocked Patch_walk_laws.Secret), "task-1", [],
         None,
         "A walk about task-1 ended without an answer: its reviewer blocked \
          the draft (secret)." ^ look)
      ; (S.Walk_ended (S.Walk_failed Patch_walk_laws.Walk_error), "task-1", [],
         None,
         "A walk about task-1 ended without an answer: it failed (walk_error)."
         ^ look)
      ; (S.Check_ended { check = slug "page"; ending = Passed },
         "task-1", (FC.Check_ref, "run-1") :: task, Some "ana",
         "Check page on Task task-1, started by ana, passed." ^ look)
      ; (S.Check_ended
           { check = slug "page"
           ; ending =
               Not_shrinking
                 { previous = Failure_progress_laws.Items ("render", [])
                 ; current = Failure_progress_laws.Items ("schema", [ "render" ])
                 }
           },
         "task-1", (FC.Check_ref, "run-2") :: task, Some "ana",
         "Check page on Task task-1, started by ana, stopped, because the \
          steps it fails at did not shrink: they were render, and now they \
          are schema, render." ^ look)
      ; (S.Check_ended
           { check = slug "page"; ending = Timed_out { limit_sec = 10 } },
         "task-1", (FC.Check_ref, "run-3") :: task, Some "ana",
         "Check page on Task task-1, started by ana, ended without a \
          verdict: it ran past its limit of 10 seconds." ^ look)
      ]
  in
  let event_id i = Printf.sprintf "ev-%d" i in
  List.iteri
    (fun i (fact, subject_key, refs, actor, _) ->
      let envelope : S.trigger_envelope =
        {
          event_id = event_id i;
          source = FC.Mod_tasks;
          subject_key;
          fact;
          refs =
            List.map
              (fun (kind, id) -> { FC.kind; id; revision_digest = "rev" })
              refs;
          actor;
        }
      in
      match
        Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:t0 ~keeper_name:"gamma"
          ~wake:FC.Wake_carry ~cable_id:"c-every" ~operator_authority:false
          envelope
      with
      | Patchbay_passage.Delivered _ -> ()
      | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
      | Patchbay_passage.Not_delivered _ ->
          Alcotest.failf "%s was not queued" (event_id i))
    cases;
  let by_event rows =
    List.sort (fun (a, _) (b, _) -> String.compare a b) rows
  in
  Alcotest.(check (list (pair string string)))
    "each event's row reads as its sentence"
    (by_event
       (List.mapi (fun i (_, _, _, _, sentence) -> (event_id i, sentence)) cases))
    (by_event
       (List.map
          (fun (id, _urgency, sentence) -> (id, sentence))
          (queued_events ~config "gamma")))

let test_operator_summary_and_waiting_inventory_ko () =
  let module Inventory = Masc.Server_keeper_waiting_inventory in
  let module State = Keeper_event_queue_state in
  let webhook_id = "webhook:" ^ String.make 64 'a' in
  let mk_envelope ~event_id ~fact ~subject_key ~refs ~actor : S.trigger_envelope =
    { event_id
    ; source = FC.Mod_tasks
    ; subject_key
    ; fact
    ; refs = List.map (fun (kind, id) -> { FC.kind; id; revision_digest = "rev" }) refs
    ; actor
    }
  in
  let webhook_env =
    mk_envelope ~event_id:webhook_id
      ~fact:(S.Addon_output_committed { output_id = "inbox" })
      ~subject_key:"run-1/inst-1:inbox"
      ~refs:[ (FC.Addon_output_ref, "run-1/inst-1:inbox") ]
      ~actor:None
  in
  let webhook_summary = Patchbay_event_words.operator_note_sentence_ko webhook_env in
  Alcotest.(check bool) "webhook Korean summary preserves event id" true
    (String_util.contains_substring webhook_summary webhook_id);
  Alcotest.(check bool) "webhook Korean summary preserves output id" true
    (String_util.contains_substring webhook_summary "inbox");
  Alcotest.(check bool) "webhook Korean summary preserves tool name" true
    (String_util.contains_substring webhook_summary "masc_lane_evidence");
  let delivered_cases =
    [ ( mk_envelope ~event_id:"ev-ko-task" ~fact:S.Task_submitted
          ~subject_key:"task-7" ~refs:[ (FC.Task_ref, "task-7") ] ~actor:(Some "ana")
      , "Task task-7 was submitted for verification by ana."
      , [ "task-7"; "ana" ] )
    ; ( mk_envelope ~event_id:"ev-ko-goal"
          ~fact:(S.Goal_phase_changed S.Goal_verifying)
          ~subject_key:"goal-3" ~refs:[ (FC.Goal_ref, "goal-3") ] ~actor:(Some "ana")
      , "Goal goal-3 moved to verifying by ana."
      , [ "goal-3"; "ana" ] )
    ; ( mk_envelope ~event_id:"ev-ko-addon-action"
          ~fact:(S.Addon_action_completed { action_id = "lint" })
          ~subject_key:"task-42" ~refs:[ (FC.Task_ref, "task-42") ] ~actor:None
      , "Add-on action lint finished for Task task-42. Check whether there is work for you."
      , [ "task-42"; "lint" ] )
    ; ( mk_envelope ~event_id:"ev-ko-walk-answered"
          ~fact:(S.Walk_ended S.Walk_answered)
          ~subject_key:"task-9" ~refs:[ (FC.Task_ref, "task-9") ] ~actor:None
      , "A walk about Task task-9 answered. Check whether there is work for you."
      , [ "task-9" ] )
    ; ( mk_envelope ~event_id:"ev-ko-walk-blocked"
          ~fact:(S.Walk_ended (S.Walk_blocked Patch_walk_laws.Private_record))
          ~subject_key:"task-9" ~refs:[ (FC.Task_ref, "task-9") ] ~actor:None
      , "A walk about Task task-9 ended without an answer: its reviewer blocked the draft (private_record). Check whether there is work for you."
      , [ "task-9" ] )
    ; ( mk_envelope ~event_id:"ev-ko-walk-failed"
          ~fact:(S.Walk_ended (S.Walk_failed Patch_walk_laws.Review_no_verdict))
          ~subject_key:"task-9" ~refs:[ (FC.Task_ref, "task-9") ] ~actor:None
      , "A walk about Task task-9 ended without an answer: it failed (review_no_verdict). Check whether there is work for you."
      , [ "task-9" ] )
    ]
  in
  with_workspace @@ fun ~base_path ~config_root:_ ~config ->
  List.iter
    (fun (envelope, _, _) ->
      match
        Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:t0 ~keeper_name:"gamma"
          ~wake:FC.Wake_carry ~cable_id:"c-ko" ~operator_authority:false
          envelope
      with
      | Patchbay_passage.Delivered _ -> ()
      | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
      | Patchbay_passage.Not_delivered _ ->
          Alcotest.failf "%s was not queued" envelope.event_id)
    delivered_cases;
  let queue =
    match Masc.Keeper_registry_event_queue.snapshot_result ~base_path "gamma" with
    | Ok queue -> queue
    | Error detail -> Alcotest.fail detail
  in
  let by_event_id rows =
    List.sort (fun (a, _) (b, _) -> String.compare a b) rows
  in
  let observed_pairs =
    List.filter_map
      (fun stimulus ->
        Option.map
          (fun (event : Keeper_event_queue.patchbay_event) ->
            (event.pe_event_id, (event.pe_sentence, event.pe_operator_summary)))
          (Keeper_event_queue.patchbay_event stimulus))
      (Keeper_event_queue.to_list queue)
    |> by_event_id
  in
  Alcotest.(check int) "delivered event count" (List.length delivered_cases)
    (List.length observed_pairs);
  List.iter
    (fun ((env : S.trigger_envelope), expected_sentence, expected_tokens) ->
      match List.assoc_opt env.event_id observed_pairs with
      | None -> Alcotest.failf "missing queued event %s" env.event_id
      | Some (sentence, summary_opt) ->
          Alcotest.(check string) (env.event_id ^ " English prompt sentence")
            expected_sentence sentence;
          (match summary_opt with
           | None -> Alcotest.failf "missing Korean operator summary for %s" env.event_id
           | Some summary ->
               List.iter
                 (fun tok ->
                   Alcotest.(check bool)
                     (Printf.sprintf "%s summary includes %s" env.event_id tok)
                     true (String_util.contains_substring summary tok))
                 expected_tokens))
    delivered_cases;
  let rows =
    Inventory.For_testing.rows_for_queue_snapshot
      ~keeper_name:"gamma"
      ~source:Inventory.Event_queue_pending
      ~next_action:Inventory.Keeper_drain_event_queue
      (State.pending_selections (State.with_pending queue State.empty))
  in
  Alcotest.(check int) "waiting inventory row count" (List.length delivered_cases)
    (List.length rows);
  List.iter
    (fun (_, (_, summary_opt)) ->
      let summary = Option.get summary_opt in
      Alcotest.(check bool) ("waiting inventory includes summary: " ^ summary) true
        (List.exists
           (fun (row : Inventory.waiting_row) ->
             String_util.contains_substring row.what summary)
           rows))
    observed_pairs;
  let legacy_event : Keeper_event_queue.patchbay_event =
    { pe_event_id = "ev-legacy"
    ; pe_sentence = "Task legacy-1 was created."
    ; pe_operator_summary = None
    ; pe_outcome = None
    ; pe_receiver_admitted = false
    ; pe_cue = None
    }
  in
  let legacy_stimulus : Keeper_event_queue.stimulus =
    { post_id = Keeper_event_queue.patchbay_event_post_id legacy_event
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = t0
    ; payload = Keeper_event_queue.Patchbay_event legacy_event
    }
  in
  let legacy_rows =
    Inventory.For_testing.rows_for_queue_snapshot
      ~keeper_name:"gamma"
      ~source:Inventory.Event_queue_pending
      ~next_action:Inventory.Keeper_drain_event_queue
      (State.pending_selections
         (State.with_pending
            (Keeper_event_queue.enqueue Keeper_event_queue.empty legacy_stimulus)
            State.empty))
  in
  Alcotest.(check int) "legacy fallback row count" 1 (List.length legacy_rows);
  Alcotest.(check bool) "missing operator summary falls back to pe_sentence" true
    (String_util.contains_substring (List.hd legacy_rows).what "Task legacy-1 was created.")

(* A server always installs the patchbay. With no patch written, a finished
   Keeper turn routes nothing: the Keeper's queue gets no row. *)
let test_installed_runtime_without_patches_writes_nothing () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~turn:(Some (turn_ref "gamma")));
  check_rows "the Keeper's queue gets no row" [] (queued_events ~config "gamma")

(* A carry cable into a group's broadcast jack gives each member a row of its
   own. *)
let test_carry_group_broadcast_reaches_each_member () =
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
  let row = [ ("ev-1", "low", task_sentence "task-1") ] in
  check_rows "builder-a holds the row" row (queued_events ~config "builder-a");
  check_rows "builder-b holds a row of its own" row
    (queued_events ~config "builder-b")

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
          {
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
          Patchbay_routing.emit_trigger ~config
            ~now:(1_700_000_200.0 +. float_of_int i)
            env
        with
        | _ :: _ -> ()
        | [] -> Alcotest.failf "expected dispatched effect for %s" task_id)
  in
  Eio.Fiber.all tasks;
  Alcotest.(check (list string))
    "all 4 concurrent deliveries are queued without a lost update"
    [ "ev-conc-0"; "ev-conc-1"; "ev-conc-2"; "ev-conc-3" ]
    (queued_events ~config "watcher"
    |> List.map (fun (event_id, _urgency, _sentence) -> event_id)
    |> List.sort String.compare)

let test_tool_dispatch_async_under_root_switch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "async-tool.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Async Tool\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-async-tool\"\nfrom = \"tool:masc_dos_load.out.succeeded\"\n\
     to = \"keeper:asyncwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let delivered () = List.length (queued_events ~config "asyncwatch") in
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
            Tool_result.make_ok ~tool_name:"masc_dos_load"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res);
          (* Drainer yields before running file I/O, so caller returns first:
             the routing pass has not written a passage line yet. *)
          Alcotest.(check bool)
            "observer returns before the background routing pass" false
            (Sys.file_exists (passage_record_dir config)));
      Alcotest.(check int) "background drainer queued the first row" 1
        (delivered ());
      (* A subsequent root switch spawns a fresh drainer cleanly. *)
      Eio.Switch.run (fun sw2 ->
          Eio_context.set_switch sw2;
          let ok_res2 =
            Tool_result.make_ok ~tool_name:"masc_dos_load"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res2));
      Alcotest.(check int) "fresh switch drainer queued the second row" 2
        (delivered ()))

(* Jobs a pool worker took under a name ending with [suffix]. Work run in place
   is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
      match member lane json with
      | `Null -> acc
      | lane_json ->
          List.fold_left
            (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
            acc
            (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]

(* Every tool call that settles starts a pass. The pass reads the patches in
   one pool job, and the rosters in another only when some cable leaves a port
   that rings for the event. *)
let test_a_pass_reads_the_rosters_only_for_an_event_a_port_hears () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"task-only" [ task_carry_cable ];
  let previous_pool = Domain_pool_ref.get () in
  Eio.Switch.run @@ fun sw ->
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
  @@ fun () ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  let pass envelope =
    let patches_before = pool_jobs_named "Patchbay_routing.read_patches" in
    let rosters_before = pool_jobs_named "Patchbay_group_rosters.read_group_members" in
    let effects = Patchbay_routing.emit_trigger ~config ~now:t0 envelope in
    ( List.length effects
    , pool_jobs_named "Patchbay_routing.read_patches" - patches_before
    , pool_jobs_named "Patchbay_group_rosters.read_group_members" - rosters_before )
  in
  let tool_call =
    Patchbay_producer.envelope
      (Patchbay_producer.Tool_settled
         {
           event_id = "ev-unheard-tool";
           tool_name = "masc_board_post";
           outcome = Patchbay_producer.Succeeded;
           actor = Some "alpha";
         })
  in
  Alcotest.(check (triple int int int))
    "a tool call no port hears: no effect, the patches, no roster" (0, 1, 0)
    (pass tool_call);
  Alcotest.(check (triple int int int))
    "a submission a cable hears: one effect, the patches, the rosters" (1, 1, 1)
    (pass (task_submitted ~event_id:"ev-heard" ~task_id:"task-heard"));
  Alcotest.(check int) "and its receiver has the row" 1
    (List.length (queued_events ~config "gamma"))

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
        "reviewer hears the submission once across keeper+group cables" 1
        (List.length (queued_events ~config "reviewer"));
      decide_task config ~task_id ~verification_id
        ~verdict:Masc_domain.Verdict_approved;
      Alcotest.(check int)
        "verdict producer fires group:builders.out.verdict_approved" 1
        (List.length (queued_events ~config "lead")))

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

(* The Keepers of [candidates] holding a patchbay row, once per row, sorted. *)
let woken_keepers ~config candidates =
  List.concat_map
    (fun keeper_name ->
      List.map
        (fun (_event_id, _urgency, _sentence) -> keeper_name)
        (queued_events ~config keeper_name))
    candidates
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
    [ "builder-a" ]
    (woken_keepers ~config [ "builder-a"; "builder-b" ])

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

(* The members of group [workers]. *)
let workers = [ "worker-a"; "worker-b" ]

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
    workers;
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
      Alcotest.(check int) "one worker woken" 1
        (List.length (woken_keepers ~config workers));
      let (_ : string) = create_one ~created_by:"worker-a" config "own work" in
      let (_ : string) = create_one config "no creator" in
      Alcotest.(check int) "no one else woken" 1
        (List.length (woken_keepers ~config workers));
      let (_ : string list) =
        create_batch ~created_by:"coordinator" config [ "first"; "second" ]
      in
      Alcotest.(check int)
        "each Task of a batch wakes a worker" 3
        (List.length (woken_keepers ~config workers));
      Alcotest.(check int) "the replaced hook ran once per Task" 5 !prior_calls)

(* [install] puts the creation hook in place: with nothing else set, a Task
   the coordinator creates wakes a worker. *)
let test_install_routes_a_created_task () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  with_installed_runtime ~config (fun () ->
      let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
      ());
  Alcotest.(check int) "one worker woken" 1
    (List.length (woken_keepers ~config workers))

(* A worker the engine does not admit by its owner, such as a definition
   nobody owns, never runs. Under a host-tool access the engine admits no
   name: the Task the coordinator creates wakes no worker. The access stays
   published until the routing fiber has run. Only the routing writes the
   passage record, and nothing else routes here, so the record shows that the
   routing ran. *)
let test_a_worker_the_engine_does_not_admit_takes_no_work () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_hand_out ~base_path ~config_root;
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Host_tool { base_path })
    (fun () ->
      with_installed_runtime ~config (fun () ->
          let (_ : string) = create_one ~created_by:"coordinator" config "hand out" in
          ()));
  Alcotest.(check (list string)) "no worker woken" [] (woken_keepers ~config workers);
  Alcotest.(check bool) "the routing wrote its passage line" true
    (Sys.file_exists (passage_record_dir config))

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
  {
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
          Patchbay_routing.emit_trigger ~config ~now
            (task_submitted_envelope ~event_id:"ev-quiet")
        with
        | [] -> ()
        | _ :: _ -> Alcotest.fail "no patch, yet the pass fired")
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
          Patchbay_routing.emit_trigger ~config ~now
            (task_submitted_envelope ~event_id:"ev-fired")
        with
        | [ _ ] -> ()
        | effects ->
            Alcotest.failf "expected one wake, got %d" (List.length effects))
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
        (woken_keepers ~config [ "planner" ]);
      create ~goal_id:"goal-2" "under goal-2";
      create "under no Goal";
      Alcotest.(check (list string))
        "no other creation wakes the planner" [ "planner" ]
        (woken_keepers ~config [ "planner" ]))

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
      publish_committed_move
        config
        (submitted_move ~agent_name:"builder" ~task_id ()) ());
  Alcotest.(check (list string))
    "only the goal-1 cable wakes its Keeper" [ "planner" ]
    (woken_keepers ~config [ "planner"; "auditor" ])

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
      let verification_id =
        submit_for_review config ~producer:"builder" ~task_id
      in
      decide_task config ~task_id ~verification_id
        ~verdict:Masc_domain.Verdict_approved);
  Alcotest.(check (list string))
    "only the goal-1 cable wakes its Keeper" [ "approver" ]
    (woken_keepers ~config [ "approver"; "auditor" ])
(* An approval request and its decision, as the approval queue itself tells
   them. The request's Keeper is the source, so each moment is heard at that
   Keeper's jack and at its group's, and it points at the request's Task and
   that Task's Goal. A request from a name no Keeper has is told to no one. *)
let test_an_approvals_moments_reach_the_cables () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let module Queue = Masc.Keeper_approval_queue in
  (* The queue keys its store by this path, and the runtime finds the
     workspace's config by it. *)
  let queue_path = (config : Workspace.config).base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  write_raw
    (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\n\
     instructions = \"build\"\n";
  (* The Keeper that asks has run a turn, so it has its meta file. The
     approval queue delivers a decision only to a Keeper that has one. *)
  (match
     Result.bind
       (Masc_test_deps.meta_of_json_fixture
          (`Assoc [ ("name", `String "builder-a") ]))
       (Masc.Keeper_meta_store.replace_snapshot config)
   with
  | Ok () -> ()
  | Error detail -> Alcotest.failf "the meta of builder-a: %s" detail);
  write_carry_patch ~config_root ~name:"approvals"
    [ carry_cable ~id:"c-asked" ~from:"keeper:builder-a.out.approval_requested"
        ~to_:"keeper:lead.in.inbox"
    ; carry_cable ~id:"c-approved" ~from:"group:builders.out.approval_approved"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-rejected" ~from:"group:builders.out.approval_rejected"
        ~to_:"keeper:reviewer.in.inbox"
    ; "[[cables]]\nid = \"c-goal\"\nfrom = \"keeper:builder-a.out.all\"\n\
       to = \"keeper:planner.in.inbox\"\nwake = \"carry\"\n\
       when = \"goal:goal-1\"\nexclude_actor = false\n"
    ; carry_cable ~id:"c-ghost" ~from:"keeper:ghost.out.approval_requested"
        ~to_:"keeper:alpha.in.inbox"
    ];
  let request ?task_id ~keeper_name tool_name =
    match
      Queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name ~tool_name ~call_summary:None
        ~input:(`Assoc [ ("target", `String tool_name) ])
        ~base_path:queue_path ?task_id ()
    with
    | Ok submission -> submission.approval_id
    | Error error ->
        Alcotest.failf "submit_pending: %s"
          (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  let decide id decision =
    match
      Queue.resolve_with_policy ~base_path:queue_path ~id ~decision
        ~source:Keeper_approval_queue_rules_types.Human_operator ()
    with
    | Ok _ -> ()
    | Error error ->
        Alcotest.failf "resolve_with_policy: %s"
          (Queue.resolve_error_to_string error)
  in
  (* The patchbay rows a Keeper's queue holds: each one's event and sentence,
     in an order that does not depend on arrival. *)
  let heard keeper_name =
    List.sort compare
      (List.map
         (fun (event_id, _urgency, sentence) -> (event_id, sentence))
         (queued_events ~config keeper_name))
  in
  (* A turn of [keeper_name] takes every row its queue holds. *)
  let take_rows keeper_name =
    match
      Result.bind
        (Keeper_event_queue_persistence.pending_selections_result
           ~base_path:queue_path ~keeper_name)
        (List.fold_left
           (fun taken selection ->
             Result.bind taken (fun () ->
                 Keeper_event_queue_persistence.ack_pending_result
                   ~base_path:queue_path ~keeper_name ~selection ()))
           (Ok ()))
    with
    | Ok () -> ()
    | Error reason ->
        Alcotest.failf "taking the rows of %s: %s" keeper_name reason
  in
  let look = " Check whether there is work for you." in
  let rows = Alcotest.(list (pair string string)) in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state (fun () ->
      (match Queue.install_persistence ~base_path:queue_path with
      | Ok _ -> ()
      | Error error ->
          Alcotest.failf "install_persistence: %s"
            (Masc.Keeper_approval_queue_result.install_error_to_string error));
      with_installed_runtime ~config (fun () ->
          let task_id =
            match
              Workspace.add_task_with_result ~goal_id:"goal-1" config
                ~title:"needs a tool" ~priority:2 ~description:""
            with
            | Ok created -> created.Workspace.task_id
            | Error err ->
                Alcotest.failf "add_task_with_result: %s"
                  (Workspace.add_task_error_to_string err)
          in
          let with_task =
            request ~task_id ~keeper_name:"builder-a" "tool_execute"
          in
          let asked_with_task =
            ( "approval:" ^ with_task ^ ":requested"
            , Printf.sprintf
                "A tool_execute call by builder-a for Task %s is waiting for \
                 approval.%s"
                task_id look )
          in
          Alcotest.check rows "the request is heard at the Keeper's own jack"
            [ asked_with_task ] (heard "lead");
          Alcotest.(check (list string))
            "and by the cable that asks for the Goal of its Task"
            [ fst asked_with_task ]
            (List.map fst (heard "planner"));
          Alcotest.(check int)
            "no decision is heard yet" 0
            (List.length (heard "watcher") + List.length (heard "reviewer"));
          decide with_task Keeper_approval_queue_rules_types.Decision.Approve;
          let approved_event = "approval:" ^ with_task ^ ":approved" in
          Alcotest.check rows "the approval is heard at the Keeper's group"
            [ ( approved_event
              , Printf.sprintf
                  "A tool_execute call by builder-a for Task %s was approved.%s"
                  task_id look )
            ]
            (heard "watcher");
          Alcotest.(check (list string))
            "the Goal cable hears the decision as a second event"
            (List.sort compare [ fst asked_with_task; approved_event ])
            (List.map fst (heard "planner"));
          Alcotest.(check int)
            "the request cable hears no decision" 1
            (List.length (heard "lead"));
          (* The same resolve request sent again repeats the delivery and
             tells nothing. With the watcher's row taken out of its queue, a
             second telling would show there as a new row. *)
          take_rows "watcher";
          decide with_task Keeper_approval_queue_rules_types.Decision.Approve;
          Alcotest.(check int)
            "a repeated delivery of the decision is not told again" 0
            (List.length (heard "watcher"));
          let without_task =
            request ~keeper_name:"builder-a" "filesystem_write"
          in
          decide without_task
            (Keeper_approval_queue_rules_types.Decision.Reject "not now");
          Alcotest.check rows "a request that names no Task is told without one"
            (List.sort compare
               [ asked_with_task
               ; ( "approval:" ^ without_task ^ ":requested"
                 , "A filesystem_write call by builder-a is waiting for approval."
                   ^ look )
               ])
            (heard "lead");
          Alcotest.check rows "the rejection is heard at the Keeper's group"
            [ ( "approval:" ^ without_task ^ ":rejected"
              , "A filesystem_write call by builder-a was rejected." ^ look )
            ]
            (heard "reviewer");
          Alcotest.(check int)
            "a request with no Task has no Goal for the Goal cable" 2
            (List.length (heard "planner"));
          let (_ : string) = request ~keeper_name:"ghost" "tool_execute" in
          Alcotest.(check int)
            "a request from a name no Keeper has is told to no one" 0
            (List.length (heard "alpha"))))

(* The group [reviewers] of rev-a and rev-b, and a cable that tells the
   coordinator when the group is idle. *)
let write_idle_watch ~base_path ~config_root =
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
     exclude_actor = false\n"

let test_boot_nonce_event_ids_and_group_all_idle () =
  let is_lower_hex16 s =
    String.length s = 16
    && String.for_all
         (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
         s
  in
  Alcotest.(check bool)
    "boot_nonce is 16 lowercase hex chars" true
    (is_lower_hex16 Patchbay_routing.boot_nonce);
  let n1 = Patchbay_routing.fresh_boot_nonce () in
  let n2 = Patchbay_routing.fresh_boot_nonce () in
  Alcotest.(check bool) "fresh nonce 1 is 16-hex" true (is_lower_hex16 n1);
  Alcotest.(check bool) "fresh nonce 2 is 16-hex" true (is_lower_hex16 n2);
  Alcotest.(check bool) "fresh nonces differ" false (String.equal n1 n2);
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_idle_watch ~base_path ~config_root;
  let coordinator_rows () = queued_events ~config "coordinator" in
  let now = 1_700_000_900.0 in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      (* 1. Neither member runs: a group with no idle member says nothing. *)
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      check_rows "stopped members alone are not an idle group" []
        (coordinator_rows ());
      (* 2. rev-a idles while rev-b waits for its model: the group is at
         work. *)
      List.iter (register_running ~config) [ "rev-a"; "rev-b" ];
      let rev_b =
        match Masc.Keeper_registry.get ~base_path:config.base_path "rev-b" with
        | Some entry -> entry
        | None -> Alcotest.fail "rev-b is not registered"
      in
      Atomic.set rev_b.waiting_for_inference true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      check_rows "a busy member suppresses group all_idle" []
        (coordinator_rows ());
      (* 3. Both idle: the end of rev-a's turn emits Group_all_idle. *)
      Atomic.set rev_b.waiting_for_inference false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      (match coordinator_rows () with
      | [ (event_id, urgency, sentence) ] ->
          let expected_prefix = "pb-" ^ Patchbay_routing.boot_nonce ^ "-idle-" in
          Alcotest.(check bool)
            "event_id carries pb-<boot_nonce>-idle-<n> prefix" true
            (String.starts_with ~prefix:expected_prefix event_id);
          Alcotest.(check string)
            "the carry cable's row wakes no one" "low" urgency;
          Alcotest.(check string)
            "a member idle and none busy emits Group_all_idle"
            "Every Keeper in group reviewers is idle. Check whether there is \
             work for you."
            sentence
      | rows ->
          Alcotest.failf "expected 1 row for coordinator, got %d"
            (List.length rows));
      let queue_for_rev_b ~event_id ~wake =
        match
          Patchbay_keeper_delivery.deliver_to_keeper ~config ~now ~keeper_name:"rev-b"
            ~wake ~cable_id:"c-into-rev-b" ~operator_authority:false
            (task_submitted ~event_id ~task_id:"task-idle")
        with
        | Patchbay_passage.Delivered _ -> ()
        | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
        | Patchbay_passage.Not_delivered _ ->
            Alcotest.failf "rev-b's queue did not take %s" event_id
      in
      (* 4. A row its cable carried opens no turn, so rev-b is still free and
         the group is seen idle once more. *)
      queue_for_rev_b ~event_id:"ev-carried"
        ~wake:Patchbay_first_class.Wake_carry;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a carried row waiting leaves its Keeper idle" 2
        (List.length (coordinator_rows ()));
      (* 5. A wake latched for rev-b finds only the carried row. No turn
         opens for that row, so the group is seen idle again. *)
      Masc.Keeper_wake_flag.set rev_b.fiber_wakeup true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a latched wake with only a carried row leaves its Keeper idle" 3
        (List.length (coordinator_rows ()));
      (* 6. A channel message is queued low and its producer wakes the
         Keeper: the cycle the wake starts opens a turn for the message. *)
      (match
         Masc.Keeper_registry_event_queue.enqueue_stimulus_once_durable_result
           ~base_path:config.base_path "rev-b"
           {
             Keeper_event_queue.post_id = "ev-ambient";
             urgency = Keeper_event_queue.Low;
             arrived_at = now;
             payload =
               Keeper_event_queue.Connector_attention
                 {
                   event_id = "ev-ambient";
                   channel = Keeper_continuation_channel.unrouted "test";
                 };
           }
       with
      | Masc.Keeper_registry_event_queue.Stimulus_enqueued -> ()
      | Masc.Keeper_registry_event_queue.Stimulus_already_present
      | Masc.Keeper_registry_event_queue.Stimulus_shutdown_reserved _
      | Masc.Keeper_registry_event_queue.Stimulus_storage_error _ ->
          Alcotest.fail "rev-b's queue did not take the channel message");
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a latched wake with a row to read keeps the group at work" 3
        (List.length (coordinator_rows ()));
      (* 7. With no wake latched the same row waits for the periodic
         boundary, and its Keeper is free until then. *)
      Masc.Keeper_wake_flag.set rev_b.fiber_wakeup false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a row queued without a wake leaves its Keeper idle" 4
        (List.length (coordinator_rows ()));
      (* 8. rev-b's heartbeat took the wake and started its cycle, and the
         cycle waits behind rev-b's chat turn. No wake is latched any more;
         the cycle still opens a turn for the message. *)
      Masc.Keeper_wake_flag.set rev_b.cycle_before_turn true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a cycle before its turn with a row to read keeps the group at work" 4
        (List.length (coordinator_rows ()));
      Masc.Keeper_wake_flag.set rev_b.cycle_before_turn false;
      (* 9. A [now] row is work the group has not started. The delivery
         latches a wake; the row keeps rev-b at work without it. *)
      queue_for_rev_b ~event_id:"ev-waking" ~wake:Patchbay_first_class.Wake_now;
      Masc.Keeper_wake_flag.set rev_b.fiber_wakeup false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a row waiting to open a turn keeps the group at work" 4
        (List.length (coordinator_rows ())))

(* A Keeper whose declaration does not load may be in any group. Its open turn
   holds the signal of each group back. The end of any turn asks again for a
   signal held back, and the end of this Keeper's turn for nothing else. *)
let test_an_unread_member_in_a_turn_holds_the_idle_signal () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_idle_watch ~base_path ~config_root;
  let signals () = List.length (queued_events ~config "coordinator") in
  let now = 1_700_000_900.0 in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) [ "rev-a"; "rev-b" ];
      let registered name =
        match Masc.Keeper_registry.get ~base_path:config.base_path name with
        | Some entry -> entry
        | None -> Alcotest.failf "%s is not registered" name
      in
      let rev_a = registered "rev-a" in
      let rev_b = registered "rev-b" in
      Atomic.set rev_b.waiting_for_inference true;
      write_raw
        (Filename.concat
           (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
           "rev-b.toml")
        "[keeper\n";
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "rev-b may be in the group and is in a turn" 0 (signals ());
      Atomic.set rev_b.waiting_for_inference false;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
      Alcotest.(check int) "the end of its turn brings the signal" 1 (signals ());
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
      Alcotest.(check int)
        "its next turn ends with no signal held back" 1 (signals ());
      (* A turn that its owner stops ends without this question. *)
      Atomic.set rev_b.waiting_for_inference true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Atomic.set rev_b.waiting_for_inference false;
      Alcotest.(check int) "the signal is held back again" 1 (signals ());
      Atomic.set rev_a.waiting_for_inference true;
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"coordinator" ();
      Atomic.set rev_a.waiting_for_inference false;
      Alcotest.(check int) "a member at work keeps it back" 1 (signals ());
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"coordinator" ();
      Alcotest.(check int)
        "the end of any other turn brings it" 2 (signals ());
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"coordinator" ();
      Alcotest.(check int) "and it goes out once" 2 (signals ());
      (* No turn opens for this row before rev-b's declaration loads. *)
      (match
         Patchbay_keeper_delivery.deliver_to_keeper ~config ~now ~keeper_name:"rev-b"
           ~wake:Patchbay_first_class.Wake_now ~cable_id:"c-into-rev-b"
           ~operator_authority:false
           (task_submitted ~event_id:"ev-waits" ~task_id:"task-idle")
       with
      | Patchbay_passage.Delivered _ -> ()
      | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
      | Patchbay_passage.Not_delivered _ ->
          Alcotest.fail "rev-b's queue did not take the row");
      Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
      Alcotest.(check int)
        "a row that opens no turn holds nothing back" 3 (signals ()))

(* The passage record: one line for what the patchbay did with an event on a
   cable. *)

(* Every line of the passage record, oldest first. *)
let passage_lines ~(config : Workspace.config) =
  let record = passage_record_dir config in
  let sorted_names dir =
    if Sys.file_exists dir then
      List.sort String.compare (Array.to_list (Sys.readdir dir))
    else []
  in
  List.concat_map
    (fun month ->
      let month_dir = Filename.concat record month in
      if not (Sys.is_directory month_dir) then []
      else
        List.concat_map
          (fun day_file ->
            if not (Filename.check_suffix day_file ".jsonl") then []
            else
              String.split_on_char '\n'
                (read_raw (Filename.concat month_dir day_file))
              |> List.filter (fun line -> not (String.equal line ""))
              |> List.map (fun line ->
                     match
                       Patchbay_passage.of_yojson (Yojson.Safe.from_string line)
                     with
                     | Ok passage -> passage
                     | Error detail ->
                         Alcotest.failf "a passage line was not read: %s" detail))
          (sorted_names month_dir))
    (sorted_names record)

(* The patchbay rows [keeper_name]'s queue holds: each one's row id and event
   id. *)
let queued_row_ids ~(config : Workspace.config) keeper_name =
  match
    Keeper_event_queue_persistence.load_result ~base_path:config.base_path
      ~keeper_name
  with
  | Error detail ->
      Alcotest.failf "the event queue of %s: %s" keeper_name detail
  | Ok queue ->
      List.filter_map
        (fun (stimulus : Keeper_event_queue.stimulus) ->
          Option.map
            (fun (event : Keeper_event_queue.patchbay_event) ->
              (stimulus.post_id, event.pe_event_id))
            (Keeper_event_queue.patchbay_event stimulus))
        (Keeper_event_queue.to_list queue)

(* A JSON answer, equal whatever the order of an object's fields. *)
let json =
  Alcotest.testable
    (fun ppf value -> Format.pp_print_string ppf (Yojson.Safe.to_string value))
    Yojson.Safe.equal

(* What Query.patchbay answers for each cable of the one patch, by cable id,
   with [waiting] as the fields asked of the rows still in a queue. *)
let queried_cables_with ~waiting ~config =
  let response =
    Masc_test_graphql.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        ({|{ patchbay {
              passageRecord { readError unreadableLineCount unreadQueues }
              patches { cables {
                id lastSubjectKey lastFiredAt
                passage {
                  deliveredCount alreadyHeldCount
                  undelivered { reason count }
                  waiting { |}
        ^ waiting ^ {| }
                } } } } }|})
      ()
  in
  (match response.status with
  | `OK -> ()
  | `Bad_request -> Alcotest.failf "Query.patchbay was refused: %s" response.body);
  let open Yojson.Safe.Util in
  let patchbay =
    match Yojson.Safe.from_string response.body |> member "data" with
    | `Assoc _ as data -> member "patchbay" data
    | _ -> Alcotest.failf "Query.patchbay answered no data: %s" response.body
  in
  Alcotest.check json "the record was read whole"
    (Yojson.Safe.from_string
       {|{"readError":null,"unreadableLineCount":0,"unreadQueues":[]}|})
    (member "passageRecord" patchbay);
  match to_list (member "patches" patchbay) with
  | [ patch ] ->
      List.map
        (fun cable -> (to_string (member "id" cable), cable))
        (to_list (member "cables" patch))
  | patches -> Alcotest.failf "expected one patch, got %d" (List.length patches)

let queried_cables ~config = queried_cables_with ~waiting:"rowCount" ~config

(* A Task submission told through the hook the backlog calls, on two cables:
   one to a Keeper, one to a name no Keeper has. The first adds a queue row
   and a line that names the row. The second adds no row, and a line that
   says why. Query.patchbay counts both from the record. *)
let test_a_delivery_is_a_line_of_the_passage_record () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"told"
    [ carry_cable ~id:"c-told" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-nobody" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:nobody.in.inbox"
    ];
  with_installed_runtime ~config (fun () ->
      publish_committed_move
        config
        (submitted_move ~agent_name:"worker-1" ~task_id:"task-7" ()) ());
  let row_id, event_id =
    match queued_row_ids ~config "watcher" with
    | [ row ] -> row
    | rows ->
        Alcotest.failf "expected one row for the watcher, got %d"
          (List.length rows)
  in
  check_rows "a name no Keeper has gets no row" []
    (queued_events ~config "nobody");
  let lines = passage_lines ~config in
  let line_of cable_id =
    match
      List.filter
        (fun (line : Patchbay_passage.t) -> String.equal line.cable_id cable_id)
        lines
    with
    | [ line ] -> line
    | found ->
        Alcotest.failf "expected one line for %s, got %d" cable_id
          (List.length found)
  in
  let told = line_of "c-told" in
  Alcotest.(check string) "the line names its patch" "told" told.patch_id;
  Alcotest.(check string) "and the event it carried" event_id
    told.envelope.event_id;
  Alcotest.(check bool) "it was for the watcher's next turn" true
    (told.receiver
    = Patchbay_passage.Keeper { name = "watcher"; wake = FC.Wake_carry });
  Alcotest.(check bool) "and it names the row the queue holds" true
    (told.outcome = Patchbay_passage.Delivered { row_id = Some row_id });
  let nobody = line_of "c-nobody" in
  Alcotest.(check bool) "the other line is for the name no Keeper has" true
    (nobody.receiver
    = Patchbay_passage.Keeper { name = "nobody"; wake = FC.Wake_carry });
  Alcotest.(check bool) "and says so" true
    (nobody.outcome = Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent);
  let cables = queried_cables ~config in
  let open Yojson.Safe.Util in
  let told_answer = List.assoc "c-told" cables in
  Alcotest.(check (option string))
    "the delivering cable last carried the Task" (Some "task-7")
    (to_string_option (member "lastSubjectKey" told_answer));
  Alcotest.(check (option (float 0.001)))
    "at the time its line records" (Some told.at)
    (to_number_option (member "lastFiredAt" told_answer));
  Alcotest.check json "one delivery, and its row still waits"
    (Yojson.Safe.from_string
       {|{"deliveredCount":1,"alreadyHeldCount":0,"undelivered":[],"waiting":{"rowCount":1}}|})
    (member "passage" told_answer);
  let nobody_answer = List.assoc "c-nobody" cables in
  Alcotest.(check (option string))
    "the other cable delivered nothing" None
    (to_string_option (member "lastSubjectKey" nobody_answer));
  Alcotest.check json "and counts the line with its reason"
    (Yojson.Safe.from_string
       {|{"deliveredCount":0,"alreadyHeldCount":0,"undelivered":[{"reason":"KEEPER_ABSENT","count":1}],"waiting":{"rowCount":0}}|})
    (member "passage" nobody_answer);
  (* Both cables are changed under their ids. The one that delivered nothing
     now ends at a group's jack, and the one that delivered starts at another
     port. A line carries the two ends its cable had, so neither cable
     answers for the line written before, nor for the row that line added. *)
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_carry_patch ~config_root ~name:"told"
    [ carry_cable ~id:"c-told" ~from:"domain:tasks.out.task_done"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-nobody" ~from:"domain:tasks.out.task_submitted"
        ~to_:"group:reviewers.in.dispatch_one"
    ];
  let changed = queried_cables ~config in
  let no_line =
    Yojson.Safe.from_string
      {|{"deliveredCount":0,"alreadyHeldCount":0,"undelivered":[],"waiting":{"rowCount":0}}|}
  in
  Alcotest.check json "a cable moved to a group's jack has no line yet" no_line
    (member "passage" (List.assoc "c-nobody" changed));
  Alcotest.check json "a cable moved to another port has no line and no row"
    no_line
    (member "passage" (List.assoc "c-told" changed))

(* A row stays in the queue until the turn that took it ends, so the answer
   says which rows a running turn has: the cable that added one is at work.
   Another cable to the same Keeper is not, and neither is any cable during a
   turn the Keeper's own cadence started. *)
let test_a_cable_names_the_running_turn_that_took_its_row () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"told"
    [ carry_cable ~id:"c-submitted" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-done" ~from:"domain:tasks.out.task_done"
        ~to_:"keeper:watcher.in.inbox"
    ];
  let base_path = config.base_path in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      register_running ~config "watcher";
      with_installed_runtime ~config (fun () ->
          publish_committed_move
            config
            (submitted_move ~agent_name:"worker-1" ~task_id:"task-7" ()) ());
      let taken =
        match
          Masc.Keeper_registry_event_queue.snapshot_result ~base_path "watcher"
        with
        | Error detail -> Alcotest.fail detail
        | Ok queue ->
            List.map
              (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.payload)
              (Keeper_event_queue.to_list queue)
      in
      Alcotest.(check int) "the watcher's queue holds one row" 1
        (List.length taken);
      let waiting_at cable_id =
        let cable =
          List.assoc cable_id
            (queried_cables_with ~waiting:"rowCount turns { keeperName startedAt }"
               ~config)
        in
        Yojson.Safe.Util.(member "waiting" (member "passage" cable))
      in
      let row_with_no_turn = Yojson.Safe.from_string {|{"rowCount":1,"turns":[]}|} in
      let no_row = Yojson.Safe.from_string {|{"rowCount":0,"turns":[]}|} in
      let during wake check_answer =
        let observation_token = Masc.Keeper_turn_observation_token.fresh () in
        Masc.Keeper_registry.mark_turn_started ~observation_token ~base_path
          ~wake ~turn_id:1 "watcher";
        check_answer ();
        Masc.Keeper_registry.mark_turn_finished ~observation_token ~base_path
          "watcher"
      in
      Alcotest.check json "a row no turn has taken" row_with_no_turn
        (waiting_at "c-submitted");
      during Masc.Keeper_registry.Proactive_tick (fun () ->
          Alcotest.check json "a turn that took no row lights no cable"
            row_with_no_turn
            (waiting_at "c-submitted"));
      during (Masc.Keeper_registry.Woken taken) (fun () ->
          let started_at =
            match Masc.Keeper_registry.get ~base_path "watcher" with
            | Some { current_turn_observation = Some turn; _ } -> turn.started_at
            | Some { current_turn_observation = None; _ } | None ->
                Alcotest.fail "the watcher is in no turn"
          in
          Alcotest.check json "the cable that added the row names the turn"
            (`Assoc
               [ ("rowCount", `Int 1)
               ; ( "turns"
                 , `List
                     [ `Assoc
                         [ ("keeperName", `String "watcher")
                         ; ("startedAt", `Float started_at)
                         ]
                     ] )
               ])
            (waiting_at "c-submitted");
          Alcotest.check json "the Keeper's other cable does not" no_row
            (waiting_at "c-done"));
      Alcotest.check json "the turn's end leaves no turn" row_with_no_turn
        (waiting_at "c-submitted"))

(* A group nobody is found in is not called empty while a Keeper's
   declaration does not load: that Keeper may name the group. *)
let test_an_unread_declaration_is_not_an_empty_group () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "to-reviewers.toml")
    "[patch]\nname = \"To reviewers\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-review\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let outcome_of event_id =
    emit ~config ~now:t0 (task_submitted ~event_id ~task_id:"task-1");
    match
      List.filter
        (fun (line : Patchbay_passage.t) ->
          String.equal line.envelope.event_id event_id)
        (passage_lines ~config)
    with
    | [ line ] -> line.outcome
    | lines ->
        Alcotest.failf "expected one line for %s, got %d" event_id
          (List.length lines)
  in
  Alcotest.(check bool) "every file was read: the group has no member" true
    (outcome_of "ev-empty"
    = Patchbay_passage.Not_delivered Patchbay_passage.No_group_member);
  write_raw (Filename.concat keepers_dir "rev-a.toml") "[keeper\n";
  Alcotest.(check bool)
    "a declaration that does not load may name the group" true
    (outcome_of "ev-unread"
    = Patchbay_passage.Not_delivered Patchbay_passage.Group_members_unread)

(* The newest lines of one cable come first and reach into the day before.
   Another cable's lines, and the same cable id in another patch, are not
   among them. *)
let test_a_cables_newest_lines_come_first () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let masc_root = Workspace.masc_dir config in
  let now = Unix.gettimeofday () in
  let seconds_per_day = 86_400.0 in
  let yesterday = now -. seconds_per_day in
  let line ~at ~patch_id ~cable_id ~n : Patchbay_passage.t =
    {
      at;
      patch_id;
      cable_id;
      ends =
        {
          from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_submitted };
          to_end =
            { FC.target = FC.Mod_keeper "watcher"; port = FC.In_keeper_inbox };
        };
      envelope =
        task_submitted
          ~event_id:(Printf.sprintf "ev-%d" n)
          ~task_id:(Printf.sprintf "task-%d" n);
      receiver = Patchbay_passage.Keeper { name = "watcher"; wake = FC.Wake_carry };
      outcome = Patchbay_passage.Delivered { row_id = None };
    }
  in
  List.iter
    (fun line ->
      match Masc.Patchbay_passage_store.append ~masc_root line with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "append: %s" detail)
    [ line ~at:yesterday ~patch_id:"p" ~cable_id:"c" ~n:1
    ; line ~at:(yesterday +. 1.0) ~patch_id:"p" ~cable_id:"other" ~n:2
    ; line ~at:(yesterday +. 2.0) ~patch_id:"q" ~cable_id:"c" ~n:3
    ; line ~at:(yesterday +. 3.0) ~patch_id:"p" ~cable_id:"c" ~n:4
    ; line ~at:(now -. 2.0) ~patch_id:"p" ~cable_id:"c" ~n:5
    ; line ~at:(now -. 1.0) ~patch_id:"p" ~cable_id:"c" ~n:6
    ];
  let read ~limit =
    match
      Masc.Patchbay_passage_store.cable_lines ~masc_root ~now ~patch_id:"p"
        ~cable_id:"c" ~limit
    with
    | Ok lines -> lines
    | Error detail -> Alcotest.failf "cable_lines: %s" detail
  in
  let events (lines : Masc.Patchbay_passage_store.cable_lines) =
    List.map
      (fun (line : Patchbay_passage.t) -> line.envelope.event_id)
      lines.newest
  in
  let three = read ~limit:3 in
  Alcotest.(check (list string))
    "newest first, into the day before" [ "ev-6"; "ev-5"; "ev-4" ]
    (events three);
  Alcotest.(check int) "total counts every line of the cable" 4 three.total;
  Alcotest.(check (list string))
    "every line of the cable when the limit is larger"
    [ "ev-6"; "ev-5"; "ev-4"; "ev-1" ]
    (events (read ~limit:10))

(* Reusing a cable id with different jacks keeps each wiring's passage lines
   and waiting count separate: [cable_lines_at] and [waiting_at] match both
   ends, as [tally_of] and [waiting_of] do on the rack. *)
let test_reused_cable_id_keeps_passage_lines_apart_by_ends () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let masc_root = Workspace.masc_dir config in
  let now = Unix.gettimeofday () in
  let old_ends : Patchbay_signal.cable_ends =
    {
      from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_submitted };
      to_end = { FC.target = FC.Mod_keeper "alpha"; port = FC.In_keeper_inbox };
    }
  in
  let new_ends : Patchbay_signal.cable_ends =
    {
      from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_created };
      to_end = { FC.target = FC.Mod_keeper "beta"; port = FC.In_keeper_inbox };
    }
  in
  let line ~at ~ends ~keeper ~event_id : Patchbay_passage.t =
    {
      at;
      patch_id = "p";
      cable_id = "cable-1";
      ends;
      envelope = task_submitted ~event_id ~task_id:("task-" ^ event_id);
      receiver = Patchbay_passage.Keeper { name = keeper; wake = FC.Wake_carry };
      outcome = Patchbay_passage.Delivered { row_id = Some event_id };
    }
  in
  List.iter
    (fun line ->
      match Masc.Patchbay_passage_store.append ~masc_root line with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "append: %s" detail)
    [ line ~at:(now -. 3.0) ~ends:old_ends ~keeper:"alpha" ~event_id:"ev-old-1"
    ; line ~at:(now -. 2.0) ~ends:old_ends ~keeper:"alpha" ~event_id:"ev-old-2"
    ; line ~at:(now -. 1.0) ~ends:new_ends ~keeper:"beta" ~event_id:"ev-new-1"
    ];
  let read_at ends =
    match
      Masc.Patchbay_passage_store.cable_lines_at ~masc_root ~now ~patch_id:"p"
        ~cable_id:"cable-1" ~ends ~limit:10
    with
    | Ok lines -> lines
    | Error detail -> Alcotest.failf "cable_lines_at: %s" detail
  in
  let events (lines : Masc.Patchbay_passage_store.cable_lines) =
    List.map
      (fun (line : Patchbay_passage.t) -> line.envelope.event_id)
      lines.newest
  in
  let for_new = read_at new_ends in
  Alcotest.(check (list string))
    "new ends see only lines written for those ends" [ "ev-new-1" ]
    (events for_new);
  Alcotest.(check int) "new ends total excludes old wiring" 1 for_new.total;
  let for_old = read_at old_ends in
  Alcotest.(check (list string))
    "old ends keep their own lines newest first" [ "ev-old-2"; "ev-old-1" ]
    (events for_old);
  Alcotest.(check int) "old ends total counts only old wiring" 2 for_old.total;
  match
    Masc.Patchbay_passage_store.waiting ~masc_root
      ~pending:
        [
          {
            Patchbay_passage.keeper = "alpha";
            event_id = "ev-old-1";
            arrived_at = now -. 3.0;
            turn_started_at = None;
          };
        ]
  with
  | Error detail -> Alcotest.failf "waiting: %s" detail
  | Ok waitings ->
      Alcotest.(check bool)
        "old wiring's queued row does not count under new ends" true
        (Option.is_none
           (Patchbay_passage.waiting_at waitings ~patch_id:"p"
              ~cable_id:"cable-1" ~ends:new_ends));
      (match
         Patchbay_passage.waiting_at waitings ~patch_id:"p" ~cable_id:"cable-1"
           ~ends:old_ends
       with
      | Some (held : Patchbay_passage.waiting) ->
          Alcotest.(check int) "old ends still count their waiting row" 1
            held.rows
      | None -> Alcotest.fail "expected waiting row under old ends")

(* The half hours a cable delivered in are those of the last day. A line that
   came before them, one that delivered nothing, and one an earlier wiring
   wrote under the same id are in none of them. *)
let test_a_cables_half_hours_are_those_of_the_last_day () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let masc_root = Workspace.masc_dir config in
  let now = Unix.gettimeofday () in
  let ago slots = now -. float_of_int (slots * Half_hour_slots.seconds) in
  let cable port : Patchbay_signal.cable =
    {
      id = "c";
      from_jack = { FC.owner = FC.Mod_tasks; port };
      to_jack =
        { FC.target = FC.Mod_keeper "watcher"; port = FC.In_keeper_inbox };
      wake = FC.Wake_carry;
      filter = Patchbay_signal.Filter_any;
      exclude_actor = false;
      gate = None;
    }
  in
  let submitted = cable FC.Out_task_submitted in
  let created = cable FC.Out_task_created in
  let delivered = Patchbay_passage.Delivered { row_id = None } in
  let line ~at ~cable ~n outcome : Patchbay_passage.t =
    {
      at;
      patch_id = "p";
      cable_id = "c";
      ends = Patchbay_signal.ends_of_cable cable;
      envelope =
        task_submitted
          ~event_id:(Printf.sprintf "ev-%d" n)
          ~task_id:(Printf.sprintf "task-%d" n);
      receiver = Patchbay_passage.Keeper { name = "watcher"; wake = FC.Wake_carry };
      outcome;
    }
  in
  List.iter
    (fun line ->
      match Masc.Patchbay_passage_store.append ~masc_root line with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "append: %s" detail)
    [ line ~at:(ago 48) ~cable:submitted ~n:1 delivered
    ; line ~at:(ago 47) ~cable:submitted ~n:2 delivered
    ; line ~at:(ago 1) ~cable:submitted ~n:3 delivered
    ; line ~at:(ago 1) ~cable:submitted ~n:4 delivered
    ; line ~at:(ago 1) ~cable:created ~n:5 delivered
    ; line ~at:now ~cable:submitted ~n:6 delivered
    ; line ~at:now ~cable:submitted ~n:7
        (Patchbay_passage.Already_held { row_id = "row" })
    ; line ~at:now ~cable:submitted ~n:8
        (Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent)
    ];
  let next_half_hour =
    Patchbay_passage.count_slot Patchbay_passage.no_slot_counts
      (line ~at:(ago (-1)) ~cable:submitted ~n:9 delivered)
  in
  Alcotest.(check int) "a half hour after this one is not of the last day" 0
    (List.length
       (Patchbay_passage.delivery_slots
          (Patchbay_passage.slots_of_day next_half_hour ~now)
          ~patch_id:"p" submitted));
  match Masc.Patchbay_passage_store.read ~masc_root ~now with
  | Error detail -> Alcotest.failf "read: %s" detail
  | Ok reading ->
      Alcotest.(check (list (pair int int)))
        "each half hour with a delivery, oldest first"
        [ (Half_hour_slots.start_of (ago 47), 1)
        ; (Half_hour_slots.start_of (ago 1), 2)
        ; (Half_hour_slots.start_of now, 1)
        ]
        (List.map
           (fun (slot : Patchbay_passage.delivery_slot) ->
             (slot.slot_starts_at, slot.slot_delivered))
           (Patchbay_passage.delivery_slots reading.slots ~patch_id:"p"
              submitted))

(* A Task's submission told through the hook the backlog calls points at the
   Goal the Task is linked to, so a goal filter on the submission jack hears
   the Tasks of its Goal. When the link registry does not read, the
   submission carries no Goal pointer: a cable that asks for a Goal adds no
   row and a line that says why, and a cable that asks for none delivers. *)
let test_a_goal_filter_hears_the_moves_of_its_goals_tasks () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let goal_cable ~id ~goal =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:planner.in.inbox\"\nwake = \"carry\"\n\
       when = \"goal:%s\"\nexclude_actor = false\n"
      id goal
  in
  write_carry_patch ~config_root ~name:"goal-moves"
    [ goal_cable ~id:"c-goal-1" ~goal:"goal-1"
    ; goal_cable ~id:"c-goal-2" ~goal:"goal-2"
    ; carry_cable ~id:"c-every" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ];
  let create ?goal_id title =
    match
      Workspace.add_task_with_result ?goal_id config ~title ~priority:2
        ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  let submit task_id =
    publish_committed_move
      config
      (submitted_move ~agent_name:"worker-1" ~task_id ()) ()
  in
  let rows keeper_name = List.length (queued_row_ids ~config keeper_name) in
  let linked =
    with_installed_runtime ~config (fun () ->
        let linked = create ~goal_id:"goal-1" "under goal-1" in
        let loose = create "under no Goal" in
        submit linked;
        submit loose;
        linked)
  in
  Alcotest.(check int)
    "the planner hears the submission of goal-1's Task only" 1
    (rows "planner");
  Alcotest.(check int) "the watcher hears both" 2 (rows "watcher");
  let primary = Workspace_goal_index.goal_task_links_path config in
  let original = In_channel.with_open_bin primary In_channel.input_all in
  write_raw primary {|{"links":"damaged"}|};
  with_installed_runtime ~config (fun () -> submit linked);
  Alcotest.(check int)
    "with the links unread the planner gets no row" 1 (rows "planner");
  Alcotest.(check int) "and the watcher still gets its row" 3 (rows "watcher");
  let told cable_id =
    List.filter_map
      (fun (line : Patchbay_passage.t) ->
        if not (String.equal line.cable_id cable_id) then None
        else
          Some
            (match (line.receiver, line.outcome) with
            | Patchbay_passage.Keeper { name; _ }, Patchbay_passage.Delivered _
              ->
                "delivered to " ^ name
            | ( Patchbay_passage.Cable_end jack
              , Patchbay_passage.Not_delivered Patchbay_passage.Goal_links_unread
              ) ->
                "goal links unread at " ^ FC.in_jack_to_string jack
            | _ -> "another line"))
      (passage_lines ~config)
  in
  Alcotest.(check (list string))
    "the goal-1 cable delivered once, then said why it did not"
    [ "delivered to planner"; "goal links unread at keeper:planner.in.inbox" ]
    (told "c-goal-1");
  Alcotest.(check (list string))
    "the goal-2 cable could not tell either"
    [ "goal links unread at keeper:planner.in.inbox" ]
    (told "c-goal-2");
  Alcotest.(check (list string))
    "the cable that asks for no Goal delivered each time"
    [ "delivered to watcher"; "delivered to watcher"; "delivered to watcher" ]
    (told "c-every");
  let open Yojson.Safe.Util in
  Alcotest.check json "Query.patchbay counts the withheld event with its reason"
    (Yojson.Safe.from_string
       {|{"deliveredCount":1,"alreadyHeldCount":0,"undelivered":[{"reason":"GOAL_LINKS_UNREAD","count":1}],"waiting":{"rowCount":1}}|})
    (member "passage" (List.assoc "c-goal-1" (queried_cables ~config)));
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let recover () =
    with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config) in
  Alcotest.(check bool) "the goal filter still needs the links" true (pending ());
  write_raw (primary ^ Common.recovery_mirror_suffix) original;
  write_raw primary "{";
  recover ();
  Alcotest.(check bool) "a recovery copy cannot release the event" true (pending ());
  Alcotest.(check int) "no assignment from recovery" 1 (rows "planner");
  write_raw primary original;
  recover ();
  Alcotest.(check bool) "the primary released the event" false (pending ());
  Alcotest.(check int) "the linked receiver got its submission" 2 (rows "planner");
  Alcotest.(check int) "no second delivery to the watcher" 3 (rows "watcher")

(* The end of a check run rings the jack of how it ended, at the group that
   defines the check and at the Keeper that started the run, and no other
   ending's jack and no other group's. The record of check runs hands the end
   over again until the pass answers [Ok]: while the Task's Goal links do not
   read, a cable that asks for a Goal keeps the end owed, and the pass after
   they read adds a row at that cable's receiver alone. *)
let test_a_check_end_rings_its_group_and_its_keeper () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let goal_cable ~id ~goal ~to_ =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"group:page-desk.out.check_failed\"\n\
       to = \"%s\"\nwake = \"carry\"\nwhen = \"goal:%s\"\n\
       exclude_actor = false\n"
      id to_ goal
  in
  write_carry_patch ~config_root ~name:"check-ends"
    [ carry_cable ~id:"c-failed" ~from:"group:page-desk.out.check_failed"
        ~to_:"keeper:lead.in.inbox"
    ; carry_cable ~id:"c-stopped" ~from:"group:page-desk.out.check_stopped"
        ~to_:"keeper:approver.in.inbox"
    ; carry_cable ~id:"c-invalid" ~from:"keeper:builder-a.out.check_invalid"
        ~to_:"keeper:coordinator.in.inbox"
    ; carry_cable ~id:"c-keeper" ~from:"keeper:builder-a.out.check_failed"
        ~to_:"keeper:reviewer.in.inbox"
    ; carry_cable ~id:"c-other-keeper"
        ~from:"keeper:builder-b.out.check_failed"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-other-group"
        ~from:"group:other-desk.out.check_failed"
        ~to_:"keeper:watcher.in.inbox"
    ; goal_cable ~id:"c-goal-1" ~goal:"goal-1" ~to_:"keeper:planner.in.inbox"
    ; goal_cable ~id:"c-goal-2" ~goal:"goal-2" ~to_:"keeper:auditor.in.inbox"
    ];
  let task_id =
    match
      Workspace.add_task_with_result ~goal_id:"goal-1" config
        ~title:"the page" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error err ->
        Alcotest.failf "add_task_with_result: %s"
          (Workspace.add_task_error_to_string err)
  in
  let happened_at = Time_compat.now () in
  let publish ~run_id ending =
    with_installed_runtime ~config (fun () ->
        Patchbay_kept_sources.publish_check_end ~config ~happened_at
          {
            run_id;
            group = slug "page-desk";
            check = slug "page";
            keeper_name = "builder-a";
            task_id;
            ending;
            revision_digest = "digest-" ^ run_id;
          })
  in
  let hearers =
    [ "lead"; "approver"; "coordinator"; "reviewer"; "watcher"; "planner"
    ; "auditor" ]
  in
  let heard () =
    List.concat_map
      (fun keeper_name ->
        List.map
          (fun (event_id, (_ : string), (_ : string)) ->
            keeper_name ^ " " ^ event_id)
          (queued_events ~config keeper_name))
      hearers
    |> List.sort String.compare
  in
  let check_heard label expected =
    Alcotest.(check (list string)) label (List.sort String.compare expected)
      (heard ())
  in
  let render = Failure_progress_laws.Items ("render", []) in
  let failed : Keeper_check_ending.t =
    Judged (Failed { steps = render; progress = First })
  in
  let primary = Workspace_goal_index.goal_task_links_path config in
  let original = read_raw primary in
  write_raw primary {|{"links":"damaged"}|};
  Alcotest.(check bool) "the end stays owed while the Goal links do not read"
    true
    (Result.is_error (publish ~run_id:"run-1" failed));
  let first = [ "lead check-end:run-1"; "reviewer check-end:run-1" ] in
  check_heard "a cable that asks for no Goal has its row" first;
  (* The recovery copy reads, and may be older than the links are. *)
  write_raw (primary ^ Common.recovery_mirror_suffix) original;
  write_raw primary "{";
  Alcotest.(check bool) "a recovery copy does not say which Goals it has" true
    (Result.is_error (publish ~run_id:"run-1" failed));
  check_heard "and gives no Goal's cable a row" first;
  write_raw primary original;
  Alcotest.(check (result unit string)) "once they read, the end is routed"
    (Ok ()) (publish ~run_id:"run-1" failed);
  let first = "planner check-end:run-1" :: first in
  check_heard "goal-1's cable gets its row, and no other a second one" first;
  Alcotest.(check (result unit string)) "a failure that did not shrink" (Ok ())
    (publish ~run_id:"run-2"
       (Judged (Stopped (Not_shrinking { previous = render; current = render }))));
  let second = "approver check-end:run-2" :: first in
  check_heard "rings check_stopped alone" second;
  Alcotest.(check (result unit string)) "a run past its limit" (Ok ())
    (publish ~run_id:"run-3" (Timed_out { limit_sec = 10 }));
  let third = "coordinator check-end:run-3" :: second in
  check_heard "rings check_invalid alone" third;
  Alcotest.(check (result unit string)) "an output that is no verdict" (Ok ())
    (publish ~run_id:"run-4" (Not_judged "the last line is not JSON"));
  check_heard "rings check_invalid alone too"
    ("coordinator check-end:run-4" :: third);
  let read ending =
    Printf.sprintf
      "Check page on Task %s, started by builder-a, %s. Check whether there \
       is work for you."
      task_id ending
  in
  check_told "what the lead reads"
    [ ("check-end:run-1", (read "failed at render", None)) ]
    ~base_path "lead";
  check_told "a reason is told beside the sentence"
    [ ( "check-end:run-3"
      , ( read
            "ended without a verdict: it ran past its limit of 10 seconds"
        , None ) )
    ; ( "check-end:run-4"
      , (read "ended without a verdict", Some "the last line is not JSON") )
    ]
    ~base_path "coordinator"

(* What deliberations are computed with here: each one answers "ship it". The
   first value is what they were asked, newest first. *)
let answering_ground () =
  let module Host = Masc.Patchbay_fusion_host in
  let usage : Fusion_types.usage = { input_tokens = 1; output_tokens = 1 } in
  let synthesis : Fusion_types.judge_synthesis =
    { consensus = []
    ; contradictions = []
    ; partial_coverage = []
    ; unique_insights = []
    ; blind_spots = []
    ; resolved_answer = "ship it"
    ; decision = Fusion_types.Answer "ship it"
    }
  in
  let asked = ref [] in
  let ground () =
    Ok
      { Host.fork = (fun work -> work ())
      ; compute =
          (fun ~graph:_
               (request : Patchbay_fusion_receipt.patchbay_fusion_invocation) ->
            asked := request :: !asked;
            Ok (Masc.Fusion_orchestrator.Computed
              { question = request.prompt
              ; panel =
                  [ Fusion_types.Answered
                      { model = "m"; answer = "ship it"; usage }
                  ]
              ; judge = Ok synthesis
              ; judges =
                  [ Fusion_types.Synthesized
                      { role = Fusion_types.Single; synthesis; usage }
                  ]
              ; judge_usage = usage
              ; tool_trace = Fusion_types.empty_tool_trace
              ; seat_routes = []
              }))
      }
  in
  (asked, ground)

(* A cable into [fusion:<preset>.in.deliberate] runs one deliberation for one
   event. The deliberation is given the Task the event points at, its
   evidence is stored under the request id, and the signal it publishes
   carries one pointer to that evidence and what it concluded. The same event
   again starts nothing, and an event that points at nothing asks for no
   deliberation. *)
let test_a_cable_runs_one_deliberation_for_one_event () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let module Host = Masc.Patchbay_fusion_host in
  let task_id = create_one config "Ship the importer" in
  let asked, ground = answering_ground () in
  let published = ref [] in
  let emit ~happened_at:(_ : float) ~outcome envelope =
    published := (outcome, envelope) :: !published;
    Ok ()
  in
  let preset =
    match FC.validate_slug "council" with
    | Ok slug -> slug
    | Error detail -> Alcotest.fail detail
  in
  let envelope : S.trigger_envelope =
    { event_id = "ev-1"
    ; source = FC.Mod_tasks
    ; subject_key = task_id
    ; fact = S.Task_submitted
    ; refs =
        [ { FC.kind = FC.Task_ref; id = task_id; revision_digest = "rev-1" } ]
    ; actor = None
    }
  in
  let dispatch ~ground envelope =
    Host.dispatch_deliberate ~ground ~config ~emit
      ~headline:"The Task was submitted." ~patch_id:"p" ~cable_id:"c" ~preset
      ~graph:None envelope
  in
  let request_id =
    match dispatch ~ground envelope with
    | Patchbay_passage.Delivered { row_id = Some request_id } -> request_id
    | Patchbay_passage.Delivered { row_id = None }
    | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
    | Patchbay_passage.Not_delivered _ ->
        Alcotest.fail "the first event starts a deliberation"
  in
  (match !asked with
  | [ request ] ->
      Alcotest.(check string) "the run is the request" request_id request.run_id;
      Alcotest.(check bool)
        "the prompt holds the Task as it is" true
        (List.mem
           (Printf.sprintf "Task %s: Ship the importer" task_id)
           (String.split_on_char '\n' request.prompt))
  | [] | _ :: _ :: _ -> Alcotest.fail "one deliberation ran");
  (match !published with
  | [ ( outcome
      , { S.source = FC.Mod_fusion from
        ; fact = S.Fusion_settled
        ; refs = [ ({ FC.kind = FC.Fusion_run_ref; _ } as pointer) ]
        ; subject_key
        ; event_id = _
        ; actor = None
        } )
    ] ->
      Alcotest.(check string) "the signal carries what it concluded" "ship it"
        outcome;
      Alcotest.(check bool) "from the preset" true (FC.equal_slug preset from);
      Alcotest.(check string) "about the Task" task_id subject_key;
      Alcotest.(check string) "the pointer names the run" request_id pointer.id;
      (match
         Fusion_evidence_store.read_terminal
           ~masc_dir:(Workspace.masc_dir config)
           ~run_id:pointer.id ~expected_digest:pointer.revision_digest ()
       with
      | Ok (_ : Fusion_evidence_store.stored_evidence) -> ()
      | Error detail -> Alcotest.fail detail)
  | _ -> Alcotest.fail "out.settled was published once, with one pointer");
  (match dispatch ~ground envelope with
  | Patchbay_passage.Already_held { row_id } ->
      Alcotest.(check string) "the same request" request_id row_id
  | Patchbay_passage.Delivered _ | Patchbay_passage.Refused _
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "the same event starts nothing");
  Alcotest.(check int) "no second deliberation" 1 (List.length !asked);
  Alcotest.(check int) "no second signal" 1 (List.length !published);
  match
    dispatch
      ~ground:(fun () -> Alcotest.fail "an event with no pointer asks for no run")
      { envelope with event_id = "ev-2"; refs = [] }
  with
  | Patchbay_passage.Not_delivered Patchbay_passage.No_pointer -> ()
  | Patchbay_passage.Not_delivered _ | Patchbay_passage.Delivered _
  | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _ ->
      Alcotest.fail "an event that points at nothing is not delivered"

(* A deliberation of a check run's end reads the run in the record of check
   runs: the sentence the Keeper that started it was told, and the files it
   checked. A run the record does not hold gives it nothing to judge, so none
   is asked. *)
let test_a_deliberation_of_a_check_end_reads_its_run () =
  with_workspace @@ fun ~base_path ~config_root:_ ~config ->
  let module Record = Masc.Keeper_check_run_record in
  let module Service = Masc.Keeper_check_run_service in
  let or_fail = function
    | Ok value -> value
    | Error detail -> Alcotest.fail detail
  in
  (* A process installs the service of check runs once. No other test here
     does. *)
  let record =
    match
      Service.boot ~base_path ~on_change:ignore
        ~publish_end:(fun
            ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) ->
          Ok ())
    with
    | Ok service -> Service.record service
    | Error `Already_installed ->
        Alcotest.fail "a service of check runs was already installed"
  in
  let task_id = create_one config "The page" in
  let run = Masc.Keeper_check_box_run.fresh_run_id () in
  let run_id = Masc.Keeper_check_box_run.run_id_to_string run in
  or_fail
    (Record.register record ~run_id:run ~started_at:1.
       { keeper = "builder-a"
       ; group = slug "page-desk"
       ; check = slug "page"
       ; definition_sha256 = String.make 64 'b'
       ; runner = "web-checker"
       ; place =
           { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/run" }
       ; timeout_sec = 10
       ; task = task_id
       ; artifacts = [ "site/a.css"; "site/index.html" ]
       ; deliverable_sha256 = String.make 64 'c'
       ; channel =
           or_fail (Keeper_continuation_channel.dashboard ~thread_id:"thread-1")
       });
  or_fail
    (Record.complete record ~run_id (fun (_ : Record.completion option) ->
         { ended_at = 2.
         ; outcome =
             Judged
               { verdict = Stopped (By_check "key in page")
               ; status = Unix.WEXITED 0
               }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Unrouted
         }));
  let asked, ground = answering_ground () in
  let ended = ref [] in
  let emit ~happened_at:(_ : float) ~outcome (envelope : S.trigger_envelope) =
    ended := (envelope.fact, outcome) :: !ended;
    Ok ()
  in
  let deliberate ~event_id ~check_run =
    match
      Masc.Patchbay_fusion_host.dispatch_deliberate ~ground ~config ~emit
        ~headline:"The check stopped." ~patch_id:"p" ~cable_id:"c"
        ~preset:(slug "council") ~graph:None
        { event_id
        ; source = FC.Mod_group (slug "page-desk")
        ; subject_key = task_id
        ; fact = S.Check_ended { check = slug "page"; ending = Stopped_by_check }
        ; refs =
            [ { FC.kind = FC.Check_ref; id = check_run; revision_digest = "rev" } ]
        ; actor = Some "builder-a"
        }
    with
    | Patchbay_passage.Delivered _ -> ()
    | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
    | Patchbay_passage.Not_delivered _ ->
        Alcotest.failf "no deliberation was started for %s" event_id
  in
  deliberate ~event_id:"ev-held" ~check_run:run_id;
  Alcotest.(check (list string)) "it is asked about the run as it ended"
    [ Printf.sprintf
        "The check stopped.\n\n\
         Check page of group page-desk on %s (run %s) stopped, for a reason \
         that fixing the work will not mend: key in page.\n\
         It checked: site/a.css, site/index.html"
        task_id run_id
    ]
    (List.map
       (fun (request : Patchbay_fusion_receipt.patchbay_fusion_invocation) ->
         request.prompt)
       !asked);
  deliberate ~event_id:"ev-unheld" ~check_run:"a-run-no-one-started";
  Alcotest.(check int) "a run the record does not hold is not judged" 1
    (List.length !asked);
  match !ended with
  | [ (S.Fusion_degraded, reason); (S.Fusion_settled, "ship it") ] ->
      (* The text a Keeper is told has the kind of the pointer, not its id. *)
      Alcotest.(check string) "and the deliberation says what it could not read"
        "Degraded: ref_resolution_failed ref_kind=check" reason
  | ended ->
      Alcotest.failf "%d deliberations ended, or not as expected"
        (List.length ended)

(* The Keeper a cable tells of a deliberation's end is told what the
   deliberation concluded, in a field of the row: the host that published the
   end read it ([Patchbay_fusion_host.emit]). The sentence stays one
   sentence, which is what a list of waiting rows shows. *)
let test_a_deliberation_end_tells_the_keeper_its_outcome () =
  with_workspace @@ fun ~base_path ~config_root:_ ~config ->
  let tell ~event_id fact ~outcome =
    let envelope : S.trigger_envelope =
      { event_id
      ; source = FC.Mod_tasks
      ; subject_key = "task-42"
      ; fact
      ; refs =
          [ { FC.kind = FC.Fusion_run_ref; id = "run-1"; revision_digest = "d" }
          ]
      ; actor = None
      }
    in
    match
      Patchbay_keeper_delivery.deliver_to_keeper ~config ~now:t0 ~outcome
        ~keeper_name:"gamma" ~wake:FC.Wake_carry ~cable_id:"c-told"
        ~operator_authority:false envelope
    with
    | Patchbay_passage.Delivered _ -> ()
    | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
    | Patchbay_passage.Not_delivered _ ->
        Alcotest.failf "%s was not queued" event_id
  in
  tell ~event_id:"ev-settled" S.Fusion_settled ~outcome:"ship it";
  tell ~event_id:"ev-degraded" S.Fusion_degraded
    ~outcome:"Degraded: interrupted_unknown_outcome";
  let look = " Check whether there is work for you." in
  check_told "each row carries the outcome beside its sentence"
    [ ( "ev-degraded"
      , ( "A deliberation about task-42 ended without an answer." ^ look
        , Some "Degraded: interrupted_unknown_outcome" ) )
    ; ( "ev-settled"
      , ("A deliberation about task-42 settled." ^ look, Some "ship it") )
    ]
    ~base_path "gamma"

(* Two Keepers whose turn ends wake each other. The file is written into the
   patches folder, so no save looked at it. Query.patchbay names the round on
   the patch: each cable with the Keeper whose turn its delivery opens. *)
let test_a_stored_loop_is_named_on_its_patch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let now_cable ~id ~from ~to_ =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n"
      id from to_
  in
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "round.toml")
    ("[patch]\nname = \"round\"\ndescription = \"\"\nenabled = true\n\
      operator_authority = false\n\n"
    ^ String.concat "\n"
        [ now_cable ~id:"c-ab" ~from:"keeper:alpha.out.turn_closed"
            ~to_:"keeper:beta.in.inbox"
        ; now_cable ~id:"c-ba" ~from:"keeper:beta.out.turn_closed"
            ~to_:"keeper:alpha.in.inbox"
        ]);
  let response =
    Masc_test_graphql.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        {|{ patchbay { patches {
              id selfRunningLoop { patchId cableId keeperName } } } }|}
      ()
  in
  (match response.status with
  | `OK -> ()
  | `Bad_request -> Alcotest.failf "Query.patchbay was refused: %s" response.body);
  let open Yojson.Safe.Util in
  let patches =
    match Yojson.Safe.from_string response.body |> member "data" with
    | `Assoc _ as data -> to_list (member "patches" (member "patchbay" data))
    | _ -> Alcotest.failf "Query.patchbay answered no data: %s" response.body
  in
  match patches with
  | [ patch ] ->
      Alcotest.(check string) "the patch" "round" (to_string (member "id" patch));
      Alcotest.(check (list (triple string string string)))
        "both cables of the round, each with the Keeper it wakes"
        [ ("round", "c-ab", "beta"); ("round", "c-ba", "alpha") ]
        (List.sort compare
           (List.map
              (fun step ->
                ( to_string (member "patchId" step)
                , to_string (member "cableId" step)
                , to_string (member "keeperName" step) ))
              (to_list (member "selfRunningLoop" patch))))
  | patches -> Alcotest.failf "expected one patch, got %d" (List.length patches)

let tick_patch ~config_root ~wake =
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "tick.toml")
    (Printf.sprintf
       "[patch]\nname = \"tick\"\ndescription = \"\"\nenabled = true\n\
        operator_authority = false\n\n\
        [[cables]]\nid = \"c-tick\"\nfrom = \"schedule:morning.out.tick\"\n\
        to = \"keeper:lead.in.inbox\"\nwake = \"%s\"\nwhen = \"any\"\n\
        exclude_actor = false\n"
       wake)

let morning_tick ~config ~needs_reply =
  Patchbay_kept_sources.schedule_tick ~config ~now:t0 ~due_at:t0
    ~schedule_id:"morning" ~occurrence_id:"morning-1" ~keeper_name:"lead"
    ~message:"stand-up" ~needs_reply

(* A cable that wakes its Keeper for a tick leaves the row to the scheduler:
   the tick adds no row and no line, and what the scheduler's queueing came
   to becomes the cable's line. *)
let test_a_cable_that_wakes_leaves_the_tick_to_the_scheduler () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  tick_patch ~config_root ~wake:"now";
  match morning_tick ~config ~needs_reply:true with
  | Error refusal ->
      Alcotest.failf "the tick was not decided: %s"
        (Patchbay_kept_sources.schedule_tick_refusal_to_string refusal)
  | Ok (Patchbay_kept_sources.Tick_only _) ->
      Alcotest.fail "a cable that wakes hands the tick to the scheduler"
  | Ok (Patchbay_kept_sources.Scheduler_wakes { wake_at; settle }) -> (
      Alcotest.(check (float 0.)) "the turn may open when the occurrence was due"
        t0 wake_at;
      (match Masc.Keeper_registry_event_queue.snapshot_result ~base_path "lead" with
       | Ok queue ->
           Alcotest.(check int) "the tick added no row" 0
             (Keeper_event_queue.length queue)
       | Error detail ->
           Alcotest.failf "the lead's queue was not read: %s" detail);
      Alcotest.(check int) "and no line before the scheduler queued it" 0
        (List.length (passage_lines ~config));
      settle (Patchbay_passage.Delivered { row_id = Some "morning-1" });
      match passage_lines ~config with
      | [ (line : Patchbay_passage.t) ] -> (
          Alcotest.(check string) "the scheduler's row is the cable's line"
            "c-tick" line.cable_id;
          match line.outcome with
          | Patchbay_passage.Delivered { row_id = Some row_id } ->
              Alcotest.(check string) "and names the row" "morning-1" row_id
          | Patchbay_passage.Delivered { row_id = None }
          | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
          | Patchbay_passage.Not_delivered _ ->
              Alcotest.fail "the line does not say the row was queued")
      | lines ->
          Alcotest.failf "expected one line for the scheduler's row, got %d"
            (List.length lines))

(* A [carry] cable does not wake, so the tick is routed as any other event.
   A due occurrence of a schedule is for one Keeper. While that Keeper's
   queue refuses rows the tick answers [Error], so the scheduler keeps the
   occurrence and hands it over again. Once the queue takes rows the same
   occurrence is delivered, and handing it over again adds no second row.
   The pass the queue refused is a line of the passage record. A schedule
   that names where its result goes is not routed through such a cable. *)
let test_a_tick_the_queue_refuses_stays_with_the_scheduler () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  tick_patch ~config_root ~wake:"carry";
  Alcotest.(check bool) "a reply needs a cable that wakes" true
    (Result.is_error (morning_tick ~config ~needs_reply:true));
  let tick () =
    match morning_tick ~config ~needs_reply:false with
    | Ok (Patchbay_kept_sources.Tick_only { deliver }) -> deliver ()
    | Ok (Patchbay_kept_sources.Scheduler_wakes _) ->
        Alcotest.fail "a carry cable does not hand the tick to the scheduler"
    | Error refusal ->
        Error (Patchbay_kept_sources.schedule_tick_refusal_to_string refusal)
  in
  let queued () =
    match Masc.Keeper_registry_event_queue.snapshot_result ~base_path "lead" with
    | Ok queue -> Keeper_event_queue.length queue
    | Error detail -> Alcotest.failf "the lead's queue was not read: %s" detail
  in
  let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
  (match
     Masc.Keeper_shutdown_intake_fence.begin_shutdown ~base_path
       ~keeper_name:"lead" ~operation_id
   with
   | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
       Alcotest.fail "the lead was already shutting down");
  let while_refusing =
    Fun.protect
      ~finally:(fun () ->
        ignore
          (Masc.Keeper_shutdown_intake_fence.rollback_shutdown ~base_path
             ~keeper_name:"lead" ~operation_id
            : Masc.Keeper_shutdown_intake_fence.rollback_result))
      tick
  in
  Alcotest.(check bool) "a tick the queue refused is not accepted" true
    (Result.is_error while_refusing);
  Alcotest.(check int) "and it left no row" 0 (queued ());
  (match passage_lines ~config with
   | [ (line : Patchbay_passage.t) ] -> (
       Alcotest.(check string) "the refusal is a line on the tick's cable"
         "c-tick" line.cable_id;
       match line.outcome with
       | Patchbay_passage.Refused _ -> ()
       | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _
       | Patchbay_passage.Not_delivered _ ->
           Alcotest.fail "the line does not say the queue refused")
   | lines ->
       Alcotest.failf "expected one line for the refused pass, got %d"
         (List.length lines));
  let has_the_row = Alcotest.(result bool string) in
  Alcotest.check has_the_row "the occurrence handed over again is delivered"
    (Ok true) (tick ());
  Alcotest.check has_the_row "handing it over once more finds its row"
    (Ok true) (tick ());
  Alcotest.(check int) "and the Keeper holds it once" 1 (queued ())

(* A folder in a patch file's place is a patch that was read and refused, so
   the tick passes. A patches folder that cannot be read is not an empty rack:
   any cable may be in it, so the tick answers [Error] and the scheduler keeps
   the occurrence. *)
let test_unread_patches_keep_the_tick_with_the_scheduler () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patches = Filename.concat config_root "patches" in
  mkdir_p (Filename.concat patches "folder.toml");
  Alcotest.(check bool) "a folder in a patch file's place holds nothing back"
    true
    (Result.is_ok (morning_tick ~config ~needs_reply:false));
  cleanup_dir patches;
  write_raw patches "";
  Alcotest.(check bool) "the occurrence stays with the scheduler" true
    (Result.is_error (morning_tick ~config ~needs_reply:false))

(* A source that keeps its row hands the same event over again after a pass
   that did not finish. The member that took it the first time holds a row
   that opens a turn, so it is busy by then, and its standing alone would
   hand the event to the other member. The group hands it to the member that
   has it: one row, in one queue. *)
let test_group_replay stage () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let members = [ "rev-a"; "rev-b" ] in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        (Printf.sprintf
           "[keeper]\nname = \"%s\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n"
           name))
    members;
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "hand-over.toml")
    "[patch]\nname = \"Hand Over\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-review\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      List.iter (register_running ~config) members;
      let event = task_submitted ~event_id:"ev-kept" ~task_id:"task-kept" in
      let route () =
        ignore
          (Patchbay_routing.emit_trigger ~config ~now:t0 event
            : Patchbay_engine.dispatched_effect list)
      in
      let holders () =
        List.filter
          (fun name ->
            match queued_events ~config name with
            | [] -> false
            | _ :: _ -> true)
          members
      in
      route ();
      let first =
        match holders () with
        | [ name ] -> name
        | names ->
            Alcotest.failf "expected one member to hold the row, got %d"
              (List.length names)
      in
      Alcotest.(check bool) "the row it holds makes that member busy" true
        (match Patchbay_group_rosters.keeper_status ~base_path first with
        | Patchbay_engine.Member_busy -> true
        | Patchbay_engine.Member_idle | Patchbay_engine.Member_stopped -> false);
      let other = List.find (fun name -> not (String.equal name first)) members in
      let replay () =
        Patchbay_kept_sources.emit_kept ~config ~now:(t0 +. 86400.) ~happened_at:t0 event
      in
      let ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
      let module Queue = Keeper_event_queue_persistence in
      let module State = Keeper_event_queue_state in
      let state () = ok (Queue.load_state_result ~base_path ~keeper_name:first) in
      let restart () =
        Masc.Keeper_registry.For_testing.clear ();
        register_running ~config other
      in
      let no_second () =
        Alcotest.(check int) "no second member takes the same event" 0
          (List.length (queued_events ~config other))
      in
      (match stage with
       | `Queued -> ()
       | `Unread | `Unread_declaration | `Mismatched_name -> restart ()
       | `Outbox | `Ledger | `Unread_after_ledger ->
         let selection = List.hd (State.pending_selections (state ())) in
         ignore (ok (Queue.terminalize_pending_turn_completed_result ~base_path
           ~keeper_name:first ~applied_at:(t0 +. 3.) ~selection ()));
         restart ();
         Alcotest.(check int) "no pending row after the turn" 0 (List.length (holders ()));
         let outbox = State.transition_outbox (state ()) in
         Alcotest.(check int) "receipt awaits ledger publication" 1 (List.length outbox);
         if stage <> `Outbox then (
           let expected_transition_id = (List.hd outbox).receipt.transition_id in
           ok (Masc.Keeper_reaction_ledger.project_event_queue_transition_outbox_result
             ~base_path ~keeper_name:first ~expected_transition_id);
           Alcotest.(check int) "the ledger now owns the receipt" 0
             (List.length (State.transition_outbox (state ())))));
      (match stage with
       | `Queued | `Outbox | `Ledger -> ()
       | `Unread_declaration | `Mismatched_name ->
         let path = Filename.concat keepers_dir (first ^ ".toml") in
         let contents = In_channel.with_open_bin path In_channel.input_all in
         write_raw path
           (if stage = `Mismatched_name
            then "[keeper]\nname=\"alias-x\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n"
            else "[keeper\n");
         Fun.protect ~finally:(fun () -> write_raw path contents) (fun () ->
           let result = replay () in
           no_second ();
           match result with
           | Error (`Receiver_refused _) -> ()
           | Ok _ | Error (`Server_stopping | `Patches_unread _) ->
             Alcotest.fail "keep the source until the holder's declaration is readable")
       | `Unread | `Unread_after_ledger ->
         write_carry_patch ~config_root ~name:"independent" [task_carry_cable];
         let path = Filename.concat
           (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) first)
           Queue.snapshot_filename in
         let backup = path ^ ".saved" in
         Unix.rename path backup;
         Unix.mkdir path 0o700;
         Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename backup path)
           (fun () ->
             let result = replay () in
             no_second ();
             Alcotest.(check int) "the other cable can deliver" 1
               (List.length (queued_events ~config "gamma"));
             Alcotest.(check bool) "this cable records a refusal" true
               (List.exists (fun (line : Patchbay_passage.t) ->
                    String.equal line.cable_id "c-review" &&
                    match line.outcome with
                    | Patchbay_passage.Refused _ -> true
                    | Delivered _ | Already_held _ | Not_delivered _ -> false)
                  (passage_lines ~config));
             match result with
             | Error (`Receiver_refused _) -> ()
             | _ -> Alcotest.fail "the producer must keep an unread delivery"));
      Alcotest.(check bool) "a readable receipt settles the pass" true
        (Result.is_ok (replay ()));
      no_second ();
      Alcotest.(check (list string)) "the original queue membership is unchanged"
        (match stage with
         | `Outbox | `Ledger | `Unread_after_ledger -> []
         | `Queued | `Unread | `Unread_declaration | `Mismatched_name -> [first])
        (holders ()))

(* A source that writes its cursor must be able to distinguish a
   settled shortage from an incomplete roster. Observe both sides of
   recovery, including a second pass after the cursor moved. *)
let test_group_outbox fault () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups = Filename.concat config_root "groups" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let group = Filename.concat groups "reviewers.toml" in
  let member name = Filename.concat keepers (name ^ ".toml") in
  let write_group () =
    write_raw group "[group]\nname=\"Reviewers\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" in
  let declare name =
    write_raw (member name) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n" name) in
  let port, names = match fault with
    | `Quorum -> "quorum:2", ["rev-a"; "rev-b"]
    | `Member | `Group | `Directory | `Keepers -> "dispatch_one", ["rev-a"] in
  write_group ();
  List.iter declare names;
  write_carry_patch ~config_root ~name:"await-review"
    [ carry_cable ~id:"c-review" ~from:"domain:tasks.out.task_submitted"
        ~to_:("group:reviewers.in." ^ port) ];
  let obstruct path =
    let saved = path ^ ".saved" in
    Unix.rename path saved;
    write_raw path "";
    fun () -> Unix.unlink path; Unix.rename saved path in
  let restore = match fault with
    | `Directory -> obstruct groups
    | `Keepers -> obstruct keepers
    | `Group -> write_raw group "[group\n"; write_group
    | `Member | `Quorum -> write_raw (member "rev-a") "[keeper\n"; fun () -> declare "rev-a" in
  let pending () =
    Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  Fun.protect ~finally:restore (fun () ->
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"await-review" ()) ());
    Alcotest.(check bool) "the Task still owns its submission" true (pending ());
    List.iter (fun name -> Alcotest.(check int) "no partial assignment" 0
      (List.length (queued_events ~config name))) names);
  with_installed_runtime ~config (fun () ->
    Patchbay_kept_sources.recover_sources ~config;
    Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool) "the Task source advanced" false (pending ());
  List.iter (fun name -> Alcotest.(check int) "each member holds one event" 1
    (List.length (queued_events ~config name))) names

(* Losing a producer declaration must not make the sending jack
   disappear, nor make an unread gate a closed gate. *)
let test_indirect_membership stage () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group = Filename.concat (Filename.concat config_root "groups") "builders.toml" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let member = Filename.concat keepers "builder-a.toml" in
  let outsider = Filename.concat keepers "outsider.toml" in
  let restore () =
    write_raw group "[group]\nname=\"Builders\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
    write_raw member
      "[keeper]\nname=\"builder-a\"\ngroup=\"builders\"\ninstructions=\"build\"\n" in
  restore ();
  let from, gate, port = match stage with
    | `Idle -> "domain:tasks.out.task_submitted", "gate=\"group_has_idle:builders\"\n", "watcher"
    | `Group | `Declaration | `Unrelated | `Closed ->
        "group:builders.out.task_submitted",
        (if stage = `Closed then "gate=\"false\"\n" else ""), "lead" in
  let target = "keeper:" ^ port ^ ".in.inbox" in
  write_carry_patch ~config_root ~name:"indirect"
    [carry_cable ~id:"indirect" ~from ~to_:target ^ gate; task_carry_cable];
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let rows name = List.length (queued_events ~config name) in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    register_running ~config "builder-a";
    (match stage with
     | `Group | `Idle -> write_raw group "[group\n"
     | `Declaration | `Closed -> write_raw member "[keeper\n"
     | `Unrelated -> write_raw outsider "[keeper\n");
    let actor = if stage = `Unrelated then "worker-1" else "builder-a" in
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:actor ~task_id:"indirect" ()) ());
    let waits = stage <> `Unrelated && stage <> `Closed in
    Alcotest.(check int) "independent cable delivered" 1 (rows "gamma");
    Alcotest.(check int) "no speculative delivery" 0 (rows port);
    Alcotest.(check bool) "only a possible delivery keeps the source" waits (pending ());
    restore ();
    with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "the source advanced" false (pending ());
    Alcotest.(check int) "independent recipient still holds one" 1 (rows "gamma");
    Alcotest.(check int) "the recovered cable delivered" (if waits then 1 else 0) (rows port))

(* An unread group file does not hide the files in the Keeper directory.
   A Keeper with a declaration outside this group cannot add a seat. *)
let test_group_capacity required () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group = Filename.concat (Filename.concat config_root "groups") "reviewers.toml" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let names = ["rev-a"; "rev-b"] in
  let declare name =
    write_raw (Filename.concat keepers (name ^ ".toml")) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n" name) in
  List.iter declare names;
  write_raw group "[group\n";
  write_carry_patch ~config_root ~name:"capacity"
    [carry_cable ~id:"review" ~from:"domain:tasks.out.task_submitted"
       ~to_:(Printf.sprintf "group:reviewers.in.quorum:%d" required);
     task_carry_cable];
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let check_receipts count =
    Alcotest.(check int) "other cable holds exactly one" 1
      (List.length (queued_events ~config "gamma"));
    List.iter (fun name -> Alcotest.(check int) "group receipt" count
      (List.length (queued_events ~config name))) names in
  with_installed_runtime ~config (fun () ->
    publish_committed_move config
      (submitted_move ~agent_name:"worker-1" ~task_id:"capacity" ()) ());
  let enough = required = 2 in
  Alcotest.(check bool) "hold only a recoverable quorum" enough (pending ());
  check_receipts 0;
  write_raw group "[group]\nname=\"Reviewers\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
  with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool) "recovery released the source" false (pending ());
  check_receipts (if enough then 1 else 0)

(* After reserving the only unread file for the sending group, it cannot
   provide an idle member of another group. An independent unread file can. *)
let test_idle_capacity stage () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group id = Filename.concat (Filename.concat config_root "groups") (id ^ ".toml") in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let file name = Filename.concat keepers (name ^ ".toml") in
  let declare name gid =
    write_raw (file name) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"%s\"\ninstructions=\"work\"\n" name gid) in
  let restore id =
    write_raw (group id) (Printf.sprintf
      "[group]\nname=\"%s\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" id) in
  restore "reviewers";
  restore "builders";
  let source, target, condition = match stage with
    | `Sender | `Other | `Utility ->
        write_raw (file "builder-a") "[keeper\n";
        if stage = `Other then write_raw (file "rev-a") "[keeper\n";
        "group:builders.out.task_submitted", "lead",
        "all(true,not(not(group_has_idle:reviewers)))"
    | `Empty | `Negative | `Absent ->
        write_raw (group "reviewers") "[group\n";
        if stage = `Absent then declare "rev-a" "reviewers";
        "domain:tasks.out.task_submitted", (if stage = `Absent then "nobody" else "lead"),
        (if stage = `Negative then "not(group_has_idle:reviewers)" else "group_has_idle:reviewers")
  in
  let to_ = "keeper:" ^ target ^ ".in.inbox" in
  let gate = Printf.sprintf "gate=\"%s\"\n" condition in
  let path = match stage with
    | `Absent | `Utility ->
        ["[[utilities]]\nid=\"check\"\nkind=\"gate\"\n" ^ gate;
         carry_cable ~id:"enter" ~from:source ~to_:"utility:check.in.trigger";
         carry_cable ~id:"leave" ~from:"utility:check.out.fire" ~to_]
    | `Sender | `Other | `Empty | `Negative ->
        [carry_cable ~id:"send" ~from:source ~to_ ^ gate] in
  write_carry_patch ~config_root ~name:"possible-idle" (path @ [task_carry_cable]);
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let count name = List.length (queued_events ~config name) in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    register_running ~config "rev-a";
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"builder-a" ~task_id:"possible-idle" ()) ());
    Alcotest.(check int) "independent receiver has this submission" 1 (count "gamma");
    Alcotest.(check bool) "a possible receiver can keep the source" (stage = `Other) (pending ());
    Alcotest.(check int) "only the negated empty condition is open"
      (if stage = `Negative then 1 else 0) (count target);
    restore "reviewers";
    declare "builder-a" "builders";
    if stage = `Other then declare "rev-a" "reviewers";
    with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "recovery released the source" false (pending ());
    Alcotest.(check int) "still one delivery" 1 (count "gamma");
    Alcotest.(check int) "an independent recovered member permits delivery"
      (if stage = `Other || stage = `Negative then 1 else 0) (count target))

(* Losing the directory hides a declared receiver, both before and after
   a cable becomes decidable. A retained Task must survive until repair. *)
let test_receiver_directory ~fault path () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let group = Filename.concat (Filename.concat config_root "groups") "builders.toml" in
  write_raw group "[group]\nname=\"Builders\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
  write_raw (Filename.concat keepers "builder-a.toml")
    "[keeper]\nname=\"builder-a\"\ngroup=\"builders\"\ninstructions=\"build\"\n";
  let from = match path with
    | `Group -> "group:builders.out.task_submitted"
    | `Direct | `Gate -> "domain:tasks.out.task_submitted" in
  let gate = if path = `Gate then "gate=\"group_has_idle:builders\"\n" else "" in
  write_carry_patch ~config_root ~name:"missing-directory"
    [carry_cable ~id:"to-lead" ~from ~to_:"keeper:lead.in.inbox" ^ gate];
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let queued () = List.length (queued_events ~config "lead") in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    register_running ~config "builder-a";
    let restore =
      match fault with
      | `Unsearchable ->
          let mode = (Unix.stat keepers).Unix.st_perm in
          Unix.chmod keepers 0o600;
          fun () -> Unix.chmod keepers mode
      | `Missing | `Replaced ->
          let saved = keepers ^ ".saved" in
          Unix.rename keepers saved;
          fun () ->
            if fault = `Replaced then Unix.unlink keepers;
            Unix.rename saved keepers
    in
    Fun.protect ~finally:restore (fun () ->
        (match fault with
         | `Unsearchable ->
             (* Privileged runners can still reach this file. *)
             (match Unix.stat (Filename.concat keepers "lead.toml") with
              | (_ : Unix.stats) -> Alcotest.skip ()
              | exception Unix.Unix_error (Unix.EACCES, _, _) -> ())
         | `Missing -> ()
         | `Replaced -> write_raw keepers "");
        with_installed_runtime ~config (fun () ->
          publish_committed_move config
            (submitted_move ~agent_name:"builder-a" ~task_id:"directory" ()) ());
        Alcotest.(check bool) "the directory cannot prove absence" true (pending ());
        Alcotest.(check int) "no speculative queue" 0 (queued ()));
    with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config;
      Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "source passed after repair" false (pending ());
    Alcotest.(check int) "one recovered event" 1 (queued ()))

(* A declaration can fill an idle condition and a receiving seat in
   its own group. It cannot do both for different groups on one path. *)
let test_joint_capacity kind two_files () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups = Filename.concat config_root "groups" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  List.iter (fun id ->
    write_raw (Filename.concat groups (id ^ ".toml")) (Printf.sprintf
      "[group]\nname=\"%s\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" id))
    ["builders"; "reviewers"];
  let path name = Filename.concat keepers (name ^ ".toml") in
  let declare name group =
    write_raw (path name) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"%s\"\ninstructions=\"work\"\n" name group) in
  write_raw (path "builder-a") "[keeper\n";
  if two_files then write_raw (path "rev-a") "[keeper\n";
  if kind = `Quorum then declare "rev-b" "reviewers";
  let from = "domain:tasks.out.task_submitted" in
  let one = "group:reviewers.in.dispatch_one" in
  let fire to_ gate =
    carry_cable ~id:"review" ~from ~to_ ^ Printf.sprintf "gate=\"%s\"\n" gate in
  let idle = "group_has_idle:builders" in
  let cables, receivers = match kind with
    | `Dispatch -> [fire one idle], ["rev-a"]
    | `Nested ->
        [fire one ("not(all(not(" ^ idle ^ "),true))")], ["rev-a"]
    | `Alternative ->
        (* Either group can open the gate. Only the receiving group
           works when there is just one unread declaration. *)
        [fire one "not(all(not(group_has_idle:builders),not(group_has_idle:reviewers)))"],
        ["builder-a"]
    | `Quorum -> [fire "group:reviewers.in.quorum:2" idle], ["rev-a";"rev-b"]
    | `Reuse -> [fire "group:builders.in.dispatch_one" ("all(" ^ idle ^ "," ^ idle ^ ")")],
                ["builder-a"]
    | `Conflict -> [fire "keeper:lead.in.inbox" ("all(" ^ idle ^ ",not(" ^ idle ^ "))")],
                   ["lead"]
    | `Utility ->
        ["[[utilities]]\nid=\"other\"\nkind=\"gate\"\ngate=\"group_has_idle:reviewers\"\n";
         fire "utility:other.in.trigger" idle;
         carry_cable ~id:"after" ~from:"utility:other.out.fire" ~to_:"keeper:lead.in.inbox"],
        ["lead"]
    | `Inner ->
        ["[[utilities]]\nid=\"first\"\nkind=\"gate\"\ngate=\"group_has_idle:builders\"\n";
         carry_cable ~id:"before" ~from ~to_:"utility:first.in.trigger";
         carry_cable ~id:"after" ~from:"utility:first.out.fire" ~to_:one],
        ["rev-a"] in
  write_carry_patch ~config_root ~name:"joint" (cables @ [task_carry_cable]);
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let count name = List.length (queued_events ~config name) in
  let expected = kind = `Reuse || kind = `Alternative || (kind <> `Conflict && two_files) in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    List.iter (register_running ~config) ["builder-a";"rev-a"];
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"joint" ()) ());
    Alcotest.(check int) "other cable delivered" 1 (count "gamma");
    List.iter (fun name -> Alcotest.(check int) "no premature delivery" 0 (count name)) receivers;
    Alcotest.(check bool) "only jointly satisfiable seats wait" expected (pending ());
    declare "builder-a" (if kind = `Alternative then "reviewers" else "builders");
    if two_files then declare "rev-a" "reviewers";
    with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config;
      Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "source settled after recovery" false (pending ());
    Alcotest.(check int) "other cable still holds one" 1 (count "gamma");
    List.iter (fun name -> Alcotest.(check int) "each receiver holds one or none"
      (if expected then 1 else 0) (count name)) receivers)

let test_one_file_one_seat () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group = Filename.concat (Filename.concat config_root "groups") "reviewers.toml" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw group "[group]\nname=\"Reviewers\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
  let write file name =
    write_raw (Filename.concat keepers (file ^ ".toml"))
      (Printf.sprintf "[keeper]\nname=\"%s\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n" name) in
  write "rev-a" "alias-x";
  write "rev-b" "rev-b";
  let issue ?(gated=false) n =
    let gate = if gated then "gate=\"group_has_idle:reviewers\"\n" else "" in
    write_carry_patch ~config_root ~name:"same-file"
      [carry_cable ~id:"review" ~from:"domain:tasks.out.task_submitted"
        ~to_:(Printf.sprintf "group:reviewers.in.quorum:%d" n) ^ gate];
    Patchbay_kept_sources.emit_kept ~config ~now:t0 ~happened_at:t0
      (task_submitted ~event_id:"same-file" ~task_id:"test") in
  (match issue 3 with
   | Ok [Patchbay_engine.Withheld_quorum_short _] -> ()
   | _ -> Alcotest.fail "two files cannot supply three recipients");
  let retry = function
    | Error (`Receiver_refused _) -> ()
    | _ -> Alcotest.fail "this many recipients can be recovered" in
  Alcotest.(check bool) "an undecided gate cannot supply a missing third seat"
    true (Result.is_ok (issue ~gated:true 3));
  retry (issue ~gated:true 2);
  retry (issue 2);
  write "alias-x" "alias-x";
  retry (issue 3)

(* A queue storage failure keeps the Task outbox row so the next recovery pass
   delivers it once the store is readable again. A single Keeper's shutdown
   fence is a settled refusal that does not stall the outbox for other
   receivers. Each step is read after its block has ended, once the routing
   fiber has run, and the fence is held until the block that routes past it
   has ended. *)
let test_a_queue_storage_failure_keeps_the_task_outbox_row () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_carry_patch ~config_root ~name:"task-retry"
    [ carry_cable ~id:"c-watch" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ];
  let outbox_head () =
    Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs
  in
  let queue_path =
    Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) "watcher")
      "event-queue-v19.json"
  in
  mkdir_p queue_path;
  with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"task-retry" ())
        ());
  Alcotest.(check bool)
    "queue storage error leaves the Task outbox row pending" true
    (Option.is_some (outbox_head ()));
  Alcotest.(check bool)
    "the failed delivery is recorded as Refused" true
    (List.exists
       (fun (line : Patchbay_passage.t) ->
         String.equal line.cable_id "c-watch"
         &&
         match line.outcome with
         | Patchbay_passage.Refused _ -> true
         | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _
         | Patchbay_passage.Not_delivered _ ->
             false)
       (passage_lines ~config));
  cleanup_dir queue_path;
  with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool)
    "recover_sources drains the Task outbox once the queue is readable" true
    (Option.is_none (outbox_head ()));
  Alcotest.(check int)
    "the Keeper receives the retried Task event once" 1
    (List.length (queued_events ~config "watcher"));
  let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
  (match
     Masc.Keeper_shutdown_intake_fence.begin_shutdown ~base_path
       ~keeper_name:"watcher" ~operation_id
   with
  | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
  | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
      Alcotest.fail "watcher was already shutting down");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Masc.Keeper_shutdown_intake_fence.rollback_shutdown ~base_path
           ~keeper_name:"watcher" ~operation_id
          : Masc.Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
      with_installed_runtime ~config (fun () ->
          publish_committed_move config
            (submitted_move ~agent_name:"worker-1" ~task_id:"task-shutdown" ())
            ()));
  Alcotest.(check bool)
    "a Keeper shutdown fence does not stall the Task outbox" true
    (Option.is_none (outbox_head ()));
  Alcotest.(check int)
    "the shutdown-refused event was not queued" 1
    (List.length (queued_events ~config "watcher"))

(* A Fusion deliberation refusal is recorded on the passage record and does not
   hold the Task outbox head, so a later Task row for an unrelated Keeper still
   arrives. Each step is read after its block has ended, once the routing
   fiber has run. *)
let test_a_fusion_refusal_does_not_stall_later_task_rows () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches")
       "fusion-refusal.toml")
    "[patch]\nname = \"Fusion Refusal\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = true\n\n\
     [[cables]]\nid = \"c-fusion\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"fusion:trio.in.deliberate\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-watch\"\nfrom = \"domain:tasks.out.task_created\"\n\
     to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let outbox_head () =
    Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs
  in
  with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"task-fusion-fail" ())
        ());
  Alcotest.(check bool)
    "a Fusion refusal is recorded as Refused on the passage record" true
    (List.exists
       (fun (line : Patchbay_passage.t) ->
         String.equal line.cable_id "c-fusion"
         &&
         match line.outcome with
         | Patchbay_passage.Refused _ -> true
         | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _
         | Patchbay_passage.Not_delivered _ ->
             false)
       (passage_lines ~config));
  Alcotest.(check bool)
    "a Fusion refusal does not leave the Task outbox row stuck at the head"
    true
    (Option.is_none (outbox_head ()));
  with_installed_runtime ~config (fun () ->
      let (_ : string) = create_one config "after fusion refusal" in
      ());
  Alcotest.(check int)
    "a later Task event for an unrelated Keeper still arrives" 1
    (List.length (queued_events ~config "watcher"));
  Alcotest.(check bool)
    "the outbox drains cleanly after the later Task event" true
    (Option.is_none (outbox_head ()))

let () =
  Alcotest.run "Patchbay_runtime"
    [ ( "routing"
      , [ Alcotest.test_case
            "each wake leaves one queue row of its urgency and no schedule"
            `Quick test_emit_trigger_wake_modes
        ; Alcotest.test_case "an event delivered twice is one row" `Quick
            test_an_event_delivered_twice_is_one_row
        ; Alcotest.test_case "a turn_closed event is named by its turn" `Quick
            test_turn_closed_event_is_named_by_its_turn
        ; Alcotest.test_case
            "a turn closed before its first request gets a minted id" `Quick
            test_turn_closed_before_the_first_request_gets_a_minted_id
        ; Alcotest.test_case "a verdict event is named by its verification"
            `Quick test_verdict_event_is_named_by_its_verification
        ; Alcotest.test_case
            "a rejection whose flaws did not shrink rings verdict_stopped"
            `Quick
            test_a_rejection_whose_flaws_did_not_shrink_rings_verdict_stopped
        ; Alcotest.test_case "Board writes ring the Board jacks" `Quick
            test_board_writes_ring_the_board_jacks
        ; Alcotest.test_case "only a steer cable's row steers a running turn"
            `Quick test_only_a_steer_cable_row_steers_a_running_turn
        ; Alcotest.test_case "a move goes to the owner it committed" `Quick
            test_a_move_goes_to_the_owner_it_committed
        ; Alcotest.test_case "every event reads as the Work it is about"
            `Quick test_every_fact_reads_as_work
        ; Alcotest.test_case
            "an installed runtime with no patch writes nothing"
            `Quick test_installed_runtime_without_patches_writes_nothing
        ; Alcotest.test_case "carry: a group broadcast reaches each member"
            `Quick test_carry_group_broadcast_reaches_each_member
        ; Alcotest.test_case "concurrent Eio fibers serialize without deadlock"
            `Quick test_concurrent_emit_trigger_fibers
        ; Alcotest.test_case
            "observe_tool_dispatch drains asynchronously under Eio root switch"
            `Quick test_tool_dispatch_async_under_root_switch
        ; Alcotest.test_case
            "a pass reads the rosters only for an event some port hears"
            `Quick test_a_pass_reads_the_rosters_only_for_an_event_a_port_hears
        ; Alcotest.test_case
            "live task_submitted and verdict producer heard at keeper and group"
            `Quick test_runtime_heard_at_keeper_and_group_jacks
        ; Alcotest.test_case
            "16-hex boot_nonce event_ids and group out.all_idle emission"
            `Quick test_boot_nonce_event_ids_and_group_all_idle
        ; Alcotest.test_case
            "an unread member in a turn holds the idle signal" `Quick
            test_an_unread_member_in_a_turn_holds_the_idle_signal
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
        ; Alcotest.test_case "a batch announces each Goal trimmed" `Quick
            test_a_batch_announces_each_goal_trimmed
        ] )
    ; ( "task moves"
      , [ Alcotest.test_case
            "a goal filter hears the moves of its Goal's Tasks" `Quick
            test_a_goal_filter_hears_the_moves_of_its_goals_tasks
        ] )
    ; ( "check runs"
      , [ Alcotest.test_case
            "a check's end rings its group and the Keeper that ran it" `Quick
            test_a_check_end_rings_its_group_and_its_keeper
        ] )
    ; ( "approvals"
      , [ Alcotest.test_case "an approval's moments reach the cables" `Quick
            test_an_approvals_moments_reach_the_cables
        ] )
    ; ( "observers"
      , [ Alcotest.test_case "a pass that fires announces the patchbay" `Quick
            test_a_pass_that_fires_announces_the_patchbay
        ] )
    ; ( "passage record"
      , [ Alcotest.test_case "a delivery is a line of the passage record"
            `Quick test_a_delivery_is_a_line_of_the_passage_record
        ; Alcotest.test_case "a cable's newest lines come first" `Quick
            test_a_cables_newest_lines_come_first
        ; Alcotest.test_case
            "a reused cable id keeps passage lines and waiting apart by ends"
            `Quick test_reused_cable_id_keeps_passage_lines_apart_by_ends
        ; Alcotest.test_case
            "a cable's half hours are those of the last day" `Quick
            test_a_cables_half_hours_are_those_of_the_last_day
        ; Alcotest.test_case "a cable names the running turn that took its row"
            `Quick test_a_cable_names_the_running_turn_that_took_its_row
        ; Alcotest.test_case "an unread declaration is not an empty group"
            `Quick test_an_unread_declaration_is_not_an_empty_group
        ] )
    ; ( "fusion"
      , [ Alcotest.test_case "a cable runs one deliberation for one event"
            `Quick test_a_cable_runs_one_deliberation_for_one_event
        ; Alcotest.test_case
            "a deliberation of a check run's end reads the run" `Quick
            test_a_deliberation_of_a_check_end_reads_its_run
        ; Alcotest.test_case
            "a deliberation's end tells the Keeper its outcome" `Quick
            test_a_deliberation_end_tells_the_keeper_its_outcome
        ] )
    ; ( "self-running loops"
      , [ Alcotest.test_case "a stored loop is named on its patch" `Quick
            test_a_stored_loop_is_named_on_its_patch
        ] )
    ; ( "kept rows"
      , [ Alcotest.test_case
            "a cable that wakes leaves the tick to the scheduler" `Quick
            test_a_cable_that_wakes_leaves_the_tick_to_the_scheduler
        ; Alcotest.test_case
            "a tick the queue refuses stays with the scheduler" `Quick
            test_a_tick_the_queue_refuses_stays_with_the_scheduler
        ; Alcotest.test_case
            "unread patches keep the tick with the scheduler" `Quick
            test_unread_patches_keep_the_tick_with_the_scheduler
        ; Alcotest.test_case
            "an event routed again reaches the member that took it" `Quick
            (test_group_replay `Queued)
        ; Alcotest.test_case "an unpublished receipt holds the group member after restart"
            `Quick (test_group_replay `Outbox)
        ; Alcotest.test_case "a published receipt holds the member across a day boundary"
            `Quick (test_group_replay `Ledger)
        ; Alcotest.test_case "an unread declaration cannot redirect a retry to another member"
            `Quick (test_group_replay `Unread_declaration)
        ; Alcotest.test_case "the file identity still holds the receipt after a name mismatch"
            `Quick (test_group_replay `Mismatched_name)
        ; Alcotest.test_case "a missing member reading keeps the submission"
            `Quick (test_group_outbox `Member)
        ; Alcotest.test_case "a possible quorum keeps the submission"
            `Quick (test_group_outbox `Quorum)
        ; Alcotest.test_case "an unread group keeps the submission"
            `Quick (test_group_outbox `Group)
        ; Alcotest.test_case "an unread groups directory keeps the submission"
            `Quick (test_group_outbox `Directory)
        ; Alcotest.test_case "an unavailable Keeper directory keeps the submission"
            `Quick (test_group_outbox `Keepers)
        ; Alcotest.test_case "a group file read failure at the sending jack"
            `Quick (test_indirect_membership `Group)
        ; Alcotest.test_case "a declaration read failure at the sending jack"
            `Quick (test_indirect_membership `Declaration)
        ; Alcotest.test_case "a closed gate rules out an uncertain source"
            `Quick (test_indirect_membership `Closed)
        ; Alcotest.test_case "a broken declaration for someone else cannot stop the source"
            `Quick (test_indirect_membership `Unrelated)
        ; Alcotest.test_case "an unread group gate keeps the submission"
            `Quick (test_indirect_membership `Idle)
        ; Alcotest.test_case "a broken group cannot acquire a third member"
            `Quick (test_group_capacity 3)
        ; Alcotest.test_case "its two known declarations can still form a quorum"
            `Quick (test_group_capacity 2)
        ; Alcotest.test_case "a sender cannot supply an idle Keeper in another group"
            `Quick (test_idle_capacity `Sender)
        ; Alcotest.test_case "the same source reservation reaches utility gates"
            `Quick (test_idle_capacity `Utility)
        ; Alcotest.test_case "an independent unread declaration leaves the gate possible"
            `Quick (test_idle_capacity `Other)
        ; Alcotest.test_case "the unread group has no possible idle member"
            `Quick (test_idle_capacity `Empty)
        ; Alcotest.test_case "the negation of an empty idle test is open"
            `Quick (test_idle_capacity `Negative)
        ; Alcotest.test_case "a missing direct receiver cannot hold a utility gate"
            `Quick (test_idle_capacity `Absent)
        ; Alcotest.test_case "Direct receiver with a missing Keeper directory"
            `Quick (test_receiver_directory ~fault:`Missing `Direct)
        ; Alcotest.test_case "Gate receiver with a missing Keeper directory"
            `Quick (test_receiver_directory ~fault:`Missing `Gate)
        ; Alcotest.test_case "Group receiver with a missing Keeper directory"
            `Quick (test_receiver_directory ~fault:`Missing `Group)
        ; Alcotest.test_case "Direct receiver with a blocked Keeper directory"
            `Quick (test_receiver_directory ~fault:`Replaced `Direct)
        ; Alcotest.test_case "Gate receiver with a blocked Keeper directory"
            `Quick (test_receiver_directory ~fault:`Replaced `Gate)
        ; Alcotest.test_case "Group receiver with a blocked Keeper directory"
            `Quick (test_receiver_directory ~fault:`Replaced `Group)
        ; Alcotest.test_case "Direct receiver behind an unsearchable Keeper directory"
            `Quick (test_receiver_directory ~fault:`Unsearchable `Direct)
        ; Alcotest.test_case "idle gate and dispatch with one unread file"
            `Quick (test_joint_capacity `Dispatch false)
        ; Alcotest.test_case "idle gate and dispatch with two unread files"
            `Quick (test_joint_capacity `Dispatch true)
        ; Alcotest.test_case "idle gate and quorum with one unread file"
            `Quick (test_joint_capacity `Quorum false)
        ; Alcotest.test_case "idle gate and quorum with two unread files"
            `Quick (test_joint_capacity `Quorum true)
        ; Alcotest.test_case "cable and utility idle conditions with one unread file"
            `Quick (test_joint_capacity `Utility false)
        ; Alcotest.test_case "cable and utility idle conditions with two unread files"
            `Quick (test_joint_capacity `Utility true)
        ; Alcotest.test_case "an unread utility and its group output with one unread file"
            `Quick (test_joint_capacity `Inner false)
        ; Alcotest.test_case "an unread utility and its group output with two unread files"
            `Quick (test_joint_capacity `Inner true)
        ; Alcotest.test_case "opposite idle conditions with two unread files"
            `Quick (test_joint_capacity `Conflict true)
        ; Alcotest.test_case "same group idle and receiving seat with one unread file"
            `Quick (test_joint_capacity `Reuse false)
        ; Alcotest.test_case "an equivalent nested idle test cannot double count"
            `Quick (test_joint_capacity `Nested false)
        ; Alcotest.test_case "two files can satisfy the nested test"
            `Quick (test_joint_capacity `Nested true)
        ; Alcotest.test_case "a feasible alternative keeps the original event"
            `Quick (test_joint_capacity `Alternative false)
        ; Alcotest.test_case "a file with two names can only recover one seat"
            `Quick test_one_file_one_seat
        ; Alcotest.test_case "an unread queue cannot redirect a retry to another member"
            `Quick (test_group_replay `Unread)
        ; Alcotest.test_case "an unread queue cannot redirect an already projected event"
            `Quick (test_group_replay `Unread_after_ledger)
        ; Alcotest.test_case
            "a queue storage failure keeps the Task outbox row until recovered"
            `Quick test_a_queue_storage_failure_keeps_the_task_outbox_row
        ; Alcotest.test_case
            "Korean operator summaries render in waiting inventory without altering prompts"
            `Quick test_operator_summary_and_waiting_inventory_ko
        ; Alcotest.test_case
            "a Fusion refusal does not stall later Task rows for other Keepers"
            `Quick test_a_fusion_refusal_does_not_stall_later_task_rows
        ] )
    ]
