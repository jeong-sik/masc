module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Prompt catalog: every registered prompt with the text it resolves to       *)
(* ------------------------------------------------------------------------- *)

type prompt_catalog = {
  pc_prompts : Prompt_registry.listed_prompt list;
  pc_held_back : (Prompt_override_persistence.entry * string) list;
}

let prompt_operator_surface_name = function
  | Prompt_registry_types.Primary -> "PRIMARY"
  | Prompt_registry_types.Fragment -> "FRAGMENT"

let prompt_operator_surface_typ =
  Schema.enum "PromptOperatorSurface"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (prompt_operator_surface_name v) ~value:v)
         [ Prompt_registry_types.Primary; Prompt_registry_types.Fragment ])

let prompt_source_name = function
  | Prompt_registry_types.Override -> "OVERRIDE"
  | Prompt_registry_types.File -> "FILE"
  | Prompt_registry_types.Missing -> "MISSING"

let prompt_source_typ =
  Schema.enum "PromptSource"
    ~doc:
      "Where a prompt's effective text came from: its override, else its \
       file, else neither."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (prompt_source_name v) ~value:v)
         [ Prompt_registry_types.Override
         ; Prompt_registry_types.File
         ; Prompt_registry_types.Missing
         ])

let prompt_authoring_issue_code_typ =
  Schema.enum "PromptAuthoringIssueCode"
    ~values:[ Schema.enum_value "INVALID_OPERATOR_SURFACE" ~value:() ]

let prompt_authoring_issue_typ =
  Schema.obj "PromptAuthoringIssue"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null prompt_authoring_issue_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface _ -> ())
      ; Schema.field "field"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface _ ->
                "operator_surface")
      ; Schema.field "value"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface { value; _ } ->
                value)
      ; Schema.field "sourceFile"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (issue : Prompt_registry_types.authoring_issue) ->
            match issue with
            | Prompt_registry_types.Invalid_operator_surface { source_file; _ }
              ->
                source_file)
      ]

let prompt_item_typ =
  Schema.obj "PromptItem"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.key)
      ; Schema.field "overrideDefaultMoved"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~doc:
            "True only with an override in force whose default has changed \
             since it was written. The override still applies."
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.override_default_moved)
      ; Schema.field "category"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.category)
      ; Schema.field "operatorSurface"
          ~typ:(Schema.non_null prompt_operator_surface_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.operator_surface)
      ; Schema.field "authoringIssues"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_authoring_issue_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.authoring_issues)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.description)
      ; Schema.field "effective"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.effective)
      ; Schema.field "fileValue" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.file_value)
      ; Schema.field "overrideValue" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.override_value)
      ; Schema.field "filePath" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.file_path)
      ; Schema.field "fileExists"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            Option.is_some p.Prompt_registry.resolution.Prompt_registry.file_value)
      ; Schema.field "source"
          ~typ:(Schema.non_null prompt_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.resolution.Prompt_registry.source)
      ; Schema.field "hasOverride"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            Option.is_some p.Prompt_registry.resolution.Prompt_registry.override_value)
      ; Schema.field "charCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            String.length
              p.Prompt_registry.resolution.Prompt_registry.effective)
      ; Schema.field "requiredFile"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.required_file)
      ; Schema.field "templateVariables"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.Prompt_registry.meta.Prompt_registry.template_variables)
      ]

let prompt_held_back_typ =
  Schema.obj "PromptHeldBack"
    ~doc:
      "A saved override that is on disk and not in force, with the reason."
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((entry : Prompt_override_persistence.entry), _reason) ->
              entry.Prompt_override_persistence.key)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((entry : Prompt_override_persistence.entry), _reason) ->
              String.length entry.Prompt_override_persistence.value)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_entry, reason) -> reason)
      ]

let prompt_catalog_typ =
  Schema.obj "PromptCatalog"
    ~fields:
      [ Schema.field "prompts"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null prompt_item_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : prompt_catalog) -> c.pc_prompts)
      ; Schema.field "heldBack"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null prompt_held_back_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : prompt_catalog) -> c.pc_held_back)
      ]

(* The lightweight index of a Keeper's captured prompts: which turns were
   captured and the size of each block, never the text. The route
   [GET /api/v1/keepers/<name>/prompt-captures] reads the same
   [Keeper_prompt_capture.list_recent]. Both answer to the caller's private
   read of the Keeper, because the index names the memory facts that went into
   a prompt. *)
let prompt_block_destination_name = function
  | Keeper_prompt_capture.System_prompt -> "SYSTEM_PROMPT"
  | Keeper_prompt_capture.Extra_context -> "EXTRA_CONTEXT"

let prompt_block_destination_typ =
  Schema.enum "PromptBlockDestination"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (prompt_block_destination_name v) ~value:v)
         Keeper_prompt_capture.all_of_block_destination)

let prompt_capture_index_block_typ =
  Schema.obj "PromptCaptureIndexBlock"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) ->
            Prompt_block_id.to_string b.ib_id)
      ; Schema.field "bytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) -> b.ib_bytes)
      ; Schema.field "sha256"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) ->
            Agent_core_sha256.to_hex b.ib_sha256)
      ; Schema.field "destination"
          ~typ:(Schema.non_null prompt_block_destination_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Keeper_prompt_capture.index_block) ->
            b.ib_destination)
      ]

let prompt_capture_index_entry_typ =
  Schema.obj "PromptCaptureIndexEntry"
    ~fields:
      [ Schema.field "turnRef"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            Ids.Turn_ref.to_string e.ie_turn_ref)
      ; Schema.field "traceId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_trace_id)
      ; Schema.field "absoluteTurn"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_absolute_turn)
      ; Schema.field "capturedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_captured_at)
      ; Schema.field "blocks"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_capture_index_block_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_blocks)
      ; Schema.field "ordinaryMemoryIds"
          ~typ:(Schema.list (Schema.non_null Schema.string))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_ordinary_memory_ids)
      ; Schema.field "totalBlockBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_total_block_bytes)
      ; Schema.field "assembledBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_assembled_bytes)
      ; Schema.field "hasAssembled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_has_assembled)
      ; Schema.field "systemPromptBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_system_prompt_bytes)
      ; Schema.field "hasSystemPrompt"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_has_system_prompt)
      ]

let prompt_capture_index_typ =
  Schema.obj "PromptCaptureIndex"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_prompt_capture.index_page) -> p.ip_keeper)
      ; Schema.field "skippedRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_prompt_capture.index_page) ->
            p.ip_skipped_rows)
      ; Schema.field "entries"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_capture_index_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_prompt_capture.index_page) ->
            p.ip_entries)
      ]
