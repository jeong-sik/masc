open Server_utils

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
   keeper's tree is if the keeper meta is known. A host tree is used when
   [exists_dir] finds its playground directory on disk; a sandbox tree is
   read in the sandbox whatever the host directory holds. Failures fall
   back to the project root so the IDE always renders something and never
   depends on disk state to draw a tree.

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
     | Some repo_path when exists_dir repo_path ->
       (repo_path, `Repository repo_id)
     | Some _ ->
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
    | Ok repo -> Some (Repo_store.local_path ~base_path:project_base repo)
    | Error _ -> None
  in
  let lookup_keeper_tree name =
    match Keeper_meta_store.read_effective_meta config name with
    | Ok (Some m) ->
      let host_root = Keeper_sandbox.host_root_abs_of_meta ~config m in
      Some
        (match Keeper_types_profile_sandbox.tree_location_of_profile m.sandbox_profile with
         | Keeper_types_profile_sandbox.Shared_mount -> Host_tree host_root
         | Keeper_types_profile_sandbox.Endpoint_owned -> Sandbox_tree host_root)
    | Ok (None) | Error _ -> None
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

(* Single SSOT encoding of the workspace source variant. Used by
   [source_header] (HTTP header — sanitized there) and by the
   tree/blame/diff cache keys (internal string, no sanitization). *)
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

(* A cached workspace read goes out as the bytes the cache kept with the
   entry, under the same source headers as an uncached answer. *)
let cached_response_with_source ~source req reqd payload =
  Server_cached_read_http.respond ~extra_headers:(source_header source)
    ~request:req reqd payload

let cached_response_with_source_and_base ~source ~base_path req reqd payload =
  let headers = ("X-Workspace-Base-Path", sanitize_header_value base_path)
                :: source_header source in
  Server_cached_read_http.respond ~extra_headers:headers ~request:req reqd payload

(* --- Safe path --- *)

(* Confidentiality SSOT (task-1734). A single path component is
   confidential when serving or listing it leaks secrets (.env,
   credentials, .ssh) or the agent's internal state (.git config URLs,
   .masc*/ stores). Both guards read this one list so they cannot drift:
   the file read routes reject any request whose path contains a
   confidential component (see [resolve_workspace_file]) and the tree
   listing hides the same components (see [scan_dir]). Anything blocked
   from reads is therefore also hidden from the tree.

   The [.masc] prefix rule below covers the runtime root, including the
   connector bindings, binding audit and cursors under [.masc/connectors/],
   and siblings such as the owner lease directory [.masc-owner]. *)
type confidential_rule =
  | Name_equals of string
  | Name_prefix of string
  | Name_contains of string

let confidential_rules =
  [ Name_equals ".git"
  ; Name_prefix Common.masc_dirname (* ".masc" — SSOT #9571; also .masc-owner *)
  ; Name_prefix ".env"
  ; Name_equals ".ssh"
    (* [Name_contains] over-blocks names such as [credentials_guide.md];
       for a secret denylist over-blocking is the safe direction, since a
       false negative would serve a real credentials file. *)
  ; Name_contains "credentials"
  ]

(* Case-insensitive matching: a case-insensitive filesystem (APFS,
   default macOS) resolves [.ENV] to [.env], so a case-sensitive denylist
   would be bypassable by varying case. On a case-sensitive filesystem
   this over-blocks a distinctly-cased non-secret, which is the safe
   direction for a secret denylist. Rule literals are already lowercase. *)
let component_is_confidential component =
  List.exists
    (fun rule ->
      match rule with
      | Name_equals s -> String.equal (String.lowercase_ascii component) s
      | Name_prefix s -> String_util.starts_with_ci ~prefix:s component
      | Name_contains s -> String_util.contains_substring_ci component s)
    confidential_rules

(* Directories excluded from the tree only to reduce noise. These are
   NOT confidential — reads under them are allowed. Confidential entries
   are hidden separately via [component_is_confidential] so the read
   guard and the tree stay in sync from the single SSOT above. *)
let tree_noise_dirs =
  [ "node_modules"; "_build"; ".obsidian"; "__pycache__";
    ".worktrees"; ".cache"; ".tmp"; "dist"; "build" ]

let default_tree_node_limit = 750
let max_tree_node_limit = 2000

(* Strict numeric validator.  OCaml's [int_of_string] accepts forms
   that we want to reject ("1_" -> 1, "1__2" -> 12) because they let
   malformed inputs request meaningful tree sizes.  This validator
   mirrors what an operator would reasonably expect of a [limit=]
   query parameter: optional sign, at least one decimal digit,
   underscores only between digits.  When this returns [false] we
   fall back to the default regardless of what [int_of_string_opt]
   would have produced. *)
let is_strict_decimal_int_string s =
  let len = String.length s in
  if len = 0 then false
  else
    let start = if s.[0] = '-' || s.[0] = '+' then 1 else 0 in
    if start >= len then false
    else if Char.equal s.[start] '_' || Char.equal s.[len - 1] '_' then false
    else
      let ok = ref true in
      let has_digit = ref false in
      let prev_was_underscore = ref false in
      for i = start to len - 1 do
        let c = s.[i] in
        if c >= '0' && c <= '9' then begin
          has_digit := true;
          prev_was_underscore := false
        end else if c = '_' then begin
          if !prev_was_underscore then ok := false;
          prev_was_underscore := true
        end else begin
          ok := false;
          prev_was_underscore := false
        end
      done;
      !ok && !has_digit

let tree_node_limit_of_query = function
  | Some raw ->
      (* Reject malformed numerics up front so that "1_" / "1__2" /
         "_1" are treated as junk and fall back to default, even
         though [int_of_string_opt] would otherwise accept them. *)
      if not (is_strict_decimal_int_string raw) then default_tree_node_limit
      else (
        match int_of_string_opt raw with
        | Some n -> max 1 (min max_tree_node_limit n)
        | None ->
            (* Issue #13191 follow-up: parse failure on a strict
               numeric input means the value overflowed [int].  A
               request like [?limit=99999999999999999999] used to fall
               back to [default_tree_node_limit] (750) instead of
               clamping to [max_tree_node_limit] (2000), so clients
               asking for "very large" got fewer nodes than a
               smaller-but-valid request would.  Positive overflow
               clamps to the maximum; negative overflow mirrors the
               existing in-range "clamps low" behaviour and pins to 1. *)
            let is_negative =
              String.length raw > 0 && Char.equal raw.[0] '-'
            in
            if is_negative then 1 else max_tree_node_limit)
  | None -> default_tree_node_limit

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
  | Save_invalid_revision
  | Save_conflict
  | Save_too_large
  | Save_read_failed of workspace_file_read_error
  | Save_write_failed of Fs_compat.capability_write_error
  | Save_recovery_unavailable of Keeper_publication_recovery_availability.unavailable
  | Save_recovery_release_failed of {
      save_result : (string, workspace_file_save_error) result;
      release_failure : Fs_compat.Publication_recovery.lane_release_failure;
    }
  | Save_io_failed of { publication_may_have_started : bool; detail : string }

let workspace_file_revision_at_root ~root file content =
  Yojson.Safe.to_string (`List [ `String root;
    `String file.resolved_path; `String content ])
  |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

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
  let ( let* ) = Result.bind in
  let* _ = Tool_output.validate_sha256 expected_revision
    |> Result.map_error (fun _ -> Save_invalid_revision) in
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
        let* () = if String.equal expected_revision (revision current)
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
   pathspec semantics that callers should not need in [base_ref]. *)
let valid_git_ref s =
  let n = String.length s in
  n > 0 && n <= 256 && s.[0] <> '-'
  && String.for_all (fun c ->
       (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
       || (c >= '0' && c <= '9')
       || c = '/' || c = '.' || c = '_' || c = '-'
       || c = '~' || c = '^' || c = '@' || c = '+'
       || c = '{' || c = '}')
       s

(* Object names as [git log --pretty=%h] prints them: lowercase hex, at least
   four digits so a short name still has a chance of being unique, at most the
   64 digits of a SHA-256 name. Narrower than [valid_git_ref] on purpose: a
   commit is never a revision expression. *)
let valid_commit_hash s =
  let n = String.length s in
  n >= 4 && n <= 64
  && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) s

(* What [/api/v1/git/diff] compares. [Worktree_against] is the working tree
   against a revision. [Commit_changes] is what one commit itself changed,
   against its first parent (against nothing for a root commit). *)
type git_diff_target =
  | Worktree_against of string
  | Commit_changes of string

let git_diff_target_of_params ~base_ref ~commit =
  match base_ref, commit with
  | Some _, Some _ -> Error "commit cannot be combined with base_ref"
  | None, Some commit ->
      if valid_commit_hash commit then Ok (Commit_changes commit)
      else Error "Invalid commit"
  | Some base_ref, None ->
      if valid_git_ref base_ref then Ok (Worktree_against base_ref)
      else Error "Invalid base_ref"
  | None, None -> Ok (Worktree_against "HEAD")

let git_diff_target_key = function
  | Worktree_against base_ref -> "base:" ^ base_ref
  | Commit_changes commit -> "commit:" ^ commit

let git_diff_args ~target ~rel =
  match target with
  | Worktree_against base_ref -> [ "diff"; base_ref; "--"; rel ]
  | Commit_changes commit ->
      [ "show"; "--format="; "--diff-merges=first-parent"; commit; "--"; rel ]

(* The same comparisons in a Keeper's sandbox checkout, with the switches
   that keep the checkout's configuration from choosing a program to run.
   The path goes last, from the sandbox's own pathspec. *)
let sandbox_git_diff_args = function
  | Worktree_against base_ref -> [ "diff"; "--no-ext-diff"; "--no-textconv"; base_ref ]
  | Commit_changes commit ->
      [ "show"; "--no-ext-diff"; "--no-textconv"; "--no-show-signature"; "--format="
      ; "--diff-merges=first-parent"; commit ]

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
  | Worktree_against base_ref ->
      [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; base_ref ]
  | Commit_changes commit ->
      [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; "--ignore-missing"
      ; commit; commit ^ "^1" ]

(* The diff route's answer from Git's lines, wherever Git ran. *)
let git_diff_payload diff_lines =
  match diff_lines with
  | [] -> Ok (`Assoc [("unified", `List []); ("has_changes", `Bool false)])
  | _ :: _ ->
    (match Git_unified_diff.parse diff_lines with
     | Error detail -> Error detail
     | Ok rows ->
       let metadata =
         match rows with
         | [] ->
             Option.to_list
               (Option.map
                  (fun change ->
                    ("no_hunk_change", Git_unified_diff.no_hunk_change_to_json change))
                  (Git_unified_diff.classify_no_hunk_change diff_lines))
         | _ :: _ -> []
       in
       Ok
         (`Assoc
            ([ ("unified", `List (List.map Git_unified_diff.row_to_json rows))
             ; ("has_changes", `Bool true) ] @ metadata)))

(* --- Recursive file tree --- *)

let file_tree_node ~diff_by_path ~path ~label ~depth ~parent ~has_children =
  let diff =
    match diff_by_path with
    | Some diff_by_path when not has_children ->
      (match Hashtbl.find_opt diff_by_path path with
       | Some badge -> `String badge
       | None -> `Null)
    | _ -> `Null
  in
  `Assoc [ ("path", `String path); ("label", `String label)
         ; ("depth", `Int depth); ("parent", `String parent)
         ; ("hasChildren", `Bool has_children)
         ; ("diff", diff); ("keeperId", `Null); ("hueIndex", `Null) ]

(* One directory's entries, alphabetical with directories first, minus the
   components the tree never shows. Directories lead so that a level's budget
   reaches subdirectories before a wide directory's leaf files consume it. *)
let tree_entry_shown name =
  not (name = "." || name = ".." || component_is_confidential name
       || List.mem name tree_noise_dirs)

(* Names with whether each is a directory, alphabetical with directories
   first. A host directory and a sandbox listing are ordered alike. *)
let directories_first entries =
  let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) entries in
  let dirs, files = List.partition snd sorted in
  dirs @ files

let tree_entries dir =
  let raw_entries =
    workspace_or_default
      ~site:"tree_readdir"
      ~path:dir
      ~default:[]
      (fun () -> Sys.readdir dir |> Array.to_list)
  in
  List.filter tree_entry_shown raw_entries
  |> List.map (fun name ->
    let full = Filename.concat dir name in
    ( name
    , workspace_or_default
        ~warn_on_failure:false
        ~site:"tree_is_directory_partition"
        ~path:full
        ~default:false
        (fun () -> Sys.is_directory full) ))
  |> directories_first
  |> List.map fst
;;

(* Breadth-first, deliberately.

   A depth-first walk spends the node budget on whatever sorts first: on a
   repository with 11k source files the default 750 nodes were exhausted
   partway through [dashboard/], so [lib/] — where most of the activity is —
   never appeared in the response at all, and no amount of clicking could
   reach it. The budget is a response-size bound, not a statement about which
   directories matter, and a walk order that makes it act like one leaves a
   large repository unnavigable.

   Breadth-first spends the same budget on the shallowest nodes, so every
   top-level entry is present before any subtree is expanded. That is what the
   seed is for: the client fetches a directory's real contents from
   [/api/v1/workspace/children] when it is expanded, so anything the budget
   cuts is one click away instead of unreachable. *)
let scan_dir_bounded ?diff_by_path ~base ~depth ~max_depth ~remaining acc dir =
  let pending = Queue.create () in
  if depth <= max_depth then Queue.add (dir, depth) pending;
  let acc = ref acc in
  let remaining = ref remaining in
  while (not (Queue.is_empty pending)) && !remaining > 0 do
    let dir, depth = Queue.pop pending in
    List.iter
      (fun name ->
         if !remaining > 0
         then begin
           let full = Filename.concat dir name in
           let is_dir =
             workspace_or_default
               ~warn_on_failure:false
               ~site:"tree_is_directory"
               ~path:full
               ~default:false
               (fun () ->
                  match Unix.lstat full with
                  | { Unix.st_kind = Unix.S_LNK; _ } -> false
                  | { Unix.st_kind =
                        ( Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK
                        | Unix.S_FIFO | Unix.S_SOCK )
                    ; _
                    } -> Sys.is_directory full)
           in
           let rel = rel_under base full in
           (* A directory is expandable regardless of the scan depth it was
              reached at: [/api/v1/workspace/children] loads its entries on
              first expand, so the chevron stays on boundary directories. *)
           let has_children = is_dir in
           let parent = if depth = 0 then "" else Filename.dirname rel in
           acc
           := file_tree_node ~diff_by_path ~path:rel ~label:name ~depth ~parent
                ~has_children
              :: !acc;
           remaining := !remaining - 1;
           if is_dir && depth < max_depth then Queue.add (full, depth + 1) pending
         end)
      (tree_entries dir)
  done;
  (!acc, !remaining)
;;

let scan_dir ?diff_by_path ~base ~depth ~max_depth ~max_nodes acc dir =
  fst (scan_dir_bounded ?diff_by_path ~base ~depth ~max_depth ~remaining:max_nodes acc dir)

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

(* A sandbox read that failed answers a fixed sentence. Its reason can name
   the guest, the endpoint or a path there, so it goes to the server log
   only, as a host read failure's does (#48500). *)
let respond_sandbox_unreadable ~site ~path request reqd detail =
  record_workspace_route_failure ~warn_on_failure:true ~site ~path
    (sanitize_log_value ~max_bytes:read_failure_log_max_bytes detail);
  json_response ~status:`Service_unavailable request reqd
    (json_error "The Keeper's sandbox could not be read")

let sandbox_keeper ~state name =
  let config = Mcp_server.workspace_config state in
  match Keeper_meta_store.read_effective_meta config name with
  | Ok (Some meta) -> Some (config, meta)
  | Ok None | Error _ -> None

(* A place a sandbox read reached is shown only where its name would be:
   the host refuses a path whose resolved components name a secret, and a
   symlink in a sandbox tree must not reach one either. *)
let sandbox_place_shown components = not (List.exists component_is_confidential components)

(* A sandbox listing of [dir] as tree nodes at [depth]: the names the tree
   hides dropped, directories first, at most [max_nodes]. Each node's parent
   is its own path's directory, as on the host. *)
let nodes_of_listing ~base ~depth ~max_nodes ~dir (listing : Keeper_sandbox_tree_read.listing) =
  listing.entries
  |> List.filter (fun (entry : Keeper_sandbox_tree_read.entry) -> tree_entry_shown entry.name)
  |> List.map (fun (entry : Keeper_sandbox_tree_read.entry) ->
    ( entry.name
    , match entry.kind with
      | Keeper_sandbox_tree_read.Directory -> true
      | Keeper_sandbox_tree_read.Other -> false ))
  |> directories_first
  |> List.filteri (fun index _ -> index < max_nodes)
  |> List.map (fun (name, is_dir) ->
    let rel = rel_under base (Filename.concat dir name) in
    let parent = if depth = 0 then "" else Filename.dirname rel in
    file_tree_node ~diff_by_path:None ~path:rel ~label:name ~depth ~parent ~has_children:is_dir)

(* One level of [dir] (a host spelling under [base]) as tree nodes at
   [depth], read in the Keeper's sandbox. A path that is missing or not a
   directory has no children, as on the host. A root that no longer
   resolves to itself is the configuration's fault, not the request's: it
   is logged with the other failures. *)
let sandbox_children ~config ~meta ~base ~depth ~max_nodes dir =
  let module R = Keeper_sandbox_tree_read in
  match
    R.list ~config ~meta ~host_path:dir
      ~max_bytes:sandbox_listing_max_bytes ~timeout_sec:(sandbox_tree_read_timeout_sec ()) ()
  with
  | Error (R.Refused (R.Directory_missing | R.Not_a_directory)) -> Ok []
  | Error (R.Refused R.Outside_root) -> Error `Invalid_path
  | Error (R.Refused ((R.Enter_failed | R.Unresolved | R.Root_moved) as refusal)) ->
    Error (`Unreadable (R.list_refusal_to_string refusal))
  | Error (R.Unreadable detail) -> Error (`Unreadable detail)
  | Ok listing when not (sandbox_place_shown listing.entered) -> Error `Invalid_path
  | Ok listing -> Ok (nodes_of_listing ~base ~depth ~max_nodes ~dir listing)

(* The tree and the children of a sandbox Keeper: successful reads reuse a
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
    (match
       R.read_prefix ~config ~meta ~host_path:file.lexical_path
         ~max_bytes:(if max_bytes = Int.max_int then max_bytes else max_bytes + 1)
         ~timeout_sec:(sandbox_read_timeout_sec ()) ()
     with
     | Ok opened when not (sandbox_place_shown opened.opened) ->
       json_response ~status:`Bad_request request reqd (json_error "Invalid path")
     | Ok opened when String.length opened.content > max_bytes ->
       json_response ~status:`Payload_too_large request reqd (json_error "File too large")
     | Ok opened ->
       let revision = workspace_file_revision ~base file opened.content in
       json_response_with_source ~status:`OK ~source request reqd
         (`Assoc [ ("ok", `Bool true); ("content", `String opened.content)
                 ; ("revision", `String revision) ])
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
     | Error (R.Unreadable detail) -> unreadable detail)

(* --- Git helpers --- *)

let git_run_lines ~cwd args =
  match Repo_git.run_git ~cwd ("--no-optional-locks" :: args) with
  | Ok lines -> lines
  | Error msg ->
      observe_workspace_route_failure
        ~site:"git_run"
        ~path:cwd
        (Failure msg);
      []

let diff_badge_of_numstat ~added ~deleted =
  match int_of_string_opt added, int_of_string_opt deleted with
  | Some added, Some deleted ->
    let parts =
      (if added > 0 then [Printf.sprintf "+%d" added] else [])
      @ (if deleted > 0 then [Printf.sprintf "-%d" deleted] else [])
    in
    (match parts with
     | [] -> None
     | _ -> Some (String.concat " " parts))
  | _ when String.equal added "-" && String.equal deleted "-" -> Some "bin"
  | _ -> None

let parse_git_numstat_line line =
  match String.split_on_char '\t' line with
  | added :: deleted :: path_parts ->
    let path = String.concat "\t" path_parts in
    if path = "" then None
    else
      (match diff_badge_of_numstat ~added ~deleted with
       | Some badge -> Some (path, badge)
       | None -> None)
  | _ -> None

let git_diff_badges ~base =
  let badges = Hashtbl.create 32 in
  git_run_lines ~cwd:base ["diff"; "--numstat"; "HEAD"; "--"]
  |> List.iter (fun line ->
       match parse_git_numstat_line line with
       | Some (path, badge) -> Hashtbl.replace badges path badge
       | None -> ());
  badges

(* Surface git failure to the caller instead of collapsing to []. Lets
   route handlers distinguish "command errored / invalid ref" from
   "command succeeded with no output". *)
let git_run_lines_or_error ~cwd args =
  Repo_git.run_git ~cwd ("--no-optional-locks" :: args)

(* Whether git runs on the host over this source's tree. Not over a Keeper
   playground: its repository is written by the Keeper's sandbox, and a
   repository can make git run programs or read data from elsewhere in more
   ways than options turn off (configuration, attributes, alternates,
   promisor remotes, gitfiles). Proving each git command safe over a tree
   someone else writes is a moving target, so git does not read it here;
   the tree and its files are still read as files. A sandbox Keeper's tree is
   not on the host at all. *)
let host_runs_git = function
  | `Playground _ | `Sandbox _ -> false
  | `Project | `Repository _ | `RepositoryMissing _ | `RepositoryUnknown _
  | `PlaygroundMissing _ | `KeeperUnknown _ -> true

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
  let ( let* ) = Result.bind in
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

let rec take_first count = function
  | item :: rest when count > 0 -> item :: take_first (count - 1) rest
  | _ :: _ | [] -> []

let workspace_search ~base ~path ~query ~ignore_case =
  let ( let* ) = Result.bind in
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
              ; search_matches = take_first search_result_matches readable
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
  | Sandbox_unreadable of string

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
  | Keeper_sandbox_tree_read.Unreadable detail -> Sandbox_unreadable detail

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
  let rel = String.concat "/" (checkout @ String.split_on_char '/' file.path) in
  match lexical_workspace_path base rel with
  | Error _ -> None
  | Ok lexical when not (String.equal lexical (Filename.concat base rel)) -> None
  | Ok _ ->
    (match file.physical, max_bytes with
     | Some physical, Some limit when sandbox_place_shown physical && file.size <= limit -> Some rel
     | Some physical, None when sandbox_place_shown physical -> Some rel
     | (Some _ | None), (Some _ | None) -> None)

let sandbox_keeper_read ~state ~name f =
  match sandbox_keeper ~state name with
  | None -> Error Sandbox_keeper_unavailable
  | Some (config, meta) -> f ~config ~meta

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
      ; search_matches = take_first search_result_matches readable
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
  let ( let* ) = Result.bind in
  let* host_dir = sandbox_directory ~base path in
  let* answer =
    sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
      ~max_bytes:sandbox_git_list_max_bytes Repo_git.branches_for_each_ref_args
  in
  match Repo_git.branch_list_of_for_each_ref ~max_entries:branches_max_entries answer.git_output with
  | Ok branches_list -> Ok { branches_root = String.concat "/" answer.git_checkout; branches_list }
  | Error detail -> Error (Sandbox_unreadable detail)

let sandbox_worktrees ~state ~name ~base ~path =
  let ( let* ) = Result.bind in
  let* host_dir = sandbox_directory ~base path in
  let* answer =
    sandbox_git ~state ~name ~host_dir ~pathspec:Keeper_sandbox_tree_search.No_path
      ~max_bytes:sandbox_git_list_max_bytes Repo_git.worktree_list_args
  in
  match Repo_git.worktree_list_of_porcelain ~max_entries:worktrees_max_entries answer.git_output with
  | Ok worktrees_list -> Ok { worktrees_root = String.concat "/" answer.git_checkout; worktrees_list }
  | Error detail -> Error (Sandbox_unreadable detail)

(* A view of one file: Git's lines and the file's path below the checkout. *)
let sandbox_file_view ~state ~name ~base ~path ~must_exist ~max_bytes args =
  let ( let* ) = Result.bind in
  let* host_dir, file_name = sandbox_file ~base path in
  let* answer =
    sandbox_git ~state ~name ~host_dir
      ~pathspec:(Keeper_sandbox_tree_search.File { name = file_name; must_exist })
      ~max_bytes args
  in
  Ok (git_output_lines answer.git_output, sandbox_git_rel answer file_name)

(* Whether [git rev-list --missing=print] named an object the checkout does
   not hold: its lines for those start with [?], the others with a name. *)
let history_missing lines = List.exists (fun line -> String.starts_with ~prefix:"?" line) lines

(* A view of one file that first lists the earlier contents it reads
   ([history]), and does not run when the checkout lacks any of them. *)
let sandbox_file_view_with_history ~state ~name ~base ~path ~must_exist ~max_bytes ~history args =
  let ( let* ) = Result.bind in
  let* held, _ =
    sandbox_file_view ~state ~name ~base ~path ~must_exist ~max_bytes:sandbox_git_list_max_bytes
      history
  in
  if history_missing held then Error Sandbox_history_missing
  else sandbox_file_view ~state ~name ~base ~path ~must_exist ~max_bytes args

let respond_sandbox_failure ~site ~path ~repository_message request reqd = function
  | Sandbox_invalid_path -> json_response ~status:`Bad_request request reqd (json_error "Invalid path")
  | Sandbox_directory_unavailable ->
    json_response ~status:`Not_found request reqd (json_error "The selected directory is unavailable")
  | Sandbox_repository_unavailable ->
    json_response ~status:`Not_found request reqd (json_error repository_message)
  | Sandbox_no_git ->
    json_response ~status:`Service_unavailable request reqd
      (json_error "The Keeper's sandbox has no git to read its checkout with")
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
  | Sandbox_git_failed detail | Sandbox_unreadable detail ->
    respond_sandbox_unreadable ~site ~path request reqd detail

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
end

module For_testing = struct
  let sanitize_log_value = sanitize_log_value
  let observe_workspace_route_failure = observe_workspace_route_failure
  let parse_git_numstat_line = parse_git_numstat_line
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

(* --- Blame parsing: collect per-line then group adjacent same-author ranges --- *)

type blame_entry = { bl_line: int; bl_author: string; bl_time: int64 }

(* [git blame --porcelain] emits one header line per source line:
   "<40-hex sha> <orig-line> <final-line>[ <group-size>]". The commit
   metadata block (author, author-time, ...) follows only the FIRST header
   of each sha; later occurrences repeat the bare header. So line->commit
   pairs and sha->metadata must be collected separately and joined at the
   end — attributing metadata to whichever header happened to precede it
   assigns lines to the wrong commit. *)
let is_hex_digit = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false

let parse_blame_header line =
  match String.split_on_char ' ' line with
  | sha :: _orig_line :: final_line :: rest
    when String.length sha = 40 && String.for_all is_hex_digit sha -> (
      match int_of_string_opt final_line with
      | Some n when n > 0 ->
        let group_size = match rest with
          | gs :: _ -> (match int_of_string_opt gs with Some g when g > 0 -> g | _ -> 1)
          | [] -> 1
        in
        Some (sha, n, group_size)
      | Some _ | None -> None)
  | _ -> None

module Sha_map = Map.Make (String)

let parse_blame_porcelain lines =
  let update_metadata metadata sha f =
    let current =
      match Sha_map.find_opt sha metadata with
      | Some value -> value
      | None -> (None, None)
    in
    Sha_map.add sha (f current) metadata
  in
  let rec collect cur_sha metadata acc remaining =
    match remaining with
    | [] -> metadata, List.rev acc
    | hd :: tl -> (
      match parse_blame_header hd with
      | Some (sha, final_line, _group_size) ->
        (* Porcelain still emits a header for every final line. The counted
           first header only scopes the following metadata block; expanding it
           would duplicate the later bare headers and corrupt attribution. *)
        collect (Some sha) metadata ((final_line, sha) :: acc) tl
      | None ->
        let metadata =
          match cur_sha with
          | Some sha when String.starts_with ~prefix:"author " hd ->
            let author = String.sub hd 7 (String.length hd - 7) in
            update_metadata metadata sha (fun (_, time) -> (Some author, time))
          | Some sha when String.starts_with ~prefix:"author-time " hd ->
            let ts = String.sub hd 12 (String.length hd - 12) in
            (match Int64.of_string_opt ts with
             | Some n -> update_metadata metadata sha (fun (author, _) -> (author, Some n))
             | None -> metadata)
          | Some _ | None -> metadata
        in
        collect cur_sha metadata acc tl)
  in
  let metadata, line_shas = collect None Sha_map.empty [] lines in
  line_shas
  |> List.filter_map (fun (line, sha) ->
       match Sha_map.find_opt sha metadata with
       | Some (Some author, Some time) ->
         Some { bl_line = line; bl_author = author; bl_time = time }
       | Some (None, _) | Some (_, None) | None -> None)

let blame_entry_to_json file_path ~line_start ~line_end ~author ~time =
  `Assoc [ ("file_path", `String file_path)
         ; ("line_start", `Int line_start); ("line_end", `Int line_end)
         ; ("keeper_id", `String author)
         ; ("timestamp_ms", `Int (Int64.to_int time * 1000))
         ; ("kind", `String "edit") ]

let group_blame_entries file_path entries =
  let sorted = List.sort (fun a b -> Int.compare a.bl_line b.bl_line) entries in
  let rec go current_start current_end current_author current_time acc remaining =
    match remaining with
    | [] ->
      (match current_start with
       | Some s ->
         let json = blame_entry_to_json file_path
           ~line_start:s ~line_end:current_end
           ~author:current_author ~time:current_time in
         List.rev (json :: acc)
       | None -> List.rev acc)
    | hd :: tl ->
      match current_start with
      | Some s when hd.bl_author = current_author && hd.bl_line = current_end + 1 ->
        go (Some s) hd.bl_line current_author hd.bl_time acc tl
      | Some s ->
        let json = blame_entry_to_json file_path
          ~line_start:s ~line_end:current_end
          ~author:current_author ~time:current_time in
        go (Some hd.bl_line) hd.bl_line hd.bl_author hd.bl_time (json :: acc) tl
      | None ->
        go (Some hd.bl_line) hd.bl_line hd.bl_author hd.bl_time acc tl
  in
  go None 0 "" 0L [] sorted

module For_testing_blame = struct
  type entry = blame_entry = {
    bl_line : int;
    bl_author : string;
    bl_time : int64;
  }

  let parse_blame_header = parse_blame_header
  let parse_blame_porcelain = parse_blame_porcelain
  let group_blame_entries = group_blame_entries
end

(* --- Log parsing --- *)

(* One [git log --pretty=format:%h%x09%at%x09%an%x09%s] row. Only the first
   three tabs split -- a subject may carry tabs of its own. A row that does
   not hold four fields, or whose second field is not an epoch-seconds
   integer, is dropped rather than filled in. The epoch rides out as
   [timestamp_ms] so the TUI can weave commits and recorded keeper edits
   into one timeline without parsing a date string. *)
(* The format [git_log_row_of_line] reads. *)
let git_log_pretty = "--pretty=format:%h%x09%at%x09%an%x09%s"

let git_log_row_of_line line =
  match String.split_on_char '\t' line with
  | hash :: at :: author :: subject_first :: subject_rest -> (
      match int_of_string_opt at with
      | None -> None
      | Some seconds ->
          let subject = String.concat "\t" (subject_first :: subject_rest) in
          Some
            (`Assoc
               [ ("hash", `String hash)
               ; ("timestamp_ms", `Int (seconds * 1000))
               ; ("author", `String author)
               ; ("subject", `String subject)
               ]))
  | _ -> None

module For_testing_log = struct
  let git_log_row_of_line = git_log_row_of_line
end

module For_testing_sandbox = struct
  let nodes_of_listing = nodes_of_listing
  let sandbox_place_shown = sandbox_place_shown
end

module For_testing_diff = struct
  let valid_commit_hash = valid_commit_hash

  let git_args_of_params ~base_ref ~commit ~rel =
    Result.map
      (fun target -> git_diff_args ~target ~rel)
      (git_diff_target_of_params ~base_ref ~commit)
end

(* --- Routes --- *)

let handle_workspace_tree_get
    (state : Server_route.state)
    (request : Httpun.Request.t)
    (reqd : Http_reqd.t) =
  let uri = Uri.of_string request.target in
  let base, source = resolve_workspace_base ~state ~uri in
  match source with
  | `Sandbox name ->
    (* The top level only: every directory below is a [children] request
       away, and each level read in the sandbox is one command there. *)
    let max_nodes = tree_node_limit_of_query (Uri.get_query_param uri "limit") in
    respond_sandbox_level ~state ~name ~base ~source ~depth:0 ~max_nodes ~dir:base request reqd
  | (`Project | `Repository _ | `RepositoryMissing _ | `RepositoryUnknown _
    | `Playground _ | `PlaygroundMissing _ | `KeeperUnknown _) as source ->
  let depth =
    match Uri.get_query_param uri "depth" with
    | Some d ->
      (match int_of_string_opt d with
       | Some n -> max 1 (min 5 n)
       | None -> 3)
    | None -> 3
  in
  let max_nodes =
    tree_node_limit_of_query (Uri.get_query_param uri "limit")
  in
  let include_diff = bool_query_param request "diff" ~default:false in
  let effective_depth, effective_max_nodes =
    match source with
    | `Project
    | `RepositoryMissing _
    | `RepositoryUnknown _
    | `PlaygroundMissing _
    | `KeeperUnknown _ -> (0, min max_nodes 200)
    | `Repository _ | `Playground _ -> (depth, max_nodes)
  in
  let cache_key =
    Printf.sprintf "workspace:tree:%s:%s:%d:%d:%b"
      base
      (source_to_string source)
      effective_depth effective_max_nodes include_diff
  in
  let payload =
    Dashboard_cache.get_or_compute_payload cache_key
      ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
      (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         let nodes =
           if not (Sys.file_exists base) then []
           else
             let diff_by_path =
               if include_diff && host_runs_git source
               then Some (git_diff_badges ~base)
               else None
             in
             scan_dir ?diff_by_path ~base ~depth:0
               ~max_depth:effective_depth
               ~max_nodes:effective_max_nodes [] base
         in
         `List (List.rev nodes)))
  in
  cached_response_with_source_and_base ~source ~base_path:base request
    reqd payload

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

(* Lazy tree: return exactly one level of a directory's entries so the
   IDE can expand deep trees on demand instead of relying on the single
   bounded /tree snapshot (which, for the [project] workspace source, is
   root-only). [base] stays the whole workspace base and only [dir] is
   the subpath, so each node's path/parent/depth stay anchored to the
   whole tree and merge into the client's flat node array. *)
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
       let max_nodes =
         tree_node_limit_of_query (Uri.get_query_param uri "limit")
       in
       (* A rel path with N non-empty segments sits at depth N-1, so
          its children are at depth N. Passing ~depth = ~max_depth =
          child_depth reads exactly one level (the recursion guard
          [depth < max_depth] is false), while [rel_under base] keeps
          path/parent anchored to the whole tree. *)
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
       let cache_key =
         Printf.sprintf "workspace:children:%s:%s:%d:%d"
           base file.lexical_path child_depth max_nodes
       in
       let payload =
         Dashboard_cache.get_or_compute_payload cache_key
           ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
           (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
              let is_dir =
                workspace_or_default
                  ~warn_on_failure:false
                  ~site:"children_is_directory"
                  ~path:file.lexical_path
                  ~default:false
                  (fun () -> Sys.is_directory file.lexical_path)
              in
              if not is_dir then `List []
              else
                let nodes =
                  scan_dir ~base ~depth:child_depth
                    ~max_depth:child_depth ~max_nodes []
                    file.lexical_path
                in
                `List (List.rev nodes)))
       in
       cached_response_with_source_and_base ~source ~base_path:base
         request reqd payload)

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
            ("revision", `String revision)] in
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
              match source with
              | `RepositoryMissing _ | `RepositoryUnknown _ | `PlaygroundMissing _ | `KeeperUnknown _ ->
                refuse `Not_found Server_refusal.Code.(Workspace Workspace_unavailable) "The selected workspace is unavailable"
              | `Sandbox name ->
                (* Writing the host playground would put the file where the
                   Keeper never reads it. *)
                refuse `Not_implemented Server_refusal.Code.(Workspace Workspace_tree_in_sandbox)
                  (Printf.sprintf "Keeper %s keeps its tree in its sandbox; ask the Keeper to change the file" name)
              | `Project | `Repository _ | `Playground _ ->
                (match save_workspace_file
                  ~publication_recovery:(Mcp_server.publication_recovery_availability_provider state)
                  ~base ~path ~expected_revision ~content with
                 | Ok revision -> json_response_with_source ~status:`OK ~source request reqd
                   (`Assoc ["ok", `Bool true; "revision", `String revision])
                 | Error Save_invalid_path -> refuse `Bad_request Server_refusal.Code.(Workspace Invalid_path) "Invalid path"
                 | Error Save_invalid_revision -> invalid ()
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
                      refuse `Internal_server_error Server_refusal.Code.(Workspace Workspace_file_save_uncertain) "File may have been saved; retain the draft and reread before another save")))
       | _ -> invalid ())
    | _ -> invalid ())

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
      (match
         sandbox_file_view_with_history ~state ~name ~base ~path:file_path ~must_exist:true
           ~max_bytes:sandbox_git_text_max_bytes ~history:sandbox_blame_history_args
           [ "blame"; "--porcelain"; "--no-textconv" ]
       with
       | Ok (lines, rel) ->
         json_response_with_source ~status:`OK ~source request reqd
           (`List (group_blame_entries rel (parse_blame_porcelain lines)))
       | Error (Sandbox_git_failed detail) ->
         (* As on the host: a file Git cannot blame has no attribution. *)
         observe_workspace_route_failure ~site:"sandbox_blame" ~path:file_path (Failure detail);
         json_response_with_source ~status:`OK ~source request reqd (`List [])
       | Error
           (( Sandbox_invalid_path | Sandbox_directory_unavailable | Sandbox_repository_unavailable
            | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
            | Sandbox_history_missing | Sandbox_unreadable _ ) as failure) ->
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
         let cache_key =
           Printf.sprintf "git:blame:%s:%s:%s"
             repo_root
             (source_to_string source)
             rel
         in
         let payload =
           Dashboard_cache.get_or_compute_payload cache_key
             ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
             (Pool_work.io ~name:__FUNCTION__ (fun () ->
                match git_run_lines ~cwd:repo_root
                        ["blame"; "--porcelain"; "--"; rel]
                with
                | [] -> `List []
                | lines ->
                  let entries = parse_blame_porcelain lines in
                  let grouped = group_blame_entries rel entries in
                  `List grouped))
         in
         cached_response_with_source ~source request reqd payload))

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
  let limit =
    match
      Option.bind (Uri.get_query_param uri "limit") int_of_string_opt
    with
    | Some n when n >= 1 -> min n 200
    | Some _ | None -> 50
  in
  match Uri.get_query_param uri "path" with
  | None | Some "" ->
    json_response ~status:`Bad_request request reqd
      (json_error "Missing path parameter")
  | Some p ->
    match source with
    | `Sandbox name ->
      let commits lines = `Assoc [ ("ok", `Bool true); ("commits", `List (List.filter_map git_log_row_of_line lines)) ] in
      (match
         sandbox_file_view ~state ~name ~base ~path:p ~must_exist:true
           ~max_bytes:sandbox_git_log_max_bytes
           [ "log"; Printf.sprintf "-n%d" limit; "--no-show-signature"; git_log_pretty ]
       with
       | Ok (lines, _rel) -> json_response_with_source ~status:`OK ~source request reqd (commits lines)
       | Error (Sandbox_git_failed detail) ->
         (* As on the host: a log Git cannot read has no commits. *)
         observe_workspace_route_failure ~site:"sandbox_log" ~path:p (Failure detail);
         json_response_with_source ~status:`OK ~source request reqd (commits [])
       | Error
           (( Sandbox_invalid_path | Sandbox_directory_unavailable | Sandbox_repository_unavailable
            | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
            | Sandbox_history_missing | Sandbox_unreadable _ ) as failure) ->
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
            let cache_key =
              Printf.sprintf "git:log:%s:%s:%s:%d" repo_root
                (source_to_string source)
                rel limit
            in
            let payload =
              Dashboard_cache.get_or_compute_payload cache_key
                ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
                (Pool_work.io ~name:__FUNCTION__ (fun () ->
                   let lines =
                     git_run_lines ~cwd:repo_root
                       [ "log"
                       ; Printf.sprintf "-n%d" limit
                       ; git_log_pretty
                       ; "--"
                       ; rel
                       ]
                   in
                   `Assoc
                     [ ("ok", `Bool true)
                     ; ( "commits"
                       , `List
                           (List.filter_map git_log_row_of_line
                              lines) )
                     ]))
            in
            cached_response_with_source ~source request reqd payload))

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
      (match
         sandbox_file_view_with_history ~state ~name ~base ~path:file_path ~must_exist:false
           ~max_bytes:sandbox_git_text_max_bytes ~history:(sandbox_diff_history_args target)
           (sandbox_git_diff_args target)
       with
       | Ok (lines, rel) ->
         (match git_diff_payload lines with
          | Ok payload -> json_response_with_source ~status:`OK ~source request reqd payload
          | Error detail ->
            observe_workspace_route_failure ~site:"git_diff_parse" ~path:rel (Failure detail);
            json_response ~status:`Bad_request request reqd (json_error "git diff failed"))
       | Error (Sandbox_git_failed detail) ->
         observe_workspace_route_failure ~site:"sandbox_diff" ~path:file_path (Failure detail);
         json_response ~status:`Bad_request request reqd (json_error "git diff failed")
       | Error
           (( Sandbox_invalid_path | Sandbox_directory_unavailable | Sandbox_repository_unavailable
            | Sandbox_no_git | Sandbox_keeper_unavailable | Sandbox_file_missing
            | Sandbox_history_missing | Sandbox_unreadable _ ) as failure) ->
         respond_sandbox_failure ~site:"sandbox_diff" ~path:file_path
           ~repository_message:"No git repository under this scope owns that path" request reqd
           failure)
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
       let cache_key =
         Printf.sprintf "git:diff:%s:%s:%s:%s"
           repo_root
           (source_to_string source)
           (git_diff_target_key target)
           rel
       in
       let exception Git_diff_failed in
       let result =
         try
           Ok
             (Dashboard_cache.get_or_compute_payload cache_key
                ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
                (Pool_work.io ~name:__FUNCTION__ (fun () ->
                   match git_run_lines_or_error ~cwd:repo_root
                           (git_diff_args ~target ~rel)
                   with
                   | Error _ ->
                     observe_workspace_route_failure
                       ~site:"git_run" ~path:rel
                       (Failure "git diff failed");
                     raise Git_diff_failed
                   | Ok diff_lines ->
                     (match git_diff_payload diff_lines with
                      | Ok payload -> payload
                      | Error detail ->
                        observe_workspace_route_failure
                          ~site:"git_diff_parse" ~path:rel (Failure detail);
                        raise Git_diff_failed))))
         with
         | Git_diff_failed -> Error ()
       in
       (match result with
        | Error () ->
          json_response ~status:`Bad_request request reqd
            (json_error "git diff failed")
        | Ok payload -> cached_response_with_source ~source request reqd payload)))

let add_routes router =
  router
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/tree" handle_workspace_tree_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/files" handle_workspace_files_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/branches" handle_git_branches_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/worktrees" handle_git_worktrees_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/search"
       handle_workspace_search_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/status" handle_git_status_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/children"
       handle_workspace_children_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/workspace/file" handle_workspace_file_get
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/workspace/file"
       (fun state _actor request reqd -> handle_workspace_file_post state request reqd)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/lsp/question"
       Server_lsp_question.handle
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/blame" handle_git_blame_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/log" handle_git_log_get
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/git/diff" handle_git_diff_get
