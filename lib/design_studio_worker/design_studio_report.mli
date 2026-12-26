(** What is told of a drawing. What is wrong comes first, and each line says
    where. *)

module Judge = Design_studio_judge
module Protocol = Design_studio_protocol

type detail =
  | Short  (** Of a long list, the rest is told as a number. *)
  | Whole

val of_drawing : detail -> Protocol.drawn -> string list

val since : detail -> parent:string -> Judge.since -> Protocol.drawn -> string list
(** What an edit broke, what is still broken, what the page lacks, and what came
    out otherwise that nobody asked for. Then what the engine noted, and what the
    edit did as it was meant to. Then how the drawing is now. The text names the
    draft before. *)
