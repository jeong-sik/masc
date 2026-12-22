(** A single pass over the change log specified by RFC #60381 §6.
    The observation span between reproduced answers is not an uptime measure. *)

open Radio_clock_laws

type status =
  | Matched
  | Explained
  | Unexplained
  | Drift
  | Refused
  | Unanswered of Radio_clock_log.unavailable
  | Unexplained_unanswered
  | Fault
  | Between
  | Unreadable
(** A row whose answer was [Starting], [Late] or [Exited] is replayed too. It
    is [Unexplained_unanswered] instead of [Unanswered] when what aired is not
    the replayed choice, or not its material, and no rule explains it. Such a
    row is no reproduced answer and extends no span. *)

type counts
val count : counts -> status -> int
val total : counts -> int
val reproduced : counts -> int
val missing : counts -> (Radio_clock_log.unavailable * int) list
(** The [Unanswered] rows by reason. [Unexplained_unanswered] rows are not here. *)

type span = { first : float; last : float }
type channel = { name : string; counts : counts; span : span option }
(** [span] is absent when no recorded action on this channel reproduced. *)

type occurrences = { hits : int; first_line : int }
type difference = {
  status : status;
  observed : action;
  recorded : action option;
  current : action;
  material : Radio_clock_wire.material_difference option;
}
(** [recorded] is absent when the program gave the station no answer. *)

type issue =
  | Invalid of string
  | State_error of string * float * string
  | Refusal of string * float * string
  | Unavailable of string * float * Radio_clock_log.unavailable
  | Disagreement of string * float * difference

type failure =
  | No_answers
  | Missing_channel of string
  | Short_span of string * span
  | Rejected of status * int

type t = private {
  counts : counts;
  channels : channel list;
  reasons : (reason * occurrences option) list;
  issues : (int * issue) list;
  failures : failure list;
}
(** [reasons] follows the extracted rule order and counts reproduced answers
    only. None means that no such difference matched the rule. A row counts as
    one difference even with many rules.
    [issues] retains original line numbers, including gaps from blank lines.
    The stage condition holds exactly when [failures] is empty. *)

val required_hours : int
val hours : span -> float

val read : string -> (t, string) result
(** Read a regular local log through its initial byte length. Later appends
    are excluded. A final record without its newline is unreadable. Read
    failures and detected truncation yield an error. The file is read only. *)
