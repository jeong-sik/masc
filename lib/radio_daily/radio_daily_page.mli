(** The production desk's private, self-contained HTML edition. *)

type output = Local of string list | Archive | Preview
(** [Local days] links to previous editions in the given order and can
    play local recordings. [Archive] is the offline copy in the ZIP.
    [Preview] shows the next day's plan. Dates are ISO calendar dates. *)

type card = {
  channel : string;
  tag : string;
  heading : string;
  caption : string;
  content : string;
  opened : bool;
  audio : string option;
}
(** [channel] lists space-separated channel slugs. [content] is an HTML
    fragment escaped by the book. [audio] is a validated lowercase SHA-256
    digest without a file extension, or [None] for a card with no audio. *)

type tab = {
  name : string;
  title : string;
  help : string;
  cards : card list;
}

type t = {
  day : string;
  station : string;
  timezone : string;
  motto : string;
  timestamp : string;
  stats : (string * int) list;
  tabs : tab list;
}
(** [day] is the edition's ISO date. [timestamp] is the observation time
    formatted in the station's time zone. *)

val render : output -> t -> string
(** Render the tabs and cards in order, escaping every input except the
    preformatted [content] of each card. *)
