(** What the host asks about one tool call that both an outside-text rule and a
    tool cable cover. The rules are asked before the tool starts
    ([Keeper_outside_text.check]) and the cable at the Gate, inside the tool
    ([Keeper_gate_cable.decide]). Both go by the kind of effect that the host
    gives the call. *)
From Stdlib Require Import List Bool.
From MascOutsideText Require OutsideTextLaws.
From MascScopedReview Require ScopedReviewLaws Composition.
From MascToolCable Require ToolCableLaws.
Import ListNotations.
Module T := OutsideTextLaws.
Module L := ToolCableLaws.
Module Rule := MascScopedReview.Composition.
Module Review := ScopedReviewLaws.

(** The review lets this caller reach the tool only after spending the
    approval and checking it again. Another caller may hold it instead. *)
Definition released (p : Review.place) : bool :=
  match p with
  | Review.Ran => true
  | Review.Outside | Review.Looked | Review.Holds | Review.Turned_away => false
  end.

Section Call.
  Context {C J B R N F G Q : Type}.
  Variable same_cable : C -> C -> bool.
  Variable same_judge : J -> J -> bool.

  (** Whether the tool starts. [answer] is who answers for the rules
      ([T.answered_by]), and [approved] says that they allowed this very
      call. *)
  Definition starts (answer : T.answerer) (approved : bool) : bool :=
    match answer with
    | T.No_question => true
    | T.Asks_judge | T.Asks_person => approved
    end.

  Definition runs (answer : T.answerer) (approved gate : bool)
      (d : L.decision C J T.effect_kind B R N F G Q) : bool :=
    starts answer approved && L.runs gate d.

  Hypothesis same_cable_exact : forall a b, same_cable a b = true <-> a = b.
  Hypothesis same_judge_exact : forall a b, same_judge a b = true <-> a = b.

  (** A call that a rule asks about and a cable takes passes both. The cable's
      judge is a model, and its yes is no answer to the rule's question: where
      the rule leaves the question to a person, the person has allowed the call.
      That answer in turn does not stand for the judge's. Only a permission of
      the call's own ([permitted]) spares it the judge, and never the rule. *)
  Theorem neither_question_answers_the_other :
    forall answer approved gate first permitted waiting e judge second asked_since,
      runs answer approved gate
        (L.decide same_cable same_judge T.effect_eqb first permitted waiting e judge second
           asked_since)
        = true ->
      (answer = T.No_question \/ approved = true)
      /\ (permitted tt = None -> forall c, first tt = L.Wired c -> In e (L.tc_takes c) ->
          judge c = L.Said L.Run_it /\ L.same_path T.effect_eqb c e (second tt)).
  Proof.
    intros answer approved gate first permitted waiting e judge second asked_since H.
    unfold runs in H. apply andb_prop in H as [Started Ran]. split.
    - destruct answer; [left; reflexivity | right; exact Started | right; exact Started].
    - intros Nothing c Wired Listed.
      apply (L.a_cable_takes_exactly_the_kinds_it_lists _ T.effect_eqb_eq) in Listed.
      apply (L.what_runs_was_permitted_or_judged _ _ _ same_cable_exact same_judge_exact)
        in Ran as [[[None_wired | [c' [Wired' Untaken]]] _] | [[_ [g Own]] |
                               [_ [c' [Wired' [_ [_ [_ [Passed [Same _]]]]]]]]]].
      + rewrite Wired in None_wired. discriminate None_wired.
      + rewrite Wired in Wired'. injection Wired' as <-.
        rewrite Listed in Untaken. discriminate Untaken.
      + rewrite Own in Nothing. discriminate Nothing.
      + rewrite Wired in Wired'. injection Wired' as <-. split; assumption.
  Qed.

  Definition after_review {P S K : Type} (p_eqb : P -> P -> bool) (k_eqb : K -> K -> bool)
      (managers : T.managers P) (keeper : K) (g : @Rule.reading P S K) (e : T.effect_kind)
      (person : Type) (ms : list (Review.move person)) (caller : nat) :=
    let q := Rule.question p_eqb k_eqb managers keeper g e in
    runs (Rule.answerer p_eqb k_eqb managers keeper g e)
      (released (Review.at_place person (Review.run person q ms) caller)).

  (** Follow one effect from its matching rule, through the review of this
      call, to the cable. In a guest turn, in Manual mode or when the mode
      is unreadable, even an existing permission at the cable cannot stand
      for the person's answer. The host supplies the same effect and the
      same call's review history at both checks. *)
  Theorem a_tool_cable_cannot_answer_for_a_person
      {P S K : Type} (p_eqb : P -> P -> bool) (k_eqb : K -> K -> bool)
      (k_exact : forall x y, k_eqb x y = true <-> x = y)
      (managers : T.managers P) (keeper : K) (g : @Rule.reading P S K)
      (person : Type) :
    forall ms caller gate first permitted waiting e judge second asked_since,
      Rule.covered p_eqb managers keeper g e ->
      Rule.closed_to_the_judge g ->
      after_review p_eqb k_eqb managers keeper g e person ms caller gate
        (L.decide same_cable same_judge T.effect_eqb first permitted waiting e judge
           second asked_since) = true ->
      (exists who, In (Review.Decides person Review.A_person (Some who) false) ms)
      /\ (permitted tt = None -> forall c, first tt = L.Wired c -> In e (L.tc_takes c) ->
          judge c = L.Said L.Run_it /\ L.same_path T.effect_eqb c e (second tt)).
  Proof.
    intros ms caller gate first permitted waiting e judge second asked_since Covered Closed Ran.
    unfold after_review in Ran.
    apply neither_question_answers_the_other in Ran as [Started Judged].
    split; [|exact Judged].
    destruct Started as [Skipped | Approved].
    - exfalso. exact (@Rule.a_covered_call_is_asked_about P S K p_eqb k_eqb k_exact
                        managers keeper g e Covered Skipped).
    - destruct (Review.at_place person
          (Review.run person (Rule.question p_eqb k_eqb managers keeper g e) ms) caller)
        eqn:Reached; try discriminate Approved.
      eapply Rule.a_closed_turn_runs_only_on_a_persons_answer; [exact Closed | exact Reached].
  Qed.

  (** A judge that let the call run counts as an answer to the rule. *)
  Definition runs_on_either (answer : T.answerer) (approved gate : bool)
      (d : L.decision C J T.effect_kind B R N F G Q) : bool :=
    match d with
    | L.Cable_answers _ L.Runs_judged => true
    | L.Cable_answers _ (L.Asks_person _) | L.Cable_answers _ (L.Waits_already _)
    | L.Cable_answers _ (L.Call_stops _)
    | L.Runs_permitted _ | L.Gate_answers | L.Asks_for_unread_patches | L.Waits_unread _ =>
        runs answer approved gate d
    end.
End Call.

(** Hold the call, patch and guest account fixed. Even a Gate permission
    or a second model saying yes cannot replace the person's decision.
    Conversely, a person cannot make a silent cable judge let a call pass. *)
Module Guest_call.
  Definition g : @Rule.reading bool bool bool :=
    {| Rule.workspace := Some Review.Auto_judge; Rule.guest_turn := true;
       Rule.rows := T.Rules_read [T.mk_rule true [T.Guest] [T.Runs_code]];
       Rule.writers := T.Recorded [T.Slack_account (Some true) false];
       Rule.accounts := fun _ _ => T.Admitted_guest; Rule.works_for := T.Nobody |}.

  Definition call (by_whom : Review.decider) (permission : option unit) (allows : bool) :=
    let ms := [Review.Decides unit by_whom (Some tt) false;
               Review.Looks unit 0 Review.Eligible; Review.Spends unit 0;
               Review.Looks_again unit 0 Review.Eligible] in
    let cable : L.tool_cable bool bool T.effect_kind unit :=
      {| L.tc_id := true; L.tc_judge := true; L.tc_takes := [T.Runs_code];
         L.tc_closed := None |} in
    let read := fun _ : unit => L.Wired cable in
    let d : L.decision bool bool T.effect_kind unit unit unit unit unit unit :=
      L.decide Bool.eqb Bool.eqb T.effect_eqb read (fun _ => permission) (fun _ => None)
        T.Runs_code (fun _ => if allows then L.Said L.Run_it else L.Said_nothing tt)
        read (fun _ => None) in
    after_review Bool.eqb Bool.eqb (T.mk_managers (fun p => p) false) true g T.Runs_code
      unit ms 0 true d.

  Theorem both_answers_matter :
    forall by_whom permission allows,
      call by_whom permission allows = true <->
      by_whom = Review.A_person /\ (permission = Some tt \/ allows = true).
  Proof.
    intros by_whom permission allows.
    destruct by_whom, permission as [[]|], allows; cbv; intuition discriminate.
  Qed.
End Guest_call.

Theorem bug_a_model_answers_for_the_person :
  forall c : L.tool_cable unit unit T.effect_kind unit,
    let judged : L.decision unit unit T.effect_kind unit unit unit unit unit unit :=
      L.Cable_answers c L.Runs_judged in
    runs_on_either T.Asks_person false true judged = true
    /\ runs T.Asks_person false true judged = false.
Proof. split; reflexivity. Qed.
