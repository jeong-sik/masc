type transport =
  | Http
  | Cli
[@@deriving enumerate]

type runtime =
  { runtime_id : string
  ; provider : string
  ; provider_id : string
  ; model : string
  ; declared_reasoning_effort : string option
  ; transport : transport
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; standing : Runtime_standing.standing
  ; admission : Runtime_admission.t option
  }

type lane =
  { lane_id : string
  ; runtime_ids : string list
  ; origin : Runtime_dispatch_lanes.origin
  }

type t =
  { config_path : string option
  ; default_route : string option
  ; default_runtime : runtime option
  ; runtimes : runtime list
  ; lanes : lane list
  ; media : Runtime_schema.media_overrides
  }

let standing_of_runtime ~now (rt : Runtime_instance.t) =
  Runtime_standing.runtime
    ~now
    ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec
    (Runtime_standing.read_scope
       ~now
       ~key_missing:
         (Runtime_credential_state.key_missing (Runtime_credential_state.of_runtime rt))
       ~scope:(Runtime_instance.quota_scope_of_runtime rt))
    rt.candidate_backpressure
;;

let runtime_of ~now (rt : Runtime_instance.t) : runtime =
  let media_caps = Runtime_instance.effective_media_capabilities rt in
  let standing, (_ : Runtime_candidate_backpressure.answered option) =
    standing_of_runtime ~now rt
  in
  { runtime_id = rt.id
  ; provider = rt.provider.display_name
  ; provider_id = rt.provider.id
  ; model = rt.model.api_name
  ; declared_reasoning_effort =
      Option.map Llm_provider.Reasoning_effort.to_string rt.model.reasoning_effort
  ; transport =
      (match rt.provider.transport with
       | Runtime_schema.Http _ -> Http
       | Runtime_schema.Cli _ -> Cli)
  ; is_local = Runtime_instance.is_local_runtime rt
  ; credential_state = Runtime_credential_state.of_runtime rt
  ; supports_image_input =
      Llm_provider.Capabilities.supports_image_input_of_media media_caps
  ; supports_image_output =
      Llm_provider.Capabilities.supports_image_output_of_media media_caps
  ; standing
  ; admission = Runtime_admission.of_runtime rt
  }
;;

let lane_of ((lane : Runtime_lane.t), origin) : lane =
  { lane_id = Runtime_lane.id lane
  ; runtime_ids = Runtime_lane.ordered_candidates lane
  ; origin
  }
;;

let load ~now ~(config : Workspace.config) : t =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let keeper_names = Runtime_dispatch_lanes.all_keeper_names ~snapshot ~config in
  { config_path = snapshot.rs_config_path
  ; default_route = snapshot.rs_default_route
  ; default_runtime = Option.map (runtime_of ~now) snapshot.rs_default_runtime
  ; runtimes = List.map (runtime_of ~now) snapshot.rs_runtimes
  ; lanes =
      List.map lane_of (Runtime_dispatch_lanes.dispatchable_lanes ~keeper_names snapshot)
  ; media = snapshot.rs_media
  }
;;
