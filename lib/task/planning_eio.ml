(** Durable current Task selection for one canonical workspace actor. *)

module Workspace = Workspace_core

(** File write via Fs_compat (Eio-native when available, blocking fallback) *)
let write_file_content path content =
  Fs_compat.mkdir_p (Filename.dirname path);
  match Fs_compat.save_file_atomic_strict path content with
  | Ok () -> ()
  | Error msg -> raise (Sys_error msg)

let current_task_file (config : Workspace.config) ~agent_name =
  let root =
    Filename.concat (Workspace_utils.masc_dir config) Common.current_tasks_dirname
  in
  (* Use the exact actor name without lossy filename sanitization or raw path bytes. *)
  let key = Agent_core_sha256.(digest_string agent_name |> to_hex) in
  Filename.concat root key

let pointer_lock_stripes = Array.init 64 (fun _ -> Cross_context_mutex.create ())

let canonical_pointer_key path =
  let dir = Filename.dirname path in
  let resolved_dir =
    try Unix.realpath dir with
    | Unix.Unix_error _ -> dir
  in
  Filename.concat resolved_dir (Filename.basename path)

let with_pointer_lock path f =
  let idx =
    (Hashtbl.hash (canonical_pointer_key path) land max_int)
    mod Array.length pointer_lock_stripes
  in
  Cross_context_mutex.with_lock pointer_lock_stripes.(idx) f

(* The planning [current_task] path must be a file, but runtime state can be
   corrupted by external writers. Keep these helpers total for directory-shaped
   corruption so one bad path cannot wedge owner claim/transition flows. *)

let is_directory_path path =
  try Sys.is_directory path with Sys_error _ -> false

let trash_dirname = "_trash"

let quarantine_dir_under_trash (config : Workspace.config) ~path ~op =
  let trash_dir = Filename.concat (Workspace_utils.masc_dir config) trash_dirname in
  Fs_compat.mkdir_p trash_dir;
  let stamp =
    let t = Time_compat.now () in
    let ms = int_of_float (t *. 1000.) mod 1000 in
    let tm = Unix.gmtime t in
    Printf.sprintf "%04d%02d%02dT%02d%02d%02dZ-%03d"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec ms
  in
  let dest =
    Filename.concat trash_dir
      (* NDT-OK: quarantine filenames only need per-process uniqueness for
         external filesystem recovery; planning state remains ledger-driven. *)
      (Printf.sprintf
         "current_task.%s.%s.%d" (Filename.basename path) stamp (Unix.getpid ()))
  in
  try
    Sys.rename path dest;
    Log.Task.warn
      "planning_eio.%s: current_task path was a directory; quarantined to %s"
      op dest;
    Ok dest
  with
  | Sys_error msg ->
    Log.Task.warn
      "planning_eio.%s: failed to quarantine directory at %s: %s"
      op path msg;
    Error msg

let remove_empty_current_task_dir ~path ~op =
  try
    match Sys.readdir path with
    | [||] ->
      (try
         Unix.rmdir path;
         true
       with
       | Unix.Unix_error _ as e ->
         Log.Task.warn
           "planning_eio.%s: rmdir %s failed: %s"
           op path (Printexc.to_string e);
         false)
    | _ ->
      Log.Task.warn
        "planning_eio.%s: %s is a non-empty directory; leaving it in place"
        op path;
      false
  with
  | Sys_error msg ->
    Log.Task.warn
      "planning_eio.%s: failed to inspect directory at %s: %s"
      op path msg;
    false

let get_current_task (config : Workspace.config) ~agent_name : string option =
  let path = current_task_file config ~agent_name in
  if not (Sys.file_exists path) then None
  else if is_directory_path path then begin
    Log.Task.warn
      "planning_eio.get_current_task: %s is a directory; treating as cleared"
      path;
    None
  end
  else
    try Option.map String.trim (Fs_compat.load_file_opt path) with
    | Sys_error msg when is_directory_path path ->
      Log.Task.warn
        "planning_eio.get_current_task: %s became a directory during read: %s"
        path msg;
      None

(* The raw write. Callers outside this file use [set_current_task], which turns
   the exceptions raised here into [Error]. *)
let persist_current_task (config : Workspace.config) ~agent_name ~task_id =
  let path = current_task_file config ~agent_name in
  with_pointer_lock path (fun () ->
    let write_current_task () =
      try
        write_file_content path task_id;
        Ok ()
      with
      | Sys_error msg when is_directory_path path ->
        Log.Task.warn
          "planning_eio.set_current_task: %s became a directory during write: %s"
          path msg;
        Error
          (Printf.sprintf
             "current_task became a directory during write at %s: %s"
             path msg)
    in
    if is_directory_path path then
      match quarantine_dir_under_trash config ~path ~op:"set_current_task" with
      | Ok _ -> write_current_task ()
      | Error msg ->
        if remove_empty_current_task_dir ~path ~op:"set_current_task" then
          write_current_task ()
        else begin
          Log.Task.warn
            "planning_eio.set_current_task: leaving directory in place after \
             quarantine failure: %s"
            msg;
          Error
            (Printf.sprintf
               "failed to quarantine existing current_task directory at %s: %s"
               path msg)
        end
    else write_current_task ())

(* Callers such as the claim chain write the pointer after the claim has
   committed, so a store failure comes back as [Error]. An exception would
   reach them as a failed call for work that happened. Cancellation is not a
   store failure and passes through. *)
let set_current_task (config : Workspace.config) ~agent_name ~task_id : (unit, string) result =
  try persist_current_task config ~agent_name ~task_id with
  | Sys_error msg -> Error (Printf.sprintf "failed to write current_task: %s" msg)
  | Unix.Unix_error (err, fn, arg) ->
    Error
      (Printf.sprintf
         "failed to write current_task: %s (%s %s)"
         (Unix.error_message err) fn arg)

(** Clear current task *)
let clear_current_task (config : Workspace.config) ~agent_name : unit =
  let path = current_task_file config ~agent_name in
  with_pointer_lock path (fun () ->
    if not (Sys.file_exists path) then ()
    else if is_directory_path path then
      ignore
        (remove_empty_current_task_dir ~path ~op:"clear_current_task" : bool)
    else
      try Sys.remove path with
      | Sys_error msg when is_directory_path path ->
        Log.Task.warn
          "planning_eio.clear_current_task: %s became a directory during remove: %s"
          path msg)
