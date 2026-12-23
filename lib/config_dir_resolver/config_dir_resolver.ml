(** SSOT for config filenames documented in [docs/TOML-RELOAD-MATRIX.md].
    Consumed by the resolver here and by config loaders elsewhere in the
    codebase. Issue #8414. *)
let runtime_toml_filename = "runtime.toml"
let candle_toml_filename = "candle.toml"
let places_toml_filename = "places.toml"

type source =
  | Local_masc
  | Missing

type status =
  | Ready
  | Warn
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
  base_path : string option;
}

let existing_dir = Env_config_core.existing_dir
let existing_file = Env_config_core.existing_file

let initial_env_home = Sys.getenv_opt "HOME" |> String_util.option_trim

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
  | Local_masc -> "local_masc"
  | Missing -> "missing"

let status_to_string = function
  | Ready -> "ready"
  | Warn -> "warn"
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

let path_from_local_masc (inputs : inputs) =
  match String_util.option_trim inputs.base_path with
  | None -> None
  | Some base_path ->
      let candidate = base_path_config_root ~cwd:inputs.cwd base_path in
      if config_signature_exists candidate then Some candidate else None

let default_missing_root (inputs : inputs) =
  match String_util.option_trim inputs.base_path with
  | Some base_path -> base_path_config_root ~cwd:inputs.cwd base_path
  | None ->
      let cwd = absolute_path_from ~cwd:inputs.cwd inputs.cwd in
      Filename.concat (Common.masc_dir_from_base_path ~base_path:cwd) "config"

let config_root_resolution (inputs : inputs) =
  let missing path warnings =
    ({ path; exists = false; source = Missing }, warnings)
  in
  match path_from_local_masc inputs with
  | Some path -> ({ path; exists = true; source = Local_masc }, [])
  | None ->
      let path = default_missing_root inputs in
      missing path
        [
          Printf.sprintf
            "Unable to resolve config directory; initialize the base-path config root: %s"
            path;
        ]

let child_item (root : path_item) name =
  let path = Filename.concat root.path name in
  let exists = root.exists && existing_dir path in
  { path; exists; source = root.source }

let inputs_from_env () =
  let cwd = current_working_dir () in
  (* The adopted workspace (else the recorded default) holds the config root.
     Resolve a relative workspace against the process cwd once, before using
     it as the anchor. *)
  let cwd, base_path = match (Host_config.from_env ()).base_path with
    | None -> cwd, None
    | Some base_path ->
      let base_path = resolve_workspace_base_path ~cwd base_path in
      base_path, Some base_path in
  {
    cwd;
    executable_name = Sys.executable_name;
    base_path;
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
    | Missing -> Missing_status
    | Local_masc -> if warnings = [] then Ready else Warn
  in
  {
    status;
    warnings;
    config_root;
    prompts;
    keepers;
  }

(* A resolution is kept with the workspace the process had adopted when it was
   read. Adopting another workspace makes it stale without a [reset]. *)
type cache_state = {
  generation : int;
  resolution : (string option * resolution) option;
}

let cached_resolution = Atomic.make { generation = 0; resolution = None }

let rec resolve_from read_inputs =
  let observed = Atomic.get cached_resolution in
  let adopted = Adopted_workspace.root () in
  match observed.resolution with
  | Some (read_for, r) when Option.equal String.equal read_for adopted -> r
  | Some _ | None ->
      let r = resolve_with (read_inputs ()) in
      if Atomic.compare_and_set cached_resolution observed
           { observed with resolution = Some (adopted, r) }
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

let identity_dir () =
  Filename.concat (resolve ()).config_root.path Common.identity_dirname

let identity_overrides_dir () =
  Filename.concat (resolve ()).config_root.path Common.identity_overrides_dirname

let identity_client_setup_dir () =
  Filename.concat (resolve ()).config_root.path Common.identity_client_setup_dirname

(* Same standing as [tools_dir] and [mcp_dir]: created on demand by
   [Managed_asset_sync.Themes], kept out of the diagnostics record. *)
let themes_dir () =
  Filename.concat (resolve ()).config_root.path "themes"

let inputs_for_base_path ~base_path =
  let base_path =
    resolve_workspace_base_path ~cwd:(current_working_dir ()) base_path
  in
  {
    cwd = base_path;
    executable_name = Sys.executable_name;
    base_path = Some base_path;
  }

let resolve_for_base_path ~base_path =
  resolve_with (inputs_for_base_path ~base_path)

let config_root_path_for_base_path ~base_path =
  let base_path =
    resolve_workspace_base_path ~cwd:(current_working_dir ()) base_path
  in
  base_path_config_root ~cwd:base_path base_path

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
    path. The message answers "which config is active right now?"; downstream
    tooling should read it instead of guessing. *)
let log_resolution ?(context = "ConfigDir") () =
  let resolution = resolve () in
  let item = resolution.config_root in
  let source = source_to_string item.source in
  let signature = Printf.sprintf "source=%s path=%s" source item.path in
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

let operator_dirname = "operator"

let operator_dir ~base_path = Filename.concat (masc_root ~base_path) operator_dirname

let places_toml_path_for_base_path ~base_path =
  Filename.concat (operator_dir ~base_path) places_toml_filename

let operator_context_json_filename = "operator_context.json"

let operator_context_json_path_for_base_path ~base_path =
  Filename.concat (operator_dir ~base_path) operator_context_json_filename
;;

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

let locks_dirname = Storage_lock_path.directory_name

let locks_dir ~base_path =
  Filename.concat (masc_root ~base_path) locks_dirname

let config_patch_lock_path ~base_path =
  Filename.concat (locks_dir ~base_path) Storage_lock_path.config_patch_name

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
