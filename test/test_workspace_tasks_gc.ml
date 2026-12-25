open Masc
open Test_workspace_tasks_fixture

let gc_backlog_has config task_id =
  List.exists
    (fun (t : Masc_domain.task) -> String.equal t.id task_id)
    (Workspace.read_backlog config).tasks
;;

let gc_message_path_with_content config content =
  let messages_dir = Workspace.messages_dir config in
  let matching_paths =
    Sys.readdir messages_dir
    |> Array.to_list
    |> List.filter_map (fun name ->
      let path = Filename.concat messages_dir name in
      match Workspace.read_json config path with
      | `Assoc fields ->
        (match List.assoc_opt "content" fields with
         | Some (`String actual) when String.equal actual content -> Some path
         | _ -> None)
      | _ -> None)
  in
  match matching_paths with
  | [ path ] -> path
  | paths ->
    Alcotest.failf
      "expected one message with content %S, got %d"
      content
      (List.length paths)
;;

let gc_backdate_message config ~content =
  let path = gc_message_path_with_content config content in
  let json = Workspace.read_json config path in
  let updated =
    match json with
    | `Assoc fields ->
      `Assoc (("timestamp", `String gc_ancient_ts) :: List.remove_assoc "timestamp" fields)
    | _ -> Alcotest.fail "expected message object"
  in
  Workspace.write_json config path updated;
  path
;;

(* An old AwaitingVerification obligation must survive GC in the live backlog:
   verdict commit and dashboard verification read the live backlog only, so
   archiving strands its resolution path (task-1537 incident). *)
let test_gc_preserves_awaiting_verification () =
  with_test_env (fun config ->
    let task =
      gc_make_task
        ~id:"task-900"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-900"
             })
    in
    write_tasks config [ task ];
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "awaiting_verification obligation kept in live backlog"
      true
      (gc_backlog_has config "task-900");
    Alcotest.(check bool)
      "awaiting_verification obligation not archived"
      false
      (List.mem "task-900" (archive_ids config)))
;;

(* Age is counted from when a task ended. A task opened long ago and
   finished just now is one of today's completions: archiving it by its
   creation time dropped it from the Overview's done counts, which read the
   live backlog. *)
let test_gc_ages_a_task_by_when_it_ended () =
  with_test_env (fun config ->
    let now = Masc_domain.iso8601_of_unix_seconds (Time_compat.now ()) in
    let done_at completed_at =
      Masc_domain.Done { assignee = "claude"; completed_at; notes = None }
    in
    let fresh =
      gc_make_task ~id:"task-910" ~created_at:gc_ancient_ts ~status:(done_at now)
    in
    let stale =
      gc_make_task ~id:"task-911" ~created_at:gc_ancient_ts ~status:(done_at gc_ancient_ts)
    in
    write_tasks config [ fresh; stale ];
    let _ = Workspace.gc config ~days:7 () in
    Alcotest.(check bool) "an old task finished now stays live" true
      (gc_backlog_has config "task-910");
    Alcotest.(check bool) "a task that ended long ago is archived" true
      (List.mem "task-911" (archive_ids config)))
;;

(* Self-healing: a non-terminal task stranded in the archive (the pre-fix
   symptom) is pulled back into the live backlog on the next GC pass. *)
let test_gc_restores_orphaned_nonterminal_from_archive () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-901"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-901"
             })
    in
    (* Simulate the orphaning a buggy GC pass produced: obligation lives in the
       archive only, absent from the backlog. *)
    append_archive config [ orphan ];
    Alcotest.(check bool)
      "precondition: orphan not yet in backlog"
      false
      (gc_backlog_has config "task-901");
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "orphaned obligation restored to live backlog"
      true
      (gc_backlog_has config "task-901");
    Alcotest.(check bool)
      "restored obligation removed from archive"
      false
      (List.mem "task-901" (archive_ids config)))
;;

(* The restore is reported as one activity event on the task. Readers decode
   task kinds through [Event_kind.Task.of_string]; a kind written outside that
   type reaches them as an unknown string (#42832). The wire name stays what
   stored activity rows already carry. *)
let test_gc_restore_reports_a_task_kind_readers_parse () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-905"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-905"
             })
    in
    append_archive config [ orphan ];
    let previous = Atomic.get Workspace_hooks.activity_emit_fn in
    let emitted = ref [] in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
      (fun () ->
         Atomic.set
           Workspace_hooks.activity_emit_fn
           (fun _config ~actor:_ ?subject ~kind ~payload:_ ~tags:_ () ->
              emitted := (subject, kind) :: !emitted);
         let _ = Workspace.gc config ~days:1 () in
         ());
    let task_kinds =
      List.filter_map
        (fun (subject, kind) ->
           match subject with
           | Some (entity : Workspace_hooks.activity_entity)
             when String.equal entity.kind "task" && String.equal entity.id "task-905" ->
             Some kind
           | Some _ | None -> None)
        !emitted
    in
    Alcotest.(check (list string))
      "one restore event on the task, under the stored wire name"
      [ "task.restored_from_archive" ]
      task_kinds;
    Alcotest.(check bool)
      "readers decode the kind as the restore"
      true
      (List.for_all
         (fun kind ->
            Event_kind.Task.of_string kind = Some Event_kind.Task.Restored_from_archive)
         task_kinds))
;;

(* The same GC pass that restores an archive-only non-terminal task must use the
   restored live task set when pruning old messages.  Otherwise the restored
   task survives but its old task-reference message is deleted immediately. *)
let test_gc_restored_task_preserves_old_messages_same_pass () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-904"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-904"
             })
    in
    append_archive config [ orphan ];
    let content = "verification context for task-904" in
    let _ =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record
        config
        ~from_agent:"claude"
        ~content
    in
    let message_path = gc_backdate_message config ~content in
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "orphaned obligation restored to live backlog"
      true
      (gc_backlog_has config "task-904");
    Alcotest.(check bool)
      "old message referencing restored task preserved"
      true
      (Sys.file_exists message_path))
;;

(* Regression guard: terminal (Done/Cancelled) tasks past the cutoff are still
   archived, so the fix does not disable GC's intended behaviour. *)
let test_gc_archives_terminal_tasks () =
  with_test_env (fun config ->
    let done_task =
      gc_make_task
        ~id:"task-902"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.Done
             { assignee = "claude"; completed_at = gc_ancient_ts; notes = None })
    in
    let cancelled_task =
      gc_make_task
        ~id:"task-903"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.Cancelled
             { cancelled_by = "claude"; cancelled_at = gc_ancient_ts; reason = None })
    in
    write_tasks config [ done_task; cancelled_task ];
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "done task removed from live backlog"
      false
      (gc_backlog_has config "task-902");
    Alcotest.(check bool)
      "cancelled task removed from live backlog"
      false
      (gc_backlog_has config "task-903");
    let archived = archive_ids config in
    Alcotest.(check bool) "done task archived" true (List.mem "task-902" archived);
    Alcotest.(check bool) "cancelled task archived" true (List.mem "task-903" archived))
;;

(* The backlog commit is the point after which an archived task lives only in
   the archive, so a crash right after it loses whatever the archive does not
   hold yet. [install_committed_observer] runs when the backlog commit settles: read
   the archive there. *)
(* The restored task is in the backlog before the archive copy is dropped. An
   archive that stops being readable in between makes the pass fail, leaves the
   archive as it was, and the next pass drops the copy without holding the task
   twice. *)
let test_gc_stops_when_the_archive_cannot_be_read_to_drop_a_restored_task () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-905"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-905"
             })
    in
    append_archive config [ orphan ];
    let path = Workspace_utils_paths_backend.archive_path config in
    let archive_before = Fs_compat.load_file path in
    let broken = "this is not json" in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      Fs_compat.save_file path broken);
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        match Workspace.gc config ~days:1 () with
        | (_ : string) -> Alcotest.fail "the pass finished although the archive could not be read"
        | exception Workspace.Task_archive_failed detail ->
          Alcotest.(check bool) "the error names the archive file" true
            (String_util.contains_substring detail "tasks-archive.json"));
    Alcotest.(check string) "the unreadable archive is left as it was" broken
      (Fs_compat.load_file path);
    Alcotest.(check bool) "the restored task is in the backlog" true
      (gc_backlog_has config "task-905");
    Fs_compat.save_file path archive_before;
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "the next pass drops the archive copy" false
      (List.mem "task-905" (archive_ids config));
    Alcotest.(check bool) "the task stays in the backlog" true
      (gc_backlog_has config "task-905"))
;;

let test_gc_archives_before_it_commits_the_backlog () =
  with_test_env (fun config ->
    write_tasks config [ gc_done_task "task-920"; gc_done_task "task-921" ];
    let archive_ids_at_commit = ref [] in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      archive_ids_at_commit :=
        List.sort String.compare (archive_ids config)
        :: !archive_ids_at_commit);
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () -> ignore (Workspace.gc config ~days:1 ()));
    (match !archive_ids_at_commit with
     | [ ids ] ->
       Alcotest.(check (list string))
         "the archive already holds both tasks when the backlog commit settles"
         [ "task-920"; "task-921" ]
         ids
     | commits ->
       Alcotest.fail
         (Printf.sprintf "expected one backlog commit, saw %d" (List.length commits)));
    Alcotest.(check bool) "first task left the live backlog" false
      (gc_backlog_has config "task-920");
    Alcotest.(check bool) "second task left the live backlog" false
      (gc_backlog_has config "task-921"))
;;

(* A directory where the archive file should be cannot be read as an archive.
   That is not an empty archive: GC stops before it touches the backlog, so
   the task it was about to archive stays live, and the path is left alone. *)
let test_gc_stops_before_the_backlog_when_the_archive_is_unreadable () =
  with_test_env (fun config ->
    write_tasks config [ gc_done_task "task-922" ];
    let archive_path = Workspace_utils_paths_backend.archive_path config in
    Fs_compat.mkdir_p archive_path;
    let occupant = Filename.concat archive_path "occupant" in
    Fs_compat.save_file occupant "keep";
    Fun.protect
      ~finally:(fun () ->
        Sys.remove occupant;
        Unix.rmdir archive_path)
      (fun () ->
        (match Workspace.gc config ~days:1 () with
         | (_ : string) -> Alcotest.fail "gc returned although the archive cannot be read"
         | exception Workspace.Task_archive_failed detail ->
           Alcotest.(check bool)
             "the failure names the archive file"
             true
             (String_util.contains_substring detail "tasks-archive.json"));
        Alcotest.(check bool) "the task is still live" true
          (gc_backlog_has config "task-922");
        Alcotest.(check bool) "the archive path is untouched" true
          (Sys.file_exists occupant)))
;;

let test_gc_moves_only_unambiguous_rows () =
  with_test_env (fun config ->
    let todo id = gc_make_task ~id ~created_at:gc_ancient_ts ~status:Masc_domain.Todo in
    let row = Masc_domain.task_to_yojson in
    let done_a = gc_done_task "task-950" in
    let done_b = { done_a with title = "other result" } in
    let shared = gc_done_task "task-951" in
    let blocked = gc_done_task "task-952" in
    let move = gc_done_task "task-953" in
    let restore = todo "task-954" in
    let live = [done_a; shared; done_b; todo shared.id; blocked] in
    let archived = [
      row (todo done_a.id);
      row (todo blocked.id); row blocked;
      row (todo "task-955"); row (todo "task-955");
      row (todo "task-956"); `Assoc ["id", `String " task-956 "];
      row (todo "task-957"); `Assoc ["id", `String "task-957"]
    ] in
    write_tasks config (move :: live);
    Workspace.write_json config (archive_file config)
      (`Assoc ["tasks", `List (row restore :: archived)]);
    let content = "task-955 still needs resolution" in
    ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record
              config ~from_agent:"claude" ~content);
    let message = gc_backdate_message config ~content in
    ignore (Workspace.gc config ~days:1 ());
    let after = Workspace.read_backlog config in
    Alcotest.(check bool) "only the unambiguous rows moved" true
      (after.tasks = live @ [restore]);
    Alcotest.(check bool) "the archive retained the disputed rows" true
      (archive_rows config = archived @ [row move]);
    Alcotest.(check bool) "message for disputed obligation retained" true
      (Sys.file_exists message);
    let bytes = Fs_compat.load_file (archive_file config) in
    ignore (Workspace.archive_terminal_tasks config ~days:1 ());
    Alcotest.(check bool) "retry leaves disputed backlog alone" true
      (after = Workspace.read_backlog config);
    Alcotest.(check string) "retry leaves disputed archive alone" bytes
      (Fs_compat.load_file (archive_file config)))
;;

let test_gc_retains_every_disputed_message () =
  with_test_env (fun config ->
    (* An open Task with the ids given, and nothing else wrong with it. *)
    let row ids =
      match
        Masc_domain.task_to_yojson
          (gc_make_task ~id:"" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo)
      with
      | `Assoc fields ->
        `Assoc (List.map (fun id -> "id", id) ids @ List.remove_assoc "id" fields)
      | _ -> Alcotest.fail "a Task is written as an object"
    in
    let raw =
      Yojson.Safe.to_string
        (`Assoc
          [ ( "tasks"
            , `List
                [ row [ `String "task-960"; `String "task-961" ]
                ; row [ `Null; `String "task-962" ]
                ; `Assoc [ "id", `String "task-964"; "title", `String "incomplete" ]
                ] )
          ])
    in
    Fs_compat.save_file (archive_file config) raw;
    let old_message id =
      let content = "evidence for " ^ id in
      ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record
                config ~from_agent:"claude" ~content);
      gc_backdate_message config ~content
    in
    let messages =
      List.map old_message [ "task-960"; "task-961"; "task-962"; "task-964" ]
    in
    let unrelated = old_message "task-963" in
    let summary = Workspace.gc config ~days:1 () in
    List.iter
      (fun id ->
         Alcotest.(check bool) ("the result names " ^ id) true
           (String_util.contains_substring summary id))
      [ "task-960"; "task-961"; "task-962"; "task-964" ];
    Alcotest.(check bool) "messages for all disputed identities" true
      (List.for_all Sys.file_exists messages);
    Alcotest.(check bool) "other messages expired" false (Sys.file_exists unrelated);
    Alcotest.(check string) "original archive" raw (Fs_compat.load_file (archive_file config)))
;;

let test_gc_cannot_restore_invalid_or_deleted_work () =
  with_test_env (fun config ->
    let deleted_task_id = match Masc_domain.task_deletion_task_id_of_string "task-970" with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail in
    let tombstone : Masc_domain.task_deletion_receipt =
      { deletion_id = "delete-970"; deleted_task_id; requested_at = gc_ancient_ts
      ; phase = Cleanup_verified } in
    let backlog = Workspace.read_backlog config in
    Workspace.write_backlog config { backlog with task_deletion_receipts = [tombstone] };
    let snapshot = Workspace.read_backlog config in
    let raw =
      Yojson.Safe.to_string
        (`Assoc
          [ ( "tasks"
            , `List
                (List.map
                   (fun id ->
                      Masc_domain.task_to_yojson
                        (gc_make_task ~id ~created_at:gc_ancient_ts
                           ~status:Masc_domain.Todo))
                   [ "bad/id"; "task-970" ]) )
          ])
    in
    Fs_compat.save_file (archive_file config) raw;
    ignore (Workspace.archive_terminal_tasks config ~days:1 ());
    Alcotest.(check bool) "no resurrection or invalid scheduler candidate" true
      (Workspace.read_backlog config = snapshot);
    Alcotest.(check string) "copies preserved for repair" raw (Fs_compat.load_file (archive_file config)))
;;

let test_gc_rechecks_rows_before_dropping_a_restored_task () =
  with_test_env (fun config ->
    let id = "task-958" in
    let orphan = gc_make_task ~id ~created_at:gc_ancient_ts ~status:Masc_domain.Todo in
    append_archive config [orphan];
    let disputed = List.map Masc_domain.task_to_yojson [orphan; gc_done_task id] in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      Workspace.write_json config (archive_file config) (`Assoc ["tasks", `List disputed]));
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        match Workspace.archive_terminal_tasks config ~days:1 () with
        | _ -> Alcotest.fail "a late duplicate must stop the drop"
        | exception Workspace.Task_archive_failed _ -> ());
    let live = Workspace.read_backlog config in
    Alcotest.(check bool) "restore already committed" true (live.tasks = [orphan]);
    ignore (Workspace.archive_terminal_tasks config ~days:1 ());
    Alcotest.(check bool) "no second restore" true (live = Workspace.read_backlog config);
    Alcotest.(check bool) "both disputed copies survive" true (archive_rows config = disputed))
;;

(* The backlog commit must not leave a Task nowhere readable: an archive row
   with the same id that does not decode is replaced by the row GC archives. *)
let test_gc_archives_over_a_same_id_row_that_does_not_decode () =
  with_test_env (fun config ->
    write_tasks config [ gc_done_task "task-940" ];
    Fs_compat.save_file
      (archive_file config)
      {|{"tasks":[{"id":"task-940","title":"incomplete"}]}|};
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "the task left the live backlog" false
      (gc_backlog_has config "task-940");
    let archived = archived_task config "task-940" in
    Alcotest.(check bool) "the archive holds the finished task" true
      (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* A stale non-terminal copy sits in the archive while the backlog holds the
   same task finished. The backlog's row is the current one: GC archives it
   over the stale copy, does not bring the stale copy back into the backlog,
   and does not drop the row it has just written. *)
let test_gc_archives_a_finished_task_over_its_stale_orphan_copy () =
  with_test_env (fun config ->
    let stale =
      gc_make_task
        ~id:"task-941"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-941"
             })
    in
    append_archive config [ stale ];
    write_tasks config [ gc_done_task "task-941" ];
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "the stale copy is not brought back" false
      (gc_backlog_has config "task-941");
    let archived = archived_task config "task-941" in
    Alcotest.(check bool) "the archive holds the finished task" true
      (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* The Memory backend uses the same per-path cooperative backlog/archive
   locks, without filesystem lease retries. Wait for the actual queued lock
   claimant rather than choosing a sleep duration for the interleaving. *)
let gc_wait_for_lock_waiter path =
  let rec wait () =
    if File_lock_eio.For_testing.holders_and_waiters ~lock_path:path < 2 then begin
      Eio.Fiber.yield ();
      wait ()
    end
  in
  wait ()
;;

let with_gc_memory_env f =
  Eio_main.run (fun env ->
    let fs = Eio.Stdenv.fs env in
    Fs_compat.set_fs fs;
    Workspace.with_scratch_config ~fs (fun original ->
      let config =
        { original with
          backend = Workspace_utils.Memory (Backend.Memory.create ()) }
      in
      ignore (Workspace.init config ~agent_name:None);
      f config))
;;

(* A GC queued behind a competing pass must read the orphan snapshot after
   acquiring the backlog lock. The competing pass replaces the stale orphan
   with its terminal row and removes it from the backlog while holding that
   lock. A pre-lock snapshot would resurrect the stale row and drop the
   terminal archive record. *)
let test_gc_queued_pass_preserves_new_terminal_archive () =
  with_gc_memory_env (fun config ->
    let stale = gc_make_task ~id:"task-942" ~created_at:gc_ancient_ts
        ~status:Masc_domain.Todo in
    append_archive config [ stale ];
    write_tasks config [ gc_done_task "task-942" ];
    let lock_path = Workspace_backlog.backlog_lock_path config in
    Eio.Switch.run (fun sw ->
      Workspace_utils.with_file_lock config lock_path (fun () ->
        Eio.Fiber.fork ~sw (fun () -> ignore (Workspace.gc config ~days:1 ()));
        gc_wait_for_lock_waiter lock_path;
        append_archive config [ gc_done_task "task-942" ];
        write_tasks config []));
    Alcotest.(check bool) "queued GC does not resurrect the stale obligation"
      false (gc_backlog_has config "task-942");
    let archived = archived_task config "task-942" in
    Alcotest.(check bool) "queued GC preserves the terminal archive row"
      true (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* Block restore cleanup at the archive lock. The backlog commit has settled,
   but the GC must retain its backlog lock until the stale archive copy is
   gone; otherwise another pass can archive a newer row before cleanup. *)
let test_gc_restore_holds_backlog_lock_through_archive_cleanup () =
  with_gc_memory_env (fun config ->
    let orphan = gc_make_task ~id:"task-943" ~created_at:gc_ancient_ts
        ~status:Masc_domain.Todo in
    append_archive config [ orphan ];
    let archive_path = Workspace_utils_paths_backend.archive_path config in
    let backlog_path = Workspace_backlog.backlog_lock_path config in
    let committed, resolve_committed = Eio.Promise.create () in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      Eio.Promise.resolve resolve_committed ());
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        Eio.Switch.run (fun sw ->
          Workspace_utils.with_file_lock config archive_path (fun () ->
            Eio.Fiber.fork ~sw (fun () -> ignore (Workspace.gc config ~days:1 ()));
            Eio.Promise.await committed;
            gc_wait_for_lock_waiter archive_path;
            Alcotest.(check int) "GC retains backlog lock while cleanup waits"
              1 (File_lock_eio.For_testing.holders_and_waiters ~lock_path:backlog_path))));
    Alcotest.(check bool) "restored obligation stays live" true
      (gc_backlog_has config "task-943");
    Alcotest.(check bool) "cleanup removes the stale archive copy" false
      (List.mem "task-943" (archive_ids config)))
;;

let suites =
  [ ( "archiving finished tasks"
    , [ Alcotest.test_case
            "preserves awaiting_verification"
            `Quick
            test_gc_preserves_awaiting_verification
      ; Alcotest.test_case
            "ages a task by when it ended"
            `Quick
            test_gc_ages_a_task_by_when_it_ended
      ; Alcotest.test_case
            "restores orphaned non-terminal from archive"
            `Quick
            test_gc_restores_orphaned_nonterminal_from_archive
      ; Alcotest.test_case
            "restore reports a task kind readers parse"
            `Quick
            test_gc_restore_reports_a_task_kind_readers_parse
      ; Alcotest.test_case
            "restored task preserves old messages same pass"
            `Quick
            test_gc_restored_task_preserves_old_messages_same_pass
      ; Alcotest.test_case
            "archives terminal tasks"
            `Quick
            test_gc_archives_terminal_tasks
      ; Alcotest.test_case "moves only unambiguous identities" `Quick
            test_gc_moves_only_unambiguous_rows
      ; Alcotest.test_case "GC retains every disputed reference" `Quick
            test_gc_retains_every_disputed_message
      ; Alcotest.test_case "GC cannot restore invalid or deleted work" `Quick
            test_gc_cannot_restore_invalid_or_deleted_work
      ; Alcotest.test_case "rechecks archive after restoring before cleanup" `Quick
            test_gc_rechecks_rows_before_dropping_a_restored_task
      ; Alcotest.test_case
            "archives before it commits the backlog"
            `Quick
            test_gc_archives_before_it_commits_the_backlog
      ; Alcotest.test_case
            "stops before the backlog when the archive is unreadable"
            `Quick
            test_gc_stops_before_the_backlog_when_the_archive_is_unreadable
      ; Alcotest.test_case
            "stops when the archive cannot be read to drop a restored task"
            `Quick
            test_gc_stops_when_the_archive_cannot_be_read_to_drop_a_restored_task
      ; Alcotest.test_case
            "archives over a same-id row that does not decode"
            `Quick
            test_gc_archives_over_a_same_id_row_that_does_not_decode
      ; Alcotest.test_case
            "archives a finished task over its stale orphan copy"
            `Quick
            test_gc_archives_a_finished_task_over_its_stale_orphan_copy
      ; Alcotest.test_case
            "queued GC preserves a newly terminal archive row"
            `Quick
            test_gc_queued_pass_preserves_new_terminal_archive
      ; Alcotest.test_case
            "restore holds backlog lock through archive cleanup"
            `Quick
            test_gc_restore_holds_backlog_lock_through_archive_cleanup
      ] )
  ]
