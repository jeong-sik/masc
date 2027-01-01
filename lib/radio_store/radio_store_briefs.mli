(** What a programme's team has prepared for its presenter. [Radio_briefs_laws]
    says whose notes count and what a new version changes. Nothing of it goes on
    the air by itself. *)

(** {1 One occurrence of a programme} *)

type slot = private {
  channel : string;
  start : int;
  past : int;
  name : string;  (** Of the programme, its hours and its presenter together. *)
  alone : bool;  (** The presenter has no guests. *)
}

val slot :
  Radio_station.Config.t -> channel:string -> Radio_station.Schedule.occurrence -> host:string ->
  booking:string option -> (slot, string) result
(** [booking]: the one by which somebody else than its usual presenter has it. *)

(** {1 Notes} *)

type note = {
  number : int;  (** Of its version. *)
  author : string;
  written_at : float;
  words : string;
  songs_first : int;  (** So many songs come before the presenter's story. *)
  research : Radio_store_research.t option;
  excerpt : Radio_store_excerpt.t option;
}

type notes = {
  last : int;  (** The last version of the hour, for whatever programme. *)
  now : note option;
}

val versions : Radio_store_database.t -> slot -> (Radio_briefs_laws.version list, string) result
(** All of the hour, the newest first. *)

val notes : Radio_store_database.t -> slot -> (notes, string) result

type passage = private { id : string; prepared_by : string; item : Radio_store_excerpt.t }

val passage : slot -> rights:Radio_store_excerpt.rights option -> note -> (passage option, string) result
(** Only a passage allowed by the current rights. Resolve the assigned
    programme and the latest note before calling. *)

val passage_json : passage -> Yojson.Safe.t

val preparation :
  slot -> rights:Radio_store_excerpt.rights option -> notes -> (Yojson.Safe.t option, string) result
(** The current notes of the selected occurrence. A passage requires
    its publisher and playback rights to be valid at the time of reading. *)

val excerpt_id : slot -> note -> Radio_store_excerpt.t -> (string, string) result
(** A script names the excerpt that it introduces by this. *)

val window : Iana_zone.t -> slot -> notes -> years_ago:int option -> (Radio_store_research.window, string) result
(** The months of its charts. Without [years_ago] as many years back as before. *)

(** {1 Saving} *)

(** The music editor who was asked for the programme that comes next. *)
type asked = {
  editor : string;
  edition : string;  (** Of the request. *)
}

type sources =
  | Unchanged
  | Called_off
  | New of { sources : Radio_store_research.sources; check : Radio_store_research.check option; years_ago : int option }

type edit =
  | Take_back
  | Write of {
      words : string;  (** One line. *)
      songs_first : int option;  (** Without it as before. *)
      sources : sources;
      excerpt : Radio_store_excerpt.t option;  (** Without one the notes have none any more. *)
    }

type refusal =
  | Not_done of string  (** Words, songs or years that cannot be, or the records are in trouble. *)
  | Changed_meanwhile
  | Of_another_month  (** A chart of the archive. *)
  | Guests_wait_for_no_song
  | Not_saved of Radio_briefs_laws.refusal

val revision : Radio_store_database.t -> slot -> notes -> asked option -> (string, string) result
(** Read in the same snapshot as the notes. The revision covers the current
    assignment and the ordered song choices for this occurrence. *)

val save :
  Radio_store_database.writing -> Iana_zone.t -> slot -> asked:asked option -> author:string option ->
  revision:string -> edit -> at:float -> (notes, refusal) result
(** [asked]: when the request was for this very slot. [author]: [None] is the
    operator. A passage of a publisher's video is saved as it is: the caller
    looks at [Radio_store.Excerpt.still_allowed] first. *)
