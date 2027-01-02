(** A [radio_listeners] read. The station and channel share the same UTC
    hours even when their printed local hour repeats. *)

type trouble = Radio_store_command.trouble =
  | Refused of { code : string; reason : string }
  | Failed of string

type request

val request : Yojson.Safe.t -> (request, trouble) result
(** Check the object and its field names. [answer] reads the values only
    at a station that counts listeners. [hours] includes the current hour,
    defaults to 24 and ranges from 1 to 168. [channel] selects the
    per-channel detail, never the station total. *)

val observation :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_store_audience.t -> now:float ->
  (Yojson.Safe.t, string) result
(** Station totals for the host's observation. The caller supplies the current
    tally inside its station snapshot. Return an empty object when counting is
    off and omit the previous hour's figures when that hour has no samples. *)

val answer :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_store_audience.t -> now:float ->
  fits:(Yojson.Safe.t -> bool) -> request -> (Yojson.Safe.t, trouble) result
(** Use a single observation of [now]. The caller owns the transport and
    measures the entire encoded frame with [fits], including any operator
    envelope. The newest whole hours that fit stay. If even one hour cannot
    fit, the full reply is left to the transport's ordinary oversize error.
    No receiver id or receiver-level history is included. *)

val for_participant :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  by:string option -> audience:(unit -> Radio_store_audience.t) ->
  now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) -> Yojson.Safe.t ->
  (Yojson.Safe.t, trouble) result
(** Parse a private request, reload membership and query within one snapshot.
    Only the authenticated host can supply [by]. *)
