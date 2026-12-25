(** Who may answer the question that a rule puts before a call.

    A Patchbay rule stops a call and asks. The question waits in the Gate beside
    every other approval, and the Gate has other ways to let a call through: its
    mode, a standing rule, the judge model. This suite decides which of them may
    answer such a question, and in what order an answer is checked and spent.

    Whether the judge model answers well is not decided here. What is decided is
    when its answer counts. *)

From Stdlib Require Import List Bool Arith Permutation.
Import ListNotations.

(** ---- What is decided ---- *)

(** [Person_only]: a person answers. [Judge_first]: the judge model may answer,
    and what it leaves goes to a person. *)
Inductive review := Person_only | Judge_first.

(** Which Gate mode an ordinary call is under. *)
Inductive lane := Workspace_lane | External_service_lane.

(** [Scoped]: the question of a rule. [Plain]: any other approval. *)
Inductive operation := Scoped (asked : review) | Plain (under : lane).

Inductive mode := Manual | Auto_judge | Always_allow.

(** Who made a decision that is stored. [A_standing_rule]: nobody looked at this
    call, an earlier "always allow" did. *)
Inductive decider := A_person | The_judge | A_standing_rule.

Inductive answer (person : Type) :=
  | Answered_by_person (who : person)
  | Answered_by_judge.
Arguments Answered_by_person {person}. Arguments Answered_by_judge {person}.

(** [goes_to_judge]: the rule's own decision sends the question to the judge. *)
Definition asked_as (goes_to_judge : bool) : review :=
  if goes_to_judge then Judge_first else Person_only.

(** [None]: the mode could not be read. An operator who allows every ordinary
    call still wrote a rule that asks, so the judge looks at it. *)
Definition mode_lets_judge_review (read : option mode) : bool :=
  match read with
  | Some Auto_judge | Some Always_allow => true
  | Some Manual | None => false
  end.

Definition judge_mode (read : option mode) : bool :=
  match read with
  | Some Auto_judge => true
  | Some Manual | Some Always_allow | None => false
  end.

(** Whether the judge model picks this row up. *)
Definition judge_takes (workspace external : option mode) (o : operation) : bool :=
  match o with
  | Scoped Person_only => false
  | Scoped Judge_first => mode_lets_judge_review workspace
  | Plain Workspace_lane => judge_mode workspace
  | Plain External_service_lane => judge_mode workspace && judge_mode external
  end.

(** Whether the modes and the standing rules may decide the call at all. *)
Definition modes_decide (o : operation) : bool :=
  match o with
  | Scoped _ => false
  | Plain _ => true
  end.

(** What a stored decision says about the question. [named]: who is recorded as
    having decided. [kept_as_rule]: the decision was meant for later calls too. *)
Definition answer_of {person : Type} (asked : review) (by_whom : decider)
    (named : option person) (kept_as_rule : bool) : option (answer person) :=
  if kept_as_rule then None
  else
    match named, by_whom, asked with
    | Some who, A_person, (Person_only | Judge_first) => Some (Answered_by_person who)
    | Some _, The_judge, Judge_first => Some Answered_by_judge
    | Some _, The_judge, Person_only => None
    | Some _, A_standing_rule, (Person_only | Judge_first) => None
    | None, (A_person | The_judge | A_standing_rule), (Person_only | Judge_first) => None
    end.

(** Whether an answer still answers the question as it would be put now. *)
Definition still_answers {person : Type} (now : review) (given : answer person) : bool :=
  match given, now with
  | Answered_by_person _, (Person_only | Judge_first) => true
  | Answered_by_judge, Judge_first => true
  | Answered_by_judge, Person_only => false
  end.

Definition same_answer {person : Type} (same : person -> person -> bool)
    (a b : answer person) : bool :=
  match a, b with
  | Answered_by_person x, Answered_by_person y => same x y
  | Answered_by_judge, Answered_by_judge => true
  | Answered_by_person _, Answered_by_judge => false
  | Answered_by_judge, Answered_by_person _ => false
  end.

(** Whether a stored approval may be spent. [checked]: the answer that the
    caller checked, [None] for a caller that checked none. [stored]: what the
    row says now. [same_row]: it is still the row that was checked. *)
Definition may_spend {person : Type} (same : person -> person -> bool)
    (o : operation) (checked stored : option (answer person)) (same_row : bool) : bool :=
  match checked with
  | None => modes_decide o
  | Some seen =>
    match stored with
    | Some current => same_row && same_answer same seen current
    | None => false
    end
  end.

(** What the host finds when it compares an approval with the call. *)
Inductive standing := Eligible | Ineligible | Unverified.

Inductive refusal := Not_applicable | Changed | Not_verified.

Definition objection (s : standing) : option refusal :=
  match s with
  | Eligible => None
  | Ineligible => Some Changed
  | Unverified => Some Not_verified
  end.

(** [Spent_now]: this attempt spent the approval, and no other can. *)
Inductive spending (receipt problem : Type) :=
  | Spent_now (r : receipt)
  | Spent_before
  | Not_this_one
  | Could_not_spend (p : problem).
Arguments Spent_now {receipt problem}. Arguments Spent_before {receipt problem}.
Arguments Not_this_one {receipt problem}. Arguments Could_not_spend {receipt problem}.

Inductive verdict (receipt problem : Type) :=
  | Runs (r : receipt)
  | Refused (why : refusal)
  | Unavailable (p : problem).
Arguments Runs {receipt problem}. Arguments Refused {receipt problem}.
Arguments Unavailable {receipt problem}.

(** One attempt to run a call on its approval. Each argument is something the
    host does, and it does them in this order. The approval is compared twice:
    writing that it is spent takes time, and a new text can enter the session
    or the mode can change meanwhile. *)
Definition attempt {receipt problem : Type} (look : unit -> standing)
    (spend : unit -> spending receipt problem) (look_again : unit -> standing) :
    verdict receipt problem :=
  match objection (look tt) with
  | Some why => Refused why
  | None =>
    match spend tt with
    | Could_not_spend p => Unavailable p
    | Spent_before | Not_this_one => Refused Not_applicable
    | Spent_now r =>
      match objection (look_again tt) with
      | Some why => Refused why
      | None => Runs r
      end
    end
  end.

(** What a decided approval lets happen, and who does it. The host makes a
    [Host_call] when the turn starts. A [Host_post] is the last word of its
    turn. The Keeper makes a [Reviewed_call] itself, in the turn that is told of
    the approval. [Unnamed_call]: any other call that the Keeper makes. *)
Inductive errand := Host_call | Host_post | Reviewed_call | Unnamed_call.

(** Whether one turn may take both approvals. *)
Definition may_share (first next : errand) : bool :=
  match first, next with
  | Host_call, Host_call | Reviewed_call, Reviewed_call => true
  | Host_call, (Host_post | Reviewed_call | Unnamed_call)
  | Reviewed_call, (Host_call | Host_post | Unnamed_call)
  | (Host_post | Unnamed_call), _ => false
  end.

(** A turn can hold several approvals, and a call is tried on each until one
    of them answers. [passes_by]: this approval does not answer the call. When
    all pass by, the call goes the way of one without an approval. *)
Fixpoint first_answer {result : Type} (passes_by : result -> bool)
    (tries : list (unit -> result)) (without : unit -> result) : result :=
  match tries with
  | [] => without tt
  | this :: rest =>
    let answer := this tt in
    if passes_by answer then first_answer passes_by rest without else answer
  end.

(** ---- Who answers ---- *)

Theorem the_modes_never_answer_a_rule : forall asked, modes_decide (Scoped asked) = false.
Proof. reflexivity. Qed.

Theorem a_standing_rule_never_answers_a_rule :
  forall (person : Type) asked (named : option person) kept,
    answer_of asked A_standing_rule named kept = None.
Proof. intros person [] [who|] []; reflexivity. Qed.

Theorem a_decision_for_later_calls_answers_nothing :
  forall (person : Type) asked by_whom (named : option person),
    answer_of asked by_whom named true = None.
Proof. reflexivity. Qed.

(** The judge neither picks up a person's question nor answers it. *)
Theorem the_judge_leaves_a_persons_question :
  forall (person : Type) workspace external (named : option person) kept,
    judge_takes workspace external (Scoped Person_only) = false /\
    answer_of Person_only The_judge named kept = None /\
    still_answers Person_only (@Answered_by_judge person) = false.
Proof. intros person workspace external [who|] []; repeat split; reflexivity. Qed.

(** The judge answers only what it was asked. *)
Theorem a_judges_answer_was_asked_of_the_judge :
  forall (person : Type) asked by_whom (named : option person) kept,
    answer_of asked by_whom named kept = Some Answered_by_judge ->
    asked = Judge_first /\ by_whom = The_judge.
Proof.
  intros person [] [] [who|] [] H; try discriminate H. split; reflexivity.
Qed.

(** An answer by a person names that person. *)
Theorem a_persons_answer_names_the_person :
  forall (person : Type) asked by_whom (named : option person) kept who,
    answer_of asked by_whom named kept = Some (Answered_by_person who) ->
    by_whom = A_person /\ named = Some who.
Proof.
  intros person [] [] [x|] [] who H; try discriminate H;
    injection H as ->; split; reflexivity.
Qed.

(** With the mode on Manual, or one that cannot be read, no row goes to it. *)
Theorem manual_keeps_the_judge_out :
  forall workspace external o,
    workspace = Some Manual \/ workspace = None ->
    judge_takes workspace external o = false.
Proof. intros workspace external [[]|[]] [-> | ->]; reflexivity. Qed.

(** Whoever is a question's reader can also close it: what the judge picks up
    it may answer, and a person may answer every question. *)
Theorem what_the_judge_takes_it_may_answer :
  forall (person : Type) workspace external asked (name : person),
    judge_takes workspace external (Scoped asked) = true ->
    answer_of asked The_judge (Some name) false = Some Answered_by_judge.
Proof. intros person workspace external [] name H; [discriminate H | reflexivity]. Qed.

Theorem a_person_may_answer_every_question :
  forall (person : Type) asked (name : person),
    answer_of asked A_person (Some name) false = Some (Answered_by_person name) /\
    still_answers asked (Answered_by_person name) = true.
Proof. intros person [] name; split; reflexivity. Qed.

(** The two tables agree: an answer counts when it is given exactly for the
    questions for which it still counts when it is spent. *)
Theorem an_answer_is_good_for_the_question_it_was_given_to :
  forall (person : Type) asked by_whom (named : option person) kept given,
    answer_of asked by_whom named kept = Some given -> still_answers asked given = true.
Proof.
  intros person [] [] [x|] [] given H; try discriminate H;
    injection H as <-; reflexivity.
Qed.

(** ---- Spending an approval ---- *)

Lemma same_answer_eq :
  forall (person : Type) (same : person -> person -> bool),
    (forall a b, same a b = true <-> a = b) ->
    forall a b, same_answer same a b = true <-> a = b.
Proof.
  intros person same Exact [x|] [y|]; simpl; split; intro H; try discriminate H;
    try reflexivity.
  - apply Exact in H. subst. reflexivity.
  - injection H as ->. apply Exact. reflexivity.
Qed.

(** A caller that checked nobody's answer cannot spend a rule's approval. *)
Theorem an_unchecked_approval_is_not_spent :
  forall (person : Type) (same : person -> person -> bool) asked stored same_row,
    may_spend same (Scoped asked) None stored same_row = false.
Proof. reflexivity. Qed.

(** What is spent is what was checked: the same row, with the same answer. *)
Theorem only_the_checked_answer_is_spent :
  forall (person : Type) (same : person -> person -> bool),
    (forall a b, same a b = true <-> a = b) ->
    forall asked checked stored same_row,
      may_spend same (Scoped asked) checked stored same_row = true <->
      same_row = true /\ exists given, checked = Some given /\ stored = Some given.
Proof.
  intros person same Exact asked [seen|] stored same_row; simpl.
  - destruct stored as [current|].
    + rewrite andb_true_iff, (same_answer_eq _ _ Exact). split.
      * intros [Row ->]. split; [exact Row | exists current; split; reflexivity].
      * intros [Row [given [[= ->] [= ->]]]]. split; [exact Row | reflexivity].
    + split; [discriminate | intros [_ [given [_ [=]]]]].
  - split; [discriminate | intros [_ [given [[=] _]]]].
Qed.

(** The attempt runs the call exactly when both looks found the approval good
    and this attempt was the one that spent it. *)
Theorem a_call_runs_exactly_on_two_good_looks :
  forall (receipt problem : Type) look (spend : unit -> spending receipt problem) again r,
    attempt look spend again = Runs r <->
    look tt = Eligible /\ spend tt = Spent_now r /\ again tt = Eligible.
Proof.
  intros receipt problem look spend again r. unfold attempt. split.
  - destruct (look tt); try discriminate; simpl.
    destruct (spend tt) as [x| | |p]; try discriminate.
    destruct (again tt); try discriminate; simpl.
    intros [= ->]. repeat split; reflexivity.
  - intros [-> [-> ->]]. reflexivity.
Qed.

(** An approval that does not hold at the first look is not spent: whatever
    spending would have said, the attempt ends the same. *)
Theorem a_bad_first_look_spends_nothing :
  forall (receipt problem : Type) look (spend other : unit -> spending receipt problem) again,
    look tt <> Eligible -> attempt look spend again = attempt look other again.
Proof.
  intros receipt problem look spend other again H. unfold attempt.
  destruct (look tt); [contradiction (H eq_refl) | reflexivity | reflexivity].
Qed.

(** ---- One question over time ---- *)

(** One question, and everybody who tries to run a call on its approval. The
    Keeper can be woken twice for one approval, and the two turns interleave. *)
Section One_question.
  Variable person : Type.
  Variable asked : review.

  (** [Looked]: the first look was good. [Holds]: this caller spent the
      approval. [Ran]: the second look was good as well. *)
  Inductive place := Outside | Looked | Holds | Ran | Turned_away.

  Record world := World
    { answered : option (answer person)
    ; unspent : bool
    ; at_place : nat -> place
    }.

  (** [Decides]: a decision arrives. [Looks], [Looks_again]: a caller compares
      the approval with its call. [Spends]: the store writes for one caller at a
      time. *)
  Inductive move :=
    | Decides (by_whom : decider) (named : option person) (kept_as_rule : bool)
    | Looks (caller : nat) (s : standing)
    | Spends (caller : nat)
    | Looks_again (caller : nat) (s : standing).

  Definition put (f : nat -> place) (caller : nat) (p : place) : nat -> place :=
    fun c => if Nat.eqb c caller then p else f c.

  Definition goes_to (w : world) (caller : nat) (p : place) : world :=
    World (answered w) (unspent w) (put (at_place w) caller p).

  Definition step (w : world) (m : move) : world :=
    match m with
    | Decides by_whom named kept =>
      match answered w, answer_of asked by_whom named kept with
      | None, Some given => World (Some given) true (at_place w)
      | None, None | Some _, _ => w
      end
    | Looks caller s =>
      match at_place w caller, answered w, objection s with
      | Outside, Some _, None => goes_to w caller Looked
      | Outside, Some _, Some _ => goes_to w caller Turned_away
      | _, _, _ => w
      end
    | Spends caller =>
      match at_place w caller with
      | Looked =>
        if unspent w
        then World (answered w) false (put (at_place w) caller Holds)
        else goes_to w caller Turned_away
      | _ => w
      end
    | Looks_again caller s =>
      match at_place w caller, objection s with
      | Holds, None => goes_to w caller Ran
      | Holds, Some _ => goes_to w caller Turned_away
      | _, _ => w
      end
    end.

  Definition start : world := World None false (fun _ => Outside).
  Definition run (ms : list move) : world := fold_left step ms start.

  Lemma run_snoc ms m : run (ms ++ [m]) = step (run ms) m.
  Proof. unfold run. rewrite fold_left_app. reflexivity. Qed.

  Lemma put_here f c p : put f c p c = p.
  Proof. unfold put. rewrite Nat.eqb_refl. reflexivity. Qed.

  Lemma put_there f c p x : x <> c -> put f c p x = f x.
  Proof. intro H. unfold put. rewrite (proj2 (Nat.eqb_neq x c) H). reflexivity. Qed.

  Definition spender (p : place) : bool :=
    match p with
    | Holds | Ran => true
    | Outside | Looked | Turned_away => false
    end.

  (** Nobody holds an approval that is unspent, and at most one caller holds
      one that is spent. *)
  Definition one_spender (w : world) : Prop :=
    (answered w = None -> unspent w = false /\ forall c, at_place w c = Outside) /\
    (unspent w = true -> forall c, spender (at_place w c) = false) /\
    (forall a b, spender (at_place w a) = true -> spender (at_place w b) = true -> a = b).

  Lemma move_one w caller p :
    answered w <> None ->
    one_spender w ->
    (spender p = true -> spender (at_place w caller) = true) ->
    one_spender (goes_to w caller p).
  Proof.
    intros Known [Fresh [Free One]] Kept. split; [|split]; simpl.
    - intro H. contradiction (Known H).
    - intros U c. destruct (Nat.eq_dec c caller) as [->|Other].
      + rewrite put_here. destruct (spender p) eqn:P; [|reflexivity].
        rewrite (Free U caller) in Kept. discriminate (Kept eq_refl).
      + rewrite put_there by exact Other. exact (Free U c).
    - intros a b. destruct (Nat.eq_dec a caller) as [->|A];
        destruct (Nat.eq_dec b caller) as [->|B];
        repeat rewrite put_here; repeat rewrite put_there by assumption; intros Ha Hb.
      + reflexivity.
      + exact (One caller b (Kept Ha) Hb).
      + exact (One a caller Ha (Kept Hb)).
      + exact (One a b Ha Hb).
  Qed.

  Lemma someone_in w caller :
    one_spender w -> at_place w caller <> Outside -> answered w <> None.
  Proof. intros [Fresh _] In_ None_. exact (In_ (proj2 (Fresh None_) caller)). Qed.

  Lemma one_spender_step w m : one_spender w -> one_spender (step w m).
  Proof.
    intro I. destruct m as [by_whom named kept|caller s|caller|caller s]; simpl.
    - destruct (answered w) as [a|] eqn:Known; [exact I|].
      destruct (answer_of asked by_whom named kept) as [given|]; [|exact I].
      destruct (proj1 I Known) as [_ Nobody]. split; [|split]; simpl.
      + discriminate.
      + intros _ c. rewrite Nobody. reflexivity.
      + intros a b Ha. rewrite Nobody in Ha. discriminate Ha.
    - destruct (at_place w caller) eqn:At; try exact I.
      destruct (answered w) as [a|] eqn:Known; [|exact I].
      assert (answered w <> None) as Some_ by (rewrite Known; discriminate).
      destruct (objection s); apply move_one; try assumption; discriminate.
    - destruct (at_place w caller) eqn:At; try exact I.
      assert (answered w <> None) as Some_
        by (apply (someone_in w caller I); rewrite At; discriminate).
      destruct (unspent w) eqn:U.
      + destruct I as [Fresh [Free One]]. split; [|split]; simpl.
        * intro H. contradiction (Some_ H).
        * discriminate.
        * intros a b. destruct (Nat.eq_dec a caller) as [->|A];
            destruct (Nat.eq_dec b caller) as [->|B];
            repeat rewrite put_here; repeat rewrite put_there by assumption;
            intros Ha Hb; try reflexivity.
          -- rewrite (Free U b) in Hb. discriminate Hb.
          -- rewrite (Free U a) in Ha. discriminate Ha.
          -- exact (One a b Ha Hb).
      + apply move_one; try assumption. discriminate.
    - destruct (at_place w caller) eqn:At; try exact I.
      assert (answered w <> None) as Some_
        by (apply (someone_in w caller I); rewrite At; discriminate).
      destruct (objection s); apply move_one; try assumption;
        intros _; rewrite At; reflexivity.
  Qed.

  Lemma one_spender_always ms : one_spender (run ms).
  Proof.
    induction ms as [|m ms IH] using rev_ind.
    - split; [|split]; simpl.
      + intros _. split; reflexivity.
      + discriminate.
      + intros a b Ha. discriminate Ha.
    - rewrite run_snoc. exact (one_spender_step _ _ IH).
  Qed.

  (** However the turns interleave, one approval runs one call. *)
  Theorem one_approval_runs_one_call :
    forall ms a b,
      at_place (run ms) a = Ran -> at_place (run ms) b = Ran -> a = b.
  Proof.
    intros ms a b Ha Hb.
    apply (proj2 (proj2 (one_spender_always ms))); [rewrite Ha | rewrite Hb]; reflexivity.
  Qed.

  (** What had to happen before a caller got where it is. *)
  Definition earned (ms : list move) (c : nat) (p : place) : Prop :=
    match p with
    | Outside | Turned_away => True
    | Looked => In (Looks c Eligible) ms
    | Holds => In (Looks c Eligible) ms /\ In (Spends c) ms
    | Ran => In (Looks c Eligible) ms /\ In (Spends c) ms /\ In (Looks_again c Eligible) ms
    end.

  Lemma earned_later ms m c p : earned ms c p -> earned (ms ++ [m]) c p.
  Proof.
    destruct p; simpl; intros H; try exact I;
      repeat match goal with H : _ /\ _ |- _ => destruct H end;
      repeat split; apply in_or_app; left; assumption.
  Qed.

  Lemma earned_always ms : forall c, earned ms c (at_place (run ms) c).
  Proof.
    induction ms as [|m ms IH] using rev_ind; [intro c; exact I|].
    intro c. rewrite run_snoc.
    assert (forall x, In m (ms ++ [m]) /\ earned (ms ++ [m]) x (at_place (run ms) x)) as Now.
    { intro x. split; [apply in_or_app; right; left; reflexivity|].
      apply earned_later. apply IH. }
    destruct (Now c) as [Here Then].
    destruct m as [by_whom named kept|caller s|caller|caller s]; simpl.
    - destruct (answered (run ms)); [exact Then|].
      destruct (answer_of asked by_whom named kept); exact Then.
    - destruct (at_place (run ms) caller) eqn:At; try exact Then.
      destruct (answered (run ms)); [|exact Then].
      destruct (Nat.eq_dec c caller) as [->|Other].
      + destruct s; simpl; rewrite put_here; simpl; try exact I. exact Here.
      + destruct s; simpl; rewrite put_there by exact Other; exact Then.
    - destruct (at_place (run ms) caller) eqn:At; try exact Then.
      destruct (Nat.eq_dec c caller) as [->|Other].
      + rewrite At in Then. destruct (unspent (run ms)); simpl; rewrite put_here;
          simpl; [split; [exact Then | exact Here] | exact I].
      + destruct (unspent (run ms)); simpl; rewrite put_there by exact Other; exact Then.
    - destruct (at_place (run ms) caller) eqn:At; try exact Then.
      destruct (Nat.eq_dec c caller) as [->|Other].
      + rewrite At in Then. destruct Then as [L S_].
        destruct s; simpl; rewrite put_here; simpl; try exact I.
        repeat split; assumption.
      + destruct s; simpl; rewrite put_there by exact Other; exact Then.
  Qed.

  Lemma the_answer_was_decided ms :
    forall given, answered (run ms) = Some given ->
      exists by_whom named kept,
        In (Decides by_whom named kept) ms /\
        answer_of asked by_whom named kept = Some given.
  Proof.
    induction ms as [|m ms IH] using rev_ind; [discriminate|].
    intros given. rewrite run_snoc.
    assert (answered (run ms) = Some given ->
            exists by_whom named kept,
              In (Decides by_whom named kept) (ms ++ [m]) /\
              answer_of asked by_whom named kept = Some given) as Before.
    { intro H. destruct (IH given H) as [d [n [k [In_ Is]]]].
      exists d, n, k. split; [apply in_or_app; left; exact In_ | exact Is]. }
    destruct m as [by_whom named kept|caller s|caller|caller s]; simpl.
    - destruct (answered (run ms)) as [a|] eqn:Known; [rewrite Known; exact Before|].
      destruct (answer_of asked by_whom named kept) as [g|] eqn:Is;
        [|rewrite Known; exact Before].
      simpl. intros [= <-]. exists by_whom, named, kept.
      split; [apply in_or_app; right; left; reflexivity | exact Is].
    - destruct (at_place (run ms) caller); try exact Before.
      destruct (answered (run ms)) eqn:Known; [|rewrite Known; exact Before].
      destruct (objection s); simpl; rewrite Known; exact Before.
    - destruct (at_place (run ms) caller); try exact Before.
      destruct (unspent (run ms)); exact Before.
    - destruct (at_place (run ms) caller); try exact Before.
      destruct (objection s); exact Before.
  Qed.

  (** A call that a rule stopped runs only after somebody who may answer the
      question did, and after the approval was found good before it was spent
      and once more after. *)
  Theorem a_stopped_call_runs_only_on_an_answer :
    forall ms caller,
      at_place (run ms) caller = Ran ->
      (exists by_whom named kept given,
         In (Decides by_whom named kept) ms /\
         answer_of asked by_whom named kept = Some given) /\
      In (Looks caller Eligible) ms /\
      In (Spends caller) ms /\
      In (Looks_again caller Eligible) ms.
  Proof.
    intros ms caller H. split.
    - assert (answered (run ms) <> None) as Known.
      { apply (someone_in (run ms) caller (one_spender_always ms)). rewrite H. discriminate. }
      destruct (answered (run ms)) as [given|] eqn:Is; [|contradiction (Known eq_refl)].
      destruct (the_answer_was_decided ms given Is) as [d [n [k [In_ Ok_]]]].
      exists d, n, k, given. split; assumption.
    - pose proof (earned_always ms caller) as E. rewrite H in E. exact E.
  Qed.
End One_question.

(** A question left to a person runs only after a person who is named answered,
    whatever the modes are and whatever the judge said. *)
Theorem a_persons_question_runs_only_on_a_persons_answer :
  forall (person : Type) ms caller,
    at_place person (run person Person_only ms) caller = Ran ->
    exists who, In (Decides person A_person (Some who) false) ms.
Proof.
  intros person ms caller H.
  destruct (a_stopped_call_runs_only_on_an_answer person Person_only ms caller H)
    as [[by_whom [named [kept [given [In_ Is]]]]] _].
  destruct kept; [discriminate Is|].
  destruct named as [who|]; [|destruct by_whom; discriminate Is].
  destruct by_whom; try discriminate Is.
  exists who. exact In_.
Qed.

(** ---- Several approvals in one turn ---- *)

(** Approvals that share a turn are all of one kind, and only the two kinds
    that can be taken together share at all. *)
Theorem a_shared_turn_has_one_kind : forall first next,
  may_share first next = true ->
  first = next /\ (first = Host_call \/ first = Reviewed_call).
Proof. intros [] []; simpl; intro H; try discriminate; auto. Qed.

(** The answer comes from the first approval that does not pass by. *)
Theorem the_first_answer_counts :
  forall (result : Type) (passes_by : result -> bool) tries without answer,
  first_answer passes_by tries without = answer ->
  (exists before this after, tries = before ++ this :: after /\
     this tt = answer /\ passes_by answer = false /\
     Forall (fun one => passes_by (one tt) = true) before) \/
  (Forall (fun one => passes_by (one tt) = true) tries /\ without tt = answer).
Proof.
  intros result passes_by tries without answer.
  induction tries as [|this rest IH]; simpl; intro H.
  - right. auto.
  - destruct (passes_by (this tt)) eqn:P.
    + destruct (IH H) as [(before & one & after & -> & Is & Stops & Passed)|[Passed Is]].
      * left. exists (this :: before), one, after. repeat split; auto.
      * right. split; auto.
    + left. exists [], this, rest. subst answer. repeat split; auto.
Qed.

Section Several_calls.
  Variables approval call : Type.
  Variable same_approval : approval -> approval -> bool.
  Variable same_call : call -> call -> bool.
  Hypothesis same_approval_is : forall a b, same_approval a b = true <-> a = b.
  Hypothesis same_call_is : forall a b, same_call a b = true <-> a = b.
  (** The call that an approval was given for. *)
  Variable given_for : approval -> call.

  Definition used_up (used : list approval) (a : approval) : bool :=
    existsb (same_approval a) used.

  (** One approval of the turn is tried on a call: [attempt], where a look
      compares the call with the one that was approved. *)
  Definition on_approval (used : list approval) (c : call) (a : approval) :
      unit -> verdict approval Empty_set :=
    fun _ =>
      let look := fun _ : unit =>
        if same_call (given_for a) c then Eligible else Ineligible in
      attempt look (fun _ => if used_up used a then Spent_before else Spent_now a) look.

  Definition not_for_this_call (v : verdict approval Empty_set) : bool :=
    match v with
    | Refused (Not_applicable | Changed) => true
    | Refused Not_verified | Runs _ | Unavailable _ => false
    end.

  (** The turn holds [held] and makes the call [c]. *)
  Definition makes (held used : list approval) (c : call) : verdict approval Empty_set :=
    first_answer not_for_this_call (map (on_approval used c) held)
      (fun _ => Refused Not_applicable).

  (** The calls of a turn, in the order in which the model makes them. The
      result lists the approval that each one ran on. *)
  Fixpoint makes_all (held used : list approval) (calls : list call) :
      list (option approval) :=
    match calls with
    | [] => []
    | c :: rest =>
      match makes held used c with
      | Runs a => Some a :: makes_all held (a :: used) rest
      | Refused _ | Unavailable _ => None :: makes_all held used rest
      end
    end.

  Definition good (used : list approval) (c : call) (a : approval) : bool :=
    same_call (given_for a) c && negb (used_up used a).

  Lemma on_approval_is used c a :
    on_approval used c a tt =
    if good used c a then Runs a
    else if same_call (given_for a) c then Refused Not_applicable else Refused Changed.
  Proof.
    unfold on_approval, attempt, good.
    destruct (same_call (given_for a) c); simpl; [|reflexivity].
    destruct (used_up used a); reflexivity.
  Qed.

  Lemma makes_finds held used c :
    makes held used c =
    match find (good used c) held with
    | Some a => Runs a
    | None => Refused Not_applicable
    end.
  Proof.
    unfold makes. induction held as [|a held IH]; [reflexivity|].
    cbn [map first_answer find]. rewrite on_approval_is.
    destruct (good used c a); [reflexivity|].
    destruct (same_call (given_for a) c); exact IH.
  Qed.

  Lemma used_up_is used a : used_up used a = true <-> In a used.
  Proof.
    unfold used_up. rewrite existsb_exists. split.
    - intros (b & Used & Same). apply same_approval_is in Same. now subst.
    - intro Used. exists a. split; [exact Used|]. now apply same_approval_is.
  Qed.

  (** A call runs only on an approval that this turn holds, that was given for
      this very call, and that no call used before. *)
  Theorem a_call_runs_on_its_own_approval : forall held used c a,
    makes held used c = Runs a ->
    In a held /\ given_for a = c /\ ~ In a used.
  Proof.
    intros held used c a. rewrite makes_finds.
    destruct (find (good used c) held) as [b|] eqn:Found; [|discriminate].
    injection 1 as ->. apply find_some in Found. destruct Found as [Held Good].
    unfold good in Good. apply andb_true_iff in Good. destruct Good as [Its New].
    split; [exact Held|]. split; [now apply same_call_is|].
    intro Used. apply used_up_is in Used. rewrite Used in New. discriminate.
  Qed.

  (** Once the approvals of a call are used up, the same call is asked about
      again, whatever else the turn holds. *)
  Theorem the_same_call_again_is_asked_anew : forall held used c,
    (forall a, In a held -> given_for a = c -> In a used) ->
    makes held used c = Refused Not_applicable.
  Proof.
    intros held used c Gone. rewrite makes_finds.
    destruct (find (good used c) held) as [a|] eqn:Found; [|reflexivity].
    apply find_some in Found. destruct Found as [Held Good].
    unfold good in Good. apply andb_true_iff in Good. destruct Good as [Its New].
    apply same_call_is in Its. apply Gone, used_up_is in Its; [|exact Held].
    rewrite Its in New. discriminate.
  Qed.

  Definition ran (results : list (option approval)) : list approval :=
    flat_map (fun one => match one with Some a => [a] | None => [] end) results.

  (** However many calls the turn makes, each of its approvals runs at most
      one of them. *)
  Theorem each_approval_runs_at_most_one_call : forall held calls used,
    NoDup (ran (makes_all held used calls)) /\
    (forall a, In a (ran (makes_all held used calls)) -> In a held /\ ~ In a used).
  Proof.
    intros held calls. induction calls as [|c rest IH]; intro used; cbn [makes_all].
    - split; [constructor|intros a []].
    - destruct (makes held used c) as [a|why|p] eqn:Made; cbn [ran flat_map app].
      + destruct (IH (a :: used)) as [Once Mine].
        destruct (a_call_runs_on_its_own_approval _ _ _ _ Made) as (Held & _ & New).
        split.
        * constructor; [|exact Once]. intro Again.
          destruct (Mine _ Again) as [_ Unused]. apply Unused. now left.
        * intros b [<-|Later]; [auto|]. destruct (Mine _ Later) as [H Unused].
          split; [exact H|]. intro Used. apply Unused. now right.
      + exact (IH used).
      + destruct p.
  Qed.

  Definition waiting (held used : list approval) (c : call) : nat :=
    length (filter (good used c) held).

  Definition times (c : call) (calls : list call) : nat :=
    length (filter (fun one => same_call one c) calls).

  Lemma good_after used c a b :
    good (a :: used) c b = good used c b && negb (same_approval b a).
  Proof.
    unfold good, used_up. cbn [existsb]. rewrite negb_orb.
    destruct (same_call _ _), (same_approval b a), (existsb _ _); reflexivity.
  Qed.

  Lemma waiting_after held used c a :
    NoDup held -> waiting held used c <= S (waiting held (a :: used) c) /\
    (given_for a <> c -> waiting held (a :: used) c = waiting held used c).
  Proof.
    intro Once. unfold waiting. induction Once as [|b held New Once [Fewer Same]]; [simpl; auto|].
    cbn [filter]. rewrite good_after.
    destruct (same_approval b a) eqn:Is.
    - apply same_approval_is in Is. subst b. rewrite andb_false_r.
      assert (length (filter (good (a :: used) c) held) = length (filter (good used c) held)) as Rest.
      { f_equal. apply filter_ext_in. intros b Held. rewrite good_after.
        destruct (same_approval b a) eqn:Is; [|now rewrite andb_true_r].
        apply same_approval_is in Is. subst. contradiction. }
      split.
      + destruct (good used c a); cbn [length]; rewrite Rest; auto.
      + intro Other. rewrite Rest. unfold good at 2.
        destruct (same_call (given_for a) c) eqn:Its; [|reflexivity].
        apply same_call_is in Its. contradiction.
    - rewrite andb_true_r. destruct (good used c b); cbn [length].
      + split; [now apply le_n_S|intro Other; f_equal; auto].
      + split; assumption.
  Qed.

  Lemma something_waits_runs held used c :
    0 < waiting held used c -> exists a, makes held used c = Runs a.
  Proof.
    unfold waiting. intro Some_wait. rewrite makes_finds.
    destruct (find (good used c) held) as [a|] eqn:Found; [now exists a|].
    exfalso. assert (filter (good used c) held = []) as None_wait.
    { destruct (filter (good used c) held) as [|a others] eqn:Those; [reflexivity|].
      assert (In a (filter (good used c) held)) as One by (rewrite Those; now left).
      apply filter_In in One. destruct One as [Held Good].
      rewrite (find_none _ _ Found _ Held) in Good. discriminate. }
    rewrite None_wait in Some_wait. inversion Some_wait.
  Qed.

  Lemma enough_wait_all_run held : NoDup held -> forall calls used,
    (forall c, times c calls <= waiting held used c) ->
    Forall (fun one => one <> None) (makes_all held used calls).
  Proof.
    intros Once calls. induction calls as [|c rest IH]; intros used Enough; [constructor|].
    cbn [makes_all].
    assert (same_call c c = true) as Self by now apply same_call_is.
    assert (0 < waiting held used c) as Waits.
    { specialize (Enough c). unfold times in Enough. cbn [filter] in Enough.
      rewrite Self in Enough. cbn [length] in Enough.
      eapply Nat.lt_le_trans; [apply Nat.lt_0_succ|exact Enough]. }
    destruct (something_waits_runs _ _ _ Waits) as [a Made]. rewrite Made.
    constructor; [discriminate|]. apply IH. intro d.
    destruct (a_call_runs_on_its_own_approval _ _ _ _ Made) as (_ & Its & _).
    destruct (waiting_after held used d a Once) as [Fewer Same].
    specialize (Enough d). unfold times in *. cbn [filter] in Enough.
    destruct (same_call c d) eqn:Is.
    - cbn [length] in Enough. apply le_S_n. eapply Nat.le_trans; [exact Enough|exact Fewer].
    - rewrite Same; [exact Enough|]. intro Same_call. subst d.
      rewrite Its, Self in Is. discriminate.
  Qed.

  (** A turn that holds several approvals can make every call that they were
      given for, in any order. *)
  Theorem every_approved_call_runs : forall held calls,
    NoDup held -> Permutation calls (map given_for held) ->
    Forall (fun one => one <> None) (makes_all held [] calls).
  Proof.
    intros held calls Once Same. apply enough_wait_all_run; [exact Once|].
    intro c. unfold times, waiting.
    assert (length (filter (fun one => same_call one c) calls) =
            length (filter (fun one => same_call one c) (map given_for held))) as ->.
    { apply Permutation_length. induction Same; cbn [filter].
      - constructor.
      - destruct (same_call x c); [now constructor|assumption].
      - destruct (same_call y c), (same_call x c); try reflexivity. constructor.
      - now transitivity (filter (fun one => same_call one c) l'). }
    clear Same Once. induction held as [|a held IH]; [constructor|].
    cbn [map filter]. unfold good at 1. cbn [used_up existsb negb]. rewrite andb_true_r.
    destruct (same_call (given_for a) c); cbn [length]; [now apply le_n_S|exact IH].
  Qed.
End Several_calls.

(** ---- Mistakes that the laws refute ---- *)

(** An operator allows every ordinary call and wrote one rule that asks. If the
    mode answered the rule too, the rule would do nothing. *)
Definition modes_decide_everything (_ : operation) : bool := true.

Theorem bug_always_allow_answers_the_rule :
  exists asked, modes_decide_everything (Scoped asked) <> modes_decide (Scoped asked).
Proof. exists Judge_first. discriminate. Qed.

(** The judge's answer is taken without asking whom the question was for. *)
Definition answer_from_anyone {person : Type} (_ : review) (by_whom : decider)
    (named : option person) : option (answer person) :=
  match named, by_whom with
  | Some who, A_person => Some (Answered_by_person who)
  | Some _, The_judge => Some Answered_by_judge
  | _, _ => None
  end.

Theorem bug_the_judge_answers_a_persons_question :
  answer_from_anyone Person_only The_judge (Some 0) = Some Answered_by_judge /\
  still_answers Person_only (@Answered_by_judge nat) = false.
Proof. split; reflexivity. Qed.

(** The approval is compared only before it is spent. A text that arrives while
    the store writes is not seen. *)
Definition attempt_with_one_look {receipt problem : Type} (look : unit -> standing)
    (spend : unit -> spending receipt problem) : verdict receipt problem :=
  match objection (look tt) with
  | Some why => Refused why
  | None =>
    match spend tt with
    | Could_not_spend p => Unavailable p
    | Spent_before | Not_this_one => Refused Not_applicable
    | Spent_now r => Runs r
    end
  end.

Theorem bug_one_look_misses_what_came_meanwhile :
  let look := fun _ : unit => Eligible in
  let look_again := fun _ : unit => Ineligible in
  let spend := fun _ : unit => @Spent_now nat nat 7 in
  attempt_with_one_look look spend = Runs 7 /\
  attempt look spend look_again = Refused Changed.
Proof. split; reflexivity. Qed.

(** A turn with several approvals once held none of them, so that no call took
    the approval of another. Each approval then needed a turn of its own. *)
Definition held_alone {approval : Type} (told : list approval) : list approval :=
  match told with
  | [a] => [a]
  | [] | _ :: _ :: _ => []
  end.

Theorem bug_approvals_told_together_ran_nothing :
  let makes_told told := makes_all nat nat Nat.eqb Nat.eqb (fun a => a) told [] in
  makes_told (held_alone [1; 2]) [1; 2] = [None; None] /\
  makes_told [1; 2] [2; 1] = [Some 2; Some 1].
Proof. split; reflexivity. Qed.
