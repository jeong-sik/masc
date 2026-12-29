(** The MCP sessions an event stream may be opened on: when each was last used
    and which agent it belongs to. One map for the process, changed by one
    atomic step at a time. *)

type session =
  { last_activity : float
  ; agent_name : string option
  }

val touch : id:string -> ?agent_name:string -> ?at:float -> unit -> unit
(** The session was used at [at], now when left out. Adds the session when it
    is new. The time never goes back, and an agent once named stays. *)

val find : string -> session option
(** Reading a session does not count as using it. *)

val remove : string -> unit

val drop_idle : now:float -> max_age_s:float -> int
(** Removes the sessions not used for more than [max_age_s], and says how
    many. *)

val drop_idle_forever : clock:_ Eio.Time.clock -> on_pass:(unit -> unit) -> 'a
(** Drops the sessions idle for more than [session.max_age_sec], once every
    tenth of that time. Both are read anew before each pass. Calls
    [on_pass] only after the pass has run. *)
