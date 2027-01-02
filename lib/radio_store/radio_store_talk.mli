(** What presenters and guests said to each other, or are about to say.
    [Radio_panel_laws] says what may go on the air and what was heard. *)

module Laws = Radio_panel_laws

type kept := Radio_store_ask.kept

val close : Radio_store_database.writing -> channel:string -> (unit, string) result
(** Nobody has the floor, and no decision that came before counts any more. *)

val stopped_at : Radio_store_database.t -> channel:string -> (float option, string) result
(** When the channel was stopped, while nothing has started since. *)

(** {1 What may go on the air} *)

val introduction : Radio_store_database.t -> string -> (string option, string) result
(** The recorded introduction linked to a particular queued song. *)

val context_holds : Radio_store_database.t -> string -> now:float -> (bool, string) result
(** Whether what a piece builds on is still there. An answer builds on what its
    question does, and a song on what its introduction does. *)

val reply_may_air : Radio_store_database.t -> string -> starting:bool -> now:float -> (bool, string) result

val sources_stand : Radio_store_database.t -> string list -> now:float -> (bool, string) result
(** A missing or retired answer is [Ok false]. A failed read is [Error]. *)

val check_sources : Radio_store_database.t -> string list -> now:float -> (unit, string) result
(** Refuses when a prepared answer that another builds on is gone. *)

val attach_sources : Radio_store_database.writing -> reply:string -> string list -> (unit, string) result

(** {1 Who has the floor} *)

val floor : Radio_store_database.t -> channel:string -> programme:string -> (kept option, string) result
(** The answer that plays, or after which the presenter has not spoken yet. *)

val leave_floor : Radio_store_database.writing -> channel:string -> programme:string option -> (unit, string) result
(** Forgets the answer that has the floor when it is of another programme. *)

val hands_back :
  Radio_store_database.t -> channel:string -> thread:string -> ask:string -> ?reply:string -> now:float -> unit ->
  (bool, string) result
(** Whether the presenter may turn from this very answer to a song. *)

(** {1 A song between two questions} *)

val answer_before : Radio_store_database.t -> kept -> programme:string -> now:float -> (float option, string) result
(** When the answer to the question before this one ended. *)

val last_track : Radio_store_database.t -> channel:string -> (string option, string) result
(** The stored start of the last track. A clock rollback alone does
    not change its identity. *)

val note_song : Radio_store_database.writing -> kept -> programme:string -> (unit, string) result
(** Notes the last song when this question takes the conversation up again
    after it. It belongs in the transaction that asks. *)

val after_song : Radio_store_database.t -> string -> (bool, string) result
(** Whether such a song was noted and was not dropped. *)

(** {1 What was said} *)

val said_before :
  Radio_store_database.t -> channel:string -> thread:string -> Laws.draft -> (kept option, string) result
(** The last exchange, heard to the end, that a draft repeats. *)

val opening :
  Radio_store_database.t -> channel:string -> thread:string -> told:string list -> (kept option, string) result
(** The first exchange, when it was heard to the end and the reader does not
    have both of its pieces ([told]). *)

val latest_turn : Radio_store_database.t -> string -> (kept option, string) result

type closure = private { channel : string; stopped : int; closed : int }

val closure : Radio_store_database.t -> channel:string -> now:float -> (closure, string) result
val since_close : Radio_store_database.t -> closure -> thread:string -> (bool, string) result
(** Did this conversation open after the last effective stop? The
    admission number of the opening question controls this decision. *)

val continuing :
  Radio_store_database.t -> channel:string -> thread:string -> now:float ->
  matches:(Radio_store_piece.kept -> (bool, string) result) -> (kept option, string) result
(** The latest invitation still in this programme. The first question
    must have been admitted after all channel closures effective now.
    Read the current programme and run this whole call inside the
    same [Database.snapshot] or [Database.transaction]. For both
    the latest question and any named reply, [matches] checks the
    current assignment, queue expiry, script clearance and preceding
    panel context, including source review when required. *)

val participants : Radio_store_database.t -> thread:string -> invitation:string -> (string list, string) result
(** The presenters and guests that were heard, and those of the invitation. *)

(** {1 For the presenter} *)

val decided_early :
  Radio_store_database.t -> channel:string -> host:string -> programme:string -> ?ask:string -> now:float -> unit ->
  ((kept * Laws.decision) list, string) result
(** The decisions on questions that nobody has heard yet, the last one first.
    There are at most twenty. *)

val callout :
  Radio_store_database.t -> channel:string -> ?host:string -> ?since:float -> unit -> (kept option, string) result
(** The last answer that names another guest, while nothing came of it. *)
