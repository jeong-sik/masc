(** Pure OCaml 5.5 authority for radio recording normalization, search planning,
    and cross-service match selection.

    All text scanners are linear-time ([O(n)]) over UTF-8 decoded Unicode
    scalars using [Uunf_string] (NFKC) and [Uucp], with no regular expressions
    or backtracking. *)

(** {1 Smart constructors} *)

type isrc
(** Validated 12-character uppercase ASCII alphanumeric ISRC code. *)

val isrc_of_string : string -> isrc option
(** [isrc_of_string s] trims ASCII whitespace, strips ['-'], uppercases ASCII
    letters, and returns [Some isrc] iff the result is 12 characters in
    [[A-Z0-9]]. Returns [None] otherwise. *)

val isrc_to_string : isrc -> string
val equal_isrc : isrc -> isrc -> bool

type storefront
(** Validated 2-character lowercase ASCII Apple Music storefront code. *)

val storefront_of_string : string -> storefront option
(** [storefront_of_string s] trims ASCII whitespace and returns [Some sf] iff
    the result is 2 ASCII letters, lowercased. Returns [None] otherwise. *)

val storefront_to_string : storefront -> string

val apple_song_url : storefront -> song_id:string -> string option
(** [apple_song_url sf ~song_id] returns
    [Some "https://music.apple.com/<sf>/song/<song_id>"] iff [song_id] matches
    [[1-9][0-9]{0,19}]. *)

val apple_embed_url : storefront -> song_id:string -> string option
(** [apple_embed_url sf ~song_id] returns
    [Some "https://embed.music.apple.com/<sf>/song/<song_id>"] iff [song_id]
    matches [[1-9][0-9]{0,19}]. *)

(** {1 Closed domain sums} *)

type source_kind =
  | Apple_music
  | Spotify
  | Youtube
  | Soundcloud
  | Local
  | Vault

val all_of_source_kind : source_kind list
val source_kind_name : source_kind -> string
val source_kind_of_name : string -> source_kind option

type edition_marker =
  | Live
  | Unplugged
  | Cover
  | Karaoke
  | Remix
  | Acoustic
  | Instrumental
  | Tempo_shifted

val all_of_edition_marker : edition_marker list
val edition_marker_name : edition_marker -> string
val edition_marker_of_name : string -> edition_marker option

type match_tier = Radio_recording_laws.match_tier =
  | Tier_isrc
  | Tier_1
  | Tier_swapped
  | Tier_2

val all_of_match_tier : match_tier list
val match_tier_name : match_tier -> string
val match_tier_of_name : string -> match_tier option

type artist_evidence =
  | Primary_artist
  | Cross_script_channel_alias
  | Swapped_youtube_credit

val all_of_artist_evidence : artist_evidence list
val artist_evidence_name : artist_evidence -> string
val artist_evidence_of_name : string -> artist_evidence option

type title_evidence =
  | Isrc_verified
  | Exact_normalized
  | Core_title
  | Bilingual_inner
  | Extended_tail_exact
  | Extended_tail_edition_core

val all_of_title_evidence : title_evidence list
val title_evidence_name : title_evidence -> string
val title_evidence_of_name : string -> title_evidence option

type rejection_reason =
  | Derivative_only_reference
  | Unmeasured_reference_duration
  | Excluded_candidate
  | Not_playable
  | Unmeasured_candidate_duration
  | Isrc_mismatch
  | Duration_exceeded
  | Edition_incompatible
  | Artist_mismatch
  | Title_mismatch

val all_of_rejection_reason : rejection_reason list
val rejection_reason_name : rejection_reason -> string
val rejection_reason_of_name : string -> rejection_reason option

type pair_choice = Radio_recording_laws.pair_choice =
  | PC_both
  | PC_first
  | PC_second

val all_of_pair_choice : pair_choice list
val pair_choice_name : pair_choice -> string

(** {1 Domain records} *)

type reference_track = {
  source : source_kind;
  artist : string;
  title : string;
  channel : string option;
  duration_s : int;
  isrc : isrc option;
}

type candidate_track = {
  id : string;
  artist : string;
  title : string;
  raw_title : string option;
      (** A video's full title, when [title] is the song's name taken from it.
          Editions and inner titles are read from both. *)
  channel : string option;
      (** The YouTube channel that publishes a video. A catalogue recording has none. *)
  duration_s : int;
  isrc : isrc option;
  playable : bool;
}

type search_plan = {
  effective_artist : string;
  effective_title : string;
  channel_alias : string option;
  swapped_credit : (string * string) option;
  queries : string list;
  us_bridge_query : string option;
}

type match_record = {
  candidate_id : string;
  tier : match_tier;
  rank : int;
  duration_delta_s : int;
  artist_evidence : artist_evidence;
  title_evidence : title_evidence;
  isrc : isrc option;
}

type evaluation =
  | Accepted of match_record
  | Rejected of { candidate_id : string; reason : rejection_reason }

type selection_result = {
  winner : match_record option;
  evaluations : evaluation list;
}

(** {1 Unicode normalization and matching helpers} *)

val norm_key : string -> string
val is_cross_script_alias : primary:string -> alias:string -> bool
val editions_of_title : string -> edition_marker list
val editions_compatible : string -> string -> bool
(** Delegates to the Rocq-proved equivalence relation
    {!Radio_recording_laws.editions_compatible}. All editions carrying [Live] or
    [Unplugged] (with or without [Acoustic], and excluding [Cover], [Karaoke],
    [Remix], [Instrumental], [Tempo_shifted]) form one transitive equivalence
    class. *)
val clean_artist_label : string -> string
val split_artist_brackets : string -> string * string list
val split_artist_tokens : string -> string list
val strip_title_noise : string -> string
val core_title_key : ?strip_live_tags:bool -> string -> string
val strip_leading_artist : artist:string -> string -> string
val extract_bilingual_inner_title : string -> string option
val is_pure_title_noise : string -> bool
val extract_feat_artist : string -> string
val unwrap_leading_quoted_title : string -> string
val artist_matches : string -> string -> bool

(** {1 Planning, evaluation, and selection} *)

val derive_search_plan : reference_track -> (search_plan, rejection_reason) result
(** Returns [Error Derivative_only_reference] for YouTube derivative-only
    references (cover, karaoke, tempo-shifted — including after pure-noise
    title repair) and [Error Unmeasured_reference_duration] when
    [duration_s <= 0]. *)

val evaluate_candidate :
  reference_track -> excluded_ids:string list -> candidate_track -> evaluation
(** Evaluates one candidate against [reference_track] by delegating to
    {!Radio_recording_laws.decide_candidate}:
    plan failure -> [Excluded_candidate] -> [Not_playable] ->
    [Unmeasured_candidate_duration] -> ISRC check when both reference and
    candidate carry an ISRC ([Tier_isrc] within 15s, [Duration_exceeded] beyond
    15s, [Isrc_mismatch] if unequal) -> primary title/artist/duration tiers ->
    cross-script [channel_alias] capped strictly to [Tier_2] (only when the
    alias itself qualifies as [Tier_1]: <= 15s exact or <= 5s core/bilingual;
    non-[Tier_1] alias matches reject with [Title_mismatch] within 15s or
    [Duration_exceeded] beyond 15s) -> [Tier_swapped] YouTube credit
    (<= 15s exact). *)

val select_best :
  reference_track ->
  excluded_ids:string list ->
  preferred_isrc:isrc option ->
  candidate_track list ->
  selection_result
(** Evaluates all candidates and selects the best accepted match via
    {!Radio_recording_laws.select_winner} using the proved total order
    [(tier_order, preferred_isrc_order, rank, channel_order, has_isrc_order,
    duration_delta_s, id_rank)] where [channel_order] puts the artist's "Topic"
    channel first, then a channel named after the artist, and [id_rank] orders
    monotonically with [String.compare] on [candidate_id] (and input position for
    duplicate IDs).

    If [derive_search_plan] fails with [reason], [winner] is [None] and every
    candidate evaluates to [Rejected { candidate_id; reason }].

    When [reference_track.isrc] is [None] and [preferred_isrc] is [Some p], a
    non-excluded playable measured candidate carrying [p] within 15s is
    promoted to [Tier_isrc] with [Isrc_verified]; beyond 15s it falls through
    to non-ISRC matching while retaining accurate [has_isrc] and
    [preferred_isrc] tie-break flags. *)

val settle_pair : duration_s:int -> candidate_track -> candidate_track -> pair_choice
(** Which of two services' answers for one [duration_s] second track stay, by
    {!Radio_recording_laws.settle_pair}. Both do if they carry the same ISRC, if
    one of them has none, or if they are reissues of one recording: as long as
    each other within 5s and of the same edition. Otherwise the one closer in
    length to the track stays. *)
