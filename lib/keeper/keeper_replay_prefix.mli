(** Typed replay-prefix contract shared by dispatch, provider retry inspection,
    and checkpoint persistence.

    A media-degraded provider receives a projected dispatch prefix, while the
    durable checkpoint must retain the canonical pre-turn prefix.  This pure
    module is the single authority for splitting and restoring those prefixes. *)

type prefix_mismatch =
  | Prefix_longer_than_messages
  | Prefix_message_mismatch

type restore_error
type projection

(** No dispatch projection was applied. *)
val unchanged : projection

(** Record the exact canonical and projected prefixes used for a
    media-degraded dispatch. *)
val media_degraded :
  canonical_prefix:Agent_core.Types.message list ->
  dispatch_prefix:Agent_core.Types.message list ->
  projection

(** Record the current input appended immediately after the known seed
    prefix. Restoration checks the complete User message at that boundary;
    it never searches or rewrites arbitrary messages in the turn suffix. *)
val media_degraded_with_current_input :
  canonical_prefix:Agent_core.Types.message list ->
  dispatch_prefix:Agent_core.Types.message list ->
  canonical_input:Agent_core.Types.message ->
  dispatch_input:Agent_core.Types.message ->
  projection

val history_only : projection -> projection
(** Keep the exact canonical/dispatch history prefix authority while removing
    the current-input obligation. Official clients send the current goal on a
    separate prompt surface; this view is only for their history projection.
    Agent Core checkpoint restoration must retain the full projection. *)

(** Split [messages] after an exact structural [prefix], preserving JSON float bits. *)
val split :
  prefix:Agent_core.Types.message list ->
  Agent_core.Types.message list ->
  (Agent_core.Types.message list, prefix_mismatch) result

(** Restore a projected provider checkpoint to its canonical replay prefix.
    An unchanged projection is returned verbatim.  A media-degraded projection
    accepts either an already-canonical checkpoint or the exact dispatch prefix
    and fails explicitly for every other checkpoint. When current input was
    projected, the exact canonical or dispatch input must follow that prefix;
    missing or mismatched inputs fail without modifying the answer/tool suffix. *)
val restore_messages :
  projection ->
  Agent_core.Types.message list ->
  (Agent_core.Types.message list, restore_error) result

val restore_checkpoint :
  projection ->
  Agent_core.Checkpoint.t ->
  (Agent_core.Checkpoint.t, restore_error) result

val restore_error_to_string : restore_error -> string
