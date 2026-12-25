module A = Masc.Keeper_board_attention_candidate
module E = Masc.Keeper_board_attention_exact_flow
module Event_queue = Keeper_event_queue
module Event_queue_persistence_source = Keeper_event_queue_persistence

module Event_queue_persistence = struct
  include Event_queue_persistence_source

  let load ~base_path ~keeper_name =
    match load_result ~base_path ~keeper_name with
    | Ok queue -> queue
    | Error detail -> Alcotest.fail detail
  ;;
end

module J = Masc.Keeper_board_attention_judgment
module P = Masc.Keeper_board_attention_partition
module W = Masc.Keeper_board_attention_worker

let rec remove_tree path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

(* Completing a partition projects it onto the keeper's registry entry
   (keeper_board_attention_worker.ml:637); without one the projection fails
   with "exact completion lost its registered owner" before any assertion in
   the test body is reached. The registry is process-local, so a fresh temp
   base_path starts with no owner. test_keeper_board_attention_exact_flow.ml:75
   carries the same helper for the same reason. *)
let register_owner ~base_path keeper_name =
  match Masc.Keeper_registry.get ~base_path keeper_name with
  | Some _ -> ()
  | None ->
    let meta =
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String keeper_name
          ; "trace_id", `String ("trace-" ^ keeper_name)
          ])
      |> Result.get_ok
    in
    ignore
      (Masc.Keeper_registry.register_offline ~base_path keeper_name meta
       : Masc.Keeper_registry.registry_entry)
;;

let with_temp_base name f =
  let base_path = Filename.temp_dir name "" in
  register_owner ~base_path "alpha";
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path
      (fun () -> f base_path))
;;

let ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

(* A walk callback the worker answered with a typed record failure. *)
let walk_recorded label = function
  | Ok () -> ()
  | Error (W.Record_refused detail | W.Record_unconfirmed detail) ->
    Alcotest.failf "%s: %s" label detail
;;

(* Every direct A.apply_judgment_and_deliver call in this file targets a
   candidate the test just persisted, so Candidate_absent here is a fixture
   bug, not the case under test — test_settle_completed_snapshot_terminalizes_a_
   partition_whose_candidate_was_retired below drives the actually-missing
   path through the finalizer it exists to cover. *)
let delivered label = function
  | Ok (A.Delivered candidate) -> candidate
  | Ok (A.Delivery_held failure) -> Alcotest.failf "%s: %s" label failure.detail
  | Ok A.Candidate_absent ->
    Alcotest.failf "%s: candidate absent (fixture did not persist it)" label
  | Ok (A.Candidate_unreadable { rejected_rows }) ->
    Alcotest.failf "%s: candidate behind %d unreadable row(s)" label rejected_rows
  | Ok (A.Judgment_conflict _) ->
    Alcotest.failf "%s: the candidate already records another judgment" label
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let recorded label = function
  | Ok (A.Judgment_on_record candidate) -> candidate
  | Ok (A.Judgment_refused _) ->
    Alcotest.failf "%s: the candidate already records another judgment" label
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let signal post_id : Masc.Board_dispatch.board_signal =
  let post_id = Masc_test_deps.Board_attention_parent_fixture.post_id post_id in
  { kind = Masc.Board_dispatch.Board_post_created
  ; post_id
  ; author = "external-author"
  ; title = "Board update"
  ; content = "Persisted Board evidence"
  ; hearth = Some "hearth-1"
  ; updated_at = Some 42.0
  }
;;

let candidate ?(id = "candidate-worker") ?(recorded_at = 1.0) () : A.candidate =
  let keeper_name = "alpha" in
  let signal = signal id in
  let candidate_id = A.candidate_id_of_signal ~keeper_name signal in
  { candidate_id
  ; keeper_name
  ; signal
  ; audience = Masc.Board.Discoverable
  ; author = A.Human_author
  ; recorded_at
  ; keeper_context =
      `Assoc
        [ "lane_keeper_name", `String keeper_name
        ; "board_interests", `List [ `String "runtime" ]
        ]
  ; status = A.Pending { last_delivery_failure = None }
  }
;;

let provenance suffix : P.exact_provenance =
  { slot_id = "slot-" ^ suffix
  ; call_id = "call-" ^ suffix
  ; plan_fingerprint = "plan-" ^ suffix
  ; request_body_sha256 = "request-" ^ suffix
  }
;;

let judgment (provenance : P.exact_provenance) decision : A.judgment =
  { verdict = { J.decision; rationale = "typed structured verdict" }
  ; slot_id = provenance.slot_id
  ; source =
      A.Exact_attempt
        { call_id = provenance.call_id
        ; plan_fingerprint = provenance.plan_fingerprint
        ; request_body_sha256 = provenance.request_body_sha256
        }
  ; judged_at = 2.0
  }
;;

let same_provenance
      (durable : P.exact_provenance)
      (projected : P.exact_provenance)
  =
  String.equal durable.slot_id projected.slot_id
  && String.equal durable.call_id projected.call_id
  && String.equal durable.plan_fingerprint projected.plan_fingerprint
  && String.equal durable.request_body_sha256 projected.request_body_sha256
;;

let record ~base_path candidate =
  match A.record ~base_path candidate with
  | A.Recorded candidate -> candidate
  | A.Duplicate _ -> Alcotest.fail "first record was a duplicate"
  | A.Record_error detail -> Alcotest.failf "candidate record failed: %s" detail
;;

let load_one_candidate ~base_path =
  match ok "load candidate" (A.load_candidates ~base_path ~keeper_name:"alpha") with
  | [ candidate ] -> candidate
  | candidates -> Alcotest.failf "expected one candidate, got %d" (List.length candidates)
;;

let load_one_partition ~base_path =
  match ok "load partition" (P.load ~base_path ~keeper_name:"alpha") with
  | [ partition ] -> partition
  | partitions -> Alcotest.failf "expected one partition, got %d" (List.length partitions)
;;

let relevant_delivery_count ~base_path ~candidate_id =
  Event_queue_persistence.load ~base_path ~keeper_name:"alpha"
  |> Event_queue.to_list
  |> List.fold_left
       (fun count (stimulus : Event_queue.stimulus) ->
          match stimulus.payload with
          | Event_queue.Board_attention attention
            when String.equal attention.candidate_id candidate_id -> count + 1
          | Event_queue.Board_routing_pending _ | Event_queue.Board_attention _
          | Event_queue.Board_signal _
          | Event_queue.Bootstrap
          | Event_queue.Schedule_due _
          | Event_queue.Connector_attention _
          | Event_queue.Hitl_resolved _
          | Event_queue.Ask_answered _
          | Event_queue.Completion_authority_rejected _
          | Event_queue.Task_outcome _
          | Event_queue.Task_cancelled _
          | Event_queue.Workspace_message _
          | Event_queue.Delegate_completed _
          | Event_queue.Tool_result_ready _ | Event_queue.Check_run_finished _ | Event_queue.Fork_completed _
          | Event_queue.Composition_completed _
          | Event_queue.Patchbay_event _ -> count)
       0
;;

let process_at ~now ~base_path ~prepare ~execute =
  W.For_testing.process_next
    ~now
    ~worker_epoch:(P.Worker_epoch.generate ())
    ~base_path
    ~keeper_name:"alpha"
    ~prepare
    ~execute
;;

let process ~base_path ~prepare ~execute =
  process_at ~now:(fun () -> 3.0) ~base_path ~prepare ~execute
;;

(* One pass over the Failed roots that leaves no failure waiting for its
   delivery. *)
let deliver_failed_roots ~base_path label =
  match ok label (W.For_testing.deliver_failed_roots ~base_path ~keeper_name:"alpha") with
  | None -> ()
  | Some candidate_id -> Alcotest.failf "%s: the failure of %s still waits" label candidate_id
;;

(* The Board-attention events a Keeper's queue holds, with the admission and
   urgency each carries. *)
let attention_events ~base_path ~keeper_name =
  Event_queue_persistence.load ~base_path ~keeper_name
  |> Event_queue.to_list
  |> List.filter_map (fun (stimulus : Event_queue.stimulus) ->
    match stimulus.payload with
    | Event_queue.Board_attention attention ->
      Some (attention.candidate_id, attention.admission, stimulus.urgency)
    | Event_queue.Board_routing_pending _ | Event_queue.Board_signal _
    | Event_queue.Bootstrap
    | Event_queue.Schedule_due _
    | Event_queue.Connector_attention _
    | Event_queue.Hitl_resolved _
    | Event_queue.Ask_answered _
    | Event_queue.Completion_authority_rejected _
    | Event_queue.Task_outcome _
    | Event_queue.Task_cancelled _
    | Event_queue.Workspace_message _
    | Event_queue.Delegate_completed _
    | Event_queue.Tool_result_ready _ | Event_queue.Check_run_finished _ | Event_queue.Fork_completed _
    | Event_queue.Composition_completed _
    | Event_queue.Patchbay_event _ -> None)
;;

(* The failure delivery a consumed candidate records, if it consumed one. *)
let failure_delivery_of (candidate : A.candidate) =
  match candidate.status with
  | A.Consumed { resolution = A.Failed_and_delivered { delivery; _ }; _ } -> Some delivery
  | A.Pending _ | A.Judged _ | A.Judgment_failed _
  | A.Consumed { resolution = A.Judged_and_delivered _; _ } -> None
;;

let stopped stop = Error (E.Walk_stopped { stop; detail = "walk stopped" })

(* A crash between the two writes leaves the root [Failed] and the candidate
   [Pending]. While the ledger does not show the candidate, the drain leaves
   the root as it is. Once it does, the drain records the failure, delivers
   it once and settles the root; a second pass changes nothing. *)
(* Mint the candidate's root, claim it and fail it the way a walk does, and
   stop there: the candidate is left as it was. *)
let fail_a_root ~base_path (persisted : A.candidate) =
  ignore (ok "mint a root" (P.ensure_roots ~base_path ~keeper_name:"alpha" [ persisted ]) : int);
  let owner = P.Worker_epoch.generate () in
  let ready = load_one_partition ~base_path in
  let claimed =
    match
      ok
        "claim"
        (P.claim_ready_exact
           ~now:2.0
           ~worker_epoch:owner
           ~base_path
           ~keeper_name:"alpha"
           ~partition_id:ready.partition_id
           ~generation:ready.generation
         |> Result.map_error P.claim_error_to_string)
    with
    | Some claimed -> claimed
    | None -> Alcotest.fail "the Ready root was not claimed"
  in
  match (ok "fail the walk" (P.fail ~now:3.0 ~worker_epoch:owner ~base_path ~partition:claimed)) with
  | { P.partition; write_outcome = P.Fsync_completed; _ } -> partition
  | { write_outcome = P.Visible_sync_unconfirmed detail; _ } -> Alcotest.fail detail
;;
