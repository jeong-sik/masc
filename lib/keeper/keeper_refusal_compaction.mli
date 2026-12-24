(** The summary that rides in place of what a refused request leaves out, committed only when the shorter request is accepted. *)

(** What the answer to a request sent instead of a refused one says about
    the front the refusal moved: it stays when that request was accepted or
    refused for a size {!is_size_refusal} names, and goes back for any other
    refusal. The summary of what the moved front leaves out commits with a
    front that stays and is dropped with one that goes back (RFC
    a-refused-request-commits-no-summary-until-its-resend-is-accepted). *)
type held_front_answer =
  | Front_stays
  | Front_given_back

val compaction_bytes_of_tokens : int -> int

val commit_compaction_for_evicted : ?max_anchor_bytes:int -> base_path:string -> keeper_name:string -> history_front:Keeper_turn_history.front -> trigger:Keeper_compaction.compaction_trigger -> first_atom:int -> state:Keeper_attempt_state.attempt_state -> Agent_core.Types.message list -> bool

val prepare_refusal_anchor : ?max_anchor_bytes:int -> base_path:string -> keeper_name:string -> history_front:Keeper_turn_history.front -> trigger:Keeper_compaction.compaction_trigger -> pending:Keeper_compaction.prepared_anchor option ref -> eviction:Keeper_compaction_atom.eviction -> Agent_core.Types.message list -> unit

val settle_refusal_anchor : history_front:Keeper_turn_history.front -> keeper_name:string -> committed:Keeper_compaction.compaction_anchor option ref -> pending:Keeper_compaction.prepared_anchor option ref -> held_front_answer -> unit

val refusal_anchor_budget : trigger:Keeper_compaction.compaction_trigger -> Keeper_attempt_state.attempt_state -> int option
