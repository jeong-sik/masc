(** What one selected turn can prove about context and cache usage. *)
open Masc_tui_core

val scope_label : Runtime_usage_scope.t -> Say.t
(** The unit of a reported count, independent of the history available. *)

val window_counts :
  provider_window:int option ->
  configured_window:int option ->
  Turn_record.usage ->
  (int * int) option
(** Occupancy and window for a single observation. An estimate must be
    labeled as such. A reported window takes priority over configuration. *)

type gauge = {
  used : float Observed.t;
  limit : float Observed.t;
  hint : Say.t option;
  estimated : bool;
}

val gauge : Turn_record.t -> gauge

val request_input : Turn_record.usage -> int option
(** A dispatched request's measured input, suitable for a request trend. *)

val cache_hit_ratio : Turn_record.usage -> float option
(** A fraction of inclusive input. The caller labels a turn total separately.
    A request requires measured input. The client turn total carries its
    own denominator even when there is no request provenance. Reads are
    usable independently of writes. *)

val plain_rate_counts : Turn_record.usage -> (int * int) option
(** Input and output for a measured request with zero reported reads and
    writes. Otherwise the two basic rates alone cannot establish cost. *)

type input_bytes = { prompt : int; tools : int; messages : int }

val input_bytes : Turn_record.t -> input_bytes
(** What the request of a turn was made of. A turn that did not record its
    parts has only the bytes of its prompt blocks. *)

val input_bytes_total : input_bytes -> int
val input_bytes_segments : input_bytes -> (Say.t * float * Theme.status_token) list

type coverage = { reads : int; other : int; unknown : int }

val coverage : total:int -> paired_input:int option -> paired_read:int option -> coverage option
(** Partition aggregate input using only observations that reported reads.
    [other] can include writes. The unpaired remainder stays unknown. *)
