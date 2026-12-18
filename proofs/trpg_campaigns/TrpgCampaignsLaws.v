(** The campaigns the TRPG Add-on (addons/trpg-table) plays one after
    another, whether an ended campaign opens the next one, and the points
    of an ended campaign (RFC: a TRPG table plays campaign after campaign
    and tallies each one, section 6).

    The model keeps only what the laws read. A campaign is its number;
    premises, goals, names and times stay in the package. One step is one
    event of the log: a single write may take several steps. [step] writes
    out every pair of a state and a request, so a new state or
    request is a compile error there until each of its pairs is decided. *)

From Stdlib Require Import Arith Lia Bool List.
Import ListNotations.

(** * How a campaign ends *)

(** Why an Add-on that could not go on stopped. The package keeps a sentence
    beside the cause as evidence; nothing reads the sentence to decide. *)
Inductive cause : Set :=
| OperatorAnswerUnkeepable
| DecisionUnanswered
| NarrationRequestUnfit.

Inductive ending : Set :=
| GoalMet                (* the goal track filled *)
| GoalMissed             (* the danger track filled *)
| PartyDown              (* there are characters and every one is down *)
| StoppedByOperator      (* an operator action: "end" after a refused
                            narration, or the End action *)
| Broken (c : cause).    (* the Add-on could not go on *)

(** * The Add-on's state *)

(** [Empty]: no campaign opened yet. [Playing n]: campaign [n] has not
    ended. [Over n e]: campaign [n] ended as [e]. Campaigns are numbered
    from 1. *)
Inductive state : Set :=
| Empty
| Playing (n : nat)
| Over (n : nat) (e : ending).

(** [Open]: a new campaign. [Finish e]: the campaign ends as [e]. [Play]:
    any other event, a declaration, a round closed, a narration, an
    operator's answer or a change of what follows the campaign. *)
Inductive request : Set :=
| Open
| Finish (e : ending)
| Play.

(** The state a request leads to, or [None] when the Add-on refuses it. *)
Definition step (t : state) (r : request) : option state :=
  match t, r with
  | Empty, Open => Some (Playing 1)          (* the first campaign *)
  | Empty, Finish _ => None                  (* no campaign to end *)
  | Empty, Play => None                      (* no campaign to play *)
  | Playing _, Open => None                  (* one campaign at a time *)
  | Playing n, Finish e => Some (Over n e)   (* the end is written once *)
  | Playing n, Play => Some (Playing n)      (* the campaign goes on *)
  | Over n _, Open => Some (Playing (S n))   (* the next campaign *)
  | Over _ _, Finish _ => None               (* an ended campaign stays ended *)
  | Over _ _, Play => None                   (* an ended campaign takes no event *)
  end.

(** A refused request leaves the state as it was. *)
Definition next (t : state) (r : request) : state :=
  match step t r with
  | Some t' => t'
  | None => t
  end.

(** The number of the last campaign opened, 0 before the first. *)
Definition number (t : state) : nat :=
  match t with
  | Empty => 0
  | Playing n => n
  | Over n _ => n
  end.

(** C1: while a campaign is played, a new one is refused. *)
Theorem playing_refuses_open : forall n, step (Playing n) Open = None.
Proof. reflexivity. Qed.

(** C2: an empty Add-on and one whose campaign ended both take a new
    campaign. *)
Theorem empty_and_over_both_open :
  step Empty Open = Some (Playing 1)
  /\ forall n e, step (Over n e) Open = Some (Playing (S n)).
Proof. split; reflexivity. Qed.

(** C2: a new campaign takes the number after the last one. *)
Theorem open_takes_the_next_number :
  forall t t', step t Open = Some t' -> t' = Playing (S (number t)).
Proof.
  intros [| n | n e] t' H; simpl in H; try discriminate;
    injection H as <-; reflexivity.
Qed.

(** C3: an ended campaign keeps its ending; the only request it takes
    opens the next campaign. *)
Theorem an_ended_campaign_takes_only_open :
  forall n e r t', step (Over n e) r = Some t' -> r = Open /\ t' = Playing (S n).
Proof.
  intros n e [| e' |] t' H; simpl in H; try discriminate.
  injection H as <-. split; reflexivity.
Qed.

(** C3: an empty Add-on takes nothing but a new campaign. *)
Theorem empty_takes_only_open :
  forall r t', step Empty r = Some t' -> r = Open.
Proof. intros [| e |] t' H; simpl in H; try discriminate; reflexivity. Qed.

(** C7: however requests follow one another, the number never falls. *)
Lemma next_never_lowers : forall t r, number t <= number (next t r).
Proof. intros [| n | n e] [| e' |]; simpl; lia. Qed.

Theorem numbers_never_fall :
  forall rs t, number t <= number (fold_left next rs t).
Proof.
  induction rs as [| r rs IH]; intros t; simpl.
  - lia.
  - specialize (IH (next t r)). pose proof (next_never_lowers t r). lia.
Qed.

(** C7: a campaign opened after any requests takes a number past every
    campaign opened before them, so no two campaigns share one. *)
Theorem opens_are_fresh :
  forall rs t t', step (fold_left next rs t) Open = Some t' -> number t < number t'.
Proof.
  intros rs t t' H.
  pose proof (numbers_never_fall rs t).
  apply open_takes_the_next_number in H. subst t'. simpl. lia.
Qed.

(** * The next campaign *)

(** What a campaign asks for once it ends: the next campaign, or a stop. *)
Inductive choice : Set :=
| Next
| Stop.

Definition broken (e : ending) : bool :=
  match e with
  | GoalMet => false
  | GoalMissed => false
  | PartyDown => false
  | StoppedByOperator => false
  | Broken _ => true
  end.

(** Whether the game master opens the next campaign after a campaign that
    asked for [c] ended as [e]. A broken campaign may break the same way
    again, so it waits for the operator. *)
Definition opens_next (c : choice) (e : ending) : bool :=
  match c with
  | Next => negb (broken e)
  | Stop => false
  end.

(** C8: a stop, or a broken campaign, never opens the next one. *)
Theorem a_stop_or_a_break_opens_nothing :
  (forall e, opens_next Stop e = false)
  /\ (forall c k, opens_next c (Broken k) = false).
Proof. split; [ reflexivity | intros [|] k; reflexivity ]. Qed.

(** C8: asking for the next campaign opens it unless the campaign broke. *)
Theorem next_opens_unless_broken :
  forall e, opens_next Next e = negb (broken e).
Proof. reflexivity. Qed.

(** The same decision read from the Add-on's state: a campaign that has
    not ended, or no campaign at all, opens nothing. *)
Definition state_opens_next (c : choice) (t : state) : bool :=
  match t with
  | Empty => false               (* no campaign has ended *)
  | Playing _ => false           (* the campaign has not ended *)
  | Over _ e => opens_next c e
  end.

(** C8: the next campaign opens only when the campaign has ended, asked
    for the next one and did not break. *)
Theorem opens_next_needs_an_ended_campaign :
  forall c t, state_opens_next c t = true <->
    exists n e, t = Over n e /\ c = Next /\ broken e = false.
Proof.
  intros c [| n | n e]; simpl; split.
  - intros H; discriminate H.
  - intros (n' & e' & H & _); discriminate H.
  - intros H; discriminate H.
  - intros (n' & e' & H & _); discriminate H.
  - destruct c; simpl; intros H; [ | discriminate H ].
    exists n, e. split; [ reflexivity | split; [ reflexivity | ] ].
    destruct (broken e); simpl in H; [ discriminate H | reflexivity ].
  - intros (n' & e' & H & Hc & Hb). injection H as Hn He. subst. simpl.
    rewrite Hb. reflexivity.
Qed.

(** * Points *)

(** The values of one ruleset's [points] table. *)
Record points : Set := Points { goal : nat; success : nat; survivor : nat }.

(** What a tally counts: whether each check succeeded, whether each
    character still stands, and the ending. *)
Record tally : Set := Tally {
  rolls : list bool;
  standing : list bool;
  result : ending
}.

Definition count (bs : list bool) : nat := length (filter (fun b => b) bs).

Definition met (e : ending) : bool :=
  match e with
  | GoalMet => true
  | GoalMissed => false
  | PartyDown => false
  | StoppedByOperator => false
  | Broken _ => false
  end.

(** The points of a goal met or not, [s] successes and [v] survivors. *)
Definition score_counts (p : points) (m : bool) (s v : nat) : nat :=
  (if m then goal p else 0) + success p * s + survivor p * v.

Definition score (p : points) (f : tally) : nat :=
  score_counts p (met (result f)) (count (rolls f)) (count (standing f)).

(** C4: with every other count the same, meeting the goal scores at least
    as much as any other ending. *)
Theorem meeting_the_goal_scores_most :
  forall p rs st e, score p (Tally rs st e) <= score p (Tally rs st GoalMet).
Proof. intros. unfold score, score_counts; simpl. destruct (met e); lia. Qed.

Lemma more_counts_never_score_less :
  forall p m s s' v v', s <= s' -> v <= v' ->
    score_counts p m s v <= score_counts p m s' v'.
Proof.
  intros p m s s' v v' Hs Hv. unfold score_counts.
  pose proof (Nat.mul_le_mono_l s s' (success p) Hs).
  pose proof (Nat.mul_le_mono_l v v' (survivor p) Hv).
  lia.
Qed.

(** C5: more successes or more survivors never score less. *)
Theorem more_successes_and_survivors_never_score_less :
  forall p rs st rs' st' e,
    count rs <= count rs' -> count st <= count st' ->
    score p (Tally rs st e) <= score p (Tally rs' st' e).
Proof.
  intros p rs st rs' st' e Hs Hv.
  exact (more_counts_never_score_less p (met e) _ _ _ _ Hs Hv).
Qed.

Lemma count_at_most_length : forall bs, count bs <= length bs.
Proof.
  unfold count. induction bs as [| b bs IH]; simpl; [ lia | destruct b; simpl; lia ].
Qed.

(** C6: a tally scores no more than the goal, every check a success and
    every character standing. *)
Theorem a_tally_stays_under_its_ceiling :
  forall p f,
    score p f <= goal p + success p * length (rolls f) + survivor p * length (standing f).
Proof.
  intros p [rs st e]. unfold score, score_counts; simpl.
  pose proof (Nat.mul_le_mono_l _ _ (success p) (count_at_most_length rs)).
  pose proof (Nat.mul_le_mono_l _ _ (survivor p) (count_at_most_length st)).
  destruct (met e); lia.
Qed.
