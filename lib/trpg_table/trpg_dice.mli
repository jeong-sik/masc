(** The dice of a campaign.

    A campaign keeps its seed in the log. Only an export of the log shows it.
    Every die comes from the seed and from what it is rolled for, so a call
    that is sent again rolls the same dice: nobody rolls until they like the
    number. What the dice come to is counted by [proofs/trpg_rules]. *)

val dealt : Trpg_ruleset.t -> seed:int -> string -> (string * int) list
(** The scores of a seat that sits down with none. *)

val next_seed : seed:int -> string -> int
(** The seed of the campaign that opens from this request. It comes from the
    one before it, so whoever answers the request cannot know its rolls. *)

val rolled : Trpg_state.t -> Trpg_state.character -> Trpg_event.choice -> (Trpg_event.roll, string) result
(** The roll of this character for a choice of the scene that is played. *)
