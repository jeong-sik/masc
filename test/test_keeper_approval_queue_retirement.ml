open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rule_types = Keeper_approval_queue_rules_types

module Gate = Masc.Keeper_gate

module Event_queue_persistence = Keeper_event_queue_persistence
module Reaction_ledger = Masc.Keeper_reaction_ledger
module Chat_store = Masc.Keeper_chat_store

let chat_holds_approval_phase ~base_dir ~keeper_name ~approval_id ~phase =
  Chat_store.load_all ~base_dir ~keeper_name
  |> List.exists (fun (message : Chat_store.chat_message) ->
    match message.approval_lifecycle with
    | Some lifecycle ->
      String.equal lifecycle.Chat_store.approval_id approval_id
      && lifecycle.Chat_store.phase = phase
    | None -> false)
;;

(* ── A spent delivery leaves the store at the next install

   [acknowledge_wake] is how a turn's intake takes a wake: it records the
   turn start (the delivery evidence boot replay reads) and acknowledges the
   queue entry. [drop_resolution] removes the entry with no delivery
   evidence, which is what a wake that never reached a turn looks like. *)
let durable_delivery_ids ~base_path =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Error detail -> Alcotest.fail detail
  | Ok json ->
    let open Yojson.Safe.Util in
    json
    |> member "deliveries"
    |> to_list
    |> List.map (fun delivery -> delivery |> member "entry" |> member "id" |> to_string)
;;

let acknowledge_wake ~base_path ~keeper_name =
  let selection =
    match
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
    with
    | Ok (Some selection) -> selection
    | Ok None -> Alcotest.fail "no wake to acknowledge"
    | Error detail -> Alcotest.fail detail
  in
  Reaction_ledger.record_event_queue_turn_started ~base_path ~keeper_name selection.source;
  match Event_queue_persistence.ack_pending_result ~base_path ~keeper_name ~selection () with
  | Ok () -> ()
  | Error detail -> Alcotest.fail detail
;;

let check_delivery_retired ~base_path approval_id =
  Alcotest.(check bool)
    "durable store no longer holds the delivery"
    false
    (List.mem approval_id (durable_delivery_ids ~base_path));
  match AQ.approved_resolution_request ~base_path ~id:approval_id with
  | Error (Masc.Keeper_approval_queue_result.Grant_resolution_missing actual) ->
    Alcotest.(check string) "missing names the approval" approval_id actual
  | Ok _ -> Alcotest.fail "retired delivery is still readable"
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
;;

(* After retirement the queue holds nothing for the approval, so pressing the
   same decision again is [Not_found], not the silent success a retained
   delivery gave. Every caller of [resolve_with_policy] folds [Not_found] and
   [Already_resolved] into the same answer (HTTP 410 Gone on the dashboard,
   [Judgment_skipped] for the auto judge). The press writes no ledger row: the
   decision stays on the audit ledger exactly once. *)
let check_resolve_after_retirement ~base_path ~decision approval_id =
  let rows_before = resolved_rows_for_approval ~base_path approval_id in
  Alcotest.(check int) "the retired decision stays on the ledger" 1 rows_before;
  (match aq_resolve ~base_path ~id:approval_id ~decision with
   | Error (AQ.Not_found actual) ->
     Alcotest.(check string) "not found names the approval" approval_id actual
   | Ok () -> Alcotest.fail "a retired approval was resolved again"
   | Error error ->
     Alcotest.fail ("expected Not_found, got " ^ AQ.resolve_error_to_string error));
  Alcotest.(check int)
    "the second press adds no ledger row"
    rows_before
    (resolved_rows_for_approval ~base_path approval_id)
;;

let check_delivery_kept ~base_path approval_id =
  Alcotest.(check bool)
    "durable store still holds the delivery"
    true
    (List.mem approval_id (durable_delivery_ids ~base_path))
;;

let test_consumed_delivery_with_acknowledged_wake_leaves_the_store () =
  with_spent_fixture "queue-spent-delivery-retired" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "spent" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    let output_ref = store_replay_artifact ~base_path "spent replay result" in
    (match
       AQ.record_consumed_resolution_replay
         ~base_path
         ~id:approval_id
         ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref))
     with
     | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
     | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> Alcotest.fail "outcome was already recorded"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    acknowledge_wake ~base_path ~keeper_name;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "spent delivery retired" 1 report.retired_deliveries;
    Alcotest.(check bool)
      "retirement wrote the store"
      true
      (Option.is_none report.delivery_retirement_error);
    check_delivery_retired ~base_path approval_id;
    check_resolve_after_retirement
      ~base_path
      ~decision:Rule_types.Decision.Approve
      approval_id;
    (* The sidecar lost the outcome with its delivery, so the next load finds
       no outcome without a delivery. *)
    let second = reinstall_exn ~base_path in
    Alcotest.(check bool)
      "replay sidecar stays consistent"
      true
      (Option.is_none second.replay_projection_error);
    Alcotest.(check int) "nothing left to retire" 0 second.retired_deliveries)
;;

let test_replay_retirement_repairs_public_artifact_owner () =
  with_spent_fixture "queue-replay-public-owner" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "official replay" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    let store = Tool_blob_store.create ~base_path in
    let media_bytes = "%PDF-public replay bytes" in
    let media_ref = Tool_blob_store.put_durable store ~bytes:media_bytes ~mime:"application/pdf" in
    let private_ref = Tool_blob_store.put_durable store
        ~bytes:"private original MCP envelope" ~mime:"application/json" in
    let public_ref = Tool_blob_store.put_durable store
        ~mime:Tool_output.artifact_manifest_mime
        ~bytes:(Tool_output.artifact_manifest_to_json ~content:"public document result"
          ~structured_content:(Tool_output.normalized_artifact_ref_to_json media_ref)
          |> Yojson.Safe.to_string) in
    let outcome = Masc.Keeper_approval_queue_result.Replay_applied
        (replay_evidence ~retained_artifacts:[private_ref; public_ref; media_ref] public_ref) in
    (match AQ.record_consumed_resolution_replay ~base_path ~id:approval_id ~outcome with
     | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
     | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> Alcotest.fail "new replay was already recorded"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    acknowledge_wake ~base_path ~keeper_name;
    let sidecar = AQ.For_testing.replay_results_store_path ~base_path in
    let sidecar_before = Fs_compat.load_file sidecar in
    let chat_path = Chat_store.chat_path ~base_dir:base_path ~keeper_name in
    let original_chat = Fs_compat.load_file chat_path in
    (* The effect and wake are already settled. An unavailable transcript
       must leave the replay result's existing owner in place. *)
    Chat_store.purge_transcript chat_path ~remove:Unix.unlink;
    Unix.mkdir chat_path 0o700;
    let failed = reinstall_exn ~base_path in
    Alcotest.(check int) "chat failure retains the sidecar owner" 0 failed.retired_deliveries;
    Alcotest.(check int) "repair never replays the consumed service" 0 failed.replayed_deliveries;
    (match failed.delivery_retirement_error with
     | Some error -> Alcotest.(check string) "retirement exposes the failed owner path" chat_path error.path
     | None -> Alcotest.fail "chat owner failure was hidden");
    check_delivery_kept ~base_path approval_id;
    Alcotest.(check string) "failed handoff preserves exact replay sidecar"
      sidecar_before (Fs_compat.load_file sidecar);
    Chat_store.purge_transcript chat_path ~remove:Unix.rmdir;
    Fs_compat.save_file chat_path original_chat;
    let repaired = reinstall_exn ~base_path in
    Alcotest.(check int) "durable chat root permits retirement" 1 repaired.retired_deliveries;
    Alcotest.(check int) "successful repair does not replay the service" 0 repaired.replayed_deliveries;
    Alcotest.(check bool) "repair clears the retirement diagnostic" true
      (Option.is_none repaired.delivery_retirement_error);
    check_delivery_retired ~base_path approval_id;
    let chat_refs = Chat_store.load_all ~base_dir:base_path ~keeper_name
      |> List.filter_map (fun message -> Option.bind message.Chat_store.approval_lifecycle
          (fun lifecycle -> lifecycle.artifact_ref)) in
    Alcotest.(check bool) "chat owns the exact public manifest" true
      (List.exists (fun (reference : Tool_output.artifact_ref) -> reference.sha256 = public_ref.sha256) chat_refs);
    Alcotest.(check bool) "chat does not expose the private original root" false
      (List.exists (fun (reference : Tool_output.artifact_ref) -> reference.sha256 = private_ref.sha256) chat_refs);
    (* Official sessions can outlive the audit window. The canonical chat
       ledger remains a root even with an mtime far before that window. *)
    Unix.utimes chat_path 0.0 0.0;
    ignore (Server_runtime_startup_maintenance.prune_shared_jsonl_stores
      ~days:1 ~masc_root:(Common.masc_dir_from_base_path ~base_path));
    Alcotest.(check bool) "audit retention does not remove canonical chat" true
      (Sys.file_exists chat_path);
    for _pass = 1 to 2 do
      match Tool_blob_maintenance.run ~base_path ~scope:Server_tool_blob_scope.scope
          ~mode:Tool_blob_maintenance.Delete_previous_candidates with
      | Ok report -> Alcotest.(check (list string)) "complete fixture GC scope" [] report.unclassified
      | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
    done;
    let retained reference expected = match Tool_blob_store.fetch store ~sha256:reference.Tool_output.sha256 with
      | Ok (Some bytes) -> Alcotest.(check string) "public bytes survive sidecar retirement" expected bytes
      | Ok None -> Alcotest.fail "retirement orphaned public replay bytes"
      | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
    retained media_ref media_bytes;
    (match Tool_blob_store.fetch store ~sha256:public_ref.sha256 with
     | Ok (Some _) -> ()
     | Ok None -> Alcotest.fail "chat-owned manifest was collected"
     | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error));
    (match Tool_blob_store.fetch store ~sha256:private_ref.sha256 with
     | Ok None -> ()
     | Ok (Some _) -> Alcotest.fail "public ownership retained a private original"
     | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)))
;;

let test_replay_retirement_confirms_visible_existing_rows () =
  List.iter (fun correction ->
    with_spent_fixture (if correction then "queue-confirm-correction" else "queue-confirm-replay")
      (fun ~base_path ~keeper_name ->
        let input = `Assoc [ "target", `String "visible unconfirmed replay" ] in
        let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
        consume_grant_exn ~base_path ~keeper_name ~input approval_id;
        let output_ref = store_replay_artifact ~base_path "canonical public result" in
        let outcome = Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref) in
        (match AQ.record_consumed_resolution_replay ~base_path ~id:approval_id ~outcome with
         | Ok _ -> ()
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
        let project outcome = match AQ.ensure_replay_chat_projection ~base_path ~keeper_name
            ~approval_id ~tool_name:(Some "external-effect") ~outcome with
          | Ok () -> () | Error detail -> Alcotest.fail detail in
        if correction then project (Masc.Keeper_approval_queue_result.Replay_failed
          (replay_evidence (store_replay_artifact ~base_path "stale projection")));
        let chat_path = Chat_store.chat_path ~base_dir:base_path ~keeper_name in
        let before = Fs_compat.load_file chat_path in
        project outcome;
        let complete = Fs_compat.load_file chat_path in
        let suffix = String.sub complete (String.length before) (String.length complete - String.length before) in
        Alcotest.(check bool) "fixture produced the canonical replay row" true (suffix <> "");
        Chat_store.purge_transcript chat_path ~remove:Unix.unlink;
        Fs_compat.save_file chat_path before;
        let failed_append : Fs_compat.durable_append_io_for_testing =
          { write = Unix.write
          ; ftruncate = (fun _ _ -> raise (Unix.Unix_error (Unix.EIO, "ftruncate", "fixture rollback")))
          ; fsync = (fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "fixture append"))) } in
        (match Fs_compat.reconcile_private_file_durable_locked_with_append_io_for_testing
            ~append_io:failed_append chat_path
            (fun _ -> Fs_compat.Append_confirmed (suffix, ())) with
         | Fs_compat.Private_file_failed _ | Private_file_failed_with_cleanup_failure _ -> ()
         | Private_file_succeeded _ | Private_file_succeeded_with_cleanup_failure _ ->
           Alcotest.fail "fixture failed to create an unconfirmed append");
        Alcotest.(check string) "failed rollback leaves the complete row visible"
          complete (Fs_compat.load_file chat_path);
        acknowledge_wake ~base_path ~keeper_name;
        let sidecar = AQ.For_testing.replay_results_store_path ~base_path in
        let sidecar_before = Fs_compat.load_file sidecar in
        let install append_io =
          AQ.For_testing.reset_runtime_state ();
          match AQ.For_testing.install_persistence_with_replay_confirmation_io ~append_io ~base_path with
          | Ok report -> report
          | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error) in
        let confirmations = ref 0 in
        let confirmation_io : Fs_compat.durable_append_io_for_testing =
          { write = Unix.write; ftruncate = Unix.ftruncate
          ; fsync = (fun _ -> incr confirmations;
              raise (Unix.Unix_error (Unix.EIO, "fsync", "fixture confirmation"))) } in
        let failed = install confirmation_io in
        Alcotest.(check bool) "existing row requires data confirmation" true (!confirmations > 0);
        Alcotest.(check int) "unconfirmed existing row retains sidecar" 0 failed.retired_deliveries;
        Alcotest.(check bool) "confirmation failure is reported" true
          (Option.is_some failed.delivery_retirement_error);
        Alcotest.(check string) "confirmation failure leaves exact sidecar"
          sidecar_before (Fs_compat.load_file sidecar);
        check_delivery_kept ~base_path approval_id;
        confirmations := 0;
        let confirmed : Fs_compat.durable_append_io_for_testing =
          { write = Unix.write; ftruncate = Unix.ftruncate
          ; fsync = (fun fd ->
              incr confirmations;
              let visible_sidecar = In_channel.with_open_bin sidecar In_channel.input_all in
              Alcotest.(check string) "old owner remains until data sync"
                sidecar_before visible_sidecar;
              Unix.fsync fd) } in
        let repaired = install confirmed in
        Alcotest.(check bool) "retry confirms the held data descriptor" true (!confirmations > 0);
        Alcotest.(check int) "confirmed row permits retirement" 1 repaired.retired_deliveries;
        Alcotest.(check int) "confirmation retry does not replay service" 0 repaired.replayed_deliveries;
        Alcotest.(check bool) "confirmation retry clears diagnostic" true
          (Option.is_none repaired.delivery_retirement_error);
        Alcotest.(check string) "confirmation neither rewrites nor duplicates the row"
          complete (Fs_compat.load_file chat_path);
        check_delivery_retired ~base_path approval_id))
    [ false; true ]
;;

let test_consumed_delivery_with_queued_wake_survives_a_restart () =
  with_spent_fixture "queue-spent-delivery-wake-queued" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "wake-queued" ] in
    let approval_id, resolution = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "queued wake keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    (match AQ.approved_resolution_request ~base_path ~id:approval_id with
     | Ok None -> ()
     | Ok (Some _) -> Alcotest.fail "consumed grant reappeared"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    Alcotest.(check bool)
      "wake is still queued"
      true
      (Option.is_some (durable_resolution_opt ~base_path ~keeper_name ~approval_id));
    drop_resolution ~base_path ~keeper_name resolution)
;;

let test_unconsumed_delivery_without_a_wake_survives_and_replays () =
  with_spent_fixture "queue-unconsumed-delivery-kept" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "unconsumed" ] in
    let approval_id, resolution = approve_with_wake ~base_path ~keeper_name ~input in
    drop_resolution ~base_path ~keeper_name resolution;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "unconsumed delivery is not retired" 0 report.retired_deliveries;
    Alcotest.(check int) "unconsumed delivery replayed" 1 report.replayed_deliveries;
    (match AQ.approved_resolution_request ~base_path ~id:approval_id with
     | Ok (Some _) -> ()
     | Ok None -> Alcotest.fail "restart consumed the grant"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    let replayed =
      durable_resolution_opt ~base_path ~keeper_name ~approval_id
      |> require_some "replay did not queue the wake again"
    in
    drop_resolution ~base_path ~keeper_name replayed)
;;

(* A rejection grants nothing, so it is spent once its wake was delivered and
   left the queue. One whose wake never reached a turn is still owed a
   delivery: it is kept and boot replay sends it again. *)
let test_rejection_leaves_the_store_once_its_wake_was_delivered () =
  with_spent_fixture "queue-spent-rejection" (fun ~base_path ~keeper_name ->
    let reject = Rule_types.Decision.Reject "not this one" in
    let delivered_id, _ =
      resolve_with_wake
        ~base_path
        ~keeper_name
        ~input:(`Assoc [ "target", `String "delivered" ])
        ~decision:reject
    in
    acknowledge_wake ~base_path ~keeper_name;
    let undelivered_id, undelivered =
      resolve_with_wake
        ~base_path
        ~keeper_name
        ~input:(`Assoc [ "target", `String "undelivered" ])
        ~decision:reject
    in
    drop_resolution ~base_path ~keeper_name undelivered;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "delivered rejection retired" 1 report.retired_deliveries;
    Alcotest.(check int) "undelivered rejection replayed" 1 report.replayed_deliveries;
    check_delivery_retired ~base_path delivered_id;
    check_resolve_after_retirement ~base_path ~decision:reject delivered_id;
    check_delivery_kept ~base_path undelivered_id;
    let replayed =
      durable_resolution_opt ~base_path ~keeper_name ~approval_id:undelivered_id
      |> require_some "undelivered rejection was not sent again"
    in
    drop_resolution ~base_path ~keeper_name replayed)
;;

(* A direct operation waiting on the approval observes the delivery when it
   resumes; a missing one fails that operation and stops the Keeper's other
   Gate waits. *)
let defer_direct_gate_on ~base_path ~keeper_name ~approval_id =
  let module Execution = Keeper_semantic_execution in
  let module Operation = Keeper_chat_operation in
  let string_ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let store_ok = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Keeper_chat_operation_store.error_to_string error)
  in
  let path =
    Keeper_chat_operation_store.path_for_keeper
      ~keepers_runtime_dir:
        (Masc.Workspace.keepers_runtime_dir (Masc.Workspace.default_config base_path))
      ~keeper_name
  in
  ensure_dir (Filename.dirname path);
  let store = Keeper_chat_operation_store.open_or_create ~path |> store_ok in
  Fun.protect
    ~finally:(fun () -> Keeper_chat_operation_store.close store |> store_ok)
    (fun () ->
       let operation_id = Operation.Operation_id.of_string "gate-wait-op" |> string_ok in
       let input =
         match Operation.canonical_json (`Assoc [ "message", `String "approve first" ]) with
         | Ok input -> input
         | Error _ -> Alcotest.fail "invalid canonical input fixture"
       in
       ignore
         (Keeper_chat_operation_queue.submit
            store
            ~now:10.
            ~operation_id
            ~source:(`Assoc [ "channel", `String "dashboard" ])
            ~input
          |> store_ok);
       let operation =
         match Keeper_chat_operation_queue.claim_next store ~now:11. |> store_ok with
         | Some operation -> operation
         | None -> Alcotest.fail "gate operation was not queued"
       in
       let trace_id = Keeper_id.Trace_id.of_string "gate-wait-trace" |> string_ok in
       let checkpoint =
         match
           Keeper_checkpoint_ref.of_persisted
             ~trace_id
             ~turn_count:3
             ~sha256:(Agent_core_sha256.digest_string "gate-wait-checkpoint")
         with
         | Ok reference -> reference
         | Error _ -> Alcotest.fail "checkpoint fixture rejected"
       in
       let obligation =
         Execution.gate_obligation
           ~approval_id
           ~tool_name:"external-effect"
           ~input_hash:(Agent_core_sha256.digest_string "tool input")
         |> string_ok
       in
       let waiting =
         Execution.gate_wait
           ~checkpoint
           ~obligations:[ obligation ]
         |> string_ok
       in
       ignore
         (Keeper_chat_gate_wait.defer_direct_gate
            store
            ~now:12.
            ~operation_id
            ~execution_digest:operation.execution_digest
            ~waiting
          |> store_ok))
;;

let test_consumed_delivery_named_by_a_gate_wait_survives () =
  with_spent_fixture "queue-spent-delivery-gate-wait" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "gate-wait" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    defer_direct_gate_on ~base_path ~keeper_name ~approval_id;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "gate wait keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    match AQ.observe_waiting_request ~base_path ~id:approval_id with
    | Ok (Some { AQ.waiting_decision = Some Rule_types.Decision.Approve; _ }) -> ()
    | Ok _ -> Alcotest.fail "the waiting operation lost its decision"
    | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error))
;;

module Exact_request = Masc.Keeper_approval_request_fingerprint
module Original_owner = Masc.Lane_addon_tool_request_owner
module Original_progress = Masc.Lane_addon_request_progress
module Original_approval = Masc.Lane_addon_request_approval
module Original_store = Masc.Lane_addon_store
module Queue_result = Masc.Keeper_approval_queue_result

let exact_request_of_entry (entry : Rule_types.pending_approval) =
  match Exact_request.exact_request ~base_path:entry.audit_base_path
      ~keeper_name:entry.keeper_name ~operation:entry.tool_name ~input:entry.input
      ~origin:entry.origin ~task_id:entry.task_id ~goal_id:entry.goal_id
      ~continuation_channel:entry.continuation_channel with
  | Ok request -> request
  | Error detail -> Alcotest.fail detail
;;

let exact_lookup ?approval_id request =
  match AQ.observe_exact_request ?approval_id request with
  | Ok result -> result
  | Error error -> Alcotest.fail (Queue_result.storage_error_to_string error)
;;

let exact_found request =
  match exact_lookup request with
  | Queue_result.Exact_found observation -> observation
  | Queue_result.Exact_absent | Queue_result.Exact_ambiguous _
  | Queue_result.Known_approval_missing _ | Queue_result.Known_approval_mismatch _ ->
    Alcotest.fail "expected one exact queue observation"
;;

let check_exact_state label expected request =
  let observed = exact_found request in
  Alcotest.(check bool) label true (observed.exact_state = expected);
  Alcotest.(check string) "original complete input hash is preserved"
    (Exact_request.input_hash request) observed.exact_request.input_hash
;;

let test_exact_lookup_preserves_all_states_and_known_identity () =
  with_spent_fixture "queue-exact-state" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "exact-state"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let request = exact_request_of_entry (pending_entry_exn approval_id) in
    check_exact_state "pending observed" Queue_result.Exact_pending request;
    (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    check_exact_state "approval is still unconsumed"
      (Queue_result.Exact_approved Unspent) request;
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    check_exact_state "consumed without result remains unknown"
      (Queue_result.Exact_approved (Spent None)) request;
    let artifact = store_replay_artifact ~base_path "exact durable replay evidence" in
    let outcome = Queue_result.Replay_indeterminate (replay_evidence artifact) in
    (match AQ.record_consumed_resolution_replay ~base_path ~id:approval_id ~outcome with
     | Ok result -> Alcotest.(check bool) "actual replay result recorded" true
         (result = Queue_result.Replay_recorded)
     | Error error -> Alcotest.fail (Queue_result.grant_error_to_string error));
    check_exact_state "complete consumed outcome preserved"
      (Queue_result.Exact_approved (Spent (Some outcome))) request;
    let rejected_id = submit ~base_path ~keeper_name
        ~input:(`Assoc ["target", `String "rejected"]) in
    let rejected_request = exact_request_of_entry (pending_entry_exn rejected_id) in
    (match aq_resolve ~base_path ~id:rejected_id ~decision:(Rule_types.Decision.Reject "declined") with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    check_exact_state "rejection stays a rejection"
      (Queue_result.Exact_rejected "declined") rejected_request;
    (* A real new submit after consumption creates another exact row. Lookup
       must retain that ambiguity rather than silently picking the pending one. *)
    let next_id = submit ~base_path ~keeper_name ~input in
    let ids = List.sort String.compare [approval_id; next_id] in
    Alcotest.(check bool) "unlinked lookup sees both exact rows" true
      (exact_lookup request = Queue_result.Exact_ambiguous ids);
    Alcotest.(check bool) "known exact ID does not hide duplicate row" true
      (exact_lookup ~approval_id request = Queue_result.Exact_ambiguous ids);
    Alcotest.(check bool) "known foreign request retains matching evidence" true
      (exact_lookup ~approval_id:rejected_id request =
        Queue_result.Known_approval_mismatch
          {approval_id = rejected_id; matching_approval_ids = ids});
    Alcotest.(check bool) "known missing ID does not choose another row" true
      (exact_lookup ~approval_id:"appr_missing_exact_fixture" request =
        Queue_result.Known_approval_missing
          {approval_id = "appr_missing_exact_fixture"; matching_approval_ids = ids});
    let before = durable_delivery_ids ~base_path in
    ignore (exact_lookup request);
    Alcotest.(check (list string)) "lookup does not replace resolved requests"
      before (durable_delivery_ids ~base_path))
;;

let test_exact_lookup_requires_healthy_installed_store () =
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> AQ.For_testing.reset_runtime_state (); cleanup_dir base_path)
    (fun () ->
      AQ.For_testing.reset_runtime_state ();
      let request = match Exact_request.exact_request ~base_path ~keeper_name:"exact-health"
          ~operation:"external-effect" ~input:(`Assoc [])
          ~origin:Keeper_approval_origin.unavailable ~task_id:None ~goal_id:None
          ~continuation_channel:(Keeper_continuation_channel.unrouted "no originating connector") with
        | Ok value -> value | Error detail -> Alcotest.fail detail in
      let unavailable label = match AQ.observe_exact_request request with
        | Error _ -> () | Ok _ -> Alcotest.fail label in
      unavailable "uninstalled store became authoritative absence";
      ignore (install_exn ~base_path);
      Alcotest.(check bool) "installed empty store establishes absence" true
        (exact_lookup request = Queue_result.Exact_absent);
      AQ.For_testing.with_unavailable_workspace ~base_path (fun () ->
        unavailable "unavailable store became absence");
      let path = AQ.For_testing.replay_results_store_path ~base_path in
      ensure_dir (Filename.dirname path);
      Out_channel.with_open_text path (fun channel -> output_string channel "{");
      let report = reinstall_exn ~base_path in
      Alcotest.(check bool) "actual replay sidecar corruption was observed" true
        (Option.is_some report.replay_projection_error);
      unavailable "unreadable replay evidence became absence")
;;

let original_store ~base_path =
  Original_store.create ~root:(Original_store.directory
    ~masc_dir:(Config_dir_resolver.masc_root ~base_path))
;;

let owner_result = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Original_owner.error_to_string error)
;;

let owner_advance ~store ~expected event =
  match Original_owner.advance ~store ~expected ~event with
  | Ok (Original_owner.Stored value | Original_owner.Already_stored value) -> value
  | Ok (Original_owner.Unconfirmed detail) -> Alcotest.fail detail
  | Error error -> Alcotest.fail (Original_owner.update_error_to_string error)
;;

let retain_approval_reader ~base_path ~request_id ~request ~approval_id =
  let store = original_store ~base_path in
  let scope = Original_approval.scope in
  Original_owner.retain ~store ~scope ~request_id
    ~installation_id:(Original_owner.installation_id (Original_owner.Manual "queue-fixture"))
    ~package_id:"queue-fixture" ~tool:"read" ~summary:(`Assoc [])
    ~request:(`Assoc ["fixture", `String request_id]) |> owner_result;
  let retained = Original_owner.load ~store ~scope ~request_id |> owner_result
      |> require_some "retained original is absent" in
  let intent = match Original_approval.intent ~request_id
      ~request_digest:retained.request_digest ~request with
    | Ok value -> value | Error detail -> Alcotest.fail detail in
  let retained = owner_advance ~store ~expected:retained
      (Original_progress.Approval_intended intent) in
  let retained = match approval_id with
    | None -> retained
    | Some id ->
      let waiting = match Original_approval.wait intent ~approval_id:id
          ~input_hash:(Exact_request.input_hash request) with
        | Ok value -> value | Error detail -> Alcotest.fail detail in
      owner_advance ~store ~expected:retained (Original_progress.Approval_wait_retained waiting)
  in
  store, retained
;;

let test_exact_scalar_identity_survives_real_submit_and_original_store () =
  with_spent_fixture "queue-exact-scalars" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["count", `Float 1.; "target", `String "exact-scalars"] in
    let integer_input = `Assoc ["count", `Int 1; "target", `String "exact-scalars"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let entry = pending_entry_exn approval_id in
    let request = exact_request_of_entry entry in
    Alcotest.(check string) "exact capture uses the real submitted hash"
      entry.input_hash (Exact_request.input_hash request);
    let matches ~input ~input_hash =
      Exact_request.matches_entry request ~base_path:entry.audit_base_path
        ~keeper_name:entry.keeper_name ~operation:entry.tool_name ~input ~input_hash
        ~origin:entry.origin ~task_id:entry.task_id ~goal_id:entry.goal_id
        ~continuation_channel:entry.continuation_channel in
    Alcotest.(check bool) "actual queue entry matches" true
      (matches ~input:entry.input ~input_hash:entry.input_hash);
    Alcotest.(check bool) "complete input cannot borrow another scalar's hash" false
      (matches ~input:integer_input ~input_hash:entry.input_hash);
    Alcotest.(check bool) "entry hash cannot be forged" false
      (matches ~input:entry.input ~input_hash:(String.make 64 'f'));
    let integer_id = submit ~base_path ~keeper_name ~input:integer_input in
    Alcotest.(check bool) "real submission keeps float and integer requests distinct" false
      (String.equal approval_id integer_id);
    let store, retained = retain_approval_reader ~base_path
        ~request_id:"original-exact-scalars" ~request ~approval_id:(Some approval_id) in
    (* This reads the actual store record after its canonical envelope has been
       serialized. The waiting hash came from submit, not a synthetic matcher. *)
    let record = Original_owner.load_record ~store ~scope:retained.scope
        ~request_id:retained.request_id |> owner_result
        |> require_some "persisted scalar original is absent" in
    let restored_intent, waiting = match Original_progress.approval (Original_owner.Record.progress record) with
      | Some (Original_progress.Waiting_for_approval (intent, waiting)) ->
        intent, waiting
      | None | Some (Original_progress.Intent_pending _) ->
        Alcotest.fail "original store lost its exact waiting link" in
    let restored = Original_approval.request restored_intent in
    Alcotest.(check bool) "original store preserves the complete scalar identity" true
      (Exact_request.equal_exact_request request restored);
    Alcotest.(check bool) "original store preserves Float 1.0" true
      (Yojson.Safe.equal input (Exact_request.input restored));
    Alcotest.(check string) "persisted wait keeps the actual submission hash"
      entry.input_hash (Original_approval.wait_input_hash waiting);
    ignore (reinstall_exn ~base_path);
    let reloaded_entry = pending_entry_exn approval_id in
    Alcotest.(check bool) "queue reinstall preserves Float 1.0" true
      (Yojson.Safe.equal input reloaded_entry.input);
    Alcotest.(check string) "queue reinstall preserves submitted fingerprint"
      entry.input_hash reloaded_entry.input_hash;
    let actual_wait = match Original_approval.wait restored_intent ~approval_id
        ~input_hash:reloaded_entry.input_hash with
      | Ok wait -> wait | Error detail -> Alcotest.fail detail in
    Alcotest.(check bool) "real reloaded queue hash recreates the persisted wait" true
      (Original_approval.equal_wait waiting actual_wait);
    let check_found label = function
      | Queue_result.Exact_found observed ->
        Alcotest.(check string) label approval_id observed.exact_approval_id;
        Alcotest.(check bool) "lookup does not decide the request" true
          (observed.exact_state = Queue_result.Exact_pending)
      | Queue_result.Exact_absent | Queue_result.Exact_ambiguous _
      | Queue_result.Known_approval_missing _ | Queue_result.Known_approval_mismatch _ ->
        Alcotest.fail "submitted float request was not found exactly" in
    check_found "unlinked lookup finds the actual float row" (exact_lookup restored);
    check_found "known-ID lookup finds the actual float row"
      (exact_lookup ~approval_id restored);
    Alcotest.(check bool) "integer ID cannot redirect the float request" true
      (exact_lookup ~approval_id:integer_id restored =
        Queue_result.Known_approval_mismatch
          {approval_id=integer_id; matching_approval_ids=[approval_id]}))
;;

(* The originals leave the store as an operator removes them: the owner
   directory goes. *)
let remove_originals ~store =
  cleanup_dir (Filename.concat (Original_store.root store) Original_store.tool_request_owners_directory)
;;

let test_unlinked_original_intent_keeps_rejected_delivery () =
  with_spent_fixture "queue-unlinked-original" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "unlinked-original"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let request = exact_request_of_entry (pending_entry_exn approval_id) in
    let store, _ = retain_approval_reader ~base_path
        ~request_id:"unlinked-original" ~request ~approval_id:None in
    (match aq_resolve ~base_path ~id:approval_id ~decision:(Rule_types.Decision.Reject "declined") with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    acknowledge_wake ~base_path ~keeper_name;
    let kept = reinstall_exn ~base_path in
    Alcotest.(check int) "intent before wait link preserves rejection" 0 kept.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    check_exact_state "lost link recovers original rejected decision"
      (Queue_result.Exact_rejected "declined") request;
    remove_originals ~store;
    let retired = reinstall_exn ~base_path in
    Alcotest.(check int) "removing the actual original releases its reader" 1 retired.retired_deliveries;
    check_delivery_retired ~base_path approval_id;
    Alcotest.(check bool) "known retired approval remains missing, not new intent" true
      (exact_lookup ~approval_id request = Queue_result.Known_approval_missing
        {approval_id; matching_approval_ids = []}))
;;

let test_linked_original_keeps_consumed_delivery_for_gone_keeper () =
  with_spent_fixture "queue-linked-original" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "linked-original"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let request = exact_request_of_entry (pending_entry_exn approval_id) in
    let store, _ = retain_approval_reader ~base_path
        ~request_id:"linked-original" ~request ~approval_id:(Some approval_id) in
    (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    (match Masc.Keeper_meta_store.remove_snapshot (Masc.Workspace.default_config base_path)
        ~name:keeper_name with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let kept = reinstall_exn ~base_path in
    Alcotest.(check int) "live original precedes Keeper_gone" 0 kept.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    check_exact_state "consumed without outcome is not replayable"
      (Queue_result.Exact_approved (Spent None)) request;
    remove_originals ~store;
    let retired = reinstall_exn ~base_path in
    Alcotest.(check int) "gone Keeper delivery retires after original leaves" 1 retired.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

let test_unreadable_original_inventory_keeps_spent_deliveries () =
  with_spent_fixture "queue-original-unavailable" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "unreadable-original"] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    let store = original_store ~base_path in
    (match Original_store.save_tool_request_owner store ~scope:Original_approval.scope
        ~request_id:"broken-original" (`Assoc []) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "malformed original cannot prove no readers" 0 report.retired_deliveries;
    Alcotest.(check bool) "retirement reports original inventory failure" true
      (Option.is_some report.delivery_retirement_error);
    check_delivery_kept ~base_path approval_id)
;;

(* Only one scope of originals can name an approval, so a malformed record of
   another says nothing about who still reads a decision. *)
let test_unreadable_original_of_another_scope_releases_spent_deliveries () =
  with_spent_fixture "queue-other-original-unavailable" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "other-original"] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    (match Original_store.save_tool_request_owner (original_store ~base_path)
        ~scope:"another-scope" ~request_id:"broken-original" (`Assoc []) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "the spent delivery is retired" 1 report.retired_deliveries;
    Alcotest.(check bool) "the other scope reports no failure" true
      (Option.is_none report.delivery_retirement_error);
    check_delivery_retired ~base_path approval_id)
;;

(* #38541: a delivery is the decision's only durable copy until its
   [Resolved] row is confirmed on the audit ledger. *)
let durable_delivery_ledger ~base_path approval_id =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Error detail -> Alcotest.fail detail
  | Ok json ->
    let open Yojson.Safe.Util in
    json
    |> member "deliveries"
    |> to_list
    |> List.find_map (fun delivery ->
      if String.equal (delivery |> member "entry" |> member "id" |> to_string) approval_id
      then Some (delivery |> member "ledger" |> to_string)
      else None)
;;

(* The durable state a process leaves when it stops after the [Resolved]
   append and before the delivery was stored as recorded. *)
let forget_ledger_confirmation ~base_path approval_id =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Error detail -> Alcotest.fail detail
  | Ok (`Assoc fields) ->
    let open Yojson.Safe.Util in
    let unconfirm delivery =
      if String.equal (delivery |> member "entry" |> member "id" |> to_string) approval_id
      then
        match delivery with
        | `Assoc delivery_fields ->
          `Assoc (("ledger", `String "append_pending") :: List.remove_assoc "ledger" delivery_fields)
        | _ -> Alcotest.fail "delivery must be an object"
      else delivery
    in
    let deliveries = List.assoc "deliveries" fields |> to_list |> List.map unconfirm in
    write_pending_snapshot
      ~base_path
      (`Assoc (("deliveries", `List deliveries) :: List.remove_assoc "deliveries" fields))
  | Ok _ -> Alcotest.fail "snapshot must be an object"
;;

let fail_audit_appends () =
  Keeper_approval.Audit.For_testing.reset_store ();
  Keeper_approval.Audit.For_testing.set_append_jsonl (fun _path _json ->
    raise (Sys_error "audit disk full"))
;;

let test_install_confirms_an_appended_resolution_without_a_second_row () =
  Keeper_approval.Audit.For_testing.reset_store ();
  with_spent_fixture "queue-ledger-crash-after-append" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "ledger-crash" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    Alcotest.(check (option string)) "a confirmed append is stored as recorded"
      (Some "recorded") (durable_delivery_ledger ~base_path approval_id);
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    forget_ledger_confirmation ~base_path approval_id;
    Alcotest.(check int) "the crashed attempt left one row" 1
      (resolved_rows_for_approval ~base_path approval_id);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "retry found the row" 0 (List.length report.ledger_retry_failures);
    Alcotest.(check int) "retry did not append a second row" 1
      (resolved_rows_for_approval ~base_path approval_id);
    Alcotest.(check int) "confirmed spent delivery retired" 1 report.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

let test_unrecorded_resolution_is_never_retired_until_appended_once () =
  Fun.protect ~finally:Keeper_approval.Audit.For_testing.reset_store (fun () ->
    Keeper_approval.Audit.For_testing.reset_store ();
    with_spent_fixture "queue-ledger-append-failed" (fun ~base_path ~keeper_name ->
      let input = `Assoc [ "target", `String "ledger-failed" ] in
      let approval_id = submit ~base_path ~keeper_name ~input in
      fail_audit_appends ();
      (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
       | Ok () -> ()
       | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
      Keeper_approval.Audit.For_testing.reset_store ();
      Alcotest.(check (option string)) "a failed append stays unconfirmed"
        (Some "append_pending") (durable_delivery_ledger ~base_path approval_id);
      Alcotest.(check int) "the failed append wrote no row" 0
        (resolved_rows_for_approval ~base_path approval_id);
      consume_grant_exn ~base_path ~keeper_name ~input approval_id;
      acknowledge_wake ~base_path ~keeper_name;
      (match
         Masc.Keeper_meta_store.remove_snapshot
           (Masc.Workspace.default_config base_path)
           ~name:keeper_name
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      (* Spent on every other count, and its Keeper is gone, but the ledger
         still lacks the decision. *)
      fail_audit_appends ();
      let failed = reinstall_exn ~base_path in
      Keeper_approval.Audit.For_testing.reset_store ();
      Alcotest.(check (list string)) "the failed retry is reported" [ approval_id ]
        (List.map
           (fun (failure : Masc.Keeper_approval_queue_result.delivery_replay_failure) ->
              failure.approval_id)
           failed.ledger_retry_failures);
      Alcotest.(check int) "an unconfirmed delivery is not retired" 0 failed.retired_deliveries;
      check_delivery_kept ~base_path approval_id;
      Alcotest.(check (option string)) "it stays unconfirmed"
        (Some "append_pending") (durable_delivery_ledger ~base_path approval_id);
      let recovered = reinstall_exn ~base_path in
      Alcotest.(check int) "the retry succeeded" 0 (List.length recovered.ledger_retry_failures);
      Alcotest.(check int) "the retry appended the row once" 1
        (resolved_rows_for_approval ~base_path approval_id);
      Alcotest.(check int) "only then is the delivery retired" 1 recovered.retired_deliveries;
      check_delivery_retired ~base_path approval_id;
      let again = reinstall_exn ~base_path in
      Alcotest.(check int) "a later install writes nothing more" 1
        (resolved_rows_for_approval ~base_path approval_id);
      Alcotest.(check int) "nothing left to retire" 0 again.retired_deliveries))
;;

(* A Keeper whose meta exists but whose queue has no durable state cannot say
   whether a wake is queued, so the row is kept. Once the meta is gone too the
   delivery has no reader, the same rule [Hitl_recipient_absent] applies. *)
let test_absent_queue_keeps_the_delivery_until_the_keeper_is_gone () =
  with_spent_fixture "queue-spent-delivery-absent-queue" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "absent-queue" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    let keeper_dir =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name
    in
    List.iter
      (fun name ->
         let path = Filename.concat keeper_dir name in
         if Sys.file_exists path then Sys.remove path)
      [ Event_queue_persistence.snapshot_filename
      ; Event_queue_persistence.transition_wal_filename
      ];
    (match Event_queue_persistence.durable_state_exists_result ~base_path ~keeper_name with
     | Ok false -> ()
     | Ok true -> Alcotest.fail "fixture left the queue in place"
     | Error detail -> Alcotest.fail detail);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "absent queue keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    (match
       Masc.Keeper_meta_store.remove_snapshot
         (Masc.Workspace.default_config base_path)
         ~name:keeper_name
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let gone = reinstall_exn ~base_path in
    Alcotest.(check int) "delivery of a gone Keeper retired" 1 gone.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

(* #39025 retires two Keeper meta keys. A live meta file that still carries
   one fails the current-schema decode ("unknown fields ... runtime reset
   required") until the operator strips it. The fixture adds a key the decoder
   does not know, which puts the file in the same state. *)
let make_meta_not_current ~base_path ~keeper_name =
  let config = Masc.Workspace.default_config base_path in
  let path = Masc.Keeper_types_profile.keeper_meta_path config keeper_name in
  (match Yojson.Safe.from_file path with
   | `Assoc fields ->
     Yojson.Safe.to_file path (`Assoc (("retired_meta_key", `Bool true) :: fields))
   | other ->
     Alcotest.failf "keeper meta fixture is not an object: %s" (Yojson.Safe.to_string other));
  match Masc.Keeper_meta_store.read_meta_presence config keeper_name with
  | Ok (Masc.Keeper_meta_store.Meta_not_current _) -> ()
  | Ok (Masc.Keeper_meta_store.Meta_present _) ->
    Alcotest.fail "fixture meta still decodes as current"
  | Ok Masc.Keeper_meta_store.Meta_absent -> Alcotest.fail "fixture meta file is gone"
  | Error detail -> Alcotest.fail detail
;;

(* A meta file that does not decode as the current schema still names a
   Keeper; the boot path re-materialises it after this install. An approved
   decision whose wake is still queued keeps its delivery, so the wake finds
   its resolution when the Keeper takes it. Only a missing meta file retires
   the delivery. *)
let test_not_current_meta_keeps_the_delivery_until_the_meta_file_is_gone () =
  with_spent_fixture "queue-delivery-meta-not-current" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "meta-not-current" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    make_meta_not_current ~base_path ~keeper_name;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "not-current meta keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    (match AQ.approved_resolution_request ~base_path ~id:approval_id with
     | Ok (Some _) -> ()
     | Ok None -> Alcotest.fail "restart consumed the grant"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    (match
       Masc.Keeper_meta_store.remove_snapshot
         (Masc.Workspace.default_config base_path)
         ~name:keeper_name
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let gone = reinstall_exn ~base_path in
    Alcotest.(check int) "delivery of a gone Keeper retired" 1 gone.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

(* Boot replay of a decision whose wake never reached the queue, owed to a
   Keeper whose meta file is present but not current: the enqueue is a
   delivery failure that keeps the delivery, not an absent recipient that
   retires it. Once the meta decodes again the next boot sends the wake. *)
let test_replay_to_a_not_current_meta_fails_and_keeps_the_delivery () =
  with_spent_fixture "queue-replay-meta-not-current" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "replay-meta-not-current" ] in
    let approval_id, resolution = approve_with_wake ~base_path ~keeper_name ~input in
    drop_resolution ~base_path ~keeper_name resolution;
    make_meta_not_current ~base_path ~keeper_name;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "not retired at install" 0 report.retired_deliveries;
    Alcotest.(check (list string))
      "replay to a not-current meta is a failure"
      [ approval_id ]
      (List.map (fun failure -> failure.Masc.Keeper_approval_queue_result.approval_id) report.delivery_replay_failures);
    check_delivery_kept ~base_path approval_id;
    ensure_keeper_exists ~base_path ~keeper_name;
    let recovered = reinstall_exn ~base_path in
    Alcotest.(check int) "replayed once the meta is current" 1 recovered.replayed_deliveries;
    let replayed =
      durable_resolution_opt ~base_path ~keeper_name ~approval_id
      |> require_some "replay did not queue the wake"
    in
    drop_resolution ~base_path ~keeper_name replayed)
;;

let test_pre_effect_replay_failure_retires_grant_and_unblocks_continuation () =
  let base_path = temp_dir () in
  let keeper_name = "queue-pre-effect-replay-failure" in
  let input = `Assoc [ "target", `String "unavailable-sandbox" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       (match
          Masc.Keeper_gate_replay.For_testing.settle_pre_effect_failure
            ~base_path
            ~approval_id
            ~detail:"sandbox unavailable before effect"
        with
        | Ok
            { Masc.Keeper_gate_replay.outcome =
                Failed { journal = Replay_journal_recorded; _ }
            ; terminal_effect_receipt = None
            } -> ()
        | Ok execution ->
          Alcotest.failf
            "pre-effect failure did not settle durably: %s"
            (Masc.Keeper_gate_replay.outcome_to_string execution.outcome)
        | Error detail -> Alcotest.fail detail);
       (match AQ.approved_resolution_delivery ~base_path ~id:approval_id with
        | Ok
            { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_failed _)); _ } -> ()
        | Ok _ -> Alcotest.fail "pre-effect failure left an actionable grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check bool)
         "failed replay is visible in chat"
         true
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_replay_failed);
       (match
          AQ.ensure_settled_continuation_chat_projection
            ~base_path
            ~keeper_name
            ~keep_unused:false
            ~resolution
        with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok (AQ.Continuation_projection_not_ready | AQ.Continuation_projection_left_for_next_turn) ->
          Alcotest.fail "terminal failure did not unblock continuation"
        | Error detail -> Alcotest.fail detail);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       (match AQ.approved_resolution_delivery ~base_path ~id:approval_id with
        | Ok
            { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_failed _)); _ } -> ()
        | Ok _ -> Alcotest.fail "restart revived the failed replay grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check bool)
         "continuation receipt survives restart"
         true
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_continuation_recorded))
;;

(* #32956: a turn that received the replay and then failed after the
   provider answered settles the continuation as failed. The same readiness
   rule as the recorded receipt applies, the two share one slot, and the
   settled predicate the intake reads is true for either. *)
let test_failed_continuation_receipt_settles_once_after_the_grant_is_spent () =
  let base_path = temp_dir () in
  let keeper_name = "queue-failed-continuation" in
  let input = `Assoc [ "target", `String "failed-continuation" ] in
  let route =
    Keeper_runtime_failure_route.Rotate_now
      { rotate = Keeper_runtime_failure_route.No_progress_truncated }
  in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let approval_id =
         match
           AQ.submit_pending
             ~origin:Keeper_approval_origin.unavailable
             ~keeper_name
             ~tool_name:Gate.tool_execute_gate_operation
             ~call_summary:None
             ~input
             ~base_path
             ()
         with
         | Ok submission -> submission.approval_id
         | Error error ->
           Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
       in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       let ensure_failed () =
         AQ.ensure_failed_continuation_chat_projection
           ~base_path
           ~keeper_name
           ~keep_unused:false
           ~resolution
           ~route
       in
       (* The host makes this call and has not made it: the failed turn never
          showed the model its outcome, so nothing may settle it. *)
       (match ensure_failed () with
        | Ok AQ.Continuation_projection_not_ready -> ()
        | Ok AQ.Continuation_projection_left_for_next_turn -> Alcotest.fail "the host makes this call"
        | Ok AQ.Continuation_projection_recorded ->
          Alcotest.fail "an unspent grant was settled by a failed turn"
        | Error detail -> Alcotest.fail detail);
       Alcotest.(check bool)
         "nothing is settled before the grant is spent"
         false
         (AQ.continuation_settled_chat_projection_present
            ~base_path
            ~keeper_name
            ~approval_id);
       (match
          Masc.Keeper_gate_replay.For_testing.settle_pre_effect_failure
            ~base_path
            ~approval_id
            ~detail:"sandbox unavailable before effect"
        with
        | Ok _ -> ()
        | Error detail -> Alcotest.fail detail);
       (match ensure_failed () with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok (AQ.Continuation_projection_not_ready | AQ.Continuation_projection_left_for_next_turn) ->
          Alcotest.fail "a spent grant with a durable outcome was not settled"
        | Error detail -> Alcotest.fail detail);
       Alcotest.(check bool)
         "the failed receipt is visible in chat"
         true
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_continuation_failed);
       Alcotest.(check bool)
         "the failed receipt is not a recorded receipt"
         false
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_continuation_recorded);
       Alcotest.(check bool)
         "the intake reads the failed receipt as settled"
         true
         (AQ.continuation_settled_chat_projection_present
            ~base_path
            ~keeper_name
            ~approval_id);
       (* Written once: a second settlement of the same phase is the same row. *)
       (match ensure_failed () with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok (AQ.Continuation_projection_not_ready | AQ.Continuation_projection_left_for_next_turn) ->
          Alcotest.fail "the settled grant read as not ready"
        | Error detail -> Alcotest.fail detail);
       let continuation_rows =
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter (fun (message : Chat_store.chat_message) ->
           match message.approval_lifecycle with
           | Some lifecycle ->
             (match lifecycle.Chat_store.phase with
              | Keeper_approval_lifecycle.Approval_continuation_recorded
              | Approval_continuation_failed -> true
              | _ -> false)
           | None -> false)
       in
       Alcotest.(check int) "one continuation row" 1 (List.length continuation_rows);
       (* One settlement per approval: the recorded receipt cannot follow
          the failed one at the same slot. *)
       (match
          AQ.ensure_settled_continuation_chat_projection
            ~base_path
            ~keeper_name
            ~keep_unused:false
            ~resolution
        with
        | Error _ -> ()
        | Ok AQ.Continuation_projection_recorded ->
          Alcotest.fail "a recorded receipt overwrote the failed settlement"
        | Ok (AQ.Continuation_projection_not_ready | AQ.Continuation_projection_left_for_next_turn) ->
          Alcotest.fail "the settled grant read as not ready");
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_canonical_replay_repairs_stale_chat_receipt_once () =
  let base_path = temp_dir () in
  let keeper_name = "queue-replay-chat-correction" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "replay-correction" ] in
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "fixture approval grant was not consumed"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let stale_ref = store_replay_artifact ~base_path "stale failed replay" in
       let canonical_ref = store_replay_artifact ~base_path "canonical applied replay" in
       let stale_lifecycle : Chat_store.approval_lifecycle =
         { approval_id
         ; tool_name = Some "external-effect"
         ; held_tool = None
         ; phase = Keeper_approval_lifecycle.Approval_replay_failed
         ; artifact_ref = Some stale_ref
         ; call_summary = None
         ; decided_by = None
         }
       in
       (match
          Chat_store.append_approval_lifecycle_once
            ~base_dir:base_path
            ~keeper_name
            ~lifecycle:stale_lifecycle
        with
        | Ok (Chat_store.Appended _) -> ()
        | Ok (Chat_store.Already_present _) | Error _ ->
          Alcotest.fail "stale replay chat fixture was not appended");
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id:approval_id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence canonical_ref))
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded | Error _ ->
          Alcotest.fail "canonical replay outcome was not recorded");
       let canonical_outcome =
         match AQ.approved_resolution_delivery ~base_path ~id:approval_id with
         | Ok { progress = Spent (Some outcome); _ } -> outcome
         | Ok _ -> Alcotest.fail "canonical replay outcome is absent"
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
       in
       (match
          AQ.ensure_replay_chat_projection
            ~base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some "external-effect")
            ~outcome:canonical_outcome
        with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       (match
          AQ.ensure_replay_chat_projection
            ~base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some "external-effect")
            ~outcome:canonical_outcome
        with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       (match
          AQ.ensure_replay_chat_projection
            ~base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some "external-effect")
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_failed (replay_evidence stale_ref))
        with
        | Error _ -> ()
        | Ok () -> Alcotest.fail "stale replay displaced the correction");
       let lifecycle_rows =
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter (fun (message : Chat_store.chat_message) ->
           match message.approval_lifecycle with
           | Some lifecycle -> String.equal lifecycle.approval_id approval_id
           | None -> false)
       in
       Alcotest.(check int) "request, resolution, stale replay, correction" 4
         (List.length lifecycle_rows);
       let phases =
         List.filter_map
           (fun (message : Chat_store.chat_message) ->
              Option.map
                (fun lifecycle -> lifecycle.Chat_store.phase)
                message.approval_lifecycle)
           lifecycle_rows
       in
       match phases with
       | [ Keeper_approval_lifecycle.Approval_requested
         ; Keeper_approval_lifecycle.Approval_resolved_approved
         ; Keeper_approval_lifecycle.Approval_replay_failed
         ; Keeper_approval_lifecycle.Approval_replay_applied
         ] -> ()
       | _ -> Alcotest.fail "canonical correction history is incomplete")
;;

let suites =
  [ ( "delivery retirement"
    , [ Alcotest.test_case
            "consumed delivery with acknowledged wake leaves the store"
            `Quick
            test_consumed_delivery_with_acknowledged_wake_leaves_the_store
      ; Alcotest.test_case
            "replay retirement repairs the public chat artifact owner"
            `Quick
            test_replay_retirement_repairs_public_artifact_owner
      ; Alcotest.test_case
            "replay retirement confirms visible ordinary and correction rows"
            `Quick
            test_replay_retirement_confirms_visible_existing_rows
      ; Alcotest.test_case
            "consumed delivery with queued wake survives a restart"
            `Quick
            test_consumed_delivery_with_queued_wake_survives_a_restart
      ; Alcotest.test_case
            "unconsumed delivery without a wake survives and replays"
            `Quick
            test_unconsumed_delivery_without_a_wake_survives_and_replays
      ; Alcotest.test_case
            "rejection leaves the store once its wake was delivered"
            `Quick
            test_rejection_leaves_the_store_once_its_wake_was_delivered
      ; Alcotest.test_case
            "consumed delivery named by a Gate wait survives"
            `Quick
            test_consumed_delivery_named_by_a_gate_wait_survives
      ; Alcotest.test_case "exact lookup preserves all states and known identity" `Quick
            test_exact_lookup_preserves_all_states_and_known_identity
      ; Alcotest.test_case "exact scalar identity survives submit and original store" `Quick
            test_exact_scalar_identity_survives_real_submit_and_original_store
      ; Alcotest.test_case "exact lookup requires healthy installed store" `Quick
            test_exact_lookup_requires_healthy_installed_store
      ; Alcotest.test_case "unlinked original intent keeps rejected delivery" `Quick
            test_unlinked_original_intent_keeps_rejected_delivery
      ; Alcotest.test_case "linked original precedes gone Keeper retirement" `Quick
            test_linked_original_keeps_consumed_delivery_for_gone_keeper
      ; Alcotest.test_case "unreadable original inventory keeps spent deliveries" `Quick
            test_unreadable_original_inventory_keeps_spent_deliveries
      ; Alcotest.test_case "unreadable original of another scope releases spent deliveries" `Quick
            test_unreadable_original_of_another_scope_releases_spent_deliveries
      ; Alcotest.test_case
            "install confirms an appended resolution without a second row"
            `Quick
            test_install_confirms_an_appended_resolution_without_a_second_row
      ; Alcotest.test_case
            "unrecorded resolution is never retired until appended once"
            `Quick
            test_unrecorded_resolution_is_never_retired_until_appended_once
      ; Alcotest.test_case
            "absent queue keeps the delivery until the Keeper is gone"
            `Quick
            test_absent_queue_keeps_the_delivery_until_the_keeper_is_gone
      ; Alcotest.test_case
            "not-current meta keeps the delivery until the meta file is gone"
            `Quick
            test_not_current_meta_keeps_the_delivery_until_the_meta_file_is_gone
      ; Alcotest.test_case
            "replay to a not-current meta fails and keeps the delivery"
            `Quick
            test_replay_to_a_not_current_meta_fails_and_keeps_the_delivery
      ; Alcotest.test_case
            "pre-effect replay failure retires grant and continues"
            `Quick
            test_pre_effect_replay_failure_retires_grant_and_unblocks_continuation
      ; Alcotest.test_case
            "failed continuation receipt settles once after the grant is spent"
            `Quick
            test_failed_continuation_receipt_settles_once_after_the_grant_is_spent
      ; Alcotest.test_case
            "canonical replay repairs stale chat receipt once"
            `Quick
            test_canonical_replay_repairs_stale_chat_receipt_once
      ] )
  ]
