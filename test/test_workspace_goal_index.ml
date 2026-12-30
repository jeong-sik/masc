(** The Goal–Task link registry: what a reader is told about a damaged file, and
    what is left on disk when a change to it fails halfway. *)

open Masc_domain
open Masc

let with_test_env f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.temp_dir "masc_goal_index_" "" in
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

let make_task ~id ~status =
  { id
  ; title = "Task " ^ id
  ; description = ""
  ; task_status = status
  ; priority = 3
  ; files = []
  ; created_at = "2026-06-03T00:00:00Z"
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; handoff_context = None
  ; cycle_count = 0
  ; released_rejection_verification_id = None
  ; flaw_rejections = []
  ; execution_links = Masc_domain.no_execution_links
  }
;;

let check_int label expected actual =
  Alcotest.(check int) label expected actual
;;

let check_bool label expected actual =
  Alcotest.(check bool) label expected actual
;;

let string_contains ~needle haystack =
  let needle_len = String.length needle in
  let haystack_len = String.length haystack in
  if needle_len = 0 then true
  else
    let rec loop idx =
      idx + needle_len <= haystack_len
      && (String.equal (String.sub haystack idx needle_len) needle || loop (idx + 1))
    in
    loop 0
;;

let with_activity_counter f =
  let previous = Atomic.get Workspace_hooks.activity_emit_fn in
  let count = ref 0 in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
    (fun () ->
       Atomic.set
         Workspace_hooks.activity_emit_fn
         (fun _config ~actor:_ ?subject:_ ~kind:_ ~payload:_ ~tags:_ () ->
            incr count);
       f (fun () -> !count))
;;

let with_mutation_counter f =
  let count = ref 0 in
  Fun.protect
    ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
    (fun () ->
       Workspace_backlog.install_committed_observer (fun ~base_path:_ -> incr count);
       f (fun () -> !count))
;;

let message_count config =
  List.length (Workspace.get_messages_raw config ~since_seq:0 ~limit:10)
;;

let check_no_create_side_effects config ~message_count_before activity_count mutation_count =
  check_int "no task activity emitted" 0 (activity_count ());
  (* A failed create can still fence Dashboard readers after a provisional
     goal-link write has been rolled back.  That reconciliation callback is
     not a published task side effect. *)
  ignore (mutation_count ());
  check_int
    "no broadcast messages emitted"
    message_count_before
    (message_count config)
;;

let make_path_unwritable path =
  if Sys.file_exists path && not (Sys.is_directory path) then Sys.remove path;
  if not (Sys.file_exists path) then Unix.mkdir path 0o755
;;

let make_primary_goal_task_links_path_unwritable config =
  make_path_unwritable (Workspace_goal_index.goal_task_links_path config)
;;

let make_goal_task_links_recovery_path_unwritable config =
  make_path_unwritable (Workspace_goal_index.goal_task_links_path config ^ ".last-good")
;;

(* A readable snapshot at the final revision reaches the real backlog
   precommit refusal after the provisional link has been written. *)
let exhaust_backlog_revision config =
  let backlog = match Workspace_backlog.read_backlog_r config with
    | Ok backlog -> backlog
    | Error detail -> Alcotest.fail detail in
  Workspace_utils.write_json config (Workspace_backlog.backlog_path config)
    (backlog_to_yojson { backlog with version = max_int })
;;

let goal_link_exists_in_file path ~goal_id ~task_id =
  if (not (Sys.file_exists path)) || Sys.is_directory path then false
  else
    match Yojson.Safe.from_file path with
    | `Assoc fields ->
      (match List.assoc_opt "links" fields with
       | Some (`List links) ->
         List.exists
           (function
             | `Assoc link_fields ->
               (match List.assoc_opt "goal_id" link_fields with
                | Some (`String candidate_goal_id) ->
                  String.equal candidate_goal_id goal_id
                  &&
                  (match List.assoc_opt "task_ids" link_fields with
                   | Some (`List task_ids) ->
                     List.exists
                       (function
                         | `String candidate_task_id ->
                           String.equal candidate_task_id task_id
                         | _ -> false)
                       task_ids
                   | _ -> false)
                | _ -> false)
             | _ -> false)
           links
       | _ -> false)
    | _ -> false
;;

let goal_link_exists_in_primary_or_recovery config ~goal_id ~task_id =
  let primary_path = Workspace_goal_index.goal_task_links_path config in
  let recovery_path = primary_path ^ ".last-good" in
  goal_link_exists_in_file primary_path ~goal_id ~task_id
  || goal_link_exists_in_file recovery_path ~goal_id ~task_id
;;

let check_no_goal_link_files config ~goal_id ~task_id =
  check_bool
    (Printf.sprintf "no primary/recovery link for %s/%s" goal_id task_id)
    false
    (goal_link_exists_in_primary_or_recovery config ~goal_id ~task_id)
;;

let test_add_task_persists_goal_link () =
  with_test_env (fun config ->
    with_mutation_counter (fun mutation_count ->
      let created =
        Masc_test_deps.add_task
          ~goal_id:"goal-a"
          config
          ~title:"linked task"
          ~priority:1
          ~description:""
      in
      Alcotest.(check string) "the first task" "task-001" created.task_id;
      check_int "committed task mutation observed once" 1 (mutation_count ());
      Alcotest.(check (list (pair string (list string)))) "the Goal holds the Task"
        [ "goal-a", [ "task-001" ] ]
        (Masc_test_deps.goal_links config);
      match Workspace_goal_index.read_task_goal_map_r config with
      | Error detail -> Alcotest.fail detail
      | Ok goals_by_task ->
        Alcotest.(check (list string)) "the Task names the Goal" [ "goal-a" ]
          (Workspace_goal_index.goals_for_task goals_by_task ~task_id:"task-001")))
;;

let test_creation_observer_can_read_under_index_lock () =
  with_test_env (fun config ->
    let observed = ref None in
    let observe ~base_path:_ =
      let path = Workspace_goal_membership.goal_task_links_lock_path config in
      match Workspace_utils_ops.try_with_file_lock config path (fun () ->
              Masc_test_deps.goal_links config) with
      | Lock_acquired links -> observed := Some links
      | Lock_contended | Lock_unavailable _ -> ()
    in
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
      Workspace_backlog.install_committed_observer observe;
      match Workspace.add_task_with_result ~goal_id:"goal-a" config
              ~title:"linked" ~priority:1 ~description:"" with
      | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)
      | Ok created ->
        Alcotest.(check (option (list (pair string (list string)))))
          "observer sees the committed index under its own lease"
          (Some ["goal-a", [created.task_id]]) !observed))
;;

let test_link_rollback_failure_reports_both_writes () =
  with_test_env (fun config ->
    let previous = ["prior", ["task-005"]] in
    Masc_test_deps.write_goal_links config previous;
    make_goal_task_links_recovery_path_unwritable config;
    (match Workspace.add_task_with_result config ~goal_id:"new" ~title:"work"
       ~priority:1 ~description:"" with
     | Error (Workspace.Goal_link_write_failed msg) ->
       check_bool "reports the failing copy" true (string_contains ~needle:"recovery write" msg);
       check_bool "reports the failed compensation" true
         (string_contains ~needle:"recovery-rollback" msg)
     | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)
     | Ok _ -> Alcotest.fail "link was not fully persisted");
    Alcotest.(check (list (pair string (list string)))) "prior primary restored"
      previous (Masc_test_deps.goal_links config);
    check_int "no Task committed" 0 (List.length (Workspace.read_backlog config).tasks))
;;

let test_rollback_preserves_prior_membership () =
  with_test_env (fun config ->
    let previous = ["goal-a", ["task-001"; "task-099"]; "goal-b", ["task-003"]] in
    Masc_test_deps.write_goal_links config previous;
    exhaust_backlog_revision config;
    (match Workspace.batch_add_tasks_with_contracts_result config
        ["same", 1, "", None, Some "goal-a"; "new", 1, "", None, Some "goal-b"] with
     | Error (Workspace.Batch_backlog_write_failed _) -> ()
     | Error error -> Alcotest.fail (Workspace.batch_add_tasks_error_to_string error)
     | Ok _ -> Alcotest.fail "unexpected commit");
    Alcotest.(check (list (pair string (list string)))) "restore prior registry"
      previous (Masc_test_deps.goal_links config);
    let primary = Workspace_goal_index.goal_task_links_path config in
    check_bool "prior membership also restored in recovery" true
      (Yojson.Safe.equal (Yojson.Safe.from_file primary)
         (Yojson.Safe.from_file (primary ^ ".last-good"))))
;;

let test_orphan_links_reserve_task_ids batch () =
  with_test_env (fun config ->
    let previous = ["retired", ["task-001"; "task-2"; "task-0008"]] in
    Masc_test_deps.write_goal_links config previous;
    let ids =
      if batch then
        match Workspace.batch_add_tasks_with_contracts_result config
          ["linked", 1, "", None, Some "new"; "independent", 1, "", None, None] with
        | Ok created -> created.task_ids
        | Error error -> Alcotest.fail (Workspace.batch_add_tasks_error_to_string error)
      else
        match Workspace.add_task_with_result config ~title:"independent"
                ~priority:1 ~description:"" with
        | Ok created -> [created.task_id]
        | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)
    in
    let links = Masc_test_deps.goal_links config in
    Alcotest.(check (option (list string))) "retired Goal did not inherit new work"
      (List.assoc_opt "retired" previous) (List.assoc_opt "retired" links);
    Alcotest.(check (list string)) "reserve numeric aliases too"
      (if batch then ["task-009"; "task-010"] else ["task-009"]) ids;
    Alcotest.(check (list string)) "only requested links"
      (if batch then ["task-009"] else [])
      (Option.value ~default:[] (List.assoc_opt "new" links)))
;;

let test_membership_changed_after_allocation ~batch ~alias () =
  with_test_env (fun config ->
    Workspace_utils.with_file_lock config (Workspace_backlog.backlog_lock_path config) (fun () ->
      let backlog = Workspace.read_backlog config in
      let count = if batch then 2 else 1 in
      let first = match Workspace_task_id.next_task_number_r config backlog ~count with
        | Ok n -> n
        | Error msg -> Alcotest.fail msg in
      let target = first + count - 1 in
      let canonical = Printf.sprintf "task-%03d" in
      let task_id =
        if not alias then canonical target
        else if batch then Printf.sprintf "task-%04d" target
        else Printf.sprintf "task-%d" target
      in
      Masc_test_deps.write_goal_links config [ "retired", [ task_id ] ];
      let planned =
        if batch then [canonical first, Some "new"; canonical target, None]
        else [canonical target, None] in
      let tasks = List.map (fun (id, _) -> make_task ~id ~status:Todo) planned in
      let proposed = {backlog with tasks} in
      (match Workspace_goal_index.commit_creation config proposed planned with
       | Error (`Link _) -> ()
       | Error (`Backlog msg) -> Alcotest.fail msg
       | Ok _ -> Alcotest.fail "the late link already reserves this number");
      check_int "no Task published" 0 (List.length (Workspace.read_backlog config).tasks);
      Alcotest.(check (list (pair string (list string)))) "no provisional links"
        ["retired", [task_id]] (Masc_test_deps.goal_links config)))
;;

let test_unknown_link_ids_are_not_vacancy () =
  with_test_env (fun config ->
    let path = Workspace_goal_index.goal_task_links_path config in
    let damaged = {|{"links":[],"links":[{"goal_id":"old","task_ids":["task-001"]}]}|} in
    Out_channel.with_open_text path (fun oc -> output_string oc damaged);
    (match Workspace.add_task_with_result config ~title:"independent" ~priority:1 ~description:"" with
     | Error (Workspace.Goal_link_write_failed _) -> ()
     | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)
     | Ok _ -> Alcotest.fail "ambiguous registry authorized allocation");
    check_int "no Task published" 0 (List.length (Workspace.read_backlog config).tasks);
    Alcotest.(check string) "evidence intact" damaged (In_channel.with_open_bin path In_channel.input_all))
;;

let test_prune_goal_links_preserves_other_goals () =
  with_test_env (fun config ->
    Masc_test_deps.write_goal_links
      config
      [ "goal-a", [ "task-001"; "task-002" ]; "goal-b", [ "task-003" ] ];
    (match Workspace_goal_index.prune_links_for_goal_result config ~goal_id:"goal-a" with
     | Ok () -> ()
     | Error msg -> Alcotest.fail msg);
    let links = Masc_test_deps.goal_links config in
    check_bool
      "deleted goal links removed"
      false
      (List.exists (fun (goal_id, _) -> String.equal goal_id "goal-a") links);
    check_bool
      "other goal links preserved"
      true
      (List.exists
         (fun (goal_id, task_ids) ->
            String.equal goal_id "goal-b" && List.mem "task-003" task_ids)
         links))
;;

let test_write_failure_does_not_refresh_recovery_before_primary_commit () =
  with_test_env (fun config ->
    make_primary_goal_task_links_path_unwritable config;
    (match
       Workspace_goal_index.write_goal_task_links_result
         config
         [ "goal-a", [ "task-001" ] ]
     with
     | Ok () -> Alcotest.fail "expected primary write failure"
     | Error msg ->
       check_bool "failure message is populated" true (String.length msg > 0));
    check_no_goal_link_files config ~goal_id:"goal-a" ~task_id:"task-001")
;;

let test_add_task_goal_link_write_failure_does_not_publish_task () =
  with_test_env (fun config ->
    with_activity_counter (fun activity_count ->
      with_mutation_counter (fun mutation_count ->
        make_primary_goal_task_links_path_unwritable config;
        let message_count_before = message_count config in
        (match
           Workspace.add_task_with_result
             ~goal_id:"goal-a"
             config
             ~title:"blocked linked task"
             ~priority:1
             ~description:""
         with
         | Error (Workspace.Goal_link_write_failed msg) ->
           check_bool "failure message is populated" true (String.length msg > 0)
         | Error err ->
           Alcotest.failf
             "expected Goal_link_write_failed, got %s"
             (Workspace.add_task_error_to_string err)
        | Ok created -> Alcotest.failf "expected failure, created %s" created.task_id);
        check_int "task was not published" 0 (List.length (Workspace.get_tasks_safe config));
        check_no_goal_link_files config ~goal_id:"goal-a" ~task_id:"task-001";
        check_int "source rejection performs no mutation notification" 0 (mutation_count ());
        check_no_create_side_effects
          config
          ~message_count_before
          activity_count
          mutation_count)))
;;

let test_batch_add_task_goal_link_write_failure_does_not_publish_tasks () =
  with_test_env (fun config ->
    with_activity_counter (fun activity_count ->
      with_mutation_counter (fun mutation_count ->
        make_primary_goal_task_links_path_unwritable config;
        let message_count_before = message_count config in
        (match
           Workspace.batch_add_tasks_with_contracts_result
             config
             [ "blocked batch a", 1, "", None, Some "goal-a"
             ; "blocked batch b", 2, "", None, Some "goal-b"
             ]
         with
         | Error (Workspace.Batch_goal_link_write_failed msg) ->
           check_bool "failure message is populated" true (String.length msg > 0)
         | Error err ->
           Alcotest.failf
             "expected Batch_goal_link_write_failed, got %s"
             (Workspace.batch_add_tasks_error_to_string err)
        | Ok created ->
          Alcotest.failf "expected failure, created %d tasks" created.count);
        check_int "batch tasks were not published" 0 (List.length (Workspace.get_tasks_safe config));
        check_no_goal_link_files config ~goal_id:"goal-a" ~task_id:"task-001";
        check_no_goal_link_files config ~goal_id:"goal-b" ~task_id:"task-002";
        check_int "batch source rejection performs no mutation notification" 0 (mutation_count ());
        check_no_create_side_effects
          config
          ~message_count_before
          activity_count
          mutation_count)))
;;

let test_add_task_backlog_write_failure_rolls_back_goal_link () =
  with_test_env (fun config ->
    with_activity_counter (fun activity_count ->
      with_mutation_counter (fun mutation_count ->
        exhaust_backlog_revision config;
        let message_count_before = message_count config in
        (match
           Workspace.add_task_with_result
             ~goal_id:"goal-a"
             config
             ~title:"blocked backlog task"
             ~priority:1
             ~description:""
         with
         | Error (Workspace.Backlog_write_failed msg) ->
           check_bool "failure message is populated" true (String.length msg > 0)
         | Error err ->
           Alcotest.failf
             "expected Backlog_write_failed, got %s"
             (Workspace.add_task_error_to_string err)
         | Ok created -> Alcotest.failf "expected failure, created %s" created.task_id);
        check_no_goal_link_files config ~goal_id:"goal-a" ~task_id:"task-001";
        check_int "failed backlog commit publishes no tasks" 0 (List.length (Workspace.get_tasks_safe config));
        check_no_create_side_effects
          config
          ~message_count_before
          activity_count
          mutation_count)))
;;

let test_batch_add_task_backlog_write_failure_rolls_back_goal_links () =
  with_test_env (fun config ->
    with_activity_counter (fun activity_count ->
      with_mutation_counter (fun mutation_count ->
        exhaust_backlog_revision config;
        let message_count_before = message_count config in
        (match
           Workspace.batch_add_tasks_with_contracts_result
             config
             [ "blocked batch a", 1, "", None, Some "goal-a"
             ; "blocked batch b", 2, "", None, Some "goal-b"
             ]
         with
         | Error (Workspace.Batch_backlog_write_failed msg) ->
           check_bool "failure message is populated" true (String.length msg > 0)
         | Error err ->
           Alcotest.failf
             "expected Batch_backlog_write_failed, got %s"
             (Workspace.batch_add_tasks_error_to_string err)
         | Ok created ->
           Alcotest.failf "expected failure, created %d tasks" created.count);
        check_no_goal_link_files config ~goal_id:"goal-a" ~task_id:"task-001";
        check_no_goal_link_files config ~goal_id:"goal-b" ~task_id:"task-002";
        check_int "failed backlog commit publishes no tasks" 0 (List.length (Workspace.get_tasks_safe config));
        check_no_create_side_effects
          config
          ~message_count_before
          activity_count
          mutation_count)))
;;

let test_add_task_backlog_write_failure_surfaces_rollback_failure () =
  with_test_env (fun config ->
    with_activity_counter (fun activity_count ->
      with_mutation_counter (fun mutation_count ->
        let message_count_before = message_count config in
        exhaust_backlog_revision config;
        Workspace_goal_index.For_testing.with_before_link_rollback
          (fun () ->
             Alcotest.(check (list (pair string (list string))))
               "provisional links exist before rollback injection"
               [ "goal-a", [ "task-001" ] ]
               (Masc_test_deps.goal_links config);
             make_goal_task_links_recovery_path_unwritable config)
          (fun () ->
             match
               Workspace.add_task_with_result
                 ~goal_id:"goal-a"
                 config
                 ~title:"rollback failure task"
                 ~priority:1
                 ~description:""
             with
             | Error (Workspace.Backlog_write_failed msg) ->
               check_bool
                 "rollback failure is surfaced"
                 true
                 (string_contains ~needle:"goal link rollback failed" msg)
             | Error err ->
               Alcotest.failf
                 "expected Backlog_write_failed, got %s"
                 (Workspace.add_task_error_to_string err)
             | Ok created -> Alcotest.failf "expected failure, created %s" created.task_id);
        (* Rollback failure is surfaced above; unlike the successful rollback
           cases, these paths cannot promise that goal_task_links was cleaned. *)
        check_bool
          "failed rollback settlement fenced dashboard readers"
          true
          (mutation_count () > 0);
        check_int "failed backlog commit publishes no tasks" 0 (List.length (Workspace.get_tasks_safe config));
        check_no_create_side_effects
          config
          ~message_count_before
          activity_count
          mutation_count)))
;;

let test_batch_add_task_backlog_write_failure_surfaces_rollback_failure () =
  with_test_env (fun config ->
    with_activity_counter (fun activity_count ->
      with_mutation_counter (fun mutation_count ->
        let message_count_before = message_count config in
        exhaust_backlog_revision config;
        Workspace_goal_index.For_testing.with_before_link_rollback
          (fun () ->
             Alcotest.(check (list (pair string (list string))))
               "provisional links exist before rollback injection"
               [ "goal-a", [ "task-001" ]; "goal-b", [ "task-002" ] ]
               (Masc_test_deps.goal_links config);
             make_goal_task_links_recovery_path_unwritable config)
          (fun () ->
             match
               Workspace.batch_add_tasks_with_contracts_result
                 config
                 [ "rollback failure batch a", 1, "", None, Some "goal-a"
                 ; "rollback failure batch b", 2, "", None, Some "goal-b"
                 ]
             with
             | Error (Workspace.Batch_backlog_write_failed msg) ->
               check_bool
                 "rollback failure is surfaced"
                 true
                 (string_contains ~needle:"goal link rollback failed" msg)
             | Error err ->
               Alcotest.failf
                 "expected Batch_backlog_write_failed, got %s"
                 (Workspace.batch_add_tasks_error_to_string err)
             | Ok created ->
               Alcotest.failf "expected failure, created %d tasks" created.count);
        (* Rollback failure is surfaced above; unlike the successful rollback
           cases, these paths cannot promise that goal_task_links was cleaned. *)
        check_bool
          "failed batch rollback settlement fenced dashboard readers"
          true
          (mutation_count () > 0);
        check_int "failed backlog commit publishes no tasks" 0 (List.length (Workspace.get_tasks_safe config));
        check_no_create_side_effects
          config
          ~message_count_before
          activity_count
          mutation_count)))
;;

(* A link row the writer never produces is damage, not an answer. Folding a
   missing or non-list "task_ids" to [] made a corrupt registry read as "this
   goal has no linked tasks" — the same shape the [links] guard already
   refuses one layer out (#29355). *)
let test_a_link_row_without_task_ids_is_not_an_empty_goal () =
  with_test_env (fun config ->
    let path = Workspace_goal_index.goal_task_links_path config in
    let write contents =
      Out_channel.with_open_text path (fun oc -> Out_channel.output_string oc contents)
    in
    write {|{"links":[{"goal_id":"g-1","task_ids":["t-1"]}]}|};
    (match Workspace_goal_index.read_goal_task_links_r config with
     | Ok [ ("g-1", [ "t-1" ]) ] -> ()
     | Ok other ->
       Alcotest.failf "a well-formed row must read back: %d link(s)" (List.length other)
     | Error detail -> Alcotest.failf "a well-formed row must read back: %s" detail);
    write {|{"links":[{"goal_id":"g-1"}]}|};
    (match Workspace_goal_index.read_goal_task_links_r config with
     | Ok links ->
       Alcotest.failf
         "a row with no task_ids must not read as a goal with no links (got %d)"
         (List.length links)
     | Error _ -> ());
    write {|{"links":[{"goal_id":"g-1","task_ids":"t-1"}]}|};
    match Workspace_goal_index.read_goal_task_links_r config with
    | Ok links ->
      Alcotest.failf
        "a row whose task_ids is not a list must not read as empty (got %d)"
        (List.length links)
    | Error _ -> ())
;;

let with_link_files ~primary ~recovery f =
  with_test_env (fun config ->
    let path = Workspace_goal_index.goal_task_links_path config in
    let mirror = path ^ ".last-good" in
    let set path = function
      | None -> if Sys.file_exists path then Sys.remove path
      | Some text -> Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)
    in
    set path primary;
    set mirror recovery;
    f config path mirror)
;;

let test_task_goal_map_sources () =
  let open Workspace_goal_index in
  let file goal = Some (Printf.sprintf {|{"links":[{"goal_id":%S,"task_ids":["task-001"]}]}|} goal) in
  let primary = file "current" and recovery = file "previous" in
  let current = Some [ "task-001", [ "current" ] ] in
  let previous = Some [ "task-001", [ "previous" ] ] in
  let broken = Some "{" and invalid = Some {|{"links":7}|} in
  let cases =
    [ "both absent", None, None, Some [], Some []
    ; "primary alone", primary, None, current, current
    ; "different snapshots", primary, recovery, current, current
    ; "empty primary", Some {|{"links":[]}|}, recovery, Some [], Some []
    ; "broken recovery", primary, broken, current, current
    ; "recovery alone", None, recovery, None, None
    ; "broken recovery alone", None, broken, None, None
    ; "invalid JSON", broken, recovery, previous, None
    ; "no recovery", broken, None, None, None
    ; "neither parses", broken, broken, None, None
    ; "invalid recovery schema", broken, invalid, None, None
    ; "invalid primary schema", invalid, recovery, None, None
    ]
  in
  List.iter (fun (scenario, primary, recovery, visible, authoritative) ->
    with_link_files ~primary ~recovery (fun config _ _ ->
      let check_map purpose expected read =
        let actual = read config |> Result.to_option |> Option.map Task_id_map.bindings in
        Alcotest.(check (option (list (pair string (list string)))))
          (scenario ^ " / " ^ purpose) expected actual
      in
      (* Reading a recovery copy first must never give it authority. *)
      check_map "show links" visible read_task_goal_map_r;
      check_map "act on links" authoritative read_task_goal_map_authoritative_r))
    cases
;;

let test_link_mutations_require_intact_primary () =
  let assign config =
    match Workspace_goal_index.link_goalless_task_to_goal config
      ~goal_id:"goal-new" ~task_id:"task-new" with
    | Ok () -> Ok ()
    | Error (Workspace_goal_index.Link_write_failed detail) -> Error detail
    | Error (Workspace_goal_index.Already_linked_to_goals _) ->
      Alcotest.fail "task-new has no Goal to be refused for"
  in
  let mutations =
    [ "prune", (fun config ->
        Workspace_goal_index.prune_links_for_goal_result config ~goal_id:"goal-old")
    ; "prune task", (fun config ->
        Workspace_goal_index.prune_links_for_task_result config ~task_id:"task-old")
    ; "assign", assign
    ]
  in
  let good = {|{"links":[{"goal_id":"goal-old","task_ids":["task-old"]}]}|} in
  let cases =
    [ "invalid JSON", Some "{", good
    ; "missing collection", Some "{}", good
    ; "missing primary", None, good
    ; "invalid task ID", Some {|{"links":[{"goal_id":"goal-old","task_ids":[123,"task-old"]}]}|}, good
    ; "blank task ID", Some {|{"links":[{"goal_id":"goal-old","task_ids":["task-old"," "]}]}|}, good
    ; "padded Goal ID", Some {|{"links":[{"goal_id":" goal-old ","task_ids":["task-old"]}]}|}, good
    ; "padded Goal ID with no tasks", Some {|{"links":[{"goal_id":" goal-old ","task_ids":[]}]}|}, good
    ; "padded Task ID", Some {|{"links":[{"goal_id":"goal-old","task_ids":[" task-old "]}]}|}, good
    ; "duplicate links", Some {|{"links":[{"goal_id":"goal-old","task_ids":["task-old"]}],"links":[]}|}, good
    ; "duplicate Goal ID", Some {|{"links":[{"goal_id":"goal-old","goal_id":"goal-new","task_ids":["task-old"]}]}|}, good
    ; "duplicate Task IDs", Some {|{"links":[{"goal_id":"goal-old","task_ids":[],"task_ids":["task-old"]}]}|}, good
    ; "both unreadable", Some "{", "{"
    ]
  in
  List.iter (fun (scenario, primary, recovery) ->
    with_link_files ~primary ~recovery:(Some recovery) (fun config path mirror ->
      (match Workspace_goal_index.task_goals_authoritative_r config ~task_id:"task-old" with
       | Error _ -> ()
       | Ok _ -> Alcotest.failf "%s: a damaged primary authorized routing" scenario);
      List.iter (fun (name, mutate) ->
        (match mutate config with
         | Error _ -> ()
         | Ok () -> Alcotest.failf "%s: %s accepted damaged primary" scenario name);
        let actual =
          if Sys.file_exists path then Some (In_channel.with_open_bin path In_channel.input_all)
          else None
        in
        Alcotest.(check (option string)) (scenario ^ ": primary unchanged") primary actual;
        Alcotest.(check string) (scenario ^ ": recovery unchanged") recovery
          (In_channel.with_open_bin mirror In_channel.input_all)) mutations)) cases;
  with_test_env (fun config ->
    (match assign config with
     | Ok () -> ()
     | Error detail -> Alcotest.failf "fresh registry must accept links: %s" detail);
    match Workspace_goal_index.read_goal_task_links_authoritative_r config with
    | Ok [ ("goal-new", [ "task-new" ]) ] -> ()
    | _ -> Alcotest.fail "fresh registry must persist the exact new link");
  with_test_env (fun config ->
    let id = "\194\160" in
    let path = Workspace_goal_index.goal_task_links_path config in
    let document = `Assoc ["links", `List [`Assoc ["goal_id", `String id; "task_ids", `List [`String "task-old"]]]] in
    Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc (Yojson.Safe.to_string document));
    (match assign config with
     | Ok () -> () | Error detail -> Alcotest.failf "non-breaking-space Goal ID is not padding: %s" detail);
    match Workspace_goal_index.read_goal_task_links_authoritative_r config with
    | Ok links when List.assoc_opt id links = Some ["task-old"] -> ()
    | Ok _ | Error _ -> Alcotest.fail "the distinct Goal link must remain readable")
;;

let test_unreadable_registry_directory_is_not_absence () =
  with_test_env (fun config ->
    let path = Workspace_goal_index.goal_task_links_path config in
    let directory = Filename.dirname path in
    let permissions = (Unix.stat directory).Unix.st_perm in
    Unix.chmod directory 0o000;
    Fun.protect
      ~finally:(fun () -> Unix.chmod directory permissions)
      (fun () ->
        match Workspace_goal_index.read_goal_task_links_authoritative_r config with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "unreadable registry directory must not authorize an empty registry"))
;;

let test_ambiguous_links_preserve_evidence_on_task_creation () =
  with_test_env (fun config ->
    let path = Workspace_goal_index.goal_task_links_path config in
    let mirror = path ^ ".last-good" in
    let raw = {|{"links":[{"goal_id":" goal-old ","task_ids":["task-old"]}]}|} in
    let write path = Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc raw) in
    write path; write mirror;
    (match Workspace.add_task_with_result ~goal_id:"goal-new" config
       ~title:"blocked linked task" ~priority:1 ~description:"" with
     | Error (Workspace.Goal_link_write_failed _) -> ()
     | Error error -> Alcotest.failf "wrong refusal: %s" (Workspace.add_task_error_to_string error)
     | Ok _ -> Alcotest.fail "ambiguous link source accepted a linked Task");
    let backlog = match Workspace_backlog.read_backlog_r config with
      | Ok backlog -> backlog | Error detail -> Alcotest.fail detail in
    check_int "no linked Task was published in the primary backlog" 0 (List.length backlog.tasks);
    Alcotest.(check string) "primary evidence retained" raw (In_channel.with_open_bin path In_channel.input_all);
    Alcotest.(check string) "recovery evidence retained" raw (In_channel.with_open_bin mirror In_channel.input_all);
    (match Workspace.add_task_with_result config ~title:"unlinked task" ~priority:1 ~description:"" with
     | Ok _ -> ()
     | Error error -> Alcotest.failf "unlinked Task should still be created: %s" (Workspace.add_task_error_to_string error));
    Alcotest.(check string) "unlinked Task leaves link evidence alone" raw (In_channel.with_open_bin path In_channel.input_all))
;;

let test_link_goalless_same_goal_is_idempotent () =
  with_test_env (fun config ->
    (match Workspace_goal_index.link_goalless_task_to_goal config ~goal_id:"goal-a" ~task_id:"task-1" with
     | Ok () -> ()
     | Error (Workspace_goal_index.Link_write_failed detail) -> Alcotest.fail detail
     | Error (Workspace_goal_index.Already_linked_to_goals _) -> Alcotest.fail "unexpected conflict");
    let links_path = Workspace_goal_index.goal_task_links_path config in
    let initial_ino = (Unix.stat links_path).Unix.st_ino in
    (match Workspace_goal_index.link_goalless_task_to_goal config ~goal_id:"goal-a" ~task_id:"task-1" with
     | Ok () -> ()
     | Error (Workspace_goal_index.Link_write_failed detail) -> Alcotest.fail detail
     | Error (Workspace_goal_index.Already_linked_to_goals _) -> Alcotest.fail "same-goal link should be idempotent");
    check_int "same-goal link does not rewrite registry" initial_ino (Unix.stat links_path).Unix.st_ino;
    (match Workspace_goal_index.link_goalless_task_to_goal config ~goal_id:"goal-b" ~task_id:"task-1" with
     | Error (Workspace_goal_index.Already_linked_to_goals [ "goal-a" ]) -> ()
     | Ok () | Error _ -> Alcotest.fail "different goal must return Already_linked_to_goals [goal-a]");
    Masc_test_deps.link_task_to_goal config ~goal_id:"goal-b" ~task_id:"task-1";
    match Workspace_goal_index.link_goalless_task_to_goal config ~goal_id:"goal-a" ~task_id:"task-1" with
    | Error (Workspace_goal_index.Already_linked_to_goals [ "goal-a"; "goal-b" ]) -> ()
    | Ok () | Error _ -> Alcotest.fail "multi-goal link must return Already_linked_to_goals")
;;

let () =
  Alcotest.run "workspace_goal_index"
    [ ( "persistent registry"
      , Alcotest.
          [ test_case
              "unreadable registry directory is not absence"
              `Quick
              test_unreadable_registry_directory_is_not_absence
          ; test_case
              "ambiguous links preserve evidence during Task creation"
              `Quick
              test_ambiguous_links_preserve_evidence_on_task_creation
          ; test_case
              "only the display map can use a recovery snapshot"
              `Quick
              test_task_goal_map_sources
          ; test_case
              "all link mutations require intact primary without rewriting evidence"
              `Quick
              test_link_mutations_require_intact_primary
          ; test_case
              "creation observer can take its own index lease"
              `Quick test_creation_observer_can_read_under_index_lock
          ; test_case "an unlinked Task cannot inherit a retired Goal"
              `Quick (test_orphan_links_reserve_task_ids false)
          ; test_case "batch allocation skips old link identities"
              `Quick (test_orphan_links_reserve_task_ids true)
          ; test_case "a new link between allocation and publication blocks the write"
              `Quick (test_membership_changed_after_allocation ~batch:false ~alias:false)
          ; test_case "late short numeric alias blocks the allocated Task"
              `Quick (test_membership_changed_after_allocation ~batch:false ~alias:true)
          ; test_case "late padded numeric alias blocks the entire mixed batch"
              `Quick (test_membership_changed_after_allocation ~batch:true ~alias:true)
          ; test_case "duplicate registry fields cannot hide reserved ids"
              `Quick test_unknown_link_ids_are_not_vacancy
          ; test_case "link failure reports any failure to restore the index"
              `Quick test_link_rollback_failure_reports_both_writes
          ; test_case "rollback restores pre-existing links"
              `Quick test_rollback_preserves_prior_membership
          ; test_case
              "add_task persists explicit goal link"
              `Quick
              test_add_task_persists_goal_link
          ; test_case
              "prune removes only deleted goal links"
              `Quick
              test_prune_goal_links_preserves_other_goals
          ; test_case
              "write failure does not refresh recovery before primary commit"
              `Quick
              test_write_failure_does_not_refresh_recovery_before_primary_commit
          ; test_case
              "single create does not publish when goal link write fails"
              `Quick
              test_add_task_goal_link_write_failure_does_not_publish_task
          ; test_case
              "batch create does not publish when goal link write fails"
              `Quick
              test_batch_add_task_goal_link_write_failure_does_not_publish_tasks
          ; test_case
              "single create rolls back goal link when backlog write fails"
              `Quick
              test_add_task_backlog_write_failure_rolls_back_goal_link
          ; test_case
              "batch create rolls back goal links when backlog write fails"
              `Quick
              test_batch_add_task_backlog_write_failure_rolls_back_goal_links
          ; test_case
              "single create surfaces rollback failure when backlog write fails"
              `Quick
              test_add_task_backlog_write_failure_surfaces_rollback_failure
          ; test_case
              "batch create surfaces rollback failure when backlog write fails"
              `Quick
              test_batch_add_task_backlog_write_failure_surfaces_rollback_failure
          ; test_case
              "a link row without task_ids is not an empty goal"
              `Quick
              test_a_link_row_without_task_ids_is_not_an_empty_goal
          ; test_case
              "link_goalless_task_to_goal is idempotent only when solely linked to same goal"
              `Quick
              test_link_goalless_same_goal_is_idempotent
          ] )
    ]
;;
