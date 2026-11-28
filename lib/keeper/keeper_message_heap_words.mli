(** Keeper_message_heap_words — the heap an Agent Core message holds, in
    words, as the size tables charge it
    ({!Keeper_message_measurement_memo.entry_heap_bytes}).

    Every block and string of the message is counted as a tree, each with its
    header, so nothing is counted shared. A message equal to it holds the
    same blocks and the same strings, so the count bounds the heap of any
    equal copy, however that copy shares its strings. *)

val word_bytes : int
(** Bytes in one word of this runtime. *)

val block_words : int -> int
(** [block_words fields] is a block of [fields] fields with its header. *)

val message_words : Agent_core.Types.message -> int
(** The words of every block and string of the message, counted as a tree. *)
