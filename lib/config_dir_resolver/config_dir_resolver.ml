(** SSOT for config filenames documented in [docs/TOML-RELOAD-MATRIX.md].
    Consumed by the resolver here and by config loaders elsewhere in the
    codebase. Issue #8414. *)
let runtime_toml_filename = "runtime.toml"
let candle_toml_filename = "candle.toml"

type source =
  | Env
  | Local_masc
  | Invalid_env
  | Missing

type status =
  | Ready
  | Warn
  | Invalid_env_status
  | Missing_status

type path_item = {
  path : string;
  exists : bool;
  source : source;
}

type resolution = {
  status : status;
  warnings : string list;
  config_root : path_item;
  prompts : path_item;
  keepers : path_item;
}

type inputs = {
  cwd : string;
  executable_name : string;
  env_base_path : string option;
  env_config_dir : string option;
}

let trim_opt = Env_config_core.trim_opt
let existing_dir = Env_config_core.existing_dir
let existing_file = Env_config_core.existing_file

(* Typed test-mode predicate.
   Replaces the ad-hoc [test_]-prefix substring classifier with
   the typed [Host_config.test_mode_kind] surface.  The previous helper
   accepted an arbitrary executable name argument but every caller
   passed [Sys.executable_name] — the typed surface always reads the
   current binary so the parameter is dropped.  See
   [test_host_config_resolution] for the typed test-mode behavior. *)
let running_under_test_executable () =
  Host_config.is_test_mode
    (Host_config.host ()).test_mode

let test_config_path_override_env = "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE"

let allow_inherited_test_config_paths () =
  Env_config_core.get_bool ~default:false
    test_config_path_override_env

(* Startup publishes the admitted canonical owner in MASC_BASE_PATH.
   Configuration IO follows that owner. *)
let effective_env_base_path () =
  match Env_config_core.raw_value_opt Env_config_core.base_path_env_key |> trim_opt with
  | Some path -> Some (Env_config_core.normalize_masc_base_path_input path)
  | None -> (Host_config.from_env ()).base_path

let initial_env_base_path = effective_env_base_path ()
let initial_env_config_dir = (Host_config.from_env ()).config_dir
let initial_env_home = Sys.getenv_opt "HOME" |> trim_opt

let sanitize_inherited_test_env_opt ~running_under_test_executable ~allow_inherited
    ~initial ~current =
  if running_under_test_executable && not allow_inherited then
    match current, initial with
    | Some current_value, Some initial_value
      when String.equal current_value initial_value -> None
    | _ -> current
  else
    current

let path_equal_or_under ~parent path =
  String.equal path parent
  || (not (String.equal parent "/")
     && String.starts_with ~prefix:(parent ^ "/") path)
  || (String.equal parent "/" && String.starts_with ~prefix:"/" path)

let sanitize_inherited_test_base_path_opt ~running_under_test_executable
    ~allow_inherited ~initial ~current ~home =
  if running_under_test_executable && not allow_inherited then
    match current, initial, home with
    | Some current_value, Some initial_value, Some home
      when String.equal current_value initial_value ->
        let current_base =
          Env_config_core.normalize_masc_base_path_input current_value
        in
        let home_base = Env_config_core.normalize_masc_base_path_input home in
        if home_base <> "" && path_equal_or_under ~parent:home_base current_base
        then None
        else current
    | _ -> current
  else
    current

let current_env_config_dir_opt () =
  sanitize_inherited_test_env_opt
    ~running_under_test_executable:
      (running_under_test_executable ())
    ~allow_inherited:(allow_inherited_test_config_paths ())
    ~initial:initial_env_config_dir
    ~current:((Host_config.from_env ()).config_dir)

let current_env_base_path_opt () =
  sanitize_inherited_test_base_path_opt
    ~running_under_test_executable:
      (running_under_test_executable ())
    (* No knob. A test executable never inherits a base path from the shell:
       the one thing that switch could buy is the one thing that costs a live
       workspace. *)
    ~allow_inherited:false
    ~initial:initial_env_base_path
    ~current:(effective_env_base_path ())
    ~home:initial_env_home

let fallback_cwd_from_env () =
  let host = Host_config.from_env () in
  match host.base_path with
  | Some base_path when not (Filename.is_relative base_path) -> base_path
  | _ ->
    (match host.home with
     | Some home when not (Filename.is_relative home) -> home
     | _ -> Filename.get_temp_dir_name ())

let pinned_working_dir : string option Atomic.t = Atomic.make None

(* The pin must equal the directory the server changed into, byte for byte,
   so the path is kept as given. *)
let pin_working_dir path =
  if path = "" then Atomic.set pinned_working_dir None
  else Atomic.set pinned_working_dir (Some path)

let current_working_dir () =
  match Atomic.get pinned_working_dir with
  | Some cwd -> cwd
  | None ->
    (try Sys.getcwd () with
     | Sys_error _ -> fallback_cwd_from_env ())

let base_path_or_cwd () =
  match (Host_config.from_env ()).base_path with
  | Some path when Filename.is_relative path ->
    Filename.concat (current_working_dir ()) path
  | Some path -> path
  | None -> current_working_dir ()

(** Prefer [absolute_path_from ~cwd] when the caller has an explicit anchor.
    [absolute_path] falls back to the process cwd via [current_working_dir]. *)
let absolute_path path =
  if Filename.is_relative path then Filename.concat (current_working_dir ()) path
  else path

(** Resolve [path] relative to an explicit [cwd]. Absolute paths are returned
    verbatim; this keeps the caller's anchor as the SSOT. *)
let absolute_path_from ~cwd path =
  if Filename.is_relative path then Filename.concat cwd path else path

type canonical_base_path_error =
  | Empty_after_normalization
  | Could_not_derive_absolute of { input : string }

let canonical_base_path_error_to_string = function
  | Empty_after_normalization -> "path is empty after normalization"
  | Could_not_derive_absolute { input } ->
    Printf.sprintf "could not derive an absolute path from %S" input
;;

let canonical_base_path raw =
  let normalized = Env_config_core.normalize_masc_base_path_input raw in
  if String.equal normalized ""
  then Error Empty_after_normalization
  else
    let absolute = absolute_path normalized in
    let canonical = Env_config_core.normalize_masc_base_path_input absolute in
    if String.equal canonical "" || Filename.is_relative canonical
    then Error (Could_not_derive_absolute { input = raw })
    else Ok canonical
;;

let source_to_string = function
  | Env -> "env"
  | Local_masc -> "local_masc"
  | Invalid_env -> "invalid_env"
  | Missing -> "missing"

let status_to_string = function
  | Ready -> "ready"
  | Warn -> "warn"
  | Invalid_env_status -> "invalid_env"
  | Missing_status -> "missing"

let item_to_json (item : path_item) =
  `Assoc
    [
      ("path", `String item.path);
      ("exists", `Bool item.exists);
      ("source", `String (source_to_string item.source));
    ]

let to_json (resolution : resolution) =
  `Assoc
    [
      ("status", `String (status_to_string resolution.status));
      ( "warnings",
        `List (List.map (fun warning -> `String warning) resolution.warnings) );
      ("config_root", item_to_json resolution.config_root);
      ("prompts", item_to_json resolution.prompts);
      ("keepers", item_to_json resolution.keepers);
    ]

let config_signature_exists config_dir =
  let runtime_toml = Filename.concat config_dir runtime_toml_filename in
  let prompts = Filename.concat config_dir "prompts" in
  let keepers = Filename.concat config_dir Common.keepers_runtime_dirname in
  existing_dir config_dir
  && (existing_file runtime_toml
     || existing_dir prompts || existing_dir keepers)

let config_dirname = "config"

let resolve_workspace_base_path ~cwd base_path =
  base_path
  |> Env_config_core.normalize_masc_base_path_input
  |> absolute_path_from ~cwd

let base_path_config_root ~cwd base_path =
  let base_path = resolve_workspace_base_path ~cwd base_path in
  Filename.concat (Common.masc_dir_from_base_path ~base_path) config_dirname

let environment_for_workspace ~cwd ~base_path ~env =
  let base_path = resolve_workspace_base_path ~cwd base_path in
  let inherited =
    Array.to_list env
    |> List.filter (fun entry ->
      let key = match String.index_opt entry '=' with
        | None -> entry
        | Some index -> String.sub entry 0 index
      in
      not (List.mem key [Env_config_core.base_path_env_key; Env_config_core.config_dir_env_key]))
  in
  Array.of_list (inherited @
    [ "MASC_BASE_PATH=" ^ base_path
    ; "MASC_CONFIG_DIR=" ^ base_path_config_root ~cwd base_path
    ])

let path_from_local_masc (inputs : inputs) =
  match trim_opt inputs.env_base_path with
  | None -> None
  | Some base_path ->
      let candidate = base_path_config_root ~cwd:inputs.cwd base_path in
      if config_signature_exists candidate then Some candidate else None

let default_missing_root (inputs : inputs) =
  match trim_opt inputs.env_base_path with
  | Some base_path -> base_path_config_root ~cwd:inputs.cwd base_path
  | None ->
      let cwd = absolute_path_from ~cwd:inputs.cwd inputs.cwd in
      Filename.concat (Common.masc_dir_from_base_path ~base_path:cwd) "config"

let config_root_resolution (inputs : inputs) =
  let missing path warnings =
    ({ path; exists = false; source = Missing }, warnings)
  in
  match trim_opt inputs.env_config_dir with
  | Some raw ->
      let path = absolute_path_from ~cwd:inputs.cwd raw in
      if existing_dir path then
        ( { path; exists = true; source = Env },
          [] )
      else
        ( { path; exists = false; source = Invalid_env },
          [ Printf.sprintf
              "MASC_CONFIG_DIR is set but does not point to a directory: %s"
              path ] )
  | None ->
      match path_from_local_masc inputs with
      | Some path -> ({ path; exists = true; source = Local_masc }, [])
      | None ->
          let path = default_missing_root inputs in
          missing path
            [
              Printf.sprintf
                "Unable to resolve config directory; set MASC_CONFIG_DIR or initialize the base-path config root: %s"
                path;
            ]

let child_item (root : path_item) name =
  let path = Filename.concat root.path name in
  let exists = root.exists && existing_dir path in
  { path; exists; source = root.source }

let inputs_from_env () =
  let cwd = current_working_dir () in
  (* An explicit workspace anchors relative config overrides for both global
     readers and resolve_for_base_path writers. Resolve a relative workspace
     against the process cwd once, before using it as that shared anchor. *)
  let cwd, env_base_path = match current_env_base_path_opt () with
    | None -> cwd, None
    | Some base_path ->
      let base_path = resolve_workspace_base_path ~cwd base_path in
      base_path, Some base_path in
  {
    cwd;
    executable_name = Sys.executable_name;
    env_base_path;
    env_config_dir = current_env_config_dir_opt ();
  }

let resolve_with inputs =
  let config_root, root_warnings = config_root_resolution inputs in
  let prompts = child_item config_root "prompts" in
  let keepers = child_item config_root "keepers" in
  let missing_child_warnings =
    [ ("prompts", prompts.exists)
    ; ("keepers", keepers.exists)
    ]
    |> List.filter_map (fun (label, exists) ->
           if exists then None
           else
             Some
               (Printf.sprintf "Resolved config child is missing: %s" label))
  in
  let warnings =
    root_warnings @ missing_child_warnings
  in
  let status =
    match config_root.source with
    | Invalid_env -> Invalid_env_status
    | Missing -> Missing_status
    | Env | Local_masc ->
        if warnings = [] then Ready else Warn
  in
  {
    status;
    warnings;
    config_root;
    prompts;
    keepers;
  }

type cache_state = { generation : int; resolution : resolution option }

let cached_resolution = Atomic.make { generation = 0; resolution = None }

let rec resolve_from read_inputs =
  let observed = Atomic.get cached_resolution in
  match observed.resolution with
  | Some r -> r
  | None ->
      let r = resolve_with (read_inputs ()) in
      if Atomic.compare_and_set cached_resolution observed { observed with resolution = Some r }
      then r
      else resolve_from read_inputs

let resolve () = resolve_from inputs_from_env

(* The pinned working directory is a fact about the process (the server's
   chdir), not a cached reading of the environment, so it survives [reset].
   Server startup pins before its config bootstrap resets the resolution. *)
let reset () =
  Atomic_util.update cached_resolution (fun previous ->
    { generation = previous.generation + 1; resolution = None })

module For_testing = struct
  let resolve_from = resolve_from
end

let prompts_dir () =
  (resolve ()).prompts.path

let keepers_dir () =
  (resolve ()).keepers.path

(* Not part of [resolution]: the diagnostics record (and its JSON
   projection) reports the children whose absence warns on boot, and the
   tools directory is created on demand by the asset sync instead. *)
let tools_dir () =
  Filename.concat (resolve ()).config_root.path "tools"

(* Same standing as [tools_dir]: created on demand by the asset sync, kept
   out of the diagnostics record. *)
let mcp_dir () =
  Filename.concat (resolve ()).config_root.path "mcp"

let inputs_for_base_path ~base_path =
  let base_path =
    resolve_workspace_base_path ~cwd:(current_working_dir ()) base_path
  in
  {
    cwd = base_path;
    executable_name = Sys.executable_name;
    env_base_path = Some base_path;
    env_config_dir = current_env_config_dir_opt ();
  }

let resolve_for_base_path ~base_path =
  resolve_with (inputs_for_base_path ~base_path)

let config_root_path_for_base_path ~base_path =
  let base_path =
    resolve_workspace_base_path ~cwd:(current_working_dir ()) base_path
  in
  match trim_opt (current_env_config_dir_opt ()) with
  | Some raw -> absolute_path_from ~cwd:base_path raw
  | None -> base_path_config_root ~cwd:base_path base_path

let keepers_dir_in_config_root ~config_root =
  Filename.concat config_root "keepers"

let keepers_dir_for_base_path ~base_path =
  keepers_dir_in_config_root
    ~config_root:(config_root_path_for_base_path ~base_path)

let prompts_dir_for_base_path ~base_path =
  Filename.concat (config_root_path_for_base_path ~base_path) "prompts"

let runtime_toml_path_for_base_path ~base_path =
  Filename.concat
    (config_root_path_for_base_path ~base_path)
    runtime_toml_filename

let candle_toml_path_for_base_path ~base_path =
  Filename.concat
    (config_root_path_for_base_path ~base_path)
    candle_toml_filename

let keeper_toml_suffix = ".toml"
let keeper_toml_filename name = name ^ keeper_toml_suffix

let keeper_toml_path_in_config_root ~config_root name =
  Filename.concat
    (keepers_dir_in_config_root ~config_root)
    (keeper_toml_filename name)

let keeper_toml_path_for_base_path ~base_path name =
  keeper_toml_path_in_config_root
    ~config_root:(config_root_path_for_base_path ~base_path)
    name

let keeper_toml_path_opt_for_base_path ~base_path name =
  let path = keeper_toml_path_for_base_path ~base_path name in
  if existing_file path then Some path else None

let warnings () =
  (resolve ()).warnings

let last_logged_signature : string option Atomic.t = Atomic.make None

let rec claim_new_signature cell signature =
  let previous = Atomic.get cell in
  if previous = Some signature
  then false
  else if Atomic.compare_and_set cell previous (Some signature)
  then true
  else claim_new_signature cell signature

let log_warnings ?(context = "ConfigDir") () =
  let resolution = resolve () in
  let signature =
    String.concat "\n"
      ((status_to_string resolution.status) :: resolution.warnings)
  in
  if resolution.warnings <> []
     && claim_new_signature last_logged_signature signature
  then begin
    List.iter (fun warning ->
        Log.Config.warn "[%s] %s" context warning)
      resolution.warnings
  end

(* Track the last resolution signature we info-logged so startup banner is
   idempotent across repeated [log_resolution] calls (bootstrap + per-query). *)
let last_logged_resolution_signature : string option Atomic.t = Atomic.make None

(** Emit a single info-level line stating the resolved config root source and
    path. When [MASC_CONFIG_DIR] is set, also note whether a [<base_path>/.masc/config]
    overlay is being silently shadowed — this is a footgun operators commonly
    hit when they write to an overlay and then wonder why changes are ignored.

    The message is a SSOT surface for "which config is actually active right
    now?"; downstream tooling should read it instead of re-guessing via env
    vars. *)
let log_resolution ?(context = "ConfigDir") () =
  let inputs = inputs_from_env () in
  let resolution = resolve () in
  let item = resolution.config_root in
  let source = source_to_string item.source in
  let shadow_note =
    match item.source with
    | Env ->
      (match path_from_local_masc inputs with
       | Some overlay_path when overlay_path <> item.path ->
         Printf.sprintf
           " (MASC_CONFIG_DIR shadows local_masc overlay at %s; \
            unset MASC_CONFIG_DIR to prefer the overlay)"
           overlay_path
       | _ -> "")
    | Local_masc | Invalid_env | Missing -> ""
  in
  let signature =
    Printf.sprintf "source=%s path=%s%s" source item.path shadow_note
  in
  if claim_new_signature last_logged_resolution_signature signature
  then Log.Config.info "[%s] resolved: %s" context signature

(* .masc/<sub> sub-directory accessors.

   Layout SSOT: callers stop computing base_path plus .masc child paths
   and instead route through these helpers. The directory structure decision
   ([auth], [credentials], [repos], etc.) lives in this single module
   so that future relocations need a single edit + a CI gate to enforce. *)

let masc_root ~base_path =
  Common.masc_dir_from_base_path ~base_path

let auth_dir ~base_path =
  Common.auth_dir_from_base_path ~base_path

let credentials_dirname = "credentials"

let credentials_dir ~base_path =
  Filename.concat (masc_root ~base_path) credentials_dirname

let runtime_dirname = "runtime"

let repos_dirname = "repos"

let repos_dir ~base_path = Filename.concat (masc_root ~base_path) repos_dirname

(* Base-path-relative, because Repo_manager stores repository.local_path
   relative and resolves it later: Repo_store.local_path does
   [Filename.concat base_path repo.local_path]. An absolute [repos_dir] would
   be resolved a second time. *)
let repos_relative_path ~id = Filename.concat (Filename.concat Common.masc_dirname repos_dirname) id

let tmp_dirname = "tmp"

let tmp_dir ~base_path =
  Filename.concat (masc_root ~base_path) tmp_dirname

let locks_dirname = "locks"

let locks_dir ~base_path =
  Filename.concat (masc_root ~base_path) locks_dirname

let packages_dirname = "packages"

let packages_dir ~base_path =
  Filename.concat (masc_root ~base_path) packages_dirname

let constitution_dirname = "constitution"

let constitution_dir ~base_path =
  Filename.concat (masc_root ~base_path) constitution_dirname

let microvm_dirname = "microvm"

let microvm_shim_dir ~base_path =
  Filename.concat (Filename.concat (masc_root ~base_path) microvm_dirname) "shim"

let microvm_shim_config_dir ~base_path =
  Filename.concat (Filename.concat (masc_root ~base_path) microvm_dirname) "shim-config"

let microvm_identity_dir ~base_path ~backend =
  Filename.concat (Filename.concat (Filename.concat (masc_root ~base_path) microvm_dirname) "identity") backend

let microvm_agent_socket_dir ~base_path =
  Filename.concat (Filename.concat (masc_root ~base_path) microvm_dirname) "agent"

let wiki_dirname = "wiki"
let wiki_dir ~base_path = Filename.concat (masc_root ~base_path) wiki_dirname

let event_queue_bulk_backups_dir ~base_path =
  Filename.concat (masc_root ~base_path) "event-queue-bulk-backups"

let repositories_toml_basename = "repositories.toml"

let repositories_toml_path ~base_path =
  Filename.concat (masc_root ~base_path)
    (Filename.concat "config" repositories_toml_basename)
