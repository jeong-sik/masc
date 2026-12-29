(** What a turn starts from: the history saved for its trace, the turns that
    ran after its last save, and where its System comes from
    (RFC keeper-checkpoint-cost-follows-what-a-turn-touches, S3f).

    The saved history is read back to where the turn's requests start
    ({!Keeper_history_reach}), not whole. What is taken from that tail is what
    the whole history gives, or the tail says why it is not, and then the
    whole history is read. *)

(** A native continuation's seed System and the runtime its call runs on. *)
type recorded_system =
  { runtime_id : string
  ; text : string
  }

(** What a direct continuation was admitted with. *)
type admitted =
  | Cut_call of
      { history : Keeper_turn_history.t
          (** What the call retained, whole or its end
              ({!judge_cut_call_tail}). *)
      ; system : recorded_system
      }  (** An Agent Core call that a server stop cut. *)
  | Saved_checkpoint of Keeper_turn_history.installed
      (** The Keeper's history, which goes on from what a turn saved before it
          stopped, whole or its end ({!Keeper_continued_history}). *)

type system_source =
  | Recorded of recorded_system
      (** The bytes the seed sent, sent again ({!Keeper_turn_system.resend}). *)
  | Rendered_on of Keeper_turn_system.lane
      (** Rendered for the turn. On an Agent Core lane it may keep the
          articles of the last request ({!Keeper_turn_system.issue}). *)

(** The history saved for the turn's trace. *)
type saved =
  | Loaded of Keeper_turn_history.t  (** It may hold no atom. *)
  | Absent  (** The store has no checkpoint for the trace. *)
  | Superseded
      (** An earlier [checkpoint_version] wrote it. It stays on disk until
          this turn's first save replaces it. *)

type t =
  { session : Keeper_types.session_context
  ; saved : saved
  ; unsaved : Agent_core.Types.message list
      (** The turns that ran where no checkpoint was saved, to go after
          [saved]: the ones an official client answered
          ({!Keeper_turn_bridge}), then the stored ones neither holds
          ({!Keeper_canonical_hydrate}). A store that cannot be read gives
          none, with a warning. *)
  ; system_source : system_source
  }

(** Read what a turn of [meta] assigned to [runtime_id] starts from. An open
    native request that names its journal is closed against this exact history
    before adding later turns. [Error] means the history could not be read or
    the closure could not be confirmed. *)
val read :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  base_dir:string ->
  runtime_id:string ->
  model_choice:Keeper_model_choice.t option ->
  (t, Keeper_checkpoint_store.checkpoint_load_error) result

(** Whether the end of the history a cut call retained gives the turn that
    goes on with it what the whole history gives. *)
type cut_call_tail =
  | Stands
  | Starts_too_late of { from : int }
      (** Read back to [from] instead ({!Keeper_history_reach.further_back}).
          It lies before the tail's first message. *)
  | Needs_whole_history of string
      (** The reason: the first request reads a place before the tail, or the
          canonical, which keeps the messages before the tail for every save
          of it, has no closed turn that ends there. *)

val judge_cut_call_tail :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  session_dir:string ->
  reach:Keeper_history_reach.t ->
  runtime_id:string ->
  Keeper_checkpoint_store.tail ->
  cut_call_tail
(** [runtime_id] is the runtime the call was on, which the turn goes on
    with. *)

(** A direct continuation goes on from [admitted]'s history, and no turn goes
    after it. The end of a {!Saved_checkpoint} is judged as {!read} judges the
    end it reads. When it does not give what the whole history gives, more of
    the same stored history is read, and [Error] means that this reading
    failed. Nothing else is loaded. *)
val of_admitted :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  base_dir:string ->
  runtime_id:string ->
  model_choice:Keeper_model_choice.t option ->
  admitted ->
  (t, Keeper_checkpoint_store.checkpoint_load_error) result
