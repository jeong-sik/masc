(** The wiki index, as the dashboard and the TUI read it.

    The route [GET /api/v1/wiki] and the GraphQL field [Query.wikiIndex] answer
    from {!read}, so the two cannot count, filter or order one wiki differently.
    The page rows, the tag and source tallies and the lint summary are
    computed here; {!Wiki_lint_page.analyse} supplies the pages and findings. *)

type sort_order =
  | Sort_title
  | Sort_updated
  | Sort_rank

val sort_order_of_string : string -> sort_order option

type page_row =
  { slug : string
  ; file : string
  ; title : string
  ; summary : string
  ; source : Wiki_page.wiki_source
  ; author : string
  ; created : string
  ; updated : string
  ; revision : int
  ; tags : string list
  ; backlink_count : int  (** Pages that link or embed this one. *)
  ; outgoing_link_count : int
  ; sources_count : int
  ; hearsay_count : int
  ; sha256 : string
  }

type t =
  { pages_total : int
  ; pages_readable : int
  ; pages_unreadable : int
  ; pages : page_row list  (** After the filter, in the requested order. *)
  ; unreadable_pages : Wiki_pages.unreadable_page list
  ; tags : (string * int) list  (** Most used first; counts every readable page. *)
  ; sources : (string * int) list  (** One row per source, zero included. *)
  ; lint : Wiki_lint_page.t
  }

type error = Unavailable of string  (** The log or the page directory does not read. *)

val of_analysis
  :  base_path:string
  -> ?tag:string
  -> ?source:Wiki_page.wiki_source
  -> ?sort:sort_order
  -> Wiki_lint_page.analysis
  -> t
(** Build an index from pages already loaded and linted. Facets and totals cover
    every readable page; [tag] and [source] narrow only [pages]. *)

val select_pages
  :  ?tag:string
  -> ?source:Wiki_page.wiki_source
  -> ?sort:sort_order
  -> page_row list
  -> page_row list
(** Apply the same filtering and deterministic ordering to rows already read.
    [sort] defaults to {!Sort_title}; slug breaks every ordering tie. *)

val read
  :  ?tag:string
  -> ?source:Wiki_page.wiki_source
  -> ?sort:sort_order
  -> base_path:string
  -> unit
  -> (t, error) result
(** [tag] matches case-insensitively and [source] exactly; both narrow [pages]
    only. [sort] defaults to {!Sort_title}. *)

val to_json : t -> Yojson.Safe.t
(** The body of [GET /api/v1/wiki]. *)
