(** What one field of a judge's question means, as a paragraph of the judge's
    text. *)

val explained : told:bool -> string -> (string, string) result
(** The text of the named prompt slot, for a judge whose question holds the field
    ([told]). Empty for one whose question does not: a judge that reads of a field
    and is shown none takes it for missing, and leaves to a person what it would
    have let run. The texts hold the paragraph in the place of a blank line, so
    without it they are the texts of a judge that knows of no such field. *)

val either : told:bool -> string -> untold:string -> (string, string) result
(** The text of the first slot for a judge whose question holds the field ([told]), and
    of [untold] for one whose question does not. For a field that the question before
    this one had to say is missing. *)
