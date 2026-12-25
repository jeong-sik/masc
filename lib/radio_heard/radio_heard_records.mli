(** What a station heard of the programmes of others: [heard.sqlite3] in its
    state folder. Instants are whole seconds since 1970. *)

type t

type key = { programme : string; episode : string }
(** [programme] is its id in the settings. [episode] is what tells its episodes
    apart: the [guid] of a podcast's feed, or the instant a broadcast began. *)

type about = {
  source : Radio_heard_laws.source;
  publisher : string;
  title : string;  (** Of the programme. *)
  episode_title : string option;
  aired_at : int option;
  page : string;  (** The address that is named as the source on the air. *)
}

val open_ : state:string -> now:int -> chosen:(string -> bool) -> (t, string) result
(** Opens the file in this folder, or makes one that only its owner can read.
    Then settles the episodes that the program before this one left unfinished,
    and calls {!tidy}: a removal that was cut short is undone by SQLite, so the
    words may be there again. [chosen] says whether a programme is still in the
    settings, here and below. [Error] while another program has the file open,
    and for a file of another edition. *)

val close : t -> unit

(** {1 Listening to an episode}
    Each step is on the disk when its function returns. A step that does not
    follow from what is written, or that cannot be written, is an [Error] and
    changes nothing. *)

val known : t -> key -> (Radio_heard_laws.episode option, string) result

val start : t -> now:int -> key -> about -> (unit, string) result
(** Before the recording is fetched. Refused when
    {!Radio_heard_laws.may_start} says no. *)

val hand_over : t -> now:int -> key -> (unit, string) result
(** Before the recording is handed to the transcriber. *)

type answer =
  | Words of { words : string; until : int }  (** They may be kept [until] then. *)
  | No_words of string  (** Why. The recording may have been sent. *)
  | Not_sent of string
      (** Why. There is no recording, or it certainly did not leave this
          computer. *)

val answer : t -> now:int -> chosen:(string -> bool) -> key -> answer -> (unit, string) result
(** Words that come after their time, or for a programme that left the settings
    meanwhile, are not written. *)

val miss : t -> now:int -> key -> about -> (unit, string) result
(** A broadcast that began while nobody listened. *)

(** {1 The words} *)

val tidy : t -> now:int -> chosen:(string -> bool) -> (unit, string) result
(** Removes the words whose time is over or whose programme is not chosen any
    more, with the passages that were taken from them. What the newsroom wrote
    stays. No byte of them is left in the file. *)

val words : t -> now:int -> chosen:(string -> bool) -> key -> (string option, string) result

type verdict =
  | Writes of { piece : string; passage : string }
      (** The piece in the Keeper's own words, and what it rests on, copied from
          the transcript. *)
  | Passes of { why : string }

type refusal =
  | Decided_before
  | No_words_to_decide_on  (** They are gone, or there never were any. *)
  | Not_in_the_transcript  (** The passage. *)
  | Trouble of string  (** With the file. *)

val decide :
  t -> now:int -> chosen:(string -> bool) -> key -> by:string -> verdict -> (unit, refusal) result

(** {1 What became of them} *)

type standing =
  | Under_way
  | Unsent of string  (** Why nothing was sent. *)
  | Missed
  | Without_words of string  (** Why there is no transcript. *)
  | Unanswered of string  (** Why nobody read the answer to what was sent. *)
  | Undecided of { until : int }
  | Lapsed  (** The words went before anybody decided. *)
  | Passed_over of { by : string; at : int; why : string }
  | Written of { by : string; at : int; piece : string }

type entry = { key : key; about : about; noted_at : int; standing : standing }
(** [noted_at] is when it was last fetched, or found to be missed. There is no
    place for the words or a passage, so it can be shown to anybody. *)

val entries : t -> now:int -> chosen:(string -> bool) -> since:int -> (entry list, string) result
(** The latest first. *)
