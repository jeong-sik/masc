(** The station's two listener writes. Read the current settings under the
    writer lock. Signal the sender or publish counts only after commit. *)

type 'a answer = {
  status : int;
  body : Yojson.Safe.t;
  notify : 'a option;
}

type reaction = { channel : string; counts : Yojson.Safe.t; at : float }

val longest_words : int
val longest_link_text : int

val submit :
  Radio_store.Database.t -> now:(unit -> float) ->
  load:(Radio_store.Database.t -> (Radio_station.Config.t, string) result) ->
  warn:(string -> unit) -> outputs:(unit -> string list) ->
  (string * Yojson.Safe.t) list -> unit answer
(** [notify] requests a wake for a newly queued signal. A repeated
    submission returns the first receipt without posting another signal. *)

val react :
  Radio_store.Database.t -> now:(unit -> float) ->
  load:(Radio_store.Database.t -> (Radio_station.Config.t, string) result) ->
  warn:(string -> unit) -> (string * Yojson.Safe.t) list -> reaction answer
(** A click on an old programme returns the new programme's totals.
    Only a counted click carries a notification. *)
