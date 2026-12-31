(** One Keeper's tool calls of a period, of its connected services' failures in
    a period, or of one finished turn.

    The caller authorizes the Keeper first and runs the read off the serving
    fiber. *)

type t =
  { keeper : string
  ; from : float
  ; until : float  (** Exclusive. *)
  ; truncated : bool  (** More rows matched than [limit]; the oldest were left out. *)
  ; ledger_from : float option
        (** The oldest row the ledger still holds for any Keeper. *)
  ; status : Keeper_tool_call_view.source_status
        (** Judged from these rows and the coverage gaps of this window. *)
  ; rows : Keeper_tool_call_view.row list  (** Oldest first. *)
  }

val between :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (t, Keeper_tool_call_view.error) result
(** The newest [limit] rows with [ts] in [[from, until)], every record kind. A
    window that ends before it starts is [Invalid_request]. *)

val connector_failures :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (t, Keeper_tool_call_view.error) result
(** As {!between}, for the failed calls of tools in the Keeper's attached
    catalogs. Only those consume [limit]. *)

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
    Keeper's log holds no such turn or has not closed it. *)
