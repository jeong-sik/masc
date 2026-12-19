(** What one Keeper's tool calls in a time window add up to
    (RFC a-window-summary-starts-from-counted-facts §3.2).

    Every number is counted from the tool-call ledger and the turn log.
    Only [Tool_call] rows are calls: a [Composition_run] sums calls already
    counted and a [Lifecycle_event] is a step inside one, so both are left out.
    Nothing here judges a count: how a turn ended is the turn log's own value,
    and the lists are ordered by how many calls they hold. *)

type turn_end =
  | Closed of Keeper_turn_log.outcome  (** The turn log's [Closed] line. *)
  | Open  (** The turn log opened the turn and has not closed it. *)
  | Not_in_log
      (** The ledger names the turn and the turn log read holds no [Opened]
          line for it. *)

type tool_count =
  { tool : string  (** As the ledger wrote it. *)
  ; calls : int
  ; repeated : int
        (** Calls whose tool and input digest the Keeper's previous turn sent
            too. A call with no digest is not counted. *)
  ; failed : int
  }

type turn =
  { turn_ref : Ids.Turn_ref.t
  ; opened_at : float option  (** [None] when the turn is {!Not_in_log}. *)
  ; first_call_at : float
  ; last_call_at : float
  ; ended : turn_end
  ; tools : tool_count list  (** Most calls first, then by tool name. *)
  }

type failed_calls =
  { failure_class : Keeper_tool_call_view.failure_class option
        (** [None]: the failed row names no class. It is counted, not dropped. *)
  ; calls : int
  }

type attention =
  | Ended_not_completed of
      { turn_ref : Ids.Turn_ref.t
      ; outcome : Keeper_turn_log.outcome
      ; calls : int
      }
      (** A turn with calls in the window whose [Closed] outcome is neither
          [Completed] nor [Rolled_over]. *)
  | Failed_calls of failed_calls
  | Repeated_calls of
      { calls : int
      ; turns : int  (** Turns with at least one repeated call. *)
      }

type t =
  { keeper : string
  ; from_ : float
  ; until : float
  ; calls : int
  ; calls_outside_turns : int  (** Rows that name no turn. *)
  ; turns : turn list  (** By first call. *)
  ; attention : attention list  (** Most calls first. *)
  ; truncated : bool  (** As {!Keeper_tool_call_view.window}. *)
  ; ledger_from : float option  (** As {!Keeper_tool_call_view.window}. *)
  ; counted_from : float
        (** Where the counting starts: the oldest row read when the window was
            cut, else the later of [from_] and [ledger_from], at most [until].
            [[counted_from, until)] is the period the counts are of. *)
  }

val calls : Keeper_tool_call_view.row list -> Keeper_tool_call_view.row list
(** The rows that record a tool call, in order. Composition runs and
    lifecycle events are not calls and are not counted. *)

val count :
  keeper:string ->
  from_:float ->
  until:float ->
  window:Keeper_tool_call_view.window ->
  before:Keeper_tool_call_view.row list ->
  logged:(Ids.Turn_ref.t * Keeper_activity_turns.logged) list ->
  t
(** [window] holds the rows in [[from_, until)]; only {!calls} are counted.
    [before] holds rows stamped before the window's oldest call.

    A call repeats when the previous turn of its trace sent the same tool
    and input digest. The previous turn is, of the turns of that trace that
    made calls, the one with the nearest lower number: a turn that only
    answered in between does not break a loop. That turn's rows
    are taken from the window and from [before], so a loop that started
    before the window still counts, and rows the ledger stamped out of turn
    order do not change which turn is previous. A trace's first turn, and a
    turn whose previous one is in neither, repeats nothing. [logged] is
    {!Keeper_activity_turns.read} from the window's oldest call. *)

val assemble :
  keeper:string ->
  from_:float ->
  until:float ->
  window:Keeper_tool_call_view.window ->
  read_before:(until:float -> (Keeper_tool_call_view.row list, 'e) result) ->
  read_log:
    (since:float ->
    turns:Ids.Turn_ref.t list ->
    ((Ids.Turn_ref.t * Keeper_activity_turns.logged) list, 'e) result) ->
  (t, 'e) result
(** {!count} with the reads it needs. A window with no call reads nothing
    more. Otherwise [read_before] reads the rows stamped before the window's
    oldest call, not before [from_]: a window cut by its row limit lost its
    oldest rows, and reading up to [from_] would skip the turn they belong
    to. [read_log] reads the turn log from that call's time for the turns
    the calls name. The first error ends the read. *)
