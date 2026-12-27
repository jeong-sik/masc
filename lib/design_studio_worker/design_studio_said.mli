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
(** All of a design, the newest first. Of that one it says more: what else came
    with the draft that was chosen, or in what the drafts differed that nobody
    wanted. When nobody said what was wrong with them, this says so and what to
    do about it. *)

val choices : Rounds.t list -> string
(** The drafts that people took in them: when, for what, why, what they were
    asked and what they said. *)

val reached_nobody : string -> string
(** Of a round, for this reason. *)

val pins : Pins.t list -> string
(** One a line, with what lies there and the words that a person left. *)

val where_words_lie : string
(** What the two numbers of a place are. *)

val left_there : string -> Pins.t list -> call:(int -> string) -> Reply.part list
(** The same as a part of an answer, under the name of the pictures. *)
