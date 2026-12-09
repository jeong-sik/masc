(** [Workspace_task_observation]: Task moves a backlog commit returns reach
    the Task observer after the backlog lock is released, in commit order. *)

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let dir = Filename.temp_file "workspace_task_observation_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  let config = Workspace_core.default_config dir in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       ignore (Workspace_core.init config ~agent_name:(Some "tester"));
       f config)
;;

(* Runs [f] with [observer] as the Task observer, then puts the previous one
   back. *)
let with_observer observer f =
  let previous = Atomic.exchange Workspace_hooks.observe_task_fn observer in
  Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.observe_task_fn previous) f
;;

let started_at = "2026-12-09T00:00:00Z"

(* A move of one Task whose notes name it, so an observer can tell moves
   apart. *)
let move name =
  Workspace_hooks.Task_moved
    { task_id = "task-1"
    ; agent_name = "worker"
    ; action = Masc_domain.Start
    ; from_status = Masc_domain.Claimed { assignee = "worker"; claimed_at = started_at }
    ; to_status = Masc_domain.InProgress { assignee = "worker"; started_at }
    ; notes = Some name
    ; reason = None
    ; handoff = None
    ; duration_ms = None
    ; authority = None
    }
;;

let name_of = function
  | Workspace_hooks.Task_moved { notes = Some name; _ } -> name
  | Workspace_hooks.Task_moved { notes = None; _ } ->
    Alcotest.fail "a test move names itself in its notes"
;;

(* Commits [moves] and returns the observer failures handed back to this
   commit, as (move name, detail). *)
let commit config moves =
  match
    Workspace_task_observation.with_backlog_lock config (fun () -> Ok ((), moves))
  with
  | Ok ((), failures) ->
    List.map
      (fun (failure : Workspace_task_observation.failure) ->
         name_of failure.observation, failure.detail)
      failures
  | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
;;

let failure_pairs = Alcotest.(list (pair string string))

let test_moves_reach_the_observer_after_the_lock_in_commit_order () =
  with_workspace
  @@ fun config ->
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let heard = ref [] in
  with_observer (fun config observation ->
    let lock =
      match Workspace_utils_ops.try_with_file_lock config lock_path (fun () -> ()) with
      | Workspace_utils_ops.Lock_acquired () -> "free"
      | Workspace_utils_ops.Lock_contended -> "held"
      | Workspace_utils_ops.Lock_unavailable detail -> "unavailable: " ^ detail
    in
    heard := (name_of observation, lock) :: !heard)
  @@ fun () ->
  Alcotest.check failure_pairs "no observer failure" [] (commit config [ move "claimed"; move "started" ]);
  Alcotest.(check (list (pair string string)))
    "each move is heard once, in commit order, with the backlog lock free"
    [ "claimed", "free"; "started", "free" ]
    (List.rev !heard)
;;

let test_a_second_commit_leaves_its_move_to_the_observing_fiber () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let first_heard, hear_first = Eio.Promise.create () in
  let first_may_finish, let_first_finish = Eio.Promise.create () in
  with_observer (fun _config observation ->
    let name = name_of observation in
    heard := name :: !heard;
    if String.equal name "first"
    then (
      Eio.Promise.resolve hear_first ();
      Eio.Promise.await first_may_finish)
    else failwith "second observer failed")
  @@ fun () ->
  let first_failures = ref None in
  Eio.Fiber.both
    (fun () -> first_failures := Some (commit config [ move "first" ]))
    (fun () ->
       Eio.Promise.await first_heard;
       (* The first commit has released the lock and waits inside its
          observer. A second move of the same Task commits now. *)
       Alcotest.check
         failure_pairs
         "the second commit returns without waiting and without its failure"
         []
         (commit config [ move "second" ]);
       Alcotest.(check (list string))
         "the second move waits for the fiber already observing the Task"
         [ "first" ]
         (List.rev !heard);
       Eio.Promise.resolve let_first_finish ());
  Alcotest.(check (list string))
    "the observing fiber hears the second move after the first"
    [ "first"; "second" ]
    (List.rev !heard);
  Alcotest.(check (option failure_pairs))
    "a failure of another commit's move is logged, not handed to the fiber that heard it"
    (Some [])
    !first_failures
;;

let test_a_commit_gets_back_the_failure_of_its_own_move () =
  with_workspace
  @@ fun config ->
  let cause = Failure "observer failed" in
  with_observer (fun _config _observation -> raise cause)
  @@ fun () ->
  Alcotest.check
    failure_pairs
    "the failure comes back with the move it was for"
    [ "only", Printexc.to_string cause ]
    (commit config [ move "only" ])
;;

(* The observers below raise the cancellation without cancelling this
   context, so the test can go on committing afterwards. *)

let test_a_cancelled_observer_still_empties_its_queue () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let cause = Failure "observer cancelled" in
  with_observer (fun _config observation ->
    let name = name_of observation in
    heard := name :: !heard;
    if String.equal name "cancelled" then raise (Eio.Cancel.Cancelled cause))
  @@ fun () ->
  (match commit config [ move "cancelled"; move "queued" ] with
   | exception Eio.Cancel.Cancelled actual ->
     Alcotest.(check bool) "the cancellation keeps its cause" true (actual == cause)
   | failures ->
     Alcotest.failf
       "the observer's cancellation must escape the commit, got %d failures"
       (List.length failures));
  Alcotest.(check (list string))
    "the move queued behind the cancelled one is heard before the cancellation escapes"
    [ "cancelled"; "queued" ]
    (List.rev !heard);
  Alcotest.check failure_pairs "no observer failure" [] (commit config [ move "next" ]);
  Alcotest.(check (list string))
    "the next commit hears only its own move"
    [ "cancelled"; "queued"; "next" ]
    (List.rev !heard)
;;

let test_a_move_left_to_a_cancelled_fiber_is_still_observed () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let first_heard, hear_first = Eio.Promise.create () in
  let first_may_finish, let_first_finish = Eio.Promise.create () in
  let cause = Failure "first observer cancelled" in
  with_observer (fun _config observation ->
    let name = name_of observation in
    heard := name :: !heard;
    if String.equal name "first"
    then (
      Eio.Promise.resolve hear_first ();
      Eio.Promise.await first_may_finish;
      raise (Eio.Cancel.Cancelled cause)))
  @@ fun () ->
  let first_cancellation = ref None in
  Eio.Fiber.both
    (fun () ->
       match commit config [ move "first" ] with
       | exception Eio.Cancel.Cancelled actual -> first_cancellation := Some actual
       | failures ->
         Alcotest.failf
           "the first commit must raise its observer's cancellation, got %d failures"
           (List.length failures))
    (fun () ->
       Eio.Promise.await first_heard;
       (* The second commit leaves its move to the first fiber and returns.
          Nobody else will commit this Task again. *)
       Alcotest.check failure_pairs "the second commit returns at once" [] (commit config [ move "second" ]);
       Eio.Promise.resolve let_first_finish ());
  Alcotest.(check bool)
    "the first commit raises its observer's cancellation"
    true
    (match !first_cancellation with
     | Some actual -> actual == cause
     | None -> false);
  Alcotest.(check (list string))
    "the move another commit left to the cancelled fiber is still heard"
    [ "first"; "second" ]
    (List.rev !heard)
;;

let test_an_observer_can_commit_a_move_of_the_same_task () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  with_observer (fun config observation ->
    let name = name_of observation in
    heard := name :: !heard;
    if String.equal name "outer"
    then
      Alcotest.check
        failure_pairs
        "the nested commit takes the lock and returns at once"
        []
        (commit config [ move "nested" ]))
  @@ fun () ->
  Alcotest.check failure_pairs "no observer failure" [] (commit config [ move "outer" ]);
  Alcotest.(check (list string))
    "the nested move is heard after the move whose observer committed it"
    [ "outer"; "nested" ]
    (List.rev !heard)
;;

(* The sites below commit through [with_backlog_lock] in an initialised
   workspace whose one agent is [agent]. *)
let agent = "tester"
let task_id = "task-001"

let accepted label = function
  | Ok _ -> ()
  | Error error -> Alcotest.failf "%s: %s" label (Masc_domain.masc_error_to_string error)
;;

let add_task config =
  ignore (Workspace_task.add_task config ~title:"observed task" ~priority:1 ~description:"")
;;

(* Each move as (action, agent_name). *)
let moves_heard f =
  let heard = ref [] in
  with_observer
    (fun _config observation ->
       match observation with
       | Workspace_hooks.Task_moved { action; agent_name; _ } ->
         heard := (Masc_domain.task_action_to_string action, agent_name) :: !heard)
    f;
  List.rev !heard
;;

let test_an_auto_started_claim_is_observed_as_claim_then_start () =
  with_workspace
  @@ fun config ->
  add_task config;
  Alcotest.(check (list (pair string string)))
    "a claim that starts the work is heard as claim, then start"
    [ "claim", agent; "start", agent ]
    (moves_heard (fun () ->
       accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ~auto_start:true ())))
;;

let test_a_failing_observer_fails_a_transition_after_its_hooks_ran () =
  with_workspace
  @@ fun config ->
  add_task config;
  accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ());
  let cancel_hooks = ref [] in
  let previous = Atomic.get Workspace_hooks.hebbian_on_task_cancelled_fn in
  Atomic.set Workspace_hooks.hebbian_on_task_cancelled_fn (fun _config ~agent_name ~active_agents:_ ->
    cancel_hooks := agent_name :: !cancel_hooks);
  Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.hebbian_on_task_cancelled_fn previous)
  @@ fun () ->
  let cause = Failure "cancel observer failed" in
  with_observer (fun _config _observation -> raise cause)
  @@ fun () ->
  (match
     Workspace_task.transition_task_r
       config
       ~agent_name:agent
       ~task_id
       ~action:Masc_domain.Cancel
       ~reason:"stopped"
       ()
   with
   | Error (Masc_domain.System (Masc_domain.System_error.IoError detail)) ->
     Alcotest.(check string)
       "the observer's failure is the public result"
       (Printexc.to_string cause)
       detail
   | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
   | Ok _ -> Alcotest.fail "a failing observer must fail the transition's result");
  Alcotest.(check (list string))
    "the cancel hooks ran before the observer failed"
    [ agent ]
    !cancel_hooks
;;

let test_a_recovery_adds_its_observer_failure_to_its_post_commit_errors () =
  with_workspace
  @@ fun config ->
  add_task config;
  accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ());
  let expected_version = (Workspace_backlog.read_backlog config).version in
  let cause = Failure "release observer failed" in
  with_observer (fun _config _observation -> raise cause)
  @@ fun () ->
  match
    Workspace_task.recover_owned_task_to_todo_r
      config
      ~operator_actor:"operator"
      ~task_id
      ~expected_assignee:agent
      ~expected_version
      ~reason:"owner left"
      ()
  with
  | Ok recovery ->
    Alcotest.(check (list string))
      "the committed release reports the observer's failure"
      [ "transition_observer: " ^ Printexc.to_string cause ]
      recovery.post_commit_errors
  | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
;;

let test_an_approval_is_observed_under_the_producer_with_its_authority () =
  with_workspace
  @@ fun config ->
  add_task config;
  accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ~auto_start:true ());
  accepted
    "submit"
    (Workspace_task.transition_task_r
       config
       ~agent_name:agent
       ~task_id
       ~action:Masc_domain.Submit_for_verification
       ~prepare_verification_request:(fun ~task:_ ~assignee:_ ~verification_id:_ ~claim:_ ->
         Ok ())
       ~notes:"note:evidence"
       ());
  let verification_id =
    match
      List.find_opt
        (fun (task : Masc_domain.task) -> String.equal task.id task_id)
        (Workspace_backlog.read_backlog config).tasks
    with
    | Some { Masc_domain.task_status = Masc_domain.AwaitingVerification { verification_id; _ }; _ }
      ->
      verification_id
    | Some _ | None -> Alcotest.fail "the submission must leave the Task awaiting a verdict"
  in
  let operator = Masc_domain.Human_operator { operator_id = "operator" } in
  let moves = ref [] in
  with_observer (fun _config observation -> moves := observation :: !moves)
  @@ fun () ->
  accepted
    "verdict"
    (Workspace_task.commit_verdict_r
       config
       ~authority:operator
       ~verdict:Masc_domain.Verdict_approved
       ~task_id
       ~verification_id
       ~notes:"shipped"
       ());
  match !moves with
  | [ Workspace_hooks.Task_moved { agent_name; action; authority; notes; _ } ] ->
    Alcotest.(check string) "the move is told under the producer" agent agent_name;
    Alcotest.(check string)
      "an approval is heard as done"
      "done"
      (Masc_domain.task_action_to_string action);
    Alcotest.(check bool) "the deciding authority rides along" true (authority = Some operator);
    Alcotest.(check (option string)) "the verdict's notes ride along" (Some "shipped") notes
  | moves -> Alcotest.failf "an approval must be heard once, got %d moves" (List.length moves)
;;

(* Log lines and held patchbay revisions are made from this JSON, so its
   fields and their order stay as its readers read them. *)
let test_details_json_keeps_the_fields_and_order_its_readers_read () =
  let in_progress = Masc_domain.InProgress { assignee = "worker"; started_at } in
  let awaiting =
    Masc_domain.AwaitingVerification
      { assignee = "worker"; started_at; submitted_at = started_at; verification_id = "ver-1" }
  in
  let approved =
    Masc_domain.Done { assignee = "worker"; completed_at = started_at; notes = Some "shipped" }
  in
  let moved ?notes ?reason ?handoff ?duration_ms ?authority action from_status to_status =
    Workspace_hooks.Task_moved
      { task_id = "task-1"
      ; agent_name = "worker"
      ; action
      ; from_status
      ; to_status
      ; notes
      ; reason
      ; handoff
      ; duration_ms
      ; authority
      }
  in
  let check label expected observation =
    Alcotest.(check string)
      label
      (Yojson.Safe.to_string expected)
      (Yojson.Safe.to_string (Workspace_task_observation.details_json observation))
  in
  check
    "a submission names who held and who submitted"
    (`Assoc
        [ "from_status", `String "in_progress"
        ; "to_status", `String "awaiting_verification"
        ; "from_performer", `String "worker"
        ; "to_performer", `String "worker"
        ; "notes", `String "rev-1"
        ])
    (moved ~notes:"rev-1" Masc_domain.Submit_for_verification in_progress awaiting);
  check
    "an approval names its operator authority last"
    (`Assoc
        [ "from_status", `String "awaiting_verification"
        ; "to_status", `String "done"
        ; "from_performer", `String "worker"
        ; "to_performer", `String "worker"
        ; "notes", `String "shipped"
        ; "duration_ms", `Int 120
        ; "authority", `String "op-1"
        ])
    (moved
       ~notes:"shipped"
       ~duration_ms:120
       ~authority:(Masc_domain.Human_operator { operator_id = "op-1" })
       Masc_domain.Done_action
       awaiting
       approved);
  check
    "a system authority is named by its run"
    (`Assoc
        [ "from_status", `String "awaiting_verification"
        ; "to_status", `String "done"
        ; "from_performer", `String "worker"
        ; "to_performer", `String "worker"
        ; "authority", `String "run-9"
        ])
    (moved
       ~authority:(Masc_domain.System_llm_agent { agent_run_id = "run-9" })
       Masc_domain.Done_action
       awaiting
       approved);
  check
    "a release carries its reason, and a Task in todo names no performer"
    (`Assoc
        [ "from_status", `String "in_progress"
        ; "to_status", `String "todo"
        ; "from_performer", `String "worker"
        ; "reason", `String "stuck"
        ])
    (moved ~reason:"stuck" Masc_domain.Release in_progress Masc_domain.Todo);
  (* The digest is the SHA-256 of
     {"summary":"no producer Keeper","reason":"rejected","evidence_refs":["a","b"]}:
     the evidence refs sorted without repeats, the time and author left out. *)
  let handoff : Masc_domain.task_handoff_context =
    { summary = "no producer Keeper"
    ; reason = Some "rejected"
    ; next_step = None
    ; failure_mode = None
    ; evidence_refs = [ "b"; "a"; "a" ]
    ; updated_at = Some started_at
    ; updated_by = Some "operator"
    }
  in
  check
    "a release that wrote a handoff names it by its digest, between reason and duration"
    (`Assoc
        [ "from_status", `String "in_progress"
        ; "to_status", `String "todo"
        ; "from_performer", `String "worker"
        ; "reason", `String "rejected"
        ; ( "handoff_digest"
          , `String "54f93aec8a2ba4b9ac1b6e13ae98faff9d11ab3a52b093920789c6fbbb0b7163" )
        ; "duration_ms", `Int 5
        ])
    (moved
       ~reason:"rejected"
       ~handoff
       ~duration_ms:5
       Masc_domain.Release
       in_progress
       Masc_domain.Todo)
;;

let () =
  Alcotest.run
    "workspace_task_observation"
    [ ( "with_backlog_lock"
      , [ Alcotest.test_case
            "moves reach the observer after the lock, in commit order"
            `Quick
            test_moves_reach_the_observer_after_the_lock_in_commit_order
        ; Alcotest.test_case
            "a second commit leaves its move to the observing fiber"
            `Quick
            test_a_second_commit_leaves_its_move_to_the_observing_fiber
        ; Alcotest.test_case
            "a commit gets back the failure of its own move"
            `Quick
            test_a_commit_gets_back_the_failure_of_its_own_move
        ; Alcotest.test_case
            "a cancelled observer still empties its queue"
            `Quick
            test_a_cancelled_observer_still_empties_its_queue
        ; Alcotest.test_case
            "a move left to a cancelled fiber is still observed"
            `Quick
            test_a_move_left_to_a_cancelled_fiber_is_still_observed
        ; Alcotest.test_case
            "an observer can commit a move of the same Task"
            `Quick
            test_an_observer_can_commit_a_move_of_the_same_task
        ] )
    ; ( "sites"
      , [ Alcotest.test_case
            "an auto-started claim is observed as claim, then start"
            `Quick
            test_an_auto_started_claim_is_observed_as_claim_then_start
        ; Alcotest.test_case
            "a failing observer fails a transition after its hooks ran"
            `Quick
            test_a_failing_observer_fails_a_transition_after_its_hooks_ran
        ; Alcotest.test_case
            "a recovery adds its observer failure to its post-commit errors"
            `Quick
            test_a_recovery_adds_its_observer_failure_to_its_post_commit_errors
        ; Alcotest.test_case
            "an approval is observed under the producer with its authority"
            `Quick
            test_an_approval_is_observed_under_the_producer_with_its_authority
        ] )
    ; ( "details_json"
      , [ Alcotest.test_case
            "keeps the fields and order its readers read"
            `Quick
            test_details_json_keeps_the_fields_and_order_its_readers_read
        ] )
    ]
;;
