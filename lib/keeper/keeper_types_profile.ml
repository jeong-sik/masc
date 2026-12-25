(** Keeper_types_profile — keeper config and prompt loading.

    Extracted from keeper_types.ml to reduce file size.
    Depends only on Keeper_config (no Keeper_types dependency).

    TOML parsing, loading, and merging live in
    [Keeper_types_profile_toml] (included below). *)

include Keeper_config

include Keeper_types_profile_sandbox

type 'a context = {
  config: Workspace.config;
  agent_name: string;
  sw: Eio.Switch.t;
  clock: 'a Eio.Time.clock;
  proc_mgr: Eio_unix.Process.mgr_ty Eio.Resource.t option;
  net: [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option;
  publication_recovery_provider:
    Keeper_publication_recovery_availability.provider;
}

type tool_result = Tool_result.result

let tool_result_ok ?(tool_name = "") body : tool_result =
  Tool_result.make_ok
    ~tool_name
    ~start_time:(Tool_timing.start ())
    ~data:(`String body)
    ()
;;

let tool_result_ok_data ?(tool_name = "") data : tool_result =
  Tool_result.make_ok
    ~tool_name
    ~start_time:(Tool_timing.start ())
    ~data
    ()
;;

(* [class_] is required, matching [Tool_result.error] one layer down. It used
   to default to [Runtime_failure], which meant 80 of the 83 call sites said
   "this tool crashed" without anyone deciding that. Argument validation and
   not-found both arrived as faults, and [Tool_bridge] lowers a fault to
   [Unknown] rather than [Deterministic] -- so an agent retried calls that
   could never succeed. A default here undid a required argument there. *)
let tool_result_error
      ?(tool_name = "")
      ~class_
      body
  : tool_result
  =
  Tool_result.make_err
    ~tool_name
    ~class_
    ~start_time:(Tool_timing.start ())
    ~data:(`String body)
    body
;;

(* [effect_disposition] is passed through as given. Left out, the failure
   reads as [Effect_outcome_unknown] ([Tool_result.make_err]), so a caller
   that knows whether its effect happened says so. *)
let tool_result_error_data
      ?(tool_name = "")
      ?effect_disposition
      ~class_
      data
  : tool_result
  =
  Tool_result.make_err
    ~tool_name
    ~class_
    ~start_time:(Tool_timing.start ())
    ~data
    ?effect_disposition
    (Yojson.Safe.to_string data)
;;

let tool_result_with_tool_name ~tool_name : tool_result -> tool_result = function
  | Tool_result.Completed payload ->
    Tool_result.Completed { payload with tool_name }
  | Tool_result.Deferred payload ->
    Tool_result.Deferred { payload with tool_name }
  | Tool_result.Failed payload -> Tool_result.Failed { payload with tool_name }
;;

let tool_result_body = Tool_result.message
let tool_result_success = Tool_result.is_success

let short_preview ?(max_len = 220) (s : string) : string =
  let s = String.trim s in
  if String.length s <= max_len then s
  else String_util.utf8_prefix ~max_bytes:max_len s ^ "..."

let take = List.take

(* Delegated to Keeper_fs — single fiber-safe ensure_dir implementation. *)
let ensure_dir = Keeper_fs.ensure_dir

(* ── TOML parsing, normalizers, merge, discover ──────────────────── *)
include Keeper_types_profile_toml

let normalize_keeper_group = Keeper_types_profile_defaults.normalize_keeper_group
let normalize_remote_endpoint = Keeper_types_profile_defaults.normalize_remote_endpoint

let default_telemetry_feedback_window_hours =
  Keeper_types_profile_defaults.default_telemetry_feedback_window_hours
;;

let max_telemetry_feedback_window_hours =
  Keeper_types_profile_defaults.max_telemetry_feedback_window_hours
;;

(* ── JSON workspace-seq helpers ───────────────────────────────────────── *)

let operator_todo_placeholder_marker = "OPERATOR_TODO"

let string_has_operator_todo_placeholder value =
  String_util.contains_substring value operator_todo_placeholder_marker
;;

let keeper_profile_defaults_materializable (defaults : keeper_profile_defaults) =
  let has_runtime_identity = Option.is_some defaults.instructions in
  match defaults.activation_mode with
  | Some (Keeper_activation_mode.On_demand | Autonomous) -> true
  | Some Manual | None -> has_runtime_identity
;;

let keeper_toml_path_opt_for_base_path ~base_path name =
  Config_dir_resolver.keeper_toml_path_opt_for_base_path ~base_path name

(* A keeper nothing declares is not configured. This used to load as
   [empty_keeper_profile_defaults], so every reader downstream -- turn
   dispatch, effective meta, autoboot, the fleet scan -- proceeded on a
   profile no file had written (audit F386). *)
let declaration_not_found ~expected_path name =
  Error
    { keeper_path = expected_path
    ; failing_path = expected_path
    ; kind = Declaration_not_found name
    ; detail =
        Printf.sprintf "keeper %s has no declaration at %s" name expected_path
    }

let load_keeper_instructions ~toml_path _name defaults =
  let reject detail =
    Error
      { keeper_path = toml_path
      ; failing_path = toml_path
      ; kind = Parse_error
      ; detail
      }
  in
  match defaults.instructions with
  | Some value when String.trim value = "" ->
    reject "keeper TOML must set a non-empty keeper.instructions"
  | Some value when string_has_operator_todo_placeholder value ->
    reject
      (Printf.sprintf
         "keeper.instructions contains %s placeholder text"
         operator_todo_placeholder_marker)
  | Some _ -> Ok defaults
  | None ->
    (* The TOML is the whole setup. An external instructions file was the
       Persona system's loader (#19978); Persona was hard cut in #27048 and
       the file path outlived it. A keeper with no [keeper.instructions] is
       not configured. *)
    Error
      { keeper_path = toml_path
      ; failing_path = toml_path
      ; kind = Parse_error
      ; detail = "keeper TOML must set a non-empty keeper.instructions"
      }

(* Runtime lookup is by filename, while discovery uses keeper.name. A
   declaration whose two names disagree is indexed under both and refused
   under both: the roster asks by keeper.name and the runtime by filename,
   and each used to get an answer the other could not see (audit F386). The
   per-file loader checks the same agreement (#36427) so /health, boot, and
   snapshot projections cannot disagree on a mismatched file. A name claimed
   by more than one file is refused at the snapshot rather than letting
   directory order pick a winner. *)
let name_mismatch_error ~path ~file_name ~keeper_name =
  Error
    { keeper_path = path
    ; failing_path = path
    ; kind = Invalid_name
    ; detail =
        Printf.sprintf
          "keeper.name %S does not match the file name %S"
          keeper_name
          file_name
    }

type keeper_declaration =
  { declared_group : string option
  ; profile_defaults : (keeper_profile_defaults, keeper_toml_load_error) result
  }

let keeper_declaration_of_profile ~toml_path ~file_name keeper_name defaults =
  if not (String.equal keeper_name file_name)
  then name_mismatch_error ~path:toml_path ~file_name ~keeper_name
  else
    Ok
      { declared_group = defaults.group
      ; profile_defaults = load_keeper_instructions ~toml_path keeper_name defaults
      }

let load_keeper_instructions_for_file ~toml_path ~file_name keeper_name defaults =
  Result.bind
    (keeper_declaration_of_profile ~toml_path ~file_name keeper_name defaults)
    (fun declaration -> declaration.profile_defaults)

let materialization_defaults_of_content ~path bytes =
  let file_name = Filename.remove_extension (Filename.basename path) in
  Result.bind (inspect_keeper_toml_content ~path bytes) (fun (name, defaults) ->
    load_keeper_instructions_for_file ~toml_path:path ~file_name name defaults)

let spelled_as_opened : bool File_version_cache.Strict.t = File_version_cache.Strict.create ()

(* Whether [path]'s directory spells its name as [path] does: a file system
   that does not tell case apart opens [Alpha.toml] at [alpha.toml]. Every load
   of a Keeper's settings asks this, and a walk over the fleet asks it for each
   Keeper, so the answer is kept with the file it is about: renaming a file
   gives it a new change time. The directory's own version would not do. It
   also holds the Keepers' memory files, and changed 27 times in the minute it
   was watched (2026-12-22). *)
let spelled_in_directory ~list_dir path =
  File_version_cache.Strict.load_lstat_regular spelled_as_opened path ~decode:(fun () ->
    list_dir (Filename.dirname path)
    |> Result.map (List.exists (String.equal (Filename.basename path))))

let load_keeper_declaration_for_base_path
    ?(existing_file = Env_config_core.existing_file)
    ?(list_dir = Safe_ops.list_dir_safe)
    ~base_path name =
  let keeper_toml_path =
    Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name
  in
  let exact_file =
    if not (existing_file keeper_toml_path)
    then Ok false
    else spelled_in_directory ~list_dir keeper_toml_path
  in
  match exact_file with
  | Ok false -> declaration_not_found ~expected_path:keeper_toml_path name
  | Error detail ->
    Error
      { keeper_path = keeper_toml_path
      ; failing_path = keeper_toml_path
      ; kind = Read_error
      ; detail
      }
  | Ok true ->
    match load_keeper_toml keeper_toml_path with
    | Error _ as error -> error
    | Ok (loaded_name, defaults) ->
      let file_name = Filename.remove_extension (Filename.basename keeper_toml_path) in
      if not (String.equal loaded_name file_name)
      then name_mismatch_error ~path:keeper_toml_path ~file_name ~keeper_name:loaded_name
      else
        keeper_declaration_of_profile
          ~toml_path:keeper_toml_path
          ~file_name:name
          loaded_name
          defaults

let load_keeper_profile_defaults_result_for_base_path ~base_path name =
  Result.bind (load_keeper_declaration_for_base_path ~base_path name)
    (fun declaration -> declaration.profile_defaults)

module File_names = Set.Make (String)

type decision = (keeper_declaration, keeper_toml_load_error) result
type declaration_index =
  { rows : (string * decision) list
  ; by_name : (string, decision) Hashtbl.t
  }

type keeper_profile_snapshot =
  { base_path : string
  ; configured_names : Keeper_id.Keeper_name.t list
  ; file_names : File_names.t
  ; declarations : declaration_index
  }

let duplicate_claim_error ~name ~first ~others =
  Error
    { keeper_path = first
    ; failing_path = first
    ; kind = Invalid_name
    ; detail =
        Printf.sprintf
          "keeper %S is declared by more than one file: %s"
          name
          (String.concat ", " (first :: others))
    }

let index_keeper_profile_declarations declarations =
  (* Keep first-claim order, including the two refused names of a
     mismatched file. Only duplicates need a list of additional paths.
     All writes finish before we publish the snapshot. *)
  let by_name = Hashtbl.create (List.length declarations) in
  let duplicates = Hashtbl.create 0 in
  let claim firsts name path result =
    if Hashtbl.mem by_name name then (
      let paths = Option.value ~default:[] (Hashtbl.find_opt duplicates name) in
      Hashtbl.replace duplicates name (path :: paths);
      firsts)
    else (
      Hashtbl.add by_name name result;
      (name, path) :: firsts)
  in
  let collect firsts (path, discovery) =
    let file_name = Filename.remove_extension (Filename.basename path) in
    match discovery with
    | Not_a_keeper _ -> firsts
    | Invalid { error; _ } -> claim firsts file_name path (Error error)
    | Loaded { keeper_name; defaults } ->
      let keeper_name = (keeper_name :> string) in
      let result = keeper_declaration_of_profile ~toml_path:path ~file_name keeper_name defaults in
      let firsts = claim firsts file_name path result in
      (* A different declared identity is always refused by
         [keeper_declaration_of_profile]. Refuse that spelling as well. *)
      if String.equal keeper_name file_name || Result.is_ok result then firsts
      else claim firsts keeper_name path result
  in
  let finish (name, first) =
    match Hashtbl.find_opt duplicates name with
    | None -> name, Hashtbl.find by_name name
    | Some paths ->
      let error = duplicate_claim_error ~name ~first ~others:(List.rev paths) in
      Hashtbl.replace by_name name error;
      name, error
  in
  let rows = List.rev_map finish (List.fold_left collect [] declarations) in
  { rows; by_name }
;;

let snapshot_configured_keeper_names snapshot = snapshot.configured_names
let snapshot_declarations snapshot = snapshot.declarations.rows
let snapshot_invalid_file_names snapshot =
  File_names.elements snapshot.file_names
  |> List.filter (fun name -> Result.is_error (Keeper_id.Keeper_name.of_string name))
;;

let snapshot_has_file snapshot name = File_names.mem name snapshot.file_names
let snapshot_keeper_declaration snapshot name =
  match Hashtbl.find_opt snapshot.declarations.by_name name with
  | Some result -> result
  | None ->
    declaration_not_found
      ~expected_path:
        (Config_dir_resolver.keeper_toml_path_for_base_path
           ~base_path:snapshot.base_path
           name)
      name
;;

let snapshot_profile_defaults snapshot name =
  Result.bind (snapshot_keeper_declaration snapshot name)
    (fun declaration -> declaration.profile_defaults)
;;

type keeper_group =
  { group_name : string option
  ; keepers : string list
  }

module Keeper_group_key = struct
  type t = string option

  let compare a b =
    match a, b with
    | None, None -> 0
    | None, Some _ -> 1
    | Some _, None -> -1
    | Some a, Some b -> String.compare a b
  ;;
end

module Keeper_group_map = Map.Make (Keeper_group_key)

let group_keepers (keepers : (string * string option) list) : keeper_group list =
  let grouped =
    List.fold_left
      (fun acc (name, group_opt) ->
         let group = normalize_keeper_group group_opt in
         Keeper_group_map.update
           group
           (function
             | None -> Some [ name ]
             | Some prev -> Some (name :: prev))
           acc)
      Keeper_group_map.empty
      keepers
  in
  Keeper_group_map.bindings grouped
  |> List.map (fun (group_name, members) ->
       { group_name; keepers = List.sort String.compare members })
;;

let snapshot_keeper_groups snapshot configured_names =
  configured_names
  |> List.filter_map (fun name ->
       match snapshot_keeper_declaration snapshot name with
       | Ok declaration -> Some (name, declaration.declared_group)
       | Error _ -> None)
  |> group_keepers
;;

type declarative_manifest_snapshot =
  | Declarative_manifest_missing
  | Declarative_manifest_present of
      { path : string
      ; sha256 : Agent_core_sha256.t
      }

type declarative_materialization_defaults =
  { profile_defaults : keeper_profile_defaults
  ; manifest_snapshot : declarative_manifest_snapshot
  }

type materialization_assessment =
  { provisional : declarative_materialization_defaults
  ; finish_repair :
      (string * Keeper_toml_loader.toml_edit) list ->
      (declarative_materialization_defaults, keeper_toml_load_error) result
  }

let assess_declarative_materialization ~base_path ~name ~toml_edits =
  let unchanged provisional =
    Ok { provisional; finish_repair = (fun _ -> Ok provisional) }
  in
  match keeper_toml_path_opt_for_base_path ~base_path name with
  | None ->
    unchanged
      { profile_defaults = empty_keeper_profile_defaults
      ; manifest_snapshot = Declarative_manifest_missing
      }
  | Some path ->
    match Safe_ops.read_file_safe path with
    | Error detail ->
      Error { keeper_path = path; failing_path = path; kind = Read_error; detail }
    | Ok current ->
      let manifest_snapshot =
        Declarative_manifest_present
          { path; sha256 = Agent_core_sha256.digest_string current }
      in
      let validate content =
        Result.map (fun profile_defaults -> { profile_defaults; manifest_snapshot })
          (materialization_defaults_of_content ~path content)
      in
      match validate current with
      | Ok loaded -> unchanged loaded
      | Error _ as failure when toml_edits = [] -> failure
      | Error load_error ->
        (* The first attempted repair preserves the original error when
           there is no editable document. A policy-adjusted repair has to
           stand on its own, including any remaining defect it introduces. *)
        let merge ~on_uneditable edits =
          match Keeper_toml_loader.edit_keeper_fields_in_content current edits with
          | Error detail -> Error (on_uneditable detail)
          | Ok content -> validate content
        in
        Result.map (fun provisional ->
          let finish_repair final_edits =
            if final_edits = toml_edits then Ok provisional
            else merge final_edits ~on_uneditable:(fun detail ->
              { keeper_path = path; failing_path = path; kind = Profile_error; detail })
          in
          { provisional; finish_repair })
          (merge ~on_uneditable:(fun _ -> load_error) toml_edits)
;;

let load_declarative_materialization_defaults_or_merged ~base_path ~name ~toml_edits =
  Result.map (fun assessment -> assessment.provisional)
    (assess_declarative_materialization ~base_path ~name ~toml_edits)
;;

let load_declarative_materialization_defaults ~base_path name =
  load_declarative_materialization_defaults_or_merged ~base_path ~name ~toml_edits:[]
;;

type keeper_toml_config_error = {
  keeper_name : string;
  keeper_path : string;
  failing_path : string;
  kind : keeper_toml_error_kind;
  detail : string;
}

type keeper_config_probe_error_kind =
  | Directory_resolution_error
  | Not_a_directory
  | Directory_read_error

type keeper_config_probe_error =
  { directory_path : string option
  ; kind : keeper_config_probe_error_kind
  ; detail : string
  }

type keeper_toml_unknown_keys = {
  keeper_name : string;
  path : string;
  unknown_keys : string list;
}

let keeper_toml_config_error_to_json
    ({ keeper_name; keeper_path; failing_path; kind; detail } :
      keeper_toml_config_error)
    : Yojson.Safe.t =
  `Assoc
    [
      ("keeper", `String keeper_name);
      ("keeper_path", `String keeper_path);
      ("failing_path", `String failing_path);
      ("kind", `String (keeper_toml_error_kind_to_string kind));
      ("detail", `String detail);
      ("terminal_reason", `String "config_invalid");
      ("severity", `String "error");
      ("next_action", `String "fix_keeper_toml_config");
    ]

let keeper_config_probe_error_kind_to_string = function
  | Directory_resolution_error -> "directory_resolution_error"
  | Not_a_directory -> "not_a_directory"
  | Directory_read_error -> "directory_read_error"

let keeper_config_probe_error_to_json
    ({ directory_path; kind; detail } : keeper_config_probe_error)
    : Yojson.Safe.t =
  `Assoc
    [ ("directory_path", Json_util.string_opt_to_json directory_path)
    ; ("kind", `String (keeper_config_probe_error_kind_to_string kind))
    ; ("detail", `String detail)
    ; ("next_action", `String "repair_keeper_config_directory")
    ]

let keeper_toml_config_error_of_load_error
    ~keeper_name
    (error : keeper_toml_load_error) =
  { keeper_name
  ; keeper_path = error.keeper_path
  ; failing_path = error.failing_path
  ; kind = error.kind
  ; detail = error.detail
  }

let keeper_toml_unknown_keys_to_json
    ({ keeper_name; path; unknown_keys } : keeper_toml_unknown_keys)
    : Yojson.Safe.t =
  `Assoc
    [
      ("keeper", `String keeper_name);
      ("path", `String path);
      ("unknown_keys", `List (List.map (fun key -> `String key) unknown_keys));
      ("terminal_reason", `String "config_unknown_keys");
      ("severity", `String "error");
      ("next_action", `String "remove_unknown_keeper_toml_keys");
    ]

let keeper_name_of_toml_path path =
  Filename.basename path |> Filename.remove_extension

let keeper_toml_unknown_keys_of_path path =
  match Safe_ops.read_file_safe path with
  | Error _ -> None
  | Ok content -> (
      match Keeper_toml_loader.parse_toml content with
      | Error _ -> None
      | Ok doc -> (
          match detect_unknown_keeper_toml_keys doc with
          | [] -> None
          | unknown_keys ->
              Some
                {
                  keeper_name = keeper_name_of_toml_path path;
                  path;
                  unknown_keys = List.sort_uniq String.compare unknown_keys;
                }))

let keeper_toml_config_error_of_path path =
  let file_name = keeper_name_of_toml_path path in
  match inspect_keeper_toml path with
  | Ok (loaded_name, _) when String.equal loaded_name file_name -> None
  | Ok (loaded_name, _) ->
    (match name_mismatch_error ~path ~file_name ~keeper_name:loaded_name with
     | Ok _ -> None
     | Error error ->
       Some (keeper_toml_config_error_of_load_error ~keeper_name:file_name error))
  | Error error ->
    Some
      (keeper_toml_config_error_of_load_error
         ~keeper_name:file_name
         error)

let keeper_toml_config_errors_in_dir_result dir =
  try
    if not (Fs_compat.file_exists dir)
    then Ok []
    else if not (Sys.is_directory dir)
    then
      Error
        { directory_path = Some dir
        ; kind = Not_a_directory
        ; detail = "keeper config path exists but is not a directory"
        }
    else
      match Safe_ops.list_dir_safe dir with
      | Error detail ->
        Error { directory_path = Some dir; kind = Directory_read_error; detail }
      | Ok files ->
        Ok
          (files
           |> List.filter (fun f -> Filename.check_suffix f ".toml")
           |> List.sort String.compare
           |> List.filter_map (fun f ->
                keeper_toml_config_error_of_path (Filename.concat dir f)))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      { directory_path = Some dir
      ; kind = Directory_read_error
      ; detail = Printexc.to_string exn
      }

let keeper_toml_unknown_keys_in_dir dir =
  if not (Fs_compat.is_directory dir) then []
  else
    dir
    |> Sys.readdir
    |> Array.to_list
    |> List.filter (fun f -> Filename.check_suffix f ".toml")
    |> List.sort String.compare
    |> List.filter_map (fun f ->
         keeper_toml_unknown_keys_of_path (Filename.concat dir f))

(* [/health?full=1] asks both questions of every Keeper file. Listing the
   directory, which also holds the Keepers' running state, and reading and
   parsing the files is one pool job for each. *)
let keeper_toml_config_errors_result () =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  try keeper_toml_config_errors_in_dir_result (Config_dir_resolver.keepers_dir ()) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      { directory_path = None
      ; kind = Directory_resolution_error
      ; detail = Printexc.to_string exn
      }

let keeper_toml_unknown_keys () =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  keeper_toml_unknown_keys_in_dir (Config_dir_resolver.keepers_dir ())

(* Read every source named as a Keeper on each capture; reuse only exact
   captured bytes, never filesystem metadata. Parsing consumes this same
   read, so an external replace cannot bind the cache key to one generation
   and the profile to another. A file not named as a Keeper is never read. *)
type profile_snapshot_entry =
  { snapshot_sources : (string * Keeper_types_profile_toml.keeper_toml_source) list
  ; snapshot : keeper_profile_snapshot
  }

let profile_snapshot_cache : (string * string, profile_snapshot_entry) Hashtbl.t =
  Hashtbl.create 4
let profile_snapshot_mu = Stdlib.Mutex.create ()

let read_profile_snapshot_from_paths ~after_read ~base_path ~keepers_dir toml_paths =
  let key = (base_path, keepers_dir) in
  (* Capture the exact bytes of the fleet in one blocking job. Submitting a
     separate filesystem job per declaration makes this read wait in the
     system-thread queue once per Keeper under load. *)
  let snapshot_sources =
    match toml_paths with
    | [] -> []
    | _ :: _ ->
      Eio_guard.run_in_systhread_with_cancel_check ~label:"keeper-profile-sources"
        (fun ~check ->
          List.map (fun path ->
            check ();
            let source = Keeper_types_profile_toml.read_keeper_toml_source path in
            after_read path;
            path, source) toml_paths)
  in
  let cached =
    Stdlib.Mutex.protect profile_snapshot_mu (fun () ->
      Hashtbl.find_opt profile_snapshot_cache key)
  in
  match cached with
  | Some entry when entry.snapshot_sources = snapshot_sources ->
    entry.snapshot
  | Some _ | None ->
    let declarations =
      List.map
        (fun (path, source) ->
          path, Keeper_types_profile_toml.discover_keeper_toml_source source)
        snapshot_sources
    in
    let snapshot =
      { base_path
      ; configured_names =
          declarations
          |> List.filter_map (fun (_, discovery) -> keeper_toml_discovery_name discovery)
          |> List.sort_uniq Keeper_id.Keeper_name.compare
      ; file_names =
          List.fold_left (fun names (path, _) ->
            File_names.add (Filename.remove_extension (Filename.basename path)) names)
            File_names.empty declarations
      ; declarations = index_keeper_profile_declarations declarations
      }
    in
    let holdable =
      List.for_all
        (fun (_, (source : Keeper_types_profile_toml.keeper_toml_source)) ->
           match source with
           | Named_source { contents = Ok _; _ } | Not_a_keeper_source _ -> true
           | Named_source { contents = Error _; _ } -> false)
        snapshot_sources
    in
    if holdable
    then
      Stdlib.Mutex.protect profile_snapshot_mu (fun () ->
        Hashtbl.replace profile_snapshot_cache key { snapshot_sources; snapshot });
    snapshot
;;

(* Listing the declarations directory, reading each file and comparing the
   bytes with the held snapshot are one pool job. The directory also holds the
   Keepers' running state, so its listing alone is long enough to hold the main
   domain's other fibers. *)
let read_keeper_profile_snapshot_with ~after_read ~base_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Keeper_types_profile_toml.keeper_toml_paths keepers_dir
  |> read_profile_snapshot_from_paths ~after_read ~base_path ~keepers_dir

let read_keeper_profile_snapshot = read_keeper_profile_snapshot_with ~after_read:ignore

let read_available_keeper_profile_snapshot ~base_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Option.map (read_profile_snapshot_from_paths ~after_read:ignore ~base_path ~keepers_dir)
    (Keeper_types_profile_toml.keeper_toml_files keepers_dir)

module For_testing = struct
  let read_keeper_profile_snapshot = read_keeper_profile_snapshot_with
end

let snapshots_invalidated_observer : (unit -> unit) Atomic.t =
  Atomic.make (fun () -> ())

let install_snapshots_invalidated_observer observer =
  Atomic.set snapshots_invalidated_observer observer

(* A snapshot holds every declaration of its keepers dir, so an in-process
   write of one declaration drops every held snapshot. Per-file parsing is
   bound to exact captured bytes and remains reusable for unchanged files. *)
let invalidate_keeper_profile_snapshots () =
  Stdlib.Mutex.protect profile_snapshot_mu (fun () ->
    Hashtbl.reset profile_snapshot_cache);
  Keeper_row_broadcast.roster_changed ();
  Atomic.get snapshots_invalidated_observer ()

let keeper_profile_defaults_materializable_for_name ~base_path name =
  try
    (match load_keeper_profile_defaults_result_for_base_path ~base_path name with
     | Ok defaults -> keeper_profile_defaults_materializable defaults
     | Error error ->
       Log.Keeper.warn
         "profile materializable check for %s blocked by invalid config: %s"
         name
         (keeper_toml_load_error_to_string error);
       false)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ProfileLoadFailures)
        ~labels:
          [
            ( "site",
              Keeper_profile_load_failure_site.(to_label Materializable_check) );
          ]
        ();
      Log.Keeper.warn
        "profile materializable check for %s failed base_path=%s: %s"
        name
        base_path
        (Printexc.to_string exn);
      false

type keeper_default_source_snapshot = {
  source_kind : string option;
  defaults : keeper_profile_defaults;
  config_error : keeper_toml_load_error option;
}

let keeper_default_source_snapshot ~base_path name : keeper_default_source_snapshot =
  match load_keeper_profile_defaults_result_for_base_path ~base_path name with
  | Ok defaults ->
    { source_kind = Option.map (fun _ -> "toml") defaults.manifest_path
    ; defaults
    ; config_error = None
    }
  | Error config_error ->
    { source_kind = None
    ; defaults = empty_keeper_profile_defaults
    ; config_error = Some config_error
    }

let keeper_dir (config : Workspace.config) =
  let d = Workspace.keepers_runtime_dir config in
  ensure_dir d

let keeper_meta_path config name =
  Filename.concat
    (keeper_dir config)
    (Keeper_runtime_root_entry.keeper_basename
       ~keeper_name:name
       Keeper_runtime_root_entry.Metadata)

let session_base_dir (config : Workspace.config) = Keeper_fs.session_base_dir config
