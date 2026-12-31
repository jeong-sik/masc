(** Workspace Task ID - Task ID parsing and archive management.

    Extracted from workspace_state.ml. *)

open Masc_domain
open Workspace_utils

module Laws = Workspace_task_lifecycle_laws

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

let id_field fields = Laws.locate (fun (key, _) -> String.equal key "id") fields

let archive_identity_of_row (row : Yojson.Safe.t) =
  match row with
  | `Assoc fields ->
    (match id_field fields with
     | Unique (_, `String id) when String.trim id <> "" -> Some id
     | Unique _ | Missing | Ambiguous -> None)
  | _ -> None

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

let archived_task_row index ~task_id =
  match Archive_ids.find_opt (String.trim task_id) index.rows with
  | _ when String.trim task_id <> task_id -> Error "archive lookup needs a canonical Task id"
  | Some Ambiguous -> Error "archive contains ambiguous requested Task identities"
  | Some (Unique row) -> Ok (Some row)
  | None when index.unidentified -> Error "archive has unidentified rows; requested Task absence is unconfirmed"
  | None -> Ok None

let read_archived_task_row_r config ~task_id =
  Result.bind (archive_index config) (archived_task_row ~task_id)

let archived_tasks_r config =
  archive_index config
  |> Result.map (fun index ~task_id ->
    Result.bind (archived_task_row index ~task_id) (function
      | None -> Ok None
      | Some row -> task_of_yojson row |> Result.map Option.some))

let read_archived_task_r config ~task_id =
  Result.bind (archived_tasks_r config) (fun archived_task -> archived_task ~task_id)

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

type archive_gc_inputs =
  { orphan_candidates : task list
  ; live_task_ids : Workspace_backlog.Task_id_set.t
  ; blocked_task_ids : Workspace_backlog.Task_id_set.t
  ; withheld_open_ids : Workspace_backlog.Task_id_set.t
  ; unread_rows : string list
  }

let unread_row entry detail =
  let ids =
    match entry with
    | `Assoc fields -> Archive_id_set.elements (add_id_fields Archive_id_set.empty fields)
    | _ -> []
  in
  match ids with
  | [] -> "a row without a Task id: " ^ detail
  | ids -> String.concat ", " ids ^ ": " ^ detail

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
  let collect (candidates, references, unread) entry =
    let every_id () =
      match entry with
      | `Assoc fields -> add_id_fields references fields
      | _ -> references
    in
    match task_of_yojson entry with
    (* What a row that does not read still owes is unknown, so the messages
       about it stay. *)
    | Error detail -> candidates, every_id (), unread_row entry detail :: unread
    | Ok task when task_status_is_terminal task.task_status -> candidates, references, unread
    | Ok task ->
      let id = String.trim task.id in
      if id = "" || Archive_id_set.mem id blocked_task_ids then
        candidates, every_id (), unread
      else if not (Archive_id_set.mem id live_task_ids) && Archive_id_set.mem id closed then
        (* Recovery may have committed a restore, then crashed before
           dropping its copy. A later deletion or approval wins. *)
        candidates, Archive_id_set.add id references, unread
      else task :: candidates, references, unread
  in
  let reversed, withheld_open_ids, unread =
    List.fold_left collect ([], Archive_id_set.empty, []) entries in
  let blocked_task_ids =
    Archive_id_set.union blocked_task_ids (Archive_id_set.inter closed withheld_open_ids) in
  { orphan_candidates = List.rev reversed
  ; live_task_ids
  ; blocked_task_ids
  ; withheld_open_ids = Archive_id_set.diff withheld_open_ids closed
  ; unread_rows = List.rev unread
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

exception Task_number_out_of_range

let observe_id acc id =
  match Workspace_task_number.parse id with
  | Number n -> max acc n
  | Unnumbered -> acc
  | Out_of_range -> raise Task_number_out_of_range

let highest_in_event acc (row : Yojson.Safe.t) =
  match row with
  | `Assoc fields ->
    List.fold_left (fun acc -> function
      | ("task" | "task_id"), `String id -> observe_id acc id
      | _ -> acc) acc fields
  | _ -> acc

let highest_by_day_file : int File_version_cache.Strict.t =
  File_version_cache.Strict.create ()

let highest_in_day_file path =
  File_version_cache.Strict.load_regular highest_by_day_file path ~decode:(fun () ->
    let highest = ref 0 in
    Dated_jsonl.find_latest_entry_in_file_result path (function
      | Dated_jsonl.Parsed row -> highest := highest_in_event !highest row; None
      | Dated_jsonl.Malformed_json _ -> None)
    |> Result.map (fun (_ : unit option) -> !highest))

let highest_in_ledger config =
  let open Result.Syntax in
  let rec over highest_in acc = function
    | [] -> Ok acc
    | path :: rest ->
      let* highest = highest_in path in
      over highest_in (max acc highest) rest
  in
  let highest_in_month month =
    Result.bind (Dated_jsonl.day_file_paths_newest_first_result month)
      (over highest_in_day_file 0)
  in
  let* months =
    Dated_jsonl.month_dir_paths_newest_first_result
      (Dated_jsonl.open_store (task_ledger config))
  in
  over highest_in_month 0 months

let allocate_reserved config (backlog : backlog) ~count highest_link =
  let open Result.Syntax in
  let rec archive_max acc = function
    | [] -> Ok acc
    | row :: rest ->
      (match archive_identity_of_row row with
       | Some id -> archive_max (observe_id acc id) rest
       | None -> Error "tasks-archive.json: a Task row needs one nonblank id")
  in
  if count <= 0 then Error "Task allocation needs a positive count"
  else Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  try
    let* entries = read_archive_entries_r config
      |> Result.map_error (fun detail -> "tasks-archive.json: " ^ detail) in
    let* highest = archive_max 0 entries in
    (* A rollback or a restore can leave links to ids missing from both
       the live snapshot and its history. They still name old work. *)
    let highest = max highest highest_link in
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
    let* highest_recorded =
      highest_in_ledger config |> Result.map_error Dated_jsonl.read_error_to_string in
    let highest = max highest highest_recorded in
    match Laws.allocation_start max_int highest count with
    | None -> Error "Task number range exhausted"
    | Some first -> Ok first
  with
  | Task_number_out_of_range -> Error "Stored Task number exceeds the integer range"
  | (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as error ->
    Error (Printexc.to_string error)

let allocate_for_creation_r config backlog ~count =
  match Workspace_goal_index.highest_linked_number_r config with
  | Error msg -> Error (`Registry msg)
  | Ok highest_link ->
    allocate_reserved config backlog ~count highest_link
    |> Result.map_error (fun msg -> `Numbers msg)

let next_task_number_r config backlog ~count =
  allocate_for_creation_r config backlog ~count
  |> Result.map_error (function `Numbers msg | `Registry msg -> msg)

let next_task_number config backlog =
  match next_task_number_r config backlog ~count:1 with
  | Ok n -> n
  | Error detail -> raise (Sys_error detail)
