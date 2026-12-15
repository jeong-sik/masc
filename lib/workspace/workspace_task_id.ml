(** Workspace Task ID - Task ID parsing and archive management.

    Extracted from workspace_state.ml. *)

open Masc_domain
open Workspace_utils

module Laws = Workspace_task_lifecycle_laws

type task_number = Number of int | Unnumbered | Out_of_range

let task_number id =
  let id = String.trim id in
  let prefix = "task-" in
  let prefix_len = String.length prefix in
  if String.length id <= prefix_len || not (String.starts_with ~prefix id)
  then Unnumbered
  else
    let suffix = String.sub id prefix_len (String.length id - prefix_len) in
    match int_of_string_opt suffix with
    | Some n -> Number n
    | None when String.for_all Char.Ascii.is_digit suffix -> Out_of_range
    | None -> Unnumbered

let task_id_to_int id =
  match task_number id with
  | Number n -> Some n
  | Out_of_range | Unnumbered -> None

(* A missing file is empty. A writer must never turn a failed read or
   duplicate tasks fields into permission to replace the archive. *)
let read_archive_entries_r config =
  match read_json_doc config (archive_path config) with
  | Ok None -> Ok []
  | Error error -> Error (json_doc_error_to_string error)
  | Ok (Some (`Assoc fields)) ->
    (match Laws.locate (fun (key, _) -> String.equal key "tasks") fields with
     | Unique (_, `List entries) -> Ok entries
     | Unique _ | Missing | Ambiguous -> Error "archive needs one tasks list")
  | Ok (Some _) -> Error "archive must be an object"

let read_archive_entries config =
  match read_archive_entries_r config with
  | Ok rows -> rows
  | Error detail ->
    Log.Workspace.warn "could not list tasks-archive.json: %s" detail;
    []

let id_field fields = Laws.locate (fun (key, _) -> String.equal key "id") fields

let archive_identity_of_row (row : Yojson.Safe.t) =
  match row with
  | `Assoc fields ->
    (match id_field fields with
     | Unique (_, `String id) when String.trim id <> "" -> Some id
     | Unique _ | Missing | Ambiguous -> None)
  | _ -> None

let read_archive_task_ids config =
  List.filter_map (fun task ->
    match archive_identity_of_row task with
    | Some id -> task_id_to_int id
    | None -> None
  ) (read_archive_entries config)

module Archive_ids = Map.Make (String)
module Archive_id_set = Workspace_backlog.Task_id_set
type archive_identity = Unique of Yojson.Safe.t | Ambiguous
type archive_index = { rows : archive_identity Archive_ids.t; unidentified : bool }

let archive_status_cache : archive_index File_version_cache.t = File_version_cache.create ()

let archive_index config =
  let decode () =
    read_archive_entries_r config |> Result.map (fun entries ->
      List.fold_left (fun index row ->
        match archive_identity_of_row row with
        | None ->
            let rows = match row with
              | `Assoc fields ->
                List.fold_left (fun rows -> function
                  | "id", `String id -> Archive_ids.add (String.trim id) Ambiguous rows
                  | _ -> rows) index.rows fields
              | _ -> index.rows
            in
            { rows; unidentified = true }
        | Some id ->
            let key = String.trim id in
            let entry =
              if key <> id || Archive_ids.mem key index.rows then Ambiguous else Unique row in
            { index with rows = Archive_ids.add key entry index.rows })
        { rows = Archive_ids.empty; unidentified = false } entries) in
  match config.backend with
  | Memory _ -> decode ()
  | FileSystem _ -> File_version_cache.load archive_status_cache (archive_path config) ~decode

let read_archived_task_row_r config ~task_id =
  let open Result.Syntax in
  let* index = archive_index config in
  match Archive_ids.find_opt (String.trim task_id) index.rows with
  | _ when String.trim task_id <> task_id -> Error "archive lookup needs a canonical Task id"
  | Some Ambiguous -> Error "archive contains ambiguous requested Task identities"
  | Some (Unique row) -> Ok (Some row)
  | None when index.unidentified -> Error "archive has unidentified rows; requested Task absence is unconfirmed"
  | None -> Ok None

let read_archived_task_r config ~task_id =
  Result.bind (read_archived_task_row_r config ~task_id) (function
    | None -> Ok None
    | Some row -> task_of_yojson row |> Result.map Option.some)

let read_archived_task_status_r config ~task_id =
  let open Result.Syntax in
  let* row = read_archived_task_row_r config ~task_id in
  match row with
  | None -> Ok None
  | Some row ->
      let* _task = task_of_yojson row in
      Task_status_observation.of_yojson row |> Result.map Option.some

(* Index each snapshot once. First-row indexes and decoding only the
   non-terminal rows would both hide collisions with terminal or malformed
   siblings. A padded spelling also reserves its canonical key. *)
let track_id (seen, blocked) id =
  let key = String.trim id in
  if key <> id || Archive_id_set.mem key seen || Result.is_error (validate_task_id_r id) then
    seen, Archive_id_set.add key blocked
  else Archive_id_set.add key seen, blocked

let task_ids tasks =
  List.fold_left (fun index (task : task) -> track_id index task.id)
    (Archive_id_set.empty, Archive_id_set.empty) tasks

let unique_task_ids_in ~candidates tasks =
  let wanted = Archive_id_set.of_list candidates in
  let seen, blocked =
    tasks
    |> List.filter (fun (task : task) -> Archive_id_set.mem (String.trim task.id) wanted)
    |> task_ids
  in
  Archive_id_set.elements (Archive_id_set.diff seen blocked)
;;

let add_id_fields ids fields =
  List.fold_left (fun ids -> function
    | "id", `String id when String.trim id <> "" -> Archive_id_set.add (String.trim id) ids
    | _ -> ids) ids fields

let archive_conflicts entries =
  let track ((seen, blocked) as index) (row : Yojson.Safe.t) =
    match row with
    | `Assoc fields ->
      (match id_field fields with
       | Unique (_, `String id) -> track_id index id
       | Ambiguous ->
         (* A repeated field cannot authorize a write under either name. *)
         seen, add_id_fields blocked fields
       | Missing | Unique _ -> index)
    | _ -> index
  in
  snd (List.fold_left track (Archive_id_set.empty, Archive_id_set.empty) entries)

(* Recheck the targets against the rows actually being replaced, while the
   archive lock is held. An unrelated damaged row is always copied through. *)
let keep_other_rows (targets, blocked) entries =
  let conflicts = Archive_id_set.union blocked
      (Archive_id_set.inter targets (archive_conflicts entries)) in
  match Archive_id_set.choose_opt conflicts with
  | Some id -> Error (Printf.sprintf
      "tasks-archive.json: refusing an ambiguous or noncanonical Task id %S" id)
  | None ->
    Ok (List.filter (fun row ->
      match Json_util.get_string row "id" with
      | Some id -> not (Archive_id_set.mem id targets)
      | None -> true) entries)

let append_archive_tasks config (tasks : task list) =
  if tasks = [] then Ok ()
  else
    let arch_path = archive_path config in
    with_file_lock config arch_path (fun () ->
      match read_archive_entries_r config with
      | Error detail ->
        Error
          (Printf.sprintf
             "tasks-archive.json could not be read, so nothing was appended: %s"
             detail)
      | Ok existing_rows ->
        let open Result.Syntax in
        let* kept = keep_other_rows (task_ids tasks) existing_rows in
        let archive_json = `Assoc [
          ("tasks", `List (kept @ List.map task_to_yojson tasks));
          ("last_updated", `String (now_iso ()));
        ] in
        Fun.protect ~finally:(fun () -> File_version_cache.forget archive_status_cache arch_path)
          (fun () -> write_json_result config arch_path archive_json)
        |> Result.map_error (fun detail ->
             Printf.sprintf "tasks-archive.json could not be written: %s" detail))

(** Read the archive and return every task whose status is non-terminal. A
    non-terminal task in the archive is an obligation a
    prior buggy GC pass stranded (masc_transition and dashboard verification
    read only the live backlog); the GC restore path splices these back into
    the backlog.  Read-only — the caller rewrites the live backlog first, then
    calls {!drop_archive_tasks}, so a crash between the two leaves the task in
    both stores (recovered by dedup on the next pass) rather than losing it.
    Entries that fail to parse are skipped here and preserved by
    {!drop_archive_tasks}. *)
let nonterminal_task entry =
  match task_of_yojson entry with
  | Ok task when not (task_status_is_terminal task.task_status) -> Some task
  | Ok _ | Error _ -> None

let read_orphaned_nonterminal_tasks config =
  List.filter_map nonterminal_task (read_archive_entries config)

type archive_gc_inputs =
  { orphan_candidates : task list
  ; live_task_ids : Workspace_backlog.Task_id_set.t
  ; blocked_task_ids : Workspace_backlog.Task_id_set.t
  ; withheld_open_ids : Workspace_backlog.Task_id_set.t
  }

let read_archive_for_gc config ~backlog =
  let open Result.Syntax in
  let+ entries = read_archive_entries_r config in
  let live_task_ids, blocked = task_ids backlog.tasks in
  let blocked_task_ids = Archive_id_set.union blocked (archive_conflicts entries) in
  let closed = List.fold_left (fun ids receipt ->
    Archive_id_set.add (task_deletion_task_id_to_string receipt.deleted_task_id) ids)
      Archive_id_set.empty backlog.task_deletion_receipts in
  let closed = List.fold_left (fun ids (approval : pending_completion_approval) ->
    Archive_id_set.add (String.trim approval.task_id) ids)
      closed backlog.pending_completion_approvals in
  let collect (candidates, references) entry =
    match nonterminal_task entry with
    | None -> candidates, references
    | Some task ->
      let id = String.trim task.id in
      if id = "" || Archive_id_set.mem id blocked_task_ids then
        let fields = match entry with `Assoc fields -> fields | _ -> [] in
        candidates, add_id_fields references fields
      else if not (Archive_id_set.mem id live_task_ids) && Archive_id_set.mem id closed then
        (* Recovery may have committed a restore, then crashed before
           dropping its copy. A later deletion or approval wins. *)
        candidates, Archive_id_set.add id references
      else task :: candidates, references
  in
  let reversed, withheld_open_ids = List.fold_left collect ([], Archive_id_set.empty) entries in
  let blocked_task_ids =
    Archive_id_set.union blocked_task_ids (Archive_id_set.inter closed withheld_open_ids) in
  { orphan_candidates = List.rev reversed
  ; live_task_ids
  ; blocked_task_ids
  ; withheld_open_ids = Archive_id_set.diff withheld_open_ids closed
  }

(** Remove archive entries whose task id is in [ids], under the archive lock.
    Entries without an [id] field are preserved — an unreadable archive line is
    never silently dropped.  An archive that cannot be read is an [Error] and
    is left as it was, because rewriting it from what could not be read would
    erase every row.  No-op on []. *)
let drop_archive_tasks config ~ids =
  if ids = [] then Ok ()
  else
    let arch_path = archive_path config in
    with_file_lock config arch_path (fun () ->
      match read_archive_entries_r config with
      | Error detail ->
        Error
          (Printf.sprintf
             "tasks-archive.json could not be read, so nothing was dropped: %s"
             detail)
      | Ok entries ->
        let open Result.Syntax in
        let targets = List.fold_left track_id
            (Archive_id_set.empty, Archive_id_set.empty) ids in
        let* kept = keep_other_rows targets entries in
        let archive_json = `Assoc [
          ("tasks", `List kept);
          ("last_updated", `String (now_iso ()));
        ] in
        Fun.protect ~finally:(fun () -> File_version_cache.forget archive_status_cache arch_path)
          (fun () -> write_json_result config arch_path archive_json)
        |> Result.map_error (fun detail ->
             Printf.sprintf "tasks-archive.json could not be written: %s" detail))

type cached_event_max_id = {
  st_dev : int;
  st_ino : int;
  st_size : int;
  st_mtime : float;
  st_ctime : float;
  ended_with_newline : bool;
  prefix_digest : Digest.t;
  max_task_id : int;
  mutable last_access_tick : int;
}

let max_cached_event_id_files = 256
let event_max_id_cache : (string, cached_event_max_id) Hashtbl.t =
  Hashtbl.create 64
let event_max_id_cache_mutex = Mutex.create ()
let event_max_id_cache_tick = ref 0

let with_event_max_id_cache_lock f =
  Mutex.lock event_max_id_cache_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock event_max_id_cache_mutex) f

let touch_event_max_id_tick () =
  incr event_max_id_cache_tick;
  !event_max_id_cache_tick

let evict_oldest_event_max_id_locked () =
  let oldest_key = ref None in
  let oldest_tick = ref max_int in
  Hashtbl.iter
    (fun key (entry : cached_event_max_id) ->
       if entry.last_access_tick < !oldest_tick then begin
         oldest_tick := entry.last_access_tick;
         oldest_key := Some key
       end)
    event_max_id_cache;
  match !oldest_key with
  | Some key -> Hashtbl.remove event_max_id_cache key
  | None -> ()

exception Task_number_out_of_range

let observe_id acc id =
  match task_number id with
  | Number n -> max acc n
  | Unnumbered -> acc
  | Out_of_range -> raise Task_number_out_of_range

let max_task_id_of_event_json acc (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    List.fold_left (fun acc -> function
      | ("task" | "task_id"), `String id -> observe_id acc id
      | _ -> acc) acc fields
  | _ -> acc

let scan_max_task_id_range content ~start_pos ~end_pos ~init =
  let rec loop line_start acc =
    if line_start >= end_pos then acc
    else
      let line_end =
        match String.index_from_opt content line_start '\n' with
        | Some idx when idx < end_pos -> idx
        | _ -> end_pos
      in
      let line_len = line_end - line_start in
      let acc =
        if line_len <= 0 then acc
        else
          let line = String.sub content line_start line_len in
          match Yojson.Safe.from_string line with
          | json -> max_task_id_of_event_json acc json
          | exception Yojson.Json_error _ -> acc
      in
      loop (line_end + 1) acc
  in
  loop start_pos init

let same_event_file_stat (entry : cached_event_max_id) (st : Unix.stats) =
  entry.st_dev = st.st_dev
  && entry.st_ino = st.st_ino
  && entry.st_size = st.st_size
  && Float.equal entry.st_mtime st.st_mtime
  && Float.equal entry.st_ctime st.st_ctime

let load_event_file_max_task_id ~verify_content (st : Unix.stats) path =
  if st.st_kind = Unix.S_REG && st.st_perm land 0o444 = 0 then
    raise (Unix.Unix_error (Unix.EACCES, "open", path));
  Unix.access path [ Unix.R_OK ];
  if st.st_kind <> Unix.S_REG then
    let content = Fs_compat.load_file path in
    scan_max_task_id_range content ~start_pos:0 ~end_pos:(String.length content) ~init:0
  else
    let check_cached () =
      with_event_max_id_cache_lock (fun () ->
        match Hashtbl.find_opt event_max_id_cache path with
        | Some entry ->
          entry.last_access_tick <- touch_event_max_id_tick ();
          Some entry
        | None -> None)
    in
    let should_verify = verify_content && st.st_size <= 262_144 in
    match check_cached () with
    | Some entry when not should_verify && same_event_file_stat entry st ->
      entry.max_task_id
    | _ ->
      let content = Fs_compat.load_file path in
      let cached_opt = check_cached () in
      let len = String.length content in
      let full_digest = Digest.string content in
      let max_task_id, was_exact_digest_hit =
        match cached_opt with
        | Some entry
          when entry.st_dev = st.st_dev
               && entry.st_ino = st.st_ino
               && entry.st_size = len
               && Digest.equal full_digest entry.prefix_digest ->
          entry.max_task_id, true
        | Some entry
          when entry.st_dev = st.st_dev
               && entry.st_ino = st.st_ino
               && len > entry.st_size
               && entry.ended_with_newline
               && Digest.equal
                    (Digest.substring content 0 entry.st_size)
                    entry.prefix_digest ->
          scan_max_task_id_range content ~start_pos:entry.st_size ~end_pos:len
            ~init:entry.max_task_id,
          false
        | _ ->
          scan_max_task_id_range content ~start_pos:0 ~end_pos:len ~init:0,
          false
      in
      let stat_unchanged =
        match cached_opt with
        | Some entry -> same_event_file_stat entry st
        | None -> false
      in
      if not (was_exact_digest_hit && stat_unchanged) then
        (match Unix.stat path with
         | st_after
           when st_after.st_kind = Unix.S_REG
                && st_after.st_dev = st.st_dev
                && st_after.st_ino = st.st_ino
                && st_after.st_size = len
                && Float.equal st_after.st_mtime st.st_mtime
                && Float.equal st_after.st_ctime st.st_ctime ->
           let ended_with_newline =
             len > 0 && Char.equal content.[len - 1] '\n'
           in
           with_event_max_id_cache_lock (fun () ->
             while Hashtbl.length event_max_id_cache >= max_cached_event_id_files
                   && not (Hashtbl.mem event_max_id_cache path)
             do
               evict_oldest_event_max_id_locked ()
             done;
             let tick = touch_event_max_id_tick () in
             Hashtbl.replace event_max_id_cache path
               {
                 st_dev = st.st_dev;
                 st_ino = st.st_ino;
                 st_size = len;
                 st_mtime = st.st_mtime;
                 st_ctime = st.st_ctime;
                 ended_with_newline;
                 prefix_digest = full_digest;
                 max_task_id;
                 last_access_tick = tick;
               })
         | _ | exception Unix.Unix_error _ -> ());
      max_task_id

let event_history_max_task_id config =
  let events_dir = Filename.concat (masc_dir config) "events" in
  match Unix.stat events_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> 0
  | _ ->
    let month_dirs =
      Sys.readdir events_dir
      |> Array.to_list
      |> List.sort (fun a b -> Dated_jsonl.Layout.compare_month_entries b a)
    in
    let is_first_file = ref true in
    let max_id = ref 0 in
    let visit_file path =
      let st = Unix.stat path in
      if st.st_kind <> Unix.S_DIR then begin
        let is_day_file =
          Option.is_some
            (Dated_jsonl.Layout.day_file_parts (Filename.basename path))
        in
        let verify_content = !is_first_file in
        if is_day_file then is_first_file := false;
        let file_max = load_event_file_max_task_id ~verify_content st path in
        if file_max > !max_id then max_id := file_max
      end
    in
    List.iter
      (fun month ->
         let month_path = Filename.concat events_dir month in
         let st = Unix.stat month_path in
         if st.st_kind = Unix.S_DIR then
           Sys.readdir month_path
           |> Array.to_list
           |> List.sort (fun a b -> Dated_jsonl.Layout.compare_day_files b a)
           |> List.iter (fun file -> visit_file (Filename.concat month_path file))
         else visit_file month_path)
      month_dirs;
    !max_id

let allocate_reserved config (backlog : backlog) ~count reserved =
  let open Result.Syntax in
  let rec archive_max acc = function
    | [] -> Ok acc
    | row :: rest ->
      (match archive_identity_of_row row with
       | Some id -> archive_max (observe_id acc id) rest
       | None -> Error "tasks-archive.json: a Task row needs one nonblank id")
  in
  if count <= 0 then Error "Task allocation needs a positive count"
  else try
    let* entries = read_archive_entries_r config
      |> Result.map_error (fun detail -> "tasks-archive.json: " ^ detail) in
    let* highest = archive_max 0 entries in
    (* A rollback or a restore can leave links to ids missing from both
       the live snapshot and its history. They still name old work. *)
    let highest = Workspace_goal_index.Task_id_map.fold
        (fun id _ acc -> observe_id acc id) reserved highest in
    let highest = List.fold_left (fun acc (task : task) -> observe_id acc task.id)
        highest backlog.tasks in
    let highest = List.fold_left (fun acc receipt ->
        observe_id acc (task_deletion_task_id_to_string receipt.deleted_task_id))
        highest backlog.task_deletion_receipts in
    let highest = List.fold_left (fun acc receipt -> observe_id acc receipt.created_task_id)
        highest backlog.task_creation_receipts in
    let highest = List.fold_left (fun acc (item : pending_completion_approval) ->
        observe_id acc item.task_id) highest backlog.pending_completion_approvals in
    let observe_rejection acc (item : pending_completion_rejection) = observe_id acc item.task_id in
    let highest = List.fold_left observe_rejection highest backlog.pending_completion_rejections in
    let highest = List.fold_left observe_rejection highest backlog.delivered_completion_rejections in
    (* History outlives a restored backlog. Check the last number before
       adding even one, so a batch cannot cross the signed integer limit. *)
    let highest = max highest (event_history_max_task_id config) in
    match Laws.allocation_start max_int highest count with
    | None -> Error "Task number range exhausted"
    | Some first -> Ok first
  with
  | Task_number_out_of_range -> Error "Stored Task number exceeds the integer range"
  | (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as error ->
    Error (Printexc.to_string error)

let allocate_for_creation_r config backlog ~count =
  match Workspace_goal_index.task_id_reservations_r config with
  | Error msg -> Error (`Registry msg)
  | Ok reserved ->
    allocate_reserved config backlog ~count reserved
    |> Result.map_error (fun msg -> `Numbers msg)

let next_task_number_r config backlog ~count =
  allocate_for_creation_r config backlog ~count
  |> Result.map_error (function `Numbers msg | `Registry msg -> msg)

let next_task_number config backlog =
  match next_task_number_r config backlog ~count:1 with
  | Ok n -> n
  | Error detail -> raise (Sys_error detail)
