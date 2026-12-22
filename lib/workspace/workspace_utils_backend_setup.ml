(** Workspace Utilities - Shared helpers for Workspace module *)

(** Storage backend type - unified interface (Backend only) *)
type storage_backend =
  | Memory of Backend.Memory.t
  | FileSystem of Backend.FileSystem.t

(** Workspace configuration *)
type config = {
  base_path: string;
  workspace_path: string;
  lock_expiry_minutes: int;
  backend_config: Backend_types.config;
  backend: storage_backend;
}

let domain_local_pg_backend_diagnostics_json () =
  `Assoc
    [
      ("failures", `Int 0);
      ("last_error", `Null);
    ]

(* ============================================ *)
(* Git Root Detection (Worktree Support)        *)
(* ============================================ *)

(** Read .git file content (for worktrees) *)
let read_git_file path =
  match Safe_ops.read_file_safe path with
  | Ok content ->
    (match String.split_on_char '\n' content with
     | line :: _ -> Some (String.trim line)
     | [] -> None)
  | Error _ -> None

(** Parse gitdir from .git file
    Format: "gitdir: /path/to/main/.git/worktrees/branch-name"
    Returns: /path/to/main (the main repository root) *)
let parse_gitdir_to_main_root gitdir_line =
  match String.split_on_char ':' gitdir_line with
  | [prefix; path] when String.trim prefix = "gitdir" ->
      let gitdir = String.trim path in
      (* gitdir: /main/.git/worktrees/branch → /main *)
      if String.length gitdir > 0 then begin
        (* Check if it's a worktree path: .git/worktrees/xxx *)
        let parts = String.split_on_char '/' gitdir in
        let rec find_git_parent = function
          | [] -> None
          | ".git" :: "worktrees" :: _ :: _ ->
              (* Found worktree pattern, reconstruct main repo path *)
              let rec take_until_git acc = function
                | [] -> None
                | ".git" :: _ -> Some (String.concat "/" (List.rev acc))
                | h :: t -> take_until_git (h :: acc) t
              in
              take_until_git [] parts
          | _ :: t -> find_git_parent t
        in
        find_git_parent parts
      end else None
  | _ -> None

(** Find git root from a path, handling worktrees
    - If .git is a directory containing HEAD → this is the main repo
    - If .git is a directory without HEAD → keep searching parent directories
      (e.g. an empty /tmp/.git placeholder created by bubblewrap)
    - If .git is a file → this is a worktree, find main repo
    - If no .git found → search parent directories *)
let rec find_git_root path =
  let parent_root () =
    let parent = Filename.dirname path in
    if parent = path then None  (* Reached filesystem root *)
    else find_git_root parent
  in
  let git_path = Filename.concat path ".git" in
  if Sys.file_exists git_path then begin
    if Sys.is_directory git_path then
      if Sys.file_exists (Filename.concat git_path "HEAD") then
        Some path  (* Main repository *)
      else
        parent_root ()  (* Placeholder .git directory without HEAD *)
    else begin
      (* Worktree: .git is a file pointing to main repo *)
      match read_git_file git_path with
      | Some content ->
          (match parse_gitdir_to_main_root content with
           | Some main_root -> Some main_root
           | None -> Some path)  (* Fallback to current if parse fails *)
      | None -> Some path
    end
  end else
    parent_root ()

let normalize_base_path path =
  let trimmed = Env_config_core.normalize_masc_base_path_input path in
  if trimmed = "" then ""
  else if Filename.is_relative trimmed then
    Filename.concat (Config_dir_resolver.current_working_dir ()) trimmed
  else trimmed

let running_under_test_executable = Env_config_core.running_under_test_executable

(* The executable name is immutable. Selecting a workspace is not. *)
let test_executable = running_under_test_executable ()

let adopt_for_test_executable resolved_path =
  if test_executable then
    match Adopted_workspace.root () with
    | Some current when String.equal current resolved_path -> ()
    | _ ->
        Adopted_workspace.adopt resolved_path;
        Log.Workspace.info "Adopted workspace %s for test executable %s"
          resolved_path (Filename.basename Sys.executable_name)

(** Dedupe MASC-base-path log lines across back-to-back identical resolutions.

    [resolve_masc_base_path] is called on every HTTP request (see
    [server_mcp_transport_http_session.default_base_path]). cwd and the
    adopted workspace are invariant per server lifetime, so every call
    produces the same log lines — which used to spam the log every few
    seconds. The resolver still runs in full (so a test that adopts
    another workspace is honored); only log emission is suppressed when the exact message
    has been logged before.

    The set is unbounded because the number of distinct log lines the
    resolver can produce is small and fixed (~4 patterns × realistic
    input paths). [Stdlib.Mutex] is used instead of [Eio.Mutex] because
    this resolver is called from both test executables (no Eio context)
    and the server (with Eio); [Eio.Mutex] raises Unhandled on the
    former. See feedback: ocaml5-mutex-selection. *)
let logged_lines : (string, unit) Hashtbl.t = Hashtbl.create 8
let logged_lines_mutex = Mutex.create ()

let log_once_info fmt =
  Format.kasprintf (fun msg ->
    let fresh =
      Stdlib.Mutex.protect logged_lines_mutex (fun () ->
        if Hashtbl.mem logged_lines msg then false
        else begin Hashtbl.add logged_lines msg (); true end)
    in
    if fresh then Log.Workspace.info "%s" msg) fmt

let resolve_requested_base_path path =
  let requested = normalize_base_path path in
  match find_git_root requested with
  | Some git_root ->
      log_once_info "MASC base resolved: %s → %s (git root)" requested git_root;
      git_root
  | None ->
      log_once_info "MASC base: %s (no git root found)" requested;
      requested

(* Two names for one directory: [/var/x] and [/private/var/x] on macOS, or a
   path through a symlink. A path that does not exist yet has no realpath and
   matches only by spelling. *)
let same_directory a b =
  String.equal a b
  || (match Unix.realpath a, Unix.realpath b with
      | real_a, real_b -> String.equal real_a real_b
      | exception Unix.Unix_error _ -> false)

let log_base_path_source source chosen =
  match source with
  | Env_config_core.Adopted ->
    log_once_info "MASC base: %s (adopted workspace)" chosen
  | Env_config_core.From_persisted_default record ->
    log_once_info "MASC base: %s (default recorded in %s)" chosen record

(** Resolve base_path with a single authority:
    - in normal executables, the adopted workspace (else the recorded
      default) wins
    - in test executables, a workspace adopted earlier in the process is
      ignored unless it names the requested directory: a test names the
      workspace it measures
    - otherwise resolve the requested path to its git root *)
let resolve_ambient ~report path =
  match Env_config_core.base_path_source_opt () with
  | Some (source, chosen) when not test_executable ->
      if report then log_base_path_source source chosen;
      chosen
  | Some (source, chosen) ->
      let requested = resolve_requested_base_path path in
      if same_directory chosen requested then begin
        if report then log_base_path_source source chosen;
        chosen
      end else begin
        log_once_info
          "Ignoring adopted workspace %s for requested path %s in a test executable"
          chosen path;
        requested
      end
  | None when test_executable -> resolve_requested_base_path path
  | None ->
      Log.Backend.error "%s" (Env_config_core.base_path_not_set_message ());
      exit 1

let resolve_masc_base_path path =
  resolve_ambient ~report:true path

let resolve_server_default_base_path = resolve_masc_base_path

(* task-351. Keep an ambient request for a temporary directory from
   resolving to a live non-temporary store, including after a link moves.
   Dedicated scratch writers use [with_scratch_config] for exact ownership. *)
let temp_dir_roots =
  [ Filename.get_temp_dir_name (); "/tmp"; "/var/tmp"; "/dev/shm" ]

let physical_path path =
  match Unix.realpath path with
  | path -> path
  | exception Unix.Unix_error _ -> Fs_compat.realpath_lenient path

let is_temp_scratch_dir path =
  let path = physical_path path in
  let contains root =
    let n = String.length root in
    String.equal root path
    || (n > 0 && String.length path > n && path.[n] = '/'
        && String.starts_with ~prefix:root path)
  in
  (* [path] is already physical. If it has an exact root component, the
     root cannot introduce another alias. Resolve the roots only to check
     alternate spellings such as /var and /private/var. *)
  List.exists contains temp_dir_roots
  || List.exists (fun root -> contains (physical_path root)) temp_dir_roots

let resolved_base_escapes_temp_request requested resolved =
  not (String.equal requested resolved)
  && is_temp_scratch_dir requested && not (is_temp_scratch_dir resolved)

let keep_runtime_base_path_inside_request base_path resolved =
  match resolved with
  | resolved when resolved_base_escapes_temp_request base_path resolved ->
      Log.Backend.error
        "task-351 guard: keeping scratch base %s for temp-dir request"
        base_path;
      base_path
  | resolved -> resolved

type base_path_source =
  | Explicit of string
  | Ambient of string

let ambient_base_path path =
  keep_runtime_base_path_inside_request path (resolve_ambient ~report:false path)

let runtime_base_path = function
  | Explicit path -> keep_runtime_base_path_inside_request path (resolve_requested_base_path path)
  | Ambient path -> ambient_base_path path

(* ============================================ *)
(* Backend creation                             *)
(* ============================================ *)

(* A filesystem path segment for a logical name.

   Replacing every unsafe character with '-' folded distinct names onto one
   path: "a.b", "a/b" and "a b" all became "a-b", so two keepers wrote the same
   file (#24342). Case folded too, on the case-insensitive filesystems this
   runs on. And nothing bounded the length, so a name past the 255-byte
   component limit produced a path the OS rejects (#24343).

   A name that is already a safe, short, lowercase segment maps to itself --
   which is every name in this workspace, so paths do not move. Anything else
   carries a 64-bit digest prefix of the exact name. This distinguishes the
   known folding collisions while keeping accidental collisions unlikely. *)
let namespace_segment_max_length = 96

let namespace_segment_is_canonical name =
  name <> ""
  && String.length name <= namespace_segment_max_length
  && String.for_all
       (fun c ->
         (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-' || c = '_')
       name

let sanitize_namespace_segment name =
  if namespace_segment_is_canonical name
  then name
  else (
    let buf = Buffer.create (String.length name) in
    String.iter
      (fun c ->
        let is_safe =
          (c >= 'a' && c <= 'z')
          || (c >= 'A' && c <= 'Z')
          || (c >= '0' && c <= '9')
          || c = '-'
          || c = '_'
        in
        Buffer.add_char buf (if is_safe then c else '-'))
      name;
    let folded = Buffer.contents buf in
    let head =
      if String.length folded > namespace_segment_max_length
      then String.sub folded 0 namespace_segment_max_length
      else folded
    in
    let digest = String.sub Agent_core_sha256.(digest_string name |> to_hex) 0 16 in
    if head = "" then "x-" ^ digest else head ^ "-" ^ digest)

let backend_config_of_directory directory =
  { Backend_types.base_path = directory; node_id = Backend_types.generate_node_id () }

let backend_config_for base_path =
  backend_config_of_directory (Common.masc_dir_from_base_path ~base_path)

let memory_backend_fallback (cfg : Backend_types.config) =
  Memory (Backend.Memory.get_or_create ~base_path:cfg.Backend_types.base_path)

let create_backend_on filesystem cfg =
  let filesystem_fallback reason =
    Log.Backend.warn "%s Falling back to Memory backend." reason;
    Ok (memory_backend_fallback cfg)
  in
  let fs_usable fs =
    try
      ignore (Eio.Path.kind ~follow:true fs);
      true
    with
    | Stdlib.Effect.Unhandled _ -> false
  in
  match filesystem with
  | Some fs when fs_usable fs ->
      Ok (FileSystem (Backend.FileSystem.create ~fs cfg))
  | Some _fs ->
      (* Tests sometimes inherit a stale Fs_compat handle from a previous
         Eio_main.run. Using it outside an active Eio scheduler explodes
         with Effect.Unhandled, so prefer the shared Memory fallback. *)
      filesystem_fallback "Stale Eio fs context for FileSystem backend;"
  | None ->
      (* No Eio fs context available (e.g., test without Fs_compat.set_fs).
         Fall back to shared Memory backend for the same base path. *)
      filesystem_fallback "No Eio fs context for FileSystem backend;"

let create_backend cfg = create_backend_on (Fs_compat.get_fs_opt ()) cfg

let backend_name_of_storage = function
  | Memory _ -> "Memory"
  | FileSystem _ -> "FileSystem"

let config_for ~workspace_path ~base_path ~backend_config ~make_backend =
  let backend = make_backend backend_config in
  { base_path; workspace_path; lock_expiry_minutes = 2; backend_config; backend }

(* Keep both directories open through cleanup. A moved or unlinked directory
   cannot give its inode to another while its descriptor is held. Only the
   private child is removed recursively. The OS temp parent can be shared. *)
module Scratch = struct
  let identity path (st : Unix.stats) : Fs_compat.cleanup_directory =
    if st.st_kind <> Unix.S_DIR || st.st_uid <> Unix.getuid () || st.st_perm land 0o022 <> 0
    then failwith ("expected a private scratch directory: " ^ path);
    { path; device = st.st_dev; inode = st.st_ino; owner_uid = st.st_uid
    ; permissions = st.st_perm }

  let require_current (dir : Fs_compat.cleanup_directory) =
    if identity dir.path (Unix.lstat dir.path) <> dir then
      failwith ("scratch directory replaced: " ^ dir.path)

  let with_new_directory ~parent ~release f =
    let path = Filename.temp_dir ~temp_dir:parent ~perms:0o700 "masc-scratch-" "" in
    let created = identity path (Unix.lstat path) in
    match Unix.openfile path [Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 with
    | exception exn ->
        let bt = Printexc.get_raw_backtrace () in
        require_current created;
        Unix.rmdir path;
        Printexc.raise_with_backtrace exn bt
    | fd ->
        Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
          let held = identity path (Unix.fstat fd) in
          if held <> created then failwith ("scratch directory changed on open: " ^ path);
          require_current held;
          let cleanup () = Eio.Cancel.protect (fun () -> release held) in
          match f held with
          | result -> cleanup (); result
          | exception exn ->
              let bt = Printexc.get_raw_backtrace () in
              (* In particular, a nonempty parent after a refused child
                 removal must not hide the refusal or a cancellation. *)
              (try cleanup () with
               | (Failure _ | Unix.Unix_error _ | Sys_error _) as error ->
                   Log.Workspace.warn "Cannot clean scratch directory %s: %s"
                     held.path (Printexc.to_string error));
              Printexc.raise_with_backtrace exn bt)

  let with_directory ~parent f =
    let remove_empty (dir : Fs_compat.cleanup_directory) =
      require_current dir;
      Unix.rmdir dir.path
    in
    with_new_directory ~parent ~release:remove_empty (fun root ->
      let release child =
        match Fs_compat.Systhread_host.run ~label:"scratch-workspace-cleanup"
                (fun () -> Fs_compat.remove_owned_tree [ root; child ]) with
        | Ok () -> ()
        | Error message -> failwith message
      in
      with_new_directory ~parent:root.path ~release (fun child -> f child.path))
end

let with_scratch_config ?temp_dir ~fs f =
  let parent =
    match temp_dir with
    | Some path -> path
    | None -> Filename.get_temp_dir_name ()
  in
  let parent = Unix.realpath parent |> Env_config_core.base_path_prod_guard in
  Scratch.with_directory ~parent (fun base_path ->
    let make_backend (cfg : Backend_types.config) =
      (* A benchmark that cannot open its own store must fail here.
         Never fall back to the process-wide Memory table. *)
      Eio.Path.mkdir ~perm:0o700 Eio.Path.(fs / cfg.base_path);
      FileSystem (Backend.FileSystem.create ~fs cfg)
    in
    let backend_config = backend_config_for base_path in
    f (config_for ~workspace_path:base_path ~base_path ~backend_config ~make_backend))

let build_default_config ?(on_backend_ready = fun _ -> ())
    ~base_path ~backend_config ~filesystem workspace_path =
  let make_backend cfg =
    match create_backend_on filesystem cfg with
    | Ok backend ->
        Log.Backend.debug "Backend initialized: %s" (backend_name_of_storage backend);
        on_backend_ready backend;
        backend
    | Error e ->
        Log.Backend.warn "Backend init failed (%s). Falling back to Memory."
          (Backend_types.show_error e);
        memory_backend_fallback cfg
  in
  config_for ~workspace_path ~base_path ~backend_config ~make_backend

module Config_cache = struct
  module Fs = struct
    type t = Eio.Fs.dir_ty Eio.Path.t
    let equal = ( == )
    (* The directory implementation can contain mutable state. *)
    let hash (_, path) = String.hash path
  end
  module Stores = Ephemeron.K2.Make (Fs) (String)
  module Views = Ephemeron.K2.Make (String) (String)

  type slot =
    { fs : Fs.t
    ; directory : string
    ; gate : Cross_context_mutex.t
    ; mutable ready : config option
    ; views : config Views.t
    }

  let stores = Stores.create 0
  let mutex = Stdlib.Mutex.create ()

  let reset () = Stdlib.Mutex.protect mutex (fun () -> Stores.clear stores)

  (* No filesystem or callback under this mutex. A slot owns both keys
     during setup. Afterwards the backend holds the exact directory string
     and the installed capability stays live in Fs_compat. *)
  let slot fs directory =
    let key = fs, directory in
    Stdlib.Mutex.protect mutex (fun () ->
      match Stores.find_opt stores key with
      | Some owner -> owner
      | None ->
          let owner =
            { fs; directory; gate = Cross_context_mutex.create ()
            ; ready = None; views = Views.create 0 }
          in
          Stores.add stores key owner;
          owner)

  let view owner (store : config) ~base_path ~workspace_path =
    if String.equal workspace_path store.workspace_path
       && String.equal base_path store.base_path
    then store
    else
      let key = base_path, workspace_path in
      match Views.find_opt owner.views key with
      | Some config -> config
      | None ->
          let config = { store with base_path; workspace_path } in
          Views.add owner.views key config;
          config

  let get fs ~base_path ~workspace_path =
    let owner = slot fs (Common.masc_dir_from_base_path ~base_path) in
    (* Only callers of this store wait through its Eio setup. Reset removes
       the slot itself, so an older build cannot publish to a newer one. *)
    Cross_context_mutex.with_lock owner.gate (fun () ->
      match owner.ready with
      | Some store -> view owner store ~base_path ~workspace_path
      | None ->
          let backend_config = backend_config_of_directory owner.directory in
          let store =
            build_default_config ~base_path ~backend_config ~filesystem:(Some owner.fs) base_path
          in
          match store.backend with
          | Memory _ -> { store with workspace_path }
          | FileSystem _ ->
              owner.ready <- Some store;
              view owner store ~base_path ~workspace_path)
end

let reset_default_config_cache = Config_cache.reset

let default_config workspace_path =
  let base_path = ambient_base_path workspace_path in
  let config =
    match Fs_compat.get_fs_opt () with
    | Some fs when Fs_compat.execution_context () = Fs_compat.Eio_fiber ->
        Config_cache.get fs ~base_path ~workspace_path
    | filesystem ->
        (* A global capability may still be installed on a system thread.
           Probe that caller's capabilities without waiting on a fiber
           whose setup may itself need this worker. *)
        let backend_config = backend_config_for base_path in
        build_default_config ~base_path ~backend_config ~filesystem workspace_path
  in
  (* A cold build can yield while a different test selects its own root. *)
  adopt_for_test_executable config.base_path;
  config

(** Create config bypassing the {!default_config} cache; a test executable
    adopts the resolved path.
    [on_backend_ready] is called after backend creation, allowing callers
    to initialize dependent systems (e.g., Board) without Workspace depending on them. *)
let default_config_uncached ?on_backend_ready workspace_path =
  let base_path = runtime_base_path (Ambient workspace_path) in
  adopt_for_test_executable base_path;
  let filesystem = Fs_compat.get_fs_opt () in
  let backend_config = backend_config_for base_path in
  build_default_config ?on_backend_ready ~base_path ~backend_config ~filesystem workspace_path

(* ============================================ *)
(* Path utilities                               *)
