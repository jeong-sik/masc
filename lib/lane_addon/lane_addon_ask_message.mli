(** What a Keeper reads when a person answered a question that an installation
    asked for it ({!Lane_addon_asks.asked_for}).

    The person sends it as their own chat message, and it repeats what the
    package wrote: its title, the questions and the names of the choices. A
    package could write those so that they read as the person's words, so they
    are quoted: every line of a question starts with [>], and a title or a
    choice is one JSON string on one line. *)

val text : Lane_addon_asks.ask -> Keeper_ask.answer list -> string
(** The package's title, then each question with what the person chose (label
    and choice id), what they wrote, or that they passed over it. *)
