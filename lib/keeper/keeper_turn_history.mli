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

(** Read the history a turn starts from and saves next. [from] is the message
    the turn has to reach back to ({!Keeper_history_reach}); 0 or less reads
    the whole history.

    The tail starts at a closed-turn boundary at or before [from] whose first
    message opens an atom and names its Keeper turn, holds a closed message,
    and answers no tool request made before it. So atoms, message numbers and
    compaction names read on it are the ones the whole history gives. A
    boundary that does not is passed for an earlier one, down to message 0. *)
val load :
  keeper_name:string ->
  session_dir:string ->
  session_id:string ->
  from:int ->
  (t, Keeper_checkpoint_store.checkpoint_load_error) result

(** The history a retained checkpoint is ({!Keeper_checkpoint_store.load_retained_exact_snapshot}),
    read back to [from] by the rules of {!load}: what a call that was cut goes
    on from. The turn's kept proof is not touched. *)
val load_retained :
  session_dir:string ->
  reference:Keeper_checkpoint_ref.t ->
  from:int ->
  (t, Keeper_checkpoint_store.checkpoint_cas_error) result

(** The history's checkpoint as held in memory: a tail's holds only the
    messages from its base on. *)
val checkpoint : t -> Agent_core.Checkpoint.t

(** How many messages of the stored history come before {!checkpoint}'s
    first: 0 for [Full], the base for [Tail]. *)
val first_message : t -> int

(** Where a turn's in-memory list starts in the stored history, and how to
    read what comes before it. The list is the checkpoint's messages and what
    the turn added after them; anything a runtime puts in front of it (a task
    reference, a preamble) is not counted. *)
type front

(** A list that starts at message 0 and is held apart from any stored
    history. *)
val starts_whole : front

(** [Full] starts at message 0; [Tail] at its base, read from [session_dir]
    under its checkpoint's session id. Taken when the turn has its history
    and before it dispatches: a [Full]'s proof is the one the turn keeps
    then ({!Keeper_checkpoint_store.whole_history_proof}), and a later save
    of the turn replaces it. *)
val front : session_dir:string -> t -> front

(** {!first_message} of the history the front was taken from. *)
val front_first_message : front -> int

(** A checkpoint whose messages are a list from the front on, as the history
    it is: the front's own history with that checkpoint
    ({!with_checkpoint}), so a tail's keeps the base and the read proof its
    reference is made from. [starts_whole] gives [Full]. *)
val on_front : front -> Agent_core.Checkpoint.t -> t

(** The part from the front on of a list that starts at message
    [first_message]: what the turn holds of a checkpoint retained from it. For
    a tail's front the list must go on from the messages the tail's read
    returned, or end among them, as the first messages of a call the turn
    resumes do. What was read comes back as the very values that were read,
    which the read proof covers ({!exact_snapshot}). [None] when the list
    starts after the front or differs from what was read: it is not of the
    history the front is in. A front at message 0 gives a whole list as it
    is. *)
val from_front :
  front ->
  first_message:int ->
  Agent_core.Types.message list ->
  Agent_core.Types.message list option

(** The whole history's list for [messages], a list from the front on: the
    stored messages before the base, read with
    {!Keeper_checkpoint_store.load_agent_core_before_base}, then [messages].
    It is read to be looked at and dropped: it is never a turn's history and
    never saved, since a tail's save keeps the messages before the base
    itself (RFC keeper-checkpoint-cost-follows-what-a-turn-touches, S3d6).
    [starts_whole] returns [messages] with nothing read. *)
val whole :
  front ->
  Agent_core.Types.message list ->
  (Agent_core.Types.message list, Keeper_checkpoint_store.before_base_error) result

(** {!whole} with [eviction], named over [messages], renamed over the whole
    list ({!Keeper_compaction_atom.eviction_in_whole}): what a compaction
    producer that cut [messages] commits. [starts_whole] returns both
    unchanged with nothing read. [Error] says why the producer cannot
    commit: the read failed, the messages before the base moved, or the
    eviction does not land on the whole list. *)
val whole_for_eviction :
  front ->
  Agent_core.Types.message list ->
  Keeper_compaction_atom.eviction ->
  (Agent_core.Types.message list * Keeper_compaction_atom.eviction, string) result

(** The stored history the front's turn read, and the messages the turn's
    checkpoint holds after it, such as turns an official client answered
    ({!Keeper_turn_bridge}). The history is named by how many messages it
    holds and the chain over them as stored, so a whole read and a read of
    any tail name it alike. [None] for [starts_whole].

    When the read proved nothing about the turn's checkpoint, only the
    messages before the front are named, and every message the checkpoint
    holds comes after them. No message is encoded and nothing is read, but
    the proof is compared with every message the turn read. *)
val stored_and_after :
  front -> (Agent_core.Checkpoint_objects.tail_base * Agent_core.Types.message list) option

(** [t] with [checkpoint] in place of its checkpoint. A tail keeps its base,
    so [checkpoint]'s messages are again the ones after it. *)
val with_checkpoint : t -> Agent_core.Checkpoint.t -> t

(** A list from {!first_message} on, as a list from message 0. [whole] is a
    checkpoint of the whole history [t] is of, and the messages before the
    first come from it. *)
val from_message_zero :
  t ->
  whole:Agent_core.Checkpoint.t ->
  Agent_core.Types.message list ->
  Agent_core.Types.message list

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

(** The canonical history as stored, read back to [from] by the rules of
    {!load}, with the reference of the whole history its head names. The
    turn's kept proof is not touched. *)
val load_snapshot :
  session_dir:string ->
  session_id:string ->
  from:int ->
  (snapshot, Keeper_checkpoint_store.checkpoint_ref_load_error) result

(** {!load_snapshot} from the last closed turn that can start a tail: the
    shortest end that has the history's reference and context, and that
    {!retain} keeps the whole history from. *)
val load_last_turn_snapshot :
  session_dir:string ->
  session_id:string ->
  (snapshot, Keeper_checkpoint_store.checkpoint_ref_load_error) result

val snapshot_reference : snapshot -> Keeper_checkpoint_ref.t

(** The snapshot's history: a tail's checkpoint holds only the messages from
    its base on. *)
val snapshot_history : snapshot -> t

(** Install a checkpoint that goes on from the snapshot's history, over the
    canonical the snapshot's reference names. Its messages are a list from
    the history's {!first_message} on, so a tail's canonical keeps the
    messages before the base
    ({!Keeper_checkpoint_store.save_agent_core_over_snapshot},
    {!Keeper_checkpoint_store.save_agent_core_tail_over_snapshot}). *)
val save_over_snapshot :
  keeper_name:string ->
  session_dir:string ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  snapshot ->
  Agent_core.Checkpoint.t ->
  Keeper_checkpoint_store.checkpoint_installation

(** A history as {!install_over_snapshot} stored it. An end keeps the
    reference of the whole history that was stored, so that more of the same
    history can be read. *)
type installed =
  | Installed_whole of Agent_core.Checkpoint.t
  | Installed_end of
      { tail : Keeper_checkpoint_store.tail
      ; reference : Keeper_checkpoint_ref.t
      }

val installed_history : installed -> t

(** {!save_over_snapshot}, confirmed durable, with the installed history
    and its exact reference, including for a whole read.
    [Error] is the installation when it is not confirmed. *)
val install_over_snapshot :
  keeper_name:string ->
  session_dir:string ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  snapshot ->
  Agent_core.Checkpoint.t ->
  (installed * Keeper_checkpoint_ref.t, Keeper_checkpoint_store.checkpoint_installation) result

type reread_error =
  | Installed_unread of Keeper_checkpoint_store.checkpoint_ref_load_error
  | Installed_replaced of Keeper_checkpoint_ref.t
      (** The canonical is another checkpoint now, this one. *)

val reread_error_to_string : reread_error -> string

(** The installed history of [reference], read again back to [from]
    ({!load_snapshot}). *)
val reread_installed :
  session_dir:string ->
  reference:Keeper_checkpoint_ref.t ->
  from:int ->
  (installed, reread_error) result

(** Retain the snapshot's head for as long as a semantic execution names it.
    A tail's head is planned over the canonical, so it names the whole
    history ({!Keeper_checkpoint_store.retain_exact_tail_snapshot}). *)
val retain :
  session_dir:string -> snapshot -> Keeper_checkpoint_store.checkpoint_installation

(** Head bytes for the snapshot that another store keeps, with the objects
    they name durable in [session_dir] first; a tail's name the whole history
    as for {!retain}. *)
val persist :
  session_dir:string -> snapshot -> (string, Keeper_checkpoint_store.persist_error) result
