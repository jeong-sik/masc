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
module Wake = Masc.Keeper_board_attention_worker_wake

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

(* One Keeper's candidate for [signal], decided by the caller's [author]. *)
let keeper_candidate ~keeper_name ~author ~recorded_at signal : A.candidate =
  { candidate_id = A.candidate_id_of_signal ~keeper_name signal
  ; keeper_name
  ; signal
  ; audience = Masc.Board.Discoverable
  ; author
  ; recorded_at
  ; keeper_context =
      `Assoc
        [ "lane_keeper_name", `String keeper_name
        ; "board_interests", `List [ `String "runtime" ]
        ]
  ; status = A.Pending { last_delivery_failure = None }
  }
;;

let comment_signal ~post_id ~author index : Masc.Board_dispatch.board_signal =
  let comment_id =
    match Masc.Board.Comment_id.of_string (Printf.sprintf "c-%032d" index) with
    | Ok id -> id
    | Error error -> Alcotest.fail (Masc.Board.show_board_error error)
  in
  { kind = Masc.Board_dispatch.Board_comment_added { comment_id; parent_id = None }
  ; post_id
  ; author
  ; title = "Board update"
  ; content = Printf.sprintf "Reply %d" index
  ; hearth = Some "hearth-1"
  ; updated_at = Some (50.0 +. float_of_int index)
  }
;;

(* A Keeper whose fiber is Running, so an owner wake sets its wakeup flag. *)
let register_running_owner ~base_path keeper_name =
  Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name;
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String ("trace-" ^ keeper_name)
        ])
    |> Result.get_ok
  in
  Masc.Keeper_registry.For_testing.register ~base_path keeper_name meta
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
          | Event_queue.Tool_result_ready _ | Event_queue.Owned_job_completed _ | Event_queue.Check_run_finished _ | Event_queue.Fork_completed _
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
    | Event_queue.Tool_result_ready _ | Event_queue.Owned_job_completed _ | Event_queue.Check_run_finished _ | Event_queue.Fork_completed _
    | Event_queue.Composition_completed _
    | Event_queue.Patchbay_event _ -> None)
;;

(* The urgency the laws give an unaddressed Board event from the system
   (RFC D2), which a delivered failure carries. *)
let failure_urgency =
  Masc.Keeper_stimulus_wake_policy.(
    urgency_of_stimulus_wake_policy
      (stimulus_wake_policy_of
         ~input_kind:Board_attention_ambient
         ~sender_kind:System_sender))
;;

(* The failure delivery a consumed candidate records, if it consumed one. *)
let failure_delivery_of (candidate : A.candidate) =
  match candidate.status with
  | A.Consumed { resolution = A.Failed_and_delivered { delivery; _ }; _ } -> Some delivery
  | A.Pending _ | A.Judged _ | A.Judgment_failed _
  | A.Consumed { resolution = A.Judged_and_delivered _; _ } -> None
;;

let test_worker_exact_callback_integration_and_owner_settlement () =
  with_temp_base "board-attention-worker-callback-chain" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let first = provenance "first" in
  let second_slot = P.Http_slot { slot_id = "slot-second" } in
  let third = provenance "third" in
  let third_slot = P.Http_slot { slot_id = third.slot_id } in
  let callbacks = ref [] in
  let observed_time = ref 3.0 in
  let execute ~before_visit ~on_advance _candidate =
    walk_recorded "bind first" (before_visit (P.Http_visit first));
    (match (load_one_partition ~base_path).state with
     | P.Running { progress = P.Bound (P.Http_visit durable); _ }
       when same_provenance durable first -> ()
     | _ -> Alcotest.fail "first callback did not durably bind its visit");
    callbacks := !callbacks @ [ "bind-first" ];
    walk_recorded
      "record the move after the first slot failed"
      (on_advance ~left:(P.Http_slot { slot_id = first.slot_id }) ~next:second_slot);
    (match (load_one_partition ~base_path).state with
     | P.Running
         { progress = P.Advancing { last_bound = Some (P.Http_visit durable); next }; _ }
       when same_provenance durable first && next = second_slot -> ()
     | _ -> Alcotest.fail "the move did not retain the failed visit");
    callbacks := !callbacks @ [ "advance-first" ];
    walk_recorded
      "record the move after the second slot was rejected before dispatch"
      (on_advance ~left:second_slot ~next:third_slot);
    (match (load_one_partition ~base_path).state with
     | P.Running
         { progress = P.Advancing { last_bound = Some (P.Http_visit durable); next }; _ }
       when same_provenance durable first && next = third_slot -> ()
     | _ -> Alcotest.fail "a slot rejected before dispatch replaced the last bound visit");
    callbacks := !callbacks @ [ "advance-rejected" ];
    walk_recorded "bind third" (before_visit (P.Http_visit third));
    (match (load_one_partition ~base_path).state with
     | P.Running { progress = P.Bound (P.Http_visit durable); _ }
       when same_provenance durable third -> ()
     | _ -> Alcotest.fail "third callback did not durably bind its visit");
    callbacks := !callbacks @ [ "bind-third" ];
    observed_time := 9.0;
    (* Relevant, not Not_relevant: task-1666 makes the worker settle a
       Not_relevant completion immediately (no owner turn), which would
       collapse the mid-test Pending assertion below before it can observe
       the callback-chain's intermediate Completed state. The callback
       sequence under test here is orthogonal to the verdict; a dedicated
       test (test_a_not_relevant_judgment_settles_without_an_owner_turn)
       covers the Not_relevant direct-settle path. *)
    Ok (judgment third J.Relevant)
  in
  (match
     ok
       "worker callback integration"
       (process_at
          ~base_path
          ~now:(fun () -> !observed_time)
          ~prepare:(fun candidate -> Ok candidate)
          ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Judgment_completed _
   | W.Idle
   | W.Contended _
   | W.Rescan_later _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "worker exact callback chain did not complete");
  Alcotest.(check (list string))
    "durable callback order"
    [ "bind-first"; "advance-first"; "advance-rejected"; "bind-third" ]
    !callbacks;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending { last_delivery_failure = Some _ }
   | A.Judged _
   | A.Consumed _
   | A.Judgment_failed _ ->
     Alcotest.fail "background worker crossed the owner settlement boundary");
  (match load_one_partition ~base_path with
   | { state = P.Completed { item = { judgment = observed; _ }; completed_at }; _ } ->
     Alcotest.(check string) "selected opaque slot" third.slot_id observed.slot_id;
     Alcotest.(check (float 0.0)) "completion observes post-execution time" 9.0 completed_at
   | _ -> Alcotest.fail "callback chain did not persist Completed");
  (match ok "owner settlement" (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()) with
   | W.Partition_settled { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_settled _ -> Alcotest.fail "a different candidate was settled"
   | W.No_completed_partition -> Alcotest.fail "completed judgment was not settled"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
  | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ }, P.Settled _ -> ()
  | _ -> Alcotest.fail "owner settlement did not consume and settle the judgment"
;;

(* Every HTTP slot was rejected before dispatch, so the walk bound nothing
   before it reached the CLI slot, and the CLI slot answered. Before the walk
   bound a CLI slot, the completion was refused ("cannot bypass pending
   advancement") and the candidate was quarantined as
   [Exact_completion_failed]: 126 live rows on 2026-09-24, each a judgment
   the lane had already paid for. *)
let test_a_cli_answer_after_every_http_slot_was_rejected_completes () =
  with_temp_base "board-attention-worker-cli-after-rejections" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let first = P.Http_slot { slot_id = "glm-coding.glm-5.3-flash" } in
  let second = P.Http_slot { slot_id = "ollama_cloud.deepseek" } in
  let cli_slot = "codex_subscription.gpt-5.6-luna" in
  let execute ~before_visit ~on_advance _candidate =
    walk_recorded "first slot rejected before dispatch" (on_advance ~left:first ~next:second);
    walk_recorded
      "second slot rejected before dispatch"
      (on_advance ~left:second ~next:(P.Cli_slot { runtime_id = cli_slot }));
    (match (load_one_partition ~base_path).state with
     | P.Running
         { progress = P.Advancing { last_bound = None; next = P.Cli_slot { runtime_id } }; _ }
       when String.equal runtime_id cli_slot -> ()
     | _ -> Alcotest.fail "fixture did not leave the walk moving to the CLI slot");
    walk_recorded
      "bind the CLI slot"
      (before_visit
         (P.Cli_visit { runtime_id = cli_slot; call_id = "cli-call"; prompt_sha256 = "prompt" }));
    Ok
      { A.verdict = { J.decision = J.Relevant; rationale = "react to this Board event" }
      ; slot_id = cli_slot
      ; source = A.Cli_lane_slot
      ; judged_at = 2.0
      }
  in
  (match
     ok
       "CLI tail after every HTTP slot was rejected"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_blocked _ ->
     Alcotest.failf
       "the CLI answer blocked the partition: %s"
       (Yojson.Safe.to_string (P.to_yojson (load_one_partition ~base_path)))
   | W.Judgment_completed { candidate_id; _ } ->
     Alcotest.failf "the CLI answer completed another candidate: %s" candidate_id
   | W.Idle -> Alcotest.fail "the CLI answer step returned Idle"
   | W.Contended _ -> Alcotest.fail "the CLI answer step returned Contended"
   | W.Rescan_later _ -> Alcotest.fail "the CLI answer step returned Rescan_later"
   | W.Candidate_already_consumed _ ->
     Alcotest.fail "the CLI answer step returned Candidate_already_consumed"
   | W.Judgment_deferred _ ->
     Alcotest.fail "the CLI answer step returned Judgment_deferred"
   | W.Partition_failed _ ->
     Alcotest.fail "the CLI answer step returned Partition_failed"
   | W.Registry_fenced ->
     Alcotest.fail "the CLI answer step returned Registry_fenced");
  match (load_one_partition ~base_path).state with
  | P.Completed { item; _ } ->
    Alcotest.(check string) "the answering client is recorded" cli_slot item.judgment.slot_id
  | _ ->
    Alcotest.failf
      "the partition is not Completed: %s"
      (Yojson.Safe.to_string (P.to_yojson (load_one_partition ~base_path)))
;;

(* task-1666: a [Not_relevant] verdict carries nothing across the owner lane
   (nothing is enqueued for the owner to consume --
   keeper_board_attention_candidate.mli: "Relevant judgments cross the owner
   lane only when the owner durably applies and consumes the exact candidate
   judgment"), so the worker settles it the moment it is judged instead of
   waiting for the owner's own heartbeat to run [settle_completed_snapshot]
   -- which never runs at all while that owner is not currently ticking.
   No call to [settle_completed_snapshot] appears anywhere in this test: the
   owner never turns, and the candidate still reaches Consumed. *)
let test_a_not_relevant_judgment_settles_without_an_owner_turn () =
  with_temp_base "board-attention-worker-not-relevant-direct-settle" @@ fun base_path ->
  let discarded = record ~base_path (candidate ~id:"candidate-not-relevant" ()) in
  let execute ~before_visit ~on_advance:_ prepared =
    let attempt = provenance ("attempt-" ^ A.(prepared.candidate_id)) in
    walk_recorded "bind" (before_visit (P.Http_visit attempt));
    Ok (judgment attempt J.Not_relevant)
  in
  (match
     ok
       "judge the discard"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id discarded.candidate_id -> ()
   | W.Judgment_completed _
   | W.Idle
   | W.Contended _
   | W.Rescan_later _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "fixture did not complete the discard's judgment");
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ }, P.Settled _ -> ()
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ }, (P.Ready | P.Running _ | P.Completed _ | P.Blocked _) ->
     Alcotest.fail "candidate consumed but its partition never settled"
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "a Not_relevant verdict waited for an owner turn it never got");
  Alcotest.(check int)
    "nothing was enqueued for the owner"
    0
    (relevant_delivery_count ~base_path ~candidate_id:discarded.candidate_id)
;;

(* Non-relevant judgments settle without queue delivery. *)
let test_discards_do_not_hold_the_owner_delivery_slot () =
  with_temp_base "board-attention-worker-discard-drain" @@ fun base_path ->
  let discarded =
    record ~base_path (candidate ~id:"candidate-discarded" ~recorded_at:1.0 ())
  in
  let admitted =
    record ~base_path (candidate ~id:"candidate-admitted" ~recorded_at:2.0 ())
  in
  let judge_next decision =
    let execute ~before_visit ~on_advance:_ prepared =
      let attempt = provenance ("attempt-" ^ A.(prepared.candidate_id)) in
      walk_recorded "bind" (before_visit (P.Http_visit attempt));
      Ok (judgment attempt decision)
    in
    match
      ok
        "judge next pending"
        (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
    with
    | W.Judgment_completed { candidate_id; _ } -> candidate_id
    | W.Idle
    | W.Contended _
    | W.Rescan_later _
    | W.Candidate_already_consumed _
    | W.Judgment_deferred _
    | W.Partition_blocked _
    | W.Partition_failed _
    | W.Registry_fenced -> Alcotest.fail "fixture did not complete a judgment"
  in
  let first = judge_next J.Not_relevant in
  let second = judge_next J.Relevant in
  Alcotest.(check string)
    "the discard is judged first"
    discarded.candidate_id
    first;
  Alcotest.(check string)
    "the admission is judged second"
    admitted.candidate_id
    second;
  (match
     ok "owner settlement" (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; _ } ->
     Alcotest.(check string)
       "one call reaches the relevant verdict behind the discard"
       admitted.candidate_id
       candidate_id
   | W.No_completed_partition -> Alcotest.fail "no completion was settled"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  Alcotest.(check int)
    "the relevant verdict reached the Keeper queue"
    1
    (relevant_delivery_count ~base_path ~candidate_id:admitted.candidate_id);
  List.iter
    (fun (candidate : A.candidate) ->
       match
         List.find_opt
           (fun (c : A.candidate) ->
              String.equal c.candidate_id candidate.candidate_id)
           (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha"))
       with
       | Some { status = A.Consumed _; _ } -> ()
       | Some _ | None ->
         Alcotest.failf "candidate %s was left unsettled" candidate.candidate_id)
    [ discarded; admitted ]
;;

let complete_next ~base_path decision =
  let selected = ref None in
  let execute ~before_visit ~on_advance:_ prepared =
    let attempt = provenance ("snapshot-" ^ A.(prepared.candidate_id)) in
    let result = judgment attempt decision in
    walk_recorded "bind snapshot judgment" (before_visit (P.Http_visit attempt));
    selected := Some (prepared, result);
    Ok result
  in
  ignore
    (ok "complete snapshot member"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute));
  match !selected with
  | Some selected -> selected
  | None -> Alcotest.fail "fixture did not execute a judgment"
;;

let delivered_ids ~base_path =
  Event_queue_persistence.load ~base_path ~keeper_name:"alpha"
  |> Event_queue.to_list
  |> List.filter_map (fun (source : Event_queue.stimulus) ->
    match source.payload with
    | Event_queue.Board_attention attention -> Some attention.candidate_id
    | _ -> None)
;;

let test_completed_snapshot_delivers_all_relevant_in_order () =
  with_temp_base "board-completed-snapshot" @@ fun base_path ->
  let decisions =
    J.Relevant :: List.init 12 (fun _ -> J.Not_relevant) @ [ J.Relevant; J.Relevant ]
  in
  let candidates =
    List.mapi
      (fun index _ ->
        record ~base_path
          (candidate ~id:(Printf.sprintf "snapshot-%02d" index)
             ~recorded_at:(float_of_int (index + 1)) ()))
      decisions
  in
  List.iter (fun decision -> ignore (complete_next ~base_path decision)) decisions;
  ignore (ok "settle all ready judgments"
    (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()));
  let expected =
    List.filter_map
      (fun ((candidate : A.candidate), decision) ->
        if decision = J.Relevant then Some candidate.candidate_id else None)
      (List.combine candidates decisions)
  in
  Alcotest.(check (list string)) "every relevant judgment delivered FIFO"
    expected (delivered_ids ~base_path);
  List.iter
    (fun (partition : P.t) ->
      match partition.state with
      | P.Settled _ -> ()
      | _ -> Alcotest.fail "snapshot member not settled")
    (ok "reload partitions" (P.load ~base_path ~keeper_name:"alpha"));
  (match ok "repeat settlement"
     (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()) with
   | W.No_completed_partition -> ()
   | _ -> Alcotest.fail "settled snapshot was offered again");
  Alcotest.(check (list string)) "repeat does not duplicate delivery"
    expected (delivered_ids ~base_path)
;;

let test_completed_snapshot_receipt_retry fault () =
  with_temp_base "board-completed-failure" @@ fun base_path ->
  let make index =
    record ~base_path
      (candidate ~id:(Printf.sprintf "failure-%d" index)
         ~recorded_at:(float_of_int index) ())
  in
  let first = make 1 and failing = make 2 and last = make 3 in
  let _, first_judgment = complete_next ~base_path J.Relevant in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  (* Recreate a crash after durable delivery but before partition settlement. *)
  ignore (delivered "first delivered before crash"
    (A.apply_judgment_and_deliver ~base_path ~keeper_name:"alpha"
       ~candidate_id:first.candidate_id ~judgment:first_judgment));
  let owner =
    Event_queue_persistence.resolve_owner_identity ~base_path ~keeper_name:"alpha"
    |> Result.map_error Event_queue_persistence.owner_identity_error_to_string
    |> ok "resolve queue owner" in
  let marker = Event_queue_persistence.For_testing.board_receipt_path owner
      ~candidate_id:failing.candidate_id in
  let restore =
    match fault with
    | `Conflict ->
      ok "install conflicting admission receipt"
        (Fs_compat.save_file_atomic_strict marker (String.make 64 'a' ^ "\n"));
      (fun () -> Unix.unlink marker)
    | `Unreadable ->
      Unix.mkdir marker 0o700;
      (fun () -> Unix.rmdir marker)
    | `Ledger ->
      (* This sibling already has positive queue evidence. Even it
         must wait if the shared negative lookup for the head fails. *)
      let signal =
        Masc.Keeper_world_observation_board_signal.board_stimulus_of_signal_with_audience
          ~signal:last.signal ~audience:last.audience in
      let row : Event_queue.stimulus =
        { post_id = last.signal.post_id; urgency = Normal; arrived_at = last.recorded_at;
          payload = Board_attention { candidate_id = last.candidate_id; signal;
                                      admission = Judged_relevant } } in
      ok "install the next candidate's pending selection"
        (Event_queue_persistence.update_result ~base_path ~keeper_name:"alpha"
          (fun queue -> Event_queue.enqueue queue row));
      let dir = Masc.Keeper_reaction_ledger.store_dir ~base_path ~keeper_name:"alpha" in
      let month = Filename.concat dir "1970-01" in
      Fs_compat.mkdir_p month;
      let path = Filename.concat month "01.jsonl" in
      ok "damage a shared day" (Fs_compat.save_file_atomic_strict path "not-json\n");
      (fun () -> Unix.unlink path)
    | `Queue ->
      let path = Filename.concat (Filename.dirname marker)
          Event_queue_persistence.snapshot_filename in
      let backup = path ^ ".fixture" in
      Unix.rename path backup;
      Unix.mkdir path 0o700;
      (fun () -> Unix.rmdir path; Unix.rename backup path)
  in
  let walk () = W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" () in
  (match fault, walk () with
   | (`Queue | `Ledger), Error _ -> ()
   | (`Conflict | `Unreadable),
     Ok (W.Partition_settled { candidate_id; continuation_wake = None }) ->
     Alcotest.(check string) "last receipt" last.candidate_id candidate_id
   | _, Error detail -> Alcotest.fail ("candidate blocked a sibling: " ^ detail)
   | _, Ok _ -> Alcotest.fail "wrong snapshot result or a repeated wake");
  let candidates = ok "reload failed candidates"
    (A.load_candidates ~base_path ~keeper_name:"alpha") in
  let status id =
    (List.find (fun (c : A.candidate) -> String.equal c.candidate_id id) candidates).status
  in
  (match fault, status first.candidate_id, status failing.candidate_id, status last.candidate_id with
   | (`Queue | `Ledger), A.Consumed _, A.Judged { last_delivery_failure = Some _; _ }, A.Pending _
   | (`Conflict | `Unreadable), A.Consumed _,
     A.Judged { last_delivery_failure = Some _; _ }, A.Consumed _ -> ()
   | _ -> Alcotest.fail "failure did not preserve its evidence or blocked the wrong member");
  List.iter
    (fun (partition : P.t) ->
      let stays_pending =
        String.equal partition.candidate_id failing.candidate_id
        || ((fault = `Queue || fault = `Ledger) && String.equal partition.candidate_id last.candidate_id) in
      match stays_pending, partition.state with
      | true, P.Completed _ | false, P.Settled _ -> ()
      | _ -> Alcotest.fail "partial snapshot committed the wrong partitions")
    (ok "reload partial settlement" (P.load ~base_path ~keeper_name:"alpha"));
  let expected = match fault with
    | `Queue -> [first.candidate_id; failing.candidate_id; last.candidate_id]
    | `Ledger -> [first.candidate_id; last.candidate_id; failing.candidate_id]
    | `Conflict | `Unreadable ->
      (match ok "revisit held receipt" (walk ()) with
       | W.Completed_partitions_held { held = 1; continuation_wake = None } -> ()
       | _ -> Alcotest.fail "marker retry falsely settled or woke the owner");
      [first.candidate_id; last.candidate_id; failing.candidate_id] in
  restore ();
  ignore (ok "resume preserved remainder" (walk ()));
  ignore (ok "one more replay" (walk ()));
  Alcotest.(check (list string)) "exactly one delivery per accepted candidate" expected
    (delivered_ids ~base_path)
;;

(* The head completion's candidate already records another judgment, the way
   a second judge of one Board event leaves it. That member cannot be
   delivered and no transition moves it, so a walk that stops there keeps
   every later completion of the Keeper from its queue on every heartbeat. *)
let test_completed_snapshot_walks_past_a_refused_judgment () =
  with_temp_base "board-completed-refused" @@ fun base_path ->
  let make index =
    record ~base_path
      (candidate ~id:(Printf.sprintf "refused-%d" index)
         ~recorded_at:(float_of_int index) ())
  in
  let refused = make 1 in
  let second = make 2 in
  let third = make 3 in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  ignore
    (delivered
       "another judge consumes the head candidate"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:refused.candidate_id
          ~judgment:(judgment (provenance "another-judge") J.Not_relevant))
      : A.candidate);
  (match
     ok
       "walk the snapshot"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; continuation_wake = None } ->
     Alcotest.(check string)
       "the walk reaches the last member"
       third.candidate_id
       candidate_id
   | W.Partition_settled { continuation_wake = Some _; _ } ->
     Alcotest.fail "the held member asked for a continuation wake"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the members behind the refused judgment were not settled"
   | W.No_completed_partition -> Alcotest.fail "the snapshot was empty");
  Alcotest.(check (list string))
    "the members behind the refused judgment reach the Keeper queue"
    [ second.candidate_id; third.candidate_id ]
    (delivered_ids ~base_path);
  List.iter
    (fun (partition : P.t) ->
       match
         String.equal partition.candidate_id refused.candidate_id, partition.state
       with
       | true, P.Completed _ | false, P.Settled _ -> ()
       | _ -> Alcotest.fail "the walk settled the wrong partitions")
    (ok "reload partitions" (P.load ~base_path ~keeper_name:"alpha"));
  (match
     ok
       "walk the held member again"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Completed_partitions_held { held = 1; continuation_wake = None } -> ()
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the held member was miscounted or asked for a continuation wake"
   | W.Partition_settled _ -> Alcotest.fail "the refused judgment was settled"
   | W.No_completed_partition ->
     Alcotest.fail "the held member left the completed set");
  Alcotest.(check (list string))
    "a second walk delivers nothing more"
    [ second.candidate_id; third.candidate_id ]
    (delivered_ids ~base_path)
;;

(* The head completion's candidate sits behind a row the decoder refuses.
   The ledger cannot say that candidate is gone, so its judgment is not
   settled undelivered: the member stays [Completed], the walk settles the
   members behind it, and a repaired ledger delivers it (#38068). *)
let test_completed_snapshot_holds_a_member_behind_an_unreadable_row () =
  with_temp_base "board-completed-unreadable" @@ fun base_path ->
  let make index =
    record ~base_path
      (candidate ~id:(Printf.sprintf "unreadable-%d" index)
         ~recorded_at:(float_of_int index) ())
  in
  let hidden = make 1 in
  let second = make 2 in
  let third = make 3 in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  let path = A.ledger_path ~base_path ~keeper_name:"alpha" in
  let unreadable = "{not-json}" in
  let replace_lines map =
    let lines =
      In_channel.with_open_bin path In_channel.input_all
      |> String.split_on_char '\n'
      |> List.filter (fun line -> not (String.equal line ""))
    in
    let staged = path ^ ".replace" in
    Out_channel.with_open_bin staged (fun channel ->
      List.iter (fun line -> output_string channel (map line ^ "\n")) lines);
    Sys.rename staged path
  in
  (* Every row of the hidden candidate becomes a row the decoder refuses. *)
  let hidden_rows = Queue.create () in
  replace_lines (fun line ->
    match Yojson.Safe.from_string line with
    | `Assoc fields
      when List.assoc_opt "candidate_id" fields
           = Some (`String hidden.candidate_id) ->
      Queue.push line hidden_rows;
      unreadable
    | (_ : Yojson.Safe.t) -> line);
  Alcotest.(check bool) "the fixture hid the head candidate" false
    (Queue.is_empty hidden_rows);
  (match
     ok
       "walk the snapshot"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; continuation_wake = None } ->
     Alcotest.(check string)
       "the walk reaches the last member"
       third.candidate_id
       candidate_id
   | W.Partition_settled { continuation_wake = Some _; _ } ->
     Alcotest.fail "the held member asked for a continuation wake"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the members behind the unreadable candidate were not settled"
   | W.No_completed_partition -> Alcotest.fail "the snapshot was empty");
  Alcotest.(check (list string))
    "only the readable members reach the Keeper queue"
    [ second.candidate_id; third.candidate_id ]
    (delivered_ids ~base_path);
  List.iter
    (fun (partition : P.t) ->
       match
         String.equal partition.candidate_id hidden.candidate_id, partition.state
       with
       | true, P.Completed _ | false, P.Settled _ -> ()
       | _ -> Alcotest.fail "the walk settled the wrong partitions")
    (ok "reload partitions" (P.load ~base_path ~keeper_name:"alpha"));
  (match
     ok
       "walk the held member again"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Completed_partitions_held { held = 1; continuation_wake = None } -> ()
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the held member was miscounted or asked for a continuation wake"
   | W.Partition_settled _ ->
     Alcotest.fail "the unreadable member was settled without delivery"
   | W.No_completed_partition ->
     Alcotest.fail "the held member left the completed set");
  (* Repair: the refused rows read again, in their original order. *)
  replace_lines (fun line ->
    if String.equal line unreadable then Queue.pop hidden_rows else line);
  (match
     ok
       "walk after repair"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; continuation_wake = None } ->
     Alcotest.(check string)
       "the repaired member is settled"
       hidden.candidate_id
       candidate_id
   | W.Partition_settled { continuation_wake = Some _; _ }
   | W.Completed_partitions_held _ | W.No_completed_partition ->
     Alcotest.fail "the repaired member was not delivered");
  Alcotest.(check (list string))
    "the repaired member reaches the Keeper queue"
    [ second.candidate_id; third.candidate_id; hidden.candidate_id ]
    (delivered_ids ~base_path)
;;

let test_completed_snapshot_captures_settle_and_continues_waking () =
  Eio_main.run @@ fun _ ->
  with_temp_base "board-completed-growing" @@ fun base_path ->
  let first = record ~base_path (candidate ~id:"captured-first" ~recorded_at:1.0 ()) in
  let second = record ~base_path (candidate ~id:"captured-second" ~recorded_at:2.0 ()) in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  let added, resolve_added = Eio.Promise.create () in
  (* The captured snapshot settles only what it captured: the on_captured hook
     lands a new completion in the capture boundary, so the walk below cannot
     see it in [completed] and must come back with a continuation wake. This
     pins the comment above [settle_completed_snapshot] — completions that
     arrive after the capture belong to the next admission snapshot. The
     settle walk's inter-member yield is pinned separately by
     test_settle_walk_yields_between_captured_members (task-2234); this test
     passes with it removed. *)
  let on_captured
        ~base_path
        ~keeper_name:_
        ~completed:_
    =
    let new_candidate =
      record ~base_path (candidate ~id:"completed-during-drain" ~recorded_at:3.0 ())
    in
    ignore (complete_next ~base_path J.Relevant);
    Eio.Promise.resolve resolve_added new_candidate
  in
  (match ok "drain captured snapshot"
     (W.settle_completed_snapshot
        ~base_path
        ~keeper_name:"alpha"
        ~on_captured
        ()) with
   | W.Partition_settled { continuation_wake = Some _; _ } -> ()
   | _ -> Alcotest.fail "new completion did not retain a continuation wake");
  let new_candidate = Eio.Promise.await added in
  Alcotest.(check (list string)) "new completion is outside captured snapshot"
    [ first.candidate_id; second.candidate_id ] (delivered_ids ~base_path);
  ignore (ok "drain next snapshot"
    (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()));
  Alcotest.(check (list string)) "next owner boundary delivers new completion"
    [ first.candidate_id; second.candidate_id; new_candidate.candidate_id ]
    (delivered_ids ~base_path)
;;

let test_settle_walk_yields_between_captured_members () =
  Eio_main.run @@ fun _ ->
  with_temp_base "board-completed-yield" @@ fun base_path ->
  let first = record ~base_path (candidate ~id:"yield-first" ~recorded_at:1.0 ()) in
  let _second = record ~base_path (candidate ~id:"yield-second" ~recorded_at:2.0 ()) in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  (* Why not an external fiber: measured, Eio file I/O is itself a resumption
     point, so an outside fiber runs inside member settlements even when the
     between-members yield is removed — its ledger view cannot separate the
     two orders. The yield seam is injected instead (same pattern as
     drain_available's ~yield): the walk must call it exactly once for a
     two-member snapshot, exactly between the members, and never before the
     first settlement starts. *)
  let yield_calls = ref 0 in
  let mid_delivery = ref None in
  let counting_yield () =
    incr yield_calls;
    mid_delivery := Some (delivered_ids ~base_path)
  in
  (match
     ok "settle captured snapshot"
       (W.settle_completed_snapshot
          ~base_path
          ~keeper_name:"alpha"
          ~yield:counting_yield
          ())
   with
   | W.Partition_settled { continuation_wake = None; _ } -> ()
   | _ -> Alcotest.fail "unexpected settlement shape");
  Alcotest.(check int) "one between-members yield for two members" 1
    !yield_calls;
  Alcotest.(check (option (list string)))
    "the yield sits between the members, after the first settlement"
    (Some [ first.candidate_id ]) !mid_delivery
;;

(* The partition ledger's lock file has permissions that every transaction
   refuses, so the drain fails before it can claim. After the repair the same
   candidate reaches preparation: the failed drain left it as it was. *)
let test_storage_error_before_claim_leaves_the_candidate_for_the_next_drain () =
  with_temp_base "board-attention-worker-storage-error" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let lock_path =
    Fs_compat.private_jsonl_lock_path (P.path ~base_path ~keeper_name:"alpha")
  in
  Fs_compat.mkdir_p (P.directory ~base_path);
  Unix.close (Unix.openfile lock_path [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_CLOEXEC ] 0o600);
  Unix.chmod lock_path 0o644;
  let prepared = ref 0 in
  let drain () =
    W.For_testing.drain_available_typed
      ~yield:ignore
      ~now:(fun () -> 3.0)
      ~worker_epoch:(P.Worker_epoch.generate ())
      ~base_path
      ~keeper_name:"alpha"
      ~prepare:(fun _candidate ->
        incr prepared;
        Error E.Network_unavailable)
      ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
        Alcotest.fail "a drain without a claim reached execution")
  in
  (match drain () with
   | Error (W.For_testing.Pre_claim_ledger_failed _) -> ()
   | Error (W.For_testing.Pre_claim_setup_unavailable _) ->
     Alcotest.fail "the drain passed the refused ledger"
   | Error (W.For_testing.Durable_drain_failed detail) ->
     Alcotest.failf "a storage error before the claim would stop the worker: %s" detail
   | Ok
       ( W.Drained _ | W.Retry_later _ | W.Lane_deferred _
       | W.Awaiting_registry_fence _ | W.Failure_delivery_waiting _ ) ->
     Alcotest.fail "the drain hid a storage error");
  Alcotest.(check int) "nothing was prepared" 0 !prepared;
  Unix.chmod lock_path 0o600;
  (match drain () with
   | Error (W.For_testing.Pre_claim_setup_unavailable E.Network_unavailable) -> ()
   | Error error -> Alcotest.fail (W.For_testing.drain_error_to_string error)
   | Ok _ -> Alcotest.fail "the refused setup was reported as a drain");
  Alcotest.(check int) "the candidate reached preparation" 1 !prepared
;;

let test_setup_error_stops_before_claim_without_hot_retry () =
  with_temp_base "board-attention-worker-setup-error" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let calls = ref 0 in
  let yields = ref 0 in
  let prepare _candidate =
    incr calls;
    Error E.Network_unavailable
  in
  (match
     W.For_testing.drain_available_typed
       ~yield:(fun () -> incr yields)
       ~now:(fun () -> 3.0)
       ~worker_epoch:(P.Worker_epoch.generate ())
       ~base_path
       ~keeper_name:"alpha"
       ~prepare
       ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
         Alcotest.fail "setup error reached execution")
   with
   | Error (W.For_testing.Pre_claim_setup_unavailable E.Network_unavailable as err) ->
     Alcotest.(check string)
       "typed setup failure renders with pre-claim detail"
       "Board attention exact setup unavailable before claim: network context unavailable"
       (W.For_testing.drain_error_to_string err)
   | Error
       ( W.For_testing.Pre_claim_setup_unavailable _
       | W.For_testing.Pre_claim_ledger_failed _
       | W.For_testing.Durable_drain_failed _ ) ->
     Alcotest.fail "unexpected drain_error variant on pre-claim Network_unavailable"
   | Ok
       ( W.Drained _ | W.Retry_later _ | W.Lane_deferred _
       | W.Awaiting_registry_fence _ | W.Failure_delivery_waiting _ ) ->
     Alcotest.fail "setup-unavailable drain returned normally");
  Alcotest.(check int) "one setup attempt" 1 !calls;
  Alcotest.(check int) "setup failure did not yield into a retry" 0 !yields;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending { last_delivery_failure = Some _ }
   | A.Judged _
   | A.Consumed _
   | A.Judgment_failed _ ->
     Alcotest.fail "setup failure changed the Pending candidate");
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "setup failure claimed or terminalized the partition"
;;

(* A runtime configuration write refuses registry readers while it holds the
   fence. The drain parks on that refusal instead of failing the worker, and
   leaves the candidate and its partition for the wake the fence's end sends. *)
let test_registry_fence_parks_drain_before_claim () =
  with_temp_base "board-attention-worker-registry-fence" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let calls = ref 0 in
  let prepare _candidate =
    incr calls;
    Error E.Registry_fenced
  in
  (match
     W.For_testing.drain_available
       ~yield:(fun () -> ())
       ~now:(fun () -> 3.0)
       ~worker_epoch:(P.Worker_epoch.generate ())
       ~base_path
       ~keeper_name:"alpha"
       ~prepare
       ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
         Alcotest.fail "fenced setup reached execution")
   with
   | Ok (W.Awaiting_registry_fence { progress = { judgments = 0; steps = 0 } }) -> ()
   | Ok
       ( W.Awaiting_registry_fence _ | W.Drained _ | W.Retry_later _
       | W.Lane_deferred _ | W.Failure_delivery_waiting _ ) ->
     Alcotest.fail "fenced setup did not park the drain on the fence"
   | Error detail -> Alcotest.failf "fenced setup stopped the worker: %s" detail);
  Alcotest.(check int) "one setup attempt" 1 !calls;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending { last_delivery_failure = Some _ }
   | A.Judged _
   | A.Consumed _
   | A.Judgment_failed _ ->
     Alcotest.fail "fenced setup changed the Pending candidate");
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "fenced setup claimed or terminalized the partition"
;;

let test_claim_generation_change_discards_without_sibling_selection () =
  with_temp_base "board-attention-worker-claim-retry-bound" @@ fun base_path ->
  let candidates =
    List.init 4 (fun index ->
      record
        ~base_path
        (candidate
           ~id:(Printf.sprintf "candidate-claim-conflict-%d" index)
           ~recorded_at:(float_of_int index)
           ()))
  in
  let competitor = P.Worker_epoch.generate () in
  let prepare_calls = ref 0 in
  let prepare candidate =
    incr prepare_calls;
    let partition =
      ok "load prepared claim target" (P.load ~base_path ~keeper_name:"alpha")
      |> List.find_opt (fun (partition : P.t) ->
        String.equal partition.candidate_id candidate.A.candidate_id)
    in
    let partition =
      match partition with
      | Some partition -> partition
      | None -> Alcotest.fail "prepared claim target disappeared"
    in
    (match
       ok
         "competitor wins prepared target"
         (P.claim_ready_exact
            ~now:10.0
            ~worker_epoch:competitor
            ~base_path
            ~keeper_name:"alpha"
            ~partition_id:partition.partition_id
            ~generation:partition.generation
          |> Result.map_error P.claim_error_to_string)
     with
     | Some _ -> ()
     | None -> Alcotest.fail "competitor did not win prepared target");
    Ok candidate
  in
  let execute_calls = ref 0 in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr execute_calls;
    Alcotest.fail "claim retry exhaustion dispatched a prepared attempt"
  in
  (match
     ok
       "bounded prepare and claim conflicts"
       (W.For_testing.process_next
          ~now:(fun () -> 10.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare
          ~execute)
   with
   | W.Rescan_later _ -> ()
   | W.Idle
   | W.Contended _ ->
     Alcotest.fail "changed generation reported quiescent or same-generation contention"
   | W.Judgment_completed _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "claim retry exhaustion produced a terminal step");
  Alcotest.(check int) "selected target is prepared once" 1 !prepare_calls;
  Alcotest.(check int) "no prepared attempt was dispatched" 0 !execute_calls;
  let running, ready =
    ok "classify roots after retry exhaustion" (P.load ~base_path ~keeper_name:"alpha")
    |> List.fold_left
         (fun (running, ready) (partition : P.t) ->
            match partition.state with
            | P.Running { progress = P.Unbound; _ } -> running + 1, ready
            | P.Ready -> running, ready + 1
            | P.Running _
            | P.Completed _
            | P.Settled _
            | P.Failed _
            | P.Blocked _ -> running, ready)
         (0, 0)
  in
  Alcotest.(check int) "only the competing worker claimed a target" 1 running;
  Alcotest.(check int) "all siblings remain Ready" 3 ready;
  Alcotest.(check int) "all candidates remain present" 4 (List.length candidates)
;;

(* Only a claim that wrote nothing may be repeated. A claim that may be
   written keeps the plain detail, and the worker stops on it. *)
let test_only_an_unwritten_claim_is_a_pre_claim_error () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-claim-error" @@ fun base_path ->
  ignore
    (record ~base_path (candidate ~id:"candidate-claim-error" ~recorded_at:1.0 ())
     : A.candidate);
  let step claim_error =
    W.For_testing.process_next_with_claim_ready_exact
      ~claim_ready_exact:(fun ~now:_ ~worker_epoch:_ ~base_path:_ ~keeper_name:_
                            ~partition_id:_ ~generation:_ -> Error claim_error)
      ~now:(fun () -> 10.0)
      ~worker_epoch:(P.Worker_epoch.generate ())
      ~base_path
      ~keeper_name:"alpha"
      ~prepare:(fun candidate -> Ok candidate)
      ~execute:(fun ~before_visit:_ ~on_advance:_ _candidate ->
        Alcotest.fail "a failed claim dispatched a judgment")
  in
  let check_error label expected claim_error =
    match step claim_error with
    | Ok _ -> Alcotest.failf "%s: the claim error was lost" label
    | Error detail ->
      Alcotest.(check string)
        label
        (W.For_testing.drain_error_to_string expected)
        detail
  in
  check_error
    "nothing was written"
    (W.For_testing.Pre_claim_ledger_failed "refused")
    (P.Claim_not_written "refused");
  check_error
    "the claim may be written"
    (W.For_testing.Durable_drain_failed "unsettled")
    (P.Claim_may_be_written "unsettled")
;;

let test_exact_claim_retry_exhaustion_has_no_self_wake () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  with_temp_base "board-attention-worker-exact-claim-exhaustion" @@ fun base_path ->
  List.iter
    (fun index ->
       ignore
         (record
            ~base_path
            (candidate
               ~id:(Printf.sprintf "candidate-exact-claim-%d" index)
               ~recorded_at:(float_of_int index)
               ())
          : A.candidate))
    [ 0; 1 ];
  let registration =
    ok "register exact claim wake" (Wake.register ~sw ~base_path ~keeper_name:"alpha")
  in
  let prepare_calls = ref 0 in
  let claim_calls = ref 0 in
  let execute_calls = ref 0 in
  let selected : (string * P.Generation.t) option ref = ref None in
  let claim_ready_exact
        ~now:_
        ~worker_epoch:_
        ~base_path:_
        ~keeper_name:_
        ~partition_id
        ~generation
    =
    incr claim_calls;
    (match !selected with
     | None -> selected := Some (partition_id, generation)
     | Some (expected_id, expected_generation) ->
       Alcotest.(check string) "retry keeps partition id" expected_id partition_id;
       Alcotest.(check bool)
         "retry keeps partition generation"
         true
         (P.Generation.equal expected_generation generation));
    Ok None
  in
  let prepare candidate =
    incr prepare_calls;
    Ok candidate
  in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr execute_calls;
    Alcotest.fail "exhausted exact claim dispatched a prepared attempt"
  in
  (match
     ok
       "exhaust exact claim conflicts"
       (W.For_testing.process_next_with_claim_ready_exact
          ~claim_ready_exact
          ~now:(fun () -> 10.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare
          ~execute)
   with
   | W.Contended contention ->
     (match !selected with
      | Some (partition_id, generation) ->
        Alcotest.(check string)
          "contention retains Keeper"
          "alpha"
          contention.keeper_name;
        Alcotest.(check string)
          "contention retains partition"
          partition_id
          contention.partition_id;
        Alcotest.(check bool)
          "contention retains generation"
          true
          (P.Generation.equal generation contention.generation)
      | None -> Alcotest.fail "exact claim contention lost its selected target")
   | W.Idle
   | W.Rescan_later _
   | W.Judgment_completed _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "exact claim exhaustion reported quiescent or terminal");
  Alcotest.(check int) "one prepared target" 1 !prepare_calls;
  Alcotest.(check int) "initial claim plus two retries" 3 !claim_calls;
  Alcotest.(check int) "no exact dispatch" 0 !execute_calls;
  let ready =
    ok "load roots after exact claim exhaustion" (P.load ~base_path ~keeper_name:"alpha")
    |> List.fold_left
         (fun count (partition : P.t) ->
            match partition.state with
            | P.Ready -> count + 1
            | P.Running _
            | P.Completed _
            | P.Settled _
            | P.Failed _
            | P.Blocked _ -> count)
         0
  in
  Alcotest.(check int) "no sibling was claimed" 2 ready;
  (match ok "probe pending self wake" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Signaled -> ()
   | Wake.Coalesced ->
     Alcotest.fail "claim exhaustion enqueued an immediate self wake"
   | Wake.Not_registered -> Alcotest.fail "claim exhaustion lost wake registration");
  Wake.unregister registration
;;

let test_contention_rearm_is_delayed_and_deduplicated () =
  with_temp_base "board-attention-worker-contention-rearm" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create contention root"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ persisted ])
     : int);
  let partition = load_one_partition ~base_path in
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = partition.partition_id
    ; generation = partition.generation
    }
  in
  let tasks : (unit -> unit) list ref = ref [] in
  let sleeps = ref [] in
  let requests = ref 0 in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun delay -> sleeps := !sleeps @ [ delay ])
      ~request:(fun () ->
        incr requests;
        Ok Wake.Signaled)
      ()
  in
  let schedule () =
    W.For_testing.schedule_contention_rearm scheduler contention
  in
  let take_task () =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "contention rearm task cardinality drifted"
  in
  let first_delay =
    match schedule () with
    | W.Rearm_scheduled { delay_s } -> delay_s
    | W.Rearm_deduplicated _ -> Alcotest.fail "first contention was deduplicated"
  in
  (match schedule () with
   | W.Rearm_deduplicated { delay_s } ->
     Alcotest.(check (float 0.0))
       "duplicate retains pending delay"
       first_delay
       delay_s
   | W.Rearm_scheduled _ -> Alcotest.fail "duplicate contention forked another rearm");
  Alcotest.(check int) "one structured delayed task" 1 (List.length !tasks);
  Alcotest.(check int) "no immediate wake" 0 !requests;
  Alcotest.(check int) "delay has not run" 0 (List.length !sleeps);
  take_task () ();
  Alcotest.(check (float 0.0))
    "base bounded delay"
    first_delay
    (List.hd !sleeps);
  Alcotest.(check int) "one delayed wake" 1 !requests;
  let second_delay =
    match schedule () with
    | W.Rearm_scheduled { delay_s } -> delay_s
    | W.Rearm_deduplicated _ ->
      Alcotest.fail "fired rearm did not preserve retry history"
  in
  Alcotest.(check bool)
    "persistent contention backs off below 20Hz"
    true
    (second_delay > first_delay);
  take_task () ();
  let capped_delay = ref second_delay in
  for _attempt = 1 to 10 do
    (match schedule () with
     | W.Rearm_scheduled { delay_s } -> capped_delay := delay_s
     | W.Rearm_deduplicated _ ->
       Alcotest.fail "sequential persistent retry was deduplicated");
    take_task () ()
  done;
  Alcotest.(check (float 0.0001)) "backoff caps conservatively" 5.0 !capped_delay;
  Alcotest.(check bool)
    "every contention delay is capped"
    true
    (List.for_all (fun delay -> delay <= 5.0) !sleeps);
  let requests_before_reset = !requests in
  (match schedule () with
   | W.Rearm_scheduled _ -> ()
   | W.Rearm_deduplicated _ ->
     Alcotest.fail "reset fixture did not schedule a ticket");
  W.For_testing.reset_contention_rearms scheduler ~keep:None;
  take_task () ();
  Alcotest.(check int)
    "reset suppresses stale ticket wake"
    requests_before_reset
    !requests;
  match schedule () with
  | W.Rearm_scheduled { delay_s } ->
    Alcotest.(check (float 0.0001))
      "reset removes generation retry history"
      0.05
      delay_s
  | W.Rearm_deduplicated _ ->
    Alcotest.fail "reset retained a stale pending ticket"
;;

let test_rescan_later_reaches_delayed_run_rearm () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-old-selection"
    ; generation = P.Generation.initial
    }
  in
  let process_calls = ref 0 in
  let yields = ref 0 in
  let outcome =
    ok
      "drain changed selection"
      (W.For_testing.drain_available_with_process
         ~waiting:None
         ~yield:(fun () -> incr yields)
         ~process:(fun () ->
           incr process_calls;
           Ok (W.Rescan_later contention)))
  in
  (match outcome with
   | W.Retry_later
       { contention = observed
       ; reason = W.Selected_generation_changed
       ; progress = _
       } ->
     Alcotest.(check string)
       "rescan retains old partition"
       contention.partition_id
       observed.partition_id;
     Alcotest.(check bool)
       "rescan retains old generation"
       true
       (P.Generation.equal contention.generation observed.generation)
   | W.Drained _
   | W.Lane_deferred _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _
   | W.Retry_later { reason = W.Exact_claim_contended; _ } ->
     Alcotest.fail "changed selection did not reach typed delayed rescan");
  Alcotest.(check int) "no same-turn rescan" 1 !process_calls;
  Alcotest.(check int) "rescan did not yield into sibling claim" 0 !yields;
  let tasks = ref [] in
  let requests = ref 0 in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := task :: !tasks)
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        incr requests;
        Ok Wake.Signaled)
      ()
  in
  (match W.For_testing.apply_drain_rearm scheduler outcome with
   | Some (W.Rearm_scheduled _) -> ()
   | Some (W.Rearm_deduplicated _) | None ->
     Alcotest.fail "run owner did not schedule the typed rescan");
  Alcotest.(check int) "one delayed rescan fiber" 1 (List.length !tasks);
  Alcotest.(check int) "rescan is not an immediate wake" 0 !requests
;;

let test_contention_wake_error_schedules_next_backoff () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-wake-error"
    ; generation = P.Generation.initial
    }
  in
  let tasks = ref [] in
  let request_calls = ref 0 in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        incr request_calls;
        Error "injected wake delivery failure")
      ()
  in
  ignore
    (W.For_testing.schedule_contention_rearm scheduler contention
     : W.rearm_schedule);
  let first_task =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "wake-error fixture task drifted"
  in
  first_task ();
  Alcotest.(check int) "one failed typed wake delivery" 1 !request_calls;
  Alcotest.(check int) "delivery error scheduled one retry" 1 (List.length !tasks);
  match W.For_testing.schedule_contention_rearm scheduler contention with
  | W.Rearm_deduplicated { delay_s } ->
    Alcotest.(check (float 0.0001))
      "delivery retry uses next backoff"
      0.1
      delay_s
  | W.Rearm_scheduled _ ->
    Alcotest.fail "delivery error left no pending retry ticket"
;;

let test_contention_wake_callback_is_outside_scheduler_lock () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-reentrant-wake"
    ; generation = P.Generation.initial
    }
  in
  let tasks = ref [] in
  let scheduler_ref : W.For_testing.rearm_scheduler option ref = ref None in
  let reentrant_schedule = ref None in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        let scheduler =
          match !scheduler_ref with
          | Some scheduler -> scheduler
          | None -> Alcotest.fail "reentrant scheduler was not installed"
        in
        reentrant_schedule :=
          Some
            (W.For_testing.schedule_contention_rearm
               scheduler
               contention);
        Ok Wake.Signaled)
      ()
  in
  scheduler_ref := Some scheduler;
  ignore
    (W.For_testing.schedule_contention_rearm scheduler contention
     : W.rearm_schedule);
  let first_task =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "reentrant fixture task drifted"
  in
  first_task ();
  (match !reentrant_schedule with
   | Some (W.Rearm_deduplicated { delay_s }) ->
     Alcotest.(check (float 0.0001))
       "inflight ticket deduplicates reentrant schedule"
       0.05
       delay_s
   | Some (W.Rearm_scheduled _) | None ->
     Alcotest.fail "wake callback did not observe the inflight ticket");
  Alcotest.(check int) "reentrant callback queued no duplicate task" 0 (List.length !tasks)
;;

let test_reset_during_wake_error_suppresses_old_generation_rearm () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-reset-during-wake"
    ; generation = P.Generation.initial
    }
  in
  let tasks = ref [] in
  let request_calls = ref 0 in
  let scheduler_ref : W.For_testing.rearm_scheduler option ref = ref None in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        incr request_calls;
        let scheduler =
          match !scheduler_ref with
          | Some scheduler -> scheduler
          | None -> Alcotest.fail "reset-race scheduler was not installed"
        in
        W.For_testing.reset_contention_rearms scheduler ~keep:None;
        Error "injected wake error after reset")
      ()
  in
  scheduler_ref := Some scheduler;
  ignore
    (W.For_testing.schedule_contention_rearm scheduler contention
     : W.rearm_schedule);
  let first_task =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "reset-race fixture task drifted"
  in
  first_task ();
  Alcotest.(check int) "one reset-raced wake delivery" 1 !request_calls;
  Alcotest.(check int)
    "reset prevents old generation ticket resurrection"
    0
    (List.length !tasks)
;;

let rearm_contention partition_id : W.contention =
  { keeper_name = "alpha"; partition_id; generation = P.Generation.initial }
;;

let take_rearm_task tasks =
  match !tasks with
  | task :: rest -> tasks := rest; task
  | [] -> Alcotest.fail "expected a queued contention rearm"
;;

let check_rearm_scheduled label expected = function
  | W.Rearm_scheduled { delay_s } ->
    Alcotest.(check (float 0.0001)) label expected delay_s
  | W.Rearm_deduplicated _ -> Alcotest.fail (label ^ ": unexpectedly deduplicated")
;;

let check_rearm_deduplicated label expected = function
  | W.Rearm_deduplicated { delay_s } ->
    Alcotest.(check (float 0.0001)) label expected delay_s
  | W.Rearm_scheduled _ -> Alcotest.fail (label ^ ": forked a duplicate")
;;

let test_reset_and_recreate_during_wake_preserves_new_ticket () =
  List.iter
    (fun old_result ->
      let contention = rearm_contention "partition-recreated-during-wake" in
      let tasks = ref [] in
      let requests = ref 0 in
      let during_request = ref (fun () -> ()) in
      let scheduler =
        W.For_testing.make_contention_rearm_scheduler
          ~fork:(fun task -> tasks := !tasks @ [task])
          ~sleep:(fun _ -> ())
          ~request:(fun () ->
            incr requests;
            if !requests = 1 then (!during_request (); old_result)
            else Ok Wake.Signaled)
          ()
      in
      let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
      during_request := (fun () ->
        W.For_testing.reset_contention_rearms scheduler ~keep:None;
        schedule () |> check_rearm_scheduled "same key starts fresh after reset" 0.05);
      schedule () |> check_rearm_scheduled "initial wake" 0.05;
      take_rearm_task tasks ();
      Alcotest.(check int) "old completion adds no retry" 1 (List.length !tasks);
      schedule () |> check_rearm_deduplicated "replacement remains pending" 0.05;
      take_rearm_task tasks ();
      Alcotest.(check int) "only the replacement makes the next request" 2 !requests;
      Alcotest.(check int) "replacement completes without extra task" 0 (List.length !tasks);
      schedule () |> check_rearm_scheduled "replacement retains its own history" 0.1)
    [Error "old request failed after reset"; Ok Wake.Signaled]
;;

let test_contention_fork_failure_retains_history_and_rejects_old_callback () =
  let contention = rearm_contention "partition-fork-failure" in
  let tasks = ref [] in
  let fail_fork = ref true in
  let requests = ref 0 in
  let failure = Failure "injected fork failure" in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task ->
        (* Retain the callback to exercise a late invocation after fork failed. *)
        tasks := !tasks @ [task];
        if !fail_fork then (fail_fork := false; raise failure))
      ~sleep:(fun _ -> ())
      ~request:(fun () -> incr requests; Ok Wake.Signaled)
      ()
  in
  let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
  Alcotest.check_raises "fork exception propagates" failure
    (fun () -> ignore (schedule () : W.rearm_schedule));
  Alcotest.(check int) "failed fork sent no wake" 0 !requests;
  schedule () |> check_rearm_scheduled "fork failure retains delay history" 0.1;
  take_rearm_task tasks ();
  Alcotest.(check int) "failed fork's old callback cannot deliver" 0 !requests;
  schedule () |> check_rearm_deduplicated "old callback leaves replacement alone" 0.1;
  take_rearm_task tasks ();
  Alcotest.(check int) "new reservation delivers once" 1 !requests;
  Alcotest.(check int) "no unowned retry" 0 (List.length !tasks)
;;

let test_contention_sleep_failure_preserves_history_and_new_reservation () =
  let contention = rearm_contention "partition-sleep-failure" in
  let tasks = ref [] in
  let requests = ref 0 in
  (* This is an injected exception, not evidence of native switch cancellation. *)
  let cancellation = Eio.Cancel.Cancelled (Failure "injected rearm sleep cancellation") in
  let sleep_failure = ref (Some cancellation) in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [task])
      ~sleep:(fun _ ->
        match !sleep_failure with
        | Some exn -> sleep_failure := None; raise exn
        | None -> ())
      ~request:(fun () -> incr requests; Ok Wake.Signaled)
      ()
  in
  let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
  schedule () |> check_rearm_scheduled "initial sleep" 0.05;
  let cancelled_task = take_rearm_task tasks in
  Alcotest.check_raises "sleep cancellation propagates" cancellation cancelled_task;
  Alcotest.(check int) "cancelled sleep sent no wake" 0 !requests;
  schedule () |> check_rearm_scheduled "sleep cancellation retains history" 0.1;
  W.For_testing.reset_contention_rearms scheduler ~keep:None;
  schedule () |> check_rearm_scheduled "reset starts the replacement history" 0.05;
  let stale_failure = Failure "injected stale sleep failure" in
  sleep_failure := Some stale_failure;
  (* Revisit the first callback: a counter rewound by reset would let its
     cancellation clear the new key's first reservation. *)
  Alcotest.check_raises "old sleep failure propagates" stale_failure cancelled_task;
  schedule () |> check_rearm_deduplicated "old cancellation cannot clear a new ticket" 0.05;
  Alcotest.(check int) "stale cancellation sent no wake" 0 !requests;
  take_rearm_task tasks ();
  Alcotest.(check int) "reset also invalidates the later queued callback" 0 !requests;
  take_rearm_task tasks ();
  Alcotest.(check int) "new ticket survives stale cancellation" 1 !requests;
  Alcotest.(check int) "no extra task after recovery" 0 (List.length !tasks)
;;

let test_contention_successful_wake_outcomes_release_ticket () =
  List.iter
    (fun wake ->
      let contention = rearm_contention "partition-successful-wake" in
      let tasks = ref [] in
      let requests = ref 0 in
      let scheduler =
        W.For_testing.make_contention_rearm_scheduler
          ~fork:(fun task -> tasks := !tasks @ [task])
          ~sleep:(fun _ -> ())
          ~request:(fun () -> incr requests; Ok wake)
          ()
      in
      let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
      schedule () |> check_rearm_scheduled "initial successful wake" 0.05;
      take_rearm_task tasks ();
      Alcotest.(check int) "successful wake has no automatic retry" 0 (List.length !tasks);
      schedule () |> check_rearm_scheduled "success releases ticket and retains history" 0.1;
      take_rearm_task tasks ();
      Alcotest.(check int) "explicit schedules each request once" 2 !requests;
      Alcotest.(check int) "second success also has no retry" 0 (List.length !tasks))
    [Wake.Coalesced; Wake.Not_registered]
;;

let test_contention_raised_request_keeps_inflight_until_reset () =
  let contention = rearm_contention "partition-raised-request" in
  let requests = ref 0 in
  let failure = Failure "injected raised request" in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> task ())
      ~sleep:(fun _ -> ())
      ~request:(fun () -> incr requests; raise failure)
      ()
  in
  let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
  Alcotest.check_raises "eager fork propagates request exception" failure
    (fun () -> ignore (schedule () : W.rearm_schedule));
  schedule () |> check_rearm_deduplicated "fork cleanup does not clear Inflight" 0.05;
  Alcotest.(check int) "raised request is not retried" 1 !requests;
  W.For_testing.reset_contention_rearms scheduler ~keep:None;
  Alcotest.check_raises "reset admits a fresh request" failure
    (fun () -> ignore (schedule () : W.rearm_schedule));
  Alcotest.(check int) "reset is the explicit release of the failed request" 2 !requests
;;

(* #41422: the drain entry prunes consumed candidate rows the replay gate
   cannot re-mint, before roots are ensured. A prune failure must never stop
   judgment work, so an injected failure would only be logged and the wake
   would proceed; this fixture exercises the successful prune. *)
let test_drain_prunes_consumed_rows_behind_the_board_cursor () =
  with_temp_base "board-attention-worker-prune-on-drain" @@ fun base_path ->
  let consumed_status =
    A.Consumed
      { resolution = A.Judged_and_delivered { judgment = judgment (provenance "prune") J.Not_relevant; delivery = A.Not_relevant }
      ; consumed_at = 11.0
      }
  in
  let consumed_row =
    let row = candidate ~id:"candidate-prune" ~recorded_at:1.0 () in
    { row with
      signal = { row.signal with updated_at = Some 10.0 }
    ; status = consumed_status
    }
  in
  let prepare candidate = Ok candidate in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    Alcotest.fail "a ledger with only consumed rows dispatched a judgment"
  in
  (* Without a cursor the replay gate could re-mint the signal at any time,
     so the drain keeps the row and runs out of work without dispatching. *)
  ignore (record ~base_path consumed_row : A.candidate);
  (match
     ok
       "drain without a cursor keeps the consumed row"
       (process ~base_path ~prepare ~execute)
   with
   | W.Idle -> ()
   | W.Contended _ | W.Rescan_later _
   | W.Judgment_completed _ | W.Candidate_already_consumed _
   | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "a consumed-only ledger produced partition work");
  let kept =
    ok "load without cursor" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  Alcotest.(check bool) "no cursor keeps every row" true (kept = [ consumed_row ]);
  (* The keeper's board cursor has passed the signal coordinate, so the
     replay gate can never re-mint it: the same drain now removes the row. *)
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  (match
     ok
       "drain behind the cursor prunes"
       (process ~base_path ~prepare ~execute)
   with
   | W.Idle -> ()
   | W.Contended _ | W.Rescan_later _
   | W.Judgment_completed _ | W.Candidate_already_consumed _
   | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "a pruned ledger produced partition work");
  let remaining =
    ok "load after pruned drain" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  Alcotest.(check int) "the consumed row behind the cursor was pruned" 0 (List.length remaining)
;;

(* A Keeper that stays up must not keep one settled receipt per judgment until
   its next restart. The wake after a Not_relevant judgment settled drops the
   receipt of the now-Consumed candidate. *)
let test_drain_drops_the_settled_receipt_of_a_consumed_candidate () =
  with_temp_base "board-attention-worker-settled-prune-on-drain" @@ fun base_path ->
  let discarded = record ~base_path (candidate ~id:"candidate-settled-prune" ()) in
  let judged = ref 0 in
  let execute ~before_visit ~on_advance:_ prepared =
    incr judged;
    let attempt = provenance ("attempt-" ^ A.(prepared.candidate_id)) in
    walk_recorded "bind" (before_visit (P.Http_visit attempt));
    Ok (judgment attempt J.Not_relevant)
  in
  let prepare candidate = Ok candidate in
  (match ok "judge the discard" (process ~base_path ~prepare ~execute) with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id discarded.candidate_id -> ()
   | W.Judgment_completed _ | W.Idle | W.Contended _ | W.Rescan_later _
   | W.Candidate_already_consumed _ | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "fixture did not complete the discard's judgment");
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Consumed _, P.Settled _ -> ()
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "fixture did not settle the consumed candidate");
  (match ok "next wake" (process ~base_path ~prepare ~execute) with
   | W.Idle -> ()
   | W.Contended _ | W.Rescan_later _ | W.Judgment_completed _
   | W.Candidate_already_consumed _ | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "a settled-only ledger produced partition work");
  Alcotest.(check int) "the candidate was judged once" 1 !judged;
  Alcotest.(check int)
    "the consumed candidate's settled receipt is gone"
    0
    (List.length (ok "load partitions" (P.load ~base_path ~keeper_name:"alpha")))
;;

(* Helpers for the two overlap tests below. The first reads the ledger
   pair the way the wake does after its two prunes; the second re-runs the
   wake's two prunes plus the candidate read as one seam. *)

let read_candidate_and_roots ~base_path =
  (* Read both ledgers back-to-back, exactly the way
     [process_next_with_claim_ready_exact_current] does after its two
     prunes, so the assertions below read the same pair that root
     minting saw. *)
  let candidates =
    ok "load candidates for roots" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  let partitions = ok "load partitions for roots" (P.load ~base_path ~keeper_name:"alpha") in
  (candidates, partitions)
;;

(* Both prunes plus the post-prune ledger read, with no work to do: the
   exact seam of a wake that drains the ledgers the way the worker does.
   Runs the two prunes even when the ledger is empty, so the helper
   exercises the same path the overlap tests need. *)
let drain ~base_path =
  ignore
    (ok "drain with nothing to do"
       (W.For_testing.process_next_with_claim_ready_exact
          ~claim_ready_exact:(fun ~now:_ ~worker_epoch:_ ~base_path:_ ~keeper_name:_
                                ~partition_id:_ ~generation:_ ->
            Ok None)
          ~now:(fun () -> 3.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare:(fun candidate -> Ok candidate)
          ~execute:(fun ~before_visit:_ ~on_advance:_ _candidate ->
            Alcotest.fail "an empty ledger dispatched a judgment")))
;;

(* The wake's ordering property after a full consume/drain/settle overlap:
   the consumed row survives until the wake after the settlement, the read
   after that wake's prunes sees an empty candidate ledger, and root minting
   over either read appends nothing. This pins the
   shipped order's outcome directly (the #41506 tripwire lives in the next
   test, which drives the settlement through the seam's hook). *)
let test_drain_then_settle_does_not_mint_a_ready_root () =
  with_temp_base "board-attention-worker-drain-then-settle" @@ fun base_path ->
  let kept = record ~base_path (candidate ~id:"candidate-overlap-judged" ()) in
  let (selected : A.candidate), completed_judgment = complete_next ~base_path J.Relevant in
  Alcotest.(check string) "the judged candidate is ours" kept.candidate_id
    selected.candidate_id;
  ignore
    (delivered
       "deliver the judged candidate's Relevant verdict"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:kept.candidate_id
          ~judgment:completed_judgment)
      : A.candidate);
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  drain ~base_path;
  ignore
    (ok "settle the completed snapshot"
       (W.For_testing.deliver_and_settle_completed
          ~base_path
          ~keeper_name:"alpha"
          (load_one_partition ~base_path)));
  let only_settled label =
    List.iter
      (fun (partition : P.t) ->
         match partition.state with
         | P.Settled _ -> ()
         | _ -> Alcotest.failf "%s: the settlement minted a fresh Ready partition" label)
      (ok "load partitions after minting" (P.load ~base_path ~keeper_name:"alpha"))
  in
  (* The drain above ran while the partition was still Completed, and a prune
     keeps a Consumed row whose partition has not settled. The row therefore
     outlives the settlement by one wake; minting over it must add nothing. *)
  let candidates, _ = read_candidate_and_roots ~base_path in
  ignore
    (ok "mint roots after settlement"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  (match candidates with
   | [ { A.status = A.Consumed _; candidate_id; _ } ] ->
     Alcotest.(check string) "the row kept for one wake is the consumed candidate"
       kept.candidate_id candidate_id
   | _ -> Alcotest.fail "expected exactly the consumed row before the next wake");
  only_settled "before the next wake";
  drain ~base_path;
  let candidates, _ = read_candidate_and_roots ~base_path in
  ignore
    (ok "mint roots after the next wake"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  Alcotest.(check int) "the consumed row was pruned" 0 (List.length candidates);
  only_settled "after the next wake"
;;

(* The owner settlement, which runs without the worker lock, is landed in
   the gap the seam's hook defines: immediately before the wake's first
   prune. Under the shipped order — read after both prunes — the seam's
   returned list is post-prune, it no longer names X, and minting over it
   appends nothing. Moving the candidate read in front of the prunes (the
   pre-#41506 order) does not change when the prunes run, so X's row and its
   settled receipt are dropped just the same; what changes is the list
   minted over. That stale list still names X as Judged, and [ensure_roots]
   over a candidate whose partition just settled re-creates the Ready root
   the settled receipt no longer authorizes — the wedge #41506 closed. This
   test is the tripwire for that revert. *)
let test_owner_settlement_before_the_prunes_does_not_mint_a_ready_root () =
  with_temp_base "board-attention-worker-settle-between-read-and-roots" @@ fun base_path ->
  let kept = record ~base_path (candidate ~id:"candidate-overlap-race" ()) in
  let (selected : A.candidate), completed_judgment = complete_next ~base_path J.Relevant in
  Alcotest.(check string) "the judged candidate is ours" kept.candidate_id
    selected.candidate_id;
  (* X's signal token is (42.0, "candidate-overlap-race") and the cursor
     (50.0, "cursor-post") sorts after it, so X's consumed row is removable
     behind the cursor as soon as the settlement consumes it. *)
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  (* The seam's hook fires immediately before the first prune. The owner
     settlement in the hook consumes X (the wake recorded the judgment on
     the partition's Completed item, not the candidate ledger, so the row
     is still Pending until the settlement consumes it) and settles X's
     partition. *)
  let hook_fired = ref 0 in
  (* The wake body: the seam's returned list feeds [ensure_roots] exactly as
     [process_next_with_claim_ready_exact_current] does. The stale list (read
     before the prunes) is the whole difference between the two orders: the
     hook fires immediately before the first prune, so under the shipped
     order the read that follows the prunes cannot name X, while under the
     pre-#41506 order the read sits before them and the list still does. *)
  let candidates =
    ok "drain with the settlement before the candidate prune"
      (W.For_testing.prunes_and_read
         ~base_path
         ~keeper_name:"alpha"
         ~hook:(fun () ->
           incr hook_fired;
           (* The delivery replays the exact judgment the wake recorded. The
              worker records the judgment on the partition's Completed item,
              not the candidate ledger, so the candidate row is still Pending
              here: consume it first (what the owner's delivery does), then
              settle the partition over it. *)
           ignore
             (delivered
                "owner settlement consumes X"
                (A.apply_judgment_and_deliver
                   ~base_path
                   ~keeper_name:"alpha"
                   ~candidate_id:kept.candidate_id
                   ~judgment:completed_judgment)
              : A.candidate);
           ignore
             (ok "settle X's partition without the worker lock"
                (W.For_testing.deliver_and_settle_completed
                   ~base_path
                   ~keeper_name:"alpha"
                   (load_one_partition ~base_path))))
         ())
  in
  Alcotest.(check int) "the hook fired once" 1 !hook_fired;
  (* The seam's returned list is the wake's ensure_roots input, so assert it
     directly: with the settlement in the hook, the list must not name X in
     any status. Every variant that puts the candidate read in front of the
     candidate prune hands this list a stale row (Pending or Consumed,
     depending on whether the hook's delivery ran before the read) and fails
     here. A read that sits after the candidate prune is a post-prune list
     by construction and cannot fail here — that is the point: the shipped
     order's list is exactly the post-prune one. A read between the two
     prunes is OUT of this tripwire's scope; covering it is tracked in
     task-2233. *)
  Alcotest.(check bool) "the list the wake read is post-prune" false
    (List.exists
       (fun (c : A.candidate) -> String.equal c.candidate_id kept.candidate_id)
       candidates);
  ignore
    (ok "mint roots over the list the wake read"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  (* The ledger read, after the seam: X's row and settled receipt are gone
     from the store, because the settlement in the hook consumed X behind a
     cursor the wake had already passed and both prunes then ran. A revert
     that moved the read before the candidate prune keeps the ledger
     unchanged at this point — the hook consumed X behind the passed cursor,
     so the candidate prune (now after the read) still finds and removes the
     row, which is what the residue check below catches. *)
  let candidates, partitions = read_candidate_and_roots ~base_path in
  (* The prunes (which ran after the hook's settlement) dropped X's consumed
     row and its settled receipt: the ledger keeps no row naming X, and root
     minting over the settled partition appends nothing. *)
  let residue =
    List.filter
      (fun (c : A.candidate) -> String.equal c.candidate_id kept.candidate_id)
      candidates
  in
  (match residue with
   | [] -> ()
   | [ candidate ] ->
     let label =
       match candidate.status with
       | A.Pending _ -> "Pending"
       | A.Judged _ -> "Judged"
       | A.Consumed _ -> "Consumed"
       | A.Judgment_failed _ -> "Judgment_failed"
     in
     Alcotest.failf "the pruned candidate's row survived the wake: status=%s" label
   | _ -> Alcotest.fail "unexpected duplicate rows");
  List.iter
    (fun (partition : P.t) ->
       match partition.state with
       | P.Settled _ -> ()
       | _ ->
         Alcotest.failf
           "the wake minted a fresh Ready root over the settled partition: %s"
           partition.partition_id)
    partitions
;;

(* A candidate read that sits between the two prunes is post-prune by
   construction, so the #41506 tripwire above cannot catch a settlement
   that lands in the OTHER gap: between that read and the settled-receipt
   prune. This test pins exactly that seam. The [before_receipt_prune] hook
   lands the owner settlement there: the between-prunes read has already
   returned the stale list (naming X as Judged), the settlement consumes X
   and settles X's partition, and minting roots over that stale list raises
   a fresh Ready root over the settled partition — the same wedge #41506
   closed, one gap later. *)
let test_owner_settlement_between_the_prunes_does_not_mint_a_ready_root () =
  with_temp_base "board-attention-worker-settle-between-prunes" @@ fun base_path ->
  let kept = record ~base_path (candidate ~id:"candidate-overlap-race-2" ()) in
  let (selected : A.candidate), completed_judgment = complete_next ~base_path J.Relevant in
  Alcotest.(check string) "the judged candidate is ours" kept.candidate_id
    selected.candidate_id;
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  let hook_fired = ref 0 in
  let candidates =
    ok "drain with the settlement before the receipt prune"
      (W.For_testing.prunes_and_read
         ~base_path
         ~keeper_name:"alpha"
         ~before_receipt_prune:(fun () ->
           incr hook_fired;
           (* Same owner settlement as the first overlap test: consume X,
              then settle X's partition. The between-prunes read has already
              returned its list, so the settlement lands after the read and
              before the receipt prune. *)
           ignore
             (delivered
                "owner settlement consumes X"
                (A.apply_judgment_and_deliver
                   ~base_path
                   ~keeper_name:"alpha"
                   ~candidate_id:kept.candidate_id
                   ~judgment:completed_judgment)
              : A.candidate);
           ignore
             (ok "settle X's partition without the worker lock"
                (W.For_testing.deliver_and_settle_completed
                   ~base_path
                   ~keeper_name:"alpha"
                   (load_one_partition ~base_path))))
         ())
  in
  Alcotest.(check int) "the hook fired once" 1 !hook_fired;
  ignore
    (ok "mint roots over the list the wake read"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  let candidates, partitions = read_candidate_and_roots ~base_path in
  let residue =
    List.filter
      (fun (c : A.candidate) -> String.equal c.candidate_id kept.candidate_id)
      candidates
  in
  (match residue with
   | [] -> ()
   (* A settle later in the same wake may drop the consumed row too; the
      invariant is the one the partition check below asserts, not the row.
      Only a stale non-consumed row matters: with the between-prunes read
      in front of the prunes, the minted-over list still names X as Judged,
      and the settlement's own delivery re-creates that Judged row after
      the prunes — a survive-the-wake failure the partition check alone
      would not witness. *)
   | [ candidate ] ->
     (match candidate.status with
      | A.Judged _ | A.Pending _ ->
        let label =
          match candidate.status with
          | A.Pending _ -> "Pending"
          | A.Judged _ -> "Judged"
          | A.Consumed _ -> "Consumed"
          | A.Judgment_failed _ -> "Judgment_failed"
        in
        Alcotest.failf
          "the settled candidate's stale row survived the wake: status=%s"
          label
      | A.Consumed _ | A.Judgment_failed _ -> ())
   | _ -> Alcotest.fail "unexpected duplicate rows");
  List.iter
    (fun (partition : P.t) ->
       match partition.state with
       | P.Settled _ -> ()
       | _ ->
         Alcotest.failf
           "the wake minted a fresh Ready root over the settled partition: %s"
           partition.partition_id)
    partitions
;;

(* Not every slot the walk passed rested, so a failure can be about this
   input. The candidate records the failure with the last visit the walk
   bound, the failure reaches the Keeper's queue once in place of a judgment,
   at the urgency the laws give, without an owner wake, and both the
   candidate and its root are done: the next drain does not walk it again. *)
let test_a_failed_walk_reaches_the_keeper_once () =
  with_temp_base "board-attention-worker-judgment-failed" @@ fun base_path ->
  let owner = register_running_owner ~base_path "alpha" in
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "terminal" in
  let calls = ref 0 in
  let execute ~before_visit ~on_advance:_ _candidate =
    incr calls;
    walk_recorded "bind terminal attempt" (before_visit (P.Http_visit exact));
    Error
      (E.Lane_exhausted
         { standing = Masc.Exact_lane_walk.Not_every_slot_resting
         ; detail = "provider refused the request"
         })
  in
  Masc.Keeper_wake_flag.set owner.fiber_wakeup false;
  (match
     ok
       "execution error"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_failed
       { candidate_id; detail; delivery = W.Failure_delivered_and_settled }
     when String.equal candidate_id persisted.candidate_id
          && String.equal detail "provider refused the request" -> ()
   | _ -> Alcotest.fail "a walk that can fail on its input did not fail its root");
  let settled = load_one_partition ~base_path in
  (match settled.state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "the root did not settle after its failure was delivered");
  (match (load_one_candidate ~base_path).status with
   | A.Consumed
       { resolution =
           A.Failed_and_delivered
             { failure =
                 { last_visit = Some (A.Http_visit recorded)
                 ; partition_id
                 ; partition_generation
                 ; _
                 }
             ; delivery = A.Failure_enqueued_to_keeper_lane
             }
       ; _
       }
     when same_provenance recorded exact
          && String.equal partition_id settled.partition_id
          && P.Generation.next partition_generation = Ok settled.generation -> ()
   | A.Pending _ | A.Judged _ | A.Judgment_failed _ | A.Consumed _ ->
     Alcotest.fail "the candidate did not consume the failure of its root");
  (match attention_events ~base_path ~keeper_name:"alpha" with
   | [ (candidate_id, Event_queue.Judgment_failed, urgency) ]
     when String.equal candidate_id persisted.candidate_id && urgency = failure_urgency -> ()
   | _ -> Alcotest.fail "the Keeper queue does not hold one failure fact at the laws' urgency");
  Alcotest.(check bool) "no owner wake for a failure fact" false (Masc.Keeper_wake_flag.get owner.fiber_wakeup);
  (* The same Board event recorded again is the same candidate. *)
  (match A.record ~base_path (candidate ()) with
   | A.Duplicate { status = A.Consumed _; _ } -> ()
   | A.Duplicate _ | A.Recorded _ | A.Record_error _ ->
     Alcotest.fail "recording the same event again did not return the consumed candidate");
  (match
     ok
       "the failed candidate is not walked again"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Idle -> ()
   | _ -> Alcotest.fail "a failed candidate became claimable");
  Alcotest.(check int) "one walk" 1 !calls;
  Alcotest.(check int)
    "one failure fact"
    1
    (List.length (attention_events ~base_path ~keeper_name:"alpha"))
;;

(* The owner queue refuses the failure fact while a shutdown holds its
   intake. The candidate keeps the failure with the refusal as its last
   delivery failure and the root stays Failed. The next drain puts the fact
   in and settles. *)
(* Fence the Keeper's durable intake as a shutdown does, so its queue
   refuses every event until [release_queue]. *)
let hold_queue ~base_path =
  let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
  (match
     Masc.Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name:"alpha"
       ~operation_id
   with
   | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
     Alcotest.fail "a fresh Keeper is already shutdown-fenced");
  operation_id
;;

let release_queue ~base_path operation_id =
  match
    Masc.Keeper_shutdown_intake_fence.rollback_shutdown
      ~base_path
      ~keeper_name:"alpha"
      ~operation_id
  with
  | Masc.Keeper_shutdown_intake_fence.Rolled_back -> ()
  | Masc.Keeper_shutdown_intake_fence.Not_reserved
  | Masc.Keeper_shutdown_intake_fence.Reserved_by_other _ ->
    Alcotest.fail "the shutdown reservation did not roll back"
;;

(* A walk that passed a slot which did not rest: its root fails. *)
let input_failure_walk ~before_visit ~on_advance:_ (candidate : A.candidate) =
  walk_recorded "bind" (before_visit (P.Http_visit (provenance candidate.candidate_id)));
  Error
    (E.Lane_exhausted
       { standing = Masc.Exact_lane_walk.Not_every_slot_resting
       ; detail = "provider refused the request"
       })
;;

let test_a_refused_failure_fact_waits_for_the_next_drain () =
  with_temp_base "board-attention-worker-failure-refused" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let operation_id = hold_queue ~base_path in
  (match
     ok
       "walk while the queue is held"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute:input_failure_walk)
   with
   | W.Partition_failed { delivery = W.Failure_waiting_for_delivery; _ } -> ()
   | _ -> Alcotest.fail "the walk's failure did not wait for its delivery");
  (match (load_one_candidate ~base_path).status with
   | A.Judgment_failed
       { last_delivery_failure = Some { kind = A.Durable_delivery_unavailable; _ }; _ } -> ()
   | A.Pending _ | A.Judged _ | A.Judgment_failed _ | A.Consumed _ ->
     Alcotest.fail "the refused failure fact left no delivery failure on its candidate");
  (match (load_one_partition ~base_path).state with
   | P.Failed _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Settled _ | P.Blocked _ ->
     Alcotest.fail "a refused failure fact moved its root");
  Alcotest.(check int)
    "nothing in the held queue"
    0
    (List.length (attention_events ~base_path ~keeper_name:"alpha"));
  release_queue ~base_path operation_id;
  (match
     ok
       "next drain"
       (W.For_testing.drain_available
          ~yield:(fun () -> ())
          ~now:(fun () -> 4.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare:(fun candidate -> Ok candidate)
          ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
            Alcotest.fail "a failed candidate was walked again"))
   with
   | W.Drained _ -> ()
   | W.Retry_later _ | W.Lane_deferred _ | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the next drain did not finish");
  (match failure_delivery_of (load_one_candidate ~base_path) with
   | Some A.Failure_enqueued_to_keeper_lane -> ()
   | Some (A.Parent_not_discoverable | A.Keeper_authored_not_forwarded) | None ->
     Alcotest.fail "the next drain did not deliver the failure");
  (* The drain's first pass settled the root. Its candidate is consumed, so
     the same drain's settled-receipt prune (#41422) dropped the receipt:
     no root holds the candidate any more. *)
  (match ok "load roots after the drain" (P.load ~base_path ~keeper_name:"alpha") with
   | [] -> ()
   | _ :: _ -> Alcotest.fail "the delivered failure left its root behind");
  match attention_events ~base_path ~keeper_name:"alpha" with
  | [ (candidate_id, Event_queue.Judgment_failed, _) ]
    when String.equal candidate_id persisted.candidate_id -> ()
  | _ -> Alcotest.fail "the next drain did not put one failure fact in"
;;

(* On a quiet Board no new signal wakes the worker. The drain that leaves a
   failure waiting arms the maintenance-pulse wake; the drain that wake
   brings delivers the failure and cancels the wake. *)
let test_a_waiting_failure_arms_the_maintenance_wake () =
  with_temp_base "board-attention-worker-failure-rearm" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let tasks = Queue.create () in
  let wakes = ref 0 in
  let scheduler =
    W.For_testing.make_deferred_rearm_scheduler
      ~fork:(fun task -> Queue.add task tasks)
      ~sleep:(fun _ -> ())
      ~request:(fun () ->
        incr wakes;
        Ok Wake.Signaled)
      ~delay_s:60.0
  in
  let drain label execute =
    ok
      label
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute)
  in
  let operation_id = hold_queue ~base_path in
  let waiting = drain "drain while the queue is held" input_failure_walk in
  (match waiting with
   | W.Failure_delivery_waiting { candidate_id; progress = { judgments = 0; steps = 1 } }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Failure_delivery_waiting _ | W.Drained _ | W.Retry_later _ | W.Lane_deferred _
   | W.Awaiting_registry_fence _ ->
     Alcotest.fail "a refused failure fact did not leave the drain waiting");
  W.For_testing.apply_deferred_rearm scheduler waiting;
  Alcotest.(check int) "one maintenance wake armed" 1 (Queue.length tasks);
  release_queue ~base_path operation_id;
  Queue.take tasks ();
  Alcotest.(check int) "the maintenance wake fired" 1 !wakes;
  let delivered =
    drain "the woken drain" (fun ~before_visit:_ ~on_advance:_ _ ->
      Alcotest.fail "a failed candidate was walked again")
  in
  (match delivered with
   | W.Drained { judgments = 0; steps = 0 } -> ()
   | W.Drained _ | W.Retry_later _ | W.Lane_deferred _ | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ -> Alcotest.fail "the woken drain did not finish");
  (match failure_delivery_of (load_one_candidate ~base_path) with
   | Some A.Failure_enqueued_to_keeper_lane -> ()
   | Some (A.Parent_not_discoverable | A.Keeper_authored_not_forwarded) | None ->
     Alcotest.fail "the woken drain did not deliver the failure");
  W.For_testing.apply_deferred_rearm scheduler delivered;
  (* A wake skipped on a metadata read re-arms only while deferred work is
     left, so this shows the delivered failure cancelled it. *)
  W.For_testing.rearm_deferred_after_skipped_wake
    scheduler
    (W.Keeper_meta_read_failed "transient metadata read");
  Alcotest.(check int) "no wake left after the delivery" 0 (Queue.length tasks)
;;

(* A comment whose parent no Keeper may discover delivers no failure fact:
   the candidate is consumed as [Parent_not_discoverable] and the queue stays
   empty. *)
let test_a_failure_under_an_unlisted_parent_sends_no_event () =
  with_temp_base "board-attention-worker-failure-unlisted" @@ fun base_path ->
  let parent =
    match
      Masc.Board_dispatch.create_post
        ~author:"external-author"
        ~title:"Unlisted thread"
        ~content:"Persisted Board evidence"
        ~hearth:"hearth-1"
        ~visibility:Masc.Board.Unlisted
        ~post_kind:Masc.Board.Human_post
        ()
    with
    | Ok post -> Masc.Board.Post_id.to_string post.id
    | Error error -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string error)
  in
  let failure : A.judgment_failure =
    { last_visit = None
    ; partition_id = "ba-root-unlisted"
    ; partition_generation = Masc.Keeper_board_attention_partition_generation.initial
    ; failed_at = 2.0
    }
  in
  let failed : A.failed_state = { failure; last_delivery_failure = None } in
  let comment =
    { (keeper_candidate
         ~keeper_name:"alpha"
         ~author:A.Human_author
         ~recorded_at:1.0
         (comment_signal ~post_id:parent ~author:"external-author" 1))
      with
      status = A.Judgment_failed failed
    }
  in
  let comment = record ~base_path comment in
  (match ok "consume the failure" (A.consume_failed ~base_path comment failed) with
   | A.Failure_consumed { candidate; wake = None } ->
     (match failure_delivery_of candidate with
      | Some A.Parent_not_discoverable -> ()
      | Some (A.Failure_enqueued_to_keeper_lane | A.Keeper_authored_not_forwarded) | None ->
        Alcotest.fail "an Unlisted parent was not recorded as not discoverable")
   | A.Failure_consumed { wake = Some _; _ } ->
     Alcotest.fail "a failure with no event asked for a wake"
   | A.Failure_delivery_failed _ | A.Failure_parent_unreadable _ ->
     Alcotest.fail "the failure under an Unlisted parent was not consumed");
  Alcotest.(check int)
    "no failure fact for an Unlisted parent"
    0
    (List.length (attention_events ~base_path ~keeper_name:"alpha"))
;;

let test_bookkeeping_failure_keeps_its_cause_and_the_flow_sentence () =
  with_temp_base "board-attention-worker-bookkeeping-failure" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "bookkeeping" in
  let flow_sentence = "attempt receipt could not reach its durable boundary" in
  let execute ~before_visit ~on_advance:_ _candidate =
    walk_recorded "bind bookkeeping attempt" (before_visit (P.Http_visit exact));
    Error (E.Walk_stopped { stop = E.Flow_bookkeeping_failed; detail = flow_sentence })
  in
  (match
     ok
       "bookkeeping failure"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason =
           P.Exact_flow_bookkeeping_failed
             { detail; progress = Some (P.Bound (P.Http_visit durable)) }
       }
     when String.equal candidate_id persisted.candidate_id
          && same_provenance durable exact
          && String.equal detail flow_sentence -> ()
   | _ ->
     Alcotest.fail
       "bookkeeping failure lost its own cause, the flow sentence, or its progress");
  (* masc's own record failure stays on the partition; the candidate keeps
     its status. *)
  match (load_one_candidate ~base_path).status with
  | A.Pending _ -> ()
  | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
    Alcotest.fail "a bookkeeping failure changed the candidate"
;;

let test_completion_failure_preserves_bound_provenance () =
  with_temp_base "board-attention-worker-completion-failure" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let bound = provenance "completion-bound" in
  let mismatched = provenance "completion-mismatch" in
  let execute ~before_visit ~on_advance:_ _candidate =
    walk_recorded "bind successful exact execution" (before_visit (P.Http_visit bound));
    Ok (judgment mismatched J.Not_relevant)
  in
  (match
     ok
       "completion failure"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason =
           P.Exact_completion_failed
             { detail; progress = Some (P.Bound (P.Http_visit durable)) }
       }
     when String.equal candidate_id persisted.candidate_id
          && same_provenance durable bound
          && String.length detail > 0 -> ()
   | _ -> Alcotest.fail "completion failure lost its durable Bound provenance");
  (match (load_one_partition ~base_path).state with
   | P.Blocked
       { reason =
           P.Exact_completion_failed
             { progress = Some (P.Bound (P.Http_visit durable)); _ }
       ; _
       }
     when same_provenance durable bound -> ()
   | _ -> Alcotest.fail "completion failure did not persist its Bound progress");
  match (load_one_candidate ~base_path).status with
  | A.Pending _ -> ()
  | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
    Alcotest.fail "a failed completion changed the candidate"
;;

let test_flow_already_started_blocks_unbound_without_hot_retry () =
  with_temp_base "board-attention-worker-flow-replayed" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let calls = ref 0 in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr calls;
    Error (E.Walk_stopped { stop = E.Flow_replayed; detail = "slot-already-started: replayed" })
  in
  (match
     ok
       "flow already started"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason = P.Exact_flow_replayed None
       }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "Unbound affine-flow replay was not durably blocked");
  (match
     ok
       "flow replay is not retried"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Idle -> ()
   | _ -> Alcotest.fail "blocked affine-flow replay became claimable");
  Alcotest.(check int) "one affine-flow replay observation" 1 !calls
;;

(* A Pending candidate the lane could not judge because every slot the walk
   passed rested. Before the walk read its standing, such a candidate stopped
   instead of waiting; on 2026-09-25 that happened 1,459 times while every
   slot of the lane was in quota rest: every HTTP slot answered 429, then
   Codex reported its usage limit and Claude its quota blocked. *)
let spent_walk () : W.record_failure E.execution_error =
  E.Lane_exhausted
    { standing = Masc.Exact_lane_walk.Every_slot_resting
    ; detail =
        "ollama_cloud.deepseek: agent_core_execution_failed cause=provider refused \
         (http_status=429 refusal=rate_limited); codex usage limit; claude quota blocked"
    }
;;

let test_a_spent_lane_defers_and_the_next_drain_judges_the_candidate () =
  with_temp_base "board-attention-worker-spent-lane-defers" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "spent-lane" in
  let running_generation = ref None in
  let calls = ref 0 in
  let drain execute =
    ok
      "drain"
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute)
  in
  let spent ~before_visit ~on_advance:_ _candidate =
    incr calls;
    walk_recorded "bind spent attempt" (before_visit (P.Http_visit exact));
    running_generation := Some (load_one_partition ~base_path).generation;
    Error (spent_walk ())
  in
  (match drain spent with
   | W.Lane_deferred { candidate_id; progress = { judgments = 0; steps = 1 } }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Lane_deferred _ | W.Drained _ | W.Retry_later _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "a spent lane did not end the drain as deferred");
  Alcotest.(check int)
    "the drain stopped instead of claiming the deferred root again"
    1
    !calls;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "a spent lane moved the candidate out of Pending");
  (match load_one_partition ~base_path, !running_generation with
   | { state = P.Ready; generation; _ }, Some previous ->
     Alcotest.(check bool)
       "the root is Ready at the generation after its run"
       true
       (P.Generation.is_direct_successor ~previous generation)
   | _, None -> Alcotest.fail "the spent run never bound"
   | _, Some _ -> Alcotest.fail "the deferred root is not Ready");
  let answered ~before_visit ~on_advance:_ _candidate =
    incr calls;
    walk_recorded "bind answered attempt" (before_visit (P.Http_visit exact));
    Ok (judgment exact J.Not_relevant)
  in
  (match drain answered with
   | W.Drained { judgments = 1; steps = 1 } -> ()
   | W.Drained _ | W.Lane_deferred _ | W.Retry_later _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the next drain did not judge the deferred candidate");
  (match (load_one_candidate ~base_path).status with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "the deferred candidate was not judged and consumed");
  (* The drain's next wake drops the settled receipt of the consumed
     candidate, so no partition is left behind. *)
  Alcotest.(check int)
    "the consumed candidate's settled receipt is gone"
    0
    (List.length (ok "load partitions" (P.load ~base_path ~keeper_name:"alpha")))
;;

(* RFC-exact-lane-waits-for-a-stated-reset R5: a lane whose every HTTP slot
   waits for its provider ends as a resting walk with no attempt, because it
   bound nothing. The running root still returns to Ready, the candidate stays
   Pending, and the drain ends deferred instead of stopping the worker. *)
let test_a_held_lane_defers_without_binding () =
  with_temp_base "board-attention-worker-held-lane-defers" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let calls = ref 0 in
  let held ~before_visit:_ ~on_advance:_ _candidate =
    incr calls;
    Error
      (E.Lane_exhausted
         { standing = Masc.Exact_lane_walk.Every_slot_resting
         ; detail = "slot-held: waits until the time its provider stated"
         })
  in
  (match
     ok
       "drain"
       (W.For_testing.drain_available
          ~yield:(fun () -> ())
          ~now:(fun () -> 3.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare:(fun candidate -> Ok candidate)
          ~execute:held)
   with
   | W.Lane_deferred { candidate_id; progress = { judgments = 0; steps = 1 } }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Lane_deferred _ | W.Drained _ | W.Retry_later _ | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "a held lane did not end the drain as deferred");
  Alcotest.(check int) "the lane ran once" 1 !calls;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "a held lane moved the candidate out of Pending");
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "the held root is not Ready"
;;

(* A 402 on the last HTTP slot of a lane that declares no CLI slot. AGENT_CORE
   reads a payment refusal as the binding's, so the lane defers. *)
let test_a_payment_refusal_on_the_last_slot_defers () =
  with_temp_base "board-attention-worker-payment-refusal" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "payment-refused" in
  let execute ~before_visit ~on_advance:_ _candidate =
    walk_recorded "bind payment-refused attempt" (before_visit (P.Http_visit exact));
    Error
      (E.Lane_exhausted
         { standing = Masc.Exact_lane_walk.Every_slot_resting
         ; detail =
             "payment refused: You requested up to 384000 tokens, but can only afford 15455"
         })
  in
  (match
     ok
       "payment refusal exhaustion"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Judgment_deferred { candidate_id; detail }
     when String.equal candidate_id persisted.candidate_id
          && String.length detail > 0 -> ()
   | _ -> Alcotest.fail "a payment refusal on the last slot did not defer");
  match (load_one_candidate ~base_path).status with
  | A.Pending _ -> ()
  | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
    Alcotest.fail "a payment refusal changed the candidate"
;;

(* The older candidate's lane is spent; the newer one was already consumed,
   so settling it needs no lane call. It must not wait behind the older root,
   which a restart that returns cut runs to Ready produces. *)
let test_a_root_that_needs_no_lane_is_not_held_behind_a_spent_one () =
  with_temp_base "board-attention-worker-lane-free-first" @@ fun base_path ->
  let waiting = record ~base_path (candidate ~id:"candidate-waiting" ~recorded_at:1.0 ()) in
  let consumed = record ~base_path (candidate ~id:"candidate-consumed" ~recorded_at:2.0 ()) in
  ignore
    (ok "create Ready roots" (P.ensure_roots ~base_path ~keeper_name:"alpha" [ waiting; consumed ])
     : int);
  let exact = provenance "lane-free-first" in
  ignore
    (delivered
       "consume the newer candidate outside the worker"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:consumed.candidate_id
          ~judgment:(judgment exact J.Not_relevant))
     : A.candidate);
  let lane_calls = ref [] in
  let outcome =
    ok
      "drain"
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ observed ->
           lane_calls := !lane_calls @ [ observed.A.candidate_id ];
           walk_recorded "bind spent attempt" (before_visit (P.Http_visit exact));
           Error (spent_walk ())))
  in
  (match outcome with
   | W.Lane_deferred { candidate_id; progress = { judgments = 0; steps = 2 } }
     when String.equal candidate_id waiting.candidate_id -> ()
   | W.Lane_deferred _ | W.Drained _ | W.Retry_later _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the drain did not settle the lane-free root before deferring");
  Alcotest.(check (list string))
    "only the waiting candidate needed the lane"
    [ waiting.candidate_id ]
    !lane_calls;
  let state_of candidate_id =
    ok "load partitions" (P.load ~base_path ~keeper_name:"alpha")
    |> List.find_opt (fun (partition : P.t) -> String.equal partition.candidate_id candidate_id)
    |> Option.map (fun (partition : P.t) -> partition.state)
  in
  (* Settled on the first step; the second step's wake then drops the
     receipt because its candidate is Consumed. Either way it did not wait. *)
  (match state_of consumed.candidate_id with
   | Some (P.Settled _) | None -> ()
   | Some (P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _) ->
     Alcotest.fail "the lane-free root waited behind the spent one");
  match state_of waiting.candidate_id with
  | Some P.Ready -> ()
  | Some _ | None -> Alcotest.fail "the spent root is not Ready"
;;

let test_restart_returns_a_cut_bound_run_to_ready () =
  (* A restart that cuts a bound run is not a judgment about its candidate.
     Each claim starts a fresh AGENT_CORE flow, so the next claim judges the
     candidate without an operator. *)
  with_temp_base "board-attention-worker-interrupted-ready" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "interrupted-bound" in
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
               walk_recorded "bind interrupted attempt" (before_visit (P.Http_visit exact));
               Eio.Promise.resolve publish_entered ();
               Eio.Promise.await never)
          : (W.step, string) result))
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check int)
    "recovery releases one cut run"
    1
    (ok
       "recover interrupted Bound"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  (match (load_one_partition ~base_path).state with
   | P.Ready -> ()
   | _ -> Alcotest.fail "a cut bound run did not return to Ready");
  match
    ok
      "judge after restart"
      (process
         ~base_path
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
           walk_recorded "bind after restart" (before_visit (P.Http_visit exact));
           Ok (judgment exact J.Not_relevant)))
  with
  | W.Judgment_completed { candidate_id; _ }
    when String.equal candidate_id persisted.candidate_id -> ()
  | _ -> Alcotest.fail "the candidate was not judged after the restart"
;;

let test_bound_cancellation_is_prompt_and_process_recoverable () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-bound-cancel" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let exact = provenance "cancelled-bound" in
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let returned = Atomic.make false in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
              walk_recorded "bind cancelled attempt" (before_visit (P.Http_visit exact));
              Eio.Promise.resolve publish_entered ();
              Eio.Promise.await never)
          : (W.step, string) result);
       Atomic.set returned true)
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check bool) "cancellation did not return normally" false (Atomic.get returned);
  (match load_one_partition ~base_path with
   | { state = P.Running { progress = P.Bound (P.Http_visit durable); _ }; _ }
     when same_provenance durable exact -> ()
   | _ -> Alcotest.fail "cancellation performed partition I/O before returning");
  Alcotest.(check int)
    "process-start recovery releases one Bound execution"
    1
    (ok
       "recover cancelled Bound"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "process-start recovery did not return the cut Bound run to Ready"
;;

let test_released_cancellation_is_prompt_and_process_recoverable () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-advancing-cancel" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let failed = provenance "cancelled-failed" in
  let next = P.Cli_slot { runtime_id = "cli-cancelled-next" } in
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let returned = Atomic.make false in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit ~on_advance _candidate ->
              walk_recorded "bind failed attempt" (before_visit (P.Http_visit failed));
              walk_recorded
                "record the move after the failed attempt"
                (on_advance ~left:(P.Http_slot { slot_id = failed.slot_id }) ~next);
              Eio.Promise.resolve publish_entered ();
              Eio.Promise.await never)
          : (W.step, string) result);
       Atomic.set returned true)
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check bool) "released cancellation did not return" false (Atomic.get returned);
  (match load_one_partition ~base_path with
   | { state =
         P.Running
           { progress =
               P.Advancing { last_bound = Some (P.Http_visit durable); next = durable_next }
           ; _
           }
     ; _
     }
     when same_provenance durable failed && durable_next = next ->
    ()
   | _ -> Alcotest.fail "cancellation lost durable advancement evidence");
  Alcotest.(check int)
    "process-start recovery releases one advancing execution"
    1
    (ok
       "recover cancelled released execution"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "process-start recovery did not return the cut advancing run to Ready"
;;

let test_unbound_cancellation_waits_for_process_start_recovery () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-unbound-cancel" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let returned = Atomic.make false in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit:_ ~on_advance:_ _candidate ->
              Eio.Promise.resolve publish_entered ();
              Eio.Promise.await never)
          : (W.step, string) result);
       Atomic.set returned true)
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check bool) "unbound cancellation did not return" false (Atomic.get returned);
  (match (load_one_partition ~base_path).state with
   | P.Running { progress = P.Unbound; _ } -> ()
   | _ -> Alcotest.fail "Unbound cancellation was released before process-start recovery");
  Alcotest.(check int)
    "process-start recovery resolves one Unbound claim"
    1
    (ok
       "recover Unbound claim"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "process-start recovery did not return Unbound to Ready"
;;

let test_terminal_root_does_not_strand_ready_sibling () =
  with_temp_base "board-attention-worker-terminal-sibling" @@ fun base_path ->
  let first = record ~base_path (candidate ~id:"terminal-first" ~recorded_at:1.0 ()) in
  let sibling = record ~base_path (candidate ~id:"ready-sibling" ~recorded_at:2.0 ()) in
  let sibling_exact = provenance "sibling" in
  let calls = ref [] in
  ignore
    (ok
       "drain terminal then sibling"
       (W.For_testing.drain_available
       ~yield:(fun () -> ())
       ~now:(fun () -> 3.0)
       ~worker_epoch:(P.Worker_epoch.generate ())
       ~base_path
       ~keeper_name:"alpha"
       ~prepare:(fun candidate -> Ok candidate)
       ~execute:(fun ~before_visit ~on_advance:_ observed ->
         calls := !calls @ [ observed.A.candidate_id ];
         if String.equal observed.candidate_id first.candidate_id
         then
           Error
             (E.Lane_exhausted
                { standing = Masc.Exact_lane_walk.Not_every_slot_resting
                ; detail = "provider exhausted"
                })
         else (
           walk_recorded "bind sibling" (before_visit (P.Http_visit sibling_exact));
           (* Relevant, not Not_relevant: this test's subject is the drain
              continuing past a terminal root, and its final assertion reads
              the sibling as Completed — the pre-task-1666 resting state.
              A Not_relevant verdict now settles inside the worker fiber, so
              the sibling would be past Completed before this test looks. *)
           Ok (judgment sibling_exact J.Relevant))))
     : W.drain_outcome);
  Alcotest.(check (list string))
    "terminal root and sibling were each visited once"
    [ first.candidate_id; sibling.candidate_id ]
    !calls;
  let partitions = ok "load sibling partitions" (P.load ~base_path ~keeper_name:"alpha") in
  let state_for candidate_id =
    List.find_opt
      (fun (partition : P.t) -> String.equal partition.candidate_id candidate_id)
      partitions
    |> Option.map (fun (partition : P.t) -> partition.state)
  in
  (* The terminal root failed and delivered its failure in the same step, so
     it settled; the sibling's step pruned that settled receipt because the
     candidate is consumed (#41422). *)
  (match state_for first.candidate_id with
   | None -> ()
   | Some _ -> Alcotest.fail "the first terminal root stayed after its failure went out");
  let candidates =
    ok "load candidates after the drain" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  (match
     List.find_opt
       (fun (candidate : A.candidate) ->
          String.equal candidate.candidate_id first.candidate_id)
       candidates
     |> Option.map failure_delivery_of
   with
   | Some (Some A.Failure_enqueued_to_keeper_lane) -> ()
   | Some (Some (A.Parent_not_discoverable | A.Keeper_authored_not_forwarded))
   | Some None | None -> Alcotest.fail "the first terminal root did not deliver its failure");
  match state_for sibling.candidate_id with
  | Some (P.Completed _) -> ()
  | Some _ | None -> Alcotest.fail "Ready sibling did not complete after terminal root"
;;

let test_completed_startup_replays_owner_wake () =
  with_temp_base "board-attention-worker-completed-replay" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let exact = provenance "replay" in
  ignore
    (ok
       "complete before replay"
       (process
          ~base_path
          ~prepare:(fun candidate -> Ok candidate)
          ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
            walk_recorded "bind replay attempt" (before_visit (P.Http_visit exact));
            Ok (judgment exact J.Relevant)))
      : W.step);
  let wake_count = ref 0 in
  let wake_owner ~base_path:_ ~keeper_name:_ =
    incr wake_count;
    Masc.Keeper_registry.Signaled
  in
  (match
     ok
       "replay completed wake"
       (W.For_testing.replay_completed_owner_wake
          ~base_path
          ~keeper_name:"alpha"
          ~wake_owner)
   with
   | Some Masc.Keeper_registry.Signaled -> ()
   | Some _ | None -> Alcotest.fail "Completed startup replay did not wake its owner");
  Alcotest.(check int) "one replay wake" 1 !wake_count
;;

let test_existing_judgment_skips_exact_flow () =
  with_temp_base "board-attention-worker-existing-judgment" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "existing-judged" in
  ignore
    (recorded
       "record prior judgment"
       (A.record_judgment ~base_path persisted (judgment exact J.Relevant))
      : A.candidate);
  (match
     ok
       "complete existing judgment"
       (process
          ~base_path
          ~prepare:(fun _ -> Alcotest.fail "prior judgment invoked exact preparation")
          ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
            Alcotest.fail "prior judgment invoked exact execution"))
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "prior judgment was not completed without exact execution");
  match (load_one_partition ~base_path).state with
  | P.Completed { item = { judgment = observed; _ }; _ }
    when (match observed.source with
          | A.Cli_lane_slot | A.Vendor_system_one _ -> false
          | A.Exact_attempt attempt -> String.equal attempt.call_id exact.call_id)
    -> ()
  | _ -> Alcotest.fail "existing judgment was not durably projected to Completed"
;;

let test_existing_consumed_skips_exact_flow_and_settles () =
  with_temp_base "board-attention-worker-existing-consumed" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create Ready root"
       (P.ensure_roots
          ~base_path
          ~keeper_name:"alpha"
          [ persisted ])
      : int);
  let exact = provenance "existing-consumed" in
  ignore
    (recorded
       "record consumed judgment"
       (A.record_judgment ~base_path persisted (judgment exact J.Not_relevant))
      : A.candidate);
  ignore
    (delivered
       "consume before worker"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:persisted.candidate_id
          ~judgment:(judgment exact J.Not_relevant))
      : A.candidate);
  (match
     ok
       "settle existing consumed"
       (process
          ~base_path
          ~prepare:(fun _ -> Alcotest.fail "consumed candidate invoked exact preparation")
          ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
            Alcotest.fail "consumed candidate invoked exact execution"))
   with
   | W.Candidate_already_consumed { candidate_id }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "existing Consumed candidate did not settle without exact execution");
  match (load_one_partition ~base_path).state with
  | P.Settled _ -> ()
  | _ -> Alcotest.fail "existing Consumed partition was not Settled"
;;

let test_consumed_completed_crash_settles_without_duplicate_delivery () =
  with_temp_base "board-attention-worker-consumed-completed-crash" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create root before consumption"
       (P.ensure_roots
          ~base_path
          ~keeper_name:"alpha"
          [ persisted ])
      : int);
  let exact = provenance "consumed-completed-crash" in
  let completed_judgment = judgment exact J.Relevant in
  let consumed =
    delivered
      "consume Relevant candidate before crash"
      (A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:"alpha"
         ~candidate_id:persisted.candidate_id
         ~judgment:completed_judgment)
  in
  (match consumed.status with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "Relevant candidate was not durably Consumed");
  Alcotest.(check int)
    "one Relevant delivery before crash"
    1
    (relevant_delivery_count ~base_path ~candidate_id:persisted.candidate_id);
  let worker_epoch = P.Worker_epoch.generate () in
  let claim_target = load_one_partition ~base_path in
  let claimed =
    match
      ok
        "claim existing Consumed root"
        (P.claim_ready_exact
           ~now:3.0
           ~worker_epoch
           ~base_path
           ~keeper_name:"alpha"
           ~partition_id:claim_target.partition_id
           ~generation:claim_target.generation
         |> Result.map_error P.claim_error_to_string)
    with
    | Some partition -> partition
    | None -> Alcotest.fail "existing Consumed root was not claimable"
  in
  let item : P.completed_item =
    { candidate_id = persisted.candidate_id; judgment = completed_judgment }
  in
  let completed_transition : P.exact_transition =
    ok
      "persist Completed immediately before crash"
      (P.complete_existing_judgment
         ~now:4.0
         ~worker_epoch
         ~base_path
         ~partition:claimed
         ~item)
  in
  (match completed_transition.write_outcome with
   | P.Fsync_completed -> ()
   | P.Visible_sync_unconfirmed detail ->
     Alcotest.failf "crash fixture completion was not fsync-confirmed: %s" detail);
  (match (load_one_partition ~base_path).state with
   | P.Completed _ -> ()
   | _ -> Alcotest.fail "crash fixture did not retain Completed partition");
  (match ok "settle crash-replayed completion" (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()) with
   | W.Partition_settled { candidate_id; continuation_wake = None }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_settled _ ->
     Alcotest.fail "crash-replayed completion settled with unexpected continuation"
   | W.No_completed_partition ->
     Alcotest.fail "crash-replayed Completed partition was not found"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  Alcotest.(check int)
    "Consumed replay did not duplicate Relevant delivery"
    1
    (relevant_delivery_count ~base_path ~candidate_id:persisted.candidate_id);
  match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
  | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ }, P.Settled _ -> ()
  | _ -> Alcotest.fail "Consumed crash replay did not end in Settled"
;;

let test_process_recovery_claim_is_released_after_cancellation () =
  with_temp_base "board-attention-worker-recovery-lifecycle" @@ fun base_path ->
  let cancelled =
    try
      W.For_testing.with_process_recovery_claim
        ~base_path
        ~keeper_name:"alpha"
      (fun claimed ->
         Alcotest.(check bool) "first lifecycle acquired recovery" true claimed;
         raise (Eio.Cancel.Cancelled (Failure "injected lifecycle cancellation")))
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "lifecycle cancellation was reraised" true cancelled;
  let restarted_claim =
    W.For_testing.with_process_recovery_claim
      ~base_path
      ~keeper_name:"alpha"
      (fun claimed -> claimed)
  in
  Alcotest.(check bool)
    "same-process restart reacquired recovery"
    true
    restarted_claim
;;

let test_unexpected_exception_is_terminal_without_hot_retry () =
  with_temp_base "board-attention-worker-unexpected" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let calls = ref 0 in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr calls;
    raise (Failure "injected exact worker exception")
  in
  (match
     ok
       "unexpected worker failure"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason = P.Unexpected_worker_failure { detail; progress = None }
       }
     when String.equal candidate_id persisted.candidate_id
          && String.equal
               detail
               (Printexc.to_string (Failure "injected exact worker exception")) -> ()
   | _ -> Alcotest.fail "unexpected exception was not durably terminalized");
  (match
     ok
       "unexpected failure is not retried"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Idle -> ()
   | _ -> Alcotest.fail "unexpected terminal failure became claimable");
  Alcotest.(check int) "one exceptional execution" 1 !calls
;;

let test_deferred_lane_retries_without_another_board_signal () =
  let tasks = Queue.create () in
  let slept = ref [] in
  let wakes = ref 0 in
  let scheduler =
    W.For_testing.make_deferred_rearm_scheduler
      ~fork:(fun task -> Queue.add task tasks)
      ~sleep:(fun delay -> slept := delay :: !slept)
      ~request:(fun () ->
        incr wakes;
        Ok Wake.Signaled)
      ~delay_s:60.0
  in
  W.For_testing.schedule_deferred_rearm scheduler;
  W.For_testing.schedule_deferred_rearm scheduler;
  Alcotest.(check int) "one wake armed for a quiet Board" 1 (Queue.length tasks);
  Queue.take tasks ();
  Alcotest.(check int) "maintenance wake delivered" 1 !wakes;
  Alcotest.(check bool)
    "configured pulse used"
    true
    (List.equal Float.equal [ 60.0 ] !slept);
  W.For_testing.rearm_deferred_after_skipped_wake
    scheduler
    (W.Keeper_meta_read_failed "transient metadata read");
  Alcotest.(check int) "failed admission retains liveness" 1 (Queue.length tasks);
  Queue.take tasks ();
  Alcotest.(check int) "read recovery gets another wake" 2 !wakes;
  W.For_testing.rearm_deferred_after_skipped_wake scheduler W.Keeper_paused;
  Alcotest.(check int) "pause waits for resume" 0 (Queue.length tasks);
  W.For_testing.schedule_deferred_rearm scheduler;
  W.For_testing.reset_deferred_rearm scheduler;
  Queue.take tasks ();
  Alcotest.(check int) "settled work cancels stale wake" 2 !wakes;
  W.For_testing.schedule_deferred_rearm scheduler;
  Queue.take tasks ();
  Alcotest.(check int) "later deferral can rearm" 3 !wakes
;;

(* RFC board-attention-failure-reaches-the-keeper R1: each typed result of a
   walk that judged nothing, and each record failure outside the walk, takes
   exactly one of three ways. Only the typed value decides.

   - The lane's own state: the root is [Ready] again, the candidate stays
     [Pending], and the next drain walks it again.
   - A failure that can be about the input: the root fails and the candidate
     records the failure. The failure reaches the Keeper queue once, and the
     candidate is consumed and its root settled. It is never walked again.
   - masc's own record failure: the root is [Blocked] and the candidate keeps
     its status. It is not walked again before the Keeper's worker next
     starts, which returns the root to [Ready].

   Only the failure puts anything in the Keeper queue. *)
type three_way_row =
  { label : string
  ; absent_candidate : bool
      (* the candidate ledger lacks the root's member *)
  ; execute :
      before_visit:(P.visit -> (unit, W.record_failure) result) ->
      A.candidate ->
      (A.judgment, W.record_failure E.execution_error) result
  ; partition : string
  ; candidate_status : string
  ; queued : int (* Board-attention events in the Keeper queue *)
  ; walks : int
      (* walks after two drains: the first one and any the next drain makes *)
  ; walks_after_restart : int (* walks after a restart and a third drain *)
  }

let partition_kind (partition : P.t) =
  match partition.state with
  | P.Ready -> "ready"
  | P.Running _ -> "running"
  | P.Completed _ -> "completed"
  | P.Failed _ -> "failed"
  | P.Settled _ -> "settled"
  | P.Blocked _ -> "blocked"
;;

let candidate_kind ~base_path =
  match ok "load candidates" (A.load_candidates ~base_path ~keeper_name:"alpha") with
  | [] -> "absent"
  | [ { status = A.Pending _; _ } ] -> "pending"
  | [ { status = A.Judged _; _ } ] -> "judged"
  | [ { status = A.Judgment_failed _; _ } ] -> "judgment_failed"
  | [ { status = A.Consumed _; _ } ] -> "consumed"
  | _ :: _ :: _ -> Alcotest.fail "expected at most one candidate"
;;

let stopped stop = Error (E.Walk_stopped { stop; detail = "walk stopped" })

let three_way_rows : three_way_row list =
  let bound ~before_visit =
    walk_recorded "bind the walked slot" (before_visit (P.Http_visit (provenance "walked")))
  in
  let lane standing ~before_visit (_ : A.candidate) =
    bound ~before_visit;
    Error (E.Lane_exhausted { standing; detail = "every slot answered" })
  in
  [ { label = "every passed slot rested"
    ; absent_candidate = false
    ; execute = lane Masc.Exact_lane_walk.Every_slot_resting
    ; partition = "ready"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 2
    ; walks_after_restart = 3
    }
  ; { label = "not every passed slot rested"
    ; absent_candidate = false
    ; execute = lane Masc.Exact_lane_walk.Not_every_slot_resting
    ; partition = "settled"
    ; candidate_status = "consumed"
    ; queued = 1
    ; walks = 1
    ; walks_after_restart = 1
    }
  ; { label = "a slot's flow was replayed"
    ; absent_candidate = false
    ; execute = (fun ~before_visit:_ _ -> stopped E.Flow_replayed)
    ; partition = "blocked"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 1
    ; walks_after_restart = 2
    }
  ; { label = "a slot's flow could not keep its bookkeeping"
    ; absent_candidate = false
    ; execute =
        (fun ~before_visit _ ->
          bound ~before_visit;
          stopped E.Flow_bookkeeping_failed)
    ; partition = "blocked"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 1
    ; walks_after_restart = 2
    }
  ; { label = "the ledger refused a walk record"
    ; absent_candidate = false
    ; execute =
        (fun ~before_visit:_ _ -> stopped (E.Record_failed (W.Record_refused "refused")))
    ; partition = "blocked"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 1
    ; walks_after_restart = 2
    }
  ; { label = "a walk record is visible and unconfirmed"
    ; absent_candidate = false
    ; execute =
        (fun ~before_visit _ ->
          bound ~before_visit;
          stopped (E.Record_failed (W.Record_unconfirmed "unconfirmed")))
    ; partition = "blocked"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 1
    ; walks_after_restart = 2
    }
  ; { label = "the completion could not be recorded"
    ; absent_candidate = false
    ; execute =
        (fun ~before_visit _ ->
          bound ~before_visit;
          Ok (judgment (provenance "another") J.Relevant))
    ; partition = "blocked"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 1
    ; walks_after_restart = 2
    }
  ; { label = "the worker raised"
    ; absent_candidate = false
    ; execute = (fun ~before_visit:_ _ -> raise (Failure "injected worker failure"))
    ; partition = "blocked"
    ; candidate_status = "pending"
    ; queued = 0
    ; walks = 1
    ; walks_after_restart = 2
    }
  ; { label = "the candidate ledger lacks the member"
    ; absent_candidate = true
    ; execute = (fun ~before_visit:_ _ -> Alcotest.fail "an absent member reached the lane")
    ; partition = "blocked"
    ; candidate_status = "absent"
    ; queued = 0
    ; walks = 0
    ; walks_after_restart = 0
    }
  ]
;;

let test_each_typed_walk_result_takes_one_of_three_ways () =
  List.iter
    (fun row ->
       with_temp_base "board-attention-worker-three-ways" @@ fun base_path ->
       let pending = candidate ~id:"candidate-three-ways" () in
       let candidate_id =
         if row.absent_candidate
         then (
           ignore
             (ok "mint a root" (P.ensure_roots ~base_path ~keeper_name:"alpha" [ pending ])
              : int);
           pending.candidate_id)
         else (record ~base_path pending).candidate_id
       in
       let walks = ref 0 in
       let execute ~before_visit ~on_advance:_ candidate =
         incr walks;
         row.execute ~before_visit candidate
       in
       ignore
         (ok (row.label ^ ": first drain")
            (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
          : W.step);
       Alcotest.(check string)
         (row.label ^ ": partition")
         row.partition
         (partition_kind (load_one_partition ~base_path));
       Alcotest.(check string)
         (row.label ^ ": candidate")
         row.candidate_status
         (candidate_kind ~base_path);
       Alcotest.(check int)
         (row.label ^ ": Keeper queue")
         row.queued
         (relevant_delivery_count ~base_path ~candidate_id);
       ignore
         (ok (row.label ^ ": next drain")
            (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
          : W.step);
       Alcotest.(check int) (row.label ^ ": walks") row.walks !walks;
       let blocked = String.equal row.partition "blocked" in
       Alcotest.(check int)
         (row.label ^ ": roots a restart releases")
         (if blocked then 1 else 0)
         (ok
            (row.label ^ ": restart")
            (P.recover_for_process_start ~now:4.0 ~base_path ~keeper_name:"alpha"));
       ignore
         (ok (row.label ^ ": drain after the restart")
            (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
          : W.step);
       Alcotest.(check int)
         (row.label ^ ": walks after a restart")
         row.walks_after_restart
         !walks;
       if blocked
       then
         Alcotest.(check string)
           (row.label ^ ": the same failure blocks the root again")
           "blocked"
           (partition_kind (load_one_partition ~base_path));
       Alcotest.(check int)
         (row.label ^ ": Keeper queue after a restart")
         row.queued
         (relevant_delivery_count ~base_path ~candidate_id))
    three_way_rows
;;

(* On 2026-12-22 and 23 a ledger lock refused once left 13 roots [Blocked]
   and their candidates [Pending], and no restart after it moved them. A
   restart now gives such a candidate its judgment, and the Keeper gets it
   once. *)
let test_a_restart_judges_a_blocked_root_and_delivers_it_once () =
  with_temp_base "board-attention-worker-blocked-restart" @@ fun base_path ->
  let persisted = record ~base_path (candidate ~id:"candidate-blocked-restart" ()) in
  let run label execute =
    ok label (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
  in
  (match
     run "drain with a failing record" (fun ~before_visit:_ ~on_advance:_ _ ->
       stopped E.Flow_bookkeeping_failed)
   with
   | W.Partition_blocked { candidate_id; _ } ->
     Alcotest.(check string) "the blocked candidate" persisted.candidate_id candidate_id
   | _ -> Alcotest.fail "the record failure did not block the root");
  Alcotest.(check int)
    "a restart releases the root"
    1
    (ok
       "restart"
       (P.recover_for_process_start ~now:4.0 ~base_path ~keeper_name:"alpha"));
  let exact = provenance "after-restart" in
  (match
     run "drain after the restart" (fun ~before_visit ~on_advance:_ _ ->
       walk_recorded "bind after the restart" (before_visit (P.Http_visit exact));
       Ok (judgment exact J.Relevant))
   with
   | W.Judgment_completed { candidate_id; _ } ->
     Alcotest.(check string) "the judged candidate" persisted.candidate_id candidate_id
   | _ -> Alcotest.fail "the released root was not judged");
  let settle label =
    ok label (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
  in
  (match settle "owner settlement" with
   | W.Partition_settled _ -> ()
   | W.No_completed_partition | W.Completed_partitions_held _ ->
     Alcotest.fail "the judgment after the restart was not settled");
  (match settle "second owner settlement" with
   | W.No_completed_partition -> ()
   | W.Partition_settled _ | W.Completed_partitions_held _ ->
     Alcotest.fail "the judgment was settled twice");
  Alcotest.(check int)
    "the Keeper gets the judgment once"
    1
    (relevant_delivery_count ~base_path ~candidate_id:persisted.candidate_id)
;;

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

let test_a_drain_delivers_the_failure_a_crash_left_on_its_root () =
  with_temp_base "board-attention-worker-crash-left-failure" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let failed = fail_a_root ~base_path persisted in
  (match (load_one_candidate ~base_path).status with
   | A.Pending _ -> ()
   | A.Judged _ | A.Judgment_failed _ | A.Consumed _ ->
     Alcotest.fail "fixture recorded the failure on the candidate");
  let ledger = A.ledger_path ~base_path ~keeper_name:"alpha" in
  let held = ledger ^ ".held" in
  Sys.rename ledger held;
  deliver_failed_roots ~base_path "drain with the candidate gone";
  (match load_one_partition ~base_path with
   | partition when partition = failed -> ()
   | _ -> Alcotest.fail "a gone candidate moved its Failed root");
  Sys.rename held ledger;
  deliver_failed_roots ~base_path "drain over the crash";
  let consumed = load_one_candidate ~base_path in
  (match consumed.status with
   | A.Consumed
       { resolution =
           A.Failed_and_delivered
             { failure = { last_visit = None; partition_id; partition_generation; failed_at }
             ; delivery = A.Failure_enqueued_to_keeper_lane
             }
       ; _
       }
     when String.equal partition_id failed.partition_id
          && P.Generation.equal partition_generation failed.generation ->
     Alcotest.(check (float 0.0)) "the root's failure time" 3.0 failed_at
   | A.Pending _ | A.Judged _ | A.Judgment_failed _ | A.Consumed _ ->
     Alcotest.fail "the drain did not deliver the root's failure");
  (match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "the delivered failure did not settle its root");
  deliver_failed_roots ~base_path "repeat the drain";
  Alcotest.(check bool)
    "a second pass changes nothing"
    true
    (load_one_candidate ~base_path = consumed);
  Alcotest.(check int)
    "one failure fact"
    1
    (List.length (attention_events ~base_path ~keeper_name:"alpha"))
;;

(* A crash after the failure was consumed and before its root settled leaves
   the candidate [Consumed] and the root [Failed]. The next drain settles the
   root and puts no second event in the queue. *)
let test_a_drain_settles_the_root_a_crash_left_after_consumption () =
  with_temp_base "board-attention-worker-consumed-before-settle" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let failed = fail_a_root ~base_path persisted in
  let failure : A.judgment_failure =
    match failed.state with
    | P.Failed { last_visit; failed_at } ->
      { last_visit
      ; partition_id = failed.partition_id
      ; partition_generation = failed.generation
      ; failed_at
      }
    | P.Ready | P.Running _ | P.Completed _ | P.Settled _ | P.Blocked _ ->
      Alcotest.fail "the fixture root did not fail"
  in
  let recorded =
    ok "record the failure" (A.record_judgment_failure ~base_path ~candidate:persisted failure)
  in
  let failed_state =
    match recorded.status with
    | A.Judgment_failed failed_state -> failed_state
    | A.Pending _ | A.Judged _ | A.Consumed _ ->
      Alcotest.fail "the candidate did not record the failure"
  in
  let consumed =
    match ok "consume the failure" (A.consume_failed ~base_path recorded failed_state) with
    | A.Failure_consumed { candidate; wake = _ } -> candidate
    | A.Failure_delivery_failed _ | A.Failure_parent_unreadable _ ->
      Alcotest.fail "the queue did not take the failure"
  in
  (* The crash: nothing settled the root. *)
  (match load_one_partition ~base_path with
   | partition when partition = failed -> ()
   | _ -> Alcotest.fail "consuming the failure moved its root");
  deliver_failed_roots ~base_path "drain after the crash";
  (match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "the drain did not settle the consumed failure's root");
  Alcotest.(check bool)
    "the candidate stays as it was consumed"
    true
    (load_one_candidate ~base_path = consumed);
  Alcotest.(check int)
    "one failure fact"
    1
    (List.length (attention_events ~base_path ~keeper_name:"alpha"))
;;

(* Keepers with Board interests, a comment one person wrote, and then a
   reply from each Keeper on the same post. [standing] decides every walk. *)
let reply_chain_keepers = [ "alpha"; "beta"; "gamma" ]

let record_chain_comment ~base_path ~post_id ~author ~recorded_at index =
  let signal = comment_signal ~post_id ~author index in
  let author_kind = ok "who wrote the comment" (A.author_of_signal ~base_path signal) in
  List.iter
    (fun keeper_name ->
       if not (String.equal keeper_name author)
       then
         ignore
           (record
              ~base_path
              (keeper_candidate ~keeper_name ~author:author_kind ~recorded_at signal)
            : A.candidate))
    reply_chain_keepers
;;

let drain_chain ~base_path standing =
  List.iter
    (fun keeper_name ->
       let execute ~before_visit ~on_advance:_ (candidate : A.candidate) =
         walk_recorded
           "bind the walked slot"
           (before_visit (P.Http_visit (provenance candidate.candidate_id)));
         Error (E.Lane_exhausted { standing; detail = "every slot answered" })
       in
       ignore
         (ok
            ("drain " ^ keeper_name)
            (W.For_testing.drain_available
               ~yield:(fun () -> ())
               ~now:(fun () -> 3.0)
               ~worker_epoch:(P.Worker_epoch.generate ())
               ~base_path
               ~keeper_name
               ~prepare:(fun candidate -> Ok candidate)
               ~execute)
          : W.drain_outcome))
    reply_chain_keepers
;;

let with_reply_chain name run =
  with_temp_base name @@ fun base_path ->
  List.iter (register_owner ~base_path) reply_chain_keepers;
  let post_id = Masc_test_deps.Board_attention_parent_fixture.post_id "reply-chain" in
  run ~base_path ~post_id
;;

let chain_event_count ~base_path =
  List.fold_left
    (fun count keeper_name ->
       count + List.length (attention_events ~base_path ~keeper_name))
    0
    reply_chain_keepers
;;

(* A resting lane starts no chain: nothing reaches a Keeper and every root
   waits [Ready], the Keepers' replies included. *)
let test_a_resting_lane_starts_no_reply_chain () =
  with_reply_chain "board-attention-worker-chain-resting" @@ fun ~base_path ~post_id ->
  record_chain_comment ~base_path ~post_id ~author:"external-author" ~recorded_at:1.0 1;
  drain_chain ~base_path Masc.Exact_lane_walk.Every_slot_resting;
  List.iteri
    (fun index keeper_name ->
       record_chain_comment
         ~base_path
         ~post_id
         ~author:keeper_name
         ~recorded_at:(float_of_int (index + 2))
         (index + 2))
    reply_chain_keepers;
  drain_chain ~base_path Masc.Exact_lane_walk.Every_slot_resting;
  Alcotest.(check int) "no Board-attention event" 0 (chain_event_count ~base_path);
  List.iter
    (fun keeper_name ->
       List.iter
         (fun (partition : P.t) ->
            match partition.state with
            | P.Ready -> ()
            | P.Running _ | P.Completed _ | P.Failed _ | P.Settled _ | P.Blocked _ ->
              Alcotest.failf "%s: a root of a resting lane left Ready" keeper_name)
         (ok "load roots" (P.load ~base_path ~keeper_name)))
    reply_chain_keepers
;;

(* A failing lane delivers the person's comment as a failure fact to each
   interested Keeper once. Each Keeper replies; those failures are not
   forwarded (RFC D1), so the count stays at N, not N x (1 + N). *)
let test_a_failing_lane_stops_the_reply_chain_at_keeper_replies () =
  with_reply_chain "board-attention-worker-chain-failing" @@ fun ~base_path ~post_id ->
  let keepers = List.length reply_chain_keepers in
  record_chain_comment ~base_path ~post_id ~author:"external-author" ~recorded_at:1.0 1;
  drain_chain ~base_path Masc.Exact_lane_walk.Not_every_slot_resting;
  Alcotest.(check int)
    "the person's comment reaches each Keeper once"
    keepers
    (chain_event_count ~base_path);
  List.iteri
    (fun index keeper_name ->
       record_chain_comment
         ~base_path
         ~post_id
         ~author:keeper_name
         ~recorded_at:(float_of_int (index + 2))
         (index + 2))
    reply_chain_keepers;
  drain_chain ~base_path Masc.Exact_lane_walk.Not_every_slot_resting;
  Alcotest.(check int) "Keeper replies add no event" keepers (chain_event_count ~base_path);
  let not_forwarded =
    List.fold_left
      (fun count keeper_name ->
         List.fold_left
           (fun count candidate ->
              match failure_delivery_of candidate with
              | Some A.Keeper_authored_not_forwarded -> count + 1
              | Some (A.Failure_enqueued_to_keeper_lane | A.Parent_not_discoverable) | None ->
                count)
           count
           (ok "load candidates" (A.load_candidates ~base_path ~keeper_name)))
      0
      reply_chain_keepers
  in
  Alcotest.(check int)
    "every Keeper reply ends not forwarded"
    (keepers * (keepers - 1))
    not_forwarded;
  (* Each failed root settled once its failure was consumed, and the drain's
     next pass pruned that settled receipt (#41422). An empty ledger is the
     settled outcome; a root left Failed would stay. *)
  List.iter
    (fun keeper_name ->
       match ok "load roots" (P.load ~base_path ~keeper_name) with
       | [] -> ()
       | _ :: _ -> Alcotest.failf "%s: a failed root did not settle" keeper_name)
    reply_chain_keepers
;;

let test_cross_domain_wake_is_coalesced_and_rearmed () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  with_temp_base "board-attention-worker-wake" @@ fun base_path ->
  (match ok "unregistered request" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Not_registered -> ()
   | Wake.Signaled | Wake.Coalesced -> Alcotest.fail "unregistered wake was accepted");
  let registration =
    ok "register worker wake" (Wake.register ~sw ~base_path ~keeper_name:"alpha")
  in
  (match
     W.run
       ~sw
       ~clock:(Eio.Stdenv.clock env)
       ~net:None
       ~base_path
       ~keeper_name:"alpha"
   with
   | Error { stage = W.Registration; _ } -> ()
   | Error fatal ->
     Alcotest.failf
       "duplicate registration returned the wrong fatal stage: %s"
       (W.fatal_error_to_string fatal)
   | Ok () -> Alcotest.fail "duplicate registration returned normally");
  let first =
    Domain.spawn (fun () -> Wake.request ~base_path ~keeper_name:"alpha")
    |> Domain.join
    |> ok "cross-domain wake"
  in
  (match first with
   | Wake.Signaled -> ()
   | Wake.Coalesced | Wake.Not_registered -> Alcotest.fail "first wake was not signaled");
  (match ok "coalesced wake" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Coalesced -> ()
   | Wake.Signaled | Wake.Not_registered -> Alcotest.fail "pending wake did not coalesce");
  (match Wake.await registration with
   | Wake.Wake -> ()
   | Wake.Registration_closed -> Alcotest.fail "live registration closed");
  (match ok "rearmed wake" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Signaled -> ()
   | Wake.Coalesced | Wake.Not_registered ->
     Alcotest.fail "consumed wake did not rearm");
  Wake.unregister registration;
  match ok "explicit unregister" (Wake.request ~base_path ~keeper_name:"alpha") with
  | Wake.Not_registered -> ()
  | Wake.Signaled | Wake.Coalesced ->
    Alcotest.fail "worker lifetime left a stale wake registration"
;;

(* The drain verdict must stay three distinguishable tokens. This is what the
   worker logs, and it is the only thing that separates "drained, nothing to
   do" from "could not claim" from "the partition moved under me". Collapsing
   two of them back into one string would restore the state the measurement on
   2026-08-05 found: pending 425 -> 1031 with zero contention lines and zero
   worker failures, and no way to tell which of the three was happening. *)
let no_progress : W.drain_progress = { judgments = 0; steps = 0 }

(* A wake that finds an empty partition and a drain that judged twenty
   candidates both end as [Drained], so the verdict token alone cannot tell an
   operator whether the worker did any work. Live evidence: the two hours to
   2026-08-22T02:03Z held 120 pairs of textually identical
   [board_attention_worker_drain ... outcome=drained] lines — each pair one
   real drain followed by a re-wake that found nothing left — against 64
   single lines. The counts are what separate them. *)
let test_drain_outcome_carries_the_work_it_did () =
  let drive steps =
    let remaining = ref steps in
    W.For_testing.drain_available_with_process
      ~waiting:None
      ~yield:(fun () -> ())
      ~process:(fun () ->
        match !remaining with
        | [] -> Ok W.Idle
        | step :: rest ->
          remaining := rest;
          Ok step)
  in
  let judged id =
    W.Judgment_completed
      { candidate_id = id; owner_wake = Masc.Keeper_registry.Exact_wake_signaled }
  in
  let progress_of = function
    | Ok outcome -> W.For_testing.drain_outcome_progress outcome
    | Error detail -> Alcotest.failf "drain failed: %s" detail
  in
  let empty = progress_of (drive []) in
  Alcotest.(check (pair int int))
    "a wake that finds nothing reports no work"
    (0, 0)
    (empty.judgments, empty.steps);
  let worked = progress_of (drive [ judged "c1"; judged "c2" ]) in
  Alcotest.(check (pair int int))
    "two judgments are two judgments and two steps"
    (2, 2)
    (worked.judgments, worked.steps);
  (* A visit that finds the candidate already consumed advanced the loop but
     produced no judgment; collapsing it into [judgments] would put a no-op
     drain back on the same line as a productive one. *)
  let visited =
    progress_of (drive [ W.Candidate_already_consumed { candidate_id = "c3" } ])
  in
  Alcotest.(check (pair int int))
    "an already-consumed visit is a step without a judgment"
    (0, 1)
    (visited.judgments, visited.steps);
  let contended =
    { W.keeper_name = "k"
    ; partition_id = "p"
    ; generation = P.Generation.initial
    }
  in
  let after_contention =
    progress_of (drive [ judged "c4"; W.Contended contended ])
  in
  Alcotest.(check (pair int int))
    "contention after a judgment keeps the judgment"
    (1, 1)
    (after_contention.judgments, after_contention.steps)
;;

let meta_fixture ~paused =
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "alpha"; "trace_id", `String "trace-alpha" ])
    |> Result.get_ok
  in
  { meta with Masc.Keeper_meta_contract.paused }
;;

(* Issue #25452: the heartbeat Board path refuses to act for a paused Keeper,
   so the worker must skip the whole wake for the same meta. A meta the worker
   cannot see is skipped too, never read as "not paused". *)
let test_wake_admission_follows_keeper_pause () =
  let admission = W.For_testing.wake_admission_of_meta_read in
  let is_admitted = function
    | W.Wake_admitted -> true
    | W.Wake_skipped
        (W.Keeper_paused | W.Keeper_meta_absent | W.Keeper_meta_read_failed _) ->
      false
  in
  Alcotest.(check bool)
    "active keeper drains"
    true
    (is_admitted (admission (Ok (Some (meta_fixture ~paused:false)))));
  (match admission (Ok (Some (meta_fixture ~paused:true))) with
   | W.Wake_skipped W.Keeper_paused -> ()
   | W.Wake_admitted
   | W.Wake_skipped (W.Keeper_meta_absent | W.Keeper_meta_read_failed _) ->
     Alcotest.fail "paused keeper must skip the wake as Keeper_paused");
  (match admission (Ok None) with
   | W.Wake_skipped W.Keeper_meta_absent -> ()
   | W.Wake_admitted
   | W.Wake_skipped (W.Keeper_paused | W.Keeper_meta_read_failed _) ->
     Alcotest.fail "absent meta must skip the wake as Keeper_meta_absent");
  match admission (Error "unreadable") with
  | W.Wake_skipped (W.Keeper_meta_read_failed detail) ->
    Alcotest.(check string) "read failure keeps its detail" "unreadable" detail
  | W.Wake_admitted | W.Wake_skipped (W.Keeper_paused | W.Keeper_meta_absent) ->
    Alcotest.fail "meta read failure must skip the wake with its detail"
;;

let test_drain_outcome_labels_stay_distinct () =
  let contention =
    { W.keeper_name = "k"
    ; partition_id = "p"
    ; generation = P.Generation.initial
    }
  in
  let labels =
    List.map
      W.For_testing.drain_outcome_label
      [ W.Drained no_progress
      ; W.Retry_later
          { contention
          ; reason = W.Exact_claim_contended
          ; progress = no_progress
          }
      ; W.Retry_later
          { contention
          ; reason = W.Selected_generation_changed
          ; progress = no_progress
          }
      ; W.Lane_deferred { candidate_id = "c"; progress = no_progress }
      ; W.Failure_delivery_waiting { candidate_id = "c"; progress = no_progress }
      ]
  in
  Alcotest.(check (list string))
    "one token per verdict"
    [ "drained"
    ; "retry_claim_contended"
    ; "retry_generation_changed"
    ; "deferred_lane_exhausted"
    ; "failure_delivery_waiting"
    ]
    labels;
  Alcotest.(check int)
    "no two verdicts share a token"
    5
    (List.length (List.sort_uniq compare labels))
;;

(* A drain that returns Retry_later left the durable partition undrained and
   re-armed the same contention, so the next wake re-inspects the same root.
   Emitting that at the same level as a completed drain makes a worker that
   never finishes read as routine while its candidate ledger grows (#26863). *)
let test_undrained_outcomes_are_not_routine () =
  let contention =
    { W.keeper_name = "k"
    ; partition_id = "p"
    ; generation = P.Generation.initial
    }
  in
  let level_name outcome =
    match W.For_testing.drain_outcome_log_level outcome with
    | Log.Debug -> "debug"
    | Log.Info -> "info"
    | Log.Warn -> "warn"
    | Log.Error -> "error"
  in
  Alcotest.(check string)
    "a completed drain is routine"
    "info"
    (level_name (W.Drained no_progress));
  Alcotest.(check string)
    "a contended claim is not routine"
    "warn"
    (level_name
       (W.Retry_later
          { contention
          ; reason = W.Exact_claim_contended
          ; progress = no_progress
          }));
  Alcotest.(check string)
    "a moved generation is not routine"
    "warn"
    (level_name
       (W.Retry_later
          { contention
          ; reason = W.Selected_generation_changed
          ; progress = no_progress
          }));
  Alcotest.(check string)
    "a deferred lane is not routine"
    "warn"
    (level_name (W.Lane_deferred { candidate_id = "c"; progress = no_progress }));
  Alcotest.(check string)
    "a waiting failure delivery is not routine"
    "warn"
    (level_name
       (W.Failure_delivery_waiting { candidate_id = "c"; progress = no_progress }))
;;

(* #48785: the drain claimed a Ready root whose candidate the ledger did not
   hold and returned that as an [Error]. The worker ended with
   [Durable_drain], and that Keeper's Board judgment stayed stopped until its
   lane restarted (three hours on 2026-11-10). The drain blocks such a root
   and goes on to the candidate behind it. *)
let test_drain_blocks_a_root_whose_candidate_is_gone_and_judges_the_next () =
  with_temp_base "board-attention-worker-drain-absent-candidate" @@ fun base_path ->
  (* A root over a candidate list the ledger does not back: what a list read
     before the candidate was consumed and pruned leaves behind. *)
  let unbacked = candidate ~id:"candidate-unbacked" () in
  ignore
    (ok
       "mint a root no candidate row backs"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ unbacked ]));
  let live =
    record ~base_path (candidate ~id:"candidate-live" ~recorded_at:2.0 ())
  in
  let exact = provenance "after-unbacked-root" in
  let reached_the_lane = ref [] in
  let outcome =
    ok
      "the drain survives the unbacked root"
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ (prepared : A.candidate) ->
           reached_the_lane := prepared.candidate_id :: !reached_the_lane;
           walk_recorded "bind the live candidate's attempt" (before_visit (P.Http_visit exact));
           Ok (judgment exact J.Not_relevant)))
  in
  (match outcome with
   | W.Drained { judgments = 1; steps = 2 } -> ()
   | W.Drained _ | W.Retry_later _ | W.Lane_deferred _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the drain did not block one root and judge the other");
  Alcotest.(check (list string))
    "only the live candidate reached the lane"
    [ live.candidate_id ]
    !reached_the_lane;
  (* The step that finds nothing left to judge drops the settled receipt of
     the judged candidate, so the blocked root is the one partition left. *)
  (match load_one_partition ~base_path with
   | { candidate_id; state = P.Blocked { reason = P.Candidate_membership_conflict _; _ }; _ } ->
     Alcotest.(check string)
       "the root left is the one without a candidate"
       unbacked.candidate_id
       candidate_id
   | { state = P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Settled _ | P.Blocked _
     ; _
     } -> Alcotest.fail "the root without a candidate was not blocked on its membership");
  match (load_one_candidate ~base_path).status with
  | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ } -> ()
  | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
    Alcotest.fail "the candidate behind the blocked root was not judged"
;;

(* A row the decoder refused may be the candidate a root names, with a
   judgment or a judgment failure this build cannot read. The root stays
   Blocked and the drain goes on to the candidate behind it. *)
let test_drain_keeps_a_root_blocked_when_the_ledger_holds_an_unreadable_row () =
  with_temp_base "board-attention-worker-drain-unreadable-row" @@ fun base_path ->
  let unbacked = candidate ~id:"candidate-unbacked" () in
  ignore
    (ok
       "mint a root no readable candidate row backs"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ unbacked ]));
  let live =
    record ~base_path (candidate ~id:"candidate-live" ~recorded_at:2.0 ())
  in
  let ledger =
    open_out_gen [ Open_append ] 0o600 (A.ledger_path ~base_path ~keeper_name:"alpha")
  in
  output_string ledger "not a candidate row\n";
  close_out ledger;
  let exact = provenance "after-unreadable-row" in
  let reached_the_lane = ref [] in
  let outcome =
    ok
      "the drain survives the root behind an unreadable row"
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ (prepared : A.candidate) ->
           reached_the_lane := prepared.candidate_id :: !reached_the_lane;
           walk_recorded "bind the live candidate's attempt" (before_visit (P.Http_visit exact));
           Ok (judgment exact J.Not_relevant)))
  in
  (match outcome with
   | W.Drained { judgments = 1; steps = 2 } -> ()
   | W.Drained _ | W.Retry_later _ | W.Lane_deferred _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the drain did not block one root and judge the other");
  Alcotest.(check (list string))
    "only the live candidate reached the lane"
    [ live.candidate_id ]
    !reached_the_lane;
  match
    List.find_opt
      (fun (partition : P.t) ->
         String.equal partition.candidate_id unbacked.candidate_id)
      (ok "load partitions" (P.load ~base_path ~keeper_name:"alpha"))
  with
  | Some { state = P.Blocked _; _ } -> ()
  | Some
      { state = P.Ready | P.Running _ | P.Completed _ | P.Settled _ | P.Failed _
      ; _
      } ->
    Alcotest.fail
      "the root was not left Blocked although the ledger could not say its candidate was gone"
  | None -> Alcotest.fail "the root behind the unreadable row is missing"
;;

let test_settle_completed_snapshot_terminalizes_a_partition_whose_candidate_was_retired
  ()
  =
  with_temp_base "board-attention-worker-candidate-retired" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create Ready root"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ persisted ])
      : int);
  let attempt = provenance "candidate-retired" in
  let execute ~before_visit ~on_advance:_ _prepared =
    walk_recorded "bind" (before_visit (P.Http_visit attempt));
    (* A missing relevant candidate still has no deliverable obligation. *)
    Ok (judgment attempt J.Relevant)
  in
  (match
     ok
       "judge to Completed"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "fixture did not reach Completed");
  (match (load_one_partition ~base_path).state with
   | P.Completed _ -> ()
   | _ -> Alcotest.fail "fixture partition is not Completed before the retire simulation");
  (* Simulate the retire exactly as the preflight script instructs an
     operator to run it: move the whole per-keeper candidate ledger aside.
     The partition ledger is a separate append-only journal that a retire
     never touches, so it still names this candidate_id afterward. *)
  let ledger_path =
    Filename.concat
      (Filename.concat
         (Common.masc_dir_from_base_path ~base_path)
         "board_attention_candidates")
      "alpha.jsonl"
  in
  Sys.remove ledger_path;
  Alcotest.(check int)
    "candidate ledger is empty after the simulated retire"
    0
    (ok
       "load after retire"
       (A.load_candidates ~base_path ~keeper_name:"alpha")
     |> List.length);
  (match
     ok
       "first settlement attempt"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_settled _ -> Alcotest.fail "a different candidate was settled"
   | W.No_completed_partition ->
     Alcotest.fail
       "the Completed partition with the retired candidate was not settled"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  (match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | _ -> Alcotest.fail "partition with a retired candidate did not reach Settled");
  match
    ok
      "second settlement attempt"
      (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
  with
  | W.No_completed_partition -> ()
  | W.Partition_settled _ | W.Completed_partitions_held _ ->
    Alcotest.fail
      "the terminalized partition was offered for settlement again (infinite retry)"
;;

(* CORE-P1-07 recovery: when a Pending candidate was re-recorded behind a
   lingering Settled receipt for the same (keeper_name, context_key,
   candidate_id), the worker drain seam releases the Settled receipt while
   preserving the Pending candidate so it is judged and cleaned instead of
   staying mutually pinned forever. *)
let test_mutual_pin_re_recorded_pending_behind_settled_recovers_on_drain () =
  with_temp_base "board-attention-worker-mutual-pin-recovery" @@ fun base_path ->
  let original = record ~base_path (candidate ~id:"candidate-mutual-pin" ~recorded_at:1.0 ()) in
  let _selected, _completed_judgment = complete_next ~base_path J.Not_relevant in
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Consumed _, P.Settled _ -> ()
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "fixture did not reach Consumed + Settled");
  (* Simulate the pre-fix state: the Consumed candidate row was removed while
     the Settled receipt stayed on disk, then the event was re-recorded as
     Pending with a later recorded_at. *)
  Sys.remove (A.ledger_path ~base_path ~keeper_name:"alpha");
  let re_recorded = { original with recorded_at = 99.0 } in
  (match A.record ~base_path re_recorded with
   | A.Recorded _ -> ()
   | A.Duplicate _ -> Alcotest.fail "expected re-recorded Pending row after removal"
   | A.Record_error detail -> Alcotest.fail detail);
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Pending _, P.Settled _ -> ()
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "fixture did not enter the Pending + Settled mutual pin");
  let candidates =
    ok
      "drain seam releases the pinned Settled receipt"
      (W.For_testing.prunes_and_read ~base_path ~keeper_name:"alpha" ())
  in
  (match candidates with
   | [ { A.candidate_id; status = A.Pending _; _ } ]
     when String.equal candidate_id original.candidate_id -> ()
   | _ -> Alcotest.fail "Pending candidate did not survive mutual-pin recovery");
  Alcotest.(check int)
    "the pinned Settled receipt was released"
    0
    (List.length (ok "load partitions after recovery" (P.load ~base_path ~keeper_name:"alpha")));
  let judged = ref 0 in
  let execute ~before_visit ~on_advance:_ prepared =
    incr judged;
    let attempt = provenance ("recovery-" ^ A.(prepared.candidate_id)) in
    walk_recorded "bind recovery attempt" (before_visit (P.Http_visit attempt));
    Ok (judgment attempt J.Not_relevant)
  in
  (match ok "judge recovered candidate" (process ~base_path ~prepare:(fun c -> Ok c) ~execute) with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id original.candidate_id -> ()
   | W.Judgment_completed _ | W.Idle | W.Contended _ | W.Rescan_later _
   | W.Candidate_already_consumed _ | W.Judgment_deferred _ | W.Partition_blocked _
   | W.Partition_failed _ | W.Registry_fenced ->
     Alcotest.fail "recovered candidate was not judged");
  Alcotest.(check int) "recovered candidate was judged once" 1 !judged;
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  drain ~base_path;
  let remaining_candidates, remaining_partitions = read_candidate_and_roots ~base_path in
  Alcotest.(check int) "Consumed candidate pruned after Settled receipt dropped" 0
    (List.length remaining_candidates);
  Alcotest.(check int) "Settled receipt pruned first" 0
    (List.length remaining_partitions)
;;

(* CORE-P1-07 prevention: when the partition receipt prune fails, the combined
   prune must not drop a Consumed candidate row behind the cursor, because its
   Settled receipt may still remain on disk and a late record would re-insert
   Pending into a mutual pin. *)
let test_combined_prune_keeps_consumed_row_when_partition_prune_fails () =
  with_temp_base "board-attention-worker-prune-fail-keeps-consumed" @@ fun base_path ->
  let original = record ~base_path (candidate ~id:"candidate-prune-order" ~recorded_at:1.0 ()) in
  let _selected, _completed_judgment = complete_next ~base_path J.Not_relevant in
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  let partition_ledger = P.ledger_path ~base_path ~keeper_name:"alpha" in
  Sys.remove partition_ledger;
  Sys.mkdir partition_ledger 0o700;
  let candidates =
    ok
      "drain seam tolerates partition prune failure without pruning candidate"
      (W.For_testing.prunes_and_read ~base_path ~keeper_name:"alpha" ())
  in
  (match candidates with
   | [ { A.candidate_id; status = A.Consumed _; _ } ]
     when String.equal candidate_id original.candidate_id -> ()
   | _ -> Alcotest.fail "Consumed candidate was pruned despite partition prune failure");
  match A.record ~base_path { original with recorded_at = 99.0 } with
  | A.Duplicate { status = A.Consumed _; _ } -> ()
  | A.Duplicate _ | A.Recorded _ | A.Record_error _ ->
    Alcotest.fail "late record did not deduplicate against retained Consumed row"
;;

(* CORE-P1-07 fail-closed guards: the combined prune must still keep Settled
   receipts when the candidate ledger holds rejected rows or when the candidate
   already holds a recorded judgment. *)
let test_combined_prune_keeps_judged_and_rejected_ledger_receipts_closed () =
  (with_temp_base "board-attention-worker-combined-prune-rejected" @@ fun base_path ->
   let original = record ~base_path (candidate ~id:"candidate-rejected-pin" ~recorded_at:1.0 ()) in
   let _selected, _completed_judgment = complete_next ~base_path J.Not_relevant in
   Sys.remove (A.ledger_path ~base_path ~keeper_name:"alpha");
   (match A.record ~base_path { original with recorded_at = 99.0 } with
    | A.Recorded _ -> ()
    | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "expected Pending fixture row");
   let out = open_out_gen [ Open_append ] 0o600 (A.ledger_path ~base_path ~keeper_name:"alpha") in
   output_string out "not a candidate row\n";
   close_out out;
   (match ok "combined prune with rejected row"
            (P.prune_settled_and_consumed_behind_cursor ~base_path ~keeper_name:"alpha" (50.0, None))
    with
    | 0, Ok 0 -> ()
    | receipts, Ok candidates ->
      Alcotest.failf "expected (0, Ok 0), got (%d, Ok %d)" receipts candidates
    | _, Error detail -> Alcotest.fail detail);
   match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "Settled receipt was dropped despite rejected candidate row");
  with_temp_base "board-attention-worker-combined-prune-judged" @@ fun base_path ->
  let original = record ~base_path (candidate ~id:"candidate-judged-pin" ~recorded_at:1.0 ()) in
  let _selected, completed_judgment = complete_next ~base_path J.Relevant in
  ignore
    (ok "settle partition"
       (P.settle ~now:4.0 ~base_path ~partition:(load_one_partition ~base_path))
     : P.t);
  ignore
    (recorded "record judgment"
       (A.record_judgment ~base_path original completed_judgment)
     : A.candidate);
  (match ok "combined prune with Judged candidate"
           (P.prune_settled_and_consumed_behind_cursor ~base_path ~keeper_name:"alpha" (50.0, None))
   with
   | 0, Ok 0 -> ()
   | receipts, Ok candidates ->
     Alcotest.failf "expected (0, Ok 0), got (%d, Ok %d)" receipts candidates
   | _, Error detail -> Alcotest.fail detail);
  match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
  | A.Judged _, P.Settled _ -> ()
  | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
    Alcotest.fail "Settled receipt of a Judged candidate was dropped"
;;

let () =
  Alcotest.run
    "keeper_board_attention_worker"
    [ ( "worker exact callback integration"
      , [ Alcotest.test_case
            "callback conversion, advancement, completion, settlement"
            `Quick
            test_worker_exact_callback_integration_and_owner_settlement
        ; Alcotest.test_case
            "a storage error before a claim leaves the candidate for the next drain"
            `Quick
            test_storage_error_before_claim_leaves_the_candidate_for_the_next_drain
        ; Alcotest.test_case
            "setup error stops before claim"
            `Quick
            test_setup_error_stops_before_claim_without_hot_retry
        ; Alcotest.test_case
            "registry fence parks the drain before claim"
            `Quick
            test_registry_fence_parks_drain_before_claim
        ; Alcotest.test_case
            "claim generation change discards without sibling selection"
            `Quick
            test_claim_generation_change_discards_without_sibling_selection
        ; Alcotest.test_case
            "only an unwritten claim is a pre-claim error"
            `Quick
            test_only_an_unwritten_claim_is_a_pre_claim_error
        ; Alcotest.test_case
            "exact claim retry exhaustion has no self wake"
            `Quick
            test_exact_claim_retry_exhaustion_has_no_self_wake
        ; Alcotest.test_case
            "contention rearm is delayed and deduplicated"
            `Quick
            test_contention_rearm_is_delayed_and_deduplicated
        ; Alcotest.test_case
            "changed selection reaches delayed run rearm"
            `Quick
            test_rescan_later_reaches_delayed_run_rearm
        ; Alcotest.test_case
            "wake error schedules next contention backoff"
            `Quick
            test_contention_wake_error_schedules_next_backoff
        ; Alcotest.test_case
            "wake callback runs outside scheduler lock"
            `Quick
            test_contention_wake_callback_is_outside_scheduler_lock
        ; Alcotest.test_case
            "reset during wake error suppresses old generation rearm"
            `Quick
            test_reset_during_wake_error_suppresses_old_generation_rearm
        ; Alcotest.test_case
            "same-key replacement survives an old wake completion"
            `Quick
            test_reset_and_recreate_during_wake_preserves_new_ticket
        ; Alcotest.test_case
            "fork failure retains history and rejects an old callback"
            `Quick
            test_contention_fork_failure_retains_history_and_rejects_old_callback
        ; Alcotest.test_case
            "sleep failure preserves history and a new reservation"
            `Quick
            test_contention_sleep_failure_preserves_history_and_new_reservation
        ; Alcotest.test_case
            "successful wake outcomes release the contention ticket"
            `Quick
            test_contention_successful_wake_outcomes_release_ticket
        ; Alcotest.test_case
            "raised request stays inflight until reset"
            `Quick
            test_contention_raised_request_keeps_inflight_until_reset
        ; Alcotest.test_case
            "a failed walk reaches the Keeper once"
            `Quick
            test_a_failed_walk_reaches_the_keeper_once
        ; Alcotest.test_case
            "a refused failure fact waits for the next drain"
            `Quick
            test_a_refused_failure_fact_waits_for_the_next_drain
        ; Alcotest.test_case
            "a waiting failure arms the maintenance wake"
            `Quick
            test_a_waiting_failure_arms_the_maintenance_wake
        ; Alcotest.test_case
            "a failure under an Unlisted parent sends no event"
            `Quick
            test_a_failure_under_an_unlisted_parent_sends_no_event
        ; Alcotest.test_case
            "drain prunes consumed rows behind the board cursor"
            `Quick
            test_drain_prunes_consumed_rows_behind_the_board_cursor
        ; Alcotest.test_case
            "drain drops the settled receipt of a consumed candidate"
            `Quick
            test_drain_drops_the_settled_receipt_of_a_consumed_candidate
        ; Alcotest.test_case
            "drain then settle leaves a settled receipt without a live row"
            `Quick
            test_drain_then_settle_does_not_mint_a_ready_root
        ; Alcotest.test_case
            "owner settlement before the prunes does not mint a ready root"
            `Quick
            test_owner_settlement_before_the_prunes_does_not_mint_a_ready_root
        ; Alcotest.test_case
            "owner settlement between the prunes does not mint a ready root"
            `Quick
            test_owner_settlement_between_the_prunes_does_not_mint_a_ready_root
        ; Alcotest.test_case
            "bookkeeping failure keeps its cause and the flow sentence"
            `Quick
            test_bookkeeping_failure_keeps_its_cause_and_the_flow_sentence
        ; Alcotest.test_case
            "a CLI answer after every HTTP slot was rejected completes"
            `Quick
            test_a_cli_answer_after_every_http_slot_was_rejected_completes
        ; Alcotest.test_case
            "a spent lane defers and the next drain judges the candidate"
            `Quick
            test_a_spent_lane_defers_and_the_next_drain_judges_the_candidate
        ; Alcotest.test_case
            "a held lane defers without binding"
            `Quick
            test_a_held_lane_defers_without_binding
        ; Alcotest.test_case
            "a payment refusal on the last slot defers"
            `Quick
            test_a_payment_refusal_on_the_last_slot_defers
        ; Alcotest.test_case
            "a root that needs no lane is not held behind a spent one"
            `Quick
            test_a_root_that_needs_no_lane_is_not_held_behind_a_spent_one
        ; Alcotest.test_case
            "restart returns a cut bound run to Ready"
            `Quick
            test_restart_returns_a_cut_bound_run_to_ready
        ; Alcotest.test_case
            "completion failure preserves bound provenance"
            `Quick
            test_completion_failure_preserves_bound_provenance
        ; Alcotest.test_case
            "flow replay blocks Unbound without retry"
            `Quick
            test_flow_already_started_blocks_unbound_without_hot_retry
        ; Alcotest.test_case
            "Bound cancellation is prompt and process-recoverable"
            `Quick
            test_bound_cancellation_is_prompt_and_process_recoverable
        ; Alcotest.test_case
            "Released cancellation returns Ready on process recovery"
            `Quick
            test_released_cancellation_is_prompt_and_process_recoverable
        ; Alcotest.test_case
            "Unbound cancellation waits for process-start recovery"
            `Quick
            test_unbound_cancellation_waits_for_process_start_recovery
        ; Alcotest.test_case
            "terminal root does not strand Ready sibling"
            `Quick
            test_terminal_root_does_not_strand_ready_sibling
        ; Alcotest.test_case
            "Completed startup replays owner wake"
            `Quick
            test_completed_startup_replays_owner_wake
        ; Alcotest.test_case
            "existing Judged skips exact flow"
            `Quick
            test_existing_judgment_skips_exact_flow
        ; Alcotest.test_case
            "existing Consumed skips exact flow and settles"
            `Quick
            test_existing_consumed_skips_exact_flow_and_settles
        ; Alcotest.test_case
            "Consumed Completed crash settles without duplicate delivery"
            `Quick
            test_consumed_completed_crash_settles_without_duplicate_delivery
        ; Alcotest.test_case
            "process recovery claim releases after cancellation"
            `Quick
            test_process_recovery_claim_is_released_after_cancellation
        ; Alcotest.test_case
            "unexpected exception is terminal"
            `Quick
            test_unexpected_exception_is_terminal_without_hot_retry
        ; Alcotest.test_case
            "deferred lane wakes without a new Board signal"
            `Quick
            test_deferred_lane_retries_without_another_board_signal
        ; Alcotest.test_case
            "each typed walk result takes one of three ways"
            `Quick
            test_each_typed_walk_result_takes_one_of_three_ways
        ; Alcotest.test_case
            "a restart judges a blocked root and delivers it once"
            `Quick
            test_a_restart_judges_a_blocked_root_and_delivers_it_once
        ; Alcotest.test_case
            "a drain delivers the failure a crash left on its root"
            `Quick
            test_a_drain_delivers_the_failure_a_crash_left_on_its_root
        ; Alcotest.test_case
            "a drain settles the root a crash left after consumption"
            `Quick
            test_a_drain_settles_the_root_a_crash_left_after_consumption
        ; Alcotest.test_case
            "a resting lane starts no reply chain"
            `Quick
            test_a_resting_lane_starts_no_reply_chain
        ; Alcotest.test_case
            "a failing lane stops the reply chain at Keeper replies"
            `Quick
            test_a_failing_lane_stops_the_reply_chain_at_keeper_replies
        ; Alcotest.test_case
            "cross-domain wake coalesces and rearms"
            `Quick
            test_cross_domain_wake_is_coalesced_and_rearmed
        ; Alcotest.test_case
            "undrained outcomes are not routine"
            `Quick
            test_undrained_outcomes_are_not_routine
        ; Alcotest.test_case
            "completed snapshot delivers every relevant judgment FIFO"
            `Quick test_completed_snapshot_delivers_all_relevant_in_order
        ; Alcotest.test_case
            "a conflicting receipt holds only its candidate"
            `Quick (test_completed_snapshot_receipt_retry `Conflict)
        ; Alcotest.test_case "an unreadable receipt holds only its candidate"
            `Quick (test_completed_snapshot_receipt_retry `Unreadable)
        ; Alcotest.test_case "an incomplete shared ledger preserves a pending sibling"
            `Quick (test_completed_snapshot_receipt_retry `Ledger)
        ; Alcotest.test_case "a shared queue error preserves the remainder"
            `Quick (test_completed_snapshot_receipt_retry `Queue)
        ; Alcotest.test_case
            "completed snapshot walks past a judgment its candidate refused"
            `Quick test_completed_snapshot_walks_past_a_refused_judgment
        ; Alcotest.test_case "completed snapshot holds a member behind an unreadable row"
            `Quick test_completed_snapshot_holds_a_member_behind_an_unreadable_row
        ; Alcotest.test_case
            "completed snapshot capture defers new completions to the next wake"
            `Quick test_completed_snapshot_captures_settle_and_continues_waking
        ; Alcotest.test_case
            "settle walk lets another fiber run between captured members \
             (task-2234)"
            `Quick test_settle_walk_yields_between_captured_members
        ; Alcotest.test_case
            "discards do not hold the owner delivery slot"
            `Quick
            test_discards_do_not_hold_the_owner_delivery_slot
        ; Alcotest.test_case
            "a not-relevant judgment settles without an owner turn (task-1666)"
            `Quick
            test_a_not_relevant_judgment_settles_without_an_owner_turn
        ; Alcotest.test_case
            "wake admission follows keeper pause"
            `Quick
            test_wake_admission_follows_keeper_pause
        ; Alcotest.test_case
            "drain outcome labels stay distinct"
            `Quick
            test_drain_outcome_labels_stay_distinct
        ; Alcotest.test_case
            "drain outcome carries the work it did"
            `Quick
            test_drain_outcome_carries_the_work_it_did
        ; Alcotest.test_case
            "settle_completed_snapshot terminalizes a partition whose candidate was retired"
            `Quick
            test_settle_completed_snapshot_terminalizes_a_partition_whose_candidate_was_retired
        ; Alcotest.test_case
            "the drain blocks a root whose candidate is gone and judges the next"
            `Quick
            test_drain_blocks_a_root_whose_candidate_is_gone_and_judges_the_next
        ; Alcotest.test_case
            "the drain keeps a root blocked when the ledger holds an unreadable row"
            `Quick
            test_drain_keeps_a_root_blocked_when_the_ledger_holds_an_unreadable_row
        ; Alcotest.test_case
            "re-recorded Pending behind a Settled receipt recovers on drain"
            `Quick
            test_mutual_pin_re_recorded_pending_behind_settled_recovers_on_drain
        ; Alcotest.test_case
            "combined prune keeps Consumed row when partition prune fails"
            `Quick
            test_combined_prune_keeps_consumed_row_when_partition_prune_fails
        ; Alcotest.test_case
            "combined prune keeps Settled receipts for Judged and rejected ledgers"
            `Quick
            test_combined_prune_keeps_judged_and_rejected_ledger_receipts_closed
        ] )
    ]
;;
