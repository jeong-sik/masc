(** The turn log's account of the turns that held a time window
    (RFC a-window-summary-starts-from-counted-facts §3.2).

    The read starts at the [Opened] line of the turn that was open at
    [since], found by walking back from the end of the log one line at a
    time, and reads forward to the end. A log holds one open turn at a time
    ({!Keeper_turn_log.step} refuses an [Opened] while one is open), so every
    turn that made a call at or after [since] opens at or after that line.
    A recent window reads the end of the log, not the whole log. *)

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

val read : path:string -> since:float -> ((Ids.Turn_ref.t * logged) list, error) result
(** The turns the log opened from the turn open at [since] to its end, in
    log order. No log is no turns. When no [Opened] line is at or before
    [since], the read starts at the first line. *)
