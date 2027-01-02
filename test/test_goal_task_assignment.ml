(** [Task.Goal_assignment.set_task_goal].

    Pins the validated backend of the MCP tool [masc_task_set_goal]:
    - an unknown task or unknown goal is a typed error (never a silent no-op),
    - a goalless task links cleanly to an existing goal,
    - a task that already carries a link is rejected (reassignment is a
      deliberate Non-Goal),
    - a finished task ([Done] or [Cancelled]) is rejected, because a link
      carries no timestamp and a task finished before it is linked could not
      be told apart from work done for the goal. *)

open Alcotest
open Masc_domain
open Masc

module Goal_assignment = Masc.Task.Goal_assignment

let with_test_env f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  let tmp_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_set_task_goal_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000.)))
  in
  Unix.mkdir tmp_dir 0o755;
  let config = Workspace.default_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  try
    f config;
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir
  with
  | e ->
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir;
    raise e
;;

let make_goal config ~id =
  match Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~id ~title:("Goal " ^ id)
          ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"m" () with
  | Ok _ -> ()
  | Error error -> failf "Goal upsert %s failed: %s" id (Goal_store.write_error_to_string error)
;;

(* Create a single goalless task and return its minted id. A fresh workspace
   mints sequential ids, so the just-added task is the only backlog entry. *)
let make_unassigned_task config ~title =
  let _ = Masc_test_deps.add_task config ~title ~priority:3 ~description:"" in
  match Workspace.get_tasks_safe config with
  | (t : task) :: _ -> t.id
  | [] -> fail "task was not created"
;;

let make_primary_goal_task_links_path_unwritable config =
  let path = Workspace_goal_index.goal_task_links_path config in
  if Sys.file_exists path && not (Sys.is_directory path) then Sys.remove path;
  if not (Sys.file_exists path) then Unix.mkdir path 0o755
;;

(* The writer always emits {"links": [...]}, so a file that is valid JSON but
   not that shape is damaged. Folding it to [] made a corrupt registry read as
   "this goal has no linked tasks", which is the same answer a healthy empty
   registry gives (#29355). *)
let test_corrupt_links_file_is_not_read_as_empty () =
  with_test_env (fun config ->
    let path = Workspace_goal_index.goal_task_links_path config in
    let oc = open_out path in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () -> output_string oc {|{"links":{"goal-a":[]}}|});
    match Workspace_goal_index.read_goal_task_links_r config with
    | Ok links ->
      failf "a corrupt links file read as %d link(s)" (List.length links)
    | Error msg ->
      check bool
        ("the error names the field: " ^ msg)
        true
        (let needle = "links" in
         let n = String.length needle and h = String.length msg in
         let rec scan i = i + n <= h && (String.sub msg i n = needle || scan (i + 1)) in
         scan 0))
;;

let err_to_string = Goal_assignment.set_task_goal_error_to_string

let test_unknown_task () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    match
      Goal_assignment.set_task_goal config ~task_id:"task-nope" ~goal_id:"goal-a"
    with
    | Error (Goal_assignment.Unknown_task t) ->
      check string "names the missing task" "task-nope" t
    | Ok () -> fail "expected Unknown_task, got Ok"
    | Error other -> failf "expected Unknown_task, got %s" (err_to_string other))
;;

let test_unknown_goal () =
  with_test_env (fun config ->
    let task_id = make_unassigned_task config ~title:"t" in
    match
      Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-nope"
    with
    | Error (Goal_assignment.Unknown_goal g) ->
      check string "names the missing goal" "goal-nope" g
    | Ok () -> fail "expected Unknown_goal, got Ok"
    | Error other -> failf "expected Unknown_goal, got %s" (err_to_string other))
;;

let test_links_goalless_task () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let task_id = make_unassigned_task config ~title:"t" in
    (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error e -> failf "expected Ok, got %s" (err_to_string e));
    let links = Masc_test_deps.goal_links config in
    check
      bool
      "registry records goal-a -> task link"
      true
      (List.exists
         (fun (gid, task_ids) ->
            String.equal gid "goal-a" && List.mem task_id task_ids)
         links))
;;

let test_rejects_reassignment () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    make_goal config ~id:"goal-b";
    let task_id = make_unassigned_task config ~title:"t" in
    (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error e -> failf "first assign should succeed: %s" (err_to_string e));
    match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-b" with
    | Error (Goal_assignment.Already_assigned { task_id = t; existing_goal_ids }) ->
      check string "error names the task" task_id t;
      check (list string) "reports the existing link" [ "goal-a" ] existing_goal_ids
    | Ok () -> fail "expected Already_assigned, got Ok (reassignment must be rejected)"
    | Error other -> failf "expected Already_assigned, got %s" (err_to_string other))
;;

(* Move a backlog task to [status] directly, the way the keeper task outcome
   tests do: the claim and verification paths are not what these cases are
   about. *)
let set_task_status config ~task_id status =
  let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
  Workspace_backlog.write_backlog
    config
    { backlog with
      tasks =
        List.map
          (fun (t : task) ->
             if String.equal t.id task_id then { t with task_status = status } else t)
          backlog.tasks
    }
;;

let goal_has_task links ~goal_id ~task_id =
  List.exists
    (fun (gid, task_ids) -> String.equal gid goal_id && List.mem task_id task_ids)
    links
;;

let replace_goal_rows config transform =
  match Goal_store.load_source config with
  | Goal_store.Available state ->
    (match Goal_store.write_state_result config { state with goals = transform state.goals } with
     | Ok () -> ()
     | Error detail -> failf "could not prepare Goal rows: %s" detail)
  | Goal_store.Uninitialized -> fail "fixture Goal store was not initialized"
  | Goal_store.Unavailable error -> fail (Goal_store.unavailable_to_string error)
;;

let test_assignment_rejects_ambiguous_goal_rows () =
  let cases =
    [ "duplicate", (fun (goal : Goal_store.goal) -> [ goal; goal ])
    ; "canonical and padded", (fun goal -> [ goal; { goal with id = " goal-a " } ])
    ; "padded only", (fun goal -> [ { goal with id = " goal-a " } ])
    ] in
  List.iter (fun (label, rows) ->
    with_test_env (fun config ->
      make_goal config ~id:"goal-a";
      let task_id = make_unassigned_task config ~title:"t" in
      replace_goal_rows config (function
        | [ goal ] -> rows goal
        | _ -> fail "expected one fixture Goal");
      let before = Masc_test_deps.goal_links config in
      (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
       | Error (Goal_assignment.Ambiguous_goal "goal-a") -> ()
       | Error other -> failf "%s: expected Ambiguous_goal, got %s" label (err_to_string other)
       | Ok () -> failf "%s: ambiguous Goal was assigned" label);
      check bool (label ^ ": no link changed") true
        (before = Masc_test_deps.goal_links config))) cases
;;

let test_assignment_rejects_ambiguous_task_rows () =
  let cases =
    [ "duplicate", (fun (task : Masc_domain.task) -> [ task; task ])
    ; "canonical and padded", (fun task -> [ task; { task with id = " " ^ task.id ^ " " } ])
    ; "padded only", (fun task -> [ { task with id = " " ^ task.id ^ " " } ])
    ] in
  List.iter (fun (label, rows) ->
    with_test_env (fun config ->
      make_goal config ~id:"goal-a";
      let task_id = make_unassigned_task config ~title:"t" in
      let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
      let tasks = match backlog.tasks with
        | [task] -> rows task
        | _ -> fail "expected one fixture task" in
      Workspace_backlog.write_backlog config { backlog with tasks };
      let before = Masc_test_deps.goal_links config in
      (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
       | Error (Goal_assignment.Ambiguous_task id) -> check string "names task" task_id id
       | Error other -> failf "%s: expected Ambiguous_task, got %s" label (err_to_string other)
       | Ok () -> failf "%s: ambiguous task was assigned" label);
      check bool (label ^ ": no link changed") true
        (before = Masc_test_deps.goal_links config))) cases
;;

let test_assignment_checks_goal_phase_at_link_write () =
  List.iter (fun phase ->
    with_test_env (fun config ->
      make_goal config ~id:"goal-a";
      let task_id = make_unassigned_task config ~title:"t" in
      replace_goal_rows config (List.map (fun (goal : Goal_store.goal) -> { goal with phase }));
      let before = Masc_test_deps.goal_links config in
      let result = Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" in
      match phase, result with
      | (Goal_phase.Completed | Goal_phase.Dropped),
        Error (Goal_assignment.Goal_closed { goal_id = "goal-a"; phase = actual }) ->
        check bool "reports current Goal phase" true (actual = phase);
        check bool "closed Goal leaves links unchanged" true
          (before = Masc_test_deps.goal_links config)
      | (Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Awaiting_confirmation
        | Goal_phase.Paused _ | Goal_phase.Blocked _), Ok () -> ()
      | _, Error other -> failf "phase %s: %s" (Goal_phase.to_string phase) (err_to_string other)
      | _, Ok () -> failf "closed Goal phase %s was assigned" (Goal_phase.to_string phase)))
    Goal_phase.all
;;

let test_verdict_preserves_suspended_goal () =
  let goal_id = "goal-a" and agent_name = "claude" in
  let ok = function
    | Ok result -> result
    | Error error -> fail (Masc_domain.masc_error_to_string error)
  in
  List.iter (fun phase ->
    with_test_env (fun config ->
      make_goal config ~id:goal_id;
      let task_id = make_unassigned_task config ~title:"linked work" in
      replace_goal_rows config (List.map (fun (goal : Goal_store.goal) -> { goal with phase }));
      (match Goal_assignment.set_task_goal config ~task_id ~goal_id with
       | Error err -> fail (err_to_string err)
       | Ok () -> ());
      ignore (ok (Workspace.claim_task_r config ~agent_name ~task_id ()));
      ignore (ok (Workspace.transition_task_r config ~agent_name ~task_id
        ~action:Submit_for_verification ~notes:"note:review the linked Task"
        ~prepare_verification_request:(fun ~task_id ~assignee ~verification_id ~claim:_ ->
          Ok (fun ~task:_ ->
            Masc.Verification.create_request ~base_path:config.base_path ~request_id:verification_id
              ~task_id ~output:(`Assoc []) ~criteria:[] ~worker:assignee ()
            |> Result.map (fun _ -> ()))) ()));
      let status () =
        match Workspace.get_tasks_safe config with
        | [task] when String.equal task.id task_id -> task.task_status
        | _ -> fail "expected the linked Task"
      in
      let verification_id = match status () with
        | AwaitingVerification { verification_id; _ } -> verification_id
        | _ -> fail "expected a pending verification"
      in
      ignore (ok (Workspace.commit_verdict_r config ~task_id ~verification_id
        ~authority:(Human_operator { operator_id = "reviewer" }) ~verdict:Verdict_approved ()));
      (match status () with
       | Done { assignee; _ } -> check string "approved producer" agent_name assignee
       | _ -> fail "Task was not approved");
      check bool "membership retained" true
        (goal_has_task (Masc_test_deps.goal_links config) ~goal_id ~task_id);
      match Goal_store.find_goal config ~goal_id with
      | Goal_found goal -> check bool "suspension and resume target retained" true (goal.phase = phase)
      | Goal_absent | Store_unavailable _ -> fail "Goal could not be read after Task approval"))
    [Goal_phase.Paused Resume_executing; Goal_phase.Blocked Resume_awaiting_confirmation]
;;

(* Pause after the original snapshot is decoded. The takeover uses
   another fiber and the normal lease duration. No wall clock delays
   select the interleaving. *)
let race_publication stale takeover =
  let read, release_read = Eio.Promise.create () in
  let done_, release_done = Eio.Promise.create () in
  let suspend () =
    Eio.Promise.resolve release_read ();
    Eio.Promise.await done_
  in
  let result, () = Eio.Fiber.pair
    (fun () ->
      let value = stale suspend in
      if not (Eio.Promise.is_resolved read) then fail "stale writer missed the read barrier";
      value)
    (fun () ->
      Eio.Promise.await read;
      takeover ();
      Eio.Promise.resolve release_done ())
  in
  result
;;

let after_backlog_read config suspend f =
  Workspace_backlog.invalidate_backlog_cache config;
  let hook = Workspace_backlog.before_backlog_cache_registration_hook in
  let saved = Atomic.get hook in
  Fun.protect ~finally:(fun () -> Atomic.set hook saved) (fun () ->
    Atomic.set hook (fun () -> Atomic.set hook saved; suspend ());
    f { config with Workspace_utils.lock_expiry_minutes = 0 })
;;

let drop_goal config goal_id =
  match Goal_store.transact_goal config ~goal_id
          (fun goal -> Ok ({goal with phase = Goal_phase.Dropped}, ())) with
  | Ok _ -> ()
  | Error error -> fail (Goal_store.write_error_to_string error)
;;

let test_link_after_takeover close_goal () =
  with_test_env (fun config ->
    let goal_id = "goal-a" in
    make_goal config ~id:goal_id;
    let task_id = make_unassigned_task config ~title:"work" in
    let result = race_publication
      (fun suspend -> after_backlog_read config suspend (fun stale ->
         Goal_assignment.set_task_goal stale ~goal_id ~task_id))
      (fun () ->
        if close_goal then drop_goal config goal_id
        else match Workspace.cancel_task_as_operator_r config ~operator_id:"operator"
                     ~task_id ~reason:"work withdrawn" () with
          | Ok _ -> ()
          | Error e -> fail (Masc_domain.masc_error_to_string e))
    in
    check bool "no stale link" false
      (goal_has_task (Masc_test_deps.goal_links config) ~goal_id ~task_id);
    match result with
    | Error (Goal_assignment.Link_write_failed _) -> ()
    | Error other -> fail (err_to_string other)
    | Ok () -> fail "stale assignment reported success")
;;

let test_goal_after_takeover () =
  with_test_env (fun config ->
    let goal_id = "goal-a" in
    make_goal config ~id:goal_id;
    let stale = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let result = race_publication
      (fun suspend -> Goal_store.transact_goal stale ~goal_id (fun goal ->
        suspend (); Ok ({goal with phase = Goal_phase.Verifying}, ())))
      (fun () -> drop_goal config goal_id)
    in
    check bool "no update from stale Goal" true (Result.is_error result);
    match Goal_store.find_goal config ~goal_id with
    | Goal_found {phase = Goal_phase.Dropped; _} -> ()
    | _ -> fail "takeover did not retain its Goal")
;;

let test_index_after_takeover () =
  with_test_env (fun config ->
    let stale = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let path = Workspace_goal_membership.goal_task_links_lock_path config in
    let first, ready = Eio.Promise.create () in
    let second, took_over = Eio.Promise.create () in
    let done_, finish = Eio.Promise.create () in
    let result, () = Eio.Fiber.pair
      (fun () -> Workspace_utils.with_file_lock stale path (fun () ->
        Eio.Promise.resolve ready ();
        Eio.Promise.await second;
        let result = Workspace_goal_index.write_goal_task_links_result stale ["old", ["task-1"]] in
        Eio.Promise.resolve finish ();
        result))
      (fun () ->
        Eio.Promise.await first;
        Workspace_utils.with_file_lock config path (fun () ->
          match Workspace_goal_index.write_goal_task_links_result config ["new", ["task-2"]] with
          | Error msg -> fail msg
          | Ok () ->
            Eio.Promise.resolve took_over ();
            Eio.Promise.await done_))
    in
    check bool "no update from stale index" true (Result.is_error result);
    check (list (pair string (list string))) "takeover retained"
      ["new", ["task-2"]] (Masc_test_deps.goal_links config);
    let primary = Workspace_goal_index.goal_task_links_path config in
    check bool "recovery matches the current owner" true
      (Yojson.Safe.equal (Yojson.Safe.from_file primary)
         (Yojson.Safe.from_file (primary ^ ".last-good"))))
;;

let test_creation_after_takeover ~batch ~close_goal () =
  with_test_env (fun config ->
    let goal_id = "goal-a" in
    make_goal config ~id:goal_id;
    let seed = make_unassigned_task config ~title:"seed" in
    let create ~validated config title =
      (* The winner acquires only the backlog and index, so the original
         Goal owner remains valid when testing a lost backlog lease. *)
      let batch_create = if validated then Goal_assignment.batch_add_tasks_with_contracts_result
        else Workspace_task.batch_add_tasks_with_contracts_result in
      let single_create = if validated then Goal_assignment.add_task_with_result
        else Workspace_task.add_task_with_result in
      if batch then
        match batch_create config
                [title,3,"",None,Some goal_id; title,3,"",None,Some goal_id] with
        | Ok created -> Ok created.task_ids
        | Error error -> Error (Workspace_task.batch_add_tasks_error_to_string error)
      else
        match single_create config ~goal_id ~title ~priority:3 ~description:"" with
        | Ok created -> Ok [created.task_id]
        | Error error -> Error (Workspace_task.add_task_error_to_string error)
    in
    let winners = ref [] in
    let heard = ref [] in
    let hook = Workspace_hooks.observe_task_created_fn in
    let saved = Atomic.get hook in
    let result = Fun.protect ~finally:(fun () -> Atomic.set hook saved) (fun () ->
      Atomic.set hook (fun _ ~created_by:_ ~task_id ~goal_id:_ -> heard := task_id :: !heard);
      race_publication
        (fun suspend -> after_backlog_read config suspend (fun stale -> create ~validated:true stale "stale"))
        (fun () ->
          if close_goal then drop_goal config goal_id
          else match create ~validated:false config "winner" with
            | Error msg -> fail msg
            | Ok ids -> winners := ids))
    in
    check bool "stale creator refused" true (Result.is_error result);
    let linked = Masc_test_deps.goal_links config
      |> List.assoc_opt goal_id |> Option.value ~default:[] in
    check (list string) "only committed links" !winners (List.sort String.compare linked);
    check (list string) "only committed announcements" !winners (List.rev !heard);
    check (list (pair string string)) "authoritative Tasks"
      ((seed, "seed") :: List.map (fun id -> id, "winner") !winners)
      (Workspace.get_tasks_safe config |> List.map (fun (t : task) -> t.id, t.title)
       |> List.sort compare))
;;

let finished_statuses =
  [ ( "done"
    , Done { assignee = "claude"; completed_at = "2026-09-01T00:00:00Z"; notes = None } )
  ; ( "cancelled"
    , Cancelled
        { cancelled_by = "claude"; cancelled_at = "2026-09-01T00:00:00Z"; reason = Some "test" } )
  ]
;;

let test_rejects_finished_task () =
  List.iter
    (fun (label, status) ->
       with_test_env (fun config ->
         make_goal config ~id:"goal-a";
         let task_id = make_unassigned_task config ~title:"t" in
         set_task_status config ~task_id status;
         (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
          | Error (Goal_assignment.Task_finished { task_id = t; status = s }) ->
            check string (label ^ ": names the task") task_id t;
            check string (label ^ ": names the status") label (task_status_to_string s)
          | Ok () -> failf "a %s task was linked to a goal" label
          | Error other -> failf "expected Task_finished, got %s" (err_to_string other));
         check
           bool
           (label ^ ": no link was written")
           false
           (goal_has_task
              (Masc_test_deps.goal_links config)
              ~goal_id:"goal-a"
              ~task_id)))
    finished_statuses
;;

(* The status check runs before the link is read, so a finished task that
   already has a link is refused as finished. *)
let test_finished_task_with_a_link_is_refused_as_finished () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    make_goal config ~id:"goal-b";
    let task_id = make_unassigned_task config ~title:"t" in
    (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error e -> failf "first assign should succeed: %s" (err_to_string e));
    set_task_status config ~task_id (List.assoc "done" finished_statuses);
    match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-b" with
    | Error (Goal_assignment.Task_finished { task_id = t; _ }) ->
      check string "names the task" task_id t
    | Ok () -> fail "a finished task was linked to a second goal"
    | Error other -> failf "expected Task_finished, got %s" (err_to_string other))
;;

let test_links_an_unfinished_task_in_every_open_status () =
  let started_at = "2026-09-01T00:00:00Z" in
  let open_statuses =
    [ "claimed", Claimed { assignee = "claude"; claimed_at = started_at }
    ; "in_progress", InProgress { assignee = "claude"; started_at }
    ; ( "awaiting_verification"
      , AwaitingVerification
          { assignee = "claude"
          ; started_at
          ; submitted_at = "2026-09-01T01:00:00Z"
          ; verification_id = "verification-1"
          } )
    ]
  in
  List.iter
    (fun (label, status) ->
       with_test_env (fun config ->
         make_goal config ~id:"goal-a";
         let task_id = make_unassigned_task config ~title:"t" in
         set_task_status config ~task_id status;
         match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
         | Ok () -> ()
         | Error e -> failf "a %s task should link: %s" label (err_to_string e)))
    open_statuses
;;

let contains ~affix s =
  let n = String.length affix
  and h = String.length s in
  let rec scan i = i + n <= h && (String.equal (String.sub s i n) affix || scan (i + 1)) in
  scan 0
;;

(* What a keeper sees: the tool answers a workflow rejection that names the
   task and why, and nothing is linked. *)
let test_set_goal_tool_rejects_a_finished_task () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let task_id = make_unassigned_task config ~title:"t" in
    set_task_status
      config
      ~task_id
      (Done { assignee = "claude"; completed_at = "2026-09-01T00:00:00Z"; notes = None });
    let ctx = { Task.Tool.config; agent_name = "claude"; sw = None } in
    (match
       Task.Tool.dispatch
         ~read_review:Masc.Verifier_review_publication.read_confirmed
         ctx
         ~name:"masc_task_set_goal"
         ~args:(`Assoc [ "task_id", `String task_id; "goal_id", `String "goal-a" ])
     with
     | Some (Tool_result.Failed { class_ = Tool_result.Workflow_rejection; message; _ }) ->
       check bool "the message names the task" true (contains ~affix:task_id message);
       check bool "the message names the status" true (contains ~affix:"done" message)
     | Some (Tool_result.Failed { class_; message; _ }) ->
       failf
         "expected Workflow_rejection, got %s: %s"
         (Tool_result.tool_failure_class_to_string class_)
         message
     | Some (Tool_result.Completed _ | Tool_result.Deferred _) ->
       fail "the tool linked a finished task"
     | None -> fail "masc_task_set_goal was not dispatched");
    check
      bool
      "no link was written"
      false
      (goal_has_task
         (Masc_test_deps.goal_links config)
         ~goal_id:"goal-a"
         ~task_id))
;;

let test_set_goal_tool_checks_expected_workspace_before_linking () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let task_id = make_unassigned_task config ~title:"workspace bound" in
    let ctx = { Task.Tool.config; agent_name = "claude"; sw = None } in
    let base = Unix.realpath config.base_path in
    let root = Unix.realpath (Workspace.masc_dir config) in
    let expected base_path =
      `Assoc [ "base_path", `String base_path; "masc_root", `String root ]
    in
    let call extra =
      Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
        ctx ~name:"masc_task_set_goal"
        ~args:(`Assoc ([ "task_id", `String task_id; "goal_id", `String "goal-a" ] @ extra))
    in
    let refused =
      [ [ "expected_workspace", expected (base ^ "-replacement") ]
      ; [ "expected_workspace", `String "invalid" ]
      ; [ "expected_workspace", expected base; "expected_workspace", expected base ]
      ]
    in
    List.iter
      (fun extra ->
        (match call extra with
         | Some (Tool_result.Failed { class_ = Tool_result.Workflow_rejection; _ }) -> ()
         | _ -> fail "invalid workspace was not rejected before assignment");
        check bool "refusal did not write a link" false
          (goal_has_task (Masc_test_deps.goal_links config)
             ~goal_id:"goal-a" ~task_id))
      refused;
    (match call [ "expected_workspace", expected base ] with
     | Some (Tool_result.Completed _) -> ()
     | _ -> fail "the matching workspace did not allow assignment");
    check bool "matching workspace linked the task" true
      (goal_has_task (Masc_test_deps.goal_links config)
         ~goal_id:"goal-a" ~task_id))
;;

let test_assignment_reports_goal_link_write_failure () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let task_id = make_unassigned_task config ~title:"t" in
    make_primary_goal_task_links_path_unwritable config;
    match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
    | Error (Goal_assignment.Link_write_failed msg) ->
      check bool "failure message is populated" true (String.length msg > 0)
    | Ok () -> fail "expected Link_write_failed, got Ok"
    | Error other -> failf "expected Link_write_failed, got %s" (err_to_string other))
;;

let test_assignment_rejects_recovered_task_snapshot () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let task_id = make_unassigned_task config ~title:"t" in
    Out_channel.with_open_text (Workspace.backlog_path config) (fun oc ->
      output_string oc "{\"tasks\":[],\"last_updated\":\"now\",\"version\":0}");
    match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
    | Error (Goal_assignment.Backlog_read_failed _) -> ()
    | Ok () -> fail "recovered task snapshot authorized a goal-link mutation"
    | Error other -> failf "expected Backlog_read_failed, got %s" (err_to_string other))
;;

let file_bytes path =
  if Sys.file_exists path then Some (In_channel.with_open_bin path In_channel.input_all)
  else None
;;

let corrupt path = Out_channel.with_open_text path (fun oc -> output_string oc "{broken")

let test_goal_source_failure_blocks_all_bindings () =
  List.iter (fun corrupt_mirror ->
    with_test_env (fun config ->
      make_goal config ~id:"goal-a";
      let task_id = make_unassigned_task config ~title:"existing" in
      let primary = Goal_store.goals_path config in
      let recovery = primary ^ ".last-good" in
      let links_path = Workspace_goal_index.goal_task_links_path config in
      let backlog_path = Workspace.backlog_path config in
      let before_links = file_bytes links_path in
      let before_backlog = file_bytes backlog_path in
      check bool "valid recovery exists before corruption" true (Sys.file_exists recovery);
      corrupt primary;
      if corrupt_mirror then corrupt recovery
      else (
        (* A mirror that still decodes is reported as evidence of
           the drift and is never served as the Goal. *)
        match Goal_store.find_goal config ~goal_id:"goal-a" with
        | Goal_store.Store_unavailable
            { mirror = Goal_store.Mirror_decodes { goal_count = 1; _ }; _ } -> ()
        | Goal_store.Store_unavailable u ->
          fail ("valid mirror was not reported as decoding: " ^ Goal_store.unavailable_to_string u)
        | Goal_store.Goal_found _ -> fail "a corrupt primary served the mirror as the Goal"
        | Goal_store.Goal_absent -> fail "a corrupt primary read as an absent Goal");
      (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
       | Error (Goal_assignment.Goal_source_unavailable _) -> ()
       | Error e -> fail (err_to_string e)
       | Ok () -> fail "damaged primary authorized assignment");
      (match Goal_assignment.add_task_with_result ~goal_id:"goal-a" config
         ~title:"new" ~priority:3 ~description:"bound" with
       | Error (Workspace_task.Goal_source_unavailable _) -> ()
       | Error e -> fail (Workspace_task.add_task_error_to_string e)
       | Ok _ -> fail "damaged primary authorized task creation");
      (match Goal_assignment.batch_add_tasks_with_contracts_result config
         ["goalless",3,"",None,None; "bound",3,"",None,Some "goal-a"] with
       | Error (Workspace_task.Batch_goal_source_unavailable _) -> ()
       | Error e -> fail (Workspace_task.batch_add_tasks_error_to_string e)
       | Ok _ -> fail "damaged primary authorized partial batch");
      check (option string) "backlog bytes unchanged" before_backlog (file_bytes backlog_path);
      check (option string) "link bytes unchanged" before_links (file_bytes links_path);
      (match Goal_assignment.add_task_with_result config
         ~title:"independent" ~priority:3 ~description:"goalless" with
       | Ok _ -> ()
       | Error e -> fail (Workspace_task.add_task_error_to_string e));
      (match Goal_assignment.batch_add_tasks_with_contracts_result config
         ["independent batch",3,"",None,None] with
       | Ok _ -> ()
       | Error e -> fail (Workspace_task.batch_add_tasks_error_to_string e))))
    [false; true]
;;

(* [masc_add_task] with a goal_id on a store this build cannot
   read answers the same envelope as the goal tools, as structured data and
   as the message, with class [Dependency_unavailable]; nothing is written. *)
let test_add_task_tool_projects_unavailable_envelope () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let primary = Goal_store.goals_path config in
    let backlog_path = Workspace.backlog_path config in
    let links_path = Workspace_goal_index.goal_task_links_path config in
    let before_backlog = file_bytes backlog_path in
    let before_links = file_bytes links_path in
    corrupt primary;
    let ctx = { Task.Tool.config; agent_name = "claude"; sw = None } in
    let result = Task.Tool.handle_add_task ~tool_name:"masc_add_task" ~start_time:(Tool_timing.start ()) ctx
        (`Assoc [ "title", `String "bound"; "goal_id", `String "goal-a" ]) in
    (match result with
     | (Tool_result.Failed { class_ = Tool_result.Dependency_unavailable; message; _ } as failure) ->
       let data = Tool_result.data failure in
       let open Yojson.Safe.Util in
       check bool "ok is false" false (member "ok" data |> to_bool);
       check string "error_code" "goal_store_unavailable" (member "error_code" data |> to_string);
       check string "reason" "not_json" (member "reason" data |> to_string);
       check string "field" "null" (Yojson.Safe.to_string (member "field" data));
       check string "file" primary (member "file" data |> to_string);
       check string "mirror.status" "mirror_decodes"
         (member "mirror" data |> member "status" |> to_string);
       check int "mirror.goal_count" 1 (member "mirror" data |> member "goal_count" |> to_int);
       check string "reset_step" "reset_goal_store" (member "reset_step" data |> to_string);
       check string "message is the serialized envelope" (Yojson.Safe.to_string data) message
     | Tool_result.Failed { class_; message; _ } ->
       failf "expected Dependency_unavailable, got %s: %s"
         (Tool_result.tool_failure_class_to_string class_) message
     | Tool_result.Completed _ | Tool_result.Deferred _ ->
       fail "damaged primary authorized task creation");
    check (option string) "backlog bytes unchanged" before_backlog (file_bytes backlog_path);
    check (option string) "link bytes unchanged" before_links (file_bytes links_path))
;;

let test_unknown_goal_batch_has_no_partial_write () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let before = file_bytes (Workspace.backlog_path config) in
    let links = file_bytes (Workspace_goal_index.goal_task_links_path config) in
    (match Goal_assignment.batch_add_tasks_with_contracts_result config
      ["valid",3,"",None,Some "goal-a"; "missing",3,"",None,Some "missing"] with
     | Error (Workspace_task.Batch_unknown_goal "missing") -> ()
     | Error e -> fail (Workspace_task.batch_add_tasks_error_to_string e)
     | Ok _ -> fail "batch linked a missing Goal");
    check (option string) "no partial backlog" before (file_bytes (Workspace.backlog_path config));
    check (option string) "no partial links" links (file_bytes (Workspace_goal_index.goal_task_links_path config)))
;;

let test_creation_rejects_ambiguous_goal_rows () =
  let cases =
    [ "duplicate", (fun (goal : Goal_store.goal) -> [ goal; goal ])
    ; "canonical and padded", (fun goal -> [ goal; { goal with id = " goal-a " } ])
    ; "padded only", (fun goal -> [ { goal with id = " goal-a " } ])
    ] in
  List.iter (fun (label, rows) ->
    with_test_env (fun config ->
      make_goal config ~id:"goal-a";
      make_goal config ~id:"goal-b";
      replace_goal_rows config (List.concat_map (fun (goal : Goal_store.goal) ->
        if String.equal goal.id "goal-a" then rows goal else [goal]));
      let backlog_path = Workspace.backlog_path config in
      let links_path = Workspace_goal_index.goal_task_links_path config in
      let before_backlog = file_bytes backlog_path in
      let before_links = file_bytes links_path in
      (match Goal_assignment.add_task_with_result ~goal_id:"goal-a" config
        ~title:"single" ~priority:3 ~description:"" with
       | Error (Workspace_task.Ambiguous_goal "goal-a") -> ()
       | Error error -> failf "%s: %s" label (Workspace_task.add_task_error_to_string error)
       | Ok _ -> failf "%s: created a Task for an ambiguous Goal" label);
      (match Goal_assignment.batch_add_tasks_with_contracts_result config
        ["valid",3,"",None,Some "goal-b"; "ambiguous",3,"",None,Some "goal-a"] with
       | Error (Workspace_task.Batch_ambiguous_goal "goal-a") -> ()
       | Error error -> failf "%s: %s" label (Workspace_task.batch_add_tasks_error_to_string error)
       | Ok _ -> failf "%s: batch created a Task for an ambiguous Goal" label);
      check (option string) (label ^ ": backlog unchanged") before_backlog (file_bytes backlog_path);
      check (option string) (label ^ ": links unchanged") before_links (file_bytes links_path))) cases
;;

let test_creation_checks_goal_phase_at_link_write () =
  List.iter (fun phase ->
    with_test_env (fun config ->
      make_goal config ~id:"goal-a";
      make_goal config ~id:"goal-b";
      replace_goal_rows config (List.map (fun (goal : Goal_store.goal) ->
        if String.equal goal.id "goal-a" then { goal with phase } else goal));
      let backlog_path = Workspace.backlog_path config in
      let links_path = Workspace_goal_index.goal_task_links_path config in
      let before_backlog = file_bytes backlog_path in
      let before_links = file_bytes links_path in
      let single = Goal_assignment.add_task_with_result ~goal_id:"goal-a" config
        ~title:"single" ~priority:3 ~description:"" in
      let batch = Goal_assignment.batch_add_tasks_with_contracts_result config
        ["valid",3,"",None,Some "goal-b"; "phase",3,"",None,Some "goal-a"] in
      match phase with
      | Goal_phase.Completed | Goal_phase.Dropped ->
        check bool "single creation reports the closed Goal" true
          (single = Error (Workspace_task.Goal_closed "goal-a"));
        check bool "batch creation reports the closed Goal" true
          (batch = Error (Workspace_task.Batch_goal_closed "goal-a"));
        check (option string) "closed Goal leaves backlog unchanged" before_backlog (file_bytes backlog_path);
        check (option string) "closed Goal leaves links unchanged" before_links (file_bytes links_path)
      | Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Awaiting_confirmation
      | Goal_phase.Paused _ | Goal_phase.Blocked _ ->
        (match single, batch with
         | Ok created, Ok created_batch ->
           let links = Masc_test_deps.goal_links config in
           check bool "single Task links to the open Goal" true
             (goal_has_task links ~goal_id:"goal-a" ~task_id:created.task_id);
           (match created_batch.task_ids with
            | [valid_id; phase_id] ->
              check bool "first batch Task links to its Goal" true
                (goal_has_task links ~goal_id:"goal-b" ~task_id:valid_id);
              check bool "second batch Task links to the open Goal" true
                (goal_has_task links ~goal_id:"goal-a" ~task_id:phase_id)
            | [] | [_] | _ :: _ :: _ :: _ -> fail "batch did not return two Tasks")
         | Error error, _ -> failf "phase %s: %s" (Goal_phase.to_string phase)
             (Workspace_task.add_task_error_to_string error)
         | Ok _, Error error -> failf "phase %s: %s" (Goal_phase.to_string phase)
             (Workspace_task.batch_add_tasks_error_to_string error))))
    Goal_phase.all
;;

(* The broadcast of a creation goes out, and observers hear of each Task with
   the Goal it is linked to, after the creation has released the Goal lock and
   the backlog lock. A title can name a Keeper, and delivery to that Keeper may
   wait for somebody who needs one of those locks. *)
let test_creation_is_announced_after_its_locks () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let lock_free path =
      match Workspace_utils_ops.try_with_file_lock config path (fun () -> ()) with
      | Workspace_utils_ops.Lock_acquired () -> "free"
      | Workspace_utils_ops.Lock_contended -> "held"
      | Workspace_utils_ops.Lock_unavailable detail -> "unavailable: " ^ detail
    in
    (* The probe sees a lock this fiber holds, so "free" below means released. *)
    List.iter (fun (name, path) ->
      check string ("the probe sees a held " ^ name) "held"
        (Workspace_utils_ops.with_file_lock config path (fun () -> lock_free path)))
      [ "Goal lock", Goal_store.goals_path config
      ; "backlog lock", Workspace_backlog.backlog_lock_path config ];
    let heard = ref [] in
    let hear event =
      heard :=
        Printf.sprintf "%s goal-lock=%s backlog-lock=%s" event
          (lock_free (Goal_store.goals_path config))
          (lock_free (Workspace_backlog.backlog_lock_path config))
        :: !heard
    in
    let saved = Atomic.get Workspace_hooks.observe_task_created_fn in
    let saved_mention =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun (delivery : Workspace_broadcast.broadcast_delivery) ->
          hear ("broadcast to " ^ Option.value ~default:"nobody" delivery.mention);
          Workspace_broadcast.Accepted)
    in
    Fun.protect
      ~finally:(fun () ->
        Workspace_broadcast.set_on_broadcast_mention saved_mention;
        Atomic.set Workspace_hooks.observe_task_created_fn saved)
      (fun () ->
        Atomic.set Workspace_hooks.observe_task_created_fn
          (fun _config ~created_by:_ ~task_id ~goal_id ->
            hear
              (Printf.sprintf "%s goal=%s" task_id (Option.value ~default:"none" goal_id)));
        let single =
          match Goal_assignment.add_task_with_result ~goal_id:"goal-a" config
                  ~title:"single for @reader" ~priority:3 ~description:"" with
          | Ok created -> created.task_id
          | Error error -> failf "single: %s" (Workspace_task.add_task_error_to_string error)
        in
        let batch =
          match Goal_assignment.batch_add_tasks_with_contracts_result config
                  ["linked",3,"",None,Some "goal-a"; "loose",3,"",None,None] with
          | Ok created -> created.task_ids
          | Error error ->
            failf "batch: %s" (Workspace_task.batch_add_tasks_error_to_string error)
        in
        let heard_as task_id goal =
          Printf.sprintf "%s goal=%s goal-lock=free backlog-lock=free" task_id goal
        in
        match batch with
        | [linked; loose] ->
          check (list string) "each Task is announced once, after both locks"
            [ "broadcast to reader goal-lock=free backlog-lock=free"
            ; heard_as single "goal-a"
            ; "broadcast to nobody goal-lock=free backlog-lock=free"
            ; heard_as linked "goal-a"
            ; heard_as loose "none"
            ]
            (List.rev !heard)
        | [] | [_] | _ :: _ :: _ :: _ -> fail "batch did not return two Tasks"))
;;

(* The Task is saved before anybody hears of it. A caller that is told the
   creation failed creates it again. *)
let test_a_saved_task_is_created_although_its_broadcast_fails () =
  with_test_env (fun config ->
    let saved =
      Workspace_broadcast.For_testing.replace_write_json_commit
        (fun _config _path _json -> raise (Sys_error "the message store is gone"))
    in
    let single, batch =
      Fun.protect
        ~finally:(fun () ->
          let (_ : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t ->
              (Workspace_utils.write_json_commit, string) result) =
            Workspace_broadcast.For_testing.replace_write_json_commit saved
          in
          ())
        (fun () ->
          let single =
            Workspace_task.add_task_with_result config ~title:"single" ~priority:3
              ~description:""
          in
          let batch =
            Workspace_task.batch_add_tasks_with_contracts_result config
              ["first",3,"",None,None; "second",3,"",None,None]
          in
          single, batch)
    in
    let created =
      match single, batch with
      | Ok single, Ok batch -> single.task_id :: batch.task_ids
      | Error error, _ -> failf "single: %s" (Workspace_task.add_task_error_to_string error)
      | _, Error error -> failf "batch: %s" (Workspace_task.batch_add_tasks_error_to_string error)
    in
    check (list string) "the caller is told of every saved Task"
      (Workspace.get_tasks_safe config |> List.map (fun (t : task) -> t.id)
       |> List.sort String.compare)
      (List.sort String.compare created))
;;

let test_creation_tools_store_the_requested_priority () =
  with_test_env (fun config ->
    let ctx = { Task.Tool.config; agent_name = "claude"; sw = None } in
    let single item =
      Task.Tool.handle_add_task ~tool_name:"masc_add_task"
        ~start_time:(Tool_timing.start ()) ctx item
    in
    let batch items =
      Task.Tool.handle_batch_add_tasks ~tool_name:"masc_batch_add_tasks"
        ~start_time:(Tool_timing.start ()) ctx (`Assoc ["tasks", `List items])
    in
    let item title priority = `Assoc ["title", `String title; "priority", priority] in
    check bool "single accepted" true
      (Tool_result.is_success (single (item "one" (`Float 2.0))));
    check bool "single without a priority" true
      (Tool_result.is_success (single (`Assoc ["title", `String "one-default"])));
    check bool "batch accepted" true
      (Tool_result.is_success (batch [item "many" (`Float 2.0); `Assoc ["title", `String "default"]]));
    let priorities () =
      let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
      List.map (fun (t : task) -> t.title, t.priority) backlog.tasks
      |> List.sort Stdlib.compare
    in
    let declared name property_names =
      let open Yojson.Safe.Util in
      let schema = (Tool_definition_embedded.schema name).Masc_domain.input_schema in
      List.fold_left (fun value key -> member key value) schema property_names
      |> member "properties" |> member "priority" |> member "default" |> to_int
    in
    let expected =
      [ "default", declared "masc_batch_add_tasks" ["properties"; "tasks"; "items"]
      ; "many", 2
      ; "one", 2
      ; "one-default", declared "masc_add_task" []
      ]
    in
    check (list (pair string int)) "single and batch store the same integer" expected (priorities ());
    let refused = batch [item "valid first" (`Int 1); item "fractional" (`Float 2.5)] in
    check bool "batch rejects invalid input" true
      (Tool_result.failure_class refused = Some Tool_result.Workflow_rejection);
    check (list (pair string int)) "no partial batch write" expected (priorities ()))
;;

let test_creation_tools_reject_closed_goal_without_writes () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    make_goal config ~id:"goal-b";
    replace_goal_rows config (List.map (fun (goal : Goal_store.goal) ->
      if String.equal goal.id "goal-a" then { goal with phase = Goal_phase.Completed } else goal));
    let backlog_path = Workspace.backlog_path config in
    let links_path = Workspace_goal_index.goal_task_links_path config in
    let before_backlog = file_bytes backlog_path in
    let before_links = file_bytes links_path in
    let ctx = { Task.Tool.config; agent_name = "claude"; sw = None } in
    let single = Task.Tool.handle_add_task ~tool_name:"masc_add_task" ~start_time:(Tool_timing.start ()) ctx
      (`Assoc ["title", `String "single"; "goal_id", `String "goal-a"]) in
    let item title goal_id = `Assoc ["title", `String title; "goal_id", `String goal_id] in
    let batch = Task.Tool.handle_batch_add_tasks ~tool_name:"masc_batch_add_tasks" ~start_time:(Tool_timing.start ()) ctx
      (`Assoc ["tasks", `List [item "valid" "goal-b"; item "closed" "goal-a"]]) in
    List.iter (function
      | Tool_result.Failed _ as failure ->
        (match Tool_result.failure_class failure with
         | Some Tool_result.Workflow_rejection -> ()
         | Some class_ ->
           failf "expected workflow rejection, got %s: %s"
             (Tool_result.tool_failure_class_to_string class_)
             (Tool_result.message failure)
         | None -> fail "expected workflow rejection, got unclassified failure")
      | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "closed Goal accepted Task creation")
      [single; batch];
    check (option string) "tool refusals leave backlog unchanged" before_backlog (file_bytes backlog_path);
    check (option string) "tool refusals leave links unchanged" before_links (file_bytes links_path))
;;

(* A caller repeats or reports a failed call by what it says about the write.
   A refusal comes before any write and says so. A save that did not finish may
   have written and does not claim otherwise. None of the three here stops while
   a file is being written. *)
let test_task_tools_say_whether_a_failure_came_before_the_write () =
  with_test_env (fun config ->
    List.iter (fun id -> make_goal config ~id) [ "goal-a"; "goal-b"; "goal-closed"; "goal-twice" ];
    replace_goal_rows config (List.concat_map (fun (goal : Goal_store.goal) ->
      match goal.id with
      | "goal-closed" -> [ { goal with phase = Goal_phase.Completed } ]
      | "goal-twice" -> [ goal; goal ]
      | _ -> [ goal ]));
    let add title = (Masc_test_deps.add_task config ~title ~priority:3 ~description:"").task_id in
    let open_task = add "open" in
    let linked = add "linked" in
    let finished = add "finished" in
    let twice = add "twice" in
    (match Goal_assignment.set_task_goal config ~task_id:linked ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error error -> fail (err_to_string error));
    set_task_status config ~task_id:finished
      (Done { assignee = "claude"; completed_at = "2026-09-01T00:00:00Z"; notes = None });
    let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
    Workspace_backlog.write_backlog config
      { backlog with
        tasks =
          List.concat_map
            (fun (t : task) -> if String.equal t.id twice then [ t; t ] else [ t ])
            backlog.tasks
      };
    let ctx = { Task.Tool.config; agent_name = "claude"; sw = None } in
    let failure label name fields =
      match
        Task.Tool.dispatch ~read_review:Masc.Verifier_review_publication.read_confirmed
          ctx ~name ~args:(`Assoc fields)
      with
      | Some (Tool_result.Failed { class_; effect_disposition; message; _ }) ->
        class_, effect_disposition, message
      | Some (Tool_result.Completed _ | Tool_result.Deferred _) -> failf "%s: the call succeeded" label
      | None -> failf "%s: %s was not dispatched" label name
    in
    let create = "masc_add_task" and assign = "masc_task_set_goal" in
    let elsewhere =
      "expected_workspace", `Assoc [ "base_path", `String "/elsewhere"; "masc_root", `String "/elsewhere/.masc" ]
    in
    let text key value = key, `String value in
    let titled fields = text "title" "refused" :: fields in
    let pair task_id goal_id = [ text "task_id" task_id; text "goal_id" goal_id ] in
    let backlog_path = Workspace.backlog_path config in
    let links_path = Workspace_goal_index.goal_task_links_path config in
    let before_backlog = file_bytes backlog_path in
    let before_links = file_bytes links_path in
    List.iter
      (fun (label, name, fields, reason) ->
         let class_, effect_disposition, message = failure label name fields in
         check bool (label ^ ": " ^ message) true (contains ~affix:reason message);
         check bool (label ^ ": refused") true (class_ = Tool_result.Workflow_rejection);
         check bool (label ^ ": before the write") true
           (effect_disposition = Tool_result.Proven_pre_effect))
      [ "create elsewhere", create, titled [ elsewhere ], "workspace precondition failed"
      ; "create with an unknown argument", create, titled [ text "owner" "x" ], "Unknown argument"
      ; "create without a title", create, [ text "title" " " ], "title cannot be empty"
      ; "create with a bad priority", create, titled [ "priority", `Int 9 ], "Priority must be"
      ; "create with a bad contract", create, titled [ text "contract" "x" ], "Invalid contract"
      ; ( "create with a bad request id", create, titled [ "creation_request_id", `Int 3 ]
        , "creation_request_id" )
      ; "create under no Goal", create, titled [ text "goal_id" "goal-none" ], "Unknown goal_id"
      ; "create under two rows", create, titled [ text "goal_id" "goal-twice" ], "ambiguous ID"
      ; "create under a closed Goal", create, titled [ text "goal_id" "goal-closed" ], "completed or dropped"
      ; ( "create after no Task", create, titled [ text "predecessor_task_id" "task-999" ]
        , "Unknown predecessor_task_id" )
      ; ( "create after an open Task", create, titled [ text "predecessor_task_id" open_task ]
        , "requires a terminal" )
      ; "create after two rows", create, titled [ text "predecessor_task_id" twice ], twice
      ; "assign elsewhere", assign, elsewhere :: pair open_task "goal-a", "workspace precondition failed"
      ; "assign with an unknown argument", assign, text "owner" "x" :: pair open_task "goal-a", "Unknown argument"
      ; "assign no Task id", assign, pair " " "goal-a", "task_id is required"
      ; "assign no Goal id", assign, pair open_task " ", "goal_id is required"
      ; "assign a missing Task", assign, pair "task-999" "goal-a", "unknown task"
      ; "assign two rows", assign, pair twice "goal-a", "ambiguous ID"
      ; "assign to no Goal", assign, pair open_task "goal-none", "unknown goal"
      ; "assign to two rows", assign, pair open_task "goal-twice", "ambiguous ID"
      ; "assign to a closed Goal", assign, pair open_task "goal-closed", "new work cannot be linked"
      ; "assign a finished Task", assign, pair finished "goal-a", "finished task"
      ; "assign a linked Task", assign, pair linked "goal-b", "already assigned"
      ];
    check (option string) "refusals leave the backlog unchanged" before_backlog (file_bytes backlog_path);
    check (option string) "refusals leave the links unchanged" before_links (file_bytes links_path);
    let unknown label name fields reason =
      let class_, effect_disposition, message = failure label name fields in
      check bool (label ^ ": " ^ message) true (contains ~affix:reason message);
      check bool (label ^ ": a failure") true (class_ = Tool_result.Runtime_failure);
      check bool (label ^ ": the write is not ruled out") true
        (effect_disposition = Tool_result.Effect_outcome_unknown)
    in
    let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
    Workspace_utils.write_json config backlog_path (backlog_to_yojson { backlog with version = max_int });
    unknown "create without a revision left" create (titled []) "Error writing backlog";
    make_primary_goal_task_links_path_unwritable config;
    unknown "create without a link file" create (titled [ text "goal_id" "goal-a" ]) "Error linking task to goal";
    unknown "assign without a link file" assign (pair open_task "goal-a") "failed to persist task goal link")
;;

(* Exercise the authority primitive with a real dependent backlog/link write.
   The delete is submitted while membership is held; its completion must follow
   the dependent commit. Promises determine order without sleep-based races. *)
let test_delete_and_binding_share_membership_lock () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let events = ref [] in
    let held, hold = Eio.Promise.create () in
    let submitted, submit = Eio.Promise.create () in
    let deletion, deleted = Eio.Promise.create () in
    Eio.Switch.run (fun sw ->
      (* Forked before the lock is taken: a fiber that its holder forks counts
         as the holder. *)
      Eio.Fiber.fork ~sw (fun () ->
        Eio.Promise.await held;
        Eio.Promise.resolve submit ();
        let result = Goal_store.delete_goal config ~goal_id:"goal-a" in
        events := !events @ ["deleted"];
        Eio.Promise.resolve deleted result);
      let result = Goal_store.with_existing_goals config ~goal_ids:["goal-a"] (fun () ->
        Eio.Promise.resolve hold ();
        Eio.Promise.await submitted;
        Eio.Fiber.yield ();
        let created = Workspace_task.add_task_with_result ~goal_id:"goal-a" config
          ~title:"bound before deletion" ~priority:3 ~description:"" in
        events := !events @ ["bound"];
        created) in
      (match result with
       | Ok (Ok _) -> ()
       | _ -> fail "binding failed while holding Goal membership");
      (match Eio.Promise.await deletion with
       | Ok Goal_store.Deleted -> ()
       | _ -> fail "Goal deletion did not complete cleanly"));
    check (list string) "commit precedes deletion" ["bound";"deleted"] !events;
    check (list (pair string (list string))) "deleted Goal has no links" []
      (Masc_test_deps.goal_links config);
    (match Goal_assignment.add_task_with_result ~goal_id:"goal-a" config
      ~title:"after deletion" ~priority:3 ~description:"" with
     | Error (Workspace_task.Unknown_goal "goal-a") -> ()
     | _ -> fail "binding after deletion must reject the missing Goal"))
;;

let test_whitespace_padded_ids_are_trimmed_before_lookup () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    let task_id = make_unassigned_task config ~title:"trimmed assignment" in
    (match
       Goal_assignment.set_task_goal config
         ~task_id:("  " ^ task_id ^ "  ")
         ~goal_id:"  goal-a  "
     with
     | Ok () -> ()
     | Error err -> failf "expected trimmed IDs to link cleanly, got %s" (err_to_string err));
    check (option (list string)) "canonical goal id resolves linked task"
      (Some [ task_id ])
      (List.assoc_opt "goal-a" (Masc_test_deps.goal_links config)))
;;

let test_same_goal_reassignment_is_idempotent () =
  with_test_env (fun config ->
    make_goal config ~id:"goal-a";
    make_goal config ~id:"goal-b";
    let task_id = make_unassigned_task config ~title:"idempotent retry" in
    (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error err -> failf "initial assign should succeed: %s" (err_to_string err));
    let links_path = Workspace_goal_index.goal_task_links_path config in
    let initial_ino = (Unix.stat links_path).Unix.st_ino in
    (match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error err -> failf "same-goal retry should be idempotent, got %s" (err_to_string err));
    (match Goal_assignment.set_task_goal config ~task_id ~goal_id:" goal-a " with
     | Ok () -> ()
     | Error err -> failf "padded same-goal retry should be idempotent, got %s" (err_to_string err));
    check int "same-goal retry does not rewrite links file"
      initial_ino
      (Unix.stat links_path).Unix.st_ino;
    check (option (list string)) "link list has no duplicates"
      (Some [ task_id ])
      (List.assoc_opt "goal-a" (Masc_test_deps.goal_links config));
    Masc_test_deps.link_task_to_goal config ~goal_id:"goal-b" ~task_id;
    match Goal_assignment.set_task_goal config ~task_id ~goal_id:"goal-a" with
    | Error (Goal_assignment.Already_assigned { existing_goal_ids; _ }) ->
      check (list string) "multi-goal link still reports Already_assigned"
        [ "goal-a"; "goal-b" ] existing_goal_ids
    | Ok () -> fail "multi-goal link must not be treated as sole-goal idempotent"
    | Error other -> failf "expected Already_assigned, got %s" (err_to_string other))
;;

let () =
  run
    "goal_task_assignment"
    [ ( "RFC-0267 Phase 2 — set_task_goal"
      , [ test_case "Goal source failure prevents every binding" `Quick test_goal_source_failure_blocks_all_bindings
        ; test_case "masc_add_task projects the Unavailable envelope" `Quick test_add_task_tool_projects_unavailable_envelope
        ; test_case "batch unknown Goal has no partial write" `Quick test_unknown_goal_batch_has_no_partial_write
        ; test_case "ambiguous Goal prevents single and batch creation" `Quick test_creation_rejects_ambiguous_goal_rows
        ; test_case "current Goal phase gates single and batch creation" `Quick test_creation_checks_goal_phase_at_link_write
        ; test_case "Task creation tools store integer priority consistently" `Quick test_creation_tools_store_the_requested_priority
        ; test_case "a saved Task is created although its broadcast fails" `Quick
            test_a_saved_task_is_created_although_its_broadcast_fails
        ; test_case "a Task created under a Goal is announced after its locks" `Quick
            test_creation_is_announced_after_its_locks
        ; test_case "Task creation tools reject closed Goals" `Quick test_creation_tools_reject_closed_goal_without_writes
        ; test_case "a refused Task call says nothing was written, an unfinished save does not" `Quick
            test_task_tools_say_whether_a_failure_came_before_the_write
        ; test_case "delete and binding share membership lock" `Quick test_delete_and_binding_share_membership_lock
        ; test_case "unknown task is rejected" `Quick test_unknown_task
        ; test_case "unknown goal is rejected" `Quick test_unknown_goal
        ; test_case "ambiguous Goal rows cannot authorize assignment" `Quick test_assignment_rejects_ambiguous_goal_rows
        ; test_case "ambiguous task rows cannot authorize assignment" `Quick test_assignment_rejects_ambiguous_task_rows
        ; test_case "current Goal phase gates assignment" `Quick test_assignment_checks_goal_phase_at_link_write
        ; test_case "Task approval preserves a suspended Goal" `Quick test_verdict_preserves_suspended_goal
        ; test_case "assignment loses the Goal lease" `Quick (test_link_after_takeover true)
        ; test_case "assignment loses the backlog lease" `Quick (test_link_after_takeover false)
        ; test_case "delayed Goal update loses the lease" `Quick test_goal_after_takeover
        ; test_case "delayed index update loses the lease" `Quick test_index_after_takeover
        ; test_case "single loses Goal" `Quick (test_creation_after_takeover ~batch:false ~close_goal:true)
        ; test_case "batch loses Goal" `Quick (test_creation_after_takeover ~batch:true ~close_goal:true)
        ; test_case "single loses backlog" `Quick (test_creation_after_takeover ~batch:false ~close_goal:false)
        ; test_case "batch loses backlog" `Quick (test_creation_after_takeover ~batch:true ~close_goal:false)
        ; test_case "goalless task links to goal" `Quick test_links_goalless_task
        ; test_case "whitespace-padded ids are trimmed before lookup" `Quick
            test_whitespace_padded_ids_are_trimmed_before_lookup
        ; test_case "same-goal reassignment is idempotent without rewrite" `Quick
            test_same_goal_reassignment_is_idempotent
        ; test_case "reassignment is rejected" `Quick test_rejects_reassignment
        ; test_case "a finished task is rejected" `Quick test_rejects_finished_task
        ; test_case
            "a finished task that has a link is refused as finished"
            `Quick
            test_finished_task_with_a_link_is_refused_as_finished
        ; test_case
            "an unfinished task links in every open status"
            `Quick
            test_links_an_unfinished_task_in_every_open_status
        ; test_case
            "the tool rejects a finished task with a workflow rejection"
            `Quick
            test_set_goal_tool_rejects_a_finished_task
        ; test_case
            "the tool checks the expected workspace before linking"
            `Quick
            test_set_goal_tool_checks_expected_workspace_before_linking
        ; test_case
            "link write failure is reported"
            `Quick
            test_assignment_reports_goal_link_write_failure
        ; test_case
            "recovered task snapshot cannot authorize a link"
            `Quick
            test_assignment_rejects_recovered_task_snapshot
        ; test_case
            "a corrupt links file is not read as empty"
            `Quick
            test_corrupt_links_file_is_not_read_as_empty
        ] )
    ]
;;
