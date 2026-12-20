(** Finite, nonnegative durations in an in-progress tool series. *)

type t
val create : unit -> t
val length : t -> int
val add : t -> float -> unit
(** The series validates the sample before any accumulator changes. *)

type summary = { median : float; tail : float; maximum : float }

val reader : population:t -> t -> summary option
(** Create one reader for a finalization. Its private scratch space can
    serve every subset of [population] in sequence. It never partitions
    the live samples. Empty subsets have no latency. *)
