module P = Masc.Keeper_board_attention_partition
module A = P.Candidate
module J = Masc.Keeper_board_attention_judgment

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

let with_temp_base name f =
  let base_path = Filename.temp_dir name "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path
      (fun () -> f base_path))
;;

let ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let expect_error label = function
  | Error _ -> ()
  | Ok _ -> Alcotest.failf "%s unexpectedly succeeded" label
;;

let ledger_lines path =
  Fs_compat.load_file path
  |> String.split_on_char '\n'
  |> List.filter (fun line -> not (String.equal line ""))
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

let context name =
  `Assoc
    [ "lane_keeper_name", `String "alpha"
    ; "board_interests", `List [ `String name ]
    ]
;;

let candidate ?(keeper_name = "alpha") ?(context = context "primary") ~id ~recorded_at () :
  A.candidate
  =
  let signal = signal id in
  { candidate_id = id
  ; keeper_name
  ; signal
  ; audience = Masc.Board.Discoverable
  ; author = A.Human_author
  ; keeper_context = context
  ; recorded_at
  ; status = A.Pending { last_delivery_failure = None }
  }
;;

(* [A.record] validates the persistence invariant, so a recorded row carries
   the hashed Board signal identity; the readable fixture [id] stays only a
   fixture handle. *)
let recorded_candidate ?(keeper_name = "alpha") ?(context = context "primary") ~id ~recorded_at () :
  A.candidate
  =
  let row = candidate ~keeper_name ~context ~id ~recorded_at () in
  { row with
    candidate_id =
      A.candidate_id_of_signal ~keeper_name:row.keeper_name row.signal }
;;

let provenance
      ?(slot_id = "slot-1")
      ?(call_id = "call-1")
      ?(plan_fingerprint = "plan-1")
      ?(request_body_sha256 = "body-1")
      ()
  : P.exact_provenance
  =
  { slot_id; call_id; plan_fingerprint; request_body_sha256 }
;;

let cli_visit ?(runtime_id = "cli-runtime-1") ?(call_id = "cli-call-1") () : P.visit =
  P.Cli_visit { runtime_id; call_id; prompt_sha256 = "prompt-1" }
;;

let http_slot slot_id = P.Http_slot { slot_id }
let cli_slot runtime_id = P.Cli_slot { runtime_id }

let judgment ?(judged_at = 101.0) (proof : P.exact_provenance) : A.judgment =
  { verdict = { J.decision = J.Relevant; rationale = "react to this Board event" }
  ; slot_id = proof.slot_id
  ; source =
      A.Exact_attempt
        { call_id = proof.call_id
        ; plan_fingerprint = proof.plan_fingerprint
        ; request_body_sha256 = proof.request_body_sha256
        }
  ; judged_at
  }
;;

let roots ~base_path candidates =
  ignore
    (ok "ensure roots" (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates) : int);
  ok "load roots" (P.load ~base_path ~keeper_name:"alpha")
;;

let claim ~base_path ~worker_epoch ~now =
  let target =
    ok "load claim target" (P.load ~base_path ~keeper_name:"alpha")
    |> List.find_opt (fun (partition : P.t) ->
      match partition.state with
      | P.Ready -> true
      | P.Running _ | P.Completed _ | P.Failed _ | P.Settled _
      | P.Blocked _ -> false)
  in
  let target =
    match target with
    | Some target -> target
    | None -> Alcotest.fail "expected a Ready partition"
  in
  match
    ok
      "claim exact Ready target"
      (P.claim_ready_exact
         ~now
         ~worker_epoch
         ~base_path
         ~keeper_name:"alpha"
         ~partition_id:target.partition_id
         ~generation:target.generation
       |> Result.map_error P.claim_error_to_string)
  with
  | Some partition -> partition
  | None -> Alcotest.fail "exact Ready target lost its claim"
;;

let fsynced label (transition : P.exact_transition) =
  match transition.write_outcome with
  | P.Fsync_completed -> transition.partition
  | P.Visible_sync_unconfirmed detail ->
    Alcotest.failf "%s was visible without confirmed fsync: %s" label detail
;;

let ready_confirmation_events ledger_path =
  ledger_lines ledger_path
  |> List.filter_map (fun line ->
    match Yojson.Safe.from_string line with
    | `Assoc fields as json ->
      (match List.assoc_opt "kind" fields with
       | Some (`String "ready_confirmation") -> Some json
       | None -> List.assoc_opt "ready_confirmation" fields
       | Some _ -> None)
    | _ -> None)
;;

let confirm_ready_in_child base_path =
  ignore
    (ok
       "child process-start recovery"
       (P.recover_for_process_start ~now:10.0 ~base_path ~keeper_name:"alpha")
     : int);
  match ok "child loads Ready root" (P.load ~base_path ~keeper_name:"alpha") with
  | [ ({ P.state = P.Ready; _ } as partition) ] ->
    ignore
      (P.confirm_ready ~base_path ~partition
       |> ok "child confirms Ready"
       |> fsynced "child confirms Ready"
       : P.t)
  | _ -> Alcotest.fail "child did not find one Ready root"
;;

(* After another boot compacts the ledger, the original process's cursor
   deliberately cannot follow the new inode. Every post-restart mutation in
   the multi-boot scenario therefore belongs to this fresh process. *)
let defer_confirm_and_settle_in_child base_path =
  ignore
    (ok
       "third child process-start recovery"
       (P.recover_for_process_start ~now:10.0 ~base_path ~keeper_name:"alpha")
     : int);
  let owner = P.Worker_epoch.generate () in
  let deferred =
    let running = claim ~base_path ~worker_epoch:owner ~now:11.0 in
    P.defer ~worker_epoch:owner ~base_path ~partition:running
    |> ok "defer after two boots"
    |> fsynced "defer after two boots"
  in
  (match deferred.state with
   | P.Ready -> ()
   | P.Running _ | P.Completed _ | P.Failed _ | P.Settled _ | P.Blocked _ ->
     Alcotest.fail "deferral did not return to Ready");
  ignore
    (P.confirm_ready ~base_path ~partition:deferred
     |> ok "third child confirms deferred Ready"
     |> fsynced "third child confirms deferred Ready"
     : P.t);
  let running = claim ~base_path ~worker_epoch:owner ~now:12.0 in
  let completed =
    P.complete_existing_judgment
      ~now:13.0
      ~worker_epoch:owner
      ~base_path
      ~partition:running
      ~item:{ candidate_id = running.candidate_id; judgment = judgment (provenance ()) }
    |> ok "complete after multi-boot deferral"
    |> fsynced "complete after multi-boot deferral"
  in
  ignore
    (ok
       "settle after multi-boot deferral"
       (P.settle ~now:14.0 ~base_path ~partition:completed)
     : P.t);
  (match ok "load multi-boot settled root" (P.load ~base_path ~keeper_name:"alpha") with
   | [ { P.state = P.Settled _; _ } ] -> ()
   | _ -> Alcotest.fail "multi-boot Ready confirmation prevented settlement")
;;

let test_roots_are_singleton_deterministic_and_context_exact () =
  with_temp_base "board-attention-partition-roots" @@ fun base_path ->
  let first = candidate ~id:"candidate-first" ~recorded_at:1.0 () in
  let second = candidate ~id:"candidate-second" ~recorded_at:2.0 () in
  let isolated =
    candidate
      ~context:(context "isolated")
      ~id:"candidate-isolated"
      ~recorded_at:3.0
      ()
  in
  let created = roots ~base_path [ second; isolated; first ] in
  Alcotest.(check int) "one root per Pending candidate" 3 (List.length created);
  Alcotest.(check (list string))
    "oldest candidate order is durable"
    [ first.candidate_id; second.candidate_id; isolated.candidate_id ]
    (List.map (fun partition -> partition.P.candidate_id) created);
  List.iter
    (fun partition ->
       match partition.P.state with
       | P.Ready -> ()
       | _ -> Alcotest.fail "new partition was not Ready")
    created;
  Alcotest.(check int)
    "repeated ensure creates nothing"
    0
    (ok
       "repeat ensure"
       (P.ensure_roots
          ~base_path
          ~keeper_name:"alpha"
          [ first; second; isolated ]));
  let repeated = ok "load repeated roots" (P.load ~base_path ~keeper_name:"alpha") in
  Alcotest.(check bool) "root creation is idempotent" true (created = repeated);
  expect_error
    "same candidate identity with changed context"
    (P.ensure_roots
       ~base_path
       ~keeper_name:"alpha"
       [ { first with keeper_context = context "changed" } ]);
  let primary_key = (List.hd created).P.context_key in
  let isolated_key = (List.hd (List.rev created)).P.context_key in
  Alcotest.(check bool)
    "different exact Keeper contexts do not collapse"
    false
    (A.Context_key.equal primary_key isolated_key)
;;

let test_a_reconstructed_candidate_reuses_its_settled_root () =
  with_temp_base "board-attention-partition-reconstructed-candidate" @@ fun base_path ->
  let original = candidate ~id:"candidate-reconstructed" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ original ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  let proof = provenance () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit proof)
    |> ok "bind reconstructed candidate"
    |> fsynced "bind reconstructed candidate"
  in
  let item : P.completed_item =
    { candidate_id = original.candidate_id; judgment = judgment proof }
  in
  let completed =
    P.complete ~now:3.0 ~worker_epoch:owner ~base_path ~partition:bound ~item
    |> ok "complete reconstructed candidate"
    |> fsynced "complete reconstructed candidate"
  in
  let confirmed =
    P.confirm_completed ~base_path ~partition:completed
    |> ok "confirm reconstructed candidate"
    |> fsynced "confirm reconstructed candidate"
  in
  ignore
    (ok
       "settle reconstructed candidate"
       (P.settle ~now:4.0 ~base_path ~partition:confirmed)
     : P.t);
  (* A ledger reconstruction of an event that is genuinely already delivered
     carries [Consumed], not [Pending]: production consumes the Candidate
     before the happy-path [Partition.settle] moves the root to [Settled].
     That is what this replay must model — see
     [test_a_still_pending_candidate_keeps_its_settled_root_closed] below for
     the [Pending]-status replay. *)
  let replayed =
    { original with
      recorded_at = 99.0
    ; status =
        A.Consumed { resolution = A.Judged_and_delivered { judgment = judgment proof; delivery = A.Not_relevant }; consumed_at = 5.0 }
    }
  in
  Alcotest.(check int)
    "an already-consumed typed event at a later observation time creates no second root"
    0
    (ok
       "reuse settled root"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ replayed ]));
  match ok "load reused settled root" (P.load ~base_path ~keeper_name:"alpha") with
  | [ { P.state = P.Settled _; created_at; _ } ] ->
    Alcotest.(check (float 0.0)) "original creation time is retained" 1.0 created_at
  | _ -> Alcotest.fail "reconstructed candidate replaced its settled root"
;;

let test_a_still_pending_candidate_keeps_its_settled_root_closed () =
  with_temp_base "board-attention-partition-pending-reopen" @@ fun base_path ->
  let original = candidate ~id:"candidate-still-pending" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ original ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  let proof = provenance () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit proof)
    |> ok "bind still-pending candidate"
    |> fsynced "bind still-pending candidate"
  in
  let item : P.completed_item =
    { candidate_id = original.candidate_id; judgment = judgment proof }
  in
  let completed =
    P.complete ~now:3.0 ~worker_epoch:owner ~base_path ~partition:bound ~item
    |> ok "complete still-pending candidate"
    |> fsynced "complete still-pending candidate"
  in
  let confirmed =
    P.confirm_completed ~base_path ~partition:completed
    |> ok "confirm still-pending candidate"
    |> fsynced "confirm still-pending candidate"
  in
  let settled =
    ok
      "settle still-pending candidate"
      (P.settle ~now:4.0 ~base_path ~partition:confirmed)
  in
  (* This replay's own [status] never advances past [Pending]. [Settled]
     records a judgment, so it is terminal whatever the Candidate replay
     says: [ensure_roots] appends nothing and the root stays [Settled]. *)
  let replayed = { original with recorded_at = 99.0 } in
  Alcotest.(check int)
    "a still-pending candidate appends nothing over a settled root"
    0
    (ok
       "ensure_roots over settled root"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ replayed ]));
  match ok "load settled root" (P.load ~base_path ~keeper_name:"alpha") with
  | [ { P.state = P.Settled { settled_at }; generation; _ } ] ->
    Alcotest.(check (float 0.0)) "settlement is untouched" 4.0 settled_at;
    Alcotest.(check bool)
      "settled root keeps its generation"
      true
      (P.Generation.equal generation settled.P.generation)
  | _ -> Alcotest.fail "a pending replay moved a settled root"
;;

let test_exact_claim_never_claims_a_ready_sibling () =
  with_temp_base "board-attention-partition-exact-claim" @@ fun base_path ->
  let first = candidate ~id:"candidate-first" ~recorded_at:1.0 () in
  let second = candidate ~id:"candidate-second" ~recorded_at:2.0 () in
  let partitions = roots ~base_path [ first; second ] in
  let partition_for candidate =
    match
      List.find_opt
        (fun (partition : P.t) ->
           String.equal partition.candidate_id candidate.A.candidate_id)
        partitions
    with
    | Some partition -> partition
    | None -> Alcotest.fail "candidate root is absent"
  in
  let first_partition = partition_for first in
  let second_partition = partition_for second in
  let competitor = P.Worker_epoch.generate () in
  ignore
    (ok
       "competitor claims selected target"
       (P.claim_ready_exact
          ~now:10.0
          ~worker_epoch:competitor
          ~base_path
          ~keeper_name:"alpha"
          ~partition_id:first_partition.partition_id
          ~generation:first_partition.generation
        |> Result.map_error P.claim_error_to_string)
     : P.t option);
  let stale_worker = P.Worker_epoch.generate () in
  Alcotest.(check bool)
    "stale target does not redirect to a sibling"
    true
    (Option.is_none
       (ok
          "stale exact target claim"
          (P.claim_ready_exact
             ~now:11.0
             ~worker_epoch:stale_worker
             ~base_path
             ~keeper_name:"alpha"
             ~partition_id:first_partition.partition_id
             ~generation:first_partition.generation
           |> Result.map_error P.claim_error_to_string)));
  (match
     ok "load after stale target conflict" (P.load ~base_path ~keeper_name:"alpha")
     |> List.find_opt (fun (partition : P.t) ->
       String.equal partition.partition_id second_partition.partition_id)
   with
   | Some { state = P.Ready; _ } -> ()
   | Some _ | None -> Alcotest.fail "stale claim mutated the Ready sibling");
  match
    ok
      "claim explicitly reselected sibling"
      (P.claim_ready_exact
         ~now:12.0
         ~worker_epoch:stale_worker
         ~base_path
         ~keeper_name:"alpha"
         ~partition_id:second_partition.partition_id
         ~generation:second_partition.generation
       |> Result.map_error P.claim_error_to_string)
  with
  | Some claimed ->
    Alcotest.(check string)
      "explicit target identity"
      second_partition.partition_id
      claimed.partition_id
  | None -> Alcotest.fail "explicitly reselected sibling was not claimed"
;;

(* The lock file has permissions that every transaction refuses, so the claim
   fails at its first read. The root stays [Ready] and is claimable after the
   repair. *)
let test_a_claim_that_cannot_read_the_ledger_is_not_written () =
  with_temp_base "board-attention-partition-claim-error" @@ fun base_path ->
  let pending = candidate ~id:"candidate-claim-error" ~recorded_at:1.0 () in
  let ready =
    match roots ~base_path [ pending ] with
    | [ partition ] -> partition
    | _ -> Alcotest.fail "claim-error fixture did not create one root"
  in
  let claim () =
    P.claim_ready_exact
      ~now:2.0
      ~worker_epoch:(P.Worker_epoch.generate ())
      ~base_path
      ~keeper_name:"alpha"
      ~partition_id:ready.partition_id
      ~generation:ready.generation
  in
  let lock_path =
    Fs_compat.private_jsonl_lock_path (P.ledger_path ~base_path ~keeper_name:"alpha")
  in
  Unix.chmod lock_path 0o644;
  (match claim () with
   | Error (P.Claim_not_written _) -> ()
   | Error (P.Claim_may_be_written detail) ->
     Alcotest.failf "a refused read was reported as a possible write: %s" detail
   | Ok _ -> Alcotest.fail "the refused ledger was claimed");
  Unix.chmod lock_path 0o600;
  match claim () with
  | Ok (Some { state = P.Running _; _ }) -> ()
  | Ok (Some _ | None) -> Alcotest.fail "the root was not claimable after the repair"
  | Error error -> Alcotest.fail (P.claim_error_to_string error)
;;

let test_generation_advances_only_for_state_transition () =
  with_temp_base "board-attention-partition-generation" @@ fun base_path ->
  let pending = candidate ~id:"candidate-generation" ~recorded_at:1.0 () in
  let ready =
    match roots ~base_path [ pending ] with
    | [ partition ] -> partition
    | _ -> Alcotest.fail "generation fixture did not create one root"
  in
  let owner = P.Worker_epoch.generate () in
  let running =
    match
      ok
        "claim generation fixture"
        (P.claim_ready_exact
           ~now:2.0
           ~worker_epoch:owner
           ~base_path
           ~keeper_name:"alpha"
           ~partition_id:ready.partition_id
           ~generation:ready.generation
         |> Result.map_error P.claim_error_to_string)
    with
    | Some partition -> partition
    | None -> Alcotest.fail "generation fixture lost its Ready target"
  in
  Alcotest.(check bool)
    "Ready to Running is one successor"
    true
    (P.Generation.is_direct_successor
       ~previous:ready.generation
       running.generation);
  let proof = provenance () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:running
      (P.Http_visit proof)
    |> ok "bind generation fixture"
    |> fsynced "bind generation fixture"
  in
  Alcotest.(check bool)
    "Running progress transition is one successor"
    true
    (P.Generation.is_direct_successor
       ~previous:running.generation
       bound.generation);
  let replay =
    ok
      "reappend unchanged Bound generation"
      (P.bind_visit
         ~worker_epoch:owner
         ~base_path
         ~partition:bound
         (P.Http_visit proof))
  in
  Alcotest.(check bool) "unchanged reappend reports no change" false replay.changed;
  Alcotest.(check bool)
    "unchanged reappend retains generation"
    true
    (P.Generation.equal bound.generation replay.partition.generation)
;;

let cli_judgment ?(judged_at = 101.0) ~slot_id () : A.judgment =
  { verdict = { J.decision = J.Relevant; rationale = "react to this Board event" }
  ; slot_id
  ; source = A.Cli_lane_slot
  ; judged_at
  }
;;

(* A CLI judgment has no HTTP receipt. The CLI visit the walk bound before
   the client ran owns completion, and only that runtime's answer completes
   it. *)
let test_cli_slot_completion_uses_its_bound_visit () =
  with_temp_base "board-attention-partition-cli-visit" @@ fun base_path ->
  let pending = candidate ~id:"candidate-cli-visit" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let runtime_id = "claude_code.claude-sonnet-5" in
  let item : P.completed_item =
    { candidate_id = claimed.candidate_id; judgment = cli_judgment ~slot_id:runtime_id () }
  in
  expect_error
    "a CLI answer does not complete a claim with no bound visit"
    (P.complete ~now:11.0 ~worker_epoch:owner ~base_path ~partition:claimed ~item);
  let bound =
    P.bind_visit ~worker_epoch:owner ~base_path ~partition:claimed (cli_visit ~runtime_id ())
    |> ok "bind the CLI visit"
    |> fsynced "bind the CLI visit"
  in
  expect_error
    "another runtime's answer does not complete the bound CLI visit"
    (P.complete
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       ~item:{ item with judgment = cli_judgment ~slot_id:"codex.gpt-6" () });
  expect_error
    "an HTTP answer does not complete a bound CLI visit"
    (P.complete
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       ~item:{ item with judgment = judgment (provenance ~slot_id:runtime_id ()) });
  let completed =
    P.complete ~now:11.0 ~worker_epoch:owner ~base_path ~partition:bound ~item
    |> ok "the bound runtime's answer completes"
    |> fsynced "CLI completion"
  in
  match completed.state with
  | P.Completed { item = persisted; _ } ->
    Alcotest.(check string)
      "the answering client is the persisted slot"
      runtime_id
      persisted.judgment.slot_id;
    (match persisted.judgment.source with
     | A.Cli_lane_slot -> ()
     | A.Exact_attempt _ ->
       Alcotest.fail "a cli completion must not be recorded as an exact attempt"
     | A.Vendor_system_one _ ->
       Alcotest.fail "a cli completion must not be recorded as a vendor answer")
  | _ -> Alcotest.fail "cli completion did not reach Completed"
;;

let test_binding_owns_completion_and_settlement () =
  with_temp_base "board-attention-partition-binding" @@ fun base_path ->
  let pending = candidate ~id:"candidate-bound" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let stranger = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  (match claimed.state with
   | P.Running { progress = P.Unbound; _ } -> ()
   | _ -> Alcotest.fail "claim did not create Running Unbound");
  let proof = provenance () in
  expect_error
    "foreign worker bind"
    (P.bind_visit
       ~worker_epoch:stranger
       ~base_path
       ~partition:claimed
       (P.Http_visit proof));
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit proof)
    |> ok "bind before dispatch"
    |> fsynced "bind before dispatch"
  in
  (match bound.state with
   | P.Running { progress = P.Bound (P.Http_visit durable); _ } ->
     Alcotest.(check bool) "opaque proof persisted exactly" true (durable = proof)
   | _ -> Alcotest.fail "partition was not Bound");
  let repeated =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:bound
      (P.Http_visit proof)
    |> ok "repeat exact bind"
  in
  Alcotest.(check bool) "idempotent bind reports no state change" false repeated.changed;
  ignore (fsynced "repeat exact bind" repeated : P.t);
  expect_error
    "conflicting bound provenance"
    (P.bind_visit
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       (P.Http_visit (provenance ~call_id:"call-conflict" ())));
  let item : P.completed_item =
    { candidate_id = claimed.candidate_id; judgment = judgment proof }
  in
  expect_error
    "foreign worker completion"
    (P.complete ~now:11.0 ~worker_epoch:stranger ~base_path ~partition:bound ~item);
  let completed =
    P.complete ~now:11.0 ~worker_epoch:owner ~base_path ~partition:bound ~item
    |> ok "complete"
    |> fsynced "complete"
  in
  (match completed.state with
   | P.Completed { item = persisted; _ } ->
     Alcotest.(check string)
       "exact completion identity persisted"
       claimed.candidate_id
       persisted.candidate_id
   | _ -> Alcotest.fail "partition was not Completed");
  let confirmed_transition =
    ok "confirm completed" (P.confirm_completed ~base_path ~partition:completed)
  in
  Alcotest.(check bool)
    "Completed confirmation is idempotent"
    false
    confirmed_transition.changed;
  let confirmed = fsynced "confirm completed" confirmed_transition in
  Alcotest.(check bool)
    "Completed confirmation retained the exact partition"
    true
    (confirmed = completed);
  let wrong_item =
    { item with
      judgment = judgment (provenance ~call_id:"wrong-completed-call" ())
    }
  in
  let conflicting_completed =
    let wrong_state =
      `Assoc
        [ "kind", `String "completed"
        ; ( "item"
          , `Assoc
              [ "candidate_id", `String wrong_item.candidate_id
              ; "judgment", A.judgment_to_yojson wrong_item.judgment
              ] )
        ; "completed_at", `Float 11.0
        ]
    in
    match P.to_yojson completed with
    | `Assoc fields ->
      let encoded =
        `Assoc
          (List.map
             (fun (key, value) ->
                if String.equal key "state" then key, wrong_state else key, value)
             fields)
      in
      ok "decode conflicting completed fixture" (P.of_yojson encoded)
    | _ -> Alcotest.fail "completed partition fixture was not an object"
  in
  expect_error
    "confirm completed rejects a conflicting item"
    (P.confirm_completed
       ~base_path
       ~partition:conflicting_completed);
  let settled = ok "settle" (P.settle ~now:12.0 ~base_path ~partition:confirmed) in
  let settled_again = ok "settle idempotently" (P.settle ~now:99.0 ~base_path ~partition:settled) in
  Alcotest.(check bool) "settlement is idempotent" true (settled = settled_again)
;;

let test_existing_judgment_completion_is_atomic_and_restart_safe () =
  with_temp_base "board-attention-partition-existing-judgment" @@ fun base_path ->
  let projected_candidate =
    candidate ~id:"candidate-existing" ~recorded_at:1.0 ()
  in
  let bound_candidate = candidate ~id:"candidate-bound-existing" ~recorded_at:2.0 () in
  let advancing_candidate =
    candidate ~id:"candidate-advancing-existing" ~recorded_at:3.0 ()
  in
  ignore
    (roots ~base_path [ advancing_candidate; bound_candidate; projected_candidate ]
      : P.t list);
  let owner = P.Worker_epoch.generate () in
  let stranger = P.Worker_epoch.generate () in
  let projected = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let projected_proof =
    provenance ~slot_id:"existing-slot" ~call_id:"existing-call" ()
  in
  let projected_item : P.completed_item =
    { candidate_id = projected_candidate.candidate_id
    ; judgment = judgment projected_proof
    }
  in
  expect_error
    "foreign worker existing judgment completion"
    (P.complete_existing_judgment
       ~now:11.0
       ~worker_epoch:stranger
       ~base_path
       ~partition:projected
       ~item:projected_item);
  expect_error
    "existing judgment candidate identity mismatch"
    (P.complete_existing_judgment
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:projected
       ~item:{ projected_item with candidate_id = "candidate-other" });
  expect_error
    "existing judgment invalid provenance"
    (P.complete_existing_judgment
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:projected
       ~item:
         { projected_item with
           judgment = { projected_item.judgment with slot_id = "" }
         });
  let completed =
    P.complete_existing_judgment
      ~now:11.0
      ~worker_epoch:owner
      ~base_path
      ~partition:projected
      ~item:projected_item
    |> ok "complete existing judgment"
    |> fsynced "complete existing judgment"
  in
  let require_projected label partitions =
    match
      List.find_opt
        (fun (partition : P.t) ->
           String.equal partition.candidate_id projected_candidate.candidate_id)
        partitions
    with
    | Some { state = P.Completed { item; completed_at }; _ } ->
      Alcotest.(check bool) (label ^ " exact item") true (item = projected_item);
      Alcotest.(check (float 0.0)) (label ^ " completion time") 11.0 completed_at
    | Some _ -> Alcotest.failf "%s did not retain Completed state" label
    | None -> Alcotest.failf "%s lost the projected partition" label
  in
  require_projected
    "durable roundtrip"
    (ok "load projected judgment" (P.load ~base_path ~keeper_name:"alpha"));
  Alcotest.(check int)
    "restart does not recover completed existing judgment"
    0
    (ok
       "restart after existing judgment completion"
       (P.recover_for_process_start ~now:12.0 ~base_path ~keeper_name:"alpha"));
  require_projected
    "restart"
    (ok "load after restart" (P.load ~base_path ~keeper_name:"alpha"));
  let bound_claim = claim ~base_path ~worker_epoch:owner ~now:13.0 in
  let bound_proof =
    provenance ~slot_id:"bound-existing-slot" ~call_id:"bound-existing-call" ()
  in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:bound_claim
      (P.Http_visit bound_proof)
    |> ok "bind existing-judgment rejection fixture"
    |> fsynced "bind existing-judgment rejection fixture"
  in
  expect_error
    "existing judgment rejects Bound"
    (P.complete_existing_judgment
       ~now:14.0
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       ~item:
         { candidate_id = bound_candidate.candidate_id
         ; judgment = judgment bound_proof
         });
  let released_claim = claim ~base_path ~worker_epoch:owner ~now:15.0 in
  let failed =
    provenance ~slot_id:"failed-existing-slot" ~call_id:"failed-existing-call" ()
  in
  let released_bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:released_claim
      (P.Http_visit failed)
    |> ok "bind released existing-judgment rejection fixture"
    |> fsynced "bind released existing-judgment rejection fixture"
  in
  let advancing =
    P.record_advance
      ~worker_epoch:owner
      ~base_path
      ~partition:released_bound
      ~left:(http_slot failed.slot_id)
      ~next:(http_slot "next-existing-slot")
    |> ok "record existing-judgment advancement fixture"
    |> fsynced "record existing-judgment advancement fixture"
  in
  expect_error
    "existing judgment cannot bypass the walk's recorded move"
    (P.complete_existing_judgment
       ~now:16.0
       ~worker_epoch:owner
       ~base_path
       ~partition:advancing
       ~item:
         { candidate_id = advancing_candidate.candidate_id
         ; judgment = judgment failed
         });
  ignore (completed : P.t)
;;

let test_advance_record_is_atomic_and_exact () =
  with_temp_base "board-attention-partition-advance" @@ fun base_path ->
  let pending = candidate ~id:"candidate-advance" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let failed = provenance ~slot_id:"slot-failed" ~call_id:"call-failed" () in
  let next = provenance ~slot_id:"slot-next" ~call_id:"call-next" () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit failed)
    |> ok "bind failed attempt"
    |> fsynced "bind failed attempt"
  in
  expect_error
    "a move must leave the bound slot"
    (P.record_advance
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       ~left:(http_slot "slot-other")
       ~next:(http_slot next.slot_id));
  expect_error
    "a move must name another slot than the one it left"
    (P.record_advance
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       ~left:(http_slot failed.slot_id)
       ~next:(http_slot failed.slot_id));
  expect_error
    "a bound walk records its move before the next bind"
    (P.bind_visit ~worker_epoch:owner ~base_path ~partition:bound (P.Http_visit next));
  let advance_transition =
    ok
      "record the move"
      (P.record_advance
         ~worker_epoch:owner
         ~base_path
         ~partition:bound
         ~left:(http_slot failed.slot_id)
         ~next:(http_slot next.slot_id))
  in
  Alcotest.(check bool)
    "advance record changes durable state"
    true
    advance_transition.changed;
  let advancing = fsynced "record the move" advance_transition in
  (match advancing.state with
   | P.Running { progress = P.Advancing durable; _ } ->
     Alcotest.(check bool)
       "the failed visit and the named slot persist exactly"
       true
       (durable.last_bound = Some (P.Http_visit failed)
        && durable.next = http_slot next.slot_id)
   | _ -> Alcotest.fail "partition did not retain Advancing evidence");
  expect_error
    "a bind of another slot than the move named"
    (P.bind_visit
       ~worker_epoch:owner
       ~base_path
       ~partition:advancing
       (P.Http_visit (provenance ~slot_id:"slot-other" ())));
  expect_error
    "a CLI bind of a slot the move named as HTTP"
    (P.bind_visit
       ~worker_epoch:owner
       ~base_path
       ~partition:advancing
       (cli_visit ~runtime_id:next.slot_id ()));
  let rebound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:advancing
      (P.Http_visit next)
    |> ok "bind the named slot"
    |> fsynced "bind the named slot"
  in
  expect_error
    "completion cannot use prior attempt provenance"
    (P.complete
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:rebound
       ~item:{ candidate_id = pending.candidate_id; judgment = judgment failed });
  ignore
    (P.complete
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:rebound
       ~item:{ candidate_id = pending.candidate_id; judgment = judgment next }
     |> ok "complete rebound attempt"
     |> fsynced "complete rebound attempt"
     : P.t)
;;

let test_runtime_transitions_append_then_startup_compacts () =
  with_temp_base "board-attention-partition-append-index" @@ fun base_path ->
  let pending = recorded_candidate ~id:"candidate-append" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  (* The candidate ledger is the judgment record a settled receipt points
     at: the non-terminal Pending row keeps the receipt through startup
     recovery below. *)
  ignore
    (match A.record ~base_path pending with
     | A.Recorded _ -> ()
     | A.Duplicate _ | A.Record_error _ ->
       Alcotest.fail "fixture candidate was not recorded");
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let proof = provenance () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit proof)
    |> ok "bind append"
    |> fsynced "bind append"
  in
  let completed =
    P.complete
      ~now:11.0
      ~worker_epoch:owner
      ~base_path
      ~partition:bound
      ~item:{ candidate_id = pending.candidate_id; judgment = judgment proof }
    |> ok "complete append"
    |> fsynced "complete append"
  in
  let settled = ok "settle append" (P.settle ~now:12.0 ~base_path ~partition:completed) in
  Alcotest.(check int)
    "one row per state transition"
    5
    (List.length (ledger_lines ledger_path));
  let settled_bytes = Fs_compat.load_file ledger_path in
  ignore (ok "idempotent settlement" (P.settle ~now:13.0 ~base_path ~partition:settled) : P.t);
  Alcotest.(check string)
    "idempotent settlement appends nothing"
    settled_bytes
    (Fs_compat.load_file ledger_path);
  Alcotest.(check int)
    "settled history recovers no execution"
    0
    (ok
       "startup compaction"
       (P.recover_for_process_start ~now:20.0 ~base_path ~keeper_name:"alpha"));
  Alcotest.(check int)
    "startup compacts to one latest row"
    1
    (List.length (ledger_lines ledger_path));
  match ok "load compacted ledger" (P.load ~base_path ~keeper_name:"alpha") with
  | [ ({ P.state = P.Settled _; _ } as settled_row) ] ->
    Alcotest.(check string)
      "startup rewrite keeps the settled receipt of a non-terminal candidate"
      pending.candidate_id
      settled_row.P.candidate_id
  | _ -> Alcotest.fail "startup ledger rewrite lost the Settled receipt"
;;

(* #41422: startup recovery drops a settled receipt whose candidate is
   terminal on the candidate ledger — Consumed, or already pruned — because
   the receipt adds nothing the candidate ledger does not hold. A settled
   partition whose candidate is still non-terminal keeps its receipt:
   replaying that candidate must find the settled root, not re-mint a Ready
   root and re-run the judgment. *)
let settle_root ~base_path ~id ~recorded_at ~consume_candidate =
  let row = recorded_candidate ~id ~recorded_at () in
  (match A.record ~base_path row with
   | A.Recorded _ -> ()
   | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "fixture candidate was not recorded");
  ignore (roots ~base_path [ row ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  let proof = provenance () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit proof)
    |> ok ("bind " ^ id)
    |> fsynced ("bind " ^ id)
  in
  let completed =
    P.complete
      ~now:3.0
      ~worker_epoch:owner
      ~base_path
      ~partition:bound
      ~item:{ candidate_id = row.candidate_id; judgment = judgment proof }
    |> ok ("complete " ^ id)
    |> fsynced ("complete " ^ id)
  in
  let confirmed =
    P.confirm_completed ~base_path ~partition:completed
    |> ok ("confirm " ^ id)
    |> fsynced ("confirm " ^ id)
  in
  ignore (ok ("settle " ^ id) (P.settle ~now:4.0 ~base_path ~partition:confirmed) : P.t);
  if consume_candidate
  then
    (match
       A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:"alpha"
         ~candidate_id:row.candidate_id
         ~judgment:(judgment proof)
     with
     | Ok (A.Delivered delivered) -> (
       match delivered.A.status with
       | A.Consumed _ -> ()
       | A.Pending _ | A.Judged _ | A.Judgment_failed _ ->
         Alcotest.fail ("candidate " ^ id ^ " did not reach Consumed"))
     | Ok A.Candidate_absent | Ok (A.Candidate_unreadable _)
     | Ok (A.Delivery_held _) | Ok (A.Judgment_conflict _) | Error _ ->
       Alcotest.fail ("candidate " ^ id ^ " could not be consumed"));
  row.candidate_id
;;

let test_startup_recovery_drops_settled_receipts_of_terminal_candidates () =
  with_temp_base "board-attention-partition-settled-receipt-gate" @@ fun base_path ->
  ignore (settle_root ~base_path ~id:"candidate-consumed" ~recorded_at:1.0 ~consume_candidate:true : string);
  let pending_id =
    settle_root ~base_path ~id:"candidate-pending" ~recorded_at:2.0 ~consume_candidate:false
  in
  Alcotest.(check int)
    "two settled roots before the restart"
    2
    (List.length (ok "load settled roots" (P.load ~base_path ~keeper_name:"alpha")));
  Alcotest.(check int)
    "recovery returns no execution"
    0
    (ok
       "restart over two settled roots"
       (P.recover_for_process_start ~now:20.0 ~base_path ~keeper_name:"alpha"));
  match ok "load after restart" (P.load ~base_path ~keeper_name:"alpha") with
  | [ ({ P.state = P.Settled _; _ } as kept) ] ->
    Alcotest.(check string)
      "only the non-terminal candidate keeps its settled receipt"
      pending_id
      kept.P.candidate_id
  | rows ->
    Alcotest.failf
      "expected the non-terminal candidate's settled receipt, got %d rows"
      (List.length rows)
;;

(* An unreadable candidate ledger, or one holding rows the decoder refused,
   may hide a Pending candidate, so startup recovery keeps every settled
   receipt even when the visible candidate is Consumed. *)
let test_startup_recovery_keeps_settled_receipts_when_candidates_are_unreadable () =
  let settled_receipt_survives ~name ~damage =
    with_temp_base ("board-attention-partition-receipt-keep-" ^ name) @@ fun base_path ->
    let candidate_id =
      settle_root
        ~base_path
        ~id:("candidate-" ^ name)
        ~recorded_at:1.0
        ~consume_candidate:true
    in
    damage (A.ledger_path ~base_path ~keeper_name:"alpha");
    Alcotest.(check int)
      (name ^ ": recovery returns no execution")
      0
      (ok
         ("restart with " ^ name)
         (P.recover_for_process_start ~now:20.0 ~base_path ~keeper_name:"alpha"));
    match ok "load after restart" (P.load ~base_path ~keeper_name:"alpha") with
    | [ ({ P.state = P.Settled _; _ } as kept) ] ->
      Alcotest.(check string)
        (name ^ ": the settled receipt stays")
        candidate_id
        kept.P.candidate_id
    | rows ->
      Alcotest.failf "%s: expected one settled receipt, got %d rows" name (List.length rows)
  in
  settled_receipt_survives ~name:"rejected-row" ~damage:(fun ledger_path ->
    let out = open_out_gen [ Open_append ] 0o600 ledger_path in
    output_string out "not a candidate row\n";
    close_out out);
  settled_receipt_survives ~name:"unreadable-ledger" ~damage:(fun ledger_path ->
    Sys.remove ledger_path;
    Sys.mkdir ledger_path 0o700)
;;

(* A Keeper that never restarts reaches the same gate on a drain. The prune
   drops the consumed candidate's receipt, keeps the non-terminal one's, and
   leaves a Running root running: only a restart cuts a run. *)
let test_drain_prune_drops_settled_receipts_and_keeps_running_roots () =
  with_temp_base "board-attention-partition-drain-settled-prune" @@ fun base_path ->
  ignore (settle_root ~base_path ~id:"candidate-consumed" ~recorded_at:1.0 ~consume_candidate:true : string);
  let pending_id =
    settle_root ~base_path ~id:"candidate-pending" ~recorded_at:2.0 ~consume_candidate:false
  in
  let running_row = recorded_candidate ~id:"candidate-running" ~recorded_at:3.0 () in
  (match A.record ~base_path running_row with
   | A.Recorded _ -> ()
   | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "fixture candidate was not recorded");
  ignore (roots ~base_path [ running_row ] : P.t list);
  let running =
    claim ~base_path ~worker_epoch:(P.Worker_epoch.generate ()) ~now:5.0
  in
  Alcotest.(check int)
    "one receipt is dropped"
    1
    (ok "prune on a drain" (P.prune_settled_receipts ~base_path ~keeper_name:"alpha"));
  let remaining = ok "load after prune" (P.load ~base_path ~keeper_name:"alpha") in
  let state_of candidate_id =
    List.find_map
      (fun (partition : P.t) ->
         if String.equal partition.candidate_id candidate_id then Some partition.state else None)
      remaining
  in
  (match state_of pending_id with
   | Some (P.Settled _) -> ()
   | Some (P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _) | None ->
     Alcotest.fail "the non-terminal candidate lost its settled receipt");
  (match state_of running.P.candidate_id with
   | Some (P.Running _) -> ()
   | Some (P.Ready | P.Settled _ | P.Completed _ | P.Failed _ | P.Blocked _) | None ->
     Alcotest.fail "a drain prune released or dropped a Running root");
  Alcotest.(check int) "two partitions remain" 2 (List.length remaining);
  Alcotest.(check int)
    "a second prune has nothing to drop"
    0
    (ok "prune again" (P.prune_settled_receipts ~base_path ~keeper_name:"alpha"))
;;

let test_drain_prune_keeps_settled_receipts_when_candidates_are_unreadable () =
  let settled_receipt_survives ~name ~damage =
    with_temp_base ("board-attention-partition-drain-receipt-keep-" ^ name) @@ fun base_path ->
    let candidate_id =
      settle_root ~base_path ~id:("candidate-" ^ name) ~recorded_at:1.0 ~consume_candidate:true
    in
    damage (A.ledger_path ~base_path ~keeper_name:"alpha");
    Alcotest.(check int)
      (name ^ ": nothing is dropped")
      0
      (ok ("prune with " ^ name) (P.prune_settled_receipts ~base_path ~keeper_name:"alpha"));
    match ok "load after prune" (P.load ~base_path ~keeper_name:"alpha") with
    | [ ({ P.state = P.Settled _; _ } as kept) ] ->
      Alcotest.(check string) (name ^ ": the settled receipt stays") candidate_id kept.P.candidate_id
    | rows ->
      Alcotest.failf "%s: expected one settled receipt, got %d rows" name (List.length rows)
  in
  settled_receipt_survives ~name:"rejected-row" ~damage:(fun ledger_path ->
    let out = open_out_gen [ Open_append ] 0o600 ledger_path in
    output_string out "not a candidate row\n";
    close_out out);
  settled_receipt_survives ~name:"unreadable-ledger" ~damage:(fun ledger_path ->
    Sys.remove ledger_path;
    Sys.mkdir ledger_path 0o700)
;;

let test_ready_confirmations_survive_deferral_and_restart () =
  with_temp_base "board-attention-ready-confirmations" @@ fun base_path ->
  let pending = recorded_candidate ~id:"candidate-confirmation" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  (* The settled receipt below is kept by startup recovery because the
     candidate it settled stays Pending on the candidate ledger. *)
  ignore
    (match A.record ~base_path pending with
     | A.Recorded _ -> ()
     | A.Duplicate _ | A.Record_error _ ->
       Alcotest.fail "fixture candidate was not recorded");
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  let owner = P.Worker_epoch.generate () in
  let first_claim = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  let first_ready =
    P.defer ~worker_epoch:owner ~base_path ~partition:first_claim
    |> ok "first deferral"
    |> fsynced "first deferral"
  in
  let confirmed =
    P.confirm_ready ~base_path ~partition:first_ready
    |> ok "confirm deferred Ready"
    |> fsynced "confirm deferred Ready"
  in
  Alcotest.(check bool)
    "confirmation keeps generation and state"
    true
    (confirmed = first_ready);
  let confirmations () = ready_confirmation_events ledger_path in
  let assert_confirmations expected =
    let events = confirmations () in
    Alcotest.(check int) "durable confirmation count" expected (List.length events);
    List.iter
      (fun event ->
         let open Yojson.Safe.Util in
         Alcotest.(check string)
           "confirmation is attached to the root"
           first_ready.partition_id
           (event |> member "partition_id" |> to_string);
         Alcotest.(check string)
           "confirmation uses the live boot identity"
           Masc.Build_identity.runtime_instance_id
           (event |> member "runtime_instance_id" |> to_string);
         Alcotest.(check bool)
           "confirmation records a finite time"
           true
           (event |> member "confirmed_at" |> to_float |> Float.is_finite))
      events
  in
  assert_confirmations 1;
  let intact = Fs_compat.load_file ledger_path in
  let tampered =
    match List.rev (ledger_lines ledger_path) with
    | last :: previous ->
      (match Yojson.Safe.from_string last with
       | `Assoc fields ->
         (match List.assoc_opt "ready_confirmation" fields with
          | Some confirmation ->
            let duplicate =
              Yojson.Safe.to_string
                (`Assoc (("ready_confirmation", confirmation) :: fields))
            in
            String.concat "\n" (List.rev previous @ [ duplicate ]) ^ "\n"
          | None -> Alcotest.fail "last row lacks Ready confirmation")
       | _ -> Alcotest.fail "last row is not a JSON object")
    | [] -> Alcotest.fail "confirmation ledger is empty"
  in
  ok "inject duplicate confirmation key" (Fs_compat.save_file_atomic ledger_path tampered);
  expect_error
    "duplicate Ready confirmation key is rejected"
    (P.load ~base_path ~keeper_name:"alpha");
  ok "restore intact ledger" (Fs_compat.save_file_atomic ledger_path intact);
  Alcotest.(check int)
    "first restart does not release Ready"
    0
    (ok
       "first restart"
       (P.recover_for_process_start ~now:4.0 ~base_path ~keeper_name:"alpha"));
  assert_confirmations 1;
  ignore
    (P.confirm_ready ~base_path ~partition:first_ready
     |> ok "repeat same-generation Ready confirmation"
     |> fsynced "repeat same-generation Ready confirmation"
     : P.t);
  ignore
    (ok
       "restart after repeated confirmation"
       (P.recover_for_process_start ~now:4.5 ~base_path ~keeper_name:"alpha")
     : int);
  assert_confirmations 2;
  let deferred =
    let running = claim ~base_path ~worker_epoch:owner ~now:5.0 in
    P.defer ~worker_epoch:owner ~base_path ~partition:running
    |> ok "defer spent lane"
    |> fsynced "defer spent lane"
  in
  ignore
    (P.confirm_ready ~base_path ~partition:deferred
     |> ok "confirm deferred Ready"
     |> fsynced "confirm deferred Ready"
     : P.t);
  Alcotest.(check int)
    "second restart does not release Ready"
    0
    (ok
       "second restart"
       (P.recover_for_process_start ~now:6.0 ~base_path ~keeper_name:"alpha"));
  assert_confirmations 3;
  (match confirmations () with
   | [ first; second; third ] ->
     let open Yojson.Safe.Util in
     Alcotest.(check bool)
       "repeat confirmation retains the Ready generation"
       true
       (first |> member "generation" = (second |> member "generation"));
     Alcotest.(check bool)
       "deferral advances the Ready generation"
       false
       (second |> member "generation" = (third |> member "generation"))
   | _ -> Alcotest.fail "expected three durable Ready confirmations");
  let running = claim ~base_path ~worker_epoch:owner ~now:7.0 in
  let proof = provenance () in
  let completed =
    P.complete_existing_judgment
      ~now:8.0
      ~worker_epoch:owner
      ~base_path
      ~partition:running
      ~item:{ candidate_id = pending.candidate_id; judgment = judgment proof }
    |> ok "complete after deferral"
    |> fsynced "complete after deferral"
  in
  ignore (ok "settle after deferral" (P.settle ~now:9.0 ~base_path ~partition:completed) : P.t);
  ignore
    (ok
       "restart after settlement"
       (P.recover_for_process_start ~now:10.0 ~base_path ~keeper_name:"alpha")
     : int);
  assert_confirmations 3;
  (match ok "load settled root" (P.load ~base_path ~keeper_name:"alpha") with
   | [ { P.state = P.Settled _; _ } ] -> ()
   | _ -> Alcotest.fail "confirmation observations changed settlement")
;;

let test_ready_confirmations_identify_distinct_process_boots () =
  with_temp_base "board-attention-ready-boot-ids" @@ fun base_path ->
  let pending = candidate ~id:"candidate-multiple-boots" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let running = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  ignore
    (P.defer ~worker_epoch:owner ~base_path ~partition:running
     |> ok "defer before the multi-boot confirmations"
     |> fsynced "defer before the multi-boot confirmations"
     : P.t);
  let executable =
    if Filename.is_relative Sys.executable_name
    then Filename.concat (Sys.getcwd ()) Sys.executable_name
    else Sys.executable_name
  in
  let run_child mode =
    let pid =
      Unix.create_process
        executable
        [| executable; mode; base_path |]
        Unix.stdin
        Unix.stdout
        Unix.stderr
    in
    let rec wait () =
      match Unix.waitpid [] pid with
      | status -> status
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait () in
    match wait () with
    | _, Unix.WEXITED 0 -> ()
    | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) ->
      Alcotest.failf "Ready confirmation child process failed: %s" mode
  in
  run_child "--ready-confirm-child";
  run_child "--ready-confirm-child";
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  Alcotest.(check int)
    "two boots confirmed the same Ready generation"
    2
    (List.length (ready_confirmation_events ledger_path));
  run_child "--ready-defer-confirm-settle-child";
  let events = ready_confirmation_events ledger_path in
  let open Yojson.Safe.Util in
  (match events with
   | [ first; second; third ] ->
     let boot_ids =
       List.map
         (fun event -> event |> member "runtime_instance_id" |> to_string)
         events
     in
     Alcotest.(check int)
       "each real process boot has a distinct identity"
       3
       (List.sort_uniq String.compare boot_ids |> List.length);
     Alcotest.(check bool)
       "first two observations keep the deferred generation"
       true
       (first |> member "generation" = (second |> member "generation"));
     Alcotest.(check bool)
       "deferral advances the Ready generation"
       false
       (second |> member "generation" = (third |> member "generation"))
   | _ -> Alcotest.fail "three boots did not leave three confirmations")
;;

let test_restart_returns_every_running_root_to_ready () =
  with_temp_base "board-attention-partition-restart-ready" @@ fun base_path ->
  let unbound_candidate = candidate ~id:"candidate-unbound" ~recorded_at:1.0 () in
  let bound_candidate = candidate ~id:"candidate-bound" ~recorded_at:2.0 () in
  ignore
    (roots ~base_path [ bound_candidate; unbound_candidate ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let unbound = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let bound_claim = claim ~base_path ~worker_epoch:owner ~now:11.0 in
  let bound_proof = provenance ~slot_id:"bound-slot" ~call_id:"bound-call" () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:bound_claim
      (P.Http_visit bound_proof)
    |> ok "bind restart fixture"
    |> fsynced "bind restart fixture"
  in
  Alcotest.(check int)
    "every prior Running root is released"
    2
    (ok
       "process-start recovery"
       (P.recover_for_process_start ~now:20.0 ~base_path ~keeper_name:"alpha"));
  let recovered = ok "load recovered partitions" (P.load ~base_path ~keeper_name:"alpha") in
  let ready_after (running : P.t) =
    List.exists
      (fun (partition : P.t) ->
         String.equal partition.partition_id running.partition_id
         && P.Generation.is_direct_successor
              ~previous:running.generation
              partition.generation
         &&
         match partition.state with
         | P.Ready -> true
         | P.Running _ | P.Completed _ | P.Failed _ | P.Settled _
         | P.Blocked _ -> false)
      recovered
  in
  Alcotest.(check bool) "the Unbound claim is Ready again" true (ready_after unbound);
  Alcotest.(check bool) "the cut Bound run is Ready again" true (ready_after bound);
  let first = claim ~base_path ~worker_epoch:owner ~now:22.0 in
  let second = claim ~base_path ~worker_epoch:owner ~now:23.0 in
  Alcotest.(check (list string))
    "both released roots can be claimed again, oldest first"
    [ unbound_candidate.candidate_id; bound_candidate.candidate_id ]
    [ first.candidate_id; second.candidate_id ]
;;

let test_provider_neutral_blocked_reason_codec () =
  let reasons : (string * P.blocked_reason) list =
    [ "membership", P.Candidate_membership_conflict "candidate ledger lacks the member"
    ; "invariant", P.Durable_partition_invariant "walk record disagrees"
    ; "replay", P.Exact_flow_replayed None
    ; "replay-bound", P.Exact_flow_replayed (Some (P.Bound (P.Http_visit (provenance ()))))
    ; "replay-cli", P.Exact_flow_replayed (Some (P.Bound (cli_visit ())))
    ; ( "bookkeeping"
      , P.Exact_flow_bookkeeping_failed
          { detail = "receipt not durable"; progress = None } )
    ; ( "completion"
      , P.Exact_completion_failed
          { detail = "completion write failed"; progress = Some (P.Bound (P.Http_visit (provenance ()))) } )
    ; ( "worker"
      , P.Unexpected_worker_failure
          { detail = "worker terminated unexpectedly"; progress = None } )
    ; ( "quarantined-advancing-to-cli"
      , P.Exact_execution_quarantined
          (P.Advancing
             { last_bound = Some (P.Http_visit (provenance ()))
             ; next = P.Cli_slot { runtime_id = "cli-runtime-1" }
             }) )
    ; ( "quarantined-advancing-unbound"
      , P.Exact_execution_quarantined
          (P.Advancing { last_bound = None; next = P.Http_slot { slot_id = "slot-2" } }) )
    ]
  in
  List.iteri
    (fun index (label, reason) ->
       with_temp_base ("board-attention-partition-blocked-" ^ label) @@ fun base_path ->
       let pending =
         candidate
           ~id:(Printf.sprintf "candidate-blocked-%d" index)
           ~recorded_at:(float_of_int (index + 1))
           ()
       in
       ignore (roots ~base_path [ pending ] : P.t list);
       let owner = P.Worker_epoch.generate () in
       let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
       let blocked =
         ok
           ("block " ^ label)
           (P.block ~now:11.0 ~worker_epoch:owner ~base_path ~partition:claimed reason)
         |> fsynced ("block " ^ label)
       in
       (match blocked.state with
        | P.Blocked { reason = durable; _ } ->
          Alcotest.(check bool) (label ^ " reason persisted exactly") true (durable = reason)
        | _ -> Alcotest.failf "%s reason did not produce Blocked" label);
       Alcotest.(check bool)
         (label ^ " current-schema roundtrip")
         true
         (ok (label ^ " decode") (P.of_yojson (P.to_yojson blocked)) = blocked);
       Alcotest.(check int)
         (label ^ " is released by a restart")
         1
         (ok
            (label ^ " restart")
            (P.recover_for_process_start ~now:12.0 ~base_path ~keeper_name:"alpha")))
    reasons;
  with_temp_base "board-attention-partition-blocked-invalid" @@ fun base_path ->
  let pending = candidate ~id:"candidate-empty-reason" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  expect_error
    "empty provider-neutral detail"
    (P.block
       ~now:11.0
       ~worker_epoch:owner
       ~base_path
       ~partition:claimed
       (P.Durable_partition_invariant ""));
  match ok "load after rejected reason" (P.load ~base_path ~keeper_name:"alpha") with
  | [ { P.state = P.Running { progress = P.Unbound; _ }; _ } ] -> ()
  | _ -> Alcotest.fail "invalid blocked reason mutated the partition"
;;

let replace_field key value = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (existing, current) ->
            if String.equal existing key then existing, value else existing, current)
         fields)
  | _ -> Alcotest.fail "partition row was not an object"
;;

let test_strict_current_schema_rejects_old_json () =
  with_temp_base "board-attention-partition-codec" @@ fun base_path ->
  let created =
    match roots ~base_path [ candidate ~id:"candidate-codec" ~recorded_at:1.0 () ] with
    | [ partition ] -> partition
    | _ -> Alcotest.fail "expected one partition"
  in
  let encoded = P.to_yojson created in
  Alcotest.(check bool)
    "strict codec roundtrip"
    true
    (ok "decode" (P.of_yojson encoded) = created);
  expect_error
    "immediate prior schema v7 is rejected without migration"
    (P.of_yojson (replace_field "schema_version" (`Int 7) encoded));
  expect_error
    "schema v6 is rejected without migration"
    (P.of_yojson (replace_field "schema_version" (`Int 6) encoded));
  expect_error
    "schema v5 is rejected without migration"
    (P.of_yojson (replace_field "schema_version" (`Int 5) encoded));
  expect_error
    "old schema is rejected without migration"
    (P.of_yojson (replace_field "schema_version" (`Int 4) encoded));
  let old_running =
    `Assoc
      [ "kind", `String "running"
      ; "worker_epoch", `String (P.Worker_epoch.generate () |> P.Worker_epoch.to_string)
      ; "started_at", `Float 2.0
      ]
  in
  expect_error
    "old Running shape is rejected"
    (P.of_yojson (replace_field "state" old_running encoded));
  let schema_7_bound =
    `Assoc
      [ "kind", `String "running"
      ; "worker_epoch", `String (P.Worker_epoch.generate () |> P.Worker_epoch.to_string)
      ; "started_at", `Float 2.0
      ; ( "progress"
        , `Assoc
            [ "kind", `String "bound"
            ; ( "provenance"
              , `Assoc
                  [ "slot_id", `String "slot-1"
                  ; "call_id", `String "call-1"
                  ; "plan_fingerprint", `String "plan-1"
                  ; "request_body_sha256", `String "body-1"
                  ] )
            ] )
      ]
  in
  expect_error
    "schema 7 Bound progress without a visit is rejected"
    (P.of_yojson (replace_field "state" schema_7_bound encoded));
  let retired_blocked =
    `Assoc
      [ "kind", `String "blocked"
      ; "reason", `Assoc [ "kind", `String "judgment_blocked" ]
      ; "blocked_at", `Float 3.0
      ]
  in
  expect_error
    "retired judgment failure JSON is rejected"
    (P.of_yojson (replace_field "state" retired_blocked encoded));
  (* States and reasons the v8 ledger no longer writes are not read either. *)
  List.iter
    (fun (label, state) ->
       expect_error label (P.of_yojson (replace_field "state" state encoded)))
    [ ( "a lane-exhausted Blocked reason is rejected"
      , `Assoc
          [ "kind", `String "blocked"
          ; ( "reason"
            , `Assoc
                [ "kind", `String "exact_lane_exhausted"
                ; "detail", `String "lane"
                ; "progress", `Null
                ] )
          ; "blocked_at", `Float 3.0
          ] )
    ; ( "a restored quarantine Blocked reason is rejected"
      , `Assoc
          [ "kind", `String "blocked"
          ; ( "reason"
            , `Assoc
                [ "kind", `String "restored_candidate_quarantine"
                ; "failure_category", `String "exact_lane_exhausted"
                ; "attempt_provenance", `Null
                ] )
          ; "blocked_at", `Float 3.0
          ] )
    ; ( "an Abandoned state is rejected"
      , `Assoc [ "kind", `String "abandoned"; "abandoned_at", `Float 3.0 ] )
    ];
  let malformed = replace_field "partition_id" (`String "forged-root") encoded in
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  ok
    "inject malformed durable row"
    (Fs_compat.save_file_atomic ledger_path (Yojson.Safe.to_string malformed ^ "\n"));
  expect_error "forged deterministic root identity" (P.load ~base_path ~keeper_name:"alpha")
;;

let inject_torn_tail ledger_path =
  let output = open_out_gen [ Open_wronly; Open_append; Open_binary ] 0o600 ledger_path in
  output_string output "{\"schema_version\":8,\"partition_id\":\"torn-partial";
  close_out output
;;

let test_torn_tail_recovery_preserves_current_hard_cut () =
  with_temp_base "board-attention-partition-torn-tail" @@ fun base_path ->
  let pending = candidate ~id:"candidate-torn" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  let durable = Fs_compat.load_file ledger_path in
  inject_torn_tail ledger_path;
  expect_error
    "torn tail still hard-fails general reads"
    (P.load ~base_path ~keeper_name:"alpha");
  Alcotest.(check int)
    "torn tail without Running recovers nothing"
    0
    (ok
       "torn-tail process-start recovery"
       (P.recover_for_process_start ~now:10.0 ~base_path ~keeper_name:"alpha"));
  Alcotest.(check string)
    "torn tail truncated to last complete row"
    durable
    (Fs_compat.load_file ledger_path);
  let owner = P.Worker_epoch.generate () in
  ignore (claim ~base_path ~worker_epoch:owner ~now:11.0 : P.t);
  inject_torn_tail ledger_path;
  Alcotest.(check int)
    "only Unbound Running is released"
    1
    (ok
       "torn Unbound recovery"
       (P.recover_for_process_start ~now:12.0 ~base_path ~keeper_name:"alpha"));
  match ok "load after torn recovery" (P.load ~base_path ~keeper_name:"alpha") with
  | [ { P.state = P.Ready; candidate_id; _ } ] ->
    Alcotest.(check string) "candidate remains recoverable" pending.candidate_id candidate_id
  | _ -> Alcotest.fail "torn-tail recovery lost the current partition"
;;

let test_invalid_or_mismatched_provenance_never_rewrites () =
  with_temp_base "board-attention-partition-invalid" @@ fun base_path ->
  expect_error
    "non-finite candidate time"
    (P.ensure_roots
       ~base_path
       ~keeper_name:"alpha"
       [ candidate ~id:"candidate-invalid" ~recorded_at:Float.nan () ]);
  let valid = candidate ~id:"candidate-valid" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ valid ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  expect_error
    "empty opaque provenance"
    (P.bind_visit
       ~worker_epoch:owner
       ~base_path
       ~partition:claimed
       (P.Http_visit (provenance ~plan_fingerprint:"" ())));
  let proof = provenance () in
  let bound =
    P.bind_visit
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      (P.Http_visit proof)
    |> ok "bind valid proof"
    |> fsynced "bind valid proof"
  in
  let invalid_item : P.completed_item =
    { candidate_id = valid.candidate_id
    ; judgment = judgment ~judged_at:Float.infinity proof
    }
  in
  expect_error
    "non-finite judgment time"
    (P.complete ~now:3.0 ~worker_epoch:owner ~base_path ~partition:bound ~item:invalid_item);
  expect_error
    "mismatched judgment provenance"
    (P.complete
       ~now:3.0
       ~worker_epoch:owner
       ~base_path
       ~partition:bound
       ~item:
         { candidate_id = valid.candidate_id
         ; judgment = judgment (provenance ~request_body_sha256:"other-body" ())
         });
  match ok "load Bound after rejected completion" (P.load ~base_path ~keeper_name:"alpha") with
  | [ { P.state = P.Running { progress = P.Bound (P.Http_visit durable); _ }; _ } ] ->
    Alcotest.(check bool) "durable binding remains intact" true (durable = proof)
  | _ -> Alcotest.fail "rejected completion mutated the durable binding"
;;

let test_purge_invalidates_cached_partitions_and_retains_lock () =
  with_temp_base "board-attention-partition-purge" @@ fun base_path ->
  let pending = candidate ~id:"candidate-partition-purge" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  let lock_path = Fs_compat.private_jsonl_lock_path path in
  (match P.purge ~base_path ~keeper_name:"alpha" with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "partition purge failed: %s" detail);
  Alcotest.(check bool) "partition data is gone" false (Sys.file_exists path);
  Alcotest.(check bool) "partition stable lock remains" true (Sys.file_exists lock_path);
  Alcotest.(check (list string))
    "partition cache is empty after purge"
    []
    (List.map (fun (partition : P.t) -> partition.partition_id)
       (ok "load after partition purge" (P.load ~base_path ~keeper_name:"alpha")))
;;

let test_current_root_restore_rejects_a_purged_candidate () =
  with_temp_base "board-attention-partition-current-roots" @@ fun base_path ->
  let pending = candidate ~id:"candidate-current-roots" ~recorded_at:1.0 () in
  ignore (A.record ~base_path pending);
  (match A.purge ~base_path ~keeper_name:"alpha" with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "candidate purge failed: %s" detail);
  (match P.ensure_current_roots ~base_path ~keeper_name:"alpha" [ pending ] with
   | Ok P.Candidates_changed -> ()
   | Ok (P.Roots_ensured count) ->
     Alcotest.failf "stale root restoration appended %d roots" count
   | Error detail -> Alcotest.failf "stale root restoration failed: %s" detail);
  Alcotest.(check (list string))
    "rejected restoration writes no partition"
    []
    (List.map (fun (partition : P.t) -> partition.partition_id)
       (ok "load after rejected restoration" (P.load ~base_path ~keeper_name:"alpha")))
;;

(* RFC exact-lane-walks-one-slot-list 8: an HTTP slot rejected before
   dispatch, an HTTP slot that fails after dispatch, a CLI slot that fails,
   then the next HTTP slot binds and answers. *)
let test_walk_moves_between_http_and_cli_slots () =
  with_temp_base "board-attention-partition-walk-chain" @@ fun base_path ->
  let pending = candidate ~id:"candidate-walk-chain" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let step label result = result |> ok label |> fsynced label in
  let http_b = provenance ~slot_id:"slot-b" ~call_id:"call-b" () in
  let cli_c = cli_visit ~runtime_id:"cli-c" () in
  let http_d = provenance ~slot_id:"slot-d" ~call_id:"call-d" () in
  let rejected_a =
    step
      "HTTP slot a rejected before dispatch"
      (P.record_advance
         ~worker_epoch:owner
         ~base_path
         ~partition:claimed
         ~left:(http_slot "slot-a")
         ~next:(http_slot "slot-b"))
  in
  let bound_b =
    step "bind HTTP slot b" (P.bind_visit ~worker_epoch:owner ~base_path ~partition:rejected_a (P.Http_visit http_b))
  in
  let failed_b =
    step
      "HTTP slot b failed after dispatch"
      (P.record_advance
         ~worker_epoch:owner
         ~base_path
         ~partition:bound_b
         ~left:(http_slot "slot-b")
         ~next:(cli_slot "cli-c"))
  in
  let bound_c = step "bind CLI slot c" (P.bind_visit ~worker_epoch:owner ~base_path ~partition:failed_b cli_c) in
  let failed_c =
    step
      "CLI slot c failed"
      (P.record_advance
         ~worker_epoch:owner
         ~base_path
         ~partition:bound_c
         ~left:(cli_slot "cli-c")
         ~next:(http_slot "slot-d"))
  in
  (match failed_c.state with
   | P.Running { progress = P.Advancing { last_bound; next }; _ } ->
     Alcotest.(check bool)
       "the move keeps the CLI visit and names the next HTTP slot"
       true
       (last_bound = Some cli_c && next = http_slot "slot-d")
   | _ -> Alcotest.fail "the CLI failure did not record a move");
  let bound_d =
    step "bind HTTP slot d" (P.bind_visit ~worker_epoch:owner ~base_path ~partition:failed_c (P.Http_visit http_d))
  in
  let completed =
    step
      "HTTP slot d answers"
      (P.complete
         ~now:11.0
         ~worker_epoch:owner
         ~base_path
         ~partition:bound_d
         ~item:{ candidate_id = pending.candidate_id; judgment = judgment http_d })
  in
  (match completed.state with
   | P.Completed { item; _ } ->
     Alcotest.(check string) "slot d answered" "slot-d" item.judgment.slot_id
   | _ -> Alcotest.fail "the walk did not complete");
  let history =
    ledger_lines (P.ledger_path ~base_path ~keeper_name:"alpha")
    |> List.filter_map (fun line ->
      match P.of_yojson (Yojson.Safe.from_string line) with
      | Ok { P.state = P.Running { progress; _ }; _ } -> Some progress
      | Ok _ -> None
      | Error detail -> Alcotest.failf "history decode failed: %s" detail)
  in
  Alcotest.(check bool)
    "the ledger holds each step of the walk in order"
    true
    (history
     = [ P.Unbound
       ; P.Advancing { last_bound = None; next = http_slot "slot-b" }
       ; P.Bound (P.Http_visit http_b)
       ; P.Advancing { last_bound = Some (P.Http_visit http_b); next = cli_slot "cli-c" }
       ; P.Bound cli_c
       ; P.Advancing { last_bound = Some cli_c; next = http_slot "slot-d" }
       ; P.Bound (P.Http_visit http_d)
       ])
;;

(* RFC exact-lane-walks-one-slot-list 3.8: every pair of progress shapes is
   replayed from a two-row ledger, the way a process start reads one, and
   compared with the table written here. The shapes are rows the public
   transitions wrote, so the table reads the stored form. *)
let test_progress_transition_table_names_every_pair () =
  with_temp_base "board-attention-partition-progress-table" @@ fun base_path ->
  let candidates =
    List.map
      (fun index ->
         candidate
           ~id:(Printf.sprintf "candidate-progress-table-%d" index)
           ~recorded_at:(float_of_int index)
           ())
      [ 1; 2; 3 ]
  in
  ignore (roots ~base_path candidates : P.t list);
  let owner = P.Worker_epoch.generate () in
  let step label result = result |> ok label |> fsynced label in
  let state_json (partition : P.t) =
    match P.to_yojson partition with
    | `Assoc fields -> List.assoc "state" fields
    | _ -> Alcotest.fail "partition row was not an object"
  in
  let http_a = provenance ~slot_id:"slot-a" ~call_id:"call-a" () in
  let http_b = provenance ~slot_id:"slot-b" ~call_id:"call-b" () in
  let cli_c = cli_visit ~runtime_id:"cli-c" () in
  let bind partition visit = step "bind" (P.bind_visit ~worker_epoch:owner ~base_path ~partition visit) in
  let advance partition ~left ~next =
    step "advance" (P.record_advance ~worker_epoch:owner ~base_path ~partition ~left ~next)
  in
  let first = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let bound_a = bind first (P.Http_visit http_a) in
  let a_to_c = advance bound_a ~left:(http_slot "slot-a") ~next:(cli_slot "cli-c") in
  let bound_c = bind a_to_c cli_c in
  let c_to_b = advance bound_c ~left:(cli_slot "cli-c") ~next:(http_slot "slot-b") in
  let bound_b = bind c_to_b (P.Http_visit http_b) in
  let second = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let none_to_b = advance second ~left:(http_slot "slot-a") ~next:(http_slot "slot-b") in
  let third = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let a_to_b = advance (bind third (P.Http_visit http_a)) ~left:(http_slot "slot-a") ~next:(http_slot "slot-b") in
  let shapes =
    [ "unbound", first
    ; "bound http a", bound_a
    ; "bound cli c", bound_c
    ; "bound http b", bound_b
    ; "advancing none to http b", none_to_b
    ; "advancing http a to cli c", a_to_c
    ; "advancing http a to http b", a_to_b
    ; "advancing cli c to http b", c_to_b
    ]
  in
  (* Every legal pair and the path that writes it; every other pair is
     refused. *)
  let legal =
    [ "unbound", "bound http a" (* bind of the first slot, HTTP *)
    ; "unbound", "bound cli c" (* bind of the first slot, CLI *)
    ; "unbound", "bound http b" (* bind of the first slot, HTTP *)
    ; "unbound", "advancing none to http b" (* the first slot failed before a call *)
    ; "bound http a", "advancing http a to cli c" (* HTTP failed, the next slot is CLI *)
    ; "bound http a", "advancing http a to http b" (* HTTP failed, the next slot is HTTP *)
    ; "bound cli c", "advancing cli c to http b" (* CLI failed, the next slot is HTTP *)
    ; "advancing none to http b", "bound http b" (* bind of the named HTTP slot *)
    ; "advancing http a to cli c", "bound cli c" (* bind of the named CLI slot *)
    ; "advancing http a to cli c", "advancing http a to http b" (* the named slot failed before a call *)
    ; "advancing http a to http b", "bound http b" (* bind of the named HTTP slot *)
    ; "advancing http a to http b", "advancing http a to cli c" (* the named slot failed before a call *)
    ; "advancing cli c to http b", "bound http b" (* bind of the named HTTP slot *)
    ]
  in
  let base =
    match P.to_yojson first with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "partition row was not an object"
  in
  let generation = first.generation in
  let next_generation = ok "next generation" (P.Generation.next generation) in
  let row state generation =
    `Assoc
      (List.map
         (fun (key, value) ->
            match key with
            | "state" -> key, state
            | "generation" -> key, P.Generation.to_yojson generation
            | _ -> key, value)
         base)
    |> Yojson.Safe.to_string
  in
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  List.iter
    (fun (previous_label, previous) ->
       List.iter
         (fun (next_label, next) ->
            let contents =
              row (state_json previous) generation
              ^ "\n"
              ^ row (state_json next) next_generation
              ^ "\n"
            in
            let expected =
              List.exists
                (fun (from, into) ->
                   String.equal from previous_label && String.equal into next_label)
                legal
            in
            let observed =
              match P.validate_serialized ~base_path ~ledger_path contents with
              | Ok () -> true
              | Error (_ : string) -> false
            in
            Alcotest.(check bool) (previous_label ^ " -> " ^ next_label) expected observed)
         shapes)
    shapes
;;

(* Every pair of partition states, with the path that writes each legal one.
   [Failed] leaves only for [Settled], once its failure is delivered: a
   failed walk is never walked again. [Blocked] leaves only for [Ready], when
   the Keeper's worker starts. [Settled] has no exit. *)
let test_state_transition_table_names_every_pair () =
  with_temp_base "board-attention-partition-state-table" @@ fun base_path ->
  let candidates =
    List.map
      (fun index ->
         candidate
           ~id:(Printf.sprintf "candidate-state-table-%d" index)
           ~recorded_at:(float_of_int index)
           ())
      [ 1; 2; 3; 4; 5; 6 ]
  in
  let ready =
    match roots ~base_path candidates with
    | ready :: _ -> ready
    | [] -> Alcotest.fail "expected Ready roots"
  in
  let owner = P.Worker_epoch.generate () in
  let step label result = result |> ok label |> fsynced label in
  let state_json (partition : P.t) =
    match P.to_yojson partition with
    | `Assoc fields -> List.assoc "state" fields
    | _ -> Alcotest.fail "partition row was not an object"
  in
  let http_a = provenance ~slot_id:"slot-a" ~call_id:"call-a" () in
  let first = claim ~base_path ~worker_epoch:owner ~now:10.0 in
  let bound_a =
    step "bind a" (P.bind_visit ~worker_epoch:owner ~base_path ~partition:first (P.Http_visit http_a))
  in
  let completed =
    step
      "complete a"
      (P.complete
         ~now:11.0
         ~worker_epoch:owner
         ~base_path
         ~partition:bound_a
         ~item:{ candidate_id = first.candidate_id; judgment = judgment http_a })
  in
  let settled = ok "settle a" (P.settle ~now:12.0 ~base_path ~partition:completed) in
  let second = claim ~base_path ~worker_epoch:owner ~now:13.0 in
  let failed_a =
    step
      "fail after a"
      (P.fail
         ~now:14.0
         ~worker_epoch:owner
         ~base_path
         ~partition:
           (step
              "bind a again"
              (P.bind_visit ~worker_epoch:owner ~base_path ~partition:second (P.Http_visit http_a))))
  in
  let third = claim ~base_path ~worker_epoch:owner ~now:15.0 in
  let failed_none = step "fail unbound" (P.fail ~now:16.0 ~worker_epoch:owner ~base_path ~partition:third) in
  let fourth = claim ~base_path ~worker_epoch:owner ~now:17.0 in
  let blocked =
    step
      "block"
      (P.block
         ~now:18.0
         ~worker_epoch:owner
         ~base_path
         ~partition:fourth
         (P.Durable_partition_invariant "walk record disagrees"))
  in
  let fifth = claim ~base_path ~worker_epoch:owner ~now:19.0 in
  let advancing =
    step
      "advance before a call"
      (P.record_advance
         ~worker_epoch:owner
         ~base_path
         ~partition:fifth
         ~left:(http_slot "slot-c")
         ~next:(http_slot "slot-b"))
  in
  let shapes =
    [ "ready", ready
    ; "running unbound", first
    ; "running bound http a", bound_a
    ; "running advancing none to http b", advancing
    ; "completed http a", completed
    ; "failed http a", failed_a
    ; "failed none", failed_none
    ; "settled", settled
    ; "blocked", blocked
    ]
  in
  let legal =
    [ "ready", "running unbound" (* claim_ready_exact *)
    ; "running unbound", "ready" (* process-start recovery or defer *)
    ; "running bound http a", "ready" (* process-start recovery or defer *)
    ; "running advancing none to http b", "ready" (* process-start recovery or defer *)
    ; "running unbound", "running bound http a" (* bind_visit *)
    ; "running unbound", "running advancing none to http b" (* record_advance before a call *)
    ; "running unbound", "completed http a" (* complete_existing_judgment *)
    ; "running bound http a", "completed http a" (* complete of the bound attempt *)
    ; "running bound http a", "failed http a" (* fail after the bound slot *)
    ; "running unbound", "failed none" (* fail before any call *)
    ; "running advancing none to http b", "failed none" (* fail before any call *)
    ; "running unbound", "blocked" (* block *)
    ; "running bound http a", "blocked" (* block *)
    ; "running advancing none to http b", "blocked" (* block *)
    ; "completed http a", "settled" (* settle *)
    ; "failed http a", "settled" (* settle_failed *)
    ; "failed none", "settled" (* settle_failed *)
    ; "blocked", "ready" (* process-start recovery, which rewrites the ledger; nothing appends it *)
    ]
  in
  let base =
    match P.to_yojson first with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "partition row was not an object"
  in
  let generation = first.generation in
  let next_generation = ok "next generation" (P.Generation.next generation) in
  let row state generation =
    `Assoc
      (List.map
         (fun (key, value) ->
            match key with
            | "state" -> key, state
            | "generation" -> key, P.Generation.to_yojson generation
            | _ -> key, value)
         base)
    |> Yojson.Safe.to_string
  in
  let ledger_path = P.ledger_path ~base_path ~keeper_name:"alpha" in
  List.iter
    (fun (previous_label, previous) ->
       List.iter
         (fun (next_label, next) ->
            let contents =
              row (state_json previous) generation
              ^ "\n"
              ^ row (state_json next) next_generation
              ^ "\n"
            in
            let expected =
              List.exists
                (fun (from, into) ->
                   String.equal from previous_label && String.equal into next_label)
                legal
            in
            let observed =
              match P.validate_serialized ~base_path ~ledger_path contents with
              | Ok () -> true
              | Error (_ : string) -> false
            in
            Alcotest.(check bool) (previous_label ^ " -> " ^ next_label) expected observed)
         shapes)
    shapes
;;

(* A failed walk names the last slot it called and keeps its candidate: the
   root is not walked again, a replay of the same Board event makes no second
   root, and it settles only against the candidate that consumed exactly its
   failure. *)
let test_a_failed_root_names_its_last_visit_and_holds_its_candidate () =
  with_temp_base "board-attention-partition-failed-root" @@ fun base_path ->
  let pending = candidate ~id:"candidate-failed-root" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  let cli = cli_visit () in
  let failed =
    P.bind_visit ~worker_epoch:owner ~base_path ~partition:claimed cli
    |> ok "bind the CLI slot"
    |> fsynced "bind the CLI slot"
    |> fun partition ->
    P.record_advance
      ~worker_epoch:owner
      ~base_path
      ~partition
      ~left:(cli_slot "cli-runtime-1")
      ~next:(http_slot "slot-after-cli")
    |> ok "move past the CLI slot"
    |> fsynced "move past the CLI slot"
    |> fun partition ->
    P.fail ~now:3.0 ~worker_epoch:owner ~base_path ~partition
    |> ok "fail the walk"
    |> fsynced "fail the walk"
  in
  (match failed.state with
   | P.Failed { last_visit = Some visit; failed_at } ->
     Alcotest.(check bool) "the failure names the last bound visit" true (visit = cli);
     Alcotest.(check (float 0.0)) "the failure time is recorded" 3.0 failed_at
   | P.Failed { last_visit = None; _ } ->
     Alcotest.fail "the failure lost the visit the walk bound"
   | P.Ready | P.Running _ | P.Completed _ | P.Settled _ | P.Blocked _ ->
     Alcotest.fail "fail did not produce Failed");
  Alcotest.(check bool)
    "the Failed row survives the codec"
    true
    (ok "decode Failed" (P.of_yojson (P.to_yojson failed)) = failed);
  expect_error "a Failed root does not settle" (P.settle ~now:4.0 ~base_path ~partition:failed);
  Alcotest.(check int)
    "a pending replay makes no second root behind a Failed one"
    0
    (ok
       "ensure roots behind Failed"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ { pending with recorded_at = 9.0 } ]));
  let failure : A.judgment_failure =
    { last_visit = Some cli
    ; partition_id = failed.partition_id
    ; partition_generation = failed.generation
    ; failed_at = 3.0
    }
  in
  Alcotest.(check int)
    "a failed candidate gets no root"
    0
    (ok
       "ensure roots for a failed candidate"
       (P.ensure_roots
          ~base_path
          ~keeper_name:"alpha"
          [ candidate ~id:"candidate-failed-elsewhere" ~recorded_at:5.0 ()
            |> fun row ->
            { row with
              status = A.Judgment_failed { failure; last_delivery_failure = None }
            }
          ]));
  ignore
    (ok
       "restart over a Failed root"
       (P.recover_for_process_start ~now:6.0 ~base_path ~keeper_name:"alpha")
     : int);
  (match ok "load after restart" (P.load ~base_path ~keeper_name:"alpha") with
   | [ only ] when only = failed -> ()
   | _ -> Alcotest.fail "a restart or a replay moved the Failed root");
  let consumed failure =
    { pending with
      status =
        A.Consumed
          { resolution =
              A.Failed_and_delivered
                { failure; delivery = A.Failure_enqueued_to_keeper_lane }
          ; consumed_at = 7.0
          }
    }
  in
  expect_error
    "a candidate that only recorded the failure does not settle the root"
    (P.settle_failed
       ~now:8.0
       ~base_path
       ~partition:failed
       { pending with
         status = A.Judgment_failed { failure; last_delivery_failure = None }
       });
  expect_error
    "another root's failure does not settle this root"
    (P.settle_failed
       ~now:8.0
       ~base_path
       ~partition:failed
       (consumed { failure with partition_id = "ba-root-another" }));
  expect_error
    "a failure of another generation does not settle this root"
    (P.settle_failed
       ~now:8.0
       ~base_path
       ~partition:failed
       (consumed
          { failure with
            partition_generation = ok "next generation" (P.Generation.next failed.generation)
          }));
  let settled =
    ok "settle the delivered failure"
      (P.settle_failed ~now:8.0 ~base_path ~partition:failed (consumed failure))
  in
  (match settled.state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "settle_failed did not settle the Failed root");
  Alcotest.(check bool)
    "settling again changes nothing"
    true
    (ok "settle again" (P.settle_failed ~now:9.0 ~base_path ~partition:failed (consumed failure))
     = settled)
;;

(* masc's own record failure stops the root until the Keeper's worker next
   starts: no settle and no new root for its pending candidate before that.
   The start returns the same root to [Ready] and it can be claimed again. *)
let test_a_blocked_root_holds_its_candidate_until_a_restart () =
  with_temp_base "board-attention-partition-blocked-root" @@ fun base_path ->
  let pending = candidate ~id:"candidate-blocked-root" ~recorded_at:1.0 () in
  ignore (roots ~base_path [ pending ] : P.t list);
  let owner = P.Worker_epoch.generate () in
  let claimed = claim ~base_path ~worker_epoch:owner ~now:2.0 in
  let reason = P.Candidate_membership_conflict "candidate ledger lacks partition member" in
  let blocked =
    P.block
      ~now:3.0
      ~worker_epoch:owner
      ~base_path
      ~partition:claimed
      reason
    |> ok "block the root"
    |> fsynced "block the root"
  in
  expect_error "a Blocked root does not settle" (P.settle ~now:4.0 ~base_path ~partition:blocked);
  Alcotest.(check int)
    "a pending replay makes no second root behind a Blocked one"
    0
    (ok
       "ensure roots behind Blocked"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ { pending with recorded_at = 9.0 } ]));
  (match ok "load before the restart" (P.load ~base_path ~keeper_name:"alpha") with
   | [ only ] when only = blocked -> ()
   | _ -> Alcotest.fail "a settle or a replay moved the Blocked root");
  let since_seq = (Log.Ring.bounds ()).total - 1 in
  Alcotest.(check int)
    "a restart releases the Blocked root"
    1
    (ok
       "restart over a Blocked root"
       (P.recover_for_process_start ~now:5.0 ~base_path ~keeper_name:"alpha"));
  (match ok "load after restart" (P.load ~base_path ~keeper_name:"alpha") with
   | [ { partition_id; generation; state = P.Ready; _ } ] ->
     Alcotest.(check string) "the root is the same one" blocked.partition_id partition_id;
     Alcotest.(check bool)
       "at the next generation"
       true
       (P.Generation.is_direct_successor ~previous:blocked.generation generation)
   | _ -> Alcotest.fail "a restart did not return the Blocked root to Ready");
  Alcotest.(check (list string))
    "one log line keeps the reason and time the ledger dropped"
    [ Printf.sprintf
        "board_attention_partition_released keeper=alpha candidate=%s partition=%s blocked_at=3.000 reason=%s"
        blocked.candidate_id
        blocked.partition_id
        (Yojson.Safe.to_string (P.blocked_reason_to_yojson reason))
    ]
    (List.filter_map
       (fun (entry : Log.Ring.entry) ->
          if String.starts_with ~prefix:"board_attention_partition_released" entry.message
          then Some entry.message
          else None)
       (Log.Ring.recent ~module_filter:"Keeper" ~since_seq ()));
  let again = claim ~base_path ~worker_epoch:(P.Worker_epoch.generate ()) ~now:6.0 in
  Alcotest.(check string)
    "the released root is claimed for the same candidate"
    blocked.candidate_id
    again.candidate_id
;;

let test_actual_partition_write_metadata_follows_the_original_append () =
  with_temp_base "board_partition_source" (fun base_path ->
    let module Change = Masc.Keeper_board_attention_change in
    let changes = ref [] in
    let unsubscribe = Change.subscribe (fun change -> changes := change :: !changes) in
    let unsubscribe_failure = Change.subscribe (fun _ -> raise Exit) in
    Fun.protect ~finally:(fun () -> unsubscribe_failure (); unsubscribe ()) (fun () ->
      let row = recorded_candidate ~id:"partition-source-parent" ~recorded_at:1.0 () in
      Alcotest.(check int) "the original append still creates its root" 1
        (ok "create actual root" (P.ensure_roots ~base_path ~keeper_name:"alpha" [row]));
      (match !changes with
       | [change] ->
           Alcotest.(check string) "the original Keeper owns the source" "alpha" change.keeper_name;
           Alcotest.(check string) "source root is captured before the write"
             (Fs_compat.realpath_lenient (Common.masc_dir_from_base_path ~base_path)) change.canonical_masc_root;
           (match change.source with Partition -> () | Candidate -> Alcotest.fail "wrong ledger source")
       | [] | _ :: _ :: _ -> Alcotest.fail "actual root append did not notify once");
      Alcotest.(check int) "listener failure cannot undo the actual durable root" 1
        (List.length (ok "read actual root" (P.load ~base_path ~keeper_name:"alpha")));
      Alcotest.(check int) "idempotent root discovery appends nothing" 0
        (ok "repeat root discovery" (P.ensure_roots ~base_path ~keeper_name:"alpha" [row]));
      Alcotest.(check int) "idempotent discovery creates no false write event" 1 (List.length !changes);
      ignore (ok "purge actual root" (P.purge ~base_path ~keeper_name:"alpha"));
      Alcotest.(check int) "actual root purge notifies after its attempt" 2 (List.length !changes);
      Alcotest.(check int) "the original root is now absent" 0
        (List.length (ok "read purged root" (P.load ~base_path ~keeper_name:"alpha")))))
;;

let () =
  match Array.to_list Sys.argv with
  | [ _; "--ready-confirm-child"; base_path ] -> confirm_ready_in_child base_path
  | [ _; "--ready-defer-confirm-settle-child"; base_path ] ->
    defer_confirm_and_settle_in_child base_path
  | _ ->
    Alcotest.run
    "keeper_board_attention_partition"
    [ ( "durable singleton exact FSM"
      , [ Alcotest.test_case "actual partition metadata follows its durable append" `Quick
            test_actual_partition_write_metadata_follows_the_original_append
        ; Alcotest.test_case
            "roots are deterministic singleton context partitions"
            `Quick
            test_roots_are_singleton_deterministic_and_context_exact
        ; Alcotest.test_case
            "exact claim never redirects to a Ready sibling"
            `Quick
            test_exact_claim_never_claims_a_ready_sibling
        ; Alcotest.test_case
            "reconstructed candidate reuses its settled root"
            `Quick
            test_a_reconstructed_candidate_reuses_its_settled_root
        ; Alcotest.test_case
            "still-pending candidate keeps its settled root closed"
            `Quick
            test_a_still_pending_candidate_keeps_its_settled_root_closed
        ; Alcotest.test_case
            "generation advances only for state transitions"
            `Quick
            test_generation_advances_only_for_state_transition
        ; Alcotest.test_case
            "binding owns completion and settlement"
            `Quick
            test_binding_owns_completion_and_settlement
        ; Alcotest.test_case
            "CLI completion uses its bound visit"
            `Quick
            test_cli_slot_completion_uses_its_bound_visit
        ; Alcotest.test_case
            "existing judgment completion is atomic and restart safe"
            `Quick
            test_existing_judgment_completion_is_atomic_and_restart_safe
        ; Alcotest.test_case
            "advance record is atomic and exact"
            `Quick
            test_advance_record_is_atomic_and_exact
        ; Alcotest.test_case
            "a walk moves between HTTP and CLI slots"
            `Quick
            test_walk_moves_between_http_and_cli_slots
        ; Alcotest.test_case
            "the progress transition table names every pair"
            `Quick
            test_progress_transition_table_names_every_pair
        ; Alcotest.test_case
            "runtime transitions append then startup compacts"
            `Quick
            test_runtime_transitions_append_then_startup_compacts
        ; Alcotest.test_case
            "startup recovery drops settled receipts of terminal candidates"
            `Quick
            test_startup_recovery_drops_settled_receipts_of_terminal_candidates
        ; Alcotest.test_case
            "startup recovery keeps settled receipts when candidates are unreadable"
            `Quick
            test_startup_recovery_keeps_settled_receipts_when_candidates_are_unreadable
        ; Alcotest.test_case
            "drain prune drops settled receipts and keeps Running roots"
            `Quick
            test_drain_prune_drops_settled_receipts_and_keeps_running_roots
        ; Alcotest.test_case
            "drain prune keeps settled receipts when candidates are unreadable"
            `Quick
            test_drain_prune_keeps_settled_receipts_when_candidates_are_unreadable
        ; Alcotest.test_case
            "Ready confirmations survive deferral and restarts"
            `Quick
            test_ready_confirmations_survive_deferral_and_restart
        ; Alcotest.test_case
            "Ready confirmations identify distinct process boots"
            `Quick
            test_ready_confirmations_identify_distinct_process_boots
        ; Alcotest.test_case
            "restart releases only Unbound and quarantines dispatchable"
            `Quick
            test_restart_returns_every_running_root_to_ready
        ; Alcotest.test_case
            "provider-neutral blocked reasons roundtrip"
            `Quick
            test_provider_neutral_blocked_reason_codec
        ; Alcotest.test_case
            "strict current schema rejects old JSON"
            `Quick
            test_strict_current_schema_rejects_old_json
        ; Alcotest.test_case
            "torn tail recovery preserves current hard cut"
            `Quick
            test_torn_tail_recovery_preserves_current_hard_cut
        ; Alcotest.test_case
            "invalid or mismatched provenance never rewrites"
            `Quick
            test_invalid_or_mismatched_provenance_never_rewrites
        ; Alcotest.test_case
            "partition purge invalidates cache and retains stable lock"
            `Quick
            test_purge_invalidates_cached_partitions_and_retains_lock
        ; Alcotest.test_case
            "current root restoration rejects a purged candidate"
            `Quick
            test_current_root_restore_rejects_a_purged_candidate
        ; Alcotest.test_case
            "a claim that cannot read the ledger is not written"
            `Quick
            test_a_claim_that_cannot_read_the_ledger_is_not_written
        ; Alcotest.test_case
            "the state transition table names every pair"
            `Quick
            test_state_transition_table_names_every_pair
        ; Alcotest.test_case
            "a failed root names its last visit and holds its candidate"
            `Quick
            test_a_failed_root_names_its_last_visit_and_holds_its_candidate
        ; Alcotest.test_case
            "a blocked root holds its candidate until a restart"
            `Quick
            test_a_blocked_root_holds_its_candidate_until_a_restart
        ] )
    ]
;;
