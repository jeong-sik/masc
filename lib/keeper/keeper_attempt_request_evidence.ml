type attribution =
  { runtime_profile : string
    (** The lane attempt that assembled this request. A turn that failed over
        settles on a different runtime, and the record keeps both so a reader
        compares instead of assuming. *)
  ; schema_observation_scope : Schema_observation.scope option
  ; prompt_blocks : Turn_record.prompt_block list
  ; provider_content :
      ( Agent_core.Types.message list
      , Keeper_agent_prompt_metrics.attribution_gap )
      result
    (** The transmitted messages with the typed prompt-context carrier
        removed, or the typed reason there are none to report. A [result]
        rather than an [option]: "the projection never ran", "it ran and its
        output could not be classified", and "this lane resumed a session it
        does not hold" are different facts and the record says which. *)
  ; tools : Agent_core.Tool.t list
    (** The surface this request carried. On the Agent Core lane this comes
        from {!Keeper_agent_tool_surface.on_the_wire} rather than the list the
        turn was built with, because that lane sends a listing in place of the
        attached-service schemas and widens its own set mid-turn. On an
        official-client lane it is the list handed to the client, which the
        Claude lane narrows to [[]] when the target declares no tool
        support. *)
  }

type wire_evidence =
  { wire_observation : Turn_record.request_wire_observation
  ; wire_schema_observation_scope : Schema_observation.scope option
  ; serialized_observation :
      Llm_provider.Request_wire_observer.observation option
  ; wire_projected_messages : Agent_core.Types.message list option
  ; wire_ordinary_digest : Keeper_provider_input_snapshot.pending_ordinary_digest option
  ; wire_world_recall : Keeper_provider_input_snapshot.pending_world_recall option
  ; wire_system_prompt : string option
  ; wire_tools : Agent_core.Tool.t list
  }

type reply_request =
  { node_id : string
  ; provider_turn : int
  ; wire : Llm_provider.Request_wire_observer.observation
  }

let reply_request ~provider_turn ~(wire : Llm_provider.Request_wire_observer.observation)
    evidence =
  match evidence with
  | Request_observation.Recorded { requests; _ } ->
    (match List.filter
             (fun (request : Request_observation.provider_request) ->
                request.turn = provider_turn)
             requests with
     | [ { node_id; provenance; _ } ] ->
       (match provenance with
        | Some (Llm_provider.Completion_outcome.Serialized request) ->
          if request.body_bytes = wire.body_bytes
             && String.equal (Agent_core_sha256.to_hex request.body_sha256) wire.body_sha256
          then Some { node_id; provider_turn; wire }
          else None
        | Some (Not_serialized | Cache_reused _ | External_unobserved | Interrupted_unobserved)
        | None -> None)
     | [] | _ :: _ :: _ -> None)
  | Not_dispatched | No_durable_scope | No_matching_call | Read_failed _ -> None
;;

type projection =
  | Unprojected
  | Projected of
      (Agent_core.Types.message list, Keeper_agent_prompt_metrics.provenance_failure) result

type t =
  { projection : projection
  ; fleet_context : Keeper_fleet_context.t option
  ; attribution : attribution option
  ; wire_evidence : wire_evidence option
  }

let empty =
  { projection = Unprojected; fleet_context = None; attribution = None; wire_evidence = None }

let projection state = state.projection
let fleet_context state = state.fleet_context
let attribution state = state.attribution
let wire_evidence state = state.wire_evidence

let observe_projection ?fleet_context projection state = { state with projection; fleet_context }
let observe_attribution attribution state =
  { state with attribution = Some attribution }
let observe_wire wire_evidence state =
  { state with wire_evidence = Some wire_evidence }
