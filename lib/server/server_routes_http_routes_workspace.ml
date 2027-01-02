module Http = Http_server_eio

let base_path_of_state state = (Mcp_server.workspace_config state).base_path

let sanitize_log_value ?(max_bytes = 240) s =
  let without_controls =
    String.map
      (fun c ->
        let code = Char.code c in
        if code < 0x20 || code = 0x7f then '_' else c)
      s
  in
  String_util.utf8_safe ~max_bytes ~suffix:"..."
    without_controls
  |> String_util.to_string

(* [error] arrives already bounded by [sanitize_log_value]. *)
let record_workspace_route_failure ~warn_on_failure ~site ~path error =
  let site = sanitize_log_value ~max_bytes:64 site in
  let path = sanitize_log_value ~max_bytes:180 path in
  Otel_metric_store.inc_counter Otel_metric_store.metric_workspace_route_failures
    ~labels:[("site", site)]
    ();
  if warn_on_failure then
    Log.Server.warn "workspace route %s failed path=%s err=%s"
      site path error
  else
    Log.Server.debug "workspace route %s failed path=%s err=%s"
      site path error

let observe_workspace_route_failure ?(warn_on_failure = true) ~site ~path exn =
  match exn with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
      record_workspace_route_failure ~warn_on_failure ~site ~path
        (sanitize_log_value (Printexc.to_string exn))

let workspace_or_default ?(warn_on_failure = true) ~site ~path ~default f =
  try f () with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
      observe_workspace_route_failure ~warn_on_failure ~site ~path exn;
      default

(* Pure classification of the [?keeper=<name>] query param into a
   workspace base directory plus a source tag.

   Without a keeper name (or with an empty / whitespace-only one) the
   project root is used. With a name, [lookup_keeper_tree] says where the
   keeper's tree is if the caller may open the keeper and its meta is known.
   A host tree is used when [exists_dir] finds its playground directory on
   disk; a sandbox tree is read in the sandbox whatever the host directory
   holds. Any other name keeps the project root as its base, and the routes
   refuse its tag before they read anything there.

   This split keeps the side-effecting wiring (state -> config,
   Keeper_meta_store.read_meta, Sys.file_exists / Sys.is_directory) at the
   route boundary while the dispatch logic stays unit-testable. *)
(* Where a Keeper's tree is. A Docker Keeper's playground is the tree the
   sandbox mounts. A microVM or remote_ssh Keeper keeps its tree on its
   endpoint, and the host playground holds none of it, so a read of the host
   directory would answer about nothing (#57136). Its host spelling stays the
   base that request paths are checked against and mapped from. *)
type keeper_tree =
  | Host_tree of string
  | Sandbox_tree of string

type source =
  [ `Project
  | `Repository of string
  | `RepositoryMissing of string
  | `RepositoryUnknown of string
  | `Playground of string
  | `PlaygroundMissing of string
  | `KeeperUnknown of string
  | `Sandbox of string ]

let classify_keeper_query
    ~project_base
    ~lookup_keeper_tree
    ~exists_dir
    keeper_param =
  match keeper_param with
  | None | Some "" -> (project_base, `Project)
  | Some keeper_name ->
    let trimmed = String.trim keeper_name in
    if trimmed = "" then (project_base, `Project)
    else
      match lookup_keeper_tree trimmed with
      | Some (Host_tree playground) when exists_dir playground ->
        (playground, `Playground trimmed)
      | Some (Host_tree _) -> (project_base, `PlaygroundMissing trimmed)
      | Some (Sandbox_tree host_root) -> (host_root, `Sandbox trimmed)
      | None -> (project_base, `KeeperUnknown trimmed)

let classify_workspace_query
    ~project_base
    ~lookup_repository
    ~lookup_keeper_tree
    ~exists_dir
    ~repo_param
    ~keeper_param =
  match repo_param with
  | Some raw_repo when String.trim raw_repo <> "" ->
    let repo_id = String.trim raw_repo in
    (match lookup_repository repo_id with
     | Some (Ok repo_path) when exists_dir repo_path ->
       (repo_path, `Repository repo_id)
     | Some (Ok _ | Error _) ->
       (project_base, `RepositoryMissing repo_id)
     | None ->
       (project_base, `RepositoryUnknown repo_id))
  | _ ->
    classify_keeper_query
      ~project_base
      ~lookup_keeper_tree
      ~exists_dir
      keeper_param

let resolve_workspace_base ~state ~uri =
  let project_base = base_path_of_state state in
  let config = (Mcp_server.workspace_config state) in
  let lookup_repository repo_id =
    match Repo_store.find ~base_path:project_base repo_id with
    | Ok repo -> Some (Repo_store.git_folder ~base_path:project_base repo)
    | Error _ -> None
  in
  (* The caller is judged before the Keeper's metadata is read, for the scope
     that reads a sandbox; a PAT holds it only with [Manage_own_keeper]. A
     refused caller gets the answer of a name no Keeper has, so the answer does
     not say whether the Keeper exists. *)
  let lookup_keeper_tree name =
    match Server_auth_context.current () with
    | Some { Server_auth_context.caller; state = authz }
      when Server_auth_context.can_read_keeper_sandbox ~state:authz caller ~keeper:name
           && Keeper_access.pat_allows_keeper_mutation caller ->
      (match Keeper_meta_store.read_effective_meta config name with
       | Ok (Some m) ->
         let host_root = Keeper_sandbox.host_root_abs_of_meta ~config m in
         Some
           (match Keeper_types_profile_sandbox.tree_location_of_profile m.sandbox_profile with
            | Keeper_types_profile_sandbox.Shared_mount -> Host_tree host_root
            | Keeper_types_profile_sandbox.Endpoint_owned -> Sandbox_tree host_root)
       | Ok (None) | Error _ -> None)
    | Some (_ : Server_auth_context.caller_context) | None -> None
  in
  let exists_dir = Fs_compat.is_directory in
  classify_workspace_query
    ~project_base
    ~lookup_repository
    ~lookup_keeper_tree
    ~exists_dir
    ~repo_param:(Uri.get_query_param uri "repo_id")
    ~keeper_param:(Uri.get_query_param uri "keeper")

let json_error message =
  Server_refusal.json ~fields:[ "ok", `Bool false ] message

let json_response ~status req reqd json =
  Http.Response.json_value ~status ~request:req json reqd

(* A failed Git run is logged as its whole argv and then its standard error. A
   search's argv carries a query of up to 200 bytes after about a hundred bytes
   of flags, so the 240 bytes an exception's text is given would cut the reason
   off; 4 KiB keeps it. *)
let read_failure_log_max_bytes = 4096

(* The 500 of a Ready_read_signed_in workspace route whose Git run
   or file system read failed. [detail] is Git's argv and standard error or an
   exception's text, and either can name a file of the host. It goes to the
   server log only; the body is the fixed sentence of every 500 the HTTP layer
   writes (#48500, #51902). *)
let respond_read_failed ~site ~path request reqd detail =
  record_workspace_route_failure ~warn_on_failure:true ~site ~path
    (sanitize_log_value ~max_bytes:read_failure_log_max_bytes detail);
  json_response ~status:`Internal_server_error request reqd
    (json_error Http_error_body.internal_server_error)

(* Strip CR/LF and other control characters from a value before placing
   it into an HTTP response header. RFC 7230 §3.2.4 prohibits CR/LF in
   field-value, and an unsanitized name with "\r\nSet-Cookie: ..." would
   let an attacker inject arbitrary headers via the keeper query param. *)
let sanitize_header_value s =
  String.map (fun c ->
    let code = Char.code c in
    if code < 0x20 || code = 0x7f then '_' else c) s

(* Which tree an answer came from. The names come from the request, so
   [source_header] sanitizes the word before it sends it. *)
let source_to_string = function
  | `Project -> "project"
  | `Repository repo_id -> "repository:" ^ repo_id
  | `RepositoryMissing repo_id -> "repository_missing:" ^ repo_id
  | `RepositoryUnknown repo_id -> "repository_unknown:" ^ repo_id
  | `Playground name -> "playground:" ^ name
  | `PlaygroundMissing name -> "playground_missing:" ^ name
  | `KeeperUnknown name -> "keeper_unknown:" ^ name
  | `Sandbox name -> "sandbox:" ^ name

(* Encode the workspace source tag as a single header value so the
   frontend can render hints ("Playground 없음 — 프로젝트로 fallback")
   without parsing the JSON body. *)
let source_header source =
  [("X-Workspace-Source", sanitize_header_value (source_to_string source))]

let json_response_with_source ~status ~source req reqd json =
  Http.Response.json_value ~status ~extra_headers:(source_header source)
    ~request:req json reqd

(* Reads and encodes on a worker; the serving fiber only writes the bytes. *)
let respond_work_with_source ~source ?(extra_headers = []) req reqd work =
  Http.Response.json_value_of_work ~request:req
    ~extra_headers:(extra_headers @ source_header source)
    work reqd

(* --- Safe path --- *)

(* Confidentiality SSOT lives in {!Workspace_confidential_path} (task-1734),
   shared by the workspace file/tree routes and {!Global_search} so reads,
   tree listings, and search cannot drift. *)
let component_is_confidential = Workspace_confidential_path.component_is_confidential

(* Directories excluded from the tree only to reduce noise. These are
   NOT confidential — reads under them are allowed. Confidential entries
   are hidden separately via [component_is_confidential] so the read
   guard and the tree stay in sync from the single SSOT above. *)
let tree_noise_dirs = Workspace_confidential_path.tree_noise_dirs

let default_tree_node_limit = 750
let max_tree_node_limit = 2000

let tree_node_limit_of_query raw =
  Server_utils.int_param ~name:"limit" raw
  |> Result.map (fun limit ->
    Server_utils.clamp ~min_v:1 ~max_v:max_tree_node_limit
      (Option.value limit ~default:default_tree_node_limit))

(* Resolve symlinks in [path], tolerating a non-existent final component
   so a deleted file (still shown by [git diff]) and a missing file
   (which must reach the route's 404) resolve to a lexical path instead
   of raising. Mirrors the existing-prefix realpath idiom in
   [Eval_calibration]; kept local to avoid a server -> eval_calibration
   dependency. *)
let rec resolve_existing_prefix path =
  try Fs_compat.realpath path with
  | Unix.Unix_error _ | Invalid_argument _ | Sys_error _ ->
    let parent = Filename.dirname path in
    if String.equal parent path then path
    else
      Filename.concat (resolve_existing_prefix parent) (Filename.basename path)

let path_within ~base candidate =
  String.equal candidate base
  ||
  let base_slash =
    let n = String.length base in
    if n > 0 && base.[n - 1] = '/' then base else base ^ "/"
  in
  String.starts_with ~prefix:base_slash candidate

let components_under ~base candidate =
  if String.equal candidate base then []
  else
    let base_slash =
      let n = String.length base in
      if n > 0 && base.[n - 1] = '/' then base else base ^ "/"
    in
    if String.starts_with ~prefix:base_slash candidate
    then
      String.sub candidate (String.length base_slash) (String.length candidate - String.length base_slash)
      |> String.split_on_char '/'
      |> List.filter (fun part -> not (String.equal part ""))
    else []

type path_rejection =
  | Path_traversal
  | Confidential_component of string
  | Symlink_escape

type workspace_file = {
  lexical_path : string;
  resolved_path : string;
}

type workspace_file_read_error =
  | File_not_found
  | File_not_regular
  | File_changed_during_open
  | File_too_large of int
  | File_read_failed of string

let workspace_file_read_max_bytes () = Env_config_runtime.Workspace_file.max_read_bytes_live ()

(* Resolve [requested] (a slash-separated path relative to [base]) into
   an absolute path guaranteed to stay within [base], or a typed
   rejection. Guards, in order:
   1. parent traversal ([..]/[.]) or a lexical prefix escape,
   2. a confidential component (secret denylist SSOT), and
   3. a symlink whose real target resolves outside [base] (B2).
   [resolve_workspace_file] carries both paths: the lexical path under
   [base] for Git pathspecs, and the realpath-resolved target for file
   I/O. *)
(* Guards 1 and 2 on the spelling alone: the lexical path under [base], or
   the rejection. Nothing here asks the filesystem. *)
let lexical_workspace_path base requested =
  let requested = String.map (fun c -> if c = '\\' then '/' else c) requested in
  let parts = String.split_on_char '/' requested in
  let is_traversal p = String.equal p ".." || String.equal p "." in
  if List.exists is_traversal parts then Error Path_traversal
  else
    match List.find_opt component_is_confidential parts with
    | Some c -> Error (Confidential_component c)
    | None ->
      let full = List.fold_left (fun acc p -> Filename.concat acc p) base parts in
      if not (path_within ~base full) then Error Path_traversal else Ok full

let resolve_workspace_file base requested =
  match lexical_workspace_path base requested with
  | Error _ as rejected -> rejected
  | Ok full ->
    let resolved_base = resolve_existing_prefix base in
    let resolved_full = resolve_existing_prefix full in
    if not (path_within ~base:resolved_base resolved_full) then
      Error Symlink_escape
    else
      match
        components_under ~base:resolved_base resolved_full
        |> List.find_opt component_is_confidential
      with
      | Some c -> Error (Confidential_component c)
      | None ->
        Ok
          {
            lexical_path = full;
            resolved_path = resolved_full;
          }

(* Whether [file] is one the server keeps for itself: a Keeper's folder or
   definition, its records, its settings. The checkouts it manages lie in the
   same folder and are repositories like any other. *)
let is_server_file ~base_path (file : workspace_file) =
  let under directory =
    path_within ~base:(resolve_existing_prefix directory) file.resolved_path
  in
  under (Config_dir_resolver.masc_root ~base_path)
  && not (under (Config_dir_resolver.repos_dir ~base_path))

let run_blocking_file_io f = Eio_guard.run_in_systhread ~label:"workspace-file-read" f

let same_file_identity a b =
  a.Unix.st_dev = b.Unix.st_dev
  && a.Unix.st_ino = b.Unix.st_ino

let read_fd_to_string fd len =
  let buf = Bytes.create len in
  let rec loop offset =
    if offset >= len then Bytes.unsafe_to_string buf
    else
      match Unix.read fd buf offset (len - offset) with
      | 0 -> Bytes.sub_string buf 0 offset
      | n -> loop (offset + n)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop offset
  in
  loop 0

let load_workspace_file_content ?(max_bytes = workspace_file_read_max_bytes ()) file =
  run_blocking_file_io (fun () ->
    try
      let before_open = Unix.lstat file.resolved_path in
      match before_open.Unix.st_kind with
      | Unix.S_REG ->
        let fd =
          Unix.openfile file.resolved_path
            [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0
        in
        Fun.protect
          ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
          (fun () ->
            let after_open = Unix.fstat fd in
            if
              (not (same_file_identity before_open after_open))
              || after_open.Unix.st_kind <> Unix.S_REG
            then Error File_changed_during_open
            else if after_open.Unix.st_size > max_bytes then
              Error (File_too_large after_open.Unix.st_size)
            else Ok (read_fd_to_string fd after_open.Unix.st_size))
      | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK | Unix.S_LNK ->
        Error File_not_regular
    with
    | Unix.Unix_error (Unix.ENOENT, _, _) -> Error File_not_found
    | Unix.Unix_error _ as exn -> Error (File_read_failed (Printexc.to_string exn))
    | Sys_error msg -> Error (File_read_failed msg))

type workspace_file_save_error =
  | Save_invalid_path
  | Save_conflict
  | Save_too_large
  | Save_read_failed of workspace_file_read_error
  | Save_write_failed of Fs_compat.capability_write_error
  | Save_recovery_unavailable of Keeper_publication_recovery_availability.unavailable
  | Save_recovery_release_failed of {
      save_result : (Agent_core_sha256.t, workspace_file_save_error) result;
      release_failure : Fs_compat.Publication_recovery.lane_release_failure;
    }
  | Save_io_failed of { publication_may_have_started : bool; detail : string }

let workspace_file_revision_at_root ~root file content =
  Yojson.Safe.to_string (`List [ `String root;
    `String file.resolved_path; `String content ])
  |> Agent_core_sha256.digest_string

let workspace_file_revision ~base file content =
  workspace_file_revision_at_root ~root:(resolve_existing_prefix base) file content

let same_capability_identity (a : Eio.File.Stat.t) (b : Eio.File.Stat.t) =
  Int64.equal a.dev b.dev && Int64.equal a.ino b.ino

let open_workspace_save_directory ~sw path =
  let before = Eio.Path.stat ~follow:false path in
  if before.kind <> `Directory then Error Save_conflict
  else
    let directory = (Eio.Path.open_dir ~sw path :> Eio.Fs.dir_ty Eio.Path.t) in
    let opened = Eio.Path.with_open_in Eio.Path.(directory / ".") Eio.File.stat in
    if opened.kind = `Directory && same_capability_identity before opened
    then Ok (directory, opened)
    else Error Save_conflict

let read_workspace_save_file ~sw ~parent ~leaf =
  let target = Eio.Path.(parent / leaf) in
  let before = Eio.Path.stat ~follow:false target in
  if before.kind <> `Regular_file then Error (Save_read_failed File_not_regular)
  else
    let descriptor = Eio.Path.open_in ~sw target in
    let opened = Eio.File.stat descriptor in
    if opened.kind <> `Regular_file || not (same_capability_identity before opened)
    then Error Save_conflict
    else if Optint.Int63.compare opened.size
        (Optint.Int63.of_int (workspace_file_read_max_bytes ())) > 0
    then Error Save_too_large
    else
      let bytes = Cstruct.create (Optint.Int63.to_int opened.size) in
      (try
         Eio.Flow.read_exact descriptor bytes;
         let after = Eio.File.stat descriptor in
         let current = Eio.Path.stat ~follow:false target in
         if not (same_capability_identity opened current)
            || current.kind <> `Regular_file
            || not (Optint.Int63.equal opened.size after.size)
            || opened.mtime <> after.mtime || opened.ctime <> after.ctime
         then Error Save_conflict
         else Ok (Cstruct.to_string bytes, opened.perm land 0o777)
       with End_of_file -> Error Save_conflict)

let workspace_save_registry publication_recovery =
  let open Keeper_publication_recovery_availability in
  match publication_recovery () with
  | Available registry -> Ok registry
  | Initializing -> Error (Save_recovery_unavailable Runtime_initializing)
  | Registry_unavailable error ->
    Error (Save_recovery_unavailable (Runtime_registry_unavailable error))
  | Initialization_crashed error ->
    Error (Save_recovery_unavailable (Runtime_initialization_crashed error))
  | Non_runtime -> Error (Save_recovery_unavailable Runtime_non_runtime)

let save_workspace_file_before_publication ~before_publication
    ~publication_recovery ~base ~path ~expected_revision ~content =
  let open Result.Syntax in
  let* () = if String.length content > workspace_file_read_max_bytes ()
    then Error Save_too_large else Ok () in
  let* () = if String.contains path '\000' then Error Save_invalid_path else Ok () in
  let resolve () = resolve_workspace_file base path
    |> Result.map_error (fun _ -> Save_invalid_path) in
  let publication_may_have_started = ref false in
  try
    let* root, root_identity, initial = run_blocking_file_io (fun () ->
      let root = resolve_existing_prefix base in
      let identity = Unix.lstat root in
      let* file = resolve () in
      if identity.Unix.st_kind <> Unix.S_DIR
         || not (path_within ~base:root file.resolved_path)
      then Error Save_conflict
      else Ok (root, identity, file)) in
    let lock = Keeper_fs.acquire_path_lock initial.resolved_path in
    Fun.protect
      ~finally:(fun () -> Keeper_fs.release_path_lock initial.resolved_path lock)
      (fun () -> Eio.Mutex.use_ro (Keeper_fs.path_lock_mutex lock) (fun () ->
        let* file = resolve () in
        let* () = if String.equal file.resolved_path initial.resolved_path
          then Ok () else Error Save_conflict in
        let* fs = match Fs_compat.get_fs_opt () with
          | Some fs -> Ok fs
          | None -> Error (Save_read_failed (File_read_failed "Filesystem capability unavailable")) in
        Eio.Switch.run @@ fun sw ->
        let* root_dir, opened_root = open_workspace_save_directory ~sw Eio.Path.(fs / root) in
        let* () = if Int64.equal opened_root.dev (Int64.of_int root_identity.Unix.st_dev)
            && Int64.equal opened_root.ino (Int64.of_int root_identity.Unix.st_ino)
          then Ok () else Error Save_conflict in
        let components = components_under ~base:root file.resolved_path in
        let rec with_parent parent = function
          | [] -> Error Save_invalid_path
          | [leaf] -> Ok (parent, leaf)
          | component :: rest ->
            let* child, _ = open_workspace_save_directory ~sw Eio.Path.(parent / component) in
            with_parent child rest in
        let* parent, leaf = with_parent root_dir components in
        let* current, permissions = read_workspace_save_file ~sw ~parent ~leaf in
        let revision content = workspace_file_revision_at_root ~root file content in
        let* () = if Agent_core_sha256.equal expected_revision (revision current)
          then Ok () else Error Save_conflict in
        if String.equal current content then Ok expected_revision
        else
          let* target = Fs_compat.capability_publication_target
            ~allowed_root_path:root ~allowed_root_device:opened_root.dev
            ~allowed_root_inode:opened_root.ino
            ~parent_components:(components_under ~base:root (Filename.dirname file.resolved_path))
            ~target_leaf:leaf ~permissions
            |> Result.map_error (fun _ -> Save_invalid_path) in
          let* registry = workspace_save_registry publication_recovery in
          before_publication ();
          match Fs_compat.Publication_recovery.with_lane ~registry
            ~owner:"workspace-file-editor" (fun recovery ->
              publication_may_have_started := true;
              let* () = Fs_compat.replace_capability_file ~recovery ~parent ~target content
                |> Result.map_error (fun error -> Save_write_failed error) in
              Ok (revision content)) with
          | Error error -> Error (Save_recovery_unavailable
              (Keeper_publication_recovery_availability.Lane_unavailable error))
          | Ok (Fs_compat.Publication_recovery.Lane_released result) -> result
          | Ok (Fs_compat.Publication_recovery.Lane_release_failed { value; release_failure }) ->
            Error (Save_recovery_release_failed { save_result = value; release_failure })))
  with
  | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) when not !publication_may_have_started ->
    Error (Save_read_failed File_not_found)
  | Eio.Io _ as exn -> Error (Save_io_failed
      { publication_may_have_started = !publication_may_have_started;
        detail = Printexc.to_string exn })
  | Unix.Unix_error _ as exn -> Error (Save_io_failed
      { publication_may_have_started = !publication_may_have_started;
        detail = Printexc.to_string exn })

let save_workspace_file ~publication_recovery ~base ~path ~expected_revision ~content =
  save_workspace_file_before_publication ~before_publication:(fun () -> ())
    ~publication_recovery ~base ~path ~expected_revision ~content

(* Strip [base] (and the following separator) from [safe]. Handles
   [base = "/"], trailing slash on [base], and [safe = base] (returns "").
   Assumes the workspace-file resolver has already enforced the prefix
   invariant. *)
let rel_under base safe =
  if safe = base then ""
  else
    let base_norm =
      let n = String.length base in
      if n > 0 && base.[n - 1] = '/' then base else base ^ "/"
    in
    let bn = String.length base_norm in
    if String.length safe >= bn && String.starts_with ~prefix:base_norm safe
    then String.sub safe bn (String.length safe - bn)
    else safe

(* Reject anything that could be parsed by git as an option (leading
   "-") or that contains separators outside the conservative ref/SHA +
   revision-syntax charset. Defense against `?base_ref=-L1,9999` style
   injection even on git versions that lack [--end-of-options].

   Charset rationale:
   - alphanumerics + [._/-]: ordinary ref/branch/tag names
   - [~^@]: revision-syntax suffix operators (HEAD~1, HEAD^, @{u})
   - [+]: valid in branch names per [git check-ref-format]
   - [{}]: needed for [@{upstream}] / [HEAD@{1}] expressions
   Excluded: [: ! ? * \ space NUL] — separators with shell or git
   pathspec semantics that callers should not need in [base_ref]. And [..],
   which names two revisions: a comparison takes one ([commit_named]). *)
let valid_git_ref s =
  let n = String.length s in
  n > 0 && n <= 256 && s.[0] <> '-'
  && not (String_util.contains_substring s "..")
  && String.for_all (fun c ->
       (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
       || (c >= '0' && c <= '9')
       || c = '/' || c = '.' || c = '_' || c = '-'
       || c = '~' || c = '^' || c = '@' || c = '+'
       || c = '{' || c = '}')
       s

let valid_commit_hash = Server_git_log.valid_commit_hash

(* What [/api/v1/git/diff] compares. [Uncommitted] is the working tree against
   HEAD. [Since_fork] is the working tree against an explicit [base_ref].
   [Commit_changes] is what one commit itself changed, against its first parent
   (against nothing for a root commit). *)
type git_diff_target =
  | Uncommitted
  | Since_fork of string
  | Commit_changes of string

let git_diff_target_of_params ~base_ref ~commit =
  match base_ref, commit with
  | Some _, Some _ -> Error "commit cannot be combined with base_ref"
  | None, Some commit ->
      if valid_commit_hash commit then Ok (Commit_changes commit)
      else Error "Invalid commit"
  | Some base_ref, None ->
      if valid_git_ref base_ref then Ok (Since_fork base_ref)
      else Error "Invalid base_ref"
  | None, None -> Ok Uncommitted

(* The commit a revision leads to. A bare name can also be that of a file's
   contents or of a folder, and git sets those against the asked file whatever
   path they were committed under. Named this way git refuses them. *)
let commit_named revision = revision ^ "^{commit}"

(* One comparison, on this host or in a Keeper's sandbox checkout, as
   [Git_unified_diff.patch_of_file] reads it: the changed files, then their
   patch. The switches keep the checkout's configuration from choosing a
   program to run, and from printing a submodule's own files in its patch.
   The path goes last. *)
let git_diff_args = function
  | Uncommitted ->
      [ "diff"; "--no-ext-diff"; "--no-textconv"; "--submodule=short"; "--raw"; "--patch"
      ; commit_named "HEAD" ]
  | Since_fork base_ref ->
      [ "diff"; "--no-ext-diff"; "--no-textconv"; "--submodule=short"; "--raw"; "--patch"
      ; commit_named base_ref ]
  | Commit_changes commit ->
      [ "show"; "--no-ext-diff"; "--no-textconv"; "--no-show-signature"; "--submodule=short"
      ; "--raw"; "--patch"; "--format="; "--diff-merges=first-parent"; commit_named commit ]

(* The file's earlier contents a sandbox view reads, listed by
   [git rev-list --objects --missing=print], which marks each one the
   checkout does not hold with a leading [?] and fetches nothing.

   A partial clone holds only the contents it was asked for, and the
   sandbox's Git does not fetch the rest. Asked for one it does not hold,
   Git searches every promisor pack before it fails: 45 s on one Keeper's
   checkout of 42,000 commits (12-05), past the read's 15 s. A full clone
   fails the same search in 4 ms. Listing first costs one walk of the
   file's history, 0.25 to 0.85 s on that size of history.

   Blame reads every version on HEAD's history. A diff reads the named
   revision's version, a commit's diff its first parent's too. [--no-walk]
   lists the named commits alone, [--sparse] keeps one that did not change
   the file (its version is still read), and [--ignore-missing] lets a root
   commit's absent parent pass. The path goes last, from the sandbox's own
   pathspec. *)
let sandbox_blame_history_args = [ "rev-list"; "--objects"; "--missing=print"; "HEAD" ]

let sandbox_diff_history_args = function
  | Uncommitted ->
      [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"
      ; commit_named "HEAD" ]
  | Since_fork base_ref ->
      [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"
      ; commit_named base_ref ]
  | Commit_changes commit ->
      [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; "--ignore-missing"
      ; commit_named commit; commit ^ "^1" ]

type git_diff_anchor =
  | Anchor_uncommitted of { file_revision : string option }
  | Anchor_since_fork of { base_ref : string; file_revision : string option }
  | Anchor_commit of { commit : string; file_revision : string option }

let diff_anchor_of_target ~file_revision = function
  | Uncommitted -> Anchor_uncommitted { file_revision }
  | Since_fork base_ref -> Anchor_since_fork { base_ref; file_revision }
  | Commit_changes commit -> Anchor_commit { commit; file_revision }

let diff_anchor_to_json anchor =
  let rev_field = function
    | Some rev -> [ ("file_revision", `String rev) ]
    | None -> []
  in
  match anchor with
  | Anchor_uncommitted { file_revision } ->
      `Assoc (("kind", `String "uncommitted") :: rev_field file_revision)
  | Anchor_since_fork { base_ref; file_revision } ->
      `Assoc
        (("kind", `String "since_fork")
         :: ("base_ref", `String base_ref)
         :: rev_field file_revision)
  | Anchor_commit { commit; file_revision } ->
      `Assoc
        (("kind", `String "commit")
         :: ("commit", `String commit)
         :: rev_field file_revision)

(* The diff route's core fields from Git's lines about [path], wherever Git ran,
   alongside the parsed patch and rows for snapshot consistency verification. *)
let git_diff_payload_parsed ~path diff_lines =
  match Git_unified_diff.patch_of_file ~path diff_lines with
  | Error _ as refused -> refused
  | Ok None -> Ok (None, [], [ ("unified", `List []); ("has_changes", `Bool false) ])
  | Ok (Some patch) ->
    (match Git_unified_diff.parse patch with
     | Error detail -> Error (Git_unified_diff.Malformed detail)
     | Ok rows ->
       let metadata =
         match rows with
         | [] ->
             Option.to_list
               (Option.map
                  (fun change ->
                    ("no_hunk_change", Git_unified_diff.no_hunk_change_to_json change))
                  (Git_unified_diff.classify_no_hunk_change patch))
         | _ :: _ -> []
       in
       Ok
         ( Some patch
         , rows
         , ([ ("unified", `List (List.map Git_unified_diff.row_to_json rows))
            ; ("has_changes", `Bool true) ] @ metadata) ))

let git_diff_payload_fields ~path diff_lines =
  Result.map (fun (_, _, fields) -> fields) (git_diff_payload_parsed ~path diff_lines)

let split_content_lines content =
  if String.equal content "" then [||]
  else
    let trimmed =
      if String.ends_with ~suffix:"\n" content
      then String.sub content 0 (String.length content - 1)
      else content
    in
    Array.of_list (String.split_on_char '\n' trimmed)

(* Determine whether a unified patch marks the post-image as lacking a trailing
   newline: Git prints [\ No newline at end of file] right after the last [+]
   or [ ] line inside a hunk when the new file has no final LF. *)
let patch_post_missing_newline (patch : string list) =
  let rec scan in_hunk last_marker = function
    | [] -> false
    | line :: rest ->
      if String.starts_with ~prefix:"@@ " line then scan true None rest
      else if not in_hunk then scan false None rest
      else if String.starts_with ~prefix:"\\ " line then
        (match last_marker with
         | Some ('+' | ' ') -> true
         | Some _ | None -> scan true None rest)
      else if String.length line > 0 && (line.[0] = '+' || line.[0] = '-' || line.[0] = ' ') then
        scan true (Some line.[0]) rest
      else scan false None rest
  in
  scan false None patch

let reconstruct_post_lines ~base_lines (rows : Git_unified_diff.row list) =
  let base_len = Array.length base_lines in
  let copy_range acc from_line to_line =
    if from_line > to_line then Ok acc
    else if from_line < 1 || to_line > base_len then Error ()
    else
      let rec loop acc i =
        if i > to_line then Ok acc
        else loop (base_lines.(i - 1) :: acc) (i + 1)
      in
      loop acc from_line
  in
  let rec apply old_pos acc = function
    | [] ->
      (match copy_range acc old_pos base_len with
       | Ok final -> Ok (Array.of_list (List.rev final))
       | Error () -> Error ())
    | Git_unified_diff.Hunk { old_start; old_count; _ } :: rest ->
      let copy_until, next_old =
        if old_count = 0 then old_start, old_start + 1
        else old_start - 1, old_start
      in
      if copy_until + 1 < old_pos then Error ()
      else
        (match copy_range acc old_pos copy_until with
         | Error () -> Error ()
         | Ok acc -> apply next_old acc rest)
    | Git_unified_diff.Context { old_line; new_line = _; text } :: rest ->
      if old_line <> old_pos || old_pos < 1 || old_pos > base_len
         || not (String.equal base_lines.(old_pos - 1) text)
      then Error ()
      else apply (old_pos + 1) (text :: acc) rest
    | Git_unified_diff.Deleted { old_line; text } :: rest ->
      if old_line <> old_pos || old_pos < 1 || old_pos > base_len
         || not (String.equal base_lines.(old_pos - 1) text)
      then Error ()
      else apply (old_pos + 1) acc rest
    | Git_unified_diff.Added { new_line = _; text } :: rest ->
      apply old_pos (text :: acc) rest
  in
  apply 1 [] rows

let hunk_lines_match_snapshot ~snap_lines (rows : Git_unified_diff.row list) =
  let snap_len = Array.length snap_lines in
  List.for_all
    (function
      | Git_unified_diff.Hunk _ | Git_unified_diff.Deleted _ -> true
      | Git_unified_diff.Context { new_line; text; _ }
      | Git_unified_diff.Added { new_line; text } ->
        new_line >= 1
        && new_line <= snap_len
        && String.equal snap_lines.(new_line - 1) text)
    rows

(* Verify that the returned diff transforms [base_blob] into [snapshot_content].
   Combined with pre/post metadata + content checks, this closes even a
   same-tick in-place ABA edit ([v1 -> v2 -> v1]) on filesystems with coarse
   timestamp ticks. *)
let diff_consistent_with_snapshot
    ~(base_blob : Keeper_sandbox_tree_search.base_blob)
    ~(snapshot_content : string)
    ~(diff_lines : string list)
    ~(patch : Git_unified_diff.patch option)
    ~(rows : Git_unified_diff.row list)
    =
  match patch, rows with
  | None, ([] | _ :: _) ->
    (match base_blob with
     | Keeper_sandbox_tree_search.Base_blob blob -> String.equal blob snapshot_content
     | Keeper_sandbox_tree_search.Base_absent -> true
     | Keeper_sandbox_tree_search.Base_unreadable -> false)
  | Some patch_lines, [] ->
    (match Git_unified_diff.classify_no_hunk_change patch_lines with
     | Some Git_unified_diff.File_deleted -> false
     | Some Git_unified_diff.File_added -> String.equal snapshot_content ""
     | Some (Git_unified_diff.Mode_changed _) ->
       (match base_blob with
        | Keeper_sandbox_tree_search.Base_blob blob -> String.equal blob snapshot_content
        | Keeper_sandbox_tree_search.Base_absent -> true
        | Keeper_sandbox_tree_search.Base_unreadable -> false)
     | Some Git_unified_diff.Binary_changed ->
       (match base_blob with
        | Keeper_sandbox_tree_search.Base_blob blob -> not (String.equal blob snapshot_content)
        | Keeper_sandbox_tree_search.Base_absent
        | Keeper_sandbox_tree_search.Base_unreadable -> true)
     | None -> false)
  | Some _patch, (_ :: _ as rows) ->
    let snap_lines = split_content_lines snapshot_content in
    if not (hunk_lines_match_snapshot ~snap_lines rows) then false
    else
      let check_trailing_newline ~base_has_nl =
        if String.equal snapshot_content "" then true
        else
          let snap_has_nl = String.ends_with ~suffix:"\n" snapshot_content in
          let snap_len = Array.length snap_lines in
          let last_line_in_hunk =
            List.exists
              (function
                | Git_unified_diff.Context { new_line; _ }
                | Git_unified_diff.Added { new_line; _ } -> Int.equal new_line snap_len
                | Git_unified_diff.Hunk _ | Git_unified_diff.Deleted _ -> false)
              rows
          in
          let post_has_nl =
            if patch_post_missing_newline diff_lines then false
            else if last_line_in_hunk then true
            else base_has_nl
          in
          Bool.equal post_has_nl snap_has_nl
      in
      (match base_blob with
       | Keeper_sandbox_tree_search.Base_unreadable -> false
       | Keeper_sandbox_tree_search.Base_absent ->
         (match reconstruct_post_lines ~base_lines:[||] rows with
          | Ok reconstructed ->
            Int.equal (Array.length reconstructed) (Array.length snap_lines)
            && Array.for_all2 String.equal reconstructed snap_lines
            && check_trailing_newline ~base_has_nl:true
          | Error () -> false)
       | Keeper_sandbox_tree_search.Base_blob blob ->
         let base_lines = split_content_lines blob in
         (match reconstruct_post_lines ~base_lines rows with
          | Ok reconstructed ->
            Int.equal (Array.length reconstructed) (Array.length snap_lines)
            && Array.for_all2 String.equal reconstructed snap_lines
            && check_trailing_newline ~base_has_nl:(String.ends_with ~suffix:"\n" blob)
          | Error () -> false))

let git_diff_payload ~anchor ~path diff_lines =
  Result.map
    (fun fields -> `Assoc (fields @ [ ("anchor", diff_anchor_to_json anchor) ]))
    (git_diff_payload_fields ~path diff_lines)

(* --- File tree --- *)

let tree_entry_shown name =
  not (name = "." || name = ".." || component_is_confidential name
       || List.mem name tree_noise_dirs)

(* One level of [dir] as tree nodes at [depth], from its entries' names and
   whether each is a directory: the names the tree never shows dropped,
   directories first, at most [max_nodes]. A host directory and a sandbox
   listing are drawn alike here. What a directory holds is another request. *)
let level_nodes ~base ~depth ~max_nodes ~dir entries =
  let dirs, files =
    entries
    |> List.filter (fun (name, _) -> tree_entry_shown name)
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.partition snd
  in
  dirs @ files
  |> List.take max_nodes
  |> List.map (fun (name, is_dir) ->
    let path = rel_under base (Filename.concat dir name) in
    `Assoc
      [ "path", `String path
      ; "label", `String name
      ; "depth", `Int depth
      ; "parent", `String (if depth = 0 then "" else Filename.dirname path)
      ; "hasChildren", `Bool is_dir
      ])

(* A symlink is not a directory here: what it names can be outside [base]. *)
let host_level ~base ~depth ~max_nodes dir =
  workspace_or_default ~site:"tree_readdir" ~path:dir ~default:[]
    (fun () -> Sys.readdir dir |> Array.to_list)
  |> List.map (fun name ->
    let full = Filename.concat dir name in
    ( name
    , workspace_or_default ~warn_on_failure:false ~site:"tree_is_directory"
        ~path:full ~default:false
        (fun () ->
           match (Unix.lstat full).st_kind with
           | Unix.S_DIR -> true
           | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO
           | Unix.S_SOCK -> false) ))
  |> level_nodes ~base ~depth ~max_nodes ~dir

(* --- A Keeper's tree in its sandbox (#57136) --- *)

(* The listing's byte bound: the widest answer a children request may ask
   for, each entry a kind byte, a space, a name of at most 255 bytes and its
   NUL. Names the tree hides still count against it. *)
let sandbox_listing_max_bytes = max_tree_node_limit * (255 + 3)

let sandbox_read_timeout_sec () =
  Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Env_config_sandbox.Shell_timeout.Read ()

(* Interactive directory browsing caps its wait below the general shell read
   timeout so a stopped or wedged microVM guest fails fast with 503 instead of
   stalling the Keeper Files tab for 15-30 seconds. *)
let sandbox_tree_read_timeout_sec () =
  Float.min (sandbox_read_timeout_sec ()) 6.0

(* Short-TTL success-only cache for sandbox directory listings. Failures and
   offline-guest answers are never cached so a stopped guest is never memoized
   as empty or stale-failing. *)
let sandbox_level_cache_ttl_s = 10.0
let sandbox_level_cache_max_entries = 256
let sandbox_level_cache_mu = Stdlib.Mutex.create ()
let sandbox_level_cache : (string, float * Yojson.Safe.t list) Hashtbl.t = Hashtbl.create 32

let sandbox_level_cache_get key =
  let now = Time_compat.now () in
  Stdlib.Mutex.protect sandbox_level_cache_mu (fun () ->
    match Hashtbl.find_opt sandbox_level_cache key with
    | Some (expires_at, nodes) when expires_at > now -> Some nodes
    | Some _ ->
      Hashtbl.remove sandbox_level_cache key;
      None
    | None -> None)

let sandbox_level_cache_put key nodes =
  let now = Time_compat.now () in
  Stdlib.Mutex.protect sandbox_level_cache_mu (fun () ->
    if Hashtbl.length sandbox_level_cache >= sandbox_level_cache_max_entries then (
      let expired =
        Hashtbl.fold
          (fun k (exp, _) acc -> if exp <= now then k :: acc else acc)
          sandbox_level_cache []
      in
      List.iter (Hashtbl.remove sandbox_level_cache) expired;
      if Hashtbl.length sandbox_level_cache >= sandbox_level_cache_max_entries then
        Hashtbl.clear sandbox_level_cache);
    Hashtbl.replace sandbox_level_cache key (now +. sandbox_level_cache_ttl_s, nodes))

(* A sandbox read that failed answers a code and its fixed sentence. The
   reason can name the guest, the endpoint or a path there, so it goes to the
   server log only, as a host read failure's does (#48500). *)
let respond_sandbox_refusal ~site ~path ~code ~sentence request reqd detail =
  let code = Server_refusal.Code.Workspace code in
  record_workspace_route_failure ~warn_on_failure:true ~site ~path
    (sanitize_log_value ~max_bytes:read_failure_log_max_bytes detail);
  json_response ~status:(Server_refusal.Code.default_status code) request reqd
    (Server_refusal.json ~code ~fields:[ "ok", `Bool false ] sentence)

let respond_sandbox_not_running =
  respond_sandbox_refusal ~code:Server_refusal.Code.Workspace_sandbox_not_running
    ~sentence:"The Keeper's sandbox is not running"

let respond_sandbox_unreadable =
  respond_sandbox_refusal ~code:Server_refusal.Code.Workspace_sandbox_not_read
    ~sentence:"The Keeper's sandbox could not be read"

let sandbox_keeper ~state name =
  let config = Mcp_server.workspace_config state in
  match Keeper_meta_store.read_effective_meta config name with
  | Ok (Some meta) -> Some (config, meta)
  | Ok None | Error _ -> None

(* A guest outlives the server, and after an upgrade the one a Keeper left idle
   answers nothing until it is replaced. The Keeper's next command would do
   that; a person who opens the files does not wait for it. *)
let with_answering_guest ~timeout_sec ~config ~meta ~unreadable read =
  match Keeper_sandbox_remote_lane.replace_guest_of_another_build ~timeout_sec ~config ~meta with
  | Error detail -> unreadable detail
  | Ok () -> read ()

(* A place a sandbox read reached is shown only where its name would be:
   the host refuses a path whose resolved components name a secret, and a
   symlink in a sandbox tree must not reach one either. *)
let sandbox_place_shown components = not (List.exists component_is_confidential components)

let nodes_of_listing ~base ~depth ~max_nodes ~dir (listing : Keeper_sandbox_tree_read.listing) =
  listing.entries
  |> List.map (fun (entry : Keeper_sandbox_tree_read.entry) ->
    ( entry.name
    , match entry.kind with
      | Keeper_sandbox_tree_read.Directory -> true
      | Keeper_sandbox_tree_read.Other -> false ))
  |> level_nodes ~base ~depth ~max_nodes ~dir

(* One level of [dir] (a host spelling under [base]) as tree nodes at
   [depth], read in the Keeper's sandbox. A path that is missing or not a
   directory has no children, as on the host. A root that no longer
   resolves to itself is the configuration's fault, not the request's: it
   is logged with the other failures. *)
let sandbox_children ~config ~meta ~base ~depth ~max_nodes dir =
  let module R = Keeper_sandbox_tree_read in
  let timeout_sec = sandbox_tree_read_timeout_sec () in
  with_answering_guest ~timeout_sec ~config ~meta
    ~unreadable:(fun detail -> Error (`Unreadable detail)) @@ fun () ->
  match
    R.list ~config ~meta ~host_path:dir
      ~max_bytes:sandbox_listing_max_bytes ~timeout_sec ()
  with
  | Error (R.Refused (R.Directory_missing | R.Not_a_directory)) -> Ok []
  | Error (R.Refused R.Outside_root) -> Error `Invalid_path
  | Error (R.Refused ((R.Enter_failed | R.Unresolved | R.Root_moved) as refusal)) ->
    Error (`Unreadable (R.list_refusal_to_string refusal))
  | Error (R.Not_running detail) -> Error (`Not_running detail)
  | Error (R.Unreadable detail) -> Error (`Unreadable detail)
  | Ok listing when not (sandbox_place_shown listing.entered) -> Error `Invalid_path
  | Ok listing -> Ok (nodes_of_listing ~base ~depth ~max_nodes ~dir listing)

(* One level of a sandbox Keeper's tree: successful reads reuse a
   short TTL cache so revisiting tabs does not re-exec in the guest, while
   failures stay uncached so an offline guest is never kept as empty. *)
let respond_sandbox_level ~state ~name ~base ~source ~depth ~max_nodes ~dir request reqd =
  match sandbox_keeper ~state name with
  | None ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | Some (config, meta) ->
    let uid_key = Option.fold ~none:"" ~some:Keeper_id.Uid.to_string meta.keeper_id in
    let profile_key = Keeper_types_profile.sandbox_profile_to_string meta.sandbox_profile in
    let cache_key =
      Printf.sprintf "%s\000%s\000%s\000%s\000%s\000%s\000%d\000%d"
        config.Workspace.base_path base name uid_key profile_key dir depth max_nodes
    in
    let reply_ok nodes =
      Http.Response.json_value ~status:`OK
        ~extra_headers:(("X-Workspace-Base-Path", sanitize_header_value base)
                        :: source_header source)
        ~request (`List nodes) reqd
    in
    (match sandbox_level_cache_get cache_key with
     | Some nodes -> reply_ok nodes
     | None ->
       (match sandbox_children ~config ~meta ~base ~depth ~max_nodes dir with
        | Ok nodes ->
          sandbox_level_cache_put cache_key nodes;
          reply_ok nodes
        | Error `Invalid_path ->
          json_response ~status:`Bad_request request reqd (json_error "Invalid path")
        | Error (`Not_running detail) ->
          respond_sandbox_not_running ~site:"sandbox_children" ~path:dir request reqd detail
        | Error (`Unreadable detail) ->
          respond_sandbox_unreadable ~site:"sandbox_children" ~path:dir request reqd detail))

(* A file of a sandbox Keeper, read where its tree is. One byte past the
   limit is read so a file at the limit is told from a larger one. The file
   the open reached is checked as the host checks a resolved path. *)
let respond_sandbox_file ~state ~name ~base ~source file request reqd =
  let module R = Keeper_sandbox_tree_read in
  let module B = Keeper_sandbox_read_backend in
  match sandbox_keeper ~state name with
  | None ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | Some (config, meta) ->
    let unreadable detail =
      respond_sandbox_unreadable ~site:"sandbox_file" ~path:file.lexical_path request reqd detail
    in
    let max_bytes = workspace_file_read_max_bytes () in
    let timeout_sec = sandbox_read_timeout_sec () in
    with_answering_guest ~timeout_sec ~config ~meta ~unreadable @@ fun () ->
    (match
       R.read_prefix ~config ~meta ~host_path:file.lexical_path
         ~max_bytes:(if max_bytes = Int.max_int then max_bytes else max_bytes + 1)
         ~timeout_sec ()
     with
     | Ok opened when not (sandbox_place_shown opened.opened) ->
       json_response ~status:`Bad_request request reqd (json_error "Invalid path")
     | Ok opened when String.length opened.content > max_bytes ->
       json_response ~status:`Payload_too_large request reqd (json_error "File too large")
     | Ok opened ->
       let revision = workspace_file_revision ~base file opened.content in
       json_response_with_source ~status:`OK ~source request reqd
         (`Assoc [ ("ok", `Bool true); ("content", `String opened.content)
                 ; ("revision", `String (Agent_core_sha256.to_hex revision)) ])
     | Error (R.Refused (B.Path_missing | B.Not_a_regular_file)) ->
       json_response ~status:`Not_found request reqd (json_error "File not found")
     | Error (R.Refused B.Outside_root) ->
       json_response ~status:`Bad_request request reqd (json_error "Invalid path")
     | Error (R.Refused ((B.Open_failed | B.Opened_file_unresolved | B.Root_moved) as refusal)) ->
       unreadable
         (B.read_error_to_string
            (B.read_error_of_refusal
               ~profile_label:(Keeper_types_profile.sandbox_profile_to_string meta.sandbox_profile)
               ~visible_path:file.lexical_path refusal))
     | Error (R.Not_running detail) ->
       respond_sandbox_not_running ~site:"sandbox_file" ~path:file.lexical_path request reqd detail
     | Error (R.Unreadable detail) -> unreadable detail)

(* --- Git helpers --- *)

(* A blame, a log and a diff can walk a long history, so they get far more time
   than [Repo_git.inspection_timeout_sec]. A git that hangs is ended at the
   limit; with none it would hold its pool job until the server stops. *)
let git_history_timeout_sec = 120.0

(* A view is of one file, so the path git reads here is a name, never a
   pattern. *)
let git_read ~cwd args =
  Repo_git.run_git_within ~timeout_sec:git_history_timeout_sec ~cwd
    ("--literal-pathspecs" :: args)

let git_timed_out ~path detail =
  observe_workspace_route_failure ~site:"git_run" ~path (Failure detail);
  ( `Gateway_timeout
  , json_error
      (Printf.sprintf "git did not finish within %.0f seconds" git_history_timeout_sec) )

let git_printed_too_much ~path detail =
  observe_workspace_route_failure ~site:"git_run" ~path (Failure detail);
  `Payload_too_large, json_error detail

let blame_answer ~path lines =
  match Server_git_blame.response ~file_path:path lines with
  | Ok body -> `OK, body
  | Error detail ->
    observe_workspace_route_failure ~site:"git_blame" ~path (Failure detail);
    `Internal_server_error, json_error Http_error_body.internal_server_error

(* An untracked file and a branch with no commit have no attribution.
   A failed Git command alone establishes neither. *)
let no_blame_source ~unborn ~index =
  match unborn () with
  | Ok true -> true
  | Error _ -> false
  | Ok false ->
    match index () with
    | Ok [] -> true
    | Ok (_ :: _) | Error _ -> false

let git_blame_answer ~cwd rel =
  let read args = git_read ~cwd (args @ [ "--"; rel ]) in
  match read Server_git_blame.args with
  | Ok lines -> blame_answer ~path:rel lines
  | Error (Repo_git.Read_failed detail) ->
    if no_blame_source
         ~unborn:(fun () -> Repo_git.no_commit_yet_at ~local_path:cwd ())
         ~index:(fun () -> read Server_git_blame.index_args)
    then blame_answer ~path:rel []
    else begin
      observe_workspace_route_failure ~site:"git_blame" ~path:cwd (Failure detail);
      `Internal_server_error, json_error Http_error_body.internal_server_error
    end
  | Error (Repo_git.Read_timed_out detail) -> git_timed_out ~path:cwd detail
  | Error (Repo_git.Read_too_large detail) -> git_printed_too_much ~path:cwd detail

(* git does not run on the host over a Keeper playground: its repository is
   written by the Keeper's sandbox, and a repository can make git run programs
   or read data from elsewhere in more ways than options turn off
   (configuration, attributes, alternates, promisor remotes, gitfiles). Proving
   each git command safe over a tree someone else writes is a moving target, so
   every git route refuses it before git runs. The tree and its files are still
   read as files. *)
let refuse_keeper_git ~source request reqd =
  json_response_with_source ~status:`Not_implemented ~source request reqd
    (Server_refusal.json
       ~code:Server_refusal.Code.(Workspace Workspace_keeper_git_not_run)
       ~fields:[ "ok", `Bool false ]
       "A Keeper's repository is not read by git on this host; its tree and files open as files.")

(* The repository that owns [path], searched upward from the file and stopped
   at [base].

   git does not stop. Asked about a file under a playground that holds its
   clones in [repos/<id>/], git finds no repository at the playground root,
   walks past it, and answers from whichever repository encloses MASC's own
   checkout. There the path does not exist, so git prints nothing and the
   route reports a modified file as unchanged -- a wrong answer with a 200 on
   it, which is worse than a failure the caller can see (#30322).

   [base] is the far edge because it is where the caller's authority ends: a
   query names a keeper or a repository, and an answer from outside that is
   not an answer to the question asked. *)
let repository_containing ~base ~directory =
  let normalise dir =
    let n = String.length dir in
    if n > 1 && dir.[n - 1] = '/' then String.sub dir 0 (n - 1) else dir
  in
  let base = normalise base in
  let rec walk dir =
    let dir = normalise dir in
    if not (path_within ~base dir)
    then None
    else if Sys.file_exists (Filename.concat dir ".git") then Some dir
    else
      let parent = Filename.dirname dir in
      if String.equal parent dir then None else walk parent
  in
  walk directory

let repository_owning ~base ~path =
  repository_containing ~base ~directory:(Filename.dirname path)

type workspace_file_catalog = {
  catalog_root : string;
  catalog_paths : string list;
}

type workspace_file_catalog_error =
  | Catalog_invalid_path
  | Catalog_directory_unavailable
  | Catalog_repository_unavailable
  | Catalog_scan_failed of string

(* Why a directory the operator named is not a checkout to read. *)
type checkout_refusal =
  | Checkout_invalid_path
  | Checkout_directory_unavailable
  | Checkout_repository_unavailable

(* The Git checkout that owns [path] under [base], never one above [base]. The
   file catalog and the branch list both start from a directory the same way. *)
let checkout_of_directory ~base ~path =
  match resolve_workspace_file base path with
  | Error _ -> Error Checkout_invalid_path
  | Ok directory ->
      (match (Unix.stat directory.resolved_path).Unix.st_kind with
       | Unix.S_DIR ->
           (match repository_containing ~base ~directory:directory.lexical_path with
            | Some root -> Ok root
            | None -> Error Checkout_repository_unavailable)
       | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
           Error Checkout_directory_unavailable)

(* The one answer to "may the operator open this file Git listed", shared by
   everything that turns Git's paths into paths the file reader accepts: the
   file catalog and the content search. [repo_relative] is a path under [root]
   as Git prints it; the result is the same file as a [base]-relative path, or
   [None] when the file reader would refuse it (confidential component, path
   escape, symlink out of the workspace), when it is not a regular file, or when
   it no longer exists. With [max_bytes], a file larger than that is refused
   too, the way the file reader refuses it. *)
let vetted_regular_file ?max_bytes ~base ~root repo_relative =
  let lexical_path = Filename.concat root repo_relative in
  let relative = rel_under base lexical_path in
  match resolve_workspace_file base relative with
  | Error _ -> None
  | Ok file ->
      (* The file reader accepts backslashes as separators. A literal POSIX
         backslash name must not become a different file when the operator
         opens the selection. *)
      if not (String.equal file.lexical_path lexical_path) then None
      else
        match Unix.stat file.resolved_path with
        | { Unix.st_kind = Unix.S_REG; st_size; _ } ->
            (match max_bytes with
             | Some limit when st_size > limit -> None
             | Some _ | None -> Some relative)
        | { Unix.st_kind = Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK
                         | Unix.S_FIFO | Unix.S_SOCK; _ } -> None
        | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None

let workspace_file_catalog ~base ~path =
  let open Result.Syntax in
  try
    let* root =
      checkout_of_directory ~base ~path
      |> Result.map_error (function
           | Checkout_invalid_path -> Catalog_invalid_path
           | Checkout_directory_unavailable -> Catalog_directory_unavailable
           | Checkout_repository_unavailable -> Catalog_repository_unavailable)
    in
    begin
          let* paths =
            Repo_git.file_paths_at ~local_path:root ()
            |> Result.map_error (fun detail -> Catalog_scan_failed detail)
          in
          let catalog_paths =
            List.filter_map (vetted_regular_file ~base ~root) paths
          in
          Ok { catalog_root = rel_under base root; catalog_paths }
    end
  with
  | Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
      Error Catalog_directory_unavailable
  | (Unix.Unix_error _ | Sys_error _ | Invalid_argument _) as ex ->
      Error (Catalog_scan_failed (Printexc.to_string ex))

type workspace_branches = {
  branches_root : string;
  branches_list : Repo_git.branch_list;
}

type workspace_branches_error =
  | Branches_invalid_path
  | Branches_directory_unavailable
  | Branches_repository_unavailable
  | Branches_failed of string

let branches_max_entries = 200

let workspace_branches ~base ~path =
  try
    match checkout_of_directory ~base ~path with
    | Error Checkout_invalid_path -> Error Branches_invalid_path
    | Error Checkout_directory_unavailable -> Error Branches_directory_unavailable
    | Error Checkout_repository_unavailable -> Error Branches_repository_unavailable
    | Ok root ->
        (match Repo_git.branches_at ~local_path:root ~max_entries:branches_max_entries () with
         | Ok branches ->
             Ok { branches_root = rel_under base root; branches_list = branches }
         | Error detail -> Error (Branches_failed detail))
  with
  | Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
      Error Branches_directory_unavailable
  | (Unix.Unix_error _ | Sys_error _ | Invalid_argument _) as ex ->
      Error (Branches_failed (Printexc.to_string ex))

let branch_entry_json (entry : Repo_git.branch_entry) =
  `Assoc
    [ ("name", `String entry.be_name)
    ; ("current", `Bool entry.be_current)
    ; ("upstream", Server_git_status_json.upstream_json entry.be_upstream)
    ; ("commit_epoch", `Int entry.be_commit_epoch)
    ; ("subject", `String entry.be_subject)
    ]

let workspace_branches_json (found : workspace_branches) =
  `Assoc
    [ ("root", `String found.branches_root)
    ; ("branches", `List (List.map branch_entry_json found.branches_list.bl_entries))
    ; ("truncated", `Bool found.branches_list.bl_truncated)
    ]

type workspace_worktrees = {
  worktrees_root : string;
  worktrees_list : Repo_git.worktree_list;
}

type workspace_worktrees_error =
  | Worktrees_invalid_path
  | Worktrees_directory_unavailable
  | Worktrees_repository_unavailable
  | Worktrees_failed of string

(* A busy Keeper host holds several hundred linked worktrees; the cut is
   reported through [truncated]. *)
let worktrees_max_entries = 500

let workspace_worktrees ~base ~path =
  try
    match checkout_of_directory ~base ~path with
    | Error Checkout_invalid_path -> Error Worktrees_invalid_path
    | Error Checkout_directory_unavailable -> Error Worktrees_directory_unavailable
    | Error Checkout_repository_unavailable -> Error Worktrees_repository_unavailable
    | Ok root ->
        (match Repo_git.worktrees_at ~local_path:root ~max_entries:worktrees_max_entries () with
         | Ok worktrees ->
             Ok { worktrees_root = rel_under base root; worktrees_list = worktrees }
         | Error detail -> Error (Worktrees_failed detail))
  with
  | Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
      Error Worktrees_directory_unavailable
  | (Unix.Unix_error _ | Sys_error _ | Invalid_argument _) as ex ->
      Error (Worktrees_failed (Printexc.to_string ex))

let worktree_entry_json (entry : Repo_git.worktree_entry) =
  let state, branch =
    match entry.wt_state with
    | Repo_git.Worktree_branch name -> ("branch", `String name)
    | Repo_git.Worktree_detached -> ("detached", `Null)
    | Repo_git.Worktree_bare -> ("bare", `Null)
  in
  `Assoc
    [ ("name", `String entry.wt_name)
    ; ("main", `Bool entry.wt_main)
    ; ("head", (match entry.wt_head with Some head -> `String head | None -> `Null))
    ; ("state", `String state)
    ; ("branch", branch)
    ; ("locked", `Bool entry.wt_locked)
    ; ("prunable", `Bool entry.wt_prunable)
    ]

let workspace_worktrees_json (found : workspace_worktrees) =
  `Assoc
    [ ("root", `String found.worktrees_root)
    ; ("worktrees", `List (List.map worktree_entry_json found.worktrees_list.wl_entries))
    ; ("truncated", `Bool found.worktrees_list.wl_truncated)
    ]

type workspace_search_match = {
  sm_path : string;
  sm_line : int;
  sm_text : string;
}

type workspace_search = {
  search_root : string;
  search_matches : workspace_search_match list;
  search_truncated : bool;
}

type workspace_search_error =
  | Search_invalid_query
  | Search_invalid_path
  | Search_directory_unavailable
  | Search_repository_unavailable
  | Search_failed of string

let search_query_min_bytes = 2
let search_query_max_bytes = 200

(* Git is read up to [search_scan_matches] rows. Rows the file reader would
   refuse are dropped from that, and [search_result_matches] of what is left
   are returned, so a burst of hits in secret files cannot use up the answer. *)
let search_scan_matches = 1000
let search_result_matches = 200
let search_line_max_bytes = 300

(* A newline would make [git grep -e] search two patterns, and a NUL cannot be
   an argument. Tab is a legitimate thing to look for. *)
let search_query_is_valid query =
  let length = String.length query in
  length >= search_query_min_bytes
  && length <= search_query_max_bytes
  && String.is_valid_utf_8 query
  && String.for_all (fun c -> c = '\t' || (c >= ' ' && c <> '\127')) query

(* The longest whole-character prefix of [text] within [max_bytes], with every
   invalid byte sequence replaced by U+FFFD, so the answer is always valid
   UTF-8 for the JSON the TUI decodes. *)
let utf8_lossy_prefix ~max_bytes text =
  let out = Buffer.create (min max_bytes (String.length text)) in
  let piece = Buffer.create 4 in
  let rec go index =
    if index < String.length text then begin
      let decoded = String.get_utf_8_uchar text index in
      let char =
        if Uchar.utf_decode_is_valid decoded then Uchar.utf_decode_uchar decoded
        else Uchar.rep
      in
      Buffer.clear piece;
      Buffer.add_utf_8_uchar piece char;
      if Buffer.length out + Buffer.length piece <= max_bytes then begin
        Buffer.add_buffer out piece;
        go (index + Uchar.utf_decode_length decoded)
      end
    end
  in
  go 0;
  Buffer.contents out

let workspace_search ~base ~path ~query ~ignore_case =
  let open Result.Syntax in
  if not (search_query_is_valid query) then Error Search_invalid_query
  else
    let* directory =
      resolve_workspace_file base path
      |> Result.map_error (fun _ -> Search_invalid_path)
    in
    try
      if (Unix.stat directory.resolved_path).Unix.st_kind <> Unix.S_DIR then
        Error Search_directory_unavailable
      else
        match repository_containing ~base ~directory:directory.lexical_path with
        | None -> Error Search_repository_unavailable
        | Some root ->
            let* found =
              Repo_git.grep_at ~local_path:root
                ~pathspec:(rel_under root directory.lexical_path)
                ~pattern:query ~ignore_case ~max_matches:search_scan_matches ()
              |> Result.map_error (fun detail -> Search_failed detail)
            in
            let vetted = Hashtbl.create 64 in
            let vet repo_relative =
              match Hashtbl.find_opt vetted repo_relative with
              | Some answer -> answer
              | None ->
                  let answer =
                    vetted_regular_file ~max_bytes:(workspace_file_read_max_bytes ()) ~base ~root
                      repo_relative
                  in
                  Hashtbl.add vetted repo_relative answer;
                  answer
            in
            let readable =
              List.filter_map
                (fun (found : Repo_git.grep_match) ->
                  Option.map
                    (fun relative ->
                      { sm_path = relative
                      ; sm_line = found.gm_line
                      ; sm_text =
                          utf8_lossy_prefix ~max_bytes:search_line_max_bytes
                            found.gm_text
                      })
                    (vet found.gm_path))
                found.gr_matches
            in
            Ok
              { search_root = rel_under base root
              ; search_matches = List.take search_result_matches readable
              ; search_truncated =
                  found.gr_truncated || List.length readable > search_result_matches
              }
    with
    | Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
        Error Search_directory_unavailable
    | (Unix.Unix_error _ | Sys_error _ | Invalid_argument _) as ex ->
        Error (Search_failed (Printexc.to_string ex))

(* --- The file finder and the search in a Keeper's sandbox (#57136) --- *)

(* Why a sandbox catalog or search answered nothing. The host routes' own
   error types are not widened: what differs is where the reading failed. *)
type sandbox_read_failure =
  | Sandbox_invalid_path
  | Sandbox_directory_unavailable
  | Sandbox_repository_unavailable
  | Sandbox_no_git
  | Sandbox_keeper_unavailable
  | Sandbox_file_missing
  | Sandbox_history_missing
      (** The checkout lacks earlier contents of the file that the view reads. *)
  | Sandbox_git_failed of string
  | Sandbox_not_running of string
  | Sandbox_unreadable of string

let sandbox_read_failure_to_string = function
  | Sandbox_invalid_path -> "the path is not one the routes take"
  | Sandbox_directory_unavailable -> "the directory is unavailable"
  | Sandbox_repository_unavailable -> "no Git repository holds the directory"
  | Sandbox_no_git -> "the sandbox has no git"
  | Sandbox_keeper_unavailable -> "the Keeper is unavailable"
  | Sandbox_file_missing -> "the file is missing"
  | Sandbox_history_missing -> "the checkout lacks some of the history"
  | Sandbox_git_failed detail | Sandbox_not_running detail | Sandbox_unreadable detail -> detail

(* The catalog's byte bound: a hundred thousand files of a long path each.
   A list cut short would read as a complete one, so reaching it fails. *)
let sandbox_catalog_max_bytes = 16 * 1024 * 1024

(* Git grep's rows per scope; past this the search fails, as the host's
   does when its capture limit drops rows. *)
let sandbox_search_max_bytes = 8 * 1024 * 1024

let sandbox_failure_of_error = function
  | Keeper_sandbox_tree_read.Refused refusal ->
    let module S = Keeper_sandbox_tree_search in
    (match refusal with
     | S.Directory_missing | S.Not_a_directory -> Sandbox_directory_unavailable
     | S.No_repository -> Sandbox_repository_unavailable
     | S.Outside_root -> Sandbox_invalid_path
     | S.Git_missing -> Sandbox_no_git
     | S.File_missing -> Sandbox_file_missing
     | S.Git_failed -> Sandbox_git_failed (S.refusal_to_string S.Git_failed)
     | ( S.Enter_failed | S.Unresolved | S.Root_moved | S.Repository_unreadable
       | S.Check_failed ) as refusal ->
       Sandbox_unreadable (S.refusal_to_string refusal))
  | Keeper_sandbox_tree_read.Not_running detail -> Sandbox_not_running detail
  | Keeper_sandbox_tree_read.Unreadable detail -> Sandbox_unreadable detail

(* A path Git named in the checkout at [checkout], as the base-relative path
   the routes take, or [None] for a spelling they refuse: one read as another
   path, or one with a confidential component. The file may be gone. *)
let sandbox_spelled ~base ~checkout path =
  let rel = String.concat "/" (checkout @ String.split_on_char '/' path) in
  match lexical_workspace_path base rel with
  | Ok lexical when String.equal lexical (Filename.concat base rel) -> Some rel
  | Ok _ | Error _ -> None

(* A file Git named in a sandbox checkout, as the base-relative path the file
   route takes, or [None] where the host would refuse it: a spelling the file
   reader reads as another file, a confidential component in the name or in
   the place it resolves to, a place outside the tree, or a file past
   [max_bytes].

   The name is checked by its spelling alone. The file is not on this host,
   so where the host would resolve that name answers nothing, and asking
   costs a realpath on a system thread for the file and each missing parent:
   about 70,000 of them for a checkout of 12,724 files. Where the file
   actually is comes from the sandbox, as [file.physical]. *)
let sandbox_vetted ?max_bytes ~base ~checkout (file : Keeper_sandbox_tree_search.regular_file) =
  match sandbox_spelled ~base ~checkout file.path with
  | None -> None
  | Some rel ->
    (match file.physical, max_bytes with
     | Some physical, Some limit when sandbox_place_shown physical && file.size <= limit -> Some rel
     | Some physical, None when sandbox_place_shown physical -> Some rel
     | (Some _ | None), (Some _ | None) -> None)

let sandbox_keeper_read ~state ~name f =
  match sandbox_keeper ~state name with
  | None -> Error Sandbox_keeper_unavailable
  | Some (config, meta) ->
    with_answering_guest ~timeout_sec:(sandbox_read_timeout_sec ()) ~config ~meta
      ~unreadable:(fun detail -> Error (Sandbox_unreadable detail))
      (fun () -> f ~config ~meta)

(* The finder's answer from what the sandbox listed: every file vetted. *)
let sandbox_catalog_answer ~base (catalog : Keeper_sandbox_tree_search.catalog) =
  if not (sandbox_place_shown catalog.checkout) then Error Sandbox_invalid_path
  else
    Ok
      { catalog_root = String.concat "/" catalog.checkout
      ; catalog_paths =
          List.filter_map (sandbox_vetted ~base ~checkout:catalog.checkout) catalog.files
          |> List.sort_uniq String.compare
      }

let sandbox_file_catalog ~state ~name ~base ~path =
  match resolve_workspace_file base path with
  | Error _ -> Error Sandbox_invalid_path
  | Ok directory ->
    sandbox_keeper_read ~state ~name (fun ~config ~meta ->
      match
        Keeper_sandbox_tree_search.files ~config ~meta ~host_path:directory.lexical_path
          ~max_bytes:sandbox_catalog_max_bytes ~timeout_sec:(sandbox_read_timeout_sec ()) ()
      with
      | Error error -> Error (sandbox_failure_of_error error)
      | Ok catalog -> sandbox_catalog_answer ~base catalog)

(* The search's answer from what the sandbox found: a row is kept only where
   its file was checked and vets. *)
let sandbox_search_answer ~base (found : Keeper_sandbox_tree_search.found) =
  if not (sandbox_place_shown found.checkout) then Error Sandbox_invalid_path
  else
    let by_path = Hashtbl.create 64 in
    List.iter
      (fun (file : Keeper_sandbox_tree_search.regular_file) -> Hashtbl.replace by_path file.path file)
      found.files;
    let readable =
      List.filter_map
        (fun (row : Repo_git.grep_match) ->
          match Hashtbl.find_opt by_path row.gm_path with
          | None -> None
          | Some file ->
            Option.map
              (fun relative ->
                { sm_path = relative
                ; sm_line = row.gm_line
                ; sm_text = utf8_lossy_prefix ~max_bytes:search_line_max_bytes row.gm_text
                })
              (sandbox_vetted ~max_bytes:(workspace_file_read_max_bytes ()) ~base
                 ~checkout:found.checkout file))
        found.result.gr_matches
    in
    Ok
      { search_root = String.concat "/" found.checkout
      ; search_matches = List.take search_result_matches readable
      ; search_truncated =
          found.result.gr_truncated || List.length readable > search_result_matches
      }

let sandbox_search ~state ~name ~base ~path ~query ~ignore_case =
  match resolve_workspace_file base path with
  | Error _ -> Error Sandbox_invalid_path
  | Ok directory ->
    sandbox_keeper_read ~state ~name (fun ~config ~meta ->
      match
        Keeper_sandbox_tree_search.search ~config ~meta ~host_path:directory.lexical_path
          ~pattern:query ~ignore_case ~max_matches:search_scan_matches
          ~max_bytes:sandbox_search_max_bytes ~timeout_sec:(sandbox_read_timeout_sec ()) ()
      with
      | Error error -> Error (sandbox_failure_of_error error)
      | Ok found -> sandbox_search_answer ~base found)

(* --- Git views of a Keeper's sandbox checkout (#57136) --- *)

(* Bounds on Git's output for one view. Reaching one fails the view: a cut
   list, log or diff would read as a complete one. *)
let sandbox_git_list_max_bytes = 4 * 1024 * 1024
let sandbox_git_log_max_bytes = 1024 * 1024
let sandbox_git_text_max_bytes = 32 * 1024 * 1024

(* Git's lines as the host runner gives them: empty lines dropped. *)
let git_output_lines output =
  String.split_on_char '\n' output |> List.filter (fun line -> line <> "")

(* A Git view asked in the sandbox checkout owning [host_dir]. The directory
   is where a link on the way led; one naming a secret is refused as the
   host refuses the spelling. *)
let sandbox_git ~state ~name ~host_dir ~pathspec ~max_bytes args =
  sandbox_keeper_read ~state ~name (fun ~config ~meta ->
    match
      Keeper_sandbox_tree_search.git ~config ~meta ~host_path:host_dir ~pathspec ~max_bytes
        ~timeout_sec:(sandbox_read_timeout_sec ()) args
    with
    | Error error -> Error (sandbox_failure_of_error error)
    | Ok (answer : Keeper_sandbox_tree_search.git_answer) ->
      if sandbox_place_shown answer.git_directory then Ok answer else Error Sandbox_invalid_path)

let sandbox_directory ~base path =
  match resolve_workspace_file base path with
  | Error _ -> Error Sandbox_invalid_path
  | Ok directory -> Ok directory.lexical_path

(* A file a view is about: its directory and its name. The root itself
   names no file. *)
let sandbox_file ~base path =
  match resolve_workspace_file base path with
  | Error _ -> Error Sandbox_invalid_path
  | Ok file when String.equal file.lexical_path base -> Error Sandbox_invalid_path
  | Ok file -> Ok (Filename.dirname file.lexical_path, Filename.basename file.lexical_path)

(* The file's path below the checkout, as Git names it: the directory's
   physical components past the checkout's, then the name. *)
let sandbox_git_rel (answer : Keeper_sandbox_tree_search.git_answer) file_name =
  let below = List.filteri (fun index _ -> index >= List.length answer.git_checkout) answer.git_directory in
  String.concat "/" (below @ [ file_name ])

let sandbox_branches ~state ~name ~base ~path =
  let open Result.Syntax in
  let* host_dir = sandbox_directory ~base path in
  let* answer =
    sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
      ~max_bytes:sandbox_git_list_max_bytes Repo_git.branches_for_each_ref_args
  in
  match Repo_git.branch_list_of_for_each_ref ~max_entries:branches_max_entries answer.git_output with
  | Ok branches_list -> Ok { branches_root = String.concat "/" answer.git_checkout; branches_list }
  | Error detail -> Error (Sandbox_unreadable detail)

let sandbox_worktrees ~state ~name ~base ~path =
  let open Result.Syntax in
  let* host_dir = sandbox_directory ~base path in
  let* answer =
    sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
      ~max_bytes:sandbox_git_list_max_bytes Repo_git.worktree_list_args
  in
  match Repo_git.worktree_list_of_porcelain ~max_entries:worktrees_max_entries answer.git_output with
  | Ok worktrees_list -> Ok { worktrees_root = String.concat "/" answer.git_checkout; worktrees_list }
  | Error detail -> Error (Sandbox_unreadable detail)

(* A view of one file: Git's lines and the file's path below the checkout.
   [ask] runs Git in a directory.

   A file that need not exist may have gone with its folder, and Git is asked
   from the nearest folder above it that is there. That folder can belong to
   another checkout, when the one that held the file is gone too. Git then
   knows nothing of the file, and the answer is the missing folder. *)
let file_view_with ~ask ~base ~path ~must_exist =
  let open Result.Syntax in
  let rec view ~climbed ~host_dir ~file_name =
    match ask ~host_dir ~pathspec:(Keeper_sandbox_tree_search.File { name = file_name; must_exist }) with
    | Ok (answer : Keeper_sandbox_tree_search.git_answer) ->
      if climbed && String.equal answer.git_output "" then Error Sandbox_directory_unavailable
      else Ok (git_output_lines answer.git_output, sandbox_git_rel answer file_name)
    | Error Sandbox_directory_unavailable
      when (not must_exist) && path_within ~base (Filename.dirname host_dir) ->
      view ~climbed:true ~host_dir:(Filename.dirname host_dir)
        ~file_name:(Filename.concat (Filename.basename host_dir) file_name)
    | Error
        (( Sandbox_invalid_path | Sandbox_directory_unavailable | Sandbox_repository_unavailable
         | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
         | Sandbox_history_missing | Sandbox_git_failed _ | Sandbox_not_running _
         | Sandbox_unreadable _ ) as failure) ->
      Error failure
  in
  let* host_dir, file_name = sandbox_file ~base path in
  view ~climbed:false ~host_dir ~file_name

let sandbox_file_view ~state ~name ~base ~path ~must_exist ~max_bytes args =
  file_view_with ~base ~path ~must_exist
    ~ask:(fun ~host_dir ~pathspec -> sandbox_git ~state ~name ~host_dir ~pathspec ~max_bytes args)

(* Whether [git rev-list --missing=print] named an object the checkout does
   not hold: its lines for those start with [?], the others with a name. *)
let history_missing lines = List.exists (fun line -> String.starts_with ~prefix:"?" line) lines

(* A view of one file that first lists the earlier contents it reads
   ([history]), and does not run when the checkout lacks any of them. *)
let sandbox_file_view_with_history ~state ~name ~base ~path ~must_exist ~max_bytes ~history args =
  let open Result.Syntax in
  let* held, _ =
    sandbox_file_view ~state ~name ~base ~path ~must_exist ~max_bytes:sandbox_git_list_max_bytes
      history
  in
  if history_missing held then Error Sandbox_history_missing
  else sandbox_file_view ~state ~name ~base ~path ~must_exist ~max_bytes args

(* --- Where a Keeper works, and what it changed there --- *)

(* Git asked about the checkout that holds the folder [path], as a whole. *)
let sandbox_folder_git ~state ~name ~base ~path args =
  let open Result.Syntax in
  let* host_dir = sandbox_directory ~base path in
  sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
    ~max_bytes:sandbox_git_list_max_bytes args

type work_folder_head =
  | Folder_on_branch of string
  | Folder_detached
  | Folder_unread  (** Its files may still read; Git did not list it. *)

(* A folder with files of its own checked out: a clone, or a worktree of one. *)
type work_folder = {
  folder_path : string;  (** Relative to the Keeper's root, which is [""]. *)
  folder_head : work_folder_head;
}

type work_folders = {
  folders : work_folder list;
  folders_complete : bool;  (** [false] where there can be more of them. *)
}

let folder_head_of_state = function
  | Repo_git.Worktree_branch branch -> Some (Folder_on_branch branch)
  | Repo_git.Worktree_detached -> Some Folder_detached
  | Repo_git.Worktree_bare -> None

(* The worktrees of the clone at [folder_path], itself included. [ask] runs Git
   there. The scan for clones does not look inside one, where a worktree often
   is, so Git names them. One outside the Keeper's tree cannot be opened from
   it and is left out, as is one whose folder is gone. *)
let worktree_folders ~ask ~folder_path =
  let folder root (worktree : Repo_git.located_worktree) =
    match
      ( folder_head_of_state worktree.lw_entry.wt_state
      , Keeper_sandbox_tree_read.components_under ~root worktree.lw_path )
    with
    | Some folder_head, Some place
      when (not worktree.lw_entry.wt_prunable) && sandbox_place_shown place ->
      Some { folder_path = String.concat "/" place; folder_head }
    | (Some _ | None), (Some _ | None) -> None
  in
  let unlisted = { folder_path; folder_head = Folder_unread } in
  match ask Repo_git.worktree_list_args with
  | Error (_ : sandbox_read_failure) -> { folders = [ unlisted ]; folders_complete = false }
  | Ok (answer : Keeper_sandbox_tree_search.git_answer) ->
    (match
       Repo_git.located_worktrees_of_porcelain ~max_entries:worktrees_max_entries answer.git_output
     with
     | Error _ -> { folders = [ unlisted ]; folders_complete = false }
     | Ok listed ->
       let folders = List.filter_map (folder answer.git_root) listed.ll_worktrees in
       let itself found = String.equal found.folder_path folder_path in
       { folders = (if List.exists itself folders then folders else unlisted :: folders)
       ; folders_complete = not listed.ll_truncated
       })

(* A worktree outside its clone is found by the scan and by Git. *)
let distinct_folders folders =
  let seen = Hashtbl.create 32 in
  List.filter
    (fun { folder_path; folder_head = _ } ->
      let first = not (Hashtbl.mem seen folder_path) in
      if first then Hashtbl.add seen folder_path ();
      first)
    folders

type dated_folders = {
  dated : (work_folder * int option) list;
      (** With the second each was last worked in, the latest first. The ones
          whose time is not known are last. *)
  dated_complete : bool;
}

(* The folders are the answer, and the times only order them: without the
   times they stay as they were found. *)
let latest_first ~last_worked { folders; folders_complete } =
  let times =
    match last_worked (List.map (fun folder -> folder.folder_path) folders) with
    | Ok times -> times
    | Error (failure : sandbox_read_failure) ->
      Log.Server.warn "when a Keeper last worked in its folders was not read: %s"
        (sanitize_log_value ~max_bytes:read_failure_log_max_bytes
           (sandbox_read_failure_to_string failure));
      Set_util.StringMap.empty
  in
  { dated =
      List.map (fun folder -> folder, Set_util.StringMap.find_opt folder.folder_path times) folders
      |> List.stable_sort (fun (_, one) (_, other) -> Option.compare Int.compare other one)
  ; dated_complete = folders_complete
  }

(* How many repositories Git lists the worktrees of at a time. *)
let work_folder_reads = 4

module Repository_map = Map.Make (Int)

(* Whether a failure is of the checkout that was asked, so that another one of
   its repository can answer: it went after the scan, or its own settings are
   broken. The other failures would meet the next one too. *)
let another_checkout_can_answer = function
  | Sandbox_directory_unavailable | Sandbox_repository_unavailable | Sandbox_git_failed _ -> true
  | Sandbox_invalid_path | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
  | Sandbox_history_missing | Sandbox_not_running _ | Sandbox_unreadable _ -> false

(* The work folders of the checkouts a scan found, each with the repository it
   belongs to and, for a clone without worktrees, what it has checked out. That
   clone is the whole answer. Git is asked about the others: a Keeper of 200
   folders had 61 repositories, 58 of them such clones, and a question to each
   took the list from 1.9 s to 3.1 s on a busy host (2027-01-01).

   Git lists the same folders from every checkout of a repository, so it is
   asked in one of them, and in one more where that one cannot answer.

   Git goes on listing a removed worktree until it is pruned, and takes
   whatever checkout stands there next for it. The scan says whose that one
   is, and only its own repository speaks for it. *)
let folders_of_checkouts ~ask checkouts =
  let repository_at =
    List.fold_left
      (fun at (folder_path, repository, _) -> Set_util.StringMap.add folder_path repository at)
      Set_util.StringMap.empty checkouts
  in
  let alone, to_ask =
    List.partition_map
      (fun (folder_path, repository, lone_state) ->
        match Option.bind lone_state folder_head_of_state with
        | Some folder_head -> Either.Left { folder_path; folder_head }
        | None -> Either.Right (folder_path, repository))
      checkouts
  in
  let repositories =
    List.fold_left
      (fun repositories (folder_path, repository) ->
        Repository_map.update repository
          (function
            | None -> Some (folder_path, [])
            | Some (asked, others) -> Some (asked, folder_path :: others))
          repositories)
      Repository_map.empty to_ask
    |> Repository_map.bindings
  in
  let read (repository, (asked, others)) =
    let others = List.rev others in
    let ask args =
      match ask ~folder_path:asked args, others with
      | Error failure, other :: _ when another_checkout_can_answer failure ->
        ask ~folder_path:other args
      | ((Ok _ | Error _) as answer), ([] | _ :: _) -> answer
    in
    let answer = worktree_folders ~folder_path:asked ~ask in
    let folders =
      List.filter
        (fun { folder_path; folder_head = _ } ->
          match Set_util.StringMap.find_opt folder_path repository_at with
          | Some owner -> Int.equal owner repository
          | None -> true)
        answer.folders
    in
    let listed folder_path =
      List.exists (fun folder -> String.equal folder.folder_path folder_path) folders
    in
    let unlisted =
      others
      |> List.filter (fun folder_path -> not (listed folder_path))
      |> List.map (fun folder_path -> { folder_path; folder_head = Folder_unread })
    in
    { answer with folders = folders @ unlisted }
  in
  let answers = Eio.Fiber.List.map ~max_fibers:work_folder_reads read repositories in
  { folders = distinct_folders (alone @ List.concat_map (fun answer -> answer.folders) answers)
  ; folders_complete = List.for_all (fun answer -> answer.folders_complete) answers
  }

let sandbox_work_folders ~state ~name ~base =
  let open Result.Syntax in
  let* (layout : Keeper_sandbox_remote_checkouts.layout) =
    sandbox_keeper_read ~state ~name (fun ~config ~meta ->
      Keeper_sandbox_remote_checkouts.discover_layout ~timeout_sec:(sandbox_read_timeout_sec ())
        ~config ~meta ()
      |> Result.map_error (fun error ->
        let detail = Keeper_playground_checkouts.scan_error_to_string error in
        match error with
        | Keeper_playground_checkouts.Root_missing _ -> Sandbox_not_running detail
        | Keeper_playground_checkouts.(
            Root_not_directory _ | Root_unreadable _ | Root_probe_unreachable _) ->
          Sandbox_unreadable detail))
  in
  let listed =
    layout.found
    |> List.map
         (fun ({ place; repository; lone_state } : Keeper_sandbox_remote_checkouts.found_checkout) ->
           let path = if String.equal place.relative_path "." then "" else place.relative_path in
           path, repository, lone_state)
    |> List.filter (fun (path, _, _) -> sandbox_place_shown (String.split_on_char '/' path))
    |> folders_of_checkouts ~ask:(fun ~folder_path ->
      sandbox_folder_git ~state ~name ~base ~path:folder_path)
  in
  let found =
    { listed with folders_complete = Option.is_none layout.limit && listed.folders_complete }
  in
  Ok
    (latest_first found ~last_worked:(fun checkouts ->
       sandbox_keeper_read ~state ~name (fun ~config ~meta ->
         Keeper_sandbox_tree_search.last_worked ~config ~meta ~host_root:base
           ~timeout_sec:(sandbox_read_timeout_sec ()) checkouts
         |> Result.map_error sandbox_failure_of_error)))

let work_folder_json ({ folder_path; folder_head }, worked_at) =
  let state, branch =
    match folder_head with
    | Folder_on_branch branch -> "branch", `String branch
    | Folder_detached -> "detached", `Null
    | Folder_unread -> "unread", `Null
  in
  `Assoc
    [ "path", `String folder_path
    ; "state", `String state
    ; "branch", branch
    ; "worked_at_ms", Option.fold ~none:`Null ~some:(fun seconds -> `Int (seconds * 1000)) worked_at
    ]

let work_folders_json { dated; dated_complete } =
  `Assoc [ "folders", `List (List.map work_folder_json dated); "complete", `Bool dated_complete ]

type 'change listed_changes = {
  listed : 'change Repo_changes.changed_path list;  (** Paths relative to the Keeper's root. *)
  listed_total : int;  (** With the ones past the list's end. *)
  listed_withheld : int;  (** Names the routes refuse, in neither of the two. *)
}

type committed_changes =
  | Committed_since_unknown
  | Committed_with_nothing_shared of { default_branch : string }
  | Committed_with_fork_not_fetched of { default_branch : string }
      (** The checkout is shallow, and what it holds does not prove where the
          two parted. *)
  | Committed_since of {
      default_branch : string;
      fork : string;
      changes : Repo_changes.change listed_changes;
    }

type work_changes = {
  changes_root : string;
  uncommitted : Repo_changes.uncommitted listed_changes;
  committed : committed_changes;
}

(* The files one list names. The rest are counted. *)
let changed_files_max = 1000

(* A name that is not UTF-8 is counted and not listed: JSON would change it,
   and the name asked for would then be of no file. *)
let listed_changes ~base ~checkout rows =
  let shown =
    List.filter_map
      (fun (row : _ Repo_changes.changed_path) ->
        if String.is_valid_utf_8 row.path then
          Option.map
            (fun path -> { row with Repo_changes.path })
            (sandbox_spelled ~base ~checkout row.path)
        else None)
      rows
  in
  { listed = List.take changed_files_max shown
  ; listed_total = List.length shown
  ; listed_withheld = List.length rows - List.length shown
  }

(* What the checkout [ask] runs Git in holds and the default branch does not.
   The two halves are read at once: [git status] is the slow one.

   A checkout made by [git init] and a fetch of single branches does not record
   which branch is the default one. [default_branch_at] then says it for the
   address of its origin.

   A shallow checkout answers only where the history it holds proves the
   fork. A commit that merely looks like it would list files other people
   changed as this checkout's. *)
let work_changes ~ask ~default_branch_at ~base =
  let open Result.Syntax in
  let read args reader =
    let* (answer : Keeper_sandbox_tree_search.git_answer) = ask args in
    match reader answer.git_output with
    | Ok value -> Ok (answer.git_checkout, value)
    | Error detail -> Error (Sandbox_unreadable detail)
  in
  let read_uncommitted () = read Repo_changes.uncommitted_args Repo_changes.uncommitted_of_output in
  let read_fork default_branch =
    read (Repo_changes.fork_args default_branch) Repo_changes.fork_of_output
    |> Result.map snd
  in
  let read_committed () =
    let* recorded = read_fork Repo_changes.Recorded in
    let* fork =
      match recorded with
      | Repo_changes.No_shared_commit _ | Repo_changes.Fork_not_fetched _
      | Repo_changes.Forked_at _ -> Ok recorded
      | Repo_changes.Fork_unknown ->
        let* (origin : Keeper_sandbox_tree_search.git_answer) =
          ask Keeper_write_attribution.endpoint_origin_args
        in
        (match default_branch_at (String.trim origin.git_output) with
         | None -> Ok recorded
         | Some branch -> read_fork (Repo_changes.Named branch))
    in
    match fork with
    | Repo_changes.Fork_unknown -> Ok Committed_since_unknown
    | Repo_changes.No_shared_commit { default_branch } ->
      Ok (Committed_with_nothing_shared { default_branch })
    | Repo_changes.Fork_not_fetched { default_branch } ->
      Ok (Committed_with_fork_not_fetched { default_branch })
    | Repo_changes.Forked_at { default_branch; default_branch_commit; fork; head; shallow } ->
      let* history_cut =
        if shallow then
          read (Repo_changes.history_cut_args ~default_branch_commit ~head) (fun output ->
            Ok (Repo_changes.history_cut_of_output output))
          |> Result.map snd
        else Ok false
      in
      if history_cut then Ok (Committed_with_fork_not_fetched { default_branch })
      else
        let* checkout, rows =
          read (Repo_changes.committed_args ~fork ~head) Repo_changes.committed_of_output
        in
        Ok (Committed_since { default_branch; fork; changes = listed_changes ~base ~checkout rows })
  in
  let uncommitted, committed = Eio.Fiber.pair read_uncommitted read_committed in
  let* checkout, rows = uncommitted in
  let* committed in
  Ok
    { changes_root = String.concat "/" checkout
    ; uncommitted = listed_changes ~base ~checkout rows
    ; committed
    }

let registered_default_branch ~state origin =
  match Repo_store.load_all ~base_path:(base_path_of_state state) with
  | Ok catalog -> Repo_store.default_branch_at catalog origin
  | Error reason ->
    Log.Server.warn "the default branch of a checkout was not looked up: %s" reason;
    None

let sandbox_work_changes ~state ~name ~base ~path =
  work_changes ~base
    ~default_branch_at:(registered_default_branch ~state)
    ~ask:(sandbox_folder_git ~state ~name ~base ~path)

let change_name = function
  | Repo_changes.Added -> "added"
  | Repo_changes.Modified -> "modified"
  | Repo_changes.Deleted -> "deleted"
  | Repo_changes.Type_changed -> "type_changed"

let uncommitted_name = function
  | Repo_changes.Tracked change -> change_name change
  | Repo_changes.New_file -> "new"
  | Repo_changes.Unmerged -> "unmerged"
  | Repo_changes.Nested_repository -> "repository"

let listed_changes_json name { listed; listed_total; listed_withheld } =
  `Assoc
    [ ( "files"
      , `List
          (List.map
             (fun (row : _ Repo_changes.changed_path) ->
               `Assoc [ "path", `String row.path; "change", `String (name row.change) ])
             listed) )
    ; "total", `Int listed_total
    ; "withheld", `Int listed_withheld
    ]

let committed_changes_json = function
  | Committed_since_unknown -> `Assoc [ "kind", `String "since_unknown" ]
  | Committed_with_nothing_shared { default_branch } ->
    `Assoc [ "kind", `String "nothing_shared"; "default_branch", `String default_branch ]
  | Committed_with_fork_not_fetched { default_branch } ->
    `Assoc [ "kind", `String "fork_not_fetched"; "default_branch", `String default_branch ]
  | Committed_since { default_branch; fork; changes } ->
    `Assoc
      [ "kind", `String "since_fork"
      ; "default_branch", `String default_branch
      ; "fork", `String fork
      ; "changes", listed_changes_json change_name changes
      ]

let work_changes_json { changes_root; uncommitted; committed } =
  `Assoc
    [ "root", `String changes_root
    ; "uncommitted", listed_changes_json uncommitted_name uncommitted
    ; "committed", committed_changes_json committed
    ]

let respond_sandbox_failure ~site ~path ~repository_message request reqd = function
  | Sandbox_invalid_path -> json_response ~status:`Bad_request request reqd (json_error "Invalid path")
  | Sandbox_directory_unavailable ->
    json_response ~status:`Not_found request reqd (json_error "The selected directory is unavailable")
  | Sandbox_repository_unavailable ->
    json_response ~status:`Not_found request reqd (json_error repository_message)
  | Sandbox_no_git ->
    json_response ~status:`Service_unavailable request reqd
      (Server_refusal.json
         ~code:Server_refusal.Code.(Workspace Workspace_sandbox_without_git)
         ~fields:[ "ok", `Bool false ]
         "The Keeper's sandbox has no git to read its checkout with")
  | Sandbox_keeper_unavailable ->
    json_response ~status:`Not_found request reqd (json_error "The selected workspace is unavailable")
  | Sandbox_file_missing -> json_response ~status:`Not_found request reqd (json_error "File not found")
  | Sandbox_history_missing ->
    json_response ~status:`Conflict request reqd
      (Server_refusal.json
         ~code:Server_refusal.Code.(Workspace Workspace_history_not_in_checkout)
         ~fields:[ "ok", `Bool false ]
         "The Keeper's checkout was cloned without some of this file's earlier contents, \
          and they are not downloaded to show this view.")
  | Sandbox_git_failed detail ->
    respond_sandbox_refusal ~site ~path ~code:Server_refusal.Code.Workspace_git_failed
      ~sentence:"Git could not read the Keeper's checkout" request reqd detail
  | Sandbox_not_running detail -> respond_sandbox_not_running ~site ~path request reqd detail
  | Sandbox_unreadable detail -> respond_sandbox_unreadable ~site ~path request reqd detail

module For_testing_sandbox_git = struct
  let sandbox_vetted = sandbox_vetted
  let sandbox_git_rel = sandbox_git_rel
  let git_output_lines = git_output_lines
  let blame_history_args = sandbox_blame_history_args

  let diff_history_args ~base_ref ~commit =
    Result.map sandbox_diff_history_args (git_diff_target_of_params ~base_ref ~commit)

  let history_missing = history_missing

  let catalog_answer ~base catalog =
    Result.map_error (fun _ -> "refused") (sandbox_catalog_answer ~base catalog)

  let search_answer ~base found =
    Result.map_error (fun _ -> "refused") (sandbox_search_answer ~base found)

  type 'a answered = ('a, Keeper_sandbox_tree_search.refusal Keeper_sandbox_tree_read.error) result

  let asked answer = Result.map_error sandbox_failure_of_error answer

  let work_folders ~ask ~last_worked ~checkouts =
    folders_of_checkouts checkouts ~ask:(fun ~folder_path args -> asked (ask ~folder_path args))
    |> latest_first ~last_worked:(fun checkouts -> asked (last_worked checkouts))
    |> work_folders_json

  let work_changes ~ask ~default_branch_at ~base =
    work_changes ~base ~default_branch_at ~ask:(fun args -> asked (ask args))
    |> Result.map work_changes_json
    |> Result.map_error (fun _ -> "refused")

  let file_view ~ask ~base ~path ~must_exist =
    file_view_with ~base ~path ~must_exist ~ask:(fun ~host_dir ~pathspec ->
      asked (ask ~host_dir ~pathspec))
    |> Result.map_error (fun _ -> "refused")
end

module For_testing = struct
  let sanitize_log_value = sanitize_log_value
  let observe_workspace_route_failure = observe_workspace_route_failure
  type safe_workspace_file = workspace_file
  let resolve_workspace_file = resolve_workspace_file
  let repository_owning = repository_owning
  let workspace_file_catalog = workspace_file_catalog
  let workspace_branches = workspace_branches
  let workspace_branches_json = workspace_branches_json
  let workspace_worktrees = workspace_worktrees
  let workspace_worktrees_json = workspace_worktrees_json
  let workspace_search = workspace_search
  let load_workspace_file_content = load_workspace_file_content
  let workspace_file_revision = workspace_file_revision
  let save_workspace_file = save_workspace_file
  let save_workspace_file_before_publication = save_workspace_file_before_publication
end

(* --- Log parsing --- *)

module For_testing_sandbox = struct
  let nodes_of_listing = nodes_of_listing
  let sandbox_place_shown = sandbox_place_shown
end

type host_file_snapshot =
  { dev : int
  ; ino : int
  ; mtime : float
  ; ctime : float
  ; size : int
  ; content : string
  ; revision : string
  }

let same_host_file_snapshot a b =
  Int.equal a.dev b.dev
  && Int.equal a.ino b.ino
  && Float.equal a.mtime b.mtime
  && Float.equal a.ctime b.ctime
  && Int.equal a.size b.size
  && String.equal a.content b.content
  && String.equal a.revision b.revision

let load_host_file_snapshot ~base file =
  let max_bytes = workspace_file_read_max_bytes () in
  run_blocking_file_io (fun () ->
    try
      let before_open = Unix.lstat file.resolved_path in
      match before_open.Unix.st_kind with
      | Unix.S_REG ->
        let fd =
          Unix.openfile file.resolved_path
            [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0
        in
        Fun.protect
          ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
          (fun () ->
            let after_open = Unix.fstat fd in
            if
              (not (same_file_identity before_open after_open))
              || after_open.Unix.st_kind <> Unix.S_REG
              || after_open.Unix.st_size > max_bytes
            then None
            else
              let content = read_fd_to_string fd after_open.Unix.st_size in
              let after_read = Unix.fstat fd in
              if
                String.length content <> after_open.Unix.st_size
                || (not (same_file_identity after_open after_read))
                || after_read.Unix.st_size <> after_open.Unix.st_size
                || (not (Float.equal after_read.Unix.st_mtime after_open.Unix.st_mtime))
                || not (Float.equal after_read.Unix.st_ctime after_open.Unix.st_ctime)
              then None
              else
                let revision =
                  Agent_core_sha256.to_hex (workspace_file_revision ~base file content)
                in
                Some
                  { dev = after_open.Unix.st_dev
                  ; ino = after_open.Unix.st_ino
                  ; mtime = after_open.Unix.st_mtime
                  ; ctime = after_open.Unix.st_ctime
                  ; size = after_open.Unix.st_size
                  ; content
                  ; revision
                  })
      | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK | Unix.S_LNK ->
        None
    with
    | Unix.Unix_error _ | Sys_error _ -> None)

(* Read an immutable [<ref>:<rel>] Git blob on the host, distinguishing a
   missing path ([Base_absent]) from an oversize/non-blob/unreadable entry
   ([Base_unreadable]). *)
let host_base_blob ~repo_root ~rel ~ref_name =
  let obj = ref_name ^ ":" ^ rel in
  let max_bytes = workspace_file_read_max_bytes () in
  match git_read ~cwd:repo_root [ "cat-file"; "-t"; obj ] with
  | Ok [ kind ] when String.equal (String.trim kind) "blob" ->
    (match git_read ~cwd:repo_root [ "cat-file"; "-s"; obj ] with
     | Ok [ raw_size ] ->
       (match int_of_string_opt (String.trim raw_size) with
        | Some size when size >= 0 && size <= max_bytes ->
          (match Repo_git.run_git_read_only_raw ~cwd:repo_root [ "cat-file"; "blob"; obj ] with
           | Ok content when String.length content <= max_bytes ->
             Keeper_sandbox_tree_search.Base_blob content
           | Ok _ | Error (Repo_git.Git_failed _ | Repo_git.Output_too_large _) ->
             Keeper_sandbox_tree_search.Base_unreadable)
        | Some _ | None -> Keeper_sandbox_tree_search.Base_unreadable)
     | Ok ([] | _ :: _ :: _)
     | Error (Repo_git.Read_failed _ | Repo_git.Read_timed_out _ | Repo_git.Read_too_large _) ->
       Keeper_sandbox_tree_search.Base_unreadable)
  | Ok _ -> Keeper_sandbox_tree_search.Base_unreadable
  | Error (Repo_git.Read_failed _) -> Keeper_sandbox_tree_search.Base_absent
  | Error (Repo_git.Read_timed_out _ | Repo_git.Read_too_large _) ->
    Keeper_sandbox_tree_search.Base_unreadable

(* For [commit] diffs, bind [file_revision] to the exact immutable Git blob
   [<commit>:<rel>] rather than the current working tree, omitting it when
   the commit deleted the file, the entry is not a regular blob, or its size
   exceeds the file read ceiling. *)
let host_commit_file_revision ~base ~repo_root ~rel ~safe ~commit =
  match host_base_blob ~repo_root ~rel ~ref_name:(commit_named commit) with
  | Keeper_sandbox_tree_search.Base_blob content ->
    Some (Agent_core_sha256.to_hex (workspace_file_revision ~base safe content))
  | Keeper_sandbox_tree_search.Base_absent | Keeper_sandbox_tree_search.Base_unreadable ->
    None

(* For working-tree diffs ([Uncommitted], [Since_fork]), verify the host file's
   identity, timestamps ([mtime], [ctime]), content hash before AND after
   [git diff], AND mathematical consistency between the returned diff and the
   snapshot bytes; omit [file_revision] if any mutation or ABA race occurred. *)
let host_diff_answer_with
    ~on_after_before_snapshot
    ~on_after_git_diff
    ~base
    ~repo_root
    ~safe
    ~rel
    ~target =
  let refuse ~site detail =
    observe_workspace_route_failure ~site ~path:rel (Failure detail);
    `Bad_request, json_error "git diff failed"
  in
  let before_snapshot =
    match target with
    | Commit_changes _ -> None
    | Uncommitted | Since_fork _ ->
      let snap = load_host_file_snapshot ~base safe in
      on_after_before_snapshot ();
      snap
  in
  match git_read ~cwd:repo_root (git_diff_args target @ [ "--"; rel ]) with
  | Error (Repo_git.Read_timed_out detail) -> git_timed_out ~path:rel detail
  | Error (Repo_git.Read_too_large detail) -> git_printed_too_much ~path:rel detail
  | Error (Repo_git.Read_failed _) -> refuse ~site:"git_run" "git diff failed"
  | Ok diff_lines ->
    on_after_git_diff ();
    (match git_diff_payload_parsed ~path:rel diff_lines with
     | Ok (patch, rows, fields) ->
       let file_revision =
         let wt_revision ~ref_name =
           match before_snapshot with
           | None -> None
           | Some snap_before ->
             (match load_host_file_snapshot ~base safe with
              | Some snap_after when same_host_file_snapshot snap_before snap_after ->
                let base_blob = host_base_blob ~repo_root ~rel ~ref_name in
                if
                  diff_consistent_with_snapshot
                    ~base_blob
                    ~snapshot_content:snap_before.content
                    ~diff_lines
                    ~patch
                    ~rows
                then Some snap_before.revision
                else None
              | Some _ | None -> None)
         in
         match target with
         | Commit_changes commit ->
           host_commit_file_revision ~base ~repo_root ~rel ~safe ~commit
         | Uncommitted -> wt_revision ~ref_name:(commit_named "HEAD")
         | Since_fork base_ref -> wt_revision ~ref_name:(commit_named base_ref)
       in
       let anchor = diff_anchor_of_target ~file_revision target in
       `OK, `Assoc (fields @ [ ("anchor", diff_anchor_to_json anchor) ])
     | Error Git_unified_diff.Not_one_file -> `Bad_request, json_error "Invalid path"
     | Error (Git_unified_diff.Malformed detail) -> refuse ~site:"git_diff_parse" detail)

module For_testing_diff = struct
  let valid_commit_hash = valid_commit_hash

  let git_args_of_params ~base_ref ~commit =
    Result.map git_diff_args (git_diff_target_of_params ~base_ref ~commit)

  let diff_payload_of_params ~base_ref ~commit ~file_revision ~path diff_lines =
    match git_diff_target_of_params ~base_ref ~commit with
    | Error message -> Error message
    | Ok target ->
      let anchor = diff_anchor_of_target ~file_revision target in
      (match git_diff_payload ~anchor ~path diff_lines with
       | Ok payload -> Ok payload
       | Error Git_unified_diff.Not_one_file -> Error "Invalid path"
       | Error (Git_unified_diff.Malformed detail) -> Error detail)

  let host_diff_payload_with_hooks
      ~on_after_before_snapshot
      ~on_after_git_diff
      ~base
      ~path
      ~base_ref
      ~commit =
    match git_diff_target_of_params ~base_ref ~commit with
    | Error message -> Error message
    | Ok target ->
      (match resolve_workspace_file base path with
       | Error (Path_traversal | Confidential_component _ | Symlink_escape) ->
         Error "Invalid path"
       | Ok safe ->
         (match repository_owning ~base ~path:safe.lexical_path with
          | None -> Error "No git repository under this scope owns that path"
          | Some repo_root ->
            let rel = rel_under repo_root safe.lexical_path in
            let status, body =
              host_diff_answer_with
                ~on_after_before_snapshot
                ~on_after_git_diff
                ~base
                ~repo_root
                ~safe
                ~rel
                ~target
            in
            if status = `OK then Ok body else Error (Yojson.Safe.to_string body)))

  let diff_consistent_with_snapshot ~base_blob ~snapshot_content ~path diff_lines =
    let base_blob =
      match base_blob with
      | `Blob s -> Keeper_sandbox_tree_search.Base_blob s
      | `Absent -> Keeper_sandbox_tree_search.Base_absent
      | `Unreadable -> Keeper_sandbox_tree_search.Base_unreadable
    in
    match git_diff_payload_parsed ~path diff_lines with
    | Ok (patch, rows, _fields) ->
      Ok (diff_consistent_with_snapshot ~base_blob ~snapshot_content ~diff_lines ~patch ~rows)
    | Error Git_unified_diff.Not_one_file -> Error "Invalid path"
    | Error (Git_unified_diff.Malformed detail) -> Error detail
end

(* --- Routes --- *)

let handle_workspace_files_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
      json_response ~status:`Not_found request reqd
        (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
      match Uri.get_query_param uri "path" with
      | None ->
          json_response ~status:`Bad_request request reqd
            (json_error "Missing path parameter")
      | Some path ->
          let catalog_json (catalog : workspace_file_catalog) =
            `Assoc
              [ ("root", `String catalog.catalog_root)
              ; ("files", `List (List.map (fun path -> `String path) catalog.catalog_paths))
              ]
          in
          match source with
          | `Sandbox name ->
              (match sandbox_file_catalog ~state ~name ~base ~path with
               | Ok catalog ->
                   json_response_with_source ~status:`OK ~source request reqd (catalog_json catalog)
               | Error failure ->
                   respond_sandbox_failure ~site:"sandbox_files" ~path
                     ~repository_message:"Open a Git repository directory to find files" request reqd
                     failure)
          | (`Project | `Repository _) as source ->
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              workspace_file_catalog ~base ~path)
          in
          match result with
          | Ok catalog ->
              json_response_with_source ~status:`OK ~source request reqd (catalog_json catalog)
          | Error error ->
              let refuse status message =
                json_response ~status request reqd (json_error message)
              in
              (match error with
               | Catalog_invalid_path -> refuse `Bad_request "Invalid path"
               | Catalog_directory_unavailable ->
                   refuse `Not_found "The selected directory is unavailable"
               | Catalog_repository_unavailable ->
                   refuse `Not_found "Open a Git repository directory to find files"
               | Catalog_scan_failed detail ->
                   respond_read_failed ~site:"workspace_files" ~path request reqd detail)

let handle_git_branches_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
      json_response ~status:`Not_found request reqd
        (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
      match Uri.get_query_param uri "path" with
      | None ->
          json_response ~status:`Bad_request request reqd
            (json_error "Missing path parameter")
      | Some path ->
          match source with
          | `Sandbox name ->
              (match sandbox_branches ~state ~name ~base ~path with
               | Ok found ->
                   json_response_with_source ~status:`OK ~source request reqd
                     (workspace_branches_json found)
               | Error failure ->
                   respond_sandbox_failure ~site:"sandbox_branches" ~path
                     ~repository_message:"Open a Git repository directory to list branches" request
                     reqd failure)
          | (`Project | `Repository _) as source ->
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              workspace_branches ~base ~path)
          in
          match result with
          | Ok found ->
              json_response_with_source ~status:`OK ~source request reqd
                (workspace_branches_json found)
          | Error error ->
              let refuse status message =
                json_response ~status request reqd (json_error message)
              in
              (match error with
               | Branches_invalid_path -> refuse `Bad_request "Invalid path"
               | Branches_directory_unavailable ->
                   refuse `Not_found "The selected directory is unavailable"
               | Branches_repository_unavailable ->
                   refuse `Not_found "Open a Git repository directory to list branches"
               | Branches_failed detail ->
                   respond_read_failed ~site:"git_branches" ~path request reqd detail)

let handle_git_worktrees_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
      json_response ~status:`Not_found request reqd
        (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
      match Uri.get_query_param uri "path" with
      | None ->
          json_response ~status:`Bad_request request reqd
            (json_error "Missing path parameter")
      | Some path ->
          match source with
          | `Sandbox name ->
              (match sandbox_worktrees ~state ~name ~base ~path with
               | Ok found ->
                   json_response_with_source ~status:`OK ~source request reqd
                     (workspace_worktrees_json found)
               | Error failure ->
                   respond_sandbox_failure ~site:"sandbox_worktrees" ~path
                     ~repository_message:"Open a Git repository directory to list worktrees" request
                     reqd failure)
          | (`Project | `Repository _) as source ->
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              workspace_worktrees ~base ~path)
          in
          match result with
          | Ok found ->
              json_response_with_source ~status:`OK ~source request reqd
                (workspace_worktrees_json found)
          | Error error ->
              let refuse status message =
                json_response ~status request reqd (json_error message)
              in
              (match error with
               | Worktrees_invalid_path -> refuse `Bad_request "Invalid path"
               | Worktrees_directory_unavailable ->
                   refuse `Not_found "The selected directory is unavailable"
               | Worktrees_repository_unavailable ->
                   refuse `Not_found "Open a Git repository directory to list worktrees"
               | Worktrees_failed detail ->
                   respond_read_failed ~site:"git_worktrees" ~path request reqd detail)

(* The two routes about a Keeper's work. They read a sandbox alone: a project
   or a repository has [/api/v1/git/status]. *)
let handle_sandbox_work ~site ~read ~json
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
      json_response ~status:`Not_found request reqd
        (json_error "The selected workspace is unavailable")
  | `Project | `Repository _ ->
      json_response ~status:`Not_found request reqd
        (json_error "This view needs a Keeper's workspace")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | `Sandbox name ->
      (* No [path] is the Keeper's root. *)
      let path = Option.value ~default:"" (Uri.get_query_param uri "path") in
      (match read ~state ~name ~base ~path with
       | Ok found -> json_response_with_source ~status:`OK ~source request reqd (json found)
       | Error failure ->
           respond_sandbox_failure ~site ~path
             ~repository_message:"No git repository holds that folder" request reqd failure)

let handle_git_checkouts_get =
  handle_sandbox_work ~site:"sandbox_checkouts" ~json:work_folders_json
    ~read:(fun ~state ~name ~base ~path:_ -> sandbox_work_folders ~state ~name ~base)

let handle_git_changes_get =
  handle_sandbox_work ~site:"sandbox_changes" ~json:work_changes_json ~read:sandbox_work_changes

(* This route returns lines of file content. Every
   path in the answer has passed [vetted_regular_file], the same guard the
   file catalog applies before it offers a file to [/api/v1/workspace/file];
   the query is a fixed string bounded by [search_query_is_valid]. *)
let handle_workspace_search_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
      json_response ~status:`Not_found request reqd
        (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
      let ignore_case =
        match Uri.get_query_param uri "ignore_case" with
        | None | Some "0" -> Ok false
        | Some "1" -> Ok true
        | Some _ -> Error "ignore_case must be 0 or 1"
      in
      (match
         Uri.get_query_param uri "path", Uri.get_query_param uri "q", ignore_case
       with
       | None, _, _ ->
           json_response ~status:`Bad_request request reqd
             (json_error "Missing path parameter")
       | _, None, _ ->
           json_response ~status:`Bad_request request reqd
             (json_error "Missing q parameter")
       | _, _, Error message ->
           json_response ~status:`Bad_request request reqd (json_error message)
       | Some path, Some query, Ok ignore_case ->
           let search_json (found : workspace_search) =
             (`Assoc
              [ ("root", `String found.search_root)
              ; ("query", `String query)
              ; ("ignore_case", `Bool ignore_case)
              ; ( "matches"
                , `List
                    (List.map
                       (fun (m : workspace_search_match) ->
                         `Assoc
                           [ ("path", `String m.sm_path)
                           ; ("line", `Int m.sm_line)
                           ; ("text", `String m.sm_text)
                           ])
                       found.search_matches) )
              ; ("truncated", `Bool found.search_truncated)
              ])
           in
           let invalid_query () =
             json_response ~status:`Bad_request request reqd
               (json_error
                  (Printf.sprintf
                     "q must be %d to %d bytes of valid UTF-8 without line breaks or control characters"
                     search_query_min_bytes search_query_max_bytes))
           in
           (match source with
            | `Sandbox _ when not (search_query_is_valid query) -> invalid_query ()
            | `Sandbox name ->
                (match sandbox_search ~state ~name ~base ~path ~query ~ignore_case with
                 | Ok found -> json_response_with_source ~status:`OK ~source request reqd (search_json found)
                 | Error failure ->
                     respond_sandbox_failure ~site:"sandbox_search" ~path
                       ~repository_message:"Open a Git repository directory to search" request reqd failure)
            | (`Project | `Repository _) as source ->
           let result =
             Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               workspace_search ~base ~path ~query ~ignore_case)
           in
           (match result with
            | Ok found ->
                json_response_with_source ~status:`OK ~source request reqd (search_json found)
            | Error error ->
                let refuse status message =
                  json_response ~status request reqd (json_error message)
                in
                (match error with
                 | Search_invalid_query -> invalid_query ()
                 | Search_invalid_path -> refuse `Bad_request "Invalid path"
                 | Search_directory_unavailable ->
                     refuse `Not_found "The selected directory is unavailable"
                 | Search_repository_unavailable ->
                     refuse `Not_found "Open a Git repository directory to search"
                 | Search_failed detail ->
                     respond_read_failed ~site:"workspace_search" ~path request reqd detail))))

let handle_git_status_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  let scope =
    match source with
    | `Project -> Some (`Assoc [ ("kind", `String "project") ])
    | `Repository id ->
        Some
          (`Assoc
             [ ("kind", `String "repository")
             ; ("repository_id", `String id)
             ])
    | `RepositoryMissing _ | `RepositoryUnknown _
    | `Playground _ | `PlaygroundMissing _ | `KeeperUnknown _ | `Sandbox _ ->
        None
  in
  match scope with
  | None ->
      json_response ~status:`Not_found request reqd
        (json_error "Git status needs a project or repository workspace")
  | Some scope ->
      (* Git itself walks above [base]. A status request has no file
         path from which to find an owning nested checkout, so only
         the repository rooted exactly at the requested workspace is
         a truthful answer. *)
      if not (Sys.file_exists (Filename.concat base ".git")) then
        json_response ~status:`Not_found request reqd
          (json_error "No Git repository at this workspace root")
      else
        (match Repo_git.status_snapshot_at ~local_path:base () with
         | Error detail ->
             respond_read_failed ~site:"git_status" ~path:base request reqd detail
         | Ok (changes, branch) ->
             json_response_with_source ~status:`OK ~source request reqd
               (Server_git_status_json.snapshot ~scope ~branch ~changes))

(* Exactly one level of a directory's entries: a reader opens a deep tree one
   directory at a time. [base] stays the whole workspace base and only [dir] is
   the subpath, so each node's path, parent and depth are those of the whole
   tree and merge into the client's flat node array. *)
let handle_workspace_children_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | (`Project | `Repository _ | `Playground _ | `Sandbox _) as source ->
  match Uri.get_query_param uri "path" with
  | None ->
    json_response ~status:`Bad_request request reqd
      (json_error "Missing path parameter")
  | Some requested ->
    (* Same admission control as /file, /blame, /diff: uniform
       [Invalid path] on traversal / confidential / symlink escape so a
       caller cannot probe which subpaths exist or are secret. *)
    (match resolve_workspace_file base requested with
     | Error _ ->
       json_response ~status:`Bad_request request reqd
         (json_error "Invalid path")
     | Ok file ->
       match tree_node_limit_of_query (Uri.get_query_param uri "limit") with
       | Error detail -> json_response ~status:`Bad_request request reqd (json_error detail)
       | Ok max_nodes ->
       (* A rel path with N non-empty segments sits at depth N-1, so
          its children are at depth N. *)
       let child_depth =
         rel_under base file.lexical_path
         |> String.split_on_char '/'
         |> List.filter (fun s -> not (String.equal s ""))
         |> List.length
       in
       match source with
       | `Sandbox name ->
         respond_sandbox_level ~state ~name ~base ~source ~depth:child_depth ~max_nodes
           ~dir:file.lexical_path request reqd
       | (`Project | `Repository _ | `Playground _) as source ->
       respond_work_with_source ~source
         ~extra_headers:[ "X-Workspace-Base-Path", sanitize_header_value base ]
         request reqd
         (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
            let is_dir =
              workspace_or_default
                ~warn_on_failure:false
                ~site:"children_is_directory"
                ~path:file.lexical_path
                ~default:false
                (fun () -> Sys.is_directory file.lexical_path)
            in
            ( `OK
            , `List
                (if is_dir
                 then host_level ~base ~depth:child_depth ~max_nodes file.lexical_path
                 else []) ))))

let handle_workspace_file_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | (`Project | `Repository _ | `Playground _ | `Sandbox _) as source ->
  match Uri.get_query_param uri "path" with
  | None -> json_response ~status:`Bad_request request reqd (json_error "Missing path parameter")
  | Some p ->
    (match resolve_workspace_file base p with
     | Error _ ->
       (* Uniform [Invalid path] for traversal, confidential, and
          symlink-escape rejections: a distinct message would let
          a caller probe which paths are secret or exist. *)
       json_response ~status:`Bad_request request reqd (json_error "Invalid path")
     | Ok file ->
       match source with
       | `Sandbox name -> respond_sandbox_file ~state ~name ~base ~source file request reqd
       | (`Project | `Repository _ | `Playground _) as source ->
       (match load_workspace_file_content file with
        | Ok content ->
          let revision = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            workspace_file_revision ~base file content) in
          let json = `Assoc [("ok", `Bool true); ("content", `String content);
            ("revision", `String (Agent_core_sha256.to_hex revision))] in
          json_response_with_source ~status:`OK ~source request reqd json
        | Error File_not_found | Error File_not_regular ->
          json_response ~status:`Not_found request reqd (json_error "File not found")
        | Error File_changed_during_open ->
          json_response ~status:`Bad_request request reqd (json_error "Invalid path")
        | Error (File_too_large _) ->
          json_response ~status:`Payload_too_large request reqd (json_error "File too large")
        | Error (File_read_failed msg) ->
          observe_workspace_route_failure
            ~site:"file_read"
            ~path:file.lexical_path
            (Failure msg);
          json_response ~status:`Internal_server_error request reqd (json_error "Failed to read file")))

let handle_workspace_file_post
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  Http.Request.read_body_async reqd (fun body ->
    let refuse status code detail =
      json_response ~status request reqd
        (Server_refusal.json ~code ~fields:[ "ok", `Bool false ] detail) in
    let invalid () = refuse `Bad_request Server_refusal.Code.(Workspace Invalid_workspace_file_save)
        "Provide path, expected_revision, content and expected_workspace" in
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> invalid ()
    | `Assoc fields when List.length fields = 4
        && List.sort_uniq String.compare (List.map fst fields)
           = ["content"; "expected_revision"; "expected_workspace"; "path"] ->
      (match List.assoc_opt "path" fields, List.assoc_opt "expected_revision" fields,
             List.assoc_opt "content" fields, List.assoc_opt "expected_workspace" fields with
       | Some (`String path), Some (`String expected_revision), Some (`String content), Some (`Assoc _) ->
         let config = Mcp_server.workspace_config state in
         (match Workspace.validate_expected_workspace ~config (`Assoc fields) with
          | Error Workspace.Invalid_workspace_precondition -> invalid ()
          | Error Workspace.Workspace_precondition_failed ->
            refuse `Conflict Server_refusal.Code.(Workspace Workspace_precondition_failed) "Workspace changed; retain the draft and refresh its identity"
          | Ok _ ->
            let uri = Uri.of_string request.target in
            let scope_valid = match Uri.query uri with
              | [] -> true
              | [ ("keeper" | "repo_id"), [name] ] -> String.trim name <> ""
              | _ -> false in
            if not scope_valid then invalid ()
            else
              let base, source = resolve_workspace_base ~state ~uri in
              let save () =
                match Agent_core_sha256.of_hex expected_revision with
                | Error (_ : Agent_core_sha256.hex_error) -> invalid ()
                | Ok expected_revision ->
                (match save_workspace_file
                  ~publication_recovery:(Mcp_server.publication_recovery_availability_provider state)
                  ~base ~path ~expected_revision ~content with
                 | Ok revision -> json_response_with_source ~status:`OK ~source request reqd
                   (`Assoc ["ok", `Bool true;
                     "revision", `String (Agent_core_sha256.to_hex revision)])
                 | Error Save_invalid_path -> refuse `Bad_request Server_refusal.Code.(Workspace Invalid_path) "Invalid path"
                 | Error Save_conflict -> refuse `Conflict Server_refusal.Code.(Workspace Workspace_file_changed) "File changed; retain the draft and compare the current source"
                 | Error Save_too_large | Error (Save_read_failed (File_too_large _)) ->
                   refuse `Payload_too_large Server_refusal.Code.(Workspace Workspace_file_too_large) "File exceeds the configured readable size"
                 | Error (Save_read_failed (File_not_found | File_not_regular)) ->
                   refuse `Not_found Server_refusal.Code.(Workspace Workspace_file_unavailable) "The existing file is unavailable"
                 | Error (Save_read_failed File_changed_during_open) ->
                   refuse `Conflict Server_refusal.Code.(Workspace Workspace_file_changed) "File changed; retain the draft"
                 | Error (Save_read_failed (File_read_failed _)) ->
                   refuse `Service_unavailable Server_refusal.Code.(Workspace Workspace_file_read_failed) "Could not read the current file; retain the draft"
                 | Error (Save_recovery_unavailable error) ->
                   Log.Server.warn "workspace file recovery unavailable: %s"
                     (Keeper_publication_recovery_availability.unavailable_to_string error);
                   refuse `Service_unavailable Server_refusal.Code.(Workspace Workspace_file_save_unavailable) "Save is unavailable; retain the draft"
                 | Error (Save_recovery_release_failed { save_result; release_failure }) ->
                   Log.Server.warn "workspace file recovery release failed saved=%b evidence=%s"
                     (Result.is_ok save_result)
                     (Fs_compat.Publication_recovery.lane_release_failure_to_string release_failure);
                   refuse `Internal_server_error Server_refusal.Code.(Workspace Workspace_file_save_uncertain) "File may have been saved; retain the draft and reread before another save"
                 | Error (Save_io_failed { publication_may_have_started; detail }) ->
                   Log.Server.warn "workspace file save IO failed publication_started=%b evidence=%s"
                     publication_may_have_started detail;
                   if publication_may_have_started then
                     refuse `Internal_server_error Server_refusal.Code.(Workspace Workspace_file_save_uncertain) "File may have been saved; retain the draft and reread before another save"
                   else
                     refuse `Service_unavailable Server_refusal.Code.(Workspace Workspace_file_read_failed) "Could not read the current file; retain the draft"
                 | Error (Save_write_failed error) ->
                   Log.Server.warn "workspace file publication failed: %s"
                     (Fs_compat.capability_write_error_to_string error);
                   (match error.target_effect with
                    | Fs_compat.Target_unchanged -> refuse `Internal_server_error Server_refusal.Code.(Workspace Workspace_file_save_failed) "Save failed before publication; retain the draft"
                    | Fs_compat.Target_created
                    | Fs_compat.Target_replaced | Fs_compat.Target_state_unknown ->
                      refuse `Internal_server_error Server_refusal.Code.(Workspace Workspace_file_save_uncertain) "File may have been saved; retain the draft and reread before another save"))
              in
              match source with
              | `RepositoryMissing _ | `RepositoryUnknown _ | `PlaygroundMissing _ | `KeeperUnknown _ ->
                refuse `Not_found Server_refusal.Code.(Workspace Workspace_unavailable) "The selected workspace is unavailable"
              | `Sandbox name ->
                (* Writing the host playground would put the file where the
                   Keeper never reads it. *)
                refuse `Not_implemented Server_refusal.Code.(Workspace Workspace_tree_in_sandbox)
                  (Printf.sprintf "Keeper %s keeps its tree in its sandbox; ask the Keeper to change the file" name)
              | `Project -> save ()
              | `Repository _ ->
                (* A repository may be registered anywhere below the base path,
                   so also over files that have a check of their own. *)
                (match resolve_workspace_file base path with
                 | Ok file when is_server_file ~base_path:(base_path_of_state state) file ->
                   refuse `Forbidden Server_refusal.Code.(Workspace Workspace_file_save_refused)
                     "This file is the server's, not a repository's; name the Keeper to save into its folder"
                 | Ok (_ : workspace_file) | Error (_ : path_rejection) -> save ())
              | `Playground keeper ->
                (* An Admin reads the folder of every Keeper. A save changes the
                   Keeper, and only its owner changes a person's. *)
                if Server_auth_gate_wrappers.caller_mutates_keeper keeper then save ()
                else
                  refuse `Forbidden Server_refusal.Code.(Workspace Workspace_file_save_refused)
                    "Only its owner saves into a person's Keeper, and nobody into a Keeper that is not registered")
       | _ -> invalid ())
    | _ -> invalid ())

let sandbox_no_commit_yet ~state ~name ~base ~path =
  let open Result.Syntax in
  let* host_dir, _file_name = sandbox_file ~base path in
  let* answer =
    sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
      ~max_bytes:sandbox_git_list_max_bytes Repo_git.no_commit_yet_args
  in
  Result.map_error (fun detail -> Sandbox_unreadable detail)
    (Repo_git.no_commit_yet_of_porcelain_v2_z answer.git_output)

let sandbox_blame_lines ~state ~name ~base ~path =
  match
    sandbox_file_view_with_history ~state ~name ~base ~path ~must_exist:true
      ~max_bytes:sandbox_git_text_max_bytes ~history:sandbox_blame_history_args
      Server_git_blame.args
  with
  | Error (Sandbox_git_failed _) as failure ->
    let index () =
      sandbox_file_view ~state ~name ~base ~path ~must_exist:true
        ~max_bytes:sandbox_git_list_max_bytes Server_git_blame.index_args
      |> Result.map fst
    in
    if no_blame_source ~unborn:(fun () -> sandbox_no_commit_yet ~state ~name ~base ~path) ~index
    then Ok ([], path)
    else failure
  | Ok _ as result -> result
  | Error
      (( Sandbox_invalid_path | Sandbox_directory_unavailable | Sandbox_repository_unavailable
      | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
      | Sandbox_history_missing | Sandbox_not_running _ | Sandbox_unreadable _ ) as failure) ->
    Error failure

let handle_git_blame_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
  let file_path =
    match Uri.get_query_param uri "path" with
    | Some p -> p
    | None -> ""
  in
  if file_path = "" then
    json_response ~status:`Bad_request request reqd (json_error "Missing path parameter")
  else
    match source with
    | `Sandbox name ->
      (match sandbox_blame_lines ~state ~name ~base ~path:file_path with
       | Ok (lines, rel) ->
         let status, body = blame_answer ~path:rel lines in
         json_response_with_source ~status ~source request reqd body
       | Error failure ->
         respond_sandbox_failure ~site:"sandbox_blame" ~path:file_path
           ~repository_message:"No git repository under this scope owns that path" request reqd
           failure)
    | (`Project | `Repository _) as source ->
    (match resolve_workspace_file base file_path with
     | Error _ ->
       json_response ~status:`Bad_request request reqd (json_error "Invalid path")
     | Ok safe ->
       if not (Sys.file_exists safe.resolved_path) then
         json_response ~status:`Not_found request reqd (json_error "File not found")
       else
       (match repository_owning ~base ~path:safe.lexical_path with
        | None ->
          json_response ~status:`Not_found request reqd
            (json_error "No git repository under this scope owns that path")
        | Some repo_root ->
         let rel = rel_under repo_root safe.lexical_path in
         respond_work_with_source ~source request reqd
           (Pool_work.io ~name:__FUNCTION__ (fun () ->
              git_blame_answer ~cwd:repo_root rel))))

let git_log_answer ~path lines =
  match Server_git_log.response lines with
  | Ok payload -> `OK, payload
  | Error detail ->
    observe_workspace_route_failure ~site:"git_log" ~path (Failure detail);
    `Internal_server_error, json_error Http_error_body.internal_server_error

(* The commits of one file in a sandbox checkout, deleted or not. Git's log
   fails both where the branch has no commit yet, which is an empty history,
   and where it cannot read the checkout, which is not. *)
let sandbox_log_lines ~state ~name ~base ~path ~limit =
  match
    sandbox_file_view ~state ~name ~base ~path ~must_exist:false ~max_bytes:sandbox_git_log_max_bytes
      (Server_git_log.args ~limit)
  with
  | Ok (lines, _rel) -> Ok lines
  | Error (Sandbox_git_failed _ as failure) ->
    (match sandbox_no_commit_yet ~state ~name ~base ~path with
     | Ok true -> Ok []
     | Ok false -> Error failure
     | Error status_failure -> Error status_failure)
  | Error
      (( Sandbox_invalid_path | Sandbox_directory_unavailable | Sandbox_repository_unavailable
      | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
      | Sandbox_history_missing | Sandbox_not_running _ | Sandbox_unreadable _ ) as failure) ->
    Error failure

(* The same on this host. *)
let host_log_answer ~cwd args =
  match git_read ~cwd args with
  | Ok lines -> git_log_answer ~path:cwd lines
  | Error (Repo_git.Read_failed detail) ->
    (match Repo_git.no_commit_yet_at ~local_path:cwd () with
     | Ok true -> git_log_answer ~path:cwd []
     | Ok false | Error _ ->
       observe_workspace_route_failure ~site:"git_log" ~path:cwd (Failure detail);
       `Internal_server_error, json_error Http_error_body.internal_server_error)
  | Error (Repo_git.Read_timed_out detail) -> git_timed_out ~path:cwd detail
  | Error (Repo_git.Read_too_large detail) -> git_printed_too_much ~path:cwd detail

let handle_git_log_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
  match Server_utils.int_query_param request "limit" ~default:50 with
  | Error detail -> json_response ~status:`Bad_request request reqd (json_error detail)
  | Ok limit ->
  let limit = Server_utils.clamp ~min_v:1 ~max_v:200 limit in
  match Uri.get_query_param uri "path" with
  | None | Some "" ->
    json_response ~status:`Bad_request request reqd
      (json_error "Missing path parameter")
  | Some p ->
    match source with
    | `Sandbox name ->
      (match sandbox_log_lines ~state ~name ~base ~path:p ~limit with
       | Ok lines ->
         let status, body = git_log_answer ~path:p lines in
         json_response_with_source ~status ~source request reqd body
       | Error failure ->
         respond_sandbox_failure ~site:"sandbox_log" ~path:p
           ~repository_message:"No git repository under this scope owns that path" request reqd
           failure)
    | (`Project | `Repository _) as source ->
    (match resolve_workspace_file base p with
     | Error _ ->
       json_response ~status:`Bad_request request reqd
         (json_error "Invalid path")
     | Ok safe ->
       if not (Sys.file_exists safe.resolved_path) then
         json_response ~status:`Not_found request reqd
           (json_error "File not found")
       else
         (match repository_owning ~base ~path:safe.lexical_path with
          | None ->
            json_response ~status:`Not_found request reqd
              (json_error
                 "No git repository under this scope owns that path")
          | Some repo_root ->
            let rel = rel_under repo_root safe.lexical_path in
            respond_work_with_source ~source request reqd
              (Pool_work.io ~name:__FUNCTION__ (fun () ->
                 host_log_answer ~cwd:repo_root
                   (Server_git_log.args ~limit @ [ "--"; rel ])))))

let sandbox_file_diff_with_snapshot
    ~state ~name ~base ~path ~must_exist ~base_ref ~max_bytes args =
  let open Result.Syntax in
  let file_max_bytes = workspace_file_read_max_bytes () in
  let rec view ~climbed ~host_dir ~file_name =
    match
      sandbox_keeper_read ~state ~name (fun ~config ~meta ->
        match
          Keeper_sandbox_tree_search.git_diff_with_snapshot ~config ~meta ~host_path:host_dir
            ~file_name ~must_exist ~base_ref ~max_bytes ~file_max_bytes
            ~timeout_sec:(sandbox_read_timeout_sec ()) args
        with
        | Error error -> Error (sandbox_failure_of_error error)
        | Ok answer ->
          if sandbox_place_shown answer.diff_git.git_directory then Ok answer
          else Error Sandbox_invalid_path)
    with
    | Ok answer ->
      if climbed && String.equal answer.diff_git.git_output "" then
        Error Sandbox_directory_unavailable
      else
        Ok
          ( git_output_lines answer.diff_git.git_output
          , sandbox_git_rel answer.diff_git file_name
          , answer.diff_snapshot
          , answer.diff_base_blob )
    | Error Sandbox_directory_unavailable
      when
        (not must_exist)
        && (not (String.equal (Filename.dirname host_dir) host_dir))
        && path_within ~base (Filename.dirname host_dir) ->
      view ~climbed:true ~host_dir:(Filename.dirname host_dir)
        ~file_name:(Filename.concat (Filename.basename host_dir) file_name)
    | Error
        (( Sandbox_invalid_path | Sandbox_directory_unavailable
         | Sandbox_repository_unavailable | Sandbox_no_git
         | Sandbox_keeper_unavailable | Sandbox_file_missing
         | Sandbox_history_missing | Sandbox_git_failed _
         | Sandbox_not_running _ | Sandbox_unreadable _ ) as failure) ->
      Error failure
  in
  let* host_dir, file_name = sandbox_file ~base path in
  view ~climbed:false ~host_dir ~file_name

let sandbox_commit_file_revision ~state ~name ~base ~file_path ~rel ~commit =
  match resolve_workspace_file base file_path, sandbox_file ~base file_path with
  | Error (Path_traversal | Confidential_component _ | Symlink_escape), (Ok _ | Error _)
  | Ok _, Error (_ : sandbox_read_failure) ->
    None
  | Ok file, Ok (host_dir, _) ->
    let obj = commit_named commit ^ ":" ^ rel in
    let max_bytes = workspace_file_read_max_bytes () in
    let ask ~host_dir ~max_bytes args =
      sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
        ~max_bytes args
    in
    let rec resolve_and_check_blob ~host_dir =
      match ask ~host_dir ~max_bytes:128 [ "cat-file"; "-t"; obj ] with
      | Ok answer when String.equal (String.trim answer.git_output) "blob" ->
        Some host_dir
      | Error Sandbox_directory_unavailable
        when
          (not (String.equal (Filename.dirname host_dir) host_dir))
          && path_within ~base (Filename.dirname host_dir) ->
        resolve_and_check_blob ~host_dir:(Filename.dirname host_dir)
      | Ok _
      | Error
          ( Sandbox_invalid_path | Sandbox_directory_unavailable
          | Sandbox_repository_unavailable | Sandbox_no_git
          | Sandbox_keeper_unavailable | Sandbox_file_missing
          | Sandbox_history_missing | Sandbox_git_failed _
          | Sandbox_not_running _ | Sandbox_unreadable _ ) ->
        None
    in
    (match resolve_and_check_blob ~host_dir with
     | None -> None
     | Some git_dir ->
       (match ask ~host_dir:git_dir ~max_bytes:128 [ "cat-file"; "-s"; obj ] with
        | Ok size_answer ->
          (match int_of_string_opt (String.trim size_answer.git_output) with
           | Some size when size >= 0 && size <= max_bytes ->
             (match
                ask
                  ~host_dir:git_dir
                  ~max_bytes:(if max_bytes = Int.max_int then max_bytes else max_bytes + 1)
                  [ "cat-file"; "blob"; obj ]
              with
              | Ok blob when String.length blob.git_output <= max_bytes ->
                Some
                  (Agent_core_sha256.to_hex
                     (workspace_file_revision ~base file blob.git_output))
              | Ok _ | Error (_ : sandbox_read_failure) -> None)
           | Some _ | None -> None)
        | Error (_ : sandbox_read_failure) -> None))

let handle_git_diff_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ ->
    json_response ~status:`Not_found request reqd
      (json_error "The selected workspace is unavailable")
  | `Playground _ -> refuse_keeper_git ~source request reqd
  | (`Project | `Repository _ | `Sandbox _) as source ->
  let file_path =
    match Uri.get_query_param uri "path" with
    | Some p -> p
    | None -> ""
  in
  if file_path = "" then
    json_response ~status:`Bad_request request reqd (json_error "Missing path parameter")
  else
    match
      git_diff_target_of_params
        ~base_ref:(Uri.get_query_param uri "base_ref")
        ~commit:(Uri.get_query_param uri "commit")
    with
    | Error message ->
      json_response ~status:`Bad_request request reqd (json_error message)
    | Ok target ->
    match source with
    | `Sandbox name ->
      let refuse =
        respond_sandbox_failure ~site:"sandbox_diff" ~path:file_path
          ~repository_message:"No git repository under this scope owns that path" request reqd
      in
      let respond_fields ~file_revision fields =
        let anchor = diff_anchor_of_target ~file_revision target in
        let payload = `Assoc (fields @ [ ("anchor", diff_anchor_to_json anchor) ]) in
        json_response_with_source ~status:`OK ~source request reqd payload
      in
      let respond_working_tree ~base_ref =
        match
          sandbox_file_view ~state ~name ~base ~path:file_path ~must_exist:false
            ~max_bytes:sandbox_git_list_max_bytes (sandbox_diff_history_args target)
        with
        | Error failure -> refuse failure
        | Ok (held, _) when history_missing held -> refuse Sandbox_history_missing
        | Ok (_, _) ->
          (match
             sandbox_file_diff_with_snapshot ~state ~name ~base ~path:file_path
               ~must_exist:false ~base_ref ~max_bytes:sandbox_git_text_max_bytes
               (git_diff_args target)
           with
           | Error failure -> refuse failure
           | Ok (lines, rel, diff_snapshot, diff_base_blob) ->
             (match git_diff_payload_parsed ~path:rel lines with
              | Ok (patch, rows, fields) ->
                let file_revision =
                  match resolve_workspace_file base file_path, diff_snapshot with
                  | Ok file, Some snap
                    when
                      sandbox_place_shown snap.snapshot_opened
                      && diff_consistent_with_snapshot
                           ~base_blob:diff_base_blob
                           ~snapshot_content:snap.snapshot_content
                           ~diff_lines:lines
                           ~patch
                           ~rows ->
                    Some
                      (Agent_core_sha256.to_hex
                         (workspace_file_revision ~base file snap.snapshot_content))
                  | (Ok _ | Error _), (Some _ | None) -> None
                in
                respond_fields ~file_revision fields
              | Error Git_unified_diff.Not_one_file ->
                json_response ~status:`Bad_request request reqd (json_error "Invalid path")
              | Error (Git_unified_diff.Malformed detail) ->
                refuse (Sandbox_git_failed detail)))
      in
      (match target with
       | Commit_changes commit ->
         (match
            sandbox_file_view_with_history ~state ~name ~base ~path:file_path ~must_exist:false
              ~max_bytes:sandbox_git_text_max_bytes ~history:(sandbox_diff_history_args target)
              (git_diff_args target)
          with
          | Ok (lines, rel) ->
            (match git_diff_payload_fields ~path:rel lines with
             | Ok fields ->
               let file_revision =
                 sandbox_commit_file_revision ~state ~name ~base ~file_path ~rel ~commit
               in
               respond_fields ~file_revision fields
             | Error Git_unified_diff.Not_one_file ->
               json_response ~status:`Bad_request request reqd (json_error "Invalid path")
             | Error (Git_unified_diff.Malformed detail) -> refuse (Sandbox_git_failed detail))
          | Error failure -> refuse failure)
       | Uncommitted -> respond_working_tree ~base_ref:(commit_named "HEAD")
       | Since_fork ref_name -> respond_working_tree ~base_ref:(commit_named ref_name))
    | (`Project | `Repository _) as source ->
    (match resolve_workspace_file base file_path with
     | Error _ ->
       json_response ~status:`Bad_request request reqd (json_error "Invalid path")
     | Ok safe ->
       (match repository_owning ~base ~path:safe.lexical_path with
        | None ->
          (* Saying so beats the empty diff git would print from
             whatever repository encloses this one: an answer from
             outside the queried scope is not an answer. *)
          json_response ~status:`Not_found request reqd
            (json_error "No git repository under this scope owns that path")
        | Some repo_root ->
       let rel = rel_under repo_root safe.lexical_path in
       respond_work_with_source ~source request reqd
         (Pool_work.io ~name:__FUNCTION__ (fun () ->
            host_diff_answer_with
              ~on_after_before_snapshot:ignore
              ~on_after_git_diff:ignore
              ~base
              ~repo_root
              ~safe
              ~rel
              ~target))))

let add_routes router =
  router
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/files" handle_workspace_files_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/branches" handle_git_branches_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/worktrees" handle_git_worktrees_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/search"
       handle_workspace_search_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/checkouts" handle_git_checkouts_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/changes" handle_git_changes_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/status" handle_git_status_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/children"
       handle_workspace_children_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/file" handle_workspace_file_get
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/workspace/file"
       (fun state _actor request reqd -> handle_workspace_file_post state request reqd)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lsp/question"
       Server_lsp_question.handle
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lsp/symbol-lookup"
       Server_lsp_symbol_lookup.handle
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/blame" handle_git_blame_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/log" handle_git_log_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/diff" handle_git_diff_get
