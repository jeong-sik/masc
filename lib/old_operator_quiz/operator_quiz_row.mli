(** One row the quiz publishes, and the two things every row is built from:
    its stable id and the local day of an instant. *)

type lane = Sessions | Questions | Topics | Items | Measures | Scorecard | Review

val lane_id : lane -> string
(** ["quiz/sessions"], ["quiz/questions"], ["quiz/topics"], ["quiz/items"],
    ["quiz/measures"], ["quiz/scorecard"] or ["quiz/review"]. *)

type kind = Value | Event

type evidence =
  | Retained of string  (** the sha256 of a Lane store blob a quote was checked against *)
  | Artifact of string  (** an artifact id of the same output *)

type t = private {
  id : string;  (** {!stable_id} of the lane and subject *)
  lane : lane;
  kind : kind;
  title : string;
  observed_at : float;
  subject_id : string;
  fields : (string * Yojson.Safe.t) list;
      (** in the 0.6.x Python worker's key order, which a reader of the row
          does not depend on *)
  evidence : evidence list;
}

val make :
  ?kind:kind -> ?evidence:evidence list -> lane -> string -> string -> float -> (string * Yojson.Safe.t) list -> t
(** [make lane subject title observed_at fields], of kind [Value] and no
    evidence unless given. The only way to build a row, so its [id] is
    always {!stable_id} of its lane and subject. *)

val stable_id : lane -> string -> string
(** The SHA-256 of [json.dumps([lane_id, subject], separators=(",", ":"))]
    with Python's default ASCII escapes, in lowercase hex. *)

val to_json : t -> Yojson.Safe.t
(** The row as the host reads it, with [clock] and [actor] [null] and no
    related ids. A retained evidence is [{"uri": "lane-evidence:<sha256>",
    "sha256"}], an artifact one [{"artifact_id"}]. *)

val retained : Addon_records.Source.t list -> evidence list
(** Each distinct blob the sources' quotes were checked against, in order. *)

val fraction : int -> int -> Yojson.Safe.t
(** [{"n", "d"}]. *)

val local_day : float -> Iana_zone.t -> (int, [> Addon_records.Errors.log_error ]) result
(** The local date of an instant in the zone, as days since 1970-01-01:
    Python's [datetime.fromtimestamp(at, zone).date()]. Like Python, the
    instant is rounded to whole microseconds, half to even, so one less than
    half a microsecond before midnight is on the next day. An instant whose
    UTC or local date is outside the years 1 to 9999 is refused, where
    Python raised. *)

val iso_date : int -> string
(** The date of a day count as [YYYY-MM-DD]. *)

val days_before : int -> int -> (int, [> Addon_records.Errors.log_error ]) result
(** [days_before day count], the day [count] days earlier. A day before
    0001-01-01 is refused, where Python's [date - timedelta] raised
    OverflowError. *)
