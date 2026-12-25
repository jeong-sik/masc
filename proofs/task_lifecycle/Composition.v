(** One live Goal and Task identity, in commit order. [Attach] records
    creation of a link, so a read or a repeat that writes nothing is
    omitted. A Task may already be underway when the link is created.
    The Goal membership lock and the authoritative backlog read supply
    one pair of states. Deletion of either identity ends this history. *)
From Stdlib Require Import List Bool PeanoNat Lia.
From MascGoalPhase Require GoalPhaseLaws.
From MascTaskLifecycle Require TaskLifecycleLaws.
Import ListNotations.
Module G := GoalPhaseLaws.
Module T := TaskLifecycleLaws.

Inductive event :=
| Goal (a : G.action)
| Work (e : T.lifecycle_event)
| Revise
| Attach.

Fixpoint tasks (log : list event) :=
  match log with
  | [] => []
  | Work e :: tail => e :: tasks tail
  | _ :: tail => tasks tail
  end.

(** An edit invalidates proof evidence. Keep Goal actions only for the
    final criterion, including any suspension and human confirmation. *)
Fixpoint revised (log : list event) :=
  match log with
  | [] => false
  | Revise :: _ => true
  | _ :: tail => revised tail
  end.

Fixpoint current (log : list event) :=
  match log with
  | [] => []
  | Goal a :: tail =>
    if revised tail then current tail else a :: current tail
  | _ :: tail => current tail
  end.

Section Pair.
Context {actor task_id stamp verification text : Type}.
Local Abbreviation state := (T.status actor stamp verification text).
Local Abbreviation task_step := (T.step actor task_id stamp verification text).
Local Abbreviation task_trace := (T.trace actor task_id stamp verification text).

Inductive run : G.phase -> state -> bool -> list event ->
                G.phase -> state -> bool -> Prop :=
| Stop g t linked : run g t linked [] g t linked
| Advance g t b a h es g' t' b' :
    G.step g a h ->
    run h t b es g' t' b' -> run g t b (Goal a :: es) g' t' b'
| Progress g t b e u es g' t' b' :
    task_step t e u ->
    run g u b es g' t' b' -> run g t b (Work e :: es) g' t' b'
| Edit g t b es g' t' b' :
    run (G.criterion_changed g) t b es g' t' b' ->
    run g t b (Revise :: es) g' t' b'
| Link g t es g' t' b' :
    G.accepts_task g = true -> ~ T.terminal actor stamp verification text t ->
    run g t true es g' t' b' -> run g t false (Attach :: es) g' t' b'.

Theorem task_projection g t b es g' t' b' :
  run g t b es g' t' b' -> task_trace t (tasks es) t'.
Proof.
  intro H. induction H; simpl; auto.
  - constructor.
  - econstructor; eauto.
Qed.

Theorem goal_projection g t b es g' t' b' :
  run g t b es g' t' b' ->
  exists start, G.trace start (current es) g' /\
    (if revised es then G.unproven start else start = g).
Proof.
  intro H. induction H; simpl.
  - exists g. split; [constructor|reflexivity].
  - destruct IHrun as (start & Trace & Origin).
    destruct (revised es).
    + exists start. auto.
    + subst start. exists g. split; [econstructor; eauto|reflexivity].
  - assumption.
  - destruct IHrun as (start & Trace & Origin).
    exists start. split; [assumption|]. destruct (revised es); [assumption|].
    subst start. apply G.criterion_changed_invariants.
  - assumption.
Qed.

Theorem one_link g t b es g' t' b' :
  run g t b es g' t' b' ->
  (b = true -> b' = true /\ ~ In Attach es) /\
  (In Attach es -> b = false /\ b' = true).
Proof.
  intro H. induction H; simpl; intuition congruence.
Qed.

Theorem closed_refuses_link g t b es g' t' b' :
  g = G.Completed \/ g = G.Dropped \/ T.terminal actor stamp verification text t ->
  ~ run g t b (Attach :: es) g' t' b'.
Proof.
  intros Closed H. inversion H; subst.
  match goal with A : G.accepts_task _ = true |- _ => apply G.accepts_task_iff in A end.
  tauto.
Qed.

Theorem current_proof_and_confirmation g t b es t' b' :
  run g t b es G.Completed t' b' ->
  G.unproven g \/ revised es = true ->
  exists pre middle post,
    current es = pre ++ G.Record_proof_proven :: middle ++ G.Confirm_completion :: post.
Proof.
  intros Path Fresh.
  destruct (goal_projection _ _ _ _ _ _ _ Path) as (start & Trace & Origin).
  apply (G.trace_from_unproven_to_completed start); [|exact Trace].
  destruct (revised es); intuition congruence.
Qed.

(** No order between the two protocols is assumed. The order within
    each is necessary even if all Task work took place during a pause. *)
Theorem both_complete b es b' producer finished notes :
  run G.Executing T.Todo b es G.Completed (T.Done producer finished notes) b' ->
  (exists pre middle post,
    current es = pre ++ G.Record_proof_proven :: middle ++ G.Confirm_completion :: post) /\
  (exists pre first second post,
    tasks es = pre ++ T.Ev_agent T.Claim ::
      first ++ T.Ev_agent T.Submit_for_verification ::
      second ++ T.Ev_verdict T.Verdict_approved :: post).
Proof.
  intro Path. split.
  - eapply current_proof_and_confirmation; [exact Path|]. left. exact I.
  - eapply T.two_boundary_completion_trace. eapply task_projection. exact Path.
Qed.
End Pair.

(** A witness from the actual deciders. A Task may join a paused Goal.
    The Task's approval does not complete the Goal or clear its pause. *)
Definition complete_work :=
  [Attach; Work (T.Ev_agent T.Claim); Work (T.Ev_agent T.Submit_for_verification);
   Work (T.Ev_verdict T.Verdict_approved)].

Local Abbreviation example_run := (@run nat nat nat nat nat).

Lemma work_then_goal tail g :
  example_run (G.Paused G.Resume_executing) (T.Done 1 4 None) true
    tail g (T.Done 1 4 None) true ->
  example_run (G.Paused G.Resume_executing) T.Todo false
    (complete_work ++ tail) g (T.Done 1 4 None) true.
Proof.
  intro Later. cbn [complete_work app].
  apply Link; [reflexivity|simpl; auto|].
  eapply Progress with (u := T.Claimed 1 2).
  { exact (T.Step_agent nat nat nat nat nat (fun _ => 7) (Nat.eqb 1) 1 0 2 None T.Claim
      T.Todo (T.Build_decision (T.Claimed 1 2) (Some 0)) eq_refl). }
  eapply Progress with (u := T.AwaitingVerification 1 2 3 7).
  { exact (T.Step_agent nat nat nat nat nat (fun _ => 7) (Nat.eqb 1) 1 0 3 None
      T.Submit_for_verification (T.Claimed 1 2)
      (T.Build_decision (T.AwaitingVerification 1 2 3 7) None) eq_refl). }
  eapply Progress with (u := T.Done 1 4 None).
  { exact (T.Step_verdict nat nat nat nat nat true Nat.eqb T.Verdict_approved 0 7 4 None
      (T.AwaitingVerification 1 2 3 7)
      (T.Build_verdict_outcome (T.Build_decision (T.Done 1 4 None) None) 1 7) eq_refl). }
  exact Later.
Qed.

Theorem approved_while_paused :
  example_run (G.Paused G.Resume_executing) T.Todo false complete_work
    (G.Paused G.Resume_executing) (T.Done 1 4 None) true.
Proof. apply (work_then_goal []); constructor. Qed.

Theorem revision_and_completion :
  example_run G.Executing T.Todo false
    (Goal G.Request_complete :: Goal G.Record_proof_proven :: Goal G.Pause ::
     Revise :: complete_work ++ [Goal G.Resume; Goal G.Request_complete;
       Goal G.Record_proof_proven; Goal G.Confirm_completion])
    G.Completed (T.Done 1 4 None) true.
Proof.
  eapply Advance with (h := G.Verifying); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Awaiting_confirmation); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Paused G.Resume_awaiting_confirmation);
    [apply G.Step_move; reflexivity|].
  apply Edit. apply work_then_goal.
  eapply Advance with (h := G.Executing); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Verifying); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Awaiting_confirmation); [apply G.Step_move; reflexivity|].
  eapply Advance with (h := G.Completed); [apply G.Step_move; reflexivity|].
  constructor.
Qed.

Theorem stale_proof_control :
  let es := [Goal G.Record_proof_proven; Revise; Work (T.Ev_verdict T.Verdict_approved);
             Goal G.Confirm_completion] in
  current es = [G.Confirm_completion] /\
  forall g t b t' b', ~ @run nat nat nat nat nat g t b es G.Completed t' b'.
Proof.
  cbv zeta. split; [reflexivity|].
  intros g t b t' b' H.
  destruct (current_proof_and_confirmation _ _ _ _ _ _ H (or_intror eq_refl))
    as (pre & mid & post & X).
  destruct pre as [|h [|i tail]]; discriminate.
Qed.

(** Reads may be separated by other writers. Each held owner excludes
    conflicting commits only since its own read. This is a contract on
    the storage adapter, not a proof of the filesystem primitives. *)
Module Membership.
Inductive source := Goals | Backlog | Index.
Definition writes ev :=
  match ev with
  | Goal _ | Revise => Goals
  | Work _ => Backlog
  | Attach => Index
  end.
Definition held src := Forall (fun e => writes e <> src).

Section Acquisition.
Context {actor task_id stamp verification text : Type}.
Local Abbreviation path := (@run actor task_id stamp verification text).

Lemma concatenate g t b first h u c rest i v d :
  path g t b first h u c -> path h u c rest i v d ->
  path g t b (first ++ rest) i v d.
Proof.
  intros First. induction First; simpl; intro Later; eauto using run.
Qed.

Theorem stable g t b es h u c :
  path g t b es h u c ->
  (held Goals es -> g = h) /\ (held Backlog es -> t = u) /\
  (held Index es -> b = c).
Proof.
  intro History. induction History; unfold held in *;
    repeat split; intro Kept; inversion Kept; subst; simpl in *; intuition.
Qed.

(** Only the old Goal, the later Task and the last membership are
    checked at read time. No condition is imposed on Task commits
    before the backlog read or link commits before the index read. *)
Theorem serialized_attachment
    g t b first h u c second i v last j w d suffix k x f :
  path g t b first h u c ->
  path h u c second i v false ->
  path i v false last j w d ->
  held Goals (first ++ second ++ last) ->
  held Backlog (second ++ last) -> held Index last ->
  G.accepts_task g = true -> ~ T.terminal actor stamp verification text u ->
  path j w true suffix k x f ->
  path g t b (first ++ second ++ last ++ Attach :: suffix) k x f.
Proof.
  intros A B C Gok Tok Iok Allows Open Later.
  pose proof (concatenate _ _ _ _ _ _ _ _ _ _ _ B C) as BC.
  pose proof (concatenate _ _ _ _ _ _ _ _ _ _ _ A BC) as ABC.
  pose proof (proj1 (stable _ _ _ _ _ _ _ ABC) Gok) as GoalRead.
  pose proof (proj1 (proj2 (stable _ _ _ _ _ _ _ BC)) Tok) as TaskRead.
  pose proof (proj2 (proj2 (stable _ _ _ _ _ _ _ C)) Iok) as LinkRead.
  subst j w d. eapply concatenate; [exact A|].
  eapply concatenate; [exact B|]. eapply concatenate; [exact C|].
  now apply Link.
Qed.
End Acquisition.

Theorem missing_goal_check_control :
  example_run G.Executing T.Todo false [Goal G.Drop] G.Dropped T.Todo false /\
  G.accepts_task G.Executing = true /\
  held Backlog [Goal G.Drop] /\ held Index [Goal G.Drop] /\
  ~ held Goals [Goal G.Drop] /\
  ~ example_run G.Dropped T.Todo false [Attach] G.Dropped T.Todo true.
Proof.
  split.
  - eapply Advance with (h := G.Dropped); [apply G.Step_move; reflexivity|constructor].
  - repeat split.
    + constructor; [discriminate|constructor].
    + constructor; [discriminate|constructor].
    + intros Held. inversion Held; simpl in *; auto.
    + apply closed_refuses_link. auto.
Qed.
(** Claiming in the first window is permitted even though the Goal has
    already been read. The later backlog observation sees that claim. *)
Theorem claim_between_reads :
  example_run G.Executing T.Todo false [Work (T.Ev_agent T.Claim); Attach]
    G.Executing (T.Claimed 1 2) true.
Proof.
  refine (serialized_attachment G.Executing T.Todo false [Work (T.Ev_agent T.Claim)]
    G.Executing (T.Claimed 1 2) false [] G.Executing (T.Claimed 1 2)
    [] G.Executing (T.Claimed 1 2) false [] G.Executing (T.Claimed 1 2) true
    _ _ _ _ _ _ _ _ _).
  - eapply Progress with (u := T.Claimed 1 2); [|constructor].
    exact (T.Step_agent nat nat nat nat nat (fun _ => 7) (Nat.eqb 1) 1 0 2 None T.Claim
      T.Todo (T.Build_decision (T.Claimed 1 2) (Some 0)) eq_refl).
  - constructor.
  - constructor.
  - constructor; [discriminate|constructor].
  - constructor.
  - constructor.
  - reflexivity.
  - simpl. auto.
  - constructor.
Qed.
End Membership.

(** One allocation covers a single request, or all members of a
    mixed batch. The projection uses numeric Task ids after decoding
    and normalized Goal ids. Its link relation ignores row order. *)
Module Creation.
Section Batch.
Context {goal actor stamp verification text : Type}.
Variable phase : goal -> G.phase.
Local Abbreviation status := (T.status actor stamp verification text).
Definition allowed (request : option goal) :=
  match request with None => True | Some id => G.accepts_task (phase id) = true end.
Definition new_rows first (requests : list (option goal)) : list (nat * status) :=
  map (fun n => (n, T.Todo)) (seq first (length requests)).
Definition membership (prior : nat -> goal -> Prop) first requests n id :=
  prior n id \/ exists offset, n = first + offset /\ nth_error requests offset = Some (Some id).

Lemma select_new first count n :
  In n (seq first count) ->
  filter (T.hit actor nat stamp verification text Nat.eqb (fun x => x) n)
    (map (fun i => (i, T.Todo)) (seq first count)) = [(n,T.Todo)].
Proof.
  remember (seq first count) as ids.
  assert (ND : NoDup ids) by (subst; apply seq_NoDup).
  unfold T.hit. clear Heqids. induction ND as [|i ids NotIn ND IH]; [contradiction|].
  simpl. intros [Same|Later].
  - subst i. rewrite Nat.eqb_refl. f_equal.
    clear IH ND. induction ids as [|j tail IH]; [reflexivity|].
    simpl in *. destruct (Nat.eqb j n) eqn:E.
    + apply Nat.eqb_eq in E. tauto.
    + apply IH. tauto.
  - destruct (Nat.eqb i n) eqn:E.
    + apply Nat.eqb_eq in E. subst i. contradiction.
    + now apply IH.
Qed.


(** The first scan reserves numbers even when no live row names them.
    Between allocation and commit, other references may have appeared.
    The final check tests the whole proposed range under the index lease,
    not the older maximum. *)
Definition vacant first count (seen : nat -> bool) :=
  T.creation_available seen (seq first count).

Theorem vacant_iff first count seen :
  vacant first count seen = true <->
  forall i, i < count -> seen (first + i) = false.
Proof.
  unfold vacant. rewrite T.creation_available_iff.
  split.
  - intros Free i Bound. apply Free. apply in_seq. lia.
  - intros Free n Range. apply in_seq in Range.
    specialize (Free (n-first) ltac:(lia)).
    now replace (first + (n-first)) with n in Free by lia.
Qed.

Lemma maximum_includes seed ids n :
  seed <= fold_left Nat.max ids seed /\
  (In n ids -> n <= fold_left Nat.max ids seed).
Proof.
  revert seed. induction ids as [|m ids IH]; intro seed; simpl.
  - intuition lia.
  - specialize (IH (Nat.max seed m)). intuition lia.
Qed.

Theorem reserved_range ceiling initial ids count first seen :
  T.allocation_start ceiling (fold_left Nat.max ids initial) count = Some first ->
  (forall n, seen n = true -> In n ids) ->
  vacant first count seen = true.
Proof.
  intros Allocate All. apply vacant_iff. intros i Bound.
  destruct (seen (first + i)) eqn:E; [|reflexivity].
  pose proof (proj2 (maximum_includes initial ids _) (All _ E)).
  pose proof (T.allocation_fresh_and_bounded _ _ _ _ _ Allocate Bound). lia.
Qed.

Theorem late_link_refuses first count seen i :
  i < count -> seen (first + i) = true -> vacant first count seen = false.
Proof.
  intros Bound Present.
  destruct (vacant first count seen) eqn:Check; [|reflexivity].
  rewrite vacant_iff in Check. specialize (Check i Bound). congruence.
Qed.

Theorem published_member ceiling highest first requests earlier (prior : nat -> goal -> Prop) seen offset request :
  T.allocation_start ceiling highest (length requests) = Some first ->
  Forall allowed requests ->
  (forall row, In row earlier -> fst row <= highest) ->
  (forall n id, prior n id -> seen n = true) ->
  vacant first (length requests) seen = true ->
  nth_error requests offset = Some request ->
  let n := first + offset in
  T.lookup actor nat stamp verification text Nat.eqb (fun x => x) n
    (earlier ++ new_rows first requests) = T.Unique (n,T.Todo) /\
  (forall id, membership prior first requests n id <-> request = Some id) /\
  forall id, request = Some id ->
    @run actor nat stamp verification text (phase id) T.Todo false
      [Attach] (phase id) T.Todo true.
Proof.
  intros Allocate Allowed Old Links Check At n.
  assert (Bound : offset < length requests).
  { apply nth_error_Some. rewrite At. discriminate. }
  destruct (T.allocation_fresh_and_bounded _ _ _ _ _ Allocate Bound) as [Fresh _].
  unfold n. split.
  - unfold T.lookup, new_rows. rewrite T.locate_exact, filter_app.
    rewrite select_new by (apply in_seq; lia).
    assert (Empty :
      filter (T.hit actor nat stamp verification text Nat.eqb (fun x => x)
        (first + offset)) earlier = []).
    { unfold T.hit. clear -Old Fresh. induction earlier as [|[m s] tail IH]; [reflexivity|].
      specialize (IH (fun r I => Old r (or_intror I))).
      specialize (Old (m,s) (or_introl eq_refl)). simpl in *.
      destruct (Nat.eqb m (first + offset)) eqn:E; [apply Nat.eqb_eq in E; lia|exact IH]. }
    now rewrite Empty.
  - split.
    + intro id. split.
      * intros [Stale|[i [Same Entry]]].
        -- rewrite vacant_iff in Check. specialize (Check offset Bound).
           specialize (Links _ _ Stale). congruence.
        -- assert (i = offset) by lia. subst i. congruence.
      * intro Eq. right. exists offset. split; congruence.
    + intros id Eq. subst request.
      apply Link; [|simpl; auto|constructor].
      rewrite Forall_forall in Allowed. apply (Allowed (Some id)).
      eapply nth_error_In. exact At.
Qed.

Theorem leftover_link_control (id : goal) :
  T.allocation_start 2 0 1 = Some 1 /\
  membership (fun n g => n = 1 /\ g = id) 1 [None] 1 id.
Proof. split; [reflexivity|left; auto]. Qed.
End Batch.
End Creation.

(** A verification request belongs to one accepted submission and one
    producer tree. The request and Task record are separate I/O actions.
    This model starts after note/handoff validation and covers artifact-
    bearing submissions. [committed] is the transaction's success bit. *)
From MascSandboxProfile Require SandboxProfileLaws.
Module Capture.
Module S := SandboxProfileLaws.
Module E := S.Evidence.

Definition endpoint p :=
  match S.tree_location_of_profile p with
  | S.Loc_endpoint_owned => true
  | S.Loc_shared_mount => false
  end.

Section Submission.
Context {actor task_id stamp verification text snapshot error : Type}.
Local Abbreviation state := (T.status actor stamp verification text).
Variable resolve : actor -> E.origin S.sandbox_profile snapshot error.
Variable profile : snapshot -> S.sandbox_profile.
Variable belongs : actor -> snapshot -> bool.
Variable allocate : unit -> verification.
Variable authorized : actor -> bool.
Variable sender : actor.
Variable id : task_id.
Variable submitted : stamp.

Definition tree owner :=
  E.select endpoint profile (belongs owner) (resolve owner).

Definition held (s : state) :=
  match s with
  | T.Claimed a t | T.InProgress a t | T.AwaitingVerification a t _ _ => Some (a,t)
  | T.Todo | T.Done _ _ _ | T.Cancelled _ _ _ => None
  end.

Definition candidate (s : state) :=
  match T.decide actor task_id stamp verification text allocate authorized sender id
                 s T.Submit_for_verification submitted None with
  | T.Ok_out d =>
    match T.new_status d with
    | T.AwaitingVerification a t _ v => Some (a,t,v)
    | _ => None
    end
  | T.Err_out _ => None
  end.

Theorem candidate_iff s a t v :
  candidate s = Some (a,t,v) <->
  held s = Some (a,t) /\ authorized a = true /\ v = allocate tt.
Proof.
  unfold candidate. destruct s as [|b b0|b b0|b b0 at0 old|b t0 n|b t0 n]; simpl;
    try (split; [discriminate|intros [F _]; discriminate]);
    destruct (authorized b) eqn:Auth; simpl; split;
    try solve [discriminate | intros [Row [Act Ticket]]; inversion Row; subst; congruence
              | intro H; inversion H; subst; auto].
Qed.

Definition permitted (source : E.source snapshot error) :=
  match source with E.Refused _ => false | _ => true end.

Definition prepare s :=
  match candidate s with
  | None => None
  | Some (a,t,v) =>
    let reader := tree a in
    if permitted reader then Some (a,t,v,reader) else None
  end.

Theorem prepared_iff s a t v reader :
  prepare s = Some (a,t,v,reader) <->
  held s = Some (a,t) /\ authorized a = true /\ v = allocate tt /\
  tree a = reader /\ permitted reader = true.
Proof.
  unfold prepare. split.
  - destruct (candidate s) as [[[b u] w]|] eqn:Row; [|discriminate].
    destruct (permitted (tree b)) eqn:Allowed; [|discriminate].
    intro Eq. inversion Eq; subst. apply candidate_iff in Row. tauto.
  - intros [Held [Auth [Ticket [<- Allowed]]]].
    rewrite (proj2 (candidate_iff s a t v) (conj Held (conj Auth Ticket))), Allowed.
    reflexivity.
Qed.

Theorem endpoint_submission_iff s a t v m :
  prepare s = Some (a,t,v,E.Endpoint_tree m) <->
  held s = Some (a,t) /\ authorized a = true /\ v = allocate tt /\
  resolve a = E.Current m /\ belongs a m = true /\
  (profile m = S.Prof_micro_vm \/ profile m = S.Prof_remote_ssh).
Proof.
  rewrite prepared_iff. unfold tree. rewrite E.endpoint_exact.
  simpl. unfold endpoint. destruct (profile m); intuition discriminate.
Qed.

Theorem host_submission_iff s a t v :
  prepare s = Some (a,t,v,E.Agent_tree) \/
  prepare s = Some (a,t,v,E.Shared_tree) <->
  held s = Some (a,t) /\ authorized a = true /\ v = allocate tt /\
  (resolve a = E.Ordinary \/ resolve a = E.Declared S.Prof_docker \/
   exists m, resolve a = E.Current m /\ belongs a m = true /\ profile m = S.Prof_docker).
Proof.
  assert (Routes : tree a = E.Agent_tree \/ tree a = E.Shared_tree <->
     resolve a = E.Ordinary \/ resolve a = E.Declared S.Prof_docker \/
     exists m, resolve a = E.Current m /\ belongs a m = true /\ profile m = S.Prof_docker).
  { unfold tree. rewrite E.host_exact.
    assert (Docker : forall p, endpoint p = false <-> p = S.Prof_docker).
    { intros []; simpl; intuition discriminate. }
    split.
    - intros [Plain|[[p [Read Same]]|[m [Read [Own Same]]]]]; auto.
      + apply Docker in Same. subst. auto.
      + right; right. exists m. rewrite <- Docker. auto.
    - intros [Plain|[Declared|[m [Read [Own Same]]]]]; auto.
      + right; left. exists S.Prof_docker; auto.
      + right; right. exists m. rewrite Docker. auto. }
  rewrite !prepared_iff, <- Routes. simpl. tauto.
Qed.

(** The evidence is read with no lock held, so [later], the row under the next
    look, need not be the row that asked for it. An obligation names the row
    that it was decided on. *)
Definition owed (s : state) := option_map (fun row => (s, fst (fst row))) (candidate s).

(** So what is written was asked for by the same row: the producer, its ticket
    and its tree are the ones that were read for. *)
Theorem evidence_read_before_the_lock_fits_the_commit {found : Type}
    (same : state * actor -> state * actor -> bool) s a t v reader (read : found) later o kept :
  (forall x y, same x y = true -> x = y) ->
  prepare s = Some (a,t,v,reader) ->
  T.Reading.next same (Some ((s, a), read)) (owed later) = T.Reading.Commit (Some (o, kept)) ->
  o = (s, a) /\ kept = read /\ prepare later = Some (a,t,v,reader).
Proof.
  intros Exact Ready Step.
  apply T.Reading.a_request_holds_what_was_read_for_it in Step as [Owed (r & Read & Same)].
  inversion Read; subst r kept. apply Exact in Same. subst o. unfold owed in Owed.
  destruct (candidate later) as [row|]; [|discriminate].
  simpl in Owed. injection Owed as Row _. rewrite Row. auto.
Qed.

(** A submission that was accepted while an older one was still being read is
    not replaced by it. *)
Theorem a_newer_submission_stays {found : Type}
    (same : state * actor -> state * actor -> bool) s a (read : found) b since sent newer :
  (forall x y, same x y = true -> x = y) ->
  (forall c u m, s <> T.AwaitingVerification c u m newer) ->
  T.Reading.next same (Some ((s, a), read))
    (owed (T.AwaitingVerification b since sent newer)) = T.Reading.Overtaken.
Proof.
  intros Exact Fresh. apply T.Reading.overtaken_iff. exists (s, a), read.
  split; [reflexivity|]. intros o Owed. destruct (same (s, a) o) eqn:Same; [|reflexivity].
  apply Exact in Same. subst o. unfold owed in Owed.
  destruct (candidate _) as [row|]; [|discriminate].
  simpl in Owed. injection Owed as Row _. symmetry in Row. now apply Fresh in Row.
Qed.

Definition after (committed : bool) s :=
  match prepare s with
  | Some (a,t,v,_) => if committed then T.AwaitingVerification a t submitted v else s
  | None => s
  end.

Theorem refused_retains_task s a t reason committed :
  held s = Some (a,t) -> tree a = E.Refused reason ->
  prepare s = None /\ after committed s = s.
Proof.
  intros Held Block. unfold after, prepare.
  destruct (candidate s) as [[[b u] w]|] eqn:Row; [|auto].
  apply candidate_iff in Row. destruct Row as [Row _].
  rewrite Held in Row. inversion Row; subst. rewrite Block. auto.
Qed.

Theorem stale_after_capture s a t v reader auth eqb old verdict now notes :
  prepare s = Some (a,t,v,reader) -> eqb old v = false ->
  T.decide_verdict actor task_id stamp verification text auth eqb verdict id old
      (after true s) now notes = T.Err_out (T.Verification_id_mismatch old v).
Proof.
  intros Ready Old. unfold after. rewrite Ready.
  now apply T.stale_verdict_refused.
Qed.

Theorem approved_producer s a t v reader eqb now notes :
  prepare s = Some (a,t,v,reader) -> eqb v v = true ->
  T.decide_verdict actor task_id stamp verification text true eqb T.Verdict_approved
    id v (after true s) now notes =
  T.Ok_out (T.Build_verdict_outcome
    (T.Build_decision (T.Done a now notes) None) a v).
Proof.
  intros Ready Same. unfold after. rewrite Ready. simpl. now rewrite Same.
Qed.
End Submission.
End Capture.

(** Review is a second observation. A later attempt may see a different
    tree, but the recorded question retains its producer and ticket. *)
Module Review.
Module E := Capture.E.
Definition matches {A I V : Type} (actor_eq : A -> A -> bool)
    (task_eq : I -> I -> bool) (ticket_eq : V -> V -> bool)
    (a : A) (i : I) (v : V) (b : A) (j : I) (w : V) :=
  actor_eq a b && task_eq i j && ticket_eq v w.

Section Binding.
Context {A I U V Text R Err : Type}.
Variable read : A -> R + Err.
Variable allocate : unit -> V.
Variable same : A -> bool.
Variable caller : A.
Variable task : I.
Variable submitted : U.
Variable actor_eq : A -> A -> bool.
Variable task_eq : I -> I -> bool.
Variable ticket_eq : V -> V -> bool.

Definition lookup (s : T.status A U V Text) b j w items :=
  match Capture.candidate allocate same caller task submitted s with
  | None => None
  | Some (a,_,v) =>
    if matches actor_eq task_eq ticket_eq a task v b j w
    then Some (E.choose_review (read a) items)
    else None
  end.

Theorem limited_exact s b j w items :
  lookup s b j w items = Some E.Evidence_only <->
  exists a t err,
    Capture.held s = Some (a,t) /\ same a = true /\
    actor_eq a b = true /\ task_eq task j = true /\ ticket_eq (allocate tt) w = true /\
    read a = inr err /\ items <> [] /\
    Forall (fun i => i = E.Note \/ i = E.Collaboration) items.
Proof.
  unfold lookup, matches. split.
  - destruct (Capture.candidate allocate same caller task submitted s)
      as [[[a t] v]|] eqn:Row; [|discriminate].
    apply Capture.candidate_iff in Row. destruct Row as [Owner [Accepted ->]].
    destruct (actor_eq a b && task_eq task j && ticket_eq (allocate tt) w)
      eqn:Match; [|discriminate].
    rewrite !andb_true_iff in Match.
    destruct (read a) as [route|err] eqn:Read; [discriminate|].
    intro Eq. inversion Eq as [Only]. apply E.recorded_only_iff in Only.
    exists a, t, err. tauto.
  - intros (a & t & err & Owner & Accepted & Actor & Row & Ticket & Read & Nonempty & Items).
    rewrite (proj2 (Capture.candidate_iff allocate same caller task submitted s a t
      (allocate tt)) (conj Owner (conj Accepted eq_refl))).
    rewrite Actor, Row, Ticket, Read. cbn [andb].
    now rewrite (proj2 (@E.recorded_only_iff R Err items err) (conj Nonempty Items)).
Qed.

Theorem live_requires_current_route s b j w items r :
  lookup s b j w items = Some (E.Live r) ->
  exists a t, Capture.held s = Some (a,t) /\ same a = true /\
    matches actor_eq task_eq ticket_eq a task (allocate tt) b j w = true /\
    read a = inl r.
Proof.
  unfold lookup.
  destruct (Capture.candidate allocate same caller task submitted s)
    as [[[a t] v]|] eqn:Row; [|discriminate].
  apply Capture.candidate_iff in Row. destruct Row as [Owner [Accepted ->]].
  destruct (matches actor_eq task_eq ticket_eq a task (allocate tt) b j w)
    eqn:Valid; [|discriminate].
  intro Eq. inversion Eq as [Live]. apply E.live_exact in Live.
  exists a,t. auto.
Qed.
End Binding.

Theorem no_mixed_file_fallback {R Err : Type} (e : Err) before after :
  @E.choose_review R Err (inr e) (before ++ E.File_item :: after) = E.Unavailable e.
Proof.
  assert (Deny : forallb E.recorded (before ++ E.File_item :: after) = false).
  { rewrite forallb_app. simpl. apply andb_false_r. }
  destruct (before ++ E.File_item :: after) as [|i items]; [reflexivity|].
  unfold E.choose_review. now rewrite Deny.
Qed.
End Review.
