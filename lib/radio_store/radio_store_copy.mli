(** What a script says and what belongs to it, as its author handed it in. *)

type recording = {
  track : Radio_station.Track.t;
  artist : string;
  title : string;
  seconds : int;
}

val of_track : Radio_store_tracks.kept -> recording

val matches : Radio_store_tracks.kept -> recording -> bool
(** Same typed id, artist, title and duration as the submission. *)

val in_catalog :
  Radio_store_database.t -> recording -> (Radio_store_tracks.kept option, string) result
(** The matching catalogue row, if still present. *)

(** What a presenter noticed in a line of theirs that was heard. *)
type reflection = {
  heard : string;  (** That piece of the playout. *)
  observation : string;
  change : string;
}

(** A source that the presenter read, and on which day. *)
type checked = {
  publisher : string;
  checked_on : string;
  url : string;
  fact : string;
}

(** A publication. Of all sources only this one may be shared with a guest. *)
type report = {
  publisher : string;
  published_on : string;
  url : string;
  fact : string;
}

type proposal = {
  edition : string;
  curator : string;
}

type offer = {
  proposals : proposal list;
  deadline : int;
}

type song = {
  recording : recording;
  listen_for : string option;
  station_music : bool option;
      (** Whether the station may play something else instead. [None] when the
          presenter did not say. *)
  offer : offer option;  (** The curators who offered this recording. *)
}

type invitation = {
  guest : string;
  question : string option;  (** When it is not simply the words. *)
}

type presenter = {
  song : song option;
  follows : string option;  (** The song that must have played just before. *)
  request : string option;  (** The listener's request that it answers. *)
  thread : string option;
  invites : invitation option;
  report : report option;  (** The one publication that an invited guest sees, too. *)
  checked : checked list;  (** What else the presenter read for these words. For the editor alone. *)
  excerpt : string option;
  continues : string option;  (** The answer that the presenter takes up. *)
  repeats : string option;  (** An earlier question that is much like this one. *)
}

(** What a guest throws in while the presenter still speaks. *)
type aside = {
  says : string;
  at_ms : int;
}

type answer = {
  ask : string;
  in_thread : string;
  callout : string option;
  aside : aside option;
  shared : bool;  (** The guest lets the editor read it beside the next question. *)
  sources : string list;
}

type origin =
  | Of_the_desk of { id : string; edition : string option }  (** A story of the newsroom. *)
  | Private of { created_at : float }  (** Only this script has it. *)

type story = {
  origin : origin;
  channel : string;
  title : string;
  kind : Radio_news_laws.kind;
  author : string;
  priority : int;
}

type t =
  | Presents of { words : string; reflection : reflection option; note : string option; about : presenter }
  | Answers of { words : string option; reflection : reflection option; note : string option; about : answer }
      (** [words]: [None] once the guest took them back. *)
  | Reads of { words : string; note : string option; story : story }

val words : t -> string option

val note : t -> string option
(** What its author tells whoever judges it, such as why music belongs here
    or what changed since the last revision. Never aired. *)

(** {1 What a presenter's script has. Others have none of it.} *)

val song : t -> song option
val request : t -> string option
val follows : t -> string option

val report : t -> report option
(** Only the publication for a panel. Never a presenter's private source. *)

val cites : presenter -> bool
(** Whether somebody has to compare the words with a source. *)

val sources : t -> string list
(** The addresses of all that it cites, of whichever kind, each of them once. *)

val excerpt : t -> string option

val guest : t -> invitation option
(** Includes an opening question, before a conversation has an id. *)

val thread : t -> string option
(** The conversation already named in a question, answer or return. *)

val invitation : t -> (string * invitation) option
(** Only a question within an existing conversation, and whom it asks. *)

(** {1 The news} *)

val story : t -> story option

val desk_story : t -> string option
(** The story of the newsroom that it reads. *)

(** {1 In the records} *)

val recording_json : recording -> Yojson.Safe.t
val recording_of : Radio_store_fields.fields -> (recording, string) result
val reflection_json : reflection -> Yojson.Safe.t
val aside_of : Radio_store_fields.fields -> (aside, string) result
val reflection_of : Radio_store_fields.fields -> (reflection, string) result
val offer_of_json : Yojson.Safe.t -> (offer, string) result
val references_of : Radio_store_fields.fields -> (report option * checked list option, string) result
(** [None] when the field is absent, and a list of sources can be empty. *)

val report_to_json : report -> Yojson.Safe.t
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result

val written : t -> (string, string) result
val of_string : string -> (t, string) result
