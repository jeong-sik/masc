type exact_slot_kind = Runtime_schema.exact_slot_kind =
  | Exact_http
  | Exact_cli
[@@deriving enumerate]

type runtime =
  { runtime_id : string
  ; provider : string
  ; provider_id : string
  ; model : string
  ; declared_reasoning_effort : string option
  ; exact_slot_kind : exact_slot_kind
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; standing : Runtime_standing.standing
  ; last_answered : Runtime_candidate_backpressure.answered option
  ; admission : Runtime_admission.t option
  ; effective_max_context : int
  ; max_output_tokens : int option
  ; quota_rest : Runtime_quota_window.spent option
  ; account_fact_noted_at : float option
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
  | Assignment_missing

type assignment =
  { keeper : string
  ; resolved : assignment_resolution
  }

type 'registry projection =
  { runtimes : runtime list
  ; lanes : lane list
  ; exact_lanes : 'registry
  ; assignments : assignment list
  }

type t = exact_lanes projection

let read_runtime ~read_standing ~finds_program ~admission_of (rt : Runtime_instance.t) : runtime =
  let effective_max_context =
    match Runtime_instance.resolve_max_context_of_runtime rt with
    | Some (tokens, _source) -> tokens
    | None ->
        invalid_arg
          (Printf.sprintf
             "runtime resolved projection invariant violated: runtime %S has no max-context resolution"
             rt.id)
  in
  let media_caps = Runtime_instance.effective_media_capabilities rt in
  let credential_state = Runtime_credential_state.of_runtime rt in
  let evidence : Runtime_standing.runtime_reading =
    read_standing
      ~credential:(Runtime_credential_state.for_standing ~finds_program credential_state [ rt ])
      ~scope:(Runtime_instance.quota_scope_of_runtime rt) rt.candidate_backpressure
  in
  { runtime_id = rt.id
  ; provider = rt.provider.display_name
  ; provider_id = rt.provider.id
  ; model = rt.model.api_name
  ; declared_reasoning_effort =
      Option.map Llm_provider.Reasoning_effort.to_string rt.model.reasoning_effort
  ; exact_slot_kind = Runtime_schema.exact_slot_kind_of_api_format rt.provider.api_format
  ; is_local = Runtime_instance.is_local_runtime rt
  ; credential_state
  ; supports_image_input =
      Llm_provider.Capabilities.supports_image_input_of_media media_caps
  ; supports_image_output =
      Llm_provider.Capabilities.supports_image_output_of_media media_caps
  ; standing = evidence.standing
  ; last_answered = evidence.last_answered
  ; admission = admission_of rt
  ; effective_max_context
  ; max_output_tokens = Runtime_instance.max_output_tokens_of_runtime rt
  ; quota_rest = evidence.quota_rest
  ; account_fact_noted_at = evidence.account_fact_noted_at
  ; failed_attempt = evidence.failed_attempt
  }
;;

let runtime_reader ~now ~admission_of =
  let read_standing = Runtime_standing.reader ~now ~rest_sec:Keeper_walk_order.rate_limit_rest_sec in
  let finds_program = Runtime_credential_state.look_for_programs () in
  read_runtime ~read_standing ~finds_program ~admission_of
;;

let runtime_of ~now rt = runtime_reader ~now ~admission_of:Runtime_admission.of_runtime rt

let lane_of (lane : Runtime_lane.t) : lane =
  { lane_id = Runtime_lane.id lane
  ; runtime_ids = Runtime_lane.ordered_candidates lane
  ; order = Runtime_lane.order lane
  }
;;

let assignment_of (snapshot : Runtime.dashboard_runtime_resolved_snapshot) keeper
    : assignment =
  let resolved =
    match snd (Runtime_dispatch_lanes.assignment_target snapshot keeper) with
    | Some id ->
        (match snapshot.rs_resolve_assignment id with
         | `Lane lane -> Assignment_lane (Runtime_lane.id lane)
         | `Missing -> Assignment_missing)
    | None -> Assignment_missing
  in
  { keeper; resolved }
;;

let read_exact_lanes () =
  match Resolved_exact_lanes.runtime_ids () with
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
  { runtimes = List.map read snapshot.rs_runtimes
  ; lanes = List.map lane_of snapshot.rs_lanes
  ; exact_lanes = registry ()
  ; assignments = List.map (assignment_of snapshot) keeper_names
  }
;;

let load ~now ~config =
  project ~now ~config ~admission_of:Runtime_admission.of_runtime ~registry:read_exact_lanes

let load_standings ~now ~config =
  let without_evidence row = { row with last_answered = None; account_fact_noted_at = None } in
  let view = project ~now ~config ~admission_of:(fun _ -> None) ~registry:ignore in
  { view with runtimes = List.map without_evidence view.runtimes }
;;

let next_standing_change_at ~now =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let visit earliest (rt : Runtime_instance.t) =
    match
      Runtime_standing.next_change ~now ~rest_sec:Keeper_walk_order.rate_limit_rest_sec
        ~scope:(Runtime_instance.quota_scope_of_runtime rt) rt.candidate_backpressure
    with
    | None -> earliest
    | Some at -> Some (Option.fold earliest ~none:at ~some:(Float.min at))
  in
  let earliest = List.fold_left visit None snapshot.rs_runtimes in
  match snapshot.rs_default_runtime with
  | Some entry
    when not
           (List.exists
              (fun (rt : Runtime_instance.t) -> String.equal rt.id entry.id)
              snapshot.rs_runtimes) -> visit earliest entry
  | Some _ | None -> earliest
;;
