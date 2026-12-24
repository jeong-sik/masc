(** Memories of different Keepers that were read from the same Board post
    ([Query.boardPostMemories]).

    A memory read on the Board records the post it was read from
    ({!Keeper_memory_os_types.observation}). This puts the current memories
    that recorded the same post next to each other. It compares no text and
    gives no score or rank, so two memories about one subject that came from
    different posts are not joined here.

    Nothing is stored. Each Keeper's memory snapshot and the Board stay the
    records. *)

type memory =
  { keeper : string
  ; fact : Keeper_memory_os_types.fact
  }

type group =
  { post : Board.post
  ; memories : memory list
  }

type t =
  { groups : group list
  ; unreadable_keepers : string list
  }

val read
  :  base_path:string
  -> reads_keeper:(string -> bool)
  -> reader:Masc_board_handlers.Board_access.reader
  -> (t, string) result
(** The posts that current memories of two or more Keepers name, newest post
    first. A Keeper [reads_keeper] refuses adds nothing. A post that is gone or
    that [reader] may not see has no group. Personal memories are not read.

    A Keeper whose snapshot cannot be read is named in [unreadable_keepers].
    [Error] when the Keepers cannot be listed or the stored posts could not all
    be read. *)

val make_field
  :  read:('ctx -> (t, Gql_field_error.t) result)
  -> ('ctx, unit) Gql_field_error.Schema.field
(** [read] decides which Keepers and posts the caller may see. *)
