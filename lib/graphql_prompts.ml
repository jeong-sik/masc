module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Prompt catalog: every registered prompt and what an operator saved over it *)
(* ------------------------------------------------------------------------- *)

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

let prompt_authoring_issue_typ =
  Schema.obj "PromptAuthoringIssue"
    ~fields:
      [ Schema.field "field"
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

let prompt_override_typ =
  Schema.obj "PromptOverride"
    ~doc:
      "The text an operator saved for a prompt key. It outlives the prompt: a \
       server keeps a text it cannot use, and says why."
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Prompt_registry.saved_override) ->
            Graphql_node_ref.(encode (Prompt (Override o.entry.key))))
      ; Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Prompt_registry.saved_override) -> o.entry.key)
      ; Schema.field "value"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Prompt_registry.saved_override) -> o.entry.value)
      ; Schema.field "heldBackReason" ~typ:Schema.string
          ~doc:"Why this server does not use the text. Null when it is in force."
          ~args:Arg.[]
          ~resolve:(fun _ (o : Prompt_registry.saved_override) -> o.held_back)
      ; Schema.field "defaultMoved"
          ~typ:(Schema.non_null Schema.bool)
          ~doc:
            "The default, or the variables the prompt declares, changed after \
             the text was written. A text in force still applies."
          ~args:Arg.[]
          ~resolve:(fun _ (o : Prompt_registry.saved_override) ->
            o.default_moved)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.string)
          ~doc:"PromptItem.revision for this key, whether or not a prompt has it."
          ~args:Arg.[]
          ~resolve:(fun _ (o : Prompt_registry.saved_override) -> o.revision)
      ]

let prompt_item_typ =
  Schema.obj "PromptItem"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            Graphql_node_ref.(encode (Prompt (Item p.key))))
      ; Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) -> p.key)
      ; Schema.field "category"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) -> p.meta.category)
      ; Schema.field "operatorSurface"
          ~typ:(Schema.non_null prompt_operator_surface_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.meta.operator_surface)
      ; Schema.field "authoringIssues"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null prompt_authoring_issue_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.meta.authoring_issues)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.meta.description)
      ; Schema.field "effective"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.resolution.effective)
      ; Schema.field "source"
          ~typ:(Schema.non_null prompt_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.resolution.source)
      ; Schema.field "fileValue" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.resolution.file_value)
      ; Schema.field "filePath" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.resolution.file_path)
      ; Schema.field "override" ~typ:prompt_override_typ
          ~doc:"What is saved for this prompt, in force or held back."
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) -> p.saved)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.string)
          ~doc:
            "Names the saved text and the default under it, as read here. A \
             savePromptOverride or deletePromptOverride that sends it back \
             changes nothing once either of them is another text."
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) -> p.revision)
      ; Schema.field "templateVariables"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Prompt_registry.listed_prompt) ->
            p.meta.template_variables)
      ]

let prompt_catalog_typ =
  Schema.obj "PromptCatalog"
    ~fields:
      [ Schema.field "prompts"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null prompt_item_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Prompt_registry.catalog) -> c.prompts)
      ; Schema.field "heldBack"
          ~typ:(Schema.non_null (Schema.list prompt_override_typ))
          ~doc:
            "The saved texts this server does not use, those of a key no \
             prompt has included."
          ~args:Arg.[]
          ~resolve:(fun _ (c : Prompt_registry.catalog) ->
            List.map Option.some c.held_back)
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
  | Keeper_prompt_capture.Unverified -> "UNVERIFIED"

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
      ; Schema.field "captureId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_prompt_capture.index_entry) ->
            e.ie_capture_id)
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
