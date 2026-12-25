(** The news feeds that a station may take. The operator picks among them by
    their ids; nobody can add an address. *)

type publisher =
  | Seoul
  | Yonhap
  | Khan
  | Donga

type section =
  | Local
  | Politics
  | World
  | Society
  | Culture
  | Entertainment

type t = private {
  id : string;
  publisher : publisher;
  credit : string;  (** The name to give for its articles. *)
  address : string;
  section : section;
  lifetime : int;  (** An article is news for so many seconds. *)
  campaign : string;  (** What the feed adds to the address of an article. *)
}

val all : t list
val find : string -> t option
val section_to_string : section -> string

val is_article : publisher -> string -> bool
(** Whether this is the address of an article. No other page is read. *)

val page_title : publisher -> string -> string
(** The headline in the title of an article's page. *)
