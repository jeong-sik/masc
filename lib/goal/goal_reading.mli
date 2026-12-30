(** One report for one success criterion. A time window is half-open and
    uses absolute instants. Missing data cannot be interpreted as zero.
    Text remains an unstructured report and is never parsed as a number. *)
type t

val text : string -> (t, string) result
val content : t -> Yojson.Safe.t
(** The current reading only, for change detection. *)

val fields : t -> (string * Yojson.Safe.t) list
(** Persist the reading and, when present, the immediately preceding
    window and its evidence. This context never nests. *)

val with_previous : previous:(string * string * t) option -> t -> t
(** Attach the last distinct window of this criterion at commit time.
    A correction to the same window keeps its original comparison. *)

val evidence_reference : string -> (string, string) result
(** Trim and validate the reference used by the measurement writer, snapshot and ledger. *)

val of_fields : Yojson.Safe.t -> (t, string) result
(** Exactly one of [observed_value] (text) or [window] (quantity or
    unavailable reason). The caller validates the enclosing object. *)

val restore : recorded_at:string -> Yojson.Safe.t -> (t, string) result
(** Decode stored fields against the original recording time. Applies to
    both the reported period and its retained baseline. *)

val check_measure : Goal_measure.t -> t -> (unit, string) result
(** Check a restored report against the criterion of the selected Goal. *)

val check : recorded_at:string -> Goal_measure.t -> t -> (unit, string) result
(** A window must name the exact unit of a quantity Goal and have ended
    by the instant at which the server recorded it. *)

val display : t -> string
(** For existing text views. No machine decision reads this rendering. *)

type comparison =
  | Unstructured
  | First_window
  | Different_source
  | Different_scope
  | Different_duration
  | Not_adjacent
  | Missing_value
  | Comparable of { previous : float; current : float }

val comparison : t -> comparison
(** Only successive, equally long windows of the same series can be
    compared. The caller selects the previous row under the same Goal and
    criterion revision. No earlier row is substituted for a missing value. *)
