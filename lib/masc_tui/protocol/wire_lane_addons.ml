open Json_decode_fields
open Wire_common
open Result.Syntax

let lane_addon_history_path =
  Lane_addons_graphql_query.get_path ~include_retained:(Some true)

let lane_addons_path =
  Lane_addons_graphql_query.get_path ~include_retained:(Some false)

let lane_addon_declaration_read_path ~source_path =
  Lane_addon_declaration_graphql_query.get_path
    ~source_path:(String.trim source_path)

let lane_addon_declaration_save_path = "/api/v1/lane-addons/declaration"
let lane_addon_attach_path = "/api/v1/lane-addons/attach"
let lane_addon_detach_path = "/api/v1/lane-addons/detach"
let lane_addon_observe_path = "/api/v1/lane-addons/observe"
let lane_addon_retain_path = "/api/v1/lane-addons/retain"
let lane_addon_evidence_path = "/api/v1/lane-addons/evidence"
let lane_addon_actions_path = "/api/v1/lane-addons/actions"

let lane_addon_action_status_path ~instance_id ~request_id =
  Printf.sprintf "/api/v1/lane-addons/actions?instance_id=%s&request_id=%s"
    (percent_encode (String.trim instance_id))
    (percent_encode (String.trim request_id))

let lane_addon_slice_path ?run_id ?instance_id ?lane_id () =
  let params =
    (match instance_id with
    | Some s when not (String.equal (String.trim s) "") ->
        [ "instance_id=" ^ percent_encode (String.trim s) ]
    | Some _ | None -> [])
    @
    (match run_id with
    | Some s when not (String.equal (String.trim s) "") ->
        [ "run_id=" ^ percent_encode (String.trim s) ]
    | Some _ | None -> [])
    @
    match lane_id with
    | Some s when not (String.equal (String.trim s) "") ->
        [ "lane_id=" ^ percent_encode (String.trim s) ]
    | Some _ | None -> []
  in
  match params with
  | [] -> "/api/v1/lane-addons/slice"
  | xs -> "/api/v1/lane-addons/slice?" ^ String.concat "&" xs

let lane_addon_asks_path ?(include_resolved = false) () =
  if include_resolved then "/api/v1/lane-addons/asks?include_resolved=true"
  else "/api/v1/lane-addons/asks?include_resolved=false"

let lane_addon_ask_answer_path = "/api/v1/lane-addons/ask-answer"
let lane_addon_operator_path = "/api/v1/lane-addons/operator"

type addon_runtime_presence =
  | Addon_live
  | Addon_retained

type addon_phase =
  | Addon_attached
  | Addon_observing
  | Addon_detaching
  | Addon_detached
  | Addon_failed
  | Addon_phase_other of string

type application = Starting | Cleaning | Applied | Inactive | Failed | Unknown

type addon_declaration = {
  id : string;
  title : string;
  source_path : string;
  enabled : bool;
  source_revision : string;
  desired_revision : string;
  applied_revision : string option;
  instance_id : string option;
  application_kind : application;
  application_messages : string list;
  advertises_page : bool;
  ui_category : string option;
}

type addon_instance = {
  runtime_presence : addon_runtime_presence;
  instance_id : string;
  addon_id : string;
  title : string;
  revision : string;
  phase : addon_phase;
  execution_kind : string option;
  resolved_image : string option;
  observation_seq : int;
  rows_count : int;
  observation_pending : bool;
  visibility_kind : string option;
  visibility_keeper : string option;
  host_cycles : int option;
  host_waiting_count : int;
  host_issue_kind : string option;
  action_selector : Masc_tui_core.Nav.addon_action_selector;
  config_declaration_id : string option;
}

type lane_addons_issue = {
  source_path : string;
  id : string option;
  message : string;
}

type lane_addons_snapshot = {
  configuration_complete : bool;
  declarations : addon_declaration list;
  instances : addon_instance list;
  issues : lane_addons_issue list;
}

let decode_addon_phase = function
  | "attached" -> Addon_attached
  | "observing" -> Addon_observing
  | "detaching" -> Addon_detaching
  | "detached" -> Addon_detached
  | "failed" -> Addon_failed
  | other -> Addon_phase_other other

let decode_application = function
  | "starting" -> Some Starting
  | "cleaning" -> Some Cleaning
  | "applied" -> Some Applied
  | "inactive" -> Some Inactive
  | "failed" -> Some Failed
  | "unknown" -> Some Unknown
  | _ -> None

let decode_addon_declaration json =
  let* id = required_nonblank_string json "id" in
  let* title = required_nonblank_string json "title" in
  let* source_path = required_nonblank_string json "source_path" in
  let* enabled = required_bool_field json "enabled" in
  let* source_revision = required_nonblank_string json "source_revision" in
  let* desired_revision = required_nonblank_string json "desired_revision" in
  let* applied_revision = optional_nonblank_string json "applied_revision" in
  let* instance_id = optional_nonblank_string json "instance_id" in
  let* app = required_object_field json "application" in
  let* application_kind = decode_enum ~field:"kind" decode_application app in
  let* application_messages = optional_string_list app "messages" in
  let* advertises_page =
    let* package = optional_object_field json "package" in
    match package with
    | None -> Ok false
    | Some pkg ->
        let* presentation = required_object_field pkg "presentation" in
        let* readings = required_list_field presentation "readings" in
        let* formats = decode_list "readings" (fun reading ->
            required_nonblank_string reading "format") readings in
        Ok (List.mem "url" formats)
  in
  let* ui_category = optional_nonblank_string json "ui_category" in
  Ok
    {
      id;
      title;
      source_path;
      enabled;
      source_revision;
      desired_revision;
      applied_revision;
      instance_id;
      application_kind;
      application_messages;
      advertises_page;
      ui_category;
    }

(* The outer tool takes context, request_id and action. Only choices inside
   action belong in the editor. Each alternative must identify exactly one
   required selector or the operator supplies the full JSON object. *)
let action_selector_of_schema schema =
  let module Nav = Masc_tui_core.Nav in
  let field key = function
    | `Assoc fields -> List.assoc_opt key fields
    | _ -> None in
  let property key schema =
    Option.bind (field "properties" schema) (field key) in
  let choice = function
    | `String s when String.trim s <> "" && String.equal (String.trim s) s -> Some s
    | _ -> None in
  let all f xs =
    let values = List.filter_map f xs in
    if values <> [] && List.compare_lengths values xs = 0 then Some values else None in
  let choices branch name =
    let required = match field "required" branch with
      | Some (`List names) -> List.mem (`String name) names
      | Some _ | None -> false in
    match property name branch with
    | Some rule when required && field "type" rule = Some (`String "string") ->
        let values =
          match field "const" rule, field "enum" rule, field "oneOf" rule with
          | Some value, None, None -> Option.map (fun s -> [s]) (choice value)
          | None, Some (`List items), None -> all choice items
          | None, None, Some (`List items) ->
              all (fun item -> Option.bind (field "const" item) choice) items
          | _ -> None in
        Option.map (List.map (fun action_value -> Nav.{action_field=name; action_value})) values
    | None | Some _ -> None in
  let selector branch =
    match List.filter_map (choices branch) ["action_id"; "kind"; "action"] with
    | [one] -> Some one
    | [] | _ :: _ :: _ -> None in
  let is_object node = field "type" node = Some (`String "object") in
  let decode branches =
    if branches = [] || not (List.for_all is_object branches) then Nav.Unrecognized_action_schema
    else match all selector branches with
      | None -> Nav.Json_action
      | Some groups ->
          let seen = Hashtbl.create 8 in
          let choices = List.concat groups |> List.filter (fun item ->
            if Hashtbl.mem seen item then false else (Hashtbl.add seen item (); true)) in
          Nav.Action_choices choices in
  match schema, property "action" schema with
  | `Null, _ -> Nav.No_action_schema
  | _, Some action when is_object action ->
      (match field "oneOf" action with
       | Some (`List xs) -> decode xs
       | None -> decode [action]
       | Some _ -> Nav.Unrecognized_action_schema)
  | _, (Some _ | None) -> Nav.Unrecognized_action_schema

let decode_addon_instance json =
  let* presence_raw = required_nonblank_string json "runtime_presence" in
  let* runtime_presence =
    match presence_raw with
    | "live" -> Ok Addon_live
    | "retained" -> Ok Addon_retained
    | other -> Error ("unknown addon runtime_presence: " ^ other)
  in
  let* instance_id = required_nonblank_string json "instance_id" in
  let* addon_id = required_nonblank_string json "addon_id" in
  let* title_opt = optional_nonblank_string json "title" in
  let title = Option.value ~default:addon_id title_opt in
  let* rev_opt = optional_nonblank_string json "revision" in
  let* phase =
    match member "phase" json with
    | `Assoc _ as obj ->
        let* kind = required_nonblank_string obj "kind" in
        Ok (decode_addon_phase (String.lowercase_ascii kind))
    | `String s when not (String.equal (String.trim s) "") ->
        Ok (decode_addon_phase (String.lowercase_ascii (String.trim s)))
    | `Null | `String _ -> Error "missing add-on phase"
    | bad -> field_type_error "phase" "an object {kind} or string" bad
  in
  let* auth_opt = optional_object_field json "execution_authority" in
  let* execution_kind =
    match auth_opt with
    | None -> Ok None
    | Some auth -> optional_nonblank_string auth "kind"
  in
  let resolved_image =
    match member "resolved_image" json with
    | `String s when String.trim s <> "" -> Some (String.trim s)
    | `Assoc _ as obj -> (
        match optional_nonblank_string obj "digest" with
        | Ok (Some d) -> Some d
        | Ok None | Error _ -> (
            match optional_nonblank_string obj "runtime" with
            | Ok (Some r) -> Some r
            | Ok None | Error _ -> None))
    | _ -> None
  in
  let* obs_seq_opt = optional_int_field json "observation_seq" in
  let* rows_cnt_opt = optional_int_field json "rows_count" in
  let* obs_pend_opt = optional_bool_field json "observation_pending" in
  let* vis_opt = optional_object_field json "visibility" in
  let* visibility_kind, visibility_keeper =
    match vis_opt with
    | None -> Ok (None, None)
    | Some vis ->
        let* vk = optional_nonblank_string vis "kind" in
        let* kp = optional_nonblank_string vis "keeper" in
        Ok (vk, kp)
  in
  let* host_opt = optional_object_field json "host_requests" in
  let* host_cycles, host_waiting_count, host_issue_kind =
    match host_opt with
    | None -> Ok (None, 0, None)
    | Some hr ->
        let* cyc = optional_int_field hr "cycles" in
        let wait_n =
          match optional_list_field hr "waiting" with
          | Ok xs -> List.length xs
          | Error _ -> 0
        in
        let* issue_k =
          match optional_object_field hr "issue" with
          | Ok (Some iss) -> optional_nonblank_string iss "kind"
          | Ok None -> Ok None
          | Error _ -> Ok None
        in
        Ok (cyc, wait_n, issue_k)
  in
  let action_selector = action_selector_of_schema (member "action_schema" json) in
  let* cfg_opt = optional_object_field json "configuration" in
  let* config_declaration_id =
    match cfg_opt with
    | None -> Ok None
    | Some cfg -> optional_nonblank_string cfg "id"
  in
  Ok
    {
      runtime_presence;
      instance_id;
      addon_id;
      title;
      revision = Option.value ~default:"" rev_opt;
      phase;
      execution_kind;
      resolved_image;
      observation_seq = Option.value ~default:0 obs_seq_opt;
      rows_count = Option.value ~default:0 rows_cnt_opt;
      observation_pending = Option.value ~default:false obs_pend_opt;
      visibility_kind;
      visibility_keeper;
      host_cycles;
      host_waiting_count;
      host_issue_kind;
      action_selector;
      config_declaration_id;
    }

let decode_lane_addons_issue json =
  let* sp = optional_nonblank_string json "source_path" in
  let* id = optional_nonblank_string json "id" in
  let* message = required_nonblank_string json "message" in
  Ok { source_path = Option.value ~default:"" sp; id; message }

let decode_lane_addons json =
  let* _, body = unwrap_v2_or_raw json in
  let* cfg_opt = optional_object_field body "configuration" in
  let* configuration_complete, declarations, issues =
    match cfg_opt with
    | None -> Ok (false, [], [])
    | Some cfg ->
        let* complete = required_bool_field cfg "complete" in
        let* decls_raw = optional_list_field cfg "declarations" in
        let* decls =
          decode_list "declarations" decode_addon_declaration decls_raw
        in
        let* iss_raw = optional_list_field cfg "issues" in
        let* iss = decode_list "issues" decode_lane_addons_issue iss_raw in
        Ok (complete, decls, iss)
  in
  let* inst_raw = required_list_field body "instances" in
  let* instances = decode_list "instances" decode_addon_instance inst_raw in
  Ok { configuration_complete; declarations; instances; issues }

type lane_addons_read =
  | Lane_addons_ready of lane_addons_snapshot
  | Lane_addons_unavailable of string

let application_of_graphql :
    Lane_addons_graphql_t.lane_addon_application_kind -> application = function
  | App_starting -> Starting
  | App_cleaning -> Cleaning
  | App_applied -> Applied
  | App_inactive -> Inactive
  | App_failed -> Failed
  | App_unknown -> Unknown

let ui_category_of_graphql :
    Lane_addons_graphql_t.lane_addon_category -> string = function
  | Cat_memory_judgment -> "memory_judgment"
  | Cat_browser -> "browser"
  | Cat_external_communications -> "external_communications"
  | Cat_voice_media -> "voice_media"
  | Cat_execution_environment -> "execution_environment"
  | Cat_analysis -> "analysis"

let advertises_page_of_package_json = function
  | None -> Ok false
  | Some raw ->
      let* pkg = parse_response_json raw in
      let* presentation = required_object_field pkg "presentation" in
      let* readings = required_list_field presentation "readings" in
      let* formats =
        decode_list "readings"
          (fun reading -> required_nonblank_string reading "format")
          readings
      in
      Ok (List.mem "url" formats)

let required_opt_text ~what = function
  | Some raw -> required_text ~what raw
  | None -> Error (what ^ " is required")

let decode_addon_declaration_graphql
    (d : Lane_addons_graphql_t.lane_addon_declaration_summary) =
  let* id = required_text ~what:"laneAddons declarationId" d.declaration_id in
  let* title = required_opt_text ~what:"laneAddons title" d.title in
  let* source_path = required_text ~what:"laneAddons sourcePath" d.source_path in
  let* source_revision =
    required_opt_text ~what:"laneAddons sourceRevision" d.source_revision
  in
  let* desired_revision =
    required_opt_text ~what:"laneAddons desiredRevision" d.desired_revision
  in
  let applied_revision = nonblank_opt_str d.applied_revision in
  let instance_id = nonblank_opt_str d.instance_id in
  let application_kind = application_of_graphql d.application.kind in
  let application_messages = d.application.messages in
  let* advertises_page = advertises_page_of_package_json d.package_json in
  let ui_category = Option.map ui_category_of_graphql d.ui_category in
  Ok
    {
      id;
      title;
      source_path;
      enabled = d.enabled;
      source_revision;
      desired_revision;
      applied_revision;
      instance_id;
      application_kind;
      application_messages;
      advertises_page;
      ui_category;
    }

let decode_lane_addons_issue_graphql
    (iss : Lane_addons_graphql_t.lane_addon_configuration_issue) =
  let source_path =
    match nonblank_opt_str (Some iss.source_path) with
    | Some s -> s
    | None -> ""
  in
  let id = nonblank_opt_str iss.declaration_id in
  let* message = required_text ~what:"laneAddons issue message" iss.message in
  Ok { source_path; id; message }

let decode_addon_instance_graphql
    (inst : Lane_addons_graphql_t.lane_addon_instance) =
  let* json = parse_response_json inst.raw_json in
  decode_addon_instance json

let decode_lane_addons_read json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Lane_addons_graphql_t.query_root) =
    try
      Ok
        (Lane_addons_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("laneAddons GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("laneAddons GraphQL JSON error: " ^ msg)
  in
  match root.lane_addons with
  | Lane_addons_graphql_t.LaneAddonsUnavailable { detail } ->
      Ok (Lane_addons_unavailable detail)
  | Lane_addons_graphql_t.LaneAddonsSnapshot snap ->
      let* configuration_complete, declarations, issues =
        match snap.configuration with
        | None -> Ok (false, [], [])
        | Some cfg ->
            let* declarations =
              decode_list "declarations" decode_addon_declaration_graphql
                cfg.declarations
            in
            let* issues =
              decode_list "issues" decode_lane_addons_issue_graphql cfg.issues
            in
            Ok (cfg.complete, declarations, issues)
      in
      let* instances =
        decode_list "instances" decode_addon_instance_graphql snap.instances
      in
      Ok
        (Lane_addons_ready
           { configuration_complete; declarations; instances; issues })

type lane_addon_ask_keeper = {
  keeper_name : string;
  package_only : string option;
}

type study = {
  instance_id : string;
  questions_lane : string;
  measures_lane : string;
  review_lane : string;
  sessions_lane : string;
}

type study_offer = Waiting_for_worker | Study_disabled | Serving of study

type lane_addon_ask_row = {
  declaration_id : string;
  title : string;
  ask_id : string;
  asked_at : float;
  context : string option;
  study_notes : Shared_types.Study_notes.t list;
  study : study_offer option;
  asked_for : lane_addon_ask_keeper option;
  questions : Wire_approvals.ask_question list;
  resolution : Wire_approvals.ask_resolution;
}

let decode_lane_addon_ask_keeper json =
  let* keeper_name = required_nonblank_string json "name" in
  let* called = required_bool_field json "called" in
  let* package_only =
    if called then Ok None
    else Result.map Option.some (required_nonblank_string json "detail")
  in
  Ok { keeper_name; package_only }

let decode_study_offer json =
  let* study = optional_object_field json "study" in
  match study with
  | None -> Ok None
  | Some (`Assoc ["state", `String "waiting_for_worker"]) -> Ok (Some Waiting_for_worker)
  | Some (`Assoc ["state", `String "disabled"]) -> Ok (Some Study_disabled)
  | Some (`Assoc fields) when List.mem_assoc "state" fields ->
      Error "a study address cannot contain a worker state"
  | Some fields ->
      let read = required_nonblank_string fields in
      let* instance_id = read "instance_id" in
      let* questions_lane = read "questions_lane" in
      let* measures_lane = read "measures_lane" in
      let* review_lane = read "review_lane" in
      let* sessions_lane = read "sessions_lane" in
      let lanes = [questions_lane; measures_lane; review_lane; sessions_lane] in
      if List.length (List.sort_uniq String.compare lanes) <> List.length lanes then
        Error "study lanes overlap"
      else Ok (Some (Serving { instance_id; questions_lane; measures_lane; review_lane; sessions_lane }))

let decode_study_address json =
  let* offer = decode_study_offer json in
  match offer with
  | Some (Serving address) -> Ok (Some address)
  | Some (Waiting_for_worker | Study_disabled) -> Error "a waiting invitation is not an answer receipt"
  | None -> Ok None

let decode_lane_addon_ask_row json =
  let* declaration_id = required_nonblank_string json "declaration_id" in
  let* title = required_string_field json "title" in
  let* ask_id = required_nonblank_string json "ask_id" in
  let* asked_at = required_finite_float json "asked_at" in
  let* context = optional_nonblank_string json "context" in
  let* study = decode_study_offer json in
  let* keeper_json = optional_object_field json "keeper" in
  let* asked_for =
    match keeper_json with
    | None -> Ok None
    | Some keeper -> Result.map Option.some (decode_lane_addon_ask_keeper keeper)
  in
  let* q_items = required_list_field json "questions" in
  let* questions =
    decode_list "questions" Wire_approvals.decode_ask_question q_items
  in
  let question_ids = List.map (fun (q : Wire_approvals.ask_question) -> q.question_id) questions in
  let* study_notes = Shared_types.Study_notes.read ~question_ids json in
  let* res_json = required_object_field json "resolution" in
  let* resolution = Wire_approvals.decode_ask_resolution res_json in
  Ok
    {
      declaration_id;
      title;
      ask_id;
      asked_at;
      context;
      study_notes;
      study;
      asked_for;
      questions;
      resolution;
    }

let decode_lane_addon_asks json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "asks" in
  decode_list "asks" decode_lane_addon_ask_row items

let encode_lane_addon_attach ~manifest_path ~expected_execution_revision ~run_id ~binding =
  let expected = match expected_execution_revision with
    | None -> []
    | Some revision -> [ "expected_execution_revision", `String revision ]
  in
  `Assoc ([ "manifest_path", `String (String.trim manifest_path);
            "run_id", `String (String.trim run_id);
            "binding", binding ] @ expected)

let encode_lane_addon_detach ~instance_id =
  `Assoc [ ("instance_id", `String (String.trim instance_id)) ]

let encode_lane_addon_action ~instance_id ~expected_incarnation ~request_id
    ~action =
  `Assoc
    [
      ("instance_id", `String (String.trim instance_id));
      ("expected_incarnation", `String (String.trim expected_incarnation));
      ("request_id", `String (String.trim request_id));
      ("action", action);
    ]

let encode_lane_addon_ask_answer ~declaration_id ~ask_id ?session_id ~answers ()
    =
  let session_field =
    match session_id with
    | Some sid when not (String.equal (String.trim sid) "") ->
        [ ("session_id", `String (String.trim sid)) ]
    | Some _ | None -> []
  in
  `Assoc
    ([
       ("declaration_id", `String (String.trim declaration_id));
       ("ask_id", `String (String.trim ask_id));
       ( "answers"
       , `List
           (List.map
              (fun (question_id, response) ->
                `Assoc
                  [
                    ("question_id", `String question_id);
                    ("response", Wire_approvals.encode_ask_response response);
                  ])
              answers) );
     ]
    @ session_field)

type untold_keeper = {
  keeper_name : string;
  detail : string;
}

let decode_lane_addon_ask_answer json =
  let* _, body = unwrap_v2_or_raw json in
  let* told = optional_object_field body "told" in
  match told with
  | None -> Ok None
  | Some told ->
      let* delivered = required_bool_field told "delivered" in
      if delivered then Ok None
      else
        let* keeper_name = required_nonblank_string told "keeper" in
        let* detail = required_nonblank_string told "detail" in
        Ok (Some { keeper_name; detail })

type addon_declaration_document = {
  file_name : string;
  source_path : string;
  source_text : string;
  source_revision : string;
  desired_revision : string option;
  valid : bool;
  messages : string list;
}

let encode_addon_declaration_save ~mode ~file_name ~source_text
    ~expected_source_revision =
  let base =
    [
      ( "mode"
      , `String (match mode with `Create -> "create" | `Save -> "save") );
      ("file_name", `String (String.trim file_name));
      ("source_text", `String source_text);
    ]
  in
  let rev_field =
    match (mode, expected_source_revision) with
    | `Save, Some rev -> [ ("expected_source_revision", `String (String.trim rev)) ]
    | `Create, _ | `Save, None -> []
  in
  `Assoc (base @ rev_field)

let validate_declaration_document ~file_name ~source_path ~source_text
    ~source_revision ~desired_revision ~valid ~messages =
  if
    not
      (String.equal (Filename.basename source_path) file_name
       && Filename.check_suffix file_name ".toml")
  then Error "declaration path and file name disagree"
  else if
    not (String.equal source_revision (Agent_core_sha256.hex source_text))
  then Error "declaration revision does not identify the returned text"
  else if
    valid <> List.is_empty messages
    || (valid && Option.is_none desired_revision)
    || List.exists (fun s -> String.equal (String.trim s) "") messages
  then Error "inconsistent declaration validation"
  else
    Ok
      {
        file_name;
        source_path;
        source_text;
        source_revision;
        desired_revision;
        valid;
        messages;
      }

let decode_addon_declaration_document json =
  let* _, doc = unwrap_v2_or_raw json in
  let* file_name = required_string_field doc "file_name" in
  let* source_path = required_string_field doc "source_path" in
  let* source_text = required_string_field doc "source_text" in
  let* source_revision = required_string_field doc "source_revision" in
  let* desired_revision = required_nullable_nonblank_string_field doc "desired_revision" in
  let* validation = required_object_field doc "validation" in
  let* valid = required_bool_field validation "valid" in
  let* messages = required_string_list validation "messages" in
  validate_declaration_document ~file_name ~source_path ~source_text
    ~source_revision ~desired_revision ~valid ~messages

type declaration_error_code =
  | Decl_invalid_request
  | Decl_not_found
  | Decl_revision_conflict
  | Decl_invalid_declaration
  | Decl_io_error

type addon_declaration_read =
  | Declaration_ready of addon_declaration_document
  | Declaration_error of {
      code : declaration_error_code;
      message : string;
    }

let declaration_error_code_of_graphql :
    Lane_addon_declaration_graphql_t.lane_addon_declaration_error_code ->
    declaration_error_code = function
  | Invalid_request -> Decl_invalid_request
  | Not_found -> Decl_not_found
  | Revision_conflict -> Decl_revision_conflict
  | Invalid_declaration -> Decl_invalid_declaration
  | Io_error -> Decl_io_error

let decode_addon_declaration_read json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Lane_addon_declaration_graphql_t.query_root) =
    try
      Ok
        (Lane_addon_declaration_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("laneAddonDeclaration GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("laneAddonDeclaration GraphQL JSON error: " ^ msg)
  in
  match root.lane_addon_declaration with
  | Lane_addon_declaration_graphql_t.LaneAddonDeclarationError
      { code; message } ->
      Ok
        (Declaration_error
           { code = declaration_error_code_of_graphql code; message })
  | Lane_addon_declaration_graphql_t.LaneAddonDeclarationDocument doc ->
      let* desired_revision =
        match doc.desired_revision with
        | None -> Ok None
        | Some raw ->
            if String.equal (String.trim raw) "" then
              Error "field \"desiredRevision\" must not be blank"
            else Ok (Some raw)
      in
      let* validated =
        validate_declaration_document ~file_name:doc.file_name
          ~source_path:doc.source_path ~source_text:doc.source_text
          ~source_revision:doc.source_revision ~desired_revision
          ~valid:doc.valid ~messages:doc.messages
      in
      Ok (Declaration_ready validated)

type addon_declaration_durability =
  | Declaration_durable
  | Declaration_unconfirmed of string

type declaration_state =
  | Declaration_created
  | Declaration_saved
  | Declaration_unchanged

type addon_declaration_receipt =
  | Declaration_published of {
      state : declaration_state;
      document : addon_declaration_document;
      durability : addon_declaration_durability;
      owner_recheck_required : bool;
    }
  | Declaration_withheld

let decode_addon_declaration_receipt ~mode ~file_name ~source_text
    ~expected_source_revision json =
  let* _, body = unwrap_v2_or_raw json in
  let* application = required_string_field body "application" in
  let* write = required_object_field body "write" in
  let* reported = required_string_field write "state" in
  let* state =
    match mode, expected_source_revision, reported with
    | `Create, None, "created" -> Ok Declaration_created
    | `Save, Some from, ("saved" | "unchanged") when is_lowercase_sha256_hex from ->
        let changed = not (String.equal from (Agent_core_sha256.hex source_text)) in
        if changed && String.equal reported "saved" then Ok Declaration_saved
        else if (not changed) && String.equal reported "unchanged" then Ok Declaration_unchanged
        else Error "declaration change disagrees with the submitted revision"
    | (`Save | `Create), (None | Some _), _ ->
        Error "declaration receipt does not match the requested operation"
  in
  let* owner_recheck_required = required_bool_field write "owner_recheck_required" in
  let* durability = required_string_field write "durability" in
  let* detail = required_nullable_nonblank_string_field write "detail" in
  let* document = required_member body "document" in
  if not (String.equal application "pending_reconciliation") || has_field body "error" then
    Error "unexpected declaration application result"
  else
    match document with
    | `Null ->
        (* A publication whose owner could not be confirmed can omit both
           the document and the fsync detail for a restricted caller. *)
        if owner_recheck_required && Option.is_none detail
           && List.mem durability [ "durable"; "unconfirmed" ]
        then Ok Declaration_withheld
        else Error "missing declaration document"
    | raw ->
        let* document = decode_addon_declaration_document raw in
        let* durability =
          match durability, detail with
          | "durable", None -> Ok Declaration_durable
          | "unconfirmed", Some detail -> Ok (Declaration_unconfirmed detail)
          | _, (None | Some _) -> Error "invalid declaration durability evidence"
        in
        if document.valid && String.equal document.file_name (String.trim file_name)
           && String.equal document.source_text source_text then
          Ok (Declaration_published { state; document; durability; owner_recheck_required })
        else Error "declaration receipt does not confirm the submitted document"

let encode_addon_evidence ~instance_id ~row_ids ?keeper_name ?broadcast
    ?request_id () =
  let base =
    [
      ("instance_id", `String (String.trim instance_id));
      ("row_ids", `List (List.map (fun s -> `String s) row_ids));
    ]
  in
  let opt =
    (match keeper_name with
    | Some k when not (String.equal (String.trim k) "") ->
        [ ("keeper_name", `String (String.trim k)) ]
    | Some _ | None -> [])
    @ (match broadcast with Some b -> [ ("broadcast", `Bool b) ] | None -> [])
    @
    match request_id with
    | Some rid when not (String.equal (String.trim rid) "") ->
        [ ("request_id", `String (String.trim rid)) ]
    | Some _ | None -> []
  in
  `Assoc (base @ opt)

type action_state = Lane_action_wire.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown

type addon_action_receipt = {
  instance_id : string;
  request_id : string;
  state : action_state;
  action_digest : Agent_core_sha256.t;
  detail : string option;
  result_json : Yojson.Safe.t option;
}

let action_state_name = Lane_action_wire.state_name

let decode_addon_action_receipt ~instance_id ~request_id json =
  let* _, body = unwrap_v2_or_raw json in
  let* worker = required_nonblank_string body "instance_id" in
  let* incarnation = required_nonblank_string body "incarnation" in
  let* id = required_nonblank_string body "request_id" in
  let* () =
    if String.equal instance_id worker && String.equal instance_id incarnation && String.equal request_id id
    then Ok () else Error "Receipt belongs to another Add-on action"
  in
  let* state = Lane_action_wire.state_of_json (member "state" body) in
  let* action = match member "action" body with
    | `Assoc _ as value -> Lane_action_wire.canonical value
    | _ -> Error "Missing Add-on action input" in
  let action_digest = Agent_core_sha256.digest_string (Yojson.Safe.to_string action) in
  let* detail = optional_nonblank_string body "detail" in
  let* result_json = match member "result" body, state with
    | (`Assoc _ as result), _ -> Ok (Some result)
    | `Null, (Queued | Running | Failed_before_effect | Outcome_unknown) -> Ok None
    | `Null, Confirmed -> Error "Missing confirmed Add-on result"
    | (`List _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Bool _), _ -> Error "Invalid Add-on result" in
  Ok { instance_id; request_id; state; action_digest; detail; result_json }

type addon_slice_snapshot = {
  raw_json : Yojson.Safe.t;
  row_count : int;
  summary_lines : string list;
}

let decode_addon_slice json =
  let* _, body = unwrap_v2_or_raw json in
  let rows =
    match optional_list_field body "rows" with
    | Ok xs -> xs
    | Error _ -> []
  in
  let summary_lines =
    match rows with
    | [] ->
        String.split_on_char '\n' (Yojson.Safe.pretty_to_string body)
    | xs ->
        List.mapi
          (fun idx r ->
            let id_s =
              match optional_nonblank_string r "id" with
              | Ok (Some s) -> s
              | Ok None | Error _ -> Printf.sprintf "#%d" (idx + 1)
            in
            let kind_s =
              match optional_nonblank_string r "lane_id" with
              | Ok (Some s) -> s
              | Ok None | Error _ -> (
                  match optional_nonblank_string r "kind" with
                  | Ok (Some s) -> s
                  | Ok None | Error _ -> "row")
            in
            Printf.sprintf "[%s] %s: %s" kind_s id_s (Yojson.Safe.to_string r))
          xs
  in
  Ok { raw_json = body; row_count = List.length rows; summary_lines }

type addon_operator_mode =
  | Operator_describe
  | Operator_invoke of Yojson.Safe.t

let encode_addon_operator ~instance_id ~expected_incarnation ~mode =
  let base =
    [
      ("instance_id", `String (String.trim instance_id));
      ("expected_incarnation", `String (String.trim expected_incarnation));
    ]
  in
  match mode with
  | Operator_describe -> `Assoc (base @ [ ("mode", `String "describe") ])
  | Operator_invoke arguments ->
      `Assoc (base @ [ ("mode", `String "invoke"); ("arguments", arguments) ])
