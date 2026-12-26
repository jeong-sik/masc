(** The items of an RSS 2.0 feed, as the publishers of news and of podcasts
    write them. *)

val without_mark : string -> string
(** A text without the byte order mark that a file may start with. *)

val items : string -> (Markup_document.t list, string) result
(** Of a UTF-8 text without that mark, in the order of the feed. Refused when the text declares
    entities or a document type, or is not one [rss] element with a [channel]. *)

val field : ?namespace:string -> string -> Markup_document.t -> string
(** The text at the start of the first element of this name in an item, before
    any element inside it. Empty when there is none. *)

val attribute : string -> of_:string -> Markup_document.t -> string option
(** [attribute "url" ~of_:"enclosure" item], of the first element of that name. *)

val date : Markup_document.t -> string
(** The [pubDate] of an item as it is written. Empty when there is none. *)
