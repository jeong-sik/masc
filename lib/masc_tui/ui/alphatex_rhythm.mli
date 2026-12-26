(** How long a beat lasts. *)

type length =
  | Whole
  | Half
  | Quarter
  | Eighth
  | Sixteenth

val length_of_digits : string -> length option
(** The number a duration is written with: [1], [2], [4], [8] or [16]. *)

(** How a beat reads. Three notes of a [Triplet] take the time of two, and a
    [Grace] note takes no time. *)
type duration =
  | Plain of length
  | Dotted of length
  | Double_dotted of length
  | Triplet of length
  | Grace

val ticks : duration -> int
(** A whole note is 384 ticks, so every duration above is a whole number of
    them. *)

(** What the words of an effect group [{…}] ask for. *)
type markup =
  | Technique  (** nothing that changes a beat's length *)
  | Rhythm of (length -> duration)
  | Unsupported  (** a change of length this does not read *)

val markup : string -> markup
