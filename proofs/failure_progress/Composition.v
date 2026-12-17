(** A Task's flaw rejections over its whole life.

    The backlog commits one Task event at a time. A rejection that names flaws
    writes a row to the Task's chain (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D5). The
    chain holds no pass: an approval writes no row. A group check's chain
    needs its passes, because a check can pass and fail again. A Task cannot:
    an approval makes it [Done], and [Done] takes no later verdict. So the rows
    give every rejection the progress that a chain with the approval as its
    pass would give, and the bound of the progress laws covers every rejection
    that the Task ever has.

    A log pairs each committed event with the flaws that a rejection named.
    Only a rejection's flaws are read. The Task's chain starts empty when the
    Task is created. A release keeps it, and so does a new claim. *)
From Coq Require Import List.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascFailureProgress Require FailureProgressLaws.
Import ListNotations.
Module T := TaskLifecycleLaws.
Module F := FailureProgressLaws.

Section Life.
Context {actor task_id stamp verification text A K : Type}.
Variable key : A -> K.
Variable eqb : K -> K -> bool.
Hypothesis eqb_spec : forall x y, eqb x y = true <-> x = y.

Local Notation task_step := (T.step actor task_id stamp verification text).
Local Notation task_trace := (T.trace actor task_id stamp verification text).
Local Notation written := (F.written A K key eqb).

(** The chain with the approval as its pass. *)
Definition with_pass (e : T.lifecycle_event) (flaws : option (F.items A))
  : list (F.outcome A) :=
  match e, flaws with
  | T.Ev_verdict T.Verdict_approved, _ => [F.Pass A]
  | T.Ev_verdict (T.Verdict_rejected _), Some failed => [F.Fail A failed]
  | T.Ev_verdict (T.Verdict_rejected _), None => []
  | T.Ev_agent _, _ => []
  | T.Ev_operator_cancel, _ => []
  end.

(** The rows that the backlog writes. *)
Definition row (e : T.lifecycle_event) (flaws : option (F.items A))
  : list (F.outcome A) :=
  match e, flaws with
  | T.Ev_verdict T.Verdict_approved, _ => []
  | T.Ev_verdict (T.Verdict_rejected _), Some failed => [F.Fail A failed]
  | T.Ev_verdict (T.Verdict_rejected _), None => []
  | T.Ev_agent _, _ => []
  | T.Ev_operator_cancel, _ => []
  end.

Fixpoint chain (log : list (T.lifecycle_event * option (F.items A))) :=
  match log with
  | [] => []
  | (e, flaws) :: rest => with_pass e flaws ++ chain rest
  end.

Fixpoint rows (log : list (T.lifecycle_event * option (F.items A))) :=
  match log with
  | [] => []
  | (e, flaws) :: rest => row e flaws ++ rows rest
  end.

Lemma trace_cons st e evs q :
  task_trace st (e :: evs) q -> exists next, task_step st e next /\ task_trace next evs q.
Proof. intros Ht. inversion Ht; subst. eauto. Qed.

(** [Done] takes no verdict, and every event it takes keeps it. *)
Lemma done_takes_no_verdict a c n e next :
  task_step (T.Done a c n) e next ->
  next = T.Done a c n /\ forall v, e <> T.Ev_verdict v.
Proof.
  intros Hs. inversion Hs as
    [new_vid same_agent agent_name tid now reason act st d Hd
    | op now reason st d Hd
    | auth_ok vrf_eqb v tid exp_vid now notes st vd Hd]; subst.
  - apply T.no_agent_action_enters_done in Hd.
    destruct Hd as [_ Hdone]. destruct (Hdone a c n eq_refl) as [-> _].
    split; [reflexivity | discriminate].
  - discriminate Hd.
  - discriminate Hd.
Qed.

Lemma done_trace_has_no_verdict a c n evs q :
  task_trace (T.Done a c n) evs q -> forall v, ~ In (T.Ev_verdict v) evs.
Proof.
  revert q. induction evs as [| e rest IH]; intros q Ht v Hin; [contradiction |].
  destruct (trace_cons _ _ _ _ Ht) as (next & Hs & Hrest).
  destruct (done_takes_no_verdict _ _ _ _ _ Hs) as [-> Hnv].
  destruct Hin as [Heq | Hin]; [exact (Hnv v Heq) | exact (IH _ Hrest v Hin)].
Qed.

Lemma approval_ends_in_done st next :
  task_step st (T.Ev_verdict T.Verdict_approved) next -> exists a c n, next = T.Done a c n.
Proof.
  intros Hs. inversion Hs as [| | auth_ok vrf_eqb v tid exp_vid now notes st0 vd Hd]; subst.
  destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in Hd; try discriminate Hd.
  destruct (vrf_eqb exp_vid vid); [| discriminate Hd].
  destruct auth_ok; [| discriminate Hd].
  injection Hd as <-. simpl. eauto.
Qed.

Lemma no_verdict_writes_nothing log :
  (forall v, ~ In (T.Ev_verdict v) (map fst log)) -> chain log = [] /\ rows log = [].
Proof.
  induction log as [| [e flaws] rest IH]; intros Hnv; [split; reflexivity |].
  assert (Hrest : forall v, ~ In (T.Ev_verdict v) (map fst rest)).
  { intros v Hin. exact (Hnv v (or_intror Hin)). }
  destruct e as [act | | v]; simpl; [exact (IH Hrest) | exact (IH Hrest) |].
  exfalso. exact (Hnv v (or_introl eq_refl)).
Qed.

(** An approval is the last thing that the chain can hold. *)
Theorem a_pass_ends_the_chain st log q :
  task_trace st (map fst log) q ->
  Forall (F.not_pass A) (chain log) \/
  exists before, chain log = before ++ [F.Pass A] /\ Forall (F.not_pass A) before.
Proof.
  revert st. induction log as [| [e flaws] rest IH]; intros st Ht; [left; constructor |].
  destruct (trace_cons _ _ _ _ Ht) as (next & Hs & Hrest).
  destruct e as [act | | [| reason]]; simpl; [exact (IH _ Hrest) | exact (IH _ Hrest) | |].
  - destruct (approval_ends_in_done _ _ Hs) as (a & c & n & ->).
    destruct (no_verdict_writes_nothing _ (done_trace_has_no_verdict _ _ _ _ _ Hrest))
      as [-> _].
    right. exists []. split; [reflexivity | constructor].
  - destruct flaws as [failed |]; [simpl | exact (IH _ Hrest)].
    destruct (IH _ Hrest) as [Hnp | (before & -> & Hnp)].
    + left. constructor; [exact I | exact Hnp].
    + right. exists (F.Fail A failed :: before).
      split; [reflexivity | constructor; [exact I | exact Hnp]].
Qed.

Lemma rows_agree_from st log q history :
  task_trace st (map fst log) q -> written history (chain log) = written history (rows log).
Proof.
  revert st history. induction log as [| [e flaws] rest IH]; intros st history Ht;
    [reflexivity |].
  destruct (trace_cons _ _ _ _ Ht) as (next & Hs & Hrest).
  destruct e as [act | | [| reason]]; simpl; [exact (IH _ _ Hrest) | exact (IH _ _ Hrest) | |].
  - destruct (approval_ends_in_done _ _ Hs) as (a & c & n & ->).
    destruct (no_verdict_writes_nothing _ (done_trace_has_no_verdict _ _ _ _ _ Hrest))
      as [-> ->].
    reflexivity.
  - destruct flaws as [failed |]; [simpl | exact (IH _ _ Hrest)].
    f_equal. apply (IH _ _ Hrest).
Qed.

(** The rows lose nothing by holding no pass: each rejection gets the progress
    that the chain with the approval as its pass gives it. *)
Theorem the_rows_need_no_pass st log q :
  task_trace st (map fst log) q -> written [] (chain log) = written [] (rows log).
Proof. intros Ht. exact (rows_agree_from _ _ _ [] Ht). Qed.

Lemma first_failure_before_a_pass before :
  F.first_failure A (before ++ [F.Pass A]) = F.first_failure A before.
Proof.
  induction before as [| o rest IH]; [reflexivity |].
  destruct o; simpl; [exact IH | reflexivity | exact IH | exact IH].
Qed.

(** D5 over a Task's whole life: the rejections that count are no more than
    the flaws that the first rejection with flaws names. A group check's bound
    holds only until its chain passes. *)
Theorem counted_rejections_within_the_first st log q first :
  task_trace st (map fst log) q ->
  F.first_failure A (chain log) = Some first ->
  F.count A (written [] (chain log)) <= length (F.named A first).
Proof.
  intros Ht Hfirst.
  destruct (a_pass_ends_the_chain _ _ _ Ht) as [Hnp | (before & Heq & Hnp)].
  - exact (F.counted_within_first_failure A K key eqb eqb_spec [] _ first eq_refl Hnp Hfirst).
  - rewrite Heq in *. rewrite first_failure_before_a_pass in Hfirst.
    rewrite F.written_app. simpl. rewrite app_nil_r.
    exact (F.counted_within_first_failure A K key eqb eqb_spec [] _ first eq_refl Hnp Hfirst).
Qed.

End Life.
