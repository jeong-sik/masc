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

let load_keeper_declaration_for_base_path ~base_path name =
  let keeper_toml_path =
    Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name
  in
  if not (Env_config_core.existing_file keeper_toml_path)
  then declaration_not_found ~expected_path:keeper_toml_path name
  else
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

type declared_group_reading =
  | Group_declared of string option
  | Group_not_read

type keeper_profile_snapshot =
  { base_path : string
  ; keepers_listing : (unit, string) result
  ; configured_names : string list
  ; declarations_by_name :
      (string * (keeper_declaration, keeper_toml_load_error) result) list
  ; declared_groups_by_name : (string * declared_group_reading list) list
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

(* The group a file declares, read even when its declaration is refused: a
   file refused for its deny list parsed its group before the check. *)
let declared_group_of_discovery = function
  | Loaded { defaults; _ } -> Group_declared defaults.group
  | Invalid { error = { kind = Unknown_deny_tool { declared_group; _ }; _ }; _ } ->
    Group_declared declared_group
  | Invalid
      { error =
          { kind =
              ( Read_error | Parse_error | Profile_error | Invalid_name
              | Declaration_not_found _ )
          ; _
          }
      ; _
      } ->
    Group_not_read

(* Each name with the group every file that claims it declares, in file
   order. A name two files claim, or a file whose keeper.name differs from
   its file name, lists each claim. *)
let index_declared_groups declarations =
  List.fold_left
    (fun acc (path, discovery) ->
      let file_name = Filename.remove_extension (Filename.basename path) in
      let reading = declared_group_of_discovery discovery in
      let names =
        match discovery with
        | Loaded { keeper_name; _ } when not (String.equal keeper_name file_name) ->
          [ file_name; keeper_name ]
        | Loaded _ | Invalid _ -> [ file_name ]
      in
      List.fold_left
        (fun acc name ->
          match List.assoc_opt name acc with
          | Some readings ->
            (name, readings @ [ reading ]) :: List.remove_assoc name acc
          | None -> (name, [ reading ]) :: acc)
        acc names)
    [] declarations

let index_keeper_profile_declarations declarations =
  let claims =
    List.concat_map
      (fun (path, discovery) ->
        let file_name = Filename.remove_extension (Filename.basename path) in
        match discovery with
        | Loaded { keeper_name; defaults } ->
          (match
             keeper_declaration_of_profile
               ~toml_path:path
               ~file_name
               keeper_name
               defaults
           with
           | Error { kind = Invalid_name; _ } as refused
             when not (String.equal keeper_name file_name) ->
             [ file_name, path, refused; keeper_name, path, refused ]
           | (Ok _
             | Error
                 { kind =
                     (Read_error | Parse_error | Profile_error | Invalid_name
                     | Declaration_not_found _ | Unknown_deny_tool _)
                 ; _
                 }) as result ->
             [ file_name, path, result ])
        | Invalid { error; _ } -> [ file_name, path, Error error ])
      declarations
  in
  let rec index decided = function
    | [] -> List.rev decided
    | (name, path, result) :: rest ->
      if List.mem_assoc name decided
      then index decided rest
      else (
        match
          List.filter_map
            (fun (claimed, other_path, _) ->
              if String.equal claimed name then Some other_path else None)
            rest
        with
        | [] -> index ((name, result) :: decided) rest
        | others ->
          index
            ((name, duplicate_claim_error ~name ~first:path ~others) :: decided)
            rest)
  in
  index [] claims
;;

let snapshot_keepers_listing snapshot = snapshot.keepers_listing
let snapshot_declared_groups snapshot name =
  Option.value ~default:[] (List.assoc_opt name snapshot.declared_groups_by_name)
let snapshot_configured_keeper_names snapshot = snapshot.configured_names
let snapshot_keeper_declaration snapshot name =
  match List.assoc_opt name snapshot.declarations_by_name with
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
      ; sha256 : string
      }

type declarative_materialization_defaults =
  { profile_defaults : keeper_profile_defaults
  ; manifest_snapshot : declarative_manifest_snapshot
  }

let load_declarative_materialization_defaults ~base_path name =
  match keeper_toml_path_opt_for_base_path ~base_path name with
  | None ->
    Ok
      { profile_defaults = empty_keeper_profile_defaults
      ; manifest_snapshot = Declarative_manifest_missing
      }
  | Some path ->
    (match Safe_ops.read_file_safe path with
     | Error detail ->
       Error
         { keeper_path = path
         ; failing_path = path
         ; kind = Read_error
         ; detail
         }
     | Ok bytes ->
       (match materialization_defaults_of_content ~path bytes with
        | Error _ as error -> error
        | Ok profile_defaults ->
          Ok
            { profile_defaults
            ; manifest_snapshot =
                Declarative_manifest_present
                  { path
                  ; sha256 = Agent_core_sha256.(digest_string bytes |> to_hex)
                  }
            }))

(* The keeper-TOML surface one update call patches: exactly the keys the
   staged writer edits ([Keeper_turn_up_config_persistence.explicit_edits]
   projects this record), so assessing a patch against the current bytes and
   writing it can never disagree on which keys a call touches. A [None]
   patch field leaves the file's value alone; [Some None] removes the key. *)
type toml_field_patch =
  { instructions : string option
  ; sandbox_profile : sandbox_profile option
  ; network_mode : network_mode option
  ; mention_targets : string list option
  ; board_interests : string list option
  ; activation_mode : Keeper_activation_mode.t option
  ; group_present : bool
  ; group : string option
  ; sandbox_image : string option option
  ; microvm_backend : Keeper_microvm_backend.t option option
  ; remote_endpoint_present : bool
  ; remote_endpoint : string option
  ; max_context_override_present : bool
  ; max_context_override : int option
  ; skill_names_present : bool
  ; skill_names : string list option
  ; native_tool_posture_present : bool
  ; native_tool_posture : Runtime_native_tools.posture option
  ; masc_tools_enabled_present : bool
  ; masc_tools_enabled : bool option
  }

let toml_edit_set_string value =
  Keeper_toml_loader.Set (Keeper_toml_loader.Toml_string value)

let toml_edit_set_int value =
  Keeper_toml_loader.Set (Keeper_toml_loader.Toml_int value)

let toml_edit_set_bool value =
  Keeper_toml_loader.Set (Keeper_toml_loader.Toml_bool value)

let toml_edit_set_strings values =
  Keeper_toml_loader.Set (Keeper_toml_loader.Toml_string_array values)

let toml_edits_append_optional key make value fields =
  match value with
  | Some value -> (key, make value) :: fields
  | None -> fields

let toml_edits_of_patch (patch : toml_field_patch) =
  []
  |> toml_edits_append_optional "instructions" toml_edit_set_string patch.instructions
  |> toml_edits_append_optional
       "sandbox_profile"
       toml_edit_set_string
       (Option.map sandbox_profile_to_string patch.sandbox_profile)
  |> toml_edits_append_optional
       "network_mode"
       toml_edit_set_string
       (Option.map network_mode_to_string patch.network_mode)
  |> toml_edits_append_optional "mention_targets" toml_edit_set_strings patch.mention_targets
  |> toml_edits_append_optional "board_interests" toml_edit_set_strings patch.board_interests
  |> toml_edits_append_optional
       "activation_mode"
       toml_edit_set_string
       (Option.map Keeper_activation_mode.to_string patch.activation_mode)
  |> fun fields ->
  let fields =
    match patch.sandbox_image with
    | None -> fields
    | Some image ->
      ("sandbox_image", match image with
       | None -> Keeper_toml_loader.Remove
       | Some image -> toml_edit_set_string image) :: fields
  in
  let fields =
    match patch.microvm_backend with
    | None -> fields
    | Some backend ->
      ("microvm_backend", match backend with
       | None -> Keeper_toml_loader.Remove
       | Some backend ->
         toml_edit_set_string (Keeper_microvm_backend.to_string backend)) :: fields
  in
  (if not patch.remote_endpoint_present
   then fields
   else
     ("remote_endpoint", match patch.remote_endpoint with
      | Some endpoint -> toml_edit_set_string endpoint
      | None -> Keeper_toml_loader.Remove) :: fields)
  |> fun fields ->
  (if not patch.group_present
   then fields
   else
     ("group", match patch.group with
      | Some group -> toml_edit_set_string group
      | None -> Keeper_toml_loader.Remove) :: fields)
  |> fun fields ->
  (if not patch.max_context_override_present
   then fields
   else
     ("max_context_override", match patch.max_context_override with
      | Some value -> toml_edit_set_int value
      | None -> Keeper_toml_loader.Remove) :: fields)
  |> fun fields ->
  (if not patch.skill_names_present
   then fields
   else
     ("skills.names", match patch.skill_names with
      | Some names -> toml_edit_set_strings names
      | None -> Keeper_toml_loader.Remove) :: fields)
  |> fun fields ->
  (if not patch.native_tool_posture_present
   then fields
   else
     ("tools.native", match patch.native_tool_posture with
      | Some posture ->
        toml_edit_set_string (Runtime_native_tools.to_string posture)
      | None -> Keeper_toml_loader.Remove) :: fields)
  |> fun fields ->
  (if not patch.masc_tools_enabled_present
   then fields
   else
     ("tools.masc_enabled", match patch.masc_tools_enabled with
      | Some enabled -> toml_edit_set_bool enabled
      | None -> Keeper_toml_loader.Remove) :: fields)

(* A configuration the current build refuses must still be repairable through
   the API that writes it: the refusal is about the file on disk, and the
   call carries its replacement. When the strict load fails, apply this
   call's field edits to the current bytes and validate the merged content
   with the same strict reader -- the write path applies these same edits to
   these same bytes, so a merged file that validates here is the file the
   commit writes (a concurrent write still loses the revision check there).
   A merged file that validates proceeds; one that does not is refused with
   the merged error, which names a defect in the proposed end state -- the
   patch's own fault, or a remaining broken field the patch did not touch --
   never a stale defect the patch already repairs. When no merged content
   can be formed at all (unreadable file, uneditable content), the original
   load error stands. The snapshot still hashes the bytes on disk: the
   merged content exists only in memory until the commit writes it. *)
let load_declarative_materialization_defaults_or_merged ~base_path ~name ~toml_edits =
  match load_declarative_materialization_defaults ~base_path name with
  | Ok _ as ok -> ok
  | Error load_error ->
    (match keeper_toml_path_opt_for_base_path ~base_path name with
     | None -> Error load_error
     | Some path ->
       (match Safe_ops.read_file_safe path with
        | Error _ -> Error load_error
        | Ok current ->
          (match Keeper_toml_loader.edit_keeper_fields_in_content current toml_edits with
           | Error _ -> Error load_error
           | Ok merged ->
             (match materialization_defaults_of_content ~path merged with
              | Error _ as merged_error -> merged_error
              | Ok profile_defaults ->
                Ok
                  { profile_defaults
                  ; manifest_snapshot =
                      Declarative_manifest_present
                        { path
                        ; sha256 = Agent_core_sha256.(digest_string current |> to_hex)
                        }
                  }))))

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

let keeper_toml_config_errors_result () =
  try keeper_toml_config_errors_in_dir_result (Config_dir_resolver.keepers_dir ()) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      { directory_path = None
      ; kind = Directory_resolution_error
      ; detail = Printexc.to_string exn
      }

let keeper_toml_unknown_keys () =
  keeper_toml_unknown_keys_in_dir (Config_dir_resolver.keepers_dir ())

(* Read every source on each capture; reuse only exact captured bytes, never
   filesystem metadata. Parsing consumes this same read, so an external replace
   cannot bind the cache key to one generation and the profile to another. *)
type profile_snapshot_entry =
  { snapshot_sources : (string * (string, keeper_toml_load_error) result) list
  ; snapshot : keeper_profile_snapshot
  }

let profile_snapshot_cache : (string * string, profile_snapshot_entry) Hashtbl.t =
  Hashtbl.create 4
let profile_snapshot_mu = Stdlib.Mutex.create ()

let read_keeper_profile_snapshot_with ~after_read ~base_path =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let key = (base_path, keepers_dir) in
  let keepers_listing, toml_paths =
    match Keeper_types_profile_toml.keeper_toml_listing keepers_dir with
    | Ok paths -> Ok (), paths
    | Error detail -> Error detail, []
  in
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
            let contents = Keeper_types_profile_toml.read_keeper_toml_content path in
            after_read path;
            path, contents) toml_paths)
  in
  let cached =
    Stdlib.Mutex.protect profile_snapshot_mu (fun () ->
      Hashtbl.find_opt profile_snapshot_cache key)
  in
  (* A missing directory and an empty one both capture no sources: the
     listing tells them apart. *)
  match cached with
  | Some entry
    when entry.snapshot_sources = snapshot_sources
         && entry.snapshot.keepers_listing = keepers_listing ->
    entry.snapshot
  | Some _ | None ->
    let declarations =
      List.map
        (fun (path, contents) ->
          path, Keeper_types_profile_toml.discover_keeper_toml_read ~path contents)
        snapshot_sources
    in
    let snapshot =
      { base_path
      ; keepers_listing
      ; configured_names =
          declarations
          |> List.map (fun (_, discovery) -> keeper_toml_discovery_name discovery)
          |> List.sort_uniq String.compare
      ; declarations_by_name = index_keeper_profile_declarations declarations
      ; declared_groups_by_name = index_declared_groups declarations
      }
    in
    let holdable =
      List.for_all (fun (_, contents) -> Result.is_ok contents) snapshot_sources
    in
    if holdable
    then
      Stdlib.Mutex.protect profile_snapshot_mu (fun () ->
        Hashtbl.replace profile_snapshot_cache key { snapshot_sources; snapshot });
    snapshot
;;

let read_keeper_profile_snapshot = read_keeper_profile_snapshot_with ~after_read:ignore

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
