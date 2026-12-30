(** A Task rejection that names flaws, and the Task's chain of such rejections
    (RFC a-production-template-brings-qualified-desks-and-typed-checks D5). *)
module D = Masc_domain
module W = Workspace_core
module AR = Masc.Task.Anti_rationalization
module Owner = Masc.Verifier_review_owner
module Row = D.Flaw_rejection

let () = Mirage_crypto_rng_unix.use_default ()

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let workspace_ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (D.masc_error_to_string error)
;;

let flaw id = { Rejection_flaws.id; description = "fix " ^ id }

let flaws ids =
  Rejection_flaws.of_list (List.map flaw ids)
  |> Result.map_error Rejection_flaws.refusal_to_string
  |> ok
;;

let system = D.System_llm_agent { agent_run_id = "verifier-run" }

let progress_text (row : Row.t) =
  match row.progress with
  | Row.First -> "first"
  | Row.Shrunk -> "shrunk"
  | Row.Not_shrinking { previous } ->
    "not shrinking from " ^ String.concat "," (Rejection_flaws.ids previous)
;;

(* {1 The list a rejection names} *)

let refusal_of ids_and_descriptions =
  match
    Rejection_flaws.of_list
      (List.map
         (fun (id, description) -> { Rejection_flaws.id; description })
         ids_and_descriptions)
  with
  | Ok (_ : Rejection_flaws.t) -> None
  | Error refusal -> Some refusal
;;

let test_a_flaw_list_is_refused_whole () =
  let check what expected given =
    Alcotest.(check bool) what true (refusal_of given = expected)
  in
  check "no flaw" (Some Rejection_flaws.No_flaws) [];
  check "a blank id" (Some Rejection_flaws.Blank_id) [ "a", "x"; " ", "y" ];
  check "an id with a space after it" (Some (Rejection_flaws.Padded_id "a "))
    [ "a", "x"; "a ", "y" ];
  check "a blank description" (Some (Rejection_flaws.Blank_description "b"))
    [ "a", "x"; "b", "  " ];
  check "an id named twice" (Some (Rejection_flaws.Repeated_id "a"))
    [ "a", "x"; "b", "y"; "a", "z" ];
  check "two flaws" None [ "a", "x"; "b", "y" ];
  Alcotest.(check (list string)) "the order the reviewer named them in"
    [ "b"; "a" ] (Rejection_flaws.ids (flaws [ "b"; "a" ]))
;;

let test_a_stored_flaw_list_reads_strictly () =
  let listed = flaws [ "a"; "b" ] in
  Alcotest.(check bool) "it reads back" true
    (Rejection_flaws.of_yojson (Rejection_flaws.to_yojson listed) = Ok listed);
  let refused what json =
    Alcotest.(check bool) what true (Result.is_error (Rejection_flaws.of_yojson json))
  in
  let item fields = `Assoc fields in
  refused "no flaw" (`List []);
  refused "not a list" (`Assoc [ "id", `String "a" ]);
  refused "a flaw without a description" (`List [ item [ "id", `String "a" ] ]);
  refused "a flaw with another field"
    (`List
        [ item [ "id", `String "a"; "description", `String "x"; "severity", `String "high" ]
        ]);
  refused "an id that is not text"
    (`List [ item [ "id", `Int 1; "description", `String "x" ] ]);
  refused "an id named twice"
    (`List
        [ item [ "id", `String "a"; "description", `String "x" ]
        ; item [ "id", `String "a"; "description", `String "y" ]
        ])
;;

(* {1 The chain} *)

let append rows verification_id ids =
  Flaw_rejection_chain.append
    rows
    ~verification_id
    ~authority:system
    ~flaws:(flaws ids)
    ~rejected_at:"2026-12-17T00:00:00Z"
  |> ok
  |> fst
;;

(* The baseline is the latest row that did not stop shrinking: a row that
   did not shrink is compared with it and never becomes it. *)
let test_each_row_is_compared_with_the_latest_that_shrank () =
  let rows =
    List.fold_left
      (fun rows (verification_id, ids) -> append rows verification_id ids)
      []
      [ "vrf-1", [ "a"; "b"; "c" ]
      ; "vrf-2", [ "a"; "b" ]
      ; "vrf-3", [ "a"; "b" ]
      ; "vrf-4", [ "a"; "b"; "d" ]
      ; "vrf-5", [ "a" ]
      ; "vrf-6", [ "b" ]
      ]
  in
  Alcotest.(check (list string)) "the progress of each row"
    [ "first"
    ; "shrunk"
    ; "not shrinking from a,b"
    ; "not shrinking from a,b"
    ; "shrunk"
    ; "not shrinking from a"
    ]
    (List.map progress_text rows);
  Alcotest.(check (list string)) "oldest first"
    [ "vrf-1"; "vrf-2"; "vrf-3"; "vrf-4"; "vrf-5"; "vrf-6" ]
    (List.map (fun (row : Row.t) -> row.verification_id) rows)
;;

(* {1 What the next review confirms} *)

let confirmation_text rows =
  match Flaw_rejection_chain.confirmation rows with
  | None -> "none"
  | Some { Flaw_rejection_chain.baseline; new_flaws } ->
    let named (flaw : Rejection_flaws.flaw) = flaw.id ^ "=" ^ flaw.description in
    String.concat "," (List.map named (Rejection_flaws.to_list baseline))
    ^ " | "
    ^ String.concat "," (List.map named new_flaws)
;;

let reject_with rows verification_id flaws_named =
  Flaw_rejection_chain.append
    rows
    ~verification_id
    ~authority:system
    ~flaws:
      (Rejection_flaws.of_list
         (List.map (fun (id, description) -> { Rejection_flaws.id; description }) flaws_named)
       |> Result.map_error Rejection_flaws.refusal_to_string
       |> ok)
    ~rejected_at:"2026-12-17T00:00:00Z"
  |> ok
  |> fst
;;

let confirmation_steps =
  [ "vrf-1", [ "a", "fix a"; "b", "fix b"; "c", "fix c" ]
  ; "vrf-2", [ "a", "fix a"; "b", "fix b"; "d", "fix d" ]
  ; "vrf-3", [ "d", "still d"; "e", "fix e"; "a", "still a" ]
  ; "vrf-4", [ "a", "fix a" ]
  ]
;;

(* The baseline is the row the next rejection is compared with. The rows after
   it did not shrink; a flaw they named and the baseline does not is new, once.
   Every flaw shown carries the words of the newest rejection that named it. *)
let test_the_next_review_confirms_the_baseline_and_new_flaws () =
  let steps = confirmation_steps in
  let _, seen =
    List.fold_left
      (fun (rows, seen) (verification_id, named) ->
         let rows = reject_with rows verification_id named in
         rows, seen @ [ confirmation_text rows ])
      ([], [ confirmation_text [] ])
      steps
  in
  Alcotest.(check (list string)) "the confirmation after each rejection"
    [ "none"
    ; "a=fix a,b=fix b,c=fix c | "
    ; "a=fix a,b=fix b,c=fix c | d=fix d"
    ; "a=still a,b=fix b,c=fix c | d=still d,e=fix e"
    ; "a=fix a | "
    ]
    seen
;;

(* What the review is asked to confirm is what its rejection is compared
   with: naming the baseline's ids again does not shrink from that baseline. *)
let test_the_confirmed_baseline_is_the_one_the_laws_compare () =
  ignore
    (List.fold_left
       (fun rows (verification_id, named) ->
          let rows = reject_with rows verification_id named in
          (match Flaw_rejection_chain.confirmation rows with
           | None -> Alcotest.fail "a chain with a counted row confirms nothing"
           | Some { Flaw_rejection_chain.baseline; new_flaws = _ } ->
             let _, row =
               Flaw_rejection_chain.append
                 rows
                 ~verification_id:(verification_id ^ "-again")
                 ~authority:system
                 ~flaws:baseline
                 ~rejected_at:"2026-12-17T00:00:00Z"
               |> ok
             in
             Alcotest.(check string)
               ("the baseline after " ^ verification_id)
               ("not shrinking from " ^ String.concat "," (Rejection_flaws.ids baseline))
               (progress_text row));
          rows)
       []
       confirmation_steps)
;;

(* No new flaw is a baseline flaw, and each is named once. *)
let test_a_confirmation_refuses_a_baseline_flaw_as_new () =
  let baseline = flaws [ "a"; "b" ] in
  let refused new_flaws =
    Result.is_error (Flaw_rejection_chain.confirmation_of ~baseline ~new_flaws)
  in
  Alcotest.(check bool) "a baseline id named as new" true (refused [ flaw "a" ]);
  Alcotest.(check bool) "a new flaw named twice" true (refused [ flaw "c"; flaw "c" ]);
  Alcotest.(check bool) "a new flaw with a blank description" true
    (refused [ { Rejection_flaws.id = "c"; description = " " } ]);
  Alcotest.(check bool) "new flaws the baseline does not name" false
    (refused [ flaw "c"; flaw "d" ])
;;

let test_a_verification_has_one_row () =
  let rows = append [] "vrf-1" [ "a" ] in
  Alcotest.(check bool) "the same verification again" true
    (Result.is_error
       (Flaw_rejection_chain.append
          rows
          ~verification_id:"vrf-1"
          ~authority:system
          ~flaws:(flaws [ "b" ])
          ~rejected_at:"2026-12-17T00:00:01Z"))
;;

(* Verification runs keep only the latest 64 ended runs, so the chain lives on
   the Task: a long run of rejections that did not shrink still finds its
   baseline, also after the Task is written and read back. *)
let test_the_baseline_outlives_many_rejections () =
  let rows =
    List.fold_left
      (fun rows n -> append rows (Printf.sprintf "vrf-again-%d" n) [ "a"; "b"; "c" ])
      (append [] "vrf-first" [ "a"; "b" ])
      (List.init 70 Fun.id)
  in
  let rows = append rows "vrf-last" [ "a" ] in
  Alcotest.(check int) "every row is kept" 72 (List.length rows);
  Alcotest.(check string) "the last is compared with the first" "shrunk"
    (progress_text (List.nth rows 71));
  let json = Row.list_to_yojson rows in
  Alcotest.(check bool) "the rows read back" true
    (match Row.list_of_yojson json with
     | Ok read -> List.equal Row.equal read rows
     | Error (_ : string) -> false)
;;

(* {1 The Task record} *)

let task_json extra =
  `Assoc
    ([ "id", `String "task-001"
     ; "title", `String "Complete task"
     ; "description", `String ""
     ; "priority", `Int 2
     ; "status", `String "todo"
     ; "files", `List []
     ; "created_at", `String "2026-12-17T00:00:00Z"
     ]
     @ extra)
;;

let test_a_task_keeps_its_rows () =
  let task = ok (D.task_of_yojson (task_json [])) in
  Alcotest.(check int) "a Task without the field has none" 0
    (List.length task.flaw_rejections);
  let rows = append (append [] "vrf-1" [ "a"; "b" ]) "vrf-2" [ "a"; "b" ] in
  let kept = { task with flaw_rejections = rows } in
  Alcotest.(check bool) "they read back" true
    (match D.task_of_yojson (D.task_to_yojson kept) with
     | Ok read -> D.equal_task read kept
     | Error (_ : string) -> false);
  let row_json = List.hd (match Row.list_to_yojson rows with `List rows -> rows | _ -> []) in
  let refused what value =
    Alcotest.(check bool) what true
      (Result.is_error (D.task_of_yojson (task_json [ "flaw_rejections", value ])))
  in
  refused "null" `Null;
  refused "a row twice" (`List [ row_json; row_json ]);
  refused "a progress that is not known"
    (`List
        [ (match row_json with
           | `Assoc fields ->
             `Assoc
               (List.map
                  (fun (name, value) ->
                     if String.equal name "progress"
                     then name, `Assoc [ "kind", `String "worse" ]
                     else name, value)
                  fields)
           | other -> other)
        ])
;;

(* {1 The review verdict} *)

let verdict_json ?reason ?flaws verdict =
  `Assoc
    (("verdict", `String verdict)
     :: ((match reason with Some reason -> [ "reason", `String reason ] | None -> [])
         @ match flaws with Some flaws -> [ "flaws", flaws ] | None -> []))
;;

let flaw_json id description = `Assoc [ "id", `String id; "description", `String description ]

let verdict_of_first_call args =
  match snd (AR.step_verdict_call AR.empty_verdict_call args) with
  | AR.Verdict_recorded verdict -> Ok verdict
  | AR.Verdict_refused { detail } | AR.Verdict_already_recorded { detail } -> Error detail
;;

let test_a_reject_carries_its_flaws () =
  (match
     verdict_of_first_call
       (verdict_json ~reason:"two things are missing" "REJECT"
          ~flaws:
            (`List
                [ flaw_json "no-alt" "the hero image has no alt text"
                ; `Assoc
                    [ "id", `String "no-title"
                    ; "description", `String "the page has no title"
                    ; "severity", `String "high"
                    ]
                ]))
   with
   | Ok (AR.Reject { reason; flaws = Some flaws }) ->
     Alcotest.(check string) "the reason" "two things are missing" reason;
     Alcotest.(check (list string)) "the flaws" [ "no-alt"; "no-title" ]
       (Rejection_flaws.ids flaws)
   | Ok (AR.Reject { flaws = None; _ } | AR.Approve _) -> Alcotest.fail "the flaws were lost"
   | Error detail -> Alcotest.fail detail);
  match verdict_of_first_call (verdict_json ~reason:"missing" ~flaws:`Null "REJECT") with
  | Ok (AR.Reject { flaws = None; _ }) -> ()
  | Ok (AR.Reject { flaws = Some _; _ } | AR.Approve _) | Error _ ->
    Alcotest.fail "a null list is no list"
;;

let test_flaws_that_make_no_list_refuse_the_reject () =
  let refused what flaws =
    match verdict_of_first_call (verdict_json ~reason:"missing" ~flaws "REJECT") with
    | Error (_ : string) -> ()
    | Ok (_ : AR.verdict) -> Alcotest.failf "%s was taken" what
  in
  refused "an empty list" (`List []);
  refused "a blank id" (`List [ flaw_json " " "x" ]);
  refused "an id with whitespace around it" (`List [ flaw_json "a" "x"; flaw_json "\ta" "y" ]);
  refused "a blank description" (`List [ flaw_json "a" "" ]);
  refused "an id named twice" (`List [ flaw_json "a" "x"; flaw_json "a" "y" ]);
  refused "a flaw without a description" (`List [ `Assoc [ "id", `String "a" ] ]);
  refused "a flaw that is no object" (`List [ `String "a" ]);
  refused "flaws that are no list" (`String "a")
;;

let test_an_approve_takes_no_flaws () =
  (match verdict_of_first_call (verdict_json ~flaws:(`List [ flaw_json "a" "x" ]) "APPROVE") with
   | Error (_ : string) -> ()
   | Ok (_ : AR.verdict) -> Alcotest.fail "an approval with flaws was taken");
  match verdict_of_first_call (verdict_json ~reason:"fine" ~flaws:(`List []) "APPROVE") with
  | Ok (AR.Approve "fine") -> ()
  | Ok (AR.Approve _ | AR.Reject _) | Error _ ->
    Alcotest.fail "an approval with an empty list names no flaw"
;;

let run_verdict_calls calls =
  List.fold_left
    (fun call args -> fst (AR.step_verdict_call call args))
    AR.empty_verdict_call
    calls
;;

let test_a_refusal_is_answered_by_the_decision_it_offers () =
  let unusable = verdict_json ~reason:"missing" ~flaws:(`List []) "REJECT" in
  let reject = verdict_json ~reason:"missing" ~flaws:(`List [ flaw_json "a" "x" ]) "REJECT" in
  let approve_with_flaws = verdict_json ~flaws:(`List [ flaw_json "a" "x" ]) "APPROVE" in
  let approve = verdict_json ~reason:"fine" "APPROVE" in
  let answered what calls =
    let call = run_verdict_calls calls in
    Alcotest.(check bool) (what ^ ": no violation") true (Option.is_none call.violation);
    call.recorded
  in
  (match answered "a REJECT resent with a usable list" [ unusable; reject ] with
   | Some (AR.Reject { flaws = Some _; _ }) -> ()
   | Some (AR.Reject { flaws = None; _ } | AR.Approve _) | None ->
     Alcotest.fail "the resent REJECT is the verdict");
  (match answered "an APPROVE resent without flaws" [ approve_with_flaws; approve ] with
   | Some (AR.Approve _) -> ()
   | Some (AR.Reject _) | None -> Alcotest.fail "the resent APPROVE is the verdict");
  (* The APPROVE's refusal offers a REJECT that names the flaws that block. *)
  (match answered "a refused APPROVE answered by a REJECT" [ approve_with_flaws; reject ] with
   | Some (AR.Reject { flaws = Some _; _ }) -> ()
   | Some (AR.Reject { flaws = None; _ } | AR.Approve _) | None ->
     Alcotest.fail "the REJECT that answers the refused APPROVE is the verdict");
  Alcotest.(check bool) "a refused REJECT resent as APPROVE" true
    (Option.is_some (run_verdict_calls [ unusable; approve ]).violation)
;;

let test_a_goal_verdict_takes_no_flaws () =
  let fault verdict = AR.goal_verdict_fault verdict in
  Alcotest.(check bool) "a Goal rejection with flaws" true
    (fault (AR.Reject { reason = "the metric is not met"; flaws = Some (flaws [ "a" ]) })
     = Some AR.Goal_verdict_with_flaws);
  Alcotest.(check bool) "a Goal rejection without them" true
    (fault (AR.Reject { reason = "the metric is not met"; flaws = None }) = None);
  Alcotest.(check bool) "a reason comes first" true
    (fault (AR.Reject { reason = " "; flaws = Some (flaws [ "a" ]) })
     = Some AR.Goal_verdict_without_reason);
  Alcotest.(check bool) "an approval without a reason" true
    (fault (AR.Approve "") = Some AR.Goal_verdict_without_reason)
;;

(* The verifier keeps its result across a restart; the flaws it judged stay
   with it, and a result written without them reads as before. *)
let test_a_retained_result_keeps_its_flaws () =
  let result verdict : AR.review_result =
    { AR.verdict = Some verdict
    ; evaluator_runtime = "rt-a"
    ; generator_runtime = None
    ; evaluator_execution = None
    ; gate = AR.Structured_tool
    ; fallback_reason = None
    ; retryable_runtimes = []
    ; model_absent_runtimes = []
    }
  in
  let reads_back verdict =
    match Owner.result_of_json (Owner.result_to_json (result verdict)) with
    | Ok read -> read.verdict = Some verdict
    | Error (_ : string) -> false
  in
  Alcotest.(check bool) "with flaws" true
    (reads_back (AR.Reject { reason = "missing"; flaws = Some (flaws [ "a"; "b" ]) }));
  Alcotest.(check bool) "without flaws" true
    (reads_back (AR.Reject { reason = "missing"; flaws = None }))
;;

(* {1 The verdict commit} *)

let producer = "flaw-producer"
let task_id = "task-001"
let reason = "the page is not done"

let with_workspace f =
  Masc.Workspace_metric_hooks.install ();
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let base_path = Filename.temp_dir "masc-rejection-flaws-" "" in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.on_release sw (fun () ->
        Fs_compat.clear_fs ();
        Masc_test_deps.cleanup_test_workspace base_path);
      let config = W.default_config base_path in
      ignore (W.init config ~agent_name:(Some producer));
      ignore
        (Masc_test_deps.add_task config ~title:"build the page" ~priority:1
           ~description:"a page the reviewer reads");
      f config))
;;

(* The Task as its producer submitted it for [verification_id]. *)
let submitted config verification_id =
  let backlog = ok (Workspace_backlog.read_backlog_r config) in
  let tasks =
    List.map
      (fun (task : D.task) ->
         { task with
           (* Submit_for_verification consumes the release pointer. The
              chain itself stays on the task across the submission. *)
           released_rejection_verification_id = None
         ; task_status =
             D.AwaitingVerification
               { assignee = producer
               ; started_at = "2026-12-17T00:00:00Z"
               ; submitted_at = D.now_iso ()
               ; verification_id
               }
         ; released_rejection_verification_id = None
         })
      backlog.tasks
  in
  W.write_backlog config { backlog with tasks }
;;

let reject config ~verification_id ids =
  let flaws = Option.map flaws ids in
  W.commit_verdict_r config ~authority:system
    ~verdict:(D.Verdict_rejected { reason; flaws }) ~task_id ~verification_id ()
;;

let rows config =
  match (ok (Workspace_backlog.read_backlog_r config)).tasks with
  | [ task ] -> task.flaw_rejections
  | tasks -> Alcotest.failf "expected one Task, found %d" (List.length tasks)
;;

let test_each_committed_rejection_with_flaws_has_a_row () =
  with_workspace (fun config ->
    let round verification_id ids =
      submitted config verification_id;
      ignore (workspace_ok (reject config ~verification_id ids))
    in
    round "vrf-1" (Some [ "a"; "b"; "c" ]);
    round "vrf-2" (Some [ "a"; "b" ]);
    round "vrf-3" None;
    round "vrf-4" (Some [ "a"; "b" ]);
    let rows = rows config in
    Alcotest.(check (list string)) "only the rejections that named flaws"
      [ "vrf-1"; "vrf-2"; "vrf-4" ]
      (List.map (fun (row : Row.t) -> row.verification_id) rows);
    Alcotest.(check (list string)) "the progress written with each"
      [ "first"; "shrunk"; "not shrinking from a,b" ]
      (List.map progress_text rows);
    Alcotest.(check bool) "the authority that judged" true
      (List.for_all (fun (row : Row.t) -> D.equal_completion_authority row.authority system) rows);
    Alcotest.(check bool) "the time it was committed" true
      (List.for_all (fun (row : Row.t) -> String.trim row.rejected_at <> "") rows))
;;

let test_a_release_keeps_the_chain () =
  with_workspace (fun config ->
    submitted config "vrf-1";
    ignore (workspace_ok (reject config ~verification_id:"vrf-1" (Some [ "a"; "b" ])));
    let version = (ok (Workspace_backlog.read_backlog_r config)).version in
    ignore
      (workspace_ok
         (W.recover_owned_task_to_todo_r config ~operator_actor:"operator" ~task_id
            ~expected_assignee:producer ~expected_version:version
            ~reason:"the producer left" ()));
    Alcotest.(check int) "the row stays after the release" 1 (List.length (rows config));
    let released = List.hd (ok (Workspace_backlog.read_backlog_r config)).tasks in
    Alcotest.(check (option string)) "the release points to the last rejection"
      (Some "vrf-1") released.released_rejection_verification_id;
    submitted config "vrf-2";
    ignore (workspace_ok (reject config ~verification_id:"vrf-2" (Some [ "a"; "b" ])));
    Alcotest.(check (list string)) "the next rejection is compared with it"
      [ "first"; "not shrinking from a,b" ]
      (List.map progress_text (rows config)))
;;

let test_a_refused_commit_writes_no_row () =
  with_workspace (fun config ->
    submitted config "vrf-current";
    (match reject config ~verification_id:"vrf-stale" (Some [ "a" ]) with
     | Error (D.Task (D.Task_error.VerificationSuperseded _)) -> ()
     | Error error -> Alcotest.fail (D.masc_error_to_string error)
     | Ok (_ : W.transition_outcome) ->
       Alcotest.fail "a verdict for another verification was committed");
    Alcotest.(check int) "no row" 0 (List.length (rows config)))
;;

let () =
  Alcotest.run
    "rejection_flaws"
    [ ( "flaw list"
      , [ Alcotest.test_case "a flaw list is refused whole" `Quick
            test_a_flaw_list_is_refused_whole
        ; Alcotest.test_case "a stored flaw list reads strictly" `Quick
            test_a_stored_flaw_list_reads_strictly
        ] )
    ; ( "chain"
      , [ Alcotest.test_case "each row is compared with the latest that shrank" `Quick
            test_each_row_is_compared_with_the_latest_that_shrank
        ; Alcotest.test_case "a verification has one row" `Quick test_a_verification_has_one_row
        ; Alcotest.test_case "the baseline outlives many rejections" `Quick
            test_the_baseline_outlives_many_rejections
        ; Alcotest.test_case "a Task keeps its rows" `Quick test_a_task_keeps_its_rows
        ; Alcotest.test_case "the next review confirms the baseline and new flaws" `Quick
            test_the_next_review_confirms_the_baseline_and_new_flaws
        ; Alcotest.test_case "the confirmed baseline is the one the laws compare" `Quick
            test_the_confirmed_baseline_is_the_one_the_laws_compare
        ; Alcotest.test_case "a confirmation refuses a baseline flaw as new" `Quick
            test_a_confirmation_refuses_a_baseline_flaw_as_new
        ] )
    ; ( "verdict"
      , [ Alcotest.test_case "a REJECT carries its flaws" `Quick test_a_reject_carries_its_flaws
        ; Alcotest.test_case "flaws that make no list refuse the REJECT" `Quick
            test_flaws_that_make_no_list_refuse_the_reject
        ; Alcotest.test_case "an APPROVE takes no flaws" `Quick test_an_approve_takes_no_flaws
        ; Alcotest.test_case "a refusal is answered by the decision it offers" `Quick
            test_a_refusal_is_answered_by_the_decision_it_offers
        ; Alcotest.test_case "a Goal verdict takes no flaws" `Quick
            test_a_goal_verdict_takes_no_flaws
        ; Alcotest.test_case "a retained result keeps its flaws" `Quick
            test_a_retained_result_keeps_its_flaws
        ] )
    ; ( "commit"
      , [ Alcotest.test_case "each committed rejection with flaws has a row" `Quick
            test_each_committed_rejection_with_flaws_has_a_row
        ; Alcotest.test_case "a release keeps the chain" `Quick test_a_release_keeps_the_chain
        ; Alcotest.test_case "a refused commit writes no row" `Quick
            test_a_refused_commit_writes_no_row
        ] )
    ]
;;
