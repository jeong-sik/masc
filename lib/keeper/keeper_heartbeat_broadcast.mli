(** Says that a Keeper's heartbeat ran.

    The event is [{"type":"keeper_heartbeat","name":<keeper>,"ts_unix":...}]
    with the caller's fields after them. It goes to every session and to the
    presence sessions. A broadcast that raises is counted and logged
    ({!Sse_announcement.send}). *)

val send : keeper_name:string -> ts_unix:float -> (string * Yojson.Safe.t) list -> unit
