(** The turns a list of messages holds as rows that name them.

    A turn an official client answered saves no checkpoint. A list in hand
    carries it after the stored history as rows, and every row names the turn
    ({!Keeper_turn_bridge}, {!Keeper_canonical_hydrate}). Of a turn on Agent
    Core only the input names it, so an atom that names no turn after one that
    does is the rest of such a turn.

    A turn is told by its number alone. A Keeper's turns take their numbers
    from one counter that only grows, across a trace rotation too
    ({!Keeper_owner_registry.allocate_turn}). *)

val first_unread
  :  Runtime_model_input_tail_window.openings
  -> read_through:int
  -> from:int
  -> int
(** The first atom from atom [from] on that is no row of a turn numbered up to
    [read_through]; the atom count when every one is. A turn passes whole or
    not at all: an input whose turn goes on in an atom that names none stays,
    since the turn's messages after it are still open and Memory reads them
    once a save closes them. *)

(** Rows of turns with no other message between them. *)
type run =
  { from : int  (** The message number just past the messages before the run. *)
  ; last_turn : int  (** The highest turn number a row of the run names. *)
  }

val run_before : Runtime_model_input_tail_window.openings -> atom:int -> run option
(** The rows that end just before atom [atom]; [None] when the atom before it
    names no turn. *)
