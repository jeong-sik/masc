type transport =
  | Http
  | Cli
[@@deriving enumerate]

type exact_slot_kind = Runtime_schema.exact_slot_kind =
  | Exact_http
  | Exact_cli
[@@deriving enumerate]

type runtime =
  { runtime_id : string
  ; provider : string
  ; provider_id : string
  ; model : string
  ; model_table_id : string
  ; binding_table_key : string option
  ; declared_reasoning_effort : string option
  ; transport : transport
  ; exact_slot_kind : exact_slot_kind
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; image_output_contract : Llm_provider.Capabilities.image_output_contract
  ; declared_image_input : bool option
  ; declared_image_output : bool option
  ; api_max_concurrent : int option
  ; exact_body_deadline_missing : bool
  ; standing : Runtime_standing.standing
  ; last_answered : Runtime_candidate_backpressure.answered option
  ; admission : Runtime_admission.t option
  ; effective_max_context : int
  ; max_context_source : Runtime_instance.max_context_source
  ; max_output_tokens : int option
  ; is_default : bool
  ; quota_rest : Runtime_quota_window.spent option
  ; account_fact_noted_at : float option
  ; rate_limit : Runtime_candidate_backpressure.rate_limit option
  ; failed_attempt : Runtime_candidate_backpressure.failed_attempt option
  }

type lane_order = Runtime_lane.order =
  | Fixed
  | Spread_by_keeper
[@@deriving enumerate]

type lane =
  { lane_id : string
  ; runtime_ids : string list
  ; order : lane_order
  ; origin : Runtime_dispatch_lanes.origin
  }

type exact_lane =
  { exact_lane_id : string
  ; exact_runtime_ids : string list
  }

type exact_lanes =
  | Exact_lanes_read of exact_lane list
  | Exact_lanes_unavailable of string

type assignment_resolution =
  | Assignment_lane of string
  | Assignment_unavailable of Runtime.missing_catalog_model
  | Assignment_missing

type assignment =
  { keeper : string
  ; assignment_source : Runtime_dispatch_lanes.assignment_source
  ; resolved : assignment_resolution
  }

type 'registry projection =
  { config_path : string option
  ; default_route : string option
  ; spare_lane : string option
  ; default_runtime : runtime option
  ; runtimes : runtime list
  ; lanes : lane list
  ; media : Runtime_schema.media_overrides
  ; exact_lanes : 'registry
  ; assignments : assignment list
  }

type t = exact_lanes projection

let read_runtime ~read_standing ~admission_of (rt : Runtime_instance.t) : runtime =
  let effective_max_context, max_context_source =
    match Runtime_instance.resolve_max_context_of_runtime rt with
    | Some resolution -> resolution
    | None ->
        invalid_arg
          (Printf.sprintf
             "runtime resolved projection invariant violated: runtime %S has no max-context resolution"
             rt.id)
  in
  let media_caps = Runtime_instance.effective_media_capabilities rt in
  let credential_state = Runtime_credential_state.of_runtime rt in
  let evidence : Runtime_standing.runtime_reading =
    read_standing ~credential:(Runtime_credential_state.for_standing credential_state [ rt ])
      ~scope:(Runtime_instance.quota_scope_of_runtime rt) rt.candidate_backpressure
  in
  { runtime_id = rt.id
  ; provider = rt.provider.display_name
  ; provider_id = rt.provider.id
  ; model = rt.model.api_name
  ; model_table_id = rt.model.table_id
  ; binding_table_key = rt.binding.table_key
  ; declared_reasoning_effort =
      Option.map Llm_provider.Reasoning_effort.to_string rt.model.reasoning_effort
  ; transport =
      (match rt.provider.transport with
       | Runtime_schema.Http _ -> Http
       | Runtime_schema.Cli _ -> Cli)
  ; exact_slot_kind = Runtime_schema.exact_slot_kind_of_api_format rt.provider.api_format
  ; is_local = Runtime_instance.is_local_runtime rt
  ; credential_state
  ; supports_image_input =
      Llm_provider.Capabilities.supports_image_input_of_media media_caps
  ; supports_image_output =
      Llm_provider.Capabilities.supports_image_output_of_media media_caps
  ; image_output_contract = media_caps.image_output
  ; declared_image_input =
      Option.bind rt.model.capabilities (fun caps -> caps.Runtime_schema.supports_image_input)
  ; declared_image_output =
      Option.bind rt.model.capabilities (fun caps -> caps.Runtime_schema.supports_image_output)
  ; api_max_concurrent =
      (match rt.execution with
       | Runtime_execution.Agent_core _ -> rt.binding.max_concurrent
       | Codex_app_server _ | Claude_code _ | Acp _ -> None)
  ; exact_body_deadline_missing = Runtime.exact_slot_lacks_body_deadline rt
  ; standing = evidence.standing
  ; last_answered = evidence.last_answered
  ; admission = admission_of rt
  ; effective_max_context
  ; max_context_source
  ; max_output_tokens = Runtime_instance.max_output_tokens_of_runtime rt
  ; is_default = rt.binding.is_default
  ; quota_rest = evidence.quota_rest
  ; account_fact_noted_at = evidence.account_fact_noted_at
  ; rate_limit = evidence.rate_limit
  ; failed_attempt = evidence.failed_attempt
  }
;;

let runtime_reader ~now ~admission_of =
  let read_standing = Runtime_standing.reader ~now ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec in
  read_runtime ~read_standing ~admission_of
;;

let runtime_of ~now rt = runtime_reader ~now ~admission_of:Runtime_admission.of_runtime rt

let lane_of ((lane : Runtime_lane.t), origin) : lane =
  { lane_id = Runtime_lane.id lane
  ; runtime_ids = Runtime_lane.ordered_candidates lane
  ; order = Runtime_lane.order lane
  ; origin
  }
;;

let assignment_of (snapshot : Runtime.dashboard_runtime_resolved_snapshot) keeper
    : assignment =
  let assignment_source, runtime_id =
    Runtime_dispatch_lanes.assignment_target snapshot keeper
  in
  let resolved =
    match runtime_id with
    | Some id ->
        (match snapshot.rs_resolve_assignment id with
         | `Lane lane -> Assignment_lane (Runtime_lane.id lane)
         | `Unavailable missing -> Assignment_unavailable missing
         | `Missing -> Assignment_missing)
    | None -> Assignment_missing
  in
  { keeper; assignment_source; resolved }
;;

let read_exact_lanes () =
  match Standalone_lane_projection.lane_runtime_ids () with
  | Ok rows ->
    Exact_lanes_read
      (List.map
         (fun (exact_lane_id, exact_runtime_ids) -> { exact_lane_id; exact_runtime_ids })
         rows)
  | Error reason -> Exact_lanes_unavailable reason
;;

let project ~now ~(config : Workspace.config) ~admission_of ~registry =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let keeper_names =
    Runtime_dispatch_lanes.operator_keeper_names ~assignments:snapshot.rs_assignments ~config
  in
  let read = runtime_reader ~now ~admission_of in
  let runtimes = List.map read snapshot.rs_runtimes in
  (* The configured route may be a lane. Match its materialized entry
     runtime inside this same catalog snapshot. *)
  let default_runtime =
    Option.map (fun (entry : Runtime_instance.t) ->
      match List.find_opt (fun row -> String.equal row.runtime_id entry.id) runtimes with
      | Some row -> row
      | None -> read entry)
      snapshot.rs_default_runtime
  in
  { config_path = snapshot.rs_config_path
  ; default_route = snapshot.rs_default_route
  ; spare_lane = Option.map Runtime_lane.id snapshot.rs_spare_lane
  ; default_runtime
  ; runtimes
  ; lanes =
      List.map lane_of (Runtime_dispatch_lanes.dispatchable_lanes ~keeper_names snapshot)
  ; media = snapshot.rs_media
  ; exact_lanes = registry ()
  ; assignments = List.map (assignment_of snapshot) keeper_names
  }
;;

let load ~now ~config =
  project ~now ~config ~admission_of:Runtime_admission.of_runtime ~registry:read_exact_lanes

let load_for_comparison ~now ~config =
  project ~now ~config ~admission_of:(fun _ -> None) ~registry:ignore
