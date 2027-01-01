type events = Recorded | Deferred | Unknown
type receipt = { goal_id : string; events : events }

val decode :
  id:string option -> title:string -> measure:Goal_measure.t option ->
  procedure:string -> priority:int option -> due_date:Wire_goals.due_date_change ->
  Yojson.Safe.t -> (receipt Wire_mcp_write.outcome, string) result
(** A saved Goal and the subsequent audit delivery have different outcomes. *)
