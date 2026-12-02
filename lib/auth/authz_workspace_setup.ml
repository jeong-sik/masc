(* See the interface. *)

type workspace =
  | Single_user
  | Account_installation
  | Existing_authorization

type transport =
  | Http
  | Stdio

let ( let* ) = Result.bind

let check_never_set_up ~base_path ~config_dir =
  Authz_boot_mode_read.tool ~base_path ~config_dir
  |> Result.map_error (fun (first, rest) -> String.concat "\n" (first :: rest))
;;

let existing ~base_path ~config_dir ~single_user =
  let requested, settings = Authz_boot_mode_read.read_config ~base_path in
  match Authz_boot_mode.asked requested, settings with
  | Error refusal, _ -> Error (Authz_boot_mode_read.refused_line ~base_path refusal)
  | Ok _, Authz_boot_mode.Settings_unreadable detail ->
    Error (Printf.sprintf "Cannot initialize from %s: %s" (Auth.auth_config_file base_path) detail)
  | Ok Authz_boot_mode.Asks_multi_account, Settings_read _ ->
    if single_user then Error "--single-user cannot change an existing account installation"
    else Ok Account_installation
  | Ok Asks_single_user, Settings_read _ ->
    (* Only the lease holder reads the log and distinguishes a valid Off from a
       restored or uncertain installation. None permits init to seed a host
       Keeper over a person's declaration. *)
    (match Authz_boot_mode_read.tool ~base_path ~config_dir with
     | Ok _ -> Ok Single_user
     | Error _ -> Ok Existing_authorization)
;;

let initialize ~base_path ~config_dir ~single_user =
  let* _ = check_never_set_up ~base_path ~config_dir in
  let requested = if single_user then Masc_domain.Single_user else Masc_domain.Multi_account in
  let config = { Masc_domain.default_auth_config with account_mode = Some requested } in
  let bytes = Yojson.Safe.pretty_to_string (Masc_domain.auth_config_to_yojson config) ^ "\n" in
  let root = Common.masc_dir_from_base_path ~base_path in
  let staging = Filename.temp_dir ~temp_dir:base_path ".masc-init-" "" in
  let auth = Filename.concat staging Common.auth_dirname in
  let published = ref false in
  Fun.protect ~finally:(fun () -> if not !published then Fs_compat.remove_tree staging) (fun () ->
    Unix.mkdir auth 0o700;
    let* () = Fs_compat.save_file_atomic_strict (Filename.concat auth "config.json") bytes in
    let* () = Fs_compat.sync_file_and_parent_strict auth in
    match Fs_compat.rename_noreplace staging root with
    | () ->
      published := true;
      let* () = Fs_compat.sync_file_and_parent_strict root in
      Ok (if single_user then Single_user else Account_installation)
    | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
      Error (Printf.sprintf "%s was initialized concurrently; retry with its recorded choice" root))
;;

let prepare ~base_path ~config_dir ~single_user =
  try
    Fs_compat.mkdir_p base_path;
    let root = Common.masc_dir_from_base_path ~base_path in
    match Authz_presence.of_path root with
    | Not_there -> initialize ~base_path ~config_dir ~single_user
    | Cannot_check detail -> Error detail
    | There ->
      if (Unix.lstat root).st_kind = Unix.S_DIR then existing ~base_path ~config_dir ~single_user
      else Error (root ^ " is not a workspace directory")
  with
  | Unix.Unix_error (error, call, path) ->
    Error (Printf.sprintf "%s %s: %s" call path (Unix.error_message error))
  | Sys_error detail -> Error detail
;;

let before_server_start ~transport ~base_path ~config_dir =
  match Authz_presence.of_path (Common.masc_dir_from_base_path ~base_path) with
  | There -> Ok ()
  | Cannot_check detail -> Error detail
  | Not_there ->
    (match transport with
     | Http -> Result.map (fun _ -> ()) (prepare ~base_path ~config_dir ~single_user:false)
     | Stdio ->
       let* _ = check_never_set_up ~base_path ~config_dir in
       Error
         (Printf.sprintf
            "stdio requires a single-user workspace. To initialize this workspace, run masc init --single-user --base-path %s"
            (Filename.quote base_path)))
;;
