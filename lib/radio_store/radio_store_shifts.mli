(** Who holds which programme of a channel. [Radio_shifts_laws] says what may
    be booked and changed. *)

type kept = {
  shift : Radio_shifts_laws.shift;
  booking : string option;
      (** The shift that somebody booked. The timetable makes shifts too, and
          those have none. *)
  breaks_delivered : int;
  missed_breaks : int;
  last_checkin_at : float option;
  created_at : float;
  updated_at : float;
}

val status_to_string : Radio_shifts_laws.status -> string
val status_of_string : string -> Radio_shifts_laws.status option

val a_note : string -> (string, string) result
(** One line for whoever reads the shift. *)

val shift :
  channel:string -> start:int -> until:int -> title:string -> host:string ->
  status:Radio_shifts_laws.status -> roster:bool -> note:string -> (Radio_shifts_laws.shift, string) result
(** What somebody asks for. It gets its id when it is booked. Without a title it
    has the name of its channel. *)

(** {1 Changes} *)

type booking = private { kept : kept; written : bool }

val book_with_effect :
  Radio_store_database.writing -> Radio_shifts_laws.shift -> continues:bool -> at:float -> (booking, string) result
(** [written] records whether this transaction assigned or confirmed the
    shift. A known booking returns the existing record without writing. *)

val book :
  Radio_store_database.writing -> Radio_shifts_laws.shift -> continues:bool -> at:float -> (kept, string) result
(** Gives the shift its place, in the stead of the one that has it now. A
    confirmation or a new note leaves the id and the counts as they are.
    [continues] is for a shift that takes over what the timetable had. *)

val move :
  Radio_store_database.writing -> string -> Radio_shifts_laws.status -> by:string option -> note:string option ->
  at:float -> (kept, string) result
(** [by] is the presenter who asks, or [None] when the station does. *)

val complete : Radio_store_database.writing -> channel:string -> now:float -> (int, string) result
(** Ends the held shifts of a channel that are over. *)

val observe : Radio_store_database.writing -> string -> programme:string -> now:float -> (unit, string) result
(** The clock has this programme on the air for this shift. *)

val close_channel : Radio_store_database.writing -> string -> now:float -> (unit, string) result
(** The channel leaves the air: what was said until now belongs to no later
    programme. *)

(** {1 Questions} *)

val find : Radio_store_database.t -> string -> (kept option, string) result
val at_place : Radio_store_database.t -> channel:string -> start:int -> (kept option, string) result

val retained : Radio_store_database.t -> channel:string -> since:float -> through:float -> (kept list, string) result
(** Bookings of this channel that intersect the retained interval. *)

val coming : Radio_store_database.t -> channel:string -> now:float -> (kept list, string) result
(** The next 100 that are not over, the first one first. *)

val outstanding : Radio_store_database.t -> now:float -> (kept list, string) result

val ended : Radio_store_database.t -> channel:string -> at:float -> (kept list, string) result
(** The shifts completed at this instant that the clock had on the air. *)

val on_duty : Radio_store_database.t -> host:string -> now:float -> (kept option, string) result

val on_air_channels : Radio_store_database.t -> (string list, string) result
(** A shift that is over is among them until it was completed. *)

val in_the_way :
  Radio_store_database.t -> ?among:(Radio_shifts_laws.shift -> bool) -> host:string -> channel:string ->
  start:int -> until:int -> unit -> (Radio_shifts_laws.shift option, string) result
(** What keeps a presenter from holding these hours of this channel. *)

val held_by : Radio_store_database.t -> kept -> string -> at:float -> planned:bool -> (bool, string) result
(** Whether this presenter held the shift at an instant. With [planned] a shift
    of the timetable may be older than its record. *)

val released_by : Radio_store_database.t -> Radio_shifts_laws.shift -> string -> (bool, string) result

val before : Radio_store_database.t -> Radio_shifts_laws.shift -> (Radio_shifts_laws.shift list, string) result
(** What the place of this shift was before, the latest first. Notes are not
    kept. *)

val hours : Radio_store_database.t -> Radio_shifts_laws.shift -> (Radio_shifts_laws.shift list, string) result
(** The shifts of the same presenter, on every channel, that meet this one. *)

val programme : Radio_store_database.t -> string -> (string option, string) result
(** The last programme that was on the air for a shift. *)
