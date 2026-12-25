module Message_indices = Set.Make (Int)

module Same_turn_result_tool_names = Set.Make (String)

(* Where the next request's range starts (RFC keeper-context-window-in-tokens
   §10.3, §10.4). The candidate's working ledger answers only while this
   request's history still opens its front and newest atom with the
   messages it recorded; one that does not is dropped here, where the
   mismatch is first seen, and is returned so the caller can say so. The
   observed table entry is checked independently before being removed. Kept
   instead, its front would be dropped by [Keeper_carried_front.for_history]
   on every request while its stale blocks and front still answered the
   refusal path, which then retried the whole history without end. The cold
   seed is read only when no ledger answers. *)
let carried_front ~ledger ~keeper_name ~runtime_id ~session_id ~openings ~after_refusal ~cold =
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let after_refusal =
    Option.bind after_refusal (fun seed ->
      match Keeper_carried_front.for_history ~digest_at seed with
      | Ok seed -> Some seed
      | Error reason ->
        Log.Keeper.warn ~keeper_name
          "model input refusal front dropped runtime=%s reason=%s front=%s"
          runtime_id
          (Keeper_carried_front.dropped_front_to_string reason)
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json seed));
        None)
  in
  let without_ledger () =
    match after_refusal with Some _ as front -> front | None -> cold ()
  in
  let dropped =
    match !ledger with
    | Some current when not (Keeper_model_input_ledger.holds ~digest_at current) ->
      (* Validate the actual table entry before removing it: another response
         may have replaced the snapshot this candidate started from. *)
      ledger :=
        (match
           Keeper_model_input_ledger.Table.lookup_in_history
             ~keeper_name ~runtime_id ~session_id ~openings
         with
         | Keeper_model_input_ledger.Table.Holds observed -> Some observed
         | Keeper_model_input_ledger.Table.Dropped_stale
         | Keeper_model_input_ledger.Table.Absent -> None);
      Some current
    | Some _ | None -> None
  in
  match !ledger with
  | Some current ->
    let front = Keeper_carried_front.of_ledger current in
    (match after_refusal, front with
     | Some refused, Some carried when refused.first_atom > carried.first_atom ->
       Some refused, dropped
     | Some refused, None -> Some refused, dropped
     | (Some _ | None), (Some _ | None) -> front, dropped)
  | None -> without_ledger (), dropped
;;

(* The carried range runs here rather than in the caller because its front
   belongs to the (keeper, runtime) pair: the ledger the previous response on
   this very attempt may have just moved. A caller that composed the range
   ahead of runtime selection would have to guess which runtime's ledger
   applies. The range stays ahead of [ctx.model_input_projection] so that
   projection's projected-prefix precondition keeps holding against the list
   it receives.

   [state] receives, per request, the range this stage composed, so the
   response's usage can be written against it in the ledger and a refusal
   can be answered with a move of that very front; it hands this stage what
   to do with the tool results the range carries and takes back the probe
   that says whether demoting them would change the request. *)
type argument_binding_state =
  | Arguments_unbound
  | Arguments_bound of Keeper_model_input_demotion.completed_arguments option

let argument_binding_error_to_string = function
  | Keeper_model_input_demotion.Invalid_argument_seed error ->
    Keeper_transcript_unit.show_structural_error error
  | Argument_seed_prefix_mismatch Keeper_replay_prefix.Prefix_longer_than_messages ->
    "completed argument seed is longer than the canonical request"
  | Argument_seed_prefix_mismatch Keeper_replay_prefix.Prefix_message_mismatch ->
    "completed argument seed differs from the canonical request"
  | Argument_replay_prefix_mismatch error -> Keeper_replay_prefix.restore_error_to_string error
  | Argument_occurrence_mismatch -> "completed ToolUse sequence differs from the dispatch request"
;;

type composed =
  { history : Agent_core.Types.message list
  ; wire : Llm_provider.Types.message list
  }

let bounded_model_input_projection
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      ~agent_cell
      ~media_store
      ~(provider_config : Llm_provider.Provider_config.t)
  : Agent_core.Types.message list -> (composed, Agent_core.Error.t) result
  =
  match ctx.Keeper_attempt_context.request_input with
  | Keeper_turn_continuity.Sessionless _ ->
    (fun messages ->
       let open Result.Syntax in
       let* history =
         match ctx.Keeper_attempt_context.turn.model_input_projection with
         | None -> Ok messages
         | Some project -> project messages
       in
       Agent_core.History.to_wire_messages media_store history
       |> Result.map (fun wire -> { history; wire })
       |> Result.map_error (fun error -> Agent_core.Error.Media error))
  | Keeper_turn_continuity.Keeper_history _ ->
  let reserved_bytes, prefix_digest =
    Keeper_message_measurement.offload_model_input_cpu (fun () ->
      let reserved_bytes =
        Keeper_message_measurement.declared_request_reserve_bytes ~system_prompt:ctx.Keeper_attempt_context.turn.system_prompt ~tools:ctx.Keeper_attempt_context.tools
      in
      (* Give the worker cancellation branch a scheduling point between stages.
         This preparation retains its CPU permit until both stages return. *)
      Eio_guard.fair_yield ();
      (* The fixed prefix the ledger compares consecutive requests under: one
         digest per attempt, since the system prompt and tool list are fixed for
         the attempt's lifetime. *)
      let prefix_digest =
        Keeper_model_input_ledger.prefix_digest
          ~system_prompt:ctx.Keeper_attempt_context.turn.system_prompt
          ~tools:ctx.Keeper_attempt_context.tools
      in
      reserved_bytes, prefix_digest)
  in
  (* One walk of this Keeper's history-size table per provider attempt, not
     one memo per request or per attempt. A turn issues one projection per
     provider request — measured on the live wire capture: 83 requests for
     turn 12263, 62 for 15638 — and every request re-measures the same
     history, which is tens of thousands of messages on a live Keeper. A
     memo built for one attempt still threw that work away between attempts,
     and every turn starts one (RFC
     finished-turn-result-plans-are-computed-once).

     The walk measures with its own measurer and buffer. AGENT_CORE drives the
     turn loop sequentially (no [Fiber.fork] around [prepare_turn_for_agent]
     in pipeline_stage_prepare.ml), and [Domain_pool.submit_cpu] is
     [Eio.Executor_pool.submit_exn], which blocks until the job finishes, so
     successive jobs are ordered even when they land on different domains.
     The table takes a lock for each lookup, as other walks share it.

     The shared history table admits [Agent_core.Types.Message_value] keys
     whose floats have an unambiguous encoding. An eligible record that projection rebuilt for this request, or that this run
     decoded again from the checkpoint, still hits the entry an earlier walk
     measured. The Keeper's registry entry owns the table; a Keeper the
     registry does not hold measures every message. *)
  let measure_message_bytes =
    Keeper_message_measurement_memo.measurer
      (Keeper_registry.message_sizes ~base_path:ctx.Keeper_attempt_context.turn.base_path ctx.Keeper_attempt_context.turn.keeper_name)
      Keeper_message_measurement.history_measurement
  in
  (* This attempt's own encoder, which decides whether a marker makes a
     result smaller on the wire this lane sends (RFC-0363 §3.1.2). It reads
     the provider config, so its memo lives as long as the attempt: every
     request of the attempt asks it about the same aged results. *)
  let measure_wire_bytes =
    Keeper_message_measurement.memoize_message_measurement (Keeper_model_input_wire_bytes.measurer ~config:provider_config)
  in
  (* Scoped to the attempt for the same reason and with the same safety: once
     a size refusal demotes, every later request of this attempt demotes the
     same refused atoms, and addressing one is a
     sha256 over its whole body. Built inside the per-request closure it would
     be thrown away between the attempt's 62 to 83 requests, which is what it
     was before. *)
  let demotion_addresses = Keeper_model_input_demotion.create_address_memo () in
  let store_failure_reported = ref false in
  let reader_available = Result.is_ok (Keeper_recovery_transmission.require_reader ctx.Keeper_attempt_context.tools) in
  let argument_references_enabled =
    reader_available
    && (match ctx.Keeper_attempt_context.turn_boundary with
        | Keeper_carried_front.Turn_boundary { end_atom } -> end_atom > 0
        | Keeper_carried_front.Turn_boundary_unknown _ -> false) in
  (* Core may deserialize a retained native checkpoint after dispatch. Bind
     once to its first actual request, while closure eligibility still comes
     exclusively from the pre-admission seed. Result resends never rebind it.
     The bound set belongs only to already completed turns. Ordinary requests
     archive it with the aged results; later requests cannot add newly closed
     calls to this frozen set. *)
  let argument_binding = ref Arguments_unbound in
  let argument_protection_reported = ref false in
  let completed_arguments_for messages =
    match !argument_binding with
    | Arguments_bound arguments -> arguments
    | Arguments_unbound ->
      let arguments =
        if not argument_references_enabled || String.equal ctx.Keeper_attempt_context.turn.base_path "" then None
        else match ctx.Keeper_attempt_context.turn.argument_demotion_seed, ctx.Keeper_attempt_context.turn_boundary with
          | Some seed, Keeper_carried_front.Turn_boundary { end_atom } ->
            (match Keeper_message_measurement.offload_model_input_cpu (fun () ->
               Keeper_model_input_demotion.bind_completed_arguments
                 ~completed_before:end_atom ~seed
                 ~replay_prefix:ctx.Keeper_attempt_context.argument_replay_prefix messages) with
             | Ok arguments -> Some arguments
             | Error error ->
               Log.Keeper.warn ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
                 "model input kept original tool arguments: %s"
                 (argument_binding_error_to_string error);
               None)
          | None, (Keeper_carried_front.Turn_boundary _ | Turn_boundary_unknown _)
          | Some _, Keeper_carried_front.Turn_boundary_unknown _ -> None
      in
      argument_binding := Arguments_bound arguments;
      arguments
  in
  (* Demoted results leave as markers only for a Keeper that can open them
     again: the marker names a body [artifact_read] reads back. *)
  let demotion_base_path = if reader_available then ctx.Keeper_attempt_context.turn.base_path else "" in
  (* The results of turns that ended go as markers on every request, for a
     Keeper that can read them back. *)
  let finished_turn_results = Keeper_carried_range.finished_turn_results_for ~reader_available in
  (* Read once per attempt, on this fiber: the request closure below asks it
     from the CPU pool, and the tool files are constant for the process. *)
  let same_turn_result_as_pointer =
    let names =
      Keeper_tool_descriptor.same_turn_result_pointer_model_names ()
      |> Same_turn_result_tool_names.of_list
    in
    fun name -> Same_turn_result_tool_names.mem name names
  in
  Log.Keeper.info ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
    "model input references runtime=%s context_owner=agent_core turn_boundary=%s blob_reader_available=%b argument_references_enabled=%b finished_turn_results=%s"
    ctx.Keeper_attempt_context.runtime.id
    (Keeper_carried_front.turn_start_to_string ctx.Keeper_attempt_context.turn_boundary) reader_available argument_references_enabled
    (Keeper_carried_range.finished_turn_results_to_string finished_turn_results);

  (* Scoped to the attempt, written by the one fiber that drives it. The
     closure below runs per provider request — 62 to 83 of them in one keeper
     turn on the traces this window's own comment cites — and a keeper whose
     carried range holds a malformed tag declines on every one of them until
     the range moves past it. Narrating that per request is the shape this
     codebase already had to undo once: [Reasoning_history_projection.observe]'s
     comment records a WARN firing ~973x/day about routine normalisation
     before it was demoted. *)
  let decline_reported = ref false in
  (* Once per attempt, not per request, for the same reason: where the range
     started for the first request, and a range that passes the request-body
     cap. Each is a fact an operator reads against the declaration; neither
     changes what is sent. *)
  let front_reported = ref false in
  let outlived_reported = ref false in
  let boundary_anchor_checked = ref false in
  (* The cold-start seed is read once per attempt and only when no ledger
     answers; every response updates the working ledger even without usage.
     It is read against the history of the request that first needs it. A
     later request of the attempt appends to that history, so the atoms the
     read named stay where they were, and [for_history] checks them again on
     every request. *)
  let cold_seed = ref None in
  let read_cold_seed ~openings =
    match !cold_seed with
    | Some read -> read
    | None ->
      let read =
        Keeper_turn_front.stored ctx.Keeper_attempt_context.turn.front
          ~runtime_id:ctx.Keeper_attempt_context.runtime.id
          ~openings
      in
      cold_seed := Some read;
      read
  in
  (* The binding's unified input-token limit (context window minus codec
     output reservation), which the size signal compares the ledger's counts
     against. Reads the switched provider when mid-attempt failover is active,
     falling back to this attempt's initial provider config. *)
  let base_input_limit = lazy (Keeper_turn_input_limit.input_limit_of_provider_config provider_config) in
  let to_wire = Keeper_message_measurement.memoize_wire_message media_store in
  fun messages ->
    state.Keeper_attempt_state.request_start := None;
    (* Discovery may widen the Agent's tools between provider rounds. The
       binding head must use this request's live, ordered tool surface. *)
    let prefix_tools =
      Keeper_agent_tool_surface.on_the_wire ~agent_cell ~built:ctx.Keeper_attempt_context.tools
      |> Agent_core.Tool_set.of_list |> Agent_core.Tool_set.to_list
      |> fun tools ->
      Schema_observation.surface ~site:Request_surface
        (fun () -> List.map (fun (tool : Agent_core.Tool.t) -> tool.schema) tools);
      tools
      |> List.map Agent_core.Tool.schema_to_json
    in
    let open Result.Syntax in
    let completed_arguments = completed_arguments_for messages in
    (* [messages] is the durable history, the checkpoint's messages, in which
       the ledger, the seed and the forecast count atoms; the range is
       composed in that vocabulary and the wire's projection runs afterwards
       over the carried range alone ([request_view]). *)
    let history_openings =
      Keeper_message_measurement.offload_model_input_cpu (fun () ->
        Runtime_model_input_tail_window.openings_from
          ~first_message:(Keeper_turn_history.front_first_message ctx.Keeper_attempt_context.turn.history_front)
          messages)
    in
    let history_digest_at = Runtime_model_input_tail_window.opening_digest history_openings in
    if !(state.Keeper_attempt_state.ledger_unread)
    then (
      state.Keeper_attempt_state.ledger_unread := false;
      state.Keeper_attempt_state.ledger
      := (match
            Keeper_model_input_ledger.Table.lookup_in_history
              ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
              ~runtime_id:ctx.Keeper_attempt_context.runtime.id
              ~session_id:(Keeper_attempt_context.ledger_session ctx)
              ~openings:history_openings
          with
          | Keeper_model_input_ledger.Table.Holds ledger -> Some ledger
          | Keeper_model_input_ledger.Table.Dropped_stale ->
            Log.Keeper.info
              ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
              "model input ledger dropped runtime=%s: the history this request composes \
               from does not hold the positions the table recorded"
              ctx.Keeper_attempt_context.runtime.id;
            None
          | Keeper_model_input_ledger.Table.Absent -> None));
    (* A turn with no Librarian point still carries the seed: the ledger's
       front, or the range the newest turn record joined to a response
       (RFC keeper-context-window-in-tokens §13.4). Only an absorbed point
       replaces it. A refusal of the range a seed opened holds the turn
       boundary as the turn's front ([turn_boundary_resend_sequence]), which
       [carried_front] reads here as it reads any front a refusal moved. *)
    let front, dropped_ledger =
      match Keeper_turn_continuity.input_continuity ctx.Keeper_attempt_context.request_input with
      | Some (Keeper_turn_continuity.Covered _) -> None, None
      | None | Some Keeper_turn_continuity.No_read_end -> carried_front
        ~ledger:state.Keeper_attempt_state.ledger
        ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
        ~runtime_id:ctx.Keeper_attempt_context.runtime.id
        ~session_id:(Keeper_attempt_context.ledger_session ctx)
        ~openings:history_openings
        ~after_refusal:(Keeper_turn_front.moved ctx.Keeper_attempt_context.turn.front)
        ~cold:(fun () -> (read_cold_seed ~openings:history_openings).Keeper_carried_front.seed)
    in
    Option.iter
      (fun stale ->
         match !(state.Keeper_attempt_state.ledger) with
         | Some observed ->
           Log.Keeper.info
             ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
             "model input working ledger replaced runtime=%s: the history this request \
              composes from does not hold the working ledger; the observed table entry \
              does working=%s observed=%s"
             ctx.Keeper_attempt_context.runtime.id
             (Yojson.Safe.to_string (Keeper_model_input_ledger.to_json stale))
             (Yojson.Safe.to_string (Keeper_model_input_ledger.to_json observed))
         | None ->
           Log.Keeper.info
             ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
             "model input working ledger dropped runtime=%s: the history this request \
              composes from does not open the ledger's front or newest atom with the \
              message it recorded ledger=%s"
             ctx.Keeper_attempt_context.runtime.id
             (Yojson.Safe.to_string (Keeper_model_input_ledger.to_json stale)))
      dropped_ledger;
    (* A turn with a Librarian point starts past it only where the provider
       accepted a later start on this history (RFC librarian-lifecycle
       §4.10, rules 1 and 2): the turn boundary a size refusal or the size
       signal moved this turn to, else the newest response-observed turn
       record. Both are read from the turn and from the file, never from the
       process's ledger, so a restart and a lane's next candidate choose the
       same start. The ledger says only whether a window that stays holds it
       behind the point ([held_window]). *)
    let accepted =
      match Keeper_turn_continuity.input_continuity ctx.Keeper_attempt_context.request_input with
      | Some (Keeper_turn_continuity.Covered _) ->
        (match Keeper_turn_front.moved ctx.Keeper_attempt_context.turn.front with
         | Some _ as held -> held
         | None -> (read_cold_seed ~openings:history_openings).Keeper_carried_front.seed)
      | None | Some Keeper_turn_continuity.No_read_end -> None
    in
    (* Read at the turn's first request only: the one that carries the turn
       context under a turn boundary the ledger's last request did not run
       under, or the attempt's opening composition when continuing a
       rolled-over turn. A dispatch that takes up an open turn again without a
       rollover carries the context a second time and opens no turn. The turn
       keeps the front the signal moved, held below. A turn that grows past the
       limit later closes at a tool boundary instead ([closing_at_input_limit]). *)
    let opens_turn =
      Keeper_carried_range.opens_turn_for_request
        ~continues:ctx.Keeper_attempt_context.continues
        ~first_composition_in_attempt:(Option.is_none !(state.Keeper_attempt_state.last_request))
        ~turn_context:(List.exists Runtime_model_input_tail_window.is_extra_context messages)
        ~turn_boundary:(Keeper_carried_range.turn_boundary_for_ledger ctx.Keeper_attempt_context.turn_boundary)
        !(state.Keeper_attempt_state.ledger)
    in
    Keeper_turn_input_limit.watch_composed state.Keeper_attempt_state.rollover ~opens_turn ~on_ledger:(Option.is_some !(state.Keeper_attempt_state.ledger));
    let finished_turn =
      Keeper_carried_range.finished_turn_for_ledger ~finished_turn_results ~base_path:demotion_base_path
        ~turn_boundary:ctx.Keeper_attempt_context.turn_boundary
    in
    let current_input_limit = Keeper_attempt_context.active_input_limit_of_ctx ~fallback:base_input_limit ctx in
    let past_max_context =
      if opens_turn
      then
        Keeper_carried_range.past_max_context ~input_limit:current_input_limit ~finished_turn
          ~continuity:(Keeper_turn_continuity.input_continuity ctx.Keeper_attempt_context.request_input) ~history_digest_at
          ~turn_boundary:ctx.Keeper_attempt_context.turn_boundary !(state.Keeper_attempt_state.ledger)
      else None
    in
    (* Read before this request moves the ledger: where a window that stays
       opened, where it last sent its markers and what working state it
       carried. *)
    let held_window =
      Keeper_carried_range.held_window ~opens_turn ~input_limit:current_input_limit ~finished_turn
        ~history_digest_at !(state.Keeper_attempt_state.ledger)
    in
    let current_turn_results = !(state.Keeper_attempt_state.current_turn_results) in
    (* The images of turns that ended go as handles when the turn offers the
       reader they name and this request's runtime takes its images as pixels
       (RFC-tool-results-age-out-of-context, #48999). A runtime that does not
       leaves them to the request's media projection, as before. Asked of
       every message the turn holds: the carried range is among them. *)
    let images =
      match ctx.Keeper_attempt_context.image_reader with
      | Keeper_model_input_image_handle.Image_reader_offered
        when Keeper_message_measurement.offload_model_input_cpu (fun () ->
               Keeper_turn_media.takes_images_directly ctx.Keeper_attempt_context.runtime messages) ->
        Keeper_model_input_image_handle.Images_as_handles
      | Keeper_model_input_image_handle.Image_reader_offered
      | Keeper_model_input_image_handle.No_image_reader ->
        Keeper_model_input_image_handle.Every_image_as_pixels
    in
    state.Keeper_attempt_state.last_history_messages := Some messages;
    state.Keeper_attempt_state.last_input_limit := Option.map Llm_provider.Input_budget.to_int current_input_limit;
    let build_view () =
      Keeper_request_view.request_view
        ?continuity:(Keeper_turn_continuity.input_continuity ctx.Keeper_attempt_context.request_input)
        ?compaction_anchor:(Keeper_attempt_state.carried_anchor state)
        ?completed_arguments
        ?past_max_context
        ?held_window
        ~finished_turn_results
        ~images
        ?this_turn_start:ctx.Keeper_attempt_context.this_turn_start
        ~same_turn_result_as_pointer
        ~in_turn_demotion:!(state.Keeper_attempt_state.in_turn_demotion)
        ~dropped_current_turn_atoms:(Message_indices.elements !(state.Keeper_attempt_state.dropped_current_turn_atoms))
        ~tools:prefix_tools
        ~provider_config
        ~measure_message_bytes
        ~measure_wire_bytes
        ~front
        ~accepted
        ~history_digest_at
        ~first_message:(Keeper_turn_history.front_first_message ctx.Keeper_attempt_context.turn.history_front)
        ~current_turn_results
        ~base_path:demotion_base_path
        ~turn_boundary:ctx.Keeper_attempt_context.turn_boundary
        ~materialize:(fun ~pending messages ->
          (* Blob materialization writes files, so it stays on the owning Eio
             fiber rather than in the CPU domain pool. The store skips writing
             an address this process already wrote, so on a long-lived keeper
             the sha256 over every aged body was all this call did, and it
             held this domain for one uninterrupted run of 0.7 to 1.6 seconds
             per request (2026-09-16 trace). The attempt's memo answers every
             request after the first; whatever is left goes to the pool.

             A reverted body is larger than the marker it was measured as; the
             range is a position, not a size, so the same atoms go out and the
             provider counts them. *)
          let outcome =
            Keeper_model_input_demotion.materialize
              ~store:(Tool_blob_store.create ~base_path:ctx.Keeper_attempt_context.turn.base_path)
              ~addresses:demotion_addresses
              ~pending
              messages
          in
          if outcome.Keeper_model_input_demotion.reverted > 0 && not !store_failure_reported then (
            store_failure_reported := true;
            Log.Keeper.warn ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
              "model input kept original tool bodies after externalization failure: count=%d"
              outcome.reverted);
          outcome.Keeper_model_input_demotion.messages)
        ~prepare_request_media:ctx.Keeper_attempt_context.prepare_request_media
        ~to_wire
        messages
    in
    let* view = build_view () in
    (* The rest of the turn opens at the front the signal moved: a Librarian
       point reads the accepted start from the held front, and a candidate
       whose ledger has not seen this request reads it too. When an
       Explicit_hard_limit eviction commits a newer compaction anchor and the
       range left out an atom no Librarian working state stands in for,
       re-project once so this request transmits the freshly committed anchor
       instead of the pre-commit one. *)
    let* view =
      match past_max_context, view.Keeper_request_view.composed.Keeper_carried_range.moved_at_max_context with
      | Some signal, Some moved ->
        Keeper_turn_front.move_to ctx.Keeper_attempt_context.turn.front moved;
        let anchor_updated =
          Keeper_refusal_compaction.commit_compaction_for_evicted
            ~base_path:ctx.Keeper_attempt_context.turn.base_path
            ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
            ~history_front:ctx.Keeper_attempt_context.turn.history_front
            ~trigger:
              (Keeper_compaction.Explicit_hard_limit
                 { capacity_bytes =
                     Keeper_refusal_compaction.compaction_bytes_of_tokens (Llm_provider.Input_budget.to_int signal.Keeper_carried_range.input_limit)
                 ; observed_bytes = Keeper_refusal_compaction.compaction_bytes_of_tokens signal.Keeper_carried_range.peak_tokens
                 })
            ~first_atom:moved.first_atom
            ~state
            messages
        in
        Log.Keeper.info
          ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
          "model input window moved past input limit runtime=%s \
           peak_tokens=%d input_limit=%d window_first_atom=%d front=%s"
          ctx.Keeper_attempt_context.runtime.id signal.Keeper_carried_range.peak_tokens
          (Llm_provider.Input_budget.to_int signal.Keeper_carried_range.input_limit)
          signal.Keeper_carried_range.window_first_atom
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json moved));
        if anchor_updated
           && Keeper_carried_range.leaves_out_past_working_state
                ~working_state:view.Keeper_request_view.composed.Keeper_carried_range.working_state
                ~first_message:(Keeper_turn_history.front_first_message ctx.Keeper_attempt_context.turn.history_front)
                ~first_atom:view.Keeper_request_view.composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms
        then build_view ()
        else Ok view
      | Some _, None | None, (Some _ | None) -> Ok view
    in
    (* Mixed-size or cold-seed failover before first compaction: when a request
       with no Librarian working state jumps straight to [From_turn_boundary]
       and drops older history atoms, commit a compaction anchor covering the
       evicted prefix once per attempt and re-project so that history is
       anchored rather than dropped behind a static omission preamble. A tail
       leaves out the messages before its base as well, so a request that
       drops none of the tail still drops older history atoms. *)
    let* view =
      if !boundary_anchor_checked
      then Ok view
      else (
        match view.Keeper_request_view.composed.Keeper_carried_range.origin, view.Keeper_request_view.composed.Keeper_carried_range.working_state with
        | ( (Keeper_carried_front.Turn_start _ | Keeper_carried_front.Turn_start_unknown _)
          , None )
          when view.Keeper_request_view.composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms > 0
               || Keeper_turn_history.front_first_message ctx.Keeper_attempt_context.turn.history_front > 0 ->
          boundary_anchor_checked := true;
          let first_atom =
            view.Keeper_request_view.composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms
          in
          let anchor_updated =
            Keeper_refusal_compaction.commit_compaction_for_evicted
              ~base_path:ctx.Keeper_attempt_context.turn.base_path
              ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
              ~history_front:ctx.Keeper_attempt_context.turn.history_front
              ~trigger:
                (Keeper_compaction.Provider_context_overflow
                   { provider_limit_tokens = !(state.Keeper_attempt_state.last_input_limit) })
              ~first_atom
              ~state
              messages
          in
          if anchor_updated then build_view () else Ok view
        | ( ( Keeper_carried_front.Turn_start _
            | Keeper_carried_front.Turn_start_unknown _
            | Keeper_carried_front.Covered _
            | Keeper_carried_front.Carried _ )
          , (Some _ | None) ) -> Ok view)
    in
    state.Keeper_attempt_state.last_composed_bytes := Some view.Keeper_request_view.composed.Keeper_carried_range.transmitted_bytes;
    ctx.Keeper_attempt_context.on_request_composed ~transmitted_bytes:view.Keeper_request_view.composed.Keeper_carried_range.transmitted_bytes;
    (* A failed store can change the actual prefix a newly produced reasoning
       block binds to. Recheck each demoting request and only narrow the frozen
       set, including the first ordinary request after a turn ends. *)
    if !(state.Keeper_attempt_state.in_turn_demotion) = Keeper_carried_range.No_in_turn_demotion
    then argument_binding := Arguments_bound view.Keeper_request_view.completed_arguments;
    let completed_arguments = view.Keeper_request_view.completed_arguments in
    if view.Keeper_request_view.argument_prefix_protected && not !argument_protection_reported then (
      argument_protection_reported := true;
      Log.Keeper.info ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
        "model input kept tool argument prefix to preserve signed reasoning replay");
    let composed = view.Keeper_request_view.composed in
    let pending = List.length composed.Keeper_carried_range.planned.Keeper_model_input_demotion.pending in
    if composed.Keeper_carried_range.plan_cost.Keeper_carried_range.planned_messages > 0 || composed.Keeper_carried_range.plan_cost.Keeper_carried_range.skipped_messages > 0 || pending > 0 then
      Log.Keeper.info ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
        "model_input_plan runtime=%s duration_ms=%.3f compositions=%d planned_messages=%d skipped_messages=%d pending=%d history_messages=%d history_atoms=%d first_atom=%d"
        ctx.Keeper_attempt_context.runtime.id composed.Keeper_carried_range.plan_cost.Keeper_carried_range.plan_ms composed.Keeper_carried_range.plan_cost.Keeper_carried_range.compositions
        composed.Keeper_carried_range.plan_cost.Keeper_carried_range.planned_messages composed.Keeper_carried_range.plan_cost.Keeper_carried_range.skipped_messages pending
        (List.length messages) composed.Keeper_carried_range.history_atom_count
        composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms;
    Keeper_carried_front.warn_if_origin_is_unknown_start
      ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name composed.Keeper_carried_range.origin;
    let history_atom_count = composed.Keeper_carried_range.history_atom_count in
    (* Asked only after a refusal ([current_turn_demotion_sequence]). *)
    state.Keeper_attempt_state.current_turn_demotion :=
      Some
        (fun () ->
           Keeper_message_measurement.offload_model_input_cpu (fun () ->
             let demoted =
               Keeper_carried_range.compose_carried_model_input
                 ?continuity:(Keeper_turn_continuity.input_continuity ctx.Keeper_attempt_context.request_input)
                 ?compaction_anchor:(Keeper_attempt_state.carried_anchor state)
                 ?completed_arguments
                 ?past_max_context
                 ?held_window
                 ~images
                 ?this_turn_start:ctx.Keeper_attempt_context.this_turn_start
                 ~same_turn_result_as_pointer
                 ~measure_message_bytes
                 ~measure_wire_bytes
                 ~front
                 ~accepted
                 ~history_digest_at
                 ~first_message:(Keeper_turn_history.front_first_message ctx.Keeper_attempt_context.turn.history_front)
                 ~current_turn_results:
                   (Keeper_carried_range.Current_turn_demoted { refused_atom_count = history_atom_count })
                 ~base_path:demotion_base_path
                 ~turn_boundary:ctx.Keeper_attempt_context.turn_boundary
                 messages
             in
             Keeper_carried_range.current_turn_demotion ~refused:composed ~demoted));
    let windowed =
      match view.Keeper_request_view.transmitted with
      | Ok transmitted -> transmitted
      | Error error ->
        (* The backend runs this same projection over this same list and
           refuses the request with its typed error, which the turn's failure
           route reads; the carried range is handed over for that refusal,
           and nothing is observed for a body that does not go out. A
           malformed tag outside the carried range never reaches the
           projection. *)
        if not !decline_reported
        then (
          decline_reported := true;
          Log.Keeper.warn
            "%s: reasoning projection declined over the carried range; the \
             backend refuses the request: %s"
            ctx.Keeper_attempt_context.turn.keeper_name
            (Agent_core.Llm_provider.Reasoning_history_projection
             .error_to_string
               error));
        view.Keeper_request_view.projected_carried
    in
    if not !front_reported
    then (
      front_reported := true;
      let transmitted_bytes =
        Keeper_message_measurement.offload_model_input_cpu (fun () ->
          List.fold_left
            (fun sum message -> sum + measure_message_bytes message)
            0
            view.Keeper_request_view.projected_carried)
      in
      Keeper_attempt_context.emit_runtime_manifest ctx
        ~status:(match view.Keeper_request_view.transmitted with
          | Ok _ -> "history_projection_prepared"
          | Error _ -> "history_projection_declined")
        ~decision:(`Assoc
          [ "scope", `String "first_request_projection_in_provider_attempt_not_delivery"
          ; "source_message_count", `Int (List.length messages)
          ; "projected_message_count", `Int (List.length windowed)
          ; "history_atom_count", `Int history_atom_count
          ; "first_atom", `Int composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms
          ; "origin", `String (Keeper_carried_front.origin_to_string composed.Keeper_carried_range.origin)
          ; "projected_bytes", `Int transmitted_bytes
          ; "reserved_bytes", `Int reserved_bytes
          ; "current_turn_results", `String (Keeper_carried_range.current_turn_results_to_string current_turn_results)
          ; "finished_turn_results", `String (Keeper_carried_range.finished_turn_results_to_string finished_turn_results)
          ]) Keeper_runtime_manifest.History_projection_observed;
      Log.Keeper.info
        ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
        "model input carried range runtime=%s origin=%s first_atom=%d atoms=%d/%d \
         transmitted_bytes=%d reserved_bytes=%d current_turn_results=%s \
         finished_turn_results=%s working_state_read_end=%s anchor_ahead=%b"
        ctx.Keeper_attempt_context.runtime.id
        (Keeper_carried_front.origin_to_string composed.Keeper_carried_range.origin)
        composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms
        (history_atom_count - composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms)
        history_atom_count
        transmitted_bytes
        reserved_bytes
        (Keeper_carried_range.current_turn_results_to_string current_turn_results)
        (Keeper_carried_range.finished_turn_results_to_string finished_turn_results)
        (match composed.Keeper_carried_range.working_state with
         | Some { Keeper_model_input_ledger.read_end; text = _ } -> string_of_int read_end
         | None -> "none")
        composed.Keeper_carried_range.anchor_ahead;
      (* The cold seed is read only when no ledger answered; when it was, the
         records it could not decode and a refused turn-boundary store are
         part of why the range started where it did. *)
      Option.iter
        (Keeper_carried_front.warn_seed_read_failures
           ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
           ~runtime_id:ctx.Keeper_attempt_context.runtime.id)
        !cold_seed);
    (match composed.Keeper_carried_range.outlived_seed with
     | Some (seed, dropped) when not !outlived_reported ->
       outlived_reported := true;
       Log.Keeper.warn
         ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
         "model input carried range dropped its front runtime=%s seed=%s reason=%s \
          history_atoms=%d: the history does not open that atom with the same message, \
          and the request starts over"
         ctx.Keeper_attempt_context.runtime.id
         (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json seed))
         (Keeper_carried_front.dropped_front_to_string dropped)
         history_atom_count
     | Some _ | None -> ());
    (match view.Keeper_request_view.transmitted with
     | Ok _ ->
       Option.iter
         (fun observe ->
            Option.iter
              (observe ~measurement:Turn_record.Wire_shape)
              (Runtime_model_input_tail_window.observe history_openings composed.Keeper_carried_range.projection))
         ctx.Keeper_attempt_context.turn.on_model_input_window_observation
     | Error _ -> ());
    let result = match ctx.Keeper_attempt_context.turn.model_input_projection with
      | None -> Ok windowed
      | Some inner -> inner windowed in
    (* What this request carried, for the ledger the after-turn hook writes
       once the provider reports its count, and for the front a refusal
       moves: the carried atom range and the bytes of the per-request tail
       (the pinned messages), so a difference between two requests can be
       attributed to the atoms appended between them, and whether it carried
       the turn context, whose count is not a sample of the history. Read
       back from the canonical carried list: the atoms in it and
       [history_atom_count] are absolute on every path, and the preamble is
       tail, not an atom, as the range itself treats it. Byte estimates use
       the request media view at the same occurrence, without reader I/O. *)
    (let transmitted_atoms, tail_bytes, turn_context =
       Keeper_message_measurement.offload_model_input_cpu (fun () ->
         let canonical_history =
           List.filter
             (fun message ->
                not (Runtime_model_input_tail_window.is_synthetic_preamble message))
             view.Keeper_request_view.carried
         in
         let _, transmitted_atoms =
           Runtime_model_input_tail_window.annotate canonical_history
         in
         let history, preamble =
           List.partition
             (fun message ->
                not (Runtime_model_input_tail_window.is_synthetic_preamble message))
             (Result.value result ~default:view.Keeper_request_view.projected_carried)
         in
         (* Measure the final pinned tail: an outside carrier can shrink or
            disappear when its fleet list survives the selected cut.
            Canonical atom coordinates stay above. *)
         let labelled, _ =
           Runtime_model_input_tail_window.annotate history
         in
         let pinned_bytes =
           List.fold_left
             (fun sum (message, label) ->
                match label with
                | Runtime_model_input_tail_window.Pinned ->
                  sum + measure_message_bytes message
                | Runtime_model_input_tail_window.Atom _ -> sum)
             0
             labelled
         in
         let preamble_bytes =
           List.fold_left
             (fun sum message -> sum + measure_message_bytes message)
             0
             preamble
         in
         ( transmitted_atoms
         , pinned_bytes + preamble_bytes
         , List.exists Runtime_model_input_tail_window.is_extra_context canonical_history ))
     in
     let first_atom =
       if transmitted_atoms = 0
       then history_atom_count
       else composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms
     in
     (* Both positions are read off the lookup over the history the range was
        composed from, whose atom count [history_atom_count] is.
        - (Some, Some): the range carried atoms [first_atom] to the newest.
        - (None, None): the history has no atom; nothing was carried.
        - (None, Some _): the saved working state covers every history atom,
          so the request carries only pinned context and no raw atom.
        - (Some _, None): cannot occur. A front index below the atom count
          puts the newest index at or above it, and both are read from the
          same lookup.
        Every pair but the first records no position: the next observation
        checks nothing against it and starts no block from it. *)
     let ends =
       match
         history_digest_at first_atom, history_digest_at (history_atom_count - 1)
       with
       | Some front_digest, Some end_digest ->
         Keeper_model_input_ledger.Carried_atoms { front_digest; end_digest }
       | None, (Some _ | None) | Some _, None -> Keeper_model_input_ledger.No_atom_carried
     in
     let opens_turn_for_ledger =
       opens_turn
       ||
       match state.Keeper_attempt_state.rollover.Keeper_turn_input_limit.opening with
       | Keeper_turn_input_limit.Opening_composed { answer = Keeper_turn_input_limit.Opening_not_answered; _ } -> turn_context
       | Keeper_turn_input_limit.Opening_not_composed | Keeper_turn_input_limit.Opening_composed { answer = Keeper_turn_input_limit.Opening_answered _; _ } -> false
     in
     state.Keeper_attempt_state.last_request
     := Some
          { Keeper_carried_range.request =
              { Keeper_model_input_ledger.prefix_digest
              ; first_atom
              ; atom_count = history_atom_count
              ; ends
              ; tail_bytes
              ; turn_context
              ; turn_boundary = Keeper_carried_range.turn_boundary_for_ledger ctx.Keeper_attempt_context.turn_boundary
              ; finished_turn
              ; demote_before = view.Keeper_request_view.composed.Keeper_carried_range.demote_before
              ; working_state = view.Keeper_request_view.composed.Keeper_carried_range.working_state
              }
          ; openings = history_openings
          ; origin = view.Keeper_request_view.composed.Keeper_carried_range.origin
          ; opens_turn = opens_turn_for_ledger
          });
    (match view.Keeper_request_view.transmitted, result with
     | Ok _, Ok _ ->
       let first_atom = composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.dropped_atoms in
       (* Taken here, before the request goes out: a [Reset] the turn log
          gains later lies past [log_end], where the comparison reads it. *)
       state.Keeper_attempt_state.request_start :=
         Option.map
           (fun trace_id ->
              let place = Keeper_request_start.place history_openings ~first_atom in
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Keeper_request_start.of_request
                  ~config:(Workspace.default_config ctx.Keeper_attempt_context.turn.base_path)
                  ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name ~trace_id
                  ~sends_from:(Keeper_request_start.From_message place)))
           (Keeper_turn_continuity.input_trace_id ctx.Keeper_attempt_context.request_input)
     | Error _, (Ok _ | Error _) | Ok _, Error _ -> ());
    let* history = result in
    (* Only the request is resolved, after every projection: the carried
       messages are already in the attempt's conversion memo from [view]. *)
    Keeper_request_view.resolve_carried ~to_wire history
    |> Result.map (fun wire -> { history; wire })
    |> Result.map_error (fun error -> Agent_core.Error.Media error)
;;
