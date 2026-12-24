(** A direct turn uses one writer observation. When that observation is a
    guest, the host must supply the outside-text speaker for an unverified
    channel person. This correspondence is an explicit premise. Neither
    decision module proves how the OCaml host builds a speaker. *)

From Stdlib Require Import List.
From MascSlackTurnAdmission Require SlackTurnAdmissionLaws.
From MascOutsideText Require OutsideTextLaws.
From MascLaneAction Require Composition.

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
      (p_eqb : P -> P -> bool) (manages : T.managers P) (fact : S -> S -> T.account_fact P)
      (writer : T.identity P S) :
      T.standing_of p_eqb manages fact
        (T.principal_of (T.Resumed (T.principal_of sp))) writer = None
      <-> T.operator_identity manages fact writer = true.
    Proof.
      destruct (@T.carried_principal_is_kept P (T.principal_of sp)) as [_ [_ resume]].
      rewrite resume, opening. apply T.nobody_sees_every_writer_but_the_managers.
    Qed.

    (** A reusable approval must have been made for Nobody and cover every
        current writer whose words can ask. A person's approval and an operator's approval both
        fail the first condition, even for an identical record. *)
    Theorem approval_bound
      (p_eqb : P -> P -> bool) (s_eqb : S -> S -> bool)
      (peq : forall a b, p_eqb a b = true <-> a = b)
      (seq : forall a b, s_eqb a b = true <-> a = b)
      (manages : T.managers P) (fact : S -> S -> T.account_fact P)
      (g : T.grant P S) (now : T.record_state P S) :
      T.grant_applies p_eqb s_eqb manages fact g now (T.principal_of sp) = true ->
      T.granted_principal g = T.Nobody /\
      exists ids, now = T.Recorded ids /\
        forall i s, In i ids -> T.standing_of p_eqb manages fact T.Nobody i = Some s ->
          In i (T.granted_record g).
    Proof.
      rewrite opening. apply (@T.grant_holds_only_for_what_it_saw P S p_eqb peq s_eqb seq manages).
    Qed.

    Section Effects.
      Context {K : Type}.
      Variable p_eqb : P -> P -> bool.
      Variable k_eqb : K -> K -> bool.
      Variable manages : T.managers P.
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
        In e (T.rule_ask row) -> T.askable e = true ->
        T.decide p_eqb k_eqb manages k (T.Rules_read rules) (T.Recorded ids)
          fact resumed e = T.Ask.
      Proof.
        intros recorded guest member owner writer effect askable.
        apply (@T.rule_is_enforced P S K p_eqb k_eqb keq manages
                 k rules ids fact resumed e row T.Guest member owner writer);
          [|exact effect|exact askable].
        apply T.standings_In.
        exists (T.Slack_account (Some team) user). split; [exact recorded|].
        unfold resumed. rewrite opening. cbn [T.principal_of].
        unfold T.standing_of, T.own_words, T.same_as, T.operator_identity.
        rewrite guest. reflexivity.
      Qed.

      (** The host chooses one check. For a Slack request it is the
          registered owner's identity, read with a Keeper-specific lookup.
          Any other request takes a manager's answer. *)
      Theorem registered_owner_check
        (peq : forall a b, p_eqb a b = true <-> a = b)
        (owner_fact : S -> S -> T.account_fact P) owner team user :
        T.same_as p_eqb owner_fact (T.Person owner)
          (T.Slack_account (Some team) user) = true <->
        owner_fact team user = T.Linked owner true.
      Proof.
        cbn [T.same_as].
        destruct (owner_fact team user) as [person [|]| | |]; try (split; discriminate).
        rewrite peq. split; congruence.
      Qed.

      (** An account the lookup reads as a guest's cannot approve. An
          invitation never makes its account one that may order the
          Keeper. *)
      Theorem guest_cannot_approve (record : T.record_state P S) team user :
        fact team user = T.Admitted_guest ->
        T.answer_accepted manages fact record (T.Slack_account (Some team) user) = false.
      Proof.
        intro guest. destruct record as [ids|]; [|reflexivity].
        unfold T.answer_accepted, T.operator_identity. rewrite guest. reflexivity.
      Qed.
    End Effects.
  End Turn.
End Guest.

(** A guest's message that asks for an add-on action, from the channel to the
    Lane's worker.

    A guest turn has no principal. So the account that wrote has a standing
    in it whatever the account records say by then: it is still invited, a
    person linked it, or the invitation ended. A rule that names all three
    asks before every such action of the session. The same holds in a turn
    that another person opens later. An account that could not be read has the
    standing [Unknown], and the call is left to a person.

    The account's words ask for nothing in a turn of the person who linked it,
    nor in any turn once that person may order the Keeper. Both need the
    account to read as [Linked _ true]. It does not while the invitation
    stands, nor when the link is not usable, such as one that is being
    withdrawn. Then the words are asked about in those turns too.

    An approval is compared for the turn that asked. So it can be taken in the
    turn that it wakes, and a question that the person who linked the account
    put in a turn of their own leaves the account out. *)
Module GuestAction.
  Module R := MascLaneAction.Composition.

  Section Message.
    Context {P S K Request Input Question : Type}.
    Variable p_eqb : P -> P -> bool.
    Variable s_eqb : S -> S -> bool.
    Variable k_eqb : K -> K -> bool.
    Variable same_request : Request -> Request -> bool.
    Variable same_input : Input -> Input -> bool.
    Hypothesis p_exact : forall a b, p_eqb a b = true <-> a = b.
    Hypothesis s_exact : forall a b, s_eqb a b = true <-> a = b.
    Hypothesis k_exact : forall a b, k_eqb a b = true <-> a = b.
    Hypothesis request_exact : forall a b, same_request a b = true <-> a = b.
    Hypothesis input_exact : forall a b, same_input a b = true <-> a = b.
    Variable keeper : K.

    Variable w : A.writer P.
    Variable sp : T.speaker P.
    Hypothesis same_message : w = A.Guest -> sp = T.Unverified_channel_person.
    Hypothesis admitted :
      A.judge_person w = A.Run_guest_turn \/ A.judge_operator w = A.Run_guest_turn.
    Variables team user : S.

    Definition account : T.identity P S := T.Slack_account (Some team) user.

    (** The turn that the message opened, also when it resumes. The host holds
        the admission that opened it ([Keeper_outside_text.read_sender]). *)
    Definition the_guests_turn (g : @R.reading P S K Question) : Prop :=
      R.opened_by g = T.principal_of (T.Resumed (T.principal_of sp)) /\
      R.guest_turn g = true.

    (** What the host reads for one call: the guest's own turn, or a turn of
        someone who did not write the message. The account does not read as
        that of a person who may order the Keeper. *)
    Definition under_the_rule (g : @R.reading P S K Question) : Prop :=
      (the_guests_turn g \/
       T.same_as p_eqb (R.accounts g) (R.opened_by g) account = false) /\
      T.operator_identity (R.managers g) (R.accounts g) account = false /\
      exists rows row,
        R.rules g = T.Rules_read rows /\ In row rows /\
        T.rule_keeper row = keeper /\
        incl (T.Guest :: T.Linked_person :: T.Stranger :: nil)
          (T.rule_writers row) /\
        In T.Writes_outside (T.rule_ask row).

    Lemma another_wrote_it g :
      under_the_rule g ->
      T.same_as p_eqb (R.accounts g) (R.opened_by g) account = false.
    Proof.
      intros [Turn _]. destruct Turn as [[Own _] | Apart]; [| exact Apart].
      rewrite Own. cbn [T.principal_of].
      rewrite (Guest.opening w sp same_message admitted). reflexivity.
    Qed.

    Lemma the_guest_is_asked_about g :
      under_the_rule g -> R.asks_about p_eqb keeper account g.
    Proof.
      intros Rule. pose proof (another_wrote_it g Rule) as Apart.
      destruct Rule
        as [_ [Orders [rows [row [Rows [Row [Owner [Names Effect]]]]]]]].
      unfold R.asks_about. rewrite Rows. exists row.
      split; [exact Row |]. split; [exact Owner |]. split; [exact Effect |].
      unfold R.stands, T.standing_of, T.own_words, T.unread_account.
      rewrite Apart, Orders. cbn [account orb negb andb].
      destruct (R.accounts g team user) as [person [|] | | |];
        [ right; exists T.Linked_person | right; exists T.Stranger
        | right; exists T.Guest | right; exists T.Stranger
        | left; reflexivity ];
        (split; [reflexivity | apply Names; simpl; tauto]).
    Qed.

    (** No question goes to the judge model in the guest's own turn, nor while
        the account could not be read. In another turn it may, when the
        operator's mode lets it. *)
    Theorem a_guest_is_left_to_a_person (now : @R.world P S Request Input Question)
        g pr :
      In account (R.writers now) -> under_the_rule g ->
      the_guests_turn g \/ R.accounts g team user = T.Not_read ->
      R.asked p_eqb k_eqb keeper now g pr <> T.Asks_judge.
    Proof.
      intros Held Rule Where.
      apply (R.the_judge_is_not_asked p_eqb k_eqb keeper account now g pr Held).
      destruct Where as [[_ Own] | Unread].
      - left. unfold R.judge_on. rewrite Own.
        destruct (R.judge_mode g); reflexivity.
      - right. unfold T.unread_account.
        rewrite (another_wrote_it g Rule). cbn [account negb andb].
        rewrite Unread. reflexivity.
    Qed.

    Definition after_the_message (m : @R.move P S K Request Input Question) :
        Prop :=
      match m with
      | R.Session ev => ev <> T.New_session
      | R.Calls g _ _ _ => under_the_rule g
      | R.Approves _ => True
      | R.Another_asks _ _ => True
      | R.Lane_event _ _ => True
      end.

    (** The worker runs a request of the Keeper only after exactly that action
        was approved, and once at most. The approval holds the guest's account,
        unless the person who linked the account put the question in a turn of
        their own ([own_question]). A person gave it if the Keeper called in
        the guest's own turn, or while the account could not be read
        ([a_guest_is_left_to_a_person]). *)
    Theorem runs_only_after_an_approval
      (before : @R.world P S Request Input Question) ms r x :
      let step := R.step p_eqb s_eqb k_eqb same_request same_input keeper in
      let run := R.run p_eqb s_eqb k_eqb same_request same_input keeper in
      let heard :=
        step before (R.Session (T.Entered (T.entry_writers (T.Spoken account)))) in
      Forall after_the_message ms ->
      R.kept before r = None ->
      R.kept (run heard ms) r = Some x -> R.by_keeper x = true ->
      R.runs (R.kept (run heard ms) r) <= 1 /\
      R.approved_first p_eqb s_eqb k_eqb same_request same_input keeper account
        heard ms r (R.taken_input x).
    Proof.
      intros step run heard Later None Kept Ours.
      apply (R.an_action_runs_only_after_its_approval
               p_eqb s_eqb k_eqb same_request same_input keeper
               p_exact s_exact k_exact request_exact input_exact account);
        try assumption.
      - left. reflexivity.
      - revert Later. apply Forall_impl. intros m.
        destruct m as [ev | a | g q i live | q i | q e]; simpl; intros H;
          try exact H.
        exact (the_guest_is_asked_about g H).
    Qed.
  End Message.
End GuestAction.
