(** What people were asked about a design and what they said, in words for a
    Keeper. *)

module Pins = Design_studio_pins
module Rounds = Design_studio_rounds

val as_they_lie : Rounds.t -> string
(** The drafts of a round, with what the person sees in place of their numbers. *)

val rounds : Rounds.t list -> string
(** All of them in this order, each with what came of it. *)

val pins : Pins.t list -> string
(** One a line, with what lies there and the words that a person left. *)
