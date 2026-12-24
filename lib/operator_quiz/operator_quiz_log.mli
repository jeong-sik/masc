(** The quiz's files on the package's persistent volume, under
    [<state>/operator-quiz/]: the append-only [log.jsonl] of
    {!Operator_quiz_event}s and the bodies it names by digest. The file
    rules are [Addon_records.Log]'s and [Addon_records.Blobs]'. *)

val folder : string
(** ["operator-quiz"]. *)

type t

val create : string -> t
(** The log of the state folder [state]: [<state>/operator-quiz/log.jsonl].
    Nothing is read or created until used. *)

val path : t -> string

val read : t -> (Operator_quiz_event.t list, [> Addon_records.Log.error ]) result
(** Every event of the complete lines, oldest first. A line naming an
    event this package does not write, such as a lesson event of an older
    worker, is an error naming its number. *)

val confirm : ?writes:Addon_records.Writes.t -> t -> (unit, [> Addon_records.Log.error ]) result
(** Sync the recovered log without appending to it. *)

val append : ?writes:Addon_records.Writes.t -> t -> Operator_quiz_event.t list -> (unit, [> Addon_records.Log.error ]) result
(** Appends the events as one write, after the history reads. An event
    that {!unreadable} refuses is refused before anything is written. *)

val unreadable : Operator_quiz_event.t -> string option
(** Why this event would not read back as written, or [None]. *)

(** The two kinds of kept bodies. *)
type kept = Pages | Requests

val blobs : string -> kept -> Addon_records.Blobs.t
(** The bodies of [state] in [<state>/operator-quiz/pages] or [.../requests]. *)
