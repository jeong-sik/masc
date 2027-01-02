(** What the Korean weather service measured in its cities within the hour.

    Its page is a table for people, so nothing in it is taken as words for a
    presenter: a place counts by its number and name, and the sky only when it
    is one of the known conditions. A forecast is never read. *)

type reading = {
  point : Radio_reports_points.t;
  tenths : int;  (** Of a degree Celsius. *)
  humidity : int option;  (** In percent. *)
  sky : string option;
}

type t = private {
  observed : int;  (** The whole second at which it was measured. *)
  readings : reading list;  (** In the order of the page, each place once. *)
  cities : reading list;  (** One for each area of the country. *)
}

type coverage = private {
  source : string;
  lasts : int;
  areas : int list list;
  most_kib : int;
  limits : Markup_document.html_limits;
}

val coverage : string -> (coverage, string) result
(** Decode the source, lifetime in seconds, page and parser budgets and
    ordered areas. Each area must have a candidate and every
    point must be registered and appear at most once across all areas. *)

val source : string
(** Observation table URL from the bundled weather-bulletin.toml. *)

val lasts : int
(** Lifetime in seconds from the observation, excluding the end instant. *)

val areas : int list list
(** Broadcast order. The first point with a reading in each area represents
    it in the national bulletin. *)

val most_kib : int
(** Maximum UTF-8 city table size in KiB for both downloads and supplied pages. *)

type refusal = Source | Status | Size | Encoding | Clock | Html of Markup_document.html_refusal | Table of string

val observe : string -> now:float -> (t, refusal) result
val reason : refusal -> string
(** Stable codes for the station log. No source text or addresses. *)

val parse : string -> now:float -> (t, string) result
(** Refuses a page without a current table, or without a place of every area. *)

val expires : t -> int
(** From this second on it is not read out any more. *)

val holds : t -> at:int -> bool

(** {1 Words} *)

val national : t -> string

val closing : t -> string
(** What follows {!national} for a listener who has not chosen a place. *)

val local : reading -> string
(** What follows {!national} instead, for one who has. *)

val local_order : t -> reading list
(** The order in which to record the words of {!local}, every place once. The
    recording can stop at any time, so every area comes before any area comes
    again, and the rest starts at another place each hour. *)

val to_json : reading -> Yojson.Safe.t
(** For the page of a listener. *)
