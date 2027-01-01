(** Shared string utility functions. *)

val contains_substring : string -> string -> bool
(** [contains_substring haystack needle] returns [true] if [needle]
    appears anywhere inside [haystack].  Returns [true] when [needle]
    is empty. *)

val contains_substring_ci : string -> string -> bool
(** Case-insensitive version of [contains_substring].
    Returns [false] when [needle] is empty, matching the behavior
    of the original per-module [contains_ci] helpers. *)

val string_contains_substring : needle:string -> string -> bool
(** Labeled-arg wrapper around [contains_substring].
    [string_contains_substring ~needle haystack] is equivalent to
    [contains_substring haystack needle]. *)

val query_tokens : string -> string list
(** [query_tokens query] splits a free-text query on ASCII whitespace
    (space, tab, CR, LF) into non-empty tokens. UTF-8 bytes pass
    through opaquely. *)

val contains_query_term_ci : string -> string -> bool
(** Free-text search matching. ASCII alphanumeric terms shorter than the
    trigram tokenizer's three-character minimum require ASCII word
    boundaries, preserving adjacent Korean suffixes. Phrase endpoints obey
    that rule; other terms retain substring matching. *)

val query_token_is_whole_word : string -> bool
(** Whether {!contains_query_term_ci} accepts this token of {!query_tokens}
    only where no ASCII letter or digit touches it. *)

val query_token_boundaries_at : string -> token:string -> at:int -> bool
(** For a token already matched at byte offset [at], check both word
    boundaries as in {!contains_query_term_ci}. This checks no spelling. *)

val find_query_term_ci : string -> string -> int option
(** The byte index of the first match {!contains_query_term_ci} accepts. *)

val query_term_frequency_ci : term:string -> string -> int
(** [query_term_frequency_ci ~term] prepares one counter for many texts.
    It counts matching starts including overlaps, using the boundaries
    of {!find_query_term_ci}, without copying each text. *)

module Memory_term : sig
  (** For memory lookup, an ASCII letter or digit at either end of the
      query must coincide with the edge of an ASCII alphanumeric run.
      This rule is independent of the minimum size of an index token. *)
  val contains_ci : string -> string -> bool
  val frequency_ci : term:string -> string -> int
  val aligned_at : string -> token:string -> at:int -> bool
  (** The spelling already matches. Check just the endpoints. *)

  val needs_boundaries : string -> bool
  val has_interior_ci : term:string -> string -> bool
  (** Whether a literal occurrence would count in a trigram index but
      fail the endpoint rule, even when another occurrence is valid. *)
end

val contains_all_query_terms_ci : string -> string -> bool
(** Like [contains_all_tokens_ci], using [contains_query_term_ci] for each
    whitespace-separated term. *)

val contains_all_tokens_ci : string -> string -> bool
(** [contains_all_tokens_ci haystack query] — token-AND containment:
    every token of [query_tokens query] appears in [haystack] as a
    case-insensitive substring, in any order. A query with no tokens
    yields [false], matching [contains_substring_ci]'s empty-needle
    behavior. *)

val starts_with_ci : prefix:string -> string -> bool
(** [starts_with_ci ~prefix s] is the ASCII case-insensitive variant of
    [String.starts_with]. Performs no allocation; lowercases each byte
    of [prefix] and [s] inline during the compare. Returns [true] when
    [prefix] is empty. *)

val equals_ci : string -> string -> bool
(** [equals_ci a b] is the ASCII case-insensitive equality. Performs
    no allocation; equivalent to [String.lowercase_ascii a =
    String.lowercase_ascii b] but short-circuits on length mismatch and
    first differing byte. Hot for HTTP header / case-insensitive flag
    lookup. *)

val find_substring : ?pos:int -> string -> string -> int option
(** [find_substring ?pos haystack needle] returns the byte index of the
    first occurrence of [needle] in [haystack] at or after [pos]
    (default 0), or [None] if absent. Empty needle returns [Some pos],
    matching [Re.exec_opt (Re.str "" |> Re.compile)] semantics. Raises
    [Invalid_argument] when [pos] is negative. *)

val rfind_substring : string -> string -> int option
(** [rfind_substring haystack needle] returns the byte index of the last
    occurrence of [needle] in [haystack], or [None] if absent. Occurrences
    may overlap, so ["aaa"] last occurs at [1] in ["aaaa"]. Empty needle
    returns [Some (String.length haystack)]. *)

val replace_substring : needle:string -> by:string -> string -> string
(** [replace_substring ~needle ~by haystack] substitutes [by] for every
    non-overlapping occurrence of [needle] in [haystack]. Returns
    [haystack] unchanged when [needle] is empty or longer than the
    haystack. Matches [Re.replace_string (Re.str needle |> Re.compile)]
    semantics for ASCII / byte-equal patterns. *)

type truncation =
  | Untouched of string
  | Truncated of { prefix : string; suffix : string; dropped_bytes : int }
(** Result of a UTF-8-aware truncation attempt.
    - [Untouched s]: input fit within the byte budget; [s] returned as-is.
    - [Truncated \{prefix; suffix; dropped_bytes\}]: input exceeded budget.
      [prefix] ends at a UTF-8 character boundary, [suffix] is the
      caller-supplied ellipsis/marker, [dropped_bytes] counts how much
      of the original was removed (useful for observability/metrics). *)

val utf8_char_boundary : string -> int -> int
(** [utf8_char_boundary s idx]: returns the largest [k <= idx] such that
    [String.sub s 0 k] ends at a valid UTF-8 character boundary.
    Exposed for callers that want boundary-only behavior without the
    [truncation] variant wrapper. Invalid UTF-8 uses best-effort:
    complete ASCII bytes are preserved, incomplete leads are excluded. *)

val utf8_safe : max_bytes:int -> suffix:string -> string -> truncation
(** [utf8_safe ~max_bytes ~suffix s]: if [s] fits within [max_bytes],
    returns [Untouched s]. Otherwise returns [Truncated \{...\}] where
    [prefix] is at most [max_bytes - String.length suffix] bytes and
    ends at a UTF-8 character boundary. Invalid UTF-8 in [s] triggers
    best-effort boundary detection. *)

val to_string : truncation -> string
(** Materialize a [truncation] as a single string.
    For [Untouched s] returns [s]; for [Truncated \{prefix; suffix; _\}]
    returns [prefix ^ suffix]. Use when the metadata isn't needed. *)

val was_truncated : truncation -> bool
(** [true] iff the argument is the [Truncated] constructor. *)

val is_valid_utf8 : string -> bool
(** [is_valid_utf8 s]: whether every byte of [s] decodes as UTF-8. Used at
    process boundaries whose reader rejects invalid sequences. *)

val utf8_length : string -> int
(** [utf8_length s]: the number of UTF-8 characters in [s], not bytes. An
    invalid or stray byte counts as one character; the walk always advances.
    For bounds a reader perceives (schema maxLength, statement-length cuts)
    where a byte count would reject a Korean string well under the bound. *)

val utf8_offset : ?from:int -> string -> chars:int -> int
(** [utf8_offset ~from s ~chars]: the byte offset [chars] characters after the
    byte [from] (default 0), or the length of [s] when it ends first. The
    characters are those {!utf8_length} counts, so a cut at this offset is
    between two of them. A [chars] of 0 or less gives [from]. *)

val utf8_char_prefix : max_chars:int -> string -> string
(** {!utf8_prefix} for a limit in characters: [s] up to its first [max_chars]
    of them. *)

val utf8_truncate : max_chars:int -> suffix:string -> string -> truncation
(** {!utf8_safe} for a limit in characters: [Untouched s] when [s] has at most
    [max_chars] of them, otherwise a [prefix] of at most [max_chars] less those
    of [suffix]. *)

val sanitize_utf8 : string -> string
(** [sanitize_utf8 s]: [s] itself when {!is_valid_utf8} holds; otherwise a
    copy in which every malformed byte sequence is replaced by U+FFFD. For a
    write boundary whose format promises UTF-8 (a JSONL sink) and whose input
    arrives assembled from external text. *)

val utf8_prefix : max_bytes:int -> string -> string
(** [utf8_prefix ~max_bytes s]: returns at most [max_bytes] bytes of [s],
    cutting at a UTF-8 character boundary. Returns [""] when
    [max_bytes <= 0]. Lighter than {!utf8_safe} when the caller does not
    need the [truncation] metadata or suffix. *)

val utf8_suffix : max_bytes:int -> string -> string
(** [utf8_suffix ~max_bytes s]: returns at most the last [max_bytes] bytes
    of [s], starting at a UTF-8 character boundary. Leading continuation
    bytes are skipped even when [s] already fits, so a tail taken from a
    byte ring that began inside a character comes back whole-character.
    Returns [""] when [max_bytes <= 0]. The tail-side counterpart of
    {!utf8_prefix}. *)

val utf8_complete_prefix : string -> string
(** [utf8_complete_prefix s]: [s] without a last character that is cut off,
    for a head whose next byte is gone. [s] comes back unchanged when its last
    character is whole, or when its last bytes are not the lead byte and
    continuations of one UTF-8 character. The head-side counterpart of
    {!utf8_suffix}: {!utf8_prefix} needs the byte after the cut, this does
    not. *)

val is_blank : string -> bool
(** [is_blank s] is [String.trim s = ""] without building the trimmed copy:
    every byte is one of those [String.trim] removes. *)

val require_non_blank : field:string -> string -> (unit, string) result
(** [Error "<field> must not be empty or whitespace-only"] for a string that
    {!is_blank}. *)

val length_prefixed : string list -> string
(** Every part after its byte length and [':'], one after another, so two
    different lists never give the same string: the form a digest over several
    fields is taken of. *)

val collapse_whitespace : string -> string
(** [collapse_whitespace s] is the words of [s] with one space between them:
    every run of the bytes [String.trim] removes becomes one space, and none
    is left at either end. *)

val trim_nonempty : string -> string option
(** [trim_nonempty s] trims whitespace and returns [Some s] if non-empty,
    [None] otherwise. SSOT for the per-module [trim_nonempty] helpers. *)

val option_trim : string option -> string option
(** [option_trim opt] maps [trim_nonempty] over an option.
    [None] stays [None]; [Some s] becomes [None] if all whitespace. *)

val compact_text : ?max_len:int -> string -> string
(** [compact_text ~max_len raw] normalizes [raw]: trims, joins lines,
    filters empty lines, then truncates to [max_len] characters (UTF-8 safe).
    Default [max_len] is 160. Returns [""] for empty/whitespace-only input. *)

val strip_trailing_cr : string -> string
(** [strip_trailing_cr s] removes a trailing ['\\r'] character if present. *)

val first_line : string -> string
(** [first_line text] returns the bytes of [text] before the first ['\\n'].
    Returns [text] unchanged when it contains no ['\\n']. Does not trim. *)

val first_nonblank_line : string -> string option
(** [first_nonblank_line text] is the first line of [text] that holds a
    non-whitespace character, trimmed. [None] when every line is blank. The
    line is returned whole: a caller that must fit it somewhere cuts it
    there. *)

val escape_xml : string -> string
(** Escape the five XML 1.0 predefined entities: ampersand,
    less-than, greater-than, double-quote, and apostrophe.
    Order is safe for round-trip use: ampersand is replaced first. *)

val escape_xml_text : string -> string
(** {!escape_xml} for text that stands between two tags, where a quote closes
    nothing: only ampersand, less-than and greater-than are escaped, so JSON
    stays readable. *)

val is_lowercase_sha256_hex : string -> bool
(** Whether [value] is exactly 64 lowercase hex characters — the canonical
    stored spelling of a SHA-256 across config revisions. The one
    definition; a surface that restates the triple guard drifts silently. *)

val bool_of_word : string -> bool option
(** [bool_of_word s] reads the boolean spellings an operator writes in an
    environment variable, a header or a config value. After trimming
    whitespace and lowercasing ASCII, ["1"], ["true"], ["yes"], ["y"] and
    ["on"] are [Some true]; ["0"], ["false"], ["no"], ["n"] and ["off"] are
    [Some false]. Any other input, the empty string included, is [None], so
    each caller decides what "unset" and "unrecognized" mean for its flag. *)
