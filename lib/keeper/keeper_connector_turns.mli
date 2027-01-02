(** The finished turns in which a Keeper used a connected service, newest
    first (RFC connector-activity-is-read-as-posts-and-threads §3).

    Read, never stored. The turn log says when a turn ran, how it ended and
    what woke it; the tool-call ledger says what it called; its journal holds
    what it wrote last. A turn that is still running is not here: it comes when
    it ends.

    A call is a connected service's when its name is one the Keeper's written
    catalogs give a tool ({!Keeper_identity_tools.model_tool_name}). A service
    whose catalog is gone names no call, so turns that used only that one are
    left out.

    Where a record could not be read, the answer says which record and the
    server log says why: the reason can hold a path of this server. *)

(** What woke a turn when that names no thread. One constructor for each kind
    of queue entry a screen tells apart. *)
type other_cause =
  | Keeper_answer  (** The answer to work this Keeper gave another one. *)
  | Workspace_message
  | Room_message  (** A message from Slack, Discord or another chat service. *)
  | Ask_answer  (** A person answered this Keeper's question. *)
  | Approval
  | Tool_result  (** Work that ran past an earlier turn came back. *)
  | Patchbay_event
  | Check_run
  | Bootstrap
  | Not_recorded
      (** The turn took nothing from the event queue: a direct request, or the
          Keeper's own cadence. *)
[@@deriving enumerate]

(** What a turn was about, by the thing that woke it. The first that holds, in
    this order: a schedule, a Task whose completion was judged or that was
    cancelled, the Task the turn held, a Board post. Turns with the same one
    are one thread. *)
type cause =
  | Schedule of
      { schedule_id : string
      ; title : string option
            (** The title of the schedule's wake as it is now, redacted.
                [None] when it was given none, when the schedule is gone or
                now wakes another Keeper, and when the store could not be
                read, which is logged. *)
      }
  | Task of { task_id : string }
  | Board_post of { post_id : string }
  | Other of
      { kind : other_cause
      ; from : string option
            (** Who sent it, where the queue entry names someone, as its
                producer wrote the name. *)
      }

type service_use =
  { provider_id : string
  ; label : string  (** The service's name for a person. *)
  ; calls : int
  ; failed : int  (** The calls among them that ended in failure. *)
  ; held : int
        (** The calls among them that were put to an approval, so the turn sent
            nothing. What an approval lets through later is no call of any
            turn: the ledger does not hold it. *)
  }

type subject =
  { provider_id : string
  ; subject : Keeper_call_subject.t
  }

(** Where a finished turn stands in the order of the feed. *)
type position =
  { closed_at : float
  ; keeper_name : string
  ; opened : int  (** Byte offset of the turn's [Opened] line in its log. *)
  }

val compare_position : position -> position -> int
(** Negative when the first comes before the second in the feed: it closed
    later. Turns that closed at one moment go by Keeper name, then the later
    line first. *)

type turn =
  { position : position
  ; turn_ref : Ids.Turn_ref.t
  ; opened_at : float
  ; calls_until : float
        (** Exclusive end of the tool-call read that starts at [opened_at].
            Calls at closing are included. If the clock went back and the
            turn closed before it opened, only the opening instant is read.
            Use [position.closed_at] for display and ordering. *)
  ; outcome : Keeper_turn_log.outcome
  ; cause : cause
  ; services : service_use list  (** In the order the turn first called them. *)
  ; subjects : subject list
        (** What the calls worked on, each thing once, in the order they were
            called. One whose id holds a value the Keeper's secret redaction
            hides is left out: hidden ids would all read as one thing. A call
            whose arguments the ledger kept only the start of names nothing. *)
  ; closing : (Keeper_turn_closing.t, string) result
        (** What the turn wrote last, redacted. [Error] when its journal could
            not be read. *)
  }

(** A Keeper whose records do not all say what the page needs. Turns of its, or
    a subject of one, may be missing from the page. *)
type unread =
  { keeper_name : string
  ; detail : string
  }

type page =
  { turns : turn list  (** Newest first. *)
  ; start : position option
        (** Where {!read_newer} goes on from: every turn that is not looked at
            here yet comes above it. The calls of a turn that has just closed
            may not be written down yet, so such turns are above it too and
            are read again. [None] when there is no turn below those. *)
  ; through : position option
        (** The oldest finished turn the read looked at, which is where the
            next page starts. It can be older than the last of [turns]. [None]
            when there is no finished turn to look at. *)
  ; has_more : bool
        (** A finished turn older than [through] exists that the tool-call
            ledger can still tell about. A turn entirely before the oldest
            retained call is not itself a reason to offer another page. *)
  ; unread : unread list
        (** Also names a log when the next finished turn after the scan limit
            is retained and may be skipped by pagination. *)
  }

val max_first : int
(** The most turns one page holds. *)

type call_page =
  { from : float
  ; until : float
  ; entries : Yojson.Safe.t list
  ; truncated : bool
  ; ledger_from : float option  (** Oldest row retained across the ledger, if known. *)
  ; clock_reversed : bool
        (** The log closed the turn before it opened. Its span may miss
            calls even if every row in the span fits the page. *)
  }

val read_calls :
  config:Workspace.config ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  limit:int ->
  (call_page option, string) result
(** The newest [limit] tool calls of this exact finished turn, oldest first.
    The log sets the bounds. The reference is checked before the limit.
    [None] means the log has no such finished turn. These are raw ledger
    entries. Callers must authorize the Keeper and apply the appropriate
    projection before returning them. *)

val passed_in_reverse : selected:Ids.Turn_ref.t -> Ids.Turn_ref.t -> bool
(** True only on passing the selected number within its own trace. *)

val tool_entries_for_turn :
  config:Workspace.config ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  tool:string ->
  (Keeper_tool_call_index.window, string) result
(** Raw ledger calls for this tool, by exact turn identity. The caller must
    authorize the Keeper and establish turn closure from the turn log.
    The ledger boundary and the calls come from one snapshot. *)

val read_attached_calls :
  config:Workspace.config ->
  keeper_name:string ->
  from:float ->
  until:float ->
  limit:int ->
  (Keeper_tool_call_index.window, string) result
(** As {!read_failures}, whatever came of the call. *)

val read_failures :
  config:Workspace.config ->
  keeper_name:string ->
  from:float ->
  until:float ->
  limit:int ->
  (Keeper_tool_call_index.window, string) result
(** Newest failed calls of tools in this Keeper's attached catalogs in
    [[from, until)], oldest first. Only matching calls consume the limit.
    As for {!read_calls}, authorize the Keeper first, read off the serving
    fiber and project the returned ledger rows for the caller. *)

val turns_looked_at : int
(** The most finished turns whose calls a page looks up. Each Keeper's log
    contributes at most that many candidates after the cursor and one for
    lookahead. Windows before the retained ledger still use that scan budget.
    The next finished turn is checked only for a possible omission. *)

val read_page :
  config:Workspace.config ->
  now:float ->
  keepers:string list ->
  first:int ->
  after:position option ->
  (page, string) result
(** At most [first] turns of [keepers], the newest that come after [after].
    [first] is at least 1. [Error] when the tool-call ledger, which is one for
    every Keeper, could not be read; what cannot be read of one Keeper is in
    [unread]. Reads files, so the caller runs it off the serving fiber. *)

(** The posts above a place in the feed. *)
type newer =
  { newer : turn list  (** Newest first. *)
  ; start : position option
        (** Where the next read goes on from, as in {!page}. [None] when that
            is still [before]: also when a record that did not read may hide a
            post above the place, so that a later read can bring it. The turns
            above the place are then read again each time, until the record
            reads or there are too many of them ([all] is false). *)
  ; all : bool
        (** Every finished turn above the place was looked at and [newer] holds
            all the posts among them. When there are more posts than were asked
            for, [newer] holds the ones next to the place. When there are more
            turns than a page looks at, it holds none. *)
  ; newer_unread : unread list
  }

val read_newer :
  config:Workspace.config ->
  now:float ->
  keepers:string list ->
  last:int ->
  before:position ->
  (newer, string) result
(** At most [last] turns of [keepers] that come before [before] in the feed:
    they closed later. [last] is at least 1. Reads and fails as {!read_page}
    does. *)

val find :
  config:Workspace.config ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  (turn option, string) result
(** One finished turn, whether or not it used a connected service. [None] when
    the Keeper's log holds no such turn or has not closed it. A record that
    could not be read is an [Error], since there is no [unread] here. *)
