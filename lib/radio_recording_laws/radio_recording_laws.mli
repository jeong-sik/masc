
val negb : bool -> bool



val eqb : bool -> bool -> bool

module Nat :
 sig
 end

type edition_flags = { ef_live : bool; ef_unplugged : bool; ef_cover : 
                       bool; ef_karaoke : bool; ef_remix : bool;
                       ef_acoustic : bool; ef_instrumental : bool;
                       ef_tempo_shifted : bool }

val is_derivative_only : edition_flags -> bool

val is_unplugged_equivalent : edition_flags -> bool

val same_editions : edition_flags -> edition_flags -> bool

val editions_compatible : edition_flags -> edition_flags -> bool

type repair_choice =
| RC_none
| RC_use_feat
| RC_use_channel

val choose_pure_noise_repair :
  bool -> bool -> bool -> bool -> bool -> bool -> repair_choice

type script_class =
| SC_empty
| SC_cjk_hangul
| SC_ascii_only
| SC_other

val cross_script_pair : bool -> script_class -> script_class -> bool

type match_tier =
| Tier_isrc
| Tier_1
| Tier_swapped
| Tier_2

type artist_evidence =
| AE_primary_artist
| AE_cross_script_channel_alias
| AE_swapped_youtube_credit

type title_evidence =
| TE_isrc_verified
| TE_exact_normalized
| TE_core_title
| TE_bilingual_inner
| TE_extended_tail_exact
| TE_extended_tail_edition_core

type rejection_reason =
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

type isrc_relation =
| IR_none
| IR_match
| IR_mismatch
| IR_preferred_match

type channel_kind =
| CK_topic
| CK_artist
| CK_other

type thresholds = { th_cross_service_max_delta : int;
                    th_youtube_catalog_max_delta : int;
                    th_isrc_max_delta : int; th_extended_tail_max_delta : 
                    int }

val default_thresholds : thresholds

type title_match_facts = { tm_exact : bool; tm_core : bool;
                           tm_bilingual : bool; tm_edition_core : bool }

type reference_facts = { rf_is_youtube : bool; rf_duration_s : int;
                         rf_editions : edition_flags;
                         rf_repaired_editions : edition_flags option;
                         rf_has_channel_alias : bool;
                         rf_swapped_editions : edition_flags option }

type candidate_facts = { cf_id_rank : int; cf_excluded : bool;
                         cf_playable : bool; cf_duration_s : int;
                         cf_isrc_rel : isrc_relation; cf_has_isrc : bool;
                         cf_is_preferred_isrc : bool;
                         cf_editions : edition_flags;
                         cf_primary_artist_matches : bool;
                         cf_alias_artist_matches : bool;
                         cf_raw_title_match : title_match_facts;
                         cf_eff_title_match : title_match_facts option;
                         cf_swapped_artist_matches : bool;
                         cf_swapped_title_matches : bool;
                         cf_channel : channel_kind }

type accepted_verdict = { av_id_rank : int; av_tier : match_tier;
                          av_rank : int; av_duration_delta_s : int;
                          av_artist_evidence : artist_evidence;
                          av_title_evidence : title_evidence;
                          av_has_isrc : bool; av_preferred_isrc : bool;
                          av_channel : channel_kind }

type evaluation =
| EV_accepted of accepted_verdict
| EV_rejected of int * rejection_reason

val abs_diff : int -> int -> int

type tier_match_outcome =
| TM_matched of match_tier * int * title_evidence
| TM_rejected of rejection_reason

val match_title_tier :
  thresholds -> edition_flags -> edition_flags -> bool -> title_match_facts
  -> int -> tier_match_outcome

val try_artist_match :
  thresholds -> reference_facts -> candidate_facts -> bool -> int ->
  tier_match_outcome

val make_verdict :
  candidate_facts -> match_tier -> int -> int -> artist_evidence ->
  title_evidence -> bool -> bool -> accepted_verdict

val match_non_isrc :
  thresholds -> reference_facts -> candidate_facts -> int -> evaluation

val repaired_is_derivative : reference_facts -> bool

val decide_candidate :
  thresholds -> reference_facts -> candidate_facts -> evaluation

val tier_order : match_tier -> int

val pref_order : bool -> int

val channel_order : channel_kind -> int

val has_isrc_order : bool -> int

val better_or_equal : accepted_verdict -> accepted_verdict -> bool

val better_match : accepted_verdict -> accepted_verdict -> accepted_verdict

val select_winner :
  thresholds -> reference_facts -> candidate_facts list -> accepted_verdict
  option

type pair_choice =
| PC_both
| PC_first
| PC_second

val settle_pair :
  thresholds -> int -> int -> int -> bool -> edition_flags -> edition_flags ->
  pair_choice
