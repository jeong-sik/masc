(** Mutable collection of finite, nonnegative measurements. Use one
    writer per collection. Concurrent readers can use separate workspaces
    after the writer finishes. *)
type t
val create : ?capacity:int -> unit -> t
(** [capacity] hints at a known population size. Storage is allocated
    only after observing a third distinct value and can grow later. *)

val length : t -> int

val valid : float -> bool
(** Zero is measured. Negative and nonfinite inputs are unavailable. *)

type measurement = private float
(** A finite, nonnegative reading validated once at ingestion. *)

type error = Negative | Not_finite

val classify : float -> (measurement, error) result
(** Preserve the reason for rejecting an observation at diagnostic boundaries. *)

val zero : measurement

val of_float : float -> measurement option
(** [None] means that the value is negative or nonfinite. *)

val add_measured : t -> measurement -> unit
(** Reuse the same validated observation across several aggregations. *)

val add : t -> float -> unit
(** Record a valid measurement. Other inputs leave the population unchanged. *)

type summary = { median : float; tail : float; maximum : float }

val reader : population:t -> t -> summary option
(** Return a reader with its own reusable scratch space. [population] is
    a sizing hint. The rounded p50 and p95 use {!Tool_rank_laws.rank}.
    An empty collection gives [None]. Reads preserve the input collection.
    A reader can be reused sequentially across collections. *)

type rule = Tool_rank_laws.rule =
  | Rounded
  | Nearest_rank
  | Linear
  | Strict_coverage
(** [Rounded] selects the nearest sample to p times the last index, with
    ties going up. [Nearest_rank] selects the first sample covering p of the
    population. [Strict_coverage] selects the first observation strictly
    above that fraction, taking the upper median on even populations.
    [Linear] interpolates between adjacent observations,
    rounding the exact mean to the nearest float with ties to even. *)

val percentile_in_place : rule -> Tool_rank_laws.percentile -> t -> float option
(** Select one position, rearranging the collection's internal storage.
    Requires exclusive access. Empty populations give [None]. *)

val summary_in_place : rule -> tail:Tool_rank_laws.percentile -> t -> summary option
(** Select the median, tail and maximum under the same ownership rules.
    Both operations preserve all observations and accept subsequent writes. *)

type nearest_ranks = { p50 : float; p95 : float; p99 : float; max_value : float }

val nearest_ranks_in_place : t -> nearest_ranks option
(** Empirical distribution cutoffs and maximum over one population.
    Requires exclusive access as for {!summary_in_place}. *)

(** A bounded sample of a growing population with one writer. *)
module Reservoir : sig
  type t

  val create : ?draw:(int -> int) -> capacity:int -> unit -> t
  (** [capacity] is a positive sample limit, not an initial allocation.
      Once full, each additional valid observation draws once with the
      new population size as the exclusive upper bound. The default uses a
      private state split on the first overflow. Callers replaying a measurement
      can supply a uniform [draw] with a recorded seed. *)

  val add : t -> float -> unit
  (** Ignore invalid values. An out-of-range draw raises [Invalid_argument]
      before changing the sample. *)

  val seen : t -> int
  (** Number of valid observations, including those outside the sample. *)

  val retained : t -> int

  val summary_in_place : rule -> tail:Tool_rank_laws.percentile -> t -> summary option
  (** Percentiles of the sample and the exact maximum of all observations.
      Selection may rearrange slots. Replaying later replacements requires
      the same sequence of reads as well as draws. *)
end
