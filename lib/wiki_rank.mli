(** Which wiki pages match a query, and in what order. Pure: nothing is read
    from disk here. The Keeper's search ({!Tool_wiki}) and the dashboard's
    ({!Wiki_search}) both ask {!rank_matches}.

    A page matches by substring containment. The score only orders the pages
    that matched, so a page that is mostly about the query comes before one
    that mentions it once.

    The score is Okapi BM25 (Robertson and Zaragoza, "The Probabilistic
    Relevance Framework: BM25 and Beyond", 2009) over the pages of one wiki. It
    is computed on the spot from the texts it is given. There is no stored
    index, so nothing can disagree with the pages.

    Words are cut without a dictionary. A run of ASCII letters and digits is one
    word, lowercased. A run of other letters, Hangul among them, becomes
    two-character pieces, so a two-character Korean word is a term of its own
    and a suffix such as the particle in "박자가" does not hide its stem. *)

val terms : string -> string list
(** [terms text] is the words of [text] in reading order, repeats kept. It is
    total: bytes that are not valid UTF-8 separate words and are dropped. A run
    of one non-ASCII letter is that letter; a longer run is each pair of
    neighbouring letters. Punctuation and spaces, ASCII or not, separate. *)

val scores : query:string -> string list -> float list
(** [scores ~query texts] is one BM25 score per text, in the order of [texts].
    The texts are the whole corpus: document frequency and average length are
    taken over them. A text holding none of the query's terms scores [0.0], and
    so does every text when the query has no term or the corpus has no word.
    Higher is closer. *)

type tier =
  | Whole_query  (** The page holds the whole query as one run of text. *)
  | Every_term
  (** The page holds every whitespace-separated word of the query, anywhere. *)
[@@deriving enumerate]

val search_text : Wiki_page.frontmatter -> body:string -> string
(** What a search reads of a page: title, summary, tags and body. The author,
    source, dates and revision describe the page and not its subject, so a
    search for an account name does not find every page that account wrote. *)

val rank_matches : query:string -> ('page * string) list -> ('page * tier * float) list
(** The pages whose text matches [query], best first, each with its score:
    {!Whole_query} before {!Every_term}, and inside a group the closest page
    first. Pages of equal score keep the order given. The scores are taken over
    every page given, not only the matches, so a word found in nearly every
    page weighs little. *)
