(** Full-text search over the wiki's pages.

    GraphQL [Query.wikiSearch] gives {!search_loaded} the pages the index's
    analysis already read. A page matches when its title, summary,
    tags or body holds the whole query ({!Whole_query}) or every word of it
    ({!Every_term}); whole-query hits come first, each group by score. *)

type tier =
  | Whole_query
  | Every_term
[@@deriving enumerate]

type snippet =
  { line : int  (** Counted from 1 within the page body. *)
  ; text : string
        (** The line, trimmed. A line over 200 bytes is cut there and ends in
            [...]. *)
  }

type hit =
  { page : Wiki_pages.readable_page
  ; tier : tier
  ; score : float
  ; snippets : snippet list  (** At most three. *)
  }

type t =
  { query : string  (** The query after trimming. *)
  ; limit : int  (** The page size after clamping to [1 .. 100]. *)
  ; hits : hit list  (** At most [limit], best first. *)
  }

type error = Blank_query

val default_limit : int
(** The page size when the caller names none. *)

val search_loaded : ?limit:int -> query:string -> Wiki_pages.loaded_page list -> (t, error) result
(** Rank pages already loaded by a shared Wiki analysis without reading them
    again, at most [limit] of them. *)
