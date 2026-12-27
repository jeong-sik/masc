(** Where an Anthropic Messages request asks for its prompt to be cached.

    A request has four slots for a [cache_control] marker. The system prompt
    and the last loaded tool take one each. This module places the rest, on
    the history. *)

val marker : extended_ttl:bool -> Yojson.Safe.t
(** The [cache_control] object every breakpoint of one request carries:
    the 1h tier (2x write, the same 0.1x read) or the API's 5m default, which
    is said by leaving [ttl] out. *)

type history =
  { automatic : bool
    (** the request asks the API to place a breakpoint at its own end *)
  ; rows : int list  (** the messages that hold a breakpoint *)
  }

val unmarked : history

val automatic : history
(** Kimi's Anthropic-compatible wire honors only the request's own
    [cache_control] and ignores a marker inside a message. *)

val mark_history : caller_marked_tool:bool -> Types.message list -> history
(** Fresh context at the end of a request is billed as plain input, so the
    breakpoint sits on the last markable message before it, and the request
    asks for no automatic one. Without such a message the API's automatic
    breakpoint covers the whole request.

    At the turn boundary a large tool result may become a short reference.
    The retained observation before the results holds a breakpoint too, so
    the next turn finds it even if the changed result lies outside the
    last breakpoint's lookback. That slot is the fourth one: a tool the
    caller marked keeps it. *)

val marked_block : Types.content_block list -> int option
(** The block of a message that holds its marker: the last one the API takes
    a marker on. [None] when no block does. *)
