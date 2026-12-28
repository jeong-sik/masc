(** The questions that presenters put to guests on the air, each from the moment
    that it is queued until it has its decision. [Radio_panel_laws] says which
    may still be answered.

    A [cutoff] is the last start of a question that is too old to answer. *)

type kept := Radio_store_ask.kept

(** {1 Asking and deciding} *)

val ask :
  Radio_store_database.writing -> question:string -> guest:string -> prompt:string -> review:bool -> at:float ->
  (kept, string) result
(** A presenter's words invite a guest. [question] is their piece. An offer to
    stand in for a presenter that the guest has not answered ends. *)

type decision =
  | Answers of { reply : string; callout : string option; shared : bool }
      (** [reply] is their piece, and [callout] another guest whom it names. *)
  | Declines of string
  | Withdraws of string
  | Runs_out

val decide : Radio_store_database.writing -> string -> decision -> at:float -> (bool, string) result
(** [false] when there is no such question or it has its decision already. *)

val expire :
  Radio_store_database.writing -> channel:string -> cutoff:float -> at:float -> (kept list, string) result
(** Ends the questions of a channel that were asked too long ago. *)

val close_channel : Radio_store_database.writing -> channel:string -> reason:string -> at:float -> (int, string) result
(** Ends the talk on a channel, and says how many questions were open. *)

val withdraw : Radio_store_database.writing -> string -> reason:string -> at:float -> (unit, string) result
(** Ends one question, if it is open, and tells its guest nothing more of it. *)

val retire_notices : Radio_store_database.writing -> ask:string -> (unit, string) result
(** Only the waiting invitation and reply for this retracted exchange. *)

val withdraw_before : Radio_store_database.writing -> channel:string -> float -> at:float -> (unit, string) result
(** Ends what the programme before this instant asked. *)

val withdraw_unheard : Radio_store_database.writing -> now:float -> (unit, string) result
(** Ends the questions whose piece was dropped after a week in the queue. *)

val expire_piece : Radio_store_database.writing -> string -> now:float -> (unit, string) result
(** Withdraws a question in this piece. If it was an answer, only the notice
    to the presenter is withdrawn. The guest still answered. *)

(** {1 Open questions} *)

val undecided :
  Radio_store_database.t -> ?channel:string -> ?guest:string -> ?host:string -> ?cutoff:float -> unit ->
  (kept list, string) result
(** The oldest first. With [cutoff] only those that a guest can still answer. *)

val inbox :
  Radio_store_database.t -> ?channel:string -> ?guest:string -> cutoff:float -> unit -> (kept list, string) result
(** Those that a guest can still answer: first what is on the air. *)

val answerable :
  Radio_store_database.t -> string -> question:string -> cutoff:float -> (bool, string) result
(** Whether a guest can still answer this question, asked by this piece. *)

val awaits_answer :
  Radio_store_database.t -> channel:string -> programme:string -> cutoff:float -> may_wait:(kept -> bool) ->
  (bool, string) result
(** Whether the channel is kept free for an answer. [may_wait]: the caller still
    means to play this question, which is in the queue. *)

val invitation :
  Radio_store_database.t -> installation:string -> event:string -> guest:string ->
  ((kept * string) option, string) result
(** The question that the host delivered to this guest as [event], and the
    output that it went over. *)
