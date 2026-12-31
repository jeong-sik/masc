(** The campaigns of one table, between two calls.

    A write is worked out, measured and only then written. It has to leave a
    table that every reply can show, room for whatever ends the campaign next,
    and room for the refusal of each picture that is waited for and of the next
    campaign: with that room an answer of the host is always kept
    ([proofs/trpg_answers]). *)

module Answers = Trpg_answer_laws

(** What the replies show. Nothing in it reads the folders again. *)
type shown = private {
  current : Trpg_campaigns.current;
  tallies : Trpg_tally.t list;  (** The last campaigns, newest first. *)
}

type too_long = shown -> receipt:Trpg_event.t list -> seconds:float option -> string option
(** Which reply cannot show this table after a write of these events.
    [seconds]: how long the last campaign took, for an end whose time is not
    known yet. *)

type t

val create : string -> Trpg_write.host -> too_long -> t
(** The table in this state folder of the worker. Nothing is read or created until used. *)

type error = [
  | `Refused of string  (** The table does not take it now. The words are for who asked. *)
  | `Unfit of string  (** It cannot be written: the log or a reply could not hold it. *)
  | `Invalid_result of string  (** Not an answer to what was asked. *)
  | Addon_records.Log.error
]

val shown : t -> (shown, [> Addon_records.Log.error ]) result
val export : t -> int option -> (string option, [> error ]) result
(** The log file of this campaign, or of the last one. [None] before the first. *)

(** {1 The screen} *)

type screened = private {
  now : shown;
  every : Trpg_tally.t list;  (** Every campaign, newest first. *)
  lines : Trpg_log.line list;  (** Of the last campaign. *)
}

val screened : t -> (screened, [> Addon_records.Log.error ]) result
val ended_lines : t -> int -> (Trpg_log.line list, [> Addon_records.Log.error ]) result
(** Of a campaign below the last one. *)

(** {1 Writing}

    [Ok] holds the write and the table after it, and nothing is on disk yet.
    {!write} does not measure it again, so nothing else may be written in
    between: the worker takes one call at a time. *)

type ready = private { events : Trpg_event.t list; after : shown }

type opening = {
  asked_as : string;
  premise : string;
  goal : string;
  ruleset : string;  (** By its name in the package. *)
  follows : Trpg_ending.next;
  language : string;
  theme : string;
  party : Trpg_play.sitter list;
  pictures : bool;
}

val opens : t -> opening -> seed:int -> at:float -> (ready, [> error ]) result
(** [seed]: what the dice of the campaign come from. It has to be drawn, and
    not worked out from the call: who plays knows the words that opened the
    campaign, and would know every roll beforehand. It has to be long too:
    the scores and the dice that come from it are shown. *)

val closes : t -> ?round:int -> at:float -> unit -> (ready, [> error ]) result
val sits : t -> Trpg_play.sitter -> at:float -> (ready, [> error ]) result
val follows : t -> Trpg_ending.next -> at:float -> (ready, [> error ]) result
val stops : t -> at:float -> (ready, [> error ]) result

val write : ?writes:Addon_records.Writes.t -> t -> ready -> (unit, [> error ]) result
(** Syncs the write that it follows from, and appends it. *)

(** {1 The host} *)

val listing : t -> (Yojson.Safe.t list, [> error ]) result
(** What the host is asked, in the order it works through. *)

val deliver : t -> request_id:string -> Yojson.Safe.t -> at:float -> (bool, [> error ]) result
(** Writes what the answer comes to. [false] when nothing listed has this id:
    the request was superseded. *)
