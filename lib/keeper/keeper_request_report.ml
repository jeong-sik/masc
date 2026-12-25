type once = { mutable said : bool }

let once () = { said = false }

let first_time once say =
  if not once.said
  then (
    once.said <- true;
    say ())
;;

type t =
  { ctx : Keeper_attempt_context.try_provider_ctx
  ; reserved_bytes : int
  ; measure_message_bytes : Agent_core.Types.message -> int
  ; finished_turn_results : string
  ; bodies : once
  ; arguments : once
  ; declined : once
  ; first_request : once
  ; dropped_front : once
  }

let create
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~reserved_bytes
      ~measure_message_bytes
      ~reader_available
      ~arguments_by_reference
      ~finished_turn_results
  =
  let finished_turn_results =
    Keeper_carried_range.finished_turn_results_to_string finished_turn_results
  in
  Log.Keeper.info
    ~keeper_name:ctx.turn.keeper_name
    "model input references runtime=%s context_owner=agent_core turn_boundary=%s \
     blob_reader_available=%b argument_references_enabled=%b finished_turn_results=%s"
    ctx.runtime.id
    (Keeper_carried_front.turn_start_to_string ctx.turn_boundary)
    reader_available
    arguments_by_reference
    finished_turn_results;
  { ctx
  ; reserved_bytes
  ; measure_message_bytes
  ; finished_turn_results
  ; bodies = once ()
  ; arguments = once ()
  ; declined = once ()
  ; first_request = once ()
  ; dropped_front = once ()
  }
;;

let keeper_name t = t.ctx.turn.keeper_name

let bodies_not_stored t ~count =
  if count > 0
  then
    first_time t.bodies (fun () ->
      Log.Keeper.warn
        ~keeper_name:(keeper_name t)
        "model input kept original tool bodies after externalization failure: count=%d"
        count)
;;

let arguments_kept t =
  first_time t.arguments (fun () ->
    Log.Keeper.info
      ~keeper_name:(keeper_name t)
      "model input kept tool argument prefix to preserve signed reasoning replay")
;;

let plan t ~messages (composed : Keeper_carried_range.composed) =
  let cost = composed.plan_cost in
  let pending = List.length composed.planned.pending in
  if cost.planned_messages > 0 || cost.skipped_messages > 0 || pending > 0
  then
    Log.Keeper.info
      ~keeper_name:(keeper_name t)
      "model_input_plan runtime=%s duration_ms=%.3f compositions=%d planned_messages=%d \
       skipped_messages=%d pending=%d history_messages=%d history_atoms=%d first_atom=%d"
      t.ctx.runtime.id
      cost.plan_ms
      cost.compositions
      cost.planned_messages
      cost.skipped_messages
      pending
      (List.length messages)
      composed.history_atom_count
      composed.projection.dropped_atoms
;;

let declined t error =
  first_time t.declined (fun () ->
    Log.Keeper.warn
      "%s: reasoning projection declined over the carried range; the backend refuses the \
       request: %s"
      (keeper_name t)
      (Agent_core.Llm_provider.Reasoning_history_projection.error_to_string error))
;;

let first_request t ~messages ~current_turn_results ~range (view : Keeper_request_view.request_view) =
  first_time t.first_request (fun () ->
    let composed = view.composed in
    let transmitted_bytes =
      Keeper_message_measurement.offload_model_input_cpu (fun () ->
        List.fold_left
          (fun sum message -> sum + t.measure_message_bytes message)
          0
          view.projected_carried)
    in
    let status, sent =
      match view.transmitted with
      | Ok sent -> "history_projection_prepared", sent
      | Error _ -> "history_projection_declined", view.projected_carried
    in
    let first_atom = composed.projection.dropped_atoms in
    let atom_count = composed.history_atom_count in
    let origin = Keeper_carried_front.origin_to_string composed.origin in
    let current_turn_results =
      Keeper_carried_range.current_turn_results_to_string current_turn_results
    in
    Keeper_attempt_context.emit_runtime_manifest
      t.ctx
      ~status
      ~decision:
        (`Assoc
            [ "scope", `String "first_request_projection_in_provider_attempt_not_delivery"
            ; "source_message_count", `Int (List.length messages)
            ; "projected_message_count", `Int (List.length sent)
            ; "history_atom_count", `Int atom_count
            ; "first_atom", `Int first_atom
            ; "origin", `String origin
            ; "projected_bytes", `Int transmitted_bytes
            ; "reserved_bytes", `Int t.reserved_bytes
            ; "current_turn_results", `String current_turn_results
            ; "finished_turn_results", `String t.finished_turn_results
            ])
      Keeper_runtime_manifest.History_projection_observed;
    Log.Keeper.info
      ~keeper_name:(keeper_name t)
      "model input carried range runtime=%s origin=%s first_atom=%d atoms=%d/%d \
       transmitted_bytes=%d reserved_bytes=%d current_turn_results=%s \
       finished_turn_results=%s working_state_read_end=%s anchor_ahead=%b"
      t.ctx.runtime.id
      origin
      first_atom
      (atom_count - first_atom)
      atom_count
      transmitted_bytes
      t.reserved_bytes
      current_turn_results
      t.finished_turn_results
      (match composed.working_state with
       | Some { read_end; text = _ } -> string_of_int read_end
       | None -> "none")
      composed.anchor_ahead;
    (* Part of why the range started where it did. *)
    Keeper_request_range.warn_unread_records range)
;;

let dropped_front t (composed : Keeper_carried_range.composed) =
  Option.iter
    (fun (seed, reason) ->
       first_time t.dropped_front (fun () ->
         Log.Keeper.warn
           ~keeper_name:(keeper_name t)
           "model input carried range dropped its front runtime=%s seed=%s reason=%s \
            history_atoms=%d: the history does not open that atom with the same message, and \
            the request starts over"
           t.ctx.runtime.id
           (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json seed))
           (Keeper_carried_front.dropped_front_to_string reason)
           composed.history_atom_count))
    composed.outlived_seed
;;

let composed t ~messages ~current_turn_results ~range (view : Keeper_request_view.request_view) =
  if view.argument_prefix_protected then arguments_kept t;
  plan t ~messages view.composed;
  Keeper_carried_front.warn_if_origin_is_unknown_start
    ~keeper_name:(keeper_name t)
    view.composed.origin;
  Result.iter_error (declined t) view.transmitted;
  first_request t ~messages ~current_turn_results ~range view;
  dropped_front t view.composed
;;
