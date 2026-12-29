(** Finished turns, taken solely from each closing record and the opening
    record at the byte offset it names. *)
type t =
  { keeper_name : string
  ; opened : int
  ; opened_at : float
  ; closed_at : float
  ; turn_ref : Ids.Turn_ref.t
  ; task : Keeper_turn_log.task_evidence
  ; stimuli : Keeper_turn_log.stimulus list
  ; outcome : Keeper_turn_log.outcome
  }

val path : config:Workspace.config -> keeper_name:string -> string

(** Size of the recent finished-turn window shared by the timeline and
    the first page of a passage lookup. This bounds a display read only. *)
val page_size : int

(** Exclusive upper bound of the tool-call window. *)
val calls_until : opened_at:float -> closed_at:float -> float

(** Fold newest first. An unreadable record stops the scan and is reported
    separately from a scan that reached the beginning. *)
val fold :
  path:string -> keeper_name:string -> init:'a ->
  f:('a -> t -> ('a, 'a) Private_jsonl_scan.step) ->
  'a * string option

type preceding = Start_of_log | Previous_close of float | Uncertain

type page = {
  turns : t list; (** Oldest first in log order. *)
  before : string option; (** Present only at the display window limit. *)
  preceding : preceding;
  (** Only the closing time immediately before the oldest opening is inspected at the page limit. *)
  following_start : float option;
  (** Start of the verified next page, if following a cursor. *)
  problem : string option;
}

(** Read at most [page_size] closed turns. [scope] identifies the request
    a cursor belongs to. The Keeper, log id and anchor turn must also match.
    A failed continuation reports a problem and no invented boundary. *)
val page :
  path:string -> keeper_name:string -> scope:string -> before:string option -> page

(** Read turn admissions back to the newest reset that drops history
    ({!Keeper_turn_log.counts_as_restart}). [outcome] is [None] for an
    opening without a matching close. Prompt preparation can see this
    before the next admission repairs the log. *)
val fold_recent_admissions :
  path:string -> keeper_name:string -> init:'a ->
  f:('a -> turn_ref:Ids.Turn_ref.t -> stimuli:Keeper_turn_log.stimulus list ->
     outcome:Keeper_turn_log.outcome option -> ('a, 'a) Private_jsonl_scan.step) ->
  'a * string option
