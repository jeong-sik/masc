(* keeper_run_context — Steps 0–4 of run_turn: inference params, session dir,
   checkpoint load, base prompt, working context, checkpoint hygiene.

   Extracted from keeper_agent_run.ml. *)

open Keeper_types
open Keeper_meta_contract

(* What the turn knows, when it starts, about the history saved for its trace. *)
type saved_history =
  | Saved_history_loaded
  | Saved_history_absent
  | Saved_history_superseded

(** Session context needed before prompt construction. *)
type run_context =
  { meta : keeper_meta
  ; task_evidence : Keeper_turn_log.task_evidence
  ; context_injector : Agent_core.Hooks.context_injector
  ; shared_context : Agent_core.Context.t
  ; session_dir : string
  ; session : Keeper_types.session_context
  ; saved_history : saved_history
  ; loaded_history : Keeper_turn_history.t option
  ; system : Keeper_turn_system.t
  ; workspace_root : string
  ; ctx_work : working_context
  ; history : Keeper_turn_history.t
  ; resume_agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; start_turn_count : int
  ; receipt_started_at : string
  ; config_root : string
  ; runtime_config_path : string option
  }

(* Why a turn could not be prepared. All three failed before anything was
   dispatched; the caller turns each into the same not-dispatched
   settlement. *)
type base_prompt_error =
  | Workspace_unavailable of string
  | Constitution_unreadable of World_constitution_store.read_error

let base_prompt_error_to_string = function
  | Workspace_unavailable detail -> detail
  | Constitution_unreadable error -> World_constitution_store.read_error_to_string error

type prepare_error =
  | Checkpoint_unread of Keeper_checkpoint_store.checkpoint_load_error
  | Base_prompt_unavailable of base_prompt_error
  | Prompt_unrenderable of string
  | Turn_system_unreadable of string

let build_base_system_prompt
      ~(config : Workspace.config)
      ~(profile_defaults : Keeper_types_profile.keeper_profile_defaults)
      ~(meta : keeper_meta)
  =
  let open Result.Syntax in
  let* workspace_root =
    Keeper_workspace_namespace.resolve ~config ~meta ~profile_defaults
    |> Result.map_error (fun detail -> Workspace_unavailable detail)
  in
  let* prompt =
    Keeper_unified_prompt.build_system_prompt
      ~workspace_root ~meta ~config ~profile_defaults ()
    |> Result.map_error (fun error -> Constitution_unreadable error)
  in
  Ok (workspace_root, prompt)

(* The System this turn sends: the same namespace and articles
   {!build_base_system_prompt} reads, rendered as {!Keeper_turn_system.issue}
   decides, or a native continuation's recorded bytes as
   {!Keeper_turn_system.resend} gives them. [held] is what the loaded
   checkpoint's session context recorded.

   One job on a worker: every slot of the System reads its file and takes the
   prompt registry's lock, and the whole text is hashed. *)
let issue_system ~config ~profile_defaults ~turn_group ~(meta : keeper_meta) ~held
      (source : Keeper_turn_start.system_source) =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let open Result.Syntax in
  let* workspace_root =
    Keeper_workspace_namespace.resolve ~config ~meta ~profile_defaults
    |> Result.map_error (fun detail -> Workspace_unavailable detail)
  in
  let base_path = config.Workspace.base_path in
  let* resolve_subject =
    Keeper_constitution_roster.read ~config
    |> Result.map_error (fun error -> Constitution_unreadable error)
  in
  let* projection =
    World_constitution_store.load_held ~base_path ~resolve_subject
    |> Result.map_error (fun error -> Constitution_unreadable error)
  in
  let current = projection.World_constitution_store.articles in
  let at = projection.World_constitution_store.at in
  let articles_at = World_constitution_store.load_articles_at ~base_path ~resolve_subject in
  let* system, held =
    (match source with
     | Recorded { runtime_id; text } ->
       (* Which articles rendered a recorded System is not certain even when
          its basis reads back, so every native seed carries the complete set. *)
       Keeper_turn_system.resend ~held ~runtime_id ~current ~articles_at text
       |> Result.map (fun (system, held) ->
         Keeper_turn_system.with_current_norms current system, held)
     | Rendered_on lane ->
       let group =
         match turn_group with
         | Some snapshot -> Keeper_declared_instructions.With_world snapshot
         | None -> Standalone (Keeper_declared_instructions.group ~base_path profile_defaults)
       in
       Keeper_turn_system.issue ~held ~lane
         ~render:
           (Keeper_unified_prompt.render_system_prompt ~workspace_root ~meta ~profile_defaults ~group)
         ~current ~status:projection.World_constitution_store.status ~at ~articles_at
       |> Result.map (fun (system, held) -> system, Some held))
    |> Result.map_error (fun error -> Constitution_unreadable error)
  in
  Ok (workspace_root, system, held)

let prepare_run_context
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(profile_defaults : Keeper_types_profile.keeper_profile_defaults)
      ?turn_group
      ~(base_dir : string)
      ~(runtime_id : string)
      ?model_choice
      ?shared_context
      ?admitted
      ()
  =
  let open Result.Syntax in
  let receipt_started_at = Masc_domain.now_iso () in
  let meta, observed_task = Keeper_current_task_reconcile.sync_current_task_id_with_observation ~config meta in
  let task_evidence = Keeper_turn_log_turn.task_evidence ~config observed_task in
  (* 0. Create context injector for temporal awareness *)
  let injector_config = Masc_context_injector.default_config () in
  let context_injector = Masc_context_injector.make ~config:injector_config () in
  let shared_context =
    match shared_context with
    | Some ctx -> ctx
    | None -> Agent_core.Context.create ()
  in
  (* 1. Ensure session directory tree exists *)
  let session_dir =
    Filename.concat base_dir (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
  in
  let (_ : string) = Keeper_fs.ensure_dir session_dir in
  (* 2. Read what the turn starts from *)
  let* start =
    (match admitted with
     | Some admitted ->
       Keeper_turn_start.of_admitted ~config ~meta ~base_dir ~runtime_id ~model_choice admitted
     | None -> Keeper_turn_start.read ~config ~meta ~base_dir ~runtime_id ~model_choice)
    |> Result.map_error (fun error -> Checkpoint_unread error)
  in
  let saved_history, loaded_history =
    match start.saved with
    | Keeper_turn_start.Loaded history -> Saved_history_loaded, Some history
    | Keeper_turn_start.Absent -> Saved_history_absent, None
    | Keeper_turn_start.Superseded -> Saved_history_superseded, None
  in
  let ctx_opt = Option.map Keeper_context_runtime.context_of_turn_history loaded_history in
  (* 3. Build base system prompt from meta *)
  let config_root =
    let inputs = Config_dir_resolver.inputs_from_env () in
    let resolution =
      Config_dir_resolver.resolve_with
        { inputs with base_path = Some config.base_path }
    in
    resolution.Config_dir_resolver.config_root.path
  in
  let runtime_config_path = Runtime_config_file.config_path () in
  let* held =
    match ctx_opt with
    | None -> Ok None
    | Some loaded ->
      Keeper_turn_system.read (Keeper_context_core.agent_core_context_of_context loaded)
      |> Result.map_error (fun detail -> Turn_system_unreadable detail)
  in
  let* workspace_root, system, held =
    (* Prompt rendering raises [Invalid_argument] when a slot is missing or
       fails to render; that is a typed refusal here, not a crashed cycle. *)
    (try
       issue_system ~config ~profile_defaults ~turn_group ~meta ~held start.system_source
       |> Result.map_error (fun error -> Base_prompt_unavailable error)
     with Invalid_argument detail -> Error (Prompt_unrenderable detail))
  in
  (* The context the turn's checkpoints persist names the System this turn
     issued, so the next turn and a native continuation of this one read it
     back with the history it was sent with. *)
  Option.iter (Keeper_turn_system.write shared_context) held;
  (* 4. Create or restore working context, re-apply current prompt *)
  let base_ctx =
    let restored =
      match ctx_opt with
      | Some c -> c
      | None ->
        Keeper_context_runtime.create ~eio:true ~system_prompt:system.Keeper_turn_system.text
    in
    Keeper_context_runtime.append_many restored start.unsaved
  in
  let ctx_work =
    Keeper_context_runtime.set_system_prompt base_ctx ~system_prompt:system.Keeper_turn_system.text
  in
  (* Preserve the restored context exactly. Nothing is re-persisted before
     dispatch; a failed read has already returned without creating a context
     that could overwrite the saved history. *)
  let resume_agent_core_checkpoint =
    Option.map
      (fun (_ : Keeper_turn_history.t) -> Keeper_context_runtime.checkpoint_of_context ctx_work)
      loaded_history
  in
  let start_turn_count =
    match resume_agent_core_checkpoint with
    | Some cp -> cp.turn_count
    | None -> 0
  in
  let history =
    let checkpoint = Keeper_context_runtime.checkpoint_of_context ctx_work in
    match loaded_history with
    | Some loaded -> Keeper_turn_history.with_checkpoint loaded checkpoint
    | None -> Keeper_turn_history.Full checkpoint
  in
  Ok { meta
  ; task_evidence
  ; context_injector
  ; shared_context
  ; session_dir
  ; session = start.session
  ; saved_history
  ; loaded_history
  ; system
  ; workspace_root
  ; ctx_work
  ; history
  ; resume_agent_core_checkpoint
  ; start_turn_count
  ; receipt_started_at
  ; config_root
  ; runtime_config_path
  }

let loaded_checkpoint_present (ctx : run_context) =
  match ctx.saved_history with
  | Saved_history_loaded -> true
  | Saved_history_absent | Saved_history_superseded -> false
;;
