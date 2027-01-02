(** Private station requests to the background song researcher. *)

val protocol : Yojson.Safe.t
(** The greeting before the first request. *)

val answer :
  Radio_store.Database.t -> Radio_search_lookups.t -> now:float -> string -> Yojson.Safe.t
(** Answer a single JSON request using the queue of the running researcher.
    [search] accepts repeated IDs and empty lists. It submits known tracks
    in request order only after the station snapshot commits.
    [card] returns JSON null for a valid but unknown track ID.
    [recent] returns cards that still match the station's on-air credits.
    An invalid frame is refused in full before any lookup or request.
    No request writes notes or waits for a remote service. *)
