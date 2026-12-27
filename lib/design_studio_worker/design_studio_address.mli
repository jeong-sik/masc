(** How a call points at a design ([slow-bread]), a draft of it
    ([slow-bread/4]), a release ([slow-bread@1.0.0]) and an element of a draft
    ([slow-bread/4#e12]). A release names the draft that it was made of. *)

type which =
  | Number of int
  | Version of Design_records_laws.version

type t =
  | Design of string
  | Draft of string * which
  | Element of string * which * string
      (** By its mark: [e12], [e12/e3] for the third element of the part that [e12] asks for, and [bread-day/e3] for
          that of the part [bread-day] where it stands by itself, as [bread-day:2:hover/e3] does in its second kind
          and under the pointer. *)

val of_text : string -> (t, string) result

val design_of_text : string -> (string, string) result
val version_of_text : string -> Design_records_laws.version option

val mark_of_text : string -> (string, string) result
(** What has the form of a mark. The engine says whether there is such an element. *)

(** What a picture shows alone. *)
type place =
  | Marked of string  (** What has the form of a mark. *)
  | Found of string  (** A selector, for the first element that it finds. *)

val place_of_text : string -> place
val place_text : place -> string

val marks : (string * string) Argument_shape.t
(** An element that is in two drafts: its mark in the first and in the second. *)

val draft : string -> int -> string
val version : Design_records_laws.version -> string
val release : string -> Design_records_laws.version -> string

val element : string -> string -> string
(** With the address of its draft, or of a release, and its mark. *)

val is_part : string -> bool
(** [bread-day] can be the name of a part: small letters and digits with a
    hyphen in between. *)

val one_line : string -> string
(** With a blank for each line break and tab. *)

val quoted : string -> string
(** What somebody wrote, for a sentence about it: on one line, and cut when it
    is long. *)
