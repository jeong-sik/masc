(** What a chart shows. {!Chart} decides how to draw it. *)

open Masc_tui_core

module Time_window : sig
  type t =
    | Last_1h
    | Last_24h
    | Last_7d
    | Last_14d
    | Last_30d
    | Next_7d
    | Rev_span of { from_rev : int; to_rev : int }

  val label : t -> string

  val ticks : ?now:string -> t -> string * string * string
  (** What stands under the start, the middle and the end. [now] names the end
      of a window that ends now, for a record that stops earlier. *)
end

module Gradient : sig
  type t = Theme.gradient_kind =
    | Thermal
    | Cool_flow
    | Warm_flow
    | Efficiency
    | Ai_flow
end

(** The value at the top of the plot. The bottom is always 0. *)
module Scale : sig
  type t =
    | Rounded  (** The highest value, up to 1, 2 or 5 times a power of ten. *)
    | Highest  (** The highest value itself. *)
    | Up_to of float

  (** Two plots that share a zero line. *)
  type pair =
    | Shared  (** [Rounded] over the highest value of the two. *)
    | Each of { upper : t; lower : t }

  val ceiling : t -> highest:float -> float
  (** Always above 0: a plot of zeros goes up to 1. *)

  val ceilings : pair -> upper:float -> lower:float -> float * float
  (** From the highest value of each. *)
end

module Series : sig
  type sample =
    | Unread
    | Absent
    | Zero
    | Value of float

  type t = {
    label : Say.t;
    unit : Format_val.unit_kind;
    gradient : Gradient.t;
    samples : sample array;  (** Oldest to newest. *)
    current : float Observed.t;
    peak : float Observed.t;
    avg : float Observed.t;
    delta_pct : float option;
  }

  val sample : float -> sample
  (** Zero is measured. Invalid, negative and non-finite inputs are absent. *)

  val stats :
    observed_at:Clock.Mono.t ->
    sample array ->
    float Observed.t * float Observed.t * float Observed.t
  (** Current, peak and average of the samples, before display resampling.
      Only the last slot can be current. Missing slots do not contribute
      to the peak or the denominator. *)

  val measured :
    observed_at:Clock.Mono.t ->
    label:Say.t ->
    unit:Format_val.unit_kind ->
    gradient:Gradient.t ->
    sample array ->
    t
  (** The samples with their own {!stats} and no change to report. *)

  val highest : sample array -> float
  (** 0 when nothing above it was measured. *)

  val all_unread : sample array -> bool
  (** Every sample is still to be read. False for no samples. *)

  val has_data : sample array -> bool

  val dot_level : dots:int -> ceiling:float -> sample -> int
  (** How many of [dots] a sample fills: none for [Unread] and [Absent], 1 for
      [Zero], and 2 or more for a value above it. *)

  val resample : len:int -> sample array -> sample array
  (** [len] samples over the same time. Several samples in one slot give the
      highest; a slot between two samples lies on the line between them. *)
end

module Spec : sig
  type kind =
    | Time_series of { series : Series.t; scale : Scale.t; window : Time_window.t }
    | Dual_inverted of {
        upper : Series.t;
        lower : Series.t;
        scale : Scale.pair;
        window : Time_window.t;
      }
    | Ratio_gauge of {
        used : float Observed.t;
        limit : float Observed.t;
        unit : Format_val.unit_kind;
        gradient : Gradient.t;
        reset_hint : Say.t option;
      }
    | Stacked_bar of {
        segments : (Say.t * float * Theme.status_token) list;
        total_label : Say.t;
        unit : Format_val.unit_kind;
      }

  type t = { title : Say.t; kind : kind; hotkey_hint : string option }
end
