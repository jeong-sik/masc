(** What the host asks about one tool call that both an outside-text rule and a
    tool cable cover. The rules are asked before the tool starts
    ([Keeper_outside_text.check]) and the cable at the Gate, inside the tool
    ([Keeper_gate_cable.decide]). Both go by the kind of effect that the host
    gives the call. *)
From Stdlib Require Import List Bool PeanoNat Lia.
From MascJudgeEvidence Require JudgeEvidenceLaws.
From MascOutsideText Require OutsideTextLaws.
From MascScopedReview Require ScopedReviewLaws Composition.
From MascToolCable Require ToolCableLaws.
Import ListNotations.
Module T := OutsideTextLaws.
Module L := ToolCableLaws.
Module Rule := MascScopedReview.Composition.
Module Review := ScopedReviewLaws.

(** [Keeper_gate_causal_context.extended] saves the ordinary calls displaced
    by additional calls. When permission to see results is withdrawn,
    [Hitl_summary_request.shown_to_judge] reassembles just the ordinary
    inputs. An item here is a call before its result is attached. The
    host supplies its encoded size. The histories arrive newest first. *)
Module Evidence.
  Module E := JudgeEvidenceLaws.
  Section History.
    Context {item : Type}.
    Variable bytes : item -> nat.
    Variable ordinary : item -> bool.

    Definition spend (room : nat) (x : item) :=
      if Nat.leb (bytes x) room then Some (room - bytes x) else None.

    Definition shown room xs := rev (fst (E.newest_that_fit spend room xs)).
    Definition omitted room xs := length (snd (E.newest_that_fit spend room xs)).

    Lemma newest room x xs :
      shown room (x :: xs) =
        match spend room x with
        | Some remaining => shown remaining xs ++ [x]
        | None => []
        end.
    Proof.
      unfold shown. cbn [E.newest_that_fit].
      destruct (spend room x) as [remaining|]; [|reflexivity].
      destruct (E.newest_that_fit spend remaining xs). reflexivity.
    Qed.

    (** The ordinary calls that fit beside the additions form a suffix
        in display order. No comparison of call names or inputs is needed. *)
    Lemma shared_suffix : forall xs small large, small <= large ->
      exists displaced,
        shown large (filter ordinary xs) = displaced ++ filter ordinary (shown small xs).
    Proof.
      induction xs as [|x xs IH]; intros small large More.
      - exists []. reflexivity.
      - rewrite newest. destruct (spend small x) as [remaining|] eqn:Spent.
        + unfold spend in Spent.
          destruct (Nat.leb (bytes x) small) eqn:Fits; [|discriminate].
          injection Spent as Left. subst remaining. apply Nat.leb_le in Fits.
          rewrite filter_app. cbn [filter]. destruct (ordinary x).
          * assert (Also : Nat.leb (bytes x) large = true) by (apply Nat.leb_le; lia).
            assert (Paid : spend large x = Some (large - bytes x)).
            { unfold spend. now rewrite Also. }
            rewrite newest, Paid.
            destruct (IH (small - bytes x) (large - bytes x) ltac:(lia)) as [prefix Same].
            exists prefix. now rewrite Same, app_assoc.
          * rewrite app_nil_r. apply IH. lia.
        + exists (shown large (filter ordinary (x :: xs))).
          symmetry. apply app_nil_r.
    Qed.

    Definition restored room xs :=
      let basic := shown room (filter ordinary xs) in
      let shared := filter ordinary (shown room xs) in
      firstn (length basic - length shared) basic ++ shared.

    Theorem restored_window room xs :
      restored room xs = shown room (filter ordinary xs) /\
      length (restored room xs) + omitted room (filter ordinary xs) =
        length (filter ordinary xs).
    Proof.
      assert (Same : restored room xs = shown room (filter ordinary xs)).
      { destruct (shared_suffix xs room room (Nat.le_refl room)) as [older Suffix].
        unfold restored. rewrite Suffix, length_app.
        replace (length older + length (filter ordinary (shown room xs))
                   - length (filter ordinary (shown room xs))) with (length older) by lia.
        rewrite firstn_app, Nat.sub_diag, firstn_all.
        cbn [firstn]. now rewrite app_nil_r. }
      rewrite Same. split; [reflexivity|].
      unfold shown, omitted.
      now rewrite length_rev, <- length_app, E.what_is_not_shown_is_counted.
    Qed.
  End History.
End Evidence.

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

  (** A cable taking an unpermitted call needs a yes on the ordinary
      evidence after withdrawal. The full window's omissions and any
      displaced calls cannot take the place of that evidence. As above,
      the judge supplies an arbitrary outcome for the question it sees. *)
  Theorem runs_after_result_access_is_withdrawn
      {item : Type} (bytes : item -> nat) (ordinary : item -> bool) room xs
      (judge : list item -> nat -> L.tool_cable C J T.effect_kind B -> L.judgment R N F)
      answer approved gate first permitted waiting e second asked_since :
    let count := Evidence.omitted bytes room (filter ordinary xs) in
    runs answer approved gate
      (L.decide same_cable same_judge T.effect_eqb first permitted waiting e
         (judge (Evidence.restored bytes ordinary room xs) count) second asked_since) = true ->
    (answer = T.No_question \/ approved = true) /\
    (permitted tt = None -> forall c, first tt = L.Wired c -> In e (L.tc_takes c) ->
      judge (Evidence.shown bytes room (filter ordinary xs)) count c = L.Said L.Run_it /\
      L.same_path T.effect_eqb c e (second tt)).
  Proof.
    intro count. rewrite (proj1 (Evidence.restored_window bytes ordinary room xs)).
    apply neither_question_answers_the_other.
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

(** A validated tool input is checked in each effect that it selects.
    A cable into the tool run from another kind of jack is checked even
    when it cannot name a tool effect. *)
Module EffectPaths.
Section Paths.
Context {Keeper Judge : Type}.
Variable same_keeper : Keeper -> Keeper -> bool.
Variable same_judge : Judge -> Judge -> bool.
Hypothesis exact_keeper : forall a b, same_keeper a b = true <-> a = b.
Hypothesis exact_judge : forall a b, same_judge a b = true <-> a = b.

Definition row := (list T.effect_kind * L.cable Keeper Judge)%type.
Definition selected effect (entry : row) :=
  match L.cable_from (snd entry), L.cable_to (snd entry) with
  | L.From_tool_input _ _, _ => T.mem_effect (fst entry) effect
  | L.From_elsewhere, L.To_tool_run _ => true
  | L.From_elsewhere, L.To_elsewhere => false
  end.
Definition paths effect rows := map snd (filter (selected effect) rows).

Theorem one_declared_judge_per_effect judges rows effect :
  L.check same_keeper same_judge judges (paths effect rows) = [] ->
  NoDup (flat_map L.carried (paths effect rows)) /\
  forall effects c k name, In (effects, c) rows ->
    T.mem_effect effects effect = true ->
    L.cable_from c = L.From_tool_input k name ->
    L.cable_to c = L.To_tool_run k /\ exists j, name = Some j /\ In j judges.
Proof.
  intro Checked.
  apply (L.the_check_passes_exactly_the_sound_cables same_keeper same_judge
    exact_keeper exact_judge) in Checked.
  destruct Checked as [Own _ Declared Unique].
  split; [exact Unique|].
  intros effects c k name Here Takes From.
  assert (Member : In c (paths effect rows)).
  { unfold paths. apply in_map_iff. exists (effects, c). split; [reflexivity|].
    apply filter_In. split; [exact Here|].
    unfold selected. cbn [fst snd]. rewrite From. exact Takes. }
  split; [exact (Own c k name Member From) | exact (Declared c k name Member From)].
Qed.
End Paths.
End EffectPaths.

Theorem bug_a_model_answers_for_the_person :
  forall c : L.tool_cable unit unit T.effect_kind unit,
    let judged : L.decision unit unit T.effect_kind unit unit unit unit unit unit :=
      L.Cable_answers c L.Runs_judged in
    runs_on_either T.Asks_person false true judged = true
    /\ runs T.Asks_person false true judged = false.
Proof. split; reflexivity. Qed.
