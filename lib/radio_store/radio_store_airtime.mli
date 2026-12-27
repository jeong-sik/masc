(** The last recorded opening of a shift, even when a later assignment
    has the same programme, hours and presenter. *)

type observation = private {
  seq : int;
  programme : string;
  observed : float;
  after : int option;
  through : int option;
}

val observation :
  Radio_store_database.t -> Radio_store_shifts.kept -> (observation option, string) result

val archive :
  Radio_store_database.t -> Radio_store_shifts.kept -> observation -> (Radio_store_aired.span option, string) result
(** No private attribution across an uncertain replacement or a missing
    end boundary. Supply the observation of this shift. *)

val previous : Radio_store_database.t -> Radio_store_shifts.kept -> (string option, string) result
(** The same host's last completed and observed assignment on this channel. *)
