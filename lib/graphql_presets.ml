module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

let preset_manifest_typ =
  Schema.obj "PresetManifest"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.preset_name)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.preset_description)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.preset_created_at)
      ; Schema.field "overrideCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.override_count)
      ; Schema.field "overrideKeys"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.override_keys)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.keepers)
      ; Schema.field "assignmentCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.assignment_count)
      ; Schema.field "laneCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Prompt_preset.manifest) -> m.lane_count)
      ]

(* A preset directory that could not be read, as {!Prompt_preset.listing}
   pairs it: the directory name and the reason. *)
let preset_unreadable_typ =
  Schema.obj "PresetUnreadable"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((name, _reason) : string * string) -> name)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_name, reason) : string * string) -> reason)
      ]

let presets_listing_typ =
  Schema.obj "PresetsListing"
    ~fields:
      [ Schema.field "presets"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null preset_manifest_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.listing) -> l.presets)
      ; Schema.field "unreadable"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_unreadable_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Prompt_preset.listing) -> l.unreadable)
      ]

let preset_prompt_override_typ =
  Schema.obj "PresetPromptOverride"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) -> e.key)
      ; Schema.field "value"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) -> e.value)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) ->
            String.length e.value)
      ; Schema.field "authoredAgainst"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) ->
            e.authored_against)
      ; Schema.field "templateVariables"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Prompt_override_persistence.entry) ->
            e.template_variables)
      ]

let preset_instruction_typ =
  Schema.obj "PresetInstruction"
    ~fields:
      [ Schema.field "keeperFile"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((file, _text) : string * string) -> file)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_file, text) : string * string) ->
            String.length text)
      ; Schema.field "text"
          ~doc:
            "The instructions. Null when the caller may not read the Keeper, and \
             for everybody when the Keeper is not registered here."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun info ((file, text) : string * string) ->
            let live = Graphql_request_context.require_live info.ctx in
            if live.Graphql_request_context.sources.reads_keeper file then Some text
            else None)
      ]

let preset_assignment_typ =
  Schema.obj "PresetAssignment"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((keeper, _runtime) : string * string) -> keeper)
      ; Schema.field "runtime"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_keeper, runtime) : string * string) -> runtime)
      ]

let model_request_value_typ = Graphql_models.request_value ()
let model_job_lack_typ = Graphql_models.job_lack ()

let preset_step_typ =
  Schema.obj "PresetStep"
    ~fields:
      (Graphql_models.asked_fields
         ~request_value:model_request_value_typ
         (fun (step : Runtime_schema.order_step) -> step))

let preset_lane_typ =
  Schema.obj "PresetLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_models_edit.job) ->
            Runtime_schema.exact_lane_key l.owner)
      ; Schema.field "enabled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_models_edit.job) -> l.enabled)
      ; (* Null for a job that follows the default order. *)
        Schema.field "steps"
          ~typ:(Schema.list (Schema.non_null preset_step_typ))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_models_edit.job) -> l.steps)
      ; Schema.field "maxOutputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_models_edit.job) -> l.max_output_tokens)
      ]

let preset_snapshot_typ =
  Schema.obj "PresetSnapshot"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.name)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.description)
      ; Schema.field "createdAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.created_at)
      ; Schema.field "promptOverrides"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_prompt_override_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.prompt_overrides)
      ; Schema.field "instructions"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_instruction_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.instructions)
      ; Schema.field "assignments"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_assignment_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.assignments)
      ; Schema.field "lanes"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null preset_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Prompt_preset.snapshot) -> s.lanes)
      ]

type preset_saved_settings_status =
  | Psss_matches
  | Psss_differs
  | Psss_unavailable
[@@deriving enumerate]

let preset_saved_settings_status_name = function
  | Psss_matches -> "MATCHES"
  | Psss_differs -> "DIFFERS"
  | Psss_unavailable -> "UNAVAILABLE"

let preset_saved_settings_status_typ =
  Schema.enum "PresetSavedSettingsStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (preset_saved_settings_status_name v) ~value:v)
         all_of_preset_saved_settings_status)

let preset_saved_settings_typ =
  Schema.obj "PresetSavedSettings"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null preset_saved_settings_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : (bool, string) result) ->
            match r with
            | Ok true -> Psss_matches
            | Ok false -> Psss_differs
            | Error _ -> Psss_unavailable)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : (bool, string) result) ->
            match r with Ok _ -> None | Error reason -> Some reason)
      ]

type preset_prompt_file_row =
  { ppf_key : string
  ; ppf_path : string option
  ; ppf_source : Prompt_registry_types.prompt_source
  }

let preset_prompt_file_typ =
  Schema.obj "PresetPromptFile"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : preset_prompt_file_row) -> r.ppf_key)
      ; Schema.field "path"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : preset_prompt_file_row) -> r.ppf_path)
      ; Schema.field "source"
          ~typ:(Schema.non_null Graphql_prompts.prompt_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : preset_prompt_file_row) -> r.ppf_source)
      ]

type preset_default_prompts_status =
  | Pdps_unknown
  | Pdps_matches
  | Pdps_differs
[@@deriving enumerate]

let preset_default_prompts_status_name = function
  | Pdps_unknown -> "UNKNOWN"
  | Pdps_matches -> "MATCHES"
  | Pdps_differs -> "DIFFERS"

let preset_default_prompts_status_typ =
  Schema.enum "PresetDefaultPromptsStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (preset_default_prompts_status_name v) ~value:v)
         all_of_preset_default_prompts_status)

let preset_default_prompt_change_typ =
  Schema.obj "PresetDefaultPromptChange"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((key, _, _) : string * string option * string option) ->
            key)
      ; Schema.field "savedSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((_, saved, _) : string * string option * string option) ->
            saved)
      ; Schema.field "currentSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _
              ((_, _, current) : string * string option * string option) ->
            current)
      ]

let preset_default_prompts_typ =
  Schema.obj "PresetDefaultPrompts"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null preset_default_prompts_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Prompt_preset.default_comparison) ->
            match c with
            | Prompt_preset.Defaults_unknown -> Pdps_unknown
            | Prompt_preset.Defaults_match -> Pdps_matches
            | Prompt_preset.Defaults_differ _ -> Pdps_differs)
      ; Schema.field "changes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_default_prompt_change_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Prompt_preset.default_comparison) ->
            match c with
            | Prompt_preset.Defaults_unknown | Prompt_preset.Defaults_match -> []
            | Prompt_preset.Defaults_differ changes -> changes)
      ]

let preset_job_back_to_default_typ =
  Schema.obj "PresetJobBackToDefault"
    ~fields:
      [ Schema.field "job"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Prompt_preset.back_to_default) ->
            Standalone_lane.to_id r.job)
      ; Schema.field "onNow"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Prompt_preset.back_to_default) -> r.on_now)
      ; (* As ModelJob.lacks, once the settings of the job are gone. *)
        Schema.field "lacks"
          ~typ:model_job_lack_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Prompt_preset.back_to_default) -> r.lacks)
      ]

type preset_detail_found =
  { pdf_snapshot : Prompt_preset.snapshot
  ; pdf_directory : string
  ; pdf_saved_settings : (bool, string) result
  ; pdf_jobs_back_to_default : Prompt_preset.back_to_default list option
  ; pdf_prompt_files : preset_prompt_file_row list
  ; pdf_default_prompts : Prompt_preset.default_comparison
  }

let preset_detail_found_typ =
  Schema.obj "PresetDetailFound"
    ~fields:
      [ Schema.field "preset"
          ~typ:(Schema.non_null preset_snapshot_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_snapshot)
      ; Schema.field "directory"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_directory)
      ; Schema.field "savedSettings"
          ~typ:(Schema.non_null preset_saved_settings_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_saved_settings)
      ; (* The jobs whose settings a restore takes out of runtime.toml. Null when
           the file could not be read, or has a job in a form no save takes out. *)
        Schema.field "jobsBackToDefault"
          ~typ:(Schema.list (Schema.non_null preset_job_back_to_default_typ))
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_jobs_back_to_default)
      ; Schema.field "promptFiles"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null preset_prompt_file_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_prompt_files)
      ; Schema.field "defaultPrompts"
          ~typ:(Schema.non_null preset_default_prompts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : preset_detail_found) -> d.pdf_default_prompts)
      ]

let preset_detail_not_found_typ =
  Schema.obj "PresetDetailNotFound"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (name : string) -> name)
      ]

let preset_detail_unavailable_typ =
  Schema.obj "PresetDetailUnavailable"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((name, _reason) : string * string) -> name)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_name, reason) : string * string) -> reason)
      ]

let preset_detail_result_typ :
    (Graphql_request_context.ctx, [ `PresetDetailResult ]) Schema.abstract_typ =
  Schema.union "PresetDetailResult"

let preset_detail_as_found =
  Schema.add_type preset_detail_result_typ preset_detail_found_typ

let preset_detail_as_not_found =
  Schema.add_type preset_detail_result_typ preset_detail_not_found_typ

let preset_detail_as_unavailable =
  Schema.add_type preset_detail_result_typ preset_detail_unavailable_typ
