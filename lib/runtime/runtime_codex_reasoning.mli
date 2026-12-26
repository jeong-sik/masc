(** The reasoning of a running Codex turn: items of numbered parts that stream
    in pieces and arrive whole when their item completes.

    An [Error] says why the reasoning broke the protocol. *)

type t

val empty : t

val piece
  :  item_id:string
  -> part:Runtime_codex_turn.reasoning_part
  -> string
  -> t
  -> (t, string) result

(** The item, with its parts whole. The events are what each part adds to its
    pieces and its end. The end of the item is the end of every part, also of
    one that the item does not repeat. *)
val completed
  :  item_id:string
  -> (Runtime_codex_turn.reasoning_part * string) list
  -> t
  -> (t * Runtime_codex_turn.stream_event list, string) result
