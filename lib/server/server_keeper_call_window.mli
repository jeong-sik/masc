(** Which of a Keeper's tool calls a person's own timeline asks for. The
    enclosing route first authorizes the Keeper and chooses its projection. *)

type t

val parse : Httpun.Request.t -> (t, string) result
(** With no bounds, the newest calls. A pair of Unix timestamps selects a
    period, optionally with [selection=connector_calls] to keep only calls of
    currently attached tools, or [selection=connector_failures] to keep only
    those that failed. A single [turn_ref] selects a finished turn whose bounds
    come from the Keeper's own log. These selectors cannot be combined. *)

type page =
  { rows : Keeper_tool_call_view.row list
  ; scanned : int  (** The rows the ledger answered, readable or not. *)
  ; health : string  (** ["coverage_gap"] when some of them could not be read. *)
  ; window : (string * Yojson.Safe.t) list
  }

type error = Missing_turn | Unavailable of string

val read :
  config:Workspace.config ->
  keeper_name:string ->
  limit:int ->
  t ->
  (page, error) result
(** The rows of an authorized Keeper, oldest first. The route must project
    [rows] before answering. The turn window reports [clock_reversed] and
    [truncated] separately. [window] never carries a turn reference or the
    global retention boundary. *)
