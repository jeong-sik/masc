(** Whether a completion rejection nobody has answered has been written to
    its producer's Keeper queue, in the words a Task row's
    ["unanswered_rejection"] uses for ["delivery"]. The server writes the
    word and the TUI reads it back through this one definition. *)
type t =
  | Awaiting_delivery  (** Committed, not yet written to that queue. *)
  | Delivered
      (** Written to that queue. It says the queue holds the rejection, not
          that the producer read it. *)
[@@deriving enumerate]

val to_string : t -> string
val of_string : string -> t option
(** [None] for a value outside the Task row's wire contract. *)
