(* keeper_run_context — Steps 0–4 of run_turn. *)

open Keeper_types
open Keeper_meta_contract

(** What an admitted turn knows about the history saved for its trace. *)
type saved_history =
  | Saved_history_loaded  (** The turn starts from it. It may hold no atom. *)
  | Saved_history_absent  (** The store has no checkpoint for the trace. *)
  | Saved_history_superseded
      (** The checkpoint version was deliberately superseded. Its history
          remains on disk until this fresh turn's first accepted save.
          Other load failures return [Error] before a run context exists. *)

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
        (** The history the turn starts from as it was read, before this turn's
            System and later turns were put on it. [None] when no history was
            loaded. *)
  ; system : Keeper_turn_system.t
        (** The System every request of the turn sends, with the amendments
            its end context carries. *)
  ; workspace_root : string
  ; ctx_work : working_context
  ; history : Keeper_turn_history.t
        (** How the turn's checkpoints are saved: whole, or as a tail after
            its base. Its {!Keeper_turn_history.first_message} is
            [ctx_work]'s [first_message]. Only that shape is read: the
            checkpoint writer puts each checkpoint it saves in place of the
            one held here. *)
  ; resume_agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; start_turn_count : int
  ; receipt_started_at : string
  ; config_root : string
  ; runtime_config_path : string option
  }

type base_prompt_error =
  | Workspace_unavailable of string
  | Constitution_unreadable of World_constitution_store.read_error

val base_prompt_error_to_string : base_prompt_error -> string

type prepare_error =
  | Checkpoint_unread of Keeper_checkpoint_store.checkpoint_load_error
  | Base_prompt_unavailable of base_prompt_error
      (** Namespace resolution or the constitution ledger prevented building
          an authoritative prompt. Nothing is dispatched. *)
  | Prompt_unrenderable of string
      (** A prompt slot the base system prompt needs is missing or fails to
          render (partial asset sync, operator edit). The turn is refused
          with this typed reason instead of crashing the cycle. *)
  | Turn_system_unreadable of string
      (** The loaded checkpoint's session context holds a malformed
          {!Keeper_turn_system.held} entry. *)

val build_base_system_prompt :
     config:Workspace.config
  -> profile_defaults:Keeper_types_profile.keeper_profile_defaults
  -> meta:keeper_meta
  -> (string * string, base_prompt_error) result
(** Build the keeper base system prompt from the same persisted meta/profile
    inputs used by {!prepare_run_context}, rendered with the articles the
    world holds now. A turn sends {!run_context.system} instead, which an
    Agent Core turn may render with the articles of its last System. Returns
    the resolved workspace root and prompt together; no prompt is built with
    an unavailable namespace. *)

val prepare_run_context :
     config:Workspace.config
  -> meta:keeper_meta
  -> profile_defaults:Keeper_types_profile.keeper_profile_defaults
  -> ?turn_group:Keeper_declared_instructions.turn_group
  -> base_dir:string
  -> runtime_id:string
  -> ?model_choice:Keeper_model_choice.t
  -> ?shared_context:Agent_core.Context.t
  -> ?admitted:Keeper_turn_start.admitted
  -> unit
  -> (run_context, prepare_error) result
(** [profile_defaults] is the immutable pre-dispatch snapshot. Pass the
    [turn_group] that supplied the turn's Goal rows to render that same
    group's instructions. Without a World projection the System carries
    the references itself. Recorded Systems always keep their original text.
    The history is
    read from disk ({!Keeper_turn_start.read}), or is [admitted]'s checkpoint
    for a direct continuation. A missing or superseded checkpoint starts fresh;
    every other load failure returns its typed error before prompt
    construction. An unreadable constitution ledger returns
    [Base_prompt_unavailable].

    [runtime_id] is the turn's assignment. {!Keeper_turn_system.issue} decides
    whether the System keeps its last articles, from the lane the first
    request goes on and what the loaded checkpoint's session context holds; a
    native continuation resends its recorded bytes
    ({!Keeper_turn_system.resend}). Either way the result is written into
    [shared_context], the context the turn's checkpoints persist. *)

(** Whether the turn starts from a checkpoint it loaded. *)
val loaded_checkpoint_present : run_context -> bool
