(** Compare sampled RGB frames exactly. Only the stop policy uses the
    coarse text view, which can hide a pixel change. *)

type config = {
  sample_interval_frames : int;
  stable_samples : int;
  cell_threshold : int;
}

val max_cells : int
(** Number of cells in a coarse view, excluding line separators. *)

type sample

val sample : width:int -> height:int -> rgb:string -> (sample, string) result
(** A complete RGB frame and the coarse view derived from the same pixels. *)

val view : sample -> string

type report = {
  policy : config;
  frames_run : int;
  samples : int;  (** post-start samples, including a final partial interval *)
  changed : bool;  (** final dimensions or RGB bytes differ from the start *)
  saw_change : bool;  (** at least one sample differed, even if it reverted *)
  differing_cells : int option;  (** start to end, absent across a resize *)
  stable_run : int;  (** consecutive full intervals within the tolerance *)
  stable : bool;  (** the stop criterion was met, possibly exactly at the cap *)
}

type fold

val initial : config -> sample -> fold
val feed : fold -> frames:int -> sample -> fold
(** Feed the next sample after advancing [frames]. A short last interval
    records actual differences but cannot establish another stable interval. *)

val report : fold -> report
