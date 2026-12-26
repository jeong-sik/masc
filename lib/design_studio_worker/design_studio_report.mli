(** What is told of a drawing. What is wrong comes first, and each line says
    where. *)

module Judge = Design_studio_judge
module Protocol = Design_studio_protocol

type detail =
  | Short  (** Of a long list, the rest is told as a number. *)
  | Whole

val of_drawing : detail -> Protocol.drawn -> string list

val since : detail -> parent:string -> Judge.since -> Protocol.drawn -> string list
(** What an edit broke, what the page lacks and what the engine noted. Then what
    the edit did: what came out otherwise and why, what is the same, and what
    became of the promises that were broken before. Then how the drawing is now.
    The text names the draft before. *)
