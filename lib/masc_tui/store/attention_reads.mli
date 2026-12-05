(** Whether the reads an attention queue is built from were all answered, so
    that what the queue lists can be taken as all there is.

    A queue with three rows says "3" whether or not the read for a fourth
    kind of row failed. A screen asks this module before it prints the
    count. *)

open Masc_tui_core

type source =
  | Settled
      (** Read, and the answer stands. An absent item is an answer. A value
          read again before anything said it had aged is here too. *)
  | Rereading
      (** A value marked out of date, and a read that can still answer is
          out for it ([Observed.read_is_current]). A change behind a queue
          passes through here until that read answers; one that does not
          answer fails at its deadline and leaves [Reread_failed].

          The slot does not keep why the value aged once the next read is
          out, so two cases this module cannot tell from a change notice are
          here as well: a retry after a failed read, until the retry
          answers, and a read after the server had no answer ready. *)
  | Stale
      (** A value marked out of date with no read that can still answer:
          none was sent, or the one sent belongs to an earlier epoch, whose
          reply is dropped, or is past its deadline. When a second notice
          came while a read was out, the value is here from that read's
          answer until the read sent for the second notice answers: the
          slot holds one read. *)
  | Unreported
      (** Not read: no read was sent, or the first read can no longer
          answer. *)
  | Loading
      (** A read that can still answer is out and the slot holds no value:
          the first read, or the next one after a failure or an absent
          answer. *)
  | Reread_failed
      (** A value whose latest read failed, with no read out since. The slot
          keeps the value from the read before it. *)
  | Failed  (** The read failed and the slot holds no value. *)

val source : epoch:Epoch.t -> now:Clock.Mono.t -> 'a Observed.t -> source
(** [epoch] and [now] are the model's: they decide whether the read a slot
    waits on can still answer. A read that cannot is counted as not out, as
    RFC tui-slot-knows-the-read-it-waits-for (3.6) draws it. *)

type t =
  | Whole  (** Every source is settled. *)
  | Some_rereading
  | Some_stale
  | Some_unreported
  | Some_loading
  | Some_reread_failed
  | Some_failed

val worse : t -> t -> t
(** The worse of two states. Later in the list above is worse: a read that
    failed outranks one that has not answered, with or without a value from
    before; among those, a first read still out outranks one not sent, which
    outranks a value that has aged. *)

val of_sources : source list -> t
(** The state of the sources taken together: the worst that any source is in,
    and [Whole] when every one is settled. No sources is [Whole]. *)

type weight =
  | Quiet  (** Nothing to say beside the count. *)
  | Noted
      (** The rows may be behind, or short of a kind, and no read is known
          to have failed. *)
  | Alarming  (** A read failed: the rows are old, or short of a kind. *)

val weight : t -> weight
(** How much a screen makes of the state. It does not fall as the state gets
    worse ([worse]). *)
