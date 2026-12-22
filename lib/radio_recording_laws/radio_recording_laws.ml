
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val eqb : bool -> bool -> bool **)

let eqb b1 b2 =
  if b1 then if b2 then true else false else if b2 then false else true

module Nat =
 struct
 end

type edition_flags = { ef_live : bool; ef_unplugged : bool; ef_cover : 
                       bool; ef_karaoke : bool; ef_remix : bool;
                       ef_acoustic : bool; ef_instrumental : bool;
                       ef_tempo_shifted : bool }

(** val is_derivative_only : edition_flags -> bool **)

let is_derivative_only e =
  (||) ((||) e.ef_cover e.ef_karaoke) e.ef_tempo_shifted

(** val is_unplugged_equivalent : edition_flags -> bool **)

let is_unplugged_equivalent e =
  (&&)
    ((&&)
      ((&&)
        ((&&) ((&&) ((||) e.ef_live e.ef_unplugged) (negb e.ef_cover))
          (negb e.ef_karaoke))
        (negb e.ef_remix))
      (negb e.ef_instrumental))
    (negb e.ef_tempo_shifted)

(** val same_editions : edition_flags -> edition_flags -> bool **)

let same_editions a b =
  (&&)
    ((&&)
      ((&&)
        ((&&)
          ((&&)
            ((&&)
              ((&&) (eqb a.ef_live b.ef_live)
                (eqb a.ef_unplugged b.ef_unplugged))
              (eqb a.ef_cover b.ef_cover))
            (eqb a.ef_karaoke b.ef_karaoke))
          (eqb a.ef_remix b.ef_remix))
        (eqb a.ef_acoustic b.ef_acoustic))
      (eqb a.ef_instrumental b.ef_instrumental))
    (eqb a.ef_tempo_shifted b.ef_tempo_shifted)

(** val editions_compatible : edition_flags -> edition_flags -> bool **)

let editions_compatible a b =
  (||) (same_editions a b)
    ((&&) (is_unplugged_equivalent a) (is_unplugged_equivalent b))

type repair_choice =
| RC_none
| RC_use_feat
| RC_use_channel

(** val choose_pure_noise_repair :
    bool -> bool -> bool -> bool -> bool -> bool -> repair_choice **)

let choose_pure_noise_repair is_youtube is_topic title_is_pure_noise original_has_content has_feat has_channel =
  if (&&) ((&&) ((&&) is_youtube (negb is_topic)) title_is_pure_noise)
       original_has_content
  then if has_feat
       then RC_use_feat
       else if has_channel then RC_use_channel else RC_none
  else RC_none

type script_class =
| SC_empty
| SC_cjk_hangul
| SC_ascii_only
| SC_other

(** val cross_script_pair : bool -> script_class -> script_class -> bool **)

let cross_script_pair distinct a b =
  if distinct
  then (match a with
        | SC_empty ->
          (match b with
           | SC_empty -> false
           | SC_cjk_hangul -> false
           | SC_ascii_only -> false
           | SC_other -> false)
        | SC_cjk_hangul ->
          (match b with
           | SC_empty -> false
           | SC_cjk_hangul -> false
           | SC_ascii_only -> true
           | SC_other -> false)
        | SC_ascii_only ->
          (match b with
           | SC_empty -> false
           | SC_cjk_hangul -> true
           | SC_ascii_only -> false
           | SC_other -> false)
        | SC_other ->
          (match b with
           | SC_empty -> false
           | SC_cjk_hangul -> false
           | SC_ascii_only -> false
           | SC_other -> false))
  else false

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

(** val default_thresholds : thresholds **)

let default_thresholds =
  { th_cross_service_max_delta = (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))));
    th_youtube_catalog_max_delta = (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))))))))); th_isrc_max_delta = (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))))))));
    th_extended_tail_max_delta = (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0))))))))))))))))))))))))))))))))))))))))))))) }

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

(** val abs_diff : int -> int -> int **)

let abs_diff a b =
  if (<=) a b
  then (fun a b -> if a <= b then 0 else a - b) b a
  else (fun a b -> if a <= b then 0 else a - b) a b

type tier_match_outcome =
| TM_matched of match_tier * int * title_evidence
| TM_rejected of rejection_reason

(** val match_title_tier :
    thresholds -> edition_flags -> edition_flags -> bool -> title_match_facts
    -> int -> tier_match_outcome **)

let match_title_tier th ref_ed cand_ed artist_ok tm delta =
  if negb ((<=) delta th.th_extended_tail_max_delta)
  then TM_rejected RR_duration_exceeded
  else if negb (editions_compatible ref_ed cand_ed)
       then TM_rejected RR_edition_incompatible
       else if negb artist_ok
            then TM_rejected RR_artist_mismatch
            else if (&&) ((<=) delta th.th_youtube_catalog_max_delta)
                      tm.tm_exact
                 then TM_matched (Tier_1, 0, TE_exact_normalized)
                 else if (&&) ((<=) delta th.th_cross_service_max_delta)
                           tm.tm_core
                      then TM_matched (Tier_1, (Stdlib.Int.succ 0),
                             TE_core_title)
                      else if (&&) ((<=) delta th.th_cross_service_max_delta)
                                tm.tm_bilingual
                           then TM_matched (Tier_1, (Stdlib.Int.succ 0),
                                  TE_bilingual_inner)
                           else if tm.tm_exact
                                then TM_matched (Tier_2, 0,
                                       TE_extended_tail_exact)
                                else if tm.tm_edition_core
                                     then TM_matched (Tier_2,
                                            (Stdlib.Int.succ 0),
                                            TE_extended_tail_edition_core)
                                     else TM_rejected RR_title_mismatch

(** val try_artist_match :
    thresholds -> reference_facts -> candidate_facts -> bool -> int ->
    tier_match_outcome **)

let try_artist_match th r c artist_ok delta =
  match match_title_tier th r.rf_editions c.cf_editions artist_ok
          c.cf_raw_title_match delta with
  | TM_matched (tier, rank, ev) -> TM_matched (tier, rank, ev)
  | TM_rejected raw_err ->
    (match c.cf_eff_title_match with
     | Some eff_tm ->
       match_title_tier th r.rf_editions c.cf_editions artist_ok eff_tm delta
     | None -> TM_rejected raw_err)

(** val make_verdict :
    candidate_facts -> match_tier -> int -> int -> artist_evidence ->
    title_evidence -> bool -> bool -> accepted_verdict **)

let make_verdict c tier rank delta ae te has_isrc preferred =
  { av_id_rank = c.cf_id_rank; av_tier = tier; av_rank = rank;
    av_duration_delta_s = delta; av_artist_evidence = ae; av_title_evidence =
    te; av_has_isrc = has_isrc; av_preferred_isrc = preferred; av_channel =
    c.cf_channel }

(** val match_non_isrc :
    thresholds -> reference_facts -> candidate_facts -> int -> evaluation **)

let match_non_isrc th r c delta =
  match try_artist_match th r c c.cf_primary_artist_matches delta with
  | TM_matched (tier, rank, te) ->
    EV_accepted
      (make_verdict c tier rank delta AE_primary_artist te c.cf_has_isrc
        c.cf_is_preferred_isrc)
  | TM_rejected primary_err ->
    let alias_ev =
      if (&&) r.rf_has_channel_alias c.cf_alias_artist_matches
      then (match try_artist_match th r c true delta with
            | TM_matched (tier, rank, te) ->
              (match tier with
               | Tier_isrc ->
                 let err =
                   if (<=) delta th.th_youtube_catalog_max_delta
                   then RR_title_mismatch
                   else RR_duration_exceeded
                 in
                 Some (EV_rejected (c.cf_id_rank, err))
               | Tier_1 ->
                 Some (EV_accepted
                   (make_verdict c Tier_2 rank delta
                     AE_cross_script_channel_alias te c.cf_has_isrc
                     c.cf_is_preferred_isrc))
               | Tier_swapped ->
                 let err =
                   if (<=) delta th.th_youtube_catalog_max_delta
                   then RR_title_mismatch
                   else RR_duration_exceeded
                 in
                 Some (EV_rejected (c.cf_id_rank, err))
               | Tier_2 ->
                 let err =
                   if (<=) delta th.th_youtube_catalog_max_delta
                   then RR_title_mismatch
                   else RR_duration_exceeded
                 in
                 Some (EV_rejected (c.cf_id_rank, err)))
            | TM_rejected _ -> None)
      else None
    in
    (match alias_ev with
     | Some ev -> ev
     | None ->
       let swapped_ok =
         match r.rf_swapped_editions with
         | Some sw_ed ->
           (&&)
             ((&&)
               ((&&) ((<=) delta th.th_youtube_catalog_max_delta)
                 (editions_compatible sw_ed c.cf_editions))
               c.cf_swapped_artist_matches)
             c.cf_swapped_title_matches
         | None -> false
       in
       if swapped_ok
       then EV_accepted
              (make_verdict c Tier_swapped 0 delta AE_swapped_youtube_credit
                TE_exact_normalized c.cf_has_isrc c.cf_is_preferred_isrc)
       else EV_rejected (c.cf_id_rank, primary_err))

(** val repaired_is_derivative : reference_facts -> bool **)

let repaired_is_derivative r =
  match r.rf_repaired_editions with
  | Some re -> is_derivative_only re
  | None -> false

(** val decide_candidate :
    thresholds -> reference_facts -> candidate_facts -> evaluation **)

let decide_candidate th r c =
  if (&&) r.rf_is_youtube (is_derivative_only r.rf_editions)
  then EV_rejected (c.cf_id_rank, RR_derivative_only_reference)
  else if (<=) r.rf_duration_s 0
       then EV_rejected (c.cf_id_rank, RR_unmeasured_reference_duration)
       else if (&&) r.rf_is_youtube (repaired_is_derivative r)
            then EV_rejected (c.cf_id_rank, RR_derivative_only_reference)
            else if c.cf_excluded
                 then EV_rejected (c.cf_id_rank, RR_excluded_candidate)
                 else if negb c.cf_playable
                      then EV_rejected (c.cf_id_rank, RR_not_playable)
                      else if (<=) c.cf_duration_s 0
                           then EV_rejected (c.cf_id_rank,
                                  RR_unmeasured_candidate_duration)
                           else let delta =
                                  abs_diff c.cf_duration_s r.rf_duration_s
                                in
                                (match c.cf_isrc_rel with
                                 | IR_none -> match_non_isrc th r c delta
                                 | IR_match ->
                                   if (<=) delta th.th_isrc_max_delta
                                   then EV_accepted
                                          (make_verdict c Tier_isrc 0 delta
                                            AE_primary_artist
                                            TE_isrc_verified true
                                            c.cf_is_preferred_isrc)
                                   else EV_rejected (c.cf_id_rank,
                                          RR_duration_exceeded)
                                 | IR_mismatch ->
                                   EV_rejected (c.cf_id_rank,
                                     RR_isrc_mismatch)
                                 | IR_preferred_match ->
                                   if (<=) delta th.th_isrc_max_delta
                                   then EV_accepted
                                          (make_verdict c Tier_isrc 0 delta
                                            AE_primary_artist
                                            TE_isrc_verified true true)
                                   else match_non_isrc th r c delta)

(** val tier_order : match_tier -> int **)

let tier_order = function
| Tier_isrc -> 0
| Tier_1 -> Stdlib.Int.succ 0
| Tier_swapped -> Stdlib.Int.succ (Stdlib.Int.succ 0)
| Tier_2 -> Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))

(** val pref_order : bool -> int **)

let pref_order = function
| true -> 0
| false -> Stdlib.Int.succ 0

(** val channel_order : channel_kind -> int **)

let channel_order = function
| CK_topic -> 0
| CK_artist -> Stdlib.Int.succ 0
| CK_other -> Stdlib.Int.succ (Stdlib.Int.succ 0)

(** val has_isrc_order : bool -> int **)

let has_isrc_order = function
| true -> 0
| false -> Stdlib.Int.succ 0

(** val better_or_equal : accepted_verdict -> accepted_verdict -> bool **)

let better_or_equal a b =
  let ta = tier_order a.av_tier in
  let tb = tier_order b.av_tier in
  if (<) ta tb
  then true
  else if (<) tb ta
       then false
       else let pa = pref_order a.av_preferred_isrc in
            let pb = pref_order b.av_preferred_isrc in
            if (<) pa pb
            then true
            else if (<) pb pa
                 then false
                 else if (<) a.av_rank b.av_rank
                      then true
                      else if (<) b.av_rank a.av_rank
                           then false
                           else let ca = channel_order a.av_channel in
                                let cb = channel_order b.av_channel in
                                if (<) ca cb
                                then true
                                else if (<) cb ca
                                     then false
                                     else let ha =
                                            has_isrc_order a.av_has_isrc
                                          in
                                          let hb =
                                            has_isrc_order b.av_has_isrc
                                          in
                                          if (<) ha hb
                                          then true
                                          else if (<) hb ha
                                               then false
                                               else if (<)
                                                         a.av_duration_delta_s
                                                         b.av_duration_delta_s
                                                    then true
                                                    else if (<)
                                                              b.av_duration_delta_s
                                                              a.av_duration_delta_s
                                                         then false
                                                         else (<=)
                                                                a.av_id_rank
                                                                b.av_id_rank

(** val better_match :
    accepted_verdict -> accepted_verdict -> accepted_verdict **)

let better_match a b =
  if better_or_equal a b then a else b

(** val select_winner :
    thresholds -> reference_facts -> candidate_facts list -> accepted_verdict
    option **)

let rec select_winner th r = function
| [] -> None
| c :: rest ->
  (match decide_candidate th r c with
   | EV_accepted v ->
     (match select_winner th r rest with
      | Some w -> Some (better_match v w)
      | None -> Some v)
   | EV_rejected (_, _) -> select_winner th r rest)

type pair_choice =
| PC_both
| PC_first
| PC_second

(** val settle_pair :
    thresholds -> int -> int -> int -> bool -> edition_flags -> edition_flags
    -> pair_choice **)

let settle_pair th reference_s first_s second_s isrcs_differ first_ed second_ed =
  if negb isrcs_differ
  then PC_both
  else if (&&)
            ((<=) (abs_diff first_s second_s) th.th_cross_service_max_delta)
            (editions_compatible first_ed second_ed)
       then PC_both
       else if (<) (abs_diff second_s reference_s)
                 (abs_diff first_s reference_s)
            then PC_second
            else PC_first
