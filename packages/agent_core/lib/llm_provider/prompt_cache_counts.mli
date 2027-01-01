(** Counters from the same observation. Input includes both reads and
    writes. An omitted write stays unknown. *)
type t = private { input : int; read : int; write : int option }

val consistent : input:int option -> read:int option -> write:int option -> bool
(** Check every supplied counter against the other known counters. A
    missing read, write or input is not evidence for a zero or a hit. *)

val make : input:int -> read:int option -> write:int option -> t option
(** Reject missing reads, negatives and impossible partitions. A reported
    empty input is valid but cannot supply a denominator. *)

val add : t -> t -> t option
(** [None] on overflow. If either write is absent so is the sum of writes. *)

val ratio : t -> float option
(** The fraction of the measured input read from cache. *)

val percent : t -> float option
(** [None] on an empty input. Only equal counts can give 100 percent. *)
