(** Names that carry a secret, and texts shaped like one, masked as
    [\[REDACTED\]] before anything is stored or shown.

    The server log, the tool records, agent_core and the terminal UI read the
    names and the shapes here. Exact secret values loaded from a Keeper's
    secret folder are masked by [Keeper_secret_redaction]. *)

val masc_pat_prefix : string
(** What a Personal Access Token of MASC starts with. [Authz_credential_token]
    draws a token with one of these three prefixes, and the functions below
    mask a token that starts with one. *)

val masc_service_credential_prefix : string
(** What a Service credential of MASC starts with. *)

val masc_player_credential_prefix : string
(** What a Player credential of MASC starts with. *)

val redact_text : string -> string
(** Replace known secret-shaped substrings (a URL's [user:password@], the
    value of sensitive HTTP headers such as Authorization / X-Api-Key / Cookie,
    the token of a [Bearer <token>], [sk-]/[sk_live_]/[AKIA]/[ASIA] keys,
    GitHub/Slack tokens, the credentials of MASC, PEM private-key blocks) with
    [\[REDACTED\]]. Never truncates or trims.
    A value of no known shape is not found here: an exact value is masked
    where it is registered ([Keeper_secret_redaction]). *)

val redact_url_query_secrets : string -> string
(** Replace values of sensitive URL query parameters ([?api_key=...],
    [&token=...], [&signature=...], etc.) with [\[REDACTED\]], preserving the
    parameter name and delimiter. Returns the input unchanged when it contains
    no query delimiters ([?] or [&]). *)

val redact_structural_values : ?replacement:string -> string -> string
(** Replace structural secret values only (PEM private-key blocks, URL
    userinfo, [Bearer <token>], and word-bounded API/token prefixes) using
    [replacement] (default ["[REDACTED]"]), without rewriting HTTP header
    lines. Useful for callers that format header contexts themselves. *)

val has_secret_token_shape : string -> bool
(** [true] when the string contains a PEM private-key block, URL userinfo
    credential, a [Bearer <token>], or a word-bounded structural secret token
    prefix. *)

type source_span = { first_byte : int; past_byte : int }
(** Half-open byte coordinates in the original input, before any replacement. *)

type source_piece =
  | Copied of { source : source_span; text : string }
  | Masked of { source : source_span; replacement : string }
(** [Copied] preserves its source bytes exactly. [Masked] is an actual
    replacement, not a guess based on its rendered spelling. Its replacement
    belongs to the first covered source byte; later covered bytes produce no
    additional text. Pieces are ordered and cover their consumed source range
    without gaps or overlaps. Literal [[REDACTED]] remains [Copied]. *)

val render_pieces : source_piece list -> string
val redact_text_mapped : string -> source_piece list
(** The same ordered masking policy as {!redact_text}, retaining actual match
    provenance through all replacement passes. Coordinates start at zero. *)

val redact_pieces : source_piece list -> source_piece list
(** Apply structural masking to already mapped text, composing match offsets
    with its original source intervals. Used after Keeper exact-value masking. *)

val redact_pieces_with_lookbehind :
  prev_ended_word:bool -> source_piece list -> source_piece list
(** Like {!redact_pieces}, preserving whether the immediately preceding emitted
    output byte was a word character so [Re.bow] at byte 0 does not fire inside
    a word split across incremental stream releases (e.g. ["ta"] + ["sk-1234"]). *)

val is_word_char : char -> bool
(** Whether the byte is a word character to the structural patterns: an ASCII
    letter, an ASCII digit or [_]. A byte of a character outside ASCII is not,
    so a token written right against such a character has a boundary there. *)

val has_unclosed_pem_block : string -> bool
(** [true] when the string has a complete PEM private-key [BEGIN] header with no
    following matching [END] footer. *)

val find_pem_footer_end : string -> int option
(** Exclusive end byte offset of the first complete PEM private-key [END] footer
    in the string, or [None] when absent. *)

val safe_stream_prefix_len : prev_ended_word:bool -> string -> int
(** Largest byte offset [k] ([0 <= k <= String.length s]) such that no
    structural secret pattern starting at any byte [< k] can be completed or
    extended by future bytes appended after [s], given whether the immediately
    preceding emitted output byte was a word character. *)

type stream_owner =
  | Sk_token_body  (** [sk-] and Slack token bodies: ASCII alnum, [-] and [_] *)
  | Stripe_token_body  (** Stripe key bodies: ASCII alnum and [_] *)
  | Dotted_token_body
      (** GitHub and MASC credential bodies: ASCII alnum, [_], [-], [.] *)
  | Bearer_token_body
      (** the token behind [Bearer]: ASCII alnum, [-], [.], [_], [~], [+], [/]
          and [=] *)
  | Url_userinfo  (** a URL credential's userinfo, up to its last [@] *)
  | Header_value  (** a sensitive header's value, up to the line end *)
(** The unbounded body a structural pattern continues with. A stream that has
    released the start of such a pattern as [[REDACTED]] uses it to keep the
    rest of the body masked. *)

val stream_owner_continues : stream_owner -> char -> bool
(** Whether the byte can continue a body of this owner. *)

type stream_hold = { start : int; owner : stream_owner option }

val first_stream_hold : prev_ended_word:bool -> string -> stream_hold option
(** The first byte offset at which a non-PEM structural pattern starts that
    bytes appended after the string could still complete or extend, and the
    unbounded body it continues with ([None] for the fixed-length AWS keys).
    PEM blocks are not reported here. *)

val cut_before_straddling_match : prev_ended_word:bool -> string -> int -> int
(** Tighten [cut] ([0 <= cut <= String.length s]) when [cut < String.length s]
    so no structural match in [s] straddles [cut] and no [Re.eow]-anchored
    pattern ([AKIA]/[ASIA]) ends ambiguously right at [cut]. *)

val with_ascii_words : string -> string
(** The text with each byte outside ASCII as one that is no letter, on which
    {!redact_text} looks for its patterns. Offsets are the text's own. *)

val sensitive_header_names : string list
(** Lowercase names of the HTTP headers whose value {!redact_text} masks. A name
    that ends in another comes before it. *)

val has_sensitive_header_value : string -> bool
(** Whether the text contains a populated sensitive HTTP header. An empty
    Bearer scheme or the redaction marker alone carries no credential. *)

val find_header_name : string -> (int * int) option
(** Where the first of {!sensitive_header_names} with its colon starts in the text,
    and where the value behind it starts. {!redact_text} masks that value up to the
    line end. *)

val words_behind_a_split_secret : string -> string list -> string list option
(** [words_behind_a_split_secret word rest] is for a word of a command that is hidden
    whole, with the words behind it. [Some words] when a secret that starts in [word] can
    go on in [rest], and [words] are the ones behind that secret. Behind a private key
    these are the words after its [END] line, or none when the key has no such line.
    Behind a header {!find_header_name} knows there are none, whether it holds a value
    or not and also when its colon is in a later word ([Cookie], [:], [a=x]): nothing
    says where its value ends. [None] when no such secret starts in [word]. *)

val bearer_token_re : Re.re
(** [Bearer <token>], on the reading of {!with_ascii_words}. The token holds at
    least one digit, so [Bearer token] in a sentence is no match. Group 1 is the
    scheme and the space behind it. *)

val url_credential_re : Re.re
(** A URL's [://user:password@]. *)

val pem_header_or_footer : string -> Re.t
(** The line that starts ([BEGIN ]) or ends ([END ]) a private key block. *)

val pem_private_key_re : Re.re
(** A private key block, from the line that starts it to the first one that ends it,
    or to the end of the text where none does. *)

val mask_matches : Re.re -> source_piece list -> source_piece list
(** Replace nonempty matches with [[REDACTED]], preserving mapped provenance.
    This shares the replacement engine with structural masking; Keeper exact
    values supply their existing compiled patterns in the existing order. The
    pattern is matched on the text's own bytes, so a value may hold any. *)

val is_key_header_name : string -> bool
(** A header whose field value is itself the key, without a scheme or cookie names. *)

val is_sensitive_header_name : string -> bool
(** Whether an HTTP header of this name (any case, trimmed) carries a credential,
    a cookie or part of an authentication exchange. *)

val is_sensitive_key : string -> bool
(** Whether a JSON field or log field of this name (any case, trimmed) carries a
    credential: {!is_sensitive_header_name}, or one of token, api_key, password,
    secret_key, access_key, ... A key that matches here has its whole value
    masked, whatever the value's shape. *)

val is_sensitive_config_key : string -> bool
(** Classify a trimmed configuration leaf key (case-insensitive) whose raw
    value must be masked in config schemas and diffs. Reference keys ending in
    [_env]/[-env], [_file]/[-file], or [_path]/[-path] and known non-secret
    [*_key] identifiers (e.g. [primary_key], [public_key]) return [false]. *)

val is_credential_shaped_scalar_key : string -> bool
(** Case-insensitive marker check for structured secret mapping keys (such as
    [oauth_token], [api_key], [ssh_key], [session_id]) whose scalar values must
    be mined regardless of identity-scalar settings. *)

val sensitive_cli_flags : string list
(** Lowercase CLI flags whose following argument holds a secret value
    (e.g. [--token], [--password], [--api-key], [--secret]). *)

val sensitive_cli_assignment_markers : string list
(** Lowercase inline assignment markers (ordered longest-prefix-first where
    markers overlap) covering every equals-form of {!sensitive_cli_flags} plus
    common environment credential assignments. *)

val redact_inline_secret_assignment : string -> string
(** Replace the value after any case-insensitive match of
    {!sensitive_cli_assignment_markers} in a single CLI word with
    [\[REDACTED\]], keeping the original-case prefix through [=]. *)

val command_has_sensitive_cli_marker : string -> bool
(** [true] when a raw command string contains any case-insensitive match of
    {!sensitive_cli_flags} or {!sensitive_cli_assignment_markers}. *)

val redact_json_with : on_string:(string -> string) -> Yojson.Safe.t -> Yojson.Safe.t
(** The structural pass behind {!redact_json_strings}; the caller supplies the
    rewrite of string values. Object keys go through {!redact_text}. The value
    of a sensitive key (judged on the key as it came) becomes [\[REDACTED\]].
    [on_string] sees only the string values outside a sensitive key. Structure,
    member order and non-string scalars are preserved; two keys that redact to
    the same text are both kept, in order. *)

val redact_json_by :
  masks_key:(string -> bool) ->
  on_string:(string -> string) ->
  Yojson.Safe.t ->
  Yojson.Safe.t
(** {!redact_json_with}, with [masks_key] in place of {!is_sensitive_key}. *)

val redact_json_strings : Yojson.Safe.t -> Yojson.Safe.t
(** {!redact_json_with} with {!redact_text} as the string rewrite, so string
    values are redacted without truncation. *)
