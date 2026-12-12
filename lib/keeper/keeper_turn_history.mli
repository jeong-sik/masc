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

(** [t] as a save stored [stored] with the plan's [written] proof
    ({!Keeper_checkpoint_store.Saved}). A tail keeps its base, and its proof
    becomes the save's, so a recovery copy's new message values are proven. *)
val as_saved :
  t -> Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof -> t

(** Whether the stored chain shows that the whole history's first
    [messages] messages are the ones whose chain is [chain]
    ({!Keeper_checkpoint_store.value_shows_prefix},
    {!Keeper_checkpoint_store.tail_shows_prefix}). Nothing is decoded;
    [false] does not say the history differs. *)
val shows_prefix :
  session_dir:string ->
  t ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, Keeper_checkpoint_store.prefix_error) result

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

(** The history's checkpoint captured once with the reference of the whole
    stored history it is: {!Keeper_checkpoint_store.exact_snapshot_of_value}
    for [Full], {!Keeper_checkpoint_store.exact_snapshot_of_tail} for [Tail],
    whose reference comes from the tail's own read proof. *)
type snapshot =
  | Full_snapshot of Keeper_checkpoint_store.exact_checkpoint_snapshot
  | Tail_snapshot of Keeper_checkpoint_store.exact_tail_snapshot

type snapshot_error =
  | Reference_failed of Keeper_checkpoint_store.checkpoint_ref_load_error
  | Tail_not_proven
      (** A tail's checkpoint does not begin with the messages its read
          proved, so no reference of the whole history can be made from it. *)

val snapshot_error_to_string : snapshot_error -> string

val exact_snapshot :
  expected_session_id:Keeper_id.Trace_id.t -> t -> (snapshot, snapshot_error) result

val snapshot_reference : snapshot -> Keeper_checkpoint_ref.t

(** The snapshot's history: a tail's checkpoint holds only the messages from
    its base on. *)
val snapshot_history : snapshot -> t

(** Retain the snapshot's head for as long as a semantic execution names it.
    A tail's head is planned after its base in the canonical, so it names the
    whole history ({!Keeper_checkpoint_store.retain_exact_tail_snapshot}). *)
val retain :
  session_dir:string -> snapshot -> Keeper_checkpoint_store.checkpoint_installation

(** Head bytes for the snapshot that another store keeps, with the objects
    they name durable in [session_dir] first; a tail's name the whole history
    as for {!retain}. *)
val persist :
  session_dir:string -> snapshot -> (string, Keeper_checkpoint_store.persist_error) result
