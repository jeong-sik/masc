(** Which metadata the Dashboard tools read answers from. *)

type t = Reuse | Current
(** [Reuse] permits the existing stale-while-revalidate caches. [Current]
    observes authoritative metadata for a source-triggered computation, so a
    healthy worker cannot settle on a previous generation's cached answer. *)
