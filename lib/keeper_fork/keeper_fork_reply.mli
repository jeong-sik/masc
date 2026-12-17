(** What a channel fork decided about one message. *)
type t =
  | Reply of string
  | Hand_over of string
      (** The message needs the Keeper's own turn: a tool, a file, or
          knowledge that the fork does not have. *)

val of_text : string -> (t, string) result
(** Reads exactly one JSON object:
    [{"decision":"reply","text":...}] or
    [{"decision":"hand_over","reason":...}]. Anything else is an error,
    never an answer, so unparsed model text cannot reach a channel. *)
