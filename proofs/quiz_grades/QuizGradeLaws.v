(** The grade of one answer in the operator quiz.

    The operator answers a question by choosing, by writing, or by leaving it
    out. A choice is graded by the key. What was written is graded by a model
    that the worker asks through the host, and the operator may object to any
    grade. The host can refuse or lose a request, so each request ends in a
    judgment or in a recorded failure, or it still waits.

    The worker keeps one line in its log for every request, judgment, failure
    and objection. The lines of one question are given here newest first. *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** ---- What an answer is worth ---- *)

Inductive verdict := Correct | Incorrect | Skipped | Awaiting_judgment | Void.

Inductive response (id : Type) :=
  | Chose (ids : list id)
  | Wrote
  | Left_out.
Arguments Chose {id}. Arguments Wrote {id}. Arguments Left_out {id}.

Inductive key (id : Type) :=
  | Choices (ids : list id)
  | Points.  (** What a written answer must say. There is nothing to choose. *)
Arguments Choices {id}. Arguments Points {id}.

Definition all_in {id : Type} (same : id -> id -> bool) (these those : list id) : bool :=
  forallb (fun one => existsb (same one) those) these.

Definition same_choices {id : Type} (same : id -> id -> bool) (chosen right : list id) : bool :=
  all_in same chosen right && all_in same right chosen.

Inductive worth :=
  | Worth (what : verdict)
  | No_choices.  (** It chose on a question that has none. *)

Definition by_key {id : Type} (same : id -> id -> bool) (answer : response id) (right : key id) : worth :=
  match answer with
  | Chose chosen =>
    match right with
    | Choices ids => Worth (if same_choices same chosen ids then Correct else Incorrect)
    | Points => No_choices
    end
  | Wrote => Worth Awaiting_judgment
  | Left_out => Worth Skipped
  end.

(** ---- The lines about one question's grade ---- *)

Inductive judgment := Right | Wrong | Not_counted.

Definition judged (how : judgment) : verdict :=
  match how with Right => Correct | Wrong => Incorrect | Not_counted => Void end.

Inductive line (request : Type) :=
  | Asked_for (which : request)
  | Judged (which : request) (how : judgment)
  | Could_not (which : request)  (** The request ended without a judgment. *)
  | Objected.
Arguments Asked_for {request}. Arguments Judged {request}.
Arguments Could_not {request}. Arguments Objected {request}.

Fixpoint last_judgment {request : Type} (lines : list (line request)) : option judgment :=
  match lines with
  | [] => None
  | Judged _ how :: _ => Some how
  | Asked_for _ :: older => last_judgment older
  | Could_not _ :: older => last_judgment older
  | Objected :: older => last_judgment older
  end.

Definition worth_of {id request : Type} (same : id -> id -> bool) (answer : response id) (right : key id)
    (lines : list (line request)) : worth :=
  match last_judgment lines with
  | Some how => Worth (judged how)
  | None => by_key same answer right
  end.

(** Where the grading stands, for the row that the operator sees. *)
Inductive standing (request : Type) :=
  | Nothing_asked
  | Waits_for (which : request)
  | Failed_for (which : request)
  | Settled
  | Only_objected.
Arguments Nothing_asked {request}. Arguments Waits_for {request}. Arguments Failed_for {request}.
Arguments Settled {request}. Arguments Only_objected {request}.

Definition standing_of {request : Type} (lines : list (line request)) : standing request :=
  match lines with
  | [] => Nothing_asked
  | Asked_for which :: _ => Waits_for which
  | Judged _ _ :: _ => Settled
  | Could_not which :: _ => Failed_for which
  | Objected :: _ => Only_objected
  end.

(** ---- Which line may be written next ---- *)

Inductive ruling (request : Type) :=
  | Write_it
  | While_one_waits (which : request)
  | Not_the_waiting_one
  | Twice.
Arguments Write_it {request}. Arguments While_one_waits {request}.
Arguments Not_the_waiting_one {request}. Arguments Twice {request}.

(** [used]: a request of this name, or an objection of the same action, is
    already in the log, whatever question it was about. *)
Definition may_follow {request : Type} (same : request -> request -> bool) (used : bool)
    (lines : list (line request)) (next : line request) : ruling request :=
  match next with
  | Asked_for _ | Objected =>
    match standing_of lines with
    | Waits_for which => While_one_waits which
    | Nothing_asked | Failed_for _ | Settled | Only_objected => if used then Twice else Write_it
    end
  | Judged which _ | Could_not which =>
    match standing_of lines with
    | Waits_for asked => if same asked which then Write_it else Not_the_waiting_one
    | Nothing_asked | Failed_for _ | Settled | Only_objected => Not_the_waiting_one
    end
  end.

(** Whether a grade is asked for now: when the answer arrives, with no line
    yet, and again whenever the operator starts another quiz. *)
Definition wants_a_grade {id request : Type} (answer : response id) (lines : list (line request)) : bool :=
  match standing_of lines with
  | Failed_for _ => true
  | Nothing_asked => match answer with Wrote => true | Chose _ => false | Left_out => false end
  | Waits_for _ => false
  | Settled => false
  | Only_objected => false
  end.

(** A request that is larger than the host takes ends at once. *)
Inductive asked := It_waits | It_failed.
Definition once_asked (fits : bool) : asked := if fits then It_waits else It_failed.

Inductive objection (request : Type) :=
  | Take_it
  | Not_answered
  | After (which : request).  (** A grade is on its way. Object to that one. *)
Arguments Take_it {request}. Arguments Not_answered {request}. Arguments After {request}.

Definition object_to {request : Type} (answered : bool) (lines : list (line request)) : objection request :=
  if answered then
    match standing_of lines with
    | Waits_for which => After which
    | Nothing_asked | Failed_for _ | Settled | Only_objected => Take_it
    end
  else Not_answered.

(** How many times a judgment replaced a grade that was already there. *)
Definition replaces (before : worth) (now : verdict) : bool :=
  match before, now with
  | Worth Awaiting_judgment, _ => false
  | No_choices, _ => false
  | Worth Correct, Correct => false
  | Worth Incorrect, Incorrect => false
  | Worth Skipped, Skipped => false
  | Worth Void, Void => false
  | Worth _, _ => true
  end.

Fixpoint replaced {id request : Type} (same : id -> id -> bool) (answer : response id) (right : key id)
    (lines : list (line request)) : nat :=
  match lines with
  | [] => 0
  | Judged _ how :: older =>
    if replaces (worth_of same answer right older) (judged how)
    then S (replaced same answer right older)
    else replaced same answer right older
  | Asked_for _ :: older => replaced same answer right older
  | Could_not _ :: older => replaced same answer right older
  | Objected :: older => replaced same answer right older
  end.

(** ---- One thing to learn, over all quizzes ---- *)

Definition missed (what : verdict) : bool :=
  match what with
  | Incorrect | Skipped => true
  | Correct | Awaiting_judgment | Void => false
  end.

(** Whether it is part of the score. *)
Definition graded (what : verdict) : bool :=
  match what with
  | Correct | Incorrect | Skipped => true
  | Awaiting_judgment | Void => false
  end.

(** A voided question was not a try. *)
Definition is_a_try (what : verdict) : bool :=
  match what with
  | Void => false
  | Correct | Incorrect | Skipped | Awaiting_judgment => true
  end.

(** The tries, newest first. *)
Definition owed (tries : list verdict) : bool :=
  match tries with
  | latest :: _ => missed latest
  | [] => false
  end.

Fixpoint streak (tries : list verdict) : nat :=
  match tries with
  | Correct :: older => S (streak older)
  | Incorrect :: _ | Skipped :: _ | Awaiting_judgment :: _ | Void :: _ => 0
  | [] => 0
  end.

(** ---- The log that the worker writes ---- *)

(** One request, newest line first. *)
Definition asking {request : Type} (fits : bool) (which : request) : list (line request) :=
  match once_asked fits with
  | It_waits => [Asked_for which]
  | It_failed => [Could_not which; Asked_for which]
  end.

(** Everything the worker writes about one answer. An objection and its request
    are one write, and so are an answer and its first request. *)
Inductive history {id request : Type} (same : request -> request -> bool) (answer : response id)
    : list (line request) -> Prop :=
  | It_arrived : forall fits which,
      history same answer (if wants_a_grade answer (@nil (line request)) then asking fits which else [])
  | A_judgment : forall lines which how,
      history same answer lines -> may_follow same false lines (Judged which how) = Write_it ->
      history same answer (Judged which how :: lines)
  | A_failure : forall lines which,
      history same answer lines -> may_follow same false lines (Could_not which) = Write_it ->
      history same answer (Could_not which :: lines)
  | Another_quiz : forall lines fits which,
      history same answer lines -> wants_a_grade answer lines = true ->
      history same answer (asking fits which ++ lines)
  | An_objection : forall lines fits which,
      history same answer lines -> object_to true lines = Take_it ->
      history same answer (asking fits which ++ Objected :: lines).

(** Any log at all in which every line was allowed. *)
Definition is_request {request : Type} (same : request -> request -> bool) (which : request) (one : line request) : bool :=
  match one with Asked_for this => same this which | Judged _ _ | Could_not _ | Objected => false end.
Definition is_result {request : Type} (same : request -> request -> bool) (which : request) (one : line request) : bool :=
  match one with Judged this _ | Could_not this => same this which | Asked_for _ | Objected => false end.
Definition how_many {request : Type} (is : line request -> bool) (lines : list (line request)) : nat :=
  length (filter is lines).
Definition was_used {request : Type} (same : request -> request -> bool) (lines : list (line request))
    (next : line request) : bool :=
  match next with
  | Asked_for which => existsb (is_request same which) lines
  | Judged _ _ | Could_not _ | Objected => false
  end.

Inductive allowed {request : Type} (same : request -> request -> bool) : list (line request) -> Prop :=
  | Nothing_written : allowed same []
  | One_more : forall lines next,
      allowed same lines -> may_follow same (was_used same lines next) lines next = Write_it ->
      allowed same (next :: lines).

(** ---- What the operator can count on ---- *)

Lemma all_in_spec : forall (id : Type) (same : id -> id -> bool),
  (forall a b, same a b = true <-> a = b) ->
  forall these those, all_in same these those = true <-> (forall one, In one these -> In one those).
Proof.
  intros id same E these those. unfold all_in. rewrite forallb_forall. split; intros H one Hin.
  - specialize (H one Hin). apply existsb_exists in H. destruct H as (other & Hother & Same).
    apply E in Same. subst other. exact Hother.
  - apply existsb_exists. exists one. split; [apply H; exact Hin | apply E; reflexivity].
Qed.

(** A choice is right exactly when it names the choices of the key, in any
    order, and naming one twice does no harm. Every other choice is wrong. *)
Theorem a_choice_counts_in_any_order :
  forall (id : Type) (same : id -> id -> bool), (forall a b, same a b = true <-> a = b) ->
  forall chosen right,
    (by_key same (Chose chosen) (Choices right) = Worth Correct
       <-> (forall one, In one chosen <-> In one right))
    /\ (by_key same (Chose chosen) (Choices right) = Worth Correct
        \/ by_key same (Chose chosen) (Choices right) = Worth Incorrect).
Proof.
  intros id same E chosen right. unfold by_key, same_choices. split.
  - split.
    + destruct (all_in same chosen right) eqn:A; [|cbn; discriminate].
      destruct (all_in same right chosen) eqn:B; [|cbn; discriminate]. intros _ one.
      pose proof (proj1 (all_in_spec id same E chosen right) A) as HA.
      pose proof (proj1 (all_in_spec id same E right chosen) B) as HB.
      split; [apply HA | apply HB].
    + intros H.
      rewrite (proj2 (all_in_spec id same E chosen right)) by (intros one; apply H).
      rewrite (proj2 (all_in_spec id same E right chosen)) by (intros one; apply H).
      reflexivity.
  - destruct (all_in same chosen right && all_in same right chosen); [left|right]; reflexivity.
Qed.

Lemma asking_stands : forall (request : Type) fits (which : request) older,
  (standing_of (asking fits which ++ older) = Waits_for which
   \/ standing_of (asking fits which ++ older) = Failed_for which)
  /\ last_judgment (asking fits which ++ older) = last_judgment older.
Proof. intros request [|] which older; cbn; split; auto. Qed.

Lemma written_is_followed : forall (id request : Type) (same : request -> request -> bool) lines,
  history same (@Wrote id) lines ->
  (exists which, standing_of lines = Waits_for which)
  \/ (exists which, standing_of lines = Failed_for which)
  \/ (exists how, last_judgment lines = Some how).
Proof.
  intros id request same lines H.
  destruct H as [fits which | lines which how H M | lines which H M | lines fits which H W | lines fits which H W].
  - cbn [wants_a_grade standing_of]. rewrite <- (app_nil_r (asking fits which)).
    destruct (asking_stands request fits which []) as ([S|S] & _); rewrite S; eauto.
  - right. right. exists how. reflexivity.
  - right. left. exists which. reflexivity.
  - destruct (asking_stands request fits which lines) as ([S|S] & _); rewrite S; eauto.
  - destruct (asking_stands request fits which (Objected :: lines)) as ([S|S] & _); rewrite S; eauto.
Qed.

(** No answer is lost: each one is graded, or its grade is on its way, or the
    row says that grading failed. *)
Theorem no_answer_is_lost :
  forall (id request : Type) (same_id : id -> id -> bool) (same : request -> request -> bool)
         (answer : response id) right lines what,
    history same answer lines ->
    worth_of same_id answer right lines = Worth what ->
    what <> Awaiting_judgment
    \/ (exists which, standing_of lines = Waits_for which)
    \/ (exists which, standing_of lines = Failed_for which).
Proof.
  intros id request same_id same answer right lines what H E.
  destruct answer as [chosen| |].
  - left. intros ->. unfold worth_of in E.
    destruct (last_judgment lines) as [[| |]|]; cbn [judged] in E; try discriminate E.
    unfold by_key in E. destruct right as [ids|]; [|discriminate E].
    destruct (same_choices same_id chosen ids); discriminate E.
  - destruct (written_is_followed id request same lines H) as [W|[F|(how & J)]]; [auto|auto|].
    left. unfold worth_of in E. rewrite J in E. destruct how; cbn [judged] in E; injection E as <-; discriminate.
  - left. intros ->. unfold worth_of in E.
    destruct (last_judgment lines) as [[| |]|]; cbn [judged by_key] in E; discriminate E.
Qed.

(** A written answer is never called right or wrong without a judgment. *)
Theorem a_written_answer_is_never_guessed :
  forall (id request : Type) (same_id : id -> id -> bool) right (lines : list (line request)) what,
    worth_of same_id (@Wrote id) right lines = Worth what ->
    what <> Awaiting_judgment ->
    exists which how, In (Judged which how) lines /\ what = judged how.
Proof.
  intros id request same_id right lines what E N.
  assert (A : exists how, last_judgment lines = Some how /\ what = judged how).
  { unfold worth_of in E. destruct (last_judgment lines) as [how|].
    - exists how. injection E as <-. split; reflexivity.
    - cbn in E. injection E as <-. destruct (N eq_refl). }
  destruct A as (how & J & ->). clear E N.
  induction lines as [|[which|which this|which|] older IH]; cbn in J.
  - discriminate J.
  - destruct (IH J) as (w & h & Hin & Eq). exists w, h. split; [right; exact Hin | exact Eq].
  - injection J as ->. exists which, how. split; [left; reflexivity | reflexivity].
  - destruct (IH J) as (w & h & Hin & Eq). exists w, h. split; [right; exact Hin | exact Eq].
  - destruct (IH J) as (w & h & Hin & Eq). exists w, h. split; [right; exact Hin | exact Eq].
Qed.

(** Only a judgment changes a grade, and it always does. An objection, a new
    request or a failure leaves the grade that was there. *)
Theorem only_a_judgment_changes_a_grade :
  forall (id request : Type) (same : id -> id -> bool) (answer : response id) right
         (lines : list (line request)) next,
    (forall which how, next = Judged which how ->
       worth_of same answer right (next :: lines) = Worth (judged how))
    /\ ((forall which how, next <> Judged which how) ->
       worth_of same answer right (next :: lines) = worth_of same answer right lines).
Proof.
  intros id request same answer right lines next. split.
  - intros which how ->. reflexivity.
  - intros N. destruct next as [which|which how|which|]; try reflexivity.
    destruct (N which how eq_refl).
Qed.

(** A failed grade is asked for again at the next quiz. One that is on its way,
    or that was judged, is not asked for twice. *)
Theorem a_failed_grade_is_asked_for_again :
  forall (id request : Type) (answer : response id) (lines : list (line request)),
    ((exists which, standing_of lines = Failed_for which) -> wants_a_grade answer lines = true)
    /\ ((exists which, standing_of lines = Waits_for which) -> wants_a_grade answer lines = false)
    /\ (standing_of lines = Settled -> wants_a_grade answer lines = false).
Proof.
  intros id request answer lines. unfold wants_a_grade. repeat split.
  - intros (which & ->). reflexivity.
  - intros (which & ->). reflexivity.
  - intros ->. reflexivity.
Qed.

(** The operator can object to every answer, except while a grade for it is on
    its way. That one would be out of date before it was read. *)
Theorem every_grade_can_be_objected_to :
  forall (request : Type) (lines : list (line request)),
    object_to true lines = Take_it <-> (forall which, standing_of lines <> Waits_for which).
Proof.
  intros request lines. unfold object_to. destruct (standing_of lines) as [|which|which| |];
    split; intros H; try reflexivity; try (intros other; discriminate); try discriminate H.
  destruct (H which eq_refl).
Qed.

Lemma results_and_requests : forall (request : Type) (same : request -> request -> bool),
  (forall a b, same a b = true <-> a = b) ->
  forall lines, allowed same lines ->
  forall which,
    how_many (is_request same which) lines <= 1
    /\ how_many (is_result same which) lines
       + (match standing_of lines with Waits_for this => if same this which then 1 else 0 | _ => 0 end)
       <= how_many (is_request same which) lines.
Proof.
  intros request same E lines H. induction H as [|lines next H IH M]; intros which; [cbn; lia|].
  specialize (IH which). destruct IH as (IH1 & IH2). unfold how_many in *.
  destruct next as [this|this how|this|]; unfold may_follow in M; cbn [was_used] in M;
    cbn [filter is_request is_result standing_of].
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M;
      destruct (existsb (is_request same this) lines) eqn:U; try discriminate M;
      destruct (same this which) eqn:Eq; cbn [length] in IH1, IH2 |- *; try lia;
      apply E in Eq; subst this;
      assert (Z : filter (is_request same which) lines = [])
        by (destruct (filter (is_request same which) lines) as [|one rest] eqn:F; [reflexivity|];
            assert (I : In one (filter (is_request same which) lines)) by (rewrite F; left; reflexivity);
            apply filter_In in I; assert (X : existsb (is_request same which) lines = true)
              by (apply existsb_exists; exists one; exact I);
            rewrite X in U; discriminate U);
      rewrite Z in *; cbn [length] in *; lia.
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M.
    destruct (same w this) eqn:Eq; [|discriminate M]. apply E in Eq. subst w.
    destruct (same this which); cbn [length] in IH1, IH2 |- *; lia.
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M.
    destruct (same w this) eqn:Eq; [|discriminate M]. apply E in Eq. subst w.
    destruct (same this which); cbn [length] in IH1, IH2 |- *; lia.
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M; cbn [length] in IH1, IH2 |- *; lia.
Qed.

(** A request brings one result at most, however often the host delivers it,
    and a result for anything but the waiting request is refused. *)
Theorem a_result_lands_once :
  forall (request : Type) (same : request -> request -> bool), (forall a b, same a b = true <-> a = b) ->
  forall lines, allowed same lines ->
    (forall which, how_many (is_result same which) lines <= 1)
    /\ (forall used which how, may_follow same used lines (Judged which how) = Write_it ->
          standing_of lines = Waits_for which)
    /\ (forall used which, may_follow same used lines (Could_not which) = Write_it ->
          standing_of lines = Waits_for which).
Proof.
  intros request same E lines H.
  assert (L : forall which, match standing_of lines with
      | Waits_for asked => if same asked which then @Write_it request else Not_the_waiting_one
      | Nothing_asked | Failed_for _ | Settled | Only_objected => Not_the_waiting_one end = Write_it ->
      standing_of lines = Waits_for which).
  { intros which M. destruct (standing_of lines) as [|w|w| |]; try discriminate M.
    destruct (same w which) eqn:Eq; [|discriminate M]. apply E in Eq. rewrite Eq. reflexivity. }
  repeat split.
  - intros which. pose proof (results_and_requests request same E lines H which) as (A & B). lia.
  - intros used which how M. apply L. exact M.
  - intros used which M. apply L. exact M.
Qed.

(** The first grade of a written answer is not counted as a changed grade. *)
Theorem a_first_grade_is_not_a_change :
  forall (id request : Type) (same : id -> id -> bool) right (lines : list (line request)) which how,
    last_judgment lines = None ->
    replaced same (@Wrote id) right (Judged which how :: lines) = 0.
Proof.
  intros id request same right lines which how N. cbn [replaced]. unfold worth_of at 1. rewrite N. cbn [by_key replaces].
  induction lines as [|[w|w h|w|] older IH]; cbn in N |- *; try (apply IH; exact N); [reflexivity | discriminate N].
Qed.

(** A voided question leaves no trace in what is owed or in a streak. *)
Theorem a_voided_question_never_happened :
  forall before after,
    owed (filter is_a_try (before ++ Void :: after)) = owed (filter is_a_try (before ++ after))
    /\ streak (filter is_a_try (before ++ Void :: after)) = streak (filter is_a_try (before ++ after)).
Proof. intros before after. rewrite !filter_app. cbn [filter is_a_try]. split; reflexivity. Qed.

(** What was missed is owed until it is answered again, and a streak counts the
    right answers since the last other one. *)
Theorem what_was_missed_is_owed :
  forall tries,
    (owed tries = true <-> exists latest older, tries = latest :: older /\ (latest = Incorrect \/ latest = Skipped))
    /\ (exists older, tries = repeat Correct (streak tries) ++ older
        /\ (forall rest, older <> Correct :: rest)).
Proof.
  intros tries. split.
  - destruct tries as [|latest older].
    + split; [discriminate | intros (latest & older & H & _); discriminate H].
    + split.
      * intros H. exists latest, older. split; [reflexivity|]. destruct latest; try discriminate H; auto.
      * intros (l & o & H & [L|L]); injection H as -> _; subst l; reflexivity.
  - induction tries as [|latest older IH].
    + exists []. split; [reflexivity | intros rest; discriminate].
    + destruct latest;
        [destruct IH as (rest & R & N); exists rest; split; [cbn; f_equal; exact R | exact N]
        | eexists; split; [reflexivity | intros rest; discriminate] ..].
Qed.
