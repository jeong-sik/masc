open Masc
open Test_workspace_tasks_fixture

let test_predecessor_unknown_rejected () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"Re-run"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"task-999"
    with
    | Error (Workspace.Unknown_predecessor "task-999") -> ()
    | Error e ->
      Alcotest.fail
        ("unexpected error: " ^ Workspace.add_task_error_to_string e)
    | Ok _ -> Alcotest.fail "unknown predecessor accepted")
;;

let test_predecessor_non_terminal_rejected () =
  with_test_env (fun config ->
    let _ =
      Masc_test_deps.add_task config ~title:"Original" ~priority:2 ~description:""
    in
    match
      Workspace.add_task_with_result
        config
        ~title:"Re-run of original"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"task-001"
    with
    | Error
        (Workspace.Predecessor_not_terminal
           { predecessor_task_id = "task-001"; status = Masc_domain.Task_status_tag.Todo }) -> ()
    | Error e ->
      Alcotest.fail
        ("unexpected error: " ^ Workspace.add_task_error_to_string e)
    | Ok _ -> Alcotest.fail "non-terminal predecessor accepted")
;;

let test_predecessor_terminal_accepted_and_persisted () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ =
      Masc_test_deps.add_task config ~title:"Original" ~priority:2 ~description:""
    in
    claim config ~agent_name:claude "task-001";
    complete config ~agent_name:claude "task-001";
    match
      Workspace.add_task_with_result
        config
        ~title:"Re-run of original"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"task-001"
    with
    | Ok created ->
      (* read_backlog re-decodes from disk: persistence + codec round-trip *)
      Alcotest.(check (option string))
        "predecessor persisted"
        (Some "task-001")
        (task_by_id config created.task_id).predecessor_task_id
    | Error e ->
      Alcotest.fail
        ("terminal predecessor rejected: " ^ Workspace.add_task_error_to_string e))
;;

let test_predecessor_blank_treated_as_none () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"No link"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"  "
    with
    | Ok created ->
      Alcotest.(check (option string))
        "blank predecessor is None"
        None
        (task_by_id config created.task_id).predecessor_task_id
    | Error e ->
      Alcotest.fail
        ("blank predecessor rejected: " ^ Workspace.add_task_error_to_string e))
;;

let test_task_without_contract_keeps_none () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"Unstated criteria"
        ~priority:2
        ~description:"body text a title-derived criterion would have swallowed"
    with
    | Error e -> Alcotest.fail ("add_task rejected: " ^ Workspace.add_task_error_to_string e)
    | Ok created ->
      let task = task_by_id config created.task_id in
      Alcotest.(check bool)
        "creation states no criteria rather than inventing them"
        true
        (task.contract = None))
;;

let test_link_execution_artifacts_leaves_contract_alone () =
  with_test_env (fun config ->
    let stated : Masc_domain.task_contract =
      { completion_contract = [ "dashboard renders the linked run" ]
      ; required_evidence = [ "artifact:run.log" ]
      ; inspect_gate_evidence = []
      ; verify_gate_evidence = [ "artifact:run.log" ]
      }
    in
    match
      Workspace.add_task_with_result
        config
        ~contract:stated
        ~title:"Stated criteria"
        ~priority:2
        ~description:""
    with
    | Error e -> Alcotest.fail ("add_task rejected: " ^ Workspace.add_task_error_to_string e)
    | Ok created ->
      (match
         Workspace.link_task_execution_artifacts_r
           config
           ~task_id:created.task_id
           ~session_id:"session-alpha"
           ~operation_id:"op-beta"
           ()
       with
       | Error err ->
         Alcotest.failf "link failed: %s" (Masc_domain.show_masc_error err)
       | Ok _ -> ());
      let task = task_by_id config created.task_id in
      Alcotest.(check (option string))
        "session id lands on the task"
        (Some "session-alpha")
        task.execution_links.session_id;
      Alcotest.(check (option string))
        "operation id lands on the task"
        (Some "op-beta")
        task.execution_links.operation_id;
      Alcotest.(check (list string))
        "linking did not rewrite the stated criteria"
        stated.completion_contract
        (match task.contract with
         | Some c -> c.completion_contract
         | None -> Alcotest.fail "linking dropped the stated contract"))
;;

let test_link_execution_artifacts_does_not_create_a_contract () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"Unstated criteria, later linked"
        ~priority:2
        ~description:""
    with
    | Error e -> Alcotest.fail ("add_task rejected: " ^ Workspace.add_task_error_to_string e)
    | Ok created ->
      (match
         Workspace.link_task_execution_artifacts_r
           config
           ~task_id:created.task_id
           ~session_id:"session-gamma"
           ()
       with
       | Error err ->
         Alcotest.failf "link failed: %s" (Masc_domain.show_masc_error err)
       | Ok _ -> ());
      let task = task_by_id config created.task_id in
      Alcotest.(check (option string))
        "session id lands on the task"
        (Some "session-gamma")
        task.execution_links.session_id;
      Alcotest.(check bool)
        "recording who ran it does not state what done means"
        true
        (task.contract = None))
;;

let test_keeper_task_links_follow_admitted_execution () =
  with_test_env (fun config ->
    let task_id =
      match Workspace.add_task_with_result config ~title:"Task execution owner"
              ~priority:2 ~description:"" with
      | Ok created -> created.task_id
      | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
    in
    let trace = "trace-reused-across-operations" in
    let record scope =
      Keeper_agent_run_phase5_task_link.run ~config ~keeper_name:"producer"
        ~trace_id:(Result.get_ok (Keeper_id.Trace_id.of_string trace))
        ~task_id:(Some (Result.get_ok (Keeper_id.Task_id.of_string task_id)))
        ~execution_scope:scope
    in
    let direct id =
      Keeper_execution_scope_id.direct_operation (Result.get_ok (Keeper_operation_id.of_string id))
    in
    let check label expected =
      let links = (task_by_id config task_id).execution_links in
      Alcotest.(check (option string)) "session trace" (Some trace) links.session_id;
      Alcotest.(check (option string)) label expected links.operation_id
    in
    record None;
    check "unscoped turn links only its session" None;
    record (Some (Keeper_execution_scope_id.autonomous_admission Uuidm.nil));
    check "autonomous admission is not a direct request" None;
    record (Some (direct "batch-owner"));
    check "batch carries its admitted execution owner" (Some "batch-owner");
    record (Some (direct "next-operation"));
    check "a later request on the same trace is distinguishable" (Some "next-operation");
    record None;
    check "session-only work preserves the last observed direct owner" (Some "next-operation");
    record (Some (direct "batch-owner"));
    check "resuming an earlier operation records it again" (Some "batch-owner"))
;;

let test_execution_links_codec_omits_empty () =
  let task = gc_make_task ~id:"task-l1" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo in
  let keys =
    match Masc_domain.task_to_yojson task with
    | `Assoc kvs -> List.map fst kvs
    | _ -> []
  in
  Alcotest.(check bool)
    "unlinked task writes no execution_links key"
    false
    (List.mem "execution_links" keys);
  (match Masc_domain.task_of_yojson (Masc_domain.task_to_yojson task) with
   | Ok decoded ->
     Alcotest.(check bool)
       "absent key decodes to no links"
       true
       (decoded.execution_links = Masc_domain.no_execution_links)
   | Error e -> Alcotest.fail ("decode without key failed: " ^ e));
  let linked =
    { task with
      execution_links = { operation_id = Some "op-1"; session_id = Some "sess-1" }
    }
  in
  match Masc_domain.task_of_yojson (Masc_domain.task_to_yojson linked) with
  | Ok decoded ->
    Alcotest.(check (option string))
      "operation id round-trips"
      (Some "op-1")
      decoded.execution_links.operation_id;
    Alcotest.(check (option string))
      "session id round-trips"
      (Some "sess-1")
      decoded.execution_links.session_id
  | Error e -> Alcotest.fail ("decode with key failed: " ^ e)
;;

let set_json_member key value = function
  | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
  | other -> other

;;

let test_task_codec_rejects_malformed_execution_links () =
  let task =
    gc_make_task ~id:"task-l3" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo
  in
  let base = Masc_domain.task_to_yojson task in
  (match
     base
     |> set_json_member "execution_links" (`Assoc [])
     |> Masc_domain.task_of_yojson
   with
   | Ok decoded ->
     Alcotest.(check bool)
       "empty execution links stay unlinked"
       true
       (decoded.execution_links = Masc_domain.no_execution_links)
   | Error error ->
     Alcotest.failf "empty execution_links must remain valid: %s" error);
  List.iter
    (fun malformed ->
       match
         base
         |> set_json_member "execution_links" malformed
         |> Masc_domain.task_of_yojson
       with
       | Error _ -> ()
       | Ok _ ->
         Alcotest.failf
           "malformed execution_links was silently defaulted: %s"
           (Yojson.Safe.to_string malformed))
    [ `Null
    ; `String "op-1"
    ; `Assoc [ "operation_id", `Int 7 ]
    ; `Assoc [ "unknown", `String "value" ]
    ]
;;

let test_predecessor_codec () =
  (* Encoder omits the key when no predecessor exists. *)
  let without =
    gc_make_task ~id:"task-c1" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo
  in
  let json = Masc_domain.task_to_yojson without in
  let keys = match json with `Assoc kvs -> List.map fst kvs | _ -> [] in
  Alcotest.(check bool)
    "key omitted when None"
    false
    (List.mem "predecessor_task_id" keys);
  (* Absent key decodes to None. *)
  (match Masc_domain.task_of_yojson json with
   | Ok t ->
     Alcotest.(check (option string)) "absent -> None" None t.predecessor_task_id
   | Error e -> Alcotest.fail ("decode without key failed: " ^ e));
  (* Present string value round-trips. *)
  let with_link = { without with predecessor_task_id = Some "task-000" } in
  (match Masc_domain.task_of_yojson (Masc_domain.task_to_yojson with_link) with
   | Ok t ->
     Alcotest.(check (option string))
       "round-trip"
       (Some "task-000")
       t.predecessor_task_id
   | Error e -> Alcotest.fail ("round-trip decode failed: " ^ e))
;;

(* A Task is written back with the whole backlog, so a value put in the place
   of one that did not read would be stored as if somebody had chosen it. *)
let test_task_codec_refuses_a_field_it_cannot_read () =
  let row =
    { (gc_make_task ~id:"task-l4" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo) with
      created_by = Some "claude"
    ; predecessor_task_id = Some "task-000"
    ; cycle_count = 2
    ; files = [ "a.ml" ]
    }
    |> Masc_domain.task_to_yojson
  in
  let without key = function
    | `Assoc fields -> `Assoc (List.remove_assoc key fields)
    | other -> other
  in
  let refused label json =
    match Masc_domain.task_of_yojson json with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s was read as a Task" label
  in
  Alcotest.(check bool) "the whole row reads" true
    (Result.is_ok (Masc_domain.task_of_yojson row));
  List.iter
    (fun key -> refused ("a row without " ^ key) (without key row))
    [ "id"; "title"; "description"; "priority"; "files"; "created_at"; "status" ];
  List.iter
    (fun (key, value) ->
       refused
         (Printf.sprintf "%s = %s" key (Yojson.Safe.to_string value))
         (set_json_member key value row))
    [ "id", `Int 4
    ; "title", `Int 4
    ; "description", `List []
    ; "priority", `String "1"
    ; "files", `String "a.ml"
    ; "files", `List [ `String "a.ml"; `Int 1 ]
    ; "created_at", `Int 0
    ; "created_by", `Int 7
    ; "predecessor_task_id", `Int 7
    ; "cycle_count", `String "2"
    ];
  let ended status = Masc_domain.task_status_to_yojson status in
  List.iter
    (fun (key, status) ->
       match Masc_domain.task_status_of_yojson (set_json_member key (`Int 7) status) with
       | Error _ -> ()
       | Ok _ -> Alcotest.failf "a number as %s was read as none" key)
    [ ( "notes"
      , ended (Masc_domain.Done
          { assignee = "claude"; completed_at = gc_ancient_ts; notes = Some "done" }) )
    ; ( "reason"
      , ended (Masc_domain.Cancelled
          { cancelled_by = "claude"; cancelled_at = gc_ancient_ts; reason = Some "moot" }) )
    ]
;;

let suites =
  [ ( "links of a task"
    , [ Alcotest.test_case "an unknown predecessor is rejected" `Quick test_predecessor_unknown_rejected
      ; Alcotest.test_case
            "an open predecessor is rejected"
            `Quick
            test_predecessor_non_terminal_rejected
      ; Alcotest.test_case
            "a finished predecessor is stored"
            `Quick
            test_predecessor_terminal_accepted_and_persisted
      ; Alcotest.test_case
            "a blank predecessor is none"
            `Quick
            test_predecessor_blank_treated_as_none
      ; Alcotest.test_case
            "predecessor codec: absent and present"
            `Quick
            test_predecessor_codec
      ; Alcotest.test_case
            "creation without a contract keeps None"
            `Quick
            test_task_without_contract_keeps_none
      ; Alcotest.test_case
            "linking leaves a stated contract alone"
            `Quick
            test_link_execution_artifacts_leaves_contract_alone
      ; Alcotest.test_case
            "linking does not create a contract"
            `Quick
            test_link_execution_artifacts_does_not_create_a_contract
      ; Alcotest.test_case "Keeper Task links follow the admitted execution"
            `Quick test_keeper_task_links_follow_admitted_execution
      ; Alcotest.test_case
            "execution_links codec omits the empty value"
            `Quick
            test_execution_links_codec_omits_empty
      ; Alcotest.test_case
            "malformed execution links are rejected"
            `Quick
            test_task_codec_rejects_malformed_execution_links
      ; Alcotest.test_case
            "a field that does not read refuses the Task"
            `Quick
            test_task_codec_refuses_a_field_it_cannot_read
      ] )
  ]
