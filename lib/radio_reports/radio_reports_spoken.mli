(** Numbers and times as a presenter says them in Korean. *)

val number : int -> string
(** From 0 to 100. *)

val tenths : int -> string
(** [253] is 25.3. Below 1000. *)

(** {1 The clock in Korea} *)

val zone : int
(** Its seconds east of UTC. *)

type time = {
  hour : int;
  minute : int;
}

val time : int -> time
(** At this whole second since the epoch. *)

val hour : time -> string
(** Without the minutes. *)

val hour_and_minute : time -> string
