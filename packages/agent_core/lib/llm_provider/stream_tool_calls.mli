(** The tool calls of one streamed answer, and the call each piece belongs to.

    A provider numbers its calls with a wire index. It names a call with an id
    too, but often only on the first piece, so the pieces after it are placed
    by the index. Some providers give every call of a chunk the same index. A
    piece without an id then belongs to none of them for certain, and is
    refused rather than given to the last one. *)

type origin =
  | Provider_supplied
  | Agent_core_allocated

type call =
  { block_index : int
  ; wire_index : int
  ; id : string
  ; origin : origin
  }

type t

val empty : t
val is_empty : t -> bool
val add : call -> t -> t
val block_indices : t -> int list

(** The calls at a wire index, the newest first. *)
val calls_at : wire_index:int -> t -> call list

(** What a piece without an id is. *)
type unnamed =
  | Continues_its_index  (** more of the one call at its wire index *)
  | Is_a_new_call
      (** a whole call. Two with the same name and arguments are two calls. *)

(** The call a piece belongs to, or [None] for the first piece of a new one.
    [id] is not blank. [Error] says why no call can be told. *)
val find
  :  t
  -> wire_index:int
  -> id:string option
  -> unnamed:unnamed
  -> (call option, string) result
