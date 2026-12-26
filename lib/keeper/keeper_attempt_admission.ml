open Result.Syntax

type output_contract = Provider_default | Tool_verdict

type turn =
  { keeper_name : string
  ; base_path : string
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; input_source : Keeper_request_source.t
  ; output_contract : output_contract
  ; tool_requirement : Keeper_required_tools.t
  ; required_native_posture : Runtime_native_tools.posture option
  ; continuation_runtime_id : string option
  ; binds_request_owner : bool
  ; native_bound : bool
  ; caller_lane : Standalone_lane.caller_lane
  ; provider_config_transform :
      (Llm_provider.Provider_config.t ->
       (Llm_provider.Provider_config.t, Agent_core.Error.t) result)
        option
  ; checkpoint_messages : Agent_core.Types.message list
  ; initial_messages : Agent_core.Types.message list
  ; goal_blocks : Agent_core.Types.content_block list
  }

type surface =
  { accepts_image_input : bool
  ; tools : Agent_core.Tool.t list
  ; agent_core_tools : Agent_core.Tool.t list
  ; loading_plan : Keeper_official_client_host.loading_plan
  ; has_loader : bool
  }

let projected_surface (project : Keeper_tools_agent_core.model_tool_projection) ?agent_ref runtime =
  let carried =
    match Option.bind agent_ref (fun cell -> !cell) with
    | None -> []
    | Some agent -> Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent)
  in
  (* Builds every tool list of the attempt again and looks for an image model
     among all declared runtimes. The projection also notes its view in cells of
     the turn, so a cancelled caller waits until the worker has stopped writing
     them. *)
  Domain_pool_ref.submit_cpu_to_end_or_inline ~name:__FUNCTION__ (fun () ->
    let view = project ~runtime ~carried in
    { accepts_image_input =
        (match view.image_admission with
         | Keeper_tools_agent_core.Image_input_admitted -> true
         | Keeper_tools_agent_core.Image_input_unavailable -> false)
    ; tools = view.tools
    ; agent_core_tools = view.agent_core_tools
    ; loading_plan =
        Keeper_official_client_host.declared_plan
          ~on_demand:view.on_demand_tool_names
          ~result_bounds:view.result_bounds
    ; has_loader =
        (match view.listing with
         | Keeper_tools_agent_core.Listing _ -> true
         | Keeper_tools_agent_core.No_listing -> false)
    })
;;

let surface
      ~masc_tools_enabled
      ?project
      ?agent_ref
      ~tools
      ~agent_core_tools
      ~loading_plan
      (runtime : Runtime_instance.t)
  =
  match project with
  | Some project when masc_tools_enabled -> projected_surface project ?agent_ref runtime
  | Some _ ->
    { accepts_image_input = Runtime_agent.runtime_accepts_image_input ~runtime
    ; tools = []
    ; agent_core_tools = []
    ; loading_plan = Keeper_official_client_host.All_on_demand
    ; has_loader = false
    }
  | None ->
    { accepts_image_input = Runtime_agent.runtime_accepts_image_input ~runtime
    ; tools
    ; agent_core_tools =
        (match runtime.execution, agent_ref with
         | Runtime_execution.Agent_core _, Some agent_cell ->
           Keeper_agent_tool_surface.on_the_wire ~agent_cell ~built:agent_core_tools
         | Runtime_execution.Agent_core _, None
         | ( ( Runtime_execution.Codex_app_server _
             | Runtime_execution.Claude_code _
             | Runtime_execution.Acp _ )
           , (Some _ | None) ) -> agent_core_tools)
    ; loading_plan
    ; has_loader = false
    }
;;

let tools_enabled (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core _ | Runtime_execution.Codex_app_server _ -> true
  | Runtime_execution.Claude_code _ | Runtime_execution.Acp _ -> runtime.model.tools_support
;;

let has_tools surface (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core _ -> not (List.is_empty surface.agent_core_tools)
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> not (List.is_empty surface.tools)
;;

let account_request turn (runtime : Runtime_instance.t) =
  Keeper_walk_owner.account_request turn.walk_owner ~runtime_id:runtime.id
;;

let reads_submitted_media turn (runtime : Runtime_instance.t) =
  match
    Runtime_agent.decide_modality_reroute_for_runtime_candidates
      ~assigned:runtime
      ~candidates:[]
      ~checkpoint_messages:turn.checkpoint_messages
      ~initial_messages:turn.initial_messages
      turn.goal_blocks
  with
  | Runtime_agent.No_reroute_needed -> Ok ()
  | Runtime_agent.Reroute _ | Runtime_agent.No_capable_runtime _ ->
    Error
      "The admitted verifier slot cannot consume the submitted media; use another admitted slot"
;;

let check_verifier turn runtime =
  let suitable =
    match turn.output_contract, turn.input_source with
    | Tool_verdict, (Keeper_request_source.Keeper_history _ | Keeper_request_source.Sessionless _) ->
      let* () = Runtime_verifier_lane.verifier_runtime_admission runtime in
      reads_submitted_media turn runtime
    | Provider_default, Keeper_request_source.(Sessionless Completion_review) ->
      reads_submitted_media turn runtime
    | ( Provider_default
      , Keeper_request_source.(
          Keeper_history _ | Sessionless (Fork_snapshot | Patch_walk)) ) -> Ok ()
  in
  Result.map_error
    (fun detail ->
       Keeper_review_admission_error.core_error (Verifier_runtime_unsuitable { detail }))
    suitable
;;

let check_request_owner turn =
  if turn.binds_request_owner && turn.native_bound
  then
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig
            { field = "on_request_execution_ready"
            ; detail = "original-owned execution cannot replace a direct-native binding"
            }))
  else Ok ()
;;

let check_native ~native_runtime (runtime : Runtime_instance.t) =
  let resumes_here =
    match native_runtime, runtime.execution with
    | None, _ -> true
    | Some saved, Runtime_execution.Agent_core _ -> String.equal saved runtime.id
    | ( Some _
      , ( Runtime_execution.Codex_app_server _
        | Runtime_execution.Claude_code _
        | Runtime_execution.Acp _ ) ) -> false
  in
  if resumes_here
  then Ok ()
  else
    Error (Agent_core.Error.Internal "native recovery requires its saved Agent Core runtime")
;;

(* An official-client Gate or checkpoint continuation resumes the vendor
   session of one runtime. Check the resolved execution again at the adapter
   boundary even after selecting its retained id from the lane (#38402). The
   continuation's runtime id resolving to a non-official execution is a
   changed definition of that runtime, which no other candidate repairs. *)
let continuation ~continuation_runtime_id ~attempt_runtime_id ~checkpoint_owner =
  match continuation_runtime_id with
  | None -> Ok ()
  | Some expected_runtime_id when not (String.equal expected_runtime_id attempt_runtime_id) ->
    Error
      (Keeper_official_client_session_refusal.core_error
         Keeper_official_client_session_refusal.Continuation_on_other_runtime)
  | Some (_ : string) ->
    (match checkpoint_owner with
     | Runtime_execution.Official_client -> Ok ()
     | Runtime_execution.Masc_agent_core ->
       Error
         (Agent_core.Error.Internal
            "official-client continuation runtime no longer runs an official client"))
;;

let check turn ~allow_fallback ~native_runtime surface (runtime : Runtime_instance.t) =
  let* () = check_verifier turn runtime in
  let* () = check_request_owner turn in
  let* () = check_native ~native_runtime runtime in
  let* () =
    Keeper_native_posture.check_candidate
      ~allow_fallback
      ~base_path:turn.base_path
      ~keeper_name:turn.keeper_name
      ~request:(account_request turn runtime)
      ~required:turn.required_native_posture
      ~runtime_id:runtime.id
      runtime.execution
  in
  let* () =
    continuation
      ~continuation_runtime_id:turn.continuation_runtime_id
      ~attempt_runtime_id:runtime.id
      ~checkpoint_owner:(Runtime_execution.checkpoint_owner runtime.execution)
  in
  Keeper_required_tools.check_surface
    turn.tool_requirement
    ~runtime_id:runtime.id
    ~surface_enabled:(tools_enabled runtime)
    ~has_tools:(has_tools surface runtime)
  |> Result.map_error Keeper_required_tools.to_core_error
;;

(* A model that draws inside its own answer has to be asked for it. *)
let with_image_output runtime (config : Llm_provider.Provider_config.t) =
  match config.output_media with
  | Some _ -> config
  | None ->
    (match (Runtime_instance.effective_media_capabilities runtime).image_output with
     | Llm_provider.Capabilities.In_turn_openai_chat_modalities
     | Llm_provider.Capabilities.In_turn_gemini_modalities ->
       { config with
         output_media = Some Llm_provider.Provider_config.default_image_generation_options
       }
     | Llm_provider.Capabilities.No_image_output
     | Llm_provider.Capabilities.In_turn_openai_responses_tool
     | Llm_provider.Capabilities.In_turn_codex_item
     | Llm_provider.Capabilities.In_turn_acp_chunk
     | Llm_provider.Capabilities.Endpoint_images_api _ -> config)
;;

let for_contract output_contract config =
  match output_contract with
  | Provider_default -> config
  | Tool_verdict ->
    Keeper_structured_output_schema.anti_rationalization_reviewer_provider_config config
;;

let provider_config ?grant turn (runtime : Runtime_instance.t) sealed =
  let* config = Keeper_turn_account.authorize_api ?grant (account_request turn runtime) sealed in
  let* config =
    match turn.provider_config_transform with
    | None -> Ok config
    | Some transform -> transform config
  in
  let config =
    { (with_image_output runtime config) with
      admission_class = Standalone_lane.admission_class_of_caller turn.caller_lane
    }
    |> for_contract turn.output_contract
  in
  let* () =
    Keeper_required_tools.check_provider turn.tool_requirement ~runtime_id:runtime.id config
    |> Result.map_error Keeper_required_tools.to_core_error
  in
  let* () =
    Runtime_instance.validate_dispatch_credential ~provider_config:config runtime
    |> Result.map_error Runtime_instance.dispatch_credential_error_to_core_error
  in
  Ok config
;;
