(** The history a Keeper turn holds in memory and saves: the whole stored
    history, or a tail of it read from a closed-turn boundary
    (RFC keeper-checkpoint-cost-follows-what-a-turn-touches, S3d).

    A tail's checkpoint is not the history. The stored head keeps the
    messages before the tail's base, and a save of the tail keeps them
    there. A count of the history's messages adds {!first_message}. *)

type t =
  | Full of Agent_core.Checkpoint.t
      (** The whole history: a for-save load, a rewritten checkpoint such as
          an admitted approval or a direct continuation, or the fresh history
          of a trace with none saved or with a superseded version. *)
  | Tail of Keeper_checkpoint_store.tail
      (** {!Keeper_checkpoint_store.load_agent_core_tail_for_save}'s read. *)

(** The history's checkpoint as held in memory: a tail's holds only the
    messages from its base on. *)
val checkpoint : t -> Agent_core.Checkpoint.t

(** How many messages of the stored history come before {!checkpoint}'s
    first: 0 for [Full], the base for [Tail]. *)
val first_message : t -> int

(** [t] with [checkpoint] in place of its checkpoint. A tail keeps its base,
    so [checkpoint]'s messages are again the ones after it. *)
val with_checkpoint : t -> Agent_core.Checkpoint.t -> t

(** Save the history in one locked transaction: [Full] with
    {!Keeper_checkpoint_store.save_agent_core_for_keeper}, [Tail] with
    {!Keeper_checkpoint_store.save_agent_core_tail_for_keeper}, which keeps
    the stored messages before the base. [Turn_closes_before]'s [open_from]
    counts {!checkpoint}'s messages in both. A tail's outcome holds the tail
    only. *)
val save :
  keeper_name:string ->
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  t ->
  (Keeper_checkpoint_store.save_agent_core_outcome, string) result
