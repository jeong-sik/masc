module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Csp = Config_schema_projection
module Cfk = Shared_types.Config_field_kind

type authorized = { config : Workspace.config }

(* ------------------------------------------------------------------------- *)
(* Closed enums (pure OCaml types; Schema.enum bindings live in make_fields) *)
(* ------------------------------------------------------------------------- *)

let config_category_kind_name = function
  | Csp.Cat_runtime_providers -> "RUNTIME_PROVIDERS"
  | Csp.Cat_routing_failover -> "ROUTING_FAILOVER"
  | Csp.Cat_keepers_autonomy -> "KEEPERS_AUTONOMY"
  | Csp.Cat_sandbox_infra -> "SANDBOX_INFRA"
  | Csp.Cat_memory_knowledge -> "MEMORY_KNOWLEDGE"
  | Csp.Cat_economy_connectors -> "ECONOMY_CONNECTORS"
  | Csp.Cat_observability_ops -> "OBSERVABILITY_OPS"
;;

type config_field_type_enum =
  | Cft_boolean
  | Cft_integer
  | Cft_float
  | Cft_string
  | Cft_text
  | Cft_enum
  | Cft_runtime_target
  | Cft_string_list
  | Cft_structured
  | Cft_secret
[@@deriving enumerate]

let config_field_type_name = function
  | Cft_boolean -> "BOOLEAN"
  | Cft_integer -> "INTEGER"
  | Cft_float -> "FLOAT"
  | Cft_string -> "STRING"
  | Cft_text -> "TEXT"
  | Cft_enum -> "ENUM"
  | Cft_runtime_target -> "RUNTIME_TARGET"
  | Cft_string_list -> "STRING_LIST"
  | Cft_structured -> "STRUCTURED"
  | Cft_secret -> "SECRET"
;;

let config_field_type_of_kind = function
  | Cfk.Boolean -> Cft_boolean
  | Cfk.Integer _ -> Cft_integer
  | Cfk.Float _ -> Cft_float
  | Cfk.Line -> Cft_string
  | Cfk.Text -> Cft_text
  | Cfk.Enum _ -> Cft_enum
  | Cfk.Runtime_target _ -> Cft_runtime_target
  | Cfk.String_list -> Cft_string_list
  | Cfk.Structured -> Cft_structured
  | Cfk.Secret -> Cft_secret
;;

let all_config_provenances =
  [ Csp.Prov_default
  ; Csp.Prov_global
  ; Csp.Prov_project
  ; Csp.Prov_keeper
  ; Csp.Prov_env_override
  ]
;;

let config_provenance_name = function
  | Csp.Prov_default -> "DEFAULT"
  | Csp.Prov_global -> "GLOBAL"
  | Csp.Prov_project -> "PROJECT"
  | Csp.Prov_keeper -> "KEEPER"
  | Csp.Prov_env_override -> "ENV_OVERRIDE"
;;

let config_value_state_name = function
  | Csp.Optional_unset -> "OPTIONAL_UNSET"
  | Csp.Inherited -> "INHERITED"
  | Csp.Written_as_shipped -> "WRITTEN_AS_SHIPPED"
  | Csp.Written_unlike_shipped -> "WRITTEN_UNLIKE_SHIPPED"
  | Csp.Written_unshipped -> "WRITTEN_UNSHIPPED"
;;

let config_env_precedence_name = function
  | Csp.Env_over_file -> "ENV_OVER_FILE"
  | Csp.File_over_env -> "FILE_OVER_ENV"
;;

let config_number_unit_name unit =
  String.uppercase_ascii (Shared_types.Number_unit.to_wire unit)
;;

let all_config_reload_scopes = [ Csp.Hot_reload; Csp.Next_turn; Csp.Restart_required ]

let config_reload_scope_name = function
  | Csp.Hot_reload -> "HOT_RELOAD"
  | Csp.Next_turn -> "NEXT_TURN"
  | Csp.Restart_required -> "RESTART_REQUIRED"
;;

type task_deletion_cleanup_enum =
  | Tdcs_required
  | Tdcs_verified
[@@deriving enumerate]

let task_deletion_cleanup_name = function
  | Tdcs_required -> "REQUIRED"
  | Tdcs_verified -> "VERIFIED"
;;

(* ------------------------------------------------------------------------- *)
(* View records for GraphQL projections                                      *)
(* ------------------------------------------------------------------------- *)

type config_int_range_view =
  { cir_min_inclusive : int option
  ; cir_max_inclusive : int option
  }

type config_float_range_view =
  { cfr_min_inclusive : float option
  ; cfr_min_exclusive : float option
  ; cfr_max_inclusive : float option
  ; cfr_max_exclusive : float option
  }

type config_secret_value_view =
  { csv_configured : bool
  ; csv_masked : string
  ; csv_source : string
  }

type task_inspection_found_view =
  { tif_task_id : string
  ; tif_task : Masc_domain.task
  }

type task_inspection_deletion_view =
  { tid_task_id : string
  ; tid_requested_at : string
  ; tid_cleanup : task_deletion_cleanup_enum
  }

(* ------------------------------------------------------------------------- *)
(* Domain logic helpers                                                      *)
(* ------------------------------------------------------------------------- *)

type task_inspection_outcome =
  | Tio_backlog of task_inspection_found_view
  | Tio_archive of task_inspection_found_view
  | Tio_deletion_recorded of task_inspection_deletion_view
  | Tio_not_observed of string
  | Tio_invalid_request of string
  | Tio_unavailable of string

let read_task_inspection ~(config : Workspace.config) ~task_id =
  let trimmed = String.trim task_id in
  if String.equal trimmed ""
  then Tio_invalid_request "task_id is required"
  else (
    match Workspace_query.read_task_inspection_r config ~task_id:trimmed with
    | Error _ -> Tio_unavailable "task detail unavailable"
    | Ok Workspace_query.Task_unobserved -> Tio_not_observed trimmed
    | Ok (Workspace_query.Task_deletion_recorded receipt) ->
      let tid_cleanup =
        match receipt.Masc_domain.phase with
        | Masc_domain.Cleanup_required _ -> Tdcs_required
        | Masc_domain.Cleanup_verified -> Tdcs_verified
      in
      Tio_deletion_recorded
        { tid_task_id = trimmed
        ; tid_requested_at = receipt.requested_at
        ; tid_cleanup
        }
    | Ok (Workspace_query.Inspected_task { task; location }) ->
      (match Workspace_goal_index.read_goal_task_links_authoritative_r config with
       | Error _ -> Tio_unavailable "task detail unavailable"
       | Ok _ ->
         let found = { tif_task_id = trimmed; tif_task = task } in
         (match location with
          | Workspace_query.Task_backlog -> Tio_backlog found
          | Workspace_query.Task_archive -> Tio_archive found))
    | exception (Sys_error _ | Unix.Unix_error _ | Workspace_backlog.Backlog_read_failed _) ->
      Tio_unavailable "task detail unavailable")
;;

(* ------------------------------------------------------------------------- *)
(* GraphQL schema definitions (polymorphic in 'ctx)                          *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
        ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result)
    ~(task_typ : (ctx, Masc_domain.task option) Schema.typ) :
    (ctx, unit) Schema.field list =
  (* ---- 1. Query.configSchema types ---- *)
  let config_category_kind_typ =
    Schema.enum "ConfigSchemaCategoryKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_category_kind_name v) ~value:v)
           Csp.all_config_categories)
  in
  let config_field_type_typ =
    Schema.enum "ConfigFieldType"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_field_type_name v) ~value:v)
           all_of_config_field_type_enum)
  in
  let config_provenance_typ =
    Schema.enum "ConfigProvenance"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_provenance_name v) ~value:v)
           all_config_provenances)
  in
  let config_value_state_typ =
    Schema.enum "ConfigValueState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_value_state_name v) ~value:v)
           Csp.all_of_value_state)
  in
  let config_env_precedence_typ =
    Schema.enum "ConfigEnvPrecedence"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_env_precedence_name v) ~value:v)
           Csp.all_of_env_precedence)
  in
  let config_number_unit_typ =
    Schema.enum "ConfigNumberUnit"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_number_unit_name v) ~value:v)
           Shared_types.Number_unit.all)
  in
  let config_reload_scope_typ =
    Schema.enum "ConfigReloadScope"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_reload_scope_name v) ~value:v)
           all_config_reload_scopes)
  in
  let config_int_range_typ =
    Schema.obj "ConfigIntRange"
      ~fields:
        [ Schema.field "minInclusive" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : config_int_range_view) -> r.cir_min_inclusive)
        ; Schema.field "maxInclusive" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : config_int_range_view) -> r.cir_max_inclusive)
        ]
  in
  let config_float_range_typ =
    Schema.obj "ConfigFloatRange"
      ~fields:
        [ Schema.field "minInclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_min_inclusive)
        ; Schema.field "minExclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_min_exclusive)
        ; Schema.field "maxInclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_max_inclusive)
        ; Schema.field "maxExclusive" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : config_float_range_view) -> r.cfr_max_exclusive)
        ]
  in
  let config_bool_value_typ =
    Schema.obj "ConfigBoolValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (v : bool) -> v)
        ]
  in
  let config_int_value_typ =
    Schema.obj "ConfigIntValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (v : int) -> v)
        ]
  in
  let config_float_value_typ =
    Schema.obj "ConfigFloatValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (v : float) -> v)
        ]
  in
  let config_string_value_typ =
    Schema.obj "ConfigStringValue"
      ~fields:
        [ Schema.field "value" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : string) -> v)
        ]
  in
  let config_string_list_value_typ =
    Schema.obj "ConfigStringListValue"
      ~fields:
        [ Schema.field "values"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (vs : string list) -> vs)
        ]
  in
  let config_structured_value_typ =
    Schema.obj "ConfigStructuredValue"
      ~fields:
        [ Schema.field "json" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (j : string) -> j)
        ]
  in
  let config_secret_value_typ =
    Schema.obj "ConfigSecretValue"
      ~fields:
        [ Schema.field "configured" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (s : config_secret_value_view) -> s.csv_configured)
        ; Schema.field "masked" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (s : config_secret_value_view) -> s.csv_masked)
        ; Schema.field "source" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (s : config_secret_value_view) -> s.csv_source)
        ]
  in
  let config_field_value_typ = Schema.union "ConfigFieldValue" in
  let cfv_as_bool = Schema.add_type config_field_value_typ config_bool_value_typ in
  let cfv_as_int = Schema.add_type config_field_value_typ config_int_value_typ in
  let cfv_as_float = Schema.add_type config_field_value_typ config_float_value_typ in
  let cfv_as_string = Schema.add_type config_field_value_typ config_string_value_typ in
  let cfv_as_string_list =
    Schema.add_type config_field_value_typ config_string_list_value_typ
  in
  let cfv_as_structured =
    Schema.add_type config_field_value_typ config_structured_value_typ
  in
  let cfv_as_secret = Schema.add_type config_field_value_typ config_secret_value_typ in
  let wrap_config_value = function
    | Csp.Val_null -> None
    | Csp.Val_bool b -> Some (cfv_as_bool b)
    | Csp.Val_int i -> Some (cfv_as_int i)
    | Csp.Val_float f -> Some (cfv_as_float f)
    | Csp.Val_string s -> Some (cfv_as_string s)
    | Csp.Val_string_list xs -> Some (cfv_as_string_list xs)
    | Csp.Val_structured j -> Some (cfv_as_structured (Yojson.Safe.to_string j))
    | Csp.Val_secret { configured; masked; source } ->
      Some (cfv_as_secret { csv_configured = configured; csv_masked = masked; csv_source = source })
  in
  let config_schema_field_typ =
    Schema.obj "ConfigSchemaField"
      ~fields:
        [ Schema.field "table" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.table)
        ; Schema.field "key" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.key)
        ; Schema.field "fullKey" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.full_key)
        ; Schema.field "env" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              Option.map (fun (e : Csp.env_binding) -> e.name) f.env)
        ; Schema.field "envPrecedence" ~typ:config_env_precedence_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              Option.map (fun (e : Csp.env_binding) -> e.precedence) f.env)
        ; Schema.field "fieldType" ~typ:(Schema.non_null config_field_type_typ) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> config_field_type_of_kind f.kind)
        ; Schema.field "enumValues" ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Enum { first; rest } | Cfk.Runtime_target { first; rest } ->
                Some (first :: rest)
              | Cfk.Boolean | Cfk.Integer _ | Cfk.Float _ | Cfk.Line | Cfk.Text
              | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "intRange" ~typ:config_int_range_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Integer { min_inclusive = None; max_inclusive = None; _ } -> None
              | Cfk.Integer { min_inclusive; max_inclusive; _ } ->
                Some { cir_min_inclusive = min_inclusive; cir_max_inclusive = max_inclusive }
              | Cfk.Boolean | Cfk.Float _ | Cfk.Line | Cfk.Text | Cfk.Enum _
              | Cfk.Runtime_target _ | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "floatRange" ~typ:config_float_range_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Float { lower = None; upper = None; _ } -> None
              | Cfk.Float { lower; upper; _ } ->
                Some
                  { cfr_min_inclusive = Cfk.inclusive lower
                  ; cfr_min_exclusive = Cfk.exclusive lower
                  ; cfr_max_inclusive = Cfk.inclusive upper
                  ; cfr_max_exclusive = Cfk.exclusive upper
                  }
              | Cfk.Boolean | Cfk.Integer _ | Cfk.Line | Cfk.Text | Cfk.Enum _
              | Cfk.Runtime_target _ | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "numberUnit" ~typ:config_number_unit_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              match f.kind with
              | Cfk.Integer { unit; _ } | Cfk.Float { unit; _ } -> unit
              | Cfk.Boolean | Cfk.Line | Cfk.Text | Cfk.Enum _ | Cfk.Runtime_target _
              | Cfk.String_list | Cfk.Structured | Cfk.Secret -> None)
        ; Schema.field "currentValue" ~typ:config_field_value_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> wrap_config_value f.current_value)
        ; Schema.field "defaultValue" ~typ:config_field_value_typ ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> wrap_config_value f.default_value)
        ; Schema.field "provenance" ~typ:(Schema.non_null config_provenance_typ) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.provenance)
        ; Schema.field "valueState" ~typ:(Schema.non_null config_value_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.value_state)
        ; Schema.field "reloadScope" ~typ:(Schema.non_null config_reload_scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.reload_scope)
        ; Schema.field "secret" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.secret)
        ; Schema.field "writable" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.writable)
        ; Schema.field "description" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) -> f.description)
        ; Schema.field "label" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              Option.map (fun (m : Csp.entity_meta) -> m.label) f.meta)
        ; Schema.field "entityTitle" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              Option.map (fun (m : Csp.entity_meta) -> m.entity_title) f.meta)
        ; Schema.field "subGroup" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : Csp.field_spec) ->
              Option.bind f.meta (fun (m : Csp.entity_meta) -> m.sub_group))
        ]
  in
  let config_schema_category_typ =
    Schema.obj "ConfigSchemaCategory"
      ~fields:
        [ Schema.field "categoryId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.id)
        ; Schema.field "category" ~typ:(Schema.non_null config_category_kind_typ) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.category)
        ; Schema.field "title" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.title)
        ; Schema.field "fieldCount" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> List.length c.fields)
        ; Schema.field "fields"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null config_schema_field_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Csp.category_spec) -> c.fields)
        ]
  in
  let config_schema_document_typ =
    Schema.obj "ConfigSchemaDocument"
      ~fields:
        [ Schema.field "target" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.target)
        ; Schema.field "keeper" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.keeper)
        ; Schema.field "fileExists" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.file_exists)
        ; Schema.field "fileSha256" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.file_sha256)
        ; Schema.field "categories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null config_schema_category_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Csp.schema_data) -> d.categories)
        ]
  in
  let config_schema_not_found_typ =
    Schema.obj "ConfigSchemaNotFound"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let config_schema_validation_failed_typ =
    Schema.obj "ConfigSchemaValidationFailed"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let config_schema_unavailable_typ =
    Schema.obj "ConfigSchemaUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let config_schema_result_typ = Schema.union "ConfigSchemaResult" in
  let csr_as_document = Schema.add_type config_schema_result_typ config_schema_document_typ in
  let csr_as_not_found =
    Schema.add_type config_schema_result_typ config_schema_not_found_typ
  in
  let csr_as_validation_failed =
    Schema.add_type config_schema_result_typ config_schema_validation_failed_typ
  in
  let csr_as_unavailable =
    Schema.add_type config_schema_result_typ config_schema_unavailable_typ
  in

  (* ---- 2. Query.taskInspection types ---- *)
  let task_deletion_cleanup_typ =
    Schema.enum "TaskDeletionCleanupState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (task_deletion_cleanup_name v) ~value:v)
           all_of_task_deletion_cleanup_enum)
  in
  let run_plan =
    Graphql_task_plan.make_field
      ~authorize:(fun ctx ~parent ~field ->
        authorize ctx ~parent ~field |> Result.map (fun auth -> auth.config))
      ~task_id_of:(fun (v : task_inspection_found_view) -> v.tif_task_id)
  in
  let task_found parent =
    Schema.obj parent
      ~fields:
        [ Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_found_view) -> v.tif_task_id)
        ; Schema.field "task" ~typ:(Schema.non_null task_typ) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_found_view) -> v.tif_task)
        ; run_plan ~parent
        ]
  in
  let task_inspection_backlog_typ = task_found "TaskInspectionBacklog" in
  let task_inspection_archive_typ = task_found "TaskInspectionArchive" in
  let task_inspection_deletion_typ =
    Schema.obj "TaskInspectionDeletionRecorded"
      ~fields:
        [ Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_task_id)
        ; Schema.field "requestedAt" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_requested_at)
        ; Schema.field "cleanup" ~typ:(Schema.non_null task_deletion_cleanup_typ) ~args:Arg.[]
            ~resolve:(fun _ (v : task_inspection_deletion_view) -> v.tid_cleanup)
        ]
  in
  let task_inspection_not_observed_typ =
    Schema.obj "TaskInspectionNotObserved"
      ~fields:
        [ Schema.field "taskId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (task_id : string) -> task_id)
        ]
  in
  let task_inspection_invalid_request_typ =
    Schema.obj "TaskInspectionInvalidRequest"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_inspection_unavailable_typ =
    Schema.obj "TaskInspectionUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let task_inspection_result_typ = Schema.union "TaskInspectionResult" in
  let ti_as_backlog = Schema.add_type task_inspection_result_typ task_inspection_backlog_typ in
  let ti_as_archive = Schema.add_type task_inspection_result_typ task_inspection_archive_typ in
  let ti_as_deletion =
    Schema.add_type task_inspection_result_typ task_inspection_deletion_typ
  in
  let ti_as_not_observed =
    Schema.add_type task_inspection_result_typ task_inspection_not_observed_typ
  in
  let ti_as_invalid_request =
    Schema.add_type task_inspection_result_typ task_inspection_invalid_request_typ
  in
  let ti_as_unavailable =
    Schema.add_type task_inspection_result_typ task_inspection_unavailable_typ
  in

  (* ---- Root Query fields ---- *)
  let config_schema_field =
    Schema.io_field "configSchema"
      ~typ:(Schema.non_null config_schema_result_typ)
      ~args:
        Arg.
          [ Arg.arg "target" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "keeper" ~typ:Arg.string
          ]
      ~resolve:(fun info () target keeper ->
        match authorize info.ctx ~parent:"Query" ~field:"configSchema" with
        | Error err -> Error err
        | Ok auth ->
          (match Csp.parse_target ~target:(Some target) ~keeper with
           | Error (_, msg) -> Error (Gql_field_error.Failed msg)
           | Ok parsed_target ->
             let res =
               Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.configSchema"
                 (fun () ->
                    Csp.read ~base_path:auth.config.base_path ~target:parsed_target ())
             in
             (match res with
              | Ok doc -> Ok (csr_as_document doc)
              | Error (Csp.Refused detail) -> Error (Gql_field_error.Failed detail)
              | Error (Csp.Not_found detail) -> Ok (csr_as_not_found detail)
              | Error (Csp.Validation_failed detail) -> Ok (csr_as_validation_failed detail)
              | Error (Csp.Store_unavailable detail) -> Ok (csr_as_unavailable detail))))
  in
  let task_inspection_field =
    Schema.io_field "taskInspection"
      ~typ:(Schema.non_null task_inspection_result_typ)
      ~args:Arg.[ Arg.arg "taskId" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () task_id ->
        match authorize info.ctx ~parent:"Query" ~field:"taskInspection" with
        | Error err -> Error err
        | Ok auth ->
          let outcome =
            Domain_pool_ref.submit_io_or_inline ~name:"Graphql_ops_core.taskInspection"
              (fun () -> read_task_inspection ~config:auth.config ~task_id)
          in
          Ok
            (match outcome with
             | Tio_backlog v -> ti_as_backlog v
             | Tio_archive v -> ti_as_archive v
             | Tio_deletion_recorded v -> ti_as_deletion v
             | Tio_not_observed tid -> ti_as_not_observed tid
             | Tio_invalid_request detail -> ti_as_invalid_request detail
             | Tio_unavailable detail -> ti_as_unavailable detail))
  in
  [ config_schema_field; task_inspection_field ]
;;
