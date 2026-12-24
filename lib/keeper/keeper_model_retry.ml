type t =
  { first : Runtime_instance.t
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; tool_requirement : Keeper_required_tools.t
  ; candidates : Keeper_lane_walk.runtime_attempt_candidate list
  ; attempted : string list ref
  ; temperature_of : Runtime_instance.t -> float option
  ; on_start : Runtime_instance.t -> unit
  ; mutable offered : Runtime_instance.t option
  ; mutable selected : Llm_provider.Provider_config.t option
  ; mutable answering : Runtime_instance.t
  }

let create ~walk_owner ~tool_requirement ~candidates ~attempted ~temperature_of ~on_start first =
  { first
  ; walk_owner
  ; tool_requirement
  ; candidates
  ; attempted
  ; temperature_of
  ; on_start
  ; offered = None
  ; selected = None
  ; answering = first
  }
;;

(* Reasoning and media blocks belong to the model that wrote or read them. *)
let rec portable = function
  | Llm_provider.Types.Text _ | Llm_provider.Types.ToolUse _ -> true
  | Llm_provider.Types.ToolResult { content_blocks; _ } ->
    Option.fold ~none:true ~some:(List.for_all portable) content_blocks
  | Llm_provider.Types.Thinking _
  | Llm_provider.Types.ReasoningDetails _
  | Llm_provider.Types.RedactedThinking _
  | Llm_provider.Types.ToolReference _
  | Llm_provider.Types.Image _
  | Llm_provider.Types.Audio _
  | Llm_provider.Types.Document _ -> false
;;

let takes_tools config =
  match Llm_provider.Provider_config.capabilities_for_config_model config with
  | None -> false
  | Some (capabilities : Llm_provider.Capabilities.capabilities) -> capabilities.supports_tools
;;

(* The settings the sibling runs on, when it can take this very request. *)
let sibling_config t ~current ~tool_names (sibling : Runtime_instance.t) =
  match
    Keeper_walk_rest.runtime_path_rest ~now:(Unix.gettimeofday ()) sibling, sibling.execution
  with
  | Keeper_walk_rest.Path_resting _, _
  | ( Keeper_walk_rest.Path_serving
    , ( Runtime_execution.Codex_app_server _
      | Runtime_execution.Claude_code _
      | Runtime_execution.Acp _ ) ) -> None
  | Keeper_walk_rest.Path_serving, Runtime_execution.Agent_core sealed ->
    (match
       Keeper_turn_account.authorize_api
         (Keeper_walk_owner.account_request t.walk_owner ~runtime_id:sibling.id)
         sealed
     with
     | Error _ -> None
     | Ok config ->
       if Keeper_lane_walk.model_retry_same_endpoint ~current config
          && (List.is_empty tool_names || takes_tools config)
          && Keeper_lane_walk.model_retry_candidate_admitted
               ~tool_requirement:t.tool_requirement
               sibling
               config
       then Some config
       else None)
;;

let on_model
      ~temperature
      (current : Llm_provider.Provider_config.t)
      (sibling : Llm_provider.Provider_config.t)
  =
  { current with
    model_id = sibling.model_id
  ; max_context = sibling.max_context
  ; model_capabilities_override = sibling.model_capabilities_override
  ; model_anthropic_thinking_control_override = sibling.model_anthropic_thinking_control_override
  ; temperature
  ; api_key = sibling.api_key
  ; auth_scheme = sibling.auth_scheme
  ; credential_source = sibling.credential_source
  ; headers = sibling.headers
  }
;;

let offer t ~current ~tool_names = function
  | Keeper_lane_walk.Missing_runtime _ -> None
  | Keeper_lane_walk.Resolved_runtime sibling ->
    if List.mem sibling.Runtime_instance.id !(t.attempted)
       || not (Keeper_lane_walk.model_retry_same_account t.first sibling)
    then None
    else
      Option.map
        (fun config ->
           t.offered <- Some sibling;
           on_model ~temperature:(t.temperature_of sibling) current config)
        (sibling_config t ~current ~tool_names sibling)
;;

let next_provider t ~current ~messages ~tool_names =
  let carries_over =
    List.for_all (fun (message : Llm_provider.Types.message) ->
      List.for_all portable message.content)
  in
  if Option.is_some t.offered || not (carries_over messages)
  then None
  else List.find_map (offer t ~current ~tool_names) t.candidates
;;

let select t provider =
  t.selected <- Some provider;
  t.answering <- Option.value t.offered ~default:t.first
;;

let failover t : Agent_core.Agent.Advanced.model_retry_failover =
  { active_provider = (fun () -> t.selected)
  ; next_provider = next_provider t
  ; select_provider = select t
  }
;;

let started t =
  Option.iter
    (fun (sibling : Runtime_instance.t) ->
       t.attempted := sibling.id :: !(t.attempted);
       t.on_start sibling)
    t.offered
;;

let answered_by t = t.answering
