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

Inductive opening (request : Type) :=
  | Open_it
  | While_one_waits (which : request)
  | Twice.
Arguments Open_it {request}. Arguments While_one_waits {request}. Arguments Twice {request}.

(** For a request or an objection. [used]: a request of this name, or an
    objection of the same action, is already in the log, whatever question it
    was about. *)
Definition may_open {request : Type} (used : bool) (lines : list (line request)) : opening request :=
  match standing_of lines with
  | Waits_for which => While_one_waits which
  | Nothing_asked | Failed_for _ | Settled | Only_objected => if used then Twice else Open_it
  end.

(** For what ends a request: a judgment or a failure. *)
Definition is_waited_for {request : Type} (same : request -> request -> bool) (which : request)
    (lines : list (line request)) : bool :=
  match standing_of lines with
  | Waits_for asked => same asked which
  | Nothing_asked | Failed_for _ | Settled | Only_objected => false
  end.

(** Whether a grade is asked for now: when the answer arrives, with no line
    yet, and again whenever the operator starts another quiz. An objection is
    the last line only when the worker stopped before it wrote the request. *)
Definition wants_a_grade {id request : Type} (answer : response id) (lines : list (line request)) : bool :=
  match standing_of lines with
  | Failed_for _ => true
  | Nothing_asked => match answer with Wrote => true | Chose _ => false | Left_out => false end
  | Waits_for _ => false
  | Settled => false
  | Only_objected => true
  end.

(** Whether the last objection still waits for a judgment. The next request then
    carries what the operator wrote, also when the request before it failed. *)
Fixpoint unheard {request : Type} (lines : list (line request)) : bool :=
  match lines with
  | [] => false
  | Objected :: _ => true
  | Judged _ _ :: _ => false
  | Asked_for _ :: older => unheard older
  | Could_not _ :: older => unheard older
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

(** Any log at all in which every line was allowed. *)
Definition is_request {request : Type} (same : request -> request -> bool) (which : request) (one : line request) : bool :=
  match one with Asked_for this => same this which | Judged _ _ | Could_not _ | Objected => false end.
Definition is_result {request : Type} (same : request -> request -> bool) (which : request) (one : line request) : bool :=
  match one with Judged this _ | Could_not this => same this which | Asked_for _ | Objected => false end.
Definition how_many {request : Type} (chosen : line request -> bool) (lines : list (line request)) : nat :=
  length (filter chosen lines).
Definition may_follow {request : Type} (same : request -> request -> bool) (lines : list (line request))
    (next : line request) : Prop :=
  match next with
  | Asked_for which => may_open (existsb (is_request same which) lines) lines = Open_it
  | Judged which _ | Could_not which => is_waited_for same which lines = true
  | Objected => may_open false lines = Open_it
  end.

Inductive allowed {request : Type} (same : request -> request -> bool) : list (line request) -> Prop :=
  | Nothing_written : allowed same []
  | One_more : forall lines next,
      allowed same lines -> may_follow same lines next -> allowed same (next :: lines).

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

(** No answer is lost, whatever the log holds: each one is graded, or its grade
    is on its way, or the next quiz asks for it. *)
Theorem no_answer_is_lost :
  forall (id request : Type) (same_id : id -> id -> bool) (answer : response id) right
         (lines : list (line request)) what,
    worth_of same_id answer right lines = Worth what ->
    what <> Awaiting_judgment
    \/ (exists which, standing_of lines = Waits_for which)
    \/ wants_a_grade answer lines = true.
Proof.
  intros id request same_id answer right lines what E.
  destruct lines as [|[which|which how|which|] older].
  - destruct answer as [chosen| |].
    + left. intros ->. unfold worth_of in E. cbn [last_judgment] in E. unfold by_key in E.
      destruct right as [ids|]; [|discriminate E]. destruct (same_choices same_id chosen ids); discriminate E.
    + right. right. reflexivity.
    + left. intros ->. unfold worth_of in E. cbn [last_judgment by_key] in E. discriminate E.
  - right. left. exists which. reflexivity.
  - left. intros ->. unfold worth_of in E. cbn [last_judgment] in E. destruct how; discriminate E.
  - right. right. reflexivity.
  - right. right. reflexivity.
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

(** An objection is not forgotten. It stays until a judgment answers it, also
    when a request fails or was never written, and until then a request is on
    its way or the next quiz asks again. *)
Theorem an_objection_stays_until_it_is_judged :
  forall (id request : Type) (answer : response id) (lines : list (line request)),
    unheard (Objected :: lines) = true
    /\ (forall next, unheard lines = true -> (forall which how, next <> Judged which how) ->
          unheard (next :: lines) = true)
    /\ (unheard lines = true ->
          (exists which, standing_of lines = Waits_for which) \/ wants_a_grade answer lines = true).
Proof.
  intros id request answer lines. split; [reflexivity|]. split.
  - intros [which|which how|which|] U N; cbn [unheard]; try exact U; try reflexivity.
    destruct (N which how eq_refl).
  - intros U. destruct lines as [|[which|which how|which|] older]; try discriminate U.
    + left. exists which. reflexivity.
    + right. reflexivity.
    + right. reflexivity.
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
  destruct next as [this|this how|this|]; unfold may_follow, may_open, is_waited_for in M;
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
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M. apply E in M. subst w.
    destruct (same this which); cbn [length] in IH1, IH2 |- *; lia.
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M. apply E in M. subst w.
    destruct (same this which); cbn [length] in IH1, IH2 |- *; lia.
  - destruct (standing_of lines) as [|w|w| |]; try discriminate M; cbn [length] in IH1, IH2 |- *; lia.
Qed.

(** A request brings one result at most, however often the host delivers it,
    and a result for anything but the waiting request is refused. *)
Theorem a_result_lands_once :
  forall (request : Type) (same : request -> request -> bool), (forall a b, same a b = true <-> a = b) ->
  forall lines, allowed same lines ->
  forall which,
    how_many (is_result same which) lines <= 1
    /\ (is_waited_for same which lines = true <-> standing_of lines = Waits_for which).
Proof.
  intros request same E lines H which. split.
  - pose proof (results_and_requests request same E lines H which) as (A & B). lia.
  - unfold is_waited_for. destruct (standing_of lines) as [|w|w| |]; split; intros M; try discriminate M.
    + apply E in M. rewrite M. reflexivity.
    + injection M as ->. apply E. reflexivity.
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

(** ---- What the scores say ---- *)

Record tally := { right_ones : nat; wrong_ones : nat; left_out_ones : nat; waiting_ones : nat; void_ones : nat }.

Fixpoint tallied (these : list verdict) : tally :=
  match these with
  | [] => {| right_ones := 0; wrong_ones := 0; left_out_ones := 0; waiting_ones := 0; void_ones := 0 |}
  | what :: rest =>
    let so_far := tallied rest in
    {| right_ones := (match what with Correct => S (right_ones so_far) | Incorrect | Skipped | Awaiting_judgment | Void => right_ones so_far end);
       wrong_ones := (match what with Incorrect => S (wrong_ones so_far) | Correct | Skipped | Awaiting_judgment | Void => wrong_ones so_far end);
       left_out_ones := (match what with Skipped => S (left_out_ones so_far) | Correct | Incorrect | Awaiting_judgment | Void => left_out_ones so_far end);
       waiting_ones := (match what with Awaiting_judgment => S (waiting_ones so_far) | Correct | Incorrect | Skipped | Void => waiting_ones so_far end);
       void_ones := (match what with Void => S (void_ones so_far) | Correct | Incorrect | Skipped | Awaiting_judgment => void_ones so_far end) |}
  end.

(** What the score is out of. *)
Definition in_the_score (these : tally) : nat := right_ones these + wrong_ones these + left_out_ones these.

Section Days.
Context {day : Type}.
Variable not_after : day -> day -> bool.

Definition later (one than : day) : bool := negb (not_after one than).

Fixpoint first_on_a_later_day (than : day) (tries : list (day * verdict)) : option verdict :=
  match tries with
  | [] => None
  | (its, what) :: rest => if later its than then Some what else first_on_a_later_day than rest
  end.

(** The answers that count, oldest first. The first miss that was followed by
    an answer on a later day decides, and that answer says how. *)
Fixpoint after_a_miss (tries : list (day * verdict)) : option bool :=
  match tries with
  | [] => None
  | (its, what) :: rest =>
    if missed what then
      match first_on_a_later_day its rest with
      | Some Correct => Some true
      | Some Incorrect | Some Skipped | Some Awaiting_judgment | Some Void => Some false
      | None => after_a_miss rest
      end
    else after_a_miss rest
  end.

(** Whether the operator learned what was missed: [None] when nothing was
    missed, or when it was not asked again on a later day. The tries come oldest
    first. *)
Definition recovered (tries : list (day * verdict)) : option bool :=
  after_a_miss (filter (fun one => graded (snd one)) tries).

(** From [start], or from the first answer on, up to the day of the last one. *)
Definition in_window (start : option day) (last its : day) : bool :=
  match start with
  | None => true
  | Some from => not_after from its && not_after its last
  end.

Definition scored_in {topic : Type} (start : option day) (last : day) (these : list (topic * (day * verdict)))
  : list (topic * verdict) :=
  map (fun one => (fst one, snd (snd one)))
    (filter (fun one => graded (snd (snd one)) && in_window start last (fst (snd one))) these).
End Days.

Section Topics.
Context {topic : Type}.
Variable same_topic : topic -> topic -> bool.
(** Breaks a tie. *)
Variable named_before : topic -> topic -> bool.

Fixpoint one_more (about : topic) (so_far : list (topic * nat)) : list (topic * nat) :=
  match so_far with
  | [] => [(about, 1)]
  | (one, count) :: rest => if same_topic about one then (one, S count) :: rest else (one, count) :: one_more about rest
  end.

Fixpoint misses_by_topic (these : list (topic * verdict)) : list (topic * nat) :=
  match these with
  | [] => []
  | (about, what) :: rest => if missed what then one_more about (misses_by_topic rest) else misses_by_topic rest
  end.

Definition goes_first (one other : topic * nat) : bool :=
  if snd other <? snd one then true
  else if snd one <? snd other then false
  else named_before (fst one) (fst other).

Fixpoint put (one : topic * nat) (these : list (topic * nat)) : list (topic * nat) :=
  match these with
  | [] => [one]
  | first :: rest => if goes_first one first then one :: first :: rest else first :: put one rest
  end.

Fixpoint sorted (these : list (topic * nat)) : list (topic * nat) :=
  match these with [] => [] | one :: rest => put one (sorted rest) end.

Definition most_missed (shown : nat) (these : list (topic * verdict)) : list (topic * nat) :=
  firstn shown (sorted (misses_by_topic these)).

(** How often it was missed, for the proofs. *)
Definition times_missed (about : topic) (these : list (topic * verdict)) : nat :=
  length (filter (fun one => same_topic about (fst one) && missed (snd one)) these).
End Topics.

(** Every answer is in the counts once, and the score is out of the answers
    that were graded. *)
Theorem every_answer_is_counted_once : forall these,
  let counts := tallied these in
  right_ones counts + wrong_ones counts + left_out_ones counts + waiting_ones counts + void_ones counts = length these
  /\ in_the_score counts = length (filter graded these).
Proof.
  intros these counts. subst counts. unfold in_the_score.
  induction these as [|what rest IH]; [split; reflexivity|]. destruct IH as (A & B).
  destruct what; cbn [tallied right_ones wrong_ones left_out_ones waiting_ones void_ones filter graded length]; split; lia.
Qed.

Lemma found_on_a_later_day : forall (day : Type) (not_after : day -> day -> bool) than tries what,
  first_on_a_later_day not_after than tries = Some what ->
  exists before its after, tries = before ++ (its, what) :: after /\ later not_after its than = true
    /\ (forall one, In one before -> later not_after (fst one) than = false).
Proof.
  intros day not_after than tries what. induction tries as [|(its, this) rest IH]; cbn [first_on_a_later_day]; intros H.
  - discriminate H.
  - destruct (later not_after its than) eqn:L.
    + injection H as ->. exists [], its, rest. split; [reflexivity|]. split; [exact L|]. intros one [].
    + destruct (IH H) as (before & that & after & -> & L' & N). exists ((its, this) :: before), that, after.
      split; [reflexivity|]. split; [exact L'|]. intros one [<- | I]; [exact L | exact (N one I)].
Qed.

Lemma none_on_a_later_day : forall (day : Type) (not_after : day -> day -> bool) than tries,
  first_on_a_later_day not_after than tries = None ->
  forall one, In one tries -> later not_after (fst one) than = false.
Proof.
  intros day not_after than tries. induction tries as [|(its, this) rest IH]; cbn [first_on_a_later_day]; intros H one I.
  - destruct I.
  - destruct (later not_after its than) eqn:L; [discriminate H|]. destruct I as [<- | I]; [exact L | exact (IH H one I)].
Qed.

(** Something counts as learned only when it was missed and the first answer on
    a later day was right. The right answer on the same day is not enough. *)
Theorem learned_means_right_on_a_later_day :
  forall (day : Type) (not_after : day -> day -> bool) tries,
    recovered not_after tries = Some true ->
    exists before missed_on how between right_on after,
      filter (fun one => graded (snd one)) tries
        = before ++ (missed_on, how) :: between ++ (right_on, Correct) :: after
      /\ missed how = true /\ later not_after right_on missed_on = true
      /\ (forall one, In one between -> later not_after (fst one) missed_on = false).
Proof.
  intros day not_after tries. unfold recovered.
  induction (filter (fun one => graded (snd one)) tries) as [|(its, what) rest IH]; cbn [after_a_miss]; intros H.
  - discriminate H.
  - assert (Older : after_a_miss not_after rest = Some true ->
        exists before missed_on how between right_on after,
          (its, what) :: rest = before ++ (missed_on, how) :: between ++ (right_on, Correct) :: after
          /\ missed how = true /\ later not_after right_on missed_on = true
          /\ (forall one, In one between -> later not_after (fst one) missed_on = false)).
    { intros R. destruct (IH R) as (before & d & how & between & d' & after & -> & Q).
      exists ((its, what) :: before), d, how, between, d', after. split; [reflexivity | exact Q]. }
    destruct (missed what) eqn:Miss; [|exact (Older H)].
    destruct (first_on_a_later_day not_after its rest) as [next|] eqn:F; [|exact (Older H)].
    destruct next; try discriminate H.
    destruct (found_on_a_later_day day not_after its rest Correct F) as (between & d' & after & -> & L & N).
    exists [], its, what, between, d', after. split; [reflexivity|]. split; [exact Miss|]. split; [exact L | exact N].
Qed.

(** What was missed and not asked again on a later day counts neither way. *)
Theorem a_miss_waits_for_a_later_day :
  forall (day : Type) (not_after : day -> day -> bool) tries,
    recovered not_after tries = None ->
    forall before missed_on how after,
      filter (fun one => graded (snd one)) tries = before ++ (missed_on, how) :: after -> missed how = true ->
      forall one, In one after -> later not_after (fst one) missed_on = false.
Proof.
  intros day not_after tries. unfold recovered.
  induction (filter (fun one => graded (snd one)) tries) as [|(its, what) rest IH]; intros H before d how after E Miss.
  - destruct before; discriminate E.
  - cbn [after_a_miss] in H. destruct before as [|first before]; cbn [app] in E.
    + injection E as -> -> ->. rewrite Miss in H.
      destruct (first_on_a_later_day not_after d after) as [next|] eqn:F; [destruct next; discriminate H|].
      exact (none_on_a_later_day day not_after d after F).
    + injection E as _ E. refine (IH _ before d how after E Miss).
      destruct (missed what); [|exact H].
      destruct (first_on_a_later_day not_after its rest) as [next|]; [destruct next; discriminate H | exact H].
Qed.

(** An answer that counts for the last day counts for the last week, and one
    that counts for the last week counts for all time. *)
Theorem a_longer_window_holds_the_shorter :
  forall (day topic : Type) (not_after : day -> day -> bool),
    (forall a b c, not_after a b = true -> not_after b c = true -> not_after a c = true) ->
    forall (these : list (topic * (day * verdict))) from earlier last one,
      not_after earlier from = true ->
      In one (scored_in not_after (Some from) last these) ->
      In one (scored_in not_after (Some earlier) last these) /\ In one (scored_in not_after None last these).
Proof.
  intros day topic not_after Trans these from earlier last one E I. unfold scored_in in *.
  apply in_map_iff in I. destruct I as (it & <- & I). apply filter_In in I. destruct I as (I & W). cbn beta in W.
  apply andb_true_iff in W. destruct W as (G & W). cbn [in_window] in W. apply andb_true_iff in W. destruct W as (F & L).
  split; apply in_map_iff; exists it; (split; [reflexivity|]); apply filter_In; (split; [exact I|]); cbn beta;
    rewrite G; cbn [andb in_window]; [|reflexivity].
  rewrite (Trans _ _ _ E F), L. reflexivity.
Qed.

Section Most_missed.
Context {topic : Type}.
Variable same_topic : topic -> topic -> bool.
Variable named_before : topic -> topic -> bool.
Hypothesis same_is_equal : forall a b, same_topic a b = true <-> a = b.

Lemma same_itself : forall about, same_topic about about = true.
Proof. intros about. apply same_is_equal. reflexivity. Qed.

(** What a list of counts says of one topic. *)
Definition count_of (about : topic) (counts : list (topic * nat)) : nat :=
  match find (fun one => same_topic about (fst one)) counts with Some (_, count) => count | None => 0 end.

Lemma count_after_one_more : forall about counts other,
  count_of other (one_more same_topic about counts)
  = (if same_topic other about then S (count_of other counts) else count_of other counts).
Proof.
  intros about counts other. unfold count_of. induction counts as [|(one, count) rest IH]; cbn [one_more find fst].
  - destruct (same_topic other about); reflexivity.
  - destruct (same_topic about one) eqn:A; cbn [find fst].
    + apply same_is_equal in A. subst one. destruct (same_topic other about); reflexivity.
    + destruct (same_topic other one) eqn:B.
      * apply same_is_equal in B. subst one. destruct (same_topic other about) eqn:C; [|reflexivity].
        apply same_is_equal in C. subst other. rewrite same_itself in A. discriminate A.
      * exact IH.
Qed.

Lemma names_after_one_more : forall about counts other,
  In other (map fst (one_more same_topic about counts)) <-> other = about \/ In other (map fst counts).
Proof.
  intros about counts other. induction counts as [|(one, count) rest IH]; cbn [one_more map fst].
  - split; [intros [<- | []]; left; reflexivity | intros [-> | []]; left; reflexivity].
  - destruct (same_topic about one) eqn:A; cbn [map fst In].
    + apply same_is_equal in A. subst one. split; [intros H; right; exact H|].
      intros [-> | H]; [left; reflexivity | exact H].
    + rewrite IH. split; intros H; destruct H as [H | [H | H]]; auto.
Qed.

Lemma each_topic_once : forall these, NoDup (map fst (misses_by_topic same_topic these)).
Proof.
  intros these. induction these as [|(about, what) rest IH]; cbn [misses_by_topic]; [constructor|].
  destruct (missed what); [|exact IH]. revert IH.
  induction (misses_by_topic same_topic rest) as [|(one, count) others IH2]; intros IH; cbn [one_more map fst].
  - constructor; [intros [] | constructor].
  - cbn [map fst] in IH. inversion IH as [|x l N D]; subst. destruct (same_topic about one) eqn:A; cbn [map fst].
    + exact IH.
    + constructor; [|exact (IH2 D)]. rewrite names_after_one_more. intros [E | I]; [|exact (N I)].
      subst one. rewrite same_itself in A. discriminate A.
Qed.

Lemma counts_are_the_misses : forall these about,
  count_of about (misses_by_topic same_topic these) = times_missed same_topic about these.
Proof.
  intros these about. unfold times_missed. induction these as [|(one, what) rest IH]; cbn [misses_by_topic]; [reflexivity|].
  cbn [filter fst snd]. destruct (missed what).
  - rewrite count_after_one_more. destruct (same_topic about one); cbn [andb length]; rewrite IH; reflexivity.
  - rewrite andb_false_r. exact IH.
Qed.

Lemma listed_with_its_count : forall counts about count,
  NoDup (map fst counts) -> In (about, count) counts -> count_of about counts = count.
Proof.
  intros counts about count. unfold count_of. induction counts as [|(one, its) rest IH]; intros D I; [destruct I|].
  cbn [map fst] in D. inversion D as [|x l N D']; subst. cbn [find fst]. destruct I as [E | I].
  - injection E as -> ->. rewrite same_itself. reflexivity.
  - destruct (same_topic about one) eqn:A; [|exact (IH D' I)].
    apply same_is_equal in A. subst one. destruct N. apply in_map_iff. exists (about, count). split; [reflexivity | exact I].
Qed.

Lemma put_keeps : forall one these other, In other (put named_before one these) <-> other = one \/ In other these.
Proof.
  intros one these other. induction these as [|first rest IH]; cbn [put].
  - split; [intros [<- | []]; left; reflexivity | intros [-> | []]; left; reflexivity].
  - destruct (goes_first named_before one first); cbn [In].
    + split; intros [H | H]; auto.
    + rewrite IH. split; intros H; destruct H as [H | [H | H]]; auto.
Qed.

Lemma sorted_keeps : forall these other, In other (sorted named_before these) <-> In other these.
Proof.
  intros these other. induction these as [|one rest IH]; cbn [sorted]; [reflexivity|].
  rewrite put_keeps, IH. cbn [In]. split; intros [H | H]; auto.
Qed.

(** The counts go down along the list. *)
Fixpoint goes_down (these : list (topic * nat)) : Prop :=
  match these with
  | [] => True
  | one :: rest => (forall other, In other rest -> snd other <= snd one) /\ goes_down rest
  end.

Lemma put_goes_down : forall one these, goes_down these -> goes_down (put named_before one these).
Proof.
  intros one these. induction these as [|first rest IH]; intros G; cbn [put].
  - split; [intros other [] | exact I].
  - destruct G as (Above & G). destruct (goes_first named_before one first) eqn:F.
    + assert (Le : snd first <= snd one).
      { unfold goes_first in F. destruct (snd first <? snd one) eqn:A; [apply Nat.ltb_lt in A; lia|].
        destruct (snd one <? snd first) eqn:B; [discriminate F|]. apply Nat.ltb_ge in B. exact B. }
      split; [|split; assumption]. intros other [<- | J]; [exact Le|]. specialize (Above other J). lia.
    + assert (Le : snd one <= snd first).
      { unfold goes_first in F. destruct (snd first <? snd one) eqn:A; [discriminate F|]. apply Nat.ltb_ge in A. exact A. }
      split; [|exact (IH G)]. intros other J. apply put_keeps in J. destruct J as [-> | J]; [exact Le | exact (Above other J)].
Qed.

Lemma sorted_goes_down : forall these, goes_down (sorted named_before these).
Proof. intros these. induction these as [|one rest IH]; cbn [sorted]; [exact I | exact (put_goes_down one _ IH)]. Qed.

Lemma the_first_are_the_most : forall these shown one other,
  goes_down these -> In one (firstn shown these) -> In other these -> ~ In other (firstn shown these) -> snd other <= snd one.
Proof.
  intros these. induction these as [|first rest IH]; intros shown one other G Here There Not; [destruct There|].
  destruct shown as [|more]; cbn [firstn] in *; [destruct Here|]. destruct G as (Above & G).
  destruct There as [<- | There]; [destruct Not; left; reflexivity|].
  destruct Here as [<- | Here]; [exact (Above other There)|].
  apply (IH more one other G Here There). intros J. apply Not. right. exact J.
Qed.

(** The topics on the card are the ones missed most, each with the number of
    times it was missed. *)
Theorem the_card_names_what_was_missed_most : forall these shown about count,
  In (about, count) (most_missed same_topic named_before shown these) ->
  count = times_missed same_topic about these
  /\ (forall other, ~ In other (map fst (most_missed same_topic named_before shown these)) ->
        times_missed same_topic other these <= count).
Proof.
  intros these shown about count Here. unfold most_missed in *.
  assert (Listed : forall one, In one (firstn shown (sorted named_before (misses_by_topic same_topic these))) ->
      In one (misses_by_topic same_topic these)).
  { intros one J. apply sorted_keeps. rewrite <- (firstn_skipn shown (sorted named_before (misses_by_topic same_topic these))).
    apply in_or_app. left. exact J. }
  split.
  - rewrite <- counts_are_the_misses. symmetry. apply listed_with_its_count; [apply each_topic_once | exact (Listed _ Here)].
  - intros other Not. rewrite <- counts_are_the_misses. unfold count_of.
    destruct (find (fun one => same_topic other (fst one)) (misses_by_topic same_topic these)) as [(its, much)|] eqn:F; [|lia].
    apply find_some in F. destruct F as (J & S). cbn beta in S. cbn [fst] in S. apply same_is_equal in S. subst its.
    apply (the_first_are_the_most (sorted named_before (misses_by_topic same_topic these)) shown (about, count) (other, much)).
    + apply sorted_goes_down.
    + exact Here.
    + apply sorted_keeps. exact J.
    + intros K. apply Not. apply in_map_iff. exists (other, much). split; [reflexivity | exact K].
Qed.
End Most_missed.
