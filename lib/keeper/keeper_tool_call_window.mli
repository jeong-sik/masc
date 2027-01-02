(** One Keeper's tool calls of a period, those of its connected services or only
    their failures, or the calls of one finished turn.

    The caller authorizes the Keeper first and runs the read off the serving
    fiber. *)

type t =
  { keeper : string
  ; from : float
  ; until : float  (** Exclusive. *)
  ; truncated : bool  (** More rows matched than [limit]; the oldest were left out. *)
  ; ledger_from : float option
        (** The oldest row the ledger still holds for any Keeper. *)
  ; count : int  (** The rows the ledger answered, readable or not. *)
  ; status : Keeper_tool_call_view.source_status
        (** Judged from these rows, the ones that could not be read, and the
            coverage gaps of this window. *)
  ; rows : Keeper_tool_call_view.row list  (** Those that can be read, oldest first. *)
  }

val between :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (t, Keeper_tool_call_view.error) result
(** The newest [limit] rows with [ts] in [[from, until)], every record kind. A
    window that ends before it starts is [Invalid_request]. A row that cannot be
    read does not cost the others theirs: [status] says it. *)

val connector_calls :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (t, Keeper_tool_call_view.error) result
(** As {!connector_failures}, whatever came of the call. *)

val connector_failures :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (t, Keeper_tool_call_view.error) result
(** As {!between}, for the failed calls of tools in the Keeper's attached
    catalogs. Only those consume [limit]. An unreadable row of such a tool fails
    the read, since nothing says whether that call failed. *)

type turn =
  { turn_ref : Ids.Turn_ref.t
  ; clock_reversed : bool
        (** The log closed the turn before it opened, so the window may miss
            calls although [truncated] is false. *)
  ; window : t  (** Its bounds are the turn log's. *)
  }

val of_turn :
  config:Workspace.config
  -> keeper_name:string
  -> turn_ref:Ids.Turn_ref.t
  -> limit:int
  -> (turn option, Keeper_tool_call_view.error) result
(** The newest [limit] calls of exactly this finished turn. [None] when the
    Keeper's log holds no such turn or has not closed it. An unreadable row of
    the turn's span fails the read, since nothing says whose call it was. *)
