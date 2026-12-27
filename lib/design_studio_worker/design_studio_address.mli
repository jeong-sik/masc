(** How a call points at a design ([slow-bread]), a draft of it
    ([slow-bread/4]), a release ([slow-bread@1.0.0]), a page of a draft
    ([slow-bread/4:menu]) and an element ([slow-bread/4#e12], or
    [slow-bread/4:menu#e12] for one on that page). A release names the draft
    that it was made of. *)

type which =
  | Number of int
  | Version of Design_records_laws.version

(** An element that somebody wrote, by its mark. *)
type element =
  | On_the_page of string
      (** [e12], or [menu:e12] on the page [menu], or [e12/e3] for the third
          element of the part that [e12] asks for. *)
  | In_a_part of string * string
      (** [bread-day/e3] is the third element in the text of that part, wherever the page asks for it. *)

type t =
  | Design of string
  | Draft of string * which
  | Page of string * which * string  (** By its name, whether or not there is such a page. *)
  | Element of string * which * element

val of_text : string -> (t, string) result

val design_of_text : string -> (string, string) result
val version_of_text : string -> Design_records_laws.version option

val on_the_page : element -> (string, string) result
(** What a picture can show. One in the text of a part has no place of its own. *)

val mark_of_text : string -> (string, string) result
(** Of an element that is {!on_the_page}. *)

(** What a picture shows alone. *)
type place =
  | Marked of string  (** The mark of an element that is {!on_the_page}. *)
  | Found of string  (** A selector, for the first element that it finds. *)

val place_of_text : string -> (place, string) result
val place_text : place -> string

val marks : (string * string) Argument_shape.t
(** An element that is in two drafts: its mark in the first and in the second. *)

val draft : string -> int -> string
val version : Design_records_laws.version -> string
val release : string -> Design_records_laws.version -> string

val page : string -> string -> string
(** With the address of its draft, or of a release, and its name. *)

val mark : element -> string
(** As somebody writes it. *)

val element : string -> string -> string
(** With the address of its draft, or of a release, and its mark. *)

val page_of_mark : string -> string option
(** [menu] of [menu:e12]. What stands outside of the pages is on every one of
    them, and its mark names none. *)

val is_part : string -> bool
(** [bread-day] can be the name of a part: small letters and digits with a
    hyphen in between. *)

val one_line : string -> string
(** With a blank for each line break and tab. *)

val quoted : string -> string
(** What somebody wrote, for a sentence about it: on one line, and cut when it
    is long. *)
