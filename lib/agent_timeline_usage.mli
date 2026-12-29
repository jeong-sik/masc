(** Usage evidence for the completed turns in one returned timeline page.
    Counts apply independently to each field. No readings and partial readings
    have a null total. A reported zero contributes a reading. Token
    anomalies do not invalidate a separately reported price. *)
type turn

val read : Yojson.Safe.t -> turn
val fields : turn -> (string * Yojson.Safe.t) list

type t

val empty : t
val add : t -> turn -> t
val summary : t -> (string * Yojson.Safe.t) list
(** [usage_coverage] exposes per-field counts and observed subtotals even if
    another turn did not report a field. An overflow invalidates the sum, while
    the counts still cover all returned turns. *)
