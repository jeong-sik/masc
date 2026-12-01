(** Event names shared by activity graph producers and consumers. The graph
    also carries event names owned by other domains, preserved by [Other]. *)

type tool_execution =
  | External_tool_called
  | Keeper_in_turn_tool_executed

type keeper_turn =
  | Completed
  | Input_required
  | Blocked
  | Cancelled
  | Skipped

type t =
  | Tool_execution of tool_execution
  | Keeper_turn of keeper_turn
  | Other of string

val to_string : t -> string
val of_string : string -> t
(** Recognize a canonical event name by exact spelling, or keep it as [Other]. *)

val tool_execution_tags : string list
