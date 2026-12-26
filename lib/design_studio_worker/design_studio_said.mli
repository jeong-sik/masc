(** What people were asked about a design and what they said, in words for a
    Keeper. *)

module Rounds = Design_studio_rounds

val as_they_lie : Rounds.t -> string
(** The drafts of a round, with what the person sees in place of their numbers. *)

val rounds : Rounds.t list -> string
(** All of them in this order, each with what came of it. *)

val choices : Rounds.t list -> string
(** The drafts that people took in them: who, when, why, what they were asked and
    what they said. *)

val reached_nobody : string -> string
(** Of a round, for this reason. *)
