(* An official client reads instructions, skills and settings from its cwd.
   Codex reads AGENTS.md and repo [.agents/skills] up to the nearest project
   root (codex-rs/core/src/agents_md.rs, codex-rs/ext/skills/src/host_roots.rs),
   and [Runtime_codex_app_server.client_argv] sets [project_root_markers=[]] so
   that walk stops at the cwd. Vibe reads AGENTS.md, [.vibe/config.toml] and
   [.vibe/agents/] in a folder it trusts. Codex and Vibe also read inside the
   cwd without asking, and at [Native_full] write there
   (RFC-vibe-holds-the-native-posture-with-its-own-tool-allowlist). base_path
   is the operator's own checkout, with the operator's AGENTS.md and skills in
   it, so it is never the cwd (#39444). A Keeper whose sandbox mounts its host
   tree runs in that tree, which lies under the base path. Every other Keeper
   runs in a private directory of its own outside the base path: the base
   path holds the server's tokens in [.masc/auth], and from a private
   directory under [.masc] the relative path [../../../auth] reached them
   (#39314). The directory sits in the user's MASC config directory, where
   the install record of the authorization store is also kept outside the
   base path, one per base path, client and Keeper.
   This cwd is also the writable workspace root of the
   [:workspace] permission profile a Native_full Codex Keeper runs under, and
   the folder a Native_full ACP host writes in without asking. *)

type client =
  | Codex_app_server
  | Acp

let official_clients_dirname = "official-clients"

let private_workspaces = function
  | Codex_app_server -> "codex-workspaces"
  | Acp -> "acp-workspaces"
;;

let client_label = function
  | Codex_app_server -> "Codex"
  | Acp -> "ACP"
;;

let sha256_hex text = Agent_core_sha256.(to_hex (digest_string text))

(* Whether [path] is [dir] or lies below it. Folders are compared by device
   and inode, so another spelling of [dir] (a case the volume ignores, a
   firmlink) still counts. A name that does not exist yet is stepped over and
   the folder above it is compared. *)
let reaches ~dir path =
  let target = Unix.stat dir in
  let rec up candidate =
    (match Unix.stat candidate with
     | st -> st.Unix.st_dev = target.Unix.st_dev && st.Unix.st_ino = target.Unix.st_ino
     | exception Unix.Unix_error _ -> false)
    ||
    let parent = Filename.dirname candidate in
    (not (String.equal parent candidate)) && up parent
  in
  up path
;;

let resolve ~config_dir ~base_path ~keeper_name ~sandbox_profile client =
  let workspace_must rule =
    Error (Printf.sprintf "the Keeper %s workspace must %s" (client_label client) rule)
  in
  let workspaces = private_workspaces client in
  let located =
    Option.map
      (fun profile -> profile, Keeper_types_profile_sandbox.tree_location_of_profile profile)
      sandbox_profile
  in
  try
    match located with
    | Some (profile, Keeper_types_profile_sandbox.Shared_mount) ->
      ignore
        (Keeper_alerting_path.ensure_sandbox_bundle_for_profile
           ~config:(Workspace.default_config base_path) ~name:keeper_name
           ~sandbox_profile:profile
         : string list);
      let rel = Keeper_sandbox.host_root_rel_of_profile profile keeper_name in
      let expected = Filename.concat (Unix.realpath base_path) rel in
      let canonical = Unix.realpath (Filename.concat base_path rel) in
      if String.equal canonical (Env_config_core.strip_trailing_slashes expected)
      then Ok canonical
      else Error "the Keeper host tree must not traverse symbolic links"
    | Some (_, Keeper_types_profile_sandbox.Endpoint_owned) | None ->
      (match config_dir with
       | None ->
         workspace_must
           "lie outside the base path, and no user config directory is known (no absolute \
            XDG_CONFIG_HOME and no HOME)"
       | Some config_dir when Filename.is_relative config_dir ->
         workspace_must
           (Printf.sprintf "lie in an absolute user config directory, not %S" config_dir)
       | Some config_dir ->
         let canonical_base = Unix.realpath base_path in
         let root = Fs_compat.realpath_lenient config_dir in
         if reaches ~dir:canonical_base root
         then
           workspace_must
             (Printf.sprintf
                "lie outside the base path, and the user config directory %s is inside it; \
                 set XDG_CONFIG_HOME to a folder outside the base path"
                root)
         else (
           let segments =
             [ official_clients_dirname
             ; sha256_hex canonical_base
             ; workspaces
             ; sha256_hex keeper_name
             ]
           in
           let rec ensure_no_symlink_in_prefix current = function
             | [] -> Ok ()
             | segment :: rest ->
               let next = Filename.concat current segment in
               (match Unix.lstat next with
                | st ->
                  if st.Unix.st_kind <> Unix.S_DIR
                  then workspace_must "not traverse symbolic links"
                  else ensure_no_symlink_in_prefix next rest
                | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ())
           in
           match ensure_no_symlink_in_prefix root segments with
           | Error _ as err -> err
           | Ok () ->
             let dir = List.fold_left Filename.concat root segments in
             Fs_compat.mkdir_p dir;
             let st = Unix.lstat dir in
             if st.Unix.st_kind <> Unix.S_DIR
             then workspace_must "not traverse symbolic links"
             else if st.Unix.st_uid <> Unix.geteuid ()
             then workspace_must "be owned by the current user"
             else (
               let canonical = Unix.realpath dir in
               if not (String.equal canonical (Env_config_core.strip_trailing_slashes dir))
               then workspace_must "not traverse symbolic links"
               else (
                 Unix.chmod canonical 0o700;
                 Ok canonical))))
  with
  | Sys_error detail -> Error detail
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;
