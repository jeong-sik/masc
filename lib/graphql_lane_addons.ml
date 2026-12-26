module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Result.Syntax

type image_inspection =
  | Image_available of { digest : string }
  | Image_unverified of { detail : string; timed_out : bool }

let image_inspector_ref :
    (Lane_addon_types.package -> image_inspection) option Atomic.t =
  Atomic.make None

let install_image_inspector fn = Atomic.set image_inspector_ref (Some fn)

let default_image_unavailable_msg =
  "Server process manager unavailable; image inspection was not performed"

let inspect_package_image (package : Lane_addon_types.package) =
  match Atomic.get image_inspector_ref with
  | None ->
      Image_unverified
        { detail = default_image_unavailable_msg; timed_out = false }
  | Some fn -> fn package

(* ------------------------------------------------------------------------- *)
(* Closed enums                                                              *)
(* ------------------------------------------------------------------------- *)

type category =
  | Lac_memory_judgment
  | Lac_browser
  | Lac_external_communications
  | Lac_voice_media
  | Lac_execution_environment
  | Lac_analysis
[@@deriving enumerate]

let category_of : Lane_addon_category.t -> category = function
  | Lane_addon_category.Memory_and_judgment -> Lac_memory_judgment
  | Lane_addon_category.Browser -> Lac_browser
  | Lane_addon_category.External_communications -> Lac_external_communications
  | Lane_addon_category.Voice_and_media -> Lac_voice_media
  | Lane_addon_category.Execution_environment -> Lac_execution_environment
  | Lane_addon_category.Analysis -> Lac_analysis

let category_name = function
  | Lac_memory_judgment -> "MEMORY_JUDGMENT"
  | Lac_browser -> "BROWSER"
  | Lac_external_communications -> "EXTERNAL_COMMUNICATIONS"
  | Lac_voice_media -> "VOICE_MEDIA"
  | Lac_execution_environment -> "EXECUTION_ENVIRONMENT"
  | Lac_analysis -> "ANALYSIS"

type runtime_presence =
  | Larp_live
  | Larp_retained
[@@deriving enumerate]

let runtime_presence_name = function
  | Larp_live -> "LIVE"
  | Larp_retained -> "RETAINED"

type phase_kind =
  | Lapk_attached
  | Lapk_observing
  | Lapk_failed
  | Lapk_detaching
  | Lapk_detached
[@@deriving enumerate]

let phase_kind_name = function
  | Lapk_attached -> "ATTACHED"
  | Lapk_observing -> "OBSERVING"
  | Lapk_failed -> "FAILED"
  | Lapk_detaching -> "DETACHING"
  | Lapk_detached -> "DETACHED"

type row_kind =
  | Lark_event
  | Lark_value
  | Lark_relation
[@@deriving enumerate]

let row_kind_of : Lane_addon_types.row_kind -> row_kind = function
  | Lane_addon_types.Event -> Lark_event
  | Lane_addon_types.Value -> Lark_value
  | Lane_addon_types.Relation -> Lark_relation

let row_kind_name = function
  | Lark_event -> "EVENT"
  | Lark_value -> "VALUE"
  | Lark_relation -> "RELATION"

type application_kind =
  | Laak_starting
  | Laak_cleaning
  | Laak_applied
  | Laak_inactive
  | Laak_failed
  | Laak_unknown
[@@deriving enumerate]

let application_kind_name = function
  | Laak_starting -> "STARTING"
  | Laak_cleaning -> "CLEANING"
  | Laak_applied -> "APPLIED"
  | Laak_inactive -> "INACTIVE"
  | Laak_failed -> "FAILED"
  | Laak_unknown -> "UNKNOWN"

type ask_mode =
  | Laam_single
  | Laam_multi
[@@deriving enumerate]

let ask_mode_of : Keeper_ask.answer_mode -> ask_mode = function
  | Keeper_ask.Single -> Laam_single
  | Keeper_ask.Multi -> Laam_multi

let ask_mode_name = function
  | Laam_single -> "SINGLE"
  | Laam_multi -> "MULTI"

type webhook_direction =
  | Lawd_inbound
  | Lawd_outbound
[@@deriving enumerate]

let webhook_direction_name = function
  | Lawd_inbound -> "INBOUND"
  | Lawd_outbound -> "OUTBOUND"

type declaration_error_code =
  | Ladec_invalid_request
  | Ladec_not_found
  | Ladec_revision_conflict
  | Ladec_invalid_declaration
  | Ladec_io_error
[@@deriving enumerate]

let declaration_error_code_of :
    Lane_addon_declaration.error_code -> declaration_error_code = function
  | Lane_addon_declaration.Invalid_request -> Ladec_invalid_request
  | Lane_addon_declaration.Not_found -> Ladec_not_found
  | Lane_addon_declaration.Revision_conflict -> Ladec_revision_conflict
  | Lane_addon_declaration.Invalid_declaration -> Ladec_invalid_declaration
  | Lane_addon_declaration.Io_error -> Ladec_io_error

let declaration_error_code_name = function
  | Ladec_invalid_request -> "INVALID_REQUEST"
  | Ladec_not_found -> "NOT_FOUND"
  | Ladec_revision_conflict -> "REVISION_CONFLICT"
  | Ladec_invalid_declaration -> "INVALID_DECLARATION"
  | Ladec_io_error -> "IO_ERROR"

type action_state =
  | Laas_queued
  | Laas_running
  | Laas_confirmed
  | Laas_failed_before_effect
  | Laas_outcome_unknown
[@@deriving enumerate]

let action_state_of : Lane_addon_action.state -> action_state = function
  | Lane_addon_action.Queued -> Laas_queued
  | Lane_addon_action.Running -> Laas_running
  | Lane_addon_action.Confirmed -> Laas_confirmed
  | Lane_addon_action.Failed_before_effect -> Laas_failed_before_effect
  | Lane_addon_action.Outcome_unknown -> Laas_outcome_unknown

let action_state_name = function
  | Laas_queued -> "QUEUED"
  | Laas_running -> "RUNNING"
  | Laas_confirmed -> "CONFIRMED"
  | Laas_failed_before_effect -> "FAILED_BEFORE_EFFECT"
  | Laas_outcome_unknown -> "OUTCOME_UNKNOWN"

(* ------------------------------------------------------------------------- *)
(* View records & JSON helpers                                               *)
(* ------------------------------------------------------------------------- *)

type phase_view =
  { pv_kind : phase_kind
  ; pv_message : string option
  }

type application_view =
  { av_kind : application_kind
  ; av_instance_id : string option
  ; av_messages : string list
  }

type superseded_view =
  { sv_eligible : int
  ; sv_protected : int
  ; sv_diverging_bindings : int
  ; sv_diverging_groups : int
  }

type config_issue_view =
  { civ_source_path : string
  ; civ_declaration_id : string option
  ; civ_message : string
  }

type declaration_summary_view =
  { dsv_declaration_id : string
  ; dsv_source_path : string
  ; dsv_enabled : bool
  ; dsv_title : string option
  ; dsv_run_id : string option
  ; dsv_source_revision : string option
  ; dsv_desired_revision : string option
  ; dsv_applied_revision : string option
  ; dsv_instance_id : string option
  ; dsv_ui_category : category option
  ; dsv_application : application_view
  ; dsv_webhook_outputs : string list
  ; dsv_webhook_actions : string list
  ; dsv_package_json : string option
  ; dsv_visibility_json : string option
  ; dsv_binding_json : string option
  }

type configuration_view =
  { cv_directory : string
  ; cv_complete : bool
  ; cv_issues : config_issue_view list
  ; cv_declarations : declaration_summary_view list
  ; cv_superseded : superseded_view option
  }

type instance_view =
  { iv_instance_id : string
  ; iv_incarnation : string
  ; iv_addon_id : string
  ; iv_title : string
  ; iv_revision : string
  ; iv_run_id : string
  ; iv_runtime_presence : runtime_presence
  ; iv_phase : phase_view
  ; iv_observation_seq : int
  ; iv_rows_count : int
  ; iv_observation_pending : bool option
  ; iv_coalesced_wakes : int option
  ; iv_unchanged_source_refreshes : int option
  ; iv_action_schema_json : string option
  ; iv_binding_json : string option
  ; iv_package_json : string option
  ; iv_visibility_json : string option
  ; iv_configuration_json : string option
  ; iv_host_requests_json : string option
  ; iv_lifecycle_json : string option
  ; iv_raw_json : string
  }

type snapshot_view =
  { sn_configuration : configuration_view option
  ; sn_instances : instance_view list
  ; sn_rows : Lane_addon_types.row list
  ; sn_coverage : Lane_addon_types.coverage list
  }

type ask_row_view =
  { arv_declaration_id : string
  ; arv_title : string
  ; arv_ask_id : string
  ; arv_asked_at : float
  ; arv_context : string option
  ; arv_asked_for : Lane_addon_asks.asked_for option
  ; arv_questions : Keeper_ask.question list
  ; arv_resolution : Keeper_ask.resolution
  }

type ask_answered_view =
  { aav_answered_at : float
  ; aav_answers_json : string
  ; aav_responder_json : string
  }

type ask_withdrawn_view =
  { awv_withdrawn_at : float
  ; awv_reason : string
  }

type catalog_package_view =
  { cpv_manifest_path : string
  ; cpv_metadata : Lane_addon_catalog.metadata
  ; cpv_image : Lane_addon_catalog.image_state option
  }

type catalog_issue_view =
  { cish_path : string
  ; cish_message : string
  }

type preview_container_view =
  { pcv_image_name : string
  ; pcv_image : image_inspection
  }

type preview_ready_view =
  { prv_manifest_path : string
  ; prv_package : Lane_addon_types.package
  ; prv_image : image_inspection option
  }

type webhook_port_view =
  { wpv_port_id : string
  ; wpv_direction : webhook_direction
  ; wpv_port : string
  }

type declaration_doc_view =
  { ddv_file_name : string
  ; ddv_source_path : string
  ; ddv_source_text : string
  ; ddv_source_revision : string
  ; ddv_desired_revision : string option
  ; ddv_installation_id : string option
  ; ddv_enabled : bool option
  ; ddv_run_id : string option
  ; ddv_binding_json : string option
  ; ddv_webhook_ports : webhook_port_view list option
  ; ddv_valid : bool
  ; ddv_messages : string list
  }

type declaration_err_view =
  { dev_code : declaration_error_code
  ; dev_message : string
  ; dev_current : declaration_doc_view option
  }

type slice_view =
  { slv_complete : bool
  ; slv_rows : Lane_addon_types.row list
  ; slv_coverage : Lane_addon_types.coverage list
  }

type 'ctx bundle =
  { query_fields : ('ctx, unit) Schema.field list
  ; pool_fields : ('ctx, unit) Schema.field list
  ; ask_typ : ('ctx, ask_row_view option) Schema.typ
  }

type inspect_scope =
  | One_instance of string
  | Every_instance
  | Live_instances

type request =
  { config : Workspace.config
  ; inspect_all_cache :
      (Lane_addon_sources.access
      * inspect_scope
      * ((snapshot_view, string) result, Gql_field_error.t) result)
      option
      Atomic.t
  }

let create_request config = { config; inspect_all_cache = Atomic.make None }

type authorized =
  { request : request
  ; caller : Auth_gate.authenticated
  ; access : Lane_addon_sources.access
  }

let expect_assoc ~ctx = function
  | `Assoc fields -> Ok fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (ctx ^ ": expected JSON object")

let req_string fields key ~ctx =
  match List.assoc_opt key fields with
  | Some (`String s) -> Ok s
  | Some _ | None -> Error (ctx ^ ": missing string field " ^ key)

let opt_string fields key ~ctx =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ -> Error (ctx ^ ": expected string or null for " ^ key)

let req_bool fields key ~ctx =
  match List.assoc_opt key fields with
  | Some (`Bool b) -> Ok b
  | Some _ | None -> Error (ctx ^ ": missing bool field " ^ key)

let opt_bool fields key ~ctx =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Bool b) -> Ok (Some b)
  | Some _ -> Error (ctx ^ ": expected bool or null for " ^ key)

let req_int fields key ~ctx =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | Some _ | None -> Error (ctx ^ ": missing int field " ^ key)

let opt_int fields key ~ctx =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some _ -> Error (ctx ^ ": expected int or null for " ^ key)

let opt_string_list fields key ~ctx =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok []
  | Some (`List items) ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | `String s :: rest -> loop (s :: acc) rest
        | _ :: _ -> Error (ctx ^ ": expected string list for " ^ key)
      in
      loop [] items
  | Some _ -> Error (ctx ^ ": expected list for " ^ key)

let req_string_list fields key ~ctx =
  match List.assoc_opt key fields with
  | Some (`List items) ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | `String s :: rest -> loop (s :: acc) rest
        | _ :: _ -> Error (ctx ^ ": expected string list for " ^ key)
      in
      loop [] items
  | Some _ | None -> Error (ctx ^ ": missing string list field " ^ key)

let opt_json_string fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> None
  | Some json -> Some (Yojson.Safe.to_string json)

let decode_list ~ctx decode = function
  | `List items ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest ->
            let* v = decode item in
            loop (v :: acc) rest
      in
      loop [] items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Error (ctx ^ ": expected JSON array")

let decode_phase json =
  let* phase = Lane_addon_types.phase_of_json json in
  match phase with
  | Lane_addon_types.Attached -> Ok { pv_kind = Lapk_attached; pv_message = None }
  | Lane_addon_types.Observing -> Ok { pv_kind = Lapk_observing; pv_message = None }
  | Lane_addon_types.Failed msg ->
      Ok { pv_kind = Lapk_failed; pv_message = Some msg }
  | Lane_addon_types.Detaching -> Ok { pv_kind = Lapk_detaching; pv_message = None }
  | Lane_addon_types.Detached -> Ok { pv_kind = Lapk_detached; pv_message = None }

let decode_application json =
  let ctx = "application" in
  let* fields = expect_assoc ~ctx json in
  let* kind = req_string fields "kind" ~ctx in
  match kind with
  | "starting" ->
      Ok { av_kind = Laak_starting; av_instance_id = None; av_messages = [] }
  | "cleaning" ->
      Ok { av_kind = Laak_cleaning; av_instance_id = None; av_messages = [] }
  | "inactive" ->
      Ok { av_kind = Laak_inactive; av_instance_id = None; av_messages = [] }
  | "applied" ->
      let* instance_id = req_string fields "instance_id" ~ctx in
      Ok
        { av_kind = Laak_applied
        ; av_instance_id = Some instance_id
        ; av_messages = []
        }
  | "failed" ->
      let* messages = req_string_list fields "messages" ~ctx in
      Ok { av_kind = Laak_failed; av_instance_id = None; av_messages = messages }
  | "unknown" ->
      let* messages = req_string_list fields "messages" ~ctx in
      Ok
        { av_kind = Laak_unknown; av_instance_id = None; av_messages = messages }
  | other -> Error ("unknown application kind: " ^ other)

let decode_superseded json =
  let ctx = "superseded" in
  let* fields = expect_assoc ~ctx json in
  let* sv_eligible = req_int fields "eligible" ~ctx in
  let* sv_protected = req_int fields "protected" ~ctx in
  let* sv_diverging_bindings = req_int fields "diverging_bindings" ~ctx in
  let* sv_diverging_groups = req_int fields "diverging_groups" ~ctx in
  Ok
    { sv_eligible
    ; sv_protected
    ; sv_diverging_bindings
    ; sv_diverging_groups
    }

let decode_config_issue json =
  let ctx = "configuration.issue" in
  let* fields = expect_assoc ~ctx json in
  let* civ_source_path = req_string fields "source_path" ~ctx in
  let* civ_declaration_id = opt_string fields "id" ~ctx in
  let* civ_message = req_string fields "message" ~ctx in
  Ok { civ_source_path; civ_declaration_id; civ_message }

let decode_declaration_summary json =
  let ctx = "configuration.declaration" in
  let* fields = expect_assoc ~ctx json in
  let* dsv_declaration_id = req_string fields "id" ~ctx in
  let* dsv_source_path = req_string fields "source_path" ~ctx in
  let* dsv_enabled = req_bool fields "enabled" ~ctx in
  let* dsv_title = opt_string fields "title" ~ctx in
  let* dsv_run_id = opt_string fields "run_id" ~ctx in
  let* dsv_source_revision = opt_string fields "source_revision" ~ctx in
  let* dsv_desired_revision = opt_string fields "desired_revision" ~ctx in
  let* dsv_applied_revision = opt_string fields "applied_revision" ~ctx in
  let* dsv_instance_id = opt_string fields "instance_id" ~ctx in
  let* dsv_ui_category =
    match List.assoc_opt "ui_category" fields with
    | None | Some `Null -> Ok None
    | Some raw ->
        let* cat = Lane_addon_category.of_json raw in
        Ok (Some (category_of cat))
  in
  let* dsv_application =
    match List.assoc_opt "application" fields with
    | Some app_json -> decode_application app_json
    | None -> Error (ctx ^ ": missing application")
  in
  let* dsv_webhook_outputs = opt_string_list fields "webhook_outputs" ~ctx in
  let* dsv_webhook_actions = opt_string_list fields "webhook_actions" ~ctx in
  let dsv_package_json = opt_json_string fields "package" in
  let dsv_visibility_json = opt_json_string fields "visibility" in
  let dsv_binding_json = opt_json_string fields "binding" in
  Ok
    { dsv_declaration_id
    ; dsv_source_path
    ; dsv_enabled
    ; dsv_title
    ; dsv_run_id
    ; dsv_source_revision
    ; dsv_desired_revision
    ; dsv_applied_revision
    ; dsv_instance_id
    ; dsv_ui_category
    ; dsv_application
    ; dsv_webhook_outputs
    ; dsv_webhook_actions
    ; dsv_package_json
    ; dsv_visibility_json
    ; dsv_binding_json
    }

let decode_configuration = function
  | `Null -> Ok None
  | json ->
      let ctx = "configuration" in
      let* fields = expect_assoc ~ctx json in
      let* cv_directory = req_string fields "directory" ~ctx in
      let* cv_complete = req_bool fields "complete" ~ctx in
      let* cv_issues =
        match List.assoc_opt "issues" fields with
        | Some raw -> decode_list ~ctx:"configuration.issues" decode_config_issue raw
        | None -> Error (ctx ^ ": missing issues")
      in
      let* cv_declarations =
        match List.assoc_opt "declarations" fields with
        | Some raw ->
            decode_list ~ctx:"configuration.declarations"
              decode_declaration_summary raw
        | None -> Error (ctx ^ ": missing declarations")
      in
      let* cv_superseded =
        match List.assoc_opt "superseded" fields with
        | None | Some `Null -> Ok None
        | Some raw ->
            let* s = decode_superseded raw in
            Ok (Some s)
      in
      Ok
        (Some
           { cv_directory
           ; cv_complete
           ; cv_issues
           ; cv_declarations
           ; cv_superseded
           })

let decode_instance json =
  let ctx = "instance" in
  let* fields = expect_assoc ~ctx json in
  let* iv_instance_id = req_string fields "instance_id" ~ctx in
  let* iv_incarnation = req_string fields "incarnation" ~ctx in
  let* iv_addon_id = req_string fields "addon_id" ~ctx in
  let* iv_title = req_string fields "title" ~ctx in
  let* iv_revision = req_string fields "revision" ~ctx in
  let* iv_run_id = req_string fields "run_id" ~ctx in
  let* iv_runtime_presence =
    match List.assoc_opt "runtime_presence" fields with
    | Some (`String "live") -> Ok Larp_live
    | Some (`String "retained") -> Ok Larp_retained
    | Some _ | None -> Error (ctx ^ ": invalid runtime_presence")
  in
  let* iv_phase =
    match List.assoc_opt "phase" fields with
    | Some raw -> decode_phase raw
    | None -> Error (ctx ^ ": missing phase")
  in
  let* iv_observation_seq = req_int fields "observation_seq" ~ctx in
  let* iv_rows_count =
    match List.assoc_opt "rows_count" fields with
    | Some (`Int n) -> Ok n
    | None | Some `Null -> Ok 0
    | Some _ -> Error (ctx ^ ": expected int for rows_count")
  in
  let* iv_observation_pending = opt_bool fields "observation_pending" ~ctx in
  let* iv_coalesced_wakes = opt_int fields "coalesced_wakes" ~ctx in
  let* iv_unchanged_source_refreshes =
    opt_int fields "unchanged_source_refreshes" ~ctx
  in
  Ok
    { iv_instance_id
    ; iv_incarnation
    ; iv_addon_id
    ; iv_title
    ; iv_revision
    ; iv_run_id
    ; iv_runtime_presence
    ; iv_phase
    ; iv_observation_seq
    ; iv_rows_count
    ; iv_observation_pending
    ; iv_coalesced_wakes
    ; iv_unchanged_source_refreshes
    ; iv_action_schema_json = opt_json_string fields "action_schema"
    ; iv_binding_json = opt_json_string fields "binding"
    ; iv_package_json = opt_json_string fields "package"
    ; iv_visibility_json = opt_json_string fields "visibility"
    ; iv_configuration_json = opt_json_string fields "configuration"
    ; iv_host_requests_json = opt_json_string fields "host_requests"
    ; iv_lifecycle_json = opt_json_string fields "lifecycle"
    ; iv_raw_json = Yojson.Safe.to_string json
    }

let decode_output_fields ~ctx fields =
  let* rows_json =
    Option.to_result ~none:(ctx ^ ": missing rows") (List.assoc_opt "rows" fields)
  in
  let* coverage_json =
    Option.to_result ~none:(ctx ^ ": missing coverage")
      (List.assoc_opt "coverage" fields)
  in
  Lane_addon_types.output_of_json
    (`Assoc [ ("rows", rows_json); ("coverage", coverage_json) ])

let decode_inspect_snapshot json =
  let ctx = "laneAddons" in
  let* fields = expect_assoc ~ctx json in
  let* sn_configuration =
    match List.assoc_opt "configuration" fields with
    | None -> Ok None
    | Some raw -> decode_configuration raw
  in
  let* sn_instances =
    match List.assoc_opt "instances" fields with
    | Some raw -> decode_list ~ctx:"laneAddons.instances" decode_instance raw
    | None -> Error (ctx ^ ": missing instances")
  in
  let* output = decode_output_fields ~ctx fields in
  Ok
    { sn_configuration
    ; sn_instances
    ; sn_rows = output.rows
    ; sn_coverage = output.coverage
    }

let decode_slice json =
  let ctx = "laneAddonSlice" in
  let* fields = expect_assoc ~ctx json in
  let* slv_complete = req_bool fields "complete" ~ctx in
  let* output = decode_output_fields ~ctx fields in
  Ok { slv_complete; slv_rows = output.rows; slv_coverage = output.coverage }

let webhook_port_of_config (hook : Lane_webhook_config.t) : webhook_port_view =
  let wpv_direction, wpv_port =
    match hook.direction with
    | Lane_webhook_config.Inbound { output_id } -> (Lawd_inbound, output_id)
    | Lane_webhook_config.Outbound { action_id; destination = _ } ->
        (Lawd_outbound, action_id)
  in
  { wpv_port_id = hook.id; wpv_direction; wpv_port }

let declaration_doc_of_record (d : Lane_addon_declaration.document) :
    declaration_doc_view =
  { ddv_file_name = d.file_name
  ; ddv_source_path = d.source_path
  ; ddv_source_text = d.source_text
  ; ddv_source_revision = Agent_core_sha256.to_hex d.source_revision
  ; ddv_desired_revision = d.desired_revision
  ; ddv_installation_id = d.installation_id
  ; ddv_enabled = d.enabled
  ; ddv_run_id = d.run_id
  ; ddv_binding_json = Option.map Yojson.Safe.to_string d.binding
  ; ddv_webhook_ports =
      Option.map (List.map webhook_port_of_config) d.webhooks
  ; ddv_valid = d.messages = []
  ; ddv_messages = d.messages
  }

let decode_webhook_port json =
  let ctx = "declaration.webhook_port" in
  let* fields = expect_assoc ~ctx json in
  let* wpv_port_id = req_string fields "id" ~ctx in
  let* dir = req_string fields "direction" ~ctx in
  let* wpv_direction =
    match dir with
    | "inbound" -> Ok Lawd_inbound
    | "outbound" -> Ok Lawd_outbound
    | other -> Error (ctx ^ ": unknown direction " ^ other)
  in
  let* wpv_port = req_string fields "port" ~ctx in
  Ok { wpv_port_id; wpv_direction; wpv_port }

let decode_declaration_doc json =
  let ctx = "laneAddonDeclaration" in
  let* fields = expect_assoc ~ctx json in
  let* ddv_file_name = req_string fields "file_name" ~ctx in
  let* ddv_source_path = req_string fields "source_path" ~ctx in
  let* ddv_source_text = req_string fields "source_text" ~ctx in
  let* ddv_source_revision = req_string fields "source_revision" ~ctx in
  let* ddv_desired_revision = opt_string fields "desired_revision" ~ctx in
  let* ddv_installation_id = opt_string fields "installation_id" ~ctx in
  let* ddv_enabled = opt_bool fields "enabled" ~ctx in
  let* ddv_run_id = opt_string fields "run_id" ~ctx in
  let ddv_binding_json = opt_json_string fields "binding" in
  let* ddv_webhook_ports =
    match List.assoc_opt "webhook_ports" fields with
    | None | Some `Null -> Ok None
    | Some raw ->
        let* ports =
          decode_list ~ctx:"declaration.webhook_ports" decode_webhook_port raw
        in
        Ok (Some ports)
  in
  let* validation =
    match List.assoc_opt "validation" fields with
    | Some raw -> expect_assoc ~ctx:"declaration.validation" raw
    | None -> Error (ctx ^ ": missing validation")
  in
  let* ddv_valid = req_bool validation "valid" ~ctx:"declaration.validation" in
  let* ddv_messages =
    req_string_list validation "messages" ~ctx:"declaration.validation"
  in
  Ok
    { ddv_file_name
    ; ddv_source_path
    ; ddv_source_text
    ; ddv_source_revision
    ; ddv_desired_revision
    ; ddv_installation_id
    ; ddv_enabled
    ; ddv_run_id
    ; ddv_binding_json
    ; ddv_webhook_ports
    ; ddv_valid
    ; ddv_messages
    }

(* ------------------------------------------------------------------------- *)
(* GraphQL schema types                                                      *)
(* ------------------------------------------------------------------------- *)

let make_types () =
  let category_typ =
    Schema.enum "LaneAddonCategory"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (category_name v) ~value:v)
           all_of_category)
  in
  let runtime_presence_typ =
    Schema.enum "LaneAddonRuntimePresence"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (runtime_presence_name v) ~value:v)
           all_of_runtime_presence)
  in
  let phase_kind_typ =
    Schema.enum "LaneAddonPhaseKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (phase_kind_name v) ~value:v)
           all_of_phase_kind)
  in
  let row_kind_typ =
    Schema.enum "LaneAddonRowKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (row_kind_name v) ~value:v)
           all_of_row_kind)
  in
  let application_kind_typ =
    Schema.enum "LaneAddonApplicationKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (application_kind_name v) ~value:v)
           all_of_application_kind)
  in
  let ask_mode_typ =
    Schema.enum "LaneAddonAskMode"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (ask_mode_name v) ~value:v)
           all_of_ask_mode)
  in
  let webhook_direction_typ =
    Schema.enum "LaneAddonWebhookDirection"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (webhook_direction_name v) ~value:v)
           all_of_webhook_direction)
  in
  let declaration_error_code_typ =
    Schema.enum "LaneAddonDeclarationErrorCode"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (declaration_error_code_name v) ~value:v)
           all_of_declaration_error_code)
  in
  let action_state_typ =
    Schema.enum "LaneAddonActionState"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (action_state_name v) ~value:v)
           all_of_action_state)
  in
  let phase_typ =
    Schema.obj "LaneAddonPhase"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null phase_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : phase_view) -> p.pv_kind)
        ; Schema.field "message" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : phase_view) -> p.pv_message)
        ]
  in
  let clock_typ =
    Schema.obj "LaneAddonClock"
      ~fields:
        [ Schema.field "domain"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.clock) -> c.domain)
        ; Schema.field "value"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.clock) -> c.value)
        ]
  in
  let evidence_typ =
    Schema.obj "LaneAddonEvidence"
      ~fields:
        [ Schema.field "uri"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Lane_addon_types.evidence) -> e.uri)
        ; Schema.field "sha256" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (e : Lane_addon_types.evidence) -> e.sha256)
        ]
  in
  let row_typ =
    Schema.obj "LaneAddonRow"
      ~fields:
        [ Schema.field "rowId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.id)
        ; Schema.field "laneId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.lane_id)
        ; Schema.field "kind"
            ~typ:(Schema.non_null row_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> row_kind_of r.kind)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.title)
        ; Schema.field "observedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.observed_at)
        ; Schema.field "subjectId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.subject_id)
        ; Schema.field "clock" ~typ:clock_typ ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.clock)
        ; Schema.field "actor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.actor)
        ; Schema.field "fieldsJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) ->
              Yojson.Safe.to_string (`Assoc r.fields))
        ; Schema.field "evidence"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null evidence_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.evidence)
        ; Schema.field "relatedIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_types.row) -> r.related_ids)
        ]
  in
  let coverage_typ =
    Schema.obj "LaneAddonCoverage"
      ~fields:
        [ Schema.field "sourceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.coverage) -> c.source_id)
        ; Schema.field "incarnation"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.coverage) -> c.incarnation)
        ; Schema.field "cursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.coverage) -> c.cursor)
        ; Schema.field "complete"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.coverage) -> c.complete)
        ; Schema.field "detail" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_types.coverage) -> c.detail)
        ]
  in
  let superseded_typ =
    Schema.obj "LaneAddonSupersededCount"
      ~fields:
        [ Schema.field "eligible"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : superseded_view) -> s.sv_eligible)
        ; Schema.field "protected"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : superseded_view) -> s.sv_protected)
        ; Schema.field "divergingBindings"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : superseded_view) -> s.sv_diverging_bindings)
        ; Schema.field "divergingGroups"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : superseded_view) -> s.sv_diverging_groups)
        ]
  in
  let config_issue_typ =
    Schema.obj "LaneAddonConfigurationIssue"
      ~fields:
        [ Schema.field "sourcePath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : config_issue_view) -> i.civ_source_path)
        ; Schema.field "declarationId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : config_issue_view) -> i.civ_declaration_id)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : config_issue_view) -> i.civ_message)
        ]
  in
  let application_typ =
    Schema.obj "LaneAddonApplication"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null application_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (a : application_view) -> a.av_kind)
        ; Schema.field "instanceId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (a : application_view) -> a.av_instance_id)
        ; Schema.field "messages"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : application_view) -> a.av_messages)
        ]
  in
  let declaration_summary_typ =
    Schema.obj "LaneAddonDeclarationSummary"
      ~fields:
        [ Schema.field "declarationId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_declaration_id)
        ; Schema.field "sourcePath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_source_path)
        ; Schema.field "enabled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_enabled)
        ; Schema.field "title" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_title)
        ; Schema.field "runId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_run_id)
        ; Schema.field "sourceRevision" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_source_revision)
        ; Schema.field "desiredRevision" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_desired_revision)
        ; Schema.field "appliedRevision" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_applied_revision)
        ; Schema.field "instanceId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_instance_id)
        ; Schema.field "uiCategory" ~typ:category_typ ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_ui_category)
        ; Schema.field "application"
            ~typ:(Schema.non_null application_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_application)
        ; Schema.field "webhookOutputs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_webhook_outputs)
        ; Schema.field "webhookActions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_webhook_actions)
        ; Schema.field "packageJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_package_json)
        ; Schema.field "visibilityJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) ->
              d.dsv_visibility_json)
        ; Schema.field "bindingJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_summary_view) -> d.dsv_binding_json)
        ]
  in
  let configuration_typ =
    Schema.obj "LaneAddonConfiguration"
      ~fields:
        [ Schema.field "directory"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : configuration_view) -> c.cv_directory)
        ; Schema.field "complete"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : configuration_view) -> c.cv_complete)
        ; Schema.field "issues"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null config_issue_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : configuration_view) -> c.cv_issues)
        ; Schema.field "declarations"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null declaration_summary_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : configuration_view) -> c.cv_declarations)
        ; Schema.field "superseded" ~typ:superseded_typ ~args:Arg.[]
            ~resolve:(fun _ (c : configuration_view) -> c.cv_superseded)
        ]
  in
  let instance_typ =
    Schema.obj "LaneAddonInstance"
      ~fields:
        [ Schema.field "instanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_instance_id)
        ; Schema.field "incarnation"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_incarnation)
        ; Schema.field "addonId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_addon_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_title)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_revision)
        ; Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_run_id)
        ; Schema.field "runtimePresence"
            ~typ:(Schema.non_null runtime_presence_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_runtime_presence)
        ; Schema.field "phase"
            ~typ:(Schema.non_null phase_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_phase)
        ; Schema.field "observationSeq"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_observation_seq)
        ; Schema.field "rowsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_rows_count)
        ; Schema.field "observationPending" ~typ:Schema.bool ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_observation_pending)
        ; Schema.field "coalescedWakes" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_coalesced_wakes)
        ; Schema.field "unchangedSourceRefreshes" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) ->
              i.iv_unchanged_source_refreshes)
        ; Schema.field "actionSchemaJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_action_schema_json)
        ; Schema.field "bindingJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_binding_json)
        ; Schema.field "packageJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_package_json)
        ; Schema.field "visibilityJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_visibility_json)
        ; Schema.field "configurationJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_configuration_json)
        ; Schema.field "hostRequestsJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_host_requests_json)
        ; Schema.field "lifecycleJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_lifecycle_json)
        ; Schema.field "rawJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : instance_view) -> i.iv_raw_json)
        ]
  in
  let snapshot_typ =
    Schema.obj "LaneAddonsSnapshot"
      ~fields:
        [ Schema.field "configuration" ~typ:configuration_typ ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sn_configuration)
        ; Schema.field "instances"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null instance_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sn_instances)
        ; Schema.field "rows"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sn_rows)
        ; Schema.field "coverage"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null coverage_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sn_coverage)
        ]
  in
  let addons_unavailable_typ =
    Schema.obj "LaneAddonsUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let addons_result_typ = Schema.union "LaneAddonsResult" in
  let addons_as_snapshot = Schema.add_type addons_result_typ snapshot_typ in
  let addons_as_unavailable =
    Schema.add_type addons_result_typ addons_unavailable_typ
  in

  (* Installation questions *)
  let ask_free_text_typ =
    Schema.obj "LaneAddonAskFreeText"
      ~fields:
        [ Schema.field "allowed"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (ft : Keeper_ask.free_text) ->
              match ft with
              | Keeper_ask.Free_text_allowed _ -> true
              | Keeper_ask.Choices_only -> false)
        ; Schema.field "hint" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (ft : Keeper_ask.free_text) ->
              match ft with
              | Keeper_ask.Free_text_allowed { hint } -> hint
              | Keeper_ask.Choices_only -> None)
        ]
  in
  let ask_choice_typ =
    Schema.obj "LaneAddonAskChoice"
      ~fields:
        [ Schema.field "choiceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.choice_id)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.label)
        ; Schema.field "description" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.description)
        ]
  in
  let ask_question_typ =
    Schema.obj "LaneAddonAskQuestion"
      ~fields:
        [ Schema.field "questionId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.question_id)
        ; Schema.field "header"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.header)
        ; Schema.field "prompt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.prompt)
        ; Schema.field "mode"
            ~typ:(Schema.non_null ask_mode_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> ask_mode_of q.mode)
        ; Schema.field "freeText"
            ~typ:(Schema.non_null ask_free_text_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.free_text)
        ; Schema.field "choices"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null ask_choice_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.choices)
        ]
  in
  let ask_keeper_typ =
    Schema.obj "LaneAddonAskKeeper"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (k : Lane_addon_asks.asked_for) ->
              Keeper_id.Keeper_name.to_string k.keeper)
        ; Schema.field "called"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (k : Lane_addon_asks.asked_for) -> k.called)
        ; Schema.field "detail" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (k : Lane_addon_asks.asked_for) ->
              if k.called then None else Some Lane_addon_asks.not_called)
        ]
  in
  let ask_open_typ =
    Schema.obj "LaneAddonAskOpen"
      ~fields:
        [ Schema.field "open"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let ask_answered_typ =
    Schema.obj "LaneAddonAskAnswered"
      ~fields:
        [ Schema.field "answeredAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (a : ask_answered_view) -> a.aav_answered_at)
        ; Schema.field "answersJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : ask_answered_view) -> a.aav_answers_json)
        ; Schema.field "responderJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : ask_answered_view) -> a.aav_responder_json)
        ]
  in
  let ask_withdrawn_typ =
    Schema.obj "LaneAddonAskWithdrawn"
      ~fields:
        [ Schema.field "withdrawnAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (w : ask_withdrawn_view) -> w.awv_withdrawn_at)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : ask_withdrawn_view) -> w.awv_reason)
        ]
  in
  let ask_resolution_typ = Schema.union "LaneAddonAskResolution" in
  let ask_res_as_open = Schema.add_type ask_resolution_typ ask_open_typ in
  let ask_res_as_answered =
    Schema.add_type ask_resolution_typ ask_answered_typ
  in
  let ask_res_as_withdrawn =
    Schema.add_type ask_resolution_typ ask_withdrawn_typ
  in
  let ask_typ =
    Schema.obj "LaneAddonAsk"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              Graphql_node_ref.(
                encode
                  (Lane_addon
                     (Ask
                        { declaration_id = r.arv_declaration_id
                        ; ask_id = r.arv_ask_id
                        }))))
        ; Schema.field "declarationId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_declaration_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_title)
        ; Schema.field "askId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_ask_id)
        ; Schema.field "askedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_asked_at)
        ; Schema.field "context" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_context)
        ; Schema.field "keeper" ~typ:ask_keeper_typ ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_asked_for)
        ; Schema.field "questions"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null ask_question_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.arv_questions)
        ; Schema.field "resolution"
            ~typ:(Schema.non_null ask_resolution_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              match r.arv_resolution with
              | Keeper_ask.Open -> ask_res_as_open ()
              | Keeper_ask.Answered_by { answers; responder; answered_at } ->
                  ask_res_as_answered
                    { aav_answered_at = answered_at
                    ; aav_answers_json =
                        Yojson.Safe.to_string
                          (`List (List.map Keeper_ask.answer_to_json answers))
                    ; aav_responder_json =
                        Yojson.Safe.to_string
                          (Keeper_ask.responder_to_json responder)
                    }
              | Keeper_ask.Withdrawn_because { reason; withdrawn_at } ->
                  ask_res_as_withdrawn
                    { awv_withdrawn_at = withdrawn_at; awv_reason = reason })
        ]
  in
  let asks_list_typ =
    Schema.obj "LaneAddonAsksList"
      ~fields:
        [ Schema.field "asks"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null ask_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (rows : ask_row_view list) -> rows)
        ]
  in
  let asks_workspace_mismatch_typ =
    Schema.obj "LaneAddonAsksWorkspaceMismatch"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let asks_invalid_workspace_typ =
    Schema.obj "LaneAddonAsksInvalidWorkspace"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let asks_unavailable_typ =
    Schema.obj "LaneAddonAsksUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let asks_result_typ = Schema.union "LaneAddonAsksResult" in
  let asks_as_list = Schema.add_type asks_result_typ asks_list_typ in
  let asks_as_mismatch =
    Schema.add_type asks_result_typ asks_workspace_mismatch_typ
  in
  let asks_as_invalid =
    Schema.add_type asks_result_typ asks_invalid_workspace_typ
  in
  let asks_as_unavailable =
    Schema.add_type asks_result_typ asks_unavailable_typ
  in

  (* Package catalog *)
  let catalog_image_available_typ =
    Schema.obj "LaneAddonCatalogImageAvailable"
      ~fields:
        [ Schema.field "available"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let catalog_image_unverified_typ =
    Schema.obj "LaneAddonCatalogImageUnverified"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let catalog_image_typ = Schema.union "LaneAddonCatalogImage" in
  let catalog_image_as_available =
    Schema.add_type catalog_image_typ catalog_image_available_typ
  in
  let catalog_image_as_unverified =
    Schema.add_type catalog_image_typ catalog_image_unverified_typ
  in
  let catalog_package_typ =
    Schema.obj "LaneAddonCatalogPackage"
      ~fields:
        [ Schema.field "manifestPath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) -> p.cpv_manifest_path)
        ; Schema.field "packageId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) -> p.cpv_metadata.id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) -> p.cpv_metadata.title)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) ->
              p.cpv_metadata.revision)
        ; Schema.field "description" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) ->
              p.cpv_metadata.description)
        ; Schema.field "uiCategory" ~typ:category_typ ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) ->
              Option.map category_of p.cpv_metadata.ui_category)
        ; Schema.field "image" ~typ:catalog_image_typ ~args:Arg.[]
            ~resolve:(fun _ (p : catalog_package_view) ->
              match p.cpv_image with
              | None -> None
              | Some Lane_addon_catalog.Image_available ->
                  Some (catalog_image_as_available ())
              | Some (Lane_addon_catalog.Image_unverified detail) ->
                  Some (catalog_image_as_unverified detail))
        ]
  in
  let catalog_issue_typ =
    Schema.obj "LaneAddonCatalogIssue"
      ~fields:
        [ Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : catalog_issue_view) -> i.cish_path)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : catalog_issue_view) -> i.cish_message)
        ]
  in
  let catalog_entry_typ = Schema.union "LaneAddonCatalogEntry" in
  let catalog_entry_as_package =
    Schema.add_type catalog_entry_typ catalog_package_typ
  in
  let catalog_entry_as_issue =
    Schema.add_type catalog_entry_typ catalog_issue_typ
  in
  let package_catalog_typ =
    Schema.obj "LaneAddonPackageCatalog"
      ~fields:
        [ Schema.field "root"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_catalog.t) -> c.root)
        ; Schema.field "entries"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null catalog_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Lane_addon_catalog.t) ->
              List.map
                (function
                  | Lane_addon_catalog.Package { manifest_path; metadata; image }
                    ->
                      catalog_entry_as_package
                        { cpv_manifest_path = manifest_path
                        ; cpv_metadata = metadata
                        ; cpv_image = image
                        }
                  | Lane_addon_catalog.Issue { path; message } ->
                      catalog_entry_as_issue
                        { cish_path = path; cish_message = message })
                c.entries)
        ]
  in
  let package_catalog_unavailable_typ =
    Schema.obj "LaneAddonPackageCatalogUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let package_catalog_result_typ =
    Schema.union "LaneAddonPackageCatalogResult"
  in
  let catalog_as_ready =
    Schema.add_type package_catalog_result_typ package_catalog_typ
  in
  let catalog_as_unavailable =
    Schema.add_type package_catalog_result_typ package_catalog_unavailable_typ
  in

  (* Package preview *)
  let preview_image_available_typ =
    Schema.obj "LaneAddonPreviewImageAvailable"
      ~fields:
        [ Schema.field "digest"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (digest : string) -> digest)
        ]
  in
  let preview_image_unverified_typ =
    Schema.obj "LaneAddonPreviewImageUnverified"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let preview_image_typ = Schema.union "LaneAddonPreviewImage" in
  let preview_image_as_available =
    Schema.add_type preview_image_typ preview_image_available_typ
  in
  let preview_image_as_unverified =
    Schema.add_type preview_image_typ preview_image_unverified_typ
  in
  let execution_host_process_typ =
    Schema.obj "LaneAddonExecutionHostProcess"
      ~fields:
        [ Schema.field "maxReplyBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (max_reply_bytes : int) -> max_reply_bytes)
        ]
  in
  let execution_container_typ =
    Schema.obj "LaneAddonExecutionContainer"
      ~fields:
        [ Schema.field "imageName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : preview_container_view) -> c.pcv_image_name)
        ; Schema.field "image"
            ~typ:(Schema.non_null preview_image_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : preview_container_view) ->
              match c.pcv_image with
              | Image_available { digest } -> preview_image_as_available digest
              | Image_unverified { detail; timed_out = _ } ->
                  preview_image_as_unverified detail)
        ]
  in
  let package_execution_typ = Schema.union "LaneAddonPackageExecution" in
  let execution_as_host =
    Schema.add_type package_execution_typ execution_host_process_typ
  in
  let execution_as_container =
    Schema.add_type package_execution_typ execution_container_typ
  in
  let package_preview_ready_typ =
    Schema.obj "LaneAddonPackagePreviewReady"
      ~fields:
        [ Schema.field "manifestPath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) -> p.prv_manifest_path)
        ; Schema.field "packageId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) -> p.prv_package.id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) -> p.prv_package.title)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) -> p.prv_package.revision)
        ; Schema.field "description" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) ->
              p.prv_package.presentation.description)
        ; Schema.field "uiCategory" ~typ:category_typ ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) ->
              Option.map category_of p.prv_package.ui_category)
        ; Schema.field "bindingSchemaJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) ->
              Option.map Yojson.Safe.to_string p.prv_package.binding_schema)
        ; Schema.field "packageJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) ->
              Yojson.Safe.to_string
                (Lane_addon_types.package_to_json p.prv_package))
        ; Schema.field "execution"
            ~typ:(Schema.non_null package_execution_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preview_ready_view) ->
              match p.prv_package.execution with
              | Lane_addon_types.Host_process { max_reply_bytes; command_lookup = _ } ->
                  execution_as_host max_reply_bytes
              | Lane_addon_types.Container container ->
                  let pcv_image =
                    match p.prv_image with
                    | Some img -> img
                    | None ->
                        Image_unverified
                          { detail = default_image_unavailable_msg
                          ; timed_out = false
                          }
                  in
                  execution_as_container
                    { pcv_image_name = container.image; pcv_image })
        ]
  in
  let package_preview_unavailable_typ =
    Schema.obj "LaneAddonPackagePreviewUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let package_preview_result_typ =
    Schema.union "LaneAddonPackagePreviewResult"
  in
  let preview_as_ready =
    Schema.add_type package_preview_result_typ package_preview_ready_typ
  in
  let preview_as_unavailable =
    Schema.add_type package_preview_result_typ package_preview_unavailable_typ
  in

  (* Declaration document *)
  let declaration_webhook_port_typ =
    Schema.obj "LaneAddonDeclarationWebhookPort"
      ~fields:
        [ Schema.field "portId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : webhook_port_view) -> p.wpv_port_id)
        ; Schema.field "direction"
            ~typ:(Schema.non_null webhook_direction_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : webhook_port_view) -> p.wpv_direction)
        ; Schema.field "port"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : webhook_port_view) -> p.wpv_port)
        ]
  in
  let declaration_doc_typ =
    Schema.obj "LaneAddonDeclarationDocument"
      ~fields:
        [ Schema.field "fileName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_file_name)
        ; Schema.field "sourcePath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_source_path)
        ; Schema.field "sourceText"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_source_text)
        ; Schema.field "sourceRevision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_source_revision)
        ; Schema.field "desiredRevision" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_desired_revision)
        ; Schema.field "installationId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_installation_id)
        ; Schema.field "enabled" ~typ:Schema.bool ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_enabled)
        ; Schema.field "runId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_run_id)
        ; Schema.field "bindingJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_binding_json)
        ; Schema.field "webhookPorts"
            ~typ:(Schema.list (Schema.non_null declaration_webhook_port_typ))
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_webhook_ports)
        ; Schema.field "valid"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_valid)
        ; Schema.field "messages"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : declaration_doc_view) -> d.ddv_messages)
        ]
  in
  let declaration_error_typ =
    Schema.obj "LaneAddonDeclarationError"
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null declaration_error_code_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : declaration_err_view) -> e.dev_code)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : declaration_err_view) -> e.dev_message)
        ; Schema.field "current" ~typ:declaration_doc_typ ~args:Arg.[]
            ~resolve:(fun _ (e : declaration_err_view) -> e.dev_current)
        ]
  in
  let declaration_result_typ = Schema.union "LaneAddonDeclarationResult" in
  let declaration_as_doc =
    Schema.add_type declaration_result_typ declaration_doc_typ
  in
  let declaration_as_error =
    Schema.add_type declaration_result_typ declaration_error_typ
  in

  (* Slice *)
  let slice_typ =
    Schema.obj "LaneAddonSlice"
      ~fields:
        [ Schema.field "complete"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : slice_view) -> s.slv_complete)
        ; Schema.field "rows"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : slice_view) -> s.slv_rows)
        ; Schema.field "coverage"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null coverage_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : slice_view) -> s.slv_coverage)
        ]
  in
  let slice_unavailable_typ =
    Schema.obj "LaneAddonSliceUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let slice_result_typ = Schema.union "LaneAddonSliceResult" in
  let slice_as_ok = Schema.add_type slice_result_typ slice_typ in
  let slice_as_unavailable =
    Schema.add_type slice_result_typ slice_unavailable_typ
  in

  (* Action status *)
  let action_receipt_typ =
    Schema.obj "LaneAddonActionReceipt"
      ~fields:
        [ Schema.field "instanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) -> r.instance_id)
        ; Schema.field "incarnation"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) -> r.incarnation)
        ; Schema.field "requestId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) -> r.request_id)
        ; Schema.field "requester"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) -> r.requester)
        ; Schema.field "inputSha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) -> r.input_sha256)
        ; Schema.field "state"
            ~typ:(Schema.non_null action_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) ->
              action_state_of r.state)
        ; Schema.field "actionJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) ->
              Yojson.Safe.to_string r.action)
        ; Schema.field "resultJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) ->
              Option.map Yojson.Safe.to_string r.result)
        ; Schema.field "detail" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) -> r.detail)
        ; Schema.field "executorJson" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : Lane_addon_action.receipt) ->
              Option.map
                (fun res ->
                  Yojson.Safe.to_string
                    (Lane_addon_lifecycle.resource_to_json res))
                r.executor)
        ]
  in
  let action_status_unavailable_typ =
    Schema.obj "LaneAddonActionStatusUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let action_status_result_typ = Schema.union "LaneAddonActionStatusResult" in
  let action_as_receipt =
    Schema.add_type action_status_result_typ action_receipt_typ
  in
  let action_as_unavailable =
    Schema.add_type action_status_result_typ action_status_unavailable_typ
  in

  ( addons_result_typ
  , addons_as_snapshot
  , addons_as_unavailable
  , ask_typ
  , asks_result_typ
  , asks_as_list
  , asks_as_mismatch
  , asks_as_invalid
  , asks_as_unavailable
  , package_catalog_result_typ
  , catalog_as_ready
  , catalog_as_unavailable
  , package_preview_result_typ
  , preview_as_ready
  , preview_as_unavailable
  , declaration_result_typ
  , declaration_as_doc
  , declaration_as_error
  , slice_result_typ
  , slice_as_ok
  , slice_as_unavailable
  , action_status_result_typ
  , action_as_receipt
  , action_as_unavailable )

(* ------------------------------------------------------------------------- *)
(* Execution helpers                                                         *)
(* ------------------------------------------------------------------------- *)

let caller_actor (auth : authorized) =
  Auth_gate.actor_of_principal auth.caller.Auth_gate.principal

let run_inspect (auth : authorized) ~scope =
  let run () =
    let operation, args =
      match scope with
      | Every_instance -> (Lane_addon_operation.Inspect, `Assoc [])
      | Live_instances -> (Lane_addon_operation.Inspect_live, `Assoc [])
      | One_instance id ->
          (Lane_addon_operation.Inspect, `Assoc [ ("instance_id", `String id) ])
    in
    let caller = caller_actor auth in
    match
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Lane_addon_runtime.dispatch ~caller ~access:auth.access
            ~keeper_caller:(Keeper_access.Caller auth.caller)
            ~config:auth.request.config ~operation args
          |> Result.map decode_inspect_snapshot)
    with
    | Error (Lane_addon_operation.Policy_rejected msg) ->
        Error (Gql_field_error.Forbidden msg)
    | Error (Lane_addon_operation.Request_rejected msg) ->
        Ok (Error msg)
    | Error (Lane_addon_operation.Runtime_failed msg)
    | Error (Lane_addon_operation.Authorization_unread msg) ->
        Ok (Error msg)
    | Ok (Ok snap) -> Ok (Ok snap)
    | Ok (Error msg) -> Error (Gql_field_error.Failed msg)
  in
  match scope with
  | One_instance _ -> run ()
  | Every_instance | Live_instances -> (
      match Atomic.get auth.request.inspect_all_cache with
      | Some (cached_access, cached_scope, cached)
        when cached_access = auth.access && cached_scope = scope ->
          cached
      | Some _ | None ->
          let response = run () in
          Atomic.set auth.request.inspect_all_cache
            (Some (auth.access, scope, response));
          response)

let validate_workspace_precondition ~config ~expected_base_path
    ~expected_masc_root =
  match (expected_base_path, expected_masc_root) with
  | None, None -> Ok ()
  | Some base, Some root -> (
      let precondition =
        `Assoc
          [ ( "expected_workspace"
            , `Assoc
                [ ("base_path", `String base); ("masc_root", `String root) ] )
          ]
      in
      match Workspace.validate_expected_workspace ~config precondition with
      | Ok _ -> Ok ()
      | Error Workspace.Invalid_workspace_precondition ->
          Error (`Invalid "invalid expected_workspace precondition")
      | Error Workspace.Workspace_precondition_failed ->
          Error (`Mismatch "workspace precondition failed"))
  | Some _, None | None, Some _ ->
      Error (`Invalid "expectedBasePath and expectedMascRoot go together")

let run_package_catalog ~config ~check_images =
  let base_path = config.Workspace.base_path in
  let load ~path =
    Lane_addon_manifest.load ~path
    |> Result.map_error Lane_addon_manifest.error_to_string
  in
  let discover () =
    Lane_addon_catalog.discover ~base_path
      ~root:(Config_dir_resolver.packages_dir ~base_path)
      ~load_package:(fun ~path ->
        load ~path
        |> Result.map Lane_addon_catalog.metadata_of_package)
  in
  if not check_images then
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ discover
  else
    let* catalog, manifests =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let* catalog = discover () in
          let manifests =
            List.filter_map
              (function
                | Lane_addon_catalog.Package { manifest_path; _ } ->
                    Some (manifest_path, load ~path:manifest_path)
                | Lane_addon_catalog.Issue _ -> None)
              catalog.Lane_addon_catalog.entries
          in
          Ok (catalog, manifests))
    in
    let silent = ref None in
    let ask (_manifest_path, loaded) =
      match loaded with
      | Error detail -> Some (Lane_addon_catalog.Image_unverified detail)
      | Ok (package : Lane_addon_types.package) -> (
          match package.execution with
          | Lane_addon_types.Host_process _ -> None
          | Lane_addon_types.Container _ -> (
              match !silent with
              | Some (id, detail) ->
                  Some
                    (Lane_addon_catalog.Image_unverified
                       (Printf.sprintf
                          "not asked: the engine did not answer for %s (%s)" id
                          detail))
              | None -> (
                  match inspect_package_image package with
                  | Image_available _ -> Some Lane_addon_catalog.Image_available
                  | Image_unverified { detail; timed_out } ->
                      if timed_out then silent := Some (package.id, detail);
                      Some (Lane_addon_catalog.Image_unverified detail))))
    in
    let answers = List.map ask manifests in
    Ok (Lane_addon_catalog.record_images answers catalog)

let run_package_preview ~config ~manifest_path =
  match String_util.trim_nonempty manifest_path with
  | None -> Error "package preview requires a non-blank manifestPath"
  | Some path ->
      let resolve_and_load () =
        let resolved =
          match
            Lane_addon_manifest.resolve_in_workspace
              ~workspace:config.Workspace.workspace_path path
          with
          | Some _ as ok_path -> ok_path
          | None when Filename.is_relative path -> None
          | None ->
              let base_path = config.Workspace.base_path in
              let packages_root = Config_dir_resolver.packages_dir ~base_path in
              let installed =
                Lane_addon_manifest.resolve_in_workspace ~workspace:base_path
                  packages_root
              in
              Option.bind installed (fun workspace ->
                  Lane_addon_manifest.resolve_in_workspace ~workspace path)
        in
        let* resolved_path =
          Option.to_result ~none:Lane_addon_manifest.outside_workspace resolved
        in
        let* package =
          Lane_addon_manifest.load ~path:resolved_path
          |> Result.map_error Lane_addon_manifest.error_to_string
        in
        Ok (resolved_path, package)
      in
      let* resolved_path, package =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ resolve_and_load
      in
      let prv_image =
        match package.Lane_addon_types.execution with
        | Lane_addon_types.Host_process _ -> None
        | Lane_addon_types.Container _ -> Some (inspect_package_image package)
      in
      Ok
        { prv_manifest_path = resolved_path
        ; prv_package = package
        ; prv_image
        }

(* ------------------------------------------------------------------------- *)
(* Field constructor                                                         *)
(* ------------------------------------------------------------------------- *)

(* [laneAddonAsks] and the [LaneAddonAsk] Node read the same questions, so a
   damaged log fails both. *)
let read_installation_questions (auth : authorized) =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Lane_addon_host_cycle.installation_questions ~config:auth.request.config
        ~reader:{ Lane_addon_visibility.access = auth.access; keeper_caller = Keeper_access.Caller auth.caller })

let ask_row_view ~declaration_id ask_id
    ((ask : Lane_addon_asks.ask), resolution) =
  { arv_declaration_id = declaration_id
  ; arv_title = ask.title
  ; arv_ask_id = ask_id
  ; arv_asked_at = ask.asked_at
  ; arv_context = ask.context
  ; arv_asked_for = ask.asked_for
  ; arv_questions = ask.questions
  ; arv_resolution = resolution
  }

let load_ask auth
    ({ declaration_id; ask_id } : Graphql_node_ref.lane_addon_ask) =
  match read_installation_questions auth with
  | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)
  | Ok grouped -> (
      match
        Option.bind
          (List.find_opt (fun (g : Lane_addon_host_cycle.question_group) -> String.equal g.declaration_id declaration_id) grouped)
          (fun g -> List.assoc_opt ask_id g.Lane_addon_host_cycle.rows)
      with
      | None -> Graphql_node_ref.Hidden
      | Some row ->
          Graphql_node_ref.Found (ask_row_view ~declaration_id ask_id row))

let make_bundle ~receipt_readers ~authorize () =
  let receipt_typ = Schema.obj "LaneAddonWebhookReceipt" ~fields:
    [ Schema.field "observedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
        ~resolve:(fun _ (row : External_activity.webhook_receipt) -> row.observed_at)
    ; Schema.field "direction" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ (row : External_activity.webhook_receipt) -> row.direction)
    ; Schema.field "status" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ (row : External_activity.webhook_receipt) -> row.status)
    ; Schema.field "httpStatus" ~typ:Schema.int ~args:Arg.[]
        ~resolve:(fun _ (row : External_activity.webhook_receipt) -> row.http_status)
    ] in
  let ( addons_result_typ
      , addons_as_snapshot
      , addons_as_unavailable
      , ask_typ
      , asks_result_typ
      , asks_as_list
      , asks_as_mismatch
      , asks_as_invalid
      , asks_as_unavailable
      , package_catalog_result_typ
      , catalog_as_ready
      , catalog_as_unavailable
      , package_preview_result_typ
      , preview_as_ready
      , preview_as_unavailable
      , declaration_result_typ
      , declaration_as_doc
      , declaration_as_error
      , slice_result_typ
      , slice_as_ok
      , slice_as_unavailable
      , action_status_result_typ
      , action_as_receipt
      , action_as_unavailable ) =
    make_types ()
  in
  let lane_addons_field =
    Schema.io_field "laneAddons"
      ~typ:(Schema.non_null addons_result_typ)
      ~args:
        Arg.
          [ Arg.arg "instanceId" ~typ:Arg.string
          ; Arg.arg "includeRetained" ~typ:Arg.bool
          ]
      ~resolve:(fun info () instance_id include_retained ->
        match authorize info.ctx ~parent:"Query" ~field:"laneAddons" with
        | Error err -> Error err
        | Ok auth -> (
            match instance_id with
            | Some raw when String_util.trim_nonempty raw = None ->
                Ok (addons_as_unavailable "instanceId must not be blank")
            | Some _ | None -> (
                let scope =
                  match (instance_id, include_retained) with
                  | Some id, (Some _ | None) -> One_instance id
                  | None, Some false -> Live_instances
                  | None, (Some true | None) -> Every_instance
                in
                match run_inspect auth ~scope with
                | Error err -> Error err
                | Ok (Error msg) -> Ok (addons_as_unavailable msg)
                | Ok (Ok snap) ->
                    Ok (addons_as_snapshot snap))))
  in
  let query_fields =
  [ Schema.io_field "laneAddonWebhookReceipts"
      ~typ:(Schema.list (Schema.non_null receipt_typ))
      ~args:Arg.[ arg "installationId" ~typ:(non_null string);
                  arg "runId" ~typ:(non_null string) ]
      ~resolve:(fun info () installation_id run_id ->
        let open Result.Syntax in
        let* auth = authorize info.ctx ~parent:"Query" ~field:"laneAddonWebhookReceipts" in
        let denied () = Error (Gql_field_error.Forbidden "Webhook receipt scope unavailable") in
        let* snapshot = run_inspect auth ~scope:Every_instance in
        match snapshot with
        | Error _ -> Error (Gql_field_error.Failed "Webhook receipt scope unavailable")
        | Ok {sn_configuration = Some configuration; _} when configuration.cv_complete ->
            (match List.filter (fun d -> d.dsv_declaration_id = installation_id)
                     configuration.cv_declarations with
             | [d] when d.dsv_run_id = Some run_id
                     && (d.dsv_webhook_outputs <> [] || d.dsv_webhook_actions <> []) ->
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   let* readers = receipt_readers info.ctx in
                   if readers = [] then denied ()
                   else
                     let base_path = auth.request.config.Workspace.base_path in
                     let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
                     let current = Lane_addon_config.load ~workspace:base_path
                       ~packages:(Config_dir_resolver.packages_dir ~base_path)
                       ~directory:(Lane_addon_config.directory ~config_root:resolved.config_root.path) in
                     if not current.complete then
                       Error (Gql_field_error.Failed "Webhook receipt scope unavailable")
                     else
                       match List.filter (fun (decl : Lane_addon_config.declaration) ->
                         decl.id = installation_id) current.declarations with
                       | [decl] when decl.run_id = run_id
                                  && d.dsv_source_revision
                                     = Some (Agent_core_sha256.to_hex decl.source_revision)
                                  && d.dsv_desired_revision = Some decl.revision ->
                           (match External_activity.webhook_receipts
                             ~base_path ~installation_id ~run_id ~readers with
                            | Ok rows -> Ok (Some rows)
                            | Error _ -> Error (Gql_field_error.Failed "Webhook receipts unavailable"))
                       | _ -> denied ())
             | _ -> denied ())
        | Ok _ -> Error (Gql_field_error.Failed "Webhook receipt scope unavailable"))
  ; lane_addons_field
  ; Schema.io_field "laneAddonAsks"
      ~typ:(Schema.non_null asks_result_typ)
      ~args:
        Arg.
          [ Arg.arg "expectedBasePath" ~typ:Arg.string
          ; Arg.arg "expectedMascRoot" ~typ:Arg.string
          ; Arg.arg "includeResolved" ~typ:Arg.bool
          ]
      ~resolve:(fun info () expected_base_path expected_masc_root
          include_resolved ->
        match authorize info.ctx ~parent:"Query" ~field:"laneAddonAsks" with
        | Error err -> Error err
        | Ok auth -> (
            let config = auth.request.config in
            match
              validate_workspace_precondition ~config ~expected_base_path
                ~expected_masc_root
            with
            | Error (`Invalid detail) -> Ok (asks_as_invalid detail)
            | Error (`Mismatch detail) -> Ok (asks_as_mismatch detail)
            | Ok () -> (
                let include_resolved = Option.value ~default:false include_resolved in
                match read_installation_questions auth with
                | Error detail -> Ok (asks_as_unavailable detail)
                | Ok grouped ->
                    let asks =
                      List.concat_map
                        (fun {Lane_addon_host_cycle.declaration_id; rows; study = _} ->
                          rows
                          |> List.filter (fun (_, (_, resolution)) ->
                                 include_resolved
                                 || Keeper_ask_operator_projection.ask_row_is_open
                                      resolution)
                          |> List.map (fun (ask_id, row) ->
                                 ask_row_view ~declaration_id ask_id row))
                        grouped
                    in
                    Ok (asks_as_list asks))))
  ; Schema.io_field "laneAddonPackageCatalog"
      ~typ:(Schema.non_null package_catalog_result_typ)
      ~args:Arg.[ Arg.arg "checkImages" ~typ:Arg.bool ]
      ~resolve:(fun info () check_images ->
        match
          authorize info.ctx ~parent:"Query" ~field:"laneAddonPackageCatalog"
        with
        | Error err -> Error err
        | Ok auth -> (
            let check_images = Option.value ~default:false check_images in
            match
              run_package_catalog ~config:auth.request.config ~check_images
            with
            | Ok catalog -> Ok (catalog_as_ready catalog)
            | Error detail -> Ok (catalog_as_unavailable detail)))
  ; Schema.io_field "laneAddonPackagePreview"
      ~typ:(Schema.non_null package_preview_result_typ)
      ~args:Arg.[ Arg.arg "manifestPath" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () manifest_path ->
        match
          authorize info.ctx ~parent:"Query" ~field:"laneAddonPackagePreview"
        with
        | Error err -> Error err
        | Ok auth -> (
            match
              run_package_preview ~config:auth.request.config ~manifest_path
            with
            | Ok ready -> Ok (preview_as_ready ready)
            | Error detail -> Ok (preview_as_unavailable detail)))
  ; Schema.io_field "laneAddonDeclaration"
      ~typ:(Schema.non_null declaration_result_typ)
      ~args:Arg.[ Arg.arg "sourcePath" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () source_path ->
        match
          authorize info.ctx ~parent:"Query" ~field:"laneAddonDeclaration"
        with
        | Error err -> Error err
        | Ok auth -> (
            let args = `Assoc [ ("source_path", `String source_path) ] in
            match
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Lane_addon_declaration_files.read_declaration ~access:auth.access
                    ~config:auth.request.config args)
            with
            | Error (err : Lane_addon_declaration.error) ->
                Ok
                  (declaration_as_error
                     { dev_code = declaration_error_code_of err.code
                     ; dev_message = err.message
                     ; dev_current =
                         Option.map declaration_doc_of_record err.current
                     })
            | Ok json -> (
                match decode_declaration_doc json with
                | Ok doc -> Ok (declaration_as_doc doc)
                | Error detail -> Error (Gql_field_error.Failed detail))))
  ; Schema.io_field "laneAddonSlice"
      ~typ:(Schema.non_null slice_result_typ)
      ~args:
        Arg.
          [ Arg.arg "laneId" ~typ:Arg.string
          ; Arg.arg "runId" ~typ:Arg.string
          ; Arg.arg "since" ~typ:Arg.float
          ; Arg.arg "until" ~typ:Arg.float
          ]
      ~resolve:(fun info () lane_id run_id since until ->
        match authorize info.ctx ~parent:"Query" ~field:"laneAddonSlice" with
        | Error err -> Error err
        | Ok auth -> (
            let validate_opt_text name = function
              | None -> Ok []
              | Some raw -> (
                  match String_util.trim_nonempty raw with
                  | None -> Error (name ^ " must not be blank")
                  | Some _ -> Ok [ (name, `String raw) ])
            in
            let validate_opt_time name = function
              | None -> Ok []
              | Some v when Float.is_finite v -> Ok [ (name, `Float v) ]
              | Some _ -> Error (name ^ " must be finite Unix seconds")
            in
            let args_res =
              let* r = validate_opt_text "run_id" run_id in
              let* l = validate_opt_text "lane_id" lane_id in
              let* s = validate_opt_time "since" since in
              let* u = validate_opt_time "until" until in
              match (since, until) with
              | Some a, Some b when a > b -> Error "since must be <= until"
              | (Some _ | None), (Some _ | None) -> Ok (`Assoc (r @ l @ s @ u))
            in
            match args_res with
            | Error msg -> Ok (slice_as_unavailable msg)
            | Ok args -> (
                let caller = caller_actor auth in
                match
                  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                    (fun () ->
                      Lane_addon_runtime.dispatch ~caller ~access:auth.access
                        ~keeper_caller:(Keeper_access.Caller auth.caller)
                        ~config:auth.request.config
                        ~operation:Lane_addon_operation.Slice args)
                with
                | Error (Lane_addon_operation.Policy_rejected msg) ->
                    Error (Gql_field_error.Forbidden msg)
                | Error (Lane_addon_operation.Request_rejected msg) ->
                    Ok (slice_as_unavailable msg)
                | Error (Lane_addon_operation.Runtime_failed msg)
                | Error (Lane_addon_operation.Authorization_unread msg) ->
                    Ok (slice_as_unavailable msg)
                | Ok json -> (
                    match decode_slice json with
                    | Ok slice -> Ok (slice_as_ok slice)
                    | Error msg -> Error (Gql_field_error.Failed msg)))))
  ; Schema.io_field "laneAddonActionStatus"
      ~typ:(Schema.non_null action_status_result_typ)
      ~args:
        Arg.
          [ Arg.arg "instanceId" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "requestId" ~typ:(Arg.non_null Arg.string)
          ]
      ~resolve:(fun info () instance_id request_id ->
        match
          authorize info.ctx ~parent:"Query" ~field:"laneAddonActionStatus"
        with
        | Error err -> Error err
        | Ok auth -> (
            match (String_util.trim_nonempty instance_id, String_util.trim_nonempty request_id) with
            | None, _ | _, None ->
                Ok
                  (action_as_unavailable
                     "action status requires non-blank instanceId and requestId")
            | Some _, Some _ -> (
                let caller = caller_actor auth in
                let keeper_caller = Keeper_access.Caller auth.caller in
                let args =
                  `Assoc
                    [ ("instance_id", `String instance_id)
                    ; ("request_id", `String request_id)
                    ]
                in
                match
                  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                    (fun () ->
                      Lane_addon_runtime.dispatch ~caller ~access:auth.access
                        ~keeper_caller ~config:auth.request.config
                        ~operation:Lane_addon_operation.Action_status args)
                with
                | Error (Lane_addon_operation.Policy_rejected msg) ->
                    Error (Gql_field_error.Forbidden msg)
                | Error (Lane_addon_operation.Request_rejected msg) ->
                    Ok (action_as_unavailable msg)
                | Error (Lane_addon_operation.Runtime_failed msg)
                | Error (Lane_addon_operation.Authorization_unread msg) ->
                    Ok (action_as_unavailable msg)
                | Ok json -> (
                    match Lane_addon_action.of_json json with
                    | Ok receipt -> Ok (action_as_receipt receipt)
                    | Error msg -> Error (Gql_field_error.Failed msg)))))
  ]
  in
  { query_fields; pool_fields = [ lane_addons_field ]; ask_typ }

module For_testing = struct
  let with_image_inspector inspector f =
    let prev = Atomic.exchange image_inspector_ref inspector in
    Fun.protect ~finally:(fun () -> Atomic.set image_inspector_ref prev) f
end
