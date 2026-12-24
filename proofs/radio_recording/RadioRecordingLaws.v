(** Which recording on another service is the same as a track.

    The first half decides from facts: edition compatibility, repair of a
    YouTube title that names no song, cross-script channel aliases, the tier of
    each candidate, the winner, and which recording stays when two services
    name different ISRCs. The second half reads titles and credits: it plans
    the searches and makes those facts.

    The OCaml caller gives the characters with their Unicode properties, the
    compatibility form of a text, and the order of the ids. *)

From Stdlib Require Import Ascii String List Bool Arith Lia.
Import ListNotations.

(** ---- Edition compatibility ---- *)

Record edition_flags := {
  ef_live : bool;
  ef_unplugged : bool;
  ef_cover : bool;
  ef_karaoke : bool;
  ef_remix : bool;
  ef_acoustic : bool;
  ef_instrumental : bool;
  ef_tempo_shifted : bool
}.

Definition is_derivative_only (e : edition_flags) : bool :=
  ef_cover e || ef_karaoke e || ef_tempo_shifted e.

Definition is_unplugged_equivalent (e : edition_flags) : bool :=
  (ef_live e || ef_unplugged e)
  && negb (ef_cover e)
  && negb (ef_karaoke e)
  && negb (ef_remix e)
  && negb (ef_instrumental e)
  && negb (ef_tempo_shifted e).

Definition same_editions (a b : edition_flags) : bool :=
  Bool.eqb (ef_live a) (ef_live b)
  && Bool.eqb (ef_unplugged a) (ef_unplugged b)
  && Bool.eqb (ef_cover a) (ef_cover b)
  && Bool.eqb (ef_karaoke a) (ef_karaoke b)
  && Bool.eqb (ef_remix a) (ef_remix b)
  && Bool.eqb (ef_acoustic a) (ef_acoustic b)
  && Bool.eqb (ef_instrumental a) (ef_instrumental b)
  && Bool.eqb (ef_tempo_shifted a) (ef_tempo_shifted b).

(** Equivalence relation treating identical edition sets as compatible and
    placing all live/unplugged/acoustic-only editions containing live or
    unplugged in a single equivalence class. *)
Definition editions_compatible (a b : edition_flags) : bool :=
  same_editions a b || (is_unplugged_equivalent a && is_unplugged_equivalent b).

Lemma same_editions_iff :
  forall a b, same_editions a b = true <-> a = b.
Proof.
  intros [l1 u1 c1 k1 r1 ac1 i1 t1] [l2 u2 c2 k2 r2 ac2 i2 t2].
  unfold same_editions; simpl.
  repeat rewrite andb_true_iff.
  repeat rewrite Bool.eqb_true_iff.
  split.
  - intros [[[[[[[H1 H2] H3] H4] H5] H6] H7] H8]. congruence.
  - intro H. inversion H. repeat split; reflexivity.
Qed.

Theorem editions_compatible_refl :
  forall e, editions_compatible e e = true.
Proof.
  intro e. unfold editions_compatible.
  rewrite (proj2 (same_editions_iff e e) eq_refl).
  reflexivity.
Qed.

Theorem editions_compatible_sym :
  forall a b, editions_compatible a b = editions_compatible b a.
Proof.
  intros a b. unfold editions_compatible.
  assert (Hs : same_editions a b = same_editions b a).
  { destruct (same_editions a b) eqn:Hab, (same_editions b a) eqn:Hba; try reflexivity.
    - apply same_editions_iff in Hab. subst.
      rewrite (proj2 (same_editions_iff b b) eq_refl) in Hba. discriminate.
    - apply same_editions_iff in Hba. subst.
      rewrite (proj2 (same_editions_iff a a) eq_refl) in Hab. discriminate. }
  rewrite Hs, (andb_comm (is_unplugged_equivalent a) (is_unplugged_equivalent b)).
  reflexivity.
Qed.

Theorem editions_compatible_trans :
  forall a b c,
    editions_compatible a b = true ->
    editions_compatible b c = true ->
    editions_compatible a c = true.
Proof.
  intros a b c Hab Hbc.
  unfold editions_compatible in *.
  apply orb_true_iff in Hab.
  apply orb_true_iff in Hbc.
  apply orb_true_iff.
  destruct Hab as [Hab | Hab]; [apply same_editions_iff in Hab; subst b|].
  - exact Hbc.
  - destruct Hbc as [Hbc | Hbc]; [apply same_editions_iff in Hbc; subst c|].
    + right. exact Hab.
    + apply andb_true_iff in Hab as [Ha _].
      apply andb_true_iff in Hbc as [_ Hc].
      right. rewrite Ha, Hc. reflexivity.
Qed.

Theorem derivative_only_excludes_unplugged_equiv :
  forall e, is_derivative_only e = true -> is_unplugged_equivalent e = false.
Proof.
  intros [l u c k r ac i t] H.
  unfold is_derivative_only, is_unplugged_equivalent in *; simpl in *.
  destruct l, u, c, k, r, ac, i, t; simpl in *; try discriminate; reflexivity.
Qed.

(** ---- Pure-noise YouTube title repair ---- *)

Inductive repair_choice :=
| RC_none
| RC_use_feat
| RC_use_channel.

Definition choose_pure_noise_repair
    (is_youtube is_topic title_is_pure_noise original_has_content
     has_feat has_channel : bool) : repair_choice :=
  if is_youtube && negb is_topic && title_is_pure_noise && original_has_content then
    if has_feat then RC_use_feat
    else if has_channel then RC_use_channel
    else RC_none
  else RC_none.

Theorem feat_always_beats_channel :
  forall is_youtube is_topic title_is_pure_noise original_has_content has_channel,
    choose_pure_noise_repair is_youtube is_topic title_is_pure_noise
      original_has_content true has_channel <> RC_use_channel.
Proof.
  intros y tp pn oc hc.
  unfold choose_pure_noise_repair.
  destruct (y && negb tp && pn && oc); discriminate.
Qed.

Theorem feat_selected_when_repair_gated :
  forall has_channel,
    choose_pure_noise_repair true false true true true has_channel = RC_use_feat.
Proof.
  intro hc. reflexivity.
Qed.

Theorem topic_or_non_noise_never_repairs :
  forall is_youtube is_topic title_is_pure_noise original_has_content has_feat has_channel,
    (is_youtube = false \/ is_topic = true \/
     title_is_pure_noise = false \/ original_has_content = false) ->
    choose_pure_noise_repair is_youtube is_topic title_is_pure_noise
      original_has_content has_feat has_channel = RC_none.
Proof.
  intros y tp pn oc hf hc [Hy | [Htp | [Hpn | Hoc]]];
  unfold choose_pure_noise_repair; subst;
  repeat (rewrite ?andb_false_l, ?andb_false_r; simpl); reflexivity.
Qed.

(** ---- Cross-script channel alias classification ---- *)

Inductive script_class :=
| SC_empty
| SC_cjk_hangul
| SC_ascii_only
| SC_other.

Definition cross_script_pair (distinct : bool) (a b : script_class) : bool :=
  if distinct then
    match a, b with
    | SC_cjk_hangul, SC_ascii_only => true
    | SC_ascii_only, SC_cjk_hangul => true
    | SC_empty, SC_empty
    | SC_empty, SC_cjk_hangul
    | SC_empty, SC_ascii_only
    | SC_empty, SC_other
    | SC_cjk_hangul, SC_empty
    | SC_cjk_hangul, SC_cjk_hangul
    | SC_cjk_hangul, SC_other
    | SC_ascii_only, SC_empty
    | SC_ascii_only, SC_ascii_only
    | SC_ascii_only, SC_other
    | SC_other, SC_empty
    | SC_other, SC_cjk_hangul
    | SC_other, SC_ascii_only
    | SC_other, SC_other => false
    end
  else false.

Theorem same_script_never_cross_script :
  forall distinct s, cross_script_pair distinct s s = false.
Proof.
  intros [] []; reflexivity.
Qed.

Theorem cross_script_pair_sym :
  forall distinct a b, cross_script_pair distinct a b = cross_script_pair distinct b a.
Proof.
  intros [] [] []; reflexivity.
Qed.

(** ---- Matching domain types ---- *)

Inductive match_tier :=
| Tier_isrc
| Tier_1
| Tier_swapped
| Tier_2.

Inductive artist_evidence :=
| AE_primary_artist
| AE_cross_script_channel_alias
| AE_swapped_youtube_credit.

Inductive title_evidence :=
| TE_isrc_verified
| TE_exact_normalized
| TE_core_title
| TE_bilingual_inner
| TE_extended_tail_exact
| TE_extended_tail_edition_core.

Inductive rejection_reason :=
| RR_derivative_only_reference
| RR_unmeasured_reference_duration
| RR_excluded_candidate
| RR_not_playable
| RR_unmeasured_candidate_duration
| RR_isrc_mismatch
| RR_duration_exceeded
| RR_edition_incompatible
| RR_artist_mismatch
| RR_title_mismatch.

Inductive isrc_relation :=
| IR_none
| IR_match
| IR_mismatch
| IR_preferred_match.

(** Whose channel publishes a video. A catalogue recording has no channel and
    is [CK_other]. *)
Inductive channel_kind :=
| CK_topic
| CK_artist
| CK_other.

Record thresholds := {
  th_cross_service_max_delta : nat;
  th_youtube_catalog_max_delta : nat;
  th_isrc_max_delta : nat;
  th_extended_tail_max_delta : nat
}.

Definition default_thresholds : thresholds :=
  {| th_cross_service_max_delta := 5;
     th_youtube_catalog_max_delta := 15;
     th_isrc_max_delta := 15;
     th_extended_tail_max_delta := 45 |}.

Record title_match_facts := {
  tm_exact : bool;
  tm_core : bool;
  tm_bilingual : bool;
  tm_edition_core : bool
}.

Record reference_facts := {
  rf_is_youtube : bool;
  rf_duration_s : nat;
  rf_editions : edition_flags;
  rf_repaired_editions : option edition_flags;
  rf_has_channel_alias : bool;
  rf_swapped_editions : option edition_flags
}.

Record candidate_facts := {
  cf_id_rank : nat;
  cf_excluded : bool;
  cf_playable : bool;
  cf_duration_s : nat;
  cf_isrc_rel : isrc_relation;
  cf_has_isrc : bool;
  cf_is_preferred_isrc : bool;
  cf_editions : edition_flags;
  cf_primary_artist_matches : bool;
  cf_alias_artist_matches : bool;
  cf_raw_title_match : title_match_facts;
  cf_eff_title_match : option title_match_facts;
  cf_swapped_artist_matches : bool;
  cf_swapped_title_matches : bool;
  cf_channel : channel_kind
}.

Record accepted_verdict := {
  av_id_rank : nat;
  av_tier : match_tier;
  av_rank : nat;
  av_duration_delta_s : nat;
  av_artist_evidence : artist_evidence;
  av_title_evidence : title_evidence;
  av_has_isrc : bool;
  av_preferred_isrc : bool;
  av_channel : channel_kind
}.

Inductive evaluation :=
| EV_accepted (v : accepted_verdict)
| EV_rejected (id_rank : nat) (reason : rejection_reason).

(** ---- Duration difference and candidate evaluation ---- *)

Definition abs_diff (a b : nat) : nat :=
  if Nat.leb a b then b - a else a - b.

Theorem abs_diff_sym :
  forall a b, abs_diff a b = abs_diff b a.
Proof.
  intros a b. unfold abs_diff.
  destruct (Nat.leb a b) eqn:Hab, (Nat.leb b a) eqn:Hba.
  - apply Nat.leb_le in Hab. apply Nat.leb_le in Hba. lia.
  - reflexivity.
  - reflexivity.
  - apply Nat.leb_gt in Hab. apply Nat.leb_gt in Hba. lia.
Qed.

Theorem abs_diff_eq_zero_iff :
  forall a b, abs_diff a b = 0 <-> a = b.
Proof.
  intros a b. unfold abs_diff.
  destruct (Nat.leb a b) eqn:Hab.
  - apply Nat.leb_le in Hab. lia.
  - apply Nat.leb_gt in Hab. lia.
Qed.

Inductive tier_match_outcome :=
| TM_matched (tier : match_tier) (rank : nat) (ev : title_evidence)
| TM_rejected (reason : rejection_reason).

Definition match_title_tier
    (th : thresholds) (ref_ed cand_ed : edition_flags)
    (artist_ok : bool) (tm : title_match_facts) (delta : nat) : tier_match_outcome :=
  if negb (Nat.leb delta (th_extended_tail_max_delta th)) then
    TM_rejected RR_duration_exceeded
  else if negb (editions_compatible ref_ed cand_ed) then
    TM_rejected RR_edition_incompatible
  else if negb artist_ok then
    TM_rejected RR_artist_mismatch
  else if Nat.leb delta (th_youtube_catalog_max_delta th) && tm_exact tm then
    TM_matched Tier_1 0 TE_exact_normalized
  else if Nat.leb delta (th_cross_service_max_delta th) && tm_core tm then
    TM_matched Tier_1 1 TE_core_title
  else if Nat.leb delta (th_cross_service_max_delta th) && tm_bilingual tm then
    TM_matched Tier_1 1 TE_bilingual_inner
  else if tm_exact tm then
    TM_matched Tier_2 0 TE_extended_tail_exact
  else if tm_edition_core tm then
    TM_matched Tier_2 1 TE_extended_tail_edition_core
  else
    TM_rejected RR_title_mismatch.

Definition try_artist_match
    (th : thresholds) (r : reference_facts) (c : candidate_facts)
    (artist_ok : bool) (delta : nat) : tier_match_outcome :=
  match match_title_tier th (rf_editions r) (cf_editions c) artist_ok
          (cf_raw_title_match c) delta with
  | TM_matched tier rank ev => TM_matched tier rank ev
  | TM_rejected raw_err =>
      match cf_eff_title_match c with
      | Some eff_tm =>
          match_title_tier th (rf_editions r) (cf_editions c) artist_ok eff_tm delta
      | None => TM_rejected raw_err
      end
  end.

Definition make_verdict
    (c : candidate_facts) (tier : match_tier) (rank delta : nat)
    (ae : artist_evidence) (te : title_evidence)
    (has_isrc preferred : bool) : accepted_verdict :=
  {| av_id_rank := cf_id_rank c;
     av_tier := tier;
     av_rank := rank;
     av_duration_delta_s := delta;
     av_artist_evidence := ae;
     av_title_evidence := te;
     av_has_isrc := has_isrc;
     av_preferred_isrc := preferred;
     av_channel := cf_channel c |}.

Definition match_non_isrc
    (th : thresholds) (r : reference_facts) (c : candidate_facts) (delta : nat) : evaluation :=
  match try_artist_match th r c (cf_primary_artist_matches c) delta with
  | TM_matched tier rank te =>
      EV_accepted (make_verdict c tier rank delta AE_primary_artist te
                     (cf_has_isrc c) (cf_is_preferred_isrc c))
  | TM_rejected primary_err =>
      let alias_ev :=
        if rf_has_channel_alias r && cf_alias_artist_matches c then
          match try_artist_match th r c true delta with
          | TM_matched Tier_1 rank te =>
              Some (EV_accepted (make_verdict c Tier_2 rank delta
                                   AE_cross_script_channel_alias te
                                   (cf_has_isrc c) (cf_is_preferred_isrc c)))
          | TM_matched Tier_isrc _ _
          | TM_matched Tier_swapped _ _
          | TM_matched Tier_2 _ _ =>
              let err :=
                if Nat.leb delta (th_youtube_catalog_max_delta th) then
                  RR_title_mismatch
                else
                  RR_duration_exceeded
              in
              Some (EV_rejected (cf_id_rank c) err)
          | TM_rejected _ => None
          end
        else None
      in
      match alias_ev with
      | Some ev => ev
      | None =>
          let swapped_ok :=
            match rf_swapped_editions r with
            | Some sw_ed =>
                Nat.leb delta (th_youtube_catalog_max_delta th)
                && editions_compatible sw_ed (cf_editions c)
                && cf_swapped_artist_matches c
                && cf_swapped_title_matches c
            | None => false
            end
          in
          if swapped_ok then
            EV_accepted (make_verdict c Tier_swapped 0 delta
                           AE_swapped_youtube_credit TE_exact_normalized
                           (cf_has_isrc c) (cf_is_preferred_isrc c))
          else
            EV_rejected (cf_id_rank c) primary_err
      end
  end.

Definition repaired_is_derivative (r : reference_facts) : bool :=
  match rf_repaired_editions r with
  | Some re => is_derivative_only re
  | None => false
  end.

Definition decide_candidate
    (th : thresholds) (r : reference_facts) (c : candidate_facts) : evaluation :=
  if rf_is_youtube r && is_derivative_only (rf_editions r) then
    EV_rejected (cf_id_rank c) RR_derivative_only_reference
  else if Nat.leb (rf_duration_s r) 0 then
    EV_rejected (cf_id_rank c) RR_unmeasured_reference_duration
  else if rf_is_youtube r && repaired_is_derivative r then
    EV_rejected (cf_id_rank c) RR_derivative_only_reference
  else if cf_excluded c then
    EV_rejected (cf_id_rank c) RR_excluded_candidate
  else if negb (cf_playable c) then
    EV_rejected (cf_id_rank c) RR_not_playable
  else if Nat.leb (cf_duration_s c) 0 then
    EV_rejected (cf_id_rank c) RR_unmeasured_candidate_duration
  else
    let delta := abs_diff (cf_duration_s c) (rf_duration_s r) in
    match cf_isrc_rel c with
    | IR_match =>
        if Nat.leb delta (th_isrc_max_delta th) then
          EV_accepted (make_verdict c Tier_isrc 0 delta
                         AE_primary_artist TE_isrc_verified true (cf_is_preferred_isrc c))
        else
          EV_rejected (cf_id_rank c) RR_duration_exceeded
    | IR_mismatch =>
        EV_rejected (cf_id_rank c) RR_isrc_mismatch
    | IR_preferred_match =>
        if Nat.leb delta (th_isrc_max_delta th) then
          EV_accepted (make_verdict c Tier_isrc 0 delta
                         AE_primary_artist TE_isrc_verified true true)
        else
          match_non_isrc th r c delta
    | IR_none =>
        match_non_isrc th r c delta
    end.

(** ---- Candidate decision laws ---- *)

Theorem accepted_is_playable_nonexcluded_and_measured :
  forall th r c v,
    decide_candidate th r c = EV_accepted v ->
    cf_excluded c = false /\
    cf_playable c = true /\
    0 < cf_duration_s c /\
    0 < rf_duration_s r /\
    (rf_is_youtube r = true ->
       is_derivative_only (rf_editions r) = false /\ repaired_is_derivative r = false).
Proof.
  intros th r c v H.
  unfold decide_candidate in H.
  destruct (rf_is_youtube r && is_derivative_only (rf_editions r)) eqn:Hd; [discriminate|].
  destruct (Nat.leb (rf_duration_s r) 0) eqn:Hrd; [discriminate|].
  destruct (rf_is_youtube r && repaired_is_derivative r) eqn:Hrpd; [discriminate|].
  destruct (cf_excluded c) eqn:Hex; [discriminate|].
  destruct (cf_playable c) eqn:Hpl; simpl in H; [|discriminate].
  destruct (Nat.leb (cf_duration_s c) 0) eqn:Hcd; [discriminate|].
  apply Nat.leb_gt in Hrd.
  apply Nat.leb_gt in Hcd.
  split; [reflexivity|].
  split; [reflexivity|].
  split; [exact Hcd|].
  split; [exact Hrd|].
  intro Hy. rewrite Hy in Hd, Hrpd. simpl in Hd, Hrpd. auto.
Qed.

Theorem repaired_derivative_always_rejected :
  forall th r c,
    rf_is_youtube r = true ->
    repaired_is_derivative r = true ->
    exists reason, decide_candidate th r c = EV_rejected (cf_id_rank c) reason.
Proof.
  intros th r c Hy Hrpd.
  unfold decide_candidate.
  rewrite Hy, Hrpd; simpl.
  destruct (is_derivative_only (rf_editions r)); [eexists; reflexivity|].
  destruct (Nat.leb (rf_duration_s r) 0); eexists; reflexivity.
Qed.

Theorem isrc_mismatch_always_rejected :
  forall th r c,
    cf_isrc_rel c = IR_mismatch ->
    exists reason, decide_candidate th r c = EV_rejected (cf_id_rank c) reason.
Proof.
  intros th r c Hmis.
  unfold decide_candidate.
  destruct (rf_is_youtube r && is_derivative_only (rf_editions r)); [eexists; reflexivity|].
  destruct (Nat.leb (rf_duration_s r) 0); [eexists; reflexivity|].
  destruct (rf_is_youtube r && repaired_is_derivative r); [eexists; reflexivity|].
  destruct (cf_excluded c); [eexists; reflexivity|].
  destruct (negb (cf_playable c)); [eexists; reflexivity|].
  destruct (Nat.leb (cf_duration_s c) 0); [eexists; reflexivity|].
  rewrite Hmis. eexists; reflexivity.
Qed.

Theorem preferred_isrc_promoted_within_threshold :
  forall th r c,
    (rf_is_youtube r = true ->
       is_derivative_only (rf_editions r) = false /\ repaired_is_derivative r = false) ->
    0 < rf_duration_s r ->
    cf_excluded c = false ->
    cf_playable c = true ->
    0 < cf_duration_s c ->
    cf_isrc_rel c = IR_preferred_match ->
    abs_diff (cf_duration_s c) (rf_duration_s r) <= th_isrc_max_delta th ->
    exists v,
      decide_candidate th r c = EV_accepted v /\
      av_tier v = Tier_isrc /\
      av_title_evidence v = TE_isrc_verified /\
      av_preferred_isrc v = true.
Proof.
  intros th r c Hyt Hrd Hex Hpl Hcd Hpref Hdelta.
  unfold decide_candidate.
  assert (Hd1 : rf_is_youtube r && is_derivative_only (rf_editions r) = false).
  { destruct (rf_is_youtube r) eqn:Hy; [|reflexivity].
    simpl. exact (proj1 (Hyt eq_refl)). }
  assert (Hd2 : rf_is_youtube r && repaired_is_derivative r = false).
  { destruct (rf_is_youtube r) eqn:Hy; [|reflexivity].
    simpl. exact (proj2 (Hyt eq_refl)). }
  rewrite Hd1, Hd2, Hex, Hpl, Hpref. simpl.
  rewrite (proj2 (Nat.leb_gt (rf_duration_s r) 0) Hrd).
  rewrite (proj2 (Nat.leb_gt (cf_duration_s c) 0) Hcd).
  rewrite (proj2 (Nat.leb_le _ _) Hdelta).
  eexists. repeat split; reflexivity.
Qed.

Lemma match_non_isrc_alias_tier2 :
  forall th r c delta v,
    match_non_isrc th r c delta = EV_accepted v ->
    av_artist_evidence v = AE_cross_script_channel_alias ->
    av_tier v = Tier_2.
Proof.
  intros th r c delta v H Hae.
  unfold match_non_isrc in H.
  destruct (try_artist_match th r c (cf_primary_artist_matches c) delta).
  - injection H as Hv. subst v. discriminate Hae.
  - destruct (rf_has_channel_alias r && cf_alias_artist_matches c).
    + destruct (try_artist_match th r c true delta) as [t rank te | _].
      * destruct t; try discriminate H.
        injection H as Hv. subst v. reflexivity.
      * destruct (match rf_swapped_editions r with
                  | Some sw_ed =>
                      Nat.leb delta (th_youtube_catalog_max_delta th) &&
                      editions_compatible sw_ed (cf_editions c) &&
                      cf_swapped_artist_matches c && cf_swapped_title_matches c
                  | None => false
                  end); [injection H as Hv; subst v; discriminate Hae | discriminate H].
    + destruct (match rf_swapped_editions r with
                | Some sw_ed =>
                    Nat.leb delta (th_youtube_catalog_max_delta th) &&
                    editions_compatible sw_ed (cf_editions c) &&
                    cf_swapped_artist_matches c && cf_swapped_title_matches c
                | None => false
                end); [injection H as Hv; subst v; discriminate Hae | discriminate H].
Qed.

Theorem cross_script_alias_capped_to_tier2 :
  forall th r c v,
    decide_candidate th r c = EV_accepted v ->
    av_artist_evidence v = AE_cross_script_channel_alias ->
    av_tier v = Tier_2.
Proof.
  intros th r c v H Hae.
  unfold decide_candidate in H.
  destruct (rf_is_youtube r && is_derivative_only (rf_editions r)); [discriminate|].
  destruct (Nat.leb (rf_duration_s r) 0); [discriminate|].
  destruct (rf_is_youtube r && repaired_is_derivative r); [discriminate|].
  destruct (cf_excluded c); [discriminate|].
  destruct (negb (cf_playable c)); [discriminate|].
  destruct (Nat.leb (cf_duration_s c) 0); [discriminate|].
  destruct (cf_isrc_rel c).
  - eapply match_non_isrc_alias_tier2; eassumption.
  - destruct (Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th));
      [injection H as Hv; subst v; discriminate Hae | discriminate H].
  - discriminate H.
  - destruct (Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th));
      [injection H as Hv; subst v; discriminate Hae | eapply match_non_isrc_alias_tier2; eassumption].
Qed.

Lemma match_non_isrc_swapped_tier :
  forall th r c delta v,
    match_non_isrc th r c delta = EV_accepted v ->
    av_artist_evidence v = AE_swapped_youtube_credit ->
    av_tier v = Tier_swapped.
Proof.
  intros th r c delta v H Hae.
  unfold match_non_isrc in H.
  destruct (try_artist_match th r c (cf_primary_artist_matches c) delta).
  - injection H as Hv. subst v. discriminate Hae.
  - destruct (rf_has_channel_alias r && cf_alias_artist_matches c).
    + destruct (try_artist_match th r c true delta) as [t rank te | _].
      * destruct t; try discriminate H.
        injection H as Hv. subst v. discriminate Hae.
      * destruct (match rf_swapped_editions r with
                  | Some sw_ed =>
                      Nat.leb delta (th_youtube_catalog_max_delta th) &&
                      editions_compatible sw_ed (cf_editions c) &&
                      cf_swapped_artist_matches c && cf_swapped_title_matches c
                  | None => false
                  end); [injection H as Hv; subst v; reflexivity | discriminate H].
    + destruct (match rf_swapped_editions r with
                | Some sw_ed =>
                    Nat.leb delta (th_youtube_catalog_max_delta th) &&
                    editions_compatible sw_ed (cf_editions c) &&
                    cf_swapped_artist_matches c && cf_swapped_title_matches c
                | None => false
                end); [injection H as Hv; subst v; reflexivity | discriminate H].
Qed.

Theorem swapped_credit_is_tier_swapped :
  forall th r c v,
    decide_candidate th r c = EV_accepted v ->
    av_artist_evidence v = AE_swapped_youtube_credit ->
    av_tier v = Tier_swapped.
Proof.
  intros th r c v H Hae.
  unfold decide_candidate in H.
  destruct (rf_is_youtube r && is_derivative_only (rf_editions r)); [discriminate|].
  destruct (Nat.leb (rf_duration_s r) 0); [discriminate|].
  destruct (rf_is_youtube r && repaired_is_derivative r); [discriminate|].
  destruct (cf_excluded c); [discriminate|].
  destruct (negb (cf_playable c)); [discriminate|].
  destruct (Nat.leb (cf_duration_s c) 0); [discriminate|].
  destruct (cf_isrc_rel c).
  - eapply match_non_isrc_swapped_tier; eassumption.
  - destruct (Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th));
      [injection H as Hv; subst v; discriminate Hae | discriminate H].
  - discriminate H.
  - destruct (Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th));
      [injection H as Hv; subst v; discriminate Hae | eapply match_non_isrc_swapped_tier; eassumption].
Qed.

(** ---- Ranking and deterministic winner selection ---- *)

Definition tier_order (t : match_tier) : nat :=
  match t with
  | Tier_isrc => 0
  | Tier_1 => 1
  | Tier_swapped => 2
  | Tier_2 => 3
  end.

Definition pref_order (preferred : bool) : nat :=
  if preferred then 0 else 1.

Definition channel_order (k : channel_kind) : nat :=
  match k with
  | CK_topic => 0
  | CK_artist => 1
  | CK_other => 2
  end.

Definition has_isrc_order (has_isrc : bool) : nat :=
  if has_isrc then 0 else 1.

Definition better_or_equal (a b : accepted_verdict) : bool :=
  let ta := tier_order (av_tier a) in
  let tb := tier_order (av_tier b) in
  if Nat.ltb ta tb then true
  else if Nat.ltb tb ta then false
  else
    let pa := pref_order (av_preferred_isrc a) in
    let pb := pref_order (av_preferred_isrc b) in
    if Nat.ltb pa pb then true
    else if Nat.ltb pb pa then false
    else if Nat.ltb (av_rank a) (av_rank b) then true
    else if Nat.ltb (av_rank b) (av_rank a) then false
    else
      let ca := channel_order (av_channel a) in
      let cb := channel_order (av_channel b) in
      if Nat.ltb ca cb then true
      else if Nat.ltb cb ca then false
      else
        let ha := has_isrc_order (av_has_isrc a) in
        let hb := has_isrc_order (av_has_isrc b) in
        if Nat.ltb ha hb then true
        else if Nat.ltb hb ha then false
        else if Nat.ltb (av_duration_delta_s a) (av_duration_delta_s b) then true
        else if Nat.ltb (av_duration_delta_s b) (av_duration_delta_s a) then false
        else Nat.leb (av_id_rank a) (av_id_rank b).

Theorem tier_isrc_beats_all_other_tiers :
  forall a b,
    av_tier a = Tier_isrc ->
    av_tier b <> Tier_isrc ->
    better_or_equal a b = true /\ better_or_equal b a = false.
Proof.
  intros a b Ha Hb.
  unfold better_or_equal. rewrite Ha.
  destruct (av_tier b); try contradiction; simpl; split; reflexivity.
Qed.

Theorem tier1_beats_tier2 :
  forall a b,
    av_tier a = Tier_1 ->
    av_tier b = Tier_2 ->
    better_or_equal a b = true /\ better_or_equal b a = false.
Proof.
  intros a b Ha Hb.
  unfold better_or_equal. rewrite Ha, Hb.
  simpl. split; reflexivity.
Qed.

Theorem preferred_isrc_breaks_same_tier_tie :
  forall a b,
    av_tier a = av_tier b ->
    av_preferred_isrc a = true ->
    av_preferred_isrc b = false ->
    better_or_equal a b = true /\ better_or_equal b a = false.
Proof.
  intros a b Ht Ha Hb.
  unfold better_or_equal. rewrite Ht, Ha, Hb.
  rewrite Nat.ltb_irrefl. simpl. split; reflexivity.
Qed.

(** Among equally good titles, the artist's "Topic" channel holds the recording
    itself. A video on another channel can have an intro or an outro. *)
Theorem topic_channel_breaks_same_rank_tie :
  forall a b,
    av_tier a = av_tier b ->
    av_preferred_isrc a = av_preferred_isrc b ->
    av_rank a = av_rank b ->
    av_channel a = CK_topic ->
    av_channel b <> CK_topic ->
    better_or_equal a b = true /\ better_or_equal b a = false.
Proof.
  intros a b Ht Hp Hr Ha Hb.
  unfold better_or_equal. rewrite Ht, Hp, Hr, Ha.
  repeat rewrite Nat.ltb_irrefl.
  destruct (av_channel b); try contradiction; simpl; split; reflexivity.
Qed.

Theorem has_isrc_breaks_same_rank_tie :
  forall a b,
    av_tier a = av_tier b ->
    av_preferred_isrc a = av_preferred_isrc b ->
    av_rank a = av_rank b ->
    av_channel a = av_channel b ->
    av_has_isrc a = true ->
    av_has_isrc b = false ->
    better_or_equal a b = true /\ better_or_equal b a = false.
Proof.
  intros a b Ht Hp Hr Hc Ha Hb.
  unfold better_or_equal. rewrite Ht, Hp, Hr, Hc, Ha, Hb.
  repeat rewrite Nat.ltb_irrefl. simpl. split; reflexivity.
Qed.

Theorem better_or_equal_refl :
  forall a, better_or_equal a a = true.
Proof.
  intro a. unfold better_or_equal.
  repeat rewrite Nat.ltb_irrefl.
  apply Nat.leb_refl.
Qed.

Theorem better_or_equal_total :
  forall a b, better_or_equal a b = true \/ better_or_equal b a = true.
Proof.
  intros a b. unfold better_or_equal.
  destruct (Nat.ltb (tier_order (av_tier a)) (tier_order (av_tier b))) eqn:H1; [left; reflexivity|].
  destruct (Nat.ltb (tier_order (av_tier b)) (tier_order (av_tier a))) eqn:H2; [right; reflexivity|].
  destruct (Nat.ltb (pref_order (av_preferred_isrc a)) (pref_order (av_preferred_isrc b))) eqn:H3; [left; reflexivity|].
  destruct (Nat.ltb (pref_order (av_preferred_isrc b)) (pref_order (av_preferred_isrc a))) eqn:H4; [right; reflexivity|].
  destruct (Nat.ltb (av_rank a) (av_rank b)) eqn:H5; [left; reflexivity|].
  destruct (Nat.ltb (av_rank b) (av_rank a)) eqn:H6; [right; reflexivity|].
  destruct (Nat.ltb (channel_order (av_channel a)) (channel_order (av_channel b))) eqn:C1; [left; reflexivity|].
  destruct (Nat.ltb (channel_order (av_channel b)) (channel_order (av_channel a))) eqn:C2; [right; reflexivity|].
  destruct (Nat.ltb (has_isrc_order (av_has_isrc a)) (has_isrc_order (av_has_isrc b))) eqn:H7; [left; reflexivity|].
  destruct (Nat.ltb (has_isrc_order (av_has_isrc b)) (has_isrc_order (av_has_isrc a))) eqn:H8; [right; reflexivity|].
  destruct (Nat.ltb (av_duration_delta_s a) (av_duration_delta_s b)) eqn:H9; [left; reflexivity|].
  destruct (Nat.ltb (av_duration_delta_s b) (av_duration_delta_s a)) eqn:H10; [right; reflexivity|].
  destruct (Nat.leb (av_id_rank a) (av_id_rank b)) eqn:H11; [left; reflexivity|].
  right. apply Nat.leb_gt in H11. apply Nat.leb_le. lia.
Qed.

Lemma lex_step_trans :
  forall (xa xb xc : nat) (kab kbc kac : bool),
    (xa = xb -> xb = xc -> kab = true -> kbc = true -> kac = true) ->
    (if Nat.ltb xa xb then true else if Nat.ltb xb xa then false else kab) = true ->
    (if Nat.ltb xb xc then true else if Nat.ltb xc xb then false else kbc) = true ->
    (if Nat.ltb xa xc then true else if Nat.ltb xc xa then false else kac) = true.
Proof.
  intros xa xb xc kab kbc kac Hk H1 H2.
  destruct (Nat.ltb xa xb) eqn:E1, (Nat.ltb xb xa) eqn:E2,
           (Nat.ltb xb xc) eqn:E3, (Nat.ltb xc xb) eqn:E4,
           (Nat.ltb xa xc) eqn:E5, (Nat.ltb xc xa) eqn:E6;
  repeat match goal with
  | H : Nat.ltb _ _ = true |- _ => apply Nat.ltb_lt in H
  | H : Nat.ltb _ _ = false |- _ => apply Nat.ltb_ge in H
  end; try reflexivity; try discriminate; try lia.
  apply Hk; [lia | lia | exact H1 | exact H2].
Qed.

Theorem better_or_equal_trans :
  forall a b c,
    better_or_equal a b = true ->
    better_or_equal b c = true ->
    better_or_equal a c = true.
Proof.
  intros a b c Hab Hbc.
  unfold better_or_equal in *.
  eapply lex_step_trans with (xb := tier_order (av_tier b)); [|exact Hab|exact Hbc].
  intros _ _ Hab1 Hbc1.
  eapply lex_step_trans with (xb := pref_order (av_preferred_isrc b)); [|exact Hab1|exact Hbc1].
  intros _ _ Hab2 Hbc2.
  eapply lex_step_trans with (xb := av_rank b); [|exact Hab2|exact Hbc2].
  intros _ _ Hab3 Hbc3.
  eapply lex_step_trans with (xb := channel_order (av_channel b)); [|exact Hab3|exact Hbc3].
  intros _ _ Hab4 Hbc4.
  eapply lex_step_trans with (xb := has_isrc_order (av_has_isrc b)); [|exact Hab4|exact Hbc4].
  intros _ _ Hab5 Hbc5.
  eapply lex_step_trans with (xb := av_duration_delta_s b); [|exact Hab5|exact Hbc5].
  intros _ _ Hab6 Hbc6.
  apply Nat.leb_le in Hab6. apply Nat.leb_le in Hbc6. apply Nat.leb_le. lia.
Qed.

Definition better_match (a b : accepted_verdict) : accepted_verdict :=
  if better_or_equal a b then a else b.

Fixpoint select_winner (th : thresholds) (r : reference_facts)
    (cs : list candidate_facts) : option accepted_verdict :=
  match cs with
  | [] => None
  | c :: rest =>
      match decide_candidate th r c, select_winner th r rest with
      | EV_accepted v, None => Some v
      | EV_accepted v, Some w => Some (better_match v w)
      | EV_rejected _ _, w => w
      end
  end.

Theorem select_winner_sound :
  forall th r cs v,
    select_winner th r cs = Some v ->
    exists c, In c cs /\ decide_candidate th r c = EV_accepted v.
Proof.
  intros th r cs. induction cs as [|c rest IH]; intros v H; simpl in H.
  - discriminate H.
  - destruct (decide_candidate th r c) eqn:Hc; destruct (select_winner th r rest) as [w|] eqn:Hr.
    + injection H as Hv. unfold better_match in Hv.
      destruct (better_or_equal v0 w).
      * subst v0. exists c. split; [left; reflexivity | exact Hc].
      * subst w. destruct (IH v eq_refl) as [c' [Hin Hdec]].
        exists c'. split; [right; exact Hin | exact Hdec].
    + injection H as Hv. subst v0. exists c. split; [left; reflexivity | exact Hc].
    + destruct (IH v H) as [c' [Hin Hdec]].
      exists c'. split; [right; exact Hin | exact Hdec].
    + discriminate H.
Qed.

Theorem select_winner_complete :
  forall th r cs c v,
    In c cs ->
    decide_candidate th r c = EV_accepted v ->
    exists w, select_winner th r cs = Some w.
Proof.
  intros th r cs. induction cs as [|x rest IH]; intros c v Hin Hdec; simpl in *.
  - contradiction.
  - destruct Hin as [Heq | Hin].
    + subst x. rewrite Hdec.
      destruct (select_winner th r rest); eexists; reflexivity.
    + destruct (IH c v Hin Hdec) as [w Hw]. rewrite Hw.
      destruct (decide_candidate th r x); eexists; reflexivity.
Qed.

Theorem select_winner_optimal :
  forall th r cs w c v,
    select_winner th r cs = Some w ->
    In c cs ->
    decide_candidate th r c = EV_accepted v ->
    better_or_equal w v = true.
Proof.
  intros th r cs. induction cs as [|x rest IH]; intros w c v Hsel Hin Hdec; simpl in *.
  - discriminate Hsel.
  - destruct Hin as [Heq | Hin].
    + subst x. rewrite Hdec in Hsel.
      destruct (select_winner th r rest) as [r_w|] eqn:Hr.
      * injection Hsel as Hw. subst w. unfold better_match.
        destruct (better_or_equal v r_w) eqn:Hvr.
        -- apply better_or_equal_refl.
        -- destruct (better_or_equal_total v r_w) as [H1 | H2]; [congruence | exact H2].
      * injection Hsel as Hw. subst w. apply better_or_equal_refl.
    + destruct (decide_candidate th r x) as [vx|] eqn:Hx;
        destruct (select_winner th r rest) as [r_w|] eqn:Hr.
      * injection Hsel as Hw. subst w.
        pose proof (IH r_w c v eq_refl Hin Hdec) as Hopt.
        unfold better_match.
        destruct (better_or_equal vx r_w) eqn:Hvr.
        -- eapply better_or_equal_trans; eassumption.
        -- exact Hopt.
      * destruct (select_winner_complete th r rest c v Hin Hdec) as [r_w' Hr'].
        congruence.
      * exact (IH w c v Hsel Hin Hdec).
      * discriminate Hsel.
Qed.

(** ---- Two services that name different ISRCs ---- *)

Inductive pair_choice :=
| PC_both
| PC_first
| PC_second.

(** Each service answered on its own for the same YouTube track. Two ISRCs can
    still name one recording, because a reissue gets its own. Both stay if they
    are as long as each other and of the same edition. Otherwise one of them is
    another recording: the one closer in length to the track stays, and the
    first on a tie. *)
Definition settle_pair
    (th : thresholds) (reference_s first_s second_s : nat) (isrcs_differ : bool)
    (first_ed second_ed : edition_flags) : pair_choice :=
  if negb isrcs_differ then PC_both
  else if Nat.leb (abs_diff first_s second_s) (th_cross_service_max_delta th)
          && editions_compatible first_ed second_ed then PC_both
  else if Nat.ltb (abs_diff second_s reference_s) (abs_diff first_s reference_s) then PC_second
  else PC_first.

Theorem pair_stays_whole_iff :
  forall th reference_s first_s second_s isrcs_differ first_ed second_ed,
    settle_pair th reference_s first_s second_s isrcs_differ first_ed second_ed = PC_both <->
    isrcs_differ = false \/
    (abs_diff first_s second_s <= th_cross_service_max_delta th /\
     editions_compatible first_ed second_ed = true).
Proof.
  intros th reference_s first_s second_s isrcs_differ first_ed second_ed.
  unfold settle_pair.
  destruct isrcs_differ; cbn [negb].
  - destruct (Nat.leb (abs_diff first_s second_s) (th_cross_service_max_delta th)) eqn:Hlen;
      destruct (editions_compatible first_ed second_ed) eqn:Hed; cbn [andb].
    + split; [|reflexivity].
      intros _. right. split; [apply Nat.leb_le; exact Hlen | reflexivity].
    + split.
      * destruct (Nat.ltb (abs_diff second_s reference_s) (abs_diff first_s reference_s));
          intro H; discriminate H.
      * intros [H | [_ H]]; discriminate H.
    + split.
      * destruct (Nat.ltb (abs_diff second_s reference_s) (abs_diff first_s reference_s));
          intro H; discriminate H.
      * intros [H | [H _]]; [discriminate H|].
        apply Nat.leb_le in H. rewrite H in Hlen. discriminate Hlen.
    + split.
      * destruct (Nat.ltb (abs_diff second_s reference_s) (abs_diff first_s reference_s));
          intro H; discriminate H.
      * intros [H | [_ H]]; discriminate H.
  - split; [|reflexivity].
    intros _. left. reflexivity.
Qed.

Theorem pair_drops_the_farther_one :
  forall th reference_s first_s second_s isrcs_differ first_ed second_ed,
    (settle_pair th reference_s first_s second_s isrcs_differ first_ed second_ed = PC_first ->
     abs_diff first_s reference_s <= abs_diff second_s reference_s) /\
    (settle_pair th reference_s first_s second_s isrcs_differ first_ed second_ed = PC_second ->
     abs_diff second_s reference_s < abs_diff first_s reference_s).
Proof.
  intros th reference_s first_s second_s isrcs_differ first_ed second_ed.
  unfold settle_pair.
  destruct (negb isrcs_differ); [split; intro H; discriminate H|].
  destruct (Nat.leb (abs_diff first_s second_s) (th_cross_service_max_delta th)
            && editions_compatible first_ed second_ed);
    [split; intro H; discriminate H|].
  destruct (Nat.ltb (abs_diff second_s reference_s) (abs_diff first_s reference_s)) eqn:Hcmp.
  - split; [intro H; discriminate H|].
    intros _. apply Nat.ltb_lt. exact Hcmp.
  - split; [|intro H; discriminate H].
    intros _. apply Nat.ltb_ge. exact Hcmp.
Qed.

(** ---- What a text is made of ---- *)

(** The caller knows each character: its bytes, its bytes in folded case, its
    kind and its script. A run of letters is one piece and so is a run of
    blanks. Any other character is a sign on its own. Everything a title or a
    credit says is read from these pieces. *)
Inductive kind :=
| K_letters
| K_blank
| K_sign.

Record piece := {
  p_raw : string;
  p_folded : string;
  p_kind : kind;
  p_script : script_class
}.

Definition text := list piece.

Definition is_letters (p : piece) : bool :=
  match p_kind p with
  | K_letters => true
  | K_blank | K_sign => false
  end.

Definition is_blank (p : piece) : bool :=
  match p_kind p with
  | K_blank => true
  | K_letters | K_sign => false
  end.

(** A word is the same in any case. *)
Definition is_word (w : string) (p : piece) : bool :=
  is_letters p && String.eqb (p_folded p) w.

Definition is_sign (s : string) (p : piece) : bool :=
  match p_kind p with
  | K_sign => String.eqb (p_raw p) s
  | K_letters | K_blank => false
  end.

Definition one_word (ws : list string) (p : piece) : bool :=
  existsb (fun w => is_word w p) ws.

Definition one_sign (ss : list string) (p : piece) : bool :=
  existsb (fun s => is_sign s p) ss.

Definition join_script (a b : script_class) : script_class :=
  match a with
  | SC_empty => b
  | SC_cjk_hangul => SC_cjk_hangul
  | SC_ascii_only =>
      match b with
      | SC_empty | SC_ascii_only => SC_ascii_only
      | SC_cjk_hangul => SC_cjk_hangul
      | SC_other => SC_other
      end
  | SC_other =>
      match b with
      | SC_cjk_hangul => SC_cjk_hangul
      | SC_empty | SC_ascii_only | SC_other => SC_other
      end
  end.

Definition script_of (t : text) : script_class :=
  fold_right (fun p s => join_script (p_script p) s) SC_empty t.

Definition has_cjk (t : text) : bool :=
  match script_of t with
  | SC_cjk_hangul => true
  | SC_empty | SC_ascii_only | SC_other => false
  end.

Definition only_ascii (t : text) : bool :=
  match script_of t with
  | SC_ascii_only => true
  | SC_empty | SC_cjk_hangul | SC_other => false
  end.

Definition one_run (a b : piece) : bool :=
  (is_letters a && is_letters b) || (is_blank a && is_blank b).

Definition join_pieces (a b : piece) : piece :=
  {| p_raw := (p_raw a ++ p_raw b)%string;
     p_folded := (p_folded a ++ p_folded b)%string;
     p_kind := p_kind a;
     p_script := join_script (p_script a) (p_script b) |}.

Fixpoint pieces (t : text) : text :=
  match t with
  | [] => []
  | p :: rest =>
      match pieces rest with
      | [] => [p]
      | q :: more => if one_run p q then join_pieces p q :: more else p :: q :: more
      end
  end.

Definition show (t : text) : string :=
  fold_right (fun p s => (p_raw p ++ s)%string) ""%string t.

Lemma append_assoc :
  forall a b c : string, ((a ++ b) ++ c)%string = (a ++ (b ++ c))%string.
Proof.
  intros a b c. induction a as [|x a IH]; cbn [String.append].
  - reflexivity.
  - rewrite IH. reflexivity.
Qed.

Theorem pieces_keep_every_byte :
  forall t, show (pieces t) = show t.
Proof.
  induction t as [|p rest IH]; [reflexivity|].
  cbn [pieces].
  change (show (p :: rest)) with (p_raw p ++ show rest)%string.
  rewrite <- IH.
  destruct (pieces rest) as [|q more]; [reflexivity|].
  destruct (one_run p q); [|reflexivity].
  change (show (join_pieces p q :: more)) with ((p_raw p ++ p_raw q) ++ show more)%string.
  change (show (q :: more)) with (p_raw q ++ show more)%string.
  apply append_assoc.
Qed.

Definition sign_piece (s : string) : piece :=
  {| p_raw := s; p_folded := s; p_kind := K_sign; p_script := SC_ascii_only |}.

Definition space : piece :=
  {| p_raw := " "%string; p_folded := " "%string; p_kind := K_blank; p_script := SC_ascii_only |}.

Definition nonempty {A : Type} (l : list A) : bool :=
  match l with
  | [] => false
  | _ :: _ => true
  end.

(** The text from its end. *)
Definition backwards (t : text) : text := rev_append t [].

Fixpoint drop_while {A : Type} (drop : A -> bool) (l : list A) : list A :=
  match l with
  | [] => []
  | x :: rest => if drop x then drop_while drop rest else l
  end.

Fixpoint take_while (keep : piece -> bool) (t : text) : text :=
  match t with
  | [] => []
  | p :: rest => if keep p then p :: take_while keep rest else []
  end.

Definition skip_blank : text -> text := drop_while is_blank.

Definition trim (t : text) : text :=
  backwards (skip_blank (backwards (skip_blank t))).

Definition single_spaced (t : text) : text :=
  map (fun p => if is_blank p then space else p) (trim t).

(** Two texts with a blank between them. *)
Definition beside (a b : text) : text := pieces (a ++ space :: b).

(** Takes at most [most] steps. *)
Fixpoint steps (step : text -> option text) (most : nat) (t : text) : text :=
  match most with
  | O => t
  | S more =>
      match step t with
      | Some next => steps step more next
      | None => t
      end
  end.

(** Takes steps until there is none. Each has to shorten the text. *)
Definition all_steps (step : text -> option text) (t : text) : text :=
  steps step (length t) t.

(** ---- Brackets ---- *)

Definition brackets : list (string * string) := [("(", ")"); ("[", "]"); ("{", "}")]%string.

Definition is_opener : piece -> bool := one_sign (map fst brackets).
Definition is_closer : piece -> bool := one_sign (map snd brackets).
Definition in_bracket (p : piece) : bool := negb (is_opener p || is_closer p).

(** The sign that ends what this one begins. *)
Definition partner (pairs : list (string * string)) (p : piece) : option string :=
  option_map snd (find (fun ab => is_sign (fst ab) p) pairs).

(** Splits a text at the first sign that [ends] it. *)
Fixpoint up_to (ends : piece -> text -> bool) (t : text) : option (text * text) :=
  match t with
  | [] => None
  | p :: rest =>
      if ends p rest then Some ([], rest)
      else
        match up_to ends rest with
        | Some (before, after) => Some (p :: before, after)
        | None => None
        end
  end.

(** Splits a text at the end of a bracket that was opened before it. Brackets of
    the same kind inside it stay whole: [open] of them wait for their end. *)
Fixpoint up_to_end (opening closing : string) (open : nat) (t : text) : option (text * text) :=
  match t with
  | [] => None
  | p :: rest =>
      let go_on (open : nat) :=
        match up_to_end opening closing open rest with
        | Some (inside, after) => Some (p :: inside, after)
        | None => None
        end in
      if is_sign closing p then
        match open with
        | O => Some ([], rest)
        | S fewer => go_on fewer
        end
      else go_on (if is_sign opening p then S open else open)
  end.

(** What stands before the bracket that ends a text, and what it holds. *)
Definition last_bracket (t : text) : option (text * text) :=
  match backwards t with
  | [] => None
  | c :: back =>
      match drop_while in_bracket back with
      | [] => None
      | o :: before =>
          if is_closer c && is_opener o
          then Some (trim (backwards before), backwards (take_while in_bracket back))
          else None
      end
  end.

(** What stands before the parentheses that end a text, with all they hold:
    [Song (a (b))] is [Song]. *)
Definition before_last_parens (t : text) : option text :=
  match backwards t with
  | [] => None
  | c :: back =>
      if is_sign ")" c then
        match up_to_end ")" "(" 0 back with
        | Some (_, p :: before) => Some (trim (backwards (p :: before)))
        | Some (_, []) | None => None
        end
      else None
  end.

(** ---- Phrases ---- *)

(** What stands in a title besides the song's name comes in set phrases. A
    phrase is data. [says] is its meaning and [read] finds it. *)
Inductive phrase :=
| Nothing
| Anything
| One (fits : piece -> bool)
| Both (first second : phrase)
| Either (first second : phrase).

Definition not_blank (p : piece) : bool := negb (is_blank p).

Fixpoint says (p : phrase) (t : text) : Prop :=
  match p with
  | Nothing => t = []
  | Anything => existsb not_blank t = true
  | One fits => exists q, t = [q] /\ fits q = true
  | Both a b => exists x y, t = x ++ y /\ says a x /\ says b y
  | Either a b => says a t \/ says b t
  end.

Section Read.
  Context {A : Type}.

  Fixpoint past_anything (seen : bool) (t : text) (k : text -> option A) : option A :=
    match (if seen then k t else None) with
    | Some v => Some v
    | None =>
        match t with
        | [] => None
        | q :: rest => past_anything (seen || not_blank q) rest k
        end
    end.

  (** Reads the phrase at the start of a text and gives the rest to [k]. If [k]
      refuses, it looks for another way to read the phrase. *)
  Fixpoint read (p : phrase) (t : text) (k : text -> option A) : option A :=
    match p with
    | Nothing => k t
    | Anything => past_anything false t k
    | One fits =>
        match t with
        | [] => None
        | q :: rest => if fits q then k rest else None
        end
    | Both a b => read a t (fun rest => read b rest k)
    | Either a b =>
        match read a t k with
        | Some v => Some v
        | None => read b t k
        end
    end.
End Read.

Lemma past_anything_sound :
  forall (A : Type) (k : text -> option A) t seen v,
    past_anything seen t k = Some v ->
    exists x y, t = x ++ y /\ k y = Some v /\ seen || existsb not_blank x = true.
Proof.
  intros A k t. induction t as [|q rest IH]; intros seen v H; cbn [past_anything] in H.
  - destruct seen; [|discriminate H].
    destruct (k []) as [w|] eqn:Hk; [|discriminate H].
    exists [], []. split; [reflexivity|]. split; [congruence | reflexivity].
  - destruct (if seen then k (q :: rest) else None) as [w|] eqn:Hk.
    + destruct seen; [|discriminate Hk].
      exists [], (q :: rest). split; [reflexivity|]. split; [congruence | reflexivity].
    + destruct (IH _ _ H) as [x [y [Ht [Hy Hx]]]].
      exists (q :: x), y. split; [rewrite Ht; reflexivity|]. split; [exact Hy|].
      cbn [existsb]. rewrite orb_assoc. exact Hx.
Qed.

Lemma past_anything_complete :
  forall (A : Type) (k : text -> option A) y x seen,
    k y <> None -> seen || existsb not_blank x = true ->
    past_anything seen (x ++ y) k <> None.
Proof.
  intros A k y x. induction x as [|q x IH]; intros seen Hk Hs.
  - cbn [existsb] in Hs. rewrite orb_false_r in Hs. subst seen.
    cbn [app]. destruct y as [|r y]; cbn [past_anything].
    + destruct (k []); [discriminate | contradiction].
    + destruct (k (r :: y)); [discriminate | contradiction].
  - cbn [app past_anything].
    destruct (if seen then k (q :: x ++ y) else None); [discriminate|].
    apply IH; [exact Hk|].
    cbn [existsb] in Hs. rewrite orb_assoc in Hs. exact Hs.
Qed.

Lemma read_sound :
  forall (A : Type) p t (k : text -> option A) v,
    read p t k = Some v -> exists x y, t = x ++ y /\ says p x /\ k y = Some v.
Proof.
  intros A p. induction p as [| |fits|a IHa b IHb|a IHa b IHb]; intros t k v H; cbn [read] in H.
  - exists [], t. split; [reflexivity|]. split; [reflexivity | exact H].
  - destruct (past_anything_sound A k t false v H) as [x [y [Ht [Hk Hx]]]].
    exists x, y. split; [exact Ht|]. split; [exact Hx | exact Hk].
  - destruct t as [|q rest]; [discriminate H|].
    destruct (fits q) eqn:Hf; [|discriminate H].
    exists [q], rest. split; [reflexivity|]. split; [|exact H].
    exists q. split; [reflexivity | exact Hf].
  - destruct (IHa _ _ _ H) as [x [y [Ht [Hx Hy]]]].
    destruct (IHb _ _ _ Hy) as [x' [y' [Ht' [Hx' Hy']]]].
    exists (x ++ x'), y'.
    split; [rewrite Ht, Ht', app_assoc; reflexivity|].
    split; [|exact Hy'].
    exists x, x'. split; [reflexivity|]. split; assumption.
  - destruct (read a t k) as [w|] eqn:Ha.
    + injection H as Hw. subst w.
      destruct (IHa _ _ _ Ha) as [x [y [Ht [Hx Hy]]]].
      exists x, y. split; [exact Ht|]. split; [left; exact Hx | exact Hy].
    + destruct (IHb _ _ _ H) as [x [y [Ht [Hx Hy]]]].
      exists x, y. split; [exact Ht|]. split; [right; exact Hx | exact Hy].
Qed.

Lemma read_complete :
  forall (A : Type) p x y (k : text -> option A),
    says p x -> k y <> None -> read p (x ++ y) k <> None.
Proof.
  intros A p. induction p as [| |fits|a IHa b IHb|a IHa b IHb]; intros x y k Hsays Hk; cbn [read].
  - cbn [says] in Hsays. subst x. exact Hk.
  - apply past_anything_complete; [exact Hk | exact Hsays].
  - destruct Hsays as [q [Hx Hf]]. subst x. cbn [app]. rewrite Hf. exact Hk.
  - destruct Hsays as [x1 [x2 [Hx [H1 H2]]]]. subst x. rewrite <- app_assoc.
    apply IHa; [exact H1|]. apply IHb; assumption.
  - destruct Hsays as [H | H].
    + pose proof (IHa x y k H Hk) as Ha.
      destruct (read a (x ++ y) k); [discriminate | contradiction].
    + destruct (read a (x ++ y) k); [discriminate|]. apply IHb; assumption.
Qed.

Definition to_the_end (rest : text) : option unit :=
  if forallb is_blank rest then Some tt else None.

(** Whether the text is the phrase, with nothing but blanks after it. *)
Definition is_phrase (p : phrase) (t : text) : bool :=
  match read p t to_the_end with
  | Some _ => true
  | None => false
  end.

Theorem is_phrase_iff :
  forall p t,
    is_phrase p t = true <->
    exists x y, t = x ++ y /\ says p x /\ forallb is_blank y = true.
Proof.
  intros p t. unfold is_phrase. split.
  - destruct (read p t to_the_end) as [v|] eqn:H; [|intro Hf; discriminate Hf].
    intros _. destruct (read_sound _ _ _ _ _ H) as [x [y [Ht [Hx Hy]]]].
    exists x, y. split; [exact Ht|]. split; [exact Hx|].
    unfold to_the_end in Hy. destruct (forallb is_blank y); [reflexivity | discriminate Hy].
  - intros [x [y [Ht [Hx Hy]]]]. subst t.
    assert (Hk : to_the_end y <> None) by (unfold to_the_end; rewrite Hy; discriminate).
    pose proof (read_complete _ p x y to_the_end Hx Hk) as H.
    destruct (read p (x ++ y) to_the_end); [reflexivity | contradiction].
Qed.

(** Whether the text starts with the phrase. *)
Definition starts (p : phrase) (t : text) : bool :=
  match read p t Some with
  | Some _ => true
  | None => false
  end.

Definition word (w : string) : phrase := One (is_word w).
Definition any_word (ws : list string) : phrase := One (one_word ws).
Definition sign (s : string) : phrase := One (is_sign s).
Definition gap : phrase := One is_blank.
Definition maybe (p : phrase) : phrase := Either p Nothing.
Definition spaced (a b : phrase) : phrase := Both a (Both gap b).

Definition any_of (first : phrase) (others : list phrase) : phrase :=
  fold_left Either others first.

Definition digit (c : ascii) : bool :=
  existsb (Ascii.eqb c) (list_ascii_of_string "0123456789").

Definition is_year (p : piece) : bool :=
  let cs := list_ascii_of_string (p_folded p) in
  is_letters p && Nat.eqb (length cs) 4 && forallb digit cs.

Definition year : phrase := One is_year.

(** What a video is: "(Official Music Video)", "[M/V]", "(4K)". *)
Definition music_video : phrase :=
  Either (word "mv") (Both (word "m") (Both (sign "/") (word "v"))).

Definition lyric_video : phrase :=
  Both (word "lyric") (maybe (Both gap (word "video"))).

Definition upload_label : phrase :=
  any_of music_video
    [lyric_video;
     any_word ["audio"; "lyrics"; "visualizer"; "hd"; "hq"; "4k"; "mixed"]%string;
     Both (word "official")
       (maybe (Both gap
         (any_of music_video
           [lyric_video;
            any_word ["video"; "audio"; "visualizer"]%string;
            spaced (word "music") (word "video")])))].

(** Who else plays: "feat. IU". *)
Definition feat : phrase :=
  Both (any_word ["feat"; "ft"]%string) (maybe (sign ".")).

Definition featuring : phrase := spaced feat Anything.

(** Which release it is: "2011 Remaster", "From the film", "Original 12 Mix",
    "Single Version / Mono", "MTV Unplugged in New York". *)
Definition remastered : phrase :=
  Both (maybe (Both year gap))
    (Both (any_word ["remaster"; "remastered"]%string) (maybe (Both gap year))).

Definition from_a_work : phrase :=
  Both (maybe (Both (word "theme") gap)) (spaced (word "from") Anything).

Definition inch_mark : phrase := One (one_sign [""""; "”"; "'"]%string).

Definition original_mix : phrase :=
  spaced (word "original")
    (Both
      (maybe (Both
        (Either (any_word ["album"; "single"]%string) (Both (word "12") (maybe inch_mark)))
        gap))
      (any_word ["mix"; "version"]%string)).

Definition album_version : phrase :=
  Both (spaced (any_word ["album"; "single"; "radio"]%string) (word "version"))
    (maybe (Both (maybe gap)
      (Both (sign "/") (Both (maybe gap) (any_word ["mono"; "stereo"]%string))))).

Definition mtv_unplugged : phrase := spaced (word "mtv") (word "unplugged").

Definition release_label : phrase :=
  any_of remastered
    [from_a_work; original_mix; album_version;
     Both mtv_unplugged (maybe (Both gap (spaced (word "in") Anything)))].

Definition bracket_label : phrase := any_of upload_label [featuring; release_label].

(** A concert: "Live at Wembley". *)
Definition concert : phrase :=
  Both
    (any_of mtv_unplugged
      [any_word ["acoustic"; "unplugged"]%string;
       Both (word "live") (maybe (Both gap (word "acoustic")))])
    (maybe (Both gap (spaced (any_word ["at"; "in"]%string) Anything))).

Definition is_dash : piece -> bool := one_sign ["-"; "–"; "—"]%string.

Definition dashed (p : phrase) : phrase := Both gap (Both (One is_dash) (Both gap p)).

(** ---- Labels leave a title ---- *)

(** For every place in the text: the text from there with its labels gone, and,
    when a closing bracket is still to come, what stands before the next one
    and what follows it with its labels gone. *)
Fixpoint sweep (label : phrase) (t : text) : text * option (text * text) :=
  match t with
  | [] => ([], None)
  | p :: rest =>
      let (kept, ahead) := sweep label rest in
      if is_closer p then (p :: kept, Some ([], kept))
      else
        match ahead with
        | None => (p :: kept, None)
        | Some (inside, after) =>
            (if is_opener p && is_phrase label (skip_blank inside) then space :: after else p :: kept,
             Some (p :: inside, after))
        end
  end.

Definition without_brackets (label : phrase) (t : text) : text := pieces (fst (sweep label t)).

(** What the sweep may do: put a blank in the place of a bracket that holds the
    label and nothing else. *)
Inductive swept (label : phrase) : text -> text -> Prop :=
| swept_end : swept label [] []
| swept_piece : forall p rest kept,
    swept label rest kept -> swept label (p :: rest) (p :: kept)
| swept_label : forall o inside c after kept,
    is_opener o = true -> is_closer c = true ->
    existsb is_closer inside = false ->
    is_phrase label (skip_blank inside) = true ->
    swept label after kept ->
    swept label (o :: inside ++ c :: after) (space :: kept).

Lemma sweep_sound :
  forall label t,
    swept label t (fst (sweep label t)) /\
    (forall inside after,
       snd (sweep label t) = Some (inside, after) ->
       exists c rest,
         t = inside ++ c :: rest /\ is_closer c = true /\
         existsb is_closer inside = false /\ swept label rest after).
Proof.
  intros label t. induction t as [|p rest IH]; cbn [sweep].
  - split; [apply swept_end|]. intros inside after H. discriminate H.
  - destruct (sweep label rest) as [kept ahead]. cbn [fst snd] in IH.
    destruct IH as [Hkept Hahead].
    destruct (is_closer p) eqn:Hp.
    + split; [apply swept_piece; exact Hkept|].
      intros inside after H. cbn [snd] in H. injection H as Hi Ha. subst inside after.
      exists p, rest. repeat split; assumption.
    + destruct ahead as [[inside after]|].
      * destruct (Hahead inside after eq_refl) as [c [more [Hrest [Hc [Hin Hmore]]]]].
        split.
        -- cbn [fst]. destruct (is_opener p && is_phrase label (skip_blank inside)) eqn:Hl.
           ++ apply andb_true_iff in Hl as [Ho Hl]. subst rest.
              apply swept_label; assumption.
           ++ apply swept_piece. exact Hkept.
        -- cbn [snd]. intros inside' after' H. injection H as Hi Ha. subst inside' after'.
           exists c, more. split; [rewrite Hrest; reflexivity|].
           split; [exact Hc|]. split; [|exact Hmore].
           cbn [existsb]. rewrite Hp. exact Hin.
      * split; [apply swept_piece; exact Hkept|]. intros inside after H. discriminate H.
Qed.

Theorem only_labels_leave_their_brackets :
  forall label t, exists kept,
    without_brackets label t = pieces kept /\ swept label t kept.
Proof.
  intros label t. exists (fst (sweep label t)).
  split; [reflexivity | apply (proj1 (sweep_sound label t))].
Qed.

(** Cuts the text at the first place from which it is the phrase. *)
Fixpoint cut (tail : phrase) (t : text) : text :=
  match t with
  | [] => []
  | p :: rest => if is_phrase tail t then [] else p :: cut tail rest
  end.

Theorem cut_drops_only_the_phrase :
  forall tail t, exists dropped,
    t = cut tail t ++ dropped /\ (dropped = [] \/ is_phrase tail dropped = true).
Proof.
  intros tail t. induction t as [|p rest IH]; cbn [cut].
  - exists []. split; [reflexivity | left; reflexivity].
  - destruct (is_phrase tail (p :: rest)) eqn:H.
    + exists (p :: rest). split; [reflexivity | right; exact H].
    + destruct IH as [dropped [Hrest Hdropped]].
      exists dropped. split; [|exact Hdropped].
      cbn [app]. rewrite <- Hrest. reflexivity.
Qed.

Definition without_guests (t : text) : text := cut (Both gap featuring) t.

Definition without_release (t : text) : text :=
  cut (dashed release_label) (without_brackets bracket_label t).

Definition without_labels (t : text) : text := without_guests (without_release t).

(** ---- The edition a title names ---- *)

Fixpoint begins_with (w s : list ascii) : bool :=
  match w, s with
  | [], _ => true
  | a :: w', b :: s' => Ascii.eqb a b && begins_with w' s'
  | _ :: _, [] => false
  end.

Fixpoint within (w s : list ascii) : bool :=
  begins_with w s ||
  match s with
  | [] => false
  | _ :: rest => within w rest
  end.

(** Korean joins words, so its edition words count inside a longer word. *)
Definition holds (w : string) (p : piece) : bool :=
  is_letters p && within (list_ascii_of_string w) (list_ascii_of_string (p_folded p)).

Definition opens (w : string) (p : piece) : bool :=
  is_letters p && String.prefix w (p_folded p).

Fixpoint somewhere (here : text -> bool) (t : text) : bool :=
  match t with
  | [] => false
  | _ :: rest => here t || somewhere here rest
  end.

Definition names_edition (words parts : list string) (t : text) : bool :=
  existsb (fun p => one_word words p || existsb (fun w => holds w p) parts) t.

Definition backing_words : list string := ["제거"; "버전"; "반주"; "포함"]%string.

(** "Song (MR)" is a backing track. "Mr Jones" and "Mr. Big" are men. *)
Definition backing_track (t : text) : bool :=
  match t with
  | [] => false
  | p :: rest =>
      existsb (fun w => opens ("mr" ++ w)%string p) backing_words
      || (is_word "mr" p &&
          match skip_blank rest with
          | [] => true
          | q :: _ =>
              one_sign [")"; "]"; "}"; "/"; "-"; "–"; "—"; ","]%string q
              || existsb (fun w => opens w q) backing_words
              || one_word ["ver"; "version"; "track"; "only"; "inst"; "instrumental"]%string q
          end)
  end.

(** "Inst." with a word right after its dot is something else. *)
Definition instrumental_mark (t : text) : bool :=
  match t with
  | [] => false
  | p :: rest =>
      is_word "inst" p &&
      match rest with
      | dot :: q :: _ => negb (is_sign "." dot && is_letters q)
      | [] | [_] => true
      end
  end.

Definition sped_up (t : text) : bool :=
  match t with
  | p :: b :: q :: _ => is_word "sped" p && is_blank b && is_word "up" q
  | [] | [_] | [_; _] => false
  end.

Definition editions (t : text) : edition_flags :=
  {| ef_live := names_edition ["live"]%string ["라이브"]%string t;
     ef_unplugged := names_edition ["unplugged"]%string [] t;
     ef_cover := names_edition ["cover"]%string ["커버"]%string t;
     ef_karaoke := names_edition ["karaoke"]%string ["노래방"]%string t || somewhere backing_track t;
     ef_remix := names_edition ["remix"]%string ["리믹스"]%string t;
     ef_acoustic := names_edition ["acoustic"]%string ["어쿠스틱"]%string t;
     ef_instrumental :=
       names_edition ["instrumental"]%string ["반주"]%string t || somewhere instrumental_mark t;
     ef_tempo_shifted := names_edition ["nightcore"; "slowed"]%string [] t || somewhere sped_up t |}.

Definition studio_changed (e : edition_flags) : bool :=
  ef_cover e || ef_karaoke e || ef_remix e || ef_instrumental e || ef_tempo_shifted e.

Definition any_edition (e : edition_flags) : bool :=
  ef_live e || ef_unplugged e || ef_acoustic e || studio_changed e.

(** ---- A title without its brackets ---- *)

(** A bracket with others inside it is read by its parentheses, and then so are
    those before it. *)
Definition before_last_bracket (t : text) : option text :=
  match last_bracket t with
  | Some (before, _) => Some before
  | None => option_map (all_steps before_last_parens) (before_last_parens t)
  end.

Definition plain (t : text) : text :=
  single_spaced (all_steps before_last_bracket (trim t)).

(** A bracket stays when it names an edition. A concert's own bracket goes too
    when [concerts] is true. *)
Definition before_plain_bracket (concerts : bool) (t : text) : option text :=
  match last_bracket t with
  | None => None
  | Some (before, inside) =>
      let e := editions inside in
      if any_edition e && negb (concerts && negb (studio_changed e)) then None else Some before
  end.

(** ---- The names in a credit ---- *)

Definition official_word : phrase := any_word ["official"; "oficial"]%string.

(** What a channel adds to its artist's name, read from the end: "Official",
    "- Topic", "Official Channel", "Official Artist Channel". *)
Definition channel_label : phrase :=
  any_of (any_word ["official"; "oficial"; "vevo"]%string)
    [Both (word "topic") (Both (maybe gap) (sign "-"));
     Both (any_word ["channel"; "music"; "youtube"]%string) (Both (maybe gap) official_word);
     Both (word "channel")
       (Both (maybe gap) (Both (word "artist") (Both (maybe gap) official_word)))].

Definition past_channel_label (back : text) : option text :=
  read channel_label back (fun rest => Some (skip_blank rest)).

Definition name_of (t : text) : text :=
  backwards (all_steps past_channel_label (backwards (trim t))).

(** A credit without its brackets, and what each bracket held. *)
Fixpoint asides (fuel : nat) (t : text) : text * list text :=
  match fuel, t with
  | S more, p :: rest =>
      match (match partner brackets p with
             | Some s => up_to (fun q _ => is_sign s q) rest
             | None => None
             end) with
      | Some (inside, after) =>
          let (base, held) := asides more after in (space :: base, inside :: held)
      | None =>
          let (base, held) := asides more rest in (p :: base, held)
      end
  | O, _ | S _, [] => (t, [])
  end.

Definition name_and_aliases (credit : text) : text * list text :=
  let (base, held) := asides (length credit) credit in
  (name_of (pieces base), filter nonempty (map name_of held)).

Definition between_names : piece -> bool := one_sign [","; "&"; "/"]%string.
Definition brings_guest : piece -> bool := one_word ["feat"; "ft"]%string.

Definition word_before (name : text) : bool :=
  match name with
  | b :: _ :: _ => is_blank b
  | [] | [_] => false
  end.

Definition word_after (rest : text) : bool :=
  match rest with
  | b :: p :: _ => is_blank b && negb (between_names p || brings_guest p)
  | [] | [_] => false
  end.

(** Splits a credit where one name ends. [name] holds the pieces since the last
    split, last one first. An "x" between two words parts them: "A x B" are
    two names and "Malcolm X" is one. *)
Fixpoint names_in (name t : text) : list text :=
  match t with
  | [] => [backwards name]
  | p :: rest =>
      if between_names p then backwards name :: names_in [] rest
      else if brings_guest p then
        backwards name ::
        match rest with
        | [] => names_in [] rest
        | dot :: more => if is_sign "." dot then names_in [] more else names_in [] rest
        end
      else if is_word "x" p && word_before name && word_after rest then
        backwards name :: names_in [] rest
      else names_in (p :: name) rest
  end.

Definition names (credit : text) : list text :=
  filter nonempty (map single_spaced (names_in [] (trim credit))).

(** The first guest a credit names. *)
Fixpoint guest (credit : text) : text :=
  match credit with
  | [] => []
  | _ :: rest =>
      match read (Both feat gap) credit Some with
      | Some named => name_of (take_while in_bracket named)
      | None => guest rest
      end
  end.

(** ---- A title in quotes ---- *)

Definition quotes : list (string * string) :=
  [("""", """"); ("“", "”"); ("'", "'"); ("「", "」"); ("『", "』")]%string.

Definition quote_may_end (rest : text) : bool :=
  match rest with
  | [] => true
  | p :: _ =>
      is_blank p || one_sign ["("; "["; "{"; ","; "."; ";"; ":"; "!"; "?"]%string p
  end.

(** Takes the quotes off the front of a title: ["Moon River" (Live)] is
    [Moon River (Live)]. *)
Definition unquoted (t : text) : text :=
  let t := trim t in
  match t with
  | [] => []
  | p :: rest =>
      match (match partner quotes p with
             | Some s => up_to (fun q after => is_sign s q && quote_may_end after) rest
             | None => None
             end) with
      | None => t
      | Some (inside, after) =>
          match trim inside, trim after with
          | [], _ => t
          | q :: name, [] => q :: name
          | q :: name, r :: tail => (q :: name) ++ space :: r :: tail
          end
      end
  end.

(** ---- Words, names and titles that are the same ---- *)

Fixpoint same_words (a b : list string) : bool :=
  match a, b with
  | [], [] => true
  | x :: a', y :: b' => String.eqb x y && same_words a' b'
  | [], _ :: _ | _ :: _, [] => false
  end.

Lemma same_words_iff :
  forall a b, same_words a b = true <-> a = b.
Proof.
  induction a as [|x a IH]; intros [|y b]; cbn [same_words].
  - split; reflexivity.
  - split; intro H; discriminate H.
  - split; intro H; discriminate H.
  - rewrite andb_true_iff, String.eqb_eq, IH. split.
    + intros [Hx Ha]. subst. reflexivity.
    + intro H. injection H as Hx Ha. subst. split; reflexivity.
Qed.

Lemma same_words_sym :
  forall a b, same_words a b = same_words b a.
Proof.
  intros a b. apply eq_true_iff_eq. rewrite !same_words_iff.
  split; intro H; symmetry; exact H.
Qed.

Section Distinct.
  Context {K : Type}.
  Variable key_of : text -> K.
  Variable same : K -> K -> bool.

  (** Keeps the first text of each key that is not in [seen]. *)
  Fixpoint distinct (seen : list K) (ts : list text) : list text :=
    match ts with
    | [] => []
    | t :: rest =>
        if existsb (same (key_of t)) seen then distinct seen rest
        else t :: distinct (key_of t :: seen) rest
    end.

  Hypothesis same_iff : forall a b, same a b = true <-> a = b.

  Lemma distinct_apart :
    forall ts seen,
      NoDup (map key_of (distinct seen ts)) /\
      (forall k, In k seen -> ~ In k (map key_of (distinct seen ts))).
  Proof.
    induction ts as [|t rest IH]; intro seen; cbn [distinct].
    - split; [apply NoDup_nil|]. intros k _ H. exact H.
    - destruct (existsb (same (key_of t)) seen) eqn:Hseen; [apply IH|].
      destruct (IH (key_of t :: seen)) as [Hnd Hnew].
      cbn [map]. split.
      + apply NoDup_cons; [|exact Hnd]. apply Hnew. left. reflexivity.
      + intros k Hk [Heq | Hin].
        * assert (Ht : existsb (same (key_of t)) seen = true).
          { apply existsb_exists. exists k. split; [exact Hk|].
            apply same_iff. exact Heq. }
          rewrite Ht in Hseen. discriminate Hseen.
        * exact (Hnew k (or_intror Hk) Hin).
  Qed.

  Lemma distinct_from :
    forall ts seen t, In t (distinct seen ts) -> In t ts.
  Proof.
    induction ts as [|x rest IH]; intros seen t H; cbn [distinct] in H; [exact H|].
    destruct (existsb (same (key_of x)) seen).
    - right. exact (IH _ _ H).
    - destruct H as [H | H]; [left; exact H | right; exact (IH _ _ H)].
  Qed.
End Distinct.

(** ---- What the worker asks about ---- *)

Inductive source_kind :=
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Local
| Vault.

Definition is_youtube (s : source_kind) : bool :=
  match s with
  | Youtube => true
  | Apple_music | Spotify | Soundcloud | Local | Vault => false
  end.

(** The track that is to be found on another service. *)
Record reference := {
  r_source : source_kind;
  r_artist : text;
  r_title : text;
  r_channel : option text;
  r_seconds : nat;
  r_isrc : option string
}.

(** A recording that a service offers. [c_full_title] is a video's whole title
    when [c_title] is the song's name taken from it. *)
Record candidate := {
  c_rank : nat;
  c_id : string;
  c_artist : text;
  c_title : text;
  c_full_title : option text;
  c_channel : option text;
  c_seconds : nat;
  c_isrc : option string;
  c_playable : bool
}.

(** What to search for. A credit may be the wrong way round: [pl_swapped] reads
    the title as the artist. [pl_channel] is a channel that writes the artist's
    name in the other script. *)
Record plan := {
  pl_artist : text;
  pl_title : text;
  pl_raw_title : text;
  pl_channel : option text;
  pl_swapped : option (text * text);
  pl_repaired : option edition_flags;
  pl_queries : list text;
  pl_storefront_query : option text
}.

Definition plan_editions (p : plan) : edition_flags :=
  editions (beside (pl_raw_title p) (pl_title p)).

Definition offered_editions (c : candidate) : edition_flags :=
  editions (match c_full_title c with Some full => beside (c_title c) full | None => c_title c end).

Inductive planned :=
| Planned (p : plan)
| Refused (why : rejection_reason).

(** The artist of YouTube's own channel for their releases: "IU - Topic". The
    name ends in exactly these bytes. Other blanks may stand before them. *)
Definition topic_artist (channel : text) : option text :=
  match backwards channel with
  | p :: b :: d :: c :: before =>
      if String.eqb (p_raw p) "Topic" && String.eqb (p_raw b) " " && is_sign "-" d &&
         match rev (list_ascii_of_string (p_raw c)) with
         | last :: _ => Ascii.eqb last " "%char
         | [] => false
         end
      then Some (trim (backwards before)) else None
  | [] | [_] | [_; _] | [_; _; _] => None
  end.

(** The signs that part the artist from the song in an upload's title, in the
    order in which they are tried: "IU - Palette". *)
Definition partings : list string := ["-"; "–"; "—"; "|"]%string.

Definition parts (s : string) (p : piece) (rest : text) : bool :=
  match rest with
  | d :: c :: _ => is_blank p && is_sign s d && is_blank c
  | [] | [_] => false
  end.

(** What stands before and after the first such sign, if both say something. *)
Definition two_sides (t : text) (s : string) : option (text * text) :=
  match up_to (parts s) t with
  | Some (before, _ :: _ :: after) =>
      match trim before, trim after with
      | p :: front, q :: back => Some (p :: front, q :: back)
      | [], _ | _ :: _, [] => None
      end
  | Some (_, []) | Some (_, [_]) | None => None
  end.

Definition first_some {A : Type} (a b : option A) : option A :=
  match a with
  | Some _ => a
  | None => b
  end.

(** What follows a name at the start of a title. *)
Fixpoint after_name (name t : text) : option text :=
  match name, t with
  | [], _ => Some t
  | n :: name', p :: rest =>
      if String.eqb (p_folded n) (p_folded p) then after_name name' rest else None
  | _ :: _, [] => None
  end.

Definition some_text (t : text) : option text :=
  match t with
  | [] => None
  | _ :: _ => Some t
  end.

(** The song after the artist's name: "IU: Song", "IU / Song", "IU - Song",
    "IU Song", ["IU「Song」"]. *)
Definition after_credit (rest : text) : option text :=
  let (apart, body) :=
    match rest with
    | [] => (false, [])
    | b :: more => if is_blank b then (true, more) else (false, rest)
    end in
  match body with
  | [] => None
  | p :: more =>
      if one_sign [":"; "/"]%string p then some_text (skip_blank more)
      else if apart then
        if is_dash p then
          match more with
          | [] => None
          | b :: song => if is_blank b then some_text song else None
          end
        else if is_opener p then None
        else Some body
      else if one_sign [""""; "“"; "「"; "『"]%string p then Some body
      else None
  end.

Definition shorter (a b : option text) : option text :=
  match a, b with
  | Some x, Some y => if Nat.leb (length x) (length y) then a else b
  | Some _, None => a
  | None, Some _ | None, None => b
  end.

(** The longest of the names that starts the title goes. *)
Definition past_credit (credit : list text) (t : text) : option text :=
  fold_right
    (fun n best =>
       shorter (match after_name n t with Some rest => after_credit rest | None => None end) best)
    None credit.

(** At most this many names go from the front of a title. *)
Definition most_credits : nat := 12.

(** The song's own name in parentheses after an English one: "Meaning of you
    (너의 의미)". *)
Definition own_name (inside : text) : option text :=
  let t := trim inside in
  if starts (Both feat gap) t || negb (has_cjk t) || any_edition (editions t) then None
  else
    let t := without_brackets bracket_label (all_steps before_last_parens t) in
    let t := plain (without_guests t) in
    if has_cjk t then Some t else None.

Fixpoint find_own_name (fuel : nat) (back t : text) : option text :=
  match fuel, t with
  | S more, p :: rest =>
      if is_sign "(" p then
        if only_ascii (trim (backwards back)) then
          match up_to_end "(" ")" 0 rest with
          | None => None
          | Some (inside, after) =>
              first_some (own_name inside)
                (find_own_name more (rev_append inside (p :: back)) after)
          end
        else None
      else find_own_name more (p :: back) rest
  | O, _ | S _, [] => None
  end.

Definition inner_title (t : text) : option text :=
  let t := trim t in find_own_name (length t) [] t.

(** Case and the width of blanks do not make another search. *)
Definition folded (t : text) : string :=
  fold_right (fun p s => (p_folded p ++ s)%string) ""%string (single_spaced t).

(** At most this many searches follow the first. *)
Definition more_queries : nat := 4.

Definition searches (first : text) (others : list text) : list text :=
  filter nonempty [first]
  ++ firstn more_queries (distinct folded String.eqb [folded first] (filter nonempty others)).

(** ---- Recording codes ---- *)

Definition capital_letters : list ascii := list_ascii_of_string "ABCDEFGHIJKLMNOPQRSTUVWXYZ".

Definition capital (c : ascii) : ascii :=
  match find (fun ab => Ascii.eqb (fst ab) c)
             (combine (list_ascii_of_string "abcdefghijklmnopqrstuvwxyz") capital_letters) with
  | Some (_, b) => b
  | None => c
  end.

Definition code_char (c : ascii) : bool := digit c || existsb (Ascii.eqb c) capital_letters.

Definition blank_char (c : ascii) : bool :=
  existsb (Ascii.eqb c) [" "; "009"; "010"; "011"; "012"; "013"]%char.

Definition not_hyphen (c : ascii) : bool := negb (Ascii.eqb c "-").

(** An ISRC is twelve capital letters and digits: "us-rc1-89-04293" is
    USRC18904293. *)
Definition isrc_of (s : string) : option string :=
  let from_end := drop_while blank_char (rev (list_ascii_of_string s)) in
  let code := map capital (filter not_hyphen (drop_while blank_char (rev from_end))) in
  if Nat.eqb (length code) 12 && forallb code_char code then Some (string_of_list_ascii code)
  else None.

Definition has_isrc (c : candidate) : bool :=
  match c_isrc c with
  | Some _ => true
  | None => false
  end.

Definition same_isrc (a b : option string) : bool :=
  match a, b with
  | Some x, Some y => String.eqb x y
  | Some _, None | None, Some _ | None, None => false
  end.

Definition isrc_relation_of (wanted preferred offered : option string) : isrc_relation :=
  match offered, wanted with
  | None, _ => IR_none
  | Some _, Some _ => if same_isrc wanted offered then IR_match else IR_mismatch
  | Some _, None => if same_isrc preferred offered then IR_preferred_match else IR_none
  end.

Section Reading.
  (** The compatibility form of a text in folded case. The caller asks the
      Unicode tables for it. *)
  Variable normal : string -> text.

  Definition words (t : text) : text := filter is_letters (pieces (normal (show t))).

  (** Two names or titles are the same when their words are. *)
  Definition key (t : text) : list string := map p_raw (words t).

  Definition title_key (t : text) : list string := key (without_labels t).

  Definition core_key (concerts : bool) (t : text) : list string :=
    let t := trim (without_labels t) in
    let t := if concerts then trim (cut (dashed concert) t) else t in
    key (all_steps (before_plain_bracket concerts) t).

  Definition same_title (a b : text) : bool :=
    nonempty (title_key a) && same_words (title_key a) (title_key b).

  Definition credited (credit : text) : list (list string) :=
    let (name, aliases) := name_and_aliases credit in
    filter nonempty (map (fun n => key (name_of n)) (flat_map names (name :: aliases))).

  (** The same credit, or one name that stands in both. *)
  Definition same_artist (a b : text) : bool :=
    let ka := key (name_of a) in
    let kb := key (name_of b) in
    nonempty ka && nonempty kb &&
    (same_words ka kb
     || existsb (fun x => existsb (same_words x) (credited b)) (credited a)).

  Definition other_script (a b : text) : bool :=
    cross_script_pair (negb (same_words (key a) (key b))) (script_of (words a)) (script_of (words b)).

  (** One letter is too short to be a name that parts a credit. *)
  Definition long_key (t : text) : bool :=
    match key t with
    | [] => false
    | [w] =>
        match list_ascii_of_string w with
        | _ :: _ :: _ => true
        | [] | [_] => false
        end
    | _ :: _ :: _ => true
    end.

  (** The names of a credit that may stand before the song in a title. *)
  Definition title_names (credit : text) : list text :=
    let (name, aliases) := name_and_aliases credit in
    distinct key same_words []
      (flat_map
         (fun n => filter (fun m => nonempty (key m)) [n]
                   ++ filter long_key (map name_of (names n)))
         (name_of credit :: name :: aliases)).

  Definition song_title (credit title : text) : text :=
    let title := trim title in
    let before := title_names credit in
    let own := title_key title in
    if nonempty own && existsb (same_words own) (map key before) then title
    else
      match past_credit before title with
      | None => title
      | Some _ =>
          let most := if Nat.leb (length before) most_credits then length before else most_credits in
          let rest := steps (fun t => option_map trim (past_credit before t)) most title in
          let song := single_spaced (without_brackets bracket_label (unquoted rest)) in
          if nonempty song && nonempty (key song) then song else title
      end.

  (** A title that says only what the video is: "Official Music Video". *)
  Definition only_labels (title : text) : bool :=
    let t := trim title in
    let inside := skip_blank (drop_while is_opener t) in
    nonempty t
    && negb (starts (Both (maybe (Both (word "theme") gap)) (Both (word "from") gap)) inside)
    && negb (starts (Both feat gap) inside)
    && (negb (nonempty (title_key (sign_piece "(" :: t ++ [sign_piece ")"])))
        || negb (nonempty (title_key (space :: sign_piece "-" :: space :: t)))).

  Definition queries
      (artist raw_title title : text) (channel : option text) (swapped : option (text * text))
    : list text * option text :=
    let (base, aliases) := name_and_aliases artist in
    let name := if nonempty base then base else name_of artist in
    let spoken := hd (if nonempty name then name else artist) aliases in
    let short := plain (without_release title) in
    let song :=
      hd [] (filter (fun t => nonempty (trim t)) [short; title; raw_title]) in
    let first := trim (beside artist raw_title) in
    let others :=
      (if nonempty short then [beside spoken short] else [])
      ++ match first_some (inner_title raw_title) (inner_title title) with
         | Some own => [beside spoken own]
         | None => []
         end
      ++ (if nonempty title && negb (String.eqb (show title) (show raw_title))
          then [beside spoken title] else [])
      ++ match channel with
         | Some c => [beside c song]
         | None => []
         end
      ++ match names name with
         | a :: b :: more => [beside (last more b) song; beside a song]
         | [] | [_] => []
         end
      ++ match swapped with
         | Some (a, t) => [beside a t]
         | None => []
         end in
    (searches first (map trim others), some_text (trim (beside spoken song))).

  (** Channels that are not named after an artist. *)
  Definition names_no_artist (name : text) : bool :=
    existsb (same_words (key name))
      [["unknown"; "artist"]%string; ["spotify"]%string; ["soundcloud"]%string].

  Definition plan_with
      (artist raw_title : text) (channel : option text) (swapped : option (text * text))
      (repaired : option edition_flags) : plan :=
    let title := song_title artist raw_title in
    let (searched, storefront) := queries artist raw_title title channel swapped in
    {| pl_artist := artist;
       pl_title := title;
       pl_raw_title := raw_title;
       pl_channel := channel;
       pl_swapped := swapped;
       pl_repaired := repaired;
       pl_queries := searched;
       pl_storefront_query := storefront |}.

  Definition channel_artist (channel : text) : text :=
    let name := name_of channel in if names_no_artist name then [] else name.

  (** When a title only says what the video is, the credit holds the song:
      ["Mad World" (feat. Gary Jules) - Official Music Video]. Its artist is the
      guest or the channel. *)
  Definition mended (topic : bool) (channel_name credit title : text) : option (text * text) :=
    match choose_pure_noise_repair true topic (only_labels title)
            (nonempty (title_key credit)) (nonempty (guest credit)) (nonempty channel_name) with
    | RC_none => None
    | RC_use_feat => Some (guest credit, unquoted credit)
    | RC_use_channel => Some (channel_name, unquoted credit)
    end.

  (** The artist and the song of an upload: [line] is its title. *)
  Definition artist_and_song (line uploader : text) : text * text :=
    let uploader := trim uploader in
    let owner := match topic_artist uploader with Some a => a | None => uploader end in
    match fold_right (fun s found => first_some (two_sides line s) found) None partings with
    | None => (owner, trim line)
    | Some (front, back) =>
        match mended false (channel_artist owner) front back with
        | Some said => said
        | None => (front, back)
        end
    end.

  Definition youtube_plan (r : reference) : planned :=
    let channel := match r_channel r with Some c => trim c | None => [] end in
    let topic := match topic_artist channel with Some _ => true | None => false end in
    let channel_name := if topic then [] else channel_artist channel in
    let credit := if topic then name_of channel else r_artist r in
    let mend := mended topic channel_name credit (r_title r) in
    let (artist, title) := match mend with Some said => said | None => (credit, r_title r) end in
    let repaired := option_map (fun said => editions (snd said)) mend in
    if match repaired with Some e => is_derivative_only e | None => false end then
      Refused RR_derivative_only_reference
    else
      let as_artist := name_of (without_brackets bracket_label title) in
      let as_title := name_of artist in
      let swapped :=
        if negb topic && nonempty as_artist && nonempty as_title
           && negb (same_words (key as_artist) (key as_title))
        then Some (as_artist, as_title) else None in
      let alias :=
        if nonempty channel_name && other_script artist channel_name then Some channel_name else None in
      Planned (plan_with artist title alias swapped repaired).

  (** What to search for, or why nothing is. *)
  Definition plan_for (r : reference) : planned :=
    if is_youtube (r_source r) && is_derivative_only (editions (r_title r)) then
      Refused RR_derivative_only_reference
    else if Nat.leb (r_seconds r) 0 then Refused RR_unmeasured_reference_duration
    else
      match r_source r with
      | Youtube => youtube_plan r
      | Apple_music | Spotify =>
          Planned (plan_with (trim (r_artist r)) (trim (r_title r)) None None None)
      | Soundcloud | Local | Vault =>
          Planned
            {| pl_artist := trim (r_artist r);
               pl_title := trim (r_title r);
               pl_raw_title := r_title r;
               pl_channel := None;
               pl_swapped := None;
               pl_repaired := None;
               pl_queries := [];
               pl_storefront_query := None |}
      end.

  (** ---- From the texts to the winner ---- *)

  Definition title_facts (title raw_title : text) (c : candidate) : title_match_facts :=
    let offered := c_title c in
    {| tm_exact := same_title title offered;
       tm_core :=
         nonempty (core_key false title)
         && same_words (core_key false title) (core_key false offered);
       tm_bilingual :=
         match first_some (inner_title title) (inner_title raw_title) with
         | Some own => same_title own offered
         | None => false
         end
         || match first_some (inner_title offered)
                    (match c_full_title c with Some full => inner_title full | None => None end) with
            | Some own => same_title title own
            | None => false
            end;
       tm_edition_core :=
         any_edition (editions (beside title raw_title))
         && nonempty (core_key true title)
         && same_words (core_key true title) (core_key true offered) |}.

  Definition facts_of_reference (r : reference) (p : plan) : reference_facts :=
    {| rf_is_youtube := is_youtube (r_source r);
       rf_duration_s := r_seconds r;
       rf_editions := plan_editions p;
       rf_repaired_editions := pl_repaired p;
       rf_has_channel_alias := match pl_channel p with Some _ => true | None => false end;
       rf_swapped_editions :=
         match pl_swapped p with
         | Some (_, title) => Some (editions (beside title (pl_raw_title p)))
         | None => None
         end |}.

  Definition channel_kind_of (artist : text) (channel : option text) : channel_kind :=
    match channel with
    | None => CK_other
    | Some c =>
        if same_words (key c) (key artist ++ ["topic"]%string) then CK_topic
        else if same_words (key c) (key artist) then CK_artist
        else CK_other
    end.

  Definition facts_of_candidate
      (r : reference) (p : plan) (excluded : list string) (preferred : option string)
      (c : candidate) : candidate_facts :=
    {| cf_id_rank := c_rank c;
       cf_excluded := existsb (String.eqb (c_id c)) excluded;
       cf_playable := c_playable c;
       cf_duration_s := c_seconds c;
       cf_isrc_rel := isrc_relation_of (r_isrc r) preferred (c_isrc c);
       cf_has_isrc := has_isrc c;
       cf_is_preferred_isrc := same_isrc preferred (c_isrc c);
       cf_editions := offered_editions c;
       cf_primary_artist_matches := same_artist (pl_artist p) (c_artist c);
       cf_alias_artist_matches :=
         match pl_channel p with Some a => same_artist a (c_artist c) | None => false end;
       cf_raw_title_match := title_facts (pl_raw_title p) (pl_raw_title p) c;
       cf_eff_title_match :=
         if nonempty (pl_title p) && negb (String.eqb (show (pl_title p)) (show (pl_raw_title p)))
         then Some (title_facts (pl_title p) (pl_raw_title p) c) else None;
       cf_swapped_artist_matches :=
         match pl_swapped p with Some (a, _) => same_artist a (c_artist c) | None => false end;
       cf_swapped_title_matches :=
         match pl_swapped p with Some (_, t) => same_title t (c_title c) | None => false end;
       cf_channel := channel_kind_of (pl_artist p) (c_channel c) |}.

  (** The recording that is the track, and what is said of each one offered. *)
  Definition choose_recording
      (r : reference) (excluded : list string) (preferred : option string) (cs : list candidate)
    : option accepted_verdict * list evaluation :=
    match plan_for r with
    | Refused why => (None, map (fun c => EV_rejected (c_rank c) why) cs)
    | Planned p =>
        let rf := facts_of_reference r p in
        let offered := map (facts_of_candidate r p excluded preferred) cs in
        (select_winner default_thresholds rf offered,
         map (decide_candidate default_thresholds rf) offered)
    end.
End Reading.

(** Which of two services' answers for one track stay. *)
Definition settle_services (seconds : nat) (a b : candidate) : pair_choice :=
  settle_pair default_thresholds seconds (c_seconds a) (c_seconds b)
    (has_isrc a && has_isrc b && negb (same_isrc (c_isrc a) (c_isrc b)))
    (editions (c_title a)) (editions (c_title b)).

(** ---- The same song in another upload ---- *)

(** A station that does not play a song again soon has to know it in another
    upload. The words in brackets at an end of the title may say what the upload
    is: "[Official Video]", "(Lyrics English / 한국어)", "(가사)". Those before
    the last bracket and all others belong to the song's name: "(Live)",
    "(feat. IU)". *)
Definition english_language : phrase :=
  any_word ["english"; "spanish"; "korean"; "japanese"]%string.
Definition own_language : phrase :=
  any_word ["español"; "한국어"; "한글"; "영어"; "일본어"]%string.
Definition language : phrase := Either english_language own_language.

Definition loosely (a b : phrase) : phrase := Both a (Both (maybe gap) b).
Definition and_perhaps (p : phrase) : phrase :=
  Both language (maybe (Both (maybe gap) (loosely (sign "/") p))).

(** "English / Spanish / Korean": four at most. *)
Definition languages : phrase :=
  and_perhaps (and_perhaps (and_perhaps language)).

Definition after_gap (p : phrase) : phrase := maybe (Both gap p).
Definition lyrics_shown : phrase :=
  Both (after_gap (word "video")) (after_gap languages).
Definition lyrics_label : phrase :=
  Both (any_word ["lyric"; "lyrics"]%string) lyrics_shown.

Definition whole_video : phrase :=
  Either (spaced (word "music") (word "video")) music_video.
Definition sound_label : phrase :=
  any_word ["audio"; "visualiser"; "visualizer"]%string.
Definition sound_or_video : phrase := Either sound_label whole_video.

Definition korean_lyrics : phrase := any_word ["가사"; "자막"]%string.
Definition korean_language : phrase := any_word ["한글"; "한국어"]%string.
Definition joined_lyrics : phrase :=
  any_word ["한글가사"; "한글자막"; "한국어가사"; "한국어자막"]%string.
Definition apart_or_joined : phrase :=
  Either (spaced korean_language korean_lyrics) joined_lyrics.
Definition korean_label : phrase := Either korean_lyrics apart_or_joined.

Definition perhaps_official (p : phrase) : phrase :=
  Either p (spaced (word "official") p).
Definition official_video : phrase := spaced (word "official") (word "video").
Definition known_label : phrase := Either sound_or_video lyrics_label.
Definition english_label : phrase :=
  Either official_video (perhaps_official known_label).
Definition video_label : phrase := Either english_label korean_label.

Definition bracketed (opening closing : string) (p : phrase) : phrase :=
  loosely (sign opening) (loosely p (sign closing)).
Definition upload_tag : phrase :=
  Either (bracketed "[" "]" video_label) (bracketed "(" ")" video_label).
Definition last_tag : phrase :=
  Both upload_tag (after_gap (spaced (word "subtitulado") language)).

Definition past_tag (t : text) : text :=
  match read upload_tag t Some with
  | Some rest => rest
  | None => t
  end.

(** Without the tag at each end, unless nothing would be left of the title. *)
Definition untagged (t : text) : option text :=
  let rest := trim (past_tag (cut last_tag t)) in
  if nonempty rest && (length rest <? length t) then Some rest else None.

Definition untagged_title (t : text) : text := all_steps untagged t.

(** ---- What the reading promises ---- *)

Lemma code_char_stays :
  forall c, code_char c = true -> blank_char c = false /\ not_hyphen c = true /\ capital c = c.
Proof.
  intros [[] [] [] [] [] [] [] []] H; vm_compute in H;
    first [discriminate H | repeat split; vm_compute; reflexivity].
Qed.

Lemma code_stays :
  forall l, forallb code_char l = true ->
    drop_while blank_char l = l /\ filter not_hyphen l = l /\ map capital l = l.
Proof.
  induction l as [|c l IH]; intro H; [repeat split; reflexivity|].
  cbn [forallb] in H. apply andb_true_iff in H as [Hc Hl].
  destruct (code_char_stays c Hc) as [Hb [Hh Hu]]. destruct (IH Hl) as [_ [Hf Hm]].
  cbn [drop_while filter map]. rewrite Hb, Hh, Hu, Hf, Hm. repeat split; reflexivity.
Qed.

(** A code that was read is twelve capital letters and digits, and it reads as
    itself. *)
Theorem a_code_reads_as_itself :
  forall s c, isrc_of s = Some c ->
    length (list_ascii_of_string c) = 12 /\
    forallb code_char (list_ascii_of_string c) = true /\
    isrc_of c = Some c.
Proof.
  intros s c H. unfold isrc_of in H. cbv zeta in H.
  set (code := map capital _) in H.
  destruct (Nat.eqb (length code) 12 && forallb code_char code) eqn:Hcode; [|discriminate H].
  injection H as H. subst c. pose proof Hcode as Hboth.
  apply andb_true_iff in Hcode as [Hlen Hall]. apply Nat.eqb_eq in Hlen.
  rewrite list_ascii_of_string_of_list_ascii.
  split; [exact Hlen|]. split; [exact Hall|].
  assert (Hrev : forallb code_char (rev code) = true).
  { apply forallb_forall. intros x Hx. apply in_rev in Hx.
    revert x Hx. apply forallb_forall. exact Hall. }
  unfold isrc_of. rewrite list_ascii_of_string_of_list_ascii. cbv zeta.
  rewrite (proj1 (code_stays _ Hrev)), rev_involutive.
  destruct (code_stays _ Hall) as [Hd [Hf Hm]].
  rewrite Hd, Hf, Hm, Hboth. reflexivity.
Qed.

Theorem same_title_iff :
  forall normal a b,
    same_title normal a b = true <->
    title_key normal a = title_key normal b /\ title_key normal a <> [].
Proof.
  intros normal a b. unfold same_title. rewrite andb_true_iff, same_words_iff. split.
  - intros [Hn He]. split; [exact He|]. intro Hz. rewrite Hz in Hn. discriminate Hn.
  - intros [He Hn]. split; [|exact He].
    destruct (title_key normal a) as [|w ws]; [exfalso; apply Hn; reflexivity | reflexivity].
Qed.

Lemma share_iff :
  forall xs ys,
    existsb (fun x => existsb (same_words x) ys) xs = true <-> exists x, In x xs /\ In x ys.
Proof.
  intros xs ys. rewrite existsb_exists. split.
  - intros [x [Hx Hy]]. apply existsb_exists in Hy as [y [Hy He]].
    apply same_words_iff in He. subst y. exists x. split; assumption.
  - intros [x [Hx Hy]]. exists x. split; [exact Hx|].
    apply existsb_exists. exists x. split; [exact Hy|]. apply same_words_iff. reflexivity.
Qed.

Theorem same_artist_sym :
  forall normal a b, same_artist normal a b = same_artist normal b a.
Proof.
  intros normal a b. unfold same_artist. cbv zeta.
  rewrite (same_words_sym (key normal (name_of b)) (key normal (name_of a))).
  rewrite (andb_comm (nonempty (key normal (name_of b))) (nonempty (key normal (name_of a)))).
  f_equal. f_equal. apply eq_true_iff_eq. rewrite !share_iff.
  split; intros [x [H1 H2]]; exists x; split; assumption.
Qed.

Lemma backwards_rev :
  forall t, backwards t = rev t.
Proof.
  intro t. unfold backwards. rewrite rev_append_rev, app_nil_r. reflexivity.
Qed.

Lemma skip_blank_drops_the_front :
  forall t, exists skipped, t = skipped ++ skip_blank t.
Proof.
  intro t. unfold skip_blank. induction t as [|p rest IH]; cbn [drop_while].
  - exists []. reflexivity.
  - destruct (is_blank p).
    + destruct IH as [skipped Hrest]. exists (p :: skipped).
      cbn [app]. f_equal. exact Hrest.
    + exists []. reflexivity.
Qed.

Lemma steps_drop_the_front :
  forall step,
    (forall t next, step t = Some next -> exists dropped, t = dropped ++ next) ->
    forall most t, exists dropped, t = dropped ++ steps step most t.
Proof.
  intros step Hstep most. induction most as [|more IH]; intro t; cbn [steps].
  - exists []. reflexivity.
  - destruct (step t) as [next|] eqn:H.
    + destruct (Hstep _ _ H) as [first Ht]. destruct (IH next) as [others Hnext].
      exists (first ++ others). rewrite <- app_assoc, <- Hnext. exact Ht.
    + exists []. reflexivity.
Qed.

Lemma past_channel_label_drops_the_front :
  forall back next, past_channel_label back = Some next -> exists dropped, back = dropped ++ next.
Proof.
  intros back next H. unfold past_channel_label in H.
  destruct (read_sound _ _ _ _ _ H) as [label [rest [Hback [_ Hrest]]]].
  injection Hrest as Hrest.
  destruct (skip_blank_drops_the_front rest) as [blanks Hblanks].
  exists (label ++ blanks). rewrite <- app_assoc, <- Hrest, <- Hblanks. exact Hback.
Qed.

(** Nothing before or inside a name changes: only its end goes. *)
Theorem a_name_starts_its_label :
  forall t, exists dropped, trim t = name_of t ++ dropped.
Proof.
  intro t. unfold name_of, all_steps.
  destruct (steps_drop_the_front _ past_channel_label_drops_the_front
              (length (backwards (trim t))) (backwards (trim t))) as [dropped H].
  exists (rev dropped).
  rewrite (backwards_rev (steps _ _ _)), <- rev_app_distr, <- H, backwards_rev, rev_involutive.
  reflexivity.
Qed.

Lemma in_first_few :
  forall (A : Type) n (l : list A) x, In x (firstn n l) -> In x l.
Proof.
  intros A n. induction n as [|n IH]; intros [|y l] x H; cbn [firstn] in H; try contradiction.
  destruct H as [H | H]; [left; exact H | right; exact (IH l x H)].
Qed.

Lemma first_few_apart :
  forall (A : Type) n (l : list A), NoDup l -> NoDup (firstn n l).
Proof.
  intros A n. induction n as [|n IH]; intros [|x l] H; cbn [firstn]; try apply NoDup_nil.
  inversion H as [|y m Hx Hl]. subst y m.
  apply NoDup_cons; [|exact (IH l Hl)].
  intro Hin. apply Hx. exact (in_first_few _ _ _ _ Hin).
Qed.

Lemma map_first_few :
  forall (A B : Type) (f : A -> B) n l, map f (firstn n l) = firstn n (map f l).
Proof.
  intros A B f n. induction n as [|n IH]; intros [|x l]; cbn [firstn map]; try reflexivity.
  rewrite IH. reflexivity.
Qed.

Lemma nonempty_iff :
  forall (A : Type) (l : list A), nonempty l = true <-> l <> [].
Proof.
  intros A [|x l]; cbn [nonempty]; split; intro H; try reflexivity; try discriminate.
  exfalso. apply H. reflexivity.
Qed.

Lemma searches_differ :
  forall first others,
    length (searches first others) <= S more_queries /\
    NoDup (map folded (searches first others)) /\
    Forall (fun t => t <> []) (searches first others).
Proof.
  intros first others. unfold searches.
  set (found := distinct folded String.eqb [folded first] (filter nonempty others)).
  destruct (distinct_apart folded String.eqb String.eqb_eq (filter nonempty others) [folded first])
    as [Hnd Hnew].
  fold found in Hnd, Hnew.
  assert (Hfew : length (firstn more_queries found) <= more_queries) by apply firstn_le_length.
  assert (Hnd' : NoDup (map folded (firstn more_queries found))).
  { rewrite map_first_few. apply first_few_apart. exact Hnd. }
  assert (Hsome : Forall (fun t => t <> []) (firstn more_queries found)).
  { apply Forall_forall. intros t Ht. apply in_first_few in Ht. apply distinct_from in Ht.
    apply filter_In in Ht as [_ Ht]. apply nonempty_iff. exact Ht. }
  destruct first as [|p first]; cbn [filter nonempty app].
  - split; [lia|]. split; assumption.
  - split; [cbn [length]; lia|]. split.
    + cbn [map]. apply NoDup_cons; [|exact Hnd'].
      intro Hin. rewrite map_first_few in Hin. apply in_first_few in Hin.
      exact (Hnew _ (or_introl eq_refl) Hin).
    + apply Forall_cons; [discriminate | exact Hsome].
Qed.

Lemma plan_with_searches :
  forall normal artist raw_title channel swapped repaired, exists first others,
    pl_queries (plan_with normal artist raw_title channel swapped repaired) = searches first others.
Proof.
  intros normal artist raw_title channel swapped repaired. unfold plan_with, queries.
  destruct (name_and_aliases artist) as [base aliases]. cbv zeta. cbn [pl_queries].
  eexists. eexists. reflexivity.
Qed.

(** A plan asks at most five searches. None is empty and no two say the same. *)
Theorem a_plan_asks_little_and_never_twice :
  forall normal r p,
    plan_for normal r = Planned p ->
    length (pl_queries p) <= S more_queries /\
    NoDup (map folded (pl_queries p)) /\
    Forall (fun t => t <> []) (pl_queries p).
Proof.
  assert (Hwith : forall normal artist raw_title channel swapped repaired,
    let p := plan_with normal artist raw_title channel swapped repaired in
    length (pl_queries p) <= S more_queries /\
    NoDup (map folded (pl_queries p)) /\
    Forall (fun t => t <> []) (pl_queries p)).
  { intros normal artist raw_title channel swapped repaired. cbv zeta.
    destruct (plan_with_searches normal artist raw_title channel swapped repaired)
      as [first [others Hq]].
    rewrite Hq. apply searches_differ. }
  intros normal r p H. unfold plan_for in H.
  destruct (is_youtube (r_source r) && is_derivative_only (editions (r_title r))); [discriminate H|].
  destruct (Nat.leb (r_seconds r) 0); [discriminate H|].
  assert (Hnone : Planned {| pl_artist := trim (r_artist r); pl_title := trim (r_title r);
                             pl_raw_title := r_title r; pl_channel := None; pl_swapped := None;
                             pl_repaired := None; pl_queries := []; pl_storefront_query := None |}
                  = Planned p ->
                  length (pl_queries p) <= S more_queries /\
                  NoDup (map folded (pl_queries p)) /\
                  Forall (fun t => t <> []) (pl_queries p)).
  { intro Hp. injection Hp as Hp. subst p. cbn [pl_queries].
    split; [apply Nat.le_0_l|]. split; [apply NoDup_nil | apply Forall_nil]. }
  destruct (r_source r); [| | | exact (Hnone H) | exact (Hnone H) | exact (Hnone H)].
  - injection H as Hp. subst p. apply Hwith.
  - injection H as Hp. subst p. apply Hwith.
  - unfold youtube_plan in H. cbv zeta in H.
    match type of H with
    | context [mended normal ?topic ?channel ?credit ?title] =>
        destruct (mended normal topic channel credit title) as [[artist title']|]
    end; cbn [option_map snd] in H.
    + destruct (is_derivative_only (editions title')); [discriminate H|].
      injection H as Hp. subst p. apply Hwith.
    + injection H as Hp. subst p. apply Hwith.
Qed.

(** A video that is only a cover, a karaoke track or another speed is not
    searched for. *)
Theorem a_derivative_video_plans_nothing :
  forall normal r,
    r_source r = Youtube ->
    is_derivative_only (editions (r_title r)) = true ->
    plan_for normal r = Refused RR_derivative_only_reference.
Proof.
  intros normal r Hs Hd. unfold plan_for. rewrite Hs, Hd. reflexivity.
Qed.

Definition title_agrees (tm : title_match_facts) : bool :=
  tm_exact tm || tm_core tm || tm_bilingual tm || tm_edition_core tm.

(** Whether the recording has the edition, the artist and a title of the plan. A
    YouTube upload may have its credit the wrong way round. *)
Definition names_agree (r : reference_facts) (c : candidate_facts) : Prop :=
  (editions_compatible (rf_editions r) (cf_editions c) = true /\
   (cf_primary_artist_matches c = true \/
    (rf_has_channel_alias r = true /\ cf_alias_artist_matches c = true)) /\
   (title_agrees (cf_raw_title_match c) = true \/
    exists tm, cf_eff_title_match c = Some tm /\ title_agrees tm = true)) \/
  (exists e,
     rf_swapped_editions r = Some e /\ editions_compatible e (cf_editions c) = true /\
     cf_swapped_artist_matches c = true /\ cf_swapped_title_matches c = true).

(** The furthest from the track's length that a recording may be. *)
Definition longest_gap (th : thresholds) : nat :=
  Nat.max (th_isrc_max_delta th)
    (Nat.max (th_youtube_catalog_max_delta th) (th_extended_tail_max_delta th)).

Lemma match_title_tier_needs :
  forall th wanted offered artist_ok tm delta t k te,
    match_title_tier th wanted offered artist_ok tm delta = TM_matched t k te ->
    delta <= th_extended_tail_max_delta th /\ editions_compatible wanted offered = true /\
    artist_ok = true /\ title_agrees tm = true.
Proof.
  intros th wanted offered artist_ok tm delta t k te H. unfold match_title_tier in H.
  destruct (Nat.leb delta (th_extended_tail_max_delta th)) eqn:Hd; cbn [negb] in H; [|discriminate H].
  destruct (editions_compatible wanted offered); cbn [negb] in H; [|discriminate H].
  destruct artist_ok; cbn [negb] in H; [|discriminate H].
  split; [apply Nat.leb_le; exact Hd|]. split; [reflexivity|]. split; [reflexivity|].
  unfold title_agrees.
  destruct (tm_exact tm); [reflexivity|].
  destruct (tm_core tm); [reflexivity|].
  destruct (tm_bilingual tm); [reflexivity|].
  destruct (tm_edition_core tm); [reflexivity|].
  rewrite !andb_false_r in H. discriminate H.
Qed.

Lemma try_artist_match_needs :
  forall th r c artist_ok delta t k te,
    try_artist_match th r c artist_ok delta = TM_matched t k te ->
    delta <= th_extended_tail_max_delta th /\
    editions_compatible (rf_editions r) (cf_editions c) = true /\
    artist_ok = true /\
    (title_agrees (cf_raw_title_match c) = true \/
     exists tm, cf_eff_title_match c = Some tm /\ title_agrees tm = true).
Proof.
  intros th r c artist_ok delta t k te H. unfold try_artist_match in H.
  destruct (match_title_tier th (rf_editions r) (cf_editions c) artist_ok (cf_raw_title_match c) delta)
    as [t' k' te'|why] eqn:Hraw.
  - destruct (match_title_tier_needs _ _ _ _ _ _ _ _ _ Hraw) as [Hd [He [Ha Ht]]].
    split; [exact Hd|]. split; [exact He|]. split; [exact Ha | left; exact Ht].
  - destruct (cf_eff_title_match c) as [tm|]; [|discriminate H].
    destruct (match_title_tier_needs _ _ _ _ _ _ _ _ _ H) as [Hd [He [Ha Ht]]].
    split; [exact Hd|]. split; [exact He|]. split; [exact Ha|].
    right. exists tm. split; [reflexivity | exact Ht].
Qed.

Lemma match_non_isrc_needs :
  forall th r c delta v,
    match_non_isrc th r c delta = EV_accepted v ->
    av_id_rank v = cf_id_rank c /\ delta <= longest_gap th /\ names_agree r c.
Proof.
  intros th r c delta v H. unfold match_non_isrc in H.
  assert (Hlong : delta <= th_extended_tail_max_delta th -> delta <= longest_gap th)
    by (unfold longest_gap; lia).
  assert (Hswapped :
    forall why,
      (if match rf_swapped_editions r with
          | Some sw_ed =>
              Nat.leb delta (th_youtube_catalog_max_delta th) &&
              editions_compatible sw_ed (cf_editions c) &&
              cf_swapped_artist_matches c && cf_swapped_title_matches c
          | None => false
          end
       then EV_accepted (make_verdict c Tier_swapped 0 delta AE_swapped_youtube_credit
                           TE_exact_normalized (cf_has_isrc c) (cf_is_preferred_isrc c))
       else EV_rejected (cf_id_rank c) why) = EV_accepted v ->
      av_id_rank v = cf_id_rank c /\ delta <= longest_gap th /\ names_agree r c).
  { intros why Hs. destruct (rf_swapped_editions r) as [sw_ed|] eqn:Hsw; [|discriminate Hs].
    destruct (Nat.leb delta (th_youtube_catalog_max_delta th) &&
              editions_compatible sw_ed (cf_editions c) &&
              cf_swapped_artist_matches c && cf_swapped_title_matches c) eqn:Hall; [|discriminate Hs].
    injection Hs as Hv. subst v. split; [reflexivity|].
    apply andb_true_iff in Hall as [Hall Ht]. apply andb_true_iff in Hall as [Hall Ha].
    apply andb_true_iff in Hall as [Hd He]. apply Nat.leb_le in Hd.
    split; [unfold longest_gap; lia|]. right. exists sw_ed. repeat split; assumption. }
  destruct (try_artist_match th r c (cf_primary_artist_matches c) delta) as [t k te|why] eqn:Hp.
  - injection H as Hv. subst v. split; [reflexivity|].
    destruct (try_artist_match_needs _ _ _ _ _ _ _ _ Hp) as [Hd [He [Ha Ht]]].
    split; [exact (Hlong Hd)|]. left.
    split; [exact He|]. split; [left; exact Ha | exact Ht].
  - destruct (rf_has_channel_alias r && cf_alias_artist_matches c) eqn:Hal;
      [|exact (Hswapped why H)].
    destruct (try_artist_match th r c true delta) as [t k te|why'] eqn:Hc;
      [|exact (Hswapped why H)].
    destruct t; try discriminate H.
    injection H as Hv. subst v. split; [reflexivity|].
    apply andb_true_iff in Hal.
    destruct (try_artist_match_needs _ _ _ _ _ _ _ _ Hc) as [Hd [He [_ Ht]]].
    split; [exact (Hlong Hd)|]. left.
    split; [exact He|]. split; [right; exact Hal | exact Ht].
Qed.

(** A recording is accepted for its ISRC or for its edition, artist and title. *)
Theorem accepted_by_code_or_by_names :
  forall th r c v,
    decide_candidate th r c = EV_accepted v ->
    av_id_rank v = cf_id_rank c /\
    abs_diff (cf_duration_s c) (rf_duration_s r) <= longest_gap th /\
    (cf_isrc_rel c = IR_match \/ cf_isrc_rel c = IR_preferred_match \/ names_agree r c).
Proof.
  intros th r c v H. unfold decide_candidate in H.
  destruct (rf_is_youtube r && is_derivative_only (rf_editions r)); [discriminate H|].
  destruct (Nat.leb (rf_duration_s r) 0); [discriminate H|].
  destruct (rf_is_youtube r && repaired_is_derivative r); [discriminate H|].
  destruct (cf_excluded c); [discriminate H|].
  destruct (negb (cf_playable c)); [discriminate H|].
  destruct (Nat.leb (cf_duration_s c) 0); [discriminate H|].
  cbv zeta in H.
  assert (Hcode : Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th) = true ->
                  abs_diff (cf_duration_s c) (rf_duration_s r) <= longest_gap th).
  { intro Hd. apply Nat.leb_le in Hd. unfold longest_gap. lia. }
  destruct (cf_isrc_rel c).
  - destruct (match_non_isrc_needs _ _ _ _ _ H) as [Hr [Hd Hn]].
    split; [exact Hr|]. split; [exact Hd | right; right; exact Hn].
  - destruct (Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th)) eqn:Hd;
      [|discriminate H].
    injection H as Hv. subst v.
    split; [reflexivity|]. split; [exact (Hcode eq_refl) | left; reflexivity].
  - discriminate H.
  - destruct (Nat.leb (abs_diff (cf_duration_s c) (rf_duration_s r)) (th_isrc_max_delta th)) eqn:Hd.
    + injection H as Hv. subst v.
      split; [reflexivity|]. split; [exact (Hcode eq_refl) | right; left; reflexivity].
    + destruct (match_non_isrc_needs _ _ _ _ _ H) as [Hr [Hg _]].
      split; [exact Hr|]. split; [exact Hg | right; left; reflexivity].
Qed.

(** Whether the recording is the one that the plan names. *)
Definition named_by_plan (normal : string -> text) (p : plan) (c : candidate) : Prop :=
  (editions_compatible (plan_editions p) (offered_editions c) = true /\
   (same_artist normal (pl_artist p) (c_artist c) = true \/
    exists a, pl_channel p = Some a /\ same_artist normal a (c_artist c) = true) /\
   (title_agrees (title_facts normal (pl_raw_title p) (pl_raw_title p) c) = true \/
    title_agrees (title_facts normal (pl_title p) (pl_raw_title p) c) = true)) \/
  (exists a t,
     pl_swapped p = Some (a, t) /\
     editions_compatible (editions (beside t (pl_raw_title p))) (offered_editions c) = true /\
     same_artist normal a (c_artist c) = true /\ same_title normal t (c_title c) = true).

(** The winner is one of the recordings offered. It can be played, nobody
    excluded it, its length is within 45 seconds of the track's, and it carries
    the wanted ISRC or is the one that the plan names. *)
Theorem the_winner_is_the_track :
  forall normal r excluded preferred cs v said,
    choose_recording normal r excluded preferred cs = (Some v, said) ->
    exists p c,
      plan_for normal r = Planned p /\
      In c cs /\ c_rank c = av_id_rank v /\
      c_playable c = true /\ ~ In (c_id c) excluded /\
      0 < c_seconds c /\ abs_diff (c_seconds c) (r_seconds r) <= 45 /\
      (same_isrc (r_isrc r) (c_isrc c) = true \/
       same_isrc preferred (c_isrc c) = true \/
       named_by_plan normal p c).
Proof.
  intros normal r excluded preferred cs v said H. unfold choose_recording in H.
  destruct (plan_for normal r) as [p|why]; [|discriminate H].
  cbv zeta in H. injection H as Hw _.
  destruct (select_winner_sound _ _ _ _ Hw) as [f [Hin Hdec]].
  apply in_map_iff in Hin as [c [Hf Hc]]. subst f.
  destruct (accepted_is_playable_nonexcluded_and_measured _ _ _ _ Hdec) as [Hex [Hpl [Hs _]]].
  destruct (accepted_by_code_or_by_names _ _ _ _ Hdec) as [Hrank [Hgap Hwhy]].
  cbn [cf_excluded cf_playable cf_duration_s cf_id_rank rf_duration_s
       facts_of_candidate facts_of_reference] in Hex, Hpl, Hs, Hrank, Hgap.
  exists p, c. split; [reflexivity|]. split; [exact Hc|]. split; [symmetry; exact Hrank|].
  split; [exact Hpl|]. split.
  { intro Hin. assert (Ht : existsb (String.eqb (c_id c)) excluded = true).
    { apply existsb_exists. exists (c_id c). split; [exact Hin | apply String.eqb_refl]. }
    rewrite Ht in Hex. discriminate Hex. }
  split; [exact Hs|]. split; [exact Hgap|].
  destruct Hwhy as [Hisrc | [Hisrc | Hnames]].
  - left. cbn [cf_isrc_rel facts_of_candidate] in Hisrc. unfold isrc_relation_of in Hisrc.
    destruct (c_isrc c) as [offered|]; [|discriminate Hisrc].
    destruct (r_isrc r) as [wanted|].
    + destruct (same_isrc (Some wanted) (Some offered)); [reflexivity | discriminate Hisrc].
    + destruct (same_isrc preferred (Some offered)); discriminate Hisrc.
  - right. left. cbn [cf_isrc_rel facts_of_candidate] in Hisrc. unfold isrc_relation_of in Hisrc.
    destruct (c_isrc c) as [offered|]; [|discriminate Hisrc].
    destruct (r_isrc r) as [wanted|].
    + destruct (same_isrc (Some wanted) (Some offered)); discriminate Hisrc.
    + destruct (same_isrc preferred (Some offered)); [reflexivity | discriminate Hisrc].
  - right. right. unfold names_agree in Hnames.
    cbn [cf_editions cf_primary_artist_matches cf_alias_artist_matches cf_raw_title_match
         cf_eff_title_match cf_swapped_artist_matches cf_swapped_title_matches rf_editions
         rf_has_channel_alias rf_swapped_editions facts_of_candidate facts_of_reference] in Hnames.
    destruct Hnames as [[He [Ha Ht]] | [e [He [Hed [Ha Ht]]]]].
    + left. split; [exact He|]. split.
      * destruct Ha as [Ha | [_ Ha]]; [left; exact Ha|]. right.
        destruct (pl_channel p) as [a|]; [|discriminate Ha].
        exists a. split; [reflexivity | exact Ha].
      * destruct Ht as [Ht | [tm [Heff Ht]]]; [left; exact Ht|]. right.
        destruct (nonempty (pl_title p) &&
                  negb (String.eqb (show (pl_title p)) (show (pl_raw_title p)))); [|discriminate Heff].
        injection Heff as Heff. subst tm. exact Ht.
    + right. destruct (pl_swapped p) as [[a t]|]; [|discriminate He].
      injection He as He. subst e.
      exists a, t. split; [reflexivity|]. repeat split; assumption.
Qed.

(** ---- An upload's title ---- *)

Lemma in_backwards :
  forall t p, In p (backwards t) <-> In p t.
Proof.
  intros t p. rewrite backwards_rev. symmetry. apply in_rev.
Qed.

Lemma in_skip_blank :
  forall t p, In p (skip_blank t) -> In p t.
Proof.
  intros t p H. destruct (skip_blank_drops_the_front t) as [skipped Ht].
  rewrite Ht. apply in_or_app. right. exact H.
Qed.

Lemma in_trim :
  forall t p, In p (trim t) -> In p t.
Proof.
  intros t p H. unfold trim in H. rewrite in_backwards in H. apply in_skip_blank in H.
  rewrite in_backwards in H. apply in_skip_blank in H. exact H.
Qed.

Lemma in_name_of :
  forall t p, In p (name_of t) -> In p t.
Proof.
  intros t p H. destruct (a_name_starts_its_label t) as [dropped Ht].
  apply in_trim. rewrite Ht. apply in_or_app. left. exact H.
Qed.

Lemma up_to_parts_the_text :
  forall ends t before after,
    up_to ends t = Some (before, after) -> exists q, t = before ++ q :: after.
Proof.
  intros ends t. induction t as [|p rest IH]; intros before after H; cbn [up_to] in H.
  - discriminate H.
  - destruct (ends p rest).
    + injection H as Hb Ha. subst before after. exists p. reflexivity.
    + destruct (up_to ends rest) as [[b a]|]; [|discriminate H].
      injection H as Hb Ha. subst before after.
      destruct (IH b a eq_refl) as [q Hrest]. exists q. rewrite Hrest. reflexivity.
Qed.

Lemma both_sides_are_of_the_line :
  forall t s front back,
    two_sides t s = Some (front, back) ->
    front <> [] /\ back <> [] /\ forall p, In p front \/ In p back -> In p t.
Proof.
  intros t s front back H. unfold two_sides in H.
  destruct (up_to (parts s) t) as [[before after]|] eqn:Hup; [|discriminate H].
  destruct (up_to_parts_the_text _ _ _ _ Hup) as [q Ht].
  destruct after as [|d [|c after]]; [discriminate H | discriminate H|].
  destruct (trim before) as [|p l] eqn:Hl; [discriminate H|].
  destruct (trim after) as [|p' r] eqn:Hr; [discriminate H|].
  injection H as Hfront Hback. subst front back.
  split; [discriminate|]. split; [discriminate|].
  intros x Hx. rewrite Ht. apply in_or_app. destruct Hx as [Hx | Hx].
  - left. apply in_trim. rewrite Hl. exact Hx.
  - right. right. right. right. apply in_trim. rewrite Hr. exact Hx.
Qed.

Lemma some_parting :
  forall t found,
    fold_right (fun s best => first_some (two_sides t s) best) None partings = Some found ->
    exists s, two_sides t s = Some found.
Proof.
  intros t found. generalize partings as signs.
  induction signs as [|s signs IH]; cbn [fold_right]; intro H; [discriminate H|].
  destruct (two_sides t s) as [pair|] eqn:Hs; cbn [first_some] in H.
  - exists s. rewrite Hs. exact H.
  - exact (IH H).
Qed.

Lemma in_guest :
  forall credit p, In p (guest credit) -> In p credit.
Proof.
  induction credit as [|q rest IH]; intros p H; [exact H|].
  cbn [guest] in H.
  destruct (read (Both feat gap) (q :: rest) Some) as [named|] eqn:Hread.
  - destruct (read_sound _ _ _ _ _ Hread) as [x [y [Ht [_ Hy]]]].
    injection Hy as Hy. subst y. rewrite Ht. apply in_or_app. right.
    apply in_name_of in H. revert H. clear. induction named as [|r named IH]; intro H; [exact H|].
    cbn [take_while] in H. destruct (in_bracket r); [|contradiction].
    destruct H as [H | H]; [left; exact H | right; exact (IH H)].
  - right. exact (IH p H).
Qed.

Lemma in_unquoted :
  forall t p, In p (unquoted t) -> In p t \/ p = space.
Proof.
  intros t p H. unfold unquoted in H. cbv zeta in H.
  destruct (trim t) as [|q rest] eqn:Ht; [contradiction|].
  assert (Hstay : In p (q :: rest) -> In p t \/ p = space)
    by (intro Hin; left; apply in_trim; rewrite Ht; exact Hin).
  destruct (partner quotes q) as [s|]; [|exact (Hstay H)].
  destruct (up_to _ rest) as [[inside after]|] eqn:Hup; [|exact (Hstay H)].
  destruct (up_to_parts_the_text _ _ _ _ Hup) as [c Hrest].
  assert (Hin : In p inside \/ In p after -> In p t \/ p = space).
  { intro Hx. apply Hstay. right. rewrite Hrest. apply in_or_app.
    destruct Hx as [Hx | Hx]; [left; exact Hx | right; right; exact Hx]. }
  destruct (trim inside) as [|n name] eqn:Hi; [exact (Hstay H)|].
  destruct (trim after) as [|r tail] eqn:Ha.
  - apply Hin. left. apply in_trim. rewrite Hi. exact H.
  - apply in_app_or in H as [H | [H | H]].
    + apply Hin. left. apply in_trim. rewrite Hi. exact H.
    + right. symmetry. exact H.
    + apply Hin. right. apply in_trim. rewrite Ha. exact H.
Qed.

(** The artist and the song are made of the upload's title and its channel. *)
Theorem a_split_invents_nothing :
  forall normal line uploader artist song p,
    artist_and_song normal line uploader = (artist, song) ->
    In p artist \/ In p song ->
    In p line \/ In p uploader \/ p = space.
Proof.
  intros normal line uploader artist song p H Hp. unfold artist_and_song in H. cbv zeta in H.
  set (owner := match topic_artist (trim uploader) with Some a => a | None => trim uploader end) in H.
  assert (Howner : forall x, In x owner -> In x uploader).
  { intros x Hx. subst owner. unfold topic_artist in Hx.
    destruct (backwards (trim uploader)) as [|a [|b [|c [|d before]]]] eqn:Hback;
      try (apply in_trim; exact Hx).
    match type of Hx with
    | context [if ?own then Some _ else None] => destruct own; [|apply in_trim; exact Hx]
    end.
    apply in_trim in Hx. rewrite in_backwards in Hx.
    apply in_trim. rewrite <- in_backwards, Hback. right. right. right. right. exact Hx. }
  destruct (fold_right _ None partings) as [[front back]|] eqn:Hfound.
  - destruct (some_parting _ _ Hfound) as [s Hs].
    destruct (both_sides_are_of_the_line _ _ _ _ Hs) as [_ [_ Hline]].
    destruct (mended normal false (channel_artist normal owner) front back) as [pair|] eqn:Hmend.
    + subst pair. unfold mended in Hmend.
      assert (Hsong : In p (unquoted front) -> In p line \/ In p uploader \/ p = space).
      { intro Hx. destruct (in_unquoted _ _ Hx) as [Hl | He].
        - left. apply Hline. left. exact Hl.
        - right. right. exact He. }
      destruct (choose_pure_noise_repair _ _ _ _ _ _); [discriminate Hmend | |].
      * injection Hmend as Ha Ht. subst artist song. destruct Hp as [Hp | Hp]; [|exact (Hsong Hp)].
        left. apply Hline. left. exact (in_guest _ _ Hp).
      * injection Hmend as Ha Ht. subst artist song. destruct Hp as [Hp | Hp]; [|exact (Hsong Hp)].
        right. left. apply Howner. unfold channel_artist in Hp.
        destruct (names_no_artist normal (name_of owner)); [contradiction|].
        exact (in_name_of _ _ Hp).
    + injection H as Ha Ht. subst artist song. left. apply Hline. exact Hp.
  - injection H as Ha Ht. subst artist song. destruct Hp as [Hp | Hp].
    + right. left. exact (Howner _ Hp).
    + left. exact (in_trim _ _ Hp).
Qed.

Lemma skip_blank_says :
  forall t, existsb not_blank (skip_blank t) = existsb not_blank t.
Proof.
  intro t. unfold skip_blank. induction t as [|p rest IH]; cbn [drop_while]; [reflexivity|].
  destruct (is_blank p) eqn:Hp; [|reflexivity].
  cbn [existsb]. unfold not_blank at 2. rewrite Hp. exact IH.
Qed.

Lemma backwards_says :
  forall t, existsb not_blank (backwards t) = existsb not_blank t.
Proof.
  intro t. apply eq_true_iff_eq. rewrite !existsb_exists.
  split; intros [p [Hin Hp]]; exists p; (split; [|exact Hp]); apply in_backwards; exact Hin.
Qed.

Lemma trim_says :
  forall t, existsb not_blank (trim t) = existsb not_blank t.
Proof.
  intro t. unfold trim. rewrite backwards_says, skip_blank_says, backwards_says. apply skip_blank_says.
Qed.

Lemma trimmed_says_something :
  forall t, trim t <> [] -> existsb not_blank t = true.
Proof.
  intros t H. rewrite <- skip_blank_says. unfold trim in H.
  destruct (skip_blank t) as [|p rest] eqn:Hs; [exfalso; apply H; reflexivity|].
  assert (Hp : is_blank p = false).
  { revert Hs. unfold skip_blank. clear. induction t as [|q t IH]; cbn [drop_while]; intro Hs; [discriminate Hs|].
    destruct (is_blank q) eqn:Hq; [exact (IH Hs)|]. injection Hs as He _. subst q. exact Hq. }
  cbn [existsb]. unfold not_blank at 1. rewrite Hp. reflexivity.
Qed.

Lemma something_said_stays :
  forall t, existsb not_blank t = true -> trim t <> [].
Proof.
  intros t H He. rewrite <- trim_says, He in H. discriminate H.
Qed.

Lemma unquoted_stays :
  forall t, trim t <> [] -> unquoted t <> [].
Proof.
  intros t H. unfold unquoted. cbv zeta.
  destruct (trim t) as [|p rest]; [exfalso; apply H; reflexivity|].
  destruct (match partner quotes p with Some s => _ | None => _ end) as [[inside after]|]; [|discriminate].
  destruct (trim inside) as [|q name]; [discriminate|].
  destruct (trim after); discriminate.
Qed.

(** A title that says anything names a song. *)
Theorem an_upload_has_a_song :
  forall normal line uploader,
    existsb not_blank line = true -> snd (artist_and_song normal line uploader) <> [].
Proof.
  intros normal line uploader Hline. unfold artist_and_song. cbv zeta.
  set (owner := match topic_artist (trim uploader) with Some a => a | None => trim uploader end).
  destruct (fold_right _ None partings) as [[front back]|] eqn:Hfound;
    [|cbn [snd]; exact (something_said_stays _ Hline)].
  destruct (some_parting _ _ Hfound) as [s Hs]. unfold two_sides in Hs.
  destruct (up_to (parts s) line) as [[before [|d [|c after]]]|]; try discriminate Hs.
  destruct (trim before) as [|p l] eqn:Hl; [discriminate Hs|].
  destruct (trim after) as [|q r]; [discriminate Hs|].
  injection Hs as Hfront Hback. subst front back.
  assert (Hsong : unquoted (p :: l) <> []).
  { apply unquoted_stays, something_said_stays. rewrite <- Hl, trim_says.
    apply trimmed_says_something. rewrite Hl. discriminate. }
  unfold mended. destruct (choose_pure_noise_repair _ _ _ _ _ _); cbn [snd];
    [discriminate | exact Hsong | exact Hsong].
Qed.

Lemma an_untagged_title_is_shorter :
  forall t next,
    untagged t = Some next -> nonempty next = true /\ length next < length t.
Proof.
  intros t next H. unfold untagged in H. cbv zeta in H.
  destruct (nonempty (trim (past_tag (cut last_tag t)))
            && (length (trim (past_tag (cut last_tag t))) <? length t)) eqn:E;
    [|discriminate H].
  injection H as H. subst next.
  apply andb_true_iff in E. destruct E as [Hname Hshort].
  split; [exact Hname | apply Nat.ltb_lt; exact Hshort].
Qed.

Lemma steps_end_when_none_is_left :
  forall step,
    (forall t next, step t = Some next -> length next < length t) ->
    forall most t, length t <= most -> step (steps step most t) = None.
Proof.
  intros step Hstep most. induction most as [|more IH]; intros t Hmost; cbn [steps].
  - destruct (step t) as [next|] eqn:H; [|reflexivity].
    apply Hstep in H. lia.
  - destruct (step t) as [next|] eqn:H; cbv beta iota; [|exact H].
    apply IH. apply Hstep in H. lia.
Qed.

(** No tag is left at an end, so a title that is kept can be read again. *)
Theorem an_untagged_title_stays :
  forall t, untagged_title (untagged_title t) = untagged_title t.
Proof.
  intro t.
  assert (H : untagged (untagged_title t) = None).
  { unfold untagged_title, all_steps. apply steps_end_when_none_is_left; [|apply le_n].
    intros u next Hu. exact (proj2 (an_untagged_title_is_shorter u next Hu)). }
  change (steps untagged (length (untagged_title t)) (untagged_title t) = untagged_title t).
  destruct (length (untagged_title t)) as [|n]; cbn [steps]; [reflexivity|].
  rewrite H. reflexivity.
Qed.

Theorem a_title_is_never_lost :
  forall t, nonempty t = true -> nonempty (untagged_title t) = true.
Proof.
  intro t. unfold untagged_title, all_steps. generalize (length t) as most.
  intro most. revert t. induction most as [|more IH]; intros t Ht; cbn [steps]; [exact Ht|].
  destruct (untagged t) as [next|] eqn:H; [|exact Ht].
  apply IH. exact (proj1 (an_untagged_title_is_shorter t next H)).
Qed.

Lemma trim_takes_the_ends :
  forall t, exists before after, t = before ++ trim t ++ after.
Proof.
  intro t. unfold trim.
  destruct (skip_blank_drops_the_front t) as [before H].
  destruct (skip_blank_drops_the_front (backwards (skip_blank t))) as [after G].
  exists before, (rev after).
  rewrite (backwards_rev (skip_blank (backwards (skip_blank t)))), <- rev_app_distr, <- G,
    backwards_rev, rev_involutive.
  exact H.
Qed.

Lemma past_tag_drops_the_front :
  forall t, exists front, t = front ++ past_tag t.
Proof.
  intro t. unfold past_tag. destruct (read upload_tag t Some) as [rest|] eqn:H.
  - destruct (read_sound _ _ _ _ _ H) as [x [y [Ht [_ Hy]]]].
    injection Hy as Hy. subst y. exists x. exact Ht.
  - exists []. reflexivity.
Qed.

Lemma an_untagged_step_is_inside :
  forall t next, untagged t = Some next -> exists before after, t = before ++ next ++ after.
Proof.
  intros t next H. unfold untagged in H. cbv zeta in H.
  destruct (nonempty (trim (past_tag (cut last_tag t)))
            && (length (trim (past_tag (cut last_tag t))) <? length t)); [|discriminate H].
  injection H as H.
  destruct (cut_drops_only_the_phrase last_tag t) as [dropped [Ht _]].
  destruct (past_tag_drops_the_front (cut last_tag t)) as [front Hc].
  destruct (trim_takes_the_ends (past_tag (cut last_tag t))) as [before [after Hr]].
  rewrite H in Hr.
  exists (front ++ before), (after ++ dropped).
  transitivity (cut last_tag t ++ dropped); [exact Ht|].
  transitivity ((front ++ past_tag (cut last_tag t)) ++ dropped); [rewrite <- Hc; reflexivity|].
  transitivity ((front ++ (before ++ next ++ after)) ++ dropped); [rewrite <- Hr; reflexivity|].
  rewrite <- !app_assoc. reflexivity.
Qed.

Lemma steps_stay_inside :
  forall step,
    (forall t next, step t = Some next -> exists before after, t = before ++ next ++ after) ->
    forall most t, exists before after, t = before ++ steps step most t ++ after.
Proof.
  intros step Hstep most. induction most as [|more IH]; intro t; cbn [steps].
  - exists [], []. cbn [app]. rewrite app_nil_r. reflexivity.
  - destruct (step t) as [next|] eqn:H.
    + destruct (Hstep _ _ H) as [before [after Ht]].
      destruct (IH next) as [first [last Hnext]].
      exists (before ++ first), (last ++ after).
      transitivity (before ++ next ++ after); [exact Ht|].
      transitivity (before ++ (first ++ steps step more next ++ last) ++ after);
        [rewrite <- Hnext; reflexivity|].
      rewrite <- !app_assoc. reflexivity.
    + exists [], []. cbn [app]. rewrite app_nil_r. reflexivity.
Qed.

(** Nothing inside a title changes: only its ends go. *)
Theorem an_untagged_title_is_part_of_it :
  forall t, exists before after, t = before ++ untagged_title t ++ after.
Proof.
  intro t. unfold untagged_title, all_steps.
  exact (steps_stay_inside untagged an_untagged_step_is_inside (length t) t).
Qed.
