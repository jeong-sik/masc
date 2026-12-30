(** Lossless ordering of tool names in one direct delivery, read backwards.
    Arguments and result text never enter a sequence. *)
type t

type step = Separate | First of t | Extended of t

(** [First] starts a new line. [Extended] replaces the pending line,
    only when the earlier call immediately precedes the later one in
    both the transcript and the delivery's numbered tool slots. A
    delegation always gets its own line for the receipt lookup. *)
val prepend :
  max_bytes:int -> later:t option -> name:string ->
  Keeper_chat_store.chat_message -> step

(** One unchanged name or an ordered sequence of names and run lengths. *)
val content : t -> string
