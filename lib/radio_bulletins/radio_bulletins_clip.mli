(** A recorded report that every listener of a channel can hear. *)

type t = {
  title : string;
  words : string;  (** All that is said in it. *)
  file : Radio_sounds.Voice.t;
  seconds : float;
  from : float;  (** The report holds from this instant on, *)
  until : float;  (** and is out of date at this one. *)
}

val fits : t -> now:float -> room:float option -> bool
(** Whether it can start now: it is over while the report still holds, and within
    the seconds that are left before whatever comes next. *)

val may_start : t -> folder:string -> now:float -> room:float option -> bool
(** {!fits}, and the recording is still in the folder. *)
