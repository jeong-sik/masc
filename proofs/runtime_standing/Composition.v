(** From the Keeper's provider return to the next walk and the
    account view. The producer supplies a start from the same host
    clock as the failure, and a CAS retry uses the original stamp. *)
From Stdlib Require Import List Bool Sorted Sorting.Permutation.
From MascCuratorNarrowing Require CuratorNarrowingLaws.
From MascRuntimeStanding Require RuntimeStandingLaws.
From MascTurnPhase Require Composition.
Import ListNotations.
Module L := RuntimeStandingLaws.
Module W := L.Publication.
Module H := L.Waits.
Module T := MascTurnPhase.Composition.
Module D := T.Provider.

Module Return.
Section Candidate.
Context {time recorder : Type} (lt : time -> time -> bool).
Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

Definition wait := (time * time)%type.
Definition stamp : wait -> time := fst.
Definition deadline : wait -> time := snd.
Definition provider (w : wait) := L.Build_rate_limit time (stamp w) (Some (deadline w)).
Definition insert n (retry : option time) held :=
  let active := H.active lt deadline n held in
  match retry with
  | Some until => H.add lt stamp deadline (n, until) active
  | None => active
  end.

Record state := {
  boundary : option time;
  facts : L.cell time recorder;
  waits : list wait
}.

Inductive event :=
| Result (kind : D.result) (started ended : time)
| Unstarted (ended : time)
| Failure (noted : time) (reason : L.attempt_failure) (owner : recorder)
| Limit (noted : time) (retry_ends : option time)
| Read (now : time).

(** The successful result and checkpoint cases carry the provider turn
    witness in [Keeper_turn_driver.run_result_answered]. The input stop
    and typed input error do not. The audit's Done alone cannot tell. *)
Definition start e :=
  match e with
  | Result r s _ => if D.needs_input r then None else Some s
  | _ => None
  end.

Definition publish (x : state) noted (write : L.cell time recorder -> L.cell time recorder)
    (hold : list wait -> list wait) :=
  if W.eligible lt x.(boundary) noted then
    {| boundary := x.(boundary); facts := write x.(facts); waits := hold x.(waits) |}
  else x.

Definition step x e :=
  match e with
  | Result r s t =>
    if D.needs_input r then x else
    {| boundary := W.extend lt x.(boundary) (Some s);
       facts := L.note_answered time lt recorder (Some s) t x.(facts);
       waits := H.clear lt stamp s x.(waits) |}
  | Unstarted t =>
    {| boundary := x.(boundary);
       facts := L.note_answered time lt recorder None t x.(facts); waits := x.(waits) |}
  | Failure n reason owner =>
    publish x n (L.note_failed_attempt time lt recorder n reason owner) id
  | Limit n retry => publish x n (L.note_rate_limit time lt recorder n retry) (insert n retry)
  | Read now =>
    {| boundary := x.(boundary); facts := x.(facts);
       waits := H.active lt deadline now x.(waits) |}
  end.

Definition run := fold_left step.

Theorem provider_result x intervals r s t :
  let next := step x (Result r s t) in
  T.G.follows T.F.init_composite
    (D.audit (T.K.Phase_executable T.K.Running) intervals r) (D.outcome r) /\
  T.F.ocaml_composite_safety_inv (D.outcome r) /\
  (D.needs_input r = true -> D.deferred r = true /\ next = x) /\
  (D.needs_input r = false ->
    next.(boundary) = W.extend lt x.(boundary) (Some s) /\
    L.c_success time recorder next.(facts) =
      W.latest lt (L.an_at time) (L.Build_answered time (Some s) t)
          (L.c_success time recorder x.(facts))).
Proof.
  intro next. destruct (D.close_running intervals r) as [A [_ [I _]]].
  split; [exact A|]. split; [exact I|].
  split.
  - destruct r; simpl; intuition discriminate.
  - intro N. unfold next, step. rewrite N. split; [reflexivity|].
    apply W.success_projection.
Qed.

Theorem input_preserves_even_when_done x s t :
  D.outcome D.Answer = D.outcome D.AwaitInput /\
  step x (Result D.AwaitInput s t) = x /\
  step x (Result D.InputError s t) = x /\
  step x (Result D.Checkpoint s t) = step x (Result D.Answer s t).
Proof. repeat split. Qed.

Theorem boundary_of_run events x :
  boundary (run events x) = fold_left (W.extend lt) (map start events) (boundary x).
Proof.
  revert x. induction events as [|e rest IH]; intro x; [reflexivity|].
  change (boundary (run rest (step x e)) =
          fold_left (W.extend lt) (map start rest) (W.extend lt (boundary x) (start e))).
  rewrite IH. f_equal. destruct x as [b c held].
  destruct e as [r s t|t|n reason owner|n retry|now]; simpl.
  - destruct r, b; reflexivity.
  - destruct b; reflexivity.
  - unfold publish; simpl. destruct b; destruct (W.eligible _ _ _); reflexivity.
  - unfold publish; simpl. destruct b; destruct (W.eligible _ _ _); reflexivity.
  - destruct b; reflexivity.
Qed.

(** The guard surrounds the entire producer update, including the
    separate list of binding provider waits. No stalled writer can add
    back a cleared observation after an arbitrary suffix of other CASes. *)
Theorem delayed_write x before after r s t n write hold :
  D.needs_input r = false -> lt n s = true ->
  let current := run (before ++ Result r s t :: after) x in
  publish current n write hold = current.
Proof.
  intros Answer Earlier current. unfold publish, current.
  rewrite boundary_of_run, map_app. simpl. unfold start at 1. rewrite Answer.
  rewrite (W.older_stays_cleared lt trans cotrans _ _ _ s n Earlier). reflexivity.
Qed.

Lemma failure_before_answer c n reason owner s t :
  lt n s = true ->
  L.note_answered time lt recorder (Some s) t
    (L.note_failed_attempt time lt recorder n reason owner c) =
  L.note_answered time lt recorder (Some s) t c.
Proof.
  intro Old. destruct c as [rate [held|] answer].
  - unfold L.note_failed_attempt; simpl.
    destruct (lt n (L.fa_noted_at _ _ held)) eqn:E; [reflexivity|].
    destruct (cotrans n (L.fa_noted_at _ _ held) s Old) as [Bad|H]; [congruence|].
    unfold L.note_answered, L.clear_before_answered_attempt; simpl. rewrite Old, H. reflexivity.
  - unfold L.note_answered, L.clear_before_answered_attempt, L.note_failed_attempt; simpl.
    rewrite Old. reflexivity.
Qed.

Theorem publication_order x r s t n reason owner :
  D.needs_input r = false -> lt n s = true ->
  let reply := Result r s t in
  let mark := Failure n reason owner in
  step (step x mark) reply = step (step x reply) mark /\
  step (step x reply) mark = step x reply.
Proof.
  intros Answer Earlier reply mark.
  assert (Delayed : step (step x reply) mark = step x reply).
  { exact (delayed_write x [] [] r s t n
             (L.note_failed_attempt time lt recorder n reason owner) id Answer Earlier). }
  rewrite Delayed. split; [|reflexivity].
  unfold reply, mark, step, publish. rewrite Answer.
  destruct (W.eligible lt (boundary x) n); [|reflexivity].
  cbn [boundary facts]. rewrite failure_before_answer by assumption. reflexivity.
Qed.

Theorem late_rate_limit x before after r s t n retry :
  D.needs_input r = false -> lt n s = true ->
  let current := run (before ++ Result r s t :: after) x in
  step current (Limit n retry) = current.
Proof.
  intros Answer Earlier current. exact (delayed_write x before after r s t n
    (L.note_rate_limit time lt recorder n retry) (insert n retry) Answer Earlier).
Qed.

(** A read only trims the live provider waits. Dated evidence has one
    authority for display and scheduling. The raw cell retains its stamp
    to order future writes even when its wait has expired. *)
Definition undated (cell : L.cell time recorder) :=
  match L.c_rate time recorder cell with
  | Some r =>
    match L.rl_retry_ends time r with Some _ => None | None => Some r end
  | None => None
  end.

Theorem read_cannot_revive x now latest n :
  L.c_rate time recorder x.(facts) = Some latest ->
  lt n (L.rl_noted_at time latest) = true ->
  H.active lt deadline now x.(waits) = [] ->
  step (step x (Read now)) (Limit n None) = step x (Read now).
Proof.
  intros Last Earlier Expired. unfold step, publish. simpl. rewrite Expired.
  destruct (W.eligible lt (boundary x) n); [|reflexivity].
  unfold L.note_rate_limit. now rewrite Last, Earlier.
Qed.

Definition effective now x :=
  let seen := step x (Read now) in
  let cell := seen.(facts) in
  L.Build_cell time recorder
    (H.project provider seen.(waits) (undated cell))
    (L.c_failed time recorder cell) (L.c_success time recorder cell).

Context (same : recorder -> recorder -> bool) (rest : L.rate_limit time -> time).
Definition displayed now x :=
  let seen := step x (Read now) in
  let cell := seen.(facts) in
  let floor_end r :=
    match L.rl_retry_ends time r with
    | Some _ => None
    | None => Some (rest r)
    end in
  L.Build_cell time recorder
    (H.display lt deadline provider floor_end seen.(waits) (undated cell))
    (L.c_failed time recorder cell) (L.c_success time recorder cell).
Definition screen now account scope x :=
  L.runtime_standing time lt recorder rest now account scope (displayed now x).
Definition order now scope walk x :=
  L.demotion_at time lt recorder same rest now walk scope (effective now x).

Theorem late_failure_preserves_views x before after r s t n reason owner
    now account scope walk prefix suffix :
  D.needs_input r = false -> lt n s = true ->
  let current := run (before ++ Result r s t :: after) x in
  let next := step current (Failure n reason owner) in
  let summary := fun y => L.account_standing time lt now account scope
      (prefix ++ screen now account scope y :: suffix) in
  order now scope walk next = order now scope walk current /\
  screen now account scope next = screen now account scope current /\
  summary next = summary current.
Proof.
  intros Answer Earlier current next summary.
  assert (E : next = current).
  { exact (delayed_write x before after r s t n
      (L.note_failed_attempt time lt recorder n reason owner) id Answer Earlier). }
  rewrite E. repeat split.
Qed.

(** A control on the concrete boundary. With a single healthy account,
    the same delayed write can make both views Blocked precisely when
    its stamp is at or beyond the start. A fresh walk by its recorder
    keeps its place even then. *)
Definition initial := {| boundary := None; facts := L.empty_cell time recorder; waits := [] |}.
Definition ordered x := H.ordered lt stamp deadline x.(waits).
Lemma step_ordered x e : ordered x -> ordered (step x e).
Proof.
  unfold ordered. intro Ord. destruct e as [r s t|t|n reason owner|n retry|now].
  - simpl. destruct (D.needs_input r); [assumption|]. apply H.clear_ordered. exact Ord.
  - exact Ord.
  - simpl. unfold publish. destruct (W.eligible lt (boundary x) n); exact Ord.
  - simpl. unfold publish. destruct (W.eligible lt (boundary x) n); [|assumption].
    cbn [waits]. unfold insert. destruct retry.
    + apply H.add_ordered; [assumption|]. apply H.active_ordered. exact Ord.
    + apply H.active_ordered. exact Ord.
  - apply H.active_ordered. exact Ord.
Qed.

Theorem run_ordered events :
  ordered (run events initial).
Proof.
  assert (All : forall es x, ordered x -> ordered (run es x)).
  { induction es as [|e tail IH]; intros x Hx; [exact Hx|].
    apply IH. apply step_ordered. exact Hx. }
  apply All. constructor.
Qed.

Theorem wait_projection events now :
  let x := run events initial in
  Exists (fun w => lt now (deadline w) = true) x.(waits) ->
  exists first others,
    x.(waits) = first :: others /\ lt now (deadline first) = true /\
    Forall (fun other => lt (deadline other) (deadline first) = true) others /\
    L.c_rate time recorder (effective now x) = Some (provider first).
Proof.
  intros x Known. pose proof (run_ordered events) as Ord. fold x in Ord.
  unfold ordered in Ord. apply (proj2 (H.active_iff lt stamp deadline trans _ _ Ord)) in Known.
  destruct (H.active lt deadline now (waits x)) as [|first others] eqn:E; [congruence|].
  destruct (H.head_latest lt stamp deadline _ _ _ _ Ord E) as [Live Head].
  exists first, others. unfold effective. cbn [step waits facts]. rewrite E.
  unfold H.active in E. destruct (waits x) as [|w ws]; [discriminate|].
  destruct (lt now (deadline w)); [|discriminate]. repeat split; assumption.
Qed.

Definition singleton now x :=
  option_map (L.st_state time)
    (L.account_standing time lt now L.no_account_facts None
      [screen now L.no_account_facts None x]).

Theorem answered_then_failed r s t n reason owner walker now :
  D.needs_input r = false ->
  let done := step initial (Result r s t) in
  let delayed := step done (Failure n reason owner) in
  let classification := if lt n s then L.Verified else L.Blocked in
  L.st_state time (screen now L.no_account_facts None delayed) = classification /\
  singleton now delayed = Some classification /\
  order now None (L.Fresh_walk_by recorder walker) delayed =
    if lt n s || same walker owner then L.Not_demoted else L.Failed_without_rest.
Proof.
  intros Answer done delayed classification.
  unfold delayed, done, step, classification. rewrite Answer.
  unfold publish, initial, W.eligible, W.extend; cbn [boundary facts].
  destruct (lt n s), (same walker owner) eqn:E;
    unfold singleton, screen, order, L.demotion_at, L.failed_attempt_demotion;
    simpl; try rewrite E; repeat split.
Qed.

Theorem input_cannot_clear_a_failure r s t n reason owner now :
  D.needs_input r = true ->
  let failed := step initial (Failure n reason owner) in
  singleton now (step failed (Result r s t)) = Some L.Blocked.
Proof. intros Input failed. unfold step. rewrite Input. reflexivity. Qed.

End Candidate.
(** The latest 429 has expired. An earlier, longer wait still
    determines the display and the next candidate's position. *)
Theorem overlapping_deadlines :
  let x := @step nat unit Nat.ltb
     (step Nat.ltb initial (Limit 10 (Some 310))) (Limit 11 (Some 13)) in
  let deadline_of r := match L.rl_retry_ends nat r with Some n => n | None => 0 end in
  L.c_rate nat unit (facts (step Nat.ltb x (Read 14))) = Some (L.Build_rate_limit nat 11 (Some 13)) /\
  L.c_rate nat unit (effective Nat.ltb 14 x) =
    Some (L.Build_rate_limit nat 10 (Some 310)) /\
  singleton Nat.ltb deadline_of 14 x = Some L.Deferred /\
  order Nat.ltb (fun _ _ => true) deadline_of 14 None (L.Every_mark_demotes unit) x =
    L.Told_to_rest /\
  singleton Nat.ltb deadline_of 310 x = Some L.Unverified.
Proof. repeat split. Qed.

(** A local floor can outlast the provider's hard hold. The first
    refresh still removes the raw provider time, then the floor. *)
Theorem mixed_deadlines :
  let x := @step nat unit Nat.ltb
     (step Nat.ltb initial (Limit 10 (Some 20))) (Limit 11 None) in
  let rest r := match L.rl_retry_ends nat r with
                | Some n => n | None => L.rl_noted_at nat r + 60 end in
  let view now := screen Nat.ltb rest now L.no_account_facts None x in
  let wake now := L.next_change nat Nat.ltb unit rest now None (effective Nat.ltb now x) in
  L.st_until nat (view 12) = Some (71, L.By_masc) /\
  L.c_rate nat unit (effective Nat.ltb 12 x) =
    Some (L.Build_rate_limit nat 10 (Some 20)) /\
  wake 12 = Some 20 /\
  L.st_until nat (view 20) = Some (71, L.By_masc) /\
  wake 20 = Some 71 /\ wake 71 = None /\
  L.st_state nat (view 71) = L.Unverified.
Proof. repeat split. Qed.

Theorem expired_provider_and_delayed_floor :
  let x := @step nat unit Nat.ltb initial (Limit 11 (Some 12)) in
  let y := step Nat.ltb x (Read 12) in
  let delayed z := step Nat.ltb z (Limit 10 None) in
  effective Nat.ltb 13 (delayed y) = effective Nat.ltb 13 (delayed x) /\
  L.c_rate nat unit (effective Nat.ltb 11 y) = None /\
  L.c_rate nat unit (effective Nat.ltb 13 (delayed y)) = None /\
  L.c_rate nat unit (effective Nat.ltb 13 (step Nat.ltb y (Limit 10 (Some 40)))) =
    Some (L.Build_rate_limit nat 10 (Some 40)).
Proof. repeat split. Qed.
End Return.

(** Credential and undated quota observations have two separate locks.
    Both use the last answer time on a live scope, including answers with
    no known attempt start. The candidate's clearing boundary uses the
    start. A stated reset is a different fact, unchanged by an answer. *)
Module Scope.
Section Shared.
Context {time : Type} (lt : time -> time -> bool).
Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

Definition after_answer (boundary : option time) noted :=
  match boundary with None => true | Some answered => lt answered noted end.
Definition remember boundary t := W.extend lt boundary (Some t).

Lemma remember_later b t n :
  after_answer (remember b t) n = true ->
  after_answer b n = true /\ lt t n = true.
Proof.
  destruct b as [held|]; [|simpl; intuition].
  unfold remember, W.extend. destruct (lt t held) eqn:E; simpl; intro Later.
  - split; [exact Later|]. exact (trans t held n E Later).
  - destruct (cotrans t held n Later) as [Bad|H]; [congruence|auto].
Qed.

Theorem delayed_refusal before after b t n :
  lt t n = false ->
  after_answer (fold_left remember (before ++ t :: after) b) n = false.
Proof.
  intros Earlier. rewrite fold_left_app. simpl.
  assert (Keeps : forall xs start, after_answer (fold_left remember xs start) n = true ->
      after_answer start n = true).
  { induction xs; simpl; intros; [assumption|].
    apply remember_later with (t := a). apply IHxs. assumption. }
  destruct (after_answer _ _) eqn:H; [|reflexivity].
  apply Keeps in H. apply remember_later in H. intuition congruence.
Qed.

Definition retire (answered : time) (held : option time) :=
  match held with
  | Some mark => if lt answered mark then held else None
  | None => None
  end.

(** Between comparable marks in one store the more recent one wins.
    This part deliberately excludes probes and usage reads, which have
    their own precedence rules. *)
Definition record cutoff previous n :=
  if after_answer cutoff n && W.eligible lt previous n then Some n else previous.

Theorem answer_and_refusal b held t n :
  lt t n = false ->
  retire t (record b held n) = record (remember b t) (retire t held) n.
Proof.
  intro Earlier. unfold record.
  pose proof (delayed_refusal [] [] b t n Earlier) as Block. simpl in Block.
  rewrite Block. simpl.
  destruct (after_answer b n) eqn:Open; [|reflexivity].
  destruct held as [prev|]; simpl; [|rewrite Earlier; reflexivity].
  destruct (lt n prev) eqn:H; [reflexivity|].
  assert (P : lt t prev = false).
  { destruct (lt t prev) eqn:X; [|reflexivity].
    destruct (cotrans t n prev X); congruence. }
  simpl. rewrite Earlier, P. reflexivity.
Qed.

Theorem two_stores b1 b2 before1 after1 before2 after2 t n :
  lt t n = false ->
  let cred := fold_left remember (before1 ++ t :: after1) b1 in
  let quota := fold_left remember (before2 ++ t :: after2) b2 in
  after_answer cred n = false /\ after_answer quota n = false.
Proof. intros. split; apply delayed_refusal; assumption. Qed.

End Shared.
End Scope.

(** Single-path 429 with no other rest. The first two results share an
    end when the provider wait meets the local minimum. A shorter hint
    has a separate retry end, handled by [between_deadlines]. *)
Module Finalize.
Section Replay.
Context {time : Type} (lt : time -> time -> bool).

Theorem release_at_deadline (n end_at fallback : time) :
  lt end_at end_at = false ->
  let limited := @Return.step time unit lt Return.initial (Return.Limit n (Some end_at)) in
  let rest r := match L.rl_retry_ends time r with Some at_time => at_time | None => fallback end in
  L.c_rate time unit (Return.effective lt end_at limited) = None /\
  Return.singleton lt rest end_at limited = Some L.Unverified /\
  W.release lt end_at fallback (Some end_at) None = end_at.
Proof.
  intro E. unfold W.release, Return.singleton, Return.screen, Return.displayed,
    Return.effective, Return.step. simpl. rewrite E. repeat split.
Qed.

Theorem release_inside_wait n end_at now fallback :
  lt now end_at = true -> lt end_at end_at = false ->
  let limited := @Return.step time unit lt Return.initial (Return.Limit n (Some end_at)) in
  let rest r := match L.rl_retry_ends time r with Some at_time => at_time | None => fallback end in
  L.c_rate time unit (Return.effective lt now limited) =
    Some (L.Build_rate_limit time n (Some end_at)) /\
  L.st_until time (Return.screen lt rest now L.no_account_facts None limited) =
    Some (end_at, L.By_provider) /\
  W.release lt now fallback (Some end_at) None = end_at.
Proof.
  intros Live Tie. unfold W.release, Return.screen, Return.displayed, Return.effective,
    Return.step. simpl. rewrite Live. simpl.
  unfold L.runtime_standing, L.deferral, L.rate_rest_at, L.rate_rest.
  simpl. rewrite Tie. simpl. rewrite Live. repeat split.
Qed.

Theorem between_deadlines n provider_end retry_end now fallback :
  lt now provider_end = false -> lt now retry_end = true ->
  let limited := @Return.step time unit lt Return.initial (Return.Limit n (Some provider_end)) in
  L.c_rate time unit (Return.effective lt now limited) = None /\
  Return.singleton lt (fun _ => retry_end) now limited = Some L.Unverified /\
  W.release lt now fallback (Some retry_end) None = retry_end.
Proof.
  intros Past Pending. unfold W.release, Return.singleton, Return.screen,
    Return.displayed, Return.effective, Return.step. simpl.
  rewrite Past, Pending. repeat split.
Qed.

Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

(** On a stable dispatch with a serving path, the retry minimum still
    binds exactly when no later-started successful attempt exists. *)
Theorem retry_pending_iff {R : Type} (events : list (@Return.event time R)) n now floor :
  lt now floor = true ->
  W.floor_released lt now floor n
    (Return.boundary (Return.run lt events Return.initial)) = false <->
  Forall (fun s => W.eligible lt s n = true) (map Return.start events).
Proof.
  intro Pending. unfold W.floor_released. rewrite Pending, Return.boundary_of_run.
  simpl. rewrite Bool.negb_false_iff, W.all_starts by assumption. simpl. intuition.
Qed.

Theorem answer_releases_floor {R : Type} (x : @Return.state time R)
    before after r s t n now floor :
  D.needs_input r = false -> lt n s = true ->
  W.floor_released lt now floor n
    (Return.boundary (Return.run lt (before ++ Return.Result r s t :: after) x)) = true.
Proof.
  intros Answer Later. unfold W.floor_released.
  rewrite Return.boundary_of_run, map_app. simpl. unfold Return.start at 1. rewrite Answer.
  rewrite (W.older_stays_cleared lt trans cotrans _ _ _ s n Later).
  rewrite Bool.andb_false_r. reflexivity.
Qed.


(** A failed visit can be published only after another slot runs.
    Even with arbitrary intervening observations and reads, the
    slot cannot be reclassified by a cleared visit. *)
Theorem exact_after_advance {R : Type} (x : @Return.state time R)
    before after r s t n retry now rest scope :
  D.needs_input r = false -> lt n s = true ->
  let current := Return.run lt (before ++ Return.Result r s t :: after) x in
  let late := Return.step lt current (Return.Limit n retry) in
  let place y := L.Exact.place lt rest now scope (Return.effective lt now y) in
  let view y := Return.screen lt rest now L.no_account_facts scope y in
  place late = place current /\ view late = view current.
Proof.
  intros Answer Earlier current late place view. unfold late, current.
  rewrite (Return.late_rate_limit lt trans cotrans _ _ _ _ _ _ _ _ Answer Earlier).
  split; reflexivity.
Qed.

Theorem exact_between_deadlines (n provider_end retry_end now fallback : time) :
  lt now provider_end = false -> lt now retry_end = true ->
  let limited := @Return.step time unit lt Return.initial (Return.Limit n (Some provider_end)) in
  L.Exact.place lt (fun _ => retry_end) now None (Return.effective lt now limited)
    = L.Exact.Ready /\
  W.release lt now fallback (Some retry_end) None = retry_end /\
  W.floor_released lt now retry_end n (Return.boundary limited) = false.
Proof.
  intros Past Pending limited.
  destruct (between_deadlines n provider_end retry_end now fallback Past Pending)
    as [Absent [_ Release]].
  split; [|split; [exact Release|apply W.floor_pending; [exact Pending|reflexivity]]].
  unfold L.Exact.place, L.Exact.stated, L.Exact.rate_hold, L.observe.
  unfold L.deferral, L.rate_rest_at.
  fold limited in Absent. rewrite Absent. reflexivity.
Qed.
End Replay.
End Finalize.

(** Prefixes of the HTTP walk. A key identifies the frozen candidate
    cell, not the name of a slot in the live registry. This projection
    concerns candidate facts. A distinct key can still share an account. *)
Module Visit.
Section Walk.
Context {key time recorder : Type}
  (eq : forall a b : key, {a = b} + {a <> b}) (lt : time -> time -> bool).
Definition table := key -> @Return.state time recorder.
Inductive handoff :=
| Finished (k : key) (e : @Return.event time recorder)
| Interrupted (k : key).

Definition write (cells : table) (h : handoff) : table :=
  match h with
  | Finished k e => fun i => if eq k i then Return.step lt (cells i) e else cells i
  | Interrupted _ => cells
  end.
Definition replay := fold_left write.
Fixpoint events i hs :=
  match hs with
  | [] => []
  | Finished k e :: rest => if eq k i then e :: events i rest else events i rest
  | Interrupted _ :: rest => events i rest
  end.

Theorem projection i hs cells :
  replay hs cells i = Return.run lt (events i hs) (cells i).
Proof.
  revert cells. induction hs as [|[k e|k] hs IH]; intro cells; [reflexivity| |].
  - unfold replay in *. simpl. rewrite IH. unfold write. destruct (eq k i); reflexivity.
  - exact (IH cells).
Qed.

Theorem refused_then_interrupted cells before rest a b n until now delay :
  a <> b -> events a rest = [] -> events b rest = [] ->
  replay before cells a = Return.initial -> lt now until = true ->
  let stopped := replay (before ++ Finished a (Return.Limit n (Some until)) ::
    rest ++ [Interrupted b]) cells in
  L.Exact.place lt delay now None (Return.effective lt now (stopped a)) =
    L.Exact.Held until /\ stopped b = replay before cells b.
Proof.
  intros Distinct OtherA OtherB Fresh Live stopped.
  unfold stopped, replay. rewrite fold_left_app. simpl. rewrite fold_left_app. simpl.
  fold replay. rewrite !projection, OtherA, OtherB. simpl.
  destruct (eq a b) as [Equal|Different]; [contradiction|].
  destruct (eq a a) as [_|Impossible]; [|contradiction].
  rewrite projection in Fresh. rewrite Fresh. split; [|reflexivity].
  apply L.Exact.hold_iff.
  unfold L.Exact.stated, L.Exact.rate_hold, Return.effective.
  simpl. rewrite Live. simpl. rewrite Live. reflexivity.
Qed.

Theorem answered_then_interrupted cells before a b n until s t now delay :
  replay before cells a = Return.initial -> lt n s = true ->
  let stopped := replay (before ++ [Finished a (Return.Limit n until);
    Finished a (Return.Result D.Answer s t); Interrupted b]) cells in
  L.Exact.place lt delay now None (Return.effective lt now (stopped a)) =
    L.Exact.Ready /\
  L.c_success time recorder (Return.facts (stopped a)) =
    Some (L.Build_answered time (Some s) t).
Proof.
  intros Fresh Earlier stopped. unfold stopped, replay.
  rewrite fold_left_app. simpl. destruct (eq a a) as [_|Impossible]; [|contradiction].
  unfold replay in Fresh. rewrite Fresh.
  destruct until; cbv. all: rewrite Earlier; split; reflexivity.
Qed.
End Walk.
End Visit.

(** The quota table prunes entries on reads. An in-flight publisher
    keeps its interned key alive. Its next write compares against the
    same entry whether that entry is resting or already retired. *)
Module QuotaRead.
Section History.
Context {T : Type} (lt : T -> T -> bool).
Inductive window :=
| Stated (until : T)
| Observed (stamp until : T) (usage : bool).
Definition deadline w :=
  match w with Stated t | Observed _ t _ => t end.
Inductive entry := Clear | Active (w : window) | Retired (w : window).
Definition latest e :=
  match e with Clear => None | Active w | Retired w => Some w end.
Definition read now e :=
  match e with
  | Active w => if lt now (deadline w) then e else Retired w
  | Clear | Retired _ => e
  end.
Definition current e :=
  match e with Active w => Some w | Clear | Retired _ => None end.

Definition accepts last_answer previous stamp usage :=
  Scope.after_answer lt last_answer stamp &&
  match previous with
  | None => true
  | Some (Stated until) => W.eligible lt (Some until) stamp
  | Some (Observed n until measured) =>
    W.eligible lt (Some n) stamp &&
    (if measured && negb usage then W.eligible lt (Some until) stamp else true)
  end.

Inductive change :=
| Inspect (now : T)
| Record_reset (until : T)
| Record_observation (last_answer : option T) (stamp until : T) (usage : bool)
| Answer (stamp : T)
| Settle (same_payment : bool).
Definition retire e :=
  match e with
  | Active (Observed stamp until false) => Retired (Observed stamp until false)
  | _ => e
  end.
Definition step e c :=
  match c with
  | Inspect now => read now e
  | Record_reset until =>
    match latest e with
    | None => Active (Stated until)
    | Some (Stated n | Observed n _ _) =>
      if lt n until then Active (Stated until) else e
    end
  | Record_observation last n until usage =>
    if accepts last (latest e) n usage then Active (Observed n until usage) else e
  | Answer stamp =>
    match latest e with
    | Some (Observed n _ _) => if lt stamp n then e else Clear
    | _ => e
    end
  | Settle same_payment => if same_payment then retire e else e
  end.

Theorem pruning_keeps_order now e :
  latest (read now e) = latest e.
Proof.
  destruct e; simpl; [|destruct (lt now (deadline w))|]; reflexivity.
Qed.

Lemma write_congruent e e' c :
  latest e = latest e' -> latest (step e c) = latest (step e' c).
Proof.
  intro E. destruct c; simpl; [now rewrite !pruning_keeps_order| | | |].
  - rewrite E. destruct (latest e') as [[t|t u usage]|] eqn:F;
      try destruct (lt t until); congruence.
  - rewrite E. destruct (accepts _ _ _ _); auto.
  - rewrite E. destruct (latest e') as [[|n]|] eqn:F; [|destruct (lt stamp n)|]; congruence.
  - assert (Same : forall x, latest (retire x) = latest x).
    { intros [|[|n u usage]|]; try reflexivity. destruct usage; reflexivity. }
    destruct same_payment; [now rewrite !Same|exact E].
Qed.

Theorem read_independent before after e now :
  latest (fold_left step (before ++ Inspect now :: after) e) =
  latest (fold_left step (before ++ after) e).
Proof.
  rewrite !fold_left_app. simpl.
  assert (Suffix : forall xs a b, latest a = latest b ->
    latest (fold_left step xs a) = latest (fold_left step xs b)).
  { induction xs as [|c xs IH]; intros a b H; simpl; [assumption|].
    apply IH, write_congruent, H. }
  apply Suffix, pruning_keeps_order.
Qed.

Theorem declared_reset until earlier later :
  lt until until = false -> lt earlier until = true ->
  let e := read until (Active (Stated until)) in
  current e = None /\
  current (step e (Record_observation None earlier later false)) = None /\
  current (step e (Record_observation None until later false)) =
    Some (Observed until later false).
Proof. intros E Earlier. cbv. rewrite !E, Earlier. repeat split. Qed.

Theorem measured_reset stamp until earlier later :
  lt until until = false -> lt until stamp = false -> lt earlier until = true ->
  let e := read until (Active (Observed stamp until true)) in
  current e = None /\
  current (step e (Record_observation None earlier later false)) = None /\
  current (step e (Record_observation None until later false)) =
    Some (Observed until later false).
Proof.
  intros E Starts Earlier. cbv. rewrite !E, Starts, Earlier.
  destruct (lt earlier stamp); repeat split.
Qed.

(** Matching a small payment or credential check retires only the
    captured object. Its timestamp excludes older arrivals. An ordinary
    success has a different policy at equality. *)
Theorem settled_probe previous stamp until earlier rest :
  (forall a b c, lt a b = true -> lt b c = true -> lt a c = true) ->
  (forall a b c, lt a c = true -> lt a b = true \/ lt b c = true) ->
  lt stamp stamp = false -> lt earlier stamp = true ->
  let payment := Active (Observed stamp until false) in
  let e := step payment (Settle true) in
  let boundary := W.extend lt previous (Some stamp) in
  step payment (Settle false) = payment /\
  current (step e (Record_observation None earlier rest false)) = None /\
  current (step e (Record_observation None stamp rest false)) =
    Some (Observed stamp rest false) /\
  W.eligible lt boundary earlier = false /\
  W.eligible lt boundary stamp = W.eligible lt previous stamp.
Proof.
  intros Trans Cotrans Same Older payment e boundary.
  unfold boundary. rewrite !W.extend_eligible by assumption.
  unfold payment in e. unfold e, payment. simpl.
  rewrite Older, Same. repeat rewrite andb_false_r. repeat rewrite andb_true_r. repeat split.
  all: unfold accepts; simpl; rewrite ?Older, ?Same; reflexivity.
Qed.

Theorem usage_after_observer before after prior t answer until e :
  (forall a b c, lt a b = true -> lt b c = true -> lt a c = true) ->
  (forall a b c, lt a c = true -> lt a b = true \/ lt b c = true) ->
  lt answer t = false ->
  let cutoff := fold_left (Scope.remember lt) (before ++ answer :: after) prior in
  step e (Record_observation cutoff t until true) = e.
Proof.
  intros Trans Cotrans Older cutoff.
  unfold step, accepts, cutoff.
  rewrite (Scope.delayed_refusal lt Trans Cotrans _ _ _ _ _ Older).
  reflexivity.
Qed.

End History.

Theorem observer_retimestamp_mutant :
  let delayed t := @Record_observation nat (Some 11) t 910 true in
  current (step Nat.ltb Clear (delayed 10)) = None /\
  current (step Nat.ltb Clear (delayed 12)) = Some (Observed 12 910 true).
Proof. split; reflexivity. Qed.

Theorem erased_stamp_mutant :
  let delayed := @Record_observation nat None 10 910 false in
  let e := read Nat.ltb 12 (Active (Stated 12)) in
  current (step Nat.ltb e delayed) = None /\
  current (step Nat.ltb Clear delayed) = Some (Observed 10 910 false).
Proof. split; reflexivity. Qed.
End QuotaRead.

(** The panel and exact lane share an official client. A typed transport
    result updates the frozen candidate before the host observes final
    usage or tears down the process. Model one callback per invocation.
    Other clients may run while the host is cleaning up. *)
Module Protocol.
Module R := Return.
Section Cleanup.
Context {time recorder : Type} (lt : time -> time -> bool).
Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

Definition dated (x : @R.state time recorder) :=
  R.ordered lt x /\
  Forall (fun w => lt (R.deadline w) (R.stamp w) = false) (R.waits x).

(** Publishing even an undated refusal can prune a fully expired
    frontier. Every wait removed that way also predates a later start.
    A zero-length interval is allowed for rounded host arithmetic. *)
Lemma prune_then_clear (x : @R.state time recorder) n s :
  dated x -> lt n s = true ->
  H.clear lt R.stamp s (H.active lt R.deadline n (R.waits x)) =
  H.clear lt R.stamp s (R.waits x).
Proof.
  intros [Order Forward] Before.
  destruct (H.active lt R.deadline n (R.waits x)) as [|w ws] eqn:Read.
  - assert (Old : Forall (fun p => lt (R.stamp p) s = true) (R.waits x)).
    { rewrite Forall_forall in *. intros p I.
      destruct (cotrans n (R.deadline p) s Before) as [Live|Expired].
      - exfalso. apply (proj2 (H.active_iff lt R.stamp R.deadline trans _ n Order)); [|exact Read].
        apply Exists_exists. eauto.
      - specialize (Forward p I). destruct (cotrans _ (R.stamp p) _ Expired); congruence. }
    clear -Old. induction Old; [reflexivity|]. simpl. now rewrite H.
  - unfold H.active in Read. destruct (R.waits x) as [|first more]; [discriminate|].
    destruct (lt n (R.deadline first)); congruence.
Qed.

(** Undated Codex/Claude throttles set no explicit provider wait. *)
Lemma refused_before_later_start (x : @R.state time recorder) n s t :
  dated x -> lt n s = true ->
  R.step lt (R.step lt x (R.Limit n None)) (R.Result D.Answer s t) =
  R.step lt x (R.Result D.Answer s t).
Proof.
  intros Valid Earlier. pose proof (prune_then_clear x n s Valid Earlier) as Clear.
  cbn [R.step D.needs_input]. unfold R.publish.
  destruct (W.eligible lt (R.boundary x) n); [|reflexivity].
  cbn [R.waits R.insert]. rewrite Clear.
  destruct x as [bound [rate failed success] waits].
  unfold L.note_answered, L.note_rate_limit, L.clear_before_answered_attempt.
  cbn [R.insert R.boundary R.facts R.waits L.c_rate L.c_failed L.c_success].
  destruct rate as [held|].
  - destruct (lt n (L.rl_noted_at _ held)) eqn:Newer; [reflexivity|].
    destruct (cotrans n (L.rl_noted_at _ held) s Earlier) as [Wrong|Old]; [congruence|].
    simpl. rewrite Old, Earlier. reflexivity.
  - simpl. rewrite Earlier. reflexivity.
Qed.

(** A client whose start follows a refusal answers during cleanup.
    Both callback orders converge for the original stamp, even with a
    common arbitrary suffix of other results, marks and reads. *)
Theorem cleanup_order (x : @R.state time recorder) n s t during after :
  dated x -> lt n s = true ->
  let answer := R.Result D.Answer s t in
  let refusal := R.Limit n None in
  let answered := R.run lt (answer :: during) x in
  R.run lt (refusal :: answer :: during ++ after) x =
    R.run lt (refusal :: after) answered /\
  R.run lt (refusal :: after) answered = R.run lt after answered.
Proof.
  intros Valid Earlier answer refusal answered.
  assert (Stale : R.step lt answered refusal = answered).
  { exact (R.late_rate_limit lt trans cotrans x [] during D.Answer s t n None
             eq_refl Earlier). }
  unfold R.run. cbn [fold_left]. rewrite Stale. split; [|reflexivity].
  unfold answer, refusal, answered, R.run. cbn [fold_left].
  rewrite refused_before_later_start, fold_left_app; auto.
Qed.

Theorem answer_before_teardown (x : @R.state time recorder) intervals start at_time :
  let visible := R.step lt x (R.Result D.Answer start at_time) in
  T.G.follows T.F.init_composite
    (D.audit (T.K.Phase_executable T.K.Running) intervals D.Answer) (D.outcome D.Answer) /\
  R.boundary visible = W.extend lt (R.boundary x) (Some start) /\
  L.c_success time recorder (R.facts visible) =
    W.latest lt (L.an_at time) (L.Build_answered time (Some start) at_time)
      (L.c_success time recorder (R.facts x)).
Proof.
  pose proof (R.provider_result lt x intervals D.Answer start at_time) as [Trace [_ [_ Answer]]].
  exact (conj Trace (Answer eq_refl)).
Qed.
End Cleanup.

(** The cleanup at 12 is later than a sibling's start at 8. Retiming a
    refusal received at 5 to 12 would reopen a cleared candidate. *)
Theorem post_cleanup_stamp :
  let answered := @R.step nat unit Nat.ltb R.initial (R.Result D.Answer 8 10) in
  let record n := R.step Nat.ltb answered (R.Limit n None) in
  record 5 = answered /\
  L.c_rate _ _ (R.facts (record 12)) = Some (L.Build_rate_limit nat 12 None) /\
  record 12 <> answered.
Proof. repeat split; discriminate. Qed.
End Protocol.

(** A dated Claude refusal reaches two consumers. The turn can finish
    after the process has been reaped and the next walk reads a shared
    account. Include a prior active or retired record, and assume this
    refusal is newer than its ordering key. A later, independent path
    wait may still extend a single-candidate turn's release. *)
Module Dated.
Module Q := QuotaRead.
Section Projection.
Context {T : Type} (lt : T -> T -> bool).

Definition newer (prior : @Q.entry T) reset :=
  match Q.latest prior with
  | None => True
  | Some (Q.Stated key | Q.Observed key _ _) => lt key reset = true
  end.

Definition account now entry :=
  match Q.current (Q.read lt now entry) with
  | Some (Q.Stated t) => Some (L.Build_scope_rest T t L.By_provider L.Scope_window)
  | Some (Q.Observed _ t _) => Some (L.Build_scope_rest T t L.By_masc L.Scope_window)
  | None => None
  end.

Lemma record_newer prior reset :
  newer prior reset ->
  Q.step lt prior (Q.Record_reset reset) = Q.Active (Q.Stated reset).
Proof.
  unfold newer, Q.step. destruct (Q.latest prior) as [[key|key until usage]|];
    intro H; try rewrite H; reflexivity.
Qed.

Theorem same_deadline prior observed reset relative now fallback :
  lt observed reset = true -> newer prior reset ->
  let captured := W.quota_deadline lt observed (Some reset) relative in
  let entry := Q.step lt prior (Q.Record_reset reset) in
  let path := L.Exact.scope_hold lt now (account now entry) in
  captured = Some reset /\
  path = (if lt now reset then Some reset else None) /\
  W.release lt now fallback captured path = (if lt now reset then reset else now).
Proof.
  intros Future Older captured entry path. unfold path, entry, captured.
  rewrite (W.future_reset lt _ _ _ Future), (record_newer _ _ Older).
  unfold account, Q.read. simpl.
  destruct (lt now reset) eqn:H; unfold L.Exact.scope_hold, L.scope_rest_at;
    simpl; rewrite ?H; simpl; unfold W.release; try destruct (lt reset reset);
    rewrite H; repeat split.
Qed.

Theorem extended_path observed reset relative now later fallback :
  lt observed reset = true -> lt reset later = true -> lt now later = true ->
  W.release lt now fallback (W.quota_deadline lt observed (Some reset) relative)
    (Some later) = later.
Proof.
  intros Future Later Live. rewrite (W.future_reset lt _ _ _ Future).
  now apply W.release_extends.
Qed.
(** An observed account refusal can have a longer local fallback
    than the reset stated for one model. The candidate stays deferred
    for display, its provider hold ends at the stated time, and the
    other candidates retain their original admission. *)
Theorem local_rest_and_model_reset now stamp fallback usage reset :
  lt now fallback = true -> lt now reset = true -> lt reset fallback = true ->
  let scope := account now (Q.Active (Q.Observed stamp fallback usage)) in
  let shown := L.ModelPool.project lt L.ModelPool.Display now scope (Some reset) in
  let admission := L.ModelPool.project lt L.ModelPool.Admission now scope (Some reset) in
  let sibling := L.ModelPool.project lt L.ModelPool.Admission now scope None in
  shown = scope /\
  L.Exact.scope_hold lt now admission = Some reset /\
  L.Exact.scope_hold lt now sibling = None /\
  L.ModelPool.next lt now (Some fallback) (Some reset) = Some reset.
Proof.
  intros Local Stated Before scope shown admission sibling.
  unfold shown, admission, sibling, scope, account, Q.read.
  simpl. rewrite Local. simpl.
  unfold L.ModelPool.project, L.ModelPool.next, L.ModelPool.active,
    L.Exact.scope_hold, L.scope_rest_at, L.earlier.
  simpl. rewrite ?Local, ?Stated, ?Before. simpl.
  rewrite ?Local, ?Stated, ?Before. repeat split.
Qed.

(** The same empty account at the beginning of a walk: the
    selected model is held before an attempt, and the other slot
    remains ready without waiting for a failed prompt. *)
Theorem model_only_hold (rest : L.rate_limit T -> T) now reset :
  lt now reset = true ->
  let scope := account now Q.Clear in
  let project := fun use => L.ModelPool.project lt use now scope in
  let c := L.empty_cell T unit in
  let selected := project L.ModelPool.Admission (Some reset) in
  let shown := project L.ModelPool.Display (Some reset) in
  let standing := L.runtime_standing T lt unit rest now L.no_account_facts shown c in
  L.Exact.place lt rest now selected c = L.Exact.Held reset /\
  L.Exact.place lt rest now (project L.ModelPool.Admission None) c = L.Exact.Ready /\
  L.st_state T standing = L.Deferred /\
  L.st_cause T standing = Some L.Cause_window /\
  L.st_until T standing = Some (reset, L.By_provider).
Proof.
  intros Future scope project c selected shown standing.
  unfold standing, selected, shown, project, scope, account.
  unfold L.ModelPool.project, L.ModelPool.active. rewrite Future. simpl.
  unfold L.Exact.place, L.Exact.stated, L.Exact.scope_hold, L.Exact.rate_hold,
    L.runtime_standing, L.deferral, L.scope_rest_at, L.rate_rest_at.
  unfold c. simpl. rewrite ?Future. repeat split.
Qed.

End Projection.

(** Days since the response. A bound valid for a retry delay would let
    both the finishing turn and another reader resume six days early. *)
Theorem bounded_reset_mutant :
  let run stated :=
    let chosen := W.quota_deadline Nat.ltb 0 stated (Some 1) in
    let e := match chosen with
             | Some reset => Q.step Nat.ltb Q.Clear (Q.Record_reset reset)
             | None => Q.Clear
             end in
    let path := L.Exact.scope_hold Nat.ltb 1 (account Nat.ltb 1 e) in
    (W.release Nat.ltb 1 1 chosen path, path) in
  run (Some 7) = (7, Some 7) /\ run None = (1, None).
Proof. split; reflexivity. Qed.
End Dated.

(** The curator asks about one pending group at a time. Keep positions
    separate even if their declared IDs agree. A lookup represents the
    observation for this position, not a snapshot across all stores. *)
Module Curator.
Module N := CuratorNarrowingLaws.
Module E := L.Exact.
Module K := L.Walk.

Section Lane.
Context {Slot Key T R : Type}.
Variable key : Slot -> Key.
Variable eqb : Key -> Key -> bool.
Hypothesis same : forall i j, eqb i j = true <-> i = j.
Variable known : Key -> bool.
Variable lt : T -> T -> bool.
Variable rest : L.rate_limit T -> T.
Variable stamp : Slot -> T.
Variable scope : Slot -> option (L.scope_rest T).
Variable cell : Slot -> L.cell T R.

Definition held s :=
  match E.stated lt (stamp s) (scope s) (cell s) with
  | Some _ => true
  | None => false
  end.
Definition place s := E.place lt rest (stamp s) (scope s) (cell s).

Lemma held_iff s :
  held s = true <-> exists t, place s = E.Held t.
Proof.
  unfold held, place. setoid_rewrite E.hold_iff.
  destruct (E.stated _ _ _ _); split; intros H; try discriminate; eauto.
  destruct H. discriminate.
Qed.

Definition callable s := place s = E.Ready \/ place s = E.Resting.

Lemma callable_iff s :
  callable s <-> held s = false.
Proof.
  unfold callable, place, held. rewrite E.callable_iff. unfold E.stated.
  destruct (E.scope_hold _ _ _), (E.rate_hold _ _ _); simpl;
    try destruct (lt t0 t); intuition discriminate.
Qed.

Theorem before_prepare lane :
  N.lane_at_rest (fun _ => false) held lane = true <->
  lane <> [] /\ forall s, In s lane -> exists until, place s = E.Held until.
Proof.
  rewrite N.lane_rest_exact. setoid_rewrite <- held_iff.
  split; intros [NE All]; split; try assumption; intros s I.
  - destruct (All s I); congruence.
  - right. now apply All.
Qed.

(** A singleton with a recorded slot refusal excludes that ID. For
    a larger group the curator uses the whole lane (known is false). *)
Definition eligible lane s :=
  existsb (eqb (key s)) (N.free_for_walk known (map key lane)).

Lemma eligible_iff lane s :
  In s lane -> (eligible lane s = true <-> known (key s) = false).
Proof.
  intro I. unfold eligible. rewrite existsb_exists. split.
  - intros [k [Available Equal]]. apply same in Equal. subst k.
    now apply N.eligible_exact in Available as [_ Available].
  - intro Open. exists (key s). split.
    + apply N.eligible_exact. split; [now apply in_map|assumption].
    + now apply same.
Qed.

Definition after_walk {P : Type} (rests : P -> bool) lane passed :=
  E.all_resting rests (rev passed) && N.lane_at_rest (eligible lane) held lane.

Theorem rest_exact {P : Type} (rests : P -> bool) lane passed :
  after_walk rests lane passed = true <->
  passed <> [] /\ (forall p, In p passed -> rests p = true) /\
  lane <> [] /\ (forall s, In s lane -> known (key s) = true ->
    exists until, place s = E.Held until).
Proof.
  unfold after_walk. rewrite E.all_resting_rev, andb_true_iff, E.all_resting_iff,
    N.lane_rest_exact.
  split.
  - intros [[NotEmpty All] [Present Each]].
    split; [exact NotEmpty|]. split; [exact All|]. split; [exact Present|].
    intros s I Veto. apply held_iff. destruct (Each s I) as [A|A]; [|exact A].
    apply (eligible_iff lane s I) in A. congruence.
  - intros [NotEmpty [All [Present Each]]]. split; [auto|].
    split; [exact Present|]. intros s I.
    destruct (known (key s)) eqn:Veto.
    + right. apply held_iff. exact (Each s I Veto).
    + left. now apply (eligible_iff lane s I).
Qed.

(** The curator hands the walk its eligible positions and reads the list
    that an exhausted walk returns. Each of them was then held or
    refused for its account, and none was only busy. A position that the
    request left out needs its own provider deadline. *)
Theorem every_position {Value Failure Reason : Type} same_position
    (refused : Failure -> bool) lane passed :
  K.told_apart same_position (filter (eligible lane) lane) ->
  @K.walk Slot T Value Failure Reason same_position
    (filter (eligible lane) lane) [] (K.Exhausted passed) ->
  after_walk (K.at_rest refused) lane passed = true ->
  forall s, In s lane ->
    (exists until, In (K.Held s until) passed) \/
    (exists failure, In (K.Failed s failure) passed /\ refused failure = true) \/
    (known (key s) = true /\ exists until, place s = E.Held until).
Proof.
  intros Apart Walked Ended s I.
  assert (Rests : E.all_resting (K.at_rest refused) passed = true).
  { unfold after_walk in Ended. apply andb_true_iff in Ended as [Rests _].
    now rewrite E.all_resting_rev in Rests. }
  apply rest_exact in Ended as [_ [_ [_ Veto]]].
  destruct (known (key s)) eqn:H; [right; right; auto|].
  assert (Open : In s (filter (eligible lane) lane)).
  { apply filter_In. split; [exact I|]. now apply (eligible_iff lane s I). }
  destruct (K.resting_walk_rests_at_every_slot _ _ _ _ _ Apart Walked Rests Open); auto.
Qed.

Theorem veto_local {P : Type} (rests : P -> bool) lane passed s :
  In s lane -> known (key s) = true -> callable s ->
  ~ In (key s) (N.free_for_walk known (map key lane)) /\
  after_walk rests lane passed = false.
Proof.
  intros I Veto Ready. split; [now apply N.no_resend_of_refused|].
  apply callable_iff in Ready.
  assert (Excluded : eligible lane s = false).
  { destruct (eligible lane s) eqn:A; [|reflexivity].
    apply (eligible_iff lane s I) in A. congruence. }
  unfold after_walk.
  rewrite (@N.ready_sibling_continues _ _ _ _ _ I Excluded Ready).
  apply andb_false_r.
Qed.
End Lane.

(** The singleton vetoed the first slot and exhausted only the second.
    Substituting the walk verdict for the lane verdict would also block
    a pair which can still use the first, softly resting account. *)
Theorem singleton_mutant :
  let lane := [true; false] in
  let passed := [(false, true)] in
  let account source (s : bool) :=
    if s then Some (L.Build_scope_rest nat 7 source L.Scope_payment) else None in
  let stamp := fun _ : bool => 1 in
  let cell := fun _ : bool => L.empty_cell nat unit in
  let stop source := after_walk (fun s => s) Bool.eqb (fun s => s) Nat.ltb stamp
    (account source) cell (@snd bool bool) lane passed in
  N.free_for_walk (fun s => s) lane = [false] /\
  map fst passed = filter (eligible (fun s => s) Bool.eqb (fun s => s) lane) lane /\
  E.all_resting snd passed = true /\
  place Nat.ltb (fun _ => 0) stamp (account L.By_masc) cell true = E.Resting /\
  stop L.By_masc = false /\ stop L.By_provider = true.
Proof. repeat split. Qed.
End Curator.
