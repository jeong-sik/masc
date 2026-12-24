open Result.Syntax
module Host = Keeper_official_client_host
module Session_store = Keeper_official_client_session_store
module Claim = Keeper_official_client_claim
module Session = Keeper_acp_session
module Start_list = Keeper_acp_start_list

(** Unified Keeper projection for persistent ACP v1 official runtimes
    (Antigravity, Kimi Code, Mistral Vibe, Muse Code). *)
module Effect_cell = Keeper_official_client_attempt.Effect_cell

type history_update =
  { keeper_name : string
  ; publish : unit -> unit
  }

let publish_accepted_history ~update = function
  | Error _ -> ()
  | Ok _ ->
    Option.iter
      (fun { keeper_name; publish } ->
         match publish () with
         | () -> ()
         | exception exn ->
           let bt = Printexc.get_raw_backtrace () in
           Llm_provider.Reserved_exn.reraise_if_reserved exn;
           if Keeper_owner_signals.is_owner_cancel_reason exn
           then Printexc.raise_with_backtrace exn bt;
           Log.Keeper.warn
             ~keeper_name
             "ACP accepted history publication failed: %s"
             (Printexc.to_string exn))
      update
;;

let prepare_history_update
      ~keepers_dir
      ~keeper_name
      ~runtime_id
      ~turn_ref
      ~user_input
      ~input_speaker
      ~tool_calls_json
      ~assistant_output
      ~usage_json
      ~created_at
      ~after_append
  =
  let turn_id_text = Ids.Turn_ref.to_string turn_ref in
  let publish () =
    let compaction_epoch_id =
      match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
      | Ok (Some anchor) -> Some anchor.Keeper_compaction.epoch_id
      | Ok None | Error _ -> None
    in
    match
       Keeper_canonical_turn_store.commit_turn
         ~keepers_dir
         ~keeper_id:keeper_name
         ~turn_id:(Ids.Turn_id.of_string turn_id_text)
         ~runtime_kind:Keeper_canonical_turn_store.Acp_cli
         ~runtime_id
         ~user_input
         ~input_speaker
         ~tool_calls_json
         ~assistant_output
         ~usage_json
         ?compaction_epoch_id
         ~created_at
         ()
     with
     | Ok _ -> after_append ()
     | Error err ->
       Log.Keeper.warn
         ~keeper_name
         "canonical turn store commit skipped for ACP turn_id=%s: %s"
         turn_id_text
         (Keeper_canonical_turn_store.store_error_to_string err)
  in
  { keeper_name; publish }
;;

let effective_held_for_resume ~resume_system_notice previously_held =
  match resume_system_notice with
  | None -> previously_held
  | Some _ ->
    List.filter
      (fun (entry : Session_store.held_context) ->
         not
           (List.exists
              (fun block -> entry.context = Session_store.Context_block block)
              Host.standing_system_blocks))
      previously_held
;;

(* ── Main Keeper ACP turn execution ───────────────────────────────────────── *)

(* A profile masc writes for the host is part of the session's tool surface:
   a Kimi Code session keeps the tools recorded when it was created, even when
   it is loaded with another profile in place. *)
let host_tool_profile ~driver native_posture =
  match driver, native_posture with
  | Runtime_acp_driver.Kimi_code, Runtime_native_tools.Native_none ->
    Some Runtime_kimi_agent_profile.surface_revision
  | Runtime_acp_driver.Kimi_code, (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full)
  | ( (Runtime_acp_driver.Antigravity | Runtime_acp_driver.Mistral_vibe | Runtime_acp_driver.Muse_code | Runtime_acp_driver.Grok_build)
    , ( Runtime_native_tools.Native_none
      | Runtime_native_tools.Native_read
      | Runtime_native_tools.Native_full ) ) -> None
;;

let reconcile_prepared_tools ?account_home ?continuation ~driver ~native_posture ~claim_plan
      (prepared : Host.prepared_turn) =
  let digest = Session_store.tool_surface_sha256 ?account_home ~native_posture prepared.tools in
  let prepared_digest =
    match prepared.tools with
    | [] -> digest
    | _ :: _ ->
        (* Prior ACP sessions hashed the declared tools before hooks. A
           nonempty digest could therefore describe an empty bridge. Old empty
           digests are conclusive: a hook can remove tools but cannot add any. *)
        Agent_core_sha256.(digest_string ("masc.acp.prepared-tools.v1\000" ^ digest) |> to_hex)
  in
  let tool_surface_sha256 =
    match host_tool_profile ~driver native_posture with
    | None -> prepared_digest
    | Some profile ->
      Agent_core_sha256.(
        digest_string ("masc.acp.host-tool-profile.v1\000" ^ profile ^ "\000" ^ prepared_digest)
        |> to_hex)
  in
  match continuation with
  | Some (checkpoint : Keeper_semantic_execution.official_client_checkpoint)
    when not (String.equal checkpoint.tool_surface_sha256 tool_surface_sha256) ->
      Error (Keeper_official_client_session_refusal.core_error
               Keeper_official_client_session_refusal.Gate_continuation_unresumable)
  | Some _ | None ->
      Ok (Session_store.reconcile_tool_surface claim_plan ~tool_surface_sha256, tool_surface_sha256)
;;

(* Antigravity advertises built-in host tools whose calls MASC rejects under
   [Native_none] isolation. Carry operator-managed posture guidance through
   [Prompt_registry] (matching [keeper.codex.native_read]) so the model routes
   commands and workspace access through MASC MCP tools instead of treating
   host policy refusals as operator denial. *)
let native_posture_note ~driver = function
  | Runtime_native_tools.Native_none when Runtime_acp_driver.equal_driver driver Runtime_acp_driver.Antigravity ->
    Prompt_registry.render_prompt_template Prompt_names.keeper_antigravity_native_none []
    |> Result.map (fun note ->
      match String.trim note with
      | "" -> []
      | trimmed -> [ trimmed ])
  | Runtime_native_tools.Native_none
  | Runtime_native_tools.Native_read
  | Runtime_native_tools.Native_full -> Ok []
;;

(* A local framing limit is discovered before the prompt is sent. The
   owner of this attempt can reassemble only after the unsent claim has
   been released and the host mutex has been returned. *)
type local_fit =
  { reduce : unit -> bool
  ; mutable reduced : bool
  ; mutable released : bool
  }

let run_without_lifecycle
      ~local_fit
      ~response_clock
      ~continuation_channel
      ~on_guidance_prepared
      ~on_official_execution_ready
      ~on_input_never_sent
      ~input_started
      ~result_scope
      ~capacity_bytes
      ~unbounded_capacity_bytes
      ~input_limit
      ~force_fresh_retry
      ~input_source
      ~keeper_turn_ref
      ~input_speaker
      ~media_store
      ~argument_source
      ~official_task_reference
      ~composed_context
      ~accepts_image_input
      ~on_session_settled
      ~on_results_ready
      ~on_history_ready
      ~official_client_continuation
      ~retained_results
      ~required_native_posture
      ~runtime_id
      ~host
      ~configured_reasoning_effort
      ~keeper_name
      ~keeper_turn_id
      ~on_model_input_window_observation
      ~carried_front_seed
      ~librarian_front
      ~on_carried_front
      ~turn_start
      ~history_front
      ~pre_tool_rejects
      ~base_path
      ~goal
      ~goal_blocks
      ~system_prompt
      ~tools
      ~loading_plan
      ~initial_messages
      ~model_input_projection
      ~on_transmitted_model_input
      ~hooks
      ~context_injector
      ~context
      ~terminal_effect_state
      ~on_official_client_tool_boundary
      ~on_official_client_result_handoff
      ~on_native_tool_completion
      ~on_native_action
      ~on_usage_report
      ~on_tool_execution
      ~event_bus
      ~raw_trace
      ~on_event
      ~effect_cell
      ~(config : Runtime_execution.acp_client)
  : (Runtime_agent.run_result, Agent_core.Error.t) result
  =
  (* Each local fit and provider overflow retry comes back through here.
     Recheck the original binding before touching its session or starting
     a child. A refusal after a sent prompt cannot undo that dispatch. *)
  let* () =
    Runtime_account_access.recheck_host host (Acp_client config.driver)
    |> Result.map_error Keeper_turn_account.account_refused
    |> Keeper_official_client_attempt.before_input
         ~input_started:!input_started ~on_input_never_sent
  in
  let native_client = Keeper_native_posture.acp config in
  let runtime_label = Keeper_native_posture.label native_client in
  let profile = Runtime_acp_profile.profile_of_driver config.driver in
  let hooks = Option.value hooks ~default:Agent_core.Hooks.empty in
  let receipts =
    Option.map
      (fun notify ->
         Keeper_official_client_tool_receipts.create
           ~delivery:Keeper_official_client_tool_receipts.Immediate
           ~notify)
      on_tool_execution
  in
  let tool_hooks =
    match receipts with
    | None -> hooks
    | Some r -> Keeper_official_client_tool_receipts.hooks r hooks
  in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let* env =
    match Eio_context.get_env_opt () with
    | Some env -> Ok env
    | None -> Error (Keeper_acp_error.internal_error "Eio standard environment is not initialized for ACP runtime")
  in
  let* git_author_environment =
    Keeper_id.Keeper_name.of_string keeper_name
    |> Result.map Host.git_author_environment
    |> Result.map_error (Keeper_acp_error.config_error ~field:"keeper_name")
  in
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:5.0 in
  let* ({ Claim.stored = stored_session; plan = claim_plan; _ } as found) =
    Claim.find ~base_path ~keeper_name ~client_kind:Acp ~runtime_id
  in
  let posture_source =
    Runtime_native_tools.posture_source_of_required required_native_posture
  in
  let* { Keeper_native_posture.posture = native_posture; sandbox_profile; _ } =
    Keeper_native_posture.resolve ~base_path ~keeper_name ~posture_source native_client
    |> Keeper_official_client_attempt.before_input
         ~input_started:!input_started ~on_input_never_sent
  in
  (* Built-in reads do not pass masc: their writers go on the session
     record before the turn runs (RFC a-turn-that-read-others-text-asks-before-acting-outward §3.5).
     The agent is given masc's server alone, so no declared server runs. *)
  let* () =
    Keeper_tool_entry.record_native_reads ~base_path ~keeper_name ~input_source
      ~declared_servers:false native_posture
  in
  (* Before the session claim, so a refusal leaves no claim to settle. *)
  let* native_cwd =
    Keeper_acp_host.native_cwd_of_posture ~config_dir:(Env_config_core.masc_config_dir_opt ())
      ~temp_dir:(Filename.get_temp_dir_name ()) ~base_path ~keeper_name ~sandbox_profile
      ~driver:config.driver ~posture_source native_posture
  in
  let* skills_dirs =
    match native_posture with
    | Runtime_native_tools.Native_none -> Ok []
    | Runtime_native_tools.Native_read | Runtime_native_tools.Native_full ->
      Keeper_acp_host.declared_skills_dirs ~config_dir:(Env_config_core.masc_config_dir_opt ()) ~base_path
        config
  in
  (* The folders MASC's answer lets a [Native_read] host read. *)
  let* read_roots =
    match native_posture, native_cwd with
    | Runtime_native_tools.Native_read, Keeper_acp_pool.Keeper_folder dir ->
      List.fold_right
        (fun folder roots ->
           let* roots = roots in
           Runtime_acp_permission.read_root_of_dir folder
           |> Result.map (fun root -> root :: roots)
           |> Result.map_error (Keeper_acp_error.config_error ~field:"acp.native_workspace"))
        (dir :: skills_dirs) (Ok [])
    | Runtime_native_tools.Native_read, Keeper_acp_pool.Isolated_per_spawn
    | ( (Runtime_native_tools.Native_none | Runtime_native_tools.Native_full)
      , (Keeper_acp_pool.Keeper_folder _ | Keeper_acp_pool.Isolated_per_spawn) ) -> Ok []
  in
  (* As on Claude Code and Codex, a sessionless input starts a session of its
     own whatever the store holds, and settles none. Its host saves in a
     folder that goes with it, so no later host could load the session. *)
  let* claim_session, keeps_session, kept_home =
    match input_source with
    | Keeper_request_source.Sessionless _ -> Ok (Claim.Unsaved, false, None)
    | Keeper_request_source.Keeper_history _ ->
      let* kept_home = Keeper_acp_host.kept_home_of_driver ~base_path ~keeper_name config.driver in
      Ok (Claim.Saved, true, kept_home)
  in
  let* posture_notes =
    native_posture_note ~driver:config.driver native_posture
    |> Result.map_error
         (Keeper_internal_error.guidance_preparation_unavailable
            ~field:Prompt_names.keeper_antigravity_native_none)
  in
  let* () = on_guidance_prepared () in
  let before_send =
    Keeper_request_source.before_fork_write input_source on_guidance_prepared
    |> Option.map (fun check () ->
        check ()
        |> Keeper_official_client_attempt.before_input
             ~input_started:!input_started ~on_input_never_sent) in
  let* () =
    match official_client_continuation with
    | None -> Ok ()
    | Some (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
      (* Refuse a different stored turn before invoking its hooks. The actual
         tool surface can be checked only after before_turn_params. *)
      Session_store.validate_continuation
        ~checkpoint ~expected:stored_session ~client_kind:Acp ~runtime_id
        ~tool_surface_sha256:checkpoint.tool_surface_sha256
      |> Result.map_error (fun (_ : string) ->
          Keeper_official_client_session_refusal.core_error
            Keeper_official_client_session_refusal.Gate_continuation_unresumable)
  in
  (* What the person asked, for a turn that continues their request. A resume
     sends it in front of the prompt ([Host.is_carried_on_resume]). It is not a
     message of the history, which a compaction reads. *)
  let* historical_task_message =
    match official_task_reference with
    | None -> Ok None
    | Some reference ->
      Keeper_official_task_reference.message ~current:official_client_continuation reference
      |> Result.map Option.some
      |> Result.map_error Keeper_official_client_session_refusal.core_error
  in
  (* Run hooks once at the planned ordinal. The prepared surface, like the
     canonical context, can still require a fresh vendor session. *)
  let hook_turn_count = claim_plan.turn_count in
  let* goal_text, goal_images =
    match goal_blocks with
    | None -> Ok (goal, [])
    | Some blocks ->
      if accepts_image_input
      then
        Host.text_and_images_of_blocks
          ~media_store
          ~runtime_label
          ~field:"goal_blocks"
          blocks
      else
        Host.text_of_blocks ~runtime_label ~field:"goal_blocks" blocks
        |> Result.map (fun t -> t, [])
  in
  let* () =
    Runtime_official_client_tool.validate_image_inputs goal_images
    |> Result.map_error (Keeper_acp_error.config_error ~field:"goal_blocks")
  in
  let* prepared =
    Host.prepare_turn
      ~composed_context
      ~configured_reasoning_effort
      ~runtime_label
      ~keeper_name
      ~turn_count:hook_turn_count
      ~system_prompt
      ~tools
      ~initial_messages:(Option.to_list historical_task_message @ initial_messages)
      ~model_input_projection:None
      ~hooks:(Some hooks)
  in
  let* claim_plan, tool_surface_sha256 =
    reconcile_prepared_tools ?account_home:config.oauth_source ?continuation:official_client_continuation
      ~driver:config.driver ~native_posture ~claim_plan prepared
  in
  let system_guard =
    Host.canonical_system_guard
      ~raw_system_prompt:prepared.system_prompt
      ~static_notes:posture_notes
      ~composed_context:prepared.composed_context
  in
  let { Keeper_canonical_source.message_count; sha256 = snapshot_sha256 } =
    Keeper_canonical_source.of_turn ~history_front ~system_guard ~initial_messages
      ~nudges:(Start_list.nudges_after ~initial:initial_messages prepared.messages)
  in
  let prepared =
    match posture_notes with
    | [] -> prepared
    | notes ->
      let system_prompt =
        (prepared.Host.system_prompt :: notes)
        |> List.filter (fun piece -> String.trim piece <> "")
        |> String.concat "\n\n"
        |> String.trim
      in
      { prepared with Host.system_prompt }
  in
  let* claim_plan =
    match official_client_continuation with
    | Some _ when Option.is_some claim_plan.previous_settlement ->
      Session_store.validate_unchanged_context ~expected:stored_session ~snapshot_sha256
      |> Result.map (fun () -> claim_plan)
      |> Result.map_error (fun reason ->
        Keeper_official_client_session_refusal.core_error
          (Session_store.gate_context_refusal reason))
    | Some _ | None ->
      let reconciled =
        Session_store.reconcile_context claim_plan ~expected:stored_session ~snapshot_sha256
      in
      (match claim_plan.previous_settlement, reconciled.previous_settlement with
       | Some { session_id; _ }, None ->
         Log.Keeper.info
           "acp: keeper=%s vendor session %s did not settle against current canonical history and system prompt; starting a fresh session"
           keeper_name
           session_id
       | Some _, Some _ | None, (Some _ | None) -> ());
      Ok reconciled
  in
  let turn_count = claim_plan.turn_count in
  let* (results : Keeper_acp_prompt.results) =
    retained_results prepared |> Result.map_error Keeper_acp_error.internal_error
  in
  let carrier = results.start_carrier in
  let planned_fresh_rollover =
    Option.is_none official_client_continuation
    &&
    match claim_plan.previous_settlement with
    | None -> false
    | Some { session_id; _ } ->
      force_fresh_retry
      || Keeper_acp_rollover.rollover_marker_matches ~base_path ~keeper_id:keeper_name ~runtime_id ~session_id
  in
  let is_resume =
    keeps_session
    && Option.is_some claim_plan.previous_settlement
    && not planned_fresh_rollover
  in
  let raw_prepared_messages = prepared.messages in
  (* Only history enters the range projection. Each cut reserves the
     results in the form that the same run will append afterwards. *)
  let reserved_bytes () =
    String.length prepared.system_prompt
    + String.length goal_text
    + Option.fold ~none:0 ~some:Host.measure_message_bytes
        (Keeper_client_tool_outbox.carrier_message carrier)
  in
  let finish messages =
    try Host.project_source model_input_projection messages with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error
        (Keeper_acp_error.internal_error
           (runtime_label ^ " model input projection raised: " ^ Printexc.to_string exn))
  in
  let sent_start = ref None in
  (* The capacity a start's range is cut to. [history_budget], when given, is
     the history the opening message may carry under the bytes its host keeps
     whole ([Keeper_acp_start_fit]); the window rule's capacity still bounds
     the range. The window reserve stays, so the range holds at most
     [history_budget] bytes under the measure the cut counts in. *)
  let project_start_messages ?history_budget ~prefer_handoff messages =
    let reserved_bytes = reserved_bytes () in
    let start_capacity_bytes =
      match history_budget with
      | None -> capacity_bytes
      | Some budget -> Int.min capacity_bytes (reserved_bytes + budget)
    in
    let project
          ~argument_projection
          ~first_message ~carried_front_seed ~librarian_front ~turn_start ~on_window ~on_front messages
      =
      Host.start_range_projection
        ~input_source
        ?argument_projection
        ~capacity_bytes:start_capacity_bytes
        ~unbounded_capacity_bytes
        ~reserved_bytes
        ?on_model_input_window_observation:on_window
        ?carried_front_seed
        ?librarian_front
        ~on_carried_front:on_front
        ~turn_start
        ~first_message
        ~base_path
        ~keeper_name
        ~runtime_id
        ~finish
        messages
    in
    let observe_front front ~transmitted_bytes ~sends_from =
      Option.iter (fun observe -> observe front ~transmitted_bytes ~sends_from) on_carried_front
    in
    let start =
      Start_list.load
        ~keepers_dir
        ~keeper_id:keeper_name
        ~prefer_handoff
        ~history_front
        ~initial:initial_messages
        messages
    in
    match start with
    | Start_list.From_turn messages ->
      let first_message = Keeper_turn_history.front_first_message history_front in
      (* The same list the host composes from, so atom positions agree. *)
      let openings = Runtime_model_input_tail_window.openings_from ~first_message messages in
      let carried_front_seed =
        match Keeper_request_source.trace_id input_source with
        | None -> carried_front_seed
        | Some session_id ->
          Keeper_acp_start_ledger.seed_past_max_context
            ~keeper_name
            ~runtime_id
            ~session_id
            ~input_limit
            ~librarian_front
            ~turn_start
            ~openings
            carried_front_seed
      in
      project
        ~argument_projection:
          (Option.bind argument_source (fun source ->
             Host.argument_projection source ~tools:prepared.tools ~history_prefix:[]))
        ~first_message
        ~carried_front_seed
        ~librarian_front
        ~turn_start
        ~on_window:on_model_input_window_observation
        ~on_front:(fun front ~transmitted_bytes ~place ->
          sent_start := Some { Keeper_acp_start_ledger.openings; place };
          observe_front
            front
            ~transmitted_bytes
            ~sends_from:(Keeper_request_start.From_message place))
        messages
    | Start_list.From_handoff handoff ->
      (* The recorded fronts and the size ledger hold places in the history.
         This list has none, so neither is read or written for it. Its turns
         hold their tool calls as text, so it has no call or result that could
         go as an address. *)
      project
        ~argument_projection:None
        ~first_message:0
        ~carried_front_seed:None
        ~librarian_front:
          (Option.map (Start_list.read_end ~history:initial_messages handoff) librarian_front)
        ~turn_start:Start_list.turn_start
        ~on_window:
          (Option.map
             (fun observe window -> observe (Start_list.window_observation window))
             on_model_input_window_observation)
        ~on_front:(fun front ~transmitted_bytes ~place:_ ->
          (* A fit before this one may have composed the turn's list. *)
          sent_start := None;
          observe_front
            front
            ~transmitted_bytes
            ~sends_from:Keeper_request_start.From_handoff_list)
        (Start_list.messages start)
  in
  let* messages =
    if is_resume
    then finish raw_prepared_messages
    else (
      let prefer_handoff =
        Keeper_acp_rollover.prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry
      in
      project_start_messages ~prefer_handoff raw_prepared_messages)
  in
  let prepared = { prepared with Host.messages } in
  let* () =
    Keeper_official_task_reference.require_preserved
      ~reference:historical_task_message prepared.messages
    |> Result.map_error Keeper_acp_error.internal_error
  in
  let composed_context = prepared.composed_context in
  let goal_with_handoff =
    if not is_resume
    then goal_text
    else (
      match claim_plan.previous_settlement with
      | None -> goal_text
      | Some { session_id; _ } ->
        Keeper_turn_bridge.prepend_resume_handoff
          ~input_source
          ~base_path
          ~keeper_name
          ~client_kind:Acp
          ~runtime_id
          ~session_id
          ~goal:goal_text)
  in
  (* A resume carries only its delta. A fresh start cannot declare what it
     holds until the host has selected its system channel and the opening
     message has been fitted. Settlement uses the transmitted input below. *)
  let resume_prompt_opt, held_context =
    if is_resume
    then (
      let system_notice = system_guard.resume_system_notice in
      let held =
        Session_store.held_context_for_resume claim_plan ~expected:stored_session
        |> effective_held_for_resume ~resume_system_notice:system_notice
      in
      (* A notice or handoff can make only the resume too large. Keep its
         address decision separate in case the host needs a fresh start. *)
      let delivery =
        Keeper_acp_prompt.resume ~keeper_name ~driver:config.driver ~carrier:results.resume_carrier
          ~held ~system_notice ~goal:goal_with_handoff prepared
      in
      Some delivery.prompt, delivery.held_context)
    else None, []
  in
  let effective_effort =
    Runtime_acp_driver.resolve_effective_effort
      ?turn_effort:prepared.reasoning_effort
      ?model_effort:config.effort
      ()
  in
  let effective_mode =
    Runtime_acp_protocol.resolve_mode_for_posture
      ~driver:config.driver
      ~posture:native_posture
      ~configured_mode:config.mode
  in
  let raw_trace_prompt = Option.value resume_prompt_opt ~default:goal_with_handoff in
  let raw_trace_run =
    Host.start_raw_trace
      ~keeper_name
      ~raw_trace
      ~prompt:raw_trace_prompt
      ~model:(Runtime_acp_driver.model_selection_to_string config.model)
      ?reasoning_effort:(Option.map Llm_provider.Reasoning_effort.to_string effective_effort)
      ()
  in
  let terminal_error = ref None in
  let* dynamic_tools, result_producer =
    Host.dynamic_tools
      ~continuation_channel
      ~result_scope:(Some result_scope)
      ~base_path
      ~arrived_stimuli:(Host.arrived_stimuli_of_input_source input_source)
      ~content_transport:Runtime_official_client_tool.Mcp
      ~accepts_image_input
      ~tool_approval:None
      ~runtime_label
      ~keeper_name
      ~turn_count:hook_turn_count
      ~tools:prepared.tools
      ~loading_plan
      ~hooks:tool_hooks
      ~event_bus
      ~context_injector
      ~context
      ~terminal_effect_state
      ~terminal_error
      ~pre_tool_rejects
      ~raw_trace_run
      ?on_tool_boundary:on_official_client_tool_boundary
      ~on_result_handoff:on_official_client_result_handoff
      ()
    |> Result.map_error (fun err ->
      Host.finish_raw_error ~keeper_name raw_trace_run err;
      err)
  in
  let dynamic_tools =
    List.map
      (Keeper_official_client_attempt.fence_effect_capable_call
         ~observe_effect_attempted:(fun () -> Effect_cell.attempted effect_cell))
      dynamic_tools
  in
  let produced_results = ref None in
  let close_delivery_frontier () =
    if Option.is_none !produced_results
    then
      produced_results :=
        Option.map Keeper_client_tool_outbox.close_delivery_frontier result_producer
  in
  let natural_completion = ref false in
  let context_frontier : Session_store.context_frontier =
    { message_count
    ; delivery = Session_store.Canonical_source_guard { snapshot_sha256 }
    ; acknowledged_turn = None
    ; held_context
    }
  in
  let* claim =
    Claim.take found ~session:claim_session ~tool_surface_sha256 ~context_frontier ~raw_trace_run
  in
  let started_at = Time_compat.now () in
  (* The point at which the host compacts during a turn, against the same limit
     the turn-end rollover reads. *)
  let agent_compaction =
    Option.map
      (fun threshold ->
         { Runtime_acp_protocol.limit_tokens = Llm_provider.Input_budget.to_int input_limit; threshold })
      (Runtime.agent_compaction_threshold_of_runtime_id runtime_id)
  in
  let key : Keeper_acp_pool.key =
    { keeper_name
    ; runtime_id
    ; tool_surface_sha256
    ; process_config_sha256 =
        Keeper_acp_host.process_config_sha256 ~native_posture ~skills_dirs ~agent_compaction config
    ; cwd = native_cwd
    ; dangerously_skip_permissions =
        (native_posture = Runtime_native_tools.Native_full)
    }
  in
  let blocks_of_prompt text =
    Runtime_acp_protocol.Text_block text
    :: List.map
         (fun (img : Runtime_official_client_tool.image_input) ->
            Runtime_acp_protocol.Image_block
              { mime_type = img.media_type; base64_data = img.base64_data })
         goal_images
  in
  let has_effect_attempted () =
    Effect_cell.read effect_cell = Keeper_provider_attempt_effect.Effect_attempted
  in
  let reduce_previous () =
    if not local_fit.reduced
       && Keeper_fork_laws.body_decision Local_limit (has_effect_attempted ()) = Fit_locally
       && local_fit.reduce ()
    then (local_fit.reduced <- true; true)
    else false
  in
  let fitted_start ~use_meta_append ~goal ~prefer_handoff ~whole =
    let* messages =
      match whole with
      | Some messages -> Ok messages
      | None -> project_start_messages ~prefer_handoff raw_prepared_messages
    in
    let project_within ~history_budget =
      project_start_messages ~history_budget ~prefer_handoff raw_prepared_messages
      |> Result.map_error (fun error ->
        if reserved_bytes () + history_budget < capacity_bytes
           && Keeper_context_overflow.is_size_refusal error
        then Keeper_acp_start_fit.Budget_refused
        else Keeper_acp_start_fit.Compose_failed error)
    in
    match
      Keeper_acp_prompt.start ~reduce_previous ~keeper_name ~driver:config.driver ~carrier
        ~use_meta_append ~started_at:(Time_compat.now ()) ~goal ~project_within
        { prepared with Host.messages }
    with
    | Ok { prompt; system_prompt_append; messages } -> Ok (prompt, system_prompt_append, messages)
    | Error (Keeper_acp_start_fit.Failed error) -> Error error
    | Error (Keeper_acp_start_fit.Over over) ->
      let err = Runtime_acp_error.Message_over_client_limit over in
      Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error err);
      Error (Keeper_acp_error.acp_error_to_core_error err)
  in
  let build_fallback_start_prompt ~prefer_handoff ~use_meta_append () =
    (* Resume fallback must run the same canonical hydration + bounded Start
       range projection as a fresh Start, using plain [goal_text] without
       prepending a redundant resume handoff onto the full history. A
       rollover start prefers the handoff list, as a planned one does. *)
    fitted_start ~use_meta_append ~goal:goal_text ~prefer_handoff ~whole:None
  in
  let is_gate_continuation = Option.is_some official_client_continuation in
  let module Response = Keeper_official_client_attempt.Response_clock in
  let execute_with_entry (entry : Keeper_acp_host.pool_entry) ~persistent =
    let evict_or_close () =
      if persistent then Keeper_acp_host.evict_entry_if_same key entry else Runtime_acp_connection.close entry.Keeper_acp_host.client
    in
    let setup_failure err =
      Response.record response_clock (Time_compat.now ());
      if Keeper_acp_error.should_evict_on_session_setup_error err then evict_or_close ();
      Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error err);
      Keeper_acp_error.acp_error_to_core_error ~response_clock err
    in
    let close_session_best_effort sid =
      if (Runtime_acp_connection.capabilities entry.Keeper_acp_host.client).close_session && Runtime_acp_connection.is_alive entry.Keeper_acp_host.client
      then
        ignore
          (Runtime_acp_session.close_session ~timeout_s:1.5 entry.Keeper_acp_host.client ~session_id:sid
           : (unit, Runtime_acp_error.error) result)
    in
    Keeper_acp_host.run_serialized_turn
      ~mutex:entry.Keeper_acp_host.turn_mutex
      ~on_holder_exception:(fun () ->
        Atomic.set entry.Keeper_acp_host.in_flight false;
        evict_or_close ())
      (fun () ->
      Atomic.set entry.Keeper_acp_host.in_flight true;
      Fun.protect
        ~finally:(fun () ->
          entry.Keeper_acp_host.last_used_at <- Time_compat.now ();
          Atomic.set entry.Keeper_acp_host.in_flight false)
        (fun () ->
      let* () =
        if goal_images <> [] && not (Runtime_acp_connection.capabilities entry.Keeper_acp_host.client).image_prompt
        then (
          Claim.fails_as claim (Transient Pre_dispatch_failed);
          Error
            (Agent_core.Error.Provider
               (Llm_provider.Error.ProviderReportedError
                  { provider = "acp"
                  ; error_type = Some "image_input_unsupported"
                  ; detail = Runtime_acp_client.image_input_unsupported_detail config.driver
                  })))
        else Ok ()
      in
      let caps = Runtime_acp_connection.capabilities entry.Keeper_acp_host.client in
      let use_meta_append =
        profile.system_prompt_channel = Runtime_acp_driver.Meta_antigravity_append
        && caps.antigravity_system_prompt_append
      in
      let open_fresh_session ~prompt_text:fresh_prompt ~system_prompt_append:sys_append ~msgs =
        let* session =
          Session.start entry.Keeper_acp_host.session ~close:close_session_best_effort ~open_session:(fun () ->
            Runtime_acp_session.new_session
              entry.Keeper_acp_host.client
              ~cwd:entry.Keeper_acp_host.acp_cwd
              ?before_send
              ?system_prompt_append:sys_append
              ~mcp_server:entry.Keeper_acp_host.mcp_server
              ~additional_directories:skills_dirs
              ~mode:effective_mode
              ~model:config.model
              ?effort:effective_effort
              ())
          |> Result.map_error setup_failure
        in
        Ok (session, false, fresh_prompt, msgs)
      in
      (* Establish, reconfigure, or resume the ACP session on the persistent child. *)
      let* session, resumed, active_prompt_text, transmitted_messages =
        if not is_resume
        then (
          let* start_prompt_text, sys_append, start_msgs =
            fitted_start ~use_meta_append ~goal:goal_with_handoff
              ~prefer_handoff:(Keeper_acp_rollover.prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry)
              ~whole:(Some prepared.messages)
          in
          open_fresh_session
            ~prompt_text:start_prompt_text
            ~system_prompt_append:sys_append
            ~msgs:start_msgs)
        else (
          let active_resume_prompt =
            Option.value resume_prompt_opt ~default:goal_with_handoff
          in
          match claim_plan.previous_settlement, Session.current entry.Keeper_acp_host.session with
          | Some { session_id; _ }, Some session
            when String.equal session_id (Session.info session).session_id ->
            let latest = Runtime_acp_connection.latest_session_context entry.Keeper_acp_host.client ~session_id in
            Session.observe_latest session latest;
            (match
               Keeper_acp_rollover.rollover_before_resume
                 ~is_gate_continuation
                 ~threshold:(Runtime.context_rollover_threshold_of_runtime_id runtime_id)
                 ~input_limit
                 latest
             with
             | Some rollover ->
               Keeper_acp_compaction.compact_for_rollover
                 ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
                 ~keepers_dir
                 ~keeper_id:keeper_name
                 ~history_front
                 ~rollover
                 ~initial_messages
                 ();
               Log.Keeper.info
                 ~keeper_name
                 "ACP session %s reached the rollover threshold after its last turn \
                  settled (%d/%d tokens); compacted anchor and starting a fresh session"
                 session_id
                 rollover.Keeper_acp_rollover.used_tokens
                 rollover.Keeper_acp_rollover.limit_tokens;
               let* start_prompt, start_sys, start_msgs =
                 build_fallback_start_prompt ~prefer_handoff:true ~use_meta_append ()
               in
               open_fresh_session
                 ~prompt_text:start_prompt
                 ~system_prompt_append:start_sys
                 ~msgs:start_msgs
             | None ->
               let* () =
                 Session.reconfigure
                   entry.Keeper_acp_host.client
                   session
                   ~mode:effective_mode
                   ~model:config.model
                   ?effort:effective_effort
                   ()
                 |> Result.map_error setup_failure
               in
               Ok (session, true, active_resume_prompt, prepared.messages))
          | Some { session_id; _ }, _ ->
            Session.close_current entry.Keeper_acp_host.session ~close:close_session_best_effort;
            let resume_outcome =
              if caps.resume_session
              then (
                match
                  Runtime_acp_session.resume_session
                    entry.Keeper_acp_host.client
                    ~session_id
                    ~cwd:entry.Keeper_acp_host.acp_cwd
                    ~mcp_server:entry.Keeper_acp_host.mcp_server
                    ~additional_directories:skills_dirs
                    ~mode:effective_mode
                    ~model:config.model
                    ?effort:effective_effort
                    ()
                with
                | Ok info -> `Resumed info
                | Error (Runtime_acp_error.Rpc_error _ | Runtime_acp_error.Protocol_error _)
                  when caps.load_session && Runtime_acp_connection.is_alive entry.Keeper_acp_host.client ->
                  (match
                     Runtime_acp_session.load_session
                       entry.Keeper_acp_host.client
                       ~session_id
                       ~cwd:entry.Keeper_acp_host.acp_cwd
                       ~mcp_server:entry.Keeper_acp_host.mcp_server
                       ~additional_directories:skills_dirs
                       ~mode:effective_mode
                       ~model:config.model
                       ?effort:effective_effort
                       ()
                   with
                   | Ok info -> `Resumed info
                   | Error err -> `Failed err)
                | Error
                    (( Runtime_acp_error.Invalid_config _
                     | Runtime_acp_error.Login_missing
                     | Runtime_acp_error.Spawn_refused _
                     | Runtime_acp_error.Protocol_error _
                     | Runtime_acp_error.Rpc_error _
                     | Runtime_acp_error.Host_turn_failed _
                     | Runtime_acp_error.Timeout _
                     | Runtime_acp_error.Process_exited _
                     | Runtime_acp_error.Client_closed
                     | Runtime_acp_error.Message_over_client_limit _ ) as err) ->
                  `Failed err)
              else if caps.load_session
              then (
                match
                  Runtime_acp_session.load_session
                    entry.Keeper_acp_host.client
                    ~session_id
                    ~cwd:entry.Keeper_acp_host.acp_cwd
                    ~mcp_server:entry.Keeper_acp_host.mcp_server
                    ~additional_directories:skills_dirs
                    ~mode:effective_mode
                    ~model:config.model
                    ?effort:effective_effort
                    ()
                with
                | Ok info -> `Resumed info
                | Error err -> `Failed err)
              else `Unsupported
            in
            (match resume_outcome with
             | `Resumed info ->
               let session = Session.resume entry.Keeper_acp_host.session info in
               Ok (session, true, active_resume_prompt, prepared.messages)
             | `Unsupported ->
               if is_gate_continuation
               then (
                 Claim.fails_as claim (Transient Pre_dispatch_failed);
                 Error
                   (Keeper_official_client_session_refusal.core_error
                      Keeper_official_client_session_refusal.Gate_continuation_unresumable))
               else (
                 let* fallback_prompt, fallback_sys, fallback_msgs =
                   build_fallback_start_prompt ~prefer_handoff:false ~use_meta_append ()
                 in
                 open_fresh_session
                   ~prompt_text:fallback_prompt
                   ~system_prompt_append:fallback_sys
                   ~msgs:fallback_msgs)
             | `Failed err ->
               let returned_at = Time_compat.now () in
               if Keeper_acp_error.should_evict_on_session_setup_error err then evict_or_close ();
               if is_gate_continuation
               then (
                 (* Gate continuation MUST bind strictly to its settled session;
                    never fall back to a fresh session and run effects there. *)
                 Claim.fails_as claim (Transient Pre_dispatch_failed);
                 Error
                   (Keeper_official_client_session_refusal.core_error
                      Keeper_official_client_session_refusal.Gate_continuation_unresumable))
               else if not (Runtime_acp_connection.is_alive entry.Keeper_acp_host.client)
               then (
                 (* A resume failure followed by a fresh start is no
                    longer the turn's result. Adopt only the returned one. *)
                 Response.record response_clock returned_at;
                 Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error err);
                 Error (Keeper_acp_error.acp_error_to_core_error ~response_clock err))
               else (
                 (* Child restarted or prior session gone: open a clean session with
                    bounded hydrated start prompt + system prompt so zero context is lost. *)
                 let* fallback_prompt, fallback_sys, fallback_msgs =
                   build_fallback_start_prompt ~prefer_handoff:false ~use_meta_append ()
                 in
                 open_fresh_session
                   ~prompt_text:fallback_prompt
                   ~system_prompt_append:fallback_sys
                   ~msgs:fallback_msgs))
          | None, _ ->
            let* start_prompt_text, sys_append, start_msgs =
              fitted_start ~use_meta_append ~goal:goal_with_handoff
                ~prefer_handoff:(Keeper_acp_rollover.prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry)
                ~whole:(Some prepared.messages)
            in
            open_fresh_session
              ~prompt_text:start_prompt_text
              ~system_prompt_append:sys_append
              ~msgs:start_msgs)
      in
      let session_info = Session.info session in
      let session_id = session_info.session_id in
      let effective_model =
        match session_info.current_model_id with
        | Some m when String.trim m <> "" -> m
        | Some _ | None -> Runtime_acp_driver.model_selection_to_string config.model
      in
      let prompt_blocks = blocks_of_prompt active_prompt_text in
      (* [Acp.prompt] makes the same check, but only after the session is
         marked active and the input recorded as sent. A message the host
         would cut is refused here, before either (#41906). *)
      let* () =
        Runtime_acp_profile.check_message_bytes
          config.driver
          ~message_bytes:(Runtime_acp_client.prompt_text_bytes prompt_blocks)
        |> Result.map_error (fun over ->
          ignore (reduce_previous () : bool);
          let err = Runtime_acp_error.Message_over_client_limit over in
          Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error err);
          Keeper_acp_error.acp_error_to_core_error err)
      in
      let position =
        if resumed then Keeper_usage_resolution.Resumed else Keeper_usage_resolution.Fresh
      in
      let allowed_tool_names =
        List.map (fun (tool : Host.dynamic_tool) -> tool.name) dynamic_tools
      in
      let response_or_tool_activity = Atomic.make false in
      let stream =
        Keeper_acp_stream.make_stream_projection
          ~driver:config.driver
          ~mcp_server_name:(Runtime_official_client_mcp_http.server_name entry.Keeper_acp_host.bridge)
          ~server_isolation:(Runtime_acp_connection.mcp_server_isolation entry.Keeper_acp_host.client)
          ~keeper_name
          ~raw_trace_run
          ~model:effective_model
          ~session_id
          ~turn_count
          ~official_turn:hook_turn_count
          ~position
          ~native_posture
          ~allowed_tool_names
          ~receipts
          ~observe_own_call:(Effect_cell.own_call effect_cell)
          ~observe_session_work:(Effect_cell.session_work effect_cell)
          ~observe_activity:(fun () -> Atomic.set response_or_tool_activity true)
          ~on_session_meta_updated:(Session.observe_metadata ~driver:config.driver session)
          ~on_native_action
          ~on_native_tool_completion
          ~on_usage_report
          ~on_event
      in
      let* () = Claim.mark_active claim ~session_id |> Result.map_error Keeper_acp_error.internal_error in
      let* () =
        Claim.mark_turn_starting claim ~session_id |> Result.map_error Keeper_acp_error.internal_error
      in
      let transmitted =
        if resumed then Host.Held_by_client_session
        else Host.Whole_input_transmitted transmitted_messages
      in
      let* () =
        match on_official_execution_ready () with
        | Ok () -> Ok ()
        | Error error ->
          if not !input_started then on_input_never_sent ();
          Claim.fails_as claim (Transient Pre_dispatch_failed);
          Error error
      in
      let record_input () =
        input_started := true;
        results.record_delivery transmitted;
        on_transmitted_model_input transmitted in
      let on_prompt_sent = match before_send with
        | None -> record_input (); None
        | Some _ -> Some record_input in
      (* Under Native_full, built-in CLI tools can perform side effects outside
         MASC's host handlers before a crash or timeout, so fence same-turn
         retry immediately prior to dispatch. *)
      (match native_posture with
       | Runtime_native_tools.Native_full -> Effect_cell.unobserved effect_cell
       | Runtime_native_tools.Native_none | Runtime_native_tools.Native_read -> ());
      Runtime_official_client_mcp_http.begin_turn entry.Keeper_acp_host.bridge;
      Keeper_acp_host.with_slot_lock entry.Keeper_acp_host.turn_slot_mutex (fun () ->
        entry.Keeper_acp_host.turn_slot :=
          Some
            { Keeper_acp_host.client = entry.Keeper_acp_host.client
            ; tools = dynamic_tools
            ; on_tool_started = stream.Keeper_acp_stream.on_tool_started
            ; on_tool_finished = stream.Keeper_acp_stream.on_tool_finished
            });
      let clear_slot () =
        Keeper_acp_host.with_slot_lock entry.Keeper_acp_host.turn_slot_mutex (fun () -> entry.Keeper_acp_host.turn_slot := None)
      in
      let permission_policy =
        Runtime_acp_permission.permission_policy_of_posture
          ~mcp_server_name:(Runtime_official_client_mcp_http.server_name entry.Keeper_acp_host.bridge)
          ~allowed_tool_names
          ~read_roots
          native_posture
      in
      let host_stop_ref = ref None in
      let cancel_settled = ref false in
      (* A host stop discards the prompt's result; its compaction still decides
         what the settlement holds, and its count is what a kept session's next
         prompt compares with. *)
      let prompt_compaction = ref None in
      let prompt_context_used = ref None in
      let baseline_at_start = Session.baseline session in
      let is_gate_pause = function
        | Runtime_official_client_tool.Terminal_tool_boundary
            { outcome = Runtime_official_client_tool.Durable_stimulus_deferred; _ } -> true
        | Runtime_official_client_tool.Terminal_tool_boundary
            { outcome =
                ( Runtime_official_client_tool.Terminal_completed
                | Runtime_official_client_tool.Terminal_failed _ )
            ; _
            } -> false
      in
      let outcome =
        Fun.protect
          ~finally:clear_slot
          (fun () ->
            Watched_work.run
              (fun () ->
                let res =
                  Runtime_acp_client.prompt
                    entry.Keeper_acp_host.client
                    ?before_send
                    ?on_prompt_sent
                    ~session_id
                    ~blocks:prompt_blocks
                    ~permission_policy
                    ~on_event:(fun ev ->
                      if Option.is_none !host_stop_ref then stream.Keeper_acp_stream.on_acp_event ev)
                    ?prior_context_used:(Session.prior_context_used baseline_at_start)
                    ()
                in
                let returned_at = Time_compat.now () in
                (match res with
                 | Ok prompt_res ->
                   prompt_compaction := Some prompt_res.Runtime_acp_client.context_compaction;
                   prompt_context_used := Keeper_acp_usage.effective_context_used prompt_res.Runtime_acp_client.usage;
                   cancel_settled := true
                 | Error (Runtime_acp_error.Rpc_error _ | Runtime_acp_error.Host_turn_failed _) -> cancel_settled := true
                 | Error
                     ( Runtime_acp_error.Invalid_config _
                     | Runtime_acp_error.Login_missing
                     | Runtime_acp_error.Spawn_refused _
                     | Runtime_acp_error.Protocol_error _
                     | Runtime_acp_error.Timeout _
                     | Runtime_acp_error.Process_exited _
                     | Runtime_acp_error.Client_closed
                     | Runtime_acp_error.Message_over_client_limit _ ) -> ());
                `Runtime (returned_at, res))
              ~watcher:(fun () ->
                let stop = Runtime_official_client_mcp_http.await_host_stop entry.Keeper_acp_host.bridge in
                host_stop_ref := Some (Time_compat.now (), stop);
                clear_slot ();
                Runtime_acp_connection.cancel entry.Keeper_acp_host.client ~session_id;
                if persistent && is_gate_pause stop && Runtime_acp_connection.is_alive entry.Keeper_acp_host.client
                then Eio.Time.sleep clock 1.5;
                `Abort stop))
      in
      let outcome =
        match !host_stop_ref, outcome with
        | Some (stopped_at, stop), _ ->
          Response.record response_clock stopped_at;
          `Abort (stop, !cancel_settled)
        | None, `Abort stop -> `Abort (stop, false)
        | None, `Runtime (returned_at, res) ->
          Response.record response_clock returned_at;
          `Runtime res
      in
      match outcome with
      | `Abort (stop, prompt_settled) ->
        stream.Keeper_acp_stream.finish ~stop_reason:Agent_core.Types.PauseTurn ~usage:None;
        (* Keep a live persistent child & session intact across a Gate pause
           ([Durable_stimulus_deferred]) only after Turn 1's cancelled
           [session/prompt] RPC actually settled on the wire, so
           [official_client_continuation] can resume the exact vendor session
           and its isolated workspace without in-flight prompt collisions or
           trailing frame bleed; evict on every other host-stop boundary or
           when cancellation does not settle within the grace window. *)
        let preserve_for_gate_continuation =
          persistent
          && prompt_settled
          && is_gate_pause stop
          && Runtime_acp_connection.is_alive entry.Keeper_acp_host.client
        in
        if preserve_for_gate_continuation
        then Session.stopped session !prompt_context_used
        else evict_or_close ();
        Ok
          (`Stopped
              ( session_id
              , effective_model
              , transmitted
              , stop
              , Session.compaction_reading ~baseline_at_start !prompt_compaction
              , stream.Keeper_acp_stream.observed_tool_calls () ))
      | `Runtime (Ok prompt_res) ->
        let final_usage = Keeper_acp_usage.api_usage_of_acp_usage ~driver:config.driver prompt_res.usage in
        let stream_usage = if Keeper_acp_usage.usage_is_nonzero final_usage then Some final_usage else None in
        stream.Keeper_acp_stream.finish
          ~stop_reason:(Keeper_acp_usage.stop_reason_of_acp_stop_reason prompt_res.stop_reason)
          ~usage:stream_usage;
        let cur_used = Keeper_acp_usage.effective_context_used prompt_res.usage in
        Session.completed session cur_used;
        (* A compaction masc could not rule out counts as one: the session may
           hold the host's summary instead of what was sent, and sending the
           whole World State again is what keeps the next turn whole. *)
        let compacted =
          Session.settlement_clears_held
            ~keeper_name
            ~session_id:prompt_res.Runtime_acp_client.session_id
            (Session.compaction_reading
               ~baseline_at_start
               (Some prompt_res.Runtime_acp_client.context_compaction))
        in
        let rollover =
          Keeper_acp_rollover.rollover_of_usage
            ~threshold:(Runtime.context_rollover_threshold_of_runtime_id runtime_id)
            ~context_used:cur_used
            ~context_size:prompt_res.usage.context_size
            ~input_limit
        in
        (* A fresh session carried a range masc composed: write the agent's
           count for it, so the next start can read the size signal. The count
           is the one the rollover reads ([effective_context_used]): the window
           the agent holds after the turn, the range plus this turn's growth,
           which the next turn's input carries at least. [usage.inputTokens]
           is not used: ACP reports it per turn, summed over every model
           request (and, on Muse, over reviews and observers), so it is no one
           request's input. A resumed
           session sent no range, so its count describes nothing masc chose. *)
        (* No count, no write: an observation without usage would replace the
           count the ledger already holds for this pair. *)
        (match
           ( resumed
           , !sent_start
           , Keeper_request_source.trace_id input_source
           , cur_used )
         with
         | false, Some sent, Some session_id, Some used when used > 0 ->
           let observation =
             Keeper_model_input_ledger.Table.observe
               ~keeper_name
               ~runtime_id
               ~session_id
               ~openings:sent.Keeper_acp_start_ledger.openings
               ~request:
                 (Keeper_acp_start_ledger.ledger_request
                    ~system_prompt:prepared.system_prompt
                    ~tools:prepared.tools
                    sent)
               ~usage:
                 (Keeper_model_input_ledger.usage_of_counts
                    ~input_tokens:used
                    ~cache_read_input_tokens:None)
           in
           Log.Keeper.debug
             ~keeper_name
             "ACP model input ledger runtime=%s %s"
             runtime_id
             (Yojson.Safe.to_string
                (Keeper_model_input_ledger.observation_to_json observation))
         | true, (Some _ | None), (Some _ | None), (Some _ | None)
         | false, None, (Some _ | None), (Some _ | None)
         | false, Some _, None, (Some _ | None)
         | false, Some _, Some _, (Some _ | None) -> ());
        if Option.is_some rollover
        then (
          close_session_best_effort session_id;
          evict_or_close ());
        close_delivery_frontier ();
        Ok
          (`Completed
              ( prompt_res
              , effective_model
              , transmitted
              , resumed
              , compacted
              , rollover
              , stream.Keeper_acp_stream.observed_tool_calls () ))
      | `Runtime (Error err) ->
        if persistent
        then (
          if Keeper_acp_error.should_evict_persistent_child_on_error err || not (Runtime_acp_connection.is_alive entry.Keeper_acp_host.client)
          then Keeper_acp_host.evict_entry_if_same key entry)
        else Runtime_acp_connection.close entry.Keeper_acp_host.client;
        let activity_observed =
          Atomic.get response_or_tool_activity || has_effect_attempted ()
        in
        (* A clean pre-activity context overflow RPC proves the vendor rejected
           the request before running any Native_full built-in effect, so
           [Observation_unavailable] can downgrade cleanly to [No_effect_observed]
           (never clearing [Effect_attempted]). *)
        (match err with
         | Runtime_acp_error.Rpc_error { refusal = Some (Llm_provider.Retry.Signal_context_overflow _); _ }
           when not activity_observed ->
           Effect_cell.quiet effect_cell
         | Runtime_acp_error.Invalid_config _
         | Runtime_acp_error.Login_missing
         | Runtime_acp_error.Spawn_refused _
         | Runtime_acp_error.Protocol_error _
         | Runtime_acp_error.Rpc_error
             { refusal =
                 ( None
                 | Some
                     ( Llm_provider.Retry.Signal_context_overflow _
                     | Llm_provider.Retry.Signal_request_body_too_large _
                     | Llm_provider.Retry.Signal_hard_quota _
                     | Llm_provider.Retry.Signal_rate_limited _
                     | Llm_provider.Retry.Signal_auth_error _
                     | Llm_provider.Retry.Signal_authorization_error _
                     | Llm_provider.Retry.Signal_provider_unavailable _ ) )
             ; _
             }
         | Runtime_acp_error.Host_turn_failed _
         | Runtime_acp_error.Timeout _
         | Runtime_acp_error.Process_exited _
         | Runtime_acp_error.Client_closed
         | Runtime_acp_error.Message_over_client_limit _ -> ());
        let failure, core_err =
          Keeper_acp_error.classify_prompt_error ~response_clock ~is_gate_continuation ~activity_observed err
        in
        Claim.fails_as claim failure;
        Error core_err))
  in
  let pinned_tool_specs = List.map Keeper_acp_host.tool_spec dynamic_tools in
  let run_client () =
    (* The persistent start races a stop. Its initialization error is
       observed before reaping, and adopted only if that start wins. *)
    let initialization = Atomic.make None in
    let on_initialize_error error =
      Atomic.set initialization (Some (error, Time_compat.now ())) in
    let start_failure err =
      (match Atomic.get initialization with
       | Some (observed, at) when observed == err -> Response.record response_clock at
       | Some _ | None -> ());
      Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error err);
      Keeper_acp_error.acp_error_to_core_error ~response_clock err
    in
    match Eio_context.get_root_switch_opt () with
    | Some root_sw when Eio_context.root_switch_on_current_domain () ->
      let* entry =
        Keeper_acp_host.acquire_persistent_entry
          ~on_initialize_error
          ~root_sw
          ~env
          ~proc_mgr
          ~clock
          ~key
          ~native_posture
          ~skills_dirs
          ~agent_compaction
          ~pinned_tool_specs
          ~git_author_environment
          ~kept_home
          ~keeps_session
          ~config
        |> Result.map_error start_failure
      in
      execute_with_entry entry ~persistent:true
    | _ ->
      (* Standalone test / non-owner domain fallback: turn-scoped switch. *)
      Eio.Switch.run (fun sw ->
        let* acp_cwd =
          (match key.cwd with
           | Keeper_acp_pool.Isolated_per_spawn ->
             Runtime_acp_host_folders.create_isolated_workspace ~sw ~prefix:("keeper-" ^ keeper_name) ()
           | Keeper_acp_pool.Keeper_folder dir -> Ok dir)
          |> Result.map_error (fun err ->
            Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error err);
            Keeper_acp_error.acp_error_to_core_error err)
        in
        let turn_slot = ref None in
        let turn_slot_mutex = Stdlib.Mutex.create () in
        let bridge =
          Keeper_acp_host.start_mcp_bridge
            ~driver:config.driver
            ~keeper_name
            ~sw
            ~env
            ~pinned_tool_specs
            ~turn_slot
            ~turn_slot_mutex
        in
        let mcp_server = Runtime_acp_protocol.mcp_http_server_of_bridge bridge in
        let acp_config : Runtime_acp_protocol.config =
          { driver = config.driver
          ; cli_path = config.cli_path
          ; args = config.args
          ; strip_env = config.strip_env
          ; skills_dirs
          ; contributor_mode = config.contributor_mode
          ; start_effort = config.effort
          ; cwd = acp_cwd
          ; oauth_source = config.oauth_source
          ; dangerously_skip_permissions = key.dangerously_skip_permissions
          ; agent_compaction
          ; git_author_environment
          }
        in
        let* client =
          Runtime_acp_client.start
            ~on_initialize_error
            ~sw
            ~proc_mgr
            ~clock
            ~fs:(Eio.Stdenv.fs env)
            ~config:acp_config
            ~mcp_server
            ~native_posture
            ?kept_home
            ~keeps_session
            ~remove_with_host:(Keeper_acp_host.folders_made_for_host key.cwd acp_cwd)
            ~on_host_event:(Keeper_acp_host.observe_host ~keeper_name)
            ()
          |> Result.map_error start_failure
        in
        let entry =
          { client
          ; bridge
          ; mcp_server
          ; acp_cwd
          ; turn_slot
          ; turn_slot_mutex
          ; Keeper_acp_host.turn_mutex = Eio.Mutex.create ()
          ; Keeper_acp_host.in_flight = Atomic.make false
          ; Keeper_acp_host.last_used_at = Time_compat.now ()
          ; Keeper_acp_host.session = Session.create ()
          ; Keeper_acp_host.stop_owner = ignore
          }
        in
        (* A turn-scoped child has no pool owner. Close stdin before
           the switch cancels its process daemon, including on an early
           session refusal. Some terminal paths have already closed it. *)
        Fun.protect
          ~finally:(fun () -> if Runtime_acp_connection.is_alive client then Runtime_acp_connection.close client)
          (fun () -> execute_with_entry entry ~persistent:false))
  in
  let stage_history ~tool_calls_json ~assistant_output ~usage_json ~after_append =
    match input_source, keeper_turn_ref with
    | Keeper_request_source.Keeper_history _, Some turn_ref ->
      on_history_ready
        (prepare_history_update
           ~keepers_dir
           ~keeper_name
           ~runtime_id
           ~turn_ref
           ~user_input:goal
           ~input_speaker
           ~tool_calls_json
           ~assistant_output
           ~usage_json
           ~created_at:(Time_compat.now ())
           ~after_append)
    | Keeper_request_source.Keeper_history _, None
    | Keeper_request_source.Sessionless _, (Some _ | None) -> ()
  in
  (* The exact range and receipt form sent by a fresh session can differ
     from the planned start or resume. Compaction invalidates either set. *)
  let settle ~session_id ~turn_id ~transmitted ~clear =
    let held_context =
      if clear
      then []
      else (
        match transmitted with
        | Host.Held_by_client_session -> held_context
        | Host.Whole_input_transmitted messages ->
          Host.start_held_context ~turn_observation:prepared.turn_observation
            ?composed_context messages)
    in
    Claim.settle ~holding:held_context claim ~session_id ~turn_id
  in
  let turn_result =
    Claim.run claim (fun () ->
      match run_client () with
      | Error err -> Error err
      | Ok
          (`Stopped
              (session_id, effective_model, transmitted, stop, stopped_compaction, acp_tool_calls_json))
        ->
        let turn_id = Keeper_acp_usage.provider_turn_identity ~session_id ~turn_count in
        let* () =
          Claim.mark_turn_started claim ~session_id ~turn_id
          |> Result.map_error Keeper_acp_error.internal_error
        in
        Claim.fails_as claim (Recovery Host_hook_failed);
        let latency_ms =
          Int.of_float (Float.max 0.0 ((Time_compat.now () -. started_at) *. 1000.0))
        in
        let projected =
          Host.host_stop_result
            ~keeper_name
            ?keeper_turn_id
            ~runtime_id
            ~model:effective_model
            ~session_id
            ~turn_id
            ~provider_turn_ordinal:hook_turn_count
            ~turns_used:turn_count
            ~latency_ms:(Some latency_ms)
            ~request_context:None
            stop
        in
        let* () =
          match projected with
          | Error _ -> Ok ()
          | Ok result ->
            Host.invoke_turn_completion_hooks
              ~runtime_label
              ~keeper_name
              ~turn_count:hook_turn_count
              ~hooks
              result.response
        in
        (* The same rule as a completed turn: a compaction the stopped prompt
           saw, or one masc cannot rule out, clears held_context. *)
        let compacted =
          Session.settlement_clears_held ~keeper_name ~session_id stopped_compaction
        in
        let* settled = settle ~session_id ~turn_id ~transmitted ~clear:compacted in
        if planned_fresh_rollover || force_fresh_retry
        then Keeper_acp_rollover.clear_rollover_marker ~base_path ~keeper_id:keeper_name;
        Option.iter on_session_settled settled;
        (* Keep the tools of host-stopped turns in replay once accepted.
           These turns have no visible assistant text. *)
        (match projected with
         | Ok _ ->
           stage_history
             ~tool_calls_json:acp_tool_calls_json
             ~assistant_output:""
             ~usage_json:(`Assoc [])
             ~after_append:(fun () -> ())
         | Error _ -> ());
        projected
      | Ok
          (`Completed
              ( prompt_res
              , effective_model
              , transmitted
              , resumed
              , compacted
              , rollover
              , acp_tool_calls_json )) ->
        natural_completion := true;
        let session_id = prompt_res.session_id in
        let turn_id = Keeper_acp_usage.provider_turn_identity ~session_id ~turn_count in
        let* () =
          Claim.mark_turn_started claim ~session_id ~turn_id
          |> Result.map_error Keeper_acp_error.internal_error
        in
        Claim.fails_as claim (Recovery Host_hook_failed);
        let* () =
          match !terminal_error with
          | None -> Ok ()
          | Some detail -> Error (Keeper_acp_error.internal_error detail)
        in
        let latency_ms =
          Int.of_float (Float.max 0.0 ((Time_compat.now () -. started_at) *. 1000.0))
        in
        let usage = Keeper_acp_usage.api_usage_of_acp_usage ~driver:config.driver prompt_res.usage in
        (* The cache counts the stream report and the completion hook both
           carry. *)
        let reported_cache = Keeper_acp_usage.reported_cache_usage_of_acp_usage prompt_res.usage in
        let nonzero_usage = Keeper_acp_usage.usage_is_nonzero usage in
        Keeper_acp_usage.log_usage_source ~keeper_name ~turn_id prompt_res.usage_source;
        (match on_usage_report with
         | Some report ->
           Option.iter
             report
             (Keeper_acp_usage.client_usage_report
                ~driver:config.driver
                ~official_turn:hook_turn_count
                ~response_id:turn_id
                ~model:effective_model
                ~conversation_id:session_id
                ~position:
                  (if resumed
                   then Keeper_usage_resolution.Resumed
                   else Keeper_usage_resolution.Fresh)
                ~vendor_total_tokens:(Some prompt_res.usage.total_tokens)
                prompt_res.usage)
         | None -> ());
        let media_blocks =
          List.map
            (fun (media : Runtime_acp_media.media_output) ->
               Agent_core.Types.Image
                 { media_type = media.mime_type
                 ; source =
                     Llm_provider.Types.Base64
                       (Base64.encode_string media.data_bytes)
                 })
            prompt_res.media_outputs
        in
        let text_blocks =
          if String.equal prompt_res.text "" && media_blocks <> []
          then []
          else [ Agent_core.Types.Text prompt_res.text ]
        in
        let content =
          (if String.trim prompt_res.thought <> ""
           then
             [ Agent_core.Types.Thinking
                 { signature = None; content = prompt_res.thought }
             ]
           else [])
          @ text_blocks
          @ media_blocks
        in
        let response : Agent_core.Types.api_response =
          { id = turn_id
          ; model = effective_model
          ; unreadable_tool_uses = []
          ; stop_reason = Keeper_acp_usage.stop_reason_of_acp_stop_reason prompt_res.stop_reason
          ; content
          ; usage = if nonzero_usage then Some usage else None
          ; telemetry =
              Some
                { Agent_core.Types.default_inference_telemetry with
                  request_latency_ms = Some latency_ms
                ; canonical_model_id = Some effective_model
                ; reported_cache_usage =
                    if nonzero_usage then Some reported_cache else None
                }
          }
        in
        let* () =
          Host.invoke_turn_completion_hooks
            ~runtime_label
            ~keeper_name
            ~turn_count:hook_turn_count
            ~hooks
            response
        in
        let* settled =
          settle ~session_id ~turn_id ~transmitted ~clear:(compacted || Option.is_some rollover)
        in
        Option.iter on_session_settled settled;
        (* The host can still refuse the response after the vendor settled.
           Its resolution owns publication of this row and its compaction. *)
        (let usage_json =
           if nonzero_usage
           then
             `Assoc
               [ "input_tokens", `Int usage.Agent_core.Types.input_tokens
               ; "output_tokens", `Int usage.Agent_core.Types.output_tokens
               ; "cache_creation_input_tokens", `Int usage.Agent_core.Types.cache_creation_input_tokens
               ; "cache_read_input_tokens", `Int usage.Agent_core.Types.cache_read_input_tokens
               ; "total_tokens", `Int prompt_res.usage.total_tokens
               ]
           else `Assoc []
         in
         let after_append () =
           Option.iter
             (fun rollover ->
                Keeper_acp_compaction.compact_for_rollover
                  ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
                  ~keepers_dir
                  ~keeper_id:keeper_name
                  ~history_front
                  ~rollover
                  ~initial_messages
                  ())
             rollover
         in
         stage_history
           ~tool_calls_json:acp_tool_calls_json
           ~assistant_output:prompt_res.text
           ~usage_json
           ~after_append);
        (match rollover with
         | Some rollover ->
          Keeper_acp_rollover.record_rollover_marker ~base_path ~keeper_id:keeper_name ~runtime_id ~session_id;
          Log.Keeper.info
            ~keeper_name
            "ACP context occupancy reached the rollover threshold (%d/%d tokens); armed fresh session rollover"
            rollover.Keeper_acp_rollover.used_tokens
            rollover.Keeper_acp_rollover.limit_tokens
         | None ->
          if planned_fresh_rollover || force_fresh_retry
          then Keeper_acp_rollover.clear_rollover_marker ~base_path ~keeper_id:keeper_name);
        let capture =
          Runtime_observation.create_attempt_capture
            ~runtime_id ~keeper_name ?turn_id:keeper_turn_id ()
        in
        Runtime_observation.record_attempt_terminal
          capture
          ~model_id:effective_model
          ~latency_ms:(Some latency_ms)
          ~error:None;
        let runtime_observation =
          Runtime_observation.runtime_observation_of_capture
            ~selected_model:(Some effective_model)
            ~capture
            ~attempt_details_source:("acp_" ^ Runtime_acp_driver.driver_to_string config.driver)
            ~agent_core_internal_runtime_allowed:false
            ~usage_scope:(Keeper_acp_usage.usage_scope_of_driver config.driver)
            ?request_context:
              (Keeper_acp_usage.held_context_of_usage prompt_res.usage)
            ()
        in
        Ok
          { Runtime_agent.response
          ; checkpoint = None
          ; session_id
          ; session_resumed = Some resumed
          ; turns = turn_count
          ; trace_ref = None
          ; run_validation = None
          ; runtime_observation = Some runtime_observation
          ; cooperative_boundary = None
          ; stop_reason = Completed { provider_turn_ordinal = hook_turn_count }
          })
  in
  let turn_result =
    let* result = turn_result in
    let produced = if !natural_completion then Option.to_list !produced_results else [] in
    on_results_ready
      (Some (Keeper_client_tool_outbox.pending_consumption (results.snapshot :: produced)));
    Ok result
  in
  match turn_result with
  | Ok result -> Ok (Host.finish_raw_success ~keeper_name raw_trace_run result)
  | Error _ as failed ->
    if local_fit.reduced && Claim.released_unsent claim then local_fit.released <- true;
    failed
;;

let run
      ?continuation_channel
      ?(on_guidance_prepared = fun () -> Ok ())
      ?(on_official_execution_ready = fun () -> Ok ())
      ~input_limit
      ~input_source
      ~keeper_turn_ref
      ~input_speaker
      ~on_history_ready
      ~media_store
      ?argument_source
      ?on_memory_capacity_refusal
      ?fork_history
      ?official_task_reference
      ?composed_context
      ~accepts_image_input
      ?required_native_posture
      ?official_client_continuation
      ~runtime_id
      ~host
      ~configured_reasoning_effort
      ~keeper_name
      ?keeper_turn_id
      ~pre_tool_rejects
      ~base_path
      ~outbox_viewer
      ~read_retained_media
      ~goal
      ~goal_blocks
      ~system_prompt
      ~tools
      ?(loading_plan = Host.All_on_demand)
      ~initial_messages
      ~model_input_projection
      ~on_transmitted_model_input
      ~hooks
      ~context_injector
      ~context
      ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ?on_carried_front
      ~turn_start
      ~history_front
      ?on_official_client_tool_boundary
      ?(on_official_client_result_handoff = fun ~invocation:_ ~content:_ -> ())
      ?on_native_tool_completion
      ?on_native_action
      ?on_usage_report
      ?on_tool_execution
      ~event_bus
      ~raw_trace
      ~on_event
      ~effect_cell
      ~config
      ()
  =
  (* Bytes of the start range the current attempt sent, measured by the host
     projection. A typed overflow halves what was really sent, not a size
     converted from tokens. [None] when the attempt resumed and sent no range. *)
  let sent_start_bytes = ref None in
  let on_carried_front front ~transmitted_bytes ~sends_from =
    sent_start_bytes := Some transmitted_bytes;
    Option.iter (fun observe -> observe front ~transmitted_bytes ~sends_from) on_carried_front
  in
  let min_reserve_bytes = String.length system_prompt + String.length goal in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let force_fresh_retry = ref false in
  let compacted_for_overflow = ref false in
  let retained_results =
    Keeper_acp_prompt.results_for_run ~base_path ~keeper_name
      ~viewer:outbox_viewer ~read_media:read_retained_media
  in
  Keeper_official_client_attempt.run
    ~event_bus
    ~keeper_name
    ~effect_cell
    (fun ~result_scope
         { Keeper_official_client_attempt.on_session_settled
         ; on_results_ready
         ; response_clock
         ; on_input_never_sent
         ; _
         } ->
       (* Spans local-fit and provider capacity retries of this candidate. *)
       let input_started = ref false in
       let same_run_retry_authorized () =
         Keeper_official_client_attempt.may_start_smaller
           ~input_source ~official_client_continuation effect_cell
       in
       Keeper_context_overflow.retry
         ?on_memory_capacity_refusal
         ~on_memory_retry:(fun () ->
           Claim.restart_after_size_refusal ~base_path ~keeper_name ~client_kind:Acp
             ~runtime_id)
         ~starting_capacity:Keeper_acp_compaction.unbounded_start_capacity_bytes
         ~shrink_capacity:(fun ~capacity ~default_capacity ->
           match !sent_start_bytes with
           | Some sent when sent < capacity ->
             Keeper_context_overflow.default_shrink_capacity
               ~capacity:sent
           | Some _ | None -> default_capacity)
         ~same_run_retry_authorized
         ~shrink_admits_history:(fun ~capacity -> capacity > min_reserve_bytes)
         ~on_shrink_retry:
           (fun ~shrink_attempt ~previous_capacity ~capacity ->
              Claim.restart_after_size_refusal ~base_path ~keeper_name ~client_kind:Acp
                ~runtime_id;
              Keeper_acp_host.evict_keeper_for_workspace ~base_path ~keeper_name;
              force_fresh_retry := true;
              Keeper_acp_compaction.compact_once_for_overflow_with
                ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
                ~already_compacted:compacted_for_overflow
                ~keepers_dir
                ~keeper_id:keeper_name
                ~history_front
                ~input_limit
                ~previous_capacity
                ~refused_sent_bytes:!sent_start_bytes
                ~capacity
                ~initial_messages
                ();
              Log.Keeper.warn
                ~keeper_name
                "ACP typed context overflow; shrinking start history on fresh session: attempt=%d previous_capacity_bytes=%d capacity_bytes=%d"
                shrink_attempt
                previous_capacity
                capacity)
         ~attempt:(fun ~capacity:capacity_bytes ->
           let send local_fit =
             sent_start_bytes := None;
             Keeper_official_client_attempt.Response_clock.restart response_clock;
             run_without_lifecycle
             ~local_fit
             ~response_clock
             ~continuation_channel
             ~on_guidance_prepared
             ~on_official_execution_ready
             ~on_input_never_sent
             ~input_started
             ~result_scope
             ~capacity_bytes
             ~unbounded_capacity_bytes:Keeper_acp_compaction.unbounded_start_capacity_bytes
             ~input_limit
             ~force_fresh_retry:!force_fresh_retry
             ~input_source
             ~keeper_turn_ref
             ~input_speaker
             ~media_store
             ~argument_source
             ~official_task_reference
             ~composed_context
             ~accepts_image_input
             ~on_session_settled
             ~on_results_ready
             ~on_history_ready
             ~official_client_continuation
             ~retained_results
             ~required_native_posture
             ~runtime_id
             ~host
             ~configured_reasoning_effort
             ~keeper_name
             ~keeper_turn_id
             ~on_model_input_window_observation
             ~carried_front_seed
             ~librarian_front
             ~on_carried_front:(Some on_carried_front)
             ~turn_start
             ~history_front
             ~pre_tool_rejects
             ~base_path
             ~goal
             ~goal_blocks
             ~system_prompt
             ~tools
             ~loading_plan
             ~initial_messages
             ~model_input_projection
             ~on_transmitted_model_input
             ~hooks
             ~context_injector
             ~context
             ~terminal_effect_state
             ~on_official_client_tool_boundary
             ~on_official_client_result_handoff
             ~on_native_tool_completion
             ~on_native_action
             ~on_usage_report
             ~on_tool_execution
             ~event_bus
             ~raw_trace
             ~on_event
             ~effect_cell
             ~config
           in
           let reduce () =
             same_run_retry_authorized ()
             && Option.exists Keeper_request_tool_access.omit_previous fork_history
           in
           let fit = {reduce; reduced=false; released=false} in
           match send fit with
           | Error _ when Keeper_fork_laws.local_retry
               (same_run_retry_authorized ()) fit.reduced fit.released ->
             send {reduce=(fun () -> false); reduced=false; released=false}
           | (Ok _ | Error _) as outcome -> outcome)
         ())
;;

module For_testing = struct
  let observe_host = Keeper_acp_host.observe_host
  let prepare_history_update = prepare_history_update
  let acp_error_to_core_error = Keeper_acp_error.acp_error_to_core_error
  let should_evict_persistent_child_on_error = Keeper_acp_error.should_evict_persistent_child_on_error
  let native_cwd_of_posture = Keeper_acp_host.native_cwd_of_posture
  let declared_skills_dirs = Keeper_acp_host.declared_skills_dirs
  let session_failure_of_acp_error = Keeper_acp_error.session_failure_of_acp_error
  let classify_prompt_error = Keeper_acp_error.classify_prompt_error
  let api_usage_of_acp_usage = Keeper_acp_usage.api_usage_of_acp_usage
  let usage_is_nonzero = Keeper_acp_usage.usage_is_nonzero
  let effective_context_used = Keeper_acp_usage.effective_context_used
  let held_context_of_usage = Keeper_acp_usage.held_context_of_usage
  let stop_reason_of_acp_stop_reason = Keeper_acp_usage.stop_reason_of_acp_stop_reason
  let effective_context_limit_tokens = Keeper_acp_rollover.effective_context_limit_tokens
  let rollover_of_usage ~context_used ~context_size ~input_limit ~threshold =
    Option.map
      (fun { Keeper_acp_rollover.used_tokens; limit_tokens } -> used_tokens, limit_tokens)
      (Keeper_acp_rollover.rollover_of_usage ~context_used ~context_size ~input_limit ~threshold)
  ;;

  let should_fence_tool_call_started = Keeper_acp_stream.should_fence_tool_call_started
  let process_config_sha256 = Keeper_acp_host.process_config_sha256

  let rollover_before_resume ~is_gate_continuation ~threshold ~input_limit latest =
    Option.map
      (fun { Keeper_acp_rollover.used_tokens; limit_tokens } -> used_tokens, limit_tokens)
      (Keeper_acp_rollover.rollover_before_resume ~is_gate_continuation ~threshold ~input_limit latest)
  ;;
  let record_rollover_marker = Keeper_acp_rollover.record_rollover_marker
  let rollover_marker_matches = Keeper_acp_rollover.rollover_marker_matches
  let clear_rollover_marker = Keeper_acp_rollover.clear_rollover_marker
  let split_older_for_rollover = Keeper_acp_compaction.split_older_for_rollover

  type nonrec next_start = Keeper_acp_compaction.next_start

  type nonrec compaction_refusal = Keeper_acp_compaction.compaction_refusal =
    | Store_failed of Keeper_compaction.store_error
    | Earlier_history_unread of Keeper_checkpoint_store.before_base_error

  let next_start_list = Keeper_acp_compaction.next_start_list

  type nonrec start_compaction = Keeper_acp_compaction.start_compaction =
    | Start_compacted
    | Nothing_new
    | Rows_kept_whole
    | History_cleared

  let run_compacted = Keeper_acp_compaction.run_compacted
  let compact_rows_after_summary = Keeper_acp_compaction.compact_rows_after_summary

  let compact_for_rollover ~keepers_dir ~keeper_id ~used_tokens ~limit_tokens ~initial_messages =
    Keeper_acp_compaction.compact_for_rollover
      ~keepers_dir
      ~keeper_id
      ~history_front:Keeper_turn_history.starts_whole
      ~rollover:{ Keeper_acp_rollover.used_tokens; limit_tokens }
      ~initial_messages
      ()
  ;;
  let prefer_handoff_for_start = Keeper_acp_rollover.prefer_handoff_for_start
  let start_unless_stopped = Keeper_acp_host.start_unless_stopped
  let compact_once_for_overflow = Keeper_acp_compaction.compact_once_for_overflow
  let overflow_trigger = Keeper_acp_compaction.overflow_trigger

  let project_stream_for_testing
        ?(server_isolation = Runtime_acp_driver.Shared_or_multi_server)
        ?official_turn
        ?(position = Keeper_usage_resolution.Fresh)
        ?on_effect_attempted
        ?on_native_action
        ?on_native_tool_completion
        ?on_usage_report
        ?on_tool_execution
        ?on_event
        ~driver
        ~mcp_server_name
        ~model
        ~session_id
        ~turn_count
        ~native_posture
        ~allowed_tool_names
        ()
    =
    let receipts =
      Option.map
        (fun notify ->
           Keeper_official_client_tool_receipts.create
             ~delivery:Keeper_official_client_tool_receipts.Immediate
             ~notify)
        on_tool_execution
    in
    let stream =
      Keeper_acp_stream.make_stream_projection
        ~driver
        ~mcp_server_name
        ~server_isolation
        ~keeper_name:"test-keeper"
        ~raw_trace_run:None
        ~model
        ~session_id
        ~turn_count
        ~official_turn:(Option.value official_turn ~default:turn_count)
        ~position
        ~native_posture
        ~allowed_tool_names
        ~receipts
        ~observe_own_call:(fun ~call_id:_ -> Option.iter (fun f -> f ()) on_effect_attempted)
        ~observe_session_work:(fun ~call_id:_ -> ())
        ~observe_activity:ignore
        ~on_session_meta_updated:ignore
        ~on_native_action
        ~on_native_tool_completion
        ~on_usage_report
        ~on_event
    in
    ( stream.Keeper_acp_stream.on_acp_event
    , stream.Keeper_acp_stream.on_tool_started
    , stream.Keeper_acp_stream.on_tool_finished
    , stream.Keeper_acp_stream.finish
    , stream.Keeper_acp_stream.observed_tool_calls )
  ;;

  let reconcile_prepared_tools = reconcile_prepared_tools

  let start_mcp_bridge_for_specs ~driver ~keeper_name ~sw ~env ~pinned_tool_specs =
    let turn_slot = ref None in
    let turn_slot_mutex = Stdlib.Mutex.create () in
    Keeper_acp_host.start_mcp_bridge ~driver ~keeper_name ~sw ~env ~pinned_tool_specs ~turn_slot ~turn_slot_mutex
  ;;

  let native_posture_note = native_posture_note

  let run_serialized_turn = Keeper_acp_host.run_serialized_turn

end
