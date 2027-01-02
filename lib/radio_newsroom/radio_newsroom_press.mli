(** Publisher material in the station's active reading transaction. *)

type overview = private { pending : int; news : Yojson.Safe.t }

val overview :
  Radio_newsroom_desk.t -> Radio_store.Database.t -> Radio_store.Clock.context ->
  actor:string option -> current:bool -> feeds:Radio_store.Story.feeds -> outputs:string list ->
  (overview, string) result
(** For the status of a participant already admitted to the station.
    The active presenter and the newsroom see leads. Only the newsroom
    and the authenticated operator see the editor's line. A missing feed
    read preserves the last credit but cannot supply a recommendation.
    [None] as actor means the operator. *)

type request

val request : Radio_store.Fields.fields -> (request, Radio_store.Command.trouble) result
(** A [headlines], [leads] or [lookup] call. A source address identifies
    an existing lead. It is never fetched or verified by this operation. *)

val read :
  Radio_store.Database.t -> Radio_station.Config.t -> actor:string option -> current:bool ->
  feeds:Radio_store.Story.feeds -> at:float -> request -> (Yojson.Safe.t, Radio_store.Command.trouble) result
(** Supply the resolved station, including temporary channels, and the
    same feed selection throughout this read. A continuation names the
    complete edition, including the headlines on the other pages. *)
