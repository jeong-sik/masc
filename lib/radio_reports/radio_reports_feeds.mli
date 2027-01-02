(** The station selects news feeds by id from the bundled catalogue. *)

type publisher

type date_field = Pub_date | Dc_date

val date_field : publisher -> date_field
(** The field and format the publisher uses for the publication date. *)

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

val catalog : string -> (t list * int, string) result
(** Read a package document in declaration order and return its refresh
    interval in seconds. Validate the preview concurrency and parser limits
    and the strictly increasing positive request, edition and host timeouts.
    This does not register feeds with the station. *)

val all : t list
val refresh_seconds : int

val preview_concurrency : int
(** Maximum concurrent article requests for the station. *)

val preview_limits : Markup_document.html_limits
(** Recovery, CPU and cumulative allocation limits for one article's HTML head. *)

val request_timeout_seconds : int
(** Time allowed for one feed or article page request. *)

val edition_timeout_seconds : int
(** Time allowed to collect an edition across its selected feeds. *)

val find : string -> t option
(** [None] for an id outside the bundled catalogue. *)

val section_to_string : section -> string

val is_article : publisher -> string -> bool
(** Whether this is the address of an article. No other page is read. *)

val page_title : publisher -> string -> string
(** The headline in the title of an article's page. *)
