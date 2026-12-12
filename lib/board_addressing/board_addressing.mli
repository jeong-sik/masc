(** Board_addressing — the shared @-mention addressing grammar parsed at
    the Board and Keeper write boundaries (issue #25601).

    This leaf owns exactly one thing: turning free text into raw address
    tokens.  It exists because [board_audience] and
    [keeper_lane_mentions] each carried a private clone of the same
    grammar (token edge trimming, whitespace splitting, [@@] broadcast
    selectors, [@] direct targets) and the clones had already drifted —
    the Keeper copy case-folded the whole content before tokenizing while
    the Board copy preserved target case.

    Case policy (the unification): the grammar is case-preserving.
    Content is NOT lowercased before tokenization, and target candidates
    keep the author's casing.  Case normalization is an identity concern
    owned by each caller's id type:
    - Keeper mints candidates through [Keeper_identity.Keeper_id.of_string],
      whose documented contract case-folds and canonicalizes
      (["@ALPHA"] and ["@alpha"] mint the same keeper id).
    - Board validates candidates through [Board_types.Agent_id.of_string],
      which is case-sensitive (["@MiXeD-Agent"] stays ["MiXeD-Agent"]).
    Only [@@] selector {e comparison} is case-insensitive here
    (["@@ALL"] is [Broadcast_all] on both sides, as both legacy copies
    already behaved), and unsupported selectors are reported lowercased,
    matching both legacy copies. *)

val trim_token_edges : string -> string
(** Trim non-word characters from both ends of a token, keeping internal
    ones.  Word chars are [A-Za-z0-9@_-]; ['.'] is NOT a word char, so
    ["@alice."] trims to ["@alice"] while the internal ['.'] in
    ["email@alice.com"] is preserved (the whole token stays
    ["email@alice.com"] and never equals ["@alice"]). *)

val tokens_of_text : string -> string list
(** Whitespace-split (['\t'], ['\n'], ['\r'] fold to [' ']) and edge-trim
    the text into non-empty tokens.  Case is preserved. *)

type raw_address =
  | No_explicit_address  (** No [@]- or [@@]-tokens at all. *)
  | Raw_targets of string list
      (** Direct-address candidate names (leading ['@'] stripped), in
          token order, case preserved, not yet validated or deduplicated.
          A bare ["@"] is skipped. *)
  | Broadcast_all  (** Every [@@] selector was [all] (case-insensitive). *)
  | Unsupported_broadcast of string list
      (** At least one [@@] selector was not [all].  Selectors are
          lowercased, sorted, and deduplicated. *)

val parse : string -> raw_address
(** Classify the address tokens of a text.  Broadcast selectors win over
    direct targets: a line that mixes valid [@name] targets with any
    [@@] selector is treated as a broadcast address, never as a partial
    direct address.  When the selector is not [@@all] the result is
    [Unsupported_broadcast] and the caller fails closed, dropping the
    whole signal — the otherwise-valid direct targets are deliberately
    NOT surfaced, because partially routing an ambiguous address would
    silently reinterpret the author's intent. *)

type workspace_address =
  | Unaddressed
  | Explicit_all
  | Addressed of { primary : string; context_mentions : string list }
  | Invalid_address
  | Unsupported_selector

val workspace_address : string -> workspace_address
(** The first routable name owns the delivery receipt. Later names, in token
    order, narrow the set of additional context recipients. [@@all] wins over
    direct names and stays distinct from an unaddressed message so a host
    that owns its audience can reject all explicit addresses before admission.
    A bare diff marker [@@] is prose. Keep single-token aliases such as
    [@리뷰어] intact, while [@alpha에게] still addresses [alpha].
    An explicit address with no usable name or an unsupported selector
    is rejected before publication. *)

val is_workspace_target : string -> bool
(** A routable ASCII target or a single UTF-8 alias starting with a non-ASCII
    character. An alias is a lookup key, never a Keeper filename. *)

val routing_target : string -> string option
(** The one name a single-recipient consumer routes on, found in the same
    tokens as {!parse}, so a code span or fence carries no address.  It is the
    first name written.  A [@@] selector wins over direct targets, as in
    {!parse}: [@@all] gives ["all"] and any other selector gives that selector,
    lowercased, for the caller to reject as an unknown target.  Otherwise the
    first direct target, case preserved.  No name gives [None].

    A token that is not a name is prose and is skipped, so it never hides a
    name written beside it.  A selector holds letters, digits and ['_'], a
    direct target also ['-']: the characters the removed regex extractor
    accepted, because the callers' sinks build file names from the name.  A
    token with any other character, such as ["a/b"], ["a.b"], ["a:b"] or
    ["alice's"], or with nothing after the [@] or [@@], is skipped.  Unlike
    {!parse} this never refuses a text: a stray [@@], as in a diff hunk
    header, does not hide a direct target. *)

val is_routable_target : string -> bool
(** Whether a direct target, as {!parse} returns it, has the shape of a name:
    not empty, and only ASCII letters, digits, ['_'] and ['-'].  A path separator or
    a dot never passes, because the sinks build file names from the name.
    {!routing_target} skips what fails this, and
    [Recipient_resolution.Candidate.of_string] keeps the same rule. *)

val blank_code_regions : string -> string
(** Replace Markdown code spans and fences with spaces, keeping every
    offset and word boundary.  An unterminated backtick blanks to the end of
    the text, so an author who opened a span and did not close it addressed
    nobody after it.  The cost is linear in the length of the text. *)
