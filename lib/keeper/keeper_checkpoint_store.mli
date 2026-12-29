(** Keeper checkpoint store — AGENT_CORE checkpoint persistence, AGENT_CORE
    history archive, and agent-core error classification. *)

(** Path of the canonical AGENT_CORE checkpoint file
    [session_dir/<session_id>.json]. *)
val agent_core_checkpoint_path :
  session_dir:string -> session_id:string -> string

(** Sorted-descending list of AGENT_CORE history archive filenames in
    [session_dir]. *)
val list_agent_core_history_files : session_dir:string -> string list

(** Path of an AGENT_CORE history archive entry within [session_dir]. *)
val agent_core_history_path :
  session_dir:string -> snapshot_id:string -> string

(** Compose an AGENT_CORE history archive snapshot id from a checkpoint
    (created_at_ms + keeper_generation suffix). *)
val agent_core_history_snapshot_id_of_checkpoint :
  Agent_core.Checkpoint.t -> string

(** The same id from the checkpoint's [created_at] alone, as a head's header
    gives it. *)
val agent_core_history_snapshot_id_of_created_at : float -> string

(** One input-ordered result from an explicit history deletion request. *)
type history_delete_result =
  | History_deleted of string
  | History_missing of string
  | History_refused of string
  | History_removal_failed of string

(** Delete AGENT_CORE history archive entries by [snapshot_ids]. The result
    keeps an absent file, a filename outside the exact producer contract, and
    a failed removal distinct. An interruption stops the batch. Files already
    removed stay removed. *)
val delete_agent_core_history_files :
  session_dir:string ->
  snapshot_ids:string list ->
  history_delete_result list

(** What {!delete_all_agent_core_history_files} did: how many archive entries
    it removed, and each one still there with why. *)
type history_cleared =
  { removed : int
  ; left : string list
  }

(** Delete every AGENT_CORE history archive entry of [session_dir]. The CLI
    calls it once the purged checkpoint is installed: the entries are heads
    of the checkpoint before it, so while one is there the object sweep keeps
    the content the purge removed. The next save archives
    again. [Error] when [session_dir] cannot be listed. An interruption
    propagates as in {!delete_agent_core_history_files}. *)
val delete_all_agent_core_history_files :
  session_dir:string -> (history_cleared, string) result

type purge_history = private
  { snapshot_ids : string list
  ; archive_digest : Agent_core_sha256.t
  }

(** Sorted snapshot names and the digest of those names and their head bytes.
    An unreadable archive cannot be presented as an empty one. *)
val read_purge_history : session_dir:string -> (purge_history, string) result

(** Recheck under the same session lock used by saves. If any head was added,
    removed or replaced, keep the whole archive. *)
val delete_purge_history :
  session_dir:string -> purge_history -> (history_cleared, string) result

(** Relation between an incoming checkpoint and the current known high
    watermark for the same canonical AGENT_CORE checkpoint path. *)
type save_agent_core_relation = [ `Cold | `Forward | `Equal ]

(** Why a Keeper save planned from every message instead of onto the stored
    head. [No_stored_head]: the session has no head this binary reads, as
    for a trace's first save or the replacement of a superseded version.
    [No_proof]: there is a head, but no proof of it is kept for this save. *)
type full_plan_reason =
  | No_stored_head
  | No_proof
  | Onto_refused of Agent_core.Checkpoint_objects.onto_refusal
  | Onto_unencodable
  | Onto_unreadable

(** How a save was planned: onto the stored head from a kept proof, so only
    the messages after the proven ones were encoded, or from every message,
    or for a tail, after its base in the stored head. *)
type plan_route =
  | Planned_onto_head
  | Planned_in_full of full_plan_reason
  | Planned_after_base of full_plan_reason

(** [no_stored_head], [no_proof], [not_proven], [not_at_base],
    [objects_absent], [rewrites_closed_turns], [unencodable] or
    [unreadable]. *)
val full_plan_reason_label : full_plan_reason -> string

(** [onto_head], or [full:] or [after_base:] followed by
    {!full_plan_reason_label}. *)
val plan_route_label : plan_route -> string

(** Classified checkpoint save result.

    [Stale_noop] is a successful no-op: the canonical checkpoint was left
    untouched because accepting [incoming_turn_count] would move memory
    behind the known high watermark. It must not be treated as keeper
    turn failure, pause, or stop. *)
type save_agent_core_outcome =
  | Saved of
      { relation : save_agent_core_relation
      ; turn_count : int
      ; canonical_bytes : int
      ; plan_route : plan_route
      ; checkpoint : Agent_core.Checkpoint.t
        (** What the canonical file now holds: the checkpoint passed in, or
            the recovery copy with the unencodable json dropped when its
            payload could not be encoded. A caller that reasons about the
            stored history reads this, not the value it passed. For
            {!save_agent_core_tail_for_keeper} it is the tail only: the file
            also holds the messages before the tail's base. *)
      ; content_digest : Agent_core_sha256.t
        (** The content digest of the whole stored history, including
            messages before a saved tail. Closing a turn can preserve it. *)
      ; head_digest : Agent_core.Checkpoint_objects.digest
        (** SHA-256 of the exact head bytes written, including the bundle
            references and message counts. *)
      ; written : Agent_core.Checkpoint_objects.proof
        (** The plan's proof of the written head for [checkpoint]'s
            messages. A tail save's has the tail's base and holds the
            stored messages, also a recovery copy's ({!tail_as_saved}). *)
      }
  | Stale_noop of { incoming_turn_count : int; known_turn_count : int }

(** The [canonical_bytes=], [plan=] and [outcome=] fields of a
    [checkpoint_save] log line, in that order and space-separated. A save
    that wrote nothing names [unknown] bytes and [plan=none]. *)
val save_result_log_fields : (save_agent_core_outcome, 'e) result -> string

(** Save [ckpt] in one locked disk-SSOT transaction. A missing [session_dir]
    is created by the durable writer, retaining the public create-first contract.
    [Saved] means payload, rename, and parent-directory fsync succeeded; history
    is observed best effort. [canonical_bytes] is the size of the file the save
    wrote, from that file's descriptor.

    [history_retained] is how many past turn checkpoints to leave beside the
    canonical one; rolling snapshots are archived on [Turn_closes] saves only
    (mid-turn [Turn_continues] saves leave existing history snapshots
    untouched), and zero writes no history at all. The caller reads
    {!File_setting.checkpoint_history_retained} and passes it in. The store
    never reads the setting itself: a failing read there would stop the
    best-effort history prune without saying so.

    Checkpoint watermark: returns [Ok Stale_noop] when
    [ckpt.turn_count] is older than the canonical checkpoint currently on disk.
    A stale writer must not clobber a conversation the newer writer already
    persisted, but this is not a keeper lifecycle failure. Equal turn_count
    re-saves pass. A corrupt or unreadable existing checkpoint fails closed and
    is never treated as a cold store.

    The canonical file is a head: the save writes the message
    objects and turn bundles the head names that the previous head did not,
    then the head. [boundary] says whether this save ends a Keeper turn
    ([Turn_closes] writes the turn's messages as one bundle). A failed object
    write leaves the previous head in place. When this process has not seen
    the previous head's objects (it only parsed that head), the save checks
    that each is in the session first and writes the missing ones again from
    [ckpt]'s messages, so a head never names an object that is not there.

    This save keeps nothing for the next one: it encodes every message.
    A Keeper's own saves use {!save_agent_core_for_keeper}. *)
val save_agent_core_classified :
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  (save_agent_core_outcome, string) result

(** {!save_agent_core_classified} for a save of [keeper_name]'s own
    checkpoint. The save is planned onto the head it reads under the session
    lock from the proof of [keeper_name]'s last {!load_agent_core_for_save}
    or save of this file ({!Agent_core.Checkpoint_objects.plan_onto}), so it
    encodes only the messages after the proven ones. Without a proof, or
    when the head moved since, it plans from every message
    ({!Agent_core.Checkpoint_objects.plan_save}); the outcome's
    [plan_route] tells the two apart.
    The written head's proof is kept for the next save. The Keeper is named
    here because a checkpoint's [agent_name] names the runtime its turn ran
    on. *)
val save_agent_core_for_keeper :
  keeper_name:string ->
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  (save_agent_core_outcome, string) result

(** A checkpoint read from a closed-turn boundary to its end. Its messages
    follow the stored head's first [base.base_messages]. Only
    {!load_agent_core_tail_for_save} gives a tail its base, so the base is
    where the stored head ended a closed turn; {!tail_with_checkpoint}
    keeps that base under a turn's new checkpoint. Its checkpoint alone is not the
    history: a whole save of it drops the messages before the base. [proof]
    is the read's own: it holds the tail's messages as read, so a checkpoint
    that begins with them is named as the whole stored history
    ({!exact_snapshot_of_tail}) whatever proof the store keeps by then. *)
type tail = private
  { checkpoint : Agent_core.Checkpoint.t
  ; base : Agent_core.Checkpoint_objects.tail_base
  ; proof : Agent_core.Checkpoint_objects.proof
  }

(** [tail] with [checkpoint] in place of its checkpoint, at the same base. *)
val tail_with_checkpoint : tail -> Agent_core.Checkpoint.t -> tail

(** [tail] as its save stored it: the stored checkpoint, which can be a
    recovery copy with new message values, and the save's written proof
    ({!Saved}'s [written]), which holds those messages at the tail's base. *)
val tail_as_saved :
  tail -> Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof -> tail

(** {!save_agent_core_for_keeper} for a tail [keeper_name]'s turn read with
    {!load_agent_core_tail_for_save}. The save is planned onto the stored
    head from the proof kept for the file when that proof is of the tail's
    base and holds the tail's first messages. Otherwise the route is
    [after_base:not_at_base]: a whole load or save of the file after the
    tail's read keeps a proof of message 0 in its place, and another tail
    read keeps a proof of its own messages. Otherwise, or when the plan onto the head is
    refused, the tail is saved after its base in the stored head
    ({!Agent_core.Checkpoint_objects.plan_after_base}): the head's messages
    before the base stay as they are, and the outcome's [plan_route] is
    [Planned_after_base]. A head that no longer ends a closed turn at the
    base, or a store with no head when the base is past message 0, fails
    the save; a tail is never saved from its own messages alone. The
    outcome's [checkpoint] is the tail. *)
val save_agent_core_tail_for_keeper :
  keeper_name:string ->
  session_dir:string ->
  history_retained:int ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  tail ->
  (save_agent_core_outcome, string) result

(** Run [f] under the stable checkpoint lock for [session_dir]. The lock inode
    is a sibling of the session subtree, so deleting/recreating that subtree
    cannot replace it. [f] receives the canonical session location used to
    derive the lock, keeping the lock and mutation on one path identity. *)
val with_session_lock :
  session_dir:string -> (string -> 'a) -> ('a, string) result

(** Why reading the bytes failed, when the failure says nothing about what
    the file holds. *)
type checkpoint_read_failure =
  | Os_error of Unix.error  (** An open, stat or read syscall failed. *)
  | Changed_while_read  (** The file or its directory changed during the read. *)
  | Read_raised  (** The read or decode raised an exception. *)

(** Load failure classification used by callers to distinguish
    cold-start absence from real I/O / parse / agent-core errors. *)
type checkpoint_load_error =
  | Not_found
  | Store_error of string
  | Parse_error of string
  (** A canonical this binary recognises as an earlier [checkpoint_version].
      Apart from [Parse_error] because the two need opposite answers: a
      superseded canonical is replaceable, a corrupt one is not. *)
  | Superseded_version of { expected : int; got : int }
  (** A canonical a later [checkpoint_version] wrote: an older binary is
      reading a newer workspace. Nothing here replaces or deletes it, because
      the newer binary can still read it. The codec checks the version before
      it decodes anything else, so a later build's file lands here whenever
      that build bumped [checkpoint_version]. A codec change shipped without
      a bump reads as [Parse_error] instead, and the clear deletes it
      (#38680). *)
  | Newer_version of { expected : int; got : int }
  | Io_error of string
      (** From {!load_agent_core}: the path is not a regular file, or lies
          outside the owned directory chain, so nothing was read. Elsewhere it
          also carries OS read failures: the canonical read under a save or a
          retained-reference lookup, an exception in
          {!summarize_agent_core_history_file}, and {!classify_core_error} of an
          agent-core [FileOpFailed]. Only from {!load_agent_core} does it mean
          the path, not the read, is at fault. *)
  | Read_failed of { cause : checkpoint_read_failure; detail : string }
      (** The owned-file read behind {!load_agent_core} and
          {!summarize_agent_core_history_file} failed itself; the same bytes may
          read fine next time. The other readers report this as [Io_error]. *)
  | Agent_core_error of string
  | Objects_invalid of Agent_core.Checkpoint_objects.load_error
      (** The head names a message object or bundle that is missing,
          unreadable, or not what the head says it is. *)

val checkpoint_load_error_to_string : checkpoint_load_error -> string

(** Project an [Agent_core.Error.t] to [checkpoint_load_error].

    This no longer classifies [Not_found] from string-matched
    [FileOpFailed.detail]. Cold-start "checkpoint absent" is detected at
    the OS boundary via a typed [Fs_compat.file_exists] check *before* any
    load, so any [core_error] reaching this function is a real
    I/O / parse / agent-core fault and routes accordingly. *)
val classify_core_error :
  Agent_core.Error.t -> checkpoint_load_error

(** What a turn starts from, read from the store. A trace with no checkpoint
    and one whose checkpoint an earlier [checkpoint_version] wrote both start
    without saved history; they are told apart because the first save of the
    second replaces the old file. Every other failed read is not a start: the
    saved history was not seen and may still be there. *)
type 'history turn_history =
  | Saved_history of 'history
  | No_saved_history
  | Saved_history_superseded of { expected : int; got : int }

(** Which load failures are a start without saved history ([Not_found],
    [Superseded_version]) and which are not. The turn's load
    ({!Keeper_context_core.load_context_from_checkpoint_classified}) and the
    next-request forecast decide through it. *)
val turn_history_of_load :
  ('history, checkpoint_load_error) result ->
  ('history turn_history, checkpoint_load_error) result

(** Load the canonical AGENT_CORE checkpoint for [session_id]. One read path
    for Eio and non-Eio contexts: the owned-file read distinguishes an absent
    file from a read failure, and the read and JSON decode run off the
    calling fiber when the Eio capability is installed. A [session_id] that
    is not one real path segment is refused as [Store_error] (the same
    rejection agent core store applied). *)
val load_agent_core :
  session_dir:string ->
  session_id:string ->
  (Agent_core.Checkpoint.t, checkpoint_load_error) result

(** {!load_agent_core} for [keeper_name]'s turn, which saves this file next
    with {!save_agent_core_for_keeper}. It also keeps the proof of the head
    it read ({!Agent_core.Checkpoint_objects.load_proven}), so that save
    encodes only the messages after the loaded ones. The proof holds the
    messages weakly. A read during which the file changed keeps no proof. *)
val load_agent_core_for_save :
  keeper_name:string ->
  session_dir:string ->
  session_id:string ->
  (Agent_core.Checkpoint.t, checkpoint_load_error) result

(** {!load_agent_core_for_save} that reads only the tail from the latest
    closed-turn boundary at or before message [from]
    ({!Agent_core.Checkpoint_objects.load_tail}). It reads every segment and
    header object the head names and the bundles from the boundary on, and
    decodes only the tail's messages. The bundles before the boundary are
    not read, so the head's objects count as seen only when this process
    saw this same file already; otherwise the next save looks for them. The proof it keeps covers the tail, so
    {!save_agent_core_tail_for_keeper} encodes only the messages after it. *)
val load_agent_core_tail_for_save :
  keeper_name:string ->
  session_dir:string ->
  session_id:string ->
  from:int ->
  (tail, checkpoint_load_error) result

(** Drops the proofs the store keeps for [keeper_name]'s checkpoints under
    [session_root], or for every Keeper of that name when [session_root]
    was never resolved by this process and no longer resolves. The store
    resolves a session root once per spelling and keys what it keeps under
    that resolution. A save still running keeps its proof again afterwards,
    which only names the head it wrote. *)
val forget_turn_proofs : session_root:string -> keeper_name:string -> unit

(** Message count of the canonical checkpoint for [session_id]. Answered
    without reading the file while the file on disk is the one the store's
    canonical summary was taken from (a parse or a write by this process);
    otherwise its head is read and parsed. A successful parse fills that same
    summary only if the canonical file's identity is unchanged across the
    read. This does not validate the objects the head names. Full loads still
    validate them, and saves still check their availability. Missing files and
    read/decode failures are not retained. [Ok None] when there is no checkpoint. *)
val canonical_message_count :
  session_dir:string ->
  session_id:string ->
  (int option, checkpoint_load_error) result

(** What a checkpoint list shows, read from the head and as few objects as
    it takes: the header's creation time, the message count, the system
    prompt from its header object, and [latest] of the last message it gives
    [Some] for ({!Agent_core.Checkpoint_objects.find_last}). It is for
    showing a checkpoint: the chains are not checked, as a load checks them. *)
type 'a checkpoint_summary =
  { created_at : float
  ; message_count : int
  ; system_prompt : string option
  ; latest : 'a option
  }

(** The canonical checkpoint's {!checkpoint_summary}; [Error Not_found] when
    there is none. A canonical whose header names another session is
    refused. *)
val summarize_canonical :
  session_dir:string ->
  session_id:string ->
  latest:(Agent_core.Types.message -> 'a option) ->
  ('a checkpoint_summary, checkpoint_load_error) result

(** A history archive entry's {!checkpoint_summary}. Returns [Not_found] when
    [snapshot_id] is not one real path segment (such an id can never name a
    history entry). *)
val summarize_agent_core_history_file :
  session_dir:string ->
  snapshot_id:string ->
  latest:(Agent_core.Types.message -> 'a option) ->
  ('a checkpoint_summary, checkpoint_load_error) result

(** Byte length of the canonical head for [session_id]: the summary's
    identity while the file on disk is the one this process last parsed or
    wrote, otherwise one [stat]. [Ok None] when there is no checkpoint. The
    messages are in objects, so this is the head's size, not
    the history's, and not a token estimate or a provider request size. *)
val canonical_byte_count :
  session_dir:string ->
  session_id:string ->
  (int option, checkpoint_load_error) result

(** How far the read and decode {!load_agent_core} takes got on the
    canonical, one step at a time. *)
type canonical_judgement =
  | Judged_absent
  | Judged_decoded of Agent_core.Checkpoint.t
  | Judged_superseded of { expected : int; got : int }
      (** An earlier version wrote it; a turn replaces it. *)
  | Judged_newer of { expected : int; got : int }
      (** A build that bumped [checkpoint_version] wrote it; that build can
          still read it. A later build that changed the codec without a bump
          is [Judged_undecodable] instead (#38680). *)
  | Judged_undecodable of checkpoint_load_error
      (** The bytes were read and the decoder rejected their content
          ([Parse_error] or [Store_error]). *)
  | Judged_inconclusive of checkpoint_load_error
      (** No bytes were judged: the session id is not a path segment, the read
          returned no bytes or raised, or the decoder failed for a reason that
          is not the content. *)

(** Judge the canonical without a lock. {!remove_undecodable_canonical}
    judges again under the session lock before it deletes anything. *)
val judge_canonical : session_dir:string -> session_id:string -> canonical_judgement

(** What {!remove_undecodable_canonical} found under the session lock. *)
type undecodable_removal_outcome =
  | Removed of { undecodable : checkpoint_load_error }
      (** The canonical was [Judged_undecodable] and was deleted.
          [undecodable] is the decoder's error. *)
  | Canonical_absent
  | Canonical_loadable
      (** The canonical decodes, or was written by an earlier version: a
          turn can start from it, so nothing was removed. *)

type undecodable_removal_error =
  | Removal_refused of checkpoint_load_error
      (** The canonical was [Judged_newer] (carried as [Newer_version]) or
          [Judged_inconclusive]; it stays. *)
  | Removal_failed of string
      (** The lock or the unlink failed; the canonical stays. *)
  | Removal_durability_unknown of string
      (** The unlink happened, but the directory sync that makes it durable
          failed. *)

val undecodable_removal_error_to_string : undecodable_removal_error -> string

(** Delete a canonical checkpoint that {!judge_canonical} finds
    [Judged_undecodable], for the operator's [masc_keeper_clear]. The
    judgement and the unlink run under the session lock the writers take;
    nothing else is deleted.

    A copy of the bytes survives only as far as the history window keeps
    one: a save hardlinks the canonical it installs into the window, so with
    [maintenance.checkpoint_history_retained] above 0 the entries still in the
    window share the canonical's inode (and so any change made to it in
    place); with 0 nothing is kept, and bytes no save installed were never
    linked. *)
val remove_undecodable_canonical :
  session_dir:string ->
  session_id:string ->
  (undecodable_removal_outcome, undecodable_removal_error) result

type checkpoint_identity_error =
  | Session_id_invalid of string
  | Ref_create_failed of Keeper_checkpoint_ref.create_error

type checkpoint_ref_load_error =
  | Ref_not_found
  | Ref_read_failed of checkpoint_load_error
  | Ref_identity_invalid of checkpoint_identity_error
  | Ref_session_mismatch of
      { expected : Keeper_id.Trace_id.t
      ; actual : Keeper_id.Trace_id.t
      }
  | Ref_lock_failed of string

val checkpoint_ref_create_error_to_string : Keeper_checkpoint_ref.create_error -> string
val checkpoint_identity_error_to_string : checkpoint_identity_error -> string
val checkpoint_ref_load_error_to_string : checkpoint_ref_load_error -> string

(** A load as a reader of the saved history takes it. A canonical an earlier
    [checkpoint_version] wrote ([Superseded_version]) is the deliberate hard
    cut: the turn path starts fresh on it and the next save replaces it. A
    reader answers the same fresh state, so it settles on the file instead of
    reporting it as unreadable at every pass. A keeper whose turns save no
    checkpoint (an official client) never replaces it. *)
module Saved_history : sig
  type 'a t =
    | Read of 'a
    | Superseded of { expected : int; got : int }

  (** {!checkpoint_load_error} without [Superseded_version]: that case is
      {!Superseded}, never a failure. *)
  type error =
    | Not_found
    | Store_error of string
    | Parse_error of string
    | Newer_version of { expected : int; got : int }
    | Io_error of string
    | Read_failed of { cause : checkpoint_read_failure; detail : string }
    | Agent_core_error of string
    | Objects_invalid of Agent_core.Checkpoint_objects.load_error

  (** {!checkpoint_ref_load_error} whose read failure is an {!error}. *)
  type ref_error =
    | Ref_not_found
    | Ref_read_failed of error
    | Ref_identity_invalid of checkpoint_identity_error
    | Ref_session_mismatch of
        { expected : Keeper_id.Trace_id.t
        ; actual : Keeper_id.Trace_id.t
        }
    | Ref_lock_failed of string
end

(** The cut decision for a {!checkpoint_load_error} load. Every other error
    keeps its constructor. *)
val saved_history :
  ('a, checkpoint_load_error) result -> ('a Saved_history.t, Saved_history.error) result

(** {!saved_history} for a load that reports {!checkpoint_ref_load_error}: the
    cut arrives as [Ref_read_failed (Superseded_version _)]. *)
val saved_history_of_ref :
  ('a, checkpoint_ref_load_error) result
  -> ('a Saved_history.t, Saved_history.ref_error) result

(** The text {!checkpoint_load_error_to_string} gives the same failure. *)
val saved_history_error_to_string : Saved_history.error -> string

(** The text {!checkpoint_ref_load_error_to_string} gives the same failure. *)
val saved_history_ref_error_to_string : Saved_history.ref_error -> string

(** A checkpoint value and its reference. The reference's digest is the
    content digest ({!Agent_core.Checkpoint_objects.head_content_digest}): the
    same for the value and for every head written for it, whatever turns its
    messages are split into. The value, and the trace and turn of the
    reference, are the load of one head. A snapshot carries no bytes: a store
    that keeps one writes it through {!persist_exact_snapshot} or
    {!retain_exact_snapshot}. *)
type exact_checkpoint_snapshot

val exact_snapshot_checkpoint : exact_checkpoint_snapshot -> Agent_core.Checkpoint.t

val exact_snapshot_reference :
  exact_checkpoint_snapshot -> Keeper_checkpoint_ref.t

(** The messages of {!exact_snapshot_checkpoint}. *)
val exact_snapshot_messages : exact_checkpoint_snapshot -> Agent_core.Types.message list

(** Capture a producer-returned checkpoint once: its reference is the content
    digest of the value, which the checkpoint codec's encoding gives. A value
    that begins with every message of a kept proof (the head a Keeper's turn
    loaded for its saves or last saved) is digested from that proof, so only
    the messages after the proven ones are encoded, once this build has
    confirmed the proof is over its own encoding. The first value an
    unconfirmed proof covers is digested in full and confirms it. Either way
    the reference is the fresh encoding's.

    [source] is the snapshot the value goes on from. Its read's proof is
    asked first: {!load_agent_core_exact_snapshot} keeps none for a turn.

    The snapshot holds the proof it was digested from, so retaining,
    persisting or installing it encodes only those later messages too. *)
val exact_snapshot_of_value :
  ?source:exact_checkpoint_snapshot ->
  expected_session_id:Keeper_id.Trace_id.t -> Agent_core.Checkpoint.t ->
  (exact_checkpoint_snapshot, checkpoint_ref_load_error) result

(** A turn's tail and the reference of the whole stored history it
    continues: the stored head's messages before the tail's base, then the
    tail's checkpoint's. It is kept through {!retain_exact_tail_snapshot} or
    {!persist_exact_tail_snapshot}, which write that whole history's head. *)
type exact_tail_snapshot

(** The tail: its checkpoint holds only the messages from its base on. *)
val exact_tail_snapshot_tail : exact_tail_snapshot -> tail

val exact_tail_snapshot_reference : exact_tail_snapshot -> Keeper_checkpoint_ref.t

type tail_reference_error =
  | Tail_not_proven
      (** The checkpoint does not begin with the messages the tail's read
          proved, so it is not a tail of that history. *)
  | Tail_reference_failed of checkpoint_ref_load_error

val tail_reference_error_to_string : tail_reference_error -> string

(** The tail's snapshot. Its reference is digested from the tail's own read
    proof ({!Agent_core.Checkpoint_objects.content_digest_onto}), never from
    the proofs the store keeps, which by then can be gone or another read's:
    without the read's proof a tail would be digested as a history of the
    tail alone. Only the messages after the proven ones are encoded, or the
    tail's when this build has not confirmed the proof; nothing is read. A
    tail read past message 0 that holds no message has a proof that covers
    no checkpoint, so it never gets a reference ([Tail_not_proven]). *)
val exact_snapshot_of_tail :
  expected_session_id:Keeper_id.Trace_id.t ->
  tail ->
  (exact_tail_snapshot, tail_reference_error) result

(** {1 A checkpoint's prefix by chain}

    Whether a turn's checkpoint begins with the messages a head holds up to a
    count, shown by the chain over them
    ({!Agent_core.Checkpoint_objects.chain_at}) instead of by decoding the
    head. *)

type prefix_error =
  | Prefix_not_proven
      (** The tail does not begin with the messages its read proved, by
          identity. A whole value without such a proof is only not shown. *)
  | Prefix_unreadable of checkpoint_ref_load_error

val prefix_error_to_string : prefix_error -> string

(** The proof the turn's last load for a save, or its last save, kept for the
    whole history of [checkpoint]'s session. It proves [checkpoint] only when
    it covers it ({!Agent_core.Checkpoint_objects.covers}): the caller asks,
    since the answer compares every message. Nothing is read. *)
val whole_history_proof :
  session_dir:string -> Agent_core.Checkpoint.t -> Agent_core.Checkpoint_objects.proof option

(** [value_shows_prefix ~session_dir checkpoint ~messages ~chain]: [true]
    when the turn's kept proof of the whole history covers [checkpoint] and
    the stored bytes it read give [chain] over the first [messages] messages,
    read from the head the proof names, its segments and at most one bundle.
    [false] says only that the chain does not show it: no such proof, a count
    past the proof, or bytes another build wrote for the same values. *)
val value_shows_prefix :
  session_dir:string ->
  Agent_core.Checkpoint.t ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result

(** {!value_shows_prefix} for a tail, by its own read proof, whose head holds
    the messages before the base as well. *)
val tail_shows_prefix :
  session_dir:string ->
  tail ->
  messages:int ->
  chain:Agent_core.Checkpoint_objects.chain ->
  (bool, prefix_error) result

(** {1 The messages before a tail} *)

type before_base_error =
  | Before_base_unreadable of checkpoint_load_error
  | Base_chain_unreadable of checkpoint_ref_load_error
  | Base_moved
      (** The stored head's chain at [base_messages] is not [base_chain]:
          another writer replaced or cut the messages before the base after
          the tail was read. *)

val before_base_error_to_string : before_base_error -> string

(** The stored head's first [base.base_messages] messages, the ones a tail
    read at [base] leaves on disk. The whole head is decoded, as
    {!load_agent_core} decodes it, and the read's proof is not kept, so the
    proof the turn's next save uses does not change. [Base_moved] when the
    head no longer holds those messages. [Ok []] for a base at message 0,
    with nothing read. *)
val load_agent_core_before_base :
  session_dir:string ->
  session_id:string ->
  base:Agent_core.Checkpoint_objects.tail_base ->
  (Agent_core.Types.message list, before_base_error) result

(** Load head bytes {!persist_exact_snapshot} returned, with the objects they
    name read from [session_dir]. The reference is the head's content
    digest. *)
val exact_snapshot_of_head_bytes :
  session_dir:string ->
  expected_session_id:Keeper_id.Trace_id.t ->
  string ->
  (exact_checkpoint_snapshot, checkpoint_ref_load_error) result

(** Read an exact canonical snapshot (see {!exact_checkpoint_snapshot} for
    where its value comes from) and run [f] while retaining the same
    stable session lock used by checkpoint writers and session removal.
    A source-read or lock-acquisition failure does not run [f]. Callback results
    are preserved; exceptions, including Eio cancellation, propagate after
    lock cleanup.

    [f] must not re-enter checkpoint operations that acquire this session's
    lock. Perform model inference before this call. A callback that acquires
    Memory locks must acquire them inside this source lock and must retain
    the existing source-before-Memory lock order. The outer error can report
    lock-release failure after [f] completed, so an effectful callback must
    track its own committed outcome rather than infer it from [Error]. *)
val with_agent_core_exact_snapshot :
  session_dir:string ->
  session_id:string ->
  (exact_checkpoint_snapshot -> 'a) ->
  ('a, checkpoint_ref_load_error) result

(** Load an exact canonical checkpoint snapshot under the session lock, as
    {!with_agent_core_exact_snapshot} reads it. *)
val load_agent_core_exact_snapshot :
  session_dir:string ->
  session_id:string ->
  (exact_checkpoint_snapshot, checkpoint_ref_load_error) result

(** {!load_agent_core_exact_snapshot} for the end of the canonical: the
    messages from the latest closed-turn boundary at or before [from] on. The
    reference is the whole history's, since the head names the chain over
    every message. The messages before the boundary are not read, so nothing
    is said about whether they are stored. The turn's kept proof is not
    touched. *)
val load_agent_core_exact_tail_snapshot :
  session_dir:string ->
  session_id:string ->
  from:int ->
  (exact_tail_snapshot, checkpoint_ref_load_error) result

(** The snapshot as one of a whole history: [Some] when its base is message
    0, so no message is missing from it. *)
val whole_of_exact_tail_snapshot : exact_tail_snapshot -> exact_checkpoint_snapshot option

(** Read the canonical content digest under the session lock. Pass the
    [head_digest] from [Saved] as [saved_head_digest]. An unchanged head
    skips object reads, so damage to the objects alone goes unseen. If the
    head bytes changed, verify the referenced history before returning its
    content digest. Both paths check the session identity. *)
val load_agent_core_content_digest :
  session_dir:string ->
  session_id:string ->
  saved_head_digest:Agent_core.Checkpoint_objects.digest ->
  (Agent_core_sha256.t, checkpoint_ref_load_error) result

type canonical_history_boundary =
  { closed_messages : int
  ; open_messages : int
  }

(** Load the canonical snapshot and its closed/open message counts from the
    same locked head. This is an observation of that head: the snapshot's
    content digest does not identify how its messages are split into turns. *)
val load_agent_core_exact_snapshot_with_boundary :
  session_dir:string ->
  session_id:string ->
  (exact_checkpoint_snapshot * canonical_history_boundary, checkpoint_ref_load_error) result

(** [find_last_agent_core_message ~session_dir ~session_id find] is the first
    [Some] that [find] gives for the canonical's messages, or [None] when it
    gives none for any of them. [find] is asked each message once, from the
    last to the first ({!Agent_core.Checkpoint_objects.find_last}). It reads
    the head under the session lock and then only the objects on the way to
    the message that answered: an open message by itself, a turn's bundle
    whole, and the segments that list the turns before the head's. Each is
    checked against its digest, and nothing is said about the messages before
    the one that answered. A canonical that cannot be read whole can
    therefore answer here. A missing file is [Ref_not_found]; a head of
    another session is [Ref_session_mismatch].

    [find] runs where the objects are read and decoded, which is a pool domain
    when the caller is an Eio fiber and the pool exists. It must not perform
    Eio effects. *)
val find_last_agent_core_message :
  session_dir:string ->
  session_id:string ->
  (Agent_core.Types.message -> 'a option) ->
  ('a option, checkpoint_ref_load_error) result

type checkpoint_cas_error =
  | Source_unavailable of checkpoint_ref_load_error
  | Source_changed of Keeper_checkpoint_ref.t
  | Candidate_identity_invalid of checkpoint_identity_error
  | Candidate_session_mismatch of
      { expected : Keeper_id.Trace_id.t
      ; candidate : Keeper_id.Trace_id.t
      }
   | Candidate_turn_regressed of
       { source_turn : int
       ; candidate_turn : int
       }
   | Candidate_unencodable of Agent_core.Error.t
       (** The checkpoint codec refused the candidate. *)
   | Candidate_content_mismatch of
       { reference : Keeper_checkpoint_ref.t
       ; content : Agent_core_sha256.t
       }
       (** The snapshot's value does not encode to the content its reference
           names. *)
   | Candidate_not_after_base of Agent_core.Checkpoint_objects.after_base_refusal
       (** A tail's retained head: the canonical no longer holds the
           tail's base, or the objects before it are gone. *)
   | Objects_not_installed of Keeper_checkpoint_object_store.write_error
       (** A message object or bundle the head would name was not written, so
           the head was not either. *)
   | Commit_not_installed of Keeper_fs.durable_write_error

type checkpoint_installation_auxiliary =
  | Commit_durability_unknown of Keeper_fs.durable_write_error
  | Commit_observer_failed of Eio.Exn.with_bt
  | Release_process_lock_failed of File_lock_eio.durable_lock_error
  | Post_commit_unwind_interrupted of Eio.Exn.with_bt

type not_installed_checkpoint =
  { cause : checkpoint_cas_error
  ; auxiliary : checkpoint_installation_auxiliary list
  }

type installed_checkpoint =
  { installed_ref : Keeper_checkpoint_ref.t
  ; auxiliary : checkpoint_installation_auxiliary list
  }

type checkpoint_installation =
  | Not_installed of not_installed_checkpoint
  | Installed of installed_checkpoint

val checkpoint_cas_error_to_string : checkpoint_cas_error -> string

val checkpoint_installation_auxiliary_to_string :
  checkpoint_installation_auxiliary -> string

val require_confirmed_installation : checkpoint_installation ->
  (Keeper_checkpoint_ref.t, checkpoint_installation) result
(** Interpret the staged write result without performing another write or read.
    Return its exact installed reference when the head is known to be durable:
    [Installed] with no [Commit_durability_unknown]. An observer failure, a
    lock release failure or an interrupted unwind happened after the durable
    commit, so it is accepted and logged with the reference; the caller still
    holds it in the installation it passed. [Not_installed], and [Installed]
    with [Commit_durability_unknown], remain the original result value. An
    actual Eio cancellation in observer/unwind auxiliary evidence is reraised
    with its original exception and backtrace, including when bytes were
    already installed. Callers retain that installed evidence but cannot
    convert cancellation into a retryable storage error. This function does
    not reconfirm uncertain durability. *)

(** Conditionally publish [candidate] only when the canonical head still
    names exactly [expected_source_ref]. The stable session lock is reacquired,
    the current head is read, and an equal-turn checkpoint with different
    content is rejected as [Source_changed]. The candidate's objects are
    written before its head, laid out against the canonical head read before
    the lock; [boundary] says whether the install ends a Keeper turn. The
    digest is always compared with the head read now. On success the
    returned ref is the content digest of the head passed to the durable
    atomic writer. A writer error after atomic rename is an [Installed] result
    carrying [Commit_durability_unknown], never a retryable not-installed
    failure. Releasing the stable lock cannot replace the already-computed body
    result: [Not_installed] retains its exact cause and [Installed] retains its
    exact reference, with [Release_process_lock_failed] appended as auxiliary
    evidence in either case.
    The payload-store commit is not an operation terminal fact; the Keeper
    operation journal owns that authority.

    The closed result distinguishes [Not_installed] from [Installed].
    Observer, release-lock, and unwind failures after durable commit remain
    typed [auxiliary] facts beside the exact installed reference; they
    never become install failures or retry signals. An exception before commit
    is re-raised with its original raw backtrace.

    [keeper_name] names the Keeper whose turn goes on from [candidate]. The
    turn then holds the installed head's messages, so their proof is kept for
    its next save, as {!save_agent_core_for_keeper} keeps one. *)
val save_agent_core_if_source :
  ?keeper_name:string ->
  session_dir:string ->
  expected_source_ref:Keeper_checkpoint_ref.t ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** {!save_agent_core_if_source} with [source]'s reference, for a candidate
    that goes on from [source]'s checkpoint. [source]'s proof holds the
    messages of the head it was read from or digested from, so those
    [candidate] still begins with, by identity, are not encoded again. A candidate that changes a closed turn before the
    last, or a canonical that moved since the read, is planned in full; the
    second is then refused as [Source_changed].

    The returned ref is the content digest of the head written. It is over
    the source's stored bytes for the messages kept, and the save does not
    write them again as this build encodes them. A caller that compares the
    installed reference with one computed from the value, before the save or
    after it, gets the same one only while this build encodes those messages
    to the bytes stored; one that must install a reference it computed
    beforehand uses {!save_exact_snapshot_if_source}.

    A [checkpoint_save_over_read] log line names how it was planned
    ({!plan_route_label}) and whether it was installed. *)
val save_agent_core_over_snapshot :
  ?keeper_name:string ->
  session_dir:string ->
  source:exact_checkpoint_snapshot ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** {!save_agent_core_over_snapshot} for a tail: [candidate] holds the
    messages from the tail's base on, and the canonical keeps those before
    it. What the tail's proof does not carry is planned after the base in the
    canonical; [Candidate_not_after_base] when it no longer holds the base. *)
val save_agent_core_tail_over_snapshot :
  ?keeper_name:string ->
  session_dir:string ->
  source:exact_tail_snapshot ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** {!save_agent_core_if_source} for a snapshot, for a caller that recorded
    its reference beforehand: the canonical is replaced by a head of that
    very reference, or not at all. A plan with another content comes back
    [Not_installed] with [Candidate_content_mismatch] before anything is
    written. The messages the snapshot's proof holds are not encoded again,
    and the save logs its route as {!save_agent_core_over_snapshot} does. *)
val save_exact_snapshot_if_source :
  ?keeper_name:string ->
  session_dir:string ->
  expected_source_ref:Keeper_checkpoint_ref.t ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  exact_checkpoint_snapshot ->
  checkpoint_installation

(** Install only if no canonical checkpoint exists, under the same stable
    session lock as source CAS. A concurrently created checkpoint produces
    [Source_changed]; corrupt/unreadable existing bytes are never overwritten.
    Installation and durability semantics match [save_agent_core_if_source]. *)
val save_agent_core_if_absent :
  ?keeper_name:string ->
  session_dir:string ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** Install a head whose open turn was closed from the open messages' objects
    ({!Agent_core.Checkpoint_objects.close_open_turn} of [known]'s head),
    under the same stable session lock and source check as
    [save_agent_core_if_source]. Closing keeps the turn count and content
    digest, so the installed ref is the source's. The published summary keeps
    [known]'s knowledge of the head's objects, since only the open messages
    were read. Both heads must name [session_id], the session whose canonical
    is replaced; a head naming another session is refused. *)
val close_open_turn_if_source :
  session_dir:string ->
  session_id:string ->
  Keeper_checkpoint_store_canonical.known_canonical ->
  Agent_core.Checkpoint_objects.closing ->
  checkpoint_installation

(** Retain an accepted immutable checkpoint outside rolling history, as a head
    whose objects sit with the canonical's. The path is derived internally
    from its reference, under [session_dir]. An existing head must validate
    against that exact reference before any write; corrupt evidence is never
    repaired. A retry durably rewrites a head for the same content to
    reconfirm fsync after an earlier uncertain publication.

    [Installed] describes the retained artifact, not the latest canonical file.
    Only an installation without durability uncertainty permits a journal to
    reference it. Persist these bytes before the journal Suspend CAS; a failed
    CAS may leave an unreferenced artifact; this API never removes it, and
    [Keeper_retained_checkpoint_sweep] does at the next server startup. These bytes are accepted evidence, not authority to roll the shared
    canonical conversation back: cooperative A continuation must preserve B's
    newer shared history and use an explicit settled boundary and original
    admitted input. Exact runtime recovery remains a separate contract.

    Whole-session cleanup (including shutdown [remove_session_dir]) can remove
    this directory. Runtime journal lifecycle integration must settle or protect
    owned continuations before that cleanup. Owner/native callers, those cleanup
    guards are not wired by this primitive. *)
val retain_exact_snapshot :
  session_dir:string -> exact_checkpoint_snapshot -> checkpoint_installation

(** {!retain_exact_snapshot} for a tail: the retained head is planned over
    the canonical as the session holds it, which keeps the messages before
    the tail's base, so it names the whole history, and its content must be
    the tail's reference.
    [Candidate_not_after_base] when the canonical no longer holds the base. *)
val retain_exact_tail_snapshot :
  session_dir:string -> exact_tail_snapshot -> checkpoint_installation

type persist_error =
  | Persist_session_unavailable of string
  | Persist_unencodable of Agent_core.Error.t
  | Persist_content_mismatch of
      { reference : Keeper_checkpoint_ref.t
      ; content : Agent_core_sha256.t
      }
  | Persist_objects_failed of Keeper_checkpoint_object_store.write_error
  | Persist_canonical_unavailable of checkpoint_ref_load_error
      (** A tail's head: the canonical it is planned after is absent or
          cannot be read. *)
  | Persist_not_after_base of Agent_core.Checkpoint_objects.after_base_refusal
      (** A tail's head: the canonical no longer holds the tail's base, or
          the objects before it are gone. *)

val persist_error_to_string : persist_error -> string

(** Head bytes for [snapshot] that another store can keep, with the objects
    they name durable in [session_dir] first, under the session lock.
    {!exact_snapshot_of_head_bytes} loads them back. The objects are kept as
    long as a sweep root names them. *)
val persist_exact_snapshot :
  session_dir:string ->
  exact_checkpoint_snapshot ->
  (string, persist_error) result

(** {!persist_exact_snapshot} for a tail: the head is planned over the
    canonical as the session holds it, which keeps the messages before the
    tail's base, so it names the whole history, and its content must be the
    tail's reference. *)
val persist_exact_tail_snapshot :
  session_dir:string ->
  exact_tail_snapshot ->
  (string, persist_error) result

(** What {!back_up_canonical} wrote: the copied head's path and the bytes of
    the head and every object. *)
type canonical_backup =
  { backup_head : string
  ; backup_bytes : int
  }

type backup_error =
  | Backup_canonical_unreadable of checkpoint_load_error
  | Backup_canonical_absent
  | Backup_content_changed of
      { expected : Agent_core_sha256.t
      ; actual : Agent_core_sha256.t
      }
      (** The canonical's content digest is [actual], not the source the
          caller read. *)
  | Backup_object_unreadable of
      { digest : string
      ; detail : string
      }
  | Backup_file_conflict of string
      (** A file in the backup holds other bytes than the one it copies. *)
  | Backup_write_failed of
      { path : string
      ; error : Keeper_fs.durable_write_error
      }
  | Backup_read_back_mismatch of string

val backup_error_to_string : backup_error -> string

(** Copies the canonical head for [session_id] and every object it names into
    [backup_dir], at the paths they have under [session_dir]
    ([<session_id>.json], [objects/<aa>/<sha256>]): the objects first, each
    checked against its digest, then the head. With the server stopped,
    copying the contents of [backup_dir] over [session_dir] puts the
    checkpoint back. [content] is the content digest of the checkpoint the
    caller read; a canonical with another one is not copied. A file already
    in [backup_dir] is kept when it holds the same bytes, so a retried backup
    of one checkpoint succeeds. Files are written durably below
    [ownership_root]. *)
val back_up_canonical :
  session_dir:string ->
  session_id:string ->
  ownership_root:string ->
  backup_dir:string ->
  content:Agent_core_sha256.t ->
  (canonical_backup, backup_error) result

(** The session subdirectory holding retained artifacts, each named
    [<sha256>.json] after its reference. *)
val retained_dirname : string

type release_failure =
  | Lock_held_elsewhere
      (** The session's checkpoint lock was held at the attempt. Nothing
          waited and the file stays; it is unnamed, so the startup sweep
          removes it. *)
  | Release_failed of string

val release_retained :
  session_root:string -> Keeper_chat_operation_store.released_checkpoint ->
  (unit, release_failure) result
(** Remove the retained artifact a confirmed journal commit released, under
    [session_root], holding the same session lock that retention and exact
    reads take. The lock is tried once and never waited for. An absent
    artifact or retained directory is already released. A path outside the
    owned, symlink-free directory chain, or one that is not a regular file, is
    refused and left in place. The removal is not fsynced: an artifact a crash
    restores is unnamed, and [Keeper_retained_checkpoint_sweep] removes it at
    the next startup. *)

(** Read only the artifact addressed by the complete accepted reference, under
    the stable session lock. Validates immutable bytes, trace and turn count;
    returns their snapshot or a typed error. Never falls back to the latest
    canonical checkpoint, rolling history, or an empty context. A caller must
    load and validate the bytes before a Resume CAS: possession of a reference
    alone proves no checkpoint availability. Reload after an uncertain write
    establishes byte identity, not fsync; successful retention must reconfirm
    durability before a new journal reference is committed. *)
val load_retained_exact_snapshot :
  session_dir:string -> reference:Keeper_checkpoint_ref.t ->
  (exact_checkpoint_snapshot, checkpoint_cas_error) result

(** {!load_retained_exact_snapshot} for the end of the retained history: the
    messages from the latest closed-turn boundary at or before [from] on. The
    reference is checked as for the whole, since the head names the chain over
    every message. The messages before the boundary are not read, so nothing
    is said about whether they are stored. The turn's kept proof is not
    touched. *)
val load_retained_tail :
  session_dir:string -> reference:Keeper_checkpoint_ref.t -> from:int ->
  (tail, checkpoint_cas_error) result

type 'current retained =
  | Retained_current of 'current
  | Retained_superseded of
      { reference : Keeper_checkpoint_ref.t
      ; expected_version : int
      ; got_version : int
      ; pending_input : Agent_core.Agent_input_request.pending option
      }

type retained_snapshot = exact_checkpoint_snapshot retained

(** A retained head as the head alone names it: its reference, the number of
    messages it holds, the chain over them
    ({!Agent_core.Checkpoint_objects.head_chain}), its pending input and its
    context. *)
type retained_head =
  { retained_reference : Keeper_checkpoint_ref.t
  ; retained_messages : int
  ; retained_chain : Agent_core.Checkpoint_objects.chain
  ; retained_pending_input : Agent_core.Agent_input_request.pending option
  ; retained_context : Agent_core.Context.t
  }

val load_retained_snapshot :
  session_dir:string -> reference:Keeper_checkpoint_ref.t ->
  (retained_snapshot, checkpoint_cas_error) result

(** {!load_retained_snapshot} without reading the objects the head names: the
    reference, message count, chain, pending input and context come from the
    head.
    It does not prove the objects are stored or decode; a reader that needs
    the messages loads the snapshot. *)
val load_retained_head :
  session_dir:string -> reference:Keeper_checkpoint_ref.t ->
  (retained_head retained, checkpoint_cas_error) result

(** {!load_retained_head} for a reader that needs a head of this version: a
    superseded one is an error, as for {!load_retained_exact_snapshot}. *)
val load_retained_exact_head :
  session_dir:string -> reference:Keeper_checkpoint_ref.t ->
  (retained_head, checkpoint_cas_error) result

(** Whether [current], a read of the canonical in [session_dir], begins with
    every message of the head retained in [retained_session_dir]. The stored
    chains answer when they are equal, with no retained message read;
    otherwise the retained messages are loaded and compared as values. *)
val continues_retained :
  session_dir:string ->
  exact_checkpoint_snapshot ->
  retained_session_dir:string ->
  retained_head ->
  (bool, checkpoint_cas_error) result

module For_testing : sig
  val save_agent_core_for_keeper_measured :
    keeper_name:string -> session_dir:string -> history_retained:int ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t -> (save_agent_core_outcome * int option, string) result
  (** Count payload bytes from the message objects, the head and fallback
      archive writes in this save. A stale no-op and a hardlink write no payload bytes. [None]
      means an archive write may have partially failed, or the count overflowed;
      callers must not present it as a measured zero. This is a logical payload
      count, not physical device traffic, metadata, or fsync traffic. New store
      write paths must report their payload through the same observation. *)

  val retained_payload_bytes : directory:string -> int
  (** Recursively count logical regular-file bytes once per device/inode,
      without following symlinks. Intended for a private benchmark directory. *)

  val with_before_history_link : (unit -> unit) -> (unit -> 'a) -> 'a
  (** Pause the accepted history-link syscall job. The hook must not perform
      Eio effects; the caller retains its checkpoint transaction until the
      syscall job completes. *)

  val retain_exact_snapshot_with_writer :
    write_checkpoint_bytes:
      (on_durable_commit:(unit -> unit) -> ownership_root:string ->
       path:string -> bytes:string ->
       (Keeper_fs.durable_commit_outcome, Keeper_fs.durable_write_error) result) ->
    session_dir:string -> exact_checkpoint_snapshot -> checkpoint_installation

  val save_agent_core_if_source_with_observer :
    on_checkpoint_commit_observer:(Keeper_checkpoint_ref.t -> unit) ->
    session_dir:string ->
    expected_source_ref:Keeper_checkpoint_ref.t ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t ->
    checkpoint_installation

  val save_agent_core_if_source_with_release_failure :
    release_failure:File_lock_eio.durable_lock_error ->
    on_checkpoint_commit_observer:(Keeper_checkpoint_ref.t -> unit) ->
    session_dir:string ->
    expected_source_ref:Keeper_checkpoint_ref.t ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t ->
    checkpoint_installation

  val save_agent_core_if_source_with_acquire_failure :
    acquire_failure:File_lock_eio.durable_lock_error ->
    on_checkpoint_commit_observer:(Keeper_checkpoint_ref.t -> unit) ->
    session_dir:string ->
    expected_source_ref:Keeper_checkpoint_ref.t ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t ->
    checkpoint_installation

  val save_agent_core_if_source_with_writer :
    write_checkpoint_bytes:
      (on_durable_commit:(unit -> unit) ->
       ownership_root:string ->
       path:string ->
       bytes:string ->
       (Keeper_fs.durable_commit_outcome, Keeper_fs.durable_write_error) result) ->
    on_checkpoint_commit_observer:(Keeper_checkpoint_ref.t -> unit) ->
    session_dir:string ->
    expected_source_ref:Keeper_checkpoint_ref.t ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t ->
    checkpoint_installation

  val save_agent_core_if_source_with_post_commit_unwind :
    post_commit_unwind:(unit -> unit) ->
    on_checkpoint_commit_observer:(Keeper_checkpoint_ref.t -> unit) ->
    session_dir:string ->
    expected_source_ref:Keeper_checkpoint_ref.t ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t ->
    checkpoint_installation

  val save_agent_core_for_keeper_with_before_stage :
    before_stage:(Keeper_fs.durable_write_stage -> unit) ->
    keeper_name:string ->
    session_dir:string ->
    history_retained:int ->
    boundary:Agent_core.Checkpoint_objects.boundary ->
    Agent_core.Checkpoint.t ->
    (save_agent_core_outcome, string) result
  (** {!save_agent_core_for_keeper} with [before_stage] run just before each
      filesystem step of the canonical write. *)

end
