(* What a failed ordinary tool call does to the provider turn. See
   keeper_tool_failure_boundary.mli. *)
type boundary =
  | Any_effect_ends_turn
      (** A failure that may have left an effect ends the turn. *)
  | Applied_effect_ends_turn
      (** Only a failure proven to have applied its effect ends the turn. *)
  | Failure_returns_to_model

let of_handler (handler : Keeper_tool_descriptor.runtime_handler) =
  match handler with
  | Keeper_tool_descriptor.Tool_lane_addon _
  | Keeper_tool_descriptor.Tool_execute
  (* An unconfirmed owned-job launch may have started its process. A failed
     call cannot authorize issuing a replacement command in this turn. *)
  | Keeper_tool_descriptor.Tool_keeper_fork_dispatch
  | Keeper_tool_descriptor.Tool_keeper_check_dispatch
  | Keeper_tool_descriptor.Tool_keeper_job_dispatch ->
    Any_effect_ends_turn
  | Keeper_tool_descriptor.Tool_peer_artifact
  | Keeper_tool_descriptor.Tool_edit_file
  | Keeper_tool_descriptor.Tool_write_file ->
    Applied_effect_ends_turn
  (* A failed memory write or retract goes back to the model whatever it
     committed, because doing it again adds no second fact row: an ordinary
     fact is keyed by the SHA-256 of its title and content, a source-bound one
     by its path (a new claim for that path replaces the old one), and
     retracting a fact that is gone commits nothing. A repeat write still
     commits another revision. The result names what committed, so the Keeper
     can read memory before it tries again. *)
  | Keeper_tool_descriptor.Tool_memory_retract
  | Keeper_tool_descriptor.Tool_memory_write ->
    Failure_returns_to_model
  (* A failed browser-level action (tabs, history, dialogs, upload, cookies,
     emulation, request blocking, Space hand-off) goes back to the model with
     the browser's answer: refused before any effect, a partial effect with
     the tab's receipt, or an unknown outcome with no receipt. Either way the
     model can read the tabs with BrowserRead before another step. Failures
     of page input through BrowserInteract and navigation through BrowserGoto
     also go back to the model. *)
  | Keeper_tool_descriptor.Tool_browser_act -> Failure_returns_to_model
  (* A Skill publish only creates: the editor refuses an existing package, so
     a repeat after a written-but-unpublished SKILL.md commits nothing and
     answers package_already_exists. The result names the reference that was
     written, so the Keeper can say so instead of losing the turn. *)
  | Keeper_tool_descriptor.Tool_artifact_draft | Keeper_tool_descriptor.Tool_artifact_publish | Keeper_tool_descriptor.Tool_skill_publish -> Failure_returns_to_model
  (* A Skill update writes at most once and refuses a stale expected revision
     before writing, so a refused call leaves the file as the Keeper read it,
     with two results the exception: write_outcome_unknown, after which the
     file may hold either text and the result names the kept copy; and
     updated_but_unpublished, after which the file holds the new text. A
     stale refusal that returns the current text is the model's to fix: redo
     the edit on that text, not retry the same arguments. One that returns
     none means the file no longer matches the published catalog, which
     re-reading does not clear, so the model tells the operator. *)
  | Keeper_tool_descriptor.Tool_skill_update -> Failure_returns_to_model
  (* A code query starts a language server, but the pool owns it
     and the turn ends it either way, so a failed call leaves the
     caller holding nothing. It answers with the readers. *)
  | ( Keeper_tool_descriptor.Tool_keeper_code_query_dispatch
    (* A refused wait recorded nothing, so the model reads the refusal. *)
    | Keeper_tool_descriptor.Tool_receipt_wait
    | Keeper_tool_descriptor.Tool_search_files
    | Keeper_tool_descriptor.Tool_read_file
    | Keeper_tool_descriptor.Tool_lane_status
    | Keeper_tool_descriptor.Tool_tools_list
    | Keeper_tool_descriptor.Tool_capability_search
    | Keeper_tool_descriptor.Tool_context_status
    | Keeper_tool_descriptor.Tool_artifact_read
    | Keeper_tool_descriptor.Tool_skill_validate
    | Keeper_tool_descriptor.Tool_identity_link
    | Keeper_tool_descriptor.Tool_identity_resource
    | Keeper_tool_descriptor.Tool_workspace_memory_read
    | Keeper_tool_descriptor.Tool_memory_search
    | Keeper_tool_descriptor.Tool_memory_select
    | Keeper_tool_descriptor.Tool_constitution_write
    | Keeper_tool_descriptor.Tool_constitution_read
    | Keeper_tool_descriptor.Tool_constitution_remove
    | Keeper_tool_descriptor.Tool_wiki_search
    | Keeper_tool_descriptor.Tool_wiki_read
    | Keeper_tool_descriptor.Tool_surface_read
    | Keeper_tool_descriptor.Tool_surface_post
    | Keeper_tool_descriptor.Tool_surface_react
    | Keeper_tool_descriptor.Tool_surface_start_thread
    | Keeper_tool_descriptor.Tool_surface_slack_session
    | Keeper_tool_descriptor.Tool_ide_annotate
    | Keeper_tool_descriptor.Tool_voice_dispatch
    | Keeper_tool_descriptor.Tool_task_dispatch
    | Keeper_tool_descriptor.Tool_board_dispatch
    | Keeper_tool_descriptor.Tool_masc_task_dispatch
    | Keeper_tool_descriptor.Tool_masc_plan_dispatch
    | Keeper_tool_descriptor.Tool_masc_run_dispatch
    | Keeper_tool_descriptor.Tool_masc_agent_dispatch
    | Keeper_tool_descriptor.Tool_masc_workspace_dispatch
    | Keeper_tool_descriptor.Tool_masc_misc_dispatch
    | Keeper_tool_descriptor.Tool_web_search
    | Keeper_tool_descriptor.Tool_web_fetch
    | Keeper_tool_descriptor.Tool_browser_tabs
    | Keeper_tool_descriptor.Tool_browser_read
    | Keeper_tool_descriptor.Tool_browser_session
    | Keeper_tool_descriptor.Tool_browser_goto
    | Keeper_tool_descriptor.Tool_browser_interact
    | Keeper_tool_descriptor.Tool_masc_agent_timeline_dispatch
    | Keeper_tool_descriptor.Tool_masc_schedule_dispatch
    | Keeper_tool_descriptor.Tool_masc_keeper_dispatch
    | Keeper_tool_descriptor.Tool_masc_fusion_dispatch
    | Keeper_tool_descriptor.Tool_masc_fusion_status
    | Keeper_tool_descriptor.Tool_masc_fusion_decision
    | Keeper_tool_descriptor.Tool_masc_file_dispatch
    | Keeper_tool_descriptor.Tool_masc_wiki_dispatch
    | Keeper_tool_descriptor.Tool_masc_local_runtime_dispatch
    | Keeper_tool_descriptor.Tool_analyze_image | Keeper_tool_descriptor.Tool_read_image | Keeper_tool_descriptor.Tool_generate_image
    | Keeper_tool_descriptor.Tool_music_render ) ->
    Failure_returns_to_model
;;

let ends_turn
      handler
      (disposition : Tool_result.failure_effect_disposition)
  =
  match of_handler handler, disposition with
  | ( (Any_effect_ends_turn | Applied_effect_ends_turn | Failure_returns_to_model)
    , Tool_result.Proven_pre_effect ) ->
    false
  | (Any_effect_ends_turn | Applied_effect_ends_turn), Tool_result.Proven_post_effect ->
    true
  | Any_effect_ends_turn, Tool_result.Effect_outcome_unknown -> true
  | Applied_effect_ends_turn, Tool_result.Effect_outcome_unknown -> false
  | ( Failure_returns_to_model
    , (Tool_result.Proven_post_effect | Tool_result.Effect_outcome_unknown) ) ->
    false
;;
