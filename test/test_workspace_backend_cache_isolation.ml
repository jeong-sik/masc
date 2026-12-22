open Alcotest

module Workspace = Masc.Workspace

let with_workspace f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:env#fs @@ fun config ->
  let guard_was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Fun.protect ~finally:(fun () -> if not guard_was_ready then Eio_guard.disable ()) (fun () ->
    ignore (Workspace.init config ~agent_name:None);
    f env config)

let memory_config config =
  let backend = Backend.Memory.create () in
  { config with Workspace_utils.backend = Workspace_utils.Memory backend }, backend

let put_memory config backend path content =
  let key = match Workspace_utils.key_of_path config path with
    | Some key -> key
    | None -> fail "fixture path is outside its workspace" in
  match Backend.Memory.set backend key content with
  | Ok () -> ()
  | Error error -> fail (Backend_types.show_error error)

let read_backlog config =
  match Workspace_backlog.read_backlog_r config with
  | Ok backlog -> backlog
  | Error detail -> fail detail

let create_task config title =
  match Workspace_task_create.add_task_with_result config ~title ~priority:1 ~description:"" with
  | Ok result -> result.task_id
  | Error error -> fail (Workspace_task_create.add_task_error_to_string error)

let has_task (backlog : Masc_domain.backlog) task_id =
  List.exists (fun (task : Masc_domain.task) -> String.equal task.id task_id) backlog.tasks

let has_named_task (backlog : Masc_domain.backlog) task_id title =
  List.exists
    (fun (task : Masc_domain.task) -> String.equal task.id task_id && String.equal task.title title)
    backlog.tasks

let copy_initial_backlog config memory backend =
  let path = Workspace_utils.backlog_path config in
  let content = In_channel.with_open_bin path In_channel.input_all in
  put_memory memory backend path content

let filesystem_cache_does_not_supply_memory () =
  with_workspace (fun _env filesystem ->
    let memory, backend = memory_config filesystem in
    copy_initial_backlog filesystem memory backend;
    let task = create_task filesystem "filesystem only" in
    check bool "filesystem has task" true (has_task (read_backlog filesystem) task);
    check bool "memory reads its own older snapshot" false (has_task (read_backlog memory) task))

let memory_read_does_not_poison_a_filesystem_mutation () =
  with_workspace (fun _env filesystem ->
    let memory, backend = memory_config filesystem in
    copy_initial_backlog filesystem memory backend;
    let first = create_task filesystem "first filesystem task" in
    check bool "memory snapshot is still old" false (has_task (read_backlog memory) first);
    let second = create_task filesystem "second filesystem task" in
    let actual = read_backlog filesystem in
    check bool "task identities remain distinct" true (not (String.equal first second));
    check bool "first task survives the second commit" true
      (has_named_task actual first "first filesystem task");
    check bool "second task was committed" true
      (has_named_task actual second "second filesystem task");
    check int "both tasks survive" 2 (List.length actual.tasks))

let filesystem_cache_cannot_promote_memory_recovery () =
  with_workspace (fun _env filesystem ->
    let memory, backend = memory_config filesystem in
    let primary = Workspace_utils.backlog_path filesystem in
    let initial = In_channel.with_open_bin primary In_channel.input_all in
    put_memory memory backend (Workspace_backlog.backlog_recovery_path memory) initial;
    let state = Workspace_utils.state_path filesystem in
    put_memory memory backend state (In_channel.with_open_bin state In_channel.input_all);
    let task = create_task filesystem "filesystem primary" in
    check bool "filesystem primary is cached" true (has_task (read_backlog filesystem) task);
    let before = In_channel.with_open_bin primary In_channel.input_all in
    (match Workspace_backlog.read_backlog_observation_with_source_r memory with
     | Ok { recovered_from = Some _; _ } -> ()
     | Ok { recovered_from = None; _ } -> fail "memory recovery was reported as a primary"
     | Error detail -> fail detail);
    (match Workspace_backlog.read_backlog_r memory with
     | Error _ -> ()
     | Ok _ -> fail "recovery became authoritative for a mutation");
    (match Workspace_task_create.add_task_with_result memory ~title:"must not commit" ~priority:1 ~description:"" with
     | Error (Workspace_task_create.Backlog_read_failed _) -> ()
     | Error ((Workspace_task_create.Goal_source_unavailable _
              | Workspace_task_create.Goal_lock_failed _
              | Workspace_task_create.Unknown_goal _
              | Workspace_task_create.Ambiguous_goal _
              | Workspace_task_create.Goal_closed _
              | Workspace_task_create.Goal_link_write_failed _
              | Workspace_task_create.Backlog_write_failed _
              | Workspace_task_create.Unexpected_error _
              | Workspace_task_create.Unknown_predecessor _
              | Workspace_task_create.Invalid_predecessor _
              | Workspace_task_create.Predecessor_not_terminal _) as error) ->
         fail ("unexpected task refusal: " ^ Workspace_task_create.add_task_error_to_string error)
     | Ok _ -> fail "task committed from a recovery snapshot");
    let primary_key = match Workspace_utils.key_of_path memory primary with
      | Some key -> key
      | None -> fail "primary path is outside its workspace" in
    (match Backend.Memory.get backend primary_key with
     | Error (Backend_types.NotFound _) -> ()
     | Error ((Backend_types.AlreadyExists _ | Backend_types.IOError _ | Backend_types.InvalidKey _) as error) ->
         fail (Backend_types.show_error error)
     | Ok _ -> fail "memory primary was created from recovery");
    check string "filesystem primary remains unchanged" before
      (In_channel.with_open_bin primary In_channel.input_all))

let memory_backlog_reads_with_enabled_guard_and_pool () =
  with_workspace (fun env filesystem ->
    let memory, backend = memory_config filesystem in
    copy_initial_backlog filesystem memory backend;
    Eio.Switch.run (fun sw ->
      let previous = Domain_pool_ref.get () in
      let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Domain_pool_ref.set pool;
      Fun.protect
        ~finally:(fun () ->
          match previous with
          | None -> Domain_pool_ref.clear_for_tests ()
          | Some previous -> Domain_pool_ref.set previous)
        (fun () -> check int "memory backlog reads under the pool" 0 (List.length (read_backlog memory).tasks))))

let invalidation_rejects_an_older_inflight_cache_fill () =
  with_workspace (fun _env filesystem ->
    let task = create_task filesystem "race-token-OLD" in
    let path = Workspace_utils.backlog_path filesystem in
    let original = In_channel.with_open_bin path In_channel.input_all in
    let stamp = Float.floor (Unix.gettimeofday ()) -. 1. in
    Unix.utimes path stamp stamp;
    let before = Unix.stat path in
    let old_title = "race-token-OLD" and new_title = "race-token-NEW" in
    let rec find_title index =
      if index + String.length old_title > String.length original then
        fail "task title absent from persisted backlog"
      else if String.sub original index (String.length old_title) = old_title then index
      else find_title (index + 1) in
    let changed = Bytes.of_string original in
    Bytes.blit_string new_title 0 changed (find_title 0) (String.length new_title);
    Workspace_backlog.invalidate_backlog_cache filesystem;
    Eio.Switch.run (fun sw ->
      let entered, signal_entered = Eio.Promise.create () in
      let resume, signal_resume = Eio.Promise.create () in
      let finished, signal_finished = Eio.Promise.create () in
      let claimed = Atomic.make false in
      let previous = Atomic.exchange Workspace_backlog.before_backlog_cache_registration_hook
          (fun () ->
            if Atomic.compare_and_set claimed false true then begin
              Eio.Promise.resolve signal_entered ();
              Eio.Promise.await resume
            end) in
      Fun.protect
        ~finally:(fun () -> Atomic.set Workspace_backlog.before_backlog_cache_registration_hook previous)
        (fun () ->
          Eio.Fiber.fork ~sw (fun () ->
            let older = read_backlog filesystem in
            Eio.Promise.resolve signal_finished older);
          Eio.Promise.await entered;
          Out_channel.with_open_bin path (fun channel -> Out_channel.output_bytes channel changed);
          Unix.utimes path before.Unix.st_atime before.Unix.st_mtime;
          let after = Unix.stat path in
          check int "replacement keeps cache size" before.Unix.st_size after.Unix.st_size;
          check bool "replacement keeps cache mtime" true
            (Float.equal before.Unix.st_mtime after.Unix.st_mtime);
          Workspace_backlog.invalidate_backlog_cache filesystem;
          check bool "new read observes the replacement" true
            (has_named_task (read_backlog filesystem) task new_title);
          Eio.Promise.resolve signal_resume ();
          check bool "in-flight read held the old value" true
            (has_named_task (Eio.Promise.await finished) task old_title);
          check bool "older read cannot overwrite the fresh cache" true
            (has_named_task (read_backlog filesystem) task new_title))))

(* A reader in another process (the TUI) cannot see the writer's clear, so
   the file version decides alone. Writers replace the file with a rename,
   so a replacement that keeps the size and the modification time still has
   a new inode. *)
let a_replacement_keeping_size_and_mtime_is_read_again () =
  with_workspace (fun _env filesystem ->
    let old_title = "stat-token-OLD" and new_title = "stat-token-NEW" in
    let task = create_task filesystem old_title in
    let path = Workspace_utils.backlog_path filesystem in
    let stamp = Float.floor (Unix.gettimeofday ()) -. 1. in
    Unix.utimes path stamp stamp;
    let first = read_backlog filesystem in
    check bool "an unchanged file is not decoded again" true
      (read_backlog filesystem == first);
    let before = Unix.stat path in
    let original = In_channel.with_open_bin path In_channel.input_all in
    let at =
      match Str.search_forward (Str.regexp_string old_title) original 0 with
      | at -> at
      | exception Not_found -> fail "task title absent from persisted backlog" in
    let changed = Bytes.of_string original in
    Bytes.blit_string new_title 0 changed at (String.length new_title);
    let replacement = path ^ ".replacement" in
    Out_channel.with_open_bin replacement (fun channel ->
      Out_channel.output_bytes channel changed);
    Unix.utimes replacement before.Unix.st_atime before.Unix.st_mtime;
    Unix.rename replacement path;
    let after = Unix.stat path in
    check int "the replacement keeps the size" before.Unix.st_size after.Unix.st_size;
    check bool "the replacement keeps the modification time" true
      (Float.equal before.Unix.st_mtime after.Unix.st_mtime);
    check bool "the replacement is another inode" true
      (before.Unix.st_ino <> after.Unix.st_ino);
    check bool "the replacement is read without an invalidation" true
      (has_named_task (read_backlog filesystem) task new_title))

let prepared_reads_follow_the_cached_filesystem_snapshot () =
  with_workspace (fun _env filesystem ->
    let memory, backend = memory_config filesystem in
    copy_initial_backlog filesystem memory backend;
    let first_task = create_task filesystem "first task" in
    let read_prepared config =
      match Workspace_backlog.read_prepared_backlog_r config with
      | Ok prepared -> prepared
      | Error detail -> fail detail
    in
    let first = read_prepared filesystem in
    check bool "raw and prepared reads share the snapshot" true
      (first.backlog == read_backlog filesystem);
    let memory_prepared = read_prepared memory in
    check int "memory projects its own task list" 0 (List.length memory_prepared.backlog.tasks);
    check bool "filesystem keeps its own prepared index" true
      (read_prepared filesystem == first);
    let second_task = create_task filesystem "second task" in
    let second = read_prepared filesystem in
    check bool "the next index contains the committed task" true
      (Workspace_backlog.Task_id_map.mem second_task second.tasks_by_id);
    check bool "the previous observation keeps the first index" true
      (Workspace_backlog.Task_id_map.mem first_task first.tasks_by_id
       && not (Workspace_backlog.Task_id_map.mem second_task first.tasks_by_id)))

let committed_cache_matches_sanitized_bytes () =
  with_workspace (fun _env filesystem ->
    let task_id = create_task filesystem "before" in
    let before = read_backlog filesystem in
    let changed = {before with tasks = List.map (fun (task : Masc_domain.task) ->
      {task with title = "수정\x00\xff"}) before.tasks} in
    Workspace_backlog.write_backlog filesystem changed;
    let misses = ref 0 in
    let previous = Atomic.exchange Workspace_backlog.before_backlog_cache_registration_hook
        (fun () -> incr misses) in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_backlog.before_backlog_cache_registration_hook previous)
      (fun () ->
        let cached = read_backlog filesystem in
        check bool "cached title came from repaired JSON" true
          (has_named_task cached task_id "수정 \u{fffd}");
        check int "first filesystem read reused the committed version" 0 !misses;
        Workspace_backlog.invalidate_backlog_cache filesystem;
        check bool "cached snapshot equals a strict file decode" true
          (cached = read_backlog filesystem);
        check int "invalidation forces one file decode" 1 !misses))

let a_failed_recovery_write_keeps_the_committed_primary () =
  with_workspace (fun _env filesystem ->
    let task_id = create_task filesystem "before" in
    let before = read_backlog filesystem in
    let recovery = Workspace_backlog.backlog_recovery_path filesystem in
    Sys.remove recovery;
    Unix.mkdir recovery 0o700;
    let changed = {before with tasks = List.map (fun (task : Masc_domain.task) ->
      {task with title = "committed"}) before.tasks} in
    (match Workspace_backlog.write_backlog_result filesystem changed with
     | Ok {recovery_error = Some _; committed_revision; _} ->
       check int "primary revision committed" (before.version + 1) committed_revision
     | Ok _ -> fail "expected a recovery-copy error"
     | Error error -> fail error);
    let cached = read_backlog filesystem in
    check bool "committed primary remains readable" true
      (has_named_task cached task_id "committed");
    Workspace_backlog.invalidate_backlog_cache filesystem;
    check bool "cache and authoritative bytes agree" true (read_backlog filesystem = cached))

let opaque_handoff_uses_its_wire_value () =
  with_workspace (fun _env filesystem ->
    ignore (create_task filesystem "retained raw value");
    let before = read_backlog filesystem in
    let handoff = Masc_domain.stored_handoff_context_of_yojson (`List [`Intlit "7"]) in
    let changed = {before with tasks = List.map (fun (task : Masc_domain.task) ->
      {task with handoff_context = Some handoff}) before.tasks} in
    Workspace_backlog.write_backlog filesystem changed;
    match (read_backlog filesystem).tasks with
    | [{handoff_context = Some (Masc_domain.Handoff_unreadable {raw = `List [`Int 7]; _}); _}] -> ()
    | _ -> fail "expected the integer parsed from disk in the retained handoff")

let first_read_reports_an_unreadable_committed_primary () =
  with_workspace (fun _env filesystem ->
    let task_id = create_task filesystem "keep in recovery" in
    Workspace_backlog.write_backlog filesystem (read_backlog filesystem);
    let path = Workspace_backlog.backlog_path filesystem in
    let permissions = (Unix.stat path).st_perm in
    Unix.chmod path 0;
    Fun.protect ~finally:(fun () -> Unix.chmod path permissions) (fun () ->
      (* A privileged test user may still be able to read mode 000. *)
      match In_channel.with_open_bin path (fun _ -> ()) with
      | () -> ()
      | exception Sys_error _ ->
        (match Workspace_backlog.read_backlog_observation_with_source_r filesystem with
         | Ok {recovered_from = Some _; observed_backlog} ->
           check bool "recovery contains the committed Task" true (has_task observed_backlog task_id)
         | Ok _ -> fail "the writer's cache concealed the unreadable primary"
         | Error error -> fail error);
        check bool "strict read still refuses recovery" true
          (Result.is_error (Workspace_backlog.read_backlog_r filesystem))))

let competing_rename_keeps_the_newer_primary () =
  with_workspace (fun _env filesystem ->
    let task_id = create_task filesystem "my-copy" in
    let before = read_backlog filesystem in
    let primary = Workspace_backlog.backlog_path filesystem in
    let newer = ref None in
    let replace_primary () =
      let written = Unix.stat primary in
      let external_copy = {before with version = before.version + 2;
        tasks = List.map (fun (task : Masc_domain.task) ->
          {task with title = "outside"}) before.tasks} in
      let sibling = primary ^ ".other-writer" in
      Out_channel.with_open_bin sibling (fun channel ->
        output_string channel (Yojson.Safe.to_string (Masc_domain.backlog_to_yojson external_copy)));
      Unix.utimes sibling written.st_atime written.st_mtime;
      Sys.rename sibling primary;
      newer := Some (read_backlog filesystem)
    in
    let previous = Atomic.exchange Workspace_backlog.between_backlog_copy_writes_hook replace_primary in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_backlog.between_backlog_copy_writes_hook previous)
      (fun () -> Workspace_backlog.write_backlog filesystem before);
    let latest = read_backlog filesystem in
    check bool "the external writer supplies the authoritative value" true
      (has_named_task latest task_id "outside");
    check bool "late settlement keeps the already decoded newer primary" true
      (Option.fold ~none:false ~some:(( == ) latest) !newer))

let message_path config seq =
  let file = Printf.sprintf "%09d_sender%s" seq Workspace_utils.committed_message_suffix in
  Filename.concat (Workspace_utils.messages_dir config) file

let write_message ?(timestamp = "2022-01-01T00:00:00Z") config seq content =
  let message : Masc_domain.message =
    { request_id = Printf.sprintf "message-%d" seq
    ; seq; from_agent = "sender"; sender_origin = None; msg_type = "broadcast"; content
    ; mention = None; routing = Resolve_mentions []; workspace_only = false
    ; mention_delivery = Mention_passive; timestamp
    ; trace_context = None; expires_at = None }
  in
  let path = message_path config seq in
  let json = Masc_domain.message_to_yojson message in
  match config.backend with
  | Memory backend -> put_memory config backend path (Yojson.Safe.to_string json)
  | FileSystem _ -> Workspace_utils.write_json config path json

let with_message_backends f =
  with_workspace (fun _env filesystem ->
    let memory, backend = memory_config filesystem in
    let state = Workspace_utils.state_path filesystem in
    put_memory memory backend state (In_channel.with_open_bin state In_channel.input_all);
    copy_initial_backlog filesystem memory backend;
    write_message memory 1 "memory-only";
    write_message filesystem 2 "disk-only";
    f filesystem memory)

let contents = List.map (fun (m : Masc_domain.message) -> m.content)

let one_backend_per_message_window () =
  with_message_backends (fun filesystem memory ->
    let newest config = contents (Workspace.get_messages_raw config ~since_seq:0 ~limit:1) in
    check (list string) "local window" ["disk-only"] (newest filesystem);
    check (list string) "missing mirror still committed" ["memory-only"] (newest memory);
    check (list string) "memory did not poison the file cache" ["disk-only"] (newest filesystem))

let memory_message_cursors () =
  with_message_backends (fun _ memory ->
    write_message memory 3 "later";
    let all = Workspace.get_all_messages_raw memory ~since_seq:0 in
    check (list string) "ascending by committed sequence" ["memory-only"; "later"] (contents all);
    check (list string) "filter sees all memory keys" ["memory-only"]
      (contents (Workspace.get_messages_matching memory ~since_seq:0 ~limit:1
                   ~keep:(fun row -> row.seq = 1)));
    check (list string) "exclusive cursor" ["later"]
      (contents (Workspace.get_all_messages_raw memory ~since_seq:1)))

let memory_message_overview () =
  with_message_backends (fun _ memory ->
    match Workspace.observe_overview ~message_limit:1 memory with
    | Workspace_absent _ -> fail "initialized Memory backend reported absent"
    | Workspace_observed { recent_messages; _ } ->
        check (list string) "overview selects the backend before the window" ["memory-only"]
          (contents recent_messages))

let replacement_while_expiring () =
  let t = Backend.Memory.create () in
  let key = "messages:1" in
  let store value =
    match Backend.Memory.set t key value with
    | Ok () -> ()
    | Error error -> fail (Backend_types.show_error error)
  in
  store "old";
  store "replacement";
  check bool "changed document retained" false (Backend.Memory.delete_if_value t key ~expected:"old");
  check bool "current snapshot removable" true (Backend.Memory.delete_if_value t key ~expected:"replacement");
  check bool "absence is not a deletion" false (Backend.Memory.delete_if_value t key ~expected:"replacement")

let gc_uses_the_selected_store () =
  with_message_backends (fun filesystem memory ->
    write_message filesystem 1 "different document at the same path";
    write_message memory 3 "without a local mirror";
    let path = message_path memory 4 in
    write_message memory 4 "has a local mirror";
    Workspace_utils.write_json memory path (Workspace_utils.read_json memory path);
    check bool "dual writer created the mirror" true (Sys.file_exists path);
    ignore (Workspace.gc memory ~days:1 ());
    check (list string) "authoritative old messages gone" []
      (contents (Workspace.get_all_messages_raw memory ~since_seq:0));
    check bool "matching mirror removed" false (Sys.file_exists path);
    check (list string) "local-only and conflicting files retained"
      ["different document at the same path"; "disk-only"]
      (contents (Workspace.get_all_messages_raw filesystem ~since_seq:0)))

let archive_requires_a_recorded_instant () =
  with_workspace (fun _env config ->
    let recent = create_task config "recent at minus nine" in
    let old = create_task config "old at plus nine" in
    let now = Time_compat.now () in
    let instant hours zone =
      let local = Masc_domain.iso8601_of_unix_seconds (now -. float_of_int hours *. 3600.) in
      String.sub local 0 (String.length local - 1) ^ zone
    in
    let finish (t : Masc_domain.task) =
      let completed_at =
        if t.id = recent then instant 29 "-09:00" (* 20 hours ago *)
        else if t.id = old then instant 19 "+09:00" (* 28 hours ago *)
        else fail "unexpected task"
      in
      { t with task_status = Done {assignee = "keeper"; completed_at; notes = None} }
    in
    let backlog = read_backlog config in
    Workspace.write_backlog config { backlog with tasks = List.map finish backlog.tasks };
    ignore (Workspace_gc.archive_terminal_tasks config ~days:1 ());
    let live = read_backlog config in
    check (list bool) "recent stays, old leaves"
      [true; false] (List.map (has_task live) [recent; old]))

let gc_requires_a_message_and_recorded_time () =
  with_workspace (fun _env config ->
    write_message config 1 "eligible";
    write_message ~timestamp:"0" config 2 "no recorded instant";
    let path = Filename.concat (Workspace_utils.messages_dir config) "unrelated.json" in
    let payload = Workspace_utils.read_json config (message_path config 1) in
    Workspace_utils.write_json config path payload;
    let mismatched = message_path config 3 in
    Workspace_utils.write_json config mismatched payload;
    let linked = message_path config 4 in
    Unix.symlink path linked;
    let ambiguous = message_path config 5 in
    (match payload with
     | `Assoc fields ->
         let stamp = List.assoc "timestamp" fields in
         let fields = List.remove_assoc "seq" fields in
         Workspace_utils.write_json config ambiguous
           (`Assoc (("seq", `Int 5) :: ("timestamp", stamp) :: fields))
     | _ -> fail "expected message");
    write_message config 6 "corrupted!";
    let corrupted = message_path config 6 in
    let bytes = In_channel.with_open_bin corrupted In_channel.input_all in
    Out_channel.with_open_bin corrupted (fun oc ->
      Out_channel.output_string oc (String.map (function '!' -> '\xff' | c -> c) bytes));
    ignore (Workspace.gc config ~days:1 ());
    check bool "repaired text retained" true (Sys.file_exists corrupted);
    check bool "identity mismatch retained" true (Sys.file_exists mismatched);
    check bool "duplicate time retained" true (Sys.file_exists ambiguous);
    check string "link retained" path (Unix.readlink linked);
    check bool "committed old message removed" false (Sys.file_exists (message_path config 1));
    check bool "invalid time is not evidence of age" true (Sys.file_exists (message_path config 2));
    check bool "unrelated JSON retained" true (Sys.file_exists path))

let gc_retains_delivery_evidence config =
  let module B = Workspace_broadcast in
  let deliveries = ref 0 in
  let previous = B.For_testing.replace_on_broadcast_mention (fun _ ->
    incr deliveries;
    B.Deferred Handler_unavailable)
  in
  Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention previous) (fun () ->
    let receipt = Workspace.broadcast ~audience:B.System_record config
        ~from_agent:"sender" ~content:"@gemini retain the receipt" |> Result.get_ok in
    let only_message () =
      match Workspace.get_all_messages_raw config ~since_seq:0 with
      | [message] -> message
      | _ -> fail "a single committed message is required"
    in
    let message = only_message () in
    check bool "pending" true (message.mention_delivery = Mention_pending);
    let path = match Workspace_utils.list_dir config (Workspace_utils.messages_dir config)
                     |> List.filter (fun name -> Option.is_some (Workspace_utils.message_seq_of_filename name)) with
      | [name] -> Filename.concat (Workspace_utils.messages_dir config) name
      | _ -> fail "no unique committed filename"
    in
    (* A crash after writing the terminal status but before removing the
       older outbox marker must not turn a rejection into a second delivery. *)
    let old = {message with timestamp = "2022-01-01T00:00:00Z"; mention_delivery = Mention_rejected} in
    Workspace_utils.write_json config path (Masc_domain.message_to_yojson old);
    deliveries := 0;
    let reconcile () = B.reconcile_pending_mentions config |> Result.get_ok in
    let marker = Filename.concat
        (Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname)
        (receipt.request_id ^ ".json") in
    let pending = {message with timestamp = old.timestamp} in
    let set_marker value = Workspace_utils.write_json config marker (Masc_domain.message_to_yojson value) in
    check int "same id, other submission time" 1 (reconcile ()).corrupt_rows;
    set_marker {pending with routing = Exact_keeper};
    check int "a different recorded route cannot be discarded" 1 (reconcile ()).corrupt_rows;
    set_marker pending;
    ignore (Workspace.gc config ~days:1 ());
    let report = reconcile () in
    check int "the original marker is settled" 1 report.outbox_rows;
    check int "no second delivery" 0 !deliveries;
    let kept = only_message () in
    check string "the actual receipt" receipt.request_id kept.request_id;
    check bool "rejected" true (kept.mention_delivery = Mention_rejected);
    check int "marker cleared" 0 (reconcile ()).outbox_rows;
    check bool "matching local marker is gone" false (Sys.file_exists marker);
    ignore (Workspace.gc config ~days:1 ());
    check (list string) "settled history can expire" []
      (contents (Workspace.get_all_messages_raw config ~since_seq:0)))

let gc_with_memory f =
  with_workspace (fun _env filesystem ->
    let memory, backend = memory_config filesystem in
    let state = Workspace_utils.state_path filesystem in
    put_memory memory backend state (In_channel.with_open_bin state In_channel.input_all);
    copy_initial_backlog filesystem memory backend;
    f memory)

let disputed_marker conflict config =
  let module B = Workspace_broadcast in
  let deliveries = ref 0 in
  let previous = B.For_testing.replace_on_broadcast_mention (fun _ ->
    incr deliveries;
    B.Deferred Handler_unavailable) in
  Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention previous) (fun () ->
    let from_agent = "sender_with_names" and content = "@gemini already delivered" in
    let request_id = Workspace_request_id.(create () |> to_string) in
    let send () = B.broadcast_once ~request_id config ~from_agent ~content in
    ignore (send () |> Result.get_ok);
    let messages () = Workspace.get_all_messages_raw config ~since_seq:0 in
    let pending = match messages () with
      | [message] -> message
      | _ -> fail "one committed message" in
    let dir = Workspace_utils.messages_dir config in
    let path = match Workspace_utils.list_dir config dir
        |> List.filter (fun name -> Option.is_some (Workspace_utils.message_seq_of_filename name)) with
      | [name] -> Filename.concat dir name
      | _ -> fail "one committed filename" in
    let marker = Filename.concat
      (Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname)
      (request_id ^ ".json") in
    let rejected = {pending with mention_delivery = Mention_rejected} in
    let changed, committed = match conflict with
      | `Number -> {pending with seq = pending.seq + 1}, rejected
      | `Sender -> {pending with from_agent = "other"}, rejected
      | `Passive -> pending, {pending with mention_delivery = Mention_passive}
      | `Origin ->
          let tagged = {pending with sender_origin = Some External_request} in
          {tagged with routing = Routing_unrecorded}, {tagged with routing = Exact_keeper}
      | `Retry -> {pending with routing = Exact_keeper}, pending
    in
    let save file message =
      Workspace_utils.write_json_result config file (Masc_domain.message_to_yojson message)
      |> Result.get_ok in
    save path committed;
    save marker changed;
    deliveries := 0;
    let report = B.reconcile_pending_mentions config |> Result.get_ok in
    check int "recovery left the disputed delivery alone" 0 !deliveries;
    ignore (send ());
    check int "no disputed wake" 0 !deliveries;
    check int "reported conflict" 1 report.corrupt_rows;
    check bool "no new row or status overwrite" true (messages () = [committed]);
    check int "disputed marker retained" 1
      (B.reconcile_pending_mentions config |> Result.get_ok).outbox_rows)

let terminal_replay config =
  let module B = Workspace_broadcast in
  let initially = ref true and wakes = ref 0 and projected = ref 0 in
  let previous = B.For_testing.replace_on_broadcast_mention (fun delivery ->
      if !initially then B.Rejected Target_not_configured
      else match delivery.mention_delivery with
        | Rejected _ -> incr projected; delivery.mention_delivery
        | Pending | Accepted | Already_accepted | Deferred _ | Passive ->
            incr wakes; B.Accepted) in
  Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention previous) (fun () ->
    let id () = Workspace_request_id.(create () |> to_string) in
    let primary = id () and extra = id () and exact = id () in
    let from_agent = "sender" in
    let check_rejected result =
      let delivery : B.broadcast_delivery = Result.get_ok result in
      match delivery.mention_delivery with
      | Rejected _ -> ()
      | Accepted | Already_accepted | Deferred _ | Pending | Passive ->
          fail "a rejected request changed its decision" in
    let send () =
      let named = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
      B.broadcast_once ~request_id:primary config ~from_agent ~content:"@alpha hello"
      |> check_rejected;
      B.broadcast_once ~request_id:extra config ~from_agent ~content:"@alpha @beta hello"
      |> check_rejected;
      B.broadcast_once_to_keeper ~request_id:exact ~recipient:named config ~from_agent ~content:"hello"
      |> check_rejected in
    send ();
    initially := false;
    send ();
    check int "a later registration cannot revive an old rejection" 0 !wakes;
    check int "the context recipient still has a projection" 1 !projected)

let disputed_predecessor config =
  let module B = Workspace_broadcast in
  let wakes = ref [] in
  let previous = B.For_testing.replace_on_broadcast_mention (fun receipt ->
    wakes := receipt.request_id :: !wakes;
    B.Deferred Handler_unavailable) in
  Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention previous) (fun () ->
    let from_agent = "sender" in
    let send request_id content =
      B.broadcast_once ~request_id config ~from_agent ~content |> Result.get_ok in
    let id () = Workspace_request_id.(create () |> to_string) in
    let first = id () and second = id () in
    ignore (send first "@alpha first");
    let row = match Workspace.get_all_messages_raw config ~since_seq:0 with
      | [message] -> message
      | _ -> fail "one pending row" in
    let marker = Filename.concat
      (Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname)
      (first ^ ".json") in
    let changed = {row with mention = Some "beta"; seq = row.seq + 2} in
    Workspace_utils.write_json_result config marker (Masc_domain.message_to_yojson changed)
    |> Result.get_ok;
    wakes := [];
    ignore (send second "@alpha later");
    ignore (send second "@alpha later");
    ignore (send (id ()) "@beta later");
    check (list string) "neither disputed recipient can be overtaken" [] !wakes;
    let third = id () in
    ignore (send third "@gamma independent");
    check (list string) "unrelated recipient can proceed" [third] !wakes)

let tied_pending_requests config =
  let module B = Workspace_broadcast in
  let called = ref [] in
  let first = "wmsg-" ^ String.make 32 'a' and second = "wmsg-" ^ String.make 32 'b' in
  let previous = B.For_testing.replace_on_broadcast_mention (fun receipt ->
    called := receipt.request_id :: !called;
    B.Deferred Handler_unavailable) in
  Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention previous) (fun () ->
    let send request_id = B.broadcast_once ~request_id config
        ~from_agent:"sender" ~content:"@alpha one slot" |> Result.get_ok in
    ignore (send first);
    let original = match Workspace.get_all_messages_raw config ~since_seq:0 with
      | [message] -> message
      | _ -> fail "one pending row" in
    let copy = Masc_domain.message_to_yojson {original with request_id = second} in
    let marker = Filename.concat
      (Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname)
      (second ^ ".json") in
    let committed = Filename.concat (Workspace_utils.messages_dir config)
        (Printf.sprintf "%09d_sender_%s%s" original.seq second Workspace_utils.committed_message_suffix) in
    List.iter (fun path -> Workspace_utils.write_json_result config path copy |> Result.get_ok)
      [marker; committed];
    called := [];
    let outcome = send second in
    check (list string) "only the earlier request runs on retry" [first] !called;
    check bool "second waits" true (outcome.mention_delivery = B.Deferred Predecessor_pending);
    called := [];
    ignore (B.reconcile_pending_mentions config |> Result.get_ok);
    check (list string) "full reconciliation chooses the same predecessor" [first] !called)

let dispute_cases =
  List.concat_map (fun (name, conflict) ->
    [ test_case (name ^ " in memory") `Quick (fun () -> gc_with_memory (disputed_marker conflict))
    ; test_case (name ^ " on disk") `Quick (fun () ->
        with_workspace (fun _ config -> disputed_marker conflict config))
    ])
    ["other sequence", `Number; "other sender", `Sender; "passive receipt", `Passive;
     "text address at retry", `Origin; "direct retry", `Retry]

let settle_with_divergent_mirror () =
  gc_with_memory (fun config ->
    let module B = Workspace_broadcast in
    let dir = Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname in
    let file id = Filename.concat dir (id ^ ".json") in
    let replaced = "independent document" in
    let previous = B.For_testing.replace_on_broadcast_mention (fun receipt ->
      Out_channel.with_open_bin (file receipt.request_id) (fun oc -> output_string oc replaced);
      B.Accepted) in
    let receipt = Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention previous)
        (fun () -> Workspace.broadcast ~audience:B.System_record config ~from_agent:"sender"
          ~content:"@gemini retain other bytes" |> Result.get_ok) in
    check int "authoritative marker cleared" 0
      (B.reconcile_pending_mentions config |> Result.get_ok).outbox_rows;
    check string "different local bytes remain" replaced
      (In_channel.with_open_bin (file receipt.request_id) In_channel.input_all))

let gc_keeps_open_task_messages () =
  gc_with_memory (fun config ->
    let task_id = create_task config "retain the evidence" in
    let text = "keep this for " ^ task_id in
    let recent = contents (Workspace.get_all_messages_raw config ~since_seq:0) in
    write_message config 2 text;
    write_message config 3 "unrelated old record";
    ignore (Workspace.gc config ~days:1 ());
    check (list string) "the open task's evidence and recent announcements" (recent @ [text])
      (contents (Workspace.get_all_messages_raw config ~since_seq:0)))

let gc_rejects_ambiguous_message_locations () =
  gc_with_memory (fun config ->
    let directory = Workspace_utils.messages_dir config in
    let target = directory ^ ".other" in
    write_message config 1 "confirmed";
    let path = message_path config 1 in
    Workspace_utils.write_json config path (Workspace_utils.read_json config path);
    Unix.rename directory target;
    Unix.symlink target directory;
    Fun.protect ~finally:(fun () -> Unix.unlink directory; Unix.rename target directory) (fun () ->
      ignore (Workspace.gc config ~days:1 ());
      check bool "local message preserved" true (Sys.file_exists path);
      check (list string) "a refused directory is not an absent mirror" ["confirmed"]
        (contents (Workspace.get_all_messages_raw config ~since_seq:0))))

let gc_skips_disputed_names_and_interrupted_removals () =
  with_workspace (fun _env config ->
    write_message config 1 "disputed";
    write_message config 2 "incomplete";
    write_message config 3 "ordinary";
    let id = Workspace_request_id.create () |> Workspace_request_id.to_string in
    let dir = Workspace_utils.messages_dir config in
    let disputed = Filename.concat dir ("000000001_sender_" ^ id ^ Workspace_utils.committed_message_suffix) in
    Unix.rename (message_path config 1) disputed;
    let incomplete = message_path config 2 in
    let held = Filename.chop_suffix incomplete Workspace_utils.committed_message_suffix ^ ".retiring" in
    Fs_compat.save_file held "interrupted";
    ignore (Workspace.gc config ~days:1 ());
    check bool "a current filename cannot authorize someone else's message" true (Sys.file_exists disputed);
    check bool "public message retained" true (Sys.file_exists incomplete);
    check string "previous capture unchanged" "interrupted" (Fs_compat.load_file held);
    check bool "unrelated expiry can still finish" false (Sys.file_exists (message_path config 3)))

let gc_in_linked_workspace () =
  with_workspace (fun _env config ->
    let root = Workspace_utils.masc_dir config in
    let runtime = Filename.concat config.base_path "runtime" in
    Unix.rename root runtime;
    Unix.symlink runtime root;
    Fun.protect ~finally:(fun () -> Unix.unlink root; Unix.rename runtime root) (fun () ->
      write_message config 1 "in linked workspace";
      let path = message_path config 1 in
      check bool "record written" true (Sys.file_exists path);
      ignore (Workspace.gc config ~days:1 ());
      check bool "expired at the recorded root" false (Sys.file_exists path);
      check string "workspace link unchanged" runtime (Unix.readlink root)))

let initialization_observes_external_removal () =
  with_workspace (fun _env config ->
    let path = Workspace_utils.state_path config in
    check bool "initialized before rename" true (Workspace_utils.is_initialized config);
    Sys.rename path (path ^ ".saved");
    check bool "immediately absent" false (Workspace_utils.is_initialized config))

let initialization_observes_external_publication () =
  with_workspace (fun _env config ->
    let path = Workspace_utils.state_path config in
    Sys.rename path (path ^ ".saved");
    check bool "absent before publish" false (Workspace_utils.is_initialized config);
    Sys.rename (path ^ ".saved") path;
    check bool "immediately present" true (Workspace_utils.is_initialized config))

let initialization_gate_uses_the_selected_backend () =
  with_workspace (fun _env filesystem ->
    let empty_memory, _ = memory_config filesystem in
    let initialized_memory, backend = memory_config filesystem in
    put_memory initialized_memory backend (Workspace_utils.state_path filesystem) "{}";
    check bool "filesystem is initialized" true (Workspace_utils.is_initialized filesystem);
    check bool "empty memory is not initialized after filesystem" false
      (Workspace_utils.is_initialized empty_memory);
    (match Workspace_utils.ensure_initialized empty_memory with
     | () -> fail "empty memory passed the initialization gate"
     | exception Workspace_utils.Not_initialized -> ());
    check bool "empty memory remains uninitialized" false (Workspace_utils.is_initialized empty_memory);
    check bool "filesystem is initialized after memory" true (Workspace_utils.is_initialized filesystem);
    check bool "second memory instance is initialized" true (Workspace_utils.is_initialized initialized_memory);
    check bool "memory instances do not share initialization" false (Workspace_utils.is_initialized empty_memory))

let () =
  run "workspace backend cache isolation"
    [ "backlog",
      [ test_case "filesystem cache does not supply memory" `Quick filesystem_cache_does_not_supply_memory
      ; test_case "memory read cannot erase a filesystem task" `Quick memory_read_does_not_poison_a_filesystem_mutation
      ; test_case "recovery is not promoted by a filesystem cache" `Quick filesystem_cache_cannot_promote_memory_recovery
      ; test_case "memory read with Eio guard and domain pool" `Quick memory_backlog_reads_with_enabled_guard_and_pool
      ; test_case "invalidation fences an older cache fill" `Quick invalidation_rejects_an_older_inflight_cache_fill
      ; test_case "committed cache matches sanitized bytes" `Quick committed_cache_matches_sanitized_bytes
      ; test_case "first read reports an unreadable committed primary" `Quick first_read_reports_an_unreadable_committed_primary
      ; test_case "recovery error keeps the committed primary" `Quick a_failed_recovery_write_keeps_the_committed_primary
      ; test_case "opaque handoff uses its wire value" `Quick opaque_handoff_uses_its_wire_value
      ; test_case "competing rename keeps the newer primary" `Quick competing_rename_keeps_the_newer_primary
      ; test_case "a same-size same-mtime replacement is read again" `Quick
          a_replacement_keeping_size_and_mtime_is_read_again
      ; test_case "prepared reads follow the cached filesystem snapshot" `Quick
          prepared_reads_follow_the_cached_filesystem_snapshot
      ]
    ; "messages",
      dispute_cases @
      [ test_case "terminal replay in memory" `Quick (fun () -> gc_with_memory terminal_replay)
      ; test_case "terminal replay on disk" `Quick
          (fun () -> with_workspace (fun _ config -> terminal_replay config))
      ; test_case "same sequence in memory" `Quick (fun () -> gc_with_memory tied_pending_requests)
      ; test_case "same sequence on disk" `Quick
          (fun () -> with_workspace (fun _ config -> tied_pending_requests config))
      ; test_case "disputed ordering in memory" `Quick (fun () -> gc_with_memory disputed_predecessor)
      ; test_case "disputed ordering on disk" `Quick
          (fun () -> with_workspace (fun _ config -> disputed_predecessor config))
      ; test_case "latest from the selected store" `Quick one_backend_per_message_window
      ; test_case "cursor and filter" `Quick memory_message_cursors
      ; test_case "dashboard observation" `Quick memory_message_overview
      ; test_case "changed message retained" `Quick replacement_while_expiring
      ; test_case "retention follows the selected store" `Quick gc_uses_the_selected_store
      ; test_case "independent outbox mirror" `Quick settle_with_divergent_mirror
      ; test_case "outbox receipt in memory" `Quick (fun () -> gc_with_memory gc_retains_delivery_evidence)
      ; test_case "outbox receipt on disk" `Quick (fun () -> with_workspace (fun _ config -> gc_retains_delivery_evidence config))
      ; test_case "messages for open tasks" `Quick gc_keeps_open_task_messages
      ; test_case "refused mirror directory" `Quick gc_rejects_ambiguous_message_locations
      ; test_case "disputed filename and prior capture" `Quick gc_skips_disputed_names_and_interrupted_removals
      ; test_case "linked workspace" `Quick gc_in_linked_workspace
      ; test_case "task retention uses recorded instants" `Quick archive_requires_a_recorded_instant
      ; test_case "expiry requires a committed time" `Quick gc_requires_a_message_and_recorded_time
      ]
    ; "initialization",
      [ test_case "gate follows the selected backend" `Quick initialization_gate_uses_the_selected_backend
      ; test_case "external removal" `Quick initialization_observes_external_removal
      ; test_case "external publication" `Quick initialization_observes_external_publication
      ]
    ]
