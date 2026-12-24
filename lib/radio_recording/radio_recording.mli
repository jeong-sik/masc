(** Which recording on another service is the same as a track.

    {!Radio_recording_laws}, extracted from the Rocq proof, decides everything:
    it reads the titles and credits, plans the searches and chooses the
    recording. This module gives it the characters with their Unicode properties
    ([Uucp]), the compatibility form of a text ([Uunf_string]), and the order of
    the ids. *)

(** {1 ISRC} *)

type isrc
(** Twelve capital letters and digits. *)

val isrc_of_string : string -> isrc option
(** The code that a text writes, by {!Radio_recording_laws.isrc_of}. Blanks
    around it, hyphens and lower case do not matter. *)

val isrc_to_string : isrc -> string

(** {1 Closed domain sums} *)

type source_kind = Radio_recording_laws.source_kind =
  | Apple_music
  | Spotify
  | Youtube
  | Soundcloud
  | Local
  | Vault

val all_of_source_kind : source_kind list
val source_kind_name : source_kind -> string
val source_kind_of_name : string -> source_kind option

type match_tier = Radio_recording_laws.match_tier =
  | Tier_isrc
  | Tier_1
  | Tier_swapped
  | Tier_2

val all_of_match_tier : match_tier list
val match_tier_name : match_tier -> string

type artist_evidence = Radio_recording_laws.artist_evidence =
  | AE_primary_artist
  | AE_cross_script_channel_alias
  | AE_swapped_youtube_credit

val all_of_artist_evidence : artist_evidence list
val artist_evidence_name : artist_evidence -> string

type title_evidence = Radio_recording_laws.title_evidence =
  | TE_isrc_verified
  | TE_exact_normalized
  | TE_core_title
  | TE_bilingual_inner
  | TE_extended_tail_exact
  | TE_extended_tail_edition_core

val all_of_title_evidence : title_evidence list
val title_evidence_name : title_evidence -> string

type rejection_reason = Radio_recording_laws.rejection_reason =
  | RR_derivative_only_reference
  | RR_unmeasured_reference_duration
  | RR_excluded_candidate
  | RR_not_playable
  | RR_unmeasured_candidate_duration
  | RR_isrc_mismatch
  | RR_duration_exceeded
  | RR_edition_incompatible
  | RR_artist_mismatch
  | RR_title_mismatch

val all_of_rejection_reason : rejection_reason list
val rejection_reason_name : rejection_reason -> string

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

(** {1 Text for the laws} *)

val text : string -> Radio_recording_laws.text
(** The pieces of a UTF-8 string: runs of letters, runs of blanks and signs. *)

val normal : string -> Radio_recording_laws.text
(** The characters of a string's NFKC form in folded case. The laws compare
    names and titles in this form. *)

(** {1 Planning and selection} *)

val split_upload : title:string -> uploader:string -> string * string
(** The artist and the song of a YouTube upload, by
    {!Radio_recording_laws.artist_and_song}. The artist is empty when neither the
    title nor the uploader names one. *)

val untagged_title : string -> string
(** The title without what an upload says of itself at either end, such as
    "[Official Video]" or "(가사)", by {!Radio_recording_laws.untagged_title}.
    A performance or a guest in brackets stays: they belong to the song. *)

val derive_search_plan : reference_track -> (search_plan, rejection_reason) result
(** What to search for, by {!Radio_recording_laws.plan_for}. *)

val select_best :
  reference_track ->
  excluded_ids:string list ->
  preferred_isrc:isrc option ->
  candidate_track list ->
  selection_result
(** The candidate that is the track and what is said of each one, in the order
    given, by {!Radio_recording_laws.choose_recording}. When two are equally
    good, the one whose id comes first in [String.compare] order wins. *)

val settle_pair : duration_s:int -> candidate_track -> candidate_track -> pair_choice
(** Which of two services' answers for one [duration_s] second track stay, by
    {!Radio_recording_laws.settle_services}. Both do if they carry the same
    ISRC, if one of them has none, or if they are reissues of one recording: as
    long as each other within 5s and of the same edition. Otherwise the one
    closer in length to the track stays. *)
