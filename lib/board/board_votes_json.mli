(** JSON row decoders and persisted row loaders for {!Board_votes}. *)

include module type of struct
  include Board_core
end

val visibility_of_string : string -> visibility option
val post_of_yojson : Yojson.Safe.t -> post option
(** Accepts only the exact current {!post_to_yojson} wire shape. *)

val comment_of_yojson : Yojson.Safe.t -> comment option
(** Accepts only the exact current {!comment_to_yojson} wire shape. *)

val log_loaded :
  noun:string ->
  loaded:int ->
  path:string ->
  elapsed:float ->
  (unit, string * exn) result ->
  unit
(** One owner for every "loaded N <noun>" line. The [Error] arm logs a
    warn naming the partial load: accepted rows stay in the store while
    the outcome is [Error]. *)

val replace_loaded_posts : store -> post list -> unit
(** Replace the posts model and its origin/hot indexes with a complete read,
    and mark the file when it still holds rows that later ones replaced.
    Caller holds persistence and the state lock. *)

val load_persisted_posts : store -> (int, string * exn) result
(** Explicit startup/quiescent reload under persist then state locks. Success
    requires a physically valid initialization guard and a complete Present
    posts source; an initialized empty file returns [Ok 0]. Missing never grants
    posts authority. Repeated refusals retain the accepted guard history, and
    ordinary reload cannot settle an unknown write.

    Valid rows remain available for display after an ordinary guard refusal or
    malformed row. Complete display replaces memory; partial display merges its
    accepted rows. Display snapshots grant no negative evidence or write authority.
    Valid expired rows remain source rows. Retained reserved causes propagate
    unchanged after the current ordered diagnostic trace has been retained.
    An exception during model projection crosses the state mutex before it is
    recorded, preserving poisoning for an uncertain partial model mutation.
    Known read cleanup is finished after a normally returned state callback.
    Refused while deletion persistence is pending; open a fresh store instead
    of replacing just one part of its applied deletion model. *)

val load_comments_under_persistence :
  store -> derive:(unit -> unit) -> (int, string * exn) result
(** {!load_persisted_comments} for a caller that holds persistence. [derive]
    runs under the state lock right after a complete read replaced the
    comments, so the counts other tables hold of them change in the same
    interval. An exception from [derive] crosses the state mutex and poisons
    it, as an exception during model projection does. [derive] is not run for
    a read that is not complete. *)

val load_persisted_comments : store -> (int, string * exn) result
(** Explicit source read and model publication under persist then state.
    First observed Missing comments are legitimate empty input. Missing after
    this store observed Present is refused. Complete reads replace comments
    and their index; partial rows and complete prefixes before torn tails
    remain display-only. Plain reload cannot settle unknown writes, acknowledge
    recovery receipts or finish model publication. The pending-deletion model
    restriction is the same as {!load_persisted_posts}. *)
