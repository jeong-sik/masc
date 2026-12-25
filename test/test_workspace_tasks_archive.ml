open Masc
open Test_workspace_tasks_fixture

let test_task_id_to_int () =
  List.iter
    (fun (id, expected) ->
       Alcotest.(check (option int)) (Printf.sprintf "%S" id) expected
         (Workspace.task_id_to_int id))
    [ "task-001", Some 1
    ; "task-999", Some 999
    ; "issue-001", None
    ; "", None
    ; "task-", None
    ]
;;

let test_next_task_number_includes_durable_event_history () =
  with_test_env (fun config ->
    let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
    let month_dir = Filename.concat events_dir "2026-08" in
    Fs_compat.mkdir_p month_dir;
    let path = Filename.concat month_dir "26.jsonl" in
    let lines =
      [ `Assoc [ "type", `String "task_transition"; "task", `String "task-537" ]
      ; `Assoc
          [ "type", `String "task_completion_verdict"
          ; "task_id", `String "task-538"
          ]
      ]
      |> List.map Yojson.Safe.to_string
      |> String.concat "\n"
    in
    Fs_compat.save_file path (lines ^ "\n");
    Alcotest.(check int)
      "durable history high-water mark"
      539
      (Workspace.next_task_number config (Workspace.read_backlog config));
    let appended =
      lines
      ^ "\n"
      ^ Yojson.Safe.to_string
          (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-612" ])
      ^ "\n"
    in
    Fs_compat.save_file path appended;
    Alcotest.(check int)
      "durable history incremental append updates high-water mark"
      613
      (Workspace.next_task_number config (Workspace.read_backlog config));
    let st_before = Unix.stat path in
    let same_size_rewrite =
      lines
      ^ "\n"
      ^ Yojson.Safe.to_string
          (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-912" ])
      ^ "\n"
    in
    Fs_compat.save_file path same_size_rewrite;
    Unix.utimes path st_before.Unix.st_atime st_before.Unix.st_mtime;
    Alcotest.(check int)
      "durable history same-size newest-file rewrite invalidates cache"
      913
      (Workspace.next_task_number config (Workspace.read_backlog config));
    Unix.unlink path;
    let rotated_999 = Filename.concat month_dir "26.999.jsonl" in
    let rotated_1000 = Filename.concat month_dir "26.1000.jsonl" in
    let stray_file = Filename.concat month_dir "zz.tmp" in
    Fs_compat.save_file
      rotated_999
      (Yojson.Safe.to_string
         (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-700" ])
       ^ "\n");
    Fs_compat.save_file
      rotated_1000
      (Yojson.Safe.to_string
         (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-750" ])
       ^ "\n");
    Fs_compat.save_file stray_file "not-a-day-file\n";
    Alcotest.(check int)
      "durable history rotated 4-digit sequence warm baseline"
      751
      (Workspace.next_task_number config (Workspace.read_backlog config));
    let st_rot = Unix.stat rotated_1000 in
    Fs_compat.save_file
      rotated_1000
      (Yojson.Safe.to_string
         (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-850" ])
       ^ "\n");
    Unix.utimes rotated_1000 st_rot.Unix.st_atime st_rot.Unix.st_mtime;
    Alcotest.(check int)
      "same-size rewrite on 26.1000.jsonl invalidates cache ahead of 26.999.jsonl and zz.tmp"
      851
      (Workspace.next_task_number config (Workspace.read_backlog config)))
;;

let test_next_task_number_rejects_unreadable_or_broken_event_history () =
  with_test_env (fun config ->
    let seed_backlog : Masc_domain.backlog =
      { tasks =
          [ { id = "task-100"
            ; title = "Restored high-water baseline"
            ; description = "backlog only reaches 100"
            ; task_status = Masc_domain.Todo
            ; priority = 1
            ; files = []
            ; created_at = "2026-08-26T00:00:00Z"
            ; created_by = None
            ; predecessor_task_id = None
            ; contract = None
            ; handoff_context = None
            ; cycle_count = 0
            ; flaw_rejections = []
            ; execution_links = Masc_domain.no_execution_links
            }
          ]
      ; last_updated = "2026-08-26T00:00:00Z"
      ; version = 1
      ; task_deletion_receipts = []
      ; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []
      ; pending_completion_rejections = []
      ; delivered_completion_rejections = []
      ; pending_completion_approvals = []
      }
    in
    Workspace.write_backlog config seed_backlog;
    let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
    let month_dir = Filename.concat events_dir "2026-08" in
    Fs_compat.mkdir_p month_dir;
    let path = Filename.concat month_dir "26.jsonl" in
    let event_line =
      Yojson.Safe.to_string
        (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-101" ])
      ^ "\n"
    in
    Fs_compat.save_file path event_line;
    (* Warm the per-file cache first so we also test that cached entries still
       reject subsequent permission failures. *)
    Alcotest.(check int)
      "warm cache observes task-101 in event history"
      102
      (Workspace.next_task_number config (Workspace.read_backlog config));
    Unix.chmod path 0o000;
    Fun.protect
      ~finally:(fun () ->
        (try Unix.chmod path 0o644 with Unix.Unix_error _ -> ()))
      (fun () ->
        let raised_on_unreadable =
          try
            ignore (Workspace.next_task_number config (Workspace.read_backlog config));
            false
          with
          | Unix.Unix_error _ | Sys_error _ -> true
        in
        Alcotest.(check bool)
          "unreadable event file propagates error instead of returning 0"
          true
          raised_on_unreadable;
        (match
           Workspace.add_task_with_result
             config
             ~title:"Must not reuse task-101"
             ~priority:1
             ~description:"unreadable event history must abort task creation"
         with
         | Ok created ->
           Alcotest.failf
             "Expected task creation to fail on unreadable event file, got %s"
             created.task_id
         | Error _ -> ());
        Alcotest.(check int)
          "backlog unchanged after rejected task creation"
          1
          (List.length (Workspace.read_backlog config).tasks));
    let broken_link = Filename.concat month_dir "27.jsonl" in
    Unix.symlink (Filename.concat month_dir "missing-target.jsonl") broken_link;
    Fun.protect
      ~finally:(fun () ->
        (try Unix.unlink broken_link with Unix.Unix_error _ -> ()))
      (fun () ->
        let raised_on_stat_failure =
          try
            ignore (Workspace.next_task_number config (Workspace.read_backlog config));
            false
          with
          | Unix.Unix_error _ | Sys_error _ -> true
        in
        Alcotest.(check bool)
          "stat failure on event file propagates error instead of returning 0"
          true
          raised_on_stat_failure;
        (match
           Workspace.add_task_with_result
             config
             ~title:"Must not ignore broken event stat"
             ~priority:1
             ~description:"stat failure in event history must abort task creation"
         with
         | Ok created ->
           Alcotest.failf
             "Expected task creation to fail on event stat error, got %s"
             created.task_id
         | Error _ -> ()));
    Alcotest.(check int)
      "after restoring readability and removing broken entry, high-water mark is 102"
      102
      (Workspace.next_task_number config (Workspace.read_backlog config));
    Fs_compat.remove_tree events_dir;
    Fs_compat.save_file events_dir "corrupted non-directory events root\n";
    Fun.protect
      ~finally:(fun () ->
        (try Unix.unlink events_dir with Unix.Unix_error _ -> ()))
      (fun () ->
        let raised_on_non_dir_root =
          try
            ignore (Workspace.next_task_number config (Workspace.read_backlog config));
            false
          with
          | Unix.Unix_error _ | Sys_error _ -> true
        in
        Alcotest.(check bool)
          "non-directory .masc/events root propagates error instead of returning 0"
          true
          raised_on_non_dir_root;
        (match
           Workspace.add_task_with_result
             config
             ~title:"Must not allocate ID when .masc/events is a regular file"
             ~priority:1
             ~description:"non-directory .masc/events must abort task creation"
         with
         | Ok created ->
           Alcotest.failf
             "Expected task creation to fail when .masc/events is a regular file, got %s"
             created.task_id
         | Error _ -> ());
        Alcotest.(check int)
          "backlog unchanged when .masc/events is a regular file"
          1
          (List.length (Workspace.read_backlog config).tasks)))
;;

let test_append_archive_tasks () =
  with_test_env (fun config ->
    let task : Masc_domain.task =
      { id = "task-test"
      ; title = "Archive Test"
      ; description = "Test description"
      ; task_status =
          Masc_domain.Done
            { assignee = "claude"; completed_at = "2026-01-01T00:00:00Z"; notes = None }
      ; priority = 1
      ; files = []
      ; created_at = "2026-01-01T00:00:00Z"
      ; created_by = None
      ; predecessor_task_id = None
      ; contract = None
      ; handoff_context = None
      ; cycle_count = 0
      ; flaw_rejections = []
      ; execution_links = Masc_domain.no_execution_links
      }
    in
    append_archive config [ task ];
    (* Add a new task to verify archive max ID is checked *)
    let created =
      Masc_test_deps.add_task config ~title:"New Task" ~priority:1 ~description:""
    in
    Alcotest.(check string) "the archived id takes no number" "task-001" created.task_id)
;;

let archive_append_error config tasks =
  match Workspace.append_archive_tasks config tasks with
  | Ok () -> Alcotest.fail "append reported success on an archive it cannot read"
  | Error detail -> detail
;;

(* A file that is not an archive stays exactly as it was: the append reports
   the failure and does not replace it with a new archive of one task. *)
let test_append_archive_tasks_refuses_a_file_that_is_not_an_archive () =
  List.iter
    (fun (label, content) ->
      with_test_env (fun config ->
        let path = archive_file config in
        Fs_compat.save_file path content;
        let detail = archive_append_error config [ gc_done_task "task-930" ] in
        Alcotest.(check bool)
          (label ^ ": the error names the archive file")
          true
          (String_util.contains_substring detail "tasks-archive.json");
        Alcotest.(check string)
          (label ^ ": the file is untouched")
          content
          (Fs_compat.load_file path)))
    [ "not json", "this is not json"
    ; "blank", ""
    ; "no tasks list", {|{"last_updated":"2026-01-01T00:00:00Z"}|}
    ; "tasks is not a list", {|{"tasks":"task-1"}|}
    ]
;;

(* The same files stay as they were when rows are dropped: rewriting the
   archive from what could not be read would erase every row it holds. *)
let test_drop_archive_tasks_refuses_a_file_that_is_not_an_archive () =
  List.iter
    (fun (label, content) ->
      with_test_env (fun config ->
        let path = archive_file config in
        Fs_compat.save_file path content;
        (match Workspace_task_id.drop_archive_tasks config ~ids:[ "task-930" ] with
         | Ok () -> Alcotest.fail (label ^ ": the drop reported success on an archive it cannot read")
         | Error detail ->
           Alcotest.(check bool)
             (label ^ ": the error names the archive file")
             true
             (String_util.contains_substring detail "tasks-archive.json"));
        Alcotest.(check string)
          (label ^ ": the file is untouched")
          content
          (Fs_compat.load_file path)))
    [ "not json", "this is not json"
    ; "blank", ""
    ; "no tasks list", {|{"last_updated":"2026-01-01T00:00:00Z"}|}
    ; "tasks is not a list", {|{"tasks":"task-1"}|}
    ]
;;

let test_archive_writers_refuse_ambiguous_targets () =
  with_test_env (fun config ->
    let path = archive_file config in
    let raw = {|{"tasks":[{"id":"task-960"},{"id":"task-960"},{"id":"task-961","id":"task-962"}]}|} in
    Fs_compat.save_file path raw;
    let duplicate = gc_done_task "task-963" in
    Alcotest.(check bool) "duplicate input refused" true
      (Result.is_error (Workspace.append_archive_tasks config [duplicate; duplicate]));
    List.iter (fun id ->
      Alcotest.(check bool) "ambiguous replacement refused" true
        (Result.is_error (Workspace.append_archive_tasks config [gc_done_task id]));
      Alcotest.(check bool) "ambiguous drop refused" true
        (Result.is_error (Workspace_task_id.drop_archive_tasks config ~ids:[id])))
      ["task-960"; "task-961"; "task-962"];
    Alcotest.(check string) "no archive write" raw (Fs_compat.load_file path))
;;

let test_archive_lookup_refuses_hidden_alias () =
  with_test_env (fun config ->
    let task_id = "task-973" in
    let row = Masc_domain.task_to_yojson (gc_done_task task_id) in
    let path = archive_file config in
    let lookup rows =
      Fs_compat.save_file path (Yojson.Safe.to_string (`Assoc ["tasks", `List rows]));
      Workspace_task_id.read_archived_task_r config ~task_id
    in
    (match lookup [row] with
     | Ok (Some _) -> ()
     | _ -> Alcotest.fail "missing the original archived task");
    List.iter (fun alias ->
      Alcotest.(check bool) "ambiguous archive" true (Result.is_error (lookup [row; alias])))
      [ `Assoc ["id", `String " task-973 "]
      ; `Assoc ["id", `String "another"; "id", `String task_id] ])
;;

let allocation_pool_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Workspace_task_id.allocate_reserved"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* The history a number is checked against is read on a worker, and an
   unreadable history still comes back as the [Error] it is without one. *)
let test_task_number_is_allocated_on_the_pool () =
  with_test_env ~pooled:true (fun config ->
    let month_dir =
      Filename.concat (Filename.concat (Workspace.masc_dir config) "events") "2026-08" in
    Fs_compat.mkdir_p month_dir;
    let path = Filename.concat month_dir "26.jsonl" in
    let record id =
      Fs_compat.save_file path
        (Yojson.Safe.to_string (`Assoc [ "type", `String "task_transition"; "task", `String id ])
         ^ "\n") in
    let next () =
      Workspace_task_id.next_task_number_r config (Workspace.read_backlog config) ~count:1 in
    let before = allocation_pool_jobs () in
    record "task-537";
    Alcotest.(check (result int string)) "after the newest event" (Ok 538) (next ());
    Alcotest.(check int) "one pool job" 1 (allocation_pool_jobs () - before);
    record (Printf.sprintf "task-%d0" max_int);
    Alcotest.(check bool) "a number past the range is an error" true
      (Result.is_error (next ())))
;;

let test_task_number_reserves_aliases_and_entire_batch () =
  with_test_env (fun config ->
    let next count =
      Workspace_task_id.next_task_number_r config (Workspace.read_backlog config) ~count in
    let expect n = function
      | Ok actual -> Alcotest.(check int) "next number" n actual
      | Error detail -> Alcotest.fail detail in
    write_tasks config [gc_done_task " task-970 "];
    expect 971 (next 1);
    let path = archive_file config in
    Fs_compat.save_file path {|{"tasks":[{"id":" task-972 "}]}|};
    expect 973 (next 2);
    let numbered n = gc_done_task (Printf.sprintf "task-%d" n) in
    write_tasks config [numbered (max_int - 1)];
    expect max_int (next 1);
    Alcotest.(check bool) "second number would wrap" true (Result.is_error (next 2));
    write_tasks config [numbered max_int];
    Alcotest.(check bool) "single number would wrap" true (Result.is_error (next 1));
    write_tasks config [gc_done_task (Printf.sprintf "task-%d0" max_int)];
    Alcotest.(check bool) "oversize number cannot vanish" true (Result.is_error (next 1));
    write_tasks config [];
    List.iter (fun raw ->
      Fs_compat.save_file path raw;
      Alcotest.(check bool) "unknown archive maximum" true (Result.is_error (next 1));
      Alcotest.(check string) "no replacement of damaged archive" raw (Fs_compat.load_file path))
      [ "broken"; ""; {|{"tasks":null}|}; {|{"tasks":[],"tasks":[{"id":"task-970"}]}|}
      ; {|{"tasks":[{"id":"task-001","id":"task-972"}]}|}; {|{"tasks":[{}]}|}
      ; {|{"tasks":[{"id":42}]}|} ])
;;

(* Only the tasks given replace anything. A row with no id is not a duplicate
   of anything, and two rows that share an id are not ours to merge: the rule
   [drop_archive_tasks] already applies to the same file. *)
let test_append_archive_tasks_keeps_the_rows_it_does_not_replace () =
  with_test_env (fun config ->
    Fs_compat.save_file
      (archive_file config)
      {|{"tasks":[{"title":"row with no id"},{"id":"task-943","title":"first copy"},{"id":"task-943","title":"second copy"}]}|};
    append_archive config [ gc_done_task "task-931" ];
    let rows = archive_rows config in
    Alcotest.(check int) "the three rows and the new one" 4 (List.length rows);
    let titles = List.filter_map (fun row -> Json_util.get_string row "title") rows in
    List.iter
      (fun title -> Alcotest.(check bool) (title ^ " survived") true (List.mem title titles))
      [ "row with no id"; "first copy"; "second copy"; "GC task-931" ])
;;

(* The tasks given are the current copies. An archive row with the same id that
   does not decode as a Task must not stand in for one. *)
let test_append_archive_tasks_replaces_a_row_that_does_not_decode () =
  with_test_env (fun config ->
    Fs_compat.save_file
      (archive_file config)
      {|{"tasks":[{"id":"task-942","title":"incomplete"}]}|};
    append_archive config [ gc_done_task "task-942" ];
    let archived = archived_task config "task-942" in
    Alcotest.(check bool) "the row is the Done task given" true
      (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* A missing archive is an empty one: the first append creates it. *)
let test_append_archive_tasks_creates_the_archive () =
  with_test_env (fun config ->
    Alcotest.(check bool) "precondition: no archive yet" false
      (Sys.file_exists (archive_file config));
    append_archive config [ gc_done_task "task-932" ];
    Alcotest.(check (list int)) "the archive holds the task" [ 932 ]
      (Workspace.read_archive_task_ids config))
;;

let suites =
  [ ( "archive file and task numbers"
    , [ Alcotest.test_case "an id is read as a number" `Quick test_task_id_to_int
      ; Alcotest.test_case
            "durable history high-water mark"
            `Quick
            test_next_task_number_includes_durable_event_history
      ; Alcotest.test_case "allocated on the pool" `Quick
            test_task_number_is_allocated_on_the_pool
      ; Alcotest.test_case "reserves padded ids and the whole batch" `Quick
            test_task_number_reserves_aliases_and_entire_batch
      ; Alcotest.test_case "archive read rejects a hidden id alias" `Quick
            test_archive_lookup_refuses_hidden_alias
      ; Alcotest.test_case
            "durable history unreadable or broken file rejects id reuse"
            `Quick
            test_next_task_number_rejects_unreadable_or_broken_event_history
      ; Alcotest.test_case "an archived id without a number" `Quick test_append_archive_tasks
      ; Alcotest.test_case "rejects ambiguous write targets" `Quick
            test_archive_writers_refuse_ambiguous_targets
      ; Alcotest.test_case
            "append refuses a file that is not an archive"
            `Quick
            test_append_archive_tasks_refuses_a_file_that_is_not_an_archive
      ; Alcotest.test_case "drop refuses a file that is not an archive" `Quick
            test_drop_archive_tasks_refuses_a_file_that_is_not_an_archive
      ; Alcotest.test_case
            "append keeps the rows it does not replace"
            `Quick
            test_append_archive_tasks_keeps_the_rows_it_does_not_replace
      ; Alcotest.test_case
            "append replaces a row that does not decode"
            `Quick
            test_append_archive_tasks_replaces_a_row_that_does_not_decode
      ; Alcotest.test_case
            "append creates a missing archive"
            `Quick
            test_append_archive_tasks_creates_the_archive
      ] )
  ]
