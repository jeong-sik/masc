open Result.Syntax

let positive_modality_counts counts =
  counts
  |> List.filter (fun (_, n) -> n > 0)
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

let modality_counts_summary counts =
  counts
  |> positive_modality_counts
  |> List.map (fun (modality, n) -> Printf.sprintf "%s=%d" modality n)
  |> String.concat ","

type degradation = Dropped of (string * int) list | Projected of (string * int) list

let degradation_decision ~runtime_id degradation =
  let counts = match degradation with Dropped counts | Projected counts -> counts in
  let total = List.fold_left (fun sum (_, count) -> sum + max 0 count) 0 counts in
  let summary = modality_counts_summary counts in
  let fields =
    match degradation with
    | Dropped _ ->
      [ "media_dropped_total", `Int total; "media_dropped_counts", `String summary ]
    | Projected _ ->
      [ "media_dropped_total", `Int 0
      ; "media_projected_total", `Int total
      ; "media_projected_counts", `String summary ]
  in
  Keeper_runtime_manifest.with_payload_role
    ~payload_role:Keeper_runtime_manifest.Operator_evidence
    (`Assoc
       ([ "routing_action", `String "media_degraded_to_text"
        ; "routing_reason", `String "no_configured_runtime_accepts_required_media"
        ; "degraded_runtime_id", `String runtime_id ] @ fields))

(* The dispatch view of one candidate's input. RFC-0265 media degrade projects
   the goal, the pre-turn history and the resumed checkpoint against the input
   capabilities of the runtime being dispatched; the caller's canonical history
   is never rewritten, and [attempt_replay_prefix_projection] is what restores
   a checkpoint taken on the projected prefix back onto it. *)
type attempt_input =
  { attempt_goal_blocks : Agent_core.Types.content_block list option
  ; attempt_initial_messages : Agent_core.Types.message list
  ; attempt_agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; attempt_replay_prefix_projection : Keeper_replay_prefix.projection
  }

let canonical ~goal_blocks ~initial_messages ~agent_core_checkpoint =
  { attempt_goal_blocks = goal_blocks
  ; attempt_initial_messages = initial_messages
  ; attempt_agent_core_checkpoint = agent_core_checkpoint
  ; attempt_replay_prefix_projection = Keeper_replay_prefix.unchanged
  }

let messages_hold_text_document messages =
  List.exists
    (fun (message : Agent_core.Types.message) ->
       Option.is_some (Runtime_agent.unread_text_document message.content))
    messages

type projection =
  { required : string list
  ; caps : Llm_provider.Capabilities.capabilities
  ; project_all_media : bool
  }

let projection_for runtime ~goal_blocks ~initial_messages ~checkpoint_messages =
  let project required =
    let caps = Runtime_agent.input_capabilities_of_runtime runtime in
    let project_all_media = Runtime_agent.requires_text_media_projection caps ~required in
    Some { required; caps; project_all_media }
  in
  match Runtime_agent.decide_modality_reroute_for_runtime_candidates
          ~assigned:runtime ~candidates:[] ~checkpoint_messages ~initial_messages goal_blocks with
  | Runtime_agent.No_capable_runtime { required } -> project required
  | Runtime_agent.No_reroute_needed | Runtime_agent.Reroute _ ->
    (* Non-PDF documents need a reading even on a native document runtime. *)
    if Option.is_some (Runtime_agent.unread_text_document goal_blocks)
       || messages_hold_text_document initial_messages
       || messages_hold_text_document checkpoint_messages
    then project []
    else None

let needs_projection plan = function
  | Keeper_media_reading.Audio -> plan.project_all_media || not plan.caps.supports_audio_input
  | Keeper_media_reading.Document -> plan.project_all_media || not plan.caps.supports_document_input

(* Projectors may read media. Visit initial history, then the checkpoint, in
   message order and carry occurrence counts through the same traversal. *)
let map_histories project counts initial checkpoint =
  let map_messages =
    List.fold_left_map (fun counts (message : Agent_core.Types.message) ->
      let counts, content = project counts message.content in
      counts, { message with content })
  in
  let counts, initial = map_messages counts initial in
  match checkpoint with
  | None -> counts, initial, None
  | Some (checkpoint : Agent_core.Checkpoint.t) ->
    let counts, messages = map_messages counts checkpoint.messages in
    counts, initial, Some { checkpoint with messages }

(* Project against the candidate being dispatched, preserving the canonical
   input for subsequent candidates. Inline images that this candidate cannot
   see are delegated through the turn-scoped projector before the generic
   media strip. A failed vision head must not make a text fallback forget the
   picture. Other unsupported media retain the explicit degrade contract. *)
let project_input_for_attempt
    ?project_media
    ~media_store
    ~project_images
    ~keeper_name
    ~(emit_runtime_manifest :
       ?status:string ->
       ?decision:Yojson.Safe.t ->
       Keeper_runtime_manifest.event_kind ->
       unit)
    ~goal_blocks
    ~goal_metadata
    ~initial_messages
    ~agent_core_checkpoint
    ~runtime_id
    (runtime : Runtime_instance.t) =
  let current_goal_blocks =
    match goal_blocks with
    | Some blocks -> blocks
    | None -> []
  in
  let checkpoint_messages =
    match agent_core_checkpoint with
    | None -> []
    | Some (checkpoint : Agent_core.Checkpoint.t) -> checkpoint.messages
  in
  let unchanged = canonical ~goal_blocks ~initial_messages ~agent_core_checkpoint in
  match projection_for runtime ~goal_blocks:current_goal_blocks ~initial_messages ~checkpoint_messages with
  | None -> unchanged
  | Some ({ caps; required; project_all_media } as plan) ->
    let project ~mode blocks =
      if caps.supports_image_input && not project_all_media
      then { Keeper_vision_ingest.blocks; delegated_images = 0 }
      else project_images ~mode blocks
    in
    let projected_goal = project ~mode:Keeper_vision_ingest.Eager current_goal_blocks in
    let project_history_images count blocks =
      let image = project ~mode:Keeper_vision_ingest.Store_only blocks in
      count + image.delegated_images, image.blocks
    in
    let delegated_images, projected_initial, projected_checkpoint =
      map_histories project_history_images projected_goal.delegated_images
        initial_messages agent_core_checkpoint
    in
    if delegated_images > 0 then (
      Log.Keeper.info
        "%s: image fallback on %s -- projected %d image occurrences to readings or references"
        keeper_name runtime_id delegated_images;
      emit_runtime_manifest
        ~status:"delegated"
        ~decision:
          (Keeper_runtime_manifest.with_payload_role
             ~payload_role:Keeper_runtime_manifest.Operator_evidence
             (`Assoc
               [ "routing_action", `String "images_delegated_for_candidate"
               ; "runtime_id", `String runtime_id
               ; "image_occurrences", `Int delegated_images
               ]))
        Keeper_runtime_manifest.Runtime_routed);
    (* H5: audio and documents this candidate cannot take become
       attachment-bound readings (or an explicit unavailable marker) before the
       generic strip, so a text fallback keeps the fact and its provenance. *)
    let project_media =
      match project_media with
      | Some project -> project
      | None ->
        (* No reader is wired for a caller that supplied none: attachments are
           marked unavailable rather than read. The production walk in
           [Keeper_turn_driver.run_named] passes one projector with the real readers for the
           whole walk. *)
        let projector =
          Keeper_media_reading.projector
            ~media_store
            ~keeper_name
            ~resolve:(fun ~kind:_ ~media_type:_ -> Error Keeper_media_reading.No_matching_reader)
            ()
        in
        Keeper_media_reading.project projector
    in
    let project_media_blocks counts blocks =
      let content, projected = project_media ~needs_projection:(needs_projection plan) blocks in
      Runtime_agent.merge_modality_counts counts projected, content
    in
    let counts, goal = project_media_blocks [] projected_goal.blocks in
    let media_projected, projected_initial, projected_checkpoint =
      map_histories project_media_blocks counts projected_initial projected_checkpoint
    in
    let stripped_goal, goal_dropped = Runtime_agent.strip_unsupported_modality_blocks caps goal in
    let stripped_initial, initial_dropped =
      Runtime_agent.strip_unsupported_modality_messages caps projected_initial
    in
    let stripped_checkpoint, checkpoint_dropped =
      match projected_checkpoint with
      | None -> None, []
      | Some (checkpoint : Agent_core.Checkpoint.t) ->
        let messages, dropped =
          Runtime_agent.strip_unsupported_modality_messages
            caps
            checkpoint.messages
        in
        Some { checkpoint with messages }, dropped
    in
    let dropped =
      Runtime_agent.merge_modality_counts
        (Runtime_agent.merge_modality_counts goal_dropped initial_dropped)
        checkpoint_dropped
    in
    (match Runtime_agent.media_degrade_note ~runtime_id dropped with
     | None when delegated_images = 0 && media_projected = [] ->
       (* [required] is non-empty -- that is why the decision was
          [No_capable_runtime]; a non-PDF document is always projected, so
          its empty [required] never lands here -- yet nothing was
          strippable, so there is no
          text-only turn to offer and the provider capability floor will reject
          this attempt. Say so here. Falling through in silence is what left the
          operator with a bare provider capability error and no record that
          RFC-0265 had run and given up. Unsupported mixed bundles project
          every media kind; this arm therefore signals that a projector did
          not cover a block reported by the capability scan. *)
       Log.Keeper.warn
         "%s: RFC-0265 media degrade unavailable on %s -- required %s, nothing \
          strippable; the capability floor rejects this attempt"
         keeper_name
         runtime_id
         (String.concat "," required);
       emit_runtime_manifest
         ~status:"degrade_unavailable"
         ~decision:
           (Keeper_runtime_manifest.with_payload_role
              ~payload_role:Keeper_runtime_manifest.Operator_evidence
              (`Assoc
                [ ("routing_action", `String "media_degrade_unavailable")
                ; ("routing_reason", `String "required_media_not_strippable")
                ; ("degraded_runtime_id", `String runtime_id)
                ; ( "required_modalities"
                  , `String (String.concat "," required) )
                ]))
         Keeper_runtime_manifest.Runtime_routed;
       unchanged
     | note ->
       (match note, media_projected with
        | None, (_ :: _ as projected) ->
          Log.Keeper.info
            "%s: media projected on %s -- %s become attachment readings or \
             unavailable markers"
            keeper_name runtime_id (modality_counts_summary projected);
          emit_runtime_manifest
            ~status:"degraded"
            ~decision:(degradation_decision ~runtime_id (Projected projected))
            Keeper_runtime_manifest.Runtime_routed
        | _ -> ());
       Option.iter
         (fun _ ->
           Log.Keeper.warn
             "%s: RFC-0265 media degrade on %s -- dropped %s, continuing text-only"
             keeper_name runtime_id (modality_counts_summary dropped);
           emit_runtime_manifest
             ~status:"degraded"
             ~decision:(degradation_decision ~runtime_id (Dropped dropped))
             Keeper_runtime_manifest.Runtime_routed)
         note;
       let goal_with_note =
         stripped_goal
         @ (match note with
            | None -> []
            | Some text -> [ Agent_core.Types.text_block text ])
       in
       let dispatch_prefix =
         match stripped_checkpoint with
         | Some (checkpoint : Agent_core.Checkpoint.t) -> checkpoint.messages
         | None -> stripped_initial
       in
       let replay_projection =
         match goal_blocks with
         | Some canonical_blocks when canonical_blocks <> goal_with_note ->
           (* Agent_input.append_user_input appends this exact sanitized User
              message after the seed history. Record the boundary now, before
              the provider can append answers, tools or injected context. *)
           let input_message blocks =
             Agent_core.Types.make_message
               ~metadata:goal_metadata
               ~role:Agent_core.Types.User
               (List.map
                  (function
                    | Agent_core.Types.Text text ->
                      Agent_core.Types.Text (Llm_provider.Utf8_sanitize.sanitize text)
                    | (Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _ | Agent_core.Types.ToolReference _ | Agent_core.Types.ToolResult _ | Agent_core.Types.Image _ | Agent_core.Types.Document _ | Agent_core.Types.Audio _) as block -> block)
                  blocks)
           in
           Keeper_replay_prefix.media_degraded_with_current_input
             ~canonical_prefix:initial_messages ~dispatch_prefix
             ~canonical_input:(input_message canonical_blocks)
             ~dispatch_input:(input_message goal_with_note)
         | Some _ | None ->
           Keeper_replay_prefix.media_degraded
             ~canonical_prefix:initial_messages ~dispatch_prefix
       in
       { attempt_goal_blocks =
           (match goal_blocks, goal_with_note with
            | None, [] -> None
            | _ -> Some goal_with_note)
       ; attempt_initial_messages = stripped_initial
       ; attempt_agent_core_checkpoint = stripped_checkpoint
       ; attempt_replay_prefix_projection = replay_projection
       })

let admit ~input_source ?project_media ~media_store
    ~project_images ~keeper_name ~emit_runtime_manifest ~goal_blocks ~goal_metadata
    ~initial_messages ~agent_core_checkpoint ~runtime_id
    (runtime : Runtime_instance.t) =
  match input_source, runtime.execution with
  | Keeper_request_source.Keeper_history _, Runtime_execution.Agent_core _ ->
    canonical ~goal_blocks ~initial_messages ~agent_core_checkpoint
  | Keeper_request_source.Sessionless _,
      (Runtime_execution.Agent_core _ | Codex_app_server _ | Claude_code _
       | Acp _)
  | Keeper_request_source.Keeper_history _,
      (Runtime_execution.Codex_app_server _ | Claude_code _
       | Acp _) ->
    project_input_for_attempt ?project_media ~media_store ~project_images
      ~keeper_name ~emit_runtime_manifest ~goal_blocks ~goal_metadata
      ~initial_messages ~agent_core_checkpoint ~runtime_id runtime

(* A request can carry media that did not exist at candidate admission: tools
   append their original results to Agent history before the next request.
   Decide against the complete selected bundle each time, so a newly added
   image also changes the treatment of a native document on a runtime that
   cannot accept their mixed bundle. The walk owns both projectors and their
   memo; this view never writes back into canonical history. *)
module Request_image_map = Map.Make (struct
  type t = string * Agent_core.Types.media_source
  let compare = Stdlib.compare
end)

let prepare_request_images ~eager_images ~project_images messages =
  let rec collect_eager keys blocks =
    List.fold_left (fun keys (block : Agent_core.Types.content_block) ->
      match block with
      | Image { media_type; source } -> Request_image_map.add (media_type, source) () keys
      | ToolResult { content_blocks = Some nested; _ } -> collect_eager keys nested
      | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolReference _ | ToolResult { content_blocks = None; _ } | Document _ | Audio _ -> keys)
      keys blocks
  in
  let eager = collect_eager Request_image_map.empty eager_images in
  (* One source has one captured result in this request. A selected duplicate
     of a current-goal image shares its eager reading, including an occurrence
     in older history. Prefix checks inspect these actual projected bytes. *)
  let rec capture images blocks =
    List.fold_left (fun images (block : Agent_core.Types.content_block) ->
      match block with
      | Image { media_type; source } ->
        let key = media_type, source in
        if Request_image_map.mem key images then images
        else
          let mode = if Request_image_map.mem key eager
            then Keeper_vision_ingest.Eager else Store_only in
          let projected = project_images ~mode [block] in
          Request_image_map.add key projected.Keeper_vision_ingest.blocks images
      | ToolResult { content_blocks = Some nested; _ } -> capture images nested
      | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolReference _ | ToolResult { content_blocks = None; _ } | Document _ | Audio _ -> images)
      images blocks
  in
  List.fold_left (fun images (message : Agent_core.Types.message) ->
    capture images message.content) Request_image_map.empty messages

let project_prepared_request_images images blocks =
  let rec project reversed = function
    | [] -> Ok (List.rev reversed)
    | (block : Agent_core.Types.content_block) :: rest ->
      match block with
      | Image { media_type; source } ->
        (match Request_image_map.find_opt (media_type, source) images with
         | Some captured -> project (List.rev_append captured reversed) rest
         | None -> Error (Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig
               { field = "media.prepared_projection"
               ; detail = "Image source was not included in this request preparation" })))
      | ToolResult ({ content_blocks = Some nested; _ } as result) ->
        (match project [] nested with
         | Error _ as error -> error
         | Ok content_blocks ->
           project (Agent_core.Types.ToolResult
             { result with content_blocks = Some content_blocks } :: reversed) rest)
      | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolReference _ | ToolResult { content_blocks = None; _ } | Document _ | Audio _ ->
        project (block :: reversed) rest
  in
  project [] blocks

(* The images of a request go as pixels: the runtime takes images and the
   request's other media kinds do not make it project them all. *)
let plan_takes_images { caps; project_all_media; required = _ } =
  caps.Llm_provider.Capabilities.supports_image_input && not project_all_media

let takes_images_directly runtime messages =
  match projection_for runtime ~goal_blocks:[] ~initial_messages:messages ~checkpoint_messages:[] with
  | None -> true
  | Some plan -> plan_takes_images plan

let prepare_request ~eager_images ~on_prepared ~prepare_media ~project_images
    (runtime : Runtime_instance.t) : Keeper_history_projection.preparation =
  fun messages ->
    (* The plan and the projection walk every selected message. The images and
       the readings between them can ask a model, so they stay on this fiber. *)
    match
      Keeper_message_measurement.offload_model_input_cpu (fun () ->
        projection_for runtime ~goal_blocks:[] ~initial_messages:messages ~checkpoint_messages:[])
    with
    | None -> Ok (fun messages -> Ok messages)
    | Some ({ required; caps = _; project_all_media = _ } as plan) ->
      let images =
        if plan_takes_images plan then None
        else Some (prepare_request_images ~eager_images ~project_images messages)
      in
      let prepared = prepare_media ~needs_projection:(needs_projection plan)
          (List.map (fun (message : Agent_core.Types.message) -> message.content) messages) in
      let project messages =
        let rec project reversed counts = function
          | [] -> Ok (List.rev reversed, counts)
          | (message : Agent_core.Types.message) :: rest ->
             let open Result.Syntax in
             let* blocks = match images with
               | None -> Ok message.content
               | Some images -> project_prepared_request_images images message.content
             in
             (match Keeper_media_reading.project_prepared prepared blocks with
              | Ok (content, projected) ->
                project ({ message with content } :: reversed)
                  (Runtime_agent.merge_modality_counts counts projected) rest
              | Error error -> Error (Agent_core.Error.Config
                  (Agent_core.Error.InvalidConfig
                    { field = "media.prepared_projection"
                    ; detail = Keeper_media_reading.preparation_error_to_string error })))
        in
        project [] [] messages
      in
      let* _, projected =
        Keeper_message_measurement.offload_model_input_cpu (fun () -> project messages)
      in
      on_prepared ~required ~projected;
      Ok (fun messages -> Result.map fst (project messages))

let retained_media_reader ?source_reader ~input_source projector =
  match (input_source : Keeper_request_source.t) with
  | Sessionless _ -> None
  | Keeper_history _ ->
    Some (fun (attachment : Keeper_client_tool_outbox_media.attachment) ->
      let kind = match attachment.kind with
        | Audio -> Keeper_media_reading.Audio
        | Document -> Keeper_media_reading.Document in
      let stored =
        Option.bind
          (Result.to_option (Agent_core_sha256.of_hex attachment.original.sha256))
          (fun sha256 ->
             Result.to_option
               (Agent_core.History.stored ~sha256 ~bytes:attachment.original.bytes)) in
      match stored with
      | None -> Keeper_media_reading.Unavailable Keeper_media_reading.Invalid_source_reference
      | Some stored -> Keeper_media_reading.read_stored ?source_reader projector
          ~kind ~media_type:attachment.media_type stored)
