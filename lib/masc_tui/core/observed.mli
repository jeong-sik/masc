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
  since_ns : Clock.Mono.t;  (** When the request was sent. *)
  deadline_ns : Clock.Mono.t;
      (** When the executor gives up on it: [since_ns] plus its timeout. *)
}
(** A request whose answer will fill a slot. Build one with
    [Cmd.read_of_get] or [Cmd.read_of_post], which know each request's
    timeout. *)

val read : epoch:Epoch.t -> since_ns:Clock.Mono.t -> deadline_ns:Clock.Mono.t -> read

type failure = { reason : string; retryable : bool; at : Clock.Mono.t }
(** Why a read failed, whether the same read may succeed later, and when it
    failed. *)

type reading =
  | Idle  (** No read for this slot is out, and the last one did not fail. *)
  | Reading of read  (** The slot keeps its answer while [read] is out. *)
  | Read_failed of failure  (** The slot keeps its answer; the last read failed. *)
(** What the slot's reads are doing, apart from whether its answer still
    stands ([freshness]). Nothing sets [Reading] or [Read_failed] yet. *)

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

val loading : read -> 'a t
val absent : 'a t
val unreported : 'a t
val failed : reason:string -> retryable:bool -> at:Clock.Mono.t -> 'a t

type 'a answer
(** What a read brought back for one slot. It reaches the slot only through
    [settle]. *)

val answer : observed_at:Clock.Mono.t -> 'a -> 'a answer

val settle : 'a answer -> 'a t -> 'a t
(** Put [answer] into the slot it answers, given as the second argument. A
    keyed slot passes the entry its key holds, or [unreported] when the key
    has none. The slot then holds the answer, fresh, whatever it held
    before. *)

val known : observed_at:Clock.Mono.t -> 'a -> 'a t
(** A value that is no slot's answer: a field a decoder read out of a
    response, a field one reply fills in inside another slot's data, a number
    a store or screen worked out from other values, a placeholder a widget
    draws, or a test's seed. *)

val fetch_failed :
  reason:string -> retryable:bool -> at:Clock.Mono.t -> 'a t -> 'a t
(** Record a failed fetch on a slot. A slot holding a [Value] keeps the data and
    turns stale; any other slot becomes [Failed], so a panel that never loaded
    shows the failure instead of looking like the server has not reported. *)

val map : ('a -> 'b) -> 'a t -> 'b t
val bind : 'a t -> ('a -> 'b t) -> 'b t

val to_option : 'a t -> 'a option
(** [Some data] only for [Value _]; [None] for [Loading], [Absent],
    [Unreported], and [Failed]. *)

val is_loading : 'a t -> bool
val is_value : 'a t -> bool
val is_stale : 'a t -> bool
val is_failed : 'a t -> bool
val mark_stale : 'a t -> 'a t
(** The question behind the slot changed: new parameters, a reconnect, a
    dataset event. A [Value] keeps its data and is marked stale. A [Failed]
    keeps its reason and becomes retryable, because the next request is no
    longer the one that failed. Other states are unchanged. *)

val observed_at : 'a t -> Clock.Mono.t option
(** [Some observed_at] for [Value _]; [None] for all other states. *)

val equal : ('a -> 'a -> bool) -> 'a t -> 'a t -> bool
