(** Meaning preservation of derived received-work context. This does not judge
    permission, completion, Memory disposition or the original queue entries. *)
type verdict = Faithful | Needs_revision | Insufficient_evidence

type observation
val observation_to_yojson : observation -> Yojson.Safe.t
(** Completed reviews record whether they resumed after a settings change.
    Elapsed time covers the entire wait, including reauthorization. *)

type withholding_kind =
  | Not_withheld
  | Withdrawn
  | Needs_revision
  | Review_failed of string

val withholding_kind : observation -> withholding_kind
(** Whether publication is withheld. Only {!Skipped} (including a withdrawal
    before the first dispatch that cannot resume) and an explicit {!Faithful} or
    {!Insufficient_evidence} verdict are {!Not_withheld}. A {!Needs_revision}
    verdict, incomplete {!Checking}, {!Failed}, and {!Invalid_answer} withhold
    publication. *)

val run :
  ?withdrawal:System_one_order.withdrawal ->
  ?observe:(observation -> unit) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_id:string -> input:Keeper_librarian_context.input ->
  proposed:Keeper_librarian_context.pocket list -> unit -> observation
(** One typed choice for the complete batch, including the source material of
    named previous merge targets. [observe] must not yield; it records the start
    before the request and the receipt before returning. An unsent question
    can take a fresh grant once for the same recipients after a settings
    change. Withdrawal by the owner is final and prevents publication.
    Cancellation propagates. *)
