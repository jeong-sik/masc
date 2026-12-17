(** A Keeper has one author of its history. A fork can only return an
    immutable pocket. A scoped fork may also offer one decision to the
    authority that issued its event. That authority still owns the effect.

    The store supplies waiting rows in ticket order, all occupied keys
    (including cancellation in progress), an immutable scope, and a CAS on
    the observed row. Keys and identities are opaque. No clocks enter here. *)
From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

Section Admission.
Context {key ticket : Type}.
Variable same : key -> key -> bool.

Definition free (occupied : list key) (r : key * ticket) : bool :=
  negb (existsb (same (fst r)) occupied).

Definition pick (slots : nat) (occupied : list key) (waiting : list (key * ticket)) :=
  if length occupied <? slots then find (free occupied) waiting else None.

Theorem pick_first slots occupied waiting r :
  pick slots occupied waiting = Some r <->
    length occupied < slots /\ free occupied r = true /\
    exists prefix tail, waiting = prefix ++ r :: tail /\
      Forall (fun x => free occupied x = false) prefix.
Proof.
  unfold pick. destruct (length occupied <? slots) eqn:E.
  - apply Nat.ltb_lt in E. split.
    + revert r. induction waiting as [|a rest IH]; intros r H; simpl in H.
      * discriminate.
      * destruct (free occupied a) eqn:F.
        -- inversion H; subst. repeat split; auto. exists [], rest. auto.
        -- specialize (IH r H) as (_ & R & p & t & -> & All).
           split; auto. split; auto. exists (a :: p), t. simpl. auto.
    + intros (_ & R & p & t & -> & All). induction All; simpl.
      * rewrite R. reflexivity.
      * rewrite H. exact IHAll.
  - apply Nat.ltb_ge in E. split; [discriminate | intros (H & _); lia].
Qed.

Theorem within_capacity slots occupied waiting r :
  pick slots occupied waiting = Some r ->
  length (fst r :: occupied) <= slots.
Proof. rewrite pick_first. simpl. intuition lia. Qed.

Theorem no_conflict slots occupied waiting r k :
  pick slots occupied waiting = Some r ->
  In k occupied -> same (fst r) k = false.
Proof.
  rewrite pick_first. intros (_ & F & _) InK. unfold free in F.
  destruct (same (fst r) k) eqn:E; [|reflexivity].
  assert (existsb (same (fst r)) occupied = true) by
    (apply existsb_exists; exists k; auto).
  rewrite H in F. discriminate.
Qed.

Theorem no_idle_slot slots occupied waiting :
  pick slots occupied waiting = None <->
    slots <= length occupied \/ Forall (fun r => free occupied r = false) waiting.
Proof.
  unfold pick. destruct (length occupied <? slots) eqn:E.
  - apply Nat.ltb_lt in E. induction waiting as [|a rest IH]; simpl.
    + intuition.
    + destruct (free occupied a) eqn:F.
      * split; [discriminate|]. intros [L|A]; [lia|inversion A; congruence].
      * rewrite IH. split.
        -- intros [L|A]; auto.
        -- intros [L|A]; [auto|inversion A; auto].
  - apply Nat.ltb_ge in E. intuition.
Qed.

Theorem preserves_unique slots occupied waiting r :
  (forall k, same k k = true) -> NoDup occupied ->
  pick slots occupied waiting = Some r -> NoDup (fst r :: occupied).
Proof.
  intros Refl Distinct P. constructor; auto.
  intro H. pose proof (no_conflict _ _ _ _ _ P H). rewrite Refl in H0. discriminate.
Qed.

Theorem same_key_fifo slots occupied p k t u tail :
  length occupied < slots ->
  Forall (fun x => free occupied x = false) p ->
  free occupied (k,t) = true ->
  pick slots occupied (p ++ (k,t) :: (k,u) :: tail) = Some (k,t).
Proof. intros. apply pick_first. repeat split; auto. now exists p, ((k,u)::tail). Qed.

End Admission.

(** The adapter only supplies [Authorized] after rechecking the original
    target, its revision and current authority. An ordinary thought cannot
    begin an effect, even with that witness. *)
Inductive scope := Private | Scoped.
(** Names route work. Only the live identity that the operator enrolled
    may start it. A radio invitation additionally requires reactions.
    This governs new work, never delivery of an existing receipt. *)
Section Enrollment.
Context {uid : Type}.
Variable equal : uid -> uid -> bool.
Hypothesis equal_spec : forall a b, equal a b = true <-> a = b.

Definition eligible (mode : scope) (reactive : bool) (expected : uid)
    (current : option uid) : bool :=
  match current with
  | None => false
  | Some live => equal expected live &&
      match mode with Private => true | Scoped => reactive end
  end.

Theorem eligible_iff mode reactive expected current :
  eligible mode reactive expected current = true <->
    current = Some expected /\ (mode = Private \/ reactive = true).
Proof.
  destruct current as [live|].
  - unfold eligible. rewrite andb_true_iff, equal_spec.
    destruct mode; simpl; intuition congruence.
  - simpl; intuition congruence.
Qed.

Theorem successor_cannot_start mode reactive expected live :
  live <> expected -> eligible mode reactive expected (Some live) = false.
Proof.
  intros H. apply not_true_is_false. rewrite eligible_iff. intuition congruence.
Qed.

Theorem reactions_disabled expected current :
  eligible Scoped false expected current = false.
Proof. destruct current; simpl; auto. now rewrite andb_false_r. Qed.
End Enrollment.

Inductive clearance := Authorized | Revoked | Stale | Unreadable.
Inductive delivery := Accepted | Already_accepted | Not_confirmed.
Inductive basis := Same_basis | Changed_basis | Missing_basis.
Inductive relevance := Current | Historical.

Definition relevance_of (b : basis) :=
  match b with Same_basis => Current | Changed_basis | Missing_basis => Historical end.

Theorem current_iff b : relevance_of b = Current <-> b = Same_basis.
Proof. destruct b; simpl; split; congruence. Qed.

Inductive outcome (draft receipt problem : Type) :=
| Proposed (d : draft)
| Applied (d : draft) (r : receipt)
| Failed (p : problem)
| Cancelled
| Uncertain (d : draft) (p : problem).

Arguments Proposed {draft receipt problem}.
Arguments Applied {draft receipt problem}.
Arguments Failed {draft receipt problem}.
Arguments Cancelled {draft receipt problem}.
Arguments Uncertain {draft receipt problem}.

Inductive phase (draft receipt problem : Type) :=
| Awaiting_snapshot
| Waiting
| Running
| Stopping
| Dispatching (d : draft)
| Ready (o : outcome draft receipt problem)
| Joined (o : outcome draft receipt problem).

Arguments Awaiting_snapshot {draft receipt problem}.
Arguments Waiting {draft receipt problem}.
Arguments Running {draft receipt problem}.
Arguments Stopping {draft receipt problem}.
Arguments Dispatching {draft receipt problem}.
Arguments Ready {draft receipt problem}.
Arguments Joined {draft receipt problem}.

Inductive action (draft receipt problem : Type) :=
| Seal (auth : clearance)
| Start
| Stop
| Stopped
| Return (d : draft)
| Dispatch (d : draft) (auth : clearance)
| Confirm (r : receipt)
| Reject (p : problem)
| Unknown (p : problem)
| Recover (p : problem)
| Join (ack : delivery).

Arguments Seal {draft receipt problem}.
Arguments Start {draft receipt problem}.
Arguments Stop {draft receipt problem}.
Arguments Stopped {draft receipt problem}.
Arguments Return {draft receipt problem}.
Arguments Dispatch {draft receipt problem}.
Arguments Confirm {draft receipt problem}.
Arguments Reject {draft receipt problem}.
Arguments Unknown {draft receipt problem}.
Arguments Recover {draft receipt problem}.
Arguments Join {draft receipt problem}.

Section Life.
Context {D R P : Type}.
Local Abbreviation state := (phase D R P).
Local Abbreviation event := (action D R P).
Local Abbreviation result := (outcome D R P).

Definition occupied (s : state) :=
  match s with
  | Running | Stopping | Dispatching _ => true
  | Awaiting_snapshot | Waiting | Ready _ | Joined _ => false
  end.

Definition settled (s : state) : option result :=
  match s with
  | Ready o | Joined o => Some o
  | Awaiting_snapshot | Waiting | Running | Stopping | Dispatching _ => None
  end.

(** [Recover] is for an exited writer. Only a model run, with no effect
    intent, may be recomputed. [Reject] after dispatch requires proof that
    the destination refused before its effect. *)
Definition step (mode : scope) (s : state) (a : event) : option state :=
  match s, a with
  | Awaiting_snapshot, Seal Authorized =>
      match mode with Scoped => Some Waiting | Private => None end
  | Awaiting_snapshot, Stop => Some (Ready Cancelled)
  | Awaiting_snapshot, Reject p => Some (Ready (Failed p))
  | Waiting, Start => Some Running
  | Waiting, Stop => Some (Ready Cancelled)
  | Running, Stop => Some Stopping
  | Stopping, Stopped | Stopping, Recover _ => Some (Ready Cancelled)
  | Running, Recover _ => Some Waiting
  | Running, Return d => Some (Ready (Proposed d))
  | Running, Dispatch d Authorized =>
      match mode with Scoped => Some (Dispatching d) | Private => None end
  | Running, Reject p | Dispatching _, Reject p => Some (Ready (Failed p))
  | Dispatching d, Confirm r => Some (Ready (Applied d r))
  | Dispatching d, Unknown p | Dispatching d, Recover p =>
      Some (Ready (Uncertain d p))
  | Ready o, Join Accepted | Ready o, Join Already_accepted => Some (Joined o)
  | _, _ => None
  end.

(** An authenticated delivery precedes its (possibly delayed) question.
    An inbox observation is not a grant to start a model or to write. *)
Theorem seal_iff mode a :
  step mode Awaiting_snapshot a = Some Waiting <->
  mode = Scoped /\ a = Seal Authorized.
Proof.
  destruct mode, a; try destruct auth; simpl; intuition congruence.
Qed.

Theorem waiting_for_source_is_idle mode :
  occupied Awaiting_snapshot = false /\ settled Awaiting_snapshot = None /\
  step mode Awaiting_snapshot Start = None /\
  forall d auth, step mode Awaiting_snapshot (Dispatch d auth) = None.
Proof. auto. Qed.

Theorem no_unsealing mode s a :
  step mode s a <> Some Awaiting_snapshot.
Proof. destruct s, a, mode; try destruct auth; try destruct ack; simpl; discriminate. Qed.

Theorem dispatch_iff mode s a d :
  step mode s a = Some (Dispatching d) <->
    mode = Scoped /\ s = Running /\ a = Dispatch d Authorized.
Proof.
  destruct mode, s, a; try destruct auth; try destruct ack;
    simpl; split; intros; intuition congruence.
Qed.

Theorem applied_iff mode s a d r :
  step mode s a = Some (Ready (Applied d r)) <->
    s = Dispatching d /\ a = Confirm r.
Proof.
  destruct mode, s, a; try destruct auth; try destruct ack;
    simpl; split; intros; intuition congruence.
Qed.

Theorem join_iff mode s a o :
  step mode s a = Some (Joined o) <->
    s = Ready o /\ (a = Join Accepted \/ a = Join Already_accepted).
Proof.
  destruct mode, s, a; try destruct auth; try destruct ack;
    simpl; split; intros; intuition congruence.
Qed.

Theorem failed_delivery_keeps_evidence mode o :
  step mode (Ready o) (Join Not_confirmed) = None.
Proof. reflexivity. Qed.

Theorem cancellation_holds_slot mode :
  step mode Running Stop = Some Stopping /\ occupied Stopping = true /\
  forall a t, step mode Stopping a = Some t -> t = Ready Cancelled.
Proof. repeat split. destruct a; simpl; congruence. Qed.

Theorem stop_cannot_erase_effect mode d :
  step mode (Dispatching d) Stop = None.
Proof. reflexivity. Qed.

Theorem exited_writer mode d p :
  step mode Running (Recover p) = Some Waiting /\
  step mode Stopping (Recover p) = Some (Ready Cancelled) /\
  step mode (Dispatching d) (Recover p) = Some (Ready (Uncertain d p)).
Proof. auto. Qed.

(** Repeated commands or lost races cannot advance an invalid transition. *)
Definition apply (mode : scope) (s : state) (a : event) : state :=
  match step mode s a with Some t => t | None => s end.

Fixpoint run (mode : scope) (s : state) (actions : list event) :=
  match actions with
  | [] => s
  | a :: more => run mode (apply mode s a) more
  end.

Theorem joined_fixed mode o events : run mode (Joined o) events = Joined o.
Proof. induction events; simpl; auto. Qed.

Theorem result_immutable mode s o events :
  settled s = Some o -> settled (run mode s events) = Some o.
Proof.
  revert s. induction events as [|a events IH]; simpl; auto.
  intros s H. apply IH. destruct s; simpl in H; try discriminate.
  - destruct a; try destruct ack; exact H.
  - exact H.
Qed.

Theorem eventually_joined mode o events ack rest :
  (ack = Accepted \/ ack = Already_accepted) ->
  run mode (Ready o) (events ++ Join ack :: rest) = Joined o.
Proof.
  intros A. induction events as [|a events IH].
  - destruct A; subst; simpl; apply joined_fixed.
  - simpl. destruct a; try destruct ack0; try exact IH; apply joined_fixed.
Qed.

(** Count only actions whose transition succeeded. This includes retries,
    duplicate cancellations and arbitrary crashes in the trace. *)
Definition emits (s t : state) : nat :=
  match s,t with Ready _, Joined _ => 1 | _,_ => 0 end.

Definition sends (s t : state) : nat :=
  match s,t with Running, Dispatching _ => 1 | _,_ => 0 end.

Definition can_emit (s : state) : nat :=
  match s with Joined _ => 0 | _ => 1 end.

Definition can_send (s : state) : nat :=
  match s with Awaiting_snapshot | Waiting | Running => 1 | _ => 0 end.

Fixpoint count (mark : state -> state -> nat) mode (s : state) (events : list event) :=
  match events with
  | [] => 0
  | a :: more => let t := apply mode s a in mark s t + count mark mode t more
  end.

Lemma decrease mark credit mode :
  (forall s a, mark s (apply mode s a) + credit (apply mode s a) <= credit s) ->
  forall events s, count mark mode s events <= credit s.
Proof.
  intros H events. induction events as [|a events IH]; simpl; intros s; [lia|].
  specialize (H s a). specialize (IH (apply mode s a)). lia.
Qed.

Definition seals (s t : state) : nat :=
  match s,t with Awaiting_snapshot, Waiting => 1 | _,_ => 0 end.

Definition can_seal (s : state) : nat :=
  match s with Awaiting_snapshot => 1 | _ => 0 end.

Theorem snapshot_at_most_once mode events s :
  count seals mode s events <= can_seal s.
Proof.
  apply decrease. intros t a. destruct t, a, mode; try destruct ack;
    try destruct auth; simpl; lia.
Qed.

Theorem join_at_most_once mode events s :
  count emits mode s events <= can_emit s.
Proof.
  apply decrease. intros t a. destruct t, a, mode; try destruct ack;
    try destruct auth; simpl; lia.
Qed.

Theorem effect_at_most_once mode events s :
  count sends mode s events <= can_send s.
Proof.
  apply decrease. intros t a. destruct t, a, mode; try destruct ack;
    try destruct auth; simpl; lia.
Qed.

Theorem no_replay mode d events : count sends mode (Dispatching d) events = 0.
Proof. pose proof (effect_at_most_once mode events (Dispatching d)). simpl in *. lia. Qed.

Theorem unsealed_cannot_run mode events :
  count seals mode Awaiting_snapshot events = 0 ->
  occupied (run mode Awaiting_snapshot events) = false /\
  count sends mode Awaiting_snapshot events = 0.
Proof.
  induction events as [|a events IH]; [simpl; auto|].
  assert (Closed : forall o : result,
    occupied (run mode (Ready o) events) = false /\
    count sends mode (Ready o) events = 0).
  { intros o. split.
    - pose proof (result_immutable mode (Ready o) o events eq_refl) as S.
      destruct (run mode (Ready o) events); simpl in *; congruence.
    - pose proof (effect_at_most_once mode events (Ready o)). simpl in *. lia. }
  destruct a; try destruct auth; destruct mode; simpl;
    try apply IH; try (intros; apply Closed); try discriminate.
Qed.

End Life.

(** A result carries its original branch point. The owner appends at the
    present tail, even if more work has been committed since the fork.
    [known] is the exact identity lookup by the queue and reaction ledger.
    These laws describe the timeline projection, not provider execution. *)
Section History.
Context {id context body : Type}.
Variable same : id -> id -> bool.
Local Abbreviation pocket := (id * context * body)%type.

Definition known (i : id) (history : list pocket) :=
  existsb (fun entry => same i (fst (fst entry))) history.

Definition append_once (history : list pocket) (entry : pocket) :=
  if known (fst (fst entry)) history then history else history ++ [entry].

Theorem preserves_prefix (history : list pocket) entry :
  exists tail, append_once history entry = history ++ tail.
Proof.
  unfold append_once. destruct (known _ _).
  - now exists []; rewrite app_nil_r.
  - now exists [entry].
Qed.

Theorem frozen_origin history i original decision :
  known i history = false ->
  append_once history (i, original, decision) = history ++ [(i, original, decision)].
Proof. unfold append_once. simpl. now intros ->. Qed.

Theorem replay_idempotent history i old new x y :
  same i i = true ->
  append_once (append_once history (i,old,x)) (i,new,y) = append_once history (i,old,x).
Proof.
  intro E. unfold append_once. simpl. destruct (known i history) eqn:K.
  - now rewrite K.
  - unfold known. rewrite existsb_app. simpl. rewrite E, orb_true_r. reflexivity.
Qed.

Theorem independent_join history i j orig_i orig_j x y :
  known i history = false -> known j history = false -> same i j = false ->
  append_once (append_once history (j,orig_j,y)) (i,orig_i,x) =
  history ++ [(j,orig_j,y); (i,orig_i,x)].
Proof.
  intros I J E. rewrite (frozen_origin _ _ _ _ J).
  rewrite frozen_origin.
  - rewrite <- app_assoc. reflexivity.
  - unfold known in *. rewrite existsb_app. simpl. now rewrite E,I.
Qed.
End History.

(** A stale process may be holding [Running] from a previous claim.
    Comparing phase alone permits an ABA across recovery. The observed
    revision names the whole row and changes at every successful write. *)
Section Fence.
Context {D R P version : Type}.
Variable equal : version -> version -> bool.

Definition transition mode (current expected : version) (s : phase D R P) a :=
  if equal current expected then step mode s a else None.

Theorem stale_writer_rejected mode current expected s a :
  equal current expected = false -> transition mode current expected s a = None.
Proof. unfold transition. now intros ->. Qed.

Theorem exact_transition mode current expected s a next :
  transition mode current expected s a = Some next <->
  equal current expected = true /\ step mode s a = Some next.
Proof.
  unfold transition. destruct (equal current expected); intuition congruence.
Qed.
(** A decision waiting on an external writer must recheck both the
    original reservation and the authorization after it wakes. *)
Definition issue_allowed (mode : scope) (current expected : version)
    (s : phase D R P) (auth : clearance) : bool :=
  match mode, s, auth with
  | Scoped, Dispatching _, Authorized => equal current expected
  | _, _, _ => false
  end.

Theorem issue_allowed_iff mode current expected s auth :
  issue_allowed mode current expected s auth = true <->
  mode = Scoped /\ equal current expected = true /\ auth = Authorized /\
  exists d, s = Dispatching d.
Proof.
  destruct mode, s, auth; simpl; split; intros H;
    repeat match goal with H : _ /\ _ |- _ => destruct H as [? H] end;
    try discriminate; try (destruct H; discriminate); eauto 7.
Qed.

End Fence.

(** A remote write may outlive its local writer. Never charge the stopped
    writer a model slot. Hold its resource until the destination can
    establish the write has ended. A join does not clear this uncertainty. *)
Inductive observation := Unresolved | Destination_closed.

Definition quarantined {D R P : Type} (s : phase D R P) (obs : observation) :=
  match settled s, obs with
  | Some (Uncertain _ _), Unresolved => true
  | _, _ => false
  end.

Theorem unknown_keeps_key {D R P : Type} (d : D) (p : P) :
  let o : outcome D R P := Uncertain d p in
  occupied (Ready o) = false /\ occupied (Joined o) = false /\
  quarantined (Ready o) Unresolved = true /\
  quarantined (Joined o) Unresolved = true /\
  quarantined (Joined o) Destination_closed = false.
Proof. auto. Qed.

(** A station can establish that its invitation closed. A chat service gives
    no such evidence, so a reply whose end is unknown would keep its room
    for good. The writer has left by then, and the transcript says that the
    reply is unconfirmed. Only order is at stake: a reply that lands late can
    follow a newer one. *)
Definition held {D R P : Type} (channel : bool) (s : phase D R P) (obs : observation) :=
  negb channel && quarantined s obs.

Theorem unknown_reply_frees_room {D R P : Type} (s : phase D R P) obs :
  held true s obs = false.
Proof. reflexivity. Qed.

Theorem station_hold_unchanged {D R P : Type} (s : phase D R P) obs :
  held false s obs = quarantined s obs.
Proof. reflexivity. Qed.

Section Schedule.
Context {key ticket : Type}.
Variable same : key -> key -> bool.

Definition schedule slots busy holds (waiting : list (key * ticket)) :=
  pick same slots busy (filter (free same holds) waiting).

Theorem held_key_excluded slots busy holds waiting k r :
  schedule slots busy holds waiting = Some r ->
  In k holds -> same (fst r) k = false.
Proof.
  unfold schedule. rewrite pick_first.
  intros (_ & _ & p & t & H & _) K.
  assert (F : In r (filter (free same holds) waiting)).
  { rewrite H. apply in_or_app. right. simpl. auto. }
  apply filter_In in F as [_ F]. unfold free in F.
  destruct (same (fst r) k) eqn:E; [|reflexivity].
  assert (existsb (same (fst r)) holds = true) by
    (apply existsb_exists; exists k; auto).
  rewrite H0 in F. discriminate.
Qed.

Theorem no_head_of_line_blocking slots busy holds waiting r :
  length busy < slots -> In r waiting ->
  free same holds r = true -> free same busy r = true ->
  schedule slots busy holds waiting <> None.
Proof.
  intros Space InW H B. unfold schedule. rewrite no_idle_slot.
  intros [Full|All]; [lia|]. rewrite Forall_forall in All.
  assert (In r (filter (free same holds) waiting)) by (apply filter_In; auto).
  specialize (All r H0). congruence.
Qed.
End Schedule.

(** A source invitation is not an acknowledgement of its result. A replay
    must supply the identity of the exact pocket, including its digest. *)
Definition replay_delivery {identity : Type} (equal : identity -> identity -> bool)
    (expected : identity) (stored : option identity) :=
  match stored with
  | Some seen => if equal expected seen then Already_accepted else Not_confirmed
  | None => Not_confirmed
  end.

Theorem replay_requires_receipt {identity : Type} (eqb : identity -> identity -> bool)
    expected stored :
  replay_delivery eqb expected stored = Already_accepted <->
  exists seen, stored = Some seen /\ eqb expected seen = true.
Proof.
  destruct stored as [seen|]; simpl.
  - destruct (eqb expected seen) eqn:E.
    + split; [intro; now exists seen | auto].
    + split; [discriminate|intros (s & H & K); congruence].
  - split; [discriminate|intros (s & H & _); discriminate].
Qed.

(** One SQLite snapshot supplies all rows in a pass. A busy Keeper may
    finish quickly, but a pass can never admit more than its initial
    capacity. [fuel] also permits the single-ticket API. *)
Section Batch.
Context {key ticket : Type}.
Variable same : key -> key -> bool.

Fixpoint reserve (fuel slots : nat) (busy holds : list key)
    (waiting : list (key * ticket)) : list (key * ticket) :=
  match fuel with
  | 0 => []
  | S n =>
    match schedule same slots busy holds waiting with
    | None => []
    | Some r => r :: reserve n slots (fst r :: busy) holds waiting
    end
  end.

Theorem pass_capacity fuel slots busy holds waiting :
  length (reserve fuel slots busy holds waiting) <= slots - length busy.
Proof.
  revert busy. induction fuel as [|n IH]; intros busy; simpl; [lia|].
  destruct (schedule same slots busy holds waiting) as [r|] eqn:E; [|simpl; lia].
  unfold schedule in E. apply pick_first in E as (Space & _).
  specialize (IH (fst r :: busy)). simpl in *. lia.
Qed.

Theorem pass_unique fuel slots busy holds waiting :
  (forall k, same k k = true) -> NoDup busy ->
  NoDup (rev (map fst (reserve fuel slots busy holds waiting)) ++ busy).
Proof.
  revert busy. induction fuel as [|n IH]; intros busy Refl Unique; simpl; [assumption|].
  destruct (schedule same slots busy holds waiting) as [r|] eqn:E; [|assumption].
  simpl. rewrite <- app_assoc. simpl. apply IH; auto.
  eapply preserves_unique; [exact Refl | exact Unique | exact E].
Qed.

Theorem pass_admitted fuel slots busy holds waiting :
  Forall (fun r => In r waiting /\ free same holds r = true)
    (reserve fuel slots busy holds waiting).
Proof.
  revert busy. induction fuel as [|n IH]; intros busy; simpl; [constructor|].
  destruct (schedule same slots busy holds waiting) as [r|] eqn:E; [|constructor].
  constructor; [|apply IH]. unfold schedule in E.
  apply pick_first in E as (_ & _ & p & t & E & _).
  apply filter_In. rewrite E. apply in_or_app. right. simpl. auto.
Qed.

Theorem pass_progress fuel slots busy holds waiting r :
  length busy < slots -> In r waiting ->
  free same holds r = true -> free same busy r = true ->
  reserve (S fuel) slots busy holds waiting <> [].
Proof.
  intros Space W H B. simpl.
  pose proof (no_head_of_line_blocking same slots busy holds waiting r Space W H B) as P.
  destruct (schedule same slots busy holds waiting); congruence.
Qed.
Theorem pass_complete fuel slots busy holds waiting :
  let selected := reserve fuel slots busy holds waiting in
  let final := rev (map fst selected) ++ busy in
  length selected = fuel \/ slots <= length final \/
  forall r, In r waiting -> free same holds r = false \/ free same final r = false.
Proof.
  revert busy. induction fuel as [|n IH]; intros busy; simpl; [auto|].
  destruct (schedule same slots busy holds waiting) as [r|] eqn:E.
  - specialize (IH (fst r :: busy)). simpl. rewrite <- app_assoc. simpl.
    destruct IH as [H|H]; [left; now f_equal | right; exact H].
  - right. simpl. unfold schedule in E. apply no_idle_slot in E.
    destruct E as [S|All]; [now left|]. right. intros x H.
    destruct (free same holds x) eqn:F; [right | now left].
    rewrite Forall_forall in All. apply All. apply filter_In. auto.
Qed.
End Batch.

(** A preflight is a value for exactly one waiting revision. An in-flight
    child might exit while a discovery read yields to another fiber.
    Reserve no side effect from that stale scan. *)
Definition prepared {revision : Type} (equal : revision -> revision -> bool)
    (now : revision) (seen : option revision) :=
  match seen with None => false | Some prior => equal now prior end.

Theorem prepared_exact {revision : Type} (eqb : revision -> revision -> bool)
    current observed :
  prepared eqb current observed = true <->
  exists prior, observed = Some prior /\ eqb current prior = true.
Proof.
  destruct observed as [v|]; simpl.
  - split; [intro; now exists v|intros (p & E & H); congruence].
  - split; [discriminate|intros (p & E & _); discriminate].
Qed.

Definition may_launch (busy_at_scan busy_now : bool) :=
  negb busy_at_scan && negb busy_now.

Theorem no_repeat_in_pass before after :
  may_launch before after = true <-> before = false /\ after = false.
Proof. destruct before, after; simpl; intuition discriminate. Qed.

(** Running is a reservation. The model must have a fresh owner and
    station even after waiting for the journal. A stale observation
    must not write to a revoked reservation. *)
Inductive admission := Released | Revalidate | Run.

Definition model_admission (reserved same_owner same_station : bool) :=
  if reserved
  then if same_owner && same_station then Run else Revalidate
  else Released.

Theorem admit_only_current reserved owner station :
  model_admission reserved owner station = Run <->
    reserved = true /\ owner = true /\ station = true.
Proof. destruct reserved, owner, station; simpl; intuition discriminate. Qed.

Theorem stale_reservation reserved owner station :
  model_admission reserved owner station = Revalidate <->
    reserved = true /\ (owner = false \/ station = false).
Proof. destruct reserved, owner, station; simpl; intuition discriminate. Qed.

Theorem released_untouched owner station :
  model_admission false owner station = Released.
Proof. reflexivity. Qed.

(** Keep the first refusal for this isolated model walk. The next
    observation is delayed until the adapter reaches the protected send.
    A provider reconnect or a different candidate shares the same history. *)
Section Request.
Context {reason : Type}.

Definition before_request (previous : option reason) (check : unit -> option reason) :=
  match previous with
  | Some why => Some why
  | None => check tt
  end.

Theorem before_request_iff previous check :
  before_request previous check = None <-> previous = None /\ check tt = None.
Proof. destruct previous; simpl; intuition discriminate. Qed.

Theorem refusal_persists why checks :
  fold_left before_request checks (Some why) = Some why.
Proof.
  induction checks; simpl; auto.
Qed.

Theorem all_checks_required checks :
  fold_left before_request checks None = None <->
    Forall (fun check => check tt = None) checks.
Proof.
  induction checks as [|check rest IH]; simpl.
  - split; auto.
  - destruct (check tt) as [why|] eqn:E.
    + rewrite refusal_persists.
      split; [discriminate | intro H; inversion H; congruence].
    + rewrite IH. split; [intro; constructor; assumption | intro H; inversion H; assumption].
Qed.
End Request.

Theorem request_after_wait previous reserved owner station :
  before_request previous (fun _ =>
    match model_admission reserved owner station with
    | Run => None
    | denial => Some denial
    end) = None <->
  previous = None /\ reserved = true /\ owner = true /\ station = true.
Proof.
  rewrite before_request_iff, <- admit_only_current.
  destruct (model_admission reserved owner station); simpl; intuition discriminate.
Qed.

(** A fork result takes a turn by itself. When neither reactions nor
    spontaneous work can start that turn, it must not hide a carried
    row or a schedule. Examine those duties first, without acknowledging
    anything or changing either group's internal order. *)
Section Intake.
Context {event : Type}.
Variable is_duty : event -> bool.

Definition duty_first (urgent : bool) (rows : list event) :=
  if urgent then
    filter is_duty rows ++ filter (fun x => negb (is_duty x)) rows
  else rows.

Theorem intake_preserves x urgent rows :
  In x (duty_first urgent rows) <-> In x rows.
Proof.
  destruct urgent; [|reflexivity].
  unfold duty_first. rewrite in_app_iff, !filter_In.
  destruct (is_duty x); simpl; intuition discriminate.
Qed.

Theorem duty_not_hidden rows x rest :
  (exists y, In y rows /\ is_duty y = true) ->
  duty_first true rows = x :: rest ->
  is_duty x = true.
Proof.
  intros [y [Hy Yes]] H.
  assert (In y (filter is_duty rows)) by (apply filter_In; auto).
  unfold duty_first in H.
  destruct (filter is_duty rows) as [|head tail] eqn:E; [contradiction|].
  simpl in H. inversion H; subst.
  assert (In x (filter is_duty rows)) by (rewrite E; simpl; auto).
  apply filter_In in H1. tauto.
Qed.

Theorem no_intake_change rows : duty_first false rows = rows.
Proof. reflexivity. Qed.
Theorem duty_order_preserved urgent rows :
  filter is_duty (duty_first urgent rows) = filter is_duty rows.
Proof.
  destruct urgent; [|reflexivity].
  unfold duty_first. rewrite filter_app.
  induction rows as [|x xs IH]; [reflexivity|].
  simpl. destruct (is_duty x) eqn:E; simpl; rewrite E; simpl; rewrite IH; reflexivity.
Qed.
End Intake.

Section Wake.
Context {event : Type}.
Variables scheduled carried : event -> bool.

(** A resumed suffix supplies its own authority. At a due boundary
    carry and schedules are one class, in the queue's existing fair order.
    Before the boundary only a schedule can start work on its own. *)
Definition duty_at (periodic : bool) (x : event) :=
  scheduled x || (periodic && carried x).

Definition blocked (exclusive reactive proactive periodic resume : bool) :=
  exclusive && negb (reactive || resume || (proactive && periodic)).

Definition intake_order exclusive reactive proactive periodic resume :=
  duty_first (duty_at periodic)
    (blocked exclusive reactive proactive periodic resume).

Theorem due_fair a b c d rows :
  filter (duty_at true) (intake_order a b c true d rows) =
  filter (duty_at true) rows.
Proof. apply duty_order_preserved. Qed.

Theorem before_due_schedule p rows x rest :
  (exists y, In y rows /\ scheduled y = true) ->
  intake_order true false p false false rows = x :: rest ->
  scheduled x = true.
Proof.
  intros [y [Hy Hs]] H.
  assert (exists z, In z rows /\ duty_at false z = true) as Present.
  { exists y. split; [exact Hy|unfold duty_at; rewrite Hs; reflexivity]. }
  destruct p; simpl in H;
    pose proof (duty_not_hidden _ _ _ _ Present H) as Ready;
    unfold duty_at in Ready; now rewrite Bool.orb_false_r in Ready.
Qed.

Theorem already_authorized e r p t d rows :
  (r || d || (p && t)) = true ->
  intake_order e r p t d rows = rows.
Proof.
  intro H. unfold intake_order, blocked. rewrite H, Bool.andb_false_r. reflexivity.
Qed.
End Wake.

(** A pending Slack approval can only arrive in its own selected cohort. *)
Definition allow_peek (slack_batch slack_grant : bool) :=
  negb (slack_batch || slack_grant).

Theorem peek_has_no_slack a b : allow_peek a b = true -> a = false /\ b = false.
Proof. destruct a,b; simpl; intuition discriminate. Qed.

(** A panel question is sealed once. A worker read can become obsolete
    during admission. Only a fresh open question for the same invitation
    and revision can release the sealed material to a provider. *)
Section Invitation.
Context {question : Type}.
Variable same : question -> question -> bool.
Variable sealed : question.

Definition question_guard (fresh : option question) : option clearance :=
  match fresh with
  | None => Some Revoked
  | Some live => if same sealed live then None else Some Stale
  end.

Theorem question_release_iff previous fresh :
  before_request previous (fun _ => question_guard fresh) = None <->
    previous = None /\ exists live, fresh = Some live /\ same sealed live = true.
Proof.
  rewrite before_request_iff.
  destruct fresh as [live|]; simpl.
  - destruct (same sealed live) eqn:H; split.
    + intros [P _]. split; eauto.
    + intuition.
    + intuition discriminate.
    + intros [_ [other [E H']]]. inversion E; subst. congruence.
  - split.
    + intuition discriminate.
    + intros [_ [other [E _]]]. discriminate.
Qed.

Theorem withdrawal_blocks_retries previous retries :
  fold_left before_request retries
    (before_request previous (fun _ => question_guard None)) <> None.
Proof.
  destruct previous; simpl; rewrite refusal_persists; discriminate.
Qed.
End Invitation.

(** A successfully validated question lost the last seat. Remember
    only its revision and a finite opportunity for the next check.
    [elapsed] counts complete monotonic intervals starting immediately
    before the opportunity is offered. The next allowance covers the
    observation plus the remainder of its last interval. *)
Definition next_grace (prior elapsed : nat) := Nat.max prior (S elapsed).

Theorem observed_covered prior elapsed :
  prior <= next_grace prior elapsed /\ elapsed < next_grace prior elapsed.
Proof. unfold next_grace; lia. Qed.

(** Consider one ticket and revision. B bounds all observed checks in
    this history. Only count a loss when this ticket held the preference
    and its interval expired. An unprotected loss can occur between any
    two such opportunities, without resetting the allowance. *)
Inductive losses (B initial : nat) : nat -> nat -> Prop :=
| start_checks : initial <= S B -> losses B initial initial 0
| other_loss : forall prior n elapsed,
    losses B initial prior n -> elapsed <= B ->
    losses B initial (next_grace prior elapsed) n
| expired_loss : forall prior n elapsed,
    losses B initial prior n -> elapsed <= B -> prior <= elapsed ->
    losses B initial (next_grace prior elapsed) (S n).

Theorem allowance_bounds B initial current n :
  losses B initial current n -> initial + n <= current /\ current <= S B.
Proof. intro H; induction H; unfold next_grace; lia. Qed.

Theorem bounded_expirations B initial current n :
  losses B initial current n -> initial + n <= S B.
Proof. intro H; pose proof (allowance_bounds _ _ _ _ H); lia. Qed.

Theorem final_opportunity B initial current n :
  losses B initial current n -> initial + n = S B ->
  forall elapsed, elapsed <= B -> elapsed < current.
Proof.
  intros H Full elapsed Bound; pose proof (allowance_bounds _ _ _ _ H); lia.
Qed.

(** Read admission within one maintenance generation of one ticket.
    A missing read is not a refusal. Only a committed recovery of the
    pre-effect Running row may permit a prompt recheck. Other signals
    (station changes, sibling completion) do not reset this history. *)
Inductive journal_gate := Available | Interrupted | Recovered | Parked.

Definition lost_read (gate : journal_gate) :=
  match gate with
  | Available => Interrupted
  | Interrupted | Recovered | Parked => Parked
  end.

Definition recovery_committed {D R P} (gate : journal_gate) (row : phase D R P) :=
  match gate, row with
  | Interrupted, Waiting => Recovered
  | _, _ => gate
  end.

Definition can_recheck (gate : journal_gate) :=
  match gate with
  | Available | Recovered => true
  | Interrupted | Parked => false
  end.

Theorem loss_blocks_admission gate :
  can_recheck (lost_read gate) = false.
Proof. destruct gate; reflexivity. Qed.

Theorem recheck_iff {D R P} gate (row : phase D R P) :
  can_recheck (recovery_committed (lost_read gate) row) = true <->
    gate = Available /\ row = Waiting.
Proof. destruct gate, row; simpl; intuition discriminate. Qed.

Theorem one_recovery_per_generation {D R P} gate (first second : phase D R P) :
  recovery_committed
    (lost_read (recovery_committed (lost_read gate) first)) second = Parked.
Proof. destruct gate, first; reflexivity. Qed.

Theorem recovery_requires_pure_writer {D R P} gate mode (before after : phase D R P) why :
  step mode before (Recover why) = Some after ->
  can_recheck (recovery_committed (lost_read gate) after) = true ->
  before = Running /\ after = Waiting /\ gate = Available.
Proof.
  intros Step Admission; apply recheck_iff in Admission as [-> ->].
  destruct before; simpl in Step; try discriminate; auto.
Qed.

(** A context edge must point backwards on the appropriate journal clock.
    Compare settlement sequence for siblings (reverse completion is normal),
    and admission tickets for sequential turns of a conversation. The
    adapter supplies a typed audience containing the owner and lifetime.
    A proposal is only a sibling result. It cannot supply an external reply. *)
Section Recall.
Context {D R P audience clock : Type}.
Variable same : audience -> audience -> bool.
Variable earlier : clock -> clock -> bool.
Variable verified : R -> bool.
Local Abbreviation state := (phase D R P).

Definition certified (mode : scope) (s : state) :=
  match mode, settled s with
  | Private, Some (Proposed _) => true
  | Scoped, Some (Applied _ r) => verified r
  | _, _ => false
  end.

Definition recallable (mode : scope) (target origin : audience)
    (position prior : clock) (s : state) :=
  same target origin && earlier prior position && certified mode s.

Theorem recall_exact m a b now past s :
  recallable m a b now past s = true <->
  same a b = true /\ earlier past now = true /\ certified m s = true.
Proof. unfold recallable. rewrite !andb_true_iff. tauto. Qed.

Theorem recall_scoped a b now past s :
  recallable Scoped a b now past s = true ->
  exists d r, settled s = Some (Applied d r) /\ verified r = true.
Proof.
  rewrite recall_exact. intros [_ [_ H]]. unfold certified in H.
  destruct (settled s) as [[d|d r|p| |d p]|] eqn:E; try discriminate.
  eauto.
Qed.

Theorem recall_private a b now past s :
  recallable Private a b now past s = true ->
  exists d, settled s = Some (Proposed d).
Proof.
  rewrite recall_exact. intros [_ [_ H]]. unfold certified in H.
  destruct (settled s) as [[d|d r|p| |d p]|] eqn:E; try discriminate.
  eauto.
Qed.

Theorem foreign_result_hidden m a b now past s :
  same a b = false -> recallable m a b now past s = false.
Proof. unfold recallable. now intros ->. Qed.

Theorem no_future_context m a b now past s :
  earlier past now = false -> recallable m a b now past s = false.
Proof. unfold recallable. intros ->. now rewrite Bool.andb_false_r. Qed.

Theorem acknowledgement_preserves_context m a b now past o :
  recallable m a b now past (Ready o) =
  recallable m a b now past (Joined o).
Proof. reflexivity. Qed.
End Recall.

(** Previous results are optional. A successfully authenticated pocket is
    the current event, even if the local evidence for a past answer expired.
    Do not put the stale value beside its warning in the model's input.
    Only an explicit, independently authorized read can reopen history. *)
Inductive exposure := Inline_proposal | Historical_link | Capacity_link.

Definition project_previous (b : basis) (same_task room : bool) :=
  match relevance_of b, same_task, room with
  | Current, true, true => Inline_proposal
  | Current, true, false => Capacity_link
  | _, _, _ => Historical_link
  end.

Theorem inline_previous_exact b t room :
  project_previous b t room = Inline_proposal <->
  b = Same_basis /\ t = true /\ room = true.
Proof. destruct b, t, room; simpl; intuition discriminate. Qed.

Theorem changed_previous_hidden b t room :
  relevance_of b = Historical -> project_previous b t room = Historical_link.
Proof. destruct b; simpl; intuition discriminate. Qed.

Theorem reproject_previous_once b t :
  project_previous b t true = Inline_proposal ->
  project_previous b t false = Capacity_link.
Proof. rewrite inline_previous_exact. intros [-> [-> _]]. reflexivity. Qed.

Definition read_proposal {D R P} (explicit authorized : bool) (s : phase D R P) :=
  match explicit && authorized, settled s with
  | true, Some (Proposed d) => Some d
  | _, _ => None
  end.

Theorem read_proposal_exact {D R P} a b (s : phase D R P) d :
  read_proposal a b s = Some d <->
  a = true /\ b = true /\ settled s = Some (Proposed d).
Proof.
  split.
  - unfold read_proposal. destruct (a && b) eqn:E; try discriminate.
    apply andb_true_iff in E as [-> ->].
    destruct (settled s) as [[x|x r|p| |x p]|]; try discriminate.
    intros H. inversion H. auto.
  - intros [-> [-> E]]. unfold read_proposal. now rewrite E.
Qed.

(** Turn progress and the immutable evidence at a call site are different
    clocks. Reuse evidence only for a continuous owner and the live task.
    An observed unassigned Keeper is distinct from an unavailable read. *)
Section ScopeBasis.
Context {task stamp : Type}.
Variable same_task : task -> task -> bool.

Definition retained_basis (continuous : bool) (expected : task)
    (observed : option task) (source : option stamp) : option stamp :=
  match observed with
  | Some actual => if continuous && same_task expected actual then source else None
  | None => None
  end.

Theorem retained_exact c expected observed source result :
  retained_basis c expected observed source = Some result <->
  c = true /\ source = Some result /\
    exists actual, observed = Some actual /\ same_task expected actual = true.
Proof.
  destruct observed as [t|]; simpl.
  - destruct (c && same_task expected t) eqn:E.
    + apply andb_true_iff in E as [-> Match].
      split; [intro H; eauto | tauto].
    + split; [discriminate|].
      intros [-> [_ [actual [Equal Match]]]]. inversion Equal; subst.
      simpl in E. congruence.
  - split; [discriminate|]. intros [_ [_ [t [H _]]]]. discriminate.
Qed.

Theorem replacement_forgets expected observed source :
  retained_basis false expected observed source = None.
Proof. destruct observed; reflexivity. Qed.

Theorem unreadable_task_forgets continuous expected source :
  retained_basis continuous expected None source = None.
Proof. reflexivity. Qed.
End ScopeBasis.

(** Preparing a request is not a model response. A provider refusal,
    including a retry of the same first prompt, cannot turn the previous
    turn's trailing Tool message into a result of this turn. *)
Inductive round_observation := Preparing | Received | Restored.
Inductive round_position := Before_response | After_response.

Definition observe_round (p : round_position) (e : round_observation) :=
  match e with
  | Preparing => p
  | Received | Restored => After_response
  end.

Definition tool_followup (p : round_position) (ends_in_tool : bool) :=
  match p with Before_response => false | After_response => ends_in_tool end.

Theorem retry_keeps_context p tail :
  tool_followup (observe_round p Preparing) tail = tool_followup p tail.
Proof. reflexivity. Qed.

Theorem first_request_keeps_context n tail :
  tool_followup (Nat.iter n (fun p => observe_round p Preparing) Before_response) tail = false.
Proof. induction n; simpl; auto. Qed.

Theorem post_tool_requires_answer p tail :
  tool_followup p tail = true <-> p = After_response /\ tail = true.
Proof. destruct p, tail; simpl; intuition discriminate. Qed.

Theorem response_advances p e :
  e <> Preparing -> observe_round p e = After_response.
Proof. destruct e; simpl; congruence. Qed.

(** The adapter supplies all rows from one authoritative Goal read.
    Equivalence includes padded aliases. A successful binding requires
    exactly one equivalent row and an exact identity on that row. *)
Section TaskSnapshot.
Context {row stamp : Type}.
Variable alias exact : row -> bool.

Definition unique_goal (rows : list row) : option row :=
  match filter alias rows with
  | [r] => if exact r then Some r else None
  | _ => None
  end.

Theorem unique_goal_exact rows g :
  unique_goal rows = Some g <->
  filter alias rows = [g] /\ exact g = true.
Proof.
  unfold unique_goal. destruct (filter alias rows) as [|x [|y more]].
  - split; [discriminate|intros [H _]; discriminate].
  - destruct (exact x) eqn:E.
    + split.
      * intro H. injection H as H. subst g. split; [reflexivity|exact E].
      * intros [H _]. injection H as H. now subst g.
    + split; [discriminate|intros [H A]; inversion H; subst; congruence].
  - split; [discriminate|intros [H _]; discriminate].
Qed.

Theorem ambiguous_goal_forgotten x y more rows :
  filter alias rows = x :: y :: more -> unique_goal rows = None.
Proof. intro H. unfold unique_goal. now rewrite H. Qed.

(** The external lease check must cover the whole read of the task,
    links and goals. A missing fence discards even well-formed rows. *)
Definition seal_evidence (held active : bool) (candidate : option stamp) :=
  if held && active then candidate else None.

Theorem sealed_evidence_exact held active value e :
  seal_evidence held active value = Some e <->
  held = true /\ active = true /\ value = Some e.
Proof. destruct held, active; simpl; intuition discriminate. Qed.

Theorem lease_loss_forgets active value :
  seal_evidence false active value = None.
Proof. reflexivity. Qed.
End TaskSnapshot.

(** The host can decline a body before transport, or a provider can
    return 413 after streaming has begun. Only a pre-dispatch local limit
    may remove optional history locally. No response or observed tool
    activity may be treated as an unsent request. *)
Inductive body_stage := Local_limit | Provider_413.
Inductive body_action := Fit_locally | Refused_body | Fence_response.

Definition body_decision (stage : body_stage) (activity : bool) :=
  if activity then Fence_response
  else match stage with
       | Local_limit => Fit_locally
       | Provider_413 => Refused_body
       end.

Definition local_retry (permitted reduced settled : bool) :=
  permitted && reduced && settled.

Theorem activity_fences_body stage :
  body_decision stage true = Fence_response.
Proof. reflexivity. Qed.

Theorem provider_body_before_activity stage observed :
  body_decision stage observed = Refused_body <->
  stage = Provider_413 /\ observed = false.
Proof. destruct stage, observed; simpl; intuition discriminate. Qed.

Theorem local_limit_before_send stage observed :
  body_decision stage observed = Fit_locally <->
  stage = Local_limit /\ observed = false.
Proof. destruct stage, observed; simpl; intuition discriminate. Qed.

Theorem local_retry_exact permitted reduced settled :
  local_retry permitted reduced settled = true <->
  permitted = true /\ reduced = true /\ settled = true.
Proof. unfold local_retry. rewrite !andb_true_iff. tauto. Qed.

(** Native messages have two distinct scopes. A conversation orders
    everyone speaking there. Memory is further partitioned by speaker,
    receiver and the lifetime of this Keeper. A Discord thread is itself
    a channel. The parent is part of the binding, never an alias for it. *)
Inductive conversation_key (id : Type) :=
| SlackThread (team channel root : id)
| DiscordChannel (guild channel : id).
Arguments SlackThread {id}.
Arguments DiscordChannel {id}.

Section Conversation.
Context {id : Type}.
Variable eq_id : id -> id -> bool.

Definition same_conversation (a b : conversation_key id) :=
  match a,b with
  | SlackThread t c r, SlackThread t' c' r' =>
    eq_id t t' && eq_id c c' && eq_id r r'
  | DiscordChannel g c, DiscordChannel g' c' =>
    eq_id g g' && eq_id c c'
  | _,_ => false
  end.

Definition same_reader a b (speaker binding lifetime : bool) :=
  same_conversation a b && speaker && binding && lifetime.

Theorem distinct_networks t c r g d :
  same_conversation (SlackThread t c r) (DiscordChannel g d) = false.
Proof. reflexivity. Qed.

Theorem slack_thread_exact t c r u d s :
  same_conversation (SlackThread t c r) (SlackThread u d s) = true <->
  eq_id t u = true /\ eq_id c d = true /\ eq_id r s = true.
Proof. simpl. rewrite !andb_true_iff. tauto. Qed.

Theorem discord_channel_exact g c h d :
  same_conversation (DiscordChannel g c) (DiscordChannel h d) = true <->
  eq_id g h = true /\ eq_id c d = true.
Proof. simpl. apply andb_true_iff. Qed.

Theorem reader_requires_order a b s d k :
  same_reader a b s d k = true <->
  same_conversation a b = true /\ s = true /\ d = true /\ k = true.
Proof. unfold same_reader. rewrite !andb_true_iff. tauto. Qed.

Theorem another_speaker_forgets a b d k :
  same_reader a b false d k = false.
Proof. unfold same_reader. now rewrite andb_false_r. Qed.
End Conversation.

(** Both admissions are checked by the one writer of the Keeper. A
    previously accepted operation owns a retry even across policy changes.
    A conflict, an unreadable store or two records must never pick a lane. *)
Inductive operation_record := Unseen | Matching | Conflict | Unavailable_record.
Inductive operation_path :=
| Queue_turn | Start_dialogue | Reuse_turn | Reuse_dialogue | Refuse_operation.

Definition route_operation (turn fork : operation_record) (permitted : bool) :=
  match turn, fork with
  | Unseen, Unseen => if permitted then Start_dialogue else Queue_turn
  | Matching, Unseen => Reuse_turn
  | Unseen, Matching => Reuse_dialogue
  | _, _ => Refuse_operation
  end.

Definition dialogue_grant (eligible bound reactive configured : bool) :=
  eligible && bound && reactive && configured.

Theorem dialogue_grant_exact a b c d :
  dialogue_grant a b c d = true <->
  a = true /\ b = true /\ c = true /\ d = true.
Proof. unfold dialogue_grant. rewrite !andb_true_iff. tauto. Qed.

Theorem new_dialogue_only t f p :
  route_operation t f p = Start_dialogue <->
  t = Unseen /\ f = Unseen /\ p = true.
Proof. destruct t, f, p; simpl; intuition discriminate. Qed.

Theorem new_turn_only t f p :
  route_operation t f p = Queue_turn <->
  t = Unseen /\ f = Unseen /\ p = false.
Proof. destruct t, f, p; simpl; intuition discriminate. Qed.

Theorem replay_respects_admission t f p p' :
  t <> Unseen \/ f <> Unseen ->
  route_operation t f p = route_operation t f p'.
Proof. destruct t, f; simpl; intuition congruence. Qed.

Theorem replay_never_redispatches t f p :
  t <> Unseen \/ f <> Unseen ->
  route_operation t f p <> Start_dialogue /\ route_operation t f p <> Queue_turn.
Proof. destruct t, f; simpl; intuition discriminate. Qed.

Theorem uncertain_never_falls_back t f p :
  t = Conflict \/ t = Unavailable_record \/ f = Conflict \/ f = Unavailable_record \/
  (t = Matching /\ f = Matching) ->
  route_operation t f p = Refuse_operation.
Proof. destruct t, f; simpl; intuition congruence. Qed.

(** A channel reply can only settle by a confirmed provider write, an
    explicit failure, cancellation, or an unknown effect. The generic
    scoped state machine also permits private proposals for some adapters.
    This refinement rejects those at both append and journal replay. *)
Inductive reply_check := Check_step | No_proposal | Bad_receipt.

Section Reply.
Context {D R P : Type}.
Variable verified : D -> R -> bool.
Local Abbreviation state := (phase D R P).
Local Abbreviation event := (action D R P).

Definition check_reply (s : state) (a : event) :=
  match a with
  | Return _ => No_proposal
  | Confirm r =>
    match s with
    | Dispatching d => if verified d r then Check_step else Bad_receipt
    | _ => Bad_receipt
    end
  | _ => Check_step
  end.

Definition reply_step (s : state) (a : event) :=
  match check_reply s a with
  | Check_step => step Scoped s a
  | No_proposal | Bad_receipt => None
  end.

Theorem no_draft_delivery s d : reply_step s (Return d) = None.
Proof. reflexivity. Qed.

Theorem reply_never_proposed s a d : reply_step s a <> Some (Ready (Proposed d)).
Proof.
  unfold reply_step.
  destruct a; try destruct auth; try destruct ack; destruct s; simpl;
    try discriminate.
  all: match goal with |- context [verified ?x ?y] => destruct (verified x y) end;
       discriminate.
Qed.

Theorem confirmed_reply_iff s a d r :
  reply_step s a = Some (Ready (Applied d r)) <->
  s = Dispatching d /\ a = Confirm r /\ verified d r = true.
Proof.
  split.
  - unfold reply_step.
    destruct a; try destruct auth; try destruct ack; destruct s; simpl;
      try discriminate.
    match goal with |- context [verified ?x ?y] => destruct (verified x y) eqn:E end;
      try discriminate. intro H. inversion H; subst. auto.
  - intros [-> [-> E]]. unfold reply_step, check_reply. now rewrite E.
Qed.

Theorem reply_refines_scoped s a next :
  reply_step s a = Some next -> step Scoped s a = Some next.
Proof. unfold reply_step. destruct (check_reply s a); congruence. Qed.
End Reply.

(** Each canonical destination has one delivery in progress. Private
    thoughts and station work all share the original parent queue. A
    transcript follows its conversation across speakers. The journal still
    assigns a single settlement sequence to all these destinations. *)
Section Handoff.
Context {id : Type}.
Variable eq_id : id -> id -> bool.
Local Abbreviation target := (option (conversation_key id)).

Definition shares_destination (a b : target) :=
  match a,b with
  | None,None => true
  | Some x,Some y => same_conversation eq_id x y
  | _,_ => false
  end.

Theorem parent_independent x :
  shares_destination None (Some x) = false /\
  shares_destination (Some x) None = false.
Proof. split; reflexivity. Qed.

Theorem delivery_order_for_dialogue a b :
  shares_destination (Some a) (Some b) = true <->
  same_conversation eq_id a b = true.
Proof. reflexivity. Qed.

Theorem same_reader_same_destination a b s d k :
  same_reader eq_id a b s d k = true ->
  shares_destination (Some a) (Some b) = true.
Proof. rewrite reader_requires_order. simpl. tauto. Qed.

Theorem blocked_handoff {ticket : Type} (busy : list target) (row : target * ticket) :
  free (shares_destination) busy row = true ->
  forall target0, In target0 busy -> shares_destination (fst row) target0 = false.
Proof.
  intros H t InT. unfold free in H.
  destruct (shares_destination (fst row) t) eqn:E; [|reflexivity].
  assert (existsb (shares_destination (fst row)) busy = true) by
    (apply existsb_exists; exists t; auto).
  rewrite H0 in H. discriminate.
Qed.
End Handoff.

(** A journaled transcript is readable as evidence but never a new
    request. In particular an unknown send cannot publish a draft to
    history, and a replay has no power to mint another answer. A fork that
    failed sent nothing. Its message goes back to the Keeper's own turn,
    which writes the history. *)
Inductive channel_line (D : Type) :=
| Spoken (answer : D)
| Reply_unknown
| Reply_cancelled.

Arguments Spoken {D}.
Arguments Reply_unknown {D}.
Arguments Reply_cancelled {D}.

Section Transcript.
Context {D R P : Type}.
Variable verified : D -> R -> bool.
Definition channel_history (o : outcome D R P) : option (channel_line D) :=
  match o with
  | Proposed _ => None
  | Applied d r => if verified d r then Some (Spoken d) else None
  | Failed _ => None
  | Uncertain _ _ => Some Reply_unknown
  | Cancelled => Some Reply_cancelled
  end.

Theorem history_requires_receipt o d :
  channel_history o = Some (Spoken d) <->
  exists r, o = Applied d r /\ verified d r = true.
Proof.
  split.
  - destruct o as [|v r| | |]; simpl; try discriminate.
    destruct (verified v r) eqn:E; [|discriminate].
    intro H. inversion H; subst. exists r. auto.
  - intros [r [-> E]]. simpl. now rewrite E.
Qed.

Theorem spoken_iff_confirmed s a d :
  (exists o, reply_step verified s a = Some (Ready o) /\
             channel_history o = Some (Spoken d)) <->
  exists r, s = Dispatching d /\ a = Confirm r /\ verified d r = true.
Proof.
  split.
  - intros [o [E H]]. apply history_requires_receipt in H.
    destruct H as [r [-> _]]. exists r.
    now apply (confirmed_reply_iff verified).
  - intros [r H]. exists (Applied d r). split.
    + now apply (confirmed_reply_iff verified).
    + apply history_requires_receipt. exists r. tauto.
Qed.

Theorem unknown_drafts_irrelevant x y p q :
  channel_history (Uncertain x p) = channel_history (Uncertain y q).
Proof. reflexivity. Qed.

(** Whether a message goes back to the Keeper's own turn. *)
Definition handed_back (s : phase D R P) :=
  match settled s with Some (Failed _) => true | _ => false end.

Theorem handed_back_has_no_line o :
  handed_back (Ready o) = true -> channel_history o = None.
Proof. destruct o; unfold handed_back; simpl; intro H; try discriminate H; reflexivity. Qed.

(** A send that may have reached the channel never goes back, so the
    speaker cannot get two answers. *)
Theorem possible_send_stays mode d a s :
  step mode (Dispatching d) a = Some s -> handed_back s = true ->
  exists p, a = Reject p.
Proof.
  destruct a; simpl; try discriminate;
    repeat match goal with |- context [match ?x with _ => _ end] => destruct x end;
    intros H; inversion H; subst; simpl; try discriminate; eauto.
Qed.

Theorem handed_back_survives_join o :
  handed_back (Joined o) = handed_back (Ready o).
Proof. reflexivity. Qed.
End Transcript.

(** Native operations and existing chat operations share an owner. Under
    that owner's serialization, earlier ordinary work keeps its lane.
    When ordinary work follows a fork it can be accepted immediately but
    must wait to be claimed. These rules also apply to file-bearing events
    and to old work that crosses a change of policy.

    A fork has no tools. It answers only while the Keeper is busy with
    another turn. An idle Keeper answers itself. [returned] says that the
    fork was handed back. If it is the fork of this exact message, the
    message is an ordinary one, and no second fork starts for it. *)
Definition native_route t f (returned offered busy pending_turn : bool) :=
  match f, returned with
  | Matching, true => route_operation t Unseen false
  | _, _ => route_operation t f (offered && busy && negb pending_turn)
  end.

Theorem native_start_iff t f r p busy pending :
  native_route t f r p busy pending = Start_dialogue <->
    t = Unseen /\ f = Unseen /\ p = true /\ busy = true /\ pending = false.
Proof. destruct t, f, r, p, busy, pending; simpl; intuition discriminate. Qed.

Theorem idle_keeper_answers r p pending :
  native_route Unseen Unseen r p false pending = Queue_turn.
Proof. now destruct r, p, pending. Qed.

Theorem earlier_turn_stays_serial r p busy :
  native_route Unseen Unseen r p busy true = Queue_turn.
Proof. now destruct r, p, busy. Qed.

(** A redelivery finds the first decision, whether or not the Keeper is
    still busy. *)
Theorem native_replay_stays_put t f r p p' busy busy' a b :
  t <> Unseen \/ f <> Unseen ->
  native_route t f r p busy a = native_route t f r p' busy' b.
Proof. destruct t, f, r; simpl; intuition congruence. Qed.

(** The returned message gets one turn. A repeated hand-back, or the same
    event sent again by the service, finds that turn. *)
Theorem returned_message_gets_one_turn p busy pending :
  native_route Unseen Matching true p busy pending = Queue_turn /\
  native_route Matching Matching true p busy pending = Reuse_turn.
Proof. split; reflexivity. Qed.

Theorem changed_message_is_refused r p busy pending :
  native_route Unseen Conflict r p busy pending = Refuse_operation.
Proof. now destruct r. Qed.

Section RoomOrder.
Context {id : Type}.
Variable eq_id : id -> id -> bool.
Local Abbreviation room := (conversation_key id).

Definition may_claim_turn (target : option room) (outstanding : option (list room)) :=
  match target, outstanding with
  | None, _ => true
  | Some _, None => false
  | Some k, Some active => negb (existsb (same_conversation eq_id k) active)
  end.

Theorem claim_respects_all_rooms k active :
  may_claim_turn (Some k) (Some active) = true <->
    forall a, In a active -> same_conversation eq_id k a = false.
Proof.
  simpl. rewrite negb_true_iff. split.
  - intros H a I. destruct (same_conversation eq_id k a) eqn:E; [|reflexivity].
    assert (existsb (same_conversation eq_id k) active = true)
      by (apply existsb_exists; exists a; auto).
    congruence.
  - intros H. destruct (existsb (same_conversation eq_id k) active) eqn:E; [|reflexivity].
    apply existsb_exists in E. destruct E as [a [I E]]. specialize (H a I). congruence.
Qed.

Theorem unreadable_blocks_only_native k :
  may_claim_turn (Some k) None = false /\ may_claim_turn None None = true.
Proof. split; reflexivity. Qed.

Theorem no_overlap_from_either_side t f r p busy pending k active a :
  (native_route t f r p busy pending = Start_dialogue -> pending = false) /\
  (In a active -> same_conversation eq_id k a = true ->
     may_claim_turn (Some k) (Some active) = false).
Proof.
  split.
  - rewrite native_start_iff. tauto.
  - intros I E. destruct (may_claim_turn (Some k) (Some active)) eqn:M; [|reflexivity].
    pose proof ((proj1 (claim_respects_all_rooms k active)) M a I). congruence.
Qed.
End RoomOrder.

(** A previous lifetime cannot start another turn or deliver its private
    result to a new owner. It may still have an external writer. An
    unobservable room set needs a fresh observation. *)
Definition same_dialogue_owner {id : Type} (eq_id : id -> id -> bool)
    (trace_equal : bool) (expected : id) (live : option id) :=
  match live with Some actual => trace_equal && eq_id expected actual | None => false end.

Theorem same_dialogue_owner_iff {id : Type} eq_id t (expected : id) live :
  same_dialogue_owner eq_id t expected live = true <->
    t = true /\ exists actual, live = Some actual /\ eq_id expected actual = true.
Proof.
  destruct live as [a|]; simpl.
  - rewrite andb_true_iff. split.
    + intros [-> H]. split; [reflexivity|exists a;auto].
    + intros [-> [b [E H]]]. inversion E; subst. auto.
  - split; [discriminate|intros [_ [a [E _]]]; discriminate].
Qed.

Section Earlier.
Context {D R P : Type}.
Local Abbreviation state := (phase D R P).
Definition room_predecessor (same : bool) (s : state) :=
  same || occupied s.

Theorem previous_only_writers (s : state) :
  room_predecessor false s = true <-> occupied s = true.
Proof. reflexivity. Qed.

Theorem retired_wait_cannot_block :
  room_predecessor false Waiting = false /\
  room_predecessor false (Ready Cancelled) = false.
Proof. split; reflexivity. Qed.

(** A retired owner never writes its transcript line, so nothing would ever
    release a room that waited for it. *)
Theorem older_writer_holds d p :
  room_predecessor false (Dispatching d) = true /\
  room_predecessor false (Ready (Uncertain d p)) = false.
Proof. split; reflexivity. Qed.

Definition writer_left_room (s next : state) :=
  occupied s && negb (room_predecessor false next).

Theorem retirement_wake s next :
  occupied s = true -> room_predecessor false next = false ->
  writer_left_room s next = true.
Proof. unfold writer_left_room. intros -> ->. reflexivity. Qed.

Theorem unknown_send_wakes_room d p :
  writer_left_room (Dispatching d) (Ready (Uncertain d p)) = true.
Proof. reflexivity. Qed.
End Earlier.

Definition retry_observation (missing due changed ready : bool) :=
  missing || due || changed || ready.

Theorem unreadable_reobserved due changed ready :
  retry_observation true due changed ready = true.
Proof. reflexivity. Qed.

(** A restart may find more receipts than slots. At least one writer
    can finish an already accepted handoff even when starts are paused.
    Room release notifications describe current readiness, so one more
    observation subsumes every signal during the same observation. *)
Definition handoff_capacity (slots : nat) :=
  match slots with 0 => 1 | S _ => slots end.

Theorem handoff_capacity_positive n : 0 < handoff_capacity n.
Proof. destruct n; simpl; lia. Qed.
Theorem handoff_limit_live n : 0 < n -> handoff_capacity n = n.
Proof. destruct n; simpl; lia. Qed.

Inductive release_state := Dormant | Notifying | Notify_again.
Definition signal_release (s : release_state) :=
  match s with Dormant => Notifying | Notifying | Notify_again => Notify_again end.
Definition finish_release (s : release_state) :=
  match s with Notify_again => Notifying | Dormant | Notifying => Dormant end.

Theorem one_followup s :
  s <> Dormant -> finish_release (signal_release s) = Notifying.
Proof. destruct s; simpl; congruence. Qed.

Theorem coalesce_release s :
  s <> Dormant -> signal_release (signal_release s) = signal_release s.
Proof. destruct s; simpl; congruence. Qed.

Theorem quiet_after_followup s :
  finish_release (finish_release s) = Dormant.
Proof. destruct s; reflexivity. Qed.

(** A Slack receipt can use either the original timestamp key or its
    scoped successor. Only an established different channel may be ignored.
    Ambiguous identities cannot create a second acceptance in either lane. *)
Inductive alias_evidence :=
  | Absent_alias | Separate_channel | Same_event | Unknown_alias.
Inductive turn_identity :=
  | No_turn | Scoped_turn | Legacy_turn | Identity_conflict.

Definition original_turn (scoped : bool) (alias : alias_evidence) : turn_identity :=
  match alias with
  | Unknown_alias => Identity_conflict
  | Same_event => if scoped then Identity_conflict else Legacy_turn
  | Absent_alias | Separate_channel => if scoped then Scoped_turn else No_turn
  end.

Definition turn_record (id : turn_identity) (exact : bool) :=
  match id with
  | No_turn => Unseen
  | Scoped_turn | Legacy_turn => if exact then Matching else Conflict
  | Identity_conflict => Conflict
  end.

Definition alias_route scoped alias exact f returned p busy pending :=
  native_route (turn_record (original_turn scoped alias) exact) f returned p busy pending.

Theorem alias_new_iff scoped alias exact f returned p busy pending :
  let path := alias_route scoped alias exact f returned p busy pending in
  (path = Start_dialogue \/ path = Queue_turn) <->
  scoped = false /\ (alias = Absent_alias \/ alias = Separate_channel) /\
  (f = Unseen \/ f = Matching /\ returned = true).
Proof.
  destruct scoped,alias,exact,f,returned,p,busy,pending; simpl; intuition discriminate.
Qed.

Theorem two_receipts_refused exact f returned p busy pending :
  alias_route true Same_event exact f returned p busy pending = Refuse_operation.
Proof. now destruct f, returned. Qed.

Theorem unknown_alias_refused scoped exact f returned p busy pending :
  alias_route scoped Unknown_alias exact f returned p busy pending = Refuse_operation.
Proof. now destruct f, returned. Qed.

Theorem alias_migration f returned p busy pending :
  alias_route false Same_event true f returned p busy pending =
  alias_route true Absent_alias true f returned p busy pending.
Proof. reflexivity. Qed.

Theorem unrelated_time_collision scoped exact f returned p busy pending :
  alias_route scoped Separate_channel exact f returned p busy pending =
  alias_route scoped Absent_alias exact f returned p busy pending.
Proof. reflexivity. Qed.

Definition new_turn_key {A : Type} (connector : bool) (wire scoped : A) :=
  if connector then scoped else wire.

Theorem native_keys_converge {A : Type} (older scoped : A) :
  new_turn_key true older scoped = new_turn_key true scoped scoped /\
  new_turn_key false older scoped = older.
Proof. split; reflexivity. Qed.
