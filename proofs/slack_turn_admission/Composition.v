(** A direct turn uses one writer observation. When that observation is a
    guest, the host must supply the outside-text speaker for an unverified
    channel person. This correspondence is an explicit premise. Neither
    decision module proves how the OCaml host builds a speaker. *)

From Stdlib Require Import List.
From MascSlackTurnAdmission Require SlackTurnAdmissionLaws.
From MascOutsideText Require OutsideTextLaws.

Module A := SlackTurnAdmissionLaws.
Module T := OutsideTextLaws.

Module Guest.
  Section Turn.
    Context {P S : Type}.
    Variable w : A.writer P.
    Variable sp : T.speaker P.
    Hypothesis same_message : w = A.Guest -> sp = T.Unverified_channel_person.
    Hypothesis admitted :
      A.judge_person w = A.Run_guest_turn \/ A.judge_operator w = A.Run_guest_turn.

    Theorem opening :
      T.principal_of sp = T.Nobody.
    Proof.
      destruct (A.a_guest_turn_is_only_for_a_guest P w) as [person operator].
      assert (guest : w = A.Guest).
      { destruct admitted as [H|H].
        - apply (proj1 person). exact H.
        - apply (proj1 operator). exact H. }
      rewrite (same_message guest).
      exact (proj1 (@T.unverified_speakers_have_no_principal P)).
    Qed.

    (** The account lookup here may have changed since admission. Even a
        newly established link cannot make the guest own a recorded writer
        on resumption. Only a person who may order the Keeper goes without a
        standing, and that is read from the records, not from this turn. *)
    Theorem resumed_writer_visible
      (p_eqb : P -> P -> bool) (manages : P -> bool) (fact : S -> S -> T.account_fact P)
      (writer : T.identity P S) :
      T.standing_of p_eqb manages fact
        (T.principal_of (T.Resumed (T.principal_of sp))) writer = None
      <-> T.operator_identity manages fact writer = true.
    Proof.
      destruct (@T.carried_principal_is_kept P (T.principal_of sp)) as [_ [_ resume]].
      rewrite resume, opening. apply T.nobody_sees_every_writer_but_the_managers.
    Qed.

    (** A reusable approval must have been made for Nobody and cover every
        current writer. A person's approval and an operator's approval both
        fail the first condition, even for an identical record. *)
    Theorem approval_bound
      (p_eqb : P -> P -> bool) (s_eqb : S -> S -> bool)
      (peq : forall a b, p_eqb a b = true <-> a = b)
      (seq : forall a b, s_eqb a b = true <-> a = b)
      (g : T.grant P S) (now : T.record_state P S) :
      T.grant_applies p_eqb s_eqb g now (T.principal_of sp) = true ->
      T.granted_principal g = T.Nobody /\
      exists ids, now = T.Recorded ids /\ incl ids (T.granted_record g).
    Proof.
      rewrite opening. apply (@T.grant_holds_only_for_what_it_saw P S p_eqb peq s_eqb seq).
    Qed.

    Section Effects.
      Context {K : Type}.
      Variable p_eqb : P -> P -> bool.
      Variable k_eqb : K -> K -> bool.
      Variable manages : P -> bool.
      Variable fact : S -> S -> T.account_fact P.
      Let resumed := T.principal_of (T.Resumed (T.principal_of sp)).

      (** If the rules cannot be read, no recorded writer but a manager is
          omitted on this turn. An explicitly empty record remains different
          from an unavailable one. An answer in this chat is not outward. *)
      Theorem unread_decision (k : K) (record : T.record_state P S) e :
        T.decide p_eqb k_eqb manages k T.Rules_unread record fact resumed e =
          if T.outward e then
            match record with
            | T.Recorded ids =>
                if forallb (T.operator_identity manages fact) ids then T.Run else T.Ask
            | T.Unrecorded => T.Ask
            end
          else T.Run.
      Proof.
        unfold T.decide. destruct (T.outward e); [|reflexivity].
        destruct record as [ids|]; [|reflexivity].
        induction ids as [|head rest IH]; [reflexivity|].
        cbn [T.standings forallb].
        destruct (T.standing_of p_eqb manages fact resumed head) eqn:H.
        - destruct (T.operator_identity manages fact head) eqn:M; [|reflexivity].
          apply (resumed_writer_visible p_eqb manages fact head) in M.
          fold resumed in M. congruence.
        - apply (resumed_writer_visible p_eqb manages fact head) in H.
          rewrite H. exact IH.
      Qed.

      (** The grant can change between opening and the effect. This
          theorem needs the current lookup as well as the opening verdict. *)
      Theorem matching_rule
        (keq : forall a b, k_eqb a b = true <-> a = b)
        k rules ids e row team user :
        In (T.Slack_account (Some team) user) ids ->
        fact team user = T.Admitted_guest ->
        In row rules -> T.rule_keeper row = k ->
        In T.Guest (T.rule_writers row) ->
        In e (T.rule_ask row) -> T.outward e = true ->
        T.decide p_eqb k_eqb manages k (T.Rules_read rules) (T.Recorded ids)
          fact resumed e = T.Ask.
      Proof.
        intros recorded guest member owner writer effect outward.
        apply (@T.rule_is_enforced P S K p_eqb k_eqb keq manages
                 k rules ids fact resumed e row T.Guest member owner writer);
          [|exact effect|exact outward].
        apply T.standings_In.
        exists (T.Slack_account (Some team) user). split; [exact recorded|].
        unfold resumed. rewrite opening. cbn [T.principal_of].
        unfold T.standing_of, T.own_words, T.same_as, T.operator_identity.
        rewrite guest. reflexivity.
      Qed.

      (** The host chooses one check. The Slack identity check uses the
          registered owner and a Keeper-specific lookup. The manager
          check uses the turn principal and a separate authorship lookup.
          Compare them on the same reviewer, even when the original
          writer was recorded without a team. *)
      Theorem recorded_writer_checks
        (s_eqb : S -> S -> bool)
        (peq : forall a b, p_eqb a b = true <-> a = b)
        (seq : forall a b, s_eqb a b = true <-> a = b)
        is_operator linked_users ids team user :
        In (T.Slack_account (Some team) user) ids \/
        In (T.Slack_account None user) ids ->
        let reviewer := T.Slack_account (Some team) user in
        (forall owner (owner_fact : S -> S -> T.account_fact P),
          T.same_as p_eqb owner_fact (T.Person owner) reviewer = true <->
          owner_fact team user = T.Linked owner true) /\
        T.answer_accepted p_eqb s_eqb is_operator fact linked_users resumed
          (T.Recorded ids) reviewer = false.
      Proof.
        intro recorded. cbv zeta. split.
        { intros owner owner_fact. cbn [T.same_as].
          destruct (owner_fact team user) as [person [|]| | |]; try (split; discriminate).
          rewrite peq. split; congruence. }
        destruct recorded as [recorded|recorded].
        - apply (@T.a_recorded_writer_cannot_answer P S p_eqb peq s_eqb seq);
            [exact recorded | unfold resumed; rewrite opening; apply T.nobody_owns_no_text].
        - apply (@T.a_teamless_writer_cannot_answer P S p_eqb s_eqb seq);
            [exact recorded | unfold resumed; rewrite opening; apply T.nobody_owns_no_text].
      Qed.
    End Effects.
  End Turn.
End Guest.
