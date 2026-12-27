(** The stories of the newsroom: bulletins, spots, pitches and notes, written at
    the station or taken from a publisher's feed. *)

module Laws = Radio_news_laws

type feeds = (string * string list) list option
(** The feeds that each channel takes. A channel that is not named takes none.
    [None] when the settings cannot be read: then every story keeps its feed. *)

type source = {
  credit : Laws.credit;
  url : string;
  published_at : float;
  verified_at : float option;  (** When a presenter had read it. *)
}

val source_columns : string -> string
val source_at : Addon_database.row -> int -> (source option, string) result
(** The columns for one [news_sources] alias and their reader. *)

type kept = {
  id : string;
  channel : string;
  kind : Laws.kind;
  author : string;
  title : string;
  body : string;
  spoken : string option;  (** The words for the air. *)
  priority : int;
  state : Laws.state;
  handled_by : string option;
  piece : string option;  (** Its piece in the playout. *)
  created_at : float;
  updated_at : float;
  source : source option;  (** As it was when a newer edition replaced the story. *)
  others : Laws.credit list;  (** The other feeds that brought it. *)
  replaces : string option;
  replaced_by : string option;
}

val kinds : Laws.kind list
val kind_to_string : Laws.kind -> string
val states : Laws.state list
val state_to_string : Laws.state -> string

(** {1 Questions} *)

val found :
  Radio_store_database.t -> string -> ?order:string -> Addon_database.value list -> (kept list, string) result
(** The stories for which this condition on [newsroom_items n] and their
    [news_sources s] holds. *)

val open_ : string
(** Such a condition: nothing has ended the story yet. *)

val find : Radio_store_database.t -> string -> (kept option, string) result

val on_piece : Radio_store_database.t -> string -> (kept option, string) result
(** The story that this piece of the playout reads. *)

val on_pieces : Radio_store_database.t -> string list -> ((string * source option) list, string) result
(** Every piece linked to a story, in story order. The source is present
    only for aired news whose source was verified. *)

val heard_source : Radio_store_database.t -> string -> (source option, string) result
(** The source to name while this piece plays: a presenter has read it. *)

val feeds_of : feeds -> string -> string list option
(** The feeds of one channel. *)

val law : kept -> Laws.story

val now : at:float -> feeds:feeds -> kept -> kept
(** With the feed that gets the credit now, and as expired or dismissed when it
    may not be used any more, though the records do not say so yet. *)

val list :
  Radio_store_database.t -> ?channel:string -> ?kind:Laws.kind -> ?state:Laws.state -> at:float -> feeds:feeds ->
  unit -> (kept list, string) result
(** As they are {!now}. The most urgent first, then the newest. *)

val deadline : kept -> float option
(** When a bulletin gets too old. *)

val lasts : int
(** How long a bulletin without a source may be used, in the parts of
    {!Radio_store_instant}. *)

val edition : kept -> (string option, string) result
(** Names what a presenter has read: another headline, address or date is
    another edition. Only for a story with a source. *)

(** {1 Changes} *)

type cancels = Radio_store_database.writing -> string -> (unit, string) result
(** Takes a piece off the playout, or the script of a story off the desk. *)

val add :
  Radio_store_database.writing -> channel:string -> kind:Laws.kind -> author:string -> title:string -> body:string ->
  ?spoken:string -> priority:int -> ?state:Laws.state -> ?by:string -> ?piece:string -> at:float -> unit ->
  (kept, string) result

val becomes : Radio_store_database.writing -> string -> Laws.state -> at:float -> (unit, string) result
(** Only for the changes that a law has allowed. *)

val decide :
  Radio_store_database.writing -> string -> Laws.state -> by:string -> ?piece:string -> ?spoken:string -> at:float ->
  unit -> (bool, string) result
(** What the desk or a presenter makes of a story. [false] when somebody has
    already taken it, or it has ended. *)

val read_out : Radio_store_database.writing -> string -> words:string -> at:float -> (unit, string) result
(** A presenter has read the source and wrote these words. *)

val airs : Radio_store_database.writing -> piece:string -> at:float -> (unit, string) result
(** The piece has started. *)

val expire : Radio_store_database.writing -> cancel:cancels -> piece:string -> at:float -> (unit, string) result
(** The bulletin of this piece got too old in the queue. *)

(** {1 Recommendations of the news editor} *)

type pick = {
  story : string;
  edition : string;
  pick : Laws.pick;
  checked_at : float;
  from : float;
  until : float;
}

val recommend :
  Radio_store_database.writing -> kept -> editor:string option -> at:float -> from:float -> until:float ->
  (unit, string) result

val recommended :
  Radio_store_database.t -> channel:string -> editor:string option -> at:float -> (pick list, string) result
(** For this moment, the latest first. *)

val pick_of : Radio_store_database.t -> string -> (pick option, string) result
