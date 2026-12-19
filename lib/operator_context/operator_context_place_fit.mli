(** Where a reported position stands against the operator's places.

    The position is used once and dropped. What is kept is a fit for each
    place, and a digest of the place it was judged against, so a place that
    moved later is not answered with an old fit. Distances are not kept:
    distances to several places give the position back. *)

type position = private
  { latitude : float
  ; longitude : float
  ; accuracy_m : float  (** The radius of the browser's accuracy circle. *)
  }

type position_error =
  | Latitude_out_of_range
  | Longitude_out_of_range
  | Accuracy_out_of_range  (** Not finite, or below 0. *)

val position :
  latitude:float -> longitude:float -> accuracy_m:float -> (position, position_error) result

(** The accuracy circle against the place's circle, by geometry alone, with
    [d] the distance between the centres and [r] the place's radius. *)
type fit =
  | Inside  (** [d + accuracy <= r] *)
  | Overlapping  (** [d - accuracy <= r < d + accuracy] *)
  | Outside  (** [r < d - accuracy] *)

type digest

val digest : Operator_context_places.place -> digest
(** A SHA-256 of the place's centre and radius. It stays on the server. *)

val digest_to_hex : digest -> string
val digest_of_hex : string -> digest option
(** [None] unless 64 lowercase hex characters. *)

type judged_place = private
  { name : string
  ; place_digest : digest
  }

type judgement = private
  { fits : (judged_place * fit) list  (** Every place there was, in file order. *)
  ; accuracy_m : float
  }
(** Made only by {!judge} or {!stored_judgement}, so a name is a place's
    name and the accuracy is finite and not negative. *)

val judge : Operator_context_places.place list -> position -> judgement

val stored_judgement : fits:(string * digest * fit) list -> accuracy_m:float -> judgement option
(** A judgement read back from where it was kept. [None] when a name could
    not be a place's name (blank, not trimmed, not UTF-8) or the accuracy is
    negative or not finite. *)

val distance_m : position -> Operator_context_places.place -> float
(** The great-circle distance from the position to the place's centre, by
    haversine on the mean Earth radius. *)

val same_fits : judgement -> judgement -> bool
(** Whether two judgements fit the same places the same way. Accuracy alone
    does not change the place signal's value. *)

type read =
  | Judged of fit
  | Not_judged_changed  (** The place has the same name and a new centre or radius. *)
  | Not_judged_new  (** The place was not there when the position was judged. *)

val read : judgement -> Operator_context_places.place list -> (string * read) list
(** Each place there is now, in file order, against a kept judgement. A
    place judged before and gone now is left out. *)
