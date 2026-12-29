(** The tool ledger selection shared by the workspace and personal timelines.
    The enclosing route first authorizes the Keeper and chooses its projection. *)

type t

val parse : Httpun.Request.t -> (t, string) result
(** With no bounds, the newest calls. A pair of Unix timestamps selects a
    period, optionally with [selection=connector_failures] to limit only
    failed calls of currently attached tools. A single [turn_ref] selects a finished turn whose bounds come
    from the Keeper's own log. These selectors cannot be combined. *)

type page =
  { rows : Yojson.Safe.t list
  ; period : (float * float) option
  ; window : (string * Yojson.Safe.t) list
  }

type error = Missing_turn | Unavailable of string

val read :
  config:Workspace.config ->
  scope:[ `Workspace | `Personal ] ->
  keeper_name:string ->
  limit:int ->
  t ->
  (page, error) result
(** Raw rows for an authorized Keeper, oldest first. The route must project
    [rows] before answering. The turn window reports [clock_reversed] and
    [truncated] separately. It never carries a turn reference, and the
    personal response omits the global retention boundary. *)
