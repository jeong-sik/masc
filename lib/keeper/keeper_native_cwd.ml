(* An official client reads instructions, skills and settings from its cwd.
   Codex reads AGENTS.md and repo [.agents/skills] up to the nearest project
   root (codex-rs/core/src/agents_md.rs, codex-rs/ext/skills/src/host_roots.rs),
   and [Runtime_codex_process.client_argv] sets [project_root_markers=[]] so
   that walk stops at the cwd. Vibe reads AGENTS.md, [.vibe/config.toml] and
   [.vibe/agents/] in a folder it trusts. Codex and Vibe also read inside the
   cwd without asking, and at [Native_full] write there
   (RFC-vibe-holds-the-native-posture-with-its-own-tool-allowlist). base_path
   is the operator's own checkout, with the operator's AGENTS.md and skills in
   it, so it is never the cwd (#39444). Nor is the tree a Keeper's sandbox
   writes: a client may run git in its cwd by itself, on this host, with options
   MASC does not choose, and MASC keeps its own git on this host from comparing
   such a tree ([Repo_git]). MASC's own tools still reach that tree. Every
   Keeper runs in a private directory of its own outside the base path: the
   base path holds the server's tokens in [.masc/auth], and from a private
   directory under [.masc] the relative path [../../../auth] reached them
   (#39314). The directory sits in the user's MASC config directory, where
   the install record of the authorization store is also kept outside the
   base path, one per base path, client and Keeper.
   This cwd is also the writable workspace root of the
   [masc-keeper-full] permission profile a Native_full Codex Keeper runs
   under, and the folder a Native_full ACP host writes in without asking.

   Codex also reads [$HOME/.agents/skills] as a user skill root, beside
   [$CODEX_HOME/skills] (codex-rs/ext/skills/src/host_roots.rs,
   roots_from_layer_stack; [home_dir] follows [$HOME]). With the server's
   HOME every Codex Keeper session listed the skills the operator installed
   for their own use (#55195). So a Codex Keeper starts with a HOME of its
   own under [codex-client-homes], beside [codex-workspaces].
   The login stays where it was: Codex keeps it in [$CODEX_HOME/auth.json]
   by default, and [CODEX_HOME] is still the account home.

   The commands it runs at [Native_full] have a second HOME, under
   [codex-homes], where their tools keep caches and settings. Codex runs the
   user's shell and git by itself too, outside the sandbox that holds those
   commands, and files in HOME name programs for both (codex-cli 0.180.0,
   2026-12-26). So the HOME a command may write is not the one Codex has.
   Neither is the cwd: the tools a Keeper runs would leave their dot folders
   among its files.

   A Muse Code Keeper starts with a HOME of its own under [muse-homes] for
   the same reason: muse reads the operator's settings, plugins, skills and
   rules through HOME (#54680). It stays across starts, so a session the
   Keeper resumes is still in the host's session folder there. The host's
   links back to the operator's sign-in are placed in it on every start
   ([Runtime_muse_home]).

   With no native tools that host also keeps the path of its cwd, under
   [muse-workspaces]. muse refuses to resume a session whose first cwd is
   gone: session/resume and session/load both answer -32603
   [session_mcp_base_unavailable], and an empty folder made again at the same
   path is enough (muse acp 1.5.1, echo provider, 2026-12-23). muse also reads
   AGENTS.md and [.mcp.json] in its cwd and in the nearest repository above
   it, and starts the programs [.mcp.json] names. So the folder is not in the
   temporary folder, where the commands of a Keeper write. An operator may
   keep $HOME or the config directory in a repository, so [muse-workspaces]
   is an empty repository of its own ({!Runtime_empty_repository}). *)

type client =
  | Codex_app_server
  | Claude_code
  | Acp

let official_clients_dirname = Runtime_account_home_layout.clients_dir

(* The kinds of folder a Keeper can have in the config directory. Deleting the
   Keeper removes its folder of every kind ([private_folders]), so a kind
   added here is removed too. *)
type private_folder_kind =
  | Codex_workspace
  | Claude_workspace
  | Acp_workspace
  | Codex_client_home
  | Codex_shell_home
  | Muse_home
  | Muse_workspace
  | Antigravity_dir
[@@deriving enumerate]

let workspace_kind = function
  | Codex_app_server -> Codex_workspace
  | Claude_code -> Claude_workspace
  | Acp -> Acp_workspace
;;

let folder_name = function
  | Codex_workspace -> "codex-workspaces"
  | Claude_workspace -> "claude-workspaces"
  | Acp_workspace -> "acp-workspaces"
  | Codex_client_home -> "codex-client-homes"
  | Codex_shell_home -> "codex-homes"
  | Muse_home -> "muse-homes"
  | Muse_workspace -> "muse-workspaces"
  | Antigravity_dir -> "antigravity-dirs"
;;

(* The folder in a refusal, as in "the Keeper Codex workspace must ...". *)
let folder_label = function
  | Codex_workspace -> "Codex workspace"
  | Claude_workspace -> "Claude Code workspace"
  | Acp_workspace -> "ACP workspace"
  | Codex_client_home -> "Codex home"
  | Codex_shell_home -> "Codex shell home"
  | Muse_home -> "Muse home"
  | Muse_workspace -> "Muse workspace"
  | Antigravity_dir -> "Antigravity folder"
;;

let must ~what rule = Error (Printf.sprintf "the Keeper %s must %s" what rule)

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

let catching_file_errors f =
  try f () with
  | Sys_error detail -> Error detail
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;

(* [dir], an existing path with no trailing slash, as a 0700 folder of the
   current user that no symbolic link leads to. *)
let own_private ~what dir =
  let must rule = must ~what rule in
  let st = Unix.lstat dir in
  if st.Unix.st_kind <> Unix.S_DIR
  then must "not traverse symbolic links"
  else if st.Unix.st_uid <> Unix.geteuid ()
  then must "be owned by the current user"
  else (
    let canonical = Unix.realpath dir in
    if not (String.equal canonical (Env_config_core.strip_trailing_slashes dir))
    then must "not traverse symbolic links"
    else (
      Unix.chmod canonical 0o700;
      Ok canonical))
;;

(* [<config_dir>/official-clients/<sha256 of the canonical base path>/<folder>/<sha256 of the Keeper name>],
   made 0700 for the current user. [scripts/install.sh] builds the name of the
   base path's folder too, to remove it when a workspace is purged. Raises
   [Sys_error] and [Unix.Unix_error]. *)
let private_folder ~config_dir ~base_path ~keeper_name kind =
  let folder = folder_name kind in
  let what = folder_label kind in
  let must rule = must ~what rule in
  match config_dir with
  | None ->
    must
      "lie outside the base path, and no user config directory is known (no absolute \
       XDG_CONFIG_HOME and no HOME)"
  | Some config_dir when Filename.is_relative config_dir ->
    must (Printf.sprintf "lie in an absolute user config directory, not %S" config_dir)
  | Some config_dir ->
    let canonical_base = Unix.realpath base_path in
    let root = Fs_compat.realpath_lenient config_dir in
    if reaches ~dir:canonical_base root
    then
      must
        (Printf.sprintf
           "lie outside the base path, and the user config directory %s is inside it; set \
            XDG_CONFIG_HOME to a folder outside the base path"
           root)
    else (
      let segments =
        [ official_clients_dirname; Agent_core_sha256.hex canonical_base; folder; Agent_core_sha256.hex keeper_name ]
      in
      let rec ensure_no_symlink_in_prefix current = function
        | [] -> Ok ()
        | segment :: rest ->
          let next = Filename.concat current segment in
          (match Unix.lstat next with
           | st ->
             if st.Unix.st_kind <> Unix.S_DIR
             then must "not traverse symbolic links"
             else ensure_no_symlink_in_prefix next rest
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ())
      in
      match ensure_no_symlink_in_prefix root segments with
      | Error _ as err -> err
      | Ok () ->
        let dir = List.fold_left Filename.concat root segments in
        Fs_compat.mkdir_p dir;
        own_private ~what dir)
;;

let resolve ~config_dir ~base_path ~keeper_name client =
  catching_file_errors (fun () ->
    private_folder ~config_dir ~base_path ~keeper_name (workspace_kind client))
;;

let codex_client_home ~config_dir ~base_path ~keeper_name =
  catching_file_errors (fun () ->
    private_folder ~config_dir ~base_path ~keeper_name Codex_client_home)
;;

let codex_shell_home ~config_dir ~base_path ~keeper_name =
  catching_file_errors (fun () ->
    private_folder ~config_dir ~base_path ~keeper_name Codex_shell_home)
;;

let muse_home ~config_dir ~base_path ~keeper_name =
  catching_file_errors (fun () -> private_folder ~config_dir ~base_path ~keeper_name Muse_home)
;;

let antigravity_dir ~config_dir ~base_path ~keeper_name =
  catching_file_errors (fun () ->
    private_folder ~config_dir ~base_path ~keeper_name Antigravity_dir)
;;

(* [git add] in a repository fails on another one inside it that has no
   commit, unless it is told to pass that one by. *)
let keep_out_of_a_repository_above ~folder ~name =
  let ignore_file = Filename.concat folder ".gitignore" in
  if not (Sys.file_exists ignore_file)
  then Fs_compat.save_file ignore_file (Printf.sprintf "/.gitignore\n/%s/\n" name)
;;

let muse_empty_workspace ~config_dir ~base_path ~keeper_name =
  catching_file_errors (fun () ->
    private_folder ~config_dir ~base_path ~keeper_name Muse_workspace
    |> Result.map (fun dir ->
      let workspaces = Filename.dirname dir in
      keep_out_of_a_repository_above ~folder:(Filename.dirname workspaces)
        ~name:(folder_name Muse_workspace);
      Runtime_empty_repository.ensure workspaces;
      dir))
;;

let base_folder ~config_dir ~canonical_base =
  catching_file_errors (fun () ->
    match config_dir with
    | None -> Ok None
    | Some root when Filename.is_relative root ->
      Error (Printf.sprintf "the official-client config directory %S is relative" root)
    | Some root ->
      let root = Fs_compat.realpath_lenient root in
      if reaches ~dir:canonical_base root
      then (* [private_folder] makes nothing in a config dir inside the base path. *)
        Ok None
      else
        Ok
          (Some
             (List.fold_left
                Filename.concat
                root
                [ official_clients_dirname; Agent_core_sha256.hex canonical_base ])))
;;

let private_folders ~config_dir ~canonical_base ~keeper_name =
  base_folder ~config_dir ~canonical_base
  |> Result.map (function
    | None -> []
    | Some base ->
      List.map
        (fun kind ->
           List.fold_left Filename.concat base [ folder_name kind; Agent_core_sha256.hex keeper_name ])
        all_of_private_folder_kind)
;;

let antigravity_dirs_made ~config_dir ~canonical_base =
  Result.bind (base_folder ~config_dir ~canonical_base) (function
    | None -> Ok []
    | Some base ->
      let parent = Filename.concat base (folder_name Antigravity_dir) in
      catching_file_errors (fun () ->
        if not (Sys.file_exists parent)
        then Ok []
        else
          Sys.readdir parent
          |> Array.to_list
          |> List.map (Filename.concat parent)
          |> List.filter (fun dir ->
            match Unix.lstat dir with
            | stat -> stat.Unix.st_kind = Unix.S_DIR
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false)
          |> Result.ok))
;;
