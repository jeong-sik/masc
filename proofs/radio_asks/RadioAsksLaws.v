(** What a radio station remembers between its questions to music services.

    An answer is kept for some time, so that the same question is not asked
    again at once. A service gives a token for a login, or turns the login
    away. Instants and lengths are whole parts of a second. *)

From Stdlib Require Import String List Bool Arith Lia.
Import ListNotations.

(** ---- Answers ---- *)

Record kept (answer : Type) := {
  kp_question : string;
  kp_answer : answer;
  kp_until : nat
}.

Arguments kp_question {answer} _.
Arguments kp_answer {answer} _.
Arguments kp_until {answer} _.
Arguments Build_kept {answer} _ _ _.

Definition is_to {answer : Type} (question : string) (k : kept answer)
  : bool :=
  String.eqb question (kp_question k).

Definition fresh {answer : Type} (now : nat) (k : kept answer) : bool :=
  now <? kp_until k.

Definition recalled {answer : Type} (now : nat) (question : string)
  (memory : list (kept answer)) : option answer :=
  match find (fun k => is_to question k && fresh now k) memory with
  | Some k => Some (kp_answer k)
  | None => None
  end.

Fixpoint all_but_last {A : Type} (l : list A) : list A :=
  match l with
  | [] => []
  | x :: rest =>
    match rest with
    | [] => []
    | _ :: _ => x :: all_but_last rest
    end
  end.

(** What stays when this question gets another answer. *)
Definition others {answer : Type} (now : nat) (question : string)
  (memory : list (kept answer)) : list (kept answer) :=
  filter (fun k => fresh now k && negb (is_to question k)) memory.

Definition with_a_place {A : Type} (most : nat) (l : list A) : list A :=
  if length l <? most then l else all_but_last l.

(** The newest answer comes first. When there is no place, the oldest goes. *)
Definition with_answer {answer : Type} (most now : nat) (question : string)
  (a : answer) (ends : nat) (memory : list (kept answer))
  : list (kept answer) :=
  {| kp_question := question; kp_answer := a; kp_until := ends |}
    :: with_a_place most (others now question memory).

(** ---- Logins ---- *)

(** What a service said the last time that it was asked for a token. *)
Inductive said (login : Type) :=
| Gave (asked : login) (token : string) (ends : nat)
| Turned_away (asked : login) (ends : nat).

Arguments Gave {login} _ _ _.
Arguments Turned_away {login} _ _.

Inductive step :=
| Use (token : string)
| Ask
| Wait.

(** [same] says whether two logins are the same. *)
Definition next {login : Type} (same : login -> login -> bool) (now : nat)
  (mine : login) (last : option (said login)) : step :=
  match last with
  | Some (Gave asked token ends) =>
    if same asked mine && (now <? ends) then Use token else Ask
  | Some (Turned_away asked ends) =>
    if same asked mine && (now <? ends) then Wait else Ask
  | None => Ask
  end.

(** How long a token is used that lasts [told]: until a little before its end,
    but at least so long that the service is not asked all the time. *)
Definition used_for (early least most told : nat) : nat :=
  Nat.max least (Nat.min (told - early) most).

(** The service did not take this token any more. *)
Definition without_token {login : Type} (token : string)
  (last : option (said login)) : option (said login) :=
  match last with
  | Some (Gave asked held ends) =>
    if String.eqb held token then None else Some (Gave asked held ends)
  | Some (Turned_away asked ends) => Some (Turned_away asked ends)
  | None => None
  end.

(** ---- Theorems about answers ---- *)

Lemma is_to_iff : forall {answer : Type} (question : string) (k : kept answer),
  is_to question k = true <-> kp_question k = question.
Proof.
  intros answer question k. unfold is_to. rewrite String.eqb_eq.
  split; intros H; symmetry; exact H.
Qed.

Theorem an_answer_is_to_the_same_question_and_not_too_old :
  forall (answer : Type) now question (memory : list (kept answer)) a,
    recalled now question memory = Some a ->
    exists k, In k memory /\ kp_question k = question
              /\ now < kp_until k /\ kp_answer k = a.
Proof.
  intros answer now question memory a H. unfold recalled in H.
  destruct (find (fun k => is_to question k && fresh now k) memory)
    as [k |] eqn:E; [| discriminate H].
  injection H as H. apply find_some in E. destruct E as [I E].
  cbv beta in E. apply andb_true_iff in E. destruct E as [Q F].
  exists k. split; [exact I |]. split; [apply is_to_iff; exact Q |].
  split; [apply Nat.ltb_lt; exact F | exact H].
Qed.

Lemma all_but_last_has_no_others : forall {A : Type} (l : list A) x,
  In x (all_but_last l) -> In x l.
Proof.
  intros A l x. induction l as [| y rest IH]; intros I; [exact I |].
  destruct rest as [| z rest]; [destruct I |].
  change (In x (y :: all_but_last (z :: rest))) in I.
  destruct I as [E | I]; [left; exact E | right; exact (IH I)].
Qed.

Lemma all_but_last_is_shorter : forall {A : Type} (y : A) rest,
  length (all_but_last (y :: rest)) = length rest.
Proof.
  intros A y rest. revert y.
  induction rest as [| z rest IH]; intros y; [reflexivity |].
  change (S (length (all_but_last (z :: rest))) = S (length rest)).
  rewrite (IH z). reflexivity.
Qed.

Lemma others_iff :
  forall {answer : Type} now question (memory : list (kept answer)) k,
    In k (others now question memory)
    <-> In k memory /\ now < kp_until k /\ kp_question k <> question.
Proof.
  intros answer now question memory k. unfold others.
  rewrite filter_In. cbv beta. rewrite andb_true_iff, negb_true_iff.
  unfold fresh. rewrite Nat.ltb_lt.
  split; intros [I [F D]]; (split; [exact I |]); (split; [exact F |]).
  - intros E. apply is_to_iff in E. rewrite E in D. discriminate D.
  - destruct (is_to question k) eqn:E; [| reflexivity].
    apply is_to_iff in E. destruct (D E).
Qed.

Lemma with_a_place_has_no_others : forall {A : Type} most (l : list A) x,
  In x (with_a_place most l) -> In x l.
Proof.
  intros A most l x. unfold with_a_place.
  destruct (length l <? most); [intros I; exact I |].
  exact (all_but_last_has_no_others l x).
Qed.

Lemma recalled_from :
  forall {answer : Type} now question (k : kept answer) memory,
    recalled now question (k :: memory)
    = if is_to question k && fresh now k then Some (kp_answer k)
      else recalled now question memory.
Proof.
  intros answer now question k memory. unfold recalled. cbn [find].
  destruct (is_to question k && fresh now k); reflexivity.
Qed.

Theorem the_last_answer_is_the_one_that_is_recalled :
  forall (answer : Type) most now later question a ends
         (memory : list (kept answer)),
    recalled later question (with_answer most now question a ends memory)
    = if later <? ends then Some a else None.
Proof.
  intros answer most now later question a ends memory.
  unfold with_answer. rewrite recalled_from.
  assert (T : is_to question {| kp_question := question; kp_answer := a;
                                kp_until := ends |} = true)
    by (apply is_to_iff; reflexivity).
  assert (N : recalled later question
                (with_a_place most (others now question memory)) = None).
  { destruct (recalled later question
                (with_a_place most (others now question memory)))
      as [b |] eqn:R; [| reflexivity].
    apply an_answer_is_to_the_same_question_and_not_too_old in R.
    destruct R as [k [I [Q _]]].
    apply with_a_place_has_no_others in I. apply others_iff in I.
    destruct I as [_ [_ D]]. destruct (D Q). }
  rewrite T, N. reflexivity.
Qed.

Theorem no_other_answer_is_changed :
  forall (answer : Type) most now question a ends
         (memory : list (kept answer)) k,
    In k (with_answer most now question a ends memory) ->
    kp_question k <> question -> In k memory.
Proof.
  intros answer most now question a ends memory k I D.
  unfold with_answer in I. destruct I as [E | I].
  - destruct D. rewrite <- E. reflexivity.
  - apply with_a_place_has_no_others in I. apply others_iff in I.
    destruct I as [I _]. exact I.
Qed.

Lemma others_are_no_more :
  forall {answer : Type} now question (memory : list (kept answer)),
    length (others now question memory) <= length memory.
Proof.
  intros answer now question memory. unfold others. apply filter_length_le.
Qed.

Theorem while_there_is_a_place_no_answer_goes :
  forall (answer : Type) most now question a ends
         (memory : list (kept answer)) k,
    length memory < most ->
    In k memory -> now < kp_until k -> kp_question k <> question ->
    In k (with_answer most now question a ends memory).
Proof.
  intros answer most now question a ends memory k L I F D.
  pose proof (others_are_no_more now question memory) as M.
  assert (R : (length (others now question memory) <? most) = true)
    by (apply Nat.ltb_lt; lia).
  unfold with_answer, with_a_place. rewrite R. cbv iota. right.
  apply others_iff.
  split; [exact I |]. split; [exact F | exact D].
Qed.

Theorem no_more_answers_than_places :
  forall (answer : Type) most now question a ends
         (memory : list (kept answer)),
    0 < most -> length memory <= most ->
    length (with_answer most now question a ends memory) <= most.
Proof.
  intros answer most now question a ends memory P L.
  pose proof (others_are_no_more now question memory) as M.
  unfold with_answer, with_a_place. cbn [length].
  revert M. generalize (others now question memory) as l. intros l M.
  destruct (Nat.ltb_spec0 (length l) most) as [R | R]; cbv iota; [lia |].
  destruct l as [| y rest]; [cbn [length] in R; lia |].
  rewrite all_but_last_is_shorter. cbn [length] in M. lia.
Qed.

(** ---- Theorems about logins ---- *)

Theorem a_token_is_used_only_for_its_login_and_in_its_time :
  forall (login : Type) (same : login -> login -> bool) now mine last token,
    next same now mine last = Use token ->
    exists asked ends, last = Some (Gave asked token ends)
                       /\ same asked mine = true /\ now < ends.
Proof.
  intros login same now mine last token H. unfold next in H.
  destruct last as [[asked held ends | asked ends] |];
    cbv beta iota in H; [| | discriminate H].
  - destruct (same asked mine) eqn:M; cbn [andb] in H; [| discriminate H].
    destruct (now <? ends) eqn:T; [| discriminate H].
    injection H as H. subst held. exists asked, ends.
    split; [reflexivity |]. split; [exact M |].
    apply Nat.ltb_lt. exact T.
  - destruct (same asked mine && (now <? ends)); discriminate H.
Qed.

Theorem a_login_that_was_turned_away_waits :
  forall (login : Type) (same : login -> login -> bool) now mine asked ends,
    next same now mine (Some (Turned_away asked ends)) = Wait
    <-> same asked mine = true /\ now < ends.
Proof.
  intros login same now mine asked ends. unfold next. cbv beta iota.
  destruct (same asked mine); cbn [andb];
    [| split; [intros H; discriminate H | intros [H _]; discriminate H]].
  destruct (Nat.ltb_spec0 now ends) as [T | T].
  - split; [intros _; split; [reflexivity | exact T] |].
    intros _. reflexivity.
  - split; [intros H; discriminate H |]. intros [_ H]. destruct (T H).
Qed.

Definition login_of {login : Type} (last : said login) : login :=
  match last with
  | Gave asked _ _ => asked
  | Turned_away asked _ => asked
  end.

Theorem another_login_is_asked_for_at_once :
  forall (login : Type) (same : login -> login -> bool) now mine
         (last : said login),
    same (login_of last) mine = false -> next same now mine (Some last) = Ask.
Proof.
  intros login same now mine last H. unfold next.
  destruct last as [asked token ends | asked ends];
    unfold login_of in H; cbv beta iota in H |- *; rewrite H; reflexivity.
Qed.

Theorem a_token_that_was_not_taken_is_not_used_again :
  forall (login : Type) (same : login -> login -> bool) now mine last token,
    next same now mine (without_token token last) <> Use token.
Proof.
  intros login same now mine last token H.
  apply a_token_is_used_only_for_its_login_and_in_its_time in H.
  destruct H as [asked [ends [H _]]]. unfold without_token in H.
  destruct last as [[other held stop | other stop] |];
    cbv beta iota in H; [| discriminate H | discriminate H].
  destruct (String.eqb held token) eqn:E; [discriminate H |].
  injection H as A T L. rewrite T, String.eqb_refl in E. discriminate E.
Qed.

Theorem a_token_is_given_up_before_its_end :
  forall early least most told,
    early + least <= told -> used_for early least most told + early <= told.
Proof.
  intros early least most told H. unfold used_for. lia.
Qed.

Theorem a_service_is_not_asked_all_the_time :
  forall early least most told, least <= used_for early least most told.
Proof.
  intros early least most told. unfold used_for. lia.
Qed.
