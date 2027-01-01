(** A station search or a comparison of two searches. All the
    recording lookups use the same country as the request. *)

type request

val request : Yojson.Safe.t -> (request, Radio_store.Command.trouble) result
val channel : request -> string option
val comparing : request -> bool
val check : request -> revision:string -> (unit, Radio_store.Command.trouble) result
(** Check the optional queue revision against the caller's current view. *)

type batch
type t

val collect :
  ?context:Radio_store.Clock.context ->
  Radio_store.Database.t -> Radio_search_services.t -> by:string option ->
  Radio_search_find.station -> request -> (batch, string) result
(** Outside the station transaction. Keep the query and its comparison
    with their results in the order in which the caller asked for them.
    A [request_id] search requires an authorized current presenter context.
    Only the listener's song query is sent to the selected providers. *)

val publish :
  batch -> now:(unit -> float) ->
  authorize:(Radio_store.Database.t -> by:string option -> at:float ->
    (Radio_search_find.station, Radio_store.Command.trouble) result) ->
  (t, Radio_store.Command.trouble) result
(** The caller rechecks membership, channel and queue inside the
    catalogue transaction, before any registrations. *)

val candidates : t -> Radio_station.Track.t list
(** Initial songs to consider for cross-service linking, before
    looking at the sources and whether the links are still fresh. *)

type reply = private {
  fields : Radio_store.Fields.fields;
  notes : Radio_station.Track.t list;
  delivered : unit -> unit;
  (** Call after this complete page has been sent to its controller. *)
}

val read :
  ?context:Radio_store.Clock.context ->
  Radio_store.Database.t -> by:string option -> Radio_search_find.station -> t ->
  airplay:(Radio_station.Track.t list ->
    ((Radio_station.Track.t -> (Yojson.Safe.t, string) result), string) result) ->
  (reply, Radio_store.Command.trouble) result
(** Inside a single authorized snapshot after linking, check identity
    and credits before rendering either page. [airplay] prepares the
    channel's history for both pages together. The response includes
    public provider names but no failure details or local paths.
    [notes] gives the order of credit lookups separately. For a listener
    request, supply a fresh context from the same snapshot. Its primary
    results each carry a distinct [request_choice_id] for the presenter. *)
