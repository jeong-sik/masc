(** The Keeper's meter: one line of its own readings for the current Keeper
    turn, carried as {!Prompt_block_id.Meter}
    (docs/rfc/RFC-keeper-sees-a-meter-each-step.md).

    {v
meter: round 7 · last request 41,200 input tokens (cache 88%) · this turn 212,400 in / 6,100 out · $0.84 · 3m 12s
    v}

    The line describes. It names no threshold and asks nothing of the Keeper.

    It counts Agent Core responses only. Each is one provider request, so
    their sum is this turn's spend. An official client reports usage on its
    own stream in that client's scope, and its readings are not added here. *)

type t
(** What this turn's Agent Core responses reported, and when the turn began. *)

val start : started:Mtime.t -> t
(** A turn that has sent no request yet. *)

val observe : t -> model:string -> Keeper_usage_resolution.sample option -> t
(** Add one response. [None] is a response that reported no usage: its
    tokens and cost stay unknown and are never counted as zero. Negative
    input or output also leaves that response uncounted. An invalid cache
    partition leaves the otherwise valid input and output intact. [model]
    only names a pricing gap. *)

val round : t -> int
(** The provider request about to be sent, counted from 1 over this Keeper
    turn. A turn that failed over to another lane keeps counting. *)

type cache_share = private Unknown | Empty_input | Percent of float

val last_request_cache : t -> cache_share
(** Only counts from the last response. Missing reads and conflicting
    partitions give [Unknown]. [Empty_input] has no denominator. A missing
    write does not disqualify an observed read. Only equal nonzero counts
    can give [Percent 100.]. *)

val render : t -> now:Mtime.t -> string
(** The line for the request about to be sent.

    - [last request] is left out before the turn's first response. A last
      response that reported no usage reads [last request usage unknown]; one
      with no usable cache partition reads [cache unknown]. Nonzero shares
      below 0.01% or incomplete shares above 99.99% use strict bounds.
    - [this turn] sums the responses that reported usage. When some did not,
      the line says how many; when none did, the totals read [unknown].
    - The cost reads [cost unknown] when any response reported no usage or no
      cost. It is never filled with zero.
    - The elapsed time runs from [started] on the monotonic clock. *)
