(** Asking for what a programme still lacks: the music editor of the programme
    that comes next, and the editor of a channel for the plan of its next day.
    Each is asked once, by a signal. *)

(** {1 Music editors} *)

(** A programme that has a music editor who can be reached. *)
type desk = {
  slot : Radio_store_briefs.slot;
  editor : string;
  binding : string;  (** The output that calls the editor. *)
}

val ask_editors :
  Radio_store_database.writing -> (string * desk option list) list -> returns:(string -> string option) -> at:float ->
  (unit, string) result
(** Every channel with its coming programmes, the next one first and [None] for
    one without a music editor. Only the next one's editor is asked. An editor who
    was asked before keeps that request while another programme comes in between. *)

val asked : Radio_store_database.t -> desk -> (Radio_store_briefs.asked option, string) result
(** What the editor of the channel's next programme was asked, as long as nothing
    has settled it. *)

val progress :
  Radio_store_database.t -> desk -> active:bool -> (Radio_briefs_laws.research_status, string) result
(** The next desk's assignment and research in the same edition. [active]
    means that the next desk belongs to the person reading their work. *)

val still_asks :
  Radio_store_database.t -> desk option -> binding:string -> Radio_store_signal.payload -> (bool, string) result
(** Whether a signal of {!ask_editors} is still right, given the next programme. *)

(** {1 The plan of a day} *)

(** The next day of a channel that has an editor who can be reached. *)
type day = private {
  channel : string;
  editor : string;
  first : int;
  past : int;
  id : string;
}

val day : Iana_zone.t -> channel:string -> editor:string -> first:int -> past:int -> (day, string) result

val begin_day : Radio_store_database.writing -> int -> (unit, string) result
(** The station has seen this day begin. It never goes back to an earlier one. *)

val is_ahead : Radio_store_database.t -> day -> heartbeat:float option -> (bool, string) result
(** Whether nothing says that the day has begun: neither {!begin_day}, nor the
    last time that the station was running, nor a presenter on the air. *)

type entry =
  | Prepared
  | Withdrawn
  | Missing of string  (** Whoever fills it names this. *)

val entry : Radio_store_database.t -> day -> Radio_store_briefs.slot -> (entry, string) result

val missing :
  Radio_store_database.t -> day -> Radio_store_briefs.slot list -> (int, string) result
(** Count only missing editions. Reading the plan never acknowledges a call. *)

val ask_for_plan :
  Radio_store_database.writing -> day -> binding:string -> Radio_store_briefs.slot list ->
  returns:(string -> string option) -> at:float -> (unit, string) result
(** Unless every programme of the day has notes, or the editor got this call
    already. The caller asks {!is_ahead} first: this one does not look whether
    the day has begun. *)

val plan_still_asked :
  Radio_store_database.t -> day -> Radio_store_briefs.slot list -> Radio_store_signal.payload -> (bool, string) result
(** Whether a signal of {!ask_for_plan} is still right while the day
    {!is_ahead}. *)
