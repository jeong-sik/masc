module Message_indices = Set.Make (Int)
module Tool_names = Set.Make (String)

type composed =
  { history : Agent_core.Types.message list
  ; wire : Llm_provider.Types.message list
  }

(* Walks every message sent and encodes the media in them. *)
let resolved ~to_wire history =
  Keeper_message_measurement.offload_model_input_cpu (fun () ->
    Keeper_request_view.resolve_carried ~to_wire history)
  |> Result.map (fun wire -> { history; wire })
  |> Result.map_error (fun error -> Agent_core.Error.Media error)
;;

(* {1 What an attempt's requests share}

   A turn makes one request for each provider round, 62 and 83 of them in the
   two turns measured on live captures, over the same tens of thousands of
   messages. What one request works out about a message is kept for the next. *)

type attempt =
  { ctx : Keeper_attempt_context.try_provider_ctx
  ; state : Keeper_attempt_state.attempt_state
  ; agent_cell : Agent_core.Agent.t option ref
  ; provider_config : Llm_provider.Provider_config.t
  ; prefix_digest : string
        (* Of the system prompt and the tools, which stay for the attempt: the
           ledger compares two requests only under the same one. *)
  ; measure_message_bytes : Agent_core.Types.message -> int
  ; measure_wire_bytes : Agent_core.Types.message -> int option
  ; to_wire :
      Agent_core.Types.message
      -> (Llm_provider.Types.message, Agent_core.History.media_error) result
  ; addresses : Keeper_model_input_demotion.address_memo
  ; markers_base_path : string
        (* Empty for a Keeper that cannot open a marker again: nothing of its
           goes as one. *)
  ; finished_turn_results : Keeper_carried_range.finished_turn_results
  ; same_turn_result_as_pointer : string -> bool
  ; arguments : Keeper_finished_arguments.t option
  ; range : Keeper_request_range.reader
  ; anchor : Keeper_request_anchor.t
  ; report : Keeper_request_report.t
  }

(* The two walks over the declared tools, with a point between them where a
   cancelled turn can leave. *)
let declared_prefix (ctx : Keeper_attempt_context.try_provider_ctx) =
  let system_prompt = ctx.turn.system_prompt
  and tools = ctx.tools in
  Keeper_message_measurement.offload_model_input_cpu (fun () ->
    let reserved_bytes =
      Keeper_message_measurement.declared_request_reserve_bytes ~system_prompt ~tools
    in
    Eio_guard.fair_yield ();
    reserved_bytes, Keeper_model_input_ledger.prefix_digest ~system_prompt ~tools)
;;

let finished_arguments (ctx : Keeper_attempt_context.try_provider_ctx) ~markers_base_path =
  match ctx.turn_boundary, ctx.turn.argument_demotion_seed with
  | Keeper_carried_front.Turn_boundary { end_atom }, Some seed
    when end_atom > 0 && not (String.equal markers_base_path "") ->
    Some
      (Keeper_finished_arguments.create
         ~keeper_name:ctx.turn.keeper_name
         ~whole_when_unbound:"tool arguments"
         ~seed
         ~completed_before:end_atom
         ~replay_prefix:ctx.argument_replay_prefix)
  | ( (Keeper_carried_front.Turn_boundary _ | Keeper_carried_front.Turn_boundary_unknown _)
    , (Some _ | None) ) -> None
;;

let prepare
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~agent_cell
      ~media_store
      ~provider_config
  =
  let reserved_bytes, prefix_digest = declared_prefix ctx in
  (* The table of sizes belongs to the Keeper, so an attempt finds what the one
     before it measured. A Keeper the registry does not hold has none. *)
  let measure_message_bytes =
    Keeper_message_measurement_memo.measurer
      (Keeper_registry.message_sizes ~base_path:ctx.turn.base_path ctx.turn.keeper_name)
      Keeper_message_measurement.history_measurement
  in
  let reader_available =
    Result.is_ok (Keeper_recovery_transmission.require_reader ctx.tools)
  in
  let markers_base_path = if reader_available then ctx.turn.base_path else "" in
  let finished_turn_results =
    Keeper_carried_range.finished_turn_results_for ~reader_available
  in
  let arguments = finished_arguments ctx ~markers_base_path in
  (* Read here, on this fiber: the CPU pool asks for it. *)
  let pointer_tools =
    Tool_names.of_list (Keeper_tool_descriptor.same_turn_result_pointer_model_names ())
  in
  { ctx
  ; state
  ; agent_cell
  ; provider_config
  ; prefix_digest
  ; measure_message_bytes
  ; measure_wire_bytes =
      (* What this lane sends decides whether a marker is smaller than the
         result it stands for (RFC-0363 §3.1.2). *)
      Keeper_message_measurement.memoize_message_measurement
        (Keeper_model_input_wire_bytes.measurer ~config:provider_config)
  ; to_wire = Keeper_message_measurement.memoize_wire_message media_store
  ; addresses = Keeper_model_input_demotion.create_address_memo ()
  ; markers_base_path
  ; finished_turn_results
  ; same_turn_result_as_pointer = (fun name -> Tool_names.mem name pointer_tools)
  ; arguments
  ; range =
      Keeper_request_range.reader
        ctx
        ~state
        ~provider_config
        ~finished_turn_results
        ~markers_base_path
  ; anchor = Keeper_request_anchor.create ctx ~state
  ; report =
      Keeper_request_report.create
        ctx
        ~reserved_bytes
        ~measure_message_bytes
        ~reader_available
        ~arguments_by_reference:(Option.is_some arguments)
        ~finished_turn_results
  }
;;

(* {1 One request} *)

(* A provider round can load more tools, so each request reads the ones that
   go with it. *)
let tools_on_the_wire attempt =
  let tools =
    Keeper_agent_tool_surface.on_the_wire
      ~agent_cell:attempt.agent_cell
      ~built:attempt.ctx.tools
    |> Agent_core.Tool_set.of_list
    |> Agent_core.Tool_set.to_list
  in
  Schema_observation.surface ~site:Request_surface (fun () ->
    List.map (fun (tool : Agent_core.Tool.t) -> tool.schema) tools);
  List.map Agent_core.Tool.schema_to_json tools
;;

(* The images of turns that ended go as handles when the turn has the tool the
   handles name and its runtime reads images itself. Any other runtime leaves
   them to the request's media projection
   (RFC-tool-results-age-out-of-context, #48999). *)
let images_for (ctx : Keeper_attempt_context.try_provider_ctx) messages =
  match ctx.image_reader with
  | Keeper_model_input_image_handle.Image_reader_offered
    when Keeper_message_measurement.offload_model_input_cpu (fun () ->
           Keeper_turn_media.takes_images_directly ctx.runtime messages) ->
    Keeper_model_input_image_handle.Images_as_handles
  | Keeper_model_input_image_handle.Image_reader_offered
  | Keeper_model_input_image_handle.No_image_reader ->
    Keeper_model_input_image_handle.Every_image_as_pixels
;;

(* Writes files, so it stays on the fiber that owns the turn. A body the store
   refuses goes whole and is larger than planned; the range is a place and not
   a size, so the same atoms go. *)
let store_bodies attempt ~pending messages =
  let { Keeper_model_input_demotion.messages; reverted } =
    Keeper_model_input_demotion.materialize
      ~store:(Tool_blob_store.create ~base_path:attempt.ctx.turn.base_path)
      ~addresses:attempt.addresses
      ~pending
      messages
  in
  Keeper_request_report.bodies_not_stored attempt.report ~count:reverted;
  messages
;;

type chosen =
  { range : Keeper_request_range.t
  ; arguments : Keeper_model_input_demotion.completed_arguments option
  ; images : Keeper_model_input_image_handle.policy
  }

let view attempt ~chosen ~tools messages =
  let { ctx; state; measure_message_bytes; measure_wire_bytes; _ } = attempt in
  let { range; arguments; images } = chosen in
  Keeper_request_view.request_view
    ?continuity:(Keeper_turn_continuity.input_continuity ctx.request_input)
    ?compaction_anchor:(Keeper_attempt_state.carried_anchor state)
    ?completed_arguments:arguments
    ?past_max_context:range.past_max_context
    ?held_window:range.held_window
    ~finished_turn_results:attempt.finished_turn_results
    ~images
    ?this_turn_start:ctx.this_turn_start
    ~same_turn_result_as_pointer:attempt.same_turn_result_as_pointer
    ~in_turn_demotion:!(state.in_turn_demotion)
    ~dropped_current_turn_atoms:(Message_indices.elements !(state.dropped_current_turn_atoms))
    ~tools
    ~provider_config:attempt.provider_config
    ~measure_message_bytes
    ~measure_wire_bytes
    ~front:range.front
    ~accepted:range.accepted
    ~history_digest_at:(Runtime_model_input_tail_window.opening_digest range.openings)
    ~first_message:(Keeper_turn_history.front_first_message ctx.turn.history_front)
    ~current_turn_results:!(state.current_turn_results)
    ~base_path:attempt.markers_base_path
    ~turn_boundary:ctx.turn_boundary
    ~materialize:(store_bodies attempt)
    ~prepare_request_media:ctx.prepare_request_media
    ~to_wire:attempt.to_wire
    messages
;;

(* The same request with every result in it as a marker, to see whether that
   makes it smaller. Asked only after a refusal. *)
let demoted attempt ~chosen ~arguments ~(refused : Keeper_carried_range.composed) messages () =
  let { ctx; state; measure_message_bytes; measure_wire_bytes; _ } = attempt in
  let { range; images; arguments = _ } = chosen in
  Keeper_message_measurement.offload_model_input_cpu (fun () ->
    let demoted =
      Keeper_carried_range.compose_carried_model_input
        ?continuity:(Keeper_turn_continuity.input_continuity ctx.request_input)
        ?compaction_anchor:(Keeper_attempt_state.carried_anchor state)
        ?completed_arguments:arguments
        ?past_max_context:range.past_max_context
        ?held_window:range.held_window
        ~images
        ?this_turn_start:ctx.this_turn_start
        ~same_turn_result_as_pointer:attempt.same_turn_result_as_pointer
        ~measure_message_bytes
        ~measure_wire_bytes
        ~front:range.front
        ~accepted:range.accepted
        ~history_digest_at:(Runtime_model_input_tail_window.opening_digest range.openings)
        ~first_message:(Keeper_turn_history.front_first_message ctx.turn.history_front)
        ~current_turn_results:
          (Current_turn_demoted { refused_atom_count = refused.history_atom_count })
        ~base_path:attempt.markers_base_path
        ~turn_boundary:ctx.turn_boundary
        messages
    in
    Keeper_carried_range.current_turn_demotion ~refused ~demoted)
;;

let observe_window (ctx : Keeper_attempt_context.try_provider_ctx) ~openings projection =
  Option.iter
    (fun observe ->
       Option.iter
         (observe ~measurement:Turn_record.Wire_shape)
         (Runtime_model_input_tail_window.observe openings projection))
    ctx.turn.on_model_input_window_observation
;;

(* Taken before the request goes out, so that a [Reset] the turn log gains later
   lies past the end read here. *)
let request_start (ctx : Keeper_attempt_context.try_provider_ctx) ~openings ~first_atom =
  Option.map
    (fun trace_id ->
       let place = Keeper_request_start.place openings ~first_atom in
       Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         Keeper_request_start.of_request
           ~config:(Workspace.default_config ctx.turn.base_path)
           ~keeper_name:ctx.turn.keeper_name
           ~trace_id
           ~sends_from:(Keeper_request_start.From_message place)))
    (Keeper_turn_continuity.input_trace_id ctx.request_input)
;;

(* The range is chosen in the history's own messages, and what the wire sees is
   made from the chosen part alone: a dialect can delete a whole message, and a
   place measured on one runtime has to name the same atom on another. *)
let compose attempt messages =
  let open Result.Syntax in
  let { ctx; state; _ } = attempt in
  state.request_start := None;
  let tools = tools_on_the_wire attempt in
  let arguments =
    Option.bind attempt.arguments (fun finished ->
      Keeper_finished_arguments.for_request finished messages)
  in
  let range = Keeper_request_range.read attempt.range messages in
  let chosen = { range; arguments; images = images_for ctx messages } in
  state.last_history_messages := Some messages;
  state.last_input_limit := Option.map Llm_provider.Input_budget.to_int range.input_limit;
  let current_turn_results = !(state.current_turn_results) in
  let* view =
    Keeper_request_anchor.carry
      attempt.anchor
      ~range
      ~compose:(fun () -> view attempt ~chosen ~tools messages)
      messages
  in
  let composed = view.composed in
  state.last_composed_bytes := Some composed.transmitted_bytes;
  ctx.on_request_composed ~transmitted_bytes:composed.transmitted_bytes;
  (* A result the store refused can change what a signed reasoning block was
     signed over, so a request can send fewer references than were bound. A
     request that answers a refusal binds a set of its own. *)
  (match !(state.in_turn_demotion) with
   | No_in_turn_demotion ->
     Option.iter
       (fun finished -> Keeper_finished_arguments.narrow_to finished view.completed_arguments)
       attempt.arguments
   | Demote_closed_current_turn_tools _ | Demote_and_preview_closed_current_turn_tools _ -> ());
  state.current_turn_demotion
  := Some (demoted attempt ~chosen ~arguments:view.completed_arguments ~refused:composed messages);
  Keeper_request_report.composed
    attempt.report
    ~messages
    ~current_turn_results
    ~range:attempt.range
    view;
  (* A history the dialect declines still goes to the backend, which declines
     it again with the typed error the turn's failure route reads. *)
  let carried = Result.value view.transmitted ~default:view.projected_carried in
  if Result.is_ok view.transmitted
  then observe_window ctx ~openings:range.openings composed.projection;
  let sent =
    match ctx.turn.model_input_projection with
    | None -> Ok carried
    | Some project -> project carried
  in
  state.last_request
  := Some
       (Keeper_request_record.of_request
          ctx
          ~prefix_digest:attempt.prefix_digest
          ~measure_message_bytes:attempt.measure_message_bytes
          ~range
          ~view
          ~opening:state.rollover.opening
          ~sent:(Result.value sent ~default:view.projected_carried));
  if Result.is_ok view.transmitted && Result.is_ok sent
  then
    state.request_start
    := request_start
         ctx
         ~openings:range.openings
         ~first_atom:composed.projection.dropped_atoms;
  let* history = sent in
  resolved ~to_wire:attempt.to_wire history
;;

(* A sessionless input carries what its caller gave and nothing of a Keeper. *)
let compose_sessionless (ctx : Keeper_attempt_context.try_provider_ctx) ~media_store messages =
  let open Result.Syntax in
  let* history =
    match ctx.turn.model_input_projection with
    | None -> Ok messages
    | Some project -> project messages
  in
  resolved ~to_wire:(Agent_core.History.to_wire_message media_store) history
;;

let composer
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~agent_cell
      ~media_store
      ~provider_config
  =
  match ctx.request_input with
  | Keeper_turn_continuity.Sessionless _ -> compose_sessionless ctx ~media_store
  | Keeper_turn_continuity.Keeper_history _ ->
    compose (prepare ctx ~state ~agent_cell ~media_store ~provider_config)
;;
