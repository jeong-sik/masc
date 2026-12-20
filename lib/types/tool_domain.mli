(** The declared purpose of a built-in tool. The inventory uses this
    order for grouping. A domain confers no permissions or visibility. *)

type t =
  | Work
  | Board
  | Knowledge
  | Memory
  | Files
  | Execution
  | Web
  | Messaging
  | Keepers
  | Lanes
  | Judgement
  | Candle
  | Media
  | Play
  | Operation
[@@deriving enumerate]

val to_wire : t -> string
val of_wire : string -> t option
