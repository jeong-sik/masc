(** Explicit observation state for server-sourced values.

    Distinguishes loading, present values (fresh or stale), explicitly absent
    items, metrics unreported by the provider/backend, and structured fetch
    failures so missing data is never collapsed to [0] or [""]. *)

type freshness =
  | Fresh  (** The last answer stands. *)
  | Stale
      (** The slot shows an answer that may no longer stand: the question
          changed after it, a later read failed, or the answer came from an
          older question. *)

type read = private {
  epoch : Epoch.t;  (** The epoch the request was sent in. *)
  since_ns : Clock.Mono.t;
      (** When the read began. A paged read keeps the time of its first call. *)
  deadline_ns : Clock.Mono.t;
      (** When the executor gives up on the call that is out now, by the
          store's clock: the time the store recorded that call, plus the
          call's timeout. *)
  invalidated : bool;
      (** A notice that the question changed came while the request was out,
          so its answer may predate the change. Only [invalidate] sets it. *)
}
(** A request whose answer will fill a slot. Build one with
    [Cmd.read_of_get] or [Cmd.read_of_post], which know each request's
    timeout. *)

val read : epoch:Epoch.t -> since_ns:Clock.Mono.t -> deadline_ns:Clock.Mono.t -> read

type server_refusal =
  | Workspace_precondition
  | Server_starting of Server_boot.step option
  | Sandbox_not_running

type failure = {
  reason : string;
  retryable : bool;
  at : Clock.Mono.t;
  server_refusal : (server_refusal * Say.t) option;
}
(** Why a read failed, whether the same read may succeed later, and when it
    failed. [server_refusal] identifies a named read the server declined
    before its handler. *)

val failure : reason:string -> retryable:bool -> at:Clock.Mono.t -> failure
val refused : request:Say.t -> server_refusal -> detail:string -> retryable:bool -> at:Clock.Mono.t -> failure
val refusal_reason : server_refusal -> Say.t
(** What the refusal says on its own, without the request it declined. *)

val refusal_notice : failure -> Say.t option

type reading =
  | Idle
      (** The store recorded no read out for this slot, and the last one did
          not fail. A request the store sends without [reserve], [extend] or
          [supersede] does not show here. *)
  | Reading of read  (** The slot keeps its answer while [read] is out. *)
  | Read_failed of failure  (** The slot keeps its answer; the last read failed. *)
(** What the slot's reads are doing, apart from whether its answer still
    stands ([freshness]). *)

type +'a t = private
  | Loading of read  (** A request whose answer fills this slot is out. *)
  | Value of {
      data : 'a;
      observed_at : Clock.Mono.t;
      freshness : freshness;
      reading : reading;
    }
  | Absent
  | Unreported
  | Failed of failure

val absent : 'a t
val unreported : 'a t
val failed : reason:string -> retryable:bool -> at:Clock.Mono.t -> 'a t

type 'a answer
(** What a read brought back for one slot. It reaches the slot only through
    [settle], which also ends the slot's read. *)

val answer : observed_at:Clock.Mono.t -> 'a -> 'a answer
(** The data the read brought. *)

val answer_absent : 'a answer
(** The server answered that the item does not exist. *)

val answer_failed : failure -> 'a answer
(** The read failed. *)

val answer_not_ready : 'a answer
(** The server is not ready to answer yet. The read is over, and the slot is
    read again. *)

val settle : 'a answer -> 'a t -> 'a t
(** Put [answer] into the slot it answers, given as the second argument. A
    keyed slot passes the entry its key holds, or [unreported] when the key
    has none. The slot then has no read out.
    - Data is fresh, or stale when a notice invalidated the read the slot
      waited on.
    - An absent item is [Absent], or [Unreported] after such a notice, so the
      planner asks again.
    - A failure on a slot holding a [Value] keeps the data, turns it stale
      and keeps the failure as [Read_failed]. Any other slot becomes
      [Failed], so a panel that never loaded shows the failure instead of
      looking like the server has not reported. After such a notice the
      failure is retryable.
    - Not ready keeps a [Value]'s data and turns it stale, leaves a slot that
      was loading [Unreported], and makes a [Failed] retryable. *)

val without_value : 'a t -> 'a t
(** The slot an answer settles when the answer replaces the value. A read the
    value carries stays out with its notice, as [Loading]; a settled value
    counts as no answer. Other slots are unchanged.
    The branches that wrote a failure straight into the slot pass this, so
    their failure still replaces a value. Kept stale as [Read_failed], the
    value would be asked for again on every plan, because [needs_fetch] reads
    only [freshness] until RFC #55665 stage 2. *)

val known : observed_at:Clock.Mono.t -> 'a -> 'a t
(** A value that is no slot's answer: a field a decoder read out of a
    response, a field one reply fills in inside another slot's data, a number
    a store or screen worked out from other values, a placeholder a widget
    draws, or a test's seed. *)

val reserve : read -> 'a t -> 'a t
(** [reserve r t] records that request [r], whose answer fills [t], was sent.
    A slot with a value keeps it and reads in [reading]; a slot without one
    becomes [Loading r]. A read already out stays when [r] goes out in the same
    epoch before that read's deadline, because the executor sends [r] after it
    or merges the two. A request the executor sends on its own, so that it can
    overtake an older one (the chat queue, a post-save operator note read),
    uses [supersede]. *)

val extend : read -> 'a t -> 'a t
(** [extend r t] moves the read out to [r], the call whose page just passed
    the store's guard: the next call of the same read, or a newer read. The
    slot keeps a notice it recorded on the read out, because the store cannot
    tell whether the notice came before the newer read went out. A slot with
    no read out is [supersede r t]. *)

val supersede : read -> 'a t -> 'a t
(** [supersede r t] replaces whatever read is out with [r], a request sent to
    overtake it. The store's guard drops answers sent before [r.since_ns]. *)


val map : ('a -> 'b) -> 'a t -> 'b t
val bind : 'a t -> ('a -> 'b t) -> 'b t

val to_option : 'a t -> 'a option
(** [Some data] only for [Value _]; [None] for [Loading], [Absent],
    [Unreported], and [Failed]. *)

val is_loading : 'a t -> bool
val is_value : 'a t -> bool
val is_stale : 'a t -> bool
val is_failed : 'a t -> bool

val read_failure : 'a t -> failure option
(** The last read can have failed even when the slot still holds an older value. *)

val noticed : 'a t -> bool
(** Whether a notice invalidated the read that is out for this slot, so the
    answer that settles it is already behind a newer question. [settle] reads
    it to mark data stale or a failure retryable; a caller that plans the
    next read from the answer reads it before settling. *)

val invalidate : 'a t -> 'a t
(** The question behind the slot changed: new parameters, a reconnect, a
    dataset event. A [Value] keeps its data and is marked stale. A read that
    is out is marked invalidated, so its answer comes in stale and its
    failure retryable. A [Failed] or [Read_failed] keeps its reason and becomes
    retryable, because the next request is no longer the one that failed.
    [Absent] and [Unreported] are unchanged. *)

val observed_at : 'a t -> Clock.Mono.t option
(** [Some observed_at] for [Value _]; [None] for all other states. *)

val equal : ('a -> 'a -> bool) -> 'a t -> 'a t -> bool

val read_is_current : epoch:Epoch.t -> now:Clock.Mono.t -> read -> bool
(** The read belongs to this epoch and its call has time left. An invalidation
    is a separate fact: the call can still return an answer that is stale. *)
