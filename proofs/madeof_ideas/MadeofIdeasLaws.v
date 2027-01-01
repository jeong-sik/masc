(** How the madeof Add-on gathers ideas for a page, and which of them it keeps.

    Three ideas are asked for apart from each other, each to be drawn in another
    way. When all three came they are ranked twice, and two are kept. A model can
    give an answer that is of no use, and there may be nobody to ask. The page
    must come to an end all the same, and whoever asks again must not lose an
    idea that came.

    Whether an idea is any good is not decided here: a ranking says it. *)

From Stdlib Require Import List Bool Arith Lia Permutation.
Import ListNotations.

(** ---- The questions of a page ---- *)

Inductive slot := One | Two | Three.
Inductive round := Forwards | Backwards.
Inductive part := Idea (which : slot) | Ranking (which : round).

Definition slots : list slot := [One; Two; Three].

Definition same_slot (one other : slot) : bool :=
  match one, other with
  | One, One | Two, Two | Three, Three => true
  | One, (Two | Three) | Two, (One | Three) | Three, (One | Two) => false
  end.

Definition same_round (one other : round) : bool :=
  match one, other with
  | Forwards, Forwards | Backwards, Backwards => true
  | Forwards, Backwards | Backwards, Forwards => false
  end.

Lemma same_slot_is_equal : forall one other, same_slot one other = true -> one = other.
Proof. intros [] [] H; cbn in H; try reflexivity; discriminate H. Qed.

Lemma every_slot_is_listed : forall which, In which slots.
Proof. intros []; cbn; tauto. Qed.

(** ---- One question ---- *)

(** Why an answer is of no use. Asking again comes to the same when there is
    nobody to ask. *)
Inductive miss := Not_usable | Nobody_to_ask.

Inductive told (answer why : Type) :=
  | Said (what : answer)
  | Missed (because : why) (how : miss).
Arguments Said {answer why}. Arguments Missed {answer why}.

(** The newest miss comes first. *)
Record asked (answer why : Type) := Asked {
  came : option answer;
  missed : list why;
  over : bool
}.
Arguments Asked {answer why}. Arguments came {answer why}.
Arguments missed {answer why}. Arguments over {answer why}.

Definition unasked {answer why : Type} : asked answer why := Asked None [] false.

(** A question is asked once more when its answer was of no use. *)
Definition tries : nat := 2.

(** The first answer that can be used stays. *)
Definition heard {answer why : Type} (what : told answer why) (question : asked answer why) : asked answer why :=
  if over question then question
  else
    match what with
    | Said given => Asked (Some given) (missed question) true
    | Missed because how =>
      Asked None (because :: missed question)
        match how with
        | Nobody_to_ask => true
        | Not_usable => tries <=? length (because :: missed question)
        end
    end.

(** Without an answer it can be asked as if it never had been. *)
Definition reopened {answer why : Type} (question : asked answer why) : asked answer why :=
  match came question with
  | Some _ => question
  | None => unasked
  end.

Definition has_come {answer why : Type} (question : asked answer why) : bool :=
  match came question with
  | Some _ => true
  | None => false
  end.

(** ---- All five ---- *)

Record state (idea ranking why : Type) := State {
  first_idea : asked idea why;
  second_idea : asked idea why;
  third_idea : asked idea why;
  forwards : asked ranking why;
  backwards : asked ranking why
}.
Arguments State {idea ranking why}. Arguments first_idea {idea ranking why}.
Arguments second_idea {idea ranking why}. Arguments third_idea {idea ranking why}.
Arguments forwards {idea ranking why}. Arguments backwards {idea ranking why}.

Definition begun {idea ranking why : Type} : state idea ranking why := State unasked unasked unasked unasked unasked.

Definition idea_at {idea ranking why : Type} (now : state idea ranking why) (which : slot) : asked idea why :=
  match which with
  | One => first_idea now
  | Two => second_idea now
  | Three => third_idea now
  end.

Definition ranking_at {idea ranking why : Type} (now : state idea ranking why) (which : round) : asked ranking why :=
  match which with
  | Forwards => forwards now
  | Backwards => backwards now
  end.

Inductive news (idea ranking why : Type) :=
  | Of_idea (which : slot) (what : told idea why)
  | Of_ranking (which : round) (what : told ranking why).
Arguments Of_idea {idea ranking why}. Arguments Of_ranking {idea ranking why}.

Definition hear {idea ranking why : Type} (now : state idea ranking why) (one : news idea ranking why)
    : state idea ranking why :=
  match one with
  | Of_idea One what =>
    State (heard what (first_idea now)) (second_idea now) (third_idea now) (forwards now) (backwards now)
  | Of_idea Two what =>
    State (first_idea now) (heard what (second_idea now)) (third_idea now) (forwards now) (backwards now)
  | Of_idea Three what =>
    State (first_idea now) (second_idea now) (heard what (third_idea now)) (forwards now) (backwards now)
  | Of_ranking Forwards what =>
    State (first_idea now) (second_idea now) (third_idea now) (heard what (forwards now)) (backwards now)
  | Of_ranking Backwards what =>
    State (first_idea now) (second_idea now) (third_idea now) (forwards now) (heard what (backwards now))
  end.

Definition reopen {idea ranking why : Type} (now : state idea ranking why) : state idea ranking why :=
  State (reopened (first_idea now)) (reopened (second_idea now)) (reopened (third_idea now))
    (reopened (forwards now)) (reopened (backwards now)).

(** A page as its record tells it: what was answered, call by call. *)
Definition recorded {idea ranking why : Type} (calls : list (list (news idea ranking why))) : state idea ranking why :=
  fold_left (fun now call => fold_left hear call (reopen now)) calls begun.

Definition came_to {idea ranking why : Type} (now : state idea ranking why) : list slot :=
  filter (fun which => has_come (idea_at now which)) slots.

Definition given_by {answer why : Type} (question : asked answer why) : list answer :=
  match came question with
  | Some what => [what]
  | None => []
  end.

(** The first of them decides where both come to the same. *)
Definition rankings {idea ranking why : Type} (now : state idea ranking why) : list ranking :=
  given_by (forwards now) ++ given_by (backwards now).

Definition is_ranked {idea ranking why : Type} (now : state idea ranking why) : bool :=
  match rankings now with
  | [] => false
  | _ :: _ => true
  end.

(** ---- Which ideas are kept ---- *)

(** A ranking is taken only when it places each idea once. *)
Definition places_all (order : list slot) : bool :=
  (length order =? length slots) && forallb (fun which => existsb (same_slot which) order) slots.

Fixpoint place (which : slot) (order : list slot) : nat :=
  match order with
  | [] => 0
  | one :: rest => if same_slot which one then 0 else S (place which rest)
  end.

(** The places of an idea in all rankings together. The lower, the better. *)
Fixpoint places (which : slot) (orders : list (list slot)) : nat :=
  match orders with
  | [] => 0
  | order :: rest => place which order + places which rest
  end.

Definition stands_before (first : list slot) (orders : list (list slot)) (one other : slot) : bool :=
  (places one orders <? places other orders)
  || ((places one orders =? places other orders) && (place one first <=? place other first)).

Fixpoint insert (before : slot -> slot -> bool) (one : slot) (sorted : list slot) : list slot :=
  match sorted with
  | [] => [one]
  | next :: rest => if before one next then one :: sorted else next :: insert before one rest
  end.

Fixpoint best_first (before : slot -> slot -> bool) (all : list slot) : list slot :=
  match all with
  | [] => []
  | one :: rest => insert before one (best_first before rest)
  end.

(** Kept of three ideas that were ranked. *)
Definition most_kept : nat := 2.

(** Without a ranking, all that came. *)
Definition highest {idea ranking why : Type} (order_of : ranking -> list slot) (now : state idea ranking why)
    : list slot :=
  match map order_of (rankings now) with
  | [] => came_to now
  | first :: rest => firstn most_kept (best_first (stands_before first (first :: rest)) first)
  end.

(** ---- What is next ---- *)

Record ask (why : Type) := Ask_for {
  about : part;
  attempt : nat;
  again : option why   (** Why the last answer was of no use. *)
}.
Arguments Ask_for {why}. Arguments about {why}. Arguments attempt {why}. Arguments again {why}.

Definition asks_of {answer why : Type} (about : part) (question : asked answer why) : list (ask why) :=
  if over question then []
  else [Ask_for about (S (length (missed question))) (hd_error (missed question))].

Definition idea_asks {idea ranking why : Type} (now : state idea ranking why) : list (ask why) :=
  asks_of (Idea One) (first_idea now) ++ asks_of (Idea Two) (second_idea now) ++ asks_of (Idea Three) (third_idea now).

Definition ranking_asks {idea ranking why : Type} (now : state idea ranking why) : list (ask why) :=
  asks_of (Ranking Forwards) (forwards now) ++ asks_of (Ranking Backwards) (backwards now).

Inductive next (why : Type) :=
  | Ask (asks : list (ask why))
  | Keep (kept : list slot).
Arguments Ask {why}. Arguments Keep {why}.

(** Nobody is asked to rank fewer than three. *)
Definition next_of {idea ranking why : Type} (order_of : ranking -> list slot) (now : state idea ranking why) : next why :=
  match idea_asks now with
  | one :: rest => Ask (one :: rest)
  | [] =>
    if forallb (fun which => has_come (idea_at now which)) slots then
      match ranking_asks now with
      | one :: rest => Ask (one :: rest)
      | [] => Keep (highest order_of now)
      end
    else Keep (came_to now)
  end.

(** ---- When a page is called again ---- *)

Inductive standing := Unknown | Gathering | Ready (ranked : bool).
Inductive call := Begin_it | Leave_it | Ask_for_the_rest.

(** A page that ended without a ranking lacks something. *)
Definition when_called (now : standing) : call :=
  match now with
  | Unknown => Begin_it
  | Gathering | Ready true => Leave_it
  | Ready false => Ask_for_the_rest
  end.

(** ---- What an idea rests on ---- *)

(** The first fact that an idea names and the sheet does not have. *)
Definition unknown_fact {fact : Type} (same : fact -> fact -> bool) (sheet named : list fact) : option fact :=
  find (fun one => negb (existsb (same one) sheet)) named.

(** ---- Drawing lots ---- *)

Fixpoint pull {thing : Type} (place : nat) (first : thing) (others : list thing) : thing * list thing :=
  match place with
  | O => (first, others)
  | S before =>
    match others with
    | [] => (first, others)
    | next :: rest => let (one, left) := pull before next rest in (one, first :: left)
    end
  end.

(** [roll turn sides] is the lot of this turn. *)
Fixpoint draw {thing : Type} (roll : nat -> nat -> nat) (turn wanted : nat) (pool : list thing) : list thing :=
  match wanted with
  | O => []
  | S more =>
    match pool with
    | [] => []
    | first :: others =>
      let (one, left) := pull (roll turn (length pool)) first others in
      one :: draw roll (S turn) more left
    end
  end.

(** The ideas as a judge reads them. *)
Definition reading_order (roll : nat -> nat -> nat) (which : round) : list slot :=
  let drawn := draw roll 0 (length slots) slots in
  match which with
  | Forwards => drawn
  | Backwards => rev drawn
  end.

(** The ways for one page: first those that suit its question, then the others
    where these are too few. *)
Definition hand {way : Type} (roll : nat -> nat -> nat) (suits : way -> bool) (ways : list way) : list way :=
  let suited := draw roll 0 (length slots) (filter suits ways) in
  suited ++ draw roll 0 (length slots - length suited) (filter (fun one => negb (suits one)) ways).

Definition deal {way : Type} (roll : nat -> nat -> nat) (suits : way -> bool) (ways : list way) : list (slot * way) :=
  combine slots (hand roll suits ways).

(** ==== What holds ==== *)

(** ---- Of one question ---- *)

Record sound {answer why : Type} (good : answer -> Prop) (question : asked answer why) : Prop := Sound {
  an_answer_ends_it : came question <> None -> over question = true;
  only_a_good_one_is_taken : forall what, came question = Some what -> good what;
  there_is_a_try_left : over question = false -> length (missed question) < tries
}.

Lemma unasked_is_sound : forall (answer why : Type) (good : answer -> Prop),
  sound good (@unasked answer why).
Proof.
  intros answer why good. split.
  - intros H. contradiction H. reflexivity.
  - intros what H. discriminate H.
  - intros _. unfold tries. cbn. lia.
Qed.

Lemma reopened_is_sound : forall (answer why : Type) (good : answer -> Prop) (question : asked answer why),
  sound good question -> sound good (reopened question).
Proof.
  intros answer why good question H. unfold reopened.
  destruct (came question); [exact H | apply unasked_is_sound].
Qed.

Lemma heard_is_sound : forall (answer why : Type) (good : answer -> Prop) (what : told answer why) question,
  sound good question -> (forall given, what = Said given -> good given) -> sound good (heard what question).
Proof.
  intros answer why good what question H G. unfold heard. destruct (over question); [exact H |].
  destruct what as [given | because how].
  - split.
    + intros _. reflexivity.
    + intros what E. cbn in E. injection E as E. subst what. apply G. reflexivity.
    + intros E. discriminate E.
  - split.
    + intros E. contradiction E. reflexivity.
    + intros what E. discriminate E.
    + intros E. destruct how; [| discriminate E].
      change ((tries <=? length (because :: missed question)) = false) in E.
      apply Nat.leb_gt in E. exact E.
Qed.

Lemma asked_of : forall (answer why : Type) about_what (question : asked answer why) (one : ask why),
  In one (asks_of about_what question) ->
  over question = false /\ about one = about_what
  /\ attempt one = S (length (missed question)) /\ again one = hd_error (missed question).
Proof.
  intros answer why about_what question one H. unfold asks_of in H.
  destruct (over question); [destruct H |]. destruct H as [<- | []]. repeat split.
Qed.

Lemma nobody_is_asked_when_it_is_over : forall (answer why : Type) about_what (question : asked answer why),
  asks_of about_what question = [] -> over question = true.
Proof.
  intros answer why about_what question H. unfold asks_of in H.
  destruct (over question); [reflexivity | discriminate H].
Qed.

(** ---- Of a page ---- *)

Lemma idea_after : forall (idea ranking why : Type) (now : state idea ranking why) one which,
  idea_at (hear now one) which =
  match one with
  | Of_idea other what => if same_slot other which then heard what (idea_at now which) else idea_at now which
  | Of_ranking _ _ => idea_at now which
  end.
Proof. intros idea ranking why now [[] what | [] what] []; reflexivity. Qed.

Lemma ranking_after : forall (idea ranking why : Type) (now : state idea ranking why) one which,
  ranking_at (hear now one) which =
  match one with
  | Of_ranking other what => if same_round other which then heard what (ranking_at now which) else ranking_at now which
  | Of_idea _ _ => ranking_at now which
  end.
Proof. intros idea ranking why now [[] what | [] what] []; reflexivity. Qed.

Lemma idea_reopened : forall (idea ranking why : Type) (now : state idea ranking why) which,
  idea_at (reopen now) which = reopened (idea_at now which).
Proof. intros idea ranking why now []; reflexivity. Qed.

Lemma ranking_reopened : forall (idea ranking why : Type) (now : state idea ranking why) which,
  ranking_at (reopen now) which = reopened (ranking_at now which).
Proof. intros idea ranking why now []; reflexivity. Qed.

(** The worker reads a ranking with [places_all] before the page hears it. *)
Definition well_read {idea ranking why : Type} (order_of : ranking -> list slot) (one : news idea ranking why) : Prop :=
  match one with
  | Of_ranking _ (Said given) => places_all (order_of given) = true
  | Of_ranking _ (Missed _ _) | Of_idea _ _ => True
  end.

(** Every state that a page can come to. *)
Inductive reaches {idea ranking why : Type} (order_of : ranking -> list slot) : state idea ranking why -> Prop :=
  | Begins : reaches order_of (@begun idea ranking why)
  | Hears : forall (now : state idea ranking why) (one : news idea ranking why), reaches order_of now -> well_read order_of one -> reaches order_of (hear now one)
  | Reopens : forall (now : state idea ranking why), reaches order_of now -> reaches order_of (reopen now).

Record sound_page {idea ranking why : Type} (order_of : ranking -> list slot) (now : state idea ranking why) : Prop := Sound_page {
  its_ideas : forall which, sound (fun _ => True) (idea_at now which);
  its_rankings : forall which, sound (fun given => places_all (order_of given) = true) (ranking_at now which)
}.

Lemma every_page_is_sound : forall (idea ranking why : Type) (order_of : ranking -> list slot) (now : state idea ranking why),
  reaches order_of now -> sound_page order_of now.
Proof.
  intros idea ranking why order_of now R. induction R as [| now one R IH W | now R IH].
  - split; intros []; apply unasked_is_sound.
  - destruct IH as [Ideas Ranked]. split; intros which.
    + rewrite idea_after. destruct one as [other what | other what]; [| apply Ideas].
      destruct (same_slot other which); [| apply Ideas].
      apply heard_is_sound; [apply Ideas |]. intros given _. exact Logic.I.
    + rewrite ranking_after. destruct one as [other what | other what]; [apply Ranked |].
      destruct (same_round other which); [| apply Ranked].
      apply heard_is_sound; [apply Ranked |]. intros given E. subst what. exact W.
  - destruct IH as [Ideas Ranked]. split; intros which.
    + rewrite idea_reopened. apply reopened_is_sound. apply Ideas.
    + rewrite ranking_reopened. apply reopened_is_sound. apply Ranked.
Qed.

(** What the worker folds from its record is such a state. *)
Theorem a_record_tells_a_page : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (calls : list (list (news idea ranking why))),
  Forall (Forall (well_read order_of)) calls -> reaches order_of (recorded calls).
Proof.
  intros idea ranking why order_of calls W. unfold recorded.
  assert (Inner : forall (call : list (news idea ranking why)) (now : state idea ranking why), Forall (well_read order_of) call -> reaches order_of now ->
            reaches order_of (fold_left hear call now)).
  { intros call. induction call as [| one rest IH]; intros now F R; [exact R |].
    inversion F as [| x l F1 F2]; subst. cbn. apply IH; [exact F2 |]. apply Hears; assumption. }
  assert (Outer : forall (all : list (list (news idea ranking why))) (now : state idea ranking why), Forall (Forall (well_read order_of)) all -> reaches order_of now ->
            reaches order_of (fold_left (fun now call => fold_left hear call (reopen now)) all now)).
  { intros all. induction all as [| one rest IH]; intros now F R; [exact R |].
    inversion F as [| x l F1 F2]; subst. cbn. apply IH; [exact F2 |]. apply Inner; [exact F1 |]. apply Reopens. exact R. }
  apply Outer; [exact W | apply Begins].
Qed.

(** An idea that came stays, whatever is heard and however often the page is
    called again. *)
Theorem an_idea_that_came_stays : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) which what,
  reaches order_of now -> came (idea_at now which) = Some what ->
  came (idea_at (reopen now) which) = Some what
  /\ forall one, came (idea_at (hear now one) which) = Some what.
Proof.
  intros idea ranking why order_of now which what R C.
  apply every_page_is_sound in R. destruct R as [Ideas _]. destruct (Ideas which) as [Ends _ _].
  assert (O : over (idea_at now which) = true) by (apply Ends; rewrite C; discriminate).
  split.
  - rewrite idea_reopened. unfold reopened. rewrite C. exact C.
  - intros one. rewrite idea_after. destruct one as [other given | other given]; [| exact C].
    destruct (same_slot other which); [| exact C]. unfold heard. rewrite O. exact C.
Qed.

(** ---- What is asked ---- *)

Lemma idea_asked : forall (idea ranking why : Type) (now : state idea ranking why) one,
  In one (idea_asks now) -> exists which, In one (asks_of (Idea which) (idea_at now which)).
Proof.
  intros idea ranking why now one H. unfold idea_asks in H. rewrite !in_app_iff in H.
  destruct H as [H | [H | H]]; [exists One | exists Two | exists Three]; exact H.
Qed.

Lemma ranking_asked : forall (idea ranking why : Type) (now : state idea ranking why) one,
  In one (ranking_asks now) -> exists which, In one (asks_of (Ranking which) (ranking_at now which)).
Proof.
  intros idea ranking why now one H. unfold ranking_asks in H. rewrite in_app_iff in H.
  destruct H as [H | H]; [exists Forwards | exists Backwards]; exact H.
Qed.

Lemma what_next_asks : forall (idea ranking why : Type) (order_of : ranking -> list slot) (now : state idea ranking why) asks,
  next_of order_of now = Ask asks -> asks <> [] /\ (asks = idea_asks now \/ asks = ranking_asks now).
Proof.
  intros idea ranking why order_of now asks N. unfold next_of in N.
  destruct (idea_asks now) as [| one rest].
  - destruct (forallb (fun which => has_come (idea_at now which)) slots); [| discriminate N].
    destruct (ranking_asks now) as [| one rest]; [discriminate N |].
    injection N as N. subst asks. split; [discriminate | right; reflexivity].
  - injection N as N. subst asks. split; [discriminate | left; reflexivity].
Qed.

Lemma what_next_keeps : forall (idea ranking why : Type) (order_of : ranking -> list slot) (now : state idea ranking why) kept,
  next_of order_of now = Keep kept ->
  idea_asks now = []
  /\ ((forallb (fun which => has_come (idea_at now which)) slots = false /\ kept = came_to now)
      \/ (forallb (fun which => has_come (idea_at now which)) slots = true
          /\ ranking_asks now = [] /\ kept = highest order_of now)).
Proof.
  intros idea ranking why order_of now kept N. unfold next_of in N.
  destruct (idea_asks now) as [| one rest]; [| discriminate N]. split; [reflexivity |].
  destruct (forallb (fun which => has_come (idea_at now which)) slots).
  - destruct (ranking_asks now) as [| one rest]; [| discriminate N].
    injection N as N. subst kept. right. repeat split.
  - injection N as N. subst kept. left. split; reflexivity.
Qed.

(** One question of those that [next_of] asks, and where it stands. *)
Lemma an_ask_is_open : forall (idea ranking why : Type) (order_of : ranking -> list slot) (now : state idea ranking why) asks one,
  next_of order_of now = Ask asks -> In one asks ->
  (exists which, In one (asks_of (Idea which) (idea_at now which)))
  \/ (exists which, In one (asks_of (Ranking which) (ranking_at now which))).
Proof.
  intros idea ranking why order_of now asks one N H. apply what_next_asks in N.
  destruct N as [_ [E | E]]; subst asks; [left; apply idea_asked | right; apply ranking_asked]; exact H.
Qed.

Theorem only_what_is_missing_is_asked : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) asks one,
  reaches order_of now -> next_of order_of now = Ask asks -> In one asks ->
  match about one with
  | Idea which => came (idea_at now which) = None
  | Ranking which => came (ranking_at now which) = None
  end.
Proof.
  intros idea ranking why order_of now asks one R N H. apply every_page_is_sound in R. destruct R as [Ideas Ranked].
  destruct (an_ask_is_open _ _ _ _ _ _ _ N H) as [[which A] | [which A]]; apply asked_of in A;
    destruct A as (O & B & _); rewrite B.
  - change (came (idea_at now which) = None). destruct (Ideas which) as [Ends _ _].
    destruct (came (idea_at now which)) as [what |]; [| reflexivity].
    rewrite Ends in O; [discriminate O | discriminate].
  - change (came (ranking_at now which) = None). destruct (Ranked which) as [Ends _ _].
    destruct (came (ranking_at now which)) as [what |]; [| reflexivity].
    rewrite Ends in O; [discriminate O | discriminate].
Qed.

Lemma an_ask_within_its_tries : forall (answer why : Type) (good : answer -> Prop) about_what (question : asked answer why) one,
  sound good question -> In one (asks_of about_what question) ->
  1 <= attempt one <= tries /\ (again one = None <-> attempt one = 1).
Proof.
  intros answer why good about_what question one Q H. apply asked_of in H. destruct H as (O & _ & A & G).
  destruct Q as [_ _ Left]. specialize (Left O). rewrite A, G. split; [lia |].
  destruct (missed question) as [| because rest]; cbn; split; intros E; first [reflexivity | discriminate E].
Qed.

(** The second time it is told why the first answer was of no use. *)
Theorem a_question_is_asked_at_most_twice : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) asks one,
  reaches order_of now -> next_of order_of now = Ask asks -> In one asks ->
  1 <= attempt one <= tries /\ (again one = None <-> attempt one = 1).
Proof.
  intros idea ranking why order_of now asks one R N H. apply every_page_is_sound in R. destruct R as [Ideas Ranked].
  destruct (an_ask_is_open _ _ _ _ _ _ _ N H) as [[which A] | [which A]].
  - exact (an_ask_within_its_tries _ _ _ _ _ _ (Ideas which) A).
  - exact (an_ask_within_its_tries _ _ _ _ _ _ (Ranked which) A).
Qed.

(** ---- A page comes to an end ---- *)

Definition left_of {answer why : Type} (question : asked answer why) : nat :=
  if over question then 0 else tries - length (missed question).

Definition left_in {idea ranking why : Type} (now : state idea ranking why) : nat :=
  left_of (first_idea now) + left_of (second_idea now) + left_of (third_idea now)
  + left_of (forwards now) + left_of (backwards now).

Lemma an_answer_leaves_less : forall (answer why : Type) (good : answer -> Prop) (what : told answer why) question,
  sound good question -> over question = false -> left_of (heard what question) < left_of question.
Proof.
  intros answer why good what question Q O. destruct Q as [_ _ Left]. specialize (Left O).
  unfold left_of, heard. rewrite O. destruct what as [given | because how].
  - cbn [over missed]. lia.
  - cbn [over missed]. destruct how.
    + destruct (tries <=? length (because :: missed question)); cbn [length]; lia.
    + cbv beta iota. lia.
Qed.

Lemma an_open_one_has_some_left : forall (answer why : Type) (good : answer -> Prop) (question : asked answer why),
  sound good question -> over question = false -> 0 < left_of question.
Proof.
  intros answer why good question Q O. destruct Q as [_ _ Left]. specialize (Left O).
  unfold left_of. rewrite O. lia.
Qed.

(** An answer to one of the questions that are asked now. *)
Definition answers {idea ranking why : Type} (one : news idea ranking why) (question : ask why) : Prop :=
  match one with
  | Of_idea which _ => about question = Idea which
  | Of_ranking which _ => about question = Ranking which
  end.

Lemma the_answered_one_was_open : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) asks question (one : news idea ranking why),
  next_of order_of now = Ask asks -> In question asks -> answers one question ->
  match one with
  | Of_idea which _ => over (idea_at now which) = false
  | Of_ranking which _ => over (ranking_at now which) = false
  end.
Proof.
  intros idea ranking why order_of now asks question one N H A.
  destruct (an_ask_is_open _ _ _ _ _ _ _ N H) as [[which B] | [which B]]; apply asked_of in B;
    destruct B as (O & B & _); destruct one as [other what | other what]; cbn in A; rewrite B in A;
    try discriminate A; injection A as A; subst other; exact O.
Qed.

Lemma hearing_leaves_less : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) (one : news idea ranking why),
  sound_page order_of now ->
  match one with
  | Of_idea which _ => over (idea_at now which) = false
  | Of_ranking which _ => over (ranking_at now which) = false
  end ->
  left_in (hear now one) < left_in now.
Proof.
  intros idea ranking why order_of now one [Ideas Ranked] O. destruct one as [which what | which what].
  - pose proof (an_answer_leaves_less _ _ _ what _ (Ideas which) O) as L.
    destruct which; cbn [idea_at] in L; unfold left_in;
      cbn [hear first_idea second_idea third_idea forwards backwards]; lia.
  - pose proof (an_answer_leaves_less _ _ _ what _ (Ranked which) O) as L.
    destruct which; cbn [ranking_at] in L; unfold left_in;
      cbn [hear first_idea second_idea third_idea forwards backwards]; lia.
Qed.

(** A call that goes on until so many of its questions were answered. *)
Inductive goes_on {idea ranking why : Type} (order_of : ranking -> list slot)
    : state idea ranking why -> nat -> state idea ranking why -> Prop :=
  | Waits : forall (now : state idea ranking why), goes_on order_of now 0 now
  | Answered : forall (now : state idea ranking why) asks question (one : news idea ranking why) count after,
      next_of order_of now = Ask asks -> In question asks -> answers one question -> well_read order_of one ->
      goes_on order_of (hear now one) count after -> goes_on order_of now (S count) after.

Lemma every_answer_counts : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) count after,
  goes_on order_of now count after -> reaches order_of now ->
  count + left_in after <= left_in now /\ reaches order_of after.
Proof.
  intros idea ranking why order_of now count after G.
  induction G as [now | now asks question one count after N H A W G IH]; intros R; [split; [lia | exact R] |].
  assert (R' : reaches order_of (hear now one)) by (apply Hears; assumption).
  destruct (IH R') as [B L]. split; [| exact L].
  assert (Less : left_in (hear now one) < left_in now).
  { apply (hearing_leaves_less _ _ _ order_of); [apply every_page_is_sound; exact R |].
    exact (the_answered_one_was_open _ _ _ _ _ _ _ _ N H A). }
  lia.
Qed.

Lemma at_most_ten_are_left : forall (idea ranking why : Type) (now : state idea ranking why), left_in now <= 10.
Proof.
  assert (Two : forall (answer why : Type) (question : asked answer why), left_of question <= 2).
  { intros answer why question. unfold left_of, tries. destruct (over question); lia. }
  intros idea ranking why now. unfold left_in.
  pose proof (Two _ _ (first_idea now)). pose proof (Two _ _ (second_idea now)). pose proof (Two _ _ (third_idea now)).
  pose proof (Two _ _ (forwards now)). pose proof (Two _ _ (backwards now)). lia.
Qed.

(** Each call comes to an end: no more than ten answers are waited for, and
    before that there is always something to ask or the ideas are kept. *)
Theorem ten_answers_end_a_call : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) count after,
  reaches order_of now -> goes_on order_of (reopen now) count after ->
  count <= 10
  /\ (count = 10 -> exists kept, next_of order_of after = Keep kept)
  /\ next_of order_of after <> Ask [].
Proof.
  intros idea ranking why order_of now count after R G.
  assert (R' : reaches order_of (reopen now)) by (apply Reopens; exact R).
  destruct (every_answer_counts _ _ _ _ _ _ _ G R') as [B L].
  pose proof (at_most_ten_are_left _ _ _ (reopen now)) as Ten. split; [lia |]. split.
  - intros E. destruct (next_of order_of after) as [asks | kept] eqn:N; [exfalso | exists kept; reflexivity].
    assert (Zero : left_in after = 0) by lia. unfold left_in in Zero.
    apply every_page_is_sound in L. destruct L as [Ideas Ranked].
    destruct asks as [| one rest]; [apply what_next_asks in N; destruct N as [N _]; apply N; reflexivity |].
    destruct (an_ask_is_open _ _ _ _ _ _ one N (or_introl eq_refl)) as [[which A] | [which A]];
      apply asked_of in A; destruct A as (O & _).
    + pose proof (an_open_one_has_some_left _ _ _ _ (Ideas which) O) as P. destruct which; cbn [idea_at] in P; lia.
    + pose proof (an_open_one_has_some_left _ _ _ _ (Ranked which) O) as P. destruct which; cbn [ranking_at] in P; lia.
  - intros N. apply what_next_asks in N. destruct N as [N _]. apply N. reflexivity.
Qed.

(** Where there is nobody to ask, nobody is asked again in the same call. *)
Theorem with_nobody_to_ask_it_is_over : forall (answer why : Type) about_what (question : asked answer why) because,
  asks_of about_what (heard (Missed because Nobody_to_ask) question) = [].
Proof.
  intros answer why about_what question because. unfold asks_of, heard.
  destruct (over question) eqn:O; [cbv beta iota; rewrite O |]; reflexivity.
Qed.

(** ---- Calling again ---- *)

Theorem only_an_unranked_page_is_asked_anew : forall now,
  when_called now = Ask_for_the_rest <-> now = Ready false.
Proof.
  intros now. split.
  - destruct now as [| | []]; intros H; try discriminate H. reflexivity.
  - intros ->. reflexivity.
Qed.

Lemma it_came_when_it_is_over_at_once : forall (answer why : Type) (question : asked answer why),
  over (reopened question) = true -> has_come (reopened question) = true.
Proof.
  intros answer why question O. unfold reopened in *. destruct (came question) as [what |] eqn:C; [| discriminate O].
  change (has_come question = true). unfold has_come. rewrite C. reflexivity.
Qed.

(** Whoever calls an unranked page again sets something going. *)
Theorem calling_an_unranked_page_asks_something : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why),
  is_ranked now = false -> exists asks, next_of order_of (reopen now) = Ask asks.
Proof.
  intros idea ranking why order_of now U.
  destruct (next_of order_of (reopen now)) as [asks | kept] eqn:N; [exists asks; reflexivity | exfalso].
  apply what_next_keeps in N. destruct N as [Nobody [[Some_miss _] | (_ & Judges & _)]].
  - assert (All : forallb (fun which => has_come (idea_at (reopen now) which)) slots = true).
    { unfold idea_asks in Nobody. apply app_eq_nil in Nobody. destruct Nobody as [A1 Nobody].
      apply app_eq_nil in Nobody. destruct Nobody as [A2 A3].
      apply nobody_is_asked_when_it_is_over in A1, A2, A3.
      apply forallb_forall. intros which _. cbv beta. rewrite idea_reopened. apply it_came_when_it_is_over_at_once.
      destruct which; assumption. }
    rewrite All in Some_miss. discriminate Some_miss.
  - unfold ranking_asks in Judges. apply app_eq_nil in Judges. destruct Judges as [J _].
    apply nobody_is_asked_when_it_is_over in J. cbn [reopen forwards] in J.
    unfold is_ranked, rankings, given_by in U. unfold reopened in J.
    destruct (came (forwards now)); [discriminate U | discriminate J].
Qed.

(** ---- What is kept ---- *)

Theorem only_an_idea_that_came_is_kept : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) kept which,
  next_of order_of now = Keep kept -> In which kept -> exists what, came (idea_at now which) = Some what.
Proof.
  assert (There : forall (answer why : Type) (question : asked answer why),
            has_come question = true -> exists what, came question = Some what).
  { intros answer why question H. unfold has_come in H.
    destruct (came question) as [what |]; [exists what; reflexivity | discriminate H]. }
  intros idea ranking why order_of now kept which N H. apply There. apply what_next_keeps in N.
  destruct N as [_ [[_ E] | (All & _)]].
  - subst kept. unfold came_to in H. apply filter_In in H. destruct H as [_ H]. exact H.
  - rewrite forallb_forall in All. apply All. apply every_slot_is_listed.
Qed.

Theorem without_a_ranking_all_that_came_are_kept : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) kept,
  next_of order_of now = Keep kept -> is_ranked now = false -> kept = came_to now.
Proof.
  intros idea ranking why order_of now kept N U. apply what_next_keeps in N.
  destruct N as [_ [[_ E] | (_ & _ & E)]]; [exact E |]. subst kept. unfold highest. unfold is_ranked in U.
  destruct (rankings now); [reflexivity | discriminate U].
Qed.

Lemma the_slots_differ : NoDup slots.
Proof. unfold slots. repeat constructor; cbn; intuition discriminate. Qed.

Lemma a_full_order_has_each_once : forall order, places_all order = true -> Permutation slots order.
Proof.
  intros order H. unfold places_all in H. apply andb_true_iff in H. destruct H as [L E].
  apply Nat.eqb_eq in L. apply NoDup_Permutation_bis; [exact the_slots_differ | rewrite L; apply le_n |].
  intros which W. rewrite forallb_forall in E. specialize (E which W). cbv beta in E. apply existsb_exists in E.
  destruct E as (other & H & E). apply same_slot_is_equal in E. subst other. exact H.
Qed.

Section Sorting.
Variable before : slot -> slot -> bool.
Hypothesis total : forall one other, before one other = false -> before other one = true.
Hypothesis onwards : forall one other third, before one other = true -> before other third = true -> before one third = true.

Fixpoint in_line (all : list slot) : Prop :=
  match all with
  | [] => True
  | one :: rest => (forall other, In other rest -> before one other = true) /\ in_line rest
  end.

Lemma insert_permutes : forall one all, Permutation (one :: all) (insert before one all).
Proof.
  intros one all. induction all as [| next rest IH]; cbn; [apply Permutation_refl |].
  destruct (before one next); [apply Permutation_refl |].
  eapply Permutation_trans; [apply perm_swap | apply perm_skip; exact IH].
Qed.

Lemma best_first_permutes : forall all, Permutation all (best_first before all).
Proof.
  intros all. induction all as [| one rest IH]; cbn; [apply Permutation_refl |].
  eapply Permutation_trans; [apply perm_skip; exact IH | apply insert_permutes].
Qed.

Lemma insert_keeps_the_line : forall one all, in_line all -> in_line (insert before one all).
Proof.
  intros one all. induction all as [| next rest IH]; cbn; intros L.
  - split; [intros other [] | exact Logic.I].
  - destruct L as [F L]. destruct (before one next) eqn:B; cbn.
    + split; [| split; assumption]. intros other [<- | H]; [exact B |]. exact (onwards _ _ _ B (F _ H)).
    + split; [| apply IH; exact L]. intros other H.
      assert (G : In other (one :: rest)).
      { eapply Permutation_in; [apply Permutation_sym; apply insert_permutes | exact H]. }
      destruct G as [<- | G]; [apply total; exact B | apply F; exact G].
Qed.

Lemma best_first_is_in_line : forall all, in_line (best_first before all).
Proof.
  intros all. induction all as [| one rest IH]; cbn; [exact Logic.I |]. apply insert_keeps_the_line. exact IH.
Qed.

Lemma the_front_stands_before_the_rest : forall all count one other,
  in_line all -> In one (firstn count all) -> In other all -> ~ In other (firstn count all) -> before one other = true.
Proof.
  intros all. induction all as [| first rest IH]; intros count one other L H K N; [destruct K |].
  destruct count as [| count]; [destruct H |]. cbn in L, H, K, N. destruct L as [F L].
  destruct K as [K | K]; [exfalso; apply N; left; exact K |].
  destruct H as [<- | H]; [apply F; exact K |].
  apply (IH count); try assumption. intros G. apply N. right. exact G.
Qed.
End Sorting.

Lemma standing_before : forall first orders one other,
  stands_before first orders one other = true <->
  places one orders < places other orders
  \/ (places one orders = places other orders /\ place one first <= place other first).
Proof.
  intros first orders one other. unfold stands_before.
  rewrite orb_true_iff, andb_true_iff, Nat.ltb_lt, Nat.eqb_eq, Nat.leb_le. split; intros H; exact H.
Qed.

(** Two different ideas are kept. None that was left out stands higher than one
    of them, and where both rankings come to the same, the first decides. *)
Theorem the_two_that_stand_highest_are_kept : forall (idea ranking why : Type) (order_of : ranking -> list slot)
    (now : state idea ranking why) kept first rest,
  reaches order_of now -> next_of order_of now = Keep kept ->
  forallb (fun which => has_come (idea_at now which)) slots = true ->
  map order_of (rankings now) = first :: rest ->
  length kept = most_kept /\ NoDup kept
  /\ forall one other, In one kept -> ~ In other kept ->
     places one (first :: rest) < places other (first :: rest)
     \/ (places one (first :: rest) = places other (first :: rest) /\ place one first <= place other first).
Proof.
  intros idea ranking why order_of now kept first rest R N All E.
  apply what_next_keeps in N. destruct N as [_ [[F _] | (_ & _ & K)]]; [rewrite All in F; discriminate F |].
  unfold highest in K. rewrite E in K. cbv beta iota in K. subst kept.
  assert (Full : places_all first = true).
  { apply every_page_is_sound in R. destruct R as [_ Ranked].
    assert (H : In first (map order_of (rankings now))) by (rewrite E; left; reflexivity).
    apply in_map_iff in H. destruct H as (given & <- & H). unfold rankings in H. apply in_app_iff in H.
    unfold given_by in H. destruct H as [H | H].
    - destruct (Ranked Forwards) as [_ Good _]. cbn [ranking_at] in Good.
      destruct (came (forwards now)) as [what |]; [| destruct H]. destruct H as [<- | []]. apply Good. reflexivity.
    - destruct (Ranked Backwards) as [_ Good _]. cbn [ranking_at] in Good.
      destruct (came (backwards now)) as [what |]; [| destruct H]. destruct H as [<- | []]. apply Good. reflexivity. }
  set (before := stands_before first (first :: rest)).
  assert (P : Permutation slots (best_first before first)).
  { eapply Permutation_trans; [apply a_full_order_has_each_once; exact Full | apply best_first_permutes]. }
  assert (Line : in_line before (best_first before first)).
  { apply best_first_is_in_line; unfold before.
    - intros one other H. apply standing_before. apply not_true_iff_false in H. rewrite standing_before in H. lia.
    - intros one other third H G. apply standing_before in H, G. apply standing_before. lia. }
  split; [| split].
  - apply Permutation_length in P. rewrite length_firstn, <- P. reflexivity.
  - apply NoDup_app_remove_r with (l' := skipn most_kept (best_first before first)). rewrite firstn_skipn.
    eapply Permutation_NoDup; [exact P | exact the_slots_differ].
  - intros one other H G. apply standing_before. change (before one other = true).
    apply (the_front_stands_before_the_rest before (best_first before first) most_kept); try assumption.
    eapply Permutation_in; [exact P | apply every_slot_is_listed].
Qed.

(** ---- What an idea rests on ---- *)

Theorem an_idea_rests_on_facts_of_the_sheet : forall (fact : Type) (same : fact -> fact -> bool) sheet named,
  unknown_fact same sheet named = None ->
  forall one, In one named -> exists other, In other sheet /\ same one other = true.
Proof.
  intros fact same sheet named. unfold unknown_fact. induction named as [| first rest IH]; cbn; intros H one N; [destruct N |].
  destruct (existsb (same first) sheet) eqn:E; cbn in H; [| discriminate H].
  destruct N as [<- | N]; [apply existsb_exists in E; exact E | exact (IH H one N)].
Qed.

(** ---- Lots ---- *)

Lemma pull_loses_nothing : forall (thing : Type) place (first : thing) others one left,
  pull place first others = (one, left) -> Permutation (first :: others) (one :: left).
Proof.
  intros thing place. induction place as [| before IH]; intros first others one left E; cbn in E.
  - injection E as <- <-. apply Permutation_refl.
  - destruct others as [| next rest]; [injection E as <- <-; apply Permutation_refl |].
    destruct (pull before next rest) as [found remains] eqn:P. injection E as <- <-. apply IH in P.
    eapply Permutation_trans; [apply perm_skip; exact P | apply perm_swap].
Qed.

Lemma draw_takes_from_the_pool : forall (thing : Type) roll wanted turn (pool : list thing),
  exists left, Permutation pool (draw roll turn wanted pool ++ left)
               /\ length (draw roll turn wanted pool) = Nat.min wanted (length pool).
Proof.
  intros thing roll wanted. induction wanted as [| more IH]; intros turn pool.
  - exists pool. split; [apply Permutation_refl | reflexivity].
  - destruct pool as [| first others]; [exists []; split; [apply Permutation_refl | reflexivity] |].
    cbn [draw]. match goal with |- context [pull ?lot first others] => destruct (pull lot first others) as [one left] eqn:P end.
    apply pull_loses_nothing in P. destruct (IH (S turn) left) as (remains & Q & L). exists remains. split.
    + eapply Permutation_trans; [exact P |]. cbn [app]. apply perm_skip. exact Q.
    + apply Permutation_length in P. cbn [length] in *. rewrite L. lia.
Qed.

Theorem each_judge_reads_all_three : forall roll which, Permutation slots (reading_order roll which).
Proof.
  intros roll which. unfold reading_order. cbv zeta.
  destruct (draw_takes_from_the_pool _ roll (length slots) 0 slots) as (left & P & L).
  assert (E : left = []).
  { apply Permutation_length in P. rewrite length_app, L in P. apply length_zero_iff_nil. cbn in P. lia. }
  subst left. rewrite app_nil_r in P. destruct which; [exact P |].
  eapply Permutation_trans; [exact P | apply Permutation_rev].
Qed.

Theorem the_second_judge_reads_them_backwards : forall roll,
  reading_order roll Backwards = rev (reading_order roll Forwards).
Proof. intros roll. reflexivity. Qed.

Lemma sorting_out_loses_nothing : forall (thing : Type) (suits : thing -> bool) all,
  Permutation all (filter suits all ++ filter (fun one => negb (suits one)) all).
Proof.
  intros thing suits all. induction all as [| one rest IH]; cbn; [apply Permutation_refl |].
  destruct (suits one); cbn; [apply perm_skip; exact IH | apply Permutation_cons_app; exact IH].
Qed.

Lemma a_hand_is_of_the_ways : forall (way : Type) roll suits (ways : list way),
  (exists left, Permutation ways (hand roll suits ways ++ left))
  /\ length (hand roll suits ways) = Nat.min 3 (length ways).
Proof.
  intros way roll suits ways. unfold hand. cbv zeta.
  destruct (draw_takes_from_the_pool _ roll (length slots) 0 (filter suits ways)) as (l1 & P1 & L1).
  set (suited := draw roll 0 (length slots) (filter suits ways)) in *.
  destruct (draw_takes_from_the_pool _ roll (length slots - length suited) 0 (filter (fun one => negb (suits one)) ways))
    as (l2 & P2 & L2).
  set (others := draw roll 0 (length slots - length suited) (filter (fun one => negb (suits one)) ways)) in *.
  clearbody others. clearbody suited.
  pose proof (sorting_out_loses_nothing _ suits ways) as P. split.
  - exists (l1 ++ l2). eapply Permutation_trans; [exact P |].
    eapply Permutation_trans; [apply Permutation_app; [exact P1 | exact P2] |].
    rewrite <- !app_assoc. apply Permutation_app_head. rewrite !app_assoc. apply Permutation_app_tail.
    apply Permutation_app_comm.
  - apply Permutation_length in P. rewrite length_app in P. rewrite length_app, L2.
    assert (Three : length slots = 3) by reflexivity. lia.
Qed.

Lemma the_hand_is_dealt_whole : forall (way : Type) roll suits (ways : list way),
  map snd (deal roll suits ways) = hand roll suits ways.
Proof.
  intros way roll suits ways. destruct (a_hand_is_of_the_ways _ roll suits ways) as [_ L]. unfold deal.
  destruct (hand roll suits ways) as [| a [| b [| c [| d rest]]]]; try reflexivity. cbn [length] in L. lia.
Qed.

Theorem every_idea_has_a_way : forall (way : Type) roll suits (ways : list way),
  3 <= length ways -> map fst (deal roll suits ways) = slots.
Proof.
  intros way roll suits ways Enough. destruct (a_hand_is_of_the_ways _ roll suits ways) as [_ L]. unfold deal.
  destruct (hand roll suits ways) as [| a [| b [| c [| d rest]]]]; cbn [length] in L; try lia. reflexivity.
Qed.

Theorem no_two_ideas_have_the_same_way : forall (way : Type) roll suits (ways : list way),
  NoDup ways -> NoDup (map snd (deal roll suits ways)).
Proof.
  intros way roll suits ways D. rewrite the_hand_is_dealt_whole.
  destruct (a_hand_is_of_the_ways _ roll suits ways) as [(left & P) _].
  apply NoDup_app_remove_r with (l' := left). eapply Permutation_NoDup; [exact P | exact D].
Qed.

(** A way that does not suit the question is dealt only when every one that
    does is dealt as well. *)
Theorem the_ways_that_suit_go_first : forall (way : Type) roll suits (ways : list way) other one,
  In other (map snd (deal roll suits ways)) -> suits other = false ->
  In one ways -> suits one = true -> In one (map snd (deal roll suits ways)).
Proof.
  intros way roll suits ways other one H U W T. rewrite the_hand_is_dealt_whole in H |- *.
  unfold hand in H |- *. cbv zeta in H |- *.
  destruct (draw_takes_from_the_pool _ roll (length slots) 0 (filter suits ways)) as (l1 & P1 & L1).
  set (suited := draw roll 0 (length slots) (filter suits ways)) in *.
  destruct (draw_takes_from_the_pool _ roll (length slots - length suited) 0 (filter (fun one => negb (suits one)) ways))
    as (l2 & _ & L2).
  set (others := draw roll 0 (length slots - length suited) (filter (fun one => negb (suits one)) ways)) in *.
  clearbody others. clearbody suited.
  apply in_app_iff. left. apply in_app_iff in H. destruct H as [H | H].
  - exfalso. assert (G : In other (filter suits ways)).
    { eapply Permutation_in; [apply Permutation_sym; exact P1 |]. apply in_app_iff. left. exact H. }
    apply filter_In in G. destruct G as [_ G]. rewrite U in G. discriminate G.
  - assert (Some_others : 0 < length others) by (destruct others; [destruct H | cbn; lia]).
    assert (E : l1 = []).
    { apply length_zero_iff_nil. apply Permutation_length in P1. rewrite length_app in P1. lia. }
    subst l1. rewrite app_nil_r in P1. eapply Permutation_in; [exact P1 |]. apply filter_In. split; assumption.
Qed.
