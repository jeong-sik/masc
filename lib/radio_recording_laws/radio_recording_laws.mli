
val negb : bool -> bool

val option_map : ('a1 -> 'a2) -> 'a1 option -> 'a2 option

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

val eqb : bool -> bool -> bool

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val firstn : int -> 'a1 list -> 'a1 list

val hd : 'a1 -> 'a1 list -> 'a1

val last : 'a1 list -> 'a1 -> 'a1

val rev : 'a1 list -> 'a1 list

val rev_append : 'a1 list -> 'a1 list -> 'a1 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

val fold_right : ('a2 -> 'a1 -> 'a1) -> 'a1 -> 'a2 list -> 'a1

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

val combine : 'a1 list -> 'a2 list -> ('a1 * 'a2) list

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
  thresholds -> int -> int -> int -> bool -> edition_flags -> edition_flags
  -> pair_choice

type kind =
| K_letters
| K_blank
| K_sign

type piece = { p_raw : string; p_folded : string; p_kind : kind;
               p_script : script_class }

type text = piece list

val is_letters : piece -> bool

val is_blank : piece -> bool

val is_word : string -> piece -> bool

val is_sign : string -> piece -> bool

val one_word : string list -> piece -> bool

val one_sign : string list -> piece -> bool

val join_script : script_class -> script_class -> script_class

val script_of : text -> script_class

val has_cjk : text -> bool

val only_ascii : text -> bool

val one_run : piece -> piece -> bool

val join_pieces : piece -> piece -> piece

val pieces : text -> text

val show : text -> string

val sign_piece : string -> piece

val space : piece

val nonempty : 'a1 list -> bool

val backwards : text -> text

val drop_while : ('a1 -> bool) -> 'a1 list -> 'a1 list

val take_while : (piece -> bool) -> text -> text

val skip_blank : text -> text

val trim : text -> text

val single_spaced : text -> text

val beside : text -> text -> text

val steps : (text -> text option) -> int -> text -> text

val all_steps : (text -> text option) -> text -> text

val brackets : (string * string) list

val is_opener : piece -> bool

val is_closer : piece -> bool

val in_bracket : piece -> bool

val partner : (string * string) list -> piece -> string option

val up_to : (piece -> text -> bool) -> text -> (text * text) option

val up_to_end : string -> string -> int -> text -> (text * text) option

val last_bracket : text -> (text * text) option

val before_last_parens : text -> text option

type phrase =
| Nothing
| Anything
| One of (piece -> bool)
| Both of phrase * phrase
| Either of phrase * phrase

val not_blank : piece -> bool

val past_anything : bool -> text -> (text -> 'a1 option) -> 'a1 option

val read : phrase -> text -> (text -> 'a1 option) -> 'a1 option

val to_the_end : text -> unit option

val is_phrase : phrase -> text -> bool

val starts : phrase -> text -> bool

val word : string -> phrase

val any_word : string list -> phrase

val sign : string -> phrase

val gap : phrase

val maybe : phrase -> phrase

val spaced : phrase -> phrase -> phrase

val any_of : phrase -> phrase list -> phrase

val digit : char -> bool

val is_year : piece -> bool

val year : phrase

val music_video : phrase

val lyric_video : phrase

val upload_label : phrase

val feat : phrase

val featuring : phrase

val remastered : phrase

val from_a_work : phrase

val inch_mark : phrase

val original_mix : phrase

val album_version : phrase

val mtv_unplugged : phrase

val release_label : phrase

val bracket_label : phrase

val concert : phrase

val is_dash : piece -> bool

val dashed : phrase -> phrase

val sweep : phrase -> text -> text * (text * text) option

val without_brackets : phrase -> text -> text

val cut : phrase -> text -> text

val without_guests : text -> text

val without_release : text -> text

val without_labels : text -> text

val begins_with : char list -> char list -> bool

val within : char list -> char list -> bool

val holds : string -> piece -> bool

val opens : string -> piece -> bool

val somewhere : (text -> bool) -> text -> bool

val names_edition : string list -> string list -> text -> bool

val backing_words : string list

val backing_track : text -> bool

val instrumental_mark : text -> bool

val sped_up : text -> bool

val editions : text -> edition_flags

val studio_changed : edition_flags -> bool

val any_edition : edition_flags -> bool

val before_last_bracket : text -> text option

val plain : text -> text

val before_plain_bracket : bool -> text -> text option

val official_word : phrase

val channel_label : phrase

val past_channel_label : text -> text option

val name_of : text -> text

val asides : int -> text -> text * text list

val name_and_aliases : text -> text * text list

val between_names : piece -> bool

val brings_guest : piece -> bool

val word_before : text -> bool

val word_after : text -> bool

val names_in : text -> text -> text list

val names : text -> text list

val guest : text -> text

val quotes : (string * string) list

val quote_may_end : text -> bool

val unquoted : text -> text

val same_words : string list -> string list -> bool

val distinct :
  (text -> 'a1) -> ('a1 -> 'a1 -> bool) -> 'a1 list -> text list -> text list

type source_kind =
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Local
| Vault

val is_youtube : source_kind -> bool

type reference = { r_source : source_kind; r_artist : text; r_title : 
                   text; r_channel : text option; r_seconds : int;
                   r_isrc : string option }

type candidate = { c_rank : int; c_id : string; c_artist : text;
                   c_title : text; c_full_title : text option;
                   c_channel : text option; c_seconds : int;
                   c_isrc : string option; c_playable : bool }

type plan = { pl_artist : text; pl_title : text; pl_raw_title : text;
              pl_channel : text option; pl_swapped : (text * text) option;
              pl_repaired : edition_flags option; pl_queries : text list;
              pl_storefront_query : text option }

val plan_editions : plan -> edition_flags

val offered_editions : candidate -> edition_flags

type planned =
| Planned of plan
| Refused of rejection_reason

val topic_artist : text -> text option

val partings : string list

val parts : string -> piece -> text -> bool

val two_sides : text -> string -> (text * text) option

val first_some : 'a1 option -> 'a1 option -> 'a1 option

val after_name : text -> text -> text option

val some_text : text -> text option

val after_credit : text -> text option

val shorter : text option -> text option -> text option

val past_credit : text list -> text -> text option

val most_credits : int

val own_name : text -> text option

val find_own_name : int -> text -> text -> text option

val inner_title : text -> text option

val folded : text -> string

val more_queries : int

val searches : text -> text list -> text list

val capital_letters : char list

val capital : char -> char

val code_char : char -> bool

val blank_char : char -> bool

val not_hyphen : char -> bool

val isrc_of : string -> string option

val has_isrc : candidate -> bool

val same_isrc : string option -> string option -> bool

val isrc_relation_of :
  string option -> string option -> string option -> isrc_relation

val words : (string -> text) -> text -> text

val key : (string -> text) -> text -> string list

val title_key : (string -> text) -> text -> string list

val core_key : (string -> text) -> bool -> text -> string list

val same_title : (string -> text) -> text -> text -> bool

val credited : (string -> text) -> text -> string list list

val same_artist : (string -> text) -> text -> text -> bool

val other_script : (string -> text) -> text -> text -> bool

val long_key : (string -> text) -> text -> bool

val title_names : (string -> text) -> text -> text list

val song_title : (string -> text) -> text -> text -> text

val only_labels : (string -> text) -> text -> bool

val queries :
  text -> text -> text -> text option -> (text * text) option -> text
  list * text option

val names_no_artist : (string -> text) -> text -> bool

val plan_with :
  (string -> text) -> text -> text -> text option -> (text * text) option ->
  edition_flags option -> plan

val channel_artist : (string -> text) -> text -> text

val mended :
  (string -> text) -> bool -> text -> text -> text -> (text * text) option

val artist_and_song : (string -> text) -> text -> text -> text * text

val youtube_plan : (string -> text) -> reference -> planned

val plan_for : (string -> text) -> reference -> planned

val title_facts :
  (string -> text) -> text -> text -> candidate -> title_match_facts

val facts_of_reference : reference -> plan -> reference_facts

val channel_kind_of : (string -> text) -> text -> text option -> channel_kind

val facts_of_candidate :
  (string -> text) -> reference -> plan -> string list -> string option ->
  candidate -> candidate_facts

val choose_recording :
  (string -> text) -> reference -> string list -> string option -> candidate
  list -> accepted_verdict option * evaluation list

val settle_services : int -> candidate -> candidate -> pair_choice

val english_language : phrase

val own_language : phrase

val language : phrase

val loosely : phrase -> phrase -> phrase

val and_perhaps : phrase -> phrase

val languages : phrase

val after_gap : phrase -> phrase

val lyrics_shown : phrase

val lyrics_label : phrase

val whole_video : phrase

val sound_label : phrase

val sound_or_video : phrase

val korean_lyrics : phrase

val korean_language : phrase

val joined_lyrics : phrase

val apart_or_joined : phrase

val korean_label : phrase

val perhaps_official : phrase -> phrase

val official_video : phrase

val known_label : phrase

val english_label : phrase

val video_label : phrase

val bracketed : string -> string -> phrase -> phrase

val upload_tag : phrase

val last_tag : phrase

val past_tag : text -> text

val untagged : text -> text option

val untagged_title : text -> text
