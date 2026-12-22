(** Workspace heartbeat and explicit garbage collection.

    Extracted from workspace.ml for modularity.
    Contains: heartbeat and gc. *)

open Masc_domain
open Workspace_utils
open Workspace_identity
open Workspace_backlog
open Workspace_task_id

(* Callback refs and types are now in Workspace_hooks. *)

(* Board artifact cleanup is wired via Workspace_hooks callbacks at startup. *)



type heartbeat_outcome =
  | Heartbeat_updated of string
  | Agent_file_invalid of string
  | Agent_not_found of string

let heartbeat_message = function
  | Heartbeat_updated actual_name -> Printf.sprintf "%s heartbeat updated" actual_name
  | Agent_file_invalid actual_name -> Printf.sprintf "Invalid agent file for %s" actual_name
  | Agent_not_found agent_name -> Printf.sprintf "Agent %s not found" agent_name

let heartbeat config ~agent_name =
  ensure_initialized config;
  let actual_name = resolve_agent_name config agent_name in
  let filename = safe_filename actual_name ^ ".json" in
  let agent_file = Filename.concat (agents_dir config) filename in
  if path_exists config agent_file then begin
    with_file_lock config agent_file (fun () ->
      match read_agent config agent_file with
      | Ok agent ->
          let updated = { agent with last_seen = now_iso () } in
          Workspace_agent_record.write config agent_file ~previous:(Some agent) updated;
          Heartbeat_updated actual_name
      | Error e ->
          Log.Workspace.debug
            ~diagnostic_kind:Log.Agent_decode_failure
            "heartbeat: invalid agent JSON for %s: %s" actual_name e;
          Agent_file_invalid actual_name
    )
  end else
    Agent_not_found agent_name

exception Task_archive_failed of string

(** Task-archive phase of {!gc} on its own: archive terminal tasks older than
    [days] and self-heal mis-archived non-terminal tasks, without deleting
    old messages or touching backend pubsub. Scheduled maintenance calls this;
    the manual [masc_gc] tool calls {!gc} for the full pass. Keep unresolved
    archive obligations separate from live tasks for message retention. *)
let archive_task_phase config ~days () =
  if days < 1 then invalid_arg "Workspace_gc.archive_terminal_tasks: days must be >= 1";
  ensure_initialized config;

  (* Archive terminal tasks (Done/Cancelled) that ended more than N days ago, and
        self-heal any non-terminal task a prior buggy GC pass stranded in the
        archive.

        Only terminal states are archive-eligible.  masc_transition and the
        dashboard verification resolve path read the *live* backlog only, so
        archiving a non-terminal task strands it: an AwaitingVerification
        obligation can no longer receive an authority verdict and a
        Claimed/InProgress task can no longer be released, with no unarchive
        path. Live incident: task-1537 (submitted 2026-06-29) was orphaned
        into tasks-archive.json for days because the old [not is_done]
        predicate archived every non-[Done] task, including
        AwaitingVerification.

        Archive-eligibility is decided by [task_status_is_terminal] — an
        exhaustive match over [task_status] with no [_] catch-all, so adding a
        new status forces a compile-time decision there rather than silently
        defaulting to "archive". *)
  let cutoff_time =
    let now = Time_compat.now () in
    now -. (float_of_int days *. 24. *. 60. *. 60.)
  in
  let cutoff_iso = Masc_domain.iso8601_of_unix_seconds cutoff_time in

  let live_tasks_after_gc, archived_tasks, restored, withheld, blocked, archive_drop =
    let lock_path = backlog_lock_path config in
    with_file_lock config lock_path (fun () ->
      (* Keep the archive snapshot and its cleanup on the same backlog
         revision lineage: a competing GC must not replace an orphan with a
         terminal row between this read and the drop below. *)
      let backlog =
        match read_backlog_r config with
        | Ok backlog -> backlog
        | Error message -> raise (Backlog_read_failed message)
      in
      let { orphan_candidates = orphaned; live_task_ids; blocked_task_ids; withheld_open_ids } =
        match read_archive_for_gc config ~backlog with
        | Ok inputs -> inputs
        | Error detail -> raise (Task_archive_failed ("tasks-archive.json: " ^ detail))
      in
      let cannot_move (task : task) =
        let key = String.trim task.id in
        key = "" || Task_id_set.mem key blocked_task_ids
      in
      let kept_tasks, archived_tasks =
        List.partition
          (fun task ->
             let is_terminal =
               Masc_domain.task_status_is_terminal task.task_status
             in
             (* Age is how long ago the task ended, not when it was made: a
                task opened ten days ago and finished an hour ago is still
                one of today's completions, and the Overview counts read the
                live backlog. For a terminal task the last transition is its
                Done or Cancelled time. *)
             let is_old = Masc_domain.task_last_transition_at task < cutoff_iso in
             not (is_old && is_terminal) || cannot_move task)
          backlog.tasks
      in

      (* Self-healing restore: recover non-terminal obligations a prior pass
         mis-archived. Restore only ids the backlog does not hold, so a crash
         between the backlog write and the archive drop below cannot duplicate
         a task. The ids about to be archived count as held: for each of them
         the backlog's row is the current one, and an archive copy with the
         same id is the stale one, not an obligation to bring back. *)
      let restored =
        List.filter
          (fun (t : task) ->
             not (Task_id_set.mem t.id live_task_ids))
          orphaned
      in
      let live_tasks_after_gc = kept_tasks @ restored in

      (* Archive first. The backlog commit below is the point after which an
         archived task lives only in the archive, so the archive has to hold
         it before that commit. A crash between the two writes leaves the task
         in both stores: the next pass archives it again (its row replaces the
         archive's) and then removes it from the backlog. An archive that
         cannot be read or written stops the pass here, with the backlog as it
         was. The archive lock is taken inside the backlog lock and released
         before the backlog write; nothing takes them in the other order. *)
      (match append_archive_tasks config archived_tasks with
       | Ok () -> ()
       | Error detail -> raise (Task_archive_failed detail));

      (* Restoring runs the other way: the backlog first, then the archive
         drop below. A crash between them leaves the restored task in both
         stores and the next pass drops the archive copy.
         The shared backlog lock keeps this read-modify-write on the same
         revision lineage as task creation and transitions. *)
      if archived_tasks <> [] || restored <> [] then begin
        (* [write_backlog] stamps version/last_updated at the commit point. *)
        let new_backlog = { backlog with tasks = live_tasks_after_gc } in
        write_backlog config new_backlog
      end;
      (* Drop the archive copy of every orphaned non-terminal entry, including
         any the backlog already held (a pure duplicate). Not the ones this
         pass archived: [append_archive_tasks] replaced that row with the
         backlog's, and it is the row that now holds the task. Keep the backlog
         lock until cleanup finishes so another GC cannot replace a row that
         this pass is about to drop. *)
      let archived_ids =
        List.fold_left
          (fun acc (t : task) -> Workspace_backlog.Task_id_set.add t.id acc)
          Workspace_backlog.Task_id_set.empty
          archived_tasks
      in
      let stale_orphan_ids =
        List.filter_map
          (fun (t : task) ->
             if Workspace_backlog.Task_id_set.mem t.id archived_ids
             then None
             else Some t.id)
          orphaned
      in
      let archive_drop = drop_archive_tasks config ~ids:stale_orphan_ids in
      live_tasks_after_gc, archived_tasks, restored, withheld_open_ids, blocked_task_ids, archive_drop)
  in
  let stale_count = List.length archived_tasks in
  let restore_count = List.length restored in
  let task_results = ref [] in
  List.iter (fun (t : task) ->
    let status = Masc_domain.task_status_to_string t.task_status in
    log_event config (`Assoc [
      ("type", `String "task_restored_from_archive");
      ("task_id", `String t.id);
      ("status", `String status);
      ("ts", `String (now_iso ()));
    ]);
    (Atomic.get Workspace_hooks.activity_emit_fn)
      config
      ~actor:Workspace_hooks.{ kind = "system"; id = "keeper-gc" }
      ~subject:Workspace_hooks.{ kind = "task"; id = t.id }
      ~kind:(Event_kind.Task.to_string Event_kind.Task.Restored_from_archive)
      ~payload:(`Assoc [ ("status", `String status) ])
      ~tags:[ "gc"; "self_heal"; "rfc-0220" ]
      ()
  ) restored;
  (* The backlog already holds the restored tasks, so their events are written
     first. A drop that failed then stops the pass: the archive copies stay and
     the next pass drops them. *)
  Result.iter_error
    (fun detail ->
       raise
         (Task_archive_failed
            (detail
             ^ "; the restored tasks are already in the backlog and the next pass drops their archive copies")))
    archive_drop;
  (if stale_count > 0 then
     task_results :=
       Printf.sprintf "Archived %d terminal task(s) (older than %d days)" stale_count days
       :: !task_results
   else
     task_results :=
       Printf.sprintf "No terminal tasks to archive (threshold: %d days)" days :: !task_results);
  if restore_count > 0 then
    task_results :=
      Printf.sprintf "Restored %d non-terminal task(s) from archive" restore_count
      :: !task_results;
  if not (Task_id_set.is_empty blocked && Task_id_set.is_empty withheld) then
    task_results := "Disputed Task identities were left in place" :: !task_results;
  live_tasks_after_gc, withheld, String.concat "\n" (List.rev !task_results)

let archive_terminal_tasks config ~days () =
  let live, _, summary = archive_task_phase config ~days () in
  live, summary

module Directory = Fs_compat.Retention_directory

(* Only the workspace root itself can be a link. Resolve it once, then hold
   the messages directory while expiring rows. Each captured file must still
   have the identity and content we used to decide its age. *)
let with_message_copies root f =
  let copies =
    Directory.with_root root (fun dir ->
      Directory.with_child dir messages_dirname (fun held -> f (Some held)))
  in
  match copies with
  | Some (Some ()) -> ()
  | None | Some None -> f None

let capture_suffix = ".retiring"

let load_message_copy root copies name =
  let directory = Filename.concat root messages_dirname in
  match copies with
  | None ->
      (* An absent optional mirror is fine. A link or a non-directory that
         was refused by [with_child] does not establish absence. *)
      (match Workspace_document_presence.local_presence directory with
       | Absent -> Ok None
       | Present | Unavailable _ -> Error ())
  | Some held ->
      let owner_uid = Unix.geteuid () in
      let path = Filename.concat directory name in
      Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true ~owner_uid
        ~ownership_root:root path
      |> Result.map_error (fun _ -> ())
      |> Result.map (Option.map (fun ({content; snapshot} : Fs_compat.owned_regular_file_contents) ->
          content, fun () ->
            let capture = Filename.chop_suffix name committed_message_suffix ^ capture_suffix in
            Directory.remove_if_unchanged held name ~capture ~owner_uid
              ~device:snapshot.device ~inode:snapshot.inode ~expected:content))

let message_for_retention config root copies ~name ~path =
  match config.backend with
  | FileSystem _ ->
      (match load_message_copy root copies name with
       | Ok entry -> entry
       | Error _ -> None)
  | Memory store ->
      Option.bind (key_of_path config path) (fun key ->
        match Backend.Memory.get store key with
        | Error _ -> None
        | Ok expected ->
            let remove () =
              (* Keep the authoritative key available for retry when a
                 matching copy could not be retired. A different local
                 document belongs to its own store. *)
              let ready =
                match load_message_copy root copies name with
                | Ok None -> true
                | Ok (Some (content, retire)) -> not (String.equal content expected) || retire ()
                | Error _ -> false
              in
              ready && Backend.Memory.delete_if_value store key ~expected
            in
            Some (expected, remove))

let observed_message ~path ~seq bytes =
  let ( let* ) = Option.bind in
  (* The ordinary message decoder tolerates repeated fields. Expiry must
     have one interpretation of the identity, time and task references.
     Repaired text can also hide a reference in the original bytes. *)
  let* json, repaired =
    Safe_ops.parse_json_off_fiber_with_repair_count ~context:path bytes |> Result.to_option
  in
  let* () = match json with
    | `Assoc fields when repaired = 0 ->
        let keys = List.map fst fields in
        if List.length keys = List.length (List.sort_uniq String.compare keys)
        then Some () else None
    | _ -> None
  in
  let* message = message_of_yojson json |> Result.to_option in
  let* time = Masc_domain.parse_iso8601_opt message.timestamp in
  if message.seq = seq then Some (message, time) else None

(** Explicit age-based garbage collection. The caller must choose the retention
    horizon; this layer has no default retention policy. Agent lifecycle is not
    part of GC and remains an explicit operator action. *)
let gc config ~days () =
  if days < 1 then invalid_arg "Workspace_gc.gc: days must be >= 1";
  let root = Fs_compat.realpath (masc_dir config) in
  let live_tasks_after_gc, withheld, task_summary = archive_task_phase config ~days () in
  let results = ref [ task_summary ] in
  (* The message-retention cutoff is recomputed here rather than threaded
     through: the archive pass owns its cutoff, and the two agree to well
     within the day-granularity retention window. *)
  let cutoff = Time_compat.now () -. (float_of_int days *. 24. *. 60. *. 60.) in

  (* 2. Cleanup old messages - but preserve messages referencing open tasks *)
  let messages_path = messages_dir config in
  let old_msg_count = ref 0 in
  let preserved_count = ref 0 in

  (* A disputed archive obligation still needs its messages. A missing id
     cannot identify a message, and an empty regexp would match all of them. *)
  let open_task_ids =
    let collect ids (task : task) =
      if Masc_domain.task_status_is_terminal task.task_status then ids
      else
        let id = String.trim task.id in
        if id = "" then ids else id :: ids
    in
    List.fold_left collect (Task_id_set.elements withheld) live_tasks_after_gc
  in

  (* Substring check against any open task ID.

     Old version compiled a fresh [Re.t] per (task_id × message), so a
     GC pass over M old messages with N open tasks paid M × N compiles
     before [execp] could even run.  The task ID set is fixed for the
     entire pass, so collapse it into a single alternation DFA compiled
     once outside the message loop. *)
  let mentions_open_task =
    match open_task_ids with
    | [] -> fun _ -> false
    | ids ->
        let re = Re.(compile (alt (List.map str ids))) in
        fun content -> Re.execp re content
  in

  let pending = ref 0 and uncertain = ref 0 in
  let inspect copies name =
    if not (String.contains name '/') then
      match message_seq_of_filename name with
      | None ->
          if Filename.check_suffix name capture_suffix then incr uncertain
      | Some seq ->
          let path = Filename.concat messages_path name in
          match message_for_retention config root copies ~name ~path with
          | None -> incr uncertain
          | Some (bytes, remove) ->
              match observed_message ~path ~seq bytes with
              | None -> incr uncertain
              | Some (_, time) when time >= cutoff -> ()
              | Some (msg, _) when mentions_open_task msg.content -> incr preserved_count
              | Some (msg, _) ->
                  match Workspace_broadcast.expire_if_settled config ~root ~name msg ~remove with
                  | `Removed -> incr old_msg_count
                  | `Delivery_pending -> incr pending
                  | `Unconfirmed -> incr uncertain
  in
  let visit copies name =
    Eio_guard.fair_yield ();
    match inspect copies name with
    | () -> ()
    | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
        incr uncertain;
        Log.Workspace.warn "message retention left %S unresolved (%s)" name (Printexc.to_string exn)
  in
  let names =
    match list_dir_result config messages_path with
    | Ok names -> names
    | Error detail -> raise (Sys_error detail)
  in
  if names <> [] then
    with_message_copies root (fun copies -> List.iter (visit copies) names);

  let record text = results := text :: !results in
  if !old_msg_count > 0 then
    record (Printf.sprintf "Deleted %d old message(s) (older than %d days)" !old_msg_count days);
  if !preserved_count > 0 then
    record (Printf.sprintf "Preserved %d message(s) referencing open tasks" !preserved_count);
  if !pending > 0 then
    record (Printf.sprintf "Preserved %d message(s) needed for delivery recovery" !pending);
  if !uncertain > 0 then
    record (Printf.sprintf "Could not confirm retention for %d message file(s)" !uncertain);
  if !old_msg_count + !preserved_count + !pending + !uncertain = 0 then
    record (Printf.sprintf "No old messages (threshold: %d days)" days);

  (* 3. Cleanup backend pubsub - no-op for filesystem backend *)
  let pubsub_cleanup_count = ref 0 in
  (match backend_cleanup_pubsub config ~days ~max_messages:10000 with
   | Ok count when count > 0 ->
       pubsub_cleanup_count := count;
       results := Printf.sprintf "Cleaned %d pubsub message(s) from backend" count :: !results
   | Ok _ -> ()  (* No messages to clean *)
   | Error e ->
       results := Printf.sprintf "Backend pubsub cleanup failed: %s" (Backend_types.show_error e) :: !results);

  log_event config (`Assoc [
    ("type", `String "gc");
    ("preserved", `Int !preserved_count);
    ("delivery_pending", `Int !pending);
    ("unconfirmed", `Int !uncertain);
    ("expired_messages", `Int !old_msg_count);
    ("days", `Int days);
    ("ts", `String (now_iso ()));
  ]);

  String.concat "\n" (List.rev !results)
