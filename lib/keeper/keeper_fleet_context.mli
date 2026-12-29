(** A standing Fleet Messages section can already be in the history selected
    for this specific request. Only the issuer's complete, unchanged list is
    reusable. A changed list keeps its framing, count and order intact. *)
type t

val project :
  assembly:Keeper_context_assembly.t ->
  Agent_core.Types.message list ->
  Agent_core.Types.message list * t option
(** Run after windowing, including on every narrower retry. The returned
    evidence describes this projection alone. Never edit retained messages
    or use a quoted message, a compaction summary or an earlier attempt as
    evidence that an announcement is still in view. *)

val outside_present : t -> bool
val prompt_blocks : t -> Turn_record.prompt_block list -> Turn_record.prompt_block list

val matches_outside :
  t -> issued:string -> Agent_core.Types.message -> bool
(** Bind ordinary recall only to the exact projected carrier of the issued
    text, including its metadata. *)

val is_outside_carrier : Agent_core.Types.message -> bool
(** Shape check for a captured Outside context, plain or Fleet-stamped.
    The stamp alone proves nothing. The request's issuer binding and the
    stored message artifact are checked separately. *)
