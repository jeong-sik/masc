(* The Gate replay/resolution wording lives in managed prompt templates
   under the config/prompts/keeper.gate_replay prefix; without a loaded
   registry the execution path falls back to bare data and the wording
   assertions of the subject modules see nothing. *)
let () =
  Masc.Prompt_defaults.init ()
;;

(* The production peek, read back as the exact pending selection. *)
let select_ready ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~ready)
;;

module AQ = Masc.Keeper_approval_queue

let replay_evidence ?(retained_artifacts = []) artifact_ref =
  { Masc.Keeper_approval_queue_result.artifact_ref; retained_artifacts }
;;

module Rule_types = Keeper_approval_queue_rules_types

let reserve_retry_exact ~base_path (entry : Rule_types.pending_approval) =
  AQ.reserve_summary_attempt_retry
    ~base_path
    ~id:entry.id
    ~input_hash:entry.input_hash
    ~sequence:entry.sequence
    ~expected_exact_attempt:entry.exact_attempt
    ~expected_disposition:entry.summary_attempt_disposition
    ~requested_by:"operator"
;;

let check_rearm label expected = function
  | Ok actual -> Alcotest.(check bool) label expected actual
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

module Registry_queue = Masc.Keeper_registry_event_queue

let dashboard_reviewer name =
  Masc.Keeper_approval_reviewer.For_testing.dashboard @@ fun ~keeper:_ ->
  match Authz_types.User_id.of_string name with
  | Ok user -> Some user
  | Error detail -> Alcotest.fail (Authz_id.error_to_string detail)
;;

(* Test-local shim for the excised [Keeper_approval_queue.resolve] wrapper:
   reproduces its unit projection over [resolve_with_policy] so these
   assertions keep exercising the production resolution path. *)
let aq_resolve ~base_path ~id ~decision =
  match AQ.resolve_with_policy ~base_path ~id ~decision ~source:Rule_types.Human_operator () with
  | Ok _ -> Ok ()
  | Error _ as error -> error
;;

let yojson = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let resolved_history_exn = function
  | Ok history -> history
  | Error error -> Alcotest.fail (Keeper_approval.Audit.read_error_to_string error)
;;

(* The decisions of the last hour, as the history screen reads them for an
   operator who may read every Keeper. *)
let last_hour_decisions ?(now_ts = Unix.gettimeofday ()) ~base_path () =
  Keeper_approval.Audit.list_recent_resolved_where
    ~base_path
    ~now_ts
    ~reads_keeper:(fun _ -> true)
    ~turn_ref:None
    ~limit:Keeper_approval.Audit.recent_resolved_history_limit
    ~window_minutes:60
  |> resolved_history_exn
;;

let resolved_rows_for_approval ~base_path id =
  let history = last_hour_decisions ~base_path () in
  let open Yojson.Safe.Util in
  List.length
    (List.filter
       (fun row -> String.equal (row |> member "id" |> to_string) id)
       history.resolved_rows)
;;

let temp_dir () =
  let dir = Filename.temp_file "test_keeper_approval_queue_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with
  | Sys_error _ -> ()
;;

let rec ensure_dir path =
  if Sys.file_exists path
  then ()
  else (
    ensure_dir (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let store_replay_artifact ~base_path payload =
  let store = Tool_blob_store.create ~base_path in
  Tool_blob_store.put_durable
    store
    ~bytes:payload
    ~mime:"text/plain"
;;

let durable_resolution_opt ~base_path ~keeper_name ~approval_id =
  match Registry_queue.snapshot_result ~base_path keeper_name with
  | Error reason ->
    Alcotest.failf "registry queue snapshot failed: %s" reason
  | Ok queue ->
    queue
    |> Keeper_event_queue.to_list
    |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Hitl_resolved resolution
        when String.equal resolution.approval_id approval_id ->
        Some resolution
      | _ -> None)
;;

let require_some message = function
  | Some value -> value
  | None -> Alcotest.fail message
;;

let require_ok message = function
  | Ok value -> value
  | Error error ->
    Alcotest.fail
      (message ^ ": " ^ Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let pending_entry_exn id =
  AQ.For_testing.get_pending_entry_unchecked ~id |> require_some ("pending approval not found: " ^ id)
;;

let drop_resolution ~base_path ~keeper_name resolution =
  let post_id = Keeper_event_queue.hitl_resolution_post_id resolution in
  let acked =
    Result.bind
      (Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name)
      (fun selections ->
         match
           List.find_opt
             (fun (selection : Keeper_event_queue_state.pending_selection) ->
                String.equal selection.source.post_id post_id)
             selections
         with
         | None -> Ok ()
         | Some selection ->
           Keeper_event_queue_persistence.ack_pending_result
             ~base_path ~keeper_name ~selection ())
  in
  match acked with
  | Ok () -> ()
  | Error reason -> Alcotest.fail reason
;;

(* Durable HITL wakes are addressed to a Keeper that must exist, so every
   submitted approval gets its recipient's metadata written first. *)
let ensure_keeper_exists ~base_path ~keeper_name =
  let json =
    `Assoc
      [ "name", `String keeper_name
      ; "trace_id", `String ("trace-" ^ keeper_name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Error detail -> Alcotest.fail detail
  | Ok meta ->
    (match
       Masc.Keeper_meta_store.replace_snapshot
         (Masc.Workspace.default_config base_path)
         meta
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail)
;;

let submit_submission_with_context
      ?turn_id
      ?request_context
      ?task_id
      ?goal_id
      ?continuation_channel
      ~base_path
      ~keeper_name
      ~input
      ()
  =
  ensure_keeper_exists ~base_path ~keeper_name;
  match
    AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
      ~keeper_name
      ~tool_name:"external-effect"
      ~call_summary:None
      ~input
      ~base_path
      ?turn_id
      ?request_context
      ?task_id
      ?goal_id
      ?continuation_channel
      ()
  with
  | Ok submission -> submission
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let submit_with_context
      ?turn_id
      ?request_context
      ?task_id
      ?goal_id
      ?continuation_channel
      ~base_path
      ~keeper_name
      ~input
      ()
  =
  (submit_submission_with_context
     ?turn_id
     ?request_context
     ?task_id
     ?goal_id
     ?continuation_channel
     ~base_path
     ~keeper_name
     ~input
     ())
    .approval_id
;;

let submit ~base_path ~keeper_name ~input =
  submit_with_context ~base_path ~keeper_name ~input ()
;;

let reject_and_cleanup ~base_path id =
  match aq_resolve ~base_path ~id ~decision:(Rule_types.Decision.Reject "test cleanup") with
  | Ok () -> ()
  | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
;;

let install_exn ~base_path =
  match AQ.install_persistence ~base_path with
  | Ok report -> report
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
;;

let check_update label expected = function
  | Ok actual -> Alcotest.(check bool) label expected actual
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.summary_transition_error_to_string error)
;;

type exact_identity =
  { approval_id_arg : string
  ; input_hash_arg : string
  ; sequence_arg : int
  ; slot_id_arg : string
  ; call_id_arg : string
  ; plan_fingerprint_arg : string
  ; request_body_sha256_arg : string
  }

let exact_identity
      ?(slot_id = "slot-exact")
      ?(call_id = "call-exact")
      ?(plan_fingerprint = "plan-exact")
      ?(request_body_sha256 = String.make 64 'a')
      id
  =
  let entry = pending_entry_exn id in
  { approval_id_arg = entry.id
  ; input_hash_arg = entry.input_hash
  ; sequence_arg = entry.sequence
  ; slot_id_arg = slot_id
  ; call_id_arg = call_id
  ; plan_fingerprint_arg = plan_fingerprint
  ; request_body_sha256_arg = request_body_sha256
  }
;;

let run_exact_transition transition identity =
  transition
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
;;

let check_exact_update label expected = function
  | Ok { Masc.Keeper_approval_queue_result.changed; write_outcome = Masc.Keeper_approval_queue_result.Fsync_completed } ->
    Alcotest.(check bool) label expected changed
  | Ok { write_outcome = Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed detail; _ } ->
    Alcotest.failf "%s returned visible durability uncertainty: %s" label detail
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

(* The durable view: the snapshot file plus the rows appended after it.
   Mutations append rows and rewrite the snapshot only by ratio, so the file
   alone is not what a restart loads. *)
let read_pending_snapshot ~base_path =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Ok json -> json
  | Error reason -> Alcotest.failf "durable snapshot unreadable: %s" reason
;;

let read_pending_snapshot_bytes ~base_path =
  In_channel.with_open_bin
    (AQ.For_testing.pending_store_path ~base_path)
    In_channel.input_all
;;

(* A written fixture is the whole durable state: rows a previous install
   appended describe the snapshot they extended, not this one. *)
let write_pending_snapshot ~base_path json =
  let path = AQ.For_testing.pending_store_path ~base_path in
  ensure_dir (Filename.dirname path);
  let log_path = AQ.For_testing.pending_log_path ~base_path in
  if Sys.file_exists log_path then Sys.remove log_path;
  Out_channel.with_open_text path (fun channel ->
    output_string channel (Yojson.Safe.pretty_to_string json))
;;

let delivery_json ~entry ~resolution_sequence ~remember_rule =
  `Assoc
    [ "entry", entry
    ; "resolution_sequence", `Int resolution_sequence
    ; "decision", `Assoc [ "kind", `String "approve" ]
    ; "source", `String "human_operator"
    ; "remember_rule", `Bool remember_rule
    ; "rule_expires_at", `Null
    ; "created_by", `Null
    ; "grant_consumed", `Bool false
    ; "resolved_at", `Float 1.0
    ; "ledger", `String "recorded"
    ]
;;

let resolve_with_wake ~base_path ~keeper_name ~input ~decision =
  let approval_id = submit ~base_path ~keeper_name ~input in
  (match aq_resolve ~base_path ~id:approval_id ~decision with
   | Ok () -> ()
   | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
  let resolution =
    durable_resolution_opt ~base_path ~keeper_name ~approval_id
    |> require_some "resolution wake was not queued"
  in
  approval_id, resolution
;;

let approve_with_wake ~base_path ~keeper_name ~input =
  resolve_with_wake ~base_path ~keeper_name ~input ~decision:Rule_types.Decision.Approve
;;

let consume_grant_exn ~base_path ~keeper_name ~input approval_id =
  match
    AQ.consume_approved_resolution
      ~base_path
      ~id:approval_id
      ~keeper_name
      ~tool_name:"external-effect"
      ~input
  with
  | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
  | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
    Alcotest.fail "grant consumption did not commit"
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
;;

let reinstall_exn ~base_path =
  AQ.For_testing.reset_runtime_state ();
  install_exn ~base_path
;;

let with_spent_fixture keeper_name f =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       f ~base_path ~keeper_name)
;;
