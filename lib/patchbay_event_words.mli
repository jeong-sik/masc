(** What a routed event says to the Keeper who receives it, and to the operator. *)

val operator_note_sentence_ko : Patchbay_signal.trigger_envelope -> string
(** One natural Korean operator summary of [envelope] for waiting inventory
    display, kept apart from the English Keeper prompt sentence. Preserves
    tool names and signed webhook event IDs. *)

type keeper_note =
  | Work_changed of { work : string; change : string }
  | Event_seen of { what : string }
  | Scheduled_work of { occurrence_id : string; message : string }

val note_sentence : keeper_note -> string

val keeper_note_sentence : keeper_note -> string

val envelope_note : Patchbay_signal.trigger_envelope -> keeper_note

val walk_block_reason_ko : Patch_walk_laws.block_reason -> string

val walk_failure_ko : _ Patch_walk_laws.failure -> string
