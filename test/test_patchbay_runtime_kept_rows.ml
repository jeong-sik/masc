open Test_patchbay_runtime_fixture

module Patchbay_event_words = Masc.Patchbay_event_words

module Patchbay_keeper_delivery = Masc.Patchbay_keeper_delivery

module Patchbay_kept_sources = Masc.Patchbay_kept_sources

module S = Patchbay_signal
module FC = Patchbay_first_class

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
      let planned =
        match (Patchbay_routing.read_patches ~config_root ()).enabled with
        | [ doc ] -> Patchbay_toml.revision doc |> Agent_core_sha256.to_hex
        | _ -> Alcotest.fail "expected the scheduled patch"
      in
      tick_patch ~config_root ~wake:"carry";
      settle (Patchbay_passage.Delivered { row_id = Some "morning-1" });
      match passage_lines ~config with
      | [ (line : Patchbay_passage.t) ] -> (
          Alcotest.(check string) "the scheduler's row is the cable's line"
            "c-tick" line.cable_id;
          Alcotest.(check (option string)) "the pending tick kept the pre-edit revision"
            (Some planned) (Option.map Agent_core_sha256.to_hex line.patch_revision);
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
      Keeper_event_queue_persistence.snapshot_filename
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


let test_recovered_submissions_resolve_their_own_handoffs
    ?(ledger_unavailable = true) ~missed_verdict () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_carry_patch ~config_root ~name:"handoff"
    [ carry_cable ~id:"submitted" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:reviewer.in.inbox"
    ; carry_cable ~id:"claimed" ~from:"domain:tasks.out.task_claimed"
        ~to_:"keeper:watcher.in.inbox"
    ];
  let queue_path =
    Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) "reviewer")
      Keeper_event_queue_persistence.snapshot_filename
  in
  let producer = "builder-a" in
  let handoff reference : Masc_domain.task_handoff_context =
    { summary = "Recorded evidence\xFF"; evidence_refs = [ reference ]; reason = None
    ; next_step = None; failure_mode = None; updated_at = None; updated_by = Some producer
    }
  in
  let task_id = create_one config "Publish a corrected report" in
  let unrelated = create_one config "Another report" in
  let first_ref = "note:first source" in
  let final_ref = "note:audited source" in
  with_installed_runtime ~config (fun () ->
      task_moved (Workspace_task.claim_task_r config ~agent_name:producer ~task_id
                    ~auto_start:true ()));
  let ledger = Dated_jsonl.Store.dir (Workspace.task_ledger config) in
  let saved_ledger = ledger ^ ".fixture" in
  if ledger_unavailable then (
    Unix.rename ledger saved_ledger;
    write_raw ledger "temporarily unavailable");
  mkdir_p queue_path;
  let first, final =
    with_installed_runtime ~config (fun () ->
        let first =
          resubmit config ~producer ~task_id ~handoff_context:(handoff first_ref)
        in
        let final =
          resubmit config ~producer ~task_id ~reason:"Rechecked source\xFF"
            ~handoff_context:(handoff final_ref)
        in
        let stale_decision =
          Workspace_task.commit_verdict_r config ~task_id ~verification_id:first
            ~verdict:Masc_domain.Verdict_approved
            ~authority:(Masc_domain.System_llm_agent { agent_run_id = "stale-judge" }) ()
        in
        (match stale_decision with
         | Error (Masc_domain.Task (Masc_domain.Task_error.VerificationSuperseded
                    { requested; current; _ })) ->
             Alcotest.(check (pair string string)) "the old verdict was superseded"
               (first, final) (requested, current)
         | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
         | Ok _ -> Alcotest.fail "a superseded submission was approved");
        first, final)
  in
  let decide () =
    with_installed_runtime ~config (fun () ->
      Workspace_task.commit_verdict_r config ~task_id ~verification_id:final
        ~verdict:Masc_domain.Verdict_approved ~notes:"Reviewed evidence\xFF"
        ~authority:(Masc_domain.System_llm_agent { agent_run_id = "judge-9" }) ()
      |> function
      | Ok _ -> ()
      | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error))
  in
  if missed_verdict then decide ();
  if ledger_unavailable then (
    let queued_before = List.length (queued_events ~config "watcher") in
    with_installed_runtime ~config (fun () ->
        task_moved (Workspace_task.claim_task_r config ~agent_name:"coordinator"
                      ~task_id:unrelated ~auto_start:false ()));
    Alcotest.(check int) "an unrelated Task is delivered while history is unavailable"
      (queued_before + 1) (List.length (queued_events ~config "watcher")));
  Alcotest.(check bool) "submissions use distinct identities" true
    (not (String.equal first final));
  let pending () =
    Patchbay_task_input.head (Workspace.read_backlog config).Masc_domain.patchbay_task_inputs
  in
  (match pending () with
   | Some row ->
       Alcotest.(check (option string)) "the committed source still names the original submission"
         (Some first) row.input.submission_verification_id
   | None -> Alcotest.fail "the unavailable ledger should leave the submission pending");
  let projected =
    (Workspace.read_backlog config).Masc_domain.patchbay_task_inputs
    |> Patchbay_task_input.public_to_yojson
  in
  let public_rows = match projected with
    | Some json -> json |> member "pending" |> to_list
    | None -> Alcotest.fail "the pending submissions should have a public projection"
  in
  Alcotest.(check bool) "the public queue projection omits private history rows" true
    (List.for_all (fun row -> row |> member "input" |> member "verification_history" = `Null)
       public_rows);
  if ledger_unavailable then (
    Unix.unlink ledger;
    Unix.rename saved_ledger ledger);
  if not missed_verdict then decide ();
  with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool) "queue refusal after history repair keeps the submission pending"
    true (Option.is_some (pending ()));
  cleanup_dir queue_path;
  with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool) "recovery settled the source rows" true (Option.is_none (pending ()));
  let delivery_ids =
    List.filter_map
      (fun (line : Patchbay_passage.t) ->
        match line.outcome with
        | Patchbay_passage.Delivered _ when String.equal line.cable_id "submitted" ->
            Some (line.envelope.event_id, S.verification_id line.envelope)
        | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
        | Patchbay_passage.Not_delivered _ -> None)
      (passage_lines ~config)
  in
  let queued = queued_events ~config "reviewer" in
  Alcotest.(check (list (option string))) "one delivery per exact submission"
    [ Some first; Some final ] (List.map snd delivery_ids);
  Alcotest.(check int) "both events survived reopening the receiver queue" 2 (List.length queued);
  List.iter
    (fun (event_id, _, sentence) ->
      match List.assoc_opt event_id delivery_ids with
      | Some (Some id) ->
          Alcotest.(check bool) "the Keeper can read the delivered verification ID" true
            (String_util.contains_substring sentence id)
      | Some None | None -> Alcotest.failf "unknown submission event %s" event_id)
    queued;
  let changes = exact_verification_history ~config in
  let replaced = verification_summary ~config ~task_id ~expected:"superseded" ~matched:1 first in
  Alcotest.(check string) "a delayed reader can find the replacement" final
    (replaced |> member "superseded_by_verification_id" |> to_string);
  Alcotest.(check bool) "the old version never borrows the new decision" true
    (member "decided_at" replaced = `Null && member "authority_actor" replaced = `Null);
  let latest = verification_summary ~config ~task_id ~expected:"approved" ~matched:2 final in
  Alcotest.(check string) "the approved replacement names the version it replaced" first
    (latest |> member "supersedes_verification_id" |> to_string);
  let unknown =
    verification_summary ~config ~task_id:unrelated ~expected:"not_observed" ~matched:0 final
  in
  Alcotest.(check bool) "the wrong Task learns no related verification" true
    (member "supersedes_verification_id" unknown = `Null && member "decided_at" unknown = `Null);
  let check_handoff expected row =
    let handoff = row |> member "handoff_context" in
    Alcotest.(check string) "the handoff summary is valid UTF-8"
      "Recorded evidence\xEF\xBF\xBD" (handoff |> member "summary" |> to_string);
    let refs = handoff |> member "evidence_refs" |> to_list in
    Alcotest.(check (list string)) "the evidence references are from the requested submission"
      [ expected ] (List.map to_string refs)
  in
  (match changes ~task_id first with
   | [ submission ] -> check_handoff first_ref submission
   | _ -> Alcotest.fail "the earlier submission should have no verdict or later context");
  (match changes ~task_id final with
   | [ verdict; submission ] ->
       Alcotest.(check string) "the verdict approved the corrected submission" "approved"
         (verdict |> member "verdict" |> to_string);
       Alcotest.(check string) "the replacement records its predecessor" first
         (submission |> member "supersedes_verification_id" |> to_string);
       Alcotest.(check bool) "a replaced pending submission was never rejected" true
         (member "follows_rejected_verification_id" submission = `Null);
       Alcotest.(check string) "the verdict notes are valid UTF-8"
         "Reviewed evidence\xEF\xBF\xBD" (verdict |> member "notes" |> to_string);
       Alcotest.(check string) "the submission reason is valid UTF-8"
         "Rechecked source\xEF\xBF\xBD" (submission |> member "reason" |> to_string);
       check_handoff final_ref submission
   | _ -> Alcotest.fail "expected the corrected submission and its verdict");
  Alcotest.(check bool) "another Task cannot match this verification" true
    (changes ~task_id:unrelated final = []);
  Alcotest.(check bool) "a malformed ID never falls back to unfiltered history" false
    (Tool_result.is_success (query_verification_history ~config ~task_id (`Int 1)))

type delivery_timing = Ready_queue | Blocked_queue

let test_rejection_resubmission_wakes_keep_their_own_evidence timing () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_raw (Filename.concat config_root "patches/review.toml")
    {|[patch]
name = "Review incoming submissions"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "submitted"
from = "domain:tasks.out.task_submitted"
to = "keeper:reviewer.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
|};
  let producer = "builder-a" in
  let module Replay = Test_patchbay_runtime_restart in
  let reason = "Find a first-party source" in
  let queue_path =
    Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) "reviewer")
      Keeper_event_queue_persistence.snapshot_filename
  in
  (match timing with Ready_queue -> () | Blocked_queue -> mkdir_p queue_path);
  let report n rejections =
    let task_id = create_one config (Printf.sprintf "Update source-backed report %d" n) in
    List.init (rejections + 1) (fun revision ->
      let evidence = Printf.sprintf "note:report-%d-source-%d" n revision in
      let handoff_context : Masc_domain.task_handoff_context =
        { summary = evidence; evidence_refs = [evidence]; reason = None; next_step = None
        ; failure_mode = None; updated_at = None; updated_by = Some producer }
      in
      let verification = with_installed_runtime ~config (fun () ->
        if revision = 0 then submit_for_review ~handoff_context config ~producer ~task_id
        else resubmit config ~producer ~task_id ~handoff_context) in
      (match timing with
       | Ready_queue ->
           Alcotest.(check bool) "each submission arrives before its verdict" true
             (List.exists (fun (d : Replay.delivery) ->
                  String.equal task_id d.task_id && String.equal verification d.verification)
                (Replay.deliveries ~config));
           let seen =
             verification_summary ~config ~task_id ~expected:"submission_only" ~matched:1 verification
           in
           Alcotest.(check bool) "an early wake has no recorded verdict yet" true
             (member "decided_at" seen = `Null && member "authority_actor" seen = `Null)
       | Blocked_queue -> ());
      let rejected = revision < rejections in
      let verdict = if rejected then Masc_domain.Verdict_rejected { reason; flaws = None }
                    else Masc_domain.Verdict_approved in
      with_installed_runtime ~config (fun () -> decide_task config ~task_id ~verification_id:verification ~verdict);
      task_id, verification, rejected, evidence)
  in
  (* Two approvals on first submission, one after a rejection, one after two.
     The workspace mints every verification through the production transition. *)
  let expected = List.mapi report [0; 1; 0; 2] |> List.concat in
  let committed = List.map (fun (task_id, id, _, _) -> task_id, id) expected in
  let delivered () =
    List.map (fun (d : Replay.delivery) -> d.task_id, d.verification) (Replay.deliveries ~config)
  in
  (match timing with
   | Ready_queue ->
       Alcotest.(check (list (pair string string))) "all revisions delivered before any recovery"
         committed (delivered ());
       Alcotest.(check (list string)) "every immediate wake reached the reviewer"
         (List.map (fun _ -> "immediate") expected)
         (List.map (fun (_, urgency, _) -> urgency) (queued_events ~config "reviewer"))
   | Blocked_queue ->
       Alcotest.(check int) "no successful delivery while blocked" 0 (List.length (delivered ()));
       let pending = Patchbay_task_input.pending
         (Replay.strict_backlog config).Masc_domain.patchbay_task_inputs in
       let held = List.filter_map (fun (row : Patchbay_task_input.committed) ->
         Option.map (fun id -> row.input.task_id, id) row.input.submission_verification_id) pending in
       Alcotest.(check (list (pair string string))) "blocked outbox retains every exact submission"
         committed held;
       cleanup_dir queue_path);
  Replay.restart ~base_path Restore;
  Alcotest.(check (list (pair string string))) "one recovered wake per committed submission"
    committed (delivered ());
  let effects () =
    (Replay.strict_backlog config).tasks
    |> List.filter_map (fun (task : Masc_domain.task) ->
           if task.created_by = Some Replay.keeper_name then Some task.title else None)
    |> List.sort String.compare
  in
  Alcotest.(check (list string)) "delivery alone makes no follow-up Task" [] (effects ());
  Replay.restart ~base_path Consume;
  Replay.restart ~base_path Reopen;
  Alcotest.(check (list (pair string string))) "restarting after ACK never re-delivers"
    committed (delivered ());
  let unanswered = Hashtbl.create 4 in
  let bytes row = String.length (Yojson.Safe.to_string row) in
  let check_history (task_id, id, rejected, evidence) =
    let expected = if rejected then "rejected" else "approved" in
    let both = verification_page ~config ~task_id id in
    let compact = verification_page ~limit:0 ~config ~task_id id in
    let summary = check_verification_summary ~task_id ~expected ~matched:2 id compact in
    let first = verification_page ~limit:1 ~config ~task_id id in
    Alcotest.(check string) "the same verdict is available on a one-row read" expected
      (first |> member "changes" |> index 0 |> member "verdict" |> to_string);
    Printf.printf "verification read bytes: %s summary=%d verdict=%d both=%d\n%!"
      expected (bytes compact) (bytes first) (bytes both);
    match both |> member "changes" |> to_list with
    | [verdict; submission] ->
        Alcotest.(check (pair string string)) "the wake's verification has its own verdict"
          (id, expected)
          (verdict |> member "verification_id" |> to_string,
           verdict |> member "verdict" |> to_string);
        Alcotest.(check (list string)) "the wake's submission has its own evidence"
          [evidence]
          (submission |> member "handoff_context" |> member "evidence_refs" |> to_list
           |> List.map to_string);
        let previous = member "follows_rejected_verification_id" submission |> to_string_option in
        Alcotest.(check (option string)) "compact read follows the same rejection" previous
          (member "follows_rejected_verification_id" summary |> to_string_option);
        let stored source key = source |> member key |> to_string in
        Alcotest.(check (triple string string string)) "both times and the judge survive restart"
          (stored submission "ts", stored verdict "ts", stored verdict "authority_actor")
          (stored summary "submitted_at", stored summary "decided_at", stored summary "authority_actor");
        Alcotest.(check bool) "the short read excludes evidence and review bodies" true
          (List.for_all (fun field -> member field summary = `Null)
             ["notes"; "reason"; "handoff_context"; "evidence_reads"]);
        Alcotest.(check (option string)) "the correction names its own immediate predecessor"
          (Hashtbl.find_opt unanswered task_id) previous;
        Alcotest.(check bool) "a decided request was not superseded" true
          (member "supersedes_verification_id" submission = `Null);
        Option.iter (fun rejected_id ->
          let old =
            verification_summary ~config ~task_id ~expected:"rejected" ~matched:2 rejected_id
          in
          Alcotest.(check string) "the rejection leads to the immediate correction" id
            (old |> member "followed_by_verification_id" |> to_string);
          match exact_verification_history ~config ~task_id rejected_id with
          | [earlier; _] ->
            Alcotest.(check (pair string string)) "follow the link back to the exact review"
              ("rejected", reason)
              (earlier |> member "verdict" |> to_string, earlier |> member "reason" |> to_string)
          | _ -> Alcotest.fail "the linked rejected submission could not be read") previous;
        if rejected then Hashtbl.replace unanswered task_id id;
        Replay.effect_title ~verification:id ~evidence
    | _ -> Alcotest.fail "expected the exact submission and its verdict"
  in
  let expected_effects = List.map check_history expected |> List.sort String.compare in
  Alcotest.(check (list string)) "one durable effect for each revision after restart"
    expected_effects (effects ())

let test_history_deferral_reads_frozen_links_on_the_next_task () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let module Input = Patchbay_task_input in
  let create_input task_id goal_ids : Input.intent =
    { task_id; goal_ids; event_id = "submitted-" ^ task_id; observed_at = t0
    ; work = Submitted; revision_digest = "digest"; actor = Some "builder-a"
    ; owner = Some "builder-a"; submission_verification_id = None
    ; verification_history = None; canonical_details = None; causes = []; turn_ref = None
    }
  in
  let backlog = Workspace.read_backlog config in
  let rows, _ =
    List.fold_left
      (fun (rows, sequence) input ->
        let rows, _ = Input.record ~sequence input rows in
        rows, sequence + 1)
      (Input.empty, backlog.version + 1)
      [ create_input "task-held" (Known []); create_input "task-other" (Known [])
      ; create_input "task-frozen" Awaiting_index ]
  in
  Workspace_backlog.write_backlog config { backlog with patchbay_task_inputs = rows };
  let prepare (row : Input.committed) =
    if String.equal row.input.task_id "task-held" then Error "history unavailable" else Ok ()
  in
  let accepted = ref [] in
  let accept (row : Input.committed) =
    accepted := (row.input.task_id, row.input.goal_ids) :: !accepted;
    if String.equal row.input.task_id "task-other" then (
      let backlog = Workspace.read_backlog config in
      let patchbay_task_inputs =
        Input.resolve_links backlog.patchbay_task_inputs ~task_id:"task-frozen" ~goal_ids:["goal-1"]
      in
      Workspace_backlog.write_backlog config { backlog with patchbay_task_inputs });
    Ok ()
  in
  Alcotest.(check (result unit string)) "only the affected Task is deferred"
    (Error "history unavailable")
    (Workspace_patchbay_task_outbox.drain ~prepare config ~accept);
  Alcotest.(check bool) "delivery sees the links that changed during the earlier acceptance" true
    (List.rev !accepted =
     [ "task-other", Input.Known []; "task-frozen", Input.Known ["goal-1"] ]);
  let retained = Input.pending (Workspace.read_backlog config).patchbay_task_inputs in
  Alcotest.(check (list string)) "only the unresolved Task remains"
    ["task-held"] (List.map (fun (row : Input.committed) -> row.input.task_id) retained)

let test_owned_patch_keeps_verification_wakes_with_its_owner () =
  let module F = Masc_test_rbac_fixture in
  let module Replay = Test_patchbay_runtime_restart in
  with_workspace @@ fun ~base_path ~config_root ~config ->
  F.with_fixture ~base_path @@ fun fx ->
  F.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"reviewer-id"
    ~engine_name:"reviewer";
  F.create_person_keeper fx ~owner:fx.admin_user_id ~keeper_id:"auditor-id"
    ~engine_name:"auditor";
  write_raw (Filename.concat config_root "patches/owned-review.toml")
    (Printf.sprintf {|[patch]
name = "Owned review"
description = ""
enabled = true
owner = %S

[[cables]]
id = "submitted"
from = "domain:tasks.out.task_submitted"
to = "keeper:reviewer.in.inbox"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "other-owner"
from = "domain:tasks.out.task_submitted"
to = "keeper:auditor.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
|} (Authz_types.User_id.to_string fx.worker_user_id));
  let producer = "reviewer" in
  let task_id = create_one config "Verify owned submission delivery" in
  let check_rows expected =
    let delivered = Replay.deliveries ~config in
    Alcotest.(check (list string)) "the owner's cable carries each exact verification"
      expected (List.map (fun (d : Replay.delivery) -> d.verification) delivered);
    Alcotest.(check (list (pair string string))) "the owner receives each immediate wake"
      (List.map (fun (d : Replay.delivery) -> d.event_id, "immediate") delivered)
      (List.map (fun (id, urgency, _) -> id, urgency) (queued_events ~config producer));
    Alcotest.(check int) "the other owner receives no queued event" 0
      (List.length (queued_events ~config "auditor"));
    let withheld =
      List.filter_map (fun (line : Patchbay_passage.t) ->
        match line.cable_id, line.outcome with
        | "other-owner", Patchbay_passage.Not_delivered Owner_mismatch ->
            S.verification_id line.envelope
        | _ -> None) (passage_lines ~config)
    in
    Alcotest.(check (list string)) "the other cable was withheld for owner mismatch"
      expected withheld
  in
  let first = with_installed_runtime ~config (fun () ->
    submit_for_review config ~producer ~task_id) in
  check_rows [first];
  with_installed_runtime ~config (fun () ->
    decide_task config ~task_id ~verification_id:first
      ~verdict:(Masc_domain.Verdict_rejected { reason = "Correct the report"; flaws = None }));
  let corrected = with_installed_runtime ~config (fun () ->
    resubmit config ~producer ~task_id) in
  Alcotest.(check bool) "the corrected submission has a new verification" true
    (not (String.equal first corrected));
  check_rows [first; corrected]

let suites =
  [ ( "kept rows"
    , [ Alcotest.test_case
            "a cable that wakes leaves the tick to the scheduler" `Quick
            test_a_cable_that_wakes_leaves_the_tick_to_the_scheduler
      ; Alcotest.test_case
            "a tick the queue refuses stays with the scheduler" `Quick
            test_a_tick_the_queue_refuses_stays_with_the_scheduler
      ; Alcotest.test_case
            "unread patches keep the tick with the scheduler" `Quick
            test_unread_patches_keep_the_tick_with_the_scheduler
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
            "recovered submissions and verdict resolve their own handoffs"
            `Quick (test_recovered_submissions_resolve_their_own_handoffs ~missed_verdict:true)
      ; Alcotest.test_case
            "a verdict stays newer than its recovered submission"
            `Quick (test_recovered_submissions_resolve_their_own_handoffs ~missed_verdict:false)
      ; Alcotest.test_case
            "replay after the ledger append reuses normalized verification history"
            `Quick (test_recovered_submissions_resolve_their_own_handoffs
                      ~ledger_unavailable:false ~missed_verdict:true)
      ; Alcotest.test_case
            "immediate submissions reach the reviewer before the verdict and survive a restart"
            `Quick (test_rejection_resubmission_wakes_keep_their_own_evidence Ready_queue)
      ; Alcotest.test_case
            "a cold recovery of blocked submissions produces one action per verification"
            `Quick (test_rejection_resubmission_wakes_keep_their_own_evidence Blocked_queue)
      ; Alcotest.test_case
            "initial and corrected verification wakes stay with the patch owner"
            `Quick test_owned_patch_keeps_verification_wakes_with_its_owner
      ; Alcotest.test_case
            "history deferral reads frozen links before routing the next Task"
            `Quick test_history_deferral_reads_frozen_links_on_the_next_task
      ; Alcotest.test_case
            "Korean operator summaries render in waiting inventory without altering prompts"
            `Quick test_operator_summary_and_waiting_inventory_ko
      ] )
  ]
