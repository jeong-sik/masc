(** Pure decision laws for radio recording matching and selection.

    Models edition compatibility, pure-noise YouTube title repair selection,
    cross-script channel alias classification, candidate evaluation (including
    ISRC verification, preferred-ISRC promotion when the reference has no ISRC,
    cross-script alias capping to Tier_2, and swapped YouTube credits),
    deterministic winner selection over a list of candidate facts, and which
    recording stays when two services name different ISRCs.

    Text parsing, Unicode NFKC case-folding, and lexicographic ID ranking stay
    in the OCaml caller; this module owns the pure decision rules. *)

From Stdlib Require Import List Bool Arith Lia.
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
