(** A wiki page as the shared routes show it (RFC
    accounts-read-a-running-installation 3.3).

    A [t] exists only for a page the operator chose, and its JSON forms hold the
    columns the shared routes show and no others: [source], [author],
    [created], the updated date, backlinks, link lists and lint findings cannot
    reach a response. *)

type t

val selected : Share_config.t -> slug:string -> bool
(** The one decision about a page: [slug] is in {!Share_config.wiki_pages}. *)

type refusal =
  | Not_chosen
  | Unreadable of Wiki_page.frontmatter_error

val of_file : Share_config.t -> slug:string -> raw:string -> (t, refusal) result
(** The page that the file [<slug>.md] with content [raw] holds. [Not_chosen]
    unless {!selected}, without reading [raw]. *)

val slug : t -> string
val title : t -> string
val summary : t -> string
val tags : t -> string list
val body : t -> string

val media_refs : t -> string list
(** The attachment digests the page embeds, as {!Wiki_link.page_media_refs}
    reads them. *)

val row_fields : t -> (string * Yojson.Safe.t) list
(** [slug], [title], [summary], [revision] and [tags]: a row of the list, and
    the start of a search result. *)

val to_yojson : t -> Yojson.Safe.t
(** One page: [slug], [sha256] of the file, [body_markdown], [frontmatter] with
    [title], [revision] and [tags], and [media_refs]
    ({!Wiki_link.page_media_refs}). *)

val tag_counts : t list -> (string * int) list
(** How many times the tags of the given pages name each tag, most first and
    then by name. *)
