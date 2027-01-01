(** A bounded page of the turns admitted after a completed or interrupted
    write turn. Physical order and the opening offset of each close are
    authoritative, including across runtime changes. *)

type turn =
  { turn_ref : Ids.Turn_ref.t
  ; distance : int (** Admission count since the source, across all pages and runtimes. *)
  ; runtime : string
  ; outcome : Keeper_turn_log.outcome option
  }

type coverage =
  | Complete
  | More of string
  | Reset
  | Overlap
  | Gap
  | Ambiguous
  | Missing

type page =
  { generation : Keeper_turn_log.Log_id.t option
  ; origin : Keeper_turn_log.outcome option
  ; turns : turn list
  ; coverage : coverage
  }

type error = Invalid_cursor

val read
  :  config:Workspace.config
  -> keeper:string
  -> turn_ref:Ids.Turn_ref.t
  -> execution_id:string
  -> cursor:string option
  -> (page, error) result
(** A continuation rechecks the same admission, execution, log generation,
    next opening and original end. A changed log requires a fresh read. *)
