
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val option_map : ('a1 -> 'a2) -> 'a1 option -> 'a2 option **)

let option_map f = function
| Some a -> Some (f a)
| None -> None

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val eqb : bool -> bool -> bool **)

let eqb b1 b2 =
  if b1 then if b2 then true else false else if b2 then false else true

module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val firstn : int -> 'a1 list -> 'a1 list **)

let firstn n =
  let rec firstn0 n0 l =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> [])
      (fun n1 -> match l with
                 | [] -> []
                 | a :: l0 -> a :: (firstn0 n1 l0))
      n0
  in firstn0 n

(** val hd : 'a1 -> 'a1 list -> 'a1 **)

let hd default = function
| [] -> default
| x :: _ -> x

(** val last : 'a1 list -> 'a1 -> 'a1 **)

let last l =
  let rec last0 l0 d =
    match l0 with
    | [] -> d
    | a :: l' -> (match l' with
                  | [] -> a
                  | _ :: _ -> last0 l' d)
  in last0 l

(** val rev : 'a1 list -> 'a1 list **)

let rev l =
  let rec rev0 = function
  | [] -> []
  | x :: l' -> app (rev0 l') (x :: [])
  in rev0 l

(** val rev_append : 'a1 list -> 'a1 list -> 'a1 list **)

let rev_append l =
  let rec rev_append0 l0 l' =
    match l0 with
    | [] -> l'
    | a :: l1 -> rev_append0 l1 (a :: l')
  in rev_append0 l

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

(** val fold_right : ('a2 -> 'a1 -> 'a1) -> 'a1 -> 'a2 list -> 'a1 **)

let fold_right f a0 =
  let rec fold_right0 = function
  | [] -> a0
  | b :: l0 -> f b (fold_right0 l0)
  in fold_right0

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

(** val combine : 'a1 list -> 'a2 list -> ('a1 * 'a2) list **)

let combine l =
  let rec combine0 l0 l' =
    match l0 with
    | [] -> []
    | x :: tl ->
      (match l' with
       | [] -> []
       | y :: tl' -> (x, y) :: (combine0 tl tl'))
  in combine0 l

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

let choose_pure_noise_repair is_youtube0 is_topic title_is_pure_noise original_has_content has_feat has_channel =
  if (&&) ((&&) ((&&) is_youtube0 (negb is_topic)) title_is_pure_noise)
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

let cross_script_pair distinct0 a b =
  if distinct0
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

let make_verdict c tier rank delta ae te has_isrc0 preferred =
  { av_id_rank = c.cf_id_rank; av_tier = tier; av_rank = rank;
    av_duration_delta_s = delta; av_artist_evidence = ae; av_title_evidence =
    te; av_has_isrc = has_isrc0; av_preferred_isrc = preferred; av_channel =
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

type kind =
| K_letters
| K_blank
| K_sign

type piece = { p_raw : string; p_folded : string; p_kind : kind;
               p_script : script_class }

type text = piece list

(** val is_letters : piece -> bool **)

let is_letters p =
  match p.p_kind with
  | K_letters -> true
  | K_blank -> false
  | K_sign -> false

(** val is_blank : piece -> bool **)

let is_blank p =
  match p.p_kind with
  | K_letters -> false
  | K_blank -> true
  | K_sign -> false

(** val is_word : string -> piece -> bool **)

let is_word w p =
  (&&) (is_letters p) ((=) p.p_folded w)

(** val is_sign : string -> piece -> bool **)

let is_sign s p =
  match p.p_kind with
  | K_letters -> false
  | K_blank -> false
  | K_sign -> (=) p.p_raw s

(** val one_word : string list -> piece -> bool **)

let one_word ws p =
  existsb (fun w -> is_word w p) ws

(** val one_sign : string list -> piece -> bool **)

let one_sign ss p =
  existsb (fun s -> is_sign s p) ss

(** val join_script : script_class -> script_class -> script_class **)

let join_script a b =
  match a with
  | SC_empty -> b
  | SC_cjk_hangul -> SC_cjk_hangul
  | SC_ascii_only ->
    (match b with
     | SC_empty -> SC_ascii_only
     | SC_cjk_hangul -> SC_cjk_hangul
     | SC_ascii_only -> SC_ascii_only
     | SC_other -> SC_other)
  | SC_other ->
    (match b with
     | SC_empty -> SC_other
     | SC_cjk_hangul -> SC_cjk_hangul
     | SC_ascii_only -> SC_other
     | SC_other -> SC_other)

(** val script_of : text -> script_class **)

let script_of t =
  fold_right (fun p s -> join_script p.p_script s) SC_empty t

(** val has_cjk : text -> bool **)

let has_cjk t =
  match script_of t with
  | SC_empty -> false
  | SC_cjk_hangul -> true
  | SC_ascii_only -> false
  | SC_other -> false

(** val only_ascii : text -> bool **)

let only_ascii t =
  match script_of t with
  | SC_empty -> false
  | SC_cjk_hangul -> false
  | SC_ascii_only -> true
  | SC_other -> false

(** val one_run : piece -> piece -> bool **)

let one_run a b =
  (||) ((&&) (is_letters a) (is_letters b)) ((&&) (is_blank a) (is_blank b))

(** val join_pieces : piece -> piece -> piece **)

let join_pieces a b =
  { p_raw = ((^) a.p_raw b.p_raw); p_folded = ((^) a.p_folded b.p_folded);
    p_kind = a.p_kind; p_script = (join_script a.p_script b.p_script) }

(** val pieces : text -> text **)

let rec pieces = function
| [] -> []
| p :: rest ->
  (match pieces rest with
   | [] -> p :: []
   | q :: more ->
     if one_run p q then (join_pieces p q) :: more else p :: (q :: more))

(** val show : text -> string **)

let show t =
  fold_right (fun p s -> (^) p.p_raw s) "" t

(** val sign_piece : string -> piece **)

let sign_piece s =
  { p_raw = s; p_folded = s; p_kind = K_sign; p_script = SC_ascii_only }

(** val space : piece **)

let space =
  { p_raw = " "; p_folded = " "; p_kind = K_blank; p_script = SC_ascii_only }

(** val nonempty : 'a1 list -> bool **)

let nonempty = function
| [] -> false
| _ :: _ -> true

(** val backwards : text -> text **)

let backwards t =
  rev_append t []

(** val drop_while : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let rec drop_while drop l = match l with
| [] -> []
| x :: rest -> if drop x then drop_while drop rest else l

(** val take_while : (piece -> bool) -> text -> text **)

let rec take_while keep = function
| [] -> []
| p :: rest -> if keep p then p :: (take_while keep rest) else []

(** val skip_blank : text -> text **)

let skip_blank =
  drop_while is_blank

(** val trim : text -> text **)

let trim t =
  backwards (skip_blank (backwards (skip_blank t)))

(** val single_spaced : text -> text **)

let single_spaced t =
  map (fun p -> if is_blank p then space else p) (trim t)

(** val beside : text -> text -> text **)

let beside a b =
  pieces (app a (space :: b))

(** val steps : (text -> text option) -> int -> text -> text **)

let rec steps step most t =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> t)
    (fun more ->
    match step t with
    | Some next -> steps step more next
    | None -> t)
    most

(** val all_steps : (text -> text option) -> text -> text **)

let all_steps step t =
  steps step (length t) t

(** val brackets : (string * string) list **)

let brackets =
  ("(", ")") :: (("[", "]") :: (("{", "}") :: []))

(** val is_opener : piece -> bool **)

let is_opener =
  one_sign (map fst brackets)

(** val is_closer : piece -> bool **)

let is_closer =
  one_sign (map snd brackets)

(** val in_bracket : piece -> bool **)

let in_bracket p =
  negb ((||) (is_opener p) (is_closer p))

(** val partner : (string * string) list -> piece -> string option **)

let partner pairs p =
  option_map snd (find (fun ab -> is_sign (fst ab) p) pairs)

(** val up_to : (piece -> text -> bool) -> text -> (text * text) option **)

let rec up_to ends = function
| [] -> None
| p :: rest ->
  if ends p rest
  then Some ([], rest)
  else (match up_to ends rest with
        | Some p0 -> let (before, after) = p0 in Some ((p :: before), after)
        | None -> None)

(** val up_to_end :
    string -> string -> int -> text -> (text * text) option **)

let rec up_to_end opening closing open0 = function
| [] -> None
| p :: rest ->
  let go_on = fun open1 ->
    match up_to_end opening closing open1 rest with
    | Some p0 -> let (inside, after) = p0 in Some ((p :: inside), after)
    | None -> None
  in
  if is_sign closing p
  then ((fun z s n -> if n <= 0 then z () else s (n - 1))
          (fun _ -> Some ([], rest))
          (fun fewer -> go_on fewer)
          open0)
  else go_on (if is_sign opening p then Stdlib.Int.succ open0 else open0)

(** val last_bracket : text -> (text * text) option **)

let last_bracket t =
  match backwards t with
  | [] -> None
  | c :: back ->
    (match drop_while in_bracket back with
     | [] -> None
     | o :: before ->
       if (&&) (is_closer c) (is_opener o)
       then Some ((trim (backwards before)),
              (backwards (take_while in_bracket back)))
       else None)

(** val before_last_parens : text -> text option **)

let before_last_parens t =
  match backwards t with
  | [] -> None
  | c :: back ->
    if is_sign ")" c
    then (match up_to_end ")" "(" 0 back with
          | Some p0 ->
            let (_, t1) = p0 in
            (match t1 with
             | [] -> None
             | p :: before -> Some (trim (backwards (p :: before))))
          | None -> None)
    else None

type phrase =
| Nothing
| Anything
| One of (piece -> bool)
| Both of phrase * phrase
| Either of phrase * phrase

(** val not_blank : piece -> bool **)

let not_blank p =
  negb (is_blank p)

(** val past_anything : bool -> text -> (text -> 'a1 option) -> 'a1 option **)

let past_anything seen =
  let rec past_anything0 seen0 t k =
    match if seen0 then k t else None with
    | Some v -> Some v
    | None ->
      (match t with
       | [] -> None
       | q :: rest -> past_anything0 ((||) seen0 (not_blank q)) rest k)
  in past_anything0 seen

(** val read : phrase -> text -> (text -> 'a1 option) -> 'a1 option **)

let read p =
  let rec read0 p0 t k =
    match p0 with
    | Nothing -> k t
    | Anything -> past_anything false t k
    | One fits ->
      (match t with
       | [] -> None
       | q :: rest -> if fits q then k rest else None)
    | Both (a, b) -> read0 a t (fun rest -> read0 b rest k)
    | Either (a, b) ->
      (match read0 a t k with
       | Some v -> Some v
       | None -> read0 b t k)
  in read0 p

(** val to_the_end : text -> unit option **)

let to_the_end rest =
  if forallb is_blank rest then Some () else None

(** val is_phrase : phrase -> text -> bool **)

let is_phrase p t =
  match read p t to_the_end with
  | Some _ -> true
  | None -> false

(** val starts : phrase -> text -> bool **)

let starts p t =
  match read p t (fun x -> Some x) with
  | Some _ -> true
  | None -> false

(** val word : string -> phrase **)

let word w =
  One (is_word w)

(** val any_word : string list -> phrase **)

let any_word ws =
  One (one_word ws)

(** val sign : string -> phrase **)

let sign s =
  One (is_sign s)

(** val gap : phrase **)

let gap =
  One is_blank

(** val maybe : phrase -> phrase **)

let maybe p =
  Either (p, Nothing)

(** val spaced : phrase -> phrase -> phrase **)

let spaced a b =
  Both (a, (Both (gap, b)))

(** val any_of : phrase -> phrase list -> phrase **)

let any_of first others =
  fold_left (fun x x0 -> Either (x, x0)) others first

(** val digit : char -> bool **)

let digit c =
  existsb ((=) c)
    ((fun s -> List.init (String.length s) (fun i -> s.[i])) "0123456789")

(** val is_year : piece -> bool **)

let is_year p =
  let cs = (fun s -> List.init (String.length s) (fun i -> s.[i])) p.p_folded
  in
  (&&)
    ((&&) (is_letters p)
      ((=) (length cs) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
        (Stdlib.Int.succ 0))))))
    (forallb digit cs)

(** val year : phrase **)

let year =
  One is_year

(** val music_video : phrase **)

let music_video =
  Either ((word "mv"), (Both ((word "m"), (Both ((sign "/"), (word "v"))))))

(** val lyric_video : phrase **)

let lyric_video =
  Both ((word "lyric"), (maybe (Both (gap, (word "video")))))

(** val upload_label : phrase **)

let upload_label =
  any_of music_video
    (lyric_video :: ((any_word
                       ("audio" :: ("lyrics" :: ("visualizer" :: ("hd" :: ("hq" :: ("4k" :: ("mixed" :: [])))))))) :: ((Both
    ((word "official"),
    (maybe (Both (gap,
      (any_of music_video
        (lyric_video :: ((any_word
                           ("video" :: ("audio" :: ("visualizer" :: [])))) :: (
        (spaced (word "music") (word "video")) :: []))))))))) :: [])))

(** val feat : phrase **)

let feat =
  Both ((any_word ("feat" :: ("ft" :: []))), (maybe (sign ".")))

(** val featuring : phrase **)

let featuring =
  spaced feat Anything

(** val remastered : phrase **)

let remastered =
  Both ((maybe (Both (year, gap))), (Both
    ((any_word ("remaster" :: ("remastered" :: []))),
    (maybe (Both (gap, year))))))

(** val from_a_work : phrase **)

let from_a_work =
  Both ((maybe (Both ((word "theme"), gap))), (spaced (word "from") Anything))

(** val inch_mark : phrase **)

let inch_mark =
  One (one_sign ("\"" :: ("\226\128\157" :: ("'" :: []))))

(** val original_mix : phrase **)

let original_mix =
  spaced (word "original") (Both
    ((maybe (Both ((Either ((any_word ("album" :: ("single" :: []))), (Both
       ((word "12"), (maybe inch_mark))))), gap))),
    (any_word ("mix" :: ("version" :: [])))))

(** val album_version : phrase **)

let album_version =
  Both
    ((spaced (any_word ("album" :: ("single" :: ("radio" :: []))))
       (word "version")),
    (maybe (Both ((maybe gap), (Both ((sign "/"), (Both ((maybe gap),
      (any_word ("mono" :: ("stereo" :: [])))))))))))

(** val mtv_unplugged : phrase **)

let mtv_unplugged =
  spaced (word "mtv") (word "unplugged")

(** val release_label : phrase **)

let release_label =
  any_of remastered (from_a_work :: (original_mix :: (album_version :: ((Both
    (mtv_unplugged,
    (maybe (Both (gap, (spaced (word "in") Anything)))))) :: []))))

(** val bracket_label : phrase **)

let bracket_label =
  any_of upload_label (featuring :: (release_label :: []))

(** val concert : phrase **)

let concert =
  Both
    ((any_of mtv_unplugged
       ((any_word ("acoustic" :: ("unplugged" :: []))) :: ((Both
       ((word "live"), (maybe (Both (gap, (word "acoustic")))))) :: []))),
    (maybe (Both (gap, (spaced (any_word ("at" :: ("in" :: []))) Anything)))))

(** val is_dash : piece -> bool **)

let is_dash =
  one_sign ("-" :: ("\226\128\147" :: ("\226\128\148" :: [])))

(** val dashed : phrase -> phrase **)

let dashed p =
  Both (gap, (Both ((One is_dash), (Both (gap, p)))))

(** val sweep : phrase -> text -> text * (text * text) option **)

let rec sweep label = function
| [] -> ([], None)
| p :: rest ->
  let (kept, ahead) = sweep label rest in
  if is_closer p
  then ((p :: kept), (Some ([], kept)))
  else (match ahead with
        | Some p0 ->
          let (inside, after) = p0 in
          ((if (&&) (is_opener p) (is_phrase label (skip_blank inside))
            then space :: after
            else p :: kept),
          (Some ((p :: inside), after)))
        | None -> ((p :: kept), None))

(** val without_brackets : phrase -> text -> text **)

let without_brackets label t =
  pieces (fst (sweep label t))

(** val cut : phrase -> text -> text **)

let rec cut tail t = match t with
| [] -> []
| p :: rest -> if is_phrase tail t then [] else p :: (cut tail rest)

(** val without_guests : text -> text **)

let without_guests t =
  cut (Both (gap, featuring)) t

(** val without_release : text -> text **)

let without_release t =
  cut (dashed release_label) (without_brackets bracket_label t)

(** val without_labels : text -> text **)

let without_labels t =
  without_guests (without_release t)

(** val begins_with : char list -> char list -> bool **)

let rec begins_with w s =
  match w with
  | [] -> true
  | a :: w' ->
    (match s with
     | [] -> false
     | b :: s' -> (&&) ((=) a b) (begins_with w' s'))

(** val within : char list -> char list -> bool **)

let rec within w s =
  (||) (begins_with w s)
    (match s with
     | [] -> false
     | _ :: rest -> within w rest)

(** val holds : string -> piece -> bool **)

let holds w p =
  (&&) (is_letters p)
    (within ((fun s -> List.init (String.length s) (fun i -> s.[i])) w)
      ((fun s -> List.init (String.length s) (fun i -> s.[i])) p.p_folded))

(** val opens : string -> piece -> bool **)

let opens w p =
  (&&) (is_letters p)
    ((fun s1 s2 ->
     let l1 = String.length s1 and l2 = String.length s2 in
     l1 <= l2 && String.sub s2 0 l1 = s1)
      w p.p_folded)

(** val somewhere : (text -> bool) -> text -> bool **)

let rec somewhere here t = match t with
| [] -> false
| _ :: rest -> (||) (here t) (somewhere here rest)

(** val names_edition : string list -> string list -> text -> bool **)

let names_edition words0 parts0 t =
  existsb (fun p ->
    (||) (one_word words0 p) (existsb (fun w -> holds w p) parts0)) t

(** val backing_words : string list **)

let backing_words =
  "\236\160\156\234\177\176" :: ("\235\178\132\236\160\132" :: ("\235\176\152\236\163\188" :: ("\237\143\172\237\149\168" :: [])))

(** val backing_track : text -> bool **)

let backing_track = function
| [] -> false
| p :: rest ->
  (||) (existsb (fun w -> opens ((^) "mr" w) p) backing_words)
    ((&&) (is_word "mr" p)
      (match skip_blank rest with
       | [] -> true
       | q :: _ ->
         (||)
           ((||)
             (one_sign
               (")" :: ("]" :: ("}" :: ("/" :: ("-" :: ("\226\128\147" :: ("\226\128\148" :: ("," :: []))))))))
               q)
             (existsb (fun w -> opens w q) backing_words))
           (one_word
             ("ver" :: ("version" :: ("track" :: ("only" :: ("inst" :: ("instrumental" :: []))))))
             q)))

(** val instrumental_mark : text -> bool **)

let instrumental_mark = function
| [] -> false
| p :: rest ->
  (&&) (is_word "inst" p)
    (match rest with
     | [] -> true
     | dot :: l ->
       (match l with
        | [] -> true
        | q :: _ -> negb ((&&) (is_sign "." dot) (is_letters q))))

(** val sped_up : text -> bool **)

let sped_up = function
| [] -> false
| p :: l ->
  (match l with
   | [] -> false
   | b :: l0 ->
     (match l0 with
      | [] -> false
      | q :: _ -> (&&) ((&&) (is_word "sped" p) (is_blank b)) (is_word "up" q)))

(** val editions : text -> edition_flags **)

let editions t =
  { ef_live =
    (names_edition ("live" :: [])
      ("\235\157\188\236\157\180\235\184\140" :: []) t);
    ef_unplugged = (names_edition ("unplugged" :: []) [] t); ef_cover =
    (names_edition ("cover" :: []) ("\236\187\164\235\178\132" :: []) t);
    ef_karaoke =
    ((||)
      (names_edition ("karaoke" :: [])
        ("\235\133\184\235\158\152\235\176\169" :: []) t)
      (somewhere backing_track t));
    ef_remix =
    (names_edition ("remix" :: [])
      ("\235\166\172\235\175\185\236\138\164" :: []) t);
    ef_acoustic =
    (names_edition ("acoustic" :: [])
      ("\236\150\180\236\191\160\236\138\164\237\139\177" :: []) t);
    ef_instrumental =
    ((||)
      (names_edition ("instrumental" :: [])
        ("\235\176\152\236\163\188" :: []) t)
      (somewhere instrumental_mark t));
    ef_tempo_shifted =
    ((||) (names_edition ("nightcore" :: ("slowed" :: [])) [] t)
      (somewhere sped_up t)) }

(** val studio_changed : edition_flags -> bool **)

let studio_changed e =
  (||)
    ((||) ((||) ((||) e.ef_cover e.ef_karaoke) e.ef_remix) e.ef_instrumental)
    e.ef_tempo_shifted

(** val any_edition : edition_flags -> bool **)

let any_edition e =
  (||) ((||) ((||) e.ef_live e.ef_unplugged) e.ef_acoustic) (studio_changed e)

(** val before_last_bracket : text -> text option **)

let before_last_bracket t =
  match last_bracket t with
  | Some p -> let (before, _) = p in Some before
  | None -> option_map (all_steps before_last_parens) (before_last_parens t)

(** val plain : text -> text **)

let plain t =
  single_spaced (all_steps before_last_bracket (trim t))

(** val before_plain_bracket : bool -> text -> text option **)

let before_plain_bracket concerts t =
  match last_bracket t with
  | Some p ->
    let (before, inside) = p in
    let e = editions inside in
    if (&&) (any_edition e) (negb ((&&) concerts (negb (studio_changed e))))
    then None
    else Some before
  | None -> None

(** val official_word : phrase **)

let official_word =
  any_word ("official" :: ("oficial" :: []))

(** val channel_label : phrase **)

let channel_label =
  any_of (any_word ("official" :: ("oficial" :: ("vevo" :: [])))) ((Both
    ((word "topic"), (Both ((maybe gap), (sign "-"))))) :: ((Both
    ((any_word ("channel" :: ("music" :: ("youtube" :: [])))), (Both
    ((maybe gap), official_word)))) :: ((Both ((word "channel"), (Both
    ((maybe gap), (Both ((word "artist"), (Both ((maybe gap),
    official_word)))))))) :: [])))

(** val past_channel_label : text -> text option **)

let past_channel_label back =
  read channel_label back (fun rest -> Some (skip_blank rest))

(** val name_of : text -> text **)

let name_of t =
  backwards (all_steps past_channel_label (backwards (trim t)))

(** val asides : int -> text -> text * text list **)

let rec asides fuel t =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> (t, []))
    (fun more ->
    match t with
    | [] -> (t, [])
    | p :: rest ->
      (match match partner brackets p with
             | Some s -> up_to (fun q _ -> is_sign s q) rest
             | None -> None with
       | Some p0 ->
         let (inside, after) = p0 in
         let (base, held) = asides more after in
         ((space :: base), (inside :: held))
       | None -> let (base, held) = asides more rest in ((p :: base), held)))
    fuel

(** val name_and_aliases : text -> text * text list **)

let name_and_aliases credit =
  let (base, held) = asides (length credit) credit in
  ((name_of (pieces base)), (filter nonempty (map name_of held)))

(** val between_names : piece -> bool **)

let between_names =
  one_sign ("," :: ("&" :: ("/" :: [])))

(** val brings_guest : piece -> bool **)

let brings_guest =
  one_word ("feat" :: ("ft" :: []))

(** val word_before : text -> bool **)

let word_before = function
| [] -> false
| b :: l -> (match l with
             | [] -> false
             | _ :: _ -> is_blank b)

(** val word_after : text -> bool **)

let word_after = function
| [] -> false
| b :: l ->
  (match l with
   | [] -> false
   | p :: _ ->
     (&&) (is_blank b) (negb ((||) (between_names p) (brings_guest p))))

(** val names_in : text -> text -> text list **)

let rec names_in name = function
| [] -> (backwards name) :: []
| p :: rest ->
  if between_names p
  then (backwards name) :: (names_in [] rest)
  else if brings_guest p
       then (backwards name) :: (match rest with
                                 | [] -> names_in [] rest
                                 | dot :: more ->
                                   if is_sign "." dot
                                   then names_in [] more
                                   else names_in [] rest)
       else if (&&) ((&&) (is_word "x" p) (word_before name))
                 (word_after rest)
            then (backwards name) :: (names_in [] rest)
            else names_in (p :: name) rest

(** val names : text -> text list **)

let names credit =
  filter nonempty (map single_spaced (names_in [] (trim credit)))

(** val guest : text -> text **)

let rec guest credit = match credit with
| [] -> []
| _ :: rest ->
  (match read (Both (feat, gap)) credit (fun x -> Some x) with
   | Some named -> name_of (take_while in_bracket named)
   | None -> guest rest)

(** val quotes : (string * string) list **)

let quotes =
  ("\"", "\"") :: (("\226\128\156", "\226\128\157") :: (("'",
    "'") :: (("\227\128\140", "\227\128\141") :: (("\227\128\142",
    "\227\128\143") :: []))))

(** val quote_may_end : text -> bool **)

let quote_may_end = function
| [] -> true
| p :: _ ->
  (||) (is_blank p)
    (one_sign
      ("(" :: ("[" :: ("{" :: ("," :: ("." :: (";" :: (":" :: ("!" :: ("?" :: [])))))))))
      p)

(** val unquoted : text -> text **)

let unquoted t =
  let t0 = trim t in
  (match t0 with
   | [] -> []
   | p :: rest ->
     (match match partner quotes p with
            | Some s ->
              up_to (fun q after -> (&&) (is_sign s q) (quote_may_end after))
                rest
            | None -> None with
      | Some p0 ->
        let (inside, after) = p0 in
        (match trim inside with
         | [] -> t0
         | q :: name ->
           (match trim after with
            | [] -> q :: name
            | r :: tail -> app (q :: name) (space :: (r :: tail))))
      | None -> t0))

(** val same_words : string list -> string list -> bool **)

let rec same_words a b =
  match a with
  | [] -> (match b with
           | [] -> true
           | _ :: _ -> false)
  | x :: a' ->
    (match b with
     | [] -> false
     | y :: b' -> (&&) ((=) x y) (same_words a' b'))

(** val distinct :
    (text -> 'a1) -> ('a1 -> 'a1 -> bool) -> 'a1 list -> text list -> text
    list **)

let distinct key_of same =
  let rec distinct0 seen = function
  | [] -> []
  | t :: rest ->
    if existsb (same (key_of t)) seen
    then distinct0 seen rest
    else t :: (distinct0 ((key_of t) :: seen) rest)
  in distinct0

type source_kind =
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Local
| Vault

(** val is_youtube : source_kind -> bool **)

let is_youtube = function
| Apple_music -> false
| Spotify -> false
| Youtube -> true
| Soundcloud -> false
| Local -> false
| Vault -> false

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

(** val plan_editions : plan -> edition_flags **)

let plan_editions p =
  editions (beside p.pl_raw_title p.pl_title)

(** val offered_editions : candidate -> edition_flags **)

let offered_editions c =
  editions
    (match c.c_full_title with
     | Some full -> beside c.c_title full
     | None -> c.c_title)

type planned =
| Planned of plan
| Refused of rejection_reason

(** val topic_artist : text -> text option **)

let topic_artist channel =
  match backwards channel with
  | [] -> None
  | p :: l ->
    (match l with
     | [] -> None
     | b :: l0 ->
       (match l0 with
        | [] -> None
        | d :: l1 ->
          (match l1 with
           | [] -> None
           | c :: before ->
             if (&&)
                  ((&&) ((&&) ((=) p.p_raw "Topic") ((=) b.p_raw " "))
                    (is_sign "-" d))
                  (match rev
                           ((fun s -> List.init (String.length s) (fun i -> s.[i]))
                             c.p_raw) with
                   | [] -> false
                   | last0 :: _ -> (=) last0 ' ')
             then Some (trim (backwards before))
             else None)))

(** val partings : string list **)

let partings =
  "-" :: ("\226\128\147" :: ("\226\128\148" :: ("|" :: [])))

(** val parts : string -> piece -> text -> bool **)

let parts s p = function
| [] -> false
| d :: l ->
  (match l with
   | [] -> false
   | c :: _ -> (&&) ((&&) (is_blank p) (is_sign s d)) (is_blank c))

(** val two_sides : text -> string -> (text * text) option **)

let two_sides t s =
  match up_to (parts s) t with
  | Some p ->
    let (before, t0) = p in
    (match t0 with
     | [] -> None
     | _ :: l ->
       (match l with
        | [] -> None
        | _ :: after ->
          (match trim before with
           | [] -> None
           | p0 :: front ->
             (match trim after with
              | [] -> None
              | q :: back -> Some ((p0 :: front), (q :: back))))))
  | None -> None

(** val first_some : 'a1 option -> 'a1 option -> 'a1 option **)

let first_some a b =
  match a with
  | Some _ -> a
  | None -> b

(** val after_name : text -> text -> text option **)

let rec after_name name t =
  match name with
  | [] -> Some t
  | n :: name' ->
    (match t with
     | [] -> None
     | p :: rest ->
       if (=) n.p_folded p.p_folded then after_name name' rest else None)

(** val some_text : text -> text option **)

let some_text t = match t with
| [] -> None
| _ :: _ -> Some t

(** val after_credit : text -> text option **)

let after_credit rest =
  let (apart, body) =
    match rest with
    | [] -> (false, [])
    | b :: more -> if is_blank b then (true, more) else (false, rest)
  in
  (match body with
   | [] -> None
   | p :: more ->
     if one_sign (":" :: ("/" :: [])) p
     then some_text (skip_blank more)
     else if apart
          then if is_dash p
               then (match more with
                     | [] -> None
                     | b :: song ->
                       if is_blank b then some_text song else None)
               else if is_opener p then None else Some body
          else if one_sign
                    ("\"" :: ("\226\128\156" :: ("\227\128\140" :: ("\227\128\142" :: []))))
                    p
               then Some body
               else None)

(** val shorter : text option -> text option -> text option **)

let shorter a b =
  match a with
  | Some x ->
    (match b with
     | Some y -> if (<=) (length x) (length y) then a else b
     | None -> a)
  | None -> (match b with
             | Some _ -> b
             | None -> b)

(** val past_credit : text list -> text -> text option **)

let past_credit credit t =
  fold_right (fun n best ->
    shorter
      (match after_name n t with
       | Some rest -> after_credit rest
       | None -> None)
      best)
    None credit

(** val most_credits : int **)

let most_credits =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))))))

(** val own_name : text -> text option **)

let own_name inside =
  let t = trim inside in
  if (||) ((||) (starts (Both (feat, gap)) t) (negb (has_cjk t)))
       (any_edition (editions t))
  then None
  else let t0 =
         without_brackets bracket_label (all_steps before_last_parens t)
       in
       let t1 = plain (without_guests t0) in
       if has_cjk t1 then Some t1 else None

(** val find_own_name : int -> text -> text -> text option **)

let rec find_own_name fuel back t =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun more ->
    match t with
    | [] -> None
    | p :: rest ->
      if is_sign "(" p
      then if only_ascii (trim (backwards back))
           then (match up_to_end "(" ")" 0 rest with
                 | Some p0 ->
                   let (inside, after) = p0 in
                   first_some (own_name inside)
                     (find_own_name more (rev_append inside (p :: back))
                       after)
                 | None -> None)
           else None
      else find_own_name more (p :: back) rest)
    fuel

(** val inner_title : text -> text option **)

let inner_title t =
  let t0 = trim t in find_own_name (length t0) [] t0

(** val folded : text -> string **)

let folded t =
  fold_right (fun p s -> (^) p.p_folded s) "" (single_spaced t)

(** val more_queries : int **)

let more_queries =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))

(** val searches : text -> text list -> text list **)

let searches first others =
  app (filter nonempty (first :: []))
    (firstn more_queries
      (distinct folded (=) ((folded first) :: []) (filter nonempty others)))

(** val capital_letters : char list **)

let capital_letters =
  (fun s -> List.init (String.length s) (fun i -> s.[i]))
    "ABCDEFGHIJKLMNOPQRSTUVWXYZ"

(** val capital : char -> char **)

let capital c =
  match find (fun ab -> (=) (fst ab) c)
          (combine
            ((fun s -> List.init (String.length s) (fun i -> s.[i]))
              "abcdefghijklmnopqrstuvwxyz")
            capital_letters) with
  | Some p -> let (_, b) = p in b
  | None -> c

(** val code_char : char -> bool **)

let code_char c =
  (||) (digit c) (existsb ((=) c) capital_letters)

(** val blank_char : char -> bool **)

let blank_char c =
  existsb ((=) c)
    (' ' :: ('\t' :: ('\n' :: ('\011' :: ('\012' :: ('\r' :: []))))))

(** val not_hyphen : char -> bool **)

let not_hyphen c =
  negb ((=) c '-')

(** val isrc_of : string -> string option **)

let isrc_of s =
  let from_end =
    drop_while blank_char
      (rev ((fun s -> List.init (String.length s) (fun i -> s.[i])) s))
  in
  let code =
    map capital (filter not_hyphen (drop_while blank_char (rev from_end)))
  in
  if (&&)
       ((=) (length code) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
         (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
         (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
         (Stdlib.Int.succ 0)))))))))))))
       (forallb code_char code)
  then Some
         ((fun l ->
      let a = Array.of_list l in
      String.init (Array.length a) (fun i -> a.(i)))
           code)
  else None

(** val has_isrc : candidate -> bool **)

let has_isrc c =
  match c.c_isrc with
  | Some _ -> true
  | None -> false

(** val same_isrc : string option -> string option -> bool **)

let same_isrc a b =
  match a with
  | Some x -> (match b with
               | Some y -> (=) x y
               | None -> false)
  | None -> (match b with
             | Some _ -> false
             | None -> false)

(** val isrc_relation_of :
    string option -> string option -> string option -> isrc_relation **)

let isrc_relation_of wanted preferred offered = match offered with
| Some _ ->
  (match wanted with
   | Some _ -> if same_isrc wanted offered then IR_match else IR_mismatch
   | None ->
     if same_isrc preferred offered then IR_preferred_match else IR_none)
| None -> IR_none

(** val words : (string -> text) -> text -> text **)

let words normal t =
  filter is_letters (pieces (normal (show t)))

(** val key : (string -> text) -> text -> string list **)

let key normal t =
  map (fun p -> p.p_raw) (words normal t)

(** val title_key : (string -> text) -> text -> string list **)

let title_key normal t =
  key normal (without_labels t)

(** val core_key : (string -> text) -> bool -> text -> string list **)

let core_key normal concerts t =
  let t0 = trim (without_labels t) in
  let t1 = if concerts then trim (cut (dashed concert) t0) else t0 in
  key normal (all_steps (before_plain_bracket concerts) t1)

(** val same_title : (string -> text) -> text -> text -> bool **)

let same_title normal a b =
  (&&) (nonempty (title_key normal a))
    (same_words (title_key normal a) (title_key normal b))

(** val credited : (string -> text) -> text -> string list list **)

let credited normal credit =
  let (name, aliases) = name_and_aliases credit in
  filter nonempty
    (map (fun n -> key normal (name_of n)) (flat_map names (name :: aliases)))

(** val same_artist : (string -> text) -> text -> text -> bool **)

let same_artist normal a b =
  let ka = key normal (name_of a) in
  let kb = key normal (name_of b) in
  (&&) ((&&) (nonempty ka) (nonempty kb))
    ((||) (same_words ka kb)
      (existsb (fun x -> existsb (same_words x) (credited normal b))
        (credited normal a)))

(** val other_script : (string -> text) -> text -> text -> bool **)

let other_script normal a b =
  cross_script_pair (negb (same_words (key normal a) (key normal b)))
    (script_of (words normal a)) (script_of (words normal b))

(** val long_key : (string -> text) -> text -> bool **)

let long_key normal t =
  match key normal t with
  | [] -> false
  | w :: l ->
    (match l with
     | [] ->
       (match (fun s -> List.init (String.length s) (fun i -> s.[i])) w with
        | [] -> false
        | _ :: l0 -> (match l0 with
                      | [] -> false
                      | _ :: _ -> true))
     | _ :: _ -> true)

(** val title_names : (string -> text) -> text -> text list **)

let title_names normal credit =
  let (name, aliases) = name_and_aliases credit in
  distinct (key normal) same_words []
    (flat_map (fun n ->
      app (filter (fun m -> nonempty (key normal m)) (n :: []))
        (filter (long_key normal) (map name_of (names n))))
      ((name_of credit) :: (name :: aliases)))

(** val song_title : (string -> text) -> text -> text -> text **)

let song_title normal credit title =
  let title0 = trim title in
  let before = title_names normal credit in
  let own = title_key normal title0 in
  if (&&) (nonempty own) (existsb (same_words own) (map (key normal) before))
  then title0
  else (match past_credit before title0 with
        | Some _ ->
          let most =
            if (<=) (length before) most_credits
            then length before
            else most_credits
          in
          let rest =
            steps (fun t -> option_map trim (past_credit before t)) most
              title0
          in
          let song =
            single_spaced (without_brackets bracket_label (unquoted rest))
          in
          if (&&) (nonempty song) (nonempty (key normal song))
          then song
          else title0
        | None -> title0)

(** val only_labels : (string -> text) -> text -> bool **)

let only_labels normal title =
  let t = trim title in
  let inside = skip_blank (drop_while is_opener t) in
  (&&)
    ((&&)
      ((&&) (nonempty t)
        (negb
          (starts (Both ((maybe (Both ((word "theme"), gap))), (Both
            ((word "from"), gap)))) inside)))
      (negb (starts (Both (feat, gap)) inside)))
    ((||)
      (negb
        (nonempty
          (title_key normal
            ((sign_piece "(") :: (app t ((sign_piece ")") :: []))))))
      (negb
        (nonempty
          (title_key normal (space :: ((sign_piece "-") :: (space :: t)))))))

(** val queries :
    text -> text -> text -> text option -> (text * text) option -> text
    list * text option **)

let queries artist raw_title title channel swapped =
  let (base, aliases) = name_and_aliases artist in
  let name = if nonempty base then base else name_of artist in
  let spoken = hd (if nonempty name then name else artist) aliases in
  let short = plain (without_release title) in
  let song =
    hd []
      (filter (fun t -> nonempty (trim t))
        (short :: (title :: (raw_title :: []))))
  in
  let first = trim (beside artist raw_title) in
  let others =
    app (if nonempty short then (beside spoken short) :: [] else [])
      (app
        (match first_some (inner_title raw_title) (inner_title title) with
         | Some own -> (beside spoken own) :: []
         | None -> [])
        (app
          (if (&&) (nonempty title) (negb ((=) (show title) (show raw_title)))
           then (beside spoken title) :: []
           else [])
          (app
            (match channel with
             | Some c -> (beside c song) :: []
             | None -> [])
            (app
              (match names name with
               | [] -> []
               | a :: l ->
                 (match l with
                  | [] -> []
                  | b :: more ->
                    (beside (last more b) song) :: ((beside a song) :: [])))
              (match swapped with
               | Some p -> let (a, t) = p in (beside a t) :: []
               | None -> [])))))
  in
  ((searches first (map trim others)),
  (some_text (trim (beside spoken song))))

(** val names_no_artist : (string -> text) -> text -> bool **)

let names_no_artist normal name =
  existsb (same_words (key normal name))
    (("unknown" :: ("artist" :: [])) :: (("spotify" :: []) :: (("soundcloud" :: []) :: [])))

(** val plan_with :
    (string -> text) -> text -> text -> text option -> (text * text) option
    -> edition_flags option -> plan **)

let plan_with normal artist raw_title channel swapped repaired =
  let title = song_title normal artist raw_title in
  let (searched, storefront) = queries artist raw_title title channel swapped
  in
  { pl_artist = artist; pl_title = title; pl_raw_title = raw_title;
  pl_channel = channel; pl_swapped = swapped; pl_repaired = repaired;
  pl_queries = searched; pl_storefront_query = storefront }

(** val channel_artist : (string -> text) -> text -> text **)

let channel_artist normal channel =
  let name = name_of channel in
  if names_no_artist normal name then [] else name

(** val mended :
    (string -> text) -> bool -> text -> text -> text -> (text * text) option **)

let mended normal topic channel_name credit title =
  match choose_pure_noise_repair true topic (only_labels normal title)
          (nonempty (title_key normal credit)) (nonempty (guest credit))
          (nonempty channel_name) with
  | RC_none -> None
  | RC_use_feat -> Some ((guest credit), (unquoted credit))
  | RC_use_channel -> Some (channel_name, (unquoted credit))

(** val artist_and_song : (string -> text) -> text -> text -> text * text **)

let artist_and_song normal line uploader =
  let uploader0 = trim uploader in
  let owner =
    match topic_artist uploader0 with
    | Some a -> a
    | None -> uploader0
  in
  (match fold_right (fun s found -> first_some (two_sides line s) found) None
           partings with
   | Some p ->
     let (front, back) = p in
     (match mended normal false (channel_artist normal owner) front back with
      | Some said -> said
      | None -> (front, back))
   | None -> (owner, (trim line)))

(** val youtube_plan : (string -> text) -> reference -> planned **)

let youtube_plan normal r =
  let channel = match r.r_channel with
                | Some c -> trim c
                | None -> [] in
  let topic = match topic_artist channel with
              | Some _ -> true
              | None -> false
  in
  let channel_name = if topic then [] else channel_artist normal channel in
  let credit = if topic then name_of channel else r.r_artist in
  let mend = mended normal topic channel_name credit r.r_title in
  let (artist, title) =
    match mend with
    | Some said -> said
    | None -> (credit, r.r_title)
  in
  let repaired = option_map (fun said -> editions (snd said)) mend in
  if match repaired with
     | Some e -> is_derivative_only e
     | None -> false
  then Refused RR_derivative_only_reference
  else let as_artist = name_of (without_brackets bracket_label title) in
       let as_title = name_of artist in
       let swapped =
         if (&&)
              ((&&) ((&&) (negb topic) (nonempty as_artist))
                (nonempty as_title))
              (negb (same_words (key normal as_artist) (key normal as_title)))
         then Some (as_artist, as_title)
         else None
       in
       let alias =
         if (&&) (nonempty channel_name)
              (other_script normal artist channel_name)
         then Some channel_name
         else None
       in
       Planned (plan_with normal artist title alias swapped repaired)

(** val plan_for : (string -> text) -> reference -> planned **)

let plan_for normal r =
  if (&&) (is_youtube r.r_source) (is_derivative_only (editions r.r_title))
  then Refused RR_derivative_only_reference
  else if (<=) r.r_seconds 0
       then Refused RR_unmeasured_reference_duration
       else (match r.r_source with
             | Apple_music ->
               Planned
                 (plan_with normal (trim r.r_artist) (trim r.r_title) None
                   None None)
             | Spotify ->
               Planned
                 (plan_with normal (trim r.r_artist) (trim r.r_title) None
                   None None)
             | Youtube -> youtube_plan normal r
             | Soundcloud ->
               Planned { pl_artist = (trim r.r_artist); pl_title =
                 (trim r.r_title); pl_raw_title = r.r_title; pl_channel =
                 None; pl_swapped = None; pl_repaired = None; pl_queries =
                 []; pl_storefront_query = None }
             | Local ->
               Planned { pl_artist = (trim r.r_artist); pl_title =
                 (trim r.r_title); pl_raw_title = r.r_title; pl_channel =
                 None; pl_swapped = None; pl_repaired = None; pl_queries =
                 []; pl_storefront_query = None }
             | Vault ->
               Planned { pl_artist = (trim r.r_artist); pl_title =
                 (trim r.r_title); pl_raw_title = r.r_title; pl_channel =
                 None; pl_swapped = None; pl_repaired = None; pl_queries =
                 []; pl_storefront_query = None })

(** val title_facts :
    (string -> text) -> text -> text -> candidate -> title_match_facts **)

let title_facts normal title raw_title c =
  let offered = c.c_title in
  { tm_exact = (same_title normal title offered); tm_core =
  ((&&) (nonempty (core_key normal false title))
    (same_words (core_key normal false title) (core_key normal false offered)));
  tm_bilingual =
  ((||)
    (match first_some (inner_title title) (inner_title raw_title) with
     | Some own -> same_title normal own offered
     | None -> false)
    (match first_some (inner_title offered)
             (match c.c_full_title with
              | Some full -> inner_title full
              | None -> None) with
     | Some own -> same_title normal title own
     | None -> false));
  tm_edition_core =
  ((&&)
    ((&&) (any_edition (editions (beside title raw_title)))
      (nonempty (core_key normal true title)))
    (same_words (core_key normal true title) (core_key normal true offered))) }

(** val facts_of_reference : reference -> plan -> reference_facts **)

let facts_of_reference r p =
  { rf_is_youtube = (is_youtube r.r_source); rf_duration_s = r.r_seconds;
    rf_editions = (plan_editions p); rf_repaired_editions = p.pl_repaired;
    rf_has_channel_alias =
    (match p.pl_channel with
     | Some _ -> true
     | None -> false);
    rf_swapped_editions =
    (match p.pl_swapped with
     | Some p0 ->
       let (_, title) = p0 in Some (editions (beside title p.pl_raw_title))
     | None -> None) }

(** val channel_kind_of :
    (string -> text) -> text -> text option -> channel_kind **)

let channel_kind_of normal artist = function
| Some c ->
  if same_words (key normal c) (app (key normal artist) ("topic" :: []))
  then CK_topic
  else if same_words (key normal c) (key normal artist)
       then CK_artist
       else CK_other
| None -> CK_other

(** val facts_of_candidate :
    (string -> text) -> reference -> plan -> string list -> string option ->
    candidate -> candidate_facts **)

let facts_of_candidate normal r p excluded preferred c =
  { cf_id_rank = c.c_rank; cf_excluded = (existsb ((=) c.c_id) excluded);
    cf_playable = c.c_playable; cf_duration_s = c.c_seconds; cf_isrc_rel =
    (isrc_relation_of r.r_isrc preferred c.c_isrc); cf_has_isrc =
    (has_isrc c); cf_is_preferred_isrc = (same_isrc preferred c.c_isrc);
    cf_editions = (offered_editions c); cf_primary_artist_matches =
    (same_artist normal p.pl_artist c.c_artist); cf_alias_artist_matches =
    (match p.pl_channel with
     | Some a -> same_artist normal a c.c_artist
     | None -> false);
    cf_raw_title_match =
    (title_facts normal p.pl_raw_title p.pl_raw_title c);
    cf_eff_title_match =
    (if (&&) (nonempty p.pl_title)
          (negb ((=) (show p.pl_title) (show p.pl_raw_title)))
     then Some (title_facts normal p.pl_title p.pl_raw_title c)
     else None);
    cf_swapped_artist_matches =
    (match p.pl_swapped with
     | Some p0 -> let (a, _) = p0 in same_artist normal a c.c_artist
     | None -> false);
    cf_swapped_title_matches =
    (match p.pl_swapped with
     | Some p0 -> let (_, t) = p0 in same_title normal t c.c_title
     | None -> false);
    cf_channel = (channel_kind_of normal p.pl_artist c.c_channel) }

(** val choose_recording :
    (string -> text) -> reference -> string list -> string option ->
    candidate list -> accepted_verdict option * evaluation list **)

let choose_recording normal r excluded preferred cs =
  match plan_for normal r with
  | Planned p ->
    let rf = facts_of_reference r p in
    let offered = map (facts_of_candidate normal r p excluded preferred) cs in
    ((select_winner default_thresholds rf offered),
    (map (decide_candidate default_thresholds rf) offered))
  | Refused why -> (None, (map (fun c -> EV_rejected (c.c_rank, why)) cs))

(** val settle_services : int -> candidate -> candidate -> pair_choice **)

let settle_services seconds a b =
  settle_pair default_thresholds seconds a.c_seconds b.c_seconds
    ((&&) ((&&) (has_isrc a) (has_isrc b))
      (negb (same_isrc a.c_isrc b.c_isrc)))
    (editions a.c_title) (editions b.c_title)

(** val english_language : phrase **)

let english_language =
  any_word ("english" :: ("spanish" :: ("korean" :: ("japanese" :: []))))

(** val own_language : phrase **)

let own_language =
  any_word
    ("espa\195\177ol" :: ("\237\149\156\234\181\173\236\150\180" :: ("\237\149\156\234\184\128" :: ("\236\152\129\236\150\180" :: ("\236\157\188\235\179\184\236\150\180" :: [])))))

(** val language : phrase **)

let language =
  Either (english_language, own_language)

(** val loosely : phrase -> phrase -> phrase **)

let loosely a b =
  Both (a, (Both ((maybe gap), b)))

(** val and_perhaps : phrase -> phrase **)

let and_perhaps p =
  Both (language, (maybe (Both ((maybe gap), (loosely (sign "/") p)))))

(** val languages : phrase **)

let languages =
  and_perhaps (and_perhaps (and_perhaps language))

(** val after_gap : phrase -> phrase **)

let after_gap p =
  maybe (Both (gap, p))

(** val lyrics_shown : phrase **)

let lyrics_shown =
  Both ((after_gap (word "video")), (after_gap languages))

(** val lyrics_label : phrase **)

let lyrics_label =
  Both ((any_word ("lyric" :: ("lyrics" :: []))), lyrics_shown)

(** val whole_video : phrase **)

let whole_video =
  Either ((spaced (word "music") (word "video")), music_video)

(** val sound_label : phrase **)

let sound_label =
  any_word ("audio" :: ("visualiser" :: ("visualizer" :: [])))

(** val sound_or_video : phrase **)

let sound_or_video =
  Either (sound_label, whole_video)

(** val korean_lyrics : phrase **)

let korean_lyrics =
  any_word ("\234\176\128\236\130\172" :: ("\236\158\144\235\167\137" :: []))

(** val korean_language : phrase **)

let korean_language =
  any_word
    ("\237\149\156\234\184\128" :: ("\237\149\156\234\181\173\236\150\180" :: []))

(** val joined_lyrics : phrase **)

let joined_lyrics =
  any_word
    ("\237\149\156\234\184\128\234\176\128\236\130\172" :: ("\237\149\156\234\184\128\236\158\144\235\167\137" :: ("\237\149\156\234\181\173\236\150\180\234\176\128\236\130\172" :: ("\237\149\156\234\181\173\236\150\180\236\158\144\235\167\137" :: []))))

(** val apart_or_joined : phrase **)

let apart_or_joined =
  Either ((spaced korean_language korean_lyrics), joined_lyrics)

(** val korean_label : phrase **)

let korean_label =
  Either (korean_lyrics, apart_or_joined)

(** val perhaps_official : phrase -> phrase **)

let perhaps_official p =
  Either (p, (spaced (word "official") p))

(** val official_video : phrase **)

let official_video =
  spaced (word "official") (word "video")

(** val known_label : phrase **)

let known_label =
  Either (sound_or_video, lyrics_label)

(** val english_label : phrase **)

let english_label =
  Either (official_video, (perhaps_official known_label))

(** val video_label : phrase **)

let video_label =
  Either (english_label, korean_label)

(** val bracketed : string -> string -> phrase -> phrase **)

let bracketed opening closing p =
  loosely (sign opening) (loosely p (sign closing))

(** val upload_tag : phrase **)

let upload_tag =
  Either ((bracketed "[" "]" video_label), (bracketed "(" ")" video_label))

(** val last_tag : phrase **)

let last_tag =
  Both (upload_tag, (after_gap (spaced (word "subtitulado") language)))

(** val past_tag : text -> text **)

let past_tag t =
  match read upload_tag t (fun x -> Some x) with
  | Some rest -> rest
  | None -> t

(** val untagged : text -> text option **)

let untagged t =
  let rest = trim (past_tag (cut last_tag t)) in
  if (&&) (nonempty rest) ((<) (length rest) (length t))
  then Some rest
  else None

(** val untagged_title : text -> text **)

let untagged_title t =
  all_steps untagged t
