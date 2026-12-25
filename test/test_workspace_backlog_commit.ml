open Masc
open Test_workspace_fixture

(* ============================================================ *)
(* Input Validation Tests                                       *)
(* ============================================================ *)

(* ============================================================ *)
(* Unicode & Internationalization Tests                         *)
(* ============================================================ *)

let check_backlog_copies_use_compact_utf8 config =
  ignore (Masc_test_deps.add_task config ~title:"공유 JSON" ~priority:1
    ~description:"initial");
  let before = Workspace.read_backlog config in
  let changed =
    { before with tasks = List.map (fun (task : Masc_domain.task) ->
        { task with description = "한글\tvalue\x00tail\xff" }) before.tasks }
  in
  let caller = Domain.self () in
  let callback_ran = ref false in
  let after_commit () =
    Alcotest.(check bool) "callback stays on the caller domain" true
      (Domain.self () = caller);
    Eio.Fiber.yield ();
    callback_ran := true
  in
  (match Workspace.write_backlog_result ~after_commit config changed with
   | Error message -> Alcotest.fail message
   | Ok outcome ->
     Alcotest.(check int) "one committed revision" (before.version + 1)
       outcome.committed_revision;
     Alcotest.(check bool) "both copies settled" true
       (outcome.primary_mirror_error = None && outcome.recovery_error = None);
     Alcotest.(check bool) "callback completes without an effect error" true
       (outcome.post_commit_error = None));
  Alcotest.(check bool) "callback ran after the primary commit" true !callback_ran;
  let stored = Workspace.read_backlog config in
  (match stored.tasks with
   | [ task ] -> Alcotest.(check string) "writer sanitizes the task text"
       "한글\tvalue tail\xEF\xBF\xBD" task.description
   | _ -> Alcotest.fail "expected one persisted task");
  let read_file path = In_channel.with_open_bin path In_channel.input_all in
  let primary = Workspace.backlog_path config in
  let recovery = backlog_recovery_path config in
  let expected = Yojson.Safe.to_string (Masc_domain.backlog_to_yojson stored) in
  Alcotest.(check string) "primary contains compact UTF-8 JSON"
    expected (read_file primary);
  Alcotest.(check string) "recovery contains the same encoded bytes"
    expected (read_file recovery);
  Out_channel.with_open_text recovery (fun oc -> output_string oc "{}");
  (match Workspace_utils.with_file_lock config
     (Workspace.backlog_lock_path config)
     (fun () -> Workspace.repair_backlog_copies_result config stored) with
   | Error message -> Alcotest.fail message
   | Ok () -> ());
  Alcotest.(check string) "settlement preserves primary revision and bytes"
    expected (read_file primary);
  Alcotest.(check string) "settlement restores the same recovery bytes"
    expected (read_file recovery)

let test_backlog_copies_use_compact_utf8 () =
  with_test_env check_backlog_copies_use_compact_utf8

let test_backlog_preserves_nonfinite_handoff () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"retained handoff" ~priority:1
      ~description:"before");
    let before = Workspace.read_backlog config in
    let raw = `List [`Float Float.nan; `Float infinity; `Float neg_infinity] in
    let legacy = { before with tasks = List.map (fun (task : Masc_domain.task) ->
      { task with handoff_context = Some (Masc_domain.stored_handoff_context_of_yojson raw) })
      before.tasks } in
    let primary = Workspace.backlog_path config in
    let recovery = backlog_recovery_path config in
    let legacy_json = Masc_domain.backlog_to_yojson legacy in
    Alcotest.(check bool) "compact encoder refuses the retained nonfinite handoff" true
      (Result.is_error (Workspace_utils.encode_json_compact_with_value legacy_json));
    List.iter (fun path ->
      match Workspace_utils.write_json_result config path legacy_json with
      | Ok () -> ()
      | Error detail -> Alcotest.fail detail) [primary; recovery];
    let stored = Workspace.read_backlog config in
    let changed = { stored with tasks = List.map (fun (task : Masc_domain.task) ->
      { task with description = "after" }) stored.tasks } in
    Workspace.write_backlog config changed;
    List.iter (fun path ->
      let bytes = In_channel.with_open_bin path In_channel.input_all in
      match Masc_domain.backlog_of_yojson (Yojson.Safe.from_string bytes) with
      | Ok ({tasks = [{description = "after"; handoff_context =
              Some (Masc_domain.Handoff_unreadable {raw = value; _}); _}]; _} as copy) ->
        Alcotest.(check string) "copy contains the pretty writer's bytes"
          (Yojson.Safe.pretty_to_string (Masc_domain.backlog_to_yojson copy)) bytes;
        Alcotest.(check string) "unreadable handoff keeps each float"
          (Yojson.Safe.pretty_to_string raw) (Yojson.Safe.pretty_to_string value)
      | Ok _ -> Alcotest.failf "retained handoff or committed description missing from %s" path
      | Error detail -> Alcotest.fail detail) [primary; recovery])

let test_pooled_backlog_copies_use_compact_utf8 () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Unix.rmdir tmp_dir)
    (fun () ->
      Eio.Switch.run (fun sw ->
        let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
        let previous = Domain_pool_ref.get () in
        Domain_pool_ref.set pool;
        Fun.protect
          ~finally:(fun () ->
            match previous with
            | None -> Domain_pool_ref.clear_for_tests ()
            | Some pool -> Domain_pool_ref.set pool)
          (fun () -> check_backlog_copies_use_compact_utf8 config)))

(* The backlog lock on the FileSystem backend is a lease. These cases make
   it run out ([lock_expiry_minutes = 0]) while its holder is still between
   its read and its write, then let another acquisition commit first. *)
let backlog_lock_key config =
  match Workspace_utils.key_of_path config (Workspace.backlog_lock_path config) with
  | Some key -> key
  | None -> Alcotest.fail "the backlog lock path has no backend key"

let backlog_lock_backend config =
  match config.Workspace_utils.backend with
  | Workspace_utils.FileSystem backend -> backend
  | Workspace_utils.Memory _ -> Alcotest.fail "expected the FileSystem backend"

let backlog_lock_owner config =
  match
    Backend.FileSystem.get (backlog_lock_backend config)
      ("locks:" ^ backlog_lock_key config)
  with
  | Error _ -> None
  | Ok json ->
    Yojson.Safe.Util.(member "owner" (Yojson.Safe.from_string json) |> to_string_option)

let with_descriptions description (backlog : Masc_domain.backlog) =
  { backlog with
    tasks =
      List.map (fun (task : Masc_domain.task) -> { task with description })
        backlog.tasks }

let stored_descriptions config =
  List.map (fun (task : Masc_domain.task) -> task.description)
    (Workspace.read_backlog config).tasks

let check_recovery_copy_is_current label config =
  let copy =
    Fs_compat.load_file (backlog_recovery_path config)
    |> Yojson.Safe.from_string
    |> Masc_domain.backlog_of_yojson
  in
  Alcotest.(check bool) label true (copy = Ok (Workspace.read_backlog config))

(* Two fibers of one process share [node_id]. The second takes over the
   first's expired lease and commits; the first must not write its stale
   snapshot over that commit, nor delete the second's lock on release. *)
let test_backlog_commit_refused_after_same_process_takeover () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"lease" ~priority:1
      ~description:"initial");
    let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let lock_path = Workspace.backlog_lock_path config in
    let first_read, first_read_r = Eio.Promise.create () in
    let takeover_committed, takeover_committed_r = Eio.Promise.create () in
    let first_released, first_released_r = Eio.Promise.create () in
    let first_result = ref None in
    let takeover_revision = ref 0 in
    let owner_after_first_release = ref None in
    Eio.Fiber.both
      (fun () ->
        Workspace_utils.with_file_lock config lock_path (fun () ->
          let snapshot = Workspace.read_backlog config in
          Eio.Promise.resolve first_read_r ();
          Eio.Promise.await takeover_committed;
          first_result :=
            Some (Workspace.write_backlog_result config
                    (with_descriptions "stale" snapshot)));
        owner_after_first_release := backlog_lock_owner config;
        Eio.Promise.resolve first_released_r ())
      (fun () ->
        Eio.Promise.await first_read;
        Workspace_utils.with_file_lock config lock_path (fun () ->
          let current = Workspace.read_backlog config in
          (match
             Workspace.write_backlog_result config
               (with_descriptions "newer" current)
           with
           | Ok outcome -> takeover_revision := outcome.committed_revision
           | Error message -> Alcotest.fail message);
          Eio.Promise.resolve takeover_committed_r ();
          Eio.Promise.await first_released));
    (match !first_result with
     | Some (Error _) -> ()
     | Some (Ok outcome) ->
       Alcotest.failf "stale snapshot committed revision %d over the takeover"
         outcome.committed_revision
     | None -> Alcotest.fail "the first holder never reached its write");
    Alcotest.(check bool) "the first release left the takeover's lock in place"
      true (Option.is_some !owner_after_first_release);
    Alcotest.(check int) "the takeover's revision is the stored revision"
      !takeover_revision (Workspace.read_backlog config).version;
    Alcotest.(check (list string)) "the takeover's tasks are the stored tasks"
      [ "newer" ] (stored_descriptions config))

(* The writer's encode is queued behind a job holding the only worker. While
   it waits, its lease runs out and a simulated other holder takes the lock
   and commits the next revision. When the worker frees up, the writer must
   refuse instead of overwriting that commit with the same revision number.

   The other holder is simulated in this process: it acquires through the
   same backend value under its own owner token and writes the backlog file
   directly. Exclusion from a real second process is covered by
   test_distributed_lock_backlog_namespace ("fence excludes another
   process"), which probes the lease fence from a child process. *)
let test_queued_backlog_encode_refused_after_lease_loss () =
  with_one_worker_pool (fun ~clock:_ pool config ->
    ignore (Masc_test_deps.add_task config ~title:"queued" ~priority:1
      ~description:"initial");
    let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let lock_path = Workspace.backlog_lock_path config in
    let snapshot_read, snapshot_read_r = Eio.Promise.create () in
    let worker_busy, worker_busy_r = Eio.Promise.create () in
    let release_worker, release_worker_r = Eio.Promise.create () in
    let writer_result = ref None in
    let owner_after_writer_release = ref None in
    let other_revision = ref 0 in
    let read_snapshot = ref None in
    Eio.Fiber.all
      [ (fun () ->
          Eio.Promise.await snapshot_read;
          Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
            Eio.Promise.resolve worker_busy_r ();
            Eio.Promise.await release_worker))
      ; (fun () ->
          Workspace_utils.with_file_lock config lock_path (fun () ->
            let snapshot = Workspace.read_backlog config in
            read_snapshot := Some snapshot;
            Eio.Promise.resolve snapshot_read_r ();
            Eio.Promise.await worker_busy;
            writer_result :=
              Some (Workspace.write_backlog_result config
                      (with_descriptions "stale" snapshot)));
          owner_after_writer_release := backlog_lock_owner config)
      ; (fun () ->
          Eio.Promise.await worker_busy;
          (match
             Backend.FileSystem.acquire_lock (backlog_lock_backend config)
               ~key:(backlog_lock_key config) ~owner:"other-process"
               ~ttl_seconds:60
           with
           | Ok true -> ()
           | Ok false -> Alcotest.fail "the expired lease was not taken over"
           | Error e -> Alcotest.fail (Backend.show_error e));
          (* The worker is held, so this side reuses the writer's snapshot
             instead of reading (a cache-missing read would queue too). *)
          let current =
            match !read_snapshot with
            | Some snapshot -> snapshot
            | None -> Alcotest.fail "the writer's snapshot is missing"
          in
          let newer =
            { (with_descriptions "other process" current) with
              version = current.version + 1 }
          in
          other_revision := newer.version;
          Out_channel.with_open_bin (Workspace.backlog_path config) (fun oc ->
            output_string oc
              (Yojson.Safe.pretty_to_string (Masc_domain.backlog_to_yojson newer)));
          Eio.Promise.resolve release_worker_r ())
      ];
    (match !writer_result with
     | Some (Error _) -> ()
     | Some (Ok outcome) ->
       Alcotest.failf "queued stale snapshot committed revision %d"
         outcome.committed_revision
     | None -> Alcotest.fail "the writer never reached its write");
    Alcotest.(check (option string)) "the writer's release kept the other lock"
      (Some "other-process") !owner_after_writer_release;
    Alcotest.(check int) "the other process's revision is the stored revision"
      !other_revision (Workspace.read_backlog config).version;
    Alcotest.(check (list string)) "the other process's tasks are stored"
      [ "other process" ] (stored_descriptions config);
    ignore
      (Backend.FileSystem.release_lock (backlog_lock_backend config)
         ~key:(backlog_lock_key config) ~owner:"other-process"))

(* [last_updated] is the commit time, so a write whose encode waited for a
   worker is stamped after the wait, not when it was queued. The writer
   waits past a whole second so the two stamps cannot share one. *)
let test_queued_backlog_encode_stamps_after_the_wait () =
  with_one_worker_pool (fun ~clock pool config ->
    ignore (Masc_test_deps.add_task config ~title:"stamp" ~priority:1
      ~description:"initial");
    let lock_path = Workspace.backlog_lock_path config in
    let snapshot_read, snapshot_read_r = Eio.Promise.create () in
    let worker_busy, worker_busy_r = Eio.Promise.create () in
    let release_worker, release_worker_r = Eio.Promise.create () in
    let released_at = ref "" in
    Eio.Fiber.all
      [ (fun () ->
          Eio.Promise.await snapshot_read;
          Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
            Eio.Promise.resolve worker_busy_r ();
            Eio.Promise.await release_worker))
      ; (fun () ->
          Workspace_utils.with_file_lock config lock_path (fun () ->
            let snapshot = Workspace.read_backlog config in
            Eio.Promise.resolve snapshot_read_r ();
            Eio.Promise.await worker_busy;
            match
              Workspace.write_backlog_result config
                (with_descriptions "stamped" snapshot)
            with
            | Ok _ -> ()
            | Error message -> Alcotest.fail message))
      ; (fun () ->
          Eio.Promise.await worker_busy;
          Eio.Time.sleep clock 1.2;
          released_at := Masc_domain.now_iso ();
          Eio.Promise.resolve release_worker_r ())
      ];
    let stored = Workspace.read_backlog config in
    (* Both stamps are fixed-width RFC 3339 UTC, so text order is time order. *)
    Alcotest.(check bool)
      (Printf.sprintf "last_updated %s is not before the worker freed at %s"
         stored.last_updated !released_at)
      true
      (String.compare stored.last_updated !released_at >= 0))

(* Lock keys are relative to a workspace's .masc root, so every workspace's
   backlog lock has the same key. A fiber holding workspace A's backlog lock
   that also takes workspace B's must still commit A's backlog under A's own
   lease. If the lease were looked up by key alone, the innermost binding
   (B's) would be checked against A's lock record and A's own commit would be
   refused. *)
let test_backlog_commit_uses_its_own_workspace_lease () =
  with_test_env (fun outer ->
    ignore (Masc_test_deps.add_task outer ~title:"scoped" ~priority:1
      ~description:"initial");
    let inner_dir = temp_workspace_dir () in
    let inner =
      Masc_test_deps.with_workspace inner_dir (fun () ->
        Workspace.default_config inner_dir)
    in
    let _ = Workspace.init inner ~agent_name:None in
    Fun.protect
      ~finally:(fun () ->
        ignore (Workspace.reset inner);
        try Unix.rmdir inner_dir with Unix.Unix_error _ -> ())
      (fun () ->
        (* Both locks must be leases for the lookup to matter. *)
        ignore (backlog_lock_backend outer : Backend.FileSystem.t);
        ignore (backlog_lock_backend inner : Backend.FileSystem.t);
        Alcotest.(check string) "both workspaces use one backlog lock key"
          (backlog_lock_key outer) (backlog_lock_key inner);
        let result =
          Workspace_utils.with_file_lock outer (Workspace.backlog_lock_path outer)
            (fun () ->
              let snapshot = Workspace.read_backlog outer in
              Workspace_utils.with_file_lock inner
                (Workspace.backlog_lock_path inner) (fun () ->
                  Workspace.write_backlog_result outer
                    (with_descriptions "scoped" snapshot)))
        in
        (match result with
         | Ok _ -> ()
         | Error message ->
           Alcotest.failf "the outer workspace's own lease was refused: %s"
             message);
        Alcotest.(check (list string)) "the outer workspace stored its write"
          [ "scoped" ] (stored_descriptions outer)))

(* A config that reaches the workspace through a link names the same lock
   key but spells the base path differently. The writer must still find the
   lease this fiber holds, so the lease's loss is seen. Here the lease has
   expired and another holder has taken it over, so a write through the link
   must be refused. Had the lease been looked up by the base path as written,
   the write would have found no lease and published without any check. *)
let test_backlog_commit_through_an_alias_path_uses_the_held_lease () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"alias" ~priority:1
      ~description:"initial");
    let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let link = config.Workspace_utils.base_path ^ ".alias" in
    Unix.symlink config.Workspace_utils.base_path link;
    Fun.protect
      ~finally:(fun () -> try Unix.unlink link with Unix.Unix_error _ -> ())
      (fun () ->
        let alias =
          Masc_test_deps.with_workspace link (fun () ->
            { (Workspace.default_config link) with
              Workspace_utils.lock_expiry_minutes = 0 })
        in
        ignore (backlog_lock_backend alias : Backend.FileSystem.t);
        Alcotest.(check string) "the link names the same backlog lock key"
          (backlog_lock_key config) (backlog_lock_key alias);
        let result =
          Workspace_utils.with_file_lock config (Workspace.backlog_lock_path config)
            (fun () ->
              let snapshot = Workspace.read_backlog config in
              (match
                 Backend.FileSystem.acquire_lock (backlog_lock_backend config)
                   ~key:(backlog_lock_key config) ~owner:"other-holder"
                   ~ttl_seconds:60
               with
               | Ok true -> ()
               | Ok false -> Alcotest.fail "the expired lease was not taken over"
               | Error e -> Alcotest.fail (Backend.show_error e));
              Workspace.write_backlog_result alias
                (with_descriptions "stale" snapshot))
        in
        (match result with
         | Error _ -> ()
         | Ok outcome ->
           Alcotest.failf
             "a write through the link committed revision %d under a lease \
              another holder took over"
             outcome.committed_revision);
        Alcotest.(check (list string)) "the stored tasks are untouched"
          [ "initial" ] (stored_descriptions config);
        ignore
          (Backend.FileSystem.release_lock (backlog_lock_backend config)
             ~key:(backlog_lock_key config) ~owner:"other-holder")))

let with_copy_writes_hook hook f =
  let previous = Atomic.get Workspace.between_backlog_copy_writes_hook in
  Atomic.set Workspace.between_backlog_copy_writes_hook hook;
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace.between_backlog_copy_writes_hook previous)
    f

(* The writer is stopped between its primary write and its recovery copy
   write, with a lease that has already run out. A rival acquisition started
   right then must wait until both copies are written. If the recovery copy
   were written after the fence is released, the rival could take the lease
   over and commit a newer primary and recovery copy before the writer's
   late recovery write put its older snapshot back into the recovery copy,
   the copy a reader falls back to when the primary cannot be read.
   [write] runs under the backlog lock and makes the write being tested. *)
let check_rival_waits_between_copy_writes ~clock config ~write =
  let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
  let rival_waited = ref None in
  let hook_calls = ref 0 in
  let rival_result =
    Eio.Switch.run (fun sw ->
      let rival = ref None in
      let hook () =
        incr hook_calls;
        if !hook_calls = 1 then begin
          let takeover =
            Eio.Fiber.fork_promise ~sw (fun () ->
              Backend.FileSystem.acquire_lock (backlog_lock_backend config)
                ~key:(backlog_lock_key config) ~owner:"rival" ~ttl_seconds:60)
          in
          rival := Some takeover;
          for _ = 1 to 20 do Eio.Fiber.yield () done;
          Eio.Time.sleep clock 0.1;
          rival_waited := Some (not (Eio.Promise.is_resolved takeover))
        end
      in
      with_copy_writes_hook hook (fun () ->
        Workspace_utils.with_file_lock config (Workspace.backlog_lock_path config)
          (fun () -> write config));
      match !rival with
      | None -> None
      | Some takeover -> Some (Eio.Promise.await_exn takeover))
  in
  Alcotest.(check int) "the writer passed between its two copy writes once" 1
    !hook_calls;
  Alcotest.(check (option bool))
    "the rival waited while the writer was between its primary and recovery \
     writes"
    (Some true) !rival_waited;
  (match rival_result with
   | Some (Ok true) ->
     ignore
       (Backend.FileSystem.release_lock (backlog_lock_backend config)
          ~key:(backlog_lock_key config) ~owner:"rival")
   | Some (Ok false) -> ()
   | Some (Error e) -> Alcotest.fail (Backend.show_error e)
   | None -> Alcotest.fail "the rival never started");
  let read_file path = In_channel.with_open_bin path In_channel.input_all in
  Alcotest.(check string) "the recovery copy holds the writer's snapshot"
    (read_file (Workspace.backlog_path config))
    (read_file (backlog_recovery_path config))

let test_backlog_commit_writes_both_copies_inside_the_fence () =
  with_one_worker_pool (fun ~clock _pool config ->
    ignore (Masc_test_deps.add_task config ~title:"copies" ~priority:1
      ~description:"initial");
    let before = (Workspace.read_backlog config).version in
    check_rival_waits_between_copy_writes ~clock config ~write:(fun config ->
      let snapshot = Workspace.read_backlog config in
      match
        Workspace.write_backlog_result config
          (with_descriptions "committed" snapshot)
      with
      | Ok outcome ->
        Alcotest.(check (option string)) "the recovery copy was written" None
          outcome.recovery_error
      | Error message -> Alcotest.fail message);
    Alcotest.(check int) "the commit advanced the revision once" (before + 1)
      (Workspace.read_backlog config).version;
    Alcotest.(check (list string)) "the commit's tasks are stored"
      [ "committed" ] (stored_descriptions config))

let test_backlog_repair_writes_both_copies_inside_the_fence () =
  with_one_worker_pool (fun ~clock _pool config ->
    ignore (Masc_test_deps.add_task config ~title:"repair" ~priority:1
      ~description:"initial");
    Out_channel.with_open_text (backlog_recovery_path config) (fun oc ->
      output_string oc "{}");
    let before = (Workspace.read_backlog config).version in
    check_rival_waits_between_copy_writes ~clock config ~write:(fun config ->
      let stored = Workspace.read_backlog config in
      match Workspace.repair_backlog_copies_result config stored with
      | Ok () -> ()
      | Error message -> Alcotest.fail message);
    Alcotest.(check int) "the repair kept the revision" before
      (Workspace.read_backlog config).version)

(* On the Memory backend [publish] is called directly, outside any fence,
   and the recovery write yields. The writer's fiber is cancelled right
   after its primary write. The primary is the commit point, so the
   recovery copy, the committed observer and [after_commit] must all
   still run, as they did before the recovery write moved into [publish]. *)
let test_backlog_commit_settles_when_cancelled_after_primary () =
  with_memory_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"cancel" ~priority:1
      ~description:"initial");
    let snapshot = Workspace.read_backlog config in
    let primary_written, primary_written_r = Eio.Promise.create () in
    let cancel_sent = ref false in
    let cancelled_between_copies = ref false in
    let hook_calls = ref 0 in
    let observer_calls = ref 0 in
    let after_commit_calls = ref 0 in
    let hook () =
      incr hook_calls;
      Eio.Promise.resolve primary_written_r ();
      for _ = 1 to 5 do Eio.Fiber.yield () done;
      cancelled_between_copies := !cancel_sent
    in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      incr observer_calls);
    Fun.protect
      ~finally:(fun () ->
        Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        with_copy_writes_hook hook (fun () ->
          match
            Eio.Switch.run (fun sw ->
              Eio.Fiber.fork ~sw (fun () ->
                ignore
                  (Workspace.write_backlog_result
                     ~after_commit:(fun () -> incr after_commit_calls)
                     config
                     (with_descriptions "committed" snapshot)));
              Eio.Promise.await primary_written;
              Eio.Switch.fail sw Exit;
              cancel_sent := true)
          with
          | () -> Alcotest.fail "the writer's switch was not cancelled"
          | exception Exit -> ()));
    Alcotest.(check int) "the writer reached the point between its copies"
      1 !hook_calls;
    Alcotest.(check (list string)) "the primary commit is stored"
      [ "committed" ] (stored_descriptions config);
    check_recovery_copy_is_current "the recovery copy holds the commit" config;
    Alcotest.(check int) "the committed observer ran once" 1 !observer_calls;
    Alcotest.(check int) "after_commit ran once" 1 !after_commit_calls;
    Alcotest.(check bool)
      "the cancellation arrived while the writer was between its copies"
      true !cancelled_between_copies)

(* The repair path has the same commit point as a normal write: once both
   copies are rewritten, a cancellation must not skip the task mutation
   observer. Before this was protected, a cancellation arriving while the
   observer yielded was re-raised and the observer was skipped even though
   the repair had committed -- a different cancellation contract from
   [write_backlog_result]. *)
let test_backlog_repair_settles_when_cancelled_after_copies () =
  with_memory_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"repair-cancel" ~priority:1
      ~description:"initial");
    Out_channel.with_open_text (backlog_recovery_path config) (fun oc ->
      output_string oc "{}");
    let snapshot = Workspace.read_backlog config in
    let observer_started, observer_started_r = Eio.Promise.create () in
    let cancel_sent = ref false in
    let observer_calls = ref 0 in
    let observer_completed = ref false in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      incr observer_calls;
      Eio.Promise.resolve observer_started_r ();
      for _ = 1 to 5 do Eio.Fiber.yield () done;
      observer_completed := true);
    Fun.protect
      ~finally:(fun () ->
        Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        match
          Eio.Switch.run (fun sw ->
            Eio.Fiber.fork ~sw (fun () ->
              ignore (Workspace.repair_backlog_copies_result config snapshot));
            Eio.Promise.await observer_started;
            Eio.Switch.fail sw Exit;
            cancel_sent := true)
        with
        | () -> Alcotest.fail "the repair's switch was not cancelled"
        | exception Exit -> ());
    Alcotest.(check int) "the committed observer ran once" 1 !observer_calls;
    Alcotest.(check bool)
      "the observer completed despite the cancellation" true !observer_completed;
    check_recovery_copy_is_current "the recovery copy holds the repair" config;
    Alcotest.(check bool) "the cancellation was sent" true !cancel_sent)

let suites =
  [ ( "backlog commit"
    , [ Alcotest.test_case "backlog copies use compact UTF-8" `Quick
        test_backlog_copies_use_compact_utf8
      ; Alcotest.test_case "pooled backlog copies use compact UTF-8" `Quick
        test_pooled_backlog_copies_use_compact_utf8
      ; Alcotest.test_case "backlog preserves nonfinite floats in unreadable handoff" `Quick
        test_backlog_preserves_nonfinite_handoff
      ; Alcotest.test_case "backlog commit refused after same-process takeover" `Quick
        test_backlog_commit_refused_after_same_process_takeover
      ; Alcotest.test_case
        "queued backlog encode refused after lease loss (simulated holder)"
        `Quick test_queued_backlog_encode_refused_after_lease_loss
      ; Alcotest.test_case "backlog commit uses its own workspace's lease" `Quick
        test_backlog_commit_uses_its_own_workspace_lease
      ; Alcotest.test_case "backlog commit through an alias path uses the held lease"
        `Quick test_backlog_commit_through_an_alias_path_uses_the_held_lease
      ; Alcotest.test_case "backlog commit writes both copies inside the fence"
        `Quick test_backlog_commit_writes_both_copies_inside_the_fence
      ; Alcotest.test_case "backlog repair writes both copies inside the fence"
        `Quick test_backlog_repair_writes_both_copies_inside_the_fence
      ; Alcotest.test_case
        "backlog commit settles when cancelled after the primary write" `Quick
        test_backlog_commit_settles_when_cancelled_after_primary
      ; Alcotest.test_case
        "backlog repair settles when cancelled after both copies" `Quick
        test_backlog_repair_settles_when_cancelled_after_copies
      ; Alcotest.test_case "queued backlog encode stamps after the wait" `Quick
        test_queued_backlog_encode_stamps_after_the_wait
      ] )
  ]
