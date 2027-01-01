open Result.Syntax
module Host = Keeper_official_client_host
module Session_store = Keeper_official_client_session_store
module Claim = Keeper_official_client_claim
module Finish = Keeper_official_client_finish
module Session = Keeper_acp_session
module Open_session = Keeper_acp_open_session
module Exchange = Keeper_acp_exchange
module Start_list = Keeper_acp_start_list
module Start_range = Keeper_acp_start_range

(** Unified Keeper projection for persistent ACP v1 official runtimes
    (Antigravity, Kimi Code, Mistral Vibe, Muse Code, Grok Build). *)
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

(* The folder a session's digest names: the one its Keeper's hosts share.
   Muse goes on in the folder a session was made in, whatever folder
   session/resume or session/load names (muse acp 1.5.5, echo provider,
   2026-12-25), and reads the settings that lie there whatever tools it has.
   So a session made in another folder is not resumed. *)
let session_folder : Keeper_acp_pool.host_cwd -> string option = function
  | Keeper_acp_pool.Keeper_folder dir -> Some dir
  | Keeper_acp_pool.Isolated_per_spawn -> None
;;

let reconcile_prepared_tools ?account_home ?continuation ~driver ~native_posture ~cwd ~claim_plan
      (prepared : Host.prepared_turn) =
  let digest =
    Session_store.tool_surface_sha256 ?account_home
      ?native_cwd:(session_folder cwd) ~native_posture prepared.tools
  in
  let prepared_digest =
    match prepared.tools with
    | [] -> digest
    | _ :: _ ->
        (* Prior ACP sessions hashed the declared tools before hooks. A
           nonempty digest could therefore describe an empty bridge. Old empty
           digests are conclusive: a hook can remove tools but cannot add any. *)
        Agent_core_sha256.(digest_string ("masc.acp.prepared-tools.v1\000" ^ to_hex digest))
  in
  let tool_surface_sha256 =
    match host_tool_profile ~driver native_posture with
    | None -> prepared_digest
    | Some profile ->
      Agent_core_sha256.(
        digest_string
          ("masc.acp.host-tool-profile.v1\000" ^ profile ^ "\000" ^ to_hex prepared_digest))
  in
  match continuation with
  | Some (checkpoint : Keeper_semantic_execution.official_client_checkpoint)
    when not (Agent_core_sha256.equal checkpoint.tool_surface_sha256 tool_surface_sha256) ->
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

let position_of_input : Open_session.input -> Keeper_usage_resolution.cumulative_position = function
  | Opening _ -> Fresh
  | Delta _ -> Resumed
;;

let delivery_of_input : Open_session.input -> Runtime_prompt_delivery.acp = function
  | Opening _ -> Acp_start
  | Delta delivery -> Acp_resume delivery.block_actions
;;

(* What a prompt leaves for its turn to settle. *)
type prompted =
  { session_id : string
  ; model : string
  ; transmitted : Open_session.input
  ; acknowledge_projection : unit -> unit
  ; tool_calls : Yojson.Safe.t
  ; ended : ended
  }

and ended =
  | Answered of
      { answer : Runtime_acp_client.prompt_result
      ; compacted : bool
      ; rollover : Keeper_acp_rollover.rollover option
      ; delivered : Keeper_client_tool_outbox.snapshot option
      }
  | Stopped of
      { stop : Runtime_official_client_tool.host_stop
      ; compaction : Session.compaction_reading
      }

let content_of_answer (answer : Runtime_acp_client.prompt_result) =
  let images =
    List.map
      (fun (media : Runtime_acp_media.media_output) -> media.mime_type, media.data_bytes)
      answer.media_outputs
  in
  let reply = Finish.content ~text:answer.text ~images in
  if String.trim answer.thought = ""
  then reply
  else Agent_core.Types.Thinking { signature = None; content = answer.thought } :: reply
;;

let run_without_lifecycle
      ~local_fit
      ~response_clock
      ~continuation_channel
      ~on_guidance_prepared
      ~on_official_execution_ready
      ~on_prompt_write_start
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
      ~on_client_event
      ~on_usage_report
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
  in
  let native_client = Keeper_native_posture.acp config in
  let runtime_label = Keeper_native_posture.label native_client in
  let profile = Runtime_acp_profile.profile_of_driver config.driver in
  let receipts, hooks =
    Keeper_official_client_tool_receipts.attach ~notify:on_client_event hooks
  in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let* env =
    match Eio_context.get_env_opt () with
    | Some env -> Ok env
    | None -> Error (Keeper_acp_error.internal_error "Eio standard environment is not initialized for ACP runtime")
  in
  let* git_author_environment = Host.git_author_environment_of_name keeper_name in
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  let* ({ Claim.stored = stored_session; plan = claim_plan; _ } as found) =
    Claim.find ~base_path ~keeper_name ~client_kind:Acp ~runtime_id
  in
  let posture_source =
    Runtime_native_tools.posture_source_of_required required_native_posture
  in
  let* { Keeper_native_posture.posture = native_posture; _ } =
    Keeper_native_posture.resolve ~base_path ~keeper_name ~posture_source native_client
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
      ~base_path ~keeper_name ~driver:config.driver ~posture_source native_posture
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
  let before_send = Keeper_request_source.before_fork_write input_source on_guidance_prepared in
  let* () =
    match official_client_continuation with
    | None -> Ok ()
    | Some (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
      (* Refuse a different stored turn before invoking its hooks. The actual
         tool surface can be checked only after before_turn_params. *)
      Claim.admit_continuation found ~tool_surface_sha256:checkpoint.tool_surface_sha256
        checkpoint
  in
  (* What the person asked, for a turn that continues their request. A resume
     sends it in front of the prompt ([Host.is_carried_on_resume]). It is not a
     message of the history, which a compaction reads. *)
  let* historical_task_message =
    Keeper_official_task_reference.message ~current:official_client_continuation
      official_task_reference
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
      ~driver:config.driver ~native_posture ~cwd:native_cwd ~claim_plan prepared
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
  let planned_fresh_rollover =
    Option.is_none official_client_continuation
    &&
    match claim_plan.previous_settlement with
    | None -> false
    | Some { session_id; _ } ->
      force_fresh_retry
      || Keeper_acp_rollover.rollover_marker_matches ~base_path ~keeper_id:keeper_name ~runtime_id ~session_id
  in
  let resumed_session =
    match claim_plan.previous_settlement with
    | Some { session_id; _ } when keeps_session && not planned_fresh_rollover -> Some session_id
    | Some _ | None -> None
  in
  let project_source messages =
    try Host.project_source model_input_projection messages with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error
        (Keeper_acp_error.internal_error
           (runtime_label ^ " model input projection raised: " ^ Printexc.to_string exn))
  in
  let start_turn : Start_range.turn =
    { keeper_name
    ; keepers_dir
    ; base_path
    ; runtime_id
    ; driver = config.driver
    ; input_source
    ; input_limit
    ; initial_messages
    ; prepared
    ; goal = goal_text
    ; carrier = results.start_carrier
    ; history_front
    ; turn_start
    ; carried_front_seed
    ; librarian_front
    ; argument_source
    ; capacity_bytes
    ; unbounded_capacity_bytes
    ; project_source
    ; on_window = on_model_input_window_observation
    ; on_front = on_carried_front
    }
  in
  let require_task_message =
    Keeper_official_task_reference.require_preserved ~reference:historical_task_message
  in
  let composed_context = prepared.composed_context in
  let is_gate_continuation = Option.is_some official_client_continuation in
  (* A resume carries only its delta. A fresh start cannot declare what it
     holds until the host has selected its system channel and the opening
     message has been fitted. Settlement uses the transmitted input below. *)
  let* (plan : Open_session.plan) =
    match resumed_session with
    | None ->
      let* range =
        Start_range.choose start_turn
          ~prefer_handoff:
            (Keeper_acp_rollover.prefer_handoff_for_start ~planned_fresh_rollover
               ~force_fresh_retry)
      in
      let+ () = require_task_message (Start_range.messages range) in
      Open_session.Start range
    | Some session_id ->
      let* messages = project_source prepared.messages in
      let+ () = require_task_message messages in
      let goal =
        Keeper_turn_bridge.prepend_resume_handoff ~input_source ~base_path ~keeper_name
          ~client_kind:Acp ~runtime_id ~session_id ~goal:goal_text
      in
      let system_notice = system_guard.resume_system_notice in
      let held =
        Session_store.held_context_for_resume claim_plan ~expected:stored_session
        |> effective_held_for_resume ~resume_system_notice:system_notice
      in
      (* A notice or handoff can make only the resume too large. Keep its
         address decision separate in case the host needs a fresh start. *)
      let render held =
        Keeper_acp_prompt.resume ~keeper_name ~driver:config.driver ~carrier:results.resume_carrier
          ~held ~system_notice ~goal { prepared with messages }
      in
      let delivery = render held in
      let resend () = match held with [] -> delivery | _ :: _ -> render [] in
      let otherwise : Open_session.otherwise =
        if is_gate_continuation
        then Fail
        else
          Start_over
            { outgrown =
                Keeper_acp_rollover.rollover_before_resume
                  ~threshold:(Runtime.context_rollover_threshold_of_runtime_id runtime_id)
                  ~input_limit
            }
      in
      Open_session.Resume { session_id; delivery; resend; otherwise }
  in
  let effective_effort =
    Runtime_acp_driver.resolve_effective_effort
      ?turn_effort:prepared.reasoning_effort
      ?model_effort:config.effort
      ()
  in
  let session_settings : Open_session.settings =
    { skills_dirs
    ; mode =
        Runtime_acp_protocol.resolve_mode_for_posture
          ~driver:config.driver
          ~posture:native_posture
          ~configured_mode:config.mode
    ; model = config.model
    ; effort = effective_effort
    }
  in
  (* The trace opens before the host selects a session. An opening can fit a
     shorter range and replace a planned resume. Only the resulting [input]
     supplies the completed turn's delivery and final holding below. *)
  let raw_trace_prompt, held_context =
    match plan with
    | Resume { delivery; _ } -> delivery.prompt, delivery.held_context
    | Start _ -> goal_text, []
  in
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
      ~hooks
      ~event_bus
      ~context_injector
      ~context
      ~terminal_effect_state
      ~terminal_error
      ~pre_tool_rejects
      ~raw_trace_run
      ?on_tool_boundary:on_official_client_tool_boundary
      ()
  in
  let dynamic_tools =
    List.map
      (Keeper_official_client_attempt.fence_effect_capable_call
         ~observe_effect_attempted:(fun () -> Effect_cell.attempted effect_cell))
      dynamic_tools
  in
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
  let finish : Finish.turn =
    { runtime_label
    ; keeper_name
    ; keeper_turn_id
    ; runtime_id
    ; ordinal = hook_turn_count
    ; turns_used = turn_count
    ; started_at = Time_compat.now ()
    ; hooks
    }
  in
  (* The point at which the host compacts during a turn, against the same limit
     the turn-end rollover reads. *)
  let agent_compaction =
    Option.map
      (fun threshold ->
         { Runtime_acp_protocol.limit_tokens = Llm_provider.Input_budget.to_int input_limit; threshold })
      (Runtime.agent_compaction_threshold_of_runtime_id runtime_id)
  in
  let launch : Keeper_acp_host.launch =
    { keeper_name
    ; base_path
    ; runtime_id
    ; tool_surface_sha256
    ; cwd = native_cwd
    ; config
    ; native_posture
    ; skills_dirs
    ; pinned_tool_specs = List.map Keeper_acp_host.tool_spec dynamic_tools
    ; agent_compaction
    ; git_author_environment
    ; kept_home
    ; keeps_session
    ; resumed_session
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
  let over_client_limit over =
    let error = Runtime_acp_error.Message_over_client_limit over in
    Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error error);
    Keeper_acp_error.acp_error_to_core_error error
  in
  let prompt_over_client_limit over =
    (* Both the prepared delta and a replacement chosen under the writer
       lock can hit the local limit. Neither request reached the agent. *)
    ignore (reduce_previous () : bool);
    over_client_limit over
  in
  let open_with ~use_meta_append range =
    Start_range.open_with start_turn ~reduce_previous ~use_meta_append range
    |> Result.map_error (function
      | Keeper_acp_start_fit.Failed error -> error
      | Keeper_acp_start_fit.Over over -> over_client_limit over)
  in
  let module Response = Keeper_official_client_attempt.Response_clock in
  let compact_for_rollover rollover =
    Keeper_acp_compaction.compact_for_rollover
      ?keep_ratio:(Runtime.compaction_keep_ratio_of_runtime_id runtime_id)
      ~keepers_dir
      ~keeper_id:keeper_name
      ~history_front
      ~rollover
      ~initial_messages
      ()
  in
  let execute_on (host : Keeper_acp_host.host) =
    let entry = host.entry in
    Keeper_acp_host.run_turn host (fun () ->
      let* () =
        if goal_images <> [] && not (Runtime_acp_connection.capabilities entry.client).image_prompt
        then
          Error
            (Agent_core.Error.Provider
               (Llm_provider.Error.ProviderReportedError
                  { provider = "acp"
                  ; error_type = Some "image_input_unsupported"
                  ; detail = Runtime_acp_client.image_input_unsupported_detail config.driver
                  }))
          |> Claim.before_dispatch claim
        else Ok ()
      in
      let caps = Runtime_acp_connection.capabilities entry.client in
      let use_meta_append =
        profile.system_prompt_channel = Runtime_acp_driver.Meta_antigravity_append
        && caps.antigravity_system_prompt_append
      in
      let compose_start (from : Open_session.start_from) =
        match from with
        | Planned range -> open_with ~use_meta_append range
        (* A session the turn meant to resume was given no start. One that
           ran out of room prefers the handoff list, as a planned rollover
           does. *)
        | Outgrown { session_id; rollover } ->
          compact_for_rollover rollover;
          Log.Keeper.info
            ~keeper_name
            "ACP session %s reached the rollover threshold after its last turn \
             settled (%d/%d tokens); compacted anchor and starting a fresh session"
            session_id
            rollover.used_tokens
            rollover.limit_tokens;
          let* range = Start_range.choose start_turn ~prefer_handoff:true in
          open_with ~use_meta_append range
        | Lost ->
          let* range = Start_range.choose start_turn ~prefer_handoff:false in
          open_with ~use_meta_append range
      in
      let* { Open_session.session; input = transmitted; refresh } =
        Open_session.open_session
          { host
          ; settings = session_settings
          ; claim
          ; response_clock
          ; before_send
          ; compose_start
          }
          plan
      in
      let session_info = Session.info session in
      let session_id = session_info.session_id in
      let effective_model =
        match session_info.current_model_id with
        | Some m when String.trim m <> "" -> m
        | Some _ | None -> Runtime_acp_driver.model_selection_to_string config.model
      in
      let active_prompt_text, model_input, on_ledger =
        match transmitted with
        | Opening { message; on_ledger } ->
          message.prompt, Host.Whole_input_transmitted message.messages, on_ledger
        | Delta delivery -> delivery.prompt, Host.Held_by_client_session, None
      in
      let prompt_blocks = blocks_of_prompt active_prompt_text in
      (* [Acp.prompt] makes the same check, but only after the session is
         marked active and the input recorded as sent. A message the host
         would cut is refused here, before either (#41906). *)
      let* () =
        Runtime_acp_profile.check_message_bytes
          config.driver
          ~message_bytes:(Runtime_acp_client.prompt_text_bytes prompt_blocks)
        |> Result.map_error prompt_over_client_limit
      in
      let allowed_tool_names =
        List.map (fun (tool : Host.dynamic_tool) -> tool.name) dynamic_tools
      in
      let response_or_tool_activity = Atomic.make false in
      let stream =
        Keeper_acp_stream.make_stream_projection
          ~driver:config.driver
          ~mcp_server_name:(Runtime_official_client_mcp_http.server_name entry.bridge)
          ~server_isolation:(Runtime_acp_connection.mcp_server_isolation entry.client)
          ~keeper_name
          ~raw_trace_run
          ~model:effective_model
          ~session_id
          ~turn_count
          ~official_turn:hook_turn_count
          ~position:(position_of_input transmitted)
          ~native_posture
          ~allowed_tool_names
          ~receipts
          ~observe_own_call:(Effect_cell.own_call effect_cell)
          ~observe_session_work:(Effect_cell.session_work effect_cell)
          ~observe_activity:(fun () -> Atomic.set response_or_tool_activity true)
          ~on_session_meta_updated:(Session.observe_metadata ~driver:config.driver session)
          ~on_client_event
          ~on_usage_report
          ~on_event
      in
      let* () = Claim.mark_active claim ~session_id |> Result.map_error Keeper_acp_error.internal_error in
      let* () =
        Claim.mark_turn_starting claim ~session_id |> Result.map_error Keeper_acp_error.internal_error
      in
      let* () =
        on_official_execution_ready ()
        |> Claim.before_dispatch claim
      in
      let record_input () =
        results.record_delivery model_input;
        on_transmitted_model_input model_input in
      (* The native host can act once a prompt write starts, even if the
         write subsequently fails. Admission and revalidation happen first.
         Never clear evidence of an earlier attempt on a local refusal. *)
      let begin_prompt_write () =
        (match native_posture with
         | Runtime_native_tools.Native_full -> Effect_cell.unobserved effect_cell
         | Runtime_native_tools.Native_none | Runtime_native_tools.Native_read -> ());
        on_prompt_write_start ()
      in
      let permission_policy =
        Runtime_acp_permission.permission_policy_of_posture
          ~mcp_server_name:(Runtime_official_client_mcp_http.server_name entry.bridge)
          ~allowed_tool_names
          ~read_roots
          native_posture
      in
      let baseline_at_start = Session.baseline session in
      let compaction_reading = Session.compaction_reading ~baseline_at_start in
      let projected = ref (transmitted, Runtime_acp_compaction.empty) in
      let project_context observed =
        match refresh observed with
        | None ->
          projected := (transmitted, observed);
          None
        | Some delivery ->
          projected := (Open_session.Delta delivery, observed);
          Some (blocks_of_prompt delivery.prompt)
      in
      let prompted ended =
        let transmitted, compaction_at_projection = !projected in
        { session_id
        ; model = effective_model
        ; transmitted
        ; acknowledge_projection = (fun () -> Session.settled_projection session compaction_at_projection)
        ; tool_calls = stream.observed_tool_calls ()
        ; ended
        }
      in
      match
        Exchange.send ~clock ~response_clock
          { host
          ; session_id
          ; blocks = prompt_blocks
          ; prior_context_used = Session.prior_context_used baseline_at_start
          ; project_context
          ; tools = dynamic_tools
          ; permission_policy
          ; stream
          ; before_send
          ; on_prompt_write_start = begin_prompt_write
          ; on_sent = record_input
          }
      with
      | Exchange.Stopped { stop; answer; resumable } ->
        stream.finish ~stop_reason:Agent_core.Types.PauseTurn ~usage:None;
        if resumable
        then
          Session.stopped session
            (Option.bind answer (fun (answer : Runtime_acp_client.prompt_result) ->
               Keeper_acp_usage.effective_context_used answer.usage))
        else host.leave ();
        let compaction =
          compaction_reading
            (Option.map
               (fun (answer : Runtime_acp_client.prompt_result) -> answer.context_compaction)
               answer)
        in
        Ok (prompted (Stopped { stop; compaction }))
      | Exchange.Answered answer ->
        let reading = Keeper_acp_usage.measurement ~driver:config.driver answer.usage in
        stream.finish
          ~stop_reason:(Keeper_acp_usage.stop_reason_of_acp_stop_reason answer.stop_reason)
          ~usage:(Option.map (fun r -> r.Keeper_acp_usage.usage) reading);
        let context_used = Keeper_acp_usage.effective_context_used answer.usage in
        Session.completed session context_used;
        (* A compaction masc could not rule out counts as one: the session may
           hold the host's summary instead of what was sent, and sending the
           whole World State again is what keeps the next turn whole. *)
        let compacted =
          Session.settlement_clears_held ~keeper_name ~session_id
            (compaction_reading (Some answer.context_compaction))
        in
        let rollover =
          Keeper_acp_rollover.rollover_of_usage
            ~threshold:(Runtime.context_rollover_threshold_of_runtime_id runtime_id)
            ~context_used
            ~context_size:answer.usage.context_size
            ~input_limit
        in
        (* Without a count nothing is written: that would replace the count the
           ledger already holds for this pair. *)
        (match on_ledger, Keeper_request_source.trace_id input_source, context_used with
         | Some sent, Some session_id, Some used_tokens when used_tokens > 0 ->
           Keeper_acp_start_ledger.observe_count ~keeper_name ~runtime_id ~session_id
             ~system_prompt:prepared.system_prompt ~tools:prepared.tools ~used_tokens sent
         | (Some _ | None), (Some _ | None), (Some _ | None) -> ());
        if Option.is_some rollover
        then (
          Open_session.close entry session_id;
          host.leave ());
        let delivered =
          Option.map Keeper_client_tool_outbox.close_delivery_frontier result_producer
        in
        Ok (prompted (Answered { answer; compacted; rollover; delivered }))
      | Exchange.Failed (Runtime_acp_error.Message_over_client_limit over) ->
        Error (prompt_over_client_limit over)
      | Exchange.Failed error ->
        if (not host.pooled)
           || Keeper_acp_error.should_evict_persistent_child_on_error error
           || not (Runtime_acp_connection.is_alive entry.client)
        then host.leave ();
        let activity_observed =
          Atomic.get response_or_tool_activity || has_effect_attempted ()
        in
        if (not activity_observed) && Keeper_acp_error.refused_as_too_large_for_context error
        then Effect_cell.quiet effect_cell;
        let failure, core_error =
          Keeper_acp_error.classify_prompt_error ~response_clock ~is_gate_continuation
            ~activity_observed error
        in
        Claim.fails_as claim failure;
        Error core_error)
  in
  let not_started ~answered_at error =
    Option.iter (Response.record response_clock) answered_at;
    Claim.fails_as claim (Keeper_acp_error.session_failure_of_acp_error error);
    Keeper_acp_error.acp_error_to_core_error ~response_clock error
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
  let settle { session_id; transmitted; acknowledge_projection; _ } ~turn_id ~clear () =
    let held_context =
      if clear
      then []
      else (
        match transmitted with
        | Open_session.Delta delivery -> delivery.held_context
        | Open_session.Opening { message; _ } ->
          Host.start_held_context ~turn_observation:prepared.turn_observation
            ?composed_context message.messages)
    in
    let+ settled = Claim.settle ~holding:held_context claim ~session_id ~turn_id in
    Option.iter (fun record -> acknowledge_projection (); on_session_settled record) settled
  in
  let clear_spent_rollover_marker () =
    if planned_fresh_rollover || force_fresh_retry
    then Keeper_acp_rollover.clear_rollover_marker ~base_path ~keeper_id:keeper_name
  in
  let settle_stopped ({ session_id; model; tool_calls; _ } as prompted) ~turn_id stop compaction =
    let+ result =
      Finish.stopped finish ~model ~session_id ~turn_id ~request_context:None
        ~settle:(fun () ->
          (* The same rule as an answered turn: a compaction the stopped prompt
             saw, or one masc cannot rule out, clears held_context. *)
          let clear = Session.settlement_clears_held ~keeper_name ~session_id compaction in
          let+ () = settle prompted ~turn_id ~clear () in
          clear_spent_rollover_marker ())
        stop
    in
    (* Keep the tools of host-stopped turns in replay once accepted.
       These turns have no visible assistant text. *)
    stage_history
      ~tool_calls_json:tool_calls
      ~assistant_output:""
      ~usage_json:(`Assoc [])
      ~after_append:(fun () -> ());
    result
  in
  let settle_answered
        ({ session_id; model; transmitted; tool_calls; _ } as prompted)
        ~turn_id
        ~compacted
        ~(rollover : Keeper_acp_rollover.rollover option)
        (answer : Runtime_acp_client.prompt_result)
    =
    let* () =
      match !terminal_error with
      | None -> Ok ()
      | Some detail -> Error (Keeper_acp_error.internal_error detail)
    in
    let position = position_of_input transmitted in
    let reading = Keeper_acp_usage.measurement ~driver:config.driver answer.usage in
    Keeper_acp_usage.log_usage_source ~keeper_name ~turn_id answer.usage_source;
    Option.iter
      (fun report ->
         Option.iter report
           (Keeper_acp_usage.client_usage_report
              ~driver:config.driver
              ~official_turn:hook_turn_count
              ~response_id:turn_id
              ~model
              ~conversation_id:session_id
              ~position
              answer.usage))
      on_usage_report;
    let+ result =
      Finish.completed finish
        ~client_session:(Runtime_observation.Acp_session (delivery_of_input transmitted))
        ~source:(Runtime_acp_driver.execution_label config.driver)
        ~settle:
          (settle prompted ~turn_id ~clear:(compacted || Option.is_some rollover))
        { id = turn_id
        ; model
        ; session_id
        ; resumed =
            (match position with
             | Resumed -> true
             | Fresh -> false)
        ; stop_reason = Keeper_acp_usage.stop_reason_of_acp_stop_reason answer.stop_reason
        ; content = content_of_answer answer
        ; usage = Option.map (fun r -> r.Keeper_acp_usage.usage) reading
        ; cache = Option.map (fun r -> r.Keeper_acp_usage.cache) reading
        ; usage_scope = Keeper_acp_usage.usage_scope_of_driver config.driver
        ; request_context = Keeper_acp_usage.held_context_of_usage answer.usage
        ; opening_request = None
        ; context_window = None
        }
    in
    (* The host can still refuse the response after the vendor settled.
       Its resolution owns publication of this row and its compaction. *)
    stage_history
      ~tool_calls_json:tool_calls
      ~assistant_output:answer.text
      ~usage_json:
        (match reading with
         | Some { usage; cache } ->
           `Assoc
             [ "input_tokens", `Int usage.input_tokens
             ; "output_tokens", `Int usage.output_tokens
             ; "cache_creation_input_tokens", Json_encode.int_opt cache.cache_creation_input_tokens
             ; "cache_read_input_tokens", Json_encode.int_opt cache.cache_read_input_tokens
             ; "total_tokens", Json_encode.int_opt answer.usage.total_tokens
             ]
         | None -> `Assoc [])
      ~after_append:(fun () -> Option.iter compact_for_rollover rollover);
    (match rollover with
     | None -> clear_spent_rollover_marker ()
     | Some { used_tokens; limit_tokens } ->
       Keeper_acp_rollover.record_rollover_marker ~base_path ~keeper_id:keeper_name ~runtime_id
         ~session_id;
       Log.Keeper.info
         ~keeper_name
         "ACP context occupancy reached the rollover threshold (%d/%d tokens); armed fresh session rollover"
         used_tokens
         limit_tokens);
    result
  in
  let turn_result =
    let+ result, delivered =
      Claim.run claim (fun () ->
        let* ({ session_id; ended; _ } as prompted) =
          Keeper_acp_host.with_host ~env ~proc_mgr ~clock ~not_started launch execute_on
        in
        let turn_id = Keeper_acp_usage.provider_turn_identity ~session_id ~turn_count in
        let* () =
          Claim.mark_turn_started claim ~session_id ~turn_id
          |> Result.map_error Keeper_acp_error.internal_error
        in
        Claim.fails_as claim (Recovery Host_hook_failed);
        match ended with
        | Stopped { stop; compaction } ->
          let+ result = settle_stopped prompted ~turn_id stop compaction in
          result, None
        | Answered { answer; compacted; rollover; delivered } ->
          let+ result = settle_answered prompted ~turn_id ~compacted ~rollover answer in
          result, delivered)
    in
    on_results_ready
      (Some
         (Keeper_client_tool_outbox.pending_consumption
            (results.snapshot :: Option.to_list delivered)));
    result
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
      ?on_client_event
      ?on_usage_report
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
         ; on_prompt_write_start
         ; _
         } ->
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
             ~on_prompt_write_start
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
             ~on_client_event
             ~on_usage_report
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

  let rollover_before_resume ~threshold ~input_limit latest =
    Option.map
      (fun { Keeper_acp_rollover.used_tokens; limit_tokens } -> used_tokens, limit_tokens)
      (Keeper_acp_rollover.rollover_before_resume ~threshold ~input_limit latest)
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
        ?on_client_event
        ?on_usage_report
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
      Option.map (fun notify -> Keeper_official_client_tool_receipts.create ~notify) on_client_event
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
        ~on_client_event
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
