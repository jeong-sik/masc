open Test_verification_fixture

module V = Masc.Verification

module VS = Workspace_verification_store
module W = Workspace_core

module CA = Masc.Completion_authority_agent

(* Completion publication uses the same replayed durable registry as server
   bootstrap. The process-global default is deliberately volatile. *)
let verification_registry_path =
  let directory = Filename.temp_dir "verification-review-registry-" "" in
  at_exit (fun () -> Fs_compat.clear_fs (); Fs_compat.remove_tree directory);
  let path = Filename.concat directory Masc.Verification_run_registry.storage_filename in
  (match Masc.Verification_run_registry.install_global
      (Masc.Verification_run_registry.replay path) with
   | Ok () -> ()
   | Error Already_installed -> Alcotest.fail "verification fixture registry already installed");
  path

let check_durable_approved_run verification_id =
  let module R = Masc.Verification_run_registry in
  let require_run registry = match R.get registry ~verification_id with
    | Some run -> run
    | None -> Alcotest.fail "confirmed review is absent from the registry" in
  let current = require_run (R.global ()) in
  let restored = require_run (R.replay verification_registry_path) in
  Alcotest.(check string) "confirmed review survives an independent history replay"
    (Yojson.Safe.to_string (R.run_to_yojson current))
    (Yojson.Safe.to_string (R.run_to_yojson restored));
  match restored.status with
  | R.Completed {outcome=R.Approved _; _} -> ()
  | R.Running -> Alcotest.fail "replayed review is still running"
  | R.Completed {outcome; _} -> Alcotest.fail (R.outcome_label outcome)

let with_eio_temp_dir_and_clock f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:Fs_compat.clear_fs
    (fun () -> with_temp_dir (f ~clock:(Eio.Stdenv.clock env)))

let test_system_llm_review_notes_are_metadata_only () =
  let proof = "secret artifact content must not be duplicated" in
  let request : V.verification_request =
    { id = "vrf-metadata-only"
    ; task_id = "task-metadata-only"
    ; output =
        `Assoc [ "secret_output", `String "must not be duplicated" ]
    ; criteria = [ "secret criterion should stay in the audit store" ]
    ; worker = "omega"
    ; created_at = 1234.5
    ; origin_turn_ref = None
    ; causal_origin = None
    }
  in
  let evidence_access : VS.submitted_evidence_access =
    VS.Evidence_available
      { request =
          { id = request.id
          ; task_id = request.task_id
          ; worker = request.worker
          ; created_at = request.created_at
          }
      ; items =
          [ VS.Evidence_note "secret narrative must not be duplicated"
          ; VS.Evidence_artifact
              { reference = "artifact:proof.txt"
              ; content = proof
              ; bytes = String.length proof
              }
          ; VS.Evidence_artifact_unreadable
              { reference = "artifact:missing.txt"; reason = VS.Evidence_missing }
          ; VS.Evidence_artifact_unreadable
              { reference = "artifact:unreadable.txt"
              ; reason =
                  VS.Evidence_read_error
                    "Unix.Unix_error(ENOENT, open, /private/producer/secret.txt)"
              }
          ; VS.Evidence_invalid_reference
          ]
      }
  in
  let result : Masc.Task.Anti_rationalization.review_result =
    { verdict = Some (Masc.Task.Anti_rationalization.Reject { reason = "insufficient proof"; flaws = None })
    ; evaluator_runtime = "review-runtime"
    ; generator_runtime = None
    ; evaluator_execution = None
    ; gate = Masc.Task.Anti_rationalization.Structured_tool
    ; fallback_reason = None
    ; retryable_runtimes = []; model_absent_runtimes = []
    }
  in
  let notes =
    CA.For_testing.review_notes
      ~request
      ~evidence_access
      ~unread_images:[]
      ~result
      ~authority:(Masc_domain.System_llm_agent { agent_run_id = "system-run" })
  in
  Alcotest.(check bool)
    "artifact content is not duplicated into task notes"
    false
    (String_util.contains_substring notes "secret artifact content must not be duplicated");
  Alcotest.(check bool)
    "narrative content is not duplicated into task notes"
    false
    (String_util.contains_substring notes "secret narrative must not be duplicated");
  Alcotest.(check bool)
    "verification output is not duplicated into task notes"
    false
    (String_util.contains_substring notes "must not be duplicated");
  Alcotest.(check bool)
    "verification criteria are not duplicated into task notes"
    false
    (String_util.contains_substring notes "secret criterion should stay in the audit store");
  let items = Yojson.Safe.Util.(Yojson.Safe.from_string notes
      |> member "submitted_evidence_metadata" |> member "items" |> to_list) in
  let digests = List.filter_map (fun item ->
    let open Yojson.Safe.Util in
    item |> member "content_sha256" |> to_string_option
    |> Option.map (fun sha -> (item |> member "reference" |> to_string), sha)) items in
  Alcotest.(check (list (pair string string))) "only captured files supply a content identity"
    [ "artifact:proof.txt", Agent_core_sha256.hex proof ] digests;
  Alcotest.(check bool)
    "verification creation time remains observable"
    true
    (String_util.contains_substring notes "1234.5");
  Alcotest.(check bool)
    "rejection reason remains observable"
    true
    (String_util.contains_substring notes "insufficient proof");
  Alcotest.(check bool)
    "verification identity remains observable"
    true
    (String_util.contains_substring notes "vrf-metadata-only");
  Alcotest.(check bool)
    "read error detail is not duplicated into task notes"
    false
    (String_util.contains_substring notes "/private/producer/secret.txt");
  Alcotest.(check bool)
    "stable read error code remains observable"
    true
    (String_util.contains_substring notes "read_error");
  Alcotest.(check bool)
    "invalid raw reference is not duplicated into task notes"
    false
    (String_util.contains_substring notes "/private/producer/invalid-reference.txt");
  Alcotest.(check bool)
    "stable invalid-reference code remains observable"
    true
    (String_util.contains_substring notes "invalid_reference");
  let unavailable_metadata =
    VS.submitted_evidence_access_metadata_to_yojson
      (VS.Evidence_unavailable
         { request_id = request.id
         ; reason =
             VS.Request_load_error "failed to read /private/producer/request.json"
         })
    |> Yojson.Safe.to_string
  in
  Alcotest.(check bool)
    "unavailable detail is not duplicated into metadata"
    false
    (String_util.contains_substring unavailable_metadata "/private/producer/request.json")
  ; Alcotest.(check bool)
      "unavailable reason code remains observable"
      true
      (String_util.contains_substring unavailable_metadata "request_load_error")
  ; let unavailable_audit =
      VS.submitted_evidence_access_to_yojson
        (VS.Evidence_unavailable
           { request_id = request.id
           ; reason =
               VS.Request_load_error "failed to read /private/producer/request.json"
           })
      |> Yojson.Safe.to_string
    in
    Alcotest.(check bool)
      "full audit keeps the unavailable detail"
      true
      (String_util.contains_substring unavailable_audit "/private/producer/request.json")

let test_unreadable_evidence_uses_structured_current_contract () =
  let request : VS.request_header =
    { id = "vrf-structured-reason"
    ; task_id = "task-structured-reason"
    ; worker = "omega"
    ; created_at = 1.0
    }
  in
  let json =
    VS.submitted_evidence_access_to_yojson
      (VS.Evidence_available
         { request
         ; items =
             [ VS.Evidence_artifact_unreadable
                 { reference = "artifact:proof.txt"
                 ; reason = VS.Evidence_read_error "permission denied"
                 }
             ; VS.Evidence_invalid_reference
             ]
         })
  in
  match Yojson.Safe.Util.member "items" json |> Yojson.Safe.Util.to_list with
  | [ readable; invalid ] ->
    Alcotest.(check (list (pair string string)))
      "read error payload is structured"
      [ "code", "read_error"; "detail", "permission denied" ]
      (Yojson.Safe.Util.member "reason" readable
       |> Yojson.Safe.Util.to_assoc
       |> List.map (fun (key, value) -> key, Yojson.Safe.Util.to_string value));
    Alcotest.(check bool)
      "invalid references persist no payload"
      false
      (Yojson.Safe.Util.to_assoc invalid |> List.mem_assoc "reference");
    Alcotest.(check string)
      "invalid reference remains typed"
      "invalid_reference"
      (Yojson.Safe.Util.member "reason" invalid
       |> Yojson.Safe.Util.member "code"
       |> Yojson.Safe.Util.to_string)
  | _ -> Alcotest.fail "expected one readable failure and one invalid reference"

let test_historical_unreadable_reason_fields_remain_readable () =
  let historical =
    `Assoc
      [ "kind", `String "artifact_unreadable"
      ; "reference", `String "artifact:missing.txt"
      ; ( "reason"
        , `Assoc
            [ "code", `String "read_error"
            ; "detail", `String "permission denied"
            ] )
      ]
  in
  let decoded =
    match VS.submitted_evidence_item_of_yojson historical with
    | Ok item -> item
    | Error detail -> Alcotest.fail detail
  in
  (match decoded with
   | VS.Evidence_artifact_unreadable
       { reference = "artifact:missing.txt"
       ; reason = VS.Evidence_read_error "permission denied"
       } -> ()
   | _ -> Alcotest.fail "historical unreadable reason decoded differently");
  let encoded = VS.submitted_evidence_item_to_yojson decoded in
  let names = function
    | `Assoc fields -> List.map fst fields |> List.sort String.compare
    | _ -> Alcotest.fail "evidence item layer was not an object"
  in
  Alcotest.(check (list string))
    "unreadable item writer fields"
    [ "kind"; "reason"; "reference" ]
    (names encoded);
  Alcotest.(check (list string))
    "read_error writer fields"
    [ "code"; "detail" ]
    (names (Yojson.Safe.Util.member "reason" encoded));
  List.iter
    (fun (code, reason) ->
      let historical =
        `Assoc
          [ "kind", `String "artifact_unreadable"
          ; "reference", `String "artifact:missing.txt"
          ; "reason", `Assoc [ "code", `String code ]
          ]
      in
      let expected = VS.Evidence_artifact_unreadable
        { reference = "artifact:missing.txt"; reason } in
      Alcotest.(check string) "historical code-only reason writer"
        (Yojson.Safe.to_string historical)
        (Yojson.Safe.to_string (VS.submitted_evidence_item_to_yojson expected));
      match VS.submitted_evidence_item_of_yojson historical with
      | Ok decoded -> Alcotest.(check bool) "historical code-only reason" true
                        (decoded = expected)
      | Error detail -> Alcotest.fail detail)
    [ "missing", VS.Evidence_missing
    ; "not_regular_file", VS.Evidence_not_regular_file
    ; "outside_worker_playground", VS.Evidence_outside_worker_playground
    ; "invalid_utf8", VS.Evidence_invalid_utf8
    ; "symbolic_link", VS.Evidence_symbolic_link
    ; "changed_during_read", VS.Evidence_changed_during_read
    ]
;;

let test_invalid_reference_snapshot_rejects_hidden_payload () =
  with_eio_temp_dir (fun base_path ->
    let request_id = "vrf-invalid-reference-hidden-payload" in
    let output =
      `Assoc
        [ ( "submitted_evidence"
          , `List
              [ `Assoc
                  [ "kind", `String "artifact_unreadable"
                  ; "reason", `Assoc [ "code", `String "invalid_reference" ]
                  ; "raw_reference", `String "/private/producer/secret.txt"
                  ]
              ] )
        ]
    in
    (match
       V.create_request
         ~base_path
         ~request_id
         ~task_id:"task-001"
         ~output
         ~criteria:[]
         ~worker:"omega"
         ()
     with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    match
      VS.inspect_submitted_evidence_for_authority
        ~base_path
        ~request_id
        ~task_id:"task-001"
        ~task_worker:"omega"
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
    with
    | VS.Evidence_unavailable { reason = VS.Evidence_snapshot_invalid detail; _ } ->
      Alcotest.(check bool)
        "hidden invalid-reference payload is rejected"
        true
        (String_util.contains_substring detail "payload-free")
    | _ -> Alcotest.fail "hidden invalid-reference payload was accepted")

(* Routing is exercised with the current rejection that owns delivery, rather
   than an arbitrary stimulus detached from the authoritative Task. *)
let commit_rejection_for_delivery config ~producer ~verification_id ~reason ~authority =
  ignore (W.init config ~agent_name:(Some producer));
  ignore (Masc_test_deps.add_task config ~title:"deliver rejected submission" ~priority:1
    ~description:"route the current committed rejection to its producer");
  let backlog = match Workspace_backlog.read_backlog_r config with
    | Ok backlog -> backlog | Error detail -> Alcotest.fail detail in
  let task = match backlog.Masc_domain.tasks with
    | [task] -> task | _ -> Alcotest.fail "delivery fixture requires one Task" in
  let task = {task with Masc_domain.task_status = Masc_domain.AwaitingVerification
    {assignee=producer;started_at="2026-09-09T00:00:00Z";
     submitted_at=Masc_domain.now_iso ();verification_id}} in
  W.write_backlog config {backlog with tasks=[task]};
  (match W.commit_verdict_r config ~authority ~task_id:task.id ~verification_id
    ~verdict:(Masc_domain.Verdict_rejected { reason; flaws = None }) () with
   | Ok _ -> () | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
  match Workspace_task_rejection_outbox.pending config with
  | Ok [item] when item.task_id = task.id -> item
  | Ok _ -> Alcotest.fail "expected the Task's pending rejection"
  | Error detail -> Alcotest.fail detail

let test_system_llm_rejection_is_durably_delivered_to_producer_keeper () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    (* The producer is recorded under its keeper_name, and
       keeper-ness is decided by the persisted meta at that name. *)
    let keeper_name = "persisted-canonical-producer" in
    let producer = keeper_name in
    let meta_json =
      `Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String "trace-persisted-producer"
        ]
    in
    let meta =
      match Masc_test_deps.meta_of_json_fixture meta_json with
      | Ok meta -> meta
      | Error detail -> Alcotest.fail detail
    in
    (match
       Masc.Keeper_fs.save_json_atomic
         (Masc.Keeper_types_profile.keeper_meta_path config keeper_name)
         (Masc.Keeper_meta_json.meta_to_json meta)
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let item = commit_rejection_for_delivery config ~producer
      ~verification_id:"vrf-rejected"
      ~reason:"evidence did not demonstrate the required invariant"
      ~authority:(Masc_domain.System_llm_agent {agent_run_id="system-agent-test"}) in
    let task_id = item.task_id in
    let delivery =
      Masc.Completion_authority_wakeup.wake_rejected_producer ~config ~item
    in
    (match delivery with
     | Masc.Completion_authority_wakeup.Delivery
         (Masc.Keeper_task_outcome_wake.Durable_deferred
            { keeper_name = actual_keeper
            ; wakeup = Masc.Keeper_registry.Deferred_unregistered
            })
       ->
       Alcotest.(check string)
         "rejection routes to the canonical producer Keeper"
         keeper_name
         actual_keeper
     | Masc.Completion_authority_wakeup.Delivery
         (Masc.Keeper_task_outcome_wake.Durable_deferred _) ->
       Alcotest.fail "unregistered producer Keeper wake should be deferred"
     | Masc.Completion_authority_wakeup.Delivery
         (Masc.Keeper_task_outcome_wake.Signaled _ | Masc.Keeper_task_outcome_wake.Queued_for_later _) ->
       Alcotest.fail "unregistered producer Keeper cannot be signaled"
     | Masc.Completion_authority_wakeup.Delivery
         ( Masc.Keeper_task_outcome_wake.Durable_wake_failed { detail; _ }
         | Masc.Keeper_task_outcome_wake.Durable_queue_failed { detail; _ } ) ->
       Alcotest.fail detail
     | Masc.Completion_authority_wakeup.Delivery
         (Masc.Keeper_task_outcome_wake.Producer_identity_lookup_failed { detail; _ }) ->
       Alcotest.fail detail
     | Masc.Completion_authority_wakeup.Delivery (Masc.Keeper_task_outcome_wake.Previously_settled _) ->
       Alcotest.fail "a new verdict cannot have an earlier terminal receipt"
     | Masc.Completion_authority_wakeup.Rejection_superseded _ ->
       Alcotest.fail "current committed rejection was superseded"
     | Masc.Completion_authority_wakeup.Delivery
         (Masc.Keeper_task_outcome_wake.Unroutable_producer { producer; _ }) ->
       Alcotest.failf "producer was unexpectedly unroutable: %s" producer);
    match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name with
    | Error detail -> Alcotest.fail detail
    | Ok queue ->
      (match Keeper_event_queue.to_list queue with
       | [ { payload = Completion_authority_rejected rejection; _ } ] ->
         Alcotest.(check string)
           "durable rejection preserves task identity"
           task_id
           rejection.car_task_id;
         Alcotest.(check string)
           "durable rejection preserves verification identity"
           "vrf-rejected"
           rejection.car_verification_id;
         Alcotest.(check string)
           "durable rejection preserves reason"
           "evidence did not demonstrate the required invariant"
           rejection.car_reason;
         Alcotest.(check string)
           "durable rejection preserves system authority actor"
           "system-agent-test"
           (Masc_domain.completion_authority_actor rejection.car_authority)
       | _ -> Alcotest.fail "system rejection was not durably queued")
  )

let test_system_llm_rejection_prefers_registered_producer_binding () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    let keeper_name = "registered-producer" in
    let producer = keeper_name in
    let meta_json =
      `Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String "trace-registered-producer"
        ]
    in
    let meta =
      match Masc_test_deps.meta_of_json_fixture meta_json with
      | Ok meta -> meta
      | Error detail -> Alcotest.fail detail
    in
    Masc.Keeper_registry.For_testing.clear ();
    Fun.protect
      ~finally:Masc.Keeper_registry.For_testing.clear
      (fun () ->
         ignore
           (Masc.Keeper_registry.For_testing.register
              ~base_path
              keeper_name
              meta);
         let item = commit_rejection_for_delivery config ~producer
           ~verification_id:"vrf-registered-producer"
           ~reason:"registered binding must own the rejection queue"
           ~authority:(Masc_domain.System_llm_agent {agent_run_id="system-agent-registered"}) in
         let task_id = item.task_id in
         let delivery =
           Masc.Completion_authority_wakeup.wake_rejected_producer ~config ~item
         in
         (match delivery with
          | Masc.Completion_authority_wakeup.Delivery
              ( Masc.Keeper_task_outcome_wake.Queued_for_later { keeper_name = actual }
              | Masc.Keeper_task_outcome_wake.Signaled { keeper_name = actual }
              | Masc.Keeper_task_outcome_wake.Durable_deferred
                  { keeper_name = actual; _ } ) ->
            Alcotest.(check string)
              "registered agent binding selects the registry keeper"
              keeper_name
              actual
          | Masc.Completion_authority_wakeup.Delivery
              ( Masc.Keeper_task_outcome_wake.Durable_wake_failed { detail; _ }
              | Masc.Keeper_task_outcome_wake.Durable_queue_failed { detail; _ } ) ->
            Alcotest.fail detail
          | Masc.Completion_authority_wakeup.Delivery
              (Masc.Keeper_task_outcome_wake.Producer_identity_lookup_failed { detail; _ }) ->
            Alcotest.fail detail
          | Masc.Completion_authority_wakeup.Delivery (Masc.Keeper_task_outcome_wake.Previously_settled _) ->
            Alcotest.fail "a new verdict cannot have an earlier terminal receipt"
          | Masc.Completion_authority_wakeup.Rejection_superseded _ ->
            Alcotest.fail "current registered rejection was superseded"
          | Masc.Completion_authority_wakeup.Delivery
              (Masc.Keeper_task_outcome_wake.Unroutable_producer { producer; _ }) ->
            Alcotest.failf "registered producer was unexpectedly unroutable: %s" producer);
         match
           Keeper_event_queue_persistence.load_result
             ~base_path
             ~keeper_name
         with
         | Error detail -> Alcotest.fail detail
         | Ok queue ->
           (match Keeper_event_queue.to_list queue with
            | [ { payload = Completion_authority_rejected rejection; _ } ] ->
              Alcotest.(check string)
                "registered queue preserves task identity"
                task_id
                rejection.car_task_id
            | _ -> Alcotest.fail "registered producer rejection was not queued");
         let discovery =
           Keeper_event_queue_persistence.discover_keeper_names_with_durable_state
             ~base_path
         in
         (match discovery.read_error with
          | Some detail -> Alcotest.fail detail
          | None ->
            Alcotest.(check (list string))
              "durable rejection has only the registered Keeper snapshot"
              [ keeper_name ]
              discovery.keeper_names))
  )

let test_system_llm_rejection_does_not_derive_unregistered_keeper () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    let producer = "keeper-omega-agent-agent" in
    Masc.Keeper_registry.For_testing.clear ();
    Fun.protect
      ~finally:Masc.Keeper_registry.For_testing.clear
      (fun () ->
         let item = commit_rejection_for_delivery config ~producer
           ~verification_id:"vrf-unregistered-producer"
           ~reason:"unregistered producer must remain unroutable"
           ~authority:(Masc_domain.System_llm_agent {agent_run_id="system-agent-unregistered"}) in
         let expected_task_id = item.task_id in
         match
           Masc.Completion_authority_wakeup.wake_rejected_producer ~config ~item
         with
         | Masc.Completion_authority_wakeup.Delivery
             (Masc.Keeper_task_outcome_wake.Unroutable_producer
                { producer = actual; task_id }) ->
           Alcotest.(check string) "unroutable producer identity" producer actual;
           Alcotest.(check string)
             "unroutable task identity"
             expected_task_id
             task_id
         | Masc.Completion_authority_wakeup.Delivery
             (Masc.Keeper_task_outcome_wake.Producer_identity_lookup_failed { detail; _ }) ->
           Alcotest.fail detail
         | Masc.Completion_authority_wakeup.Delivery (Masc.Keeper_task_outcome_wake.Previously_settled _) ->
           Alcotest.fail "a new verdict cannot have an earlier terminal receipt"
         | Masc.Completion_authority_wakeup.Rejection_superseded _ ->
           Alcotest.fail "current unroutable rejection was superseded"
         | Masc.Completion_authority_wakeup.Delivery
             ( Masc.Keeper_task_outcome_wake.Queued_for_later _
             | Masc.Keeper_task_outcome_wake.Signaled _
             | Masc.Keeper_task_outcome_wake.Durable_deferred _
             | Masc.Keeper_task_outcome_wake.Durable_wake_failed _
             | Masc.Keeper_task_outcome_wake.Durable_queue_failed _ ) ->
           Alcotest.fail "unregistered producer must not derive or enqueue a Keeper name")
  )

let test_system_llm_agent_commits_without_a_keeper_verifier () =
  with_eio_temp_dir_and_clock (fun ~clock base_path ->
    with_prepared_board ~base_path @@ fun () ->
    Masc.Workspace_metric_hooks.install ();
    let prompt_dir =
      match Sys.getenv_opt "DUNE_SOURCEROOT" with
      | Some root -> Filename.concat root "config/prompts"
      | None -> Filename.concat (Sys.getcwd ()) "config/prompts"
    in
    Prompt_registry.set_markdown_dir prompt_dir;
    Masc.Prompt_defaults.init ();
    let previous_lane_slots =
      Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn
    in
    let previous_reviewer =
      Atomic.get Masc.Task.Anti_rationalization.run_llm_reviewer_fn
    in
    let previous_notification =
      Atomic.get Workspace_hooks.verification_notify_verdict_fn
    in
    let previous_submitted = Atomic.get Workspace_hooks.verification_submitted_fn in
    let previous_change_observer =
      Atomic.get Masc.Verification_run_registry.change_observer_fn
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set
          Workspace_hooks.get_verifier_exact_lane_slots_fn
          previous_lane_slots;
        Atomic.set Masc.Task.Anti_rationalization.run_llm_reviewer_fn previous_reviewer;
        Atomic.set Workspace_hooks.verification_notify_verdict_fn previous_notification;
        Atomic.set Workspace_hooks.verification_submitted_fn previous_submitted;
        Atomic.set
          Masc.Verification_run_registry.change_observer_fn
          previous_change_observer)
      (fun () ->
        (* The completion-authority review resolves only the verifier_exact lane. *)
        Atomic.set
          Workspace_hooks.get_verifier_exact_lane_slots_fn
          (fun () -> Ok (List.map (fun id -> id, Types_core.Catalog_slot) [ "test-system-evaluator" ]));
        Eio.Switch.run (fun sw ->
          let reviewer_called, resolve_reviewer_called = Eio.Promise.create () in
          let verdict_committed, resolve_verdict_committed = Eio.Promise.create () in
          let run_completed, resolve_run_completed = Eio.Promise.create () in
          let committed_verification_id = ref None in
          (* The verdict notification fires inside Workspace.commit_verdict_r,
             which the authority evaluates as an argument to its own [complete]
             -- so mark_completed necessarily runs after it. That order is not
             incidental: a failed commit becomes the Commit_failed outcome, so
             the outcome cannot be known before the commit is attempted. Waiting
             on the notification and then reading the registry therefore always
             observes Running. Wait for the registry's own change instead. *)
          Atomic.set Masc.Verification_run_registry.change_observer_fn (fun () ->
            previous_change_observer ();
            match !committed_verification_id with
            | None -> ()
            | Some verification_id ->
              (match
                 Masc.Verification_run_registry.get
                   (Masc.Verification_run_registry.global ())
                   ~verification_id
               with
               | Some { status = Masc.Verification_run_registry.Completed _; _ }
                 when not (Eio.Promise.is_resolved run_completed) ->
                 Eio.Promise.resolve resolve_run_completed ()
               | _ -> ()));
          Atomic.set Masc.Task.Anti_rationalization.run_llm_reviewer_fn
            (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
               on_tool_result
                 ~input:(`Assoc [ "path", `String "evidence.md" ])
                 (Tool_result.ok
                    ~tool_name:"verification_read_file"
                    ~start_time:(Tool_timing.start ())
                    "verified evidence");
               Eio.Promise.resolve resolve_reviewer_called ();
               Ok {Masc.Task.Anti_rationalization.selected_runtime_id="test-system-evaluator"; evaluator_execution = None;verdict=Some (Masc.Task.Anti_rationalization.Approve "")});
          Atomic.set Workspace_hooks.verification_notify_verdict_fn
            (fun _config ~task_id ~producer:_ ~authority ~verification_id ~decision ->
               committed_verification_id := Some verification_id;
               ignore
                 (previous_notification
                    _config
                    ~task_id
                    ~producer:"system-test-worker"
                    ~authority
                    ~verification_id
                    ~decision);
               Eio.Promise.resolve resolve_verdict_committed ());
          let contract : Masc_domain.task_contract =
            { completion_contract = [ "system evaluator approves the submitted evidence" ]
            ; required_evidence = [ "system review evidence" ]
            ; inspect_gate_evidence = []
            ; verify_gate_evidence = []
            }
          in
          let config = W.default_config base_path in
          ignore (W.init config ~agent_name:(Some "system-test-worker"));
          ensure_keeper_meta config "system-test-worker";
          ensure_producer_playground config "system-test-worker";
          ignore
            (Masc_test_deps.add_task
               config
               ~contract
               ~title:"system authority test"
               ~priority:1
               ~description:"the system LLM must review this evidence");
          (match
             W.claim_task_r config ~agent_name:"system-test-worker" ~task_id:"task-001" ()
           with
           | Ok _ -> ()
           | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
          (match
             W.transition_task_r
               config
               ~agent_name:"system-test-worker"
               ~task_id:"task-001"
               ~action:Masc_domain.Submit_for_verification
               ~notes:"note:system-review-evidence"
               ()
           with
           | Ok _ -> ()
           | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
          (* A cancelled runtime leaves this durable awaiting state behind.
             Starting after submission proves boot recovery without relying
             on the submission hook or a surviving interval timer. *)
          CA.start ~sw ~clock ~config;
          Eio.Time.with_timeout_exn clock 5.0 (fun () ->
            Eio.Promise.await reviewer_called;
            Eio.Promise.await verdict_committed;
            Eio.Promise.await run_completed);
          let verification_id =
            match !committed_verification_id with
            | Some verification_id -> verification_id
            | None -> Alcotest.fail "completion notification omitted verification id"
          in
          (match
             Masc.Verification_run_registry.get
               (Masc.Verification_run_registry.global ())
               ~verification_id
           with
           | Some
               { status = Masc.Verification_run_registry.Completed { tools = [ tool ]; _ }
               ; _
               } ->
             Alcotest.(check string)
               "lookup evidence tool"
               "verification_read_file"
               tool.tool_name
           | Some
               { status = Masc.Verification_run_registry.Completed { tools; _ }
               ; _
               } ->
             Alcotest.failf "expected one lookup observation, got %d" (List.length tools)
           | Some { status = Masc.Verification_run_registry.Running; _ } ->
             Alcotest.fail "verification run stayed running after verdict commit"
           | None -> Alcotest.fail "verification run record was not persisted");
          check_durable_approved_run verification_id;
          match W.get_tasks_raw config with
          | [ { task_status = Masc_domain.Done _; _ } ] -> ()
          | [ task ] ->
            Alcotest.failf
              "system authority did not complete task: %s"
              (Masc_domain.task_status_to_string task.task_status)
          | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks)))
  )

let test_system_llm_agent_defers_invalid_contract_without_rejecting_task () =
  with_eio_temp_dir_and_clock (fun ~clock base_path ->
    Masc.Workspace_metric_hooks.install ();
    let previous_submitted = Atomic.get Workspace_hooks.verification_submitted_fn in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set Workspace_hooks.verification_submitted_fn previous_submitted)
      (fun () ->
        Eio.Switch.run (fun sw ->
          let config = W.default_config base_path in
          ignore (W.init config ~agent_name:(Some "contract-retry-worker"));
          ignore
            (Masc_test_deps.add_task
               config
               ~title:"invalid completion contract"
               ~priority:1
               ~description:"the producer must be able to resubmit");
          let original_started_at = "2026-08-04T00:00:00Z" in
          let verification_id = "vrf-missing-contract" in
          let backlog = W.read_backlog config in
          let tasks =
            List.map
              (fun (task : Masc_domain.task) ->
                 { task with
                   task_status =
                     Masc_domain.AwaitingVerification
                       { assignee = "contract-retry-worker"
                       ; started_at = original_started_at
                       ; submitted_at = "2026-08-04T00:01:00Z"
                       ; verification_id
                       }
                 })
              backlog.tasks
          in
          W.write_backlog config { backlog with tasks };
          let task =
            match tasks with
            | [ task ] -> task
            | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks)
          in
          CA.start ~sw ~clock ~config;
          let submitted = Atomic.get Workspace_hooks.verification_submitted_fn in
          submitted
            config
            ~task
            ~assignee:"contract-retry-worker"
            ~verification_id;
          let outcome =
            Eio.Time.with_timeout_exn clock 5.0 (fun () ->
              let rec await () =
                match
                  Masc.Verification_run_registry.get
                    (Masc.Verification_run_registry.global ())
                    ~verification_id
                with
                | Some
                    { status =
                        Masc.Verification_run_registry.Completed { outcome; _ }
                    ; _
                    } -> outcome
                | Some { status = Masc.Verification_run_registry.Running; _ }
                | None ->
                  Eio.Time.sleep clock 0.01;
                  await ()
              in
              await ())
          in
          (match outcome with
           | Masc.Verification_run_registry.Infrastructure_unavailable
               { stage = Masc.Verification_run_registry.Review_preparation; _ } -> ()
           | _ -> Alcotest.fail "missing request was not a preparation failure");
          match W.get_tasks_raw config with
          | [ { task_status =
                  Masc_domain.AwaitingVerification
                    { assignee; started_at; verification_id = observed_id; _ }
              ; _
              } ] ->
            Alcotest.(check string)
              "infrastructure failure keeps the submitted producer"
              "contract-retry-worker"
              assignee;
            Alcotest.(check string)
              "infrastructure failure preserves original claim time"
              original_started_at
              started_at;
            Alcotest.(check string)
              "infrastructure failure keeps the verification obligation"
              verification_id
              observed_id
          | [ task ] ->
            Alcotest.failf
              "infrastructure failure changed task authority: %s"
              (Masc_domain.task_status_to_string task.task_status)
          | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks)))
  )

let test_system_llm_agent_uses_persisted_request_contract_snapshot () =
  with_eio_temp_dir_and_clock (fun ~clock base_path ->
    Masc.Workspace_metric_hooks.install ();
    let prompt_dir =
      match Sys.getenv_opt "DUNE_SOURCEROOT" with
      | Some root -> Filename.concat root "config/prompts"
      | None -> Filename.concat (Sys.getcwd ()) "config/prompts"
    in
    Prompt_registry.set_markdown_dir prompt_dir;
    Masc.Prompt_defaults.init ();
    let previous_lane_slots =
      Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn
    in
    let previous_reviewer =
      Atomic.get Masc.Task.Anti_rationalization.run_llm_reviewer_fn
    in
    let previous_notification =
      Atomic.get Workspace_hooks.verification_notify_verdict_fn
    in
    let previous_submitted = Atomic.get Workspace_hooks.verification_submitted_fn in
    let previous_change_observer =
      Atomic.get Masc.Verification_run_registry.change_observer_fn
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set
          Workspace_hooks.get_verifier_exact_lane_slots_fn
          previous_lane_slots;
        Atomic.set Masc.Task.Anti_rationalization.run_llm_reviewer_fn previous_reviewer;
        Atomic.set Workspace_hooks.verification_notify_verdict_fn previous_notification;
        Atomic.set Workspace_hooks.verification_submitted_fn previous_submitted;
        Atomic.set Masc.Verification_run_registry.change_observer_fn previous_change_observer;
        Masc.Board.reset_global_for_test ();
        Masc.Board_dispatch.reset_for_test ())
      (fun () ->
        Masc_test_deps.with_workspace base_path @@ fun () ->
        Masc.Board.reset_global_for_test ();
        Masc.Board_dispatch.reset_for_test ();
        Atomic.set
          Workspace_hooks.get_verifier_exact_lane_slots_fn
          (fun () -> Ok (List.map (fun id -> id, Types_core.Catalog_slot) [ "test-system-evaluator" ]));
        Eio.Switch.run (fun sw ->
          let reviewer_called, resolve_reviewer_called = Eio.Promise.create () in
          let verdict_committed, resolve_verdict_committed = Eio.Promise.create () in
          let run_completed, resolve_run_completed = Eio.Promise.create () in
          let committed_verification_id = ref None in
          let captured_prompt = ref None in
          let captured_lookup = ref None in
          let captured_record_read = ref None in
          let captured_body_read = ref None in
          (* Verdict notification precedes mark_completed; wait for the owned
             run to finish before inspecting its result or cleaning the store. *)
          Atomic.set Masc.Verification_run_registry.change_observer_fn (fun () ->
            previous_change_observer ();
            match !committed_verification_id with
            | None -> ()
            | Some verification_id ->
              (match Masc.Verification_run_registry.get
                 (Masc.Verification_run_registry.global ()) ~verification_id with
               | Some { status = Masc.Verification_run_registry.Completed _; _ }
                 when not (Eio.Promise.is_resolved run_completed) ->
                 Eio.Promise.resolve resolve_run_completed ()
               | _ -> ()));
          Atomic.set Workspace_hooks.verification_notify_verdict_fn
            (fun _config ~task_id ~producer:_ ~authority ~verification_id ~decision ->
               committed_verification_id := Some verification_id;
               ignore
                 (previous_notification
                    _config
                    ~task_id
                    ~producer:"system-test-worker"
                    ~authority
                    ~verification_id
                    ~decision);
               Eio.Promise.resolve resolve_verdict_committed ());
          let original_contract : Masc_domain.task_contract =
            { completion_contract = [ "persisted completion criterion" ]
            ; required_evidence = [ "persisted required artifact" ]
            ; inspect_gate_evidence = []
            ; verify_gate_evidence = [ "persisted gate artifact" ]
            }
          in
          let config = W.default_config base_path in
          ignore (W.init config ~agent_name:(Some "snapshot-test-worker"));
          ensure_keeper_meta config "snapshot-test-worker";
          ensure_producer_playground config "snapshot-test-worker";
          let producer_root =
            VS.producer_host_root
              ~base_path
              ~producer:"snapshot-test-worker"
          in
          let stored_marker = "STORED_WHOLE_7d1e" in
          let aggregate_marker = "OMITTED_COMPLETE_8f2a" in
          let collaboration_marker = "OMITTED_BOARD_9a3b" in
          let small_body = "ADMITTED_SMALL_BODY_6c4d" in
          let cap = VS.verification_evidence_max_bytes in
          let stored_text = stored_marker ^ String.make cap 'x' in
          let complete_body =
            aggregate_marker ^ String.make (cap - String.length aggregate_marker) 'y'
          in
          List.iter
            (fun (name, body) ->
              Fs_compat.save_file (Filename.concat producer_root name) body)
            [ "oversize.txt", stored_text
            ; "complete.txt", complete_body
            ; "small.txt", small_body
            ];
          let original_post =
            match Masc.Board_dispatch.create_post ~author:"snapshot-test-worker"
              ~content:collaboration_marker ~post_kind:Masc.Board.System_post
              ~visibility:Masc.Board.Internal ~ttl_hours:0 () with
            | Ok post -> post
            | Error error -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string error)
          in
          let post_id = Masc.Board.Post_id.to_string original_post.id in
          let board_reference = "board:" ^ post_id in
          let evidence_refs =
            [ "artifact:oversize.txt"; "artifact:complete.txt"; "artifact:small.txt"
            ; board_reference
            ]
          in
          let handoff_context : Masc_domain.task_handoff_context =
            { summary = ""; reason = None; next_step = None; failure_mode = None
            ; evidence_refs; updated_at = None; updated_by = None
            }
          in
          ignore
            (Masc_test_deps.add_task
               config
               ~contract:original_contract
               ~title:"persisted contract snapshot"
               ~priority:1
               ~description:"the verifier must use the submit-time contract");
          (match
             W.claim_task_r config ~agent_name:"snapshot-test-worker" ~task_id:"task-001" ()
           with
           | Ok _ -> ()
           | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
          (match
             W.transition_task_r
               config
               ~agent_name:"snapshot-test-worker"
               ~task_id:"task-001"
               ~action:Masc_domain.Submit_for_verification
               ~notes:"note:snapshot-evidence"
               ~handoff_context
               ()
           with
           | Ok _ -> ()
           | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error));
          let request_id =
            match W.get_tasks_raw config with
            | [ { task_status = Masc_domain.AwaitingVerification { verification_id; _ }; _ } ] ->
              verification_id
            | _ -> Alcotest.fail "submission did not persist an awaiting request"
          in
          let load_request () =
            match V.load_request base_path request_id with
            | Ok request -> request
            | Error detail -> Alcotest.fail detail
          in
          let stored_before = V.request_to_yojson (load_request ()) in
          let access =
            VS.inspect_submitted_evidence_for_authority
              ~base_path ~request_id ~task_id:"task-001" ~task_worker:"snapshot-test-worker"
              ~authority:(Masc_domain.Human_operator { operator_id = "snapshot-test-operator" })
          in
          let items = match access with
            | VS.Evidence_available { items; _ } -> items
            | VS.Evidence_unavailable { reason; _ } ->
              Alcotest.fail (VS.evidence_access_failure_to_string ~request_id reason)
          in
          let artifact reference =
            match List.find_opt (function
              | VS.Evidence_artifact item -> String.equal item.reference reference
              | _ -> false) items with
            | Some (VS.Evidence_artifact { content; bytes; _ }) -> content, bytes
            | _ -> Alcotest.fail ("missing captured artifact: " ^ reference)
          in
          let stored_body reference =
            match List.find_opt (function
              | VS.Evidence_artifact_body item -> String.equal item.reference reference
              | _ -> false) items with
            | Some (VS.Evidence_artifact_body { blob; _ }) -> blob
            | _ -> Alcotest.fail ("missing stored body: " ^ reference)
          in
          (* A text over the inline cap is not cut: the record keeps its
             content address and the blob store holds every byte. *)
          let oversize = stored_body "artifact:oversize.txt" in
          Alcotest.(check int) "a text over the inline cap is stored whole"
            (String.length stored_text) oversize.Tool_output.bytes;
          let complete, _ = artifact "artifact:complete.txt" in
          Alcotest.(check string) "audit retains the complete artifact" complete_body complete;
          let open Yojson.Safe.Util in
          let transport = VS.submitted_evidence_access_transport_to_yojson access in
          let transported reference =
            transport |> member "items" |> to_list
            |> List.find (fun item -> member "reference" item = `String reference)
          in
          List.iter (fun reference ->
            let item = transported reference in
            Alcotest.(check bool) (reference ^ " is omitted by transport") true
              (member "content_omitted" item = `Bool true && member "content" item = `Null))
            [ "artifact:oversize.txt"; "artifact:complete.txt"; board_reference ];
          Alcotest.(check string) "small artifact is selected for the reviewer"
            small_body (transported "artifact:small.txt" |> member "content" |> to_string);
          let captured_source =
            match Masc.Verification_collaboration_evidence.read_board
              ~submitted_evidence:items ~args:(`Assoc [ "post_id", `String post_id ]) with
            | Ok source -> source
            | Error error -> Alcotest.fail
                (Masc.Verification_collaboration_evidence.error_to_string error)
          in
          Alcotest.(check bool) "persisted collaboration captures the original post" true
            (member "post" captured_source = Masc.Board.post_to_yojson original_post);
          List.iter (fun name ->
            Fs_compat.save_file (Filename.concat producer_root name) "changed after capture")
            [ "oversize.txt"; "complete.txt"; "small.txt" ];
          (match Masc.Board_dispatch.update_post ~post_id ~editor:"snapshot-test-worker"
             ~content:"CHANGED_LIVE_BOARD_0b4c" ~new_author:"snapshot-other" () with
           | Ok changed ->
             Alcotest.(check bool) "live Board differs from the captured source" false
               (Masc.Board.post_to_yojson changed = member "post" captured_source)
           | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
          let mutated_contract =
            { original_contract with
              completion_contract = [ "mutated live completion criterion" ]
            ; required_evidence = [ "mutated live required artifact" ]
            ; verify_gate_evidence = [ "mutated live gate artifact" ]
            }
          in
          let backlog = W.read_backlog config in
          let tasks =
            List.map
              (fun (task : Masc_domain.task) ->
                 if String.equal task.id "task-001"
                 then { task with contract = Some mutated_contract }
                 else task)
              backlog.tasks
          in
          W.write_backlog config { backlog with tasks };
          Atomic.set Masc.Task.Anti_rationalization.run_llm_reviewer_fn
            (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt ?system_prompt:_ ?goal_blocks:_
                 ~report_tool_schema:_ ~lookup ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
               captured_prompt := Some prompt;
               captured_lookup := Some
                 (lookup.dispatch ~name:"masc_board_post_get"
                    ~args:(`Assoc [ "post_id", `String post_id ]));
               (* The aggregate cap withheld complete.txt, so the review offers
                  the record reader. Read the small artifact through the real
                  review surface: its content is the captured copy. *)
               captured_record_read := Some
                 (lookup.dispatch ~name:"keeper_artifact_read"
                    ~args:(`Assoc [ "reference", `String "artifact:small.txt" ]));
               (* A text over the inline cap is read by the content address the
                  record keeps. *)
               captured_body_read := Some
                 (lookup.dispatch ~name:"keeper_artifact_read"
                    ~args:(`Assoc [ "sha256", `String (Agent_core_sha256.to_hex oversize.Tool_output.sha256) ]));
               Eio.Promise.resolve resolve_reviewer_called ();
               Ok { Masc.Task.Anti_rationalization.selected_runtime_id = "test-system-evaluator"
                  ; evaluator_execution = None; verdict = Some (Masc.Task.Anti_rationalization.Approve "") });
          CA.start ~sw ~clock ~config;
          Eio.Time.with_timeout_exn clock 5.0 (fun () ->
            Eio.Promise.await reviewer_called;
            Eio.Promise.await verdict_committed;
            Eio.Promise.await run_completed);
          Alcotest.(check bool) "review leaves the persisted request unchanged" true
            (V.request_to_yojson (load_request ()) = stored_before);
          (match !captured_lookup with
           | Some (Tool_result.Completed _ as result) ->
             let observation = Tool_result.data result in
             Alcotest.(check bool) "review lookup records successful evidence inspection" true
               (member "evidence_lookup_succeeded" observation = `Bool true);
             let source =
               observation |> member "lookup_result" |> to_string |> Yojson.Safe.from_string
             in
             Alcotest.(check bool) "review lookup returns the frozen collaboration" true
               (source = captured_source)
           | Some result -> Alcotest.fail (Tool_result.message result)
           | None -> Alcotest.fail "reviewer did not perform the captured-source lookup");
          (match !captured_record_read with
           | Some (Tool_result.Completed _ as result) ->
             let open Yojson.Safe.Util in
             let observation = Tool_result.data result in
             Alcotest.(check bool) "withheld artifact brings a working record read" true
               (member "evidence_lookup_succeeded" observation = `Bool true);
             let source =
               observation |> member "lookup_result" |> to_string |> Yojson.Safe.from_string
             in
             Alcotest.(check string) "the record read serves the captured content" small_body
               (member "content" source |> to_string)
           | Some result -> Alcotest.fail (Tool_result.message result)
           | None -> Alcotest.fail "reviewer did not read an artifact from the record");
          (match !captured_body_read with
           | Some (Tool_result.Completed _ as result) ->
             (* The review wraps every lookup in its observation envelope. *)
             let page =
               Tool_result.data result |> member "lookup_result" |> to_string
               |> Yojson.Safe.from_string in
             Alcotest.(check int) "a stored body is read by its recorded size"
               (String.length stored_text) (member "total_bytes" page |> to_int);
             Alcotest.(check bool) "the first page starts the stored text" true
               (String.starts_with ~prefix:(member "content" page |> to_string) stored_text)
           | Some result -> Alcotest.fail (Tool_result.message result)
           | None -> Alcotest.fail "reviewer did not read a stored body");
          (match Masc.Verification_run_registry.get
             (Masc.Verification_run_registry.global ()) ~verification_id:request_id with
           | Some { status = Masc.Verification_run_registry.Completed _; _ } -> ()
           | _ -> Alcotest.fail "review run did not settle");
          check_durable_approved_run request_id;
          (match !captured_prompt with
           | None -> Alcotest.fail "system LLM reviewer did not receive a prompt"
           | Some prompt ->
             Alcotest.(check bool)
               "prompt uses persisted completion criterion"
               true
               (String_util.contains_substring prompt "persisted completion criterion");
             Alcotest.(check bool)
               "prompt does not use mutated live completion criterion"
               false
               (String_util.contains_substring prompt "mutated live completion criterion");
             Alcotest.(check bool)
               "prompt uses persisted required artifact"
               true
               (String_util.contains_substring prompt "persisted required artifact");
             Alcotest.(check bool)
               "prompt does not use mutated live required artifact"
               false
               (String_util.contains_substring prompt "mutated live required artifact");
             List.iter (fun expected ->
               Alcotest.(check bool) ("review keeps " ^ expected) true
                 (String_util.contains_substring prompt expected))
               (small_body :: "snapshot-evidence" :: "content_omitted" :: "artifact read tool"
                :: "stored whole" :: "persisted gate artifact" :: evidence_refs));
          (match W.get_tasks_raw config with
          | [ { task_status = Masc_domain.Done _; _ } ] -> ()
          | [ task ] ->
            Alcotest.failf
              "snapshot review did not complete task: %s"
              (Masc_domain.task_status_to_string task.task_status)
          | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks));
          (* Check the real rendered boundary last: capture, immutable lookup,
             persistence and registry completion must already have succeeded. *)
          let prompt = Option.get !captured_prompt in
          Alcotest.(check bool) "final reviewer prompt omits the stored body"
            false (String_util.contains_substring prompt stored_marker);
          Alcotest.(check bool) "final reviewer prompt omits aggregate-withheld full content"
            false (String_util.contains_substring prompt aggregate_marker);
          Alcotest.(check bool) "initial reviewer prompt leaves captured collaboration to lookup"
            false (String_util.contains_substring prompt collaboration_marker)))
  )

let test_rejected_verdict_audit_preserves_reason () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:(Some "audit-producer"));
    ignore
      (Masc_test_deps.add_task
         config
         ~title:"preserve rejected verdict fact"
         ~priority:1
         ~description:"the durable audit must retain the system decision");
    let backlog = W.read_backlog config in
    let tasks =
      List.map
        (fun (task : Masc_domain.task) ->
           if String.equal task.id "task-001"
           then
             { task with
               task_status =
                 Masc_domain.AwaitingVerification
                   { assignee = "audit-producer"
                   ; started_at = "2026-07-27T23:59:00Z"
                   ; submitted_at = Masc_domain.now_iso ()
                   ; verification_id = "vrf-audit-rejected"
                   }
             }
           else task)
        backlog.tasks
    in
    W.write_backlog config { backlog with tasks };
    (match
       W.commit_verdict_r
         config
         ~authority:
           (Masc_domain.System_llm_agent { agent_run_id = "system-audit-agent" })
         ~verdict:
           (Masc_domain.Verdict_rejected
              { reason = "required deployment evidence is missing"; flaws = None })
         ~task_id:"task-001"
         ~verification_id:"vrf-audit-rejected"
         ()
     with
     | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
     | Ok _ -> ());
    (match W.get_tasks_raw config with
     | [ { handoff_context = Some (Masc_domain.Handoff_decoded handoff); _ } ] ->
       Alcotest.(check string)
         "task keeps the exact rejection reason"
         "required deployment evidence is missing"
         handoff.summary;
       Alcotest.(check (list string))
         "verification correlation is not producer evidence"
         []
         handoff.evidence_refs;
       Alcotest.(check (option string))
         "task keeps the rejecting authority"
         (Some "system-audit-agent")
         handoff.updated_by
     | [ _ ] -> Alcotest.fail "rejected task lost its durable continuation"
     | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks));
    Alcotest.(check (list string))
      "typed rejection outbox keeps its verification identity"
      [ "vrf-audit-rejected" ]
      (List.map (fun (rejection : Masc_domain.pending_completion_rejection) ->
         rejection.verification_id) (W.read_backlog config).pending_completion_rejections);
    let open Unix in
    let tm = gmtime (gettimeofday ()) in
    let month = Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) in
    let day = Printf.sprintf "%02d.jsonl" tm.tm_mday in
    let events_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) "events" in
    let event_path = Filename.concat (Filename.concat events_dir month) day in
    let event =
      Fs_compat.load_jsonl event_path
      |> List.find_opt (fun json ->
           match json with
           | `Assoc fields ->
             (match List.assoc_opt "type" fields with
              | Some (`String value) -> String.equal value "task_completion_verdict"
              | _ -> false)
           | _ -> false)
    in
    match event with
    | None -> Alcotest.fail "rejected verdict audit event was not persisted"
    | Some json ->
      let open Yojson.Safe.Util in
      Alcotest.(check string)
        "audit keeps the typed rejected verdict"
        "rejected"
        (json |> member "verdict" |> to_string);
      Alcotest.(check string)
        "audit keeps the exact rejection reason"
        "required deployment evidence is missing"
        (json |> member "reason" |> to_string);
      Alcotest.(check string)
        "audit keeps the system authority boundary"
        "system_llm_agent"
        (json |> member "authority_kind" |> to_string))

(* The judging runtime is the axis a verdict history can be grouped on:
   [authority_actor] is the fixed [verifier_exact] identity, so 74 verdicts
   carry one actor. The runtime was already computed and carried inside the
   review notes blob, but every structured projection dropped it. *)
let test_verdict_audit_names_the_judging_runtime () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:(Some "runtime-producer"));
    ignore
      (Masc_test_deps.add_task
         config
         ~title:"name the judging runtime"
         ~priority:1
         ~description:"the durable audit must say which runtime judged");
    let backlog = W.read_backlog config in
    let tasks =
      List.map
        (fun (task : Masc_domain.task) ->
           if String.equal task.id "task-001"
           then
             { task with
               task_status =
                 Masc_domain.AwaitingVerification
                   { assignee = "runtime-producer"
                   ; started_at = "2026-08-05T00:00:00Z"
                   ; submitted_at = Masc_domain.now_iso ()
                   ; verification_id = "vrf-runtime-named"
                   }
             }
           else task)
        backlog.tasks
    in
    W.write_backlog config { backlog with tasks };
    (match
       W.commit_verdict_r
         config
         ~authority:
           (Masc_domain.System_llm_agent { agent_run_id = "system-runtime-agent" })
         ~verdict:Masc_domain.Verdict_approved
         ~task_id:"task-001"
         ~verification_id:"vrf-runtime-named"
         ~evaluator_runtime:"judge-runtime-model"
         ()
     with
     | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
     | Ok _ -> ());
    let open Unix in
    let tm = gmtime (gettimeofday ()) in
    let month = Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) in
    let day = Printf.sprintf "%02d.jsonl" tm.tm_mday in
    let events_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) "events" in
    let event_path = Filename.concat (Filename.concat events_dir month) day in
    let event =
      Fs_compat.load_jsonl event_path
      |> List.find_opt (fun json ->
        match json with
        | `Assoc fields ->
          (match List.assoc_opt "type" fields with
           | Some (`String value) -> String.equal value "task_completion_verdict"
           | _ -> false)
        | _ -> false)
    in
    match event with
    | None -> Alcotest.fail "verdict audit event was not persisted"
    | Some json ->
      let open Yojson.Safe.Util in
      Alcotest.(check string)
        "audit names the runtime that judged"
        "judge-runtime-model"
        (json |> member "evaluator_runtime" |> to_string);
      Alcotest.(check string)
        "audit still carries the run-scoped actor"
        "system-runtime-agent"
        (json |> member "authority_actor" |> to_string))
;;

let suites =
  [ ( "judge path"
    , [ Alcotest.test_case "system LLM notes keep metadata only" `Quick
        test_system_llm_review_notes_are_metadata_only
      ; Alcotest.test_case "unreadable evidence uses structured current contract" `Quick
        test_unreadable_evidence_uses_structured_current_contract
      ; Alcotest.test_case "historical unreadable reason fields remain readable" `Quick
        test_historical_unreadable_reason_fields_remain_readable
      ; Alcotest.test_case "invalid reference rejects hidden payload" `Quick
        test_invalid_reference_snapshot_rejects_hidden_payload
      ; Alcotest.test_case "system LLM rejection reaches producer queue" `Quick
        test_system_llm_rejection_is_durably_delivered_to_producer_keeper
      ; Alcotest.test_case "system LLM rejection uses registry producer binding" `Quick
        test_system_llm_rejection_prefers_registered_producer_binding
      ; Alcotest.test_case "system LLM rejection does not derive unregistered Keeper" `Quick
        test_system_llm_rejection_does_not_derive_unregistered_keeper
      ; Alcotest.test_case "boot recovery commits without Keeper verifier" `Quick
        test_system_llm_agent_commits_without_a_keeper_verifier
      ; Alcotest.test_case "system LLM invalid contract remains pending" `Quick
        test_system_llm_agent_defers_invalid_contract_without_rejecting_task
      ; Alcotest.test_case "system LLM uses persisted request contract" `Quick
        test_system_llm_agent_uses_persisted_request_contract_snapshot
      ; Alcotest.test_case "rejected verdict audit keeps reason" `Quick
        test_rejected_verdict_audit_preserves_reason
      ; Alcotest.test_case "verdict audit names the judging runtime" `Quick
        test_verdict_audit_names_the_judging_runtime
      ] )
  ]
