(** The rows of official-client turns in a list of messages.

    A turn an official client answered saves no checkpoint. A list in hand
    carries it after the stored history as rows, which {!Keeper_turn_bridge}
    builds from the session's history files and stamps with the turn. The
    Memory writer reads the turn from the same files, so a turn it has read
    is a turn whose rows it has read.

    Other messages name a turn too, and none is such a row. The input of a
    turn on Agent Core names it from the start, while the turn's messages may
    still be open. A turn put back from {!Keeper_canonical_turn_store} may
    never have reached the files.

    A turn is told by its number alone. A Keeper's turns take their numbers
    from one counter that only grows ({!Keeper_owner_registry.allocate_turn}). *)

val first_unread
  :  Runtime_model_input_tail_window.openings
  -> read_through:int
  -> from:int
  -> int
(** The first atom from atom [from] on that is no row of a turn numbered up to
    [read_through]; the atom count when every one is. *)

(** Rows with no other message between them. *)
type run =
  { from : int  (** The message number just past the messages before the run. *)
  ; last_turn : int  (** The highest turn number a row of the run names. *)
  }

val run_before : Runtime_model_input_tail_window.openings -> atom:int -> run option
(** The rows that end just before atom [atom]; [None] when the atom before it
    is no row. *)
