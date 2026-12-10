(** Full-text search over the wiki's pages.

    The route [GET /api/v1/wiki/search] and the GraphQL field
    [Query.wikiSearch] both answer from {!search}, so the two cannot rank or
    cut the same query differently. A page matches when its title, summary,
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

type error =
  | Blank_query
  | Pages_unavailable of string

val default_limit : int
(** The page size when the caller names none. *)

val search : ?limit:int -> base_path:string -> query:string -> unit -> (t, error) result
(** [search ~base_path ~query ()] ranks the pages for [query]. A page whose
    header does not read is matched by its file name only and never appears in
    {!t.hits}. *)

val to_json : t -> Yojson.Safe.t
(** The [data] body of the route's answer. *)
