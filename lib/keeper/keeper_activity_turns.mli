(** The turn log's account of the turns that held a time window
    (RFC a-window-summary-starts-from-counted-facts §3.2).

    The log is read from its end back to the [Opened] line the window starts
    at ({!Keeper_turn_log_store.scan_back}), so a recent window reads the end
    of the log, not the whole log. A log holds one open turn at a time
    ({!Keeper_turn_log.step} refuses an [Opened] while one is open), so a
    turn's [Closed] line lies between its [Opened] line and the next one. *)

type logged =
  { opened_at : float  (** The [Opened] line's time. *)
  ; closed : Keeper_turn_log.outcome option
        (** The outcome of the [Closed] line that names this [Opened] line by
            its offset. [None]: the log has not closed the turn. *)
  }

type error =
  | Log_unread of string
  | Log_moved  (** The log was cut or replaced while it was read. *)
  | Line_undecodable of { offset : int }
        (** A line the window holds does not decode, the first such, or the
            log's first line. The read does not skip it: a skipped [Closed]
            line would show its turn as open. *)

val error_to_string : error -> string

val read
  :  path:string
  -> since:float
  -> until:float
  -> turns:Ids.Turn_ref.t list
  -> ((Ids.Turn_ref.t * logged) list, error) result
(** The turns the log opened from the starting line until one opens at or
    after [until], in log order. No log is no turns.

    [since] is the time of the window's first call and [turns] the turns its
    calls name. The read starts at the nearest [Opened] line at or before
    [since] whose turn number is at most the lowest number [turns] holds for
    its trace. The ledger stamps a call when the call ends, so a call of a
    cancelled turn can be stamped after the next turn opened; the number
    takes the read back to that turn's line. A line of a trace [turns] does
    not name is never the start. When no line is accepted, the read starts
    at the first line. No [turns] reads nothing. *)
