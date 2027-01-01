(** The two Memory tools that change what a Keeper remembers. Both stay
    inside MASC and never enter the external-effect Gate or approval replay
    path. *)

(** [keeper_memory_write].

    Without [source_path], writes the current Memory OS snapshot.
    With [source_path], writes only the source-bound current store.
    Body is stored as [**title** content] when [title] is non-empty.

    Args (JSON object):
    - [title] — optional hook. May be empty; then [content] stands alone.
    - [content] — body. Required; must be non-empty.
    - [source_path] — optional keeper-visible regular file. When present, the
      claim enters the source-bound current store and is revalidated before
      every recall instead of entering the ordinary Memory OS snapshot.
    - [source_sha256] — optional digest from the read of [source_path]. When
      supplied, the write requires those exact bytes.
    - [rule_id] and [premise_ids] — optional pair for an ordinary-current
      derived conclusion. Premises are exact ordinary Memory OS identities.
    - [board_post_id] and [board_comment_id] — optional Board post, and
      comment on it, an ordinary observation was read from.
    - [supersedes] — optional memory_id of the ordinary current fact this
      claim takes the place of.

    Returns a JSON string with [{ok, error_kind, ...}]:
    - On success: [ok=true], [rows_written], [outcome], [store].
    - On validation or persistence failure: [ok=false] with the
      corresponding explicit [error_kind]
      ({!Keeper_tool_memory_validation.memory_write_error_kind}).
      A [supersedes_not_current] refusal may report [rechecked_replacement]
      with [into] and [revision]. This is a separate read, after refusal,
      for comparison when searching current Memory. No claim text, no
      changed target and no automatic retry. *)
val write
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** The answer of a {!write} receipt for the repeat guard: the fields that say
    what the write did ([memory_id], [identity_disposition], [outcome], the
    source of a source-bound write, the error of a refused one), without
    snapshot [revision], [recorded_at] and the independent summary's
    presence or a separate [rechecked_replacement]. They do not describe
    a change made by the write.
    [None] for output that is not a receipt object. *)
val answer_of_output : string -> Yojson.Safe.t option

(** [keeper_memory_retract]: retract one exact ordinary-current fact. The
    durable reason is journaled with the same commit, and unsupported derived
    facts are removed by the Memory OS support fixed point. *)
val retract
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** A direct correction or retraction's [removed_memory_ids] and
    [support_invalidations]. For an ordinary target, [working_state_retained]
    says whether a separate nonempty summary remains at this revision. A
    personal retraction reports nothing about the Keeper's ordinary summary.
    No receipt names its contents. *)
val removal_receipt : Librarian_log.commit -> (string * Yojson.Safe.t) list
