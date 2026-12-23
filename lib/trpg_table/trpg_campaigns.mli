(** The campaigns of one table, a numbered folder each.

    [<state>/trpg-table/campaigns/<n>/log.jsonl] holds campaign [n]. Numbers start at 1
    and go up by one. The highest folder may hold no complete line: a write
    that opened it was cut short, and the next open writes there again. Every
    campaign below the last one ended. What each state takes is decided by
    [proofs/trpg_campaigns]. *)

module Laws = Trpg_campaigns_laws

type t

type error = Addon_records.Log.error

val create : string -> t
(** The table in this state folder of the worker. Nothing is read or created
    until used. *)

type current = {
  state : Laws.state;
  table : Trpg_state.t option;  (** Of the last campaign that was opened. *)
}

val current : t -> (current, [> error ]) result
val opens : current -> int
(** The number of the campaign that opens next. *)

val tallies : t -> current -> (Trpg_tally.t list, [> error ]) result
(** Every campaign, newest first. *)

val lines : t -> current -> Trpg_log.line list
(** Of the last campaign, as {!current} read them. *)

val ended_lines : t -> int -> (Trpg_log.line list, [> error ]) result
(** Of a campaign below the last one. *)

val confirm : ?writes:Addon_records.Writes.t -> t -> current -> (unit, [> error ]) result
(** Syncs the log of the last campaign: see {!Trpg_log.confirm}. *)

val log_path : t -> int -> string

(** {1 Writing} *)

type refused = [ `Not_now of Laws.state ]
(** No campaign takes this write now, and nothing was written. *)

val request_of : Trpg_log.line -> Laws.request
(** What a write asks of the campaigns, by the events it holds. *)

val after : current -> Trpg_log.line -> (current, [> refused | Addon_records.Errors.log_error ]) result
(** Where the write would leave the table. Nothing is written. *)

val write : ?writes:Addon_records.Writes.t -> t -> Trpg_log.line -> (unit, [> refused | error ]) result
(** Appends to the campaign that the write belongs to, or opens the next one.
    A line that would not fold is refused before anything is written. *)

(** {1 The pictures} *)

type waiting = { campaign : int; table : Trpg_state.t; asked : Trpg_state.drawing Trpg_scene_laws.asked }

val open_picture : t -> (waiting option, [> error ]) result
(** The oldest picture that was asked for and has not come. A campaign waits
    for its pictures after it ended, and after the next one opened. *)

val write_picture : ?writes:Addon_records.Writes.t -> t -> int -> Trpg_log.line -> (unit, [> refused | error ]) result
(** Appends what came of a picture to this campaign's log. *)
