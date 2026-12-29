(** Words that a person left at a place of a picture. They are kept as they were
    said. What lies at their place is written down beside them when the engine
    has said it, and can be missing. *)

module Store = Design_studio_store

(** In whole CSS pixels of the page, from its left and its top. *)
type place = { draft : int; frame : string; x : int; y : int }

(** What the words are about: the element that the person picked, or else the
    smallest thing there that somebody wrote. *)
type there = {
  mark : string option;  (** [None]: nothing but the ground. *)
  words : string;  (** [h1 "Slow bread"] *)
}

(** Who left the words. A person has no name here. *)
type writer = A_person | A_keeper of string

type t = {
  id : int;
  design : string;
  by : writer;
  place : place;
  picture : string option;  (** The picture the person saw. A position alone identifies no element. *)
  picked : string option;
      (** The mark of the element that stood out when the words were left: the
          smallest thing there, or a group around it that the person picked.
          [None]: nothing did. *)
  say : string;
  at : float;
  there : there option;
}

val longest : int
(** In characters. *)

val put :
  Store.t -> design:string -> by:writer -> picture:string option -> picked:string option -> place -> string ->
  now:float -> (t, string) result
(** The same words of the same writer about the same thing at the same place on
    the same picture are one pin until taken away. *)

val lies_on : Store.t -> t -> there -> (unit, string) result
(** The first one that is written down stays. *)

val take_away : Store.t -> design:string -> int -> now:float -> (bool, string) result
(** Whether there ever was such a pin in the design. *)

val of_design : Store.db -> string -> (t list, string) result
(** Those that nobody took away, the newest first. *)
