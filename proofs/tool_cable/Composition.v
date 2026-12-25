(** What the host asks about one tool call that both an outside-text rule and a
    tool cable cover. The rules are asked before the tool starts
    ([Keeper_outside_text.check]) and the cable at the Gate, inside the tool
    ([Keeper_gate_cable.decide]). Both go by the kind of effect that the host
    gives the call. *)
From Stdlib Require Import List Bool.
From MascOutsideText Require OutsideTextLaws.
From MascToolCable Require ToolCableLaws.
Import ListNotations.
Module T := OutsideTextLaws.
Module L := ToolCableLaws.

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

Theorem bug_a_model_answers_for_the_person :
  forall c : L.tool_cable unit unit T.effect_kind unit,
    let judged : L.decision unit unit T.effect_kind unit unit unit unit unit unit :=
      L.Cable_answers c L.Runs_judged in
    runs_on_either T.Asks_person false true judged = true
    /\ runs T.Asks_person false true judged = false.
Proof. split; reflexivity. Qed.
