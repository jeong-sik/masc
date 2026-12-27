(** A passage of a publisher's video that a programme's team wants to play. The
    team has read the publisher's own transcript of it, and another source. The
    station keeps the addresses of the articles and never opens them. *)

(** {1 Whose videos the station may play} *)

type publisher = {
  channel_url : string;  (** The channel on YouTube that has its videos. *)
  credit : string;
}

type rights = {
  publishers : (string * publisher) list;  (** By the host that its transcripts are on. *)
  for_listeners : bool;  (** Whether a listener may open the video, too. *)
}

val none : rights

val rights : file:string -> (rights, string) result
(** What [report-sources.json] says. Without the file there are {!none}. *)

(** {1 A passage} *)

type t = private {
  video : string;  (** Its id on YouTube. *)
  transcript_url : string;
  corroboration_url : string;  (** The other source. *)
  published_on : string;
  before : string;  (** What is said before the passage, in the team's own words. *)
  passage : string;
  after : string;
  start_ms : int;
  end_ms : int;
  duration_ms : int;  (** Of the whole video. *)
  publisher : publisher;
  for_listeners : bool;
}

type refusal =
  | Unreadable of string
  | Not_a_passage  (** It has no length, is all of the video, or goes past its end. *)
  | Not_published_yet
  | Not_an_article of string  (** The field that has another kind of address. *)
  | Only_one_source
  | Unknown_publisher
  | On_another_channel

type request
(** A passage of which nobody knows yet whether the publisher's channel has the
    video. *)

val request : rights -> today:Radio_store_date.t -> Yojson.Safe.t -> (request, refusal) result
val video : request -> string

val confirmed : request -> channel:string option -> (t, refusal) result
(** [channel]: the address of the channel that YouTube names for the video. *)

val still_allowed : rights -> t -> bool

(** {1 In the records} *)

val fields : t -> Radio_store_fields.fields
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
