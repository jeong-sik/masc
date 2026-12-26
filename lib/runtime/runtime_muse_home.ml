open Result.Syntax

type sign_in =
  { settings_folder : string
  ; login_keychain : string option
  }

let muse_folder = "muse"
let auth_file = "auth.json"
let auth_lock_file = ".auth.json.lock"
let host_settings_folder = Filename.concat ".config" muse_folder
let settings_relative_path = Filename.concat host_settings_folder "settings.json"
let data_relative_path = Filename.concat (Filename.concat ".local" "share") muse_folder
let sessions_relative_path = Filename.concat data_relative_path "sessions"

(* The version of muse's settings file format, at the top and in the
   permissions table, as the operator's own file carries it (muse 1.4.25). *)
let settings_schema_version = 1

let keychain_relative_path =
  Filename.concat (Filename.concat "Library" "Keychains") "login.keychain-db"
;;

let variables_left_out =
  [ "XDG_CONFIG_HOME"
  ; "XDG_DATA_HOME"
  ; "XDG_STATE_HOME"
  ; "CODEX_HOME"
  ; "CLAUDE_CONFIG_DIR"
  ; "TBH_USER_SKILLS_HOME"
  ]
;;

let entry_name entry =
  match String.index_opt entry '=' with
  | Some index -> String.sub entry 0 index
  | None -> entry
;;

let absolute_variable ~env name =
  let prefix = name ^ "=" in
  Array.find_map
    (fun entry ->
       if String.starts_with ~prefix entry
       then (
         let value =
           String.sub entry (String.length prefix) (String.length entry - String.length prefix)
         in
         if value <> "" && not (Filename.is_relative value) then Some value else None)
       else None)
    env
;;

let is_file path =
  match Unix.stat path with
  | st -> st.Unix.st_kind = Unix.S_REG
  | exception Unix.Unix_error _ -> false
;;

let operator_settings_folder ~env =
  match absolute_variable ~env "XDG_CONFIG_HOME", absolute_variable ~env "HOME" with
  | Some config_home, (Some _ | None) -> Ok (Filename.concat config_home muse_folder)
  | None, Some home -> Ok (Filename.concat home host_settings_folder)
  | None, None ->
    Error
      "ACP driver muse_code needs an absolute XDG_CONFIG_HOME or HOME in the server's \
       environment to find the operator's sign-in"
;;

let operator_sign_in ~env =
  let* settings_folder = operator_settings_folder ~env in
  let login_keychain =
    Option.bind (absolute_variable ~env "HOME") (fun home ->
      let path = Filename.concat home keychain_relative_path in
      if is_file path then Some path else None)
  in
  Ok { settings_folder; login_keychain }
;;

let links sign_in =
  [ ( Filename.concat host_settings_folder auth_file
    , Filename.concat sign_in.settings_folder auth_file )
  ; ( Filename.concat host_settings_folder auth_lock_file
    , Filename.concat sign_in.settings_folder auth_lock_file )
  ]
  @
  match sign_in.login_keychain with
  | Some keychain -> [ keychain_relative_path, keychain ]
  | None -> []
;;

let is_folder path =
  match Unix.lstat path with
  | st -> st.Unix.st_kind = Unix.S_DIR
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

(* Each folder of [relative] under [home], made [0700] when it is missing. A
   folder another start made at the same moment counts as made. *)
let ensure_folders ~home relative =
  List.fold_left
    (fun made name ->
       let* parent = made in
       let path = Filename.concat parent name in
       (match Unix.lstat path with
        | (_ : Unix.stats) -> ()
        | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
          (try Unix.mkdir path 0o700 with
           | Unix.Unix_error (Unix.EEXIST, _, _) -> ()));
       if is_folder path then Ok path else Error (Printf.sprintf "%s is not a folder" path))
    (Ok home)
    (String.split_on_char '/' relative)
  |> Result.map ignore
;;

let staged_links = Atomic.make 0

(* A new link under a name of its own, renamed over [path]: a host that
   starts at the same moment sees the old entry or the link, never neither. *)
let replace_with_link ~path ~target =
  let staged =
    Printf.sprintf
      "%s.masc-link-%d-%d"
      path
      (Unix.getpid ())
      (Atomic.fetch_and_add staged_links 1)
  in
  Unix.symlink target staged;
  match Unix.rename staged path with
  | () -> Ok ()
  | exception (Unix.Unix_error _ as exn) ->
    (try Unix.unlink staged with
     | Unix.Unix_error _ -> ());
    raise exn
;;

let place_link ~path ~target =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> replace_with_link ~path ~target
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_DIR ->
       Error (Printf.sprintf "%s is a folder, where MASC places a link to %s" path target)
     | Unix.S_LNK when String.equal (Unix.readlink path) target -> Ok ()
     | Unix.S_LNK | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
       replace_with_link ~path ~target)
;;

let settings ~permission_profile =
  Yojson.Safe.to_string
    (`Assoc
       [ "schema_version", `Int settings_schema_version
       ; ( "permissions"
         , `Assoc
             [ "schema_version", `Int settings_schema_version
             ; "default_profile", `String permission_profile
             ] )
       ])
  ^ "\n"
;;

let configured_permission_profile () =
  match Env_config_runtime.Official_clients.muse_permission_profile () with
  | profile -> Ok profile
  | exception Env_config_core.Config_error detail ->
    Error
      (Printf.sprintf
         "%s: %s"
         Env_config_runtime.Official_clients.muse_permission_profile_toml_key
         detail)
;;

let file_text path =
  match In_channel.with_open_bin path In_channel.input_all with
  | text -> Some text
  | exception Sys_error _ -> None
;;

(* A file with the same text is kept; anything else is replaced in one
   rename by a new [0600] file. The staged file is this process's own, and
   whatever fails once it exists takes it away again: a write the disk
   refuses as much as a rename that fails. Removing it is a best effort, so
   a removal that fails never hides the failure being reported. A file the
   open did not create is never removed. The write itself is judged by an
   explicit flush: [Out_channel.with_open_gen] closes with
   [Stdlib.close_out_noerr], which keeps quiet when the last flush fails, and
   a disk that refuses the write would otherwise see an empty file renamed
   into place. *)
let write_settings ~path text =
  let replace () =
    let staged =
      Printf.sprintf
        "%s.masc-settings-%d-%d"
        path
        (Unix.getpid ())
        (Atomic.fetch_and_add staged_links 1)
    in
    let created = ref false in
    match
      ( Out_channel.with_open_gen
          [ Open_wronly; Open_creat; Open_excl; Open_binary ]
          0o600
          staged
          (fun channel ->
            created := true;
            Out_channel.output_string channel text;
            (* The last flush is judged here, not left to the close. *)
            Out_channel.flush channel);
        Unix.rename staged path )
    with
    | () -> Ok ()
    | exception exn ->
      if !created then ( try Unix.unlink staged with Unix.Unix_error _ -> ());
      raise exn
  in
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> replace ()
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_DIR ->
       Error (Printf.sprintf "%s is a folder, where MASC writes the host's settings" path)
     | Unix.S_REG when file_text path = Some text -> Ok ()
     | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> replace ())
;;

let prepare ~home sign_in =
  let place (relative, target) =
    let* () = ensure_folders ~home (Filename.dirname relative) in
    place_link ~path:(Filename.concat home relative) ~target
  in
  try
    if not (is_folder home)
    then Error (Printf.sprintf "the Muse host HOME %s is not a folder" home)
    else
      let* permission_profile = configured_permission_profile () in
      let* () =
        List.fold_left
          (fun placed link ->
             let* () = placed in
             place link)
          (Ok ())
          (links sign_in)
      in
      write_settings
        ~path:(Filename.concat home settings_relative_path)
        (settings ~permission_profile)
  with
  | Unix.Unix_error (error, fn, arg) ->
    Error
      (Printf.sprintf
         "could not prepare the Muse host HOME %s (%s: %s %s)"
         home
         (Unix.error_message error)
         fn
         arg)
  | Sys_error detail ->
    Error (Printf.sprintf "could not prepare the Muse host HOME %s: %s" home detail)
;;

(* What muse unpacks from its own binary into a data folder that lacks it, as
   (path under the host's HOME, name in the shared folder). muse fills the
   skills once and leaves the plugins empty (see the interface). muse 1.5.0
   unpacked 6,455 files and folders, 79 MB, on every start with an empty HOME,
   and MASC deleted them with that HOME: 4.3 starts a minute on 2026-12-22. On
   the same busy machine the session opened after 14.0 s with an empty HOME and after
   4.3 to 5.4 s with these two folders shared. *)
let unpacked_folders =
  [ List.fold_left Filename.concat data_relative_path [ "plugins"; "cache"; "builtin" ], "plugins"
  ; List.fold_left Filename.concat data_relative_path [ "skills"; "bundled" ], "skills"
  ]
;;

let shared_folder_path =
  Filename.concat Runtime_account_home_layout.clients_dir "muse-unpacked"
;;

(* A host reads both folders from the shared place or unpacks both itself. So
   every folder is checked before the first link, and a failure takes away the
   links that are there. *)
let share_unpacked ~home ~config_dir =
  let folders =
    List.map
      (fun (relative, name) ->
         let shared = Filename.concat shared_folder_path name in
         relative, shared, Filename.concat home relative, Filename.concat config_dir shared)
      unpacked_folders
  in
  let check (relative, shared, _, target) =
    let* () = ensure_folders ~home:config_dir shared in
    (* muse starts without its skills and says nothing when it cannot write
       here. *)
    Unix.access target [ Unix.W_OK; Unix.X_OK ];
    ensure_folders ~home (Filename.dirname relative)
  in
  let each act =
    List.fold_left
      (fun before folder ->
         let* () = before in
         act folder)
      (Ok ())
      folders
  in
  let remove (_, _, path, target) =
    match Unix.readlink path with
    | exception Unix.Unix_error _ -> None
    | found when not (String.equal found target) -> None
    | _ ->
      (match Unix.unlink path with
       | () -> None
       | exception Unix.Unix_error (error, _, _) ->
         Some (Printf.sprintf "; the link %s stays: %s" path (Unix.error_message error)))
  in
  let failed detail =
    let left = List.filter_map remove folders |> String.concat "" in
    Error (Printf.sprintf "could not share what muse unpacks with %s: %s%s" home detail left)
  in
  match
    Fs_compat.mkdir_p config_dir;
    let* () = each check in
    each (fun (_, _, path, target) -> place_link ~path ~target)
  with
  | Ok () -> Ok ()
  | Error detail -> failed detail
  | exception Unix.Unix_error (error, fn, arg) ->
    failed (Printf.sprintf "%s: %s %s" (Unix.error_message error) fn arg)
  | exception Sys_error detail -> failed detail
;;

(* Whether [relative] is a folder below [home] that no link leads to. A link on
   the way could lead to the operator's own sessions. *)
let is_folder_below ~home relative =
  let rec reaches folder = function
    | [] -> true
    | name :: rest ->
      let folder = Filename.concat folder name in
      is_folder folder && reaches folder rest
  in
  is_folder home && reaches home (String.split_on_char '/' relative)
;;

let folders_in folder =
  Sys.readdir folder
  |> Array.to_list
  |> List.map (Filename.concat folder)
  |> List.filter is_folder
;;

(* muse saves a session at [sessions/YYYY/MM/DD/<session id>], under the
   day it was opened. Other folders are not candidates for removal. *)
let saved_sessions sessions =
  let folders ~where folder =
    List.filter (fun path -> where (Filename.basename path)) (folders_in folder)
  in
  let number ~digits name =
    String.length name = digits
    && String.for_all (function '0' .. '9' -> true | _ -> false) name
  in
  let uuid name =
    match Uuidm.of_string name with
    | Some id -> String.equal name (Uuidm.to_string id)
    | None -> false
  in
  folders ~where:(number ~digits:4) sessions
  |> List.concat_map (folders ~where:(number ~digits:2))
  |> List.concat_map (folders ~where:(number ~digits:2))
  |> List.concat_map (folders ~where:uuid)
;;

(* What muse makes from its saved sessions: the index beside [sessions], the
   logs that name that index, and the view folders in [sessions]. Without them
   and without the other sessions, muse 1.5.5 resumed a saved session and
   answered in it (echo provider, 2026-12-25). *)
let made_from_sessions sessions =
  List.map
    (Filename.concat (Filename.dirname sessions))
    [ "session-index.db"
    ; "session-index.db-journal"
    ; "session-index.db-wal"
    ; "session-index.db-shm"
    ; "rewind-progress-v2"
    ]
  @ List.filter
      (fun path -> String.starts_with ~prefix:".msp-view-" (Filename.basename path))
      (folders_in sessions)
;;

type session_cleanup =
  | Resume_folder_missing
  | Listing_failed of string * string
  | Cleaned of { removed : int; kept : int; failures : (string * string) list }

let remove_unnamed_sessions ~home ~named ~resumed_session =
  let sessions = Filename.concat home sessions_relative_path in
  let plan () =
    let saved =
      if is_folder_below ~home sessions_relative_path then saved_sessions sessions else []
    in
    let matches id path = String.equal id (Filename.basename path) in
    match resumed_session with
    | Some id when not (List.exists (matches id) saved) -> None
    | Some _ | None ->
      let keep path =
        Option.exists (fun id -> matches id path) resumed_session
        || List.mem (Filename.basename path) named
      in
      let unnamed = List.filter (fun path -> not (keep path)) saved in
      let derived = match unnamed with [] -> [] | _ :: _ -> made_from_sessions sessions in
      Some (List.length saved, derived, unnamed)
  in
  let left path =
    match Fs_compat.remove_tree path with
    | () -> None
    | exception Unix.Unix_error (error, _, _) -> Some (path, Unix.error_message error)
    | exception Sys_error detail -> Some (path, detail)
  in
  match plan () with
  | None -> Resume_folder_missing
  | Some (total, derived, unnamed) ->
    (* Remove the sessions last so an interrupted cleanup can be retried.
       Index and view files are not sessions. *)
    let derived_failures = List.filter_map left derived in
    let failures = List.filter_map left unnamed in
    let removed = List.length unnamed - List.length failures in
    Cleaned { removed; kept = total - removed; failures = derived_failures @ failures }
  | exception Unix.Unix_error (error, _, path) -> Listing_failed (path, Unix.error_message error)
  | exception Sys_error detail -> Listing_failed (sessions, detail)
;;

let host_environment ~home env =
  Array.to_list env
  |> List.filter (fun entry -> not (List.mem (entry_name entry) variables_left_out))
  |> Array.of_list
  |> Runtime_child_environment.set [ "HOME", home ]
;;
