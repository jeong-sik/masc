module Evidence = Keeper_attempt_request_evidence
module Acc = Keeper_run_tools_hook_accumulator

type reply =
  { runtime_id : string
  ; attempt : int
  ; node_id : string
  ; provider_turn : int
  ; wire : Llm_provider.Request_wire_observer.observation
  }

type t =
  { config : Workspace.config
  ; keeper_name : string
  ; trace_id : Keeper_id.Trace_id.t
  ; keeper_turn_id : int
  ; accumulator : Keeper_run_tools_hook_accumulator.hook_accumulator
  ; built_tools : Agent_core.Tool.t list
  ; agent_cell : Agent_core.Agent.t option ref
  ; (* One runtime's requests. *)
    mutable runtime_attempt : Keeper_turn_driver.runtime_attempt option
  ; mutable evidence : Evidence.t
  ; mutable reply : reply option
  ; (* The whole turn's. *)
    mutable window : Turn_record.model_input_window option
  ; mutable answered_start : Turn_record.response_observed_model_input option
  ; mutable refused_start : Turn_record.refused_model_input option
  ; mutable journal_rev : Request_observation.t list
  ; (* What the next request is compared with. Each row names its runtime, so a
       change of runtime between two requests stays visible in the rows. *)
    mutable previous : Keeper_projection_change.previous_request
  ; (* Apart from [previous]: a request left undigested breaks the pair the next
       row compares, not the digest of a message that did not change. *)
    digests : Keeper_projection_change.digest_memo
  ; (* The parts of one attribution, measured once for the receipt and the
       record. *)
    mutable measured :
      (Evidence.attribution
       * (Turn_record.input_component_id * Keeper_agent_prompt_metrics.prompt_segment_metrics) list)
        option
  }

let create
      ~config
      ~keeper_name
      ~trace_id
      ~keeper_turn_id
      ~accumulator
      ~built_tools
      ~agent_cell
  =
  { config
  ; keeper_name
  ; trace_id
  ; keeper_turn_id
  ; accumulator
  ; built_tools
  ; agent_cell
  ; runtime_attempt = None
  ; evidence = Evidence.empty
  ; reply = None
  ; window = None
  ; answered_start = None
  ; refused_start = None
  ; journal_rev = []
  ; previous = Keeper_projection_change.No_request_yet
  ; digests = Keeper_projection_change.create_digest_memo ()
  ; measured = None
  }
;;

let begin_attempt t attempt =
  t.runtime_attempt <- Some attempt;
  t.evidence <- Evidence.empty;
  t.reply <- None;
  (* A fallback can need the previous assembly to project the admitted
     source again. Its new handoff cannot inherit the previous one's bytes. *)
  Acc.clear_request_capture t.accumulator;
  t.accumulator.injected_context_bytes <- None;
  t.accumulator.issued_prompt_id <- None;
  t.accumulator.issued_ordinary_digest <- None
;;

let checkpoint_owner t =
  Option.map
    (fun (attempt : Keeper_turn_driver.runtime_attempt) -> attempt.checkpoint_owner)
    t.runtime_attempt
;;

let prompt_context_presence_for_owner
      ~(checkpoint_owner : Runtime_execution.checkpoint_owner option)
      (assembly : Keeper_context_assembly.t option)
  : Keeper_context_assembly.split_request_context_presence
  =
  match assembly with
  | None -> { system_context_present = false; outside_context_present = false }
  | Some assembly ->
    (match checkpoint_owner with
     | Some Runtime_execution.Official_client ->
       { system_context_present =
           Option.is_some (Keeper_official_client_host.transmitted_carrier_receipt assembly)
       ; outside_context_present = false
       }
     | Some Runtime_execution.Masc_agent_core | None ->
       Keeper_context_assembly.split_request_context_presence assembly)
;;

(* A request's messages without the turn's own context, which is measured
   apart. *)
type input_stage = Projection | Handoff

let conversation t ~stage ~checkpoint_owner ?fleet_context messages =
  let presence =
    prompt_context_presence_for_owner
      ~checkpoint_owner
      t.accumulator.extra_system_context_assembly
  in
  let outside_context_present =
    match fleet_context with
    | None -> presence.outside_context_present
    | Some fleet_context -> Keeper_fleet_context.outside_present fleet_context
  in
  let prompt_context_present = presence.system_context_present in
  match stage with
  | Projection ->
    Keeper_agent_prompt_metrics.provider_content_of_transmitted
      ~outside_context_present ~prompt_context_present ~messages
  | Handoff ->
    Keeper_agent_prompt_metrics.inspect_transmitted
      ~outside_context_present ~prompt_context_present ~messages
    |> Result.map (fun (input : Keeper_agent_prompt_metrics.transmitted_input) ->
      t.accumulator.injected_context_bytes <- input.context_bytes;
      input.conversation)
;;

let without_repeated_fleet_list t messages =
  match t.runtime_attempt, t.accumulator.extra_system_context_assembly with
  | Some attempt, Some assembly
    when attempt.checkpoint_owner = Runtime_execution.Masc_agent_core
         && attempt.retains_outside_in_history
         && not (Keeper_context_assembly.has_connector_personal_memory assembly) ->
    Keeper_fleet_context.project ~assembly messages
  | (Some _ | None), (Some _ | None) -> messages, None
;;

let project t (source : Keeper_history_projection.t) messages =
  Acc.clear_request_capture t.accumulator;
  t.accumulator.injected_context_bytes <- None;
  match source messages with
  | Error _ as error ->
    t.evidence <- Evidence.observe_projection Evidence.Unprojected t.evidence;
    error
  | Ok messages ->
    let messages, fleet_context = without_repeated_fleet_list t messages in
    let conversation =
      conversation t ~stage:Projection ~checkpoint_owner:(checkpoint_owner t) ?fleet_context messages
    in
    t.evidence
    <- Evidence.observe_projection ?fleet_context (Evidence.Projected conversation) t.evidence;
    (match conversation with
     | Ok _ -> ()
     | Error failure ->
       Log.Keeper.warn
         "turn input composition unavailable: keeper=%s trace=%s reason=%s"
         t.keeper_name
         (Keeper_id.Trace_id.to_string t.trace_id)
         (Keeper_agent_prompt_metrics.provenance_failure_summary failure));
    Ok messages
;;

let attribute t ~runtime_id ~prompt_blocks ~tools provider_content =
  t.evidence
  <- Evidence.observe_attribution
       { runtime_profile = runtime_id
       ; schema_observation_scope = Schema_observation.current_scope ()
       ; prompt_id = t.accumulator.issued_prompt_id
       ; prompt_blocks
       ; provider_content
       ; tools
       }
       t.evidence
;;

let unresolved failure = Keeper_agent_prompt_metrics.Input_provenance_unresolved failure

(* Retained results and unread notices join the messages after [project], so the
   final list is read again. A request that [project] could not read is not. *)
let attribute_sent t ~runtime_id ~tools projected_messages =
  let fleet_context = Evidence.fleet_context t.evidence in
  let sent =
    match Evidence.projection t.evidence, projected_messages with
    | Evidence.Projected (Ok _), Some messages ->
      Some
        (conversation
           t
           ~stage:Handoff
           ~checkpoint_owner:(Some Runtime_execution.Masc_agent_core)
           ?fleet_context
           messages)
    | Evidence.Projected (Error _ as failure), (Some _ | None) -> Some failure
    | Evidence.Projected (Ok _), None | Evidence.Unprojected, (Some _ | None) -> None
  in
  Option.iter
    (fun sent ->
       attribute
         t
         ~runtime_id
         ~prompt_blocks:
           (match fleet_context with
            | None -> t.accumulator.prompt_blocks
            | Some fleet_context ->
              Keeper_fleet_context.prompt_blocks fleet_context t.accumulator.prompt_blocks)
         ~tools
         (Result.map_error unresolved sent))
    sent
;;

(* A request that carried a connector person's memory is not kept whole. *)
let keep_body t ~runtime_id ~body_bytes
      ~(serialized : Llm_provider.Request_wire_observer.observation option)
      ~tools projected_messages =
  let accumulator = t.accumulator in
  let assembly = accumulator.extra_system_context_assembly in
  let messages =
    if Option.exists Keeper_context_assembly.has_connector_personal_memory assembly
    then None
    else projected_messages
  in
  let wire_system_prompt =
    Option.bind assembly (fun (assembly : Keeper_context_assembly.t) ->
      Option.map
        (fun (issued : Keeper_context_assembly.system_prompt) -> issued.text)
        assembly.system_prompt)
  in
  (match t.runtime_attempt, serialized, messages with
   | Some attempt, Some wire, Some messages
     when String.equal attempt.runtime_id runtime_id && wire.body_bytes = body_bytes ->
     (match attempt.checkpoint_owner, attempt.usage_report with
      | Masc_agent_core, Each_agent_core_response ->
        let observe_first =
          match wire_system_prompt with
          | None -> Keeper_request_prefix.unpaired
          | Some system_prompt ->
            let turn_ref =
              Ids.Turn_ref.make ~trace_id:(Keeper_id.Trace_id.to_string t.trace_id)
                ~absolute_turn:t.keeper_turn_id
            in
            Keeper_request_prefix.observe ~config:t.config ~keeper:t.keeper_name
              ~runtime_id ~turn_ref ~system_prompt ~messages ~tools
        in
        Acc.prepare_request_capture accumulator ~observe_first
          ~runtime_attempt:(attempt.routing_run_id, runtime_id, attempt.lane_attempt_index) wire
      | Official_client, (Each_agent_core_response | Client_usage_stream)
      | Masc_agent_core, Client_usage_stream -> ())
   | (Some _ | None), (Some _ | None), (Some _ | None) -> ());
  let bound issued bind =
    match issued, messages with
    | Some issued, Some messages -> bind issued messages
    | (Some _ | None), (Some _ | None) -> None
  in
  let fleet_context = Evidence.fleet_context t.evidence in
  t.evidence
  <- Evidence.observe_wire
       { wire_observation = { runtime_profile = runtime_id; body_bytes }
       ; wire_schema_observation_scope = Schema_observation.current_scope ()
       ; serialized_observation = serialized
       ; wire_projected_messages = messages
       (* Capture the receipt now, while it names the preparation this
          serialization used. A retry can replace it before save_input. *)
       ; wire_prompt_id =
           (match t.runtime_attempt, serialized with
            | Some attempt, Some wire
              when String.equal attempt.runtime_id runtime_id && wire.body_bytes = body_bytes ->
              accumulator.issued_prompt_id
            | Some _, _ | None, _ -> None)
       ; wire_ordinary_digest =
           bound accumulator.issued_ordinary_digest (fun (outside_text, proof) messages ->
             Keeper_provider_input_snapshot.bind_ordinary_digest
               ?fleet_context
               ~outside_text
               proof
               messages)
       ; wire_system_prompt
       ; wire_tools = tools
       }
       t.evidence
;;

(* The conversation is compared and not the final list: the turn's own context
   and retained results can sit at the tail before later history is appended,
   and would read as a change. *)
let compare_with_previous t ~runtime_id ~tools =
  t.previous
  <- (match Evidence.projection t.evidence with
      | Evidence.Projected (Ok messages) when Keeper_wire_capture.enabled () ->
        Keeper_wire_capture.capture_request_projection_change
          ~masc_root:(Workspace.masc_dir t.config)
          ~keeper_name:t.keeper_name
          ~turn_id:t.keeper_turn_id
          ~agent_core_turn:t.accumulator.current_turn
          ~trace_id:t.trace_id
          ~runtime_profile:runtime_id
          ~memo:t.digests
          ~previous:t.previous
          ~tools
          ~messages
      | Evidence.Projected (Ok _ | Error _) | Evidence.Unprojected ->
        Keeper_projection_change.Request_not_digested)
;;

let note_sent t ~runtime_id ~body_bytes ~serialized ~projected_messages =
  Acc.clear_request_capture t.accumulator;
  t.accumulator.injected_context_bytes <- None;
  Keeper_request_wire_observation.record ~keeper_name:t.keeper_name ~runtime_id ~body_bytes;
  let tools =
    Keeper_agent_tool_surface.on_the_wire ~agent_cell:t.agent_cell ~built:t.built_tools
  in
  attribute_sent t ~runtime_id ~tools projected_messages;
  keep_body t ~runtime_id ~body_bytes ~serialized ~tools projected_messages;
  compare_with_previous t ~runtime_id ~tools
;;

let note_handed_to_client t ~runtime_id ~tools ~transmitted =
  Acc.clear_request_capture t.accumulator;
  t.accumulator.injected_context_bytes <- None;
  t.previous <- Keeper_projection_change.Request_not_digested;
  attribute
    t
    ~runtime_id
    ~prompt_blocks:t.accumulator.prompt_blocks
    ~tools
    (match transmitted with
     | Keeper_official_client_host.Held_by_client_session ->
       Error Keeper_agent_prompt_metrics.Client_session_holds_input
     | Keeper_official_client_host.Whole_input_transmitted messages ->
       conversation t ~stage:Handoff ~checkpoint_owner:(Some Runtime_execution.Official_client) messages
       |> Result.map_error unresolved)
;;

let note_journal t observation = t.journal_rev <- observation :: t.journal_rev

let note_window t ~measurement (observation : Runtime_model_input_tail_window.window_observation) =
  t.window
  <- Some
       { transmitted_atoms = observation.transmitted_atoms
       ; measurement
       ; model_input_front = observation.model_input_front
       }
;;

let note_answered_start t start = t.answered_start <- Some start
let note_refused_start t start = t.refused_start <- Some start

let note_reply t ~runtime_id ~attempt ~node_id ~provider_turn ~wire =
  t.reply <- Some { runtime_id; attempt; node_id; provider_turn; wire }
;;

let in_scope scope f =
  match scope with
  | None -> f ()
  | Some scope -> Schema_observation.with_scope scope f
;;

(* The final input can hold a large retained result, so it is measured off the
   turn's domain. *)
let segments t (attribution : Evidence.attribution) input_messages =
  match t.measured with
  | Some (measured, segments) when measured == attribution -> segments
  | Some _ | None ->
    let measure () =
      Schema_observation.with_site Final_attribution_bytes (fun () ->
        Keeper_agent_prompt_metrics.build_ctx_segments
          ~prompt_blocks:attribution.prompt_blocks
          ~tools:attribution.tools
          ~input_messages)
    in
    let segments =
      in_scope attribution.schema_observation_scope (fun () ->
        Domain_pool_ref.submit_cpu_or_inline
          ~name:__FUNCTION__
          (Schema_observation.capture measure))
    in
    t.measured <- Some (attribution, segments);
    segments
;;

let attribution t =
  match Evidence.attribution t.evidence with
  | None ->
    Keeper_agent_prompt_metrics.Not_measured Keeper_agent_prompt_metrics.Dispatch_not_reached
  | Some { provider_content = Error gap; _ } -> Keeper_agent_prompt_metrics.Not_measured gap
  | Some ({ provider_content = Ok messages; _ } as attribution) ->
    Keeper_agent_prompt_metrics.Attributed
      { runtime_profile = attribution.runtime_profile
      ; segments = segments t attribution messages
      }
;;

let input_components t =
  match attribution t with
  | Keeper_agent_prompt_metrics.Not_measured _ -> None
  | Keeper_agent_prompt_metrics.Attributed { segments; runtime_profile = _ } ->
    Some
      (List.map
         (fun (component, (segment : Keeper_agent_prompt_metrics.prompt_segment_metrics)) ->
            { Turn_record.component; bytes = segment.bytes })
         segments)
;;

let prompt_link t ~runtime_profile =
  let receipt =
    match t.runtime_attempt with
    | Some attempt when String.equal attempt.runtime_id runtime_profile ->
      (match attempt.checkpoint_owner with
       | Runtime_execution.Masc_agent_core ->
         Option.bind (Evidence.wire_evidence t.evidence) (fun wire ->
           wire.wire_prompt_id)
       | Runtime_execution.Official_client ->
         Option.bind (Evidence.attribution t.evidence) (fun sent ->
           if String.equal sent.runtime_profile runtime_profile then sent.prompt_id
           else None))
    | Some _ | None -> None
  in
  Prompt_capture_link.of_receipt receipt
;;

let prompt_blocks t =
  match Evidence.attribution t.evidence with
  | Some attribution -> attribution.prompt_blocks
  | None -> t.accumulator.prompt_blocks
;;

let wire_observation t =
  Option.map
    (fun (evidence : Evidence.wire_evidence) -> evidence.wire_observation)
    (Evidence.wire_evidence t.evidence)
;;

let model_input_window t = t.window
let answered_start t = t.answered_start
let refused_start t = t.refused_start
let journal t = List.rev t.journal_rev

(* The schema as the provider reads it; parameters derived for storage are not
   in it. *)
let tool_surface_entry (tool : Agent_core.Tool.t) =
  { Turn_record.name = tool.schema.name
  ; schema_bytes =
      Schema_observation.measure ~site:Final_attribution_bytes ~schema:tool.schema (fun () ->
        Agent_core.Base.Tool.wire_bytes_of_schema tool.schema)
  }
;;

let save_tool_surface t =
  Option.bind (Evidence.attribution t.evidence) (fun (attribution : Evidence.attribution) ->
    let entries =
      in_scope attribution.schema_observation_scope (fun () ->
        List.map tool_surface_entry attribution.tools)
    in
    match
      Tool_blob_store.put_durable
        (Tool_blob_store.create ~base_path:t.config.base_path)
        ~bytes:(Yojson.Safe.to_string (Turn_record.tool_surface_to_json entries))
        ~mime:"application/json"
    with
    | reference -> Some (Tool_output.encode_for_agent_core (Tool_output.Stored reference))
    | exception (Sys_error _ | Unix.Unix_error _ | Eio.Io _ as exn) ->
      Log.Keeper.warn
        ~keeper_name:t.keeper_name
        "tool surface blob omitted from turn record: %s"
        (Printexc.to_string exn);
      None)
;;

type visible_reply =
  { runtime_id : string
  ; lane_attempt : int option
  ; provider_turn : int
  }

(* Equal bytes on another request do not name this one, so the serialization
   observation has to be the same value. *)
let node_of_reply t (visible_reply : visible_reply option) wire =
  match visible_reply, t.reply with
  | Some visible, Some reply
    when String.equal visible.runtime_id reply.runtime_id
         && Option.equal Int.equal visible.lane_attempt (Some reply.attempt)
         && Int.equal visible.provider_turn reply.provider_turn
         && reply.wire == wire -> Some reply.node_id
  | (Some _ | None), (Some _ | None) -> None
;;

let save_input t visible_reply =
  match Evidence.wire_evidence t.evidence with
  | Some
      { serialized_observation = Some wire
      ; wire_projected_messages = Some messages
      ; wire_system_prompt = Some system_prompt
      ; wire_observation
      ; wire_schema_observation_scope
      ; wire_ordinary_digest
      ; wire_prompt_id
      ; wire_tools
      } ->
    let reply_request_node_id = node_of_reply t visible_reply wire in
    let reservation = Acc.take_response_capture t.accumulator in
    let saved =
      in_scope wire_schema_observation_scope (fun () ->
        let prompt_link = match wire_prompt_id with
          | Some id -> Keeper_provider_input_snapshot.Prompt_receipt id
          | None -> Keeper_provider_input_snapshot.No_prompt_receipt
        in
        Keeper_provider_input_snapshot.write_with_reservation ~prompt_link reservation
          ~config:t.config
          ~keeper:t.keeper_name
          ~trace_id:(Keeper_id.Trace_id.to_string t.trace_id)
          ~absolute_turn:t.keeper_turn_id
          ~runtime_profile:wire_observation.runtime_profile
          ~wire
          ~reply_request_node_id
          ~automatic_memory_digest:wire_ordinary_digest
          ~system_prompt
          ~messages
          ~tools:wire_tools)
    in
    (match reply_request_node_id, saved with
     | Some _, Some id -> Keeper_reply_capture.Captured id
     | Some _, None -> Keeper_reply_capture.Storage_failed
     | None, (Some _ | None) -> Keeper_reply_capture.Unobserved)
  | Some { serialized_observation = None; _ }
  | Some { wire_projected_messages = None; _ }
  | Some { wire_system_prompt = None; _ }
  | None -> Keeper_reply_capture.Unobserved
;;
