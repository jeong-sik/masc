open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Refresh = Workspace_memory_refresh

type refresh_state =
  | Queued
  | No_owner
  | Unavailable

let refresh_state_name = function
  | Queued -> "QUEUED"
  | No_owner -> "NO_OWNER"
  | Unavailable -> "UNAVAILABLE"

let refresh_state_typ =
  Schema.enum "PromptCuratorRefreshState"
    ~values:
      (List.map
         (fun state -> Schema.enum_value (refresh_state_name state) ~value:state)
         [ Queued; No_owner; Unavailable ])

let curator_refresh_typ =
  Schema.obj "PromptCuratorRefresh"
    ~doc:
      "What became of the request to sort the shared memory again with the \
       new text."
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null refresh_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ -> function
            | Refresh.Queued -> Queued
            | Refresh.No_owner -> No_owner
            | Refresh.Unavailable (_ : string) -> Unavailable)
      ; Schema.field "detail" ~typ:Schema.string
          ~doc:"Why it is unavailable."
          ~args:Arg.[]
          ~resolve:(fun _ -> function
            | Refresh.Queued | Refresh.No_owner -> None
            | Refresh.Unavailable detail -> Some detail)
      ]

type written =
  { key : string
  ; curator_refresh : Refresh.t option
  }

let prompt_field ~doc key_of =
  Schema.field "prompt" ~typ:Graphql_prompts.prompt_item_typ ~doc ~args:Arg.[]
    ~resolve:(fun _ src -> Prompt_registry.find_prompt (key_of src))

let curator_refresh_field =
  Schema.field "curatorRefresh" ~typ:curator_refresh_typ
    ~doc:"Null for a prompt the Workspace Memory curator does not read."
    ~args:Arg.[]
    ~resolve:(fun _ written -> written.curator_refresh)

let saved_typ =
  Schema.obj "PromptOverrideSaved"
    ~fields:
      [ prompt_field ~doc:"The prompt with the text that is saved for it now."
          (fun written -> written.key)
      ; curator_refresh_field
      ]

let deleted_typ =
  Schema.obj "PromptOverrideDeleted"
    ~fields:
      [ Schema.field "deletedId"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ written ->
            Graphql_node_ref.(encode (Prompt (Override written.key))))
      ; prompt_field
          ~doc:
            "The prompt, which runs on its default again. Null when no prompt \
             had this text."
          (fun written -> written.key)
      ; curator_refresh_field
      ]

let moved_typ =
  Schema.obj "PromptOverrideMoved"
    ~doc:
      "The saved text or the default is not the one that was read. Nothing was \
       written."
    ~fields:
      [ prompt_field
          ~doc:"The prompt as it is now. Null when no prompt has the key."
          Fun.id
      ]

let refused_typ =
  Schema.obj "PromptOverrideRefused"
    ~doc:"Nothing was written. The reason is for a person to read."
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let save_result_typ
    : ( Graphql_request_context.ctx
      , [ `SavePromptOverrideResult ] )
      Schema.abstract_typ =
  Schema.union "SavePromptOverrideResult"

let save_as_saved = Schema.add_type save_result_typ saved_typ
let save_as_moved = Schema.add_type save_result_typ moved_typ
let save_as_refused = Schema.add_type save_result_typ refused_typ

let delete_result_typ
    : ( Graphql_request_context.ctx
      , [ `DeletePromptOverrideResult ] )
      Schema.abstract_typ =
  Schema.union "DeletePromptOverrideResult"

let delete_as_deleted = Schema.add_type delete_result_typ deleted_typ
let delete_as_moved = Schema.add_type delete_result_typ moved_typ
let delete_as_refused = Schema.add_type delete_result_typ refused_typ

let read_prompt_key id =
  match Graphql_node_ref.decode_prompt id with
  | Some (Graphql_node_ref.Item key) -> Ok key
  | Some (Graphql_node_ref.Override _) | None ->
      Error (Gql_field_error.Failed "promptId is not the id of a PromptItem")

let read_override_key id =
  match Graphql_node_ref.decode_prompt id with
  | Some (Graphql_node_ref.Override key) -> Ok key
  | Some (Graphql_node_ref.Item _) | None ->
      Error
        (Gql_field_error.Failed "overrideId is not the id of a PromptOverride")

let write (live : Graphql_request_context.live_ctx) ~revision key value ~written
    ~moved ~refused =
  match
    Prompt_override_write.write ~refresh_curator:live.sources.refresh_curator
      ~base_path:live.workspace_config.base_path ~revision key value
  with
  | Ok (Prompt_override_write.Written { curator_refresh }) ->
      written { key; curator_refresh }
  | Ok Prompt_override_write.Moved -> moved key
  | Error (Prompt_override_write.Validation reason) -> refused reason
  | Error (Prompt_override_write.Persistence reason) ->
      Log.Pages.error "prompt override persist failed: %s" reason;
      refused reason

(* The permission row is found by the name the field has. *)
let mutation name ~doc ~typ ~input resolve =
  Schema.io_field name ~doc
    ~typ:(Schema.non_null typ)
    ~args:Arg.[ arg "input" ~typ:(non_null input) ]
    ~resolve:(fun info () input ->
      let* live =
        Graphql_field_permissions.start_mutation info.Schema.ctx ~field:name
      in
      resolve live input)

let mutation_fields =
  [ mutation "savePromptOverride" ~typ:save_result_typ
      ~doc:
        "Saves an operator's text over a prompt, while expectedRevision still \
         names what is there."
      ~input:
        (Arg.obj "SavePromptOverrideInput"
           ~coerce:(fun revision prompt_id value -> (revision, prompt_id, value))
           ~fields:
             Arg.
               [ arg "expectedRevision" ~typ:(non_null string)
               ; arg "promptId" ~typ:(non_null guid)
               ; arg "value" ~typ:(non_null string)
               ])
      (fun live (revision, prompt_id, value) ->
        let+ key = read_prompt_key prompt_id in
        write live ~revision key (Some value) ~written:save_as_saved
          ~moved:save_as_moved ~refused:save_as_refused)
  ; mutation "deletePromptOverride" ~typ:delete_result_typ
      ~doc:
        "Drops a saved text, in force or held back, while expectedRevision \
         still names what is there."
      ~input:
        (Arg.obj "DeletePromptOverrideInput"
           ~coerce:(fun revision override_id -> (revision, override_id))
           ~fields:
             Arg.
               [ arg "expectedRevision" ~typ:(non_null string)
               ; arg "overrideId" ~typ:(non_null guid)
               ])
      (fun live (revision, override_id) ->
        let+ key = read_override_key override_id in
        write live ~revision key None ~written:delete_as_deleted
          ~moved:delete_as_moved ~refused:delete_as_refused)
  ]
