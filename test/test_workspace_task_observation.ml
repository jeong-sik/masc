(** [Workspace_task_observation]: Task moves a backlog commit records reach
    the Task observer after the backlog lock is released, in commit order. *)

let with_workspace_env f =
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
       f env config)
;;

let with_workspace f = with_workspace_env (fun _env config -> f config)

(* Runs [f] with [observer] as the Task observer, then puts the previous one
   back. *)
let with_observer observer f =
  let previous = Atomic.exchange Workspace_hooks.observe_task_fn observer in
  Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.observe_task_fn previous) f
;;

(* Runs [f] under a server root switch, as the server commits, and returns
   once every fiber forked on that switch has finished. *)
let with_root_switch f =
  Eio.Switch.run @@ fun sw -> Masc_test_deps.with_server_root_switch ~sw f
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

(* Commits [moves] in one backlog commit. *)
let commit config moves =
  match
    Workspace_task_observation.with_backlog_lock config (fun ~record ->
      List.iter record moves;
      Ok ())
  with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
;;

(* An observer that adds each move's name to [heard] once it has observed
   it. Before that it waits for the promise [gate] names, if any, and yields
   once, as an observer that writes a file does. *)
let recording_observer ?(gate = fun _name -> None) heard _config observation =
  let name = name_of observation in
  Option.iter Eio.Promise.await (gate name);
  Eio.Fiber.yield ();
  heard := name :: !heard
;;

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
  commit config [ move "claimed"; move "started" ];
  Alcotest.(check (list (pair string string)))
    "each move is heard once, in commit order, with the backlog lock free"
    [ "claimed", "free"; "started", "free" ]
    (List.rev !heard)
;;

let test_a_second_commit_leaves_its_move_to_the_observing_fiber () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let first_started, hear_first = Eio.Promise.create () in
  let first_may_finish, let_first_finish = Eio.Promise.create () in
  with_observer
    (recording_observer heard ~gate:(function
       | "first" ->
         Eio.Promise.resolve hear_first ();
         Some first_may_finish
       | _ -> None))
  @@ fun () ->
  Eio.Fiber.both
    (fun () -> commit config [ move "first" ])
    (fun () ->
       Eio.Promise.await first_started;
       (* The first commit has released the lock and is observing its move.
          A second move of the same Task commits now. *)
       commit config [ move "second" ];
       Alcotest.(check (list string))
         "the second commit returns before either move is observed"
         []
         (List.rev !heard);
       Eio.Promise.resolve let_first_finish ());
  Alcotest.(check (list string))
    "the observing fiber observes the second move after the first"
    [ "first"; "second" ]
    (List.rev !heard)
;;

let test_an_observer_failure_stays_out_of_the_commit () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  with_observer (fun config observation ->
    match name_of observation with
    | "failing" -> failwith "observer failed"
    | _ -> recording_observer heard config observation)
  @@ fun () ->
  (* [commit] fails the test if the failure reaches it. *)
  commit config [ move "failing"; move "after" ];
  Alcotest.(check (list string))
    "the move queued after the failed one is still observed"
    [ "after" ]
    (List.rev !heard)
;;

(* The first commit's own move is observed fine and its fiber is never
   cancelled. The second commit leaves two moves to the emptying fiber, and
   the observer of the first raises a cancellation of its own. *)
let test_a_cancellation_the_observer_raises_is_its_own_failure () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let first_started, hear_first = Eio.Promise.create () in
  let first_may_finish, let_first_finish = Eio.Promise.create () in
  let first_returned = ref false in
  with_observer (fun config observation ->
    match name_of observation with
    | "second" -> raise (Eio.Cancel.Cancelled (Failure "the observer's own cancellation"))
    | _ ->
      recording_observer
        heard
        ~gate:(function
          | "first" ->
            Eio.Promise.resolve hear_first ();
            Some first_may_finish
          | _ -> None)
        config
        observation)
  @@ fun () ->
  with_root_switch (fun () ->
    Eio.Fiber.both
      (fun () ->
         commit config [ move "first" ];
         first_returned := true)
      (fun () ->
         Eio.Promise.await first_started;
         commit config [ move "second"; move "extra" ];
         Eio.Promise.resolve let_first_finish ()));
  Alcotest.(check bool)
    "the first commit returns: the cancellation is not its fiber's"
    true
    !first_returned;
  commit config [ move "third" ];
  Alcotest.(check (list string))
    "the move queued behind the raising one, and the Task's next move, are observed"
    [ "first"; "extra"; "third" ]
    (List.rev !heard)
;;

(* The first commit's fiber is cancelled for real while it waits for its
   move to be observed, and a second commit leaves its move in the same
   queue. *)
let test_a_cancelled_committer_leaves_its_queue_to_the_root_switch () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let first_started, hear_first = Eio.Promise.create () in
  let first_may_finish, let_first_finish = Eio.Promise.create () in
  with_observer
    (recording_observer heard ~gate:(function
       | "first" ->
         Eio.Promise.resolve hear_first ();
         Some first_may_finish
       | _ -> None))
  @@ fun () ->
  with_root_switch (fun () ->
    (match
       Eio.Fiber.first
         (fun () ->
            commit config [ move "first" ];
            `Returned)
         (fun () ->
            Eio.Promise.await first_started;
            `Cancelled)
     with
     | `Returned -> Alcotest.fail "the first commit returned before its move was observed"
     | `Cancelled -> ());
    commit config [ move "second" ];
    Eio.Promise.resolve let_first_finish ());
  Alcotest.(check (list string))
    "both moves are observed after the first commit's fiber was cancelled"
    [ "first"; "second" ]
    (List.rev !heard)
;;

(* The first commit's move is being observed when a second fiber commits two
   more moves of the Task. *)
let test_a_commit_waits_for_its_own_moves_only () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let heard_when_first_returned = ref [] in
  let first_started, hear_first = Eio.Promise.create () in
  let first_may_finish, let_first_finish = Eio.Promise.create () in
  with_observer
    (recording_observer heard ~gate:(function
       | "first" ->
         Eio.Promise.resolve hear_first ();
         Some first_may_finish
       | _ -> None))
  @@ fun () ->
  with_root_switch (fun () ->
    Eio.Fiber.both
      (fun () ->
         commit config [ move "first" ];
         heard_when_first_returned := List.rev !heard)
      (fun () ->
         Eio.Promise.await first_started;
         commit config [ move "second" ];
         commit config [ move "third" ];
         Eio.Promise.resolve let_first_finish ()));
  Alcotest.(check (list string))
    "the first commit returns once its own move is observed"
    [ "first" ]
    !heard_when_first_returned;
  Alcotest.(check (list string))
    "the moves queued after it are observed after it returns"
    [ "first"; "second"; "third" ]
    (List.rev !heard)
;;

(* Domains write it, so it is read and written under a mutex. *)
let heard_on_domains () =
  let mutex = Stdlib.Mutex.create () in
  let heard = ref [] in
  let hear entry = Stdlib.Mutex.protect mutex (fun () -> heard := entry :: !heard) in
  let read () = Stdlib.Mutex.protect mutex (fun () -> List.rev !heard) in
  hear, read
;;

let test_a_move_committed_on_another_domain_is_observed_on_the_owner_domain () =
  with_workspace_env
  @@ fun env config ->
  let owner = Domain.self () in
  let hear, heard = heard_on_domains () in
  with_observer (fun _config observation ->
    Eio.Fiber.yield ();
    hear (name_of observation, Domain.self () = owner))
  @@ fun () ->
  let heard_when_returned =
    with_root_switch (fun () ->
      Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
        commit config [ move "first"; move "second" ];
        heard ()))
  in
  Alcotest.(check (list (pair string bool)))
    "both moves are observed on the owner domain before the commit returns"
    [ "first", true; "second", true ]
    heard_when_returned
;;

exception Server_stopping

(* The root switch is still bound but stopping: it takes no fiber, so the
   committing fiber observes its move itself. This is where a move sent from
   another domain lands when the owner domain takes it as the switch stops. *)
let test_a_commit_made_as_the_root_switch_stops_is_observed_by_its_fiber () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let stopping, stop = Eio.Promise.create () in
  let committed, commit_done = Eio.Promise.create () in
  with_observer (recording_observer heard)
  @@ fun () ->
  Eio.Fiber.both
    (fun () ->
       match
         Eio.Switch.run (fun sw ->
           Masc_test_deps.with_server_root_switch ~sw (fun () ->
             Eio.Switch.fail sw Server_stopping;
             Eio.Promise.resolve stop ();
             Eio.Cancel.protect (fun () -> Eio.Promise.await committed)))
       with
       | () -> Alcotest.fail "the failed root switch returned"
       | exception Server_stopping -> ())
    (fun () ->
       Eio.Promise.await stopping;
       commit config [ move "first" ];
       Alcotest.(check (list string))
         "the move is observed before its commit returns"
         [ "first" ]
         (List.rev !heard);
       Eio.Promise.resolve commit_done ());
  commit config [ move "second" ];
  Alcotest.(check (list string))
    "the Task's next move is observed too"
    [ "first"; "second" ]
    (List.rev !heard)
;;

(* A systhread on the owner domain has no fiber to fork from, so it observes
   its move itself. The workspace keeps its backlog in memory: a filesystem
   lease needs an Eio fiber for its fence, so only the memory backend's lock
   is taken off any fiber. *)
let test_a_commit_off_any_fiber_is_observed_by_its_thread () =
  with_workspace
  @@ fun config ->
  let config =
    { config with Workspace_utils.backend = Workspace_utils.Memory (Backend.Memory.create ()) }
  in
  let hear, heard = heard_on_domains () in
  with_observer (fun _config observation -> hear (name_of observation, true))
  @@ fun () ->
  with_root_switch (fun () ->
    Eio_unix.run_in_systhread (fun () -> commit config [ move "first" ]));
  commit config [ move "second" ];
  Alcotest.(check (list string))
    "the move committed off any fiber and the Task's next move are observed"
    [ "first"; "second" ]
    (List.map fst (heard ()))
;;

let test_without_a_root_switch_a_cancelled_committer_drops_what_it_did_not_observe () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  let blocked_started, hear_blocked = Eio.Promise.create () in
  let never, _never_resolved = Eio.Promise.create () in
  with_observer
    (recording_observer heard ~gate:(function
       | "blocked" ->
         Eio.Promise.resolve hear_blocked ();
         Some never
       | _ -> None))
  @@ fun () ->
  (match
     Eio.Fiber.first
       (fun () ->
          commit config [ move "blocked"; move "queued" ];
          `Returned)
       (fun () ->
          Eio.Promise.await blocked_started;
          `Cancelled)
   with
   | `Returned -> Alcotest.fail "the commit returned while its observer was blocked"
   | `Cancelled -> ());
  commit config [ move "next" ];
  Alcotest.(check (list string))
    "neither move is observed, and the Task's next move does not wait behind them"
    [ "next" ]
    (List.rev !heard)
;;

let test_an_observer_can_commit_a_move_of_the_same_task () =
  with_workspace
  @@ fun config ->
  let heard = ref [] in
  with_observer (fun config observation ->
    let name = name_of observation in
    if String.equal name "outer"
    then (
      commit config [ move "nested" ];
      Alcotest.(check (list string))
        "the nested commit returns before its move is observed"
        []
        (List.rev !heard));
    heard := name :: !heard)
  @@ fun () ->
  commit config [ move "outer" ];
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

(* Runs [f] with [hook] as the hook a cancel runs under the backlog lock,
   then puts the previous one back. *)
let with_cancel_hook hook f =
  let previous = Atomic.exchange Workspace_hooks.hebbian_on_task_cancelled_fn hook in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.hebbian_on_task_cancelled_fn previous)
    f
;;

let cancel config =
  Workspace_task.transition_task_r
    config
    ~agent_name:agent
    ~task_id
    ~action:Masc_domain.Cancel
    ~reason:"stopped"
    ()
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

let test_a_move_is_observed_when_a_hook_after_its_commit_is_cancelled () =
  with_workspace
  @@ fun config ->
  add_task config;
  accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ());
  let in_hook, enter_hook = Eio.Promise.create () in
  with_cancel_hook (fun _config ~agent_name:_ ~active_agents:_ ->
    Eio.Promise.resolve enter_hook ();
    Eio.Fiber.await_cancel ())
  @@ fun () ->
  Alcotest.(check (list (pair string string)))
    "the cancel move committed before the hook is observed"
    [ "cancel", agent ]
    (moves_heard (fun () ->
       with_root_switch (fun () ->
         match
           Eio.Fiber.first
             (fun () ->
                ignore (cancel config);
                `Returned)
             (fun () ->
                Eio.Promise.await in_hook;
                `Cancelled)
         with
         | `Returned -> Alcotest.fail "the cancel returned while its hook waited"
         | `Cancelled -> ())))
;;

let test_a_failing_observer_leaves_a_transition_accepted () =
  with_workspace
  @@ fun config ->
  add_task config;
  accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ());
  let cancel_hooks = ref [] in
  with_cancel_hook (fun _config ~agent_name ~active_agents:_ ->
    cancel_hooks := agent_name :: !cancel_hooks)
  @@ fun () ->
  with_observer (fun _config _observation -> failwith "cancel observer failed")
  @@ fun () ->
  accepted "the transition's result" (cancel config);
  Alcotest.(check (list string)) "the cancel hooks ran" [ agent ] !cancel_hooks
;;

let test_a_failing_observer_leaves_a_recovery_without_post_commit_errors () =
  with_workspace
  @@ fun config ->
  add_task config;
  accepted "claim" (Workspace_task.claim_task_r config ~agent_name:agent ~task_id ());
  let expected_version = (Workspace_backlog.read_backlog config).version in
  with_observer (fun _config _observation -> failwith "release observer failed")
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
      "the observer's failure is not a post-commit error of the recovery"
      []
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
       ~prepare_verification_request:(fun ~task_id:_ ~assignee:_ ~verification_id:_ ~claim:_ ->
         Ok (fun ~task:_ -> Ok ()))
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
            "an observer failure stays out of the commit"
            `Quick
            test_an_observer_failure_stays_out_of_the_commit
        ; Alcotest.test_case
            "a cancellation the observer raises is its own failure"
            `Quick
            test_a_cancellation_the_observer_raises_is_its_own_failure
        ; Alcotest.test_case
            "a cancelled committer leaves its queue to the root switch"
            `Quick
            test_a_cancelled_committer_leaves_its_queue_to_the_root_switch
        ; Alcotest.test_case
            "a commit waits for its own moves only"
            `Quick
            test_a_commit_waits_for_its_own_moves_only
        ; Alcotest.test_case
            "a move committed on another domain is observed on the owner domain"
            `Quick
            test_a_move_committed_on_another_domain_is_observed_on_the_owner_domain
        ; Alcotest.test_case
            "a commit made as the root switch stops is observed by its fiber"
            `Quick
            test_a_commit_made_as_the_root_switch_stops_is_observed_by_its_fiber
        ; Alcotest.test_case
            "a commit off any fiber is observed by its thread"
            `Quick
            test_a_commit_off_any_fiber_is_observed_by_its_thread
        ; Alcotest.test_case
            "without a root switch a cancelled committer drops what it did not observe"
            `Quick
            test_without_a_root_switch_a_cancelled_committer_drops_what_it_did_not_observe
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
            "a move is observed when a hook after its commit is cancelled"
            `Quick
            test_a_move_is_observed_when_a_hook_after_its_commit_is_cancelled
        ; Alcotest.test_case
            "a failing observer leaves a transition accepted"
            `Quick
            test_a_failing_observer_leaves_a_transition_accepted
        ; Alcotest.test_case
            "a failing observer leaves a recovery without post-commit errors"
            `Quick
            test_a_failing_observer_leaves_a_recovery_without_post_commit_errors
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
