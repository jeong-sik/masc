(** What a programme's music editor has found out about its songs. Every source
    names a page. The station keeps the pages' addresses and never opens them. *)

(** {1 Sources} *)

type page = {
  artist : string;
  title : string;
  publisher : string;
  fact : string;
  url : string;
}

type period = Daily | Weekly | Monthly

type rank = {
  dated : string;  (** The day, or the month of a monthly chart. *)
  market : string;
  period : period;
  rank : int;
}

type sources = private {
  chart : (page * rank) option;  (** A song in the charts now. *)
  archive_chart : (page * rank) option;  (** One of the month that the programme looks back at. *)
  album_chart : (page * rank) option;
  archive_album_chart : (page * rank) option;
  discovery : (page * string) option;  (** Another song, and why to listen to it. *)
  comparison : (page * string) option;  (** Another recording of the song, and how it compares. *)
  review : (page * string) option;  (** With its date. *)
}

val sources : Yojson.Safe.t -> (sources option, string) result
(** What an editor sends. [None] when it is empty, which calls the work off. *)

(** {1 The months that they are from} *)

type window = {
  broadcast_month : string;
  archive_month : string;  (** The same month so many years earlier. *)
  years_ago : int;
}

val usual_years_ago : int

val window : Iana_zone.t -> start:int -> years_ago:int -> (window, string) result
(** Of the programme that starts then. *)

val from_the_archive : window -> sources -> bool
(** Whether the archive charts are of the month that the programme looks back at. *)

(** {1 With the notes of a programme} *)

type check = private {
  still_working : bool;
  note : string;  (** What is left to check, or what the editor could not confirm. *)
}

val check : Yojson.Safe.t -> (check, string) result

type t = {
  author : string;
  prepared_at : float;
  window : window;
  sources : sources;
  check : check option;
}

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
