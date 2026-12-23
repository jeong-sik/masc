open Masc_tui_protocol

type window = Ten | Hundred
val limit : window -> int

type t = {
  turn_ref : string;
  number : int;
  at_unix : float;
  included : bool;
  searches : int;
}

type index
val index :
  keeper:string -> window -> Wire_keeper_context.prompt_capture_index option -> index
val of_fact : index -> Wire_keeper_memory.keeper_ordinary_fact -> t list
(** Newest captured turn first. A fact joins only by its exact ID and searches
    join only by the complete turn reference. *)
val measured_searches : Wire_keeper_memory.memory_search_history option -> bool
