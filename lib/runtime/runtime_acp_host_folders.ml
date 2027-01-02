open Result.Syntax

let write_private_file_0600 path content =
  let fd =
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] 0o600
  in
  Fs_compat.write_all_and_close fd content
;;

let read_private_oauth_file ~strict_mode source_path =
  let unusable fmt = Printf.ksprintf (fun detail -> Error (Runtime_acp_error.Invalid_config detail)) fmt in
  if String.trim source_path = ""
     || Filename.is_relative source_path
     || String.contains source_path '\000'
  then unusable "oauth_source %S must be a non-empty absolute path" source_path
  else (
    try
      let euid = Unix.geteuid () in
      let lstat = Unix.lstat source_path in
      if lstat.Unix.st_kind <> Unix.S_REG
      then
        unusable
          "oauth_source %S must be a regular file (not symlink or special file)"
          source_path
      else if lstat.Unix.st_uid <> euid
      then
        unusable
          "oauth_source %S is owned by uid %d, expected %d"
          source_path
          lstat.Unix.st_uid
          euid
      else if strict_mode && (lstat.Unix.st_perm land 0o077) <> 0
      then
        unusable
          "oauth_source %S has unsafe permissions %04o (expected 0600/0400)"
          source_path
          (lstat.Unix.st_perm land 0o7777)
      else (
        let fd =
          Unix.openfile source_path [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0
        in
        Fun.protect
          ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
          (fun () ->
             let fstat = Unix.fstat fd in
             if fstat.Unix.st_kind <> Unix.S_REG
                || fstat.Unix.st_dev <> lstat.Unix.st_dev
                || fstat.Unix.st_ino <> lstat.Unix.st_ino
                || fstat.Unix.st_uid <> euid
                || (strict_mode && (fstat.Unix.st_perm land 0o077) <> 0)
             then unusable "oauth_source %S changed or became unsafe during open" source_path
             else (
               let buf = Buffer.create (min (max fstat.Unix.st_size 64) 65536) in
               let tmp = Bytes.create 4096 in
               let rec read_chunk () =
                 try Unix.read fd tmp 0 (Bytes.length tmp) with
                 | Unix.Unix_error (Unix.EINTR, _, _) -> read_chunk ()
               in
               let rec loop total =
                 let n = read_chunk () in
                 if n = 0
                 then Ok (Buffer.contents buf)
                 else if total + n > 1024 * 1024
                 then unusable "oauth_source %S exceeds 1 MiB limit" source_path
                 else (
                   Buffer.add_subbytes buf tmp 0 n;
                   loop (total + n))
               in
               loop 0)))
    with
    | Unix.Unix_error (Unix.ENOENT, _, _) -> Error Runtime_acp_error.Login_missing
    | Unix.Unix_error (err, fn, arg) ->
      unusable
        "oauth_source %S unreadable (%s: %s %s)"
        source_path
        (Unix.error_message err)
        fn
        arg)
;;

let sanitize_temp_prefix raw =
  let cleaned =
    String.to_seq raw
    |> Seq.filter (function
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> true
      | _ -> false)
    |> String.of_seq
  in
  if cleaned = "" then "acp" else cleaned
;;

type folder_left =
  { path : string
  ; detail : string
  }

type host_folders = (unit, folder_left * folder_left list) result

type close_outcome =
  | Closed
  | Child_not_reaped
  | Host_folders_left of folder_left * folder_left list

type host_event =
  | Host_began
  | Host_ended of host_folders

let folder_left_to_string { path; detail } = Printf.sprintf "%s: %s" path detail

let close_outcome_of_host_folders = function
  | Ok () -> Closed
  | Error (first, rest) -> Host_folders_left (first, rest)
;;

(* What removing the folders of one host did: the folders that stayed, and
   the first exception a removal raised that is not a file system error. *)
type host_folders_removal =
  { folders : host_folders
  ; raised : (exn * Printexc.raw_backtrace) option
  }

type temporary_home =
  { parent : Fs_compat.cleanup_directory
  ; directory : Fs_compat.cleanup_directory
  ; retired : bool Atomic.t
  }

let home_path home = home.directory.path

type host_folder = Ordinary of string | Temporary_home of temporary_home

let remove_folder = function
  | Ordinary path -> Fs_compat.remove_tree path; Ok ()
  | Temporary_home home ->
    match Fs_compat.remove_temporary_tree ~parent:home.parent ~target:home.directory with
    | Ok () -> Atomic.set home.retired true; Ok ()
    | Error _ as error -> error
;;

(* Removes each folder made for one host. A folder that stays
   is logged here, where it happened, and returned. A removal that raises
   anything else also leaves its folder, with the exception as its detail,
   and the folders after it are still removed; the caller raises that
   exception again once it has reported the folders. *)
let remove_host_folders ?home paths =
  let folders = List.map (fun path -> Ordinary path) paths in
  let folders = match home with None -> folders | Some h -> Temporary_home h :: folders in
  let left, raised =
    List.fold_left
      (fun (left, raised) folder ->
         let path = match folder with Ordinary path -> path | Temporary_home h -> home_path h in
         let stayed detail =
           Log.Runtime_agent.warn "ACP host folder %s left: %s" path detail;
           { path; detail } :: left
         in
         match remove_folder folder with
         | Ok () -> left, raised
         | Error detail -> stayed detail, raised
         | exception Unix.Unix_error (error, operation, failed) ->
           stayed (Printf.sprintf "%s %s: %s" operation failed (Unix.error_message error)), raised
         | exception (Sys_error detail | Invalid_argument detail) -> stayed detail, raised
         | exception exn ->
           let backtrace = Printexc.get_raw_backtrace () in
           ( stayed (Printexc.to_string exn)
           , match raised with
             | Some _ -> raised
             | None -> Some (exn, backtrace) ))
      ([], None)
      folders
  in
  { folders =
      (match List.rev left with
       | [] -> Ok ()
       | first :: rest -> Error (first, rest))
  ; raised
  }
;;

let raise_removal_exception = function
  | None -> ()
  | Some (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
;;

(* For a folder removed with the switch that made it: a folder left is
   logged where it stayed, and an exception that is not a file system error
   goes on. *)
let remove_host_folders_at_release paths =
  let { folders = _; raised } = remove_host_folders paths in
  raise_removal_exception raised
;;

let create_temporary_home ~sw ~prefix =
  let capture path : Fs_compat.cleanup_directory =
    let stat = Unix.lstat path in
    if stat.st_kind <> Unix.S_DIR || stat.st_uid <> Unix.geteuid () || stat.st_perm <> 0o700
    then raise (Sys_error ("expected a private ACP directory at " ^ path));
    { path; device = stat.st_dev; inode = stat.st_ino
    ; owner_uid = stat.st_uid; permissions = stat.st_perm }
  in
  let* home =
    try
      let path = Runtime_process_folder.create ~purpose:(sanitize_temp_prefix prefix) in
      let parent = capture (Filename.dirname path) in
      let directory = capture path in
      Ok { parent; directory; retired = Atomic.make false }
    with
    | Sys_error detail -> Error (Runtime_acp_error.Invalid_config detail)
    | Unix.Unix_error (err, fn, arg) ->
      Error (Runtime_acp_error.Invalid_config
        (Printf.sprintf "cannot prepare ACP home (%s: %s %s)" (Unix.error_message err) fn arg))
  in
  (* A start that failed before the host fiber took over has no reaper.
     A failed reap may only retry against the original identities. *)
  Eio.Switch.on_release sw (fun () ->
    if not (Atomic.get home.retired) then
      let { folders = _; raised } = remove_host_folders ~home [] in
      raise_removal_exception raised);
  Ok home
;;

let create_isolated_workspace ~sw ?(prefix = "acp") () =
  let safe = sanitize_temp_prefix prefix in
  let* dir =
    try
      let raw_dir = Runtime_process_folder.create ~purpose:safe in
      try Ok (Unix.realpath raw_dir) with
      | Unix.Unix_error (err, fn, arg) ->
        (try Fs_compat.remove_tree raw_dir with Sys_error _ | Unix.Unix_error _ -> ());
        Error
          (Runtime_acp_error.Invalid_config
             (Printf.sprintf
                "failed to canonicalize isolated ACP workspace (%s: %s %s)"
                (Unix.error_message err)
                fn
                arg))
    with
    | Sys_error detail ->
      Error (Runtime_acp_error.Invalid_config ("failed to create isolated ACP workspace: " ^ detail))
    | Unix.Unix_error (err, fn, arg) ->
      Error
        (Runtime_acp_error.Invalid_config
           (Printf.sprintf
              "failed to create isolated ACP workspace (%s: %s %s)"
              (Unix.error_message err)
              fn
              arg))
  in
  let cleaned = Atomic.make false in
  Eio.Switch.on_release sw (fun () ->
    if Atomic.compare_and_set cleaned false true
    then remove_host_folders_at_release [ dir ]);
  Ok dir
;;

(* The [--gemini-dir] of one Antigravity host: a folder made for it, or its
   Keeper's own, whose conversations a later host resumes. *)
type gemini_dir =
  | Made_gemini_dir of string
  | Kept_gemini_dir of Runtime_antigravity_kept_dir.t

let gemini_dir_path = function
  | Made_gemini_dir dir -> dir
  | Kept_gemini_dir kept -> Runtime_antigravity_kept_dir.dir kept
;;

(* Calls [remove] once with the paths that go with the host. *)
let with_gemini_dir_leftovers gemini_dir remove =
  match gemini_dir with
  | None -> remove []
  | Some (Made_gemini_dir dir) -> remove [ dir ]
  | Some (Kept_gemini_dir kept) -> Runtime_antigravity_kept_dir.leave kept remove
;;

(* PID-tag temp dir so Orphan_hygiene_sweep reaps dead-PID leftovers on boot
   while never deleting a live persistent ACP session's --gemini-dir (>24h).
   Canonicalize via [Unix.realpath] so macOS [/var] vs [/private/var] aliases
   match Antigravity's own canonicalized paths in settings and locations. *)
let make_gemini_dir () =
  try
    let raw_dir = Runtime_process_folder.create ~purpose:"agy-acp" in
    try Ok (Unix.realpath raw_dir) with
    | Unix.Unix_error (err, fn, arg) ->
      (try Fs_compat.remove_tree raw_dir with Sys_error _ | Unix.Unix_error _ -> ());
      Error
        (Runtime_acp_error.Invalid_config
           (Printf.sprintf
              "failed to canonicalize Antigravity --gemini-dir (%s: %s %s)"
              (Unix.error_message err)
              fn
              arg))
  with
  | Sys_error detail ->
    Error (Runtime_acp_error.Invalid_config ("failed to create Antigravity --gemini-dir: " ^ detail))
  | Unix.Unix_error (err, fn, arg) ->
    Error
      (Runtime_acp_error.Invalid_config
         (Printf.sprintf
            "failed to create Antigravity --gemini-dir (%s: %s %s)"
            (Unix.error_message err)
            fn
            arg))
;;

let take_gemini_dir dir =
  match Runtime_antigravity_kept_dir.take dir with
  | kept -> Ok (Kept_gemini_dir kept)
  | exception Sys_error detail ->
    Error (Runtime_acp_error.Invalid_config (Printf.sprintf "Antigravity folder %s: %s" dir detail))
  | exception Unix.Unix_error (err, fn, arg) ->
    Error
      (Runtime_acp_error.Invalid_config
         (Printf.sprintf
            "Antigravity folder %s (%s: %s %s)"
            dir
            (Unix.error_message err)
            fn
            arg))
;;

(* [kept_dir] is the Keeper's own folder. Without one the host gets a folder
   made for it. *)
let prepare_antigravity_gemini_dir ~kept_dir ~oauth_source ~mcp_server ~cwd ~native_posture =
  let* gemini_dir =
    match kept_dir with
    | Some dir -> take_gemini_dir dir
    | None -> Result.map (fun dir -> Made_gemini_dir dir) (make_gemini_dir ())
  in
  let dir = gemini_dir_path gemini_dir in
  let remove_dir_best_effort () =
    with_gemini_dir_leftovers
      (Some gemini_dir)
      (List.iter (fun path ->
         try Fs_compat.remove_tree path with
         | Sys_error _ | Unix.Unix_error _ -> ()))
  in
  try
    let mcp_server_name = Option.map (fun (srv : Runtime_acp_protocol.mcp_http_server) -> srv.Runtime_acp_protocol.name) mcp_server in
    let* deny_read_roots, deny_writes_and_commands =
      match native_posture with
      | Some Runtime_native_tools.Native_none ->
        (try
           let canonical_cwd = Unix.realpath cwd in
           let stat = Unix.lstat canonical_cwd in
           if stat.Unix.st_kind <> Unix.S_DIR
           then (
             remove_dir_best_effort ();
             Error
               (Runtime_acp_error.Invalid_config
                  (Printf.sprintf "Native_none ACP cwd %S is not a directory" canonical_cwd)))
           else Ok ([ canonical_cwd ], true)
         with
         | Unix.Unix_error (err, fn, arg) ->
           remove_dir_best_effort ();
           Error
             (Runtime_acp_error.Invalid_config
                (Printf.sprintf
                   "Native_none ACP cwd %S could not be canonicalized (%s: %s %s)"
                   cwd
                   (Unix.error_message err)
                   fn
                   arg)))
      | Some Runtime_native_tools.Native_read -> Ok ([], true)
      | Some Runtime_native_tools.Native_full | None -> Ok ([], false)
    in
    (* Validate [gemini_dir], [mcp_server.name], and [deny_read_roots]
       BEFORE creating any subdirectories or writing config files. *)
    let* settings_json =
      Runtime_antigravity_policy.acp_settings_json
        ?mcp_server_name
        ~deny_read_roots
        ~deny_writes_and_commands
        ~gemini_dir:dir
        ()
      |> Result.map_error (fun err ->
        remove_dir_best_effort ();
        Runtime_acp_error.Invalid_config (Runtime_antigravity_policy.error_to_string err))
    in
    (* Validate and read explicit oauth_source BEFORE materializing files.
       Never silently fall back to $HOME when an explicit oauth_source is missing or unsafe. *)
    let* oauth_bytes_opt =
      match oauth_source with
      | Some source_path ->
        (match read_private_oauth_file ~strict_mode:true source_path with
         | Ok bytes -> Ok (Some bytes)
         | Error fault ->
           remove_dir_best_effort ();
           Error fault)
      | None ->
        (* Keep antigravity-cli/ isolated per child so Keeper runs never mutate
           the operator's writable ~/.gemini/antigravity-cli sessions/settings
           or inherit unrelated MCP configs. Copy only the single OAuth token
           file if present on disk (macOS agy authenticates via OS Keychain). *)
        (match Sys.getenv_opt "HOME" with
         | None -> Ok None
         | Some home ->
           let token_file = Runtime_acp_profile.antigravity_host_credential ~home in
           (match Unix.lstat token_file with
            | _ ->
              (match read_private_oauth_file ~strict_mode:false token_file with
               | Ok bytes -> Ok (Some bytes)
               | Error fault ->
                 remove_dir_best_effort ();
                 Error fault)
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
            | exception Unix.Unix_error (err, fn, arg) ->
              remove_dir_best_effort ();
              Error
                (Runtime_acp_error.Invalid_config
                   (Printf.sprintf
                      "failed to inspect default Antigravity OAuth token (%s: %s %s)"
                      (Unix.error_message err)
                      fn
                      arg))))
    in
    let config_dir = Filename.concat dir "config" in
    Unix.mkdir config_dir 0o700;
    let agy_cli_dir = Filename.concat dir "antigravity-cli" in
    (match gemini_dir with
     | Made_gemini_dir _ -> Unix.mkdir agy_cli_dir 0o700
     | Kept_gemini_dir _ -> ());
    let settings_path = Filename.concat agy_cli_dir "settings.json" in
    write_private_file_0600 settings_path (Yojson.Safe.pretty_to_string settings_json);
    let managed_schema_root =
      match mcp_server with
      | None -> None
      | Some (srv : Runtime_acp_protocol.mcp_http_server) ->
        let mcp_json =
          Runtime_official_client_mcp_http.mcp_config_json
            ~server_name:srv.Runtime_acp_protocol.name
            { Runtime_official_client_mcp_http.url = srv.Runtime_acp_protocol.url; headers = srv.Runtime_acp_protocol.headers }
        in
        let cfg_path = Filename.concat config_dir "mcp_config.json" in
        write_private_file_0600 cfg_path (Yojson.Safe.to_string mcp_json);
        let mcp_root = Filename.concat agy_cli_dir "mcp" in
        Unix.mkdir mcp_root 0o700;
        let schema_dir = Filename.concat mcp_root srv.Runtime_acp_protocol.name in
        Unix.mkdir schema_dir 0o700;
        Some (srv.Runtime_acp_protocol.name, schema_dir)
    in
    Option.iter
      (fun content ->
         let dest = Filename.concat agy_cli_dir "antigravity-oauth-token" in
         write_private_file_0600 dest content)
      oauth_bytes_opt;
    Ok (gemini_dir, managed_schema_root)
  with
  | Eio.Cancel.Cancelled _ as exn ->
    Eio.Cancel.protect remove_dir_best_effort;
    raise exn
  | exn ->
    remove_dir_best_effort ();
    Error (Runtime_acp_error.Invalid_config ("failed to prepare Antigravity --gemini-dir: " ^ Printexc.to_string exn))
;;
