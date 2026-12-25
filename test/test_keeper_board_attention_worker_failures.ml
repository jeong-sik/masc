open Test_keeper_board_attention_worker_fixture

module A = Masc.Keeper_board_attention_candidate
module E = Masc.Keeper_board_attention_exact_flow
module Event_queue = Keeper_event_queue

module J = Masc.Keeper_board_attention_judgment
module P = Masc.Keeper_board_attention_partition
module W = Masc.Keeper_board_attention_worker
module Wake = Masc.Keeper_board_attention_worker_wake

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

(* The urgency the laws give an unaddressed Board event from the system
   (RFC D2), which a delivered failure carries. *)
let failure_urgency =
  Masc.Keeper_stimulus_wake_policy.(
    urgency_of_stimulus_wake_policy
      (stimulus_wake_policy_of
         ~input_kind:Board_attention_ambient
         ~sender_kind:System_sender))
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

(* A lane whose every HTTP slot waits for its provider ends as a resting walk
   with no attempt, because it bound nothing. The running root still returns to
   Ready, the candidate stays Pending, and the drain ends deferred instead of
   stopping the worker. *)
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

let suites =
  [ ( "failures and lanes"
    , [ Alcotest.test_case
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
            "deferred lane wakes without a new Board signal"
            `Quick
            test_deferred_lane_retries_without_another_board_signal
      ; Alcotest.test_case
            "each typed walk result takes one of three ways"
            `Quick
            test_each_typed_walk_result_takes_one_of_three_ways
      ; Alcotest.test_case
            "a drain delivers the failure a crash left on its root"
            `Quick
            test_a_drain_delivers_the_failure_a_crash_left_on_its_root
      ; Alcotest.test_case
            "a resting lane starts no reply chain"
            `Quick
            test_a_resting_lane_starts_no_reply_chain
      ; Alcotest.test_case
            "a failing lane stops the reply chain at Keeper replies"
            `Quick
            test_a_failing_lane_stops_the_reply_chain_at_keeper_replies
      ; Alcotest.test_case
            "undrained outcomes are not routine"
            `Quick
            test_undrained_outcomes_are_not_routine
      ; Alcotest.test_case
            "drain outcome labels stay distinct"
            `Quick
            test_drain_outcome_labels_stay_distinct
      ; Alcotest.test_case
            "drain outcome carries the work it did"
            `Quick
            test_drain_outcome_carries_the_work_it_did
      ] )
  ]
