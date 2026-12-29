(** What people were asked about a design and what they said, in words for a
    Keeper. An account would tell it nothing, so none is in them. *)

module Pins = Design_studio_pins
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds

val as_they_lie : Rounds.t -> string
(** The drafts of a round, with what the person sees in place of their numbers. *)

val round : Rounds.t -> string
(** One of them, with what came of it. *)

val rounds : Rounds.t list -> string
(** All of a design, the newest first. When nobody said what was wrong with the
    drafts of that one, this says so and what to do about it. *)

val choices : Rounds.t list -> string
(** The drafts that people took in them: when, for what, why, what they were
    asked and what they said. *)

val reached_nobody : string -> string
(** Of a round, for this reason. *)

val pins : Pins.t list -> string
(** One a line, with what lies there, the words, and the Keeper that left them
    when no person did. *)

val left_at : string -> string
(** The title of such a list, for these pictures. It says whose the words are
    that name no Keeper, and what the two numbers of a place are. *)

val left_there : string -> Pins.t list -> call:(int -> string) -> Reply.part list
(** The same as a part of an answer, under the name of the pictures. *)
