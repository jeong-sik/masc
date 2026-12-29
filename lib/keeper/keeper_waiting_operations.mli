(** Chat requests queued behind a Keeper's running turn.

    A running turn holds the only slot. The Keeper sees a live count, without
    the waiting messages or any transfer of authority over them. *)

type waiting =
  | Not_waiting
      (** Nothing is queued, or every queued operation waits for something
          other than this turn: a gate resolution or a retry time. *)
  | Waiting of { queued : int }
      (** At least one queued operation is eligible at this observation.
          The owner still arbitrates between lanes when the slot opens. *)

val waiting_of_projection :
  store_unavailable:bool ->
  queued_count:int ->
  has_claimable_queued:bool ->
  (waiting, string) result
(** The owner's operation projection as a value that cannot disagree with
    itself. A projection whose store is unavailable keeps the counts of the
    last good read, so it is an [Error], not a count. A negative count, or a
    claimable operation with a zero count, is an [Error] that names it. *)

val render : waiting -> string option
(** The block text, or [None] for {!Not_waiting}. *)

(** What one retained attempt has already told the model. A count counts as told only once
    the model has answered the request that carried it, so a request that
    failed before the model saw the block tells it again on the next round. *)
type tracker

val create_tracker : unit -> tracker

val next : tracker -> waiting -> waiting option
(** The state to tell now, or [None] when the model already knows a count at
    least as high. A lower count is recorded, so a later rise is news again.
    The state it returns waits for {!confirm}; asking again before then
    returns it again. *)

val confirm : tracker -> unit
(** The model answered the request that carried the last {!next}. *)

val block :
  tracker ->
  checkpoint_owner:Runtime_execution.checkpoint_owner ->
  request_only_context:bool ->
  read:(unit -> (waiting, string) result) ->
  on_unavailable:(string -> unit) ->
  string option
(** Read on the first Agent Core request and each subsequent one. A
    request-only carrier vanishes with that request, so each request needs
    its own observation. A retained conversation uses {!next}. An unreadable
    queue cannot confirm an earlier, unobserved read. Official clients run
    their own tool loops and never receive a frozen count in their seed. *)
