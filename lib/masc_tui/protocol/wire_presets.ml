open Json_decode_fields
open Wire_common
open Result.Syntax

let presets_path = "/api/v1/presets"
let presets_listing_path = Presets_graphql_query.get_path

let preset_show_path ~name =
  Preset_detail_graphql_query.get_path ~name:(String.trim name)

let preset_create_path = "/api/v1/presets/create"
let preset_restore_path = "/api/v1/presets/restore"
let preset_delete_path = "/api/v1/presets/delete"

type preset_manifest = {
  name : string;
  description : string;
  created_at : string;
  override_count : int;
  override_keys : string list;
  keepers : string list;
  assignment_count : int;
  lane_count : int;
}

type preset_unreadable = {
  name : string;
  reason : string;
}

type presets_listing = {
  presets : preset_manifest list;
  unreadable : preset_unreadable list;
}

type preset_job_lack = Preset_detail_graphql_t.preset_job_lack =
  | Lacks_output_limit
  | Lacks_model
  | Lacks_able_account

type preset_job_back_to_default =
      Preset_detail_graphql_t.preset_job_back_to_default = {
  job : string;
  on_now : bool;
  on_after : bool;
  lacks : preset_job_lack option;
}

type preset_detail = {
  name : string;
  description : string;
  created_at : string;
  directory : string;
  saved_settings_status : string;
  saved_settings_reason : string option;
  default_prompts_status : string;
  default_prompts_changes_count : int;
  override_keys : string list;
  keeper_files : string list;
  assignments : (string * string) list;
  lane_ids : string list;
  jobs_back_to_default : preset_job_back_to_default list option;
}

type preset_runtime_warning =
  | Preset_disk_unconfirmed of string
  | Preset_lock_release_unconfirmed of string
  | Preset_jobs_kept of string
  | Preset_jobs_idle of string

type preset_runtime_outcome =
  | Preset_runtime_unchanged
  | Preset_runtime_committed of {
      comments_lost : bool;
      warnings : preset_runtime_warning list;
    }

type preset_restore_report = {
  restored : string;
  autosave : string;
  runtime_outcome : preset_runtime_outcome;
  overrides_applied_count : int;
  instructions_applied_count : int;
  skipped : (string * string) list;
}

let encode_preset_save ~name ~description =
  let base = [ ("name", `String (String.trim name)) ] in
  let fields =
    if String.equal (String.trim description) "" then base
    else base @ [ ("description", `String description) ]
  in
  `Assoc fields

let encode_preset_name ~name = `Assoc [ ("name", `String (String.trim name)) ]

let decode_preset_manifest_graphql (row : Presets_graphql_t.preset_manifest) :
    (preset_manifest, string) result =
  let name = String.trim row.name in
  if String.equal name "" then
    Error "presets.presets[].name must not be blank"
  else
    Ok
      ({
         name;
         description = row.description;
         created_at = row.created_at;
         override_count = row.override_count;
         override_keys = row.override_keys;
         keepers = row.keepers;
         assignment_count = row.assignment_count;
         lane_count = row.lane_count;
       }
        : preset_manifest)

let decode_presets_listing json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Presets_graphql_t.query_root) =
    try
      Ok
        (Presets_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("presets GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("presets GraphQL JSON error: " ^ msg)
  in
  let listing = root.Presets_graphql_t.presets in
  let* presets =
    List.fold_left
      (fun acc row ->
        let* xs = acc in
        let* decoded = decode_preset_manifest_graphql row in
        Ok (decoded :: xs))
      (Ok []) listing.presets
    |> Result.map List.rev
  in
  let unreadable =
    List.map
      (fun (u : Presets_graphql_t.preset_unreadable) ->
        ({ name = u.name; reason = u.reason } : preset_unreadable))
      listing.unreadable
  in
  Ok { presets; unreadable }

type preset_detail_read =
  | Preset_detail_found of preset_detail
  | Preset_detail_not_found of { name : string }
  | Preset_detail_unavailable of { name : string; reason : string }

let decode_preset_detail_read json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Preset_detail_graphql_t.query_root) =
    try
      Ok
        (Preset_detail_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("preset GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("preset GraphQL JSON error: " ^ msg)
  in
  match root.preset with
  | Preset_detail_graphql_t.PresetDetailNotFound { not_found_name } ->
      Ok (Preset_detail_not_found { name = not_found_name })
  | Preset_detail_graphql_t.PresetDetailUnavailable
      { unavailable_name; unavailable_reason } ->
      Ok
        (Preset_detail_unavailable
           { name = unavailable_name; reason = unavailable_reason })
  | Preset_detail_graphql_t.PresetDetailFound found ->
      let snap = found.preset in
      let* name =
        match nonblank_text snap.snapshot_name with
        | Some s -> Ok s
        | None -> Error "preset.name must not be blank"
      in
      let saved_settings_status =
        match found.saved_settings.saved_status with
        | Preset_detail_graphql_t.Saved_matches -> "matches"
        | Preset_detail_graphql_t.Saved_differs -> "differs"
        | Preset_detail_graphql_t.Saved_unavailable -> "unavailable"
      in
      let saved_settings_reason =
        nonblank_opt_str found.saved_settings.saved_reason
      in
      let default_prompts_status =
        match found.default_prompts.prompts_status with
        | Preset_detail_graphql_t.Prompts_unknown -> "unknown"
        | Preset_detail_graphql_t.Prompts_matches -> "matches"
        | Preset_detail_graphql_t.Prompts_differs -> "differs"
      in
      let default_prompts_changes_count =
        List.length found.default_prompts.changes
      in
      let override_keys =
        List.filter_map
          (fun (ov : Preset_detail_graphql_t.preset_prompt_override) ->
            nonblank_text ov.override_key)
          snap.prompt_overrides
      in
      let keeper_files =
        List.filter_map
          (fun (inst : Preset_detail_graphql_t.preset_instruction) ->
            nonblank_text inst.keeper_file)
          snap.instructions
      in
      let assignments =
        List.filter_map
          (fun (a : Preset_detail_graphql_t.preset_assignment) ->
            match (nonblank_text a.keeper, nonblank_text a.runtime) with
            | Some k, Some r -> Some (k, r)
            | None, _ | _, None -> None)
          snap.assignments
      in
      let lane_ids =
        List.filter_map
          (fun (l : Preset_detail_graphql_t.preset_lane) ->
            nonblank_text l.lane_id)
          snap.lanes
      in
      Ok
        (Preset_detail_found
           {
             name;
             description = snap.description;
             created_at = snap.created_at;
             directory = found.directory;
             saved_settings_status;
             saved_settings_reason;
             default_prompts_status;
             default_prompts_changes_count;
             override_keys;
             keeper_files;
             assignments;
             lane_ids;
             jobs_back_to_default = found.jobs_back_to_default;
           })

let decode_preset_detail json =
  let* read = decode_preset_detail_read json in
  match read with
  | Preset_detail_found detail -> Ok detail
  | Preset_detail_not_found { name } ->
      Error (Printf.sprintf "preset %S not found" name)
  | Preset_detail_unavailable { name; reason } ->
      Error (Printf.sprintf "preset %S unavailable: %s" name reason)

let preset_commit_warnings runtime =
  let open Runtime_commit_wire in
  let* commit = Commit.of_yojson (member "commit" runtime) in
  let locks =
    List.map
      (fun (Config_lock_release_unconfirmed detail) ->
        Preset_lock_release_unconfirmed detail)
      commit.lock_warnings
  in
  match commit.durability with
  | Durable -> Ok locks
  | Durability_unconfirmed { detail } -> Ok (Preset_disk_unconfirmed detail :: locks)

let exact_fields context required = function
  | `Assoc fields -> object_members ~context ~required fields
  | _ -> Error (context ^ ": expected an object")

let preset_jobs_warnings runtime =
  let* registry = required_object_field runtime "exact_output_registry" in
  let* status = required_string_field registry "status" in
  let* restart = required_bool_field registry "requires_restart" in
  let fields extra =
    exact_fields "exact_output_registry" ("status" :: "requires_restart" :: extra) registry
  in
  if restart then Error "A restart cannot publish a different registry from this file"
  else
    match status with
    | "applied" -> let* () = fields [] in Ok []
    | "kept" ->
        let* () = fields [ "reason"; "next_boot_publishes" ] in
        let* publishes = required_bool_field registry "next_boot_publishes" in
        let* reason = required_nonblank_string registry "reason" in
        if publishes then Error "The retained registry is unavailable at next boot"
        else Ok [ Preset_jobs_kept reason ]
    | "unpublished" ->
        (* A file without internal jobs has nothing to say. *)
        let* () = fields [ "reason" ] in
        let* reason = required_nullable_nonblank_string_field registry "reason" in
        Ok (List.map (fun reason -> Preset_jobs_idle reason) (Option.to_list reason))
    | other ->
        Error (Printf.sprintf "exact_output_registry.status: unknown value %S" other)

let preset_names obj key =
  let* items = required_string_list obj key in
  if List.exists (fun item -> String.equal (String.trim item) "") items then
    Error (key ^ " contains a blank name")
  else Ok items

let decode_preset_saved ~name json =
  let* () = require_write_ok json in
  let* preset = required_object_field json "preset" in
  let* () = require_string_value preset "name" (String.trim name) in
  let* _ = required_nonblank_string preset "created_at" in
  let* _ = required_string_field preset "description" in
  let* _ = required_nonnegative_int_field preset "assignment_count" in
  let* _ = required_nonnegative_int_field preset "lane_count" in
  let* _ = preset_names preset "keepers" in
  let* count = required_nonnegative_int_field preset "override_count" in
  let* keys = preset_names preset "override_keys" in
  if Int.equal count (List.length keys) then Ok ()
  else Error "override_count does not match override_keys"

let decode_preset_deleted ~name json =
  let* () = require_write_ok json in
  require_string_value json "deleted" (String.trim name)

let preset_runtime_outcome rep =
  let* runtime = required_object_field rep "runtime" in
  let* () = require_string_value runtime "effect" "runtime_commit" in
  let* status = required_string_field runtime "status" in
  let fields extra = exact_fields "runtime" ("effect" :: "status" :: extra) runtime in
  match status with
  | "unchanged" ->
      let* () = fields [] in
      Ok Preset_runtime_unchanged
  | "committed" ->
      let* () = fields [ "commit"; "exact_output_registry"; "comments_lost" ] in
      let* comments_lost = required_bool_field runtime "comments_lost" in
      let* of_commit = preset_commit_warnings runtime in
      let* of_jobs = preset_jobs_warnings runtime in
      Ok (Preset_runtime_committed { comments_lost; warnings = of_commit @ of_jobs })
  | other ->
      Error (Printf.sprintf "runtime.status: a restore does not end in %S" other)

let preset_restore_skip json =
  let* key = required_nonblank_string json "key" in
  let* reason = required_nonblank_string json "reason" in
  Ok (key, reason)

(* The server names the backup. Validate it as a preset name, without
   assuming the server uses a particular reserved name. *)
let backup_name report =
  let* name = required_string_field report "autosave" in
  let allowed = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '_' | '-' -> true
    | _ -> false
  in
  if name = "" || name = "." || name = ".." || not (String.for_all allowed name)
  then Error "invalid autosave preset name"
  else Ok name

let decode_preset_restore_report ~name json =
  let* () = require_write_ok json in
  let* rep = required_object_field json "report" in
  let restored = String.trim name in
  let* () = require_string_value rep "restored" restored in
  let* autosave = backup_name rep in
  let* runtime_outcome = preset_runtime_outcome rep in
  let part name timing =
    let* part = required_object_field rep name in
    let* () = require_string_value part "effect" timing in
    let* applied = preset_names part "applied" in
    let* skipped = required_list_field part "skipped" in
    let* skipped =
      decode_list (name ^ ".skipped") preset_restore_skip skipped
    in
    Ok (List.length applied, skipped)
  in
  let* overrides_applied_count, overrides_skipped = part "prompt_overrides" "immediate" in
  let* instructions_applied_count, instructions_skipped =
    part "instructions" "keeper_restart"
  in
  Ok
    {
      restored;
      autosave;
      runtime_outcome;
      overrides_applied_count;
      instructions_applied_count;
      skipped = overrides_skipped @ instructions_skipped;
    }
