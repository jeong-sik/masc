(** Reaction queries require a complete observed reaction source. Toggles
    retain persistence across staging, exact snapshot CAS, model publication
    and receipt acknowledgement. Uncertain writes and failed publication do
    not authorize a normal retry or blind rollback. *)

open Board_types

val compare_reaction_target_type : reaction_target_type -> reaction_target_type -> int
(** Canonical closed-variant ordering, retained by the public Core include. *)

val normalize_reaction_user_id : string option -> string option

val reaction_summaries_batch_unlocked :
  store ->
  targets:reaction_target list ->
  ?user_id:string ->
  unit ->
  (reaction_target * reaction_summary list) list
(** Compute batch reaction summaries while caller holds [persist_mutex] and
    [store.mutex] and has already canonicalized [targets]. *)

val list_reactions_batch :
  store ->
  targets:(reaction_target_type * string) list ->
  ?user_id:string ->
  unit ->
  ((reaction_target * reaction_summary list) list, board_error) result
(** One scan produces a row for each distinct requested target, in unspecified
    order. A target with no matching reaction rows receives an empty summary;
    target existence is not checked. *)

val toggle_reaction :
  store ->
  reader:Board_access.reader -> target_type:reaction_target_type ->
  target_id:string ->
  user_id:string ->
  emoji:string ->
  (reaction_toggle_result, board_error) result
(** Retain the original reader independently of user_id and guard complete
    canonical parent snapshots through rewrite. The result's post_id is that
    exact admitted parent, including for a comment target. *)

val set_reaction :
  store ->
  reader:Board_access.reader -> target_type:reaction_target_type ->
  target_id:string ->
  user_id:string ->
  emoji:string ->
  active:bool ->
  (reaction_set_outcome, board_error) result
(** Idempotent desired-state reaction write. Retains the original reader
    independently of [user_id] and guards complete canonical parent snapshots.
    When [active] already matches the stored reaction state, verifies parent
    and reaction snapshots read-only via {!Board_reactions_source.check_admission}
    without rewriting the file or changing [created_at]. *)
