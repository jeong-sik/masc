(** The turn log's account of the turns that held a time window
    (RFC a-window-summary-starts-from-counted-facts §3.2).

    The read walks back from the end of the log to the [Opened] line it
    starts at, then reads forward until a turn opens at or after [until].
    A log holds one open turn at a time ({!Keeper_turn_log.step} refuses an
    [Opened] while one is open), so a turn's [Closed] line comes before the
    next [Opened] line. A recent window reads the end of the log, not the
    whole log.

    Each locked read walks back at most
    {!Keeper_turn_log_store.scan_window_rows} lines, the bound the log's
    appends wait for, and the next read goes on from where it stopped. A
    window that starts before the log's [Log_started] line reads forward from
    the first line without walking back. *)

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
        (** A line from the starting one on does not decode. The read does
            not skip it: a skipped [Closed] line would show its turn as open. *)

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
    takes the walk back to that turn's line. A trace [turns] does not name
    stops the walk at the first [Opened] line at or before [since]. When no
    line is accepted, the read starts at the first line. *)
