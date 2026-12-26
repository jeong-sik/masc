module Message_indices = Set.Make (Int)

(* One request: the range composed in the durable vocabulary, its demotions
   materialized, then the wire's view of the carried range. [composed] and
   [carried] count atoms of the checkpoint history — the vocabulary of the
   ledger, the seed and the forecast. [projected_carried] is its request-only
   media view, and [transmitted] is the dialect's reasoning projection over
   that view, or why it declined. Remaining media stay [Stored] until the
   request is resolved; [carried_wire] resolves [projected_carried], which
   the prefix-binding check reads. The order is the
   point: a position measured on one runtime names the same atom on every
   runtime whatever reasoning each dialect replays or deletes, a dialect that
   deletes a whole reasoning-only assistant message shortens the wire list
   and not the history the front is a position in, and the projection walks
   the carried range rather than the whole checkpoint. Projecting first
   would make the atom count a property of the dialect, so a front read from
   another runtime's record could fall under
   [Keeper_carried_front.for_history] and start over from the turn start. *)
type request_view =
  { composed : Keeper_carried_range.composed
  ; completed_arguments : Keeper_model_input_demotion.completed_arguments option
  ; argument_prefix_protected : bool
  ; carried : Agent_core.Types.message list
  ; projected_carried : Agent_core.Types.message list
  ; carried_wire : Agent_core.Llm_provider.Types.message list
  ; transmitted :
      ( Agent_core.Types.message list
        , Agent_core.Llm_provider.Reasoning_history_projection.error )
        result
  }

(* The carried range, and only it, with its media read back from the store. *)
let resolve_carried ~to_wire carried =
  let rec resolve acc = function
    | [] -> Ok (List.rev acc)
    | message :: rest ->
      (match to_wire message with
       | Ok wire -> resolve (wire :: acc) rest
       | Error _ as error -> error)
  in
  resolve [] carried
;;

let materialize_request_history
      ?continuity
      ?compaction_anchor
      ?completed_arguments
      ?past_max_context
      ?held_window
      ?finished_turn_results
      ?images
      ?this_turn_start
      ?same_turn_result_as_pointer
      ?in_turn_demotion
      ?dropped_current_turn_atoms
      ~measure_message_bytes
      ~measure_wire_bytes
      ~front
      ~accepted
      ~history_digest_at
      ~first_message
      ~current_turn_results
      ~base_path
      ~turn_boundary
      ~materialize
      messages
  =
  let composed =
    Keeper_message_measurement.offload_model_input_cpu (fun () ->
      Keeper_carried_range.compose_carried_model_input_internal
        ?continuity ?compaction_anchor ?completed_arguments ?past_max_context ?held_window ?finished_turn_results
        ?images ?this_turn_start ?same_turn_result_as_pointer ?in_turn_demotion ?dropped_current_turn_atoms
        ~auto_bind_closed_arguments:false
        ~measure_message_bytes
        ~measure_wire_bytes
        ~front
        ~accepted
        ~history_digest_at
        ~first_message
        ~current_turn_results
        ~base_path
        ~turn_boundary
        messages)
  in
  let carried =
    match composed.Keeper_carried_range.planned.Keeper_model_input_demotion.pending with
    | [] -> composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.messages
    | pending -> materialize ~pending composed.Keeper_carried_range.projection.Runtime_model_input_tail_window.messages
  in
  composed, carried
;;

let project_materialized_request
      ~tools ~provider_config ~completed_arguments
      ~project_request_media ~to_wire (composed, carried) =
  (* This request already prepared its media on the owning fiber. Reuse that
     exact view for wire conversion and every dialect/prefix comparison; no
     comparison may acquire a reader or observe a newer approval result.

     Each step walks every carried message, and [to_wire] reads and encodes
     the media its memo does not hold yet, so all three are one job. The memo
     belongs to the attempt, whose fiber waits here. *)
  Keeper_message_measurement.offload_model_input_cpu (fun () ->
    let open Result.Syntax in
    let* projected_carried = project_request_media carried in
    let+ carried_wire =
      resolve_carried ~to_wire projected_carried
      |> Result.map_error (fun error -> Agent_core.Error.Media error)
    in
    let transmitted =
      Agent_core.Llm_provider.Complete_common.transmitted_history
        ~tools ~config:provider_config
        projected_carried
    in
    { composed
    ; carried
    ; projected_carried
    ; carried_wire
    ; transmitted
    ; completed_arguments
    ; argument_prefix_protected = false
    })
;;

(* Composition retains pinned messages and the selected atom suffix, and
   adds only prefix carriers (working state, omission preamble). This
   parallel vector follows occurrences, including
   repeated identical records; it never searches by digest or tool ID. *)
let carried_source_indices ~dropped_current_turn_atoms ~messages (view : request_view) =
  let dropped_atoms = Message_indices.of_list dropped_current_turn_atoms in
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  let retained =
    List.mapi (fun index ((_ : Agent_core.Types.message), label) -> index, label) labelled
    |> List.filter_map (fun (index, label) ->
      match label with
        | Runtime_model_input_tail_window.Pinned -> Some (Some index)
        | Runtime_model_input_tail_window.Atom atom ->
          if atom >= view.composed.Keeper_carried_range.projection.dropped_atoms
             && not (Message_indices.mem atom dropped_atoms)
          then Some (Some index)
          else None)
  in
  let synthetic_count = List.length view.carried - List.length retained in
  if synthetic_count < 0 then None
  else Some (Array.of_list (List.init synthetic_count (fun _ -> None) @ retained))
;;

let request_view
      ?continuity ?compaction_anchor ?completed_arguments ?past_max_context ?held_window ?finished_turn_results
      ?images ?this_turn_start ?same_turn_result_as_pointer
      ?(in_turn_demotion = Keeper_carried_range.No_in_turn_demotion)
      ?(dropped_current_turn_atoms = [])
      ?(tools = []) ~provider_config ~measure_message_bytes ~measure_wire_bytes ~front
      ~accepted ~history_digest_at ~first_message ~current_turn_results ~base_path
      ~turn_boundary ~materialize ~prepare_request_media ~to_wire messages =
  let open Result.Syntax in
  let completed_arguments =
    match in_turn_demotion with
    | Keeper_carried_range.No_in_turn_demotion -> completed_arguments
    | Keeper_carried_range.Demote_closed_current_turn_tools { refused_atom_count }
    | Keeper_carried_range.Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
      if String.equal base_path ""
      then completed_arguments
      else (
        match Keeper_message_measurement.offload_model_input_cpu (fun () ->
          Keeper_model_input_demotion.bind_closed_arguments_in_messages
            ~demote_before:refused_atom_count
            messages)
        with
        | Ok closed_args -> Some closed_args
        | Error (_ : Keeper_transcript_unit.structural_error) -> completed_arguments)
  in
  (* One request can compose up to three times (candidate, baseline, final);
     the view it returns carries the cost of every plan they ran. *)
  let plan_costs = ref Keeper_carried_range.no_plan_cost in
  let with_plan_costs (view : request_view) =
    { view with composed = { view.composed with Keeper_carried_range.plan_cost = !plan_costs } }
  in
  let materialized ?(materialize = materialize) completed_arguments =
    let ((composed, _) as result) =
      materialize_request_history ?continuity ?compaction_anchor ?completed_arguments ?past_max_context
        ?held_window ?finished_turn_results ?images ?this_turn_start ?same_turn_result_as_pointer
        ~in_turn_demotion ~dropped_current_turn_atoms
        ~measure_message_bytes ~measure_wire_bytes ~front ~accepted
        ~history_digest_at
        ~first_message
        ~current_turn_results ~base_path ~turn_boundary ~materialize
        messages
    in
    plan_costs := Keeper_carried_range.add_plan_cost !plan_costs composed.Keeper_carried_range.plan_cost;
    result
  in
  let first = materialized completed_arguments in
  (* Range selection and storage precede reader effects. The first selected
     materialization owns preparation; argument-prefix fallback only changes
     demoted text/arguments and must reuse these captured media results. *)
  let* project_request_media = prepare_request_media (snd first) in
  let project completed_arguments selected =
    project_materialized_request ~tools ~provider_config ~completed_arguments
      ~project_request_media ~to_wire selected in
  let build ?materialize completed_arguments =
    project completed_arguments (materialized ?materialize completed_arguments) in
  let* candidate = project completed_arguments first in
  Result.map with_plan_costs
  @@
  match completed_arguments with
  | None -> Ok candidate
  | Some arguments ->
    let retained_reasoning view =
      let* retained =
        Agent_core.Llm_provider.Complete_common.retained_prefix_reasoning_indices
          ~config:provider_config ~tools view.carried_wire
        |> Result.map_error (fun _ -> ())
      in
      match retained with
      | None -> Ok None
      | Some indices ->
        (match carried_source_indices ~dropped_current_turn_atoms ~messages view with
         | None -> Error ()
         | Some sources ->
           let rec collect result = function
             | [] -> Ok (Some result)
             | index :: rest ->
               if index < 0 || index >= Array.length sources then Error ()
               else match sources.(index) with
                 | None -> Error ()
                 | Some source -> collect (Message_indices.add source result) rest
           in
           collect Message_indices.empty indices)
    in
    let candidate_reasoning = Keeper_message_measurement.offload_model_input_cpu (fun () -> retained_reasoning candidate) in
    match candidate_reasoning with
    | Ok None -> Ok candidate
    | Ok (Some _) | Error () ->
      let captured = Keeper_message_measurement.offload_model_input_cpu (fun () -> Keeper_model_input_demotion.capture_materialized
          ~pending:candidate.composed.Keeper_carried_range.planned.pending
          ~before:candidate.composed.Keeper_carried_range.projection.messages ~after:candidate.carried) in
      (match captured with
       | None ->
         (* A custom materializer broke slot correspondence. Return the
            Result-only path outright; its new outcome is never an oracle
            for re-enabling arguments. *)
         let+ view = build None in
         { view with argument_prefix_protected = true }
       | Some _ ->
      let replay ~pending messages = Keeper_message_measurement.offload_model_input_cpu (fun () ->
        Keeper_model_input_demotion.replay_materialized captured ~pending messages) in
      let* baseline = build ~materialize:replay None in
      let baseline_reasoning = Keeper_message_measurement.offload_model_input_cpu (fun () -> retained_reasoning baseline) in
      let baseline_fallback () = Ok { baseline with argument_prefix_protected = true } in
      (match baseline_reasoning, candidate_reasoning with
       | Ok (Some baseline_sources), Ok (Some candidate_sources) ->
         let missing = Message_indices.diff baseline_sources candidate_sources in
         if Message_indices.is_empty missing then Ok candidate
         else
           let protected_arguments =
             Keeper_model_input_demotion.protect_argument_prefix
               ~through_message:(Message_indices.max_elt missing) arguments
           in
           let* final = build ~materialize:replay (Some protected_arguments) in
           (* Restoring an earlier argument changes the chain again. Verify
              the actual final materialization, including failed blob writes. *)
           (match Keeper_message_measurement.offload_model_input_cpu (fun () -> retained_reasoning final) with
            | Ok (Some final_sources) when Message_indices.subset baseline_sources final_sources ->
              Ok { final with argument_prefix_protected = true }
            | Ok None | Ok (Some _) | Error () -> baseline_fallback ())
       | (Ok None | Error ()), (Ok None | Ok (Some _) | Error ()) -> baseline_fallback ()
       | Ok (Some _), (Ok None | Error ()) -> baseline_fallback ()))
;;
