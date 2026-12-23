(* RFC board-attention-failure-reaches-the-keeper D6: the operator's
   read-only view counts the three ways from the two ledgers. *)

module A = Masc.Keeper_board_attention_candidate
module P = Masc.Keeper_board_attention_partition
module S = Masc.Keeper_board_attention_status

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

(* [ensure_roots] reads a Pending candidate's Board post before it mints a
   root and skips a candidate whose post it cannot read, so the signal names a
   post the fixture published. *)
let candidate ?(keeper_name = "alpha") ?(updated_at = 42.0) ?status id : A.candidate =
  let signal : Masc.Board_dispatch.board_signal =
    { kind = Masc.Board_dispatch.Board_post_created
    ; post_id = Masc_test_deps.Board_attention_parent_fixture.post_id ("post-" ^ id)
    ; author = "external-author"
    ; title = "Board update"
    ; content = "Persisted Board evidence"
    ; hearth = Some "hearth-1"
    ; updated_at = Some updated_at
    }
  in
  { candidate_id = A.candidate_id_of_signal ~keeper_name signal
  ; keeper_name
  ; signal
  ; audience = Masc.Board.Discoverable
  ; author = A.Human_author
  ; keeper_context =
      `Assoc
        [ "lane_keeper_name", `String keeper_name
        ; "board_interests", `List [ `String "runtime" ]
        ]
  ; recorded_at = 1.0
  ; status = Option.value status ~default:(A.Pending { last_delivery_failure = None })
  }
;;

let record ~base_path candidate =
  match A.record ~base_path candidate with
  | A.Recorded candidate -> candidate
  | A.Duplicate _ -> Alcotest.fail "first record was a duplicate"
  | A.Record_error detail -> Alcotest.failf "candidate record failed: %s" detail
;;

let failure ~failed_at : A.judgment_failure =
  { last_visit = None
  ; partition_id = "ba-root-status"
  ; partition_generation = Masc.Keeper_board_attention_partition_generation.initial
  ; failed_at
  }
;;

let root_of ~base_path (candidate : A.candidate) =
  match
    List.find_opt
      (fun (partition : P.t) -> String.equal partition.candidate_id candidate.candidate_id)
      (ok "load roots" (P.load ~base_path ~keeper_name:"alpha"))
  with
  | Some partition -> partition
  | None -> Alcotest.failf "no root for %s" candidate.candidate_id
;;

(* Claim the candidate's Ready root and block it the way a record failure
   does. *)
let block_root ~base_path ~now candidate reason =
  let ready = root_of ~base_path candidate in
  let owner = P.Worker_epoch.generate () in
  let claimed =
    match
      ok
        "claim"
        (P.claim_ready_exact
           ~now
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
  match ok "block" (P.block ~now ~worker_epoch:owner ~base_path ~partition:claimed reason) with
  | { P.write_outcome = P.Fsync_completed; _ } -> ()
  | { write_outcome = P.Visible_sync_unconfirmed detail; _ } -> Alcotest.fail detail
;;

let alpha_status ~base_path =
  match S.read ~base_path ~keeper_names:[ "alpha" ] with
  | { keepers = [ status ]; errors = [] } -> status
  | { keepers; errors } ->
    Alcotest.failf
      "expected one Keeper and no error, got %d and %d"
      (List.length keepers)
      (List.length errors)
;;

let failed_pair (status : S.keeper_status) =
  Option.map (fun (failed : S.failed) -> failed.count, failed.latest_failed_at) status.failed
;;

(* Two Ready roots wait, one root is blocked on a record failure, and the
   candidate ledger holds one failure still to deliver and one delivered.
   Pruning the delivered row behind the Board cursor lowers the failure
   count with it. *)
let test_the_three_ways_match_the_two_ledgers () =
  with_temp_base "board-attention-status-ways" @@ fun base_path ->
  let waiting_first = record ~base_path (candidate "waiting-first") in
  let waiting_second = record ~base_path (candidate "waiting-second") in
  let held = record ~base_path (candidate "held") in
  ignore
    (ok
       "mint roots"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ waiting_first; waiting_second; held ])
     : int);
  block_root ~base_path ~now:4.0 held (P.Durable_partition_invariant "walk record disagrees");
  ignore
    (record
       ~base_path
       (candidate
          ~status:
            (A.Judgment_failed
               { failure = failure ~failed_at:3.0; last_delivery_failure = None })
          "failed")
     : A.candidate);
  ignore
    (record
       ~base_path
       (candidate
          ~updated_at:10.0
          ~status:
            (A.Consumed
               { resolution =
                   A.Failed_and_delivered
                     { failure = failure ~failed_at:5.0
                     ; delivery = A.Failure_enqueued_to_keeper_lane
                     }
               ; consumed_at = 6.0
               })
          "delivered")
     : A.candidate);
  let oldest_ready =
    Float.min
      (root_of ~base_path waiting_first).created_at
      (root_of ~base_path waiting_second).created_at
  in
  let status = alpha_status ~base_path in
  Alcotest.(check string) "the Keeper's name" "alpha" status.keeper_name;
  (match status.waiting with
   | Some { count = 2; oldest_created_at } ->
     Alcotest.(check (float 0.0)) "the oldest Ready root" oldest_ready oldest_created_at
   | Some _ | None -> Alcotest.fail "the two Ready roots are not waiting");
  Alcotest.(check (option (pair int (float 0.0))))
    "one failure waiting and one delivered"
    (Some (2, 5.0))
    (failed_pair status);
  (match status.held with
   | [ { reason = S.Durable_partition_invariant; count = 1; latest_blocked_at } ] ->
     Alcotest.(check (float 0.0)) "when the root was blocked" 4.0 latest_blocked_at
   | _ -> Alcotest.fail "the blocked root is not held under its reason");
  Alcotest.(check int)
    "the delivered row behind the cursor is pruned"
    1
    (ok
       "prune"
       (A.prune_consumed_behind_cursor
          ~base_path
          ~keeper_name:"alpha"
          ~open_partition_candidates:[]
          (50.0, None)));
  Alcotest.(check (option (pair int (float 0.0))))
    "the pruned row leaves the failure count"
    (Some (1, 3.0))
    (failed_pair (alpha_status ~base_path))
;;

(* A Keeper with no Board attention yet shows nothing in any section. *)
let test_an_empty_keeper_shows_no_section () =
  with_temp_base "board-attention-status-empty" @@ fun base_path ->
  match alpha_status ~base_path with
  | { keeper_name = "alpha"; waiting = None; failed = None; held = [] } -> ()
  | _ -> Alcotest.fail "an empty Keeper showed a section"
;;

(* An unreadable ledger is a read error, never a zero: the Keeper leaves
   [keepers] and the others stay. *)
let test_an_unreadable_ledger_is_an_error_not_a_zero () =
  with_temp_base "board-attention-status-unreadable" @@ fun base_path ->
  ignore (record ~base_path (candidate "readable") : A.candidate);
  let ledger = A.ledger_path ~base_path ~keeper_name:"beta" in
  (* The store refuses a directory at its private JSONL file path. *)
  Fs_compat.mkdir_p ledger;
  match S.read ~base_path ~keeper_names:[ "alpha"; "beta" ] with
  | { keepers = [ { keeper_name = "alpha"; _ } ]
    ; errors = [ { keeper_name = "beta"; ledger = S.Candidate_ledger; problem = S.Ledger_unavailable } ]
    } -> ()
  | _ -> Alcotest.fail "the unreadable ledger did not come back as beta's read error"
;;

(* The status names each reason with the partition ledger's own kind, and
   every ledger reason has a status reason. *)
let test_each_held_reason_uses_the_ledger_kind () =
  let reasons : P.blocked_reason list =
    [ P.Candidate_membership_conflict "membership"
    ; P.Durable_partition_invariant "invariant"
    ; P.Exact_flow_replayed None
    ; P.Exact_flow_bookkeeping_failed { detail = "bookkeeping"; progress = None }
    ; P.Exact_completion_failed { detail = "completion"; progress = None }
    ; P.Unexpected_worker_failure { detail = "worker"; progress = None }
    ; P.Exact_execution_quarantined P.Unbound
    ]
  in
  List.iter
    (fun reason ->
       let kind =
         Yojson.Safe.Util.(P.blocked_reason_to_yojson reason |> member "kind" |> to_string)
       in
       Alcotest.(check string)
         ("status name of " ^ kind)
         kind
         (S.held_reason_to_string (S.held_reason_of_blocked reason)))
    reasons;
  Alcotest.(check (list string))
    "every status reason comes from one ledger reason"
    (List.map S.held_reason_to_string S.all_of_held_reason)
    (List.map (fun reason -> S.held_reason_to_string (S.held_reason_of_blocked reason)) reasons)
;;

let test_the_json_carries_each_section () =
  let status : S.t =
    { keepers =
        [ { keeper_name = "alpha"
          ; waiting = Some { count = 2; oldest_created_at = 1.0 }
          ; failed = None
          ; held = [ { reason = S.Exact_completion_failed; count = 1; latest_blocked_at = 4.0 } ]
          }
        ]
    ; errors =
        [ { keeper_name = "beta"; ledger = S.Candidate_ledger; problem = S.Rows_unreadable 3 } ]
    }
  in
  Alcotest.(check string)
    "status JSON"
    ({|{"keepers":[{"keeper_name":"alpha","waiting":{"count":2,"oldest_created_at":1.0},|}
     ^ {|"failed":null,"held":[{"reason":"exact_completion_failed","count":1,"latest_blocked_at":4.0}]}],|}
     ^ {|"errors":[{"keeper_name":"beta","ledger":"candidate","problem":{"kind":"rows_unreadable","rows":3}}]}|}
    )
    (Yojson.Safe.to_string (S.to_yojson status))
;;

let () =
  Alcotest.run
    "keeper_board_attention_status"
    [ ( "status"
      , [ Alcotest.test_case
            "the three ways match the two ledgers"
            `Quick
            test_the_three_ways_match_the_two_ledgers
        ; Alcotest.test_case
            "an empty Keeper shows no section"
            `Quick
            test_an_empty_keeper_shows_no_section
        ; Alcotest.test_case
            "an unreadable ledger is an error, not a zero"
            `Quick
            test_an_unreadable_ledger_is_an_error_not_a_zero
        ; Alcotest.test_case
            "each held reason uses the ledger kind"
            `Quick
            test_each_held_reason_uses_the_ledger_kind
        ; Alcotest.test_case
            "the JSON carries each section"
            `Quick
            test_the_json_carries_each_section
        ] )
    ]
;;
