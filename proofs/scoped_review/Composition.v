(** From a Patchbay rule to the call that it stopped.

    [OutsideTextLaws] decides whether a call has to be asked about and whether the
    judge model may answer. [ScopedReviewLaws] decides whose answer counts in the
    Gate and when the call runs on it. Here the first decision is put into the
    second, as [Keeper_outside_text.gate] does.

    What the product has to keep:
    - The turn asks for every tool call before it runs
      ([Keeper_outside_text.before_call]).
    - The Gate mode is read again for every question ([Keeper_gate_mode.read]).
    - A look says [Eligible] only when the question, put again, is the same and
      [still_answers] holds ([Keeper_outside_text.gate]).
    - The store writes that an approval is spent for one caller at a time
      ([Keeper_approval_queue_grant.consume_review]). *)

From Stdlib Require Import List Bool.
From MascOutsideText Require OutsideTextLaws.
From MascScopedReview Require ScopedReviewLaws.
Import ListNotations.
Module T := OutsideTextLaws.
Module R := ScopedReviewLaws.

Definition to_the_judge (who : T.answerer) : bool :=
  match who with
  | T.Asks_judge => true
  | T.Asks_person | T.No_question => false
  end.

Theorem queue_chat_review_exactly who bounded :
  T.queue_chat_review who bounded = true <-> who = T.Asks_person /\ bounded = false.
Proof.
  split.
  - destruct who, bounded; simpl; intro H; try discriminate; split; reflexivity.
  - intros [-> ->]. reflexivity.
Qed.

Section Stopped_call.
  Context {P S K : Type}.
  Variable p_eqb : P -> P -> bool.
  Variable k_eqb : K -> K -> bool.
  Hypothesis k_exact : forall a b, k_eqb a b = true <-> a = b.
  Variable managers : T.managers P.
  Variable keeper : K.

  (** What the host reads for one call. [workspace]: the Gate mode, [None] when
      it cannot be read. [guest_turn]: a guest opened the turn. *)
  Record reading := Reading
    { workspace : option R.mode
    ; guest_turn : bool
    ; rows : T.rules_state K
    ; writers : T.record_state P S
    ; accounts : S -> S -> T.account_fact P
    ; works_for : T.principal P
    }.

  Definition judge_on (g : reading) : bool :=
    R.mode_lets_judge_review (workspace g) && negb (guest_turn g).

  Definition answerer (g : reading) (e : T.effect_kind) : T.answerer :=
    T.answered_by p_eqb k_eqb managers (judge_on g) keeper (rows g) (writers g)
      (accounts g) (works_for g) e.

  Definition question (g : reading) (e : T.effect_kind) : R.review :=
    R.asked_as (to_the_judge (answerer g e)).

  (** The turn of a guest, a mode on Manual and a mode that cannot be read. *)
  Definition closed_to_the_judge (g : reading) : Prop :=
    guest_turn g = true \/ workspace g = Some R.Manual \/ workspace g = None.

  Lemma closed_is_off g : closed_to_the_judge g -> judge_on g = false.
  Proof.
    unfold judge_on. intros [-> | [-> | ->]]; [|reflexivity|reflexivity].
    apply andb_false_r.
  Qed.

  Lemma off_asks_no_judge g e : judge_on g = false -> answerer g e <> T.Asks_judge.
  Proof.
    unfold answerer, T.answered_by. intros ->.
    repeat match goal with
      | |- context [if ?b then _ else _] => destruct b
      | |- context [match ?x with T.Run => _ | T.Ask => _ end] => destruct x
      end; discriminate.
  Qed.

  Theorem a_closed_turn_asks_a_person :
    forall g e, closed_to_the_judge g -> question g e = R.Person_only.
  Proof.
    intros g e Closed. unfold question.
    pose proof (off_asks_no_judge g e (closed_is_off g Closed)) as No.
    destruct (answerer g e); [reflexivity | contradiction (No eq_refl) | reflexivity].
  Qed.

  (** A rule covers this call: it is on for the Keeper, it names somebody whose
      text the session holds, and it asks before this effect. *)
  Definition covered (g : reading) (e : T.effect_kind) : Prop :=
    exists rs ids r w,
      rows g = T.Rules_read rs /\ writers g = T.Recorded ids /\
      In r rs /\ T.rule_keeper r = keeper /\ In w (T.rule_writers r) /\
      In w (T.standings p_eqb managers (accounts g) (works_for g) ids) /\
      In e (T.rule_ask r) /\ T.askable e = true.

  Lemma a_covered_call_is_asked_about g e : covered g e -> answerer g e <> T.No_question.
  Proof.
    intros [rs [ids [r [w [Rows [Ids [Row [Owner [Writer [Seen [Effect Askable]]]]]]]]]]] None_.
    unfold answerer in None_. rewrite Rows, Ids in None_.
    apply T.no_question_iff_run in None_. destruct None_ as [Runs _].
    rewrite (@T.rule_is_enforced P S K p_eqb k_eqb k_exact managers keeper rs ids
               (accounts g) (works_for g) e r w Row Owner Writer Seen Effect Askable)
      in Runs.
    discriminate Runs.
  Qed.

  (** No mode and no standing rule lets a covered call through. It runs only
      after somebody who may answer did, and one approval runs one call. *)
  Theorem a_covered_call_runs_only_on_an_answer :
    forall (person : Type) g e,
      covered g e ->
      answerer g e <> T.No_question /\
      R.modes_decide (R.Scoped (question g e)) = false /\
      forall ms,
        (forall caller,
           R.at_place person (R.run person (question g e) ms) caller = R.Ran ->
           exists by_whom named kept given,
             In (R.Decides person by_whom named kept) ms /\
             R.answer_of (question g e) by_whom named kept = Some given) /\
        (forall a b,
           R.at_place person (R.run person (question g e) ms) a = R.Ran ->
           R.at_place person (R.run person (question g e) ms) b = R.Ran -> a = b).
  Proof.
    intros person g e Covered.
    split; [exact (a_covered_call_is_asked_about g e Covered)|].
    split; [apply R.the_modes_never_answer_a_rule|].
    intros ms. split.
    - intros caller Ran.
      exact (proj1 (R.a_stopped_call_runs_only_on_an_answer person (question g e)
                      ms caller Ran)).
    - intros a b. apply R.one_approval_runs_one_call.
  Qed.

  (** In a guest's turn, and with the mode on Manual, the answer is a person's. *)
  Theorem a_closed_turn_runs_only_on_a_persons_answer :
    forall (person : Type) g e ms caller,
      closed_to_the_judge g ->
      R.at_place person (R.run person (question g e) ms) caller = R.Ran ->
      exists who, In (R.Decides person R.A_person (Some who) false) ms.
  Proof.
    intros person g e ms caller Closed. rewrite (a_closed_turn_asks_a_person g e Closed).
    apply R.a_persons_question_runs_only_on_a_persons_answer.
  Qed.

  Theorem covered_closed_chat_uses_the_queue g e :
    covered g e -> closed_to_the_judge g ->
    T.queue_chat_review (answerer g e) false = true.
  Proof.
    intros Covered Closed.
    pose proof (a_covered_call_is_asked_about g e Covered) as Asked.
    pose proof (off_asks_no_judge g e (closed_is_off g Closed)) as Person.
    destruct (answerer g e); [contradiction (Asked eq_refl) |
      contradiction (Person eq_refl) | reflexivity].
  Qed.

  (** Routing is not a grant. Even a rule that would ordinarily be
      decided by the workspace mode needs a named person's answer. *)
  Theorem a_queued_chat_call_runs_only_on_a_persons_answer :
    forall (person : Type) g e bounded,
      T.queue_chat_review (answerer g e) bounded = true ->
      R.modes_decide (R.Scoped (question g e)) = false /\
      forall ms caller,
        R.at_place person (R.run person (question g e) ms) caller = R.Ran ->
        exists who, In (R.Decides person R.A_person (Some who) false) ms.
  Proof.
    intros person g e bounded Queued.
    apply queue_chat_review_exactly in Queued as [Asked _].
    unfold question. rewrite Asked.
    split; [apply R.the_modes_never_answer_a_rule|].
    intros ms caller. apply R.a_persons_question_runs_only_on_a_persons_answer.
  Qed.

  (** What a look finds for an answer that fits the call in every other way. *)
  Definition look_at {person : Type} (g : reading) (e : T.effect_kind)
      (given : R.answer person) : R.standing :=
    if R.still_answers (question g e) given then R.Eligible else R.Ineligible.

  (** The judge said yes and the operator then set the mode to Manual, or the
      call is made again in a guest's turn: its yes no longer runs the call, not
      even when the change came while the approval was being spent. *)
  Theorem a_judges_yes_does_not_outlive_its_turn :
    forall (person receipt problem : Type) before now e
           (spend : unit -> R.spending receipt problem) r,
      closed_to_the_judge now ->
      R.attempt (fun _ => look_at before e (@R.Answered_by_judge person)) spend
        (fun _ => look_at now e (@R.Answered_by_judge person)) <> R.Runs r.
  Proof.
    intros person receipt problem before now e spend r Closed Runs.
    apply R.a_call_runs_exactly_on_two_good_looks in Runs.
    destruct Runs as [_ [_ Again]]. unfold look_at in Again.
    rewrite (a_closed_turn_asks_a_person now e Closed) in Again. discriminate Again.
  Qed.
End Stopped_call.

(** The conclusions are not empty: a covered call of an ordinary turn runs on the
    judge's yes, and the same call waits in a guest's turn. *)
Definition no_accounts : nat -> nat -> T.account_fact nat := fun _ _ => T.No_grant.
Definition a_rule : T.rule nat :=
  {| T.rule_keeper := 0; T.rule_writers := [T.Unknown]; T.rule_ask := [T.Writes_outside] |}.
Definition mail_was_read (guest : bool) : @reading nat nat nat :=
  Reading (Some R.Always_allow) guest (T.Rules_read [a_rule])
    (T.Recorded [T.Unknown_writer]) no_accounts T.Nobody.
Definition the_judge_says_yes : list (R.move nat) :=
  [ R.Decides nat R.The_judge (Some 7) false; R.Looks nat 1 R.Eligible;
    R.Spends nat 1; R.Looks_again nat 1 R.Eligible ].

Theorem the_judge_runs_it_only_where_it_may_answer :
  forall managers,
    let asked guest :=
      question Nat.eqb Nat.eqb managers 0 (mail_was_read guest) T.Writes_outside in
    R.at_place nat (R.run nat (asked false) the_judge_says_yes) 1 = R.Ran /\
    R.at_place nat (R.run nat (asked true) the_judge_says_yes) 1 = R.Outside.
Proof. intro managers. split; reflexivity. Qed.
