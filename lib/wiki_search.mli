(** Full-text search over the wiki's pages.

    GraphQL [Query.wikiSearch] gives {!search_loaded} the pages the index's
    analysis already read. Which of them match, and in what order, is
    {!Wiki_rank.rank_matches}. *)

type snippet =
  { line : int  (** Counted from 1 within the page body. *)
  ; text : string
        (** The line, trimmed. A line over 200 bytes is cut there and ends in
            [...]. *)
  }

type hit =
  { page : Wiki_pages.readable_page
  ; tier : Wiki_rank.tier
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
