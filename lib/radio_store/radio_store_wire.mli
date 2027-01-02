(** The articles of the publishers' feeds, as leads for the newsroom. One address
    has one lead, however many feeds bring it. *)

type copy = {
  feed : string;
  publisher : string;
  title : string;
  published_at : float;
  expires_at : float;
}
(** An article as one feed brings it. *)

type outcome = {
  fresh : string option;  (** The new story, which nobody has seen yet. *)
  disputed : bool;  (** The copies differ, or one of them is out of date. *)
}

val take :
  Radio_store_database.writing -> channel:string -> url:string -> copy list -> at:float -> on_air:bool ->
  complete:bool -> cancel:Radio_store_story.cancels -> withdraw:Radio_store_story.cancels -> (outcome, string) result
(** All copies of one address, from one reading of the channel's feeds.
    [on_air]: a programme is on. [complete]: every feed answered. A story that
    leaves the desk is archived with its source. [cancel] gets its piece, and
    [withdraw] gets the story itself, for the script that reads it. *)

val follow :
  Radio_store_database.writing -> (string * string list) list -> at:float -> cancel:Radio_store_story.cancels ->
  (unit, string) result
(** The channels take these feeds from now on. A story keeps its credit, gets
    that of another feed, or is dismissed. *)

val retire :
  Radio_store_database.writing -> Radio_store_story.feeds -> at:float -> cancel:Radio_store_story.cancels ->
  (unit, string) result
(** Expires the bulletins that got too old and that no other feed covers. *)

(** {1 Leads for the desk}
    Undecided stories of a channel's feeds that may be used now, with the feed
    that gets the credit. The newest first. *)

val citation : Radio_store_story.source -> Radio_store_fields.fields
(** The publisher, source, address and dates of the lead. *)

val written_source : Radio_store_story.source -> Yojson.Safe.t
(** The citation with its verification time. *)

val review : Radio_store_story.pick -> until:float -> Radio_store_fields.fields
(** Editor and dates, without the edition token or private copy. *)

val leads :
  Radio_store_database.t -> channel:string -> at:float -> string list option ->
  (Radio_store_story.kept list, string) result
(** Of these feeds, or of all when the settings cannot be read. *)

type lookup = No_lead | Off_feed | Active of Radio_store_story.kept

val lookup :
  Radio_store_database.t -> channel:string -> url:string -> at:float -> string list -> (lookup, string) result
(** The open story for this exact channel and address. [Off_feed] means
    it has no current credit among the selected feeds at this instant. *)

val by_deadline :
  Radio_store_database.t -> channel:string -> state:Radio_news_laws.state -> at:float -> string list option ->
  (Radio_store_story.kept list, string) result
(** The first to get too old comes first. *)

val by_feed :
  Radio_store_database.t -> channel:string -> at:float -> string list ->
  (Radio_store_story.kept list, string) result
(** At most one of each feed. *)
