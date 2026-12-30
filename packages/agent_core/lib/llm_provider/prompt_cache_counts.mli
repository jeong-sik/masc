(** Counters from the same observation. Input includes both reads and
    writes. An omitted write stays unknown. *)
type t = private { input : int; read : int; write : int option }

val make : input:int -> read:int option -> write:int option -> t option
(** Reject missing reads, negatives and impossible partitions. A reported
    empty input is valid but cannot supply a denominator. *)

val add : t -> t -> t option
(** [None] on overflow. If either write is absent so is the sum of writes. *)

val ratio : t -> float option
(** The fraction of the measured input read from cache. *)

val percent : t -> float option
(** [None] on an empty input. Only equal counts can give 100 percent. *)
