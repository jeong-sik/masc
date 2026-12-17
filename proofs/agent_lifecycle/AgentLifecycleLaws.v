(** Status updates within one invocation. The caller serializes reports and
    discards the old snapshot when starting another invocation. A refusal
    changes no field. A refresh may update the snapshot without moving. *)
From Stdlib Require Import List Bool.
Import ListNotations.

Inductive status := Accepted | Ready | Running | Completed | Failed.
Inductive decision := Move | Refresh | Invalid | Closed.

Definition decide (current requested : status) : decision :=
  match current, requested with
  | Completed, _ | Failed, _ => Closed
  | Accepted, Accepted | Ready, Ready | Running, Running => Refresh
  | Accepted, Ready | Ready, Running | Running, Ready
  | Running, Completed | _, Failed => Move
  | _, _ => Invalid
  end.

Definition terminal (s : status) :=
  match decide s s with Closed => true | _ => false end.

Definition successors (s : status) :=
  filter (fun t => match decide s t with Move => true | _ => false end)
         [Accepted; Ready; Running; Completed; Failed].

Definition edge (s t : status) :=
  (s = Accepted /\ (t = Ready \/ t = Failed)) \/
  (s = Ready /\ (t = Running \/ t = Failed)) \/
  (s = Running /\ (t = Ready \/ t = Completed \/ t = Failed)).

Theorem move_iff s t : decide s t = Move <-> edge s t.
Proof. destruct s, t; unfold edge; simpl; intuition congruence. Qed.

Theorem terminal_iff s : terminal s = true <-> s = Completed \/ s = Failed.
Proof. destruct s; cbv; intuition congruence. Qed.

Theorem refresh_iff s t :
  decide s t = Refresh <-> s = t /\ terminal s = false.
Proof. destruct s, t; cbv; intuition congruence. Qed.

Theorem closed_iff s t : decide s t = Closed <-> terminal s = true.
Proof. destruct s, t; cbv; intuition congruence. Qed.

Theorem invalid_iff s t :
  decide s t = Invalid <-> terminal s = false /\ s <> t /\ ~ edge s t.
Proof. rewrite <- move_iff. destruct s, t; cbv; intuition congruence. Qed.

Theorem successors_iff s t : In t (successors s) <-> edge s t.
Proof. rewrite <- move_iff. destruct s, t; cbv; intuition congruence. Qed.

Theorem successors_unique s : NoDup (successors s).
Proof.
  destruct s; cbv; repeat constructor; simpl; intuition congruence.
Qed.

Definition advance s t :=
  match decide s t with Move | Refresh => t | Invalid | Closed => s end.

Theorem unchanged_on_refusal s t :
  decide s t = Closed \/ decide s t = Invalid -> advance s t = s.
Proof. unfold advance. intros [H|H]; rewrite H; reflexivity. Qed.

Theorem changed_iff s t : advance s t <> s <-> edge s t.
Proof. rewrite <- move_iff. destruct s, t; cbv; intuition congruence. Qed.

Fixpoint run (s : status) (updates : list status) : status :=
  match updates with
  | [] => s
  | next :: rest => run (advance s next) rest
  end.

Theorem run_app s before after :
  run s (before ++ after) = run (run s before) after.
Proof. revert s. induction before as [|r rs IH]; simpl; auto. Qed.

Theorem terminal_absorbs s updates :
  terminal s = true -> run s updates = s.
Proof.
  intros End. induction updates as [|r rs IH]; simpl; auto.
  rewrite unchanged_on_refusal. exact IH. left. now apply closed_iff.
Qed.

Theorem one_completion s t :
  s <> Completed -> advance s t = Completed -> s = Running /\ t = Completed.
Proof. destruct s, t; cbv; intuition congruence. Qed.

(** Every successful history from a fresh acceptance includes the update
    that completed a running agent, even with arbitrary refused reports. *)
Theorem completed_iff s updates :
  s <> Completed ->
  (run s updates = Completed <->
   exists before after,
     updates = before ++ Completed :: after /\ run s before = Running).
Proof.
  intros Start. split.
  - revert s Start. induction updates as [|t ts IH]; intros s Start Done.
    + simpl in Done. contradiction.
    + simpl in Done.
      assert (Split : advance s t = Completed \/ advance s t <> Completed)
        by (destruct (advance s t); intuition discriminate).
      destruct Split as [Next|Next].
      * destruct (one_completion s t Start Next) as [-> ->].
        exists [], ts. auto.
      * destruct (IH _ Next Done) as [pre [post [Eq Reach]]].
        exists (t :: pre), post. simpl. now rewrite Eq, Reach.
  - intros [pre [post [-> Reach]]].
    rewrite run_app, Reach. simpl. apply terminal_absorbs. reflexivity.
Qed.

Theorem multiround_completion n :
  run Ready (concat (repeat [Running; Ready] n) ++ [Running; Completed]) = Completed.
Proof. induction n; simpl; auto. Qed.

Theorem cannot_skip_execution : run Accepted [Ready; Completed] = Ready.
Proof. reflexivity. Qed.

Module Snapshot.

Section Merge.
Context {A : Type}.

Definition prefer (first fallback : option A) :=
  match first with Some value => Some value | None => fallback end.

Definition owner (agent : A) (previous supplied : option A) :=
  prefer supplied (prefer previous (Some agent)).

Theorem explicit_assignment default prior worker :
  owner default prior (Some worker) = Some worker.
Proof. reflexivity. Qed.

Theorem preserves_assignment default worker :
  owner default (Some worker) None = Some worker.
Proof. reflexivity. Qed.

Theorem default_only_when_unassigned default :
  owner default None None = Some default.
Proof. reflexivity. Qed.

Theorem assignment_is_total default previous supplied :
  exists worker, owner default previous supplied = Some worker.
Proof. destruct previous, supplied; eexists; reflexivity. Qed.

Theorem first_observation (prior : A) update :
  prefer (Some prior) update = Some prior.
Proof. reflexivity. Qed.

Theorem record_new_observation (value : A) :
  prefer None (Some value) = Some value.
Proof. reflexivity. Qed.

End Merge.
End Snapshot.

Module Recovery.

(** A durable turn has already collected its response. Enter its replay
    without simulating a provider call or reporting a new token. [None]
    refuses the replay. [Some []] means it is already running. *)
Definition route {S : Type} (equal : S -> S -> bool) (final : S -> bool)
    (ready running : S) (current : option S) : option (list S) :=
  match current with
  | None => Some [ready; running]
  | Some s =>
    if final s then None
    else if equal s running then Some []
    else if equal s ready then Some [running]
    else Some [ready; running]
  end.

Section Status.
Variable equal : status -> status -> bool.
Hypothesis eq_spec : forall x y, equal x y = true <-> x = y.
Definition reports := route equal terminal Ready Running.

Theorem absent : reports None = Some [Ready; Running].
Proof. reflexivity. Qed.

Theorem final_refused s : reports (Some s) = None <-> terminal s = true.
Proof.
  unfold reports, route. destruct (terminal s), (equal s Running), (equal s Ready);
    simpl; intuition discriminate.
Qed.

Theorem accepted : reports (Some Accepted) = Some [Ready; Running].
Proof.
  unfold reports, route. cbn [terminal decide].
  destruct (equal Accepted Running) eqn:H. apply eq_spec in H. discriminate.
  destruct (equal Accepted Ready) eqn:K. apply eq_spec in K. discriminate.
  reflexivity.
Qed.

Theorem ready : reports (Some Ready) = Some [Running].
Proof.
  unfold reports, route. cbn [terminal decide].
  destruct (equal Ready Running) eqn:H. apply eq_spec in H. discriminate.
  rewrite (proj2 (eq_spec Ready Ready) eq_refl). reflexivity.
Qed.

Theorem running : reports (Some Running) = Some [].
Proof.
  unfold reports, route. cbn [terminal decide].
  rewrite (proj2 (eq_spec Running Running) eq_refl). reflexivity.
Qed.

Fixpoint permitted (s : status) (steps : list status) : Prop :=
  match steps with
  | [] => True
  | t :: ts => edge s t /\ permitted t ts
  end.

Theorem replay_enters_running s steps :
  reports (Some s) = Some steps ->
  permitted s steps /\ run s steps = Running.
Proof.
  destruct s.
  - rewrite accepted. intros H. inversion H. cbv. intuition congruence.
  - rewrite ready. intros H. inversion H. cbv. intuition congruence.
  - rewrite running. intros H. inversion H. cbv. split; constructor.
  - discriminate.
  - discriminate.
Qed.

Theorem replay_outcomes s steps :
  reports (Some s) = Some steps ->
  run s (steps ++ [Completed]) = Completed /\
  run s (steps ++ [Failed]) = Failed /\
  run s (steps ++ [Ready]) = Ready.
Proof.
  intros H. apply replay_enters_running in H as [_ E].
  rewrite !run_app, E. repeat split.
Qed.
End Status.

Theorem direct_completion_refused : decide Accepted Completed = Invalid.
Proof. reflexivity. Qed.
End Recovery.

Module Invocation.

(** A scope without a worker trace is different from a direct pipeline call
    outside a public invocation. Only the latter can consult the snapshot. *)
Section Trace.
Context {Id : Type}.

Definition current_trace (scope : option (option Id)) (snapshot : unit -> option Id) :=
  match scope with Some worker => worker | None => snapshot tt end.

Definition event_id (worker : option Id) (fresh : unit -> Id) :=
  match worker with Some id => id | None => fresh tt end.

Theorem scoped_history_independent worker earlier later fresh :
  event_id (current_trace (Some worker) earlier) fresh =
  event_id (current_trace (Some worker) later) fresh.
Proof. reflexivity. Qed.

Theorem traced id snapshot fresh :
  event_id (current_trace (Some (Some id)) snapshot) fresh = id.
Proof. reflexivity. Qed.

Theorem untraced_isolated previous snapshot fresh :
  fresh tt <> previous ->
  event_id (current_trace (Some None) snapshot) fresh <> previous.
Proof. exact (fun H => H). Qed.

Theorem direct_call snapshot fresh :
  event_id (current_trace None snapshot) fresh = event_id (snapshot tt) fresh.
Proof. reflexivity. Qed.
End Trace.

Inductive entry := Full | Single.

Section Settle.
Context {E : Type}.
Inductive outcome :=
| Answer | Terminal_tool | Yielded | Returned_error (error : E) | Raised (error : E).
Inductive action := Finish | Continue | Fail (error : E).

(** The callback sees the pre-terminal snapshot. A raised exception bypasses
    it. A cooperative yield never asks for completion, even on a full run. *)
Definition settle (mode : entry) (result : outcome) : action * option bool :=
  let notify ok := match mode with Full => Some ok | Single => None end in
  match result with
  | Answer | Terminal_tool => (Finish, notify true)
  | Yielded => (Continue, None)
  | Returned_error err => (Fail err, notify false)
  | Raised err => (Fail err, None)
  end.

Definition report (a : action) :=
  match a with Finish => Completed | Continue => Ready | Fail _ => Failed end.

Theorem callback_only_full mode result ok :
  snd (settle mode result) = Some ok <->
  mode = Full /\
  ((ok = true /\ (result = Answer \/ result = Terminal_tool)) \/
   (ok = false /\ exists err, result = Returned_error err)).
Proof.
  destruct mode, result, ok; simpl; split; try discriminate;
    try solve [intros; intuition congruence | intros; eauto 8].
  all: intros H; repeat destruct H as [H|H] || destruct H as [H K];
    intuition (try congruence; firstorder discriminate).
Qed.

Theorem single_silent result : snd (settle Single result) = None.
Proof. destruct result; reflexivity. Qed.

Theorem same_status result : fst (settle Single result) = fst (settle Full result).
Proof. destruct result; reflexivity. Qed.

Theorem failure_keeps_error mode result err :
  fst (settle mode result) = Fail err <->
  result = Returned_error err \/ result = Raised err.
Proof. destruct mode, result; cbv; intuition congruence. Qed.

Theorem running_outcome mode result :
  edge Running (report (fst (settle mode result))) /\
  advance Running (report (fst (settle mode result))) = report (fst (settle mode result)).
Proof. destruct mode, result; cbv; intuition congruence. Qed.

Theorem continuation_iff mode result :
  terminal (report (fst (settle mode result))) = false <-> result = Yielded.
Proof. destruct mode, result; cbv; intuition congruence. Qed.

Theorem replay_settles equal
  (eq_spec : forall x y, equal x y = true <-> x = y)
  s steps mode result :
  Recovery.reports equal (Some s) = Some steps ->
  run s (steps ++ [report (fst (settle mode result))]) =
    report (fst (settle mode result)).
Proof.
  intro H. apply (Recovery.replay_enters_running equal eq_spec) in H as [_ K].
  rewrite run_app, K. exact (proj2 (running_outcome mode result)).
Qed.

Theorem final_stays_final mode result rest :
  result <> Yielded ->
  run Running (report (fst (settle mode result)) :: rest) =
    report (fst (settle mode result)).
Proof.
  intro H. simpl. rewrite (proj2 (running_outcome mode result)).
  apply terminal_absorbs. destruct mode, result; try reflexivity; contradiction.
Qed.
End Settle.
End Invocation.

Module Input.

(** The adapter maps [result] to OCaml's result and supplies separate
    errors for an empty continuation and for a different request. *)
Inductive result (A B : Type) := Success (a : A) | Failure (b : B).
Arguments Success {A B} _.
Arguments Failure {A B} _.

Section Owner.
Context {P Id R : Type}.
Variable key : P -> Id * Id.
Variable equal : Id -> Id -> bool.
Variables empty stale : R.

Definition settle (current : option P) (supplied : P) : result P R :=
  match current with
  | None => Failure empty
  | Some owned =>
    let '(run, request) := key owned in
    let '(r, q) := key supplied in
    if equal run r && equal request q then Success owned else Failure stale
  end.

Theorem empty_refused p : settle None p = Failure empty.
Proof. reflexivity. Qed.

Hypothesis eq_spec : forall x y, equal x y = true <-> x = y.

Theorem settle_iff current supplied owned :
  settle current supplied = Success owned <->
  current = Some owned /\ key owned = key supplied.
Proof.
  destruct current as [p|].
  - cbn [settle]. destruct (key p) as [r q] eqn:K.
    destruct (key supplied) as [s t] eqn:L.
    destruct (equal r s && equal q t) eqn:Test.
    + apply andb_true_iff in Test. rewrite !eq_spec in Test.
      split; intros H; intuition congruence.
    + split; [discriminate|]. intros [H Hkey]. inversion H; subst.
      rewrite K in Hkey. inversion Hkey; subst.
      rewrite (proj2 (eq_spec s s) eq_refl), (proj2 (eq_spec t t) eq_refl) in Test.
      discriminate.
  - simpl. intuition congruence.
Qed.

Theorem stale_refused p supplied :
  key p <> key supplied -> settle (Some p) supplied = Failure stale.
Proof.
  intro Different. unfold settle.
  destruct (key p) as [r q], (key supplied) as [s t].
  destruct (equal r s && equal q t) eqn:Test; auto.
  apply andb_true_iff in Test. rewrite !eq_spec in Test. intuition congruence.
Qed.

Theorem canonical_only p supplied :
  key p = key supplied -> settle (Some p) supplied = Success p.
Proof. intro E. now apply settle_iff. Qed.

Section Save.
Context {State E : Type}.
Variable prepare : P -> State.
Variable save : State -> result unit E.

Inductive settlement := Refused (reason : R) | Unwritten (error : E) | Stored (next : State).

(** Pass functions, so a refused claim cannot build a message or call
    the sink in the strict target language. Save the exact candidate once. *)
Definition commit (claim : result P R) :=
  match claim with
  | Failure reason => Refused reason
  | Success owned =>
    let next := prepare owned in
    match save next with
    | Failure error => Unwritten error
    | Success _ => Stored next
    end
  end.

Definition attempt current supplied := commit (settle current supplied).

Theorem refused_claim r : commit (Failure r) = Refused r.
Proof. reflexivity. Qed.

Theorem stored_iff current supplied next :
  attempt current supplied = Stored next <->
  exists owned, current = Some owned /\ key owned = key supplied /\
                next = prepare owned /\ save next = Success tt.
Proof.
  split.
  - unfold attempt. destruct (settle current supplied) as [p|r] eqn:Claim;
      cbn [commit]; [|discriminate].
    apply settle_iff in Claim as [Owner Key].
    destruct (save (prepare p)) as [[]|e] eqn:Saved; [|discriminate].
    intros H. inversion H; subst. exists p. auto.
  - intros [p [-> [Key [-> Saved]]]].
    unfold attempt. rewrite (canonical_only p supplied Key).
    cbn [commit]. now rewrite Saved.
Qed.

Definition remaining (prior : option P) (step : settlement) :=
  match step with Stored _ => None | Refused _ | Unwritten _ => prior end.

Theorem failed_save p supplied err :
  key p = key supplied -> save (prepare p) = Failure err ->
  attempt (Some p) supplied = Unwritten err /\
  remaining (Some p) (attempt (Some p) supplied) = Some p.
Proof.
  intros K F. unfold attempt. rewrite (canonical_only p supplied K).
  cbn [commit]. rewrite F. split; reflexivity.
Qed.

Theorem stale_keeps_replacement p supplied :
  key p <> key supplied ->
  remaining (Some p) (attempt (Some p) supplied) = Some p.
Proof. intro H. unfold attempt. rewrite (stale_refused p supplied H). reflexivity. Qed.

End Save.

Section History.
Context {State E : Type}.

(** A retry can carry a different answer, and the same sink can refuse
    a write and later acknowledge it. No new wait is installed here. *)
Record proposal := {
  supplied : P;
  candidate : P -> State;
  persist : State -> result unit E
}.

Definition submit current entry :=
  attempt (candidate entry) (persist entry) current (supplied entry).

Fixpoint replies (current : option P) (requests : list proposal) : list State :=
  match requests with
  | [] => []
  | entry :: rest =>
    let step := submit current entry in
    let tail := replies (remaining current step) rest in
    match step with Stored s => s :: tail | Refused _ | Unwritten _ => tail end
  end.

Theorem no_owner_no_write requests : replies None requests = [].
Proof. induction requests; simpl; auto. Qed.

Theorem once_only current requests :
  replies current requests = [] \/
  exists next, replies current requests = [next].
Proof.
  revert current. induction requests as [|p ps IH]; intro current; [now left|].
  cbn [replies]. destruct (submit current p); cbn [remaining]; try apply IH.
  rewrite no_owner_no_write. right. eexists. reflexivity.
Qed.

Definition declined p entry :=
  key p <> key (supplied entry) \/
  exists err, persist entry (candidate entry p) = Failure err.

Theorem declined_step p entry :
  declined p entry ->
  submit (Some p) entry = Refused stale \/
  exists err, submit (Some p) entry = Unwritten err.
Proof.
  intro D. unfold submit, attempt.
  destruct (settle (Some p) (supplied entry)) as [q|r] eqn:K.
  - apply settle_iff in K as [H Key]. inversion H; subst.
    unfold declined in D. destruct D as [N|[e Save]]; [contradiction|].
    right. exists e. cbn [commit]. now rewrite Save.
  - assert (N : key p <> key (supplied entry)).
    { intro Equal. rewrite (canonical_only _ _ Equal) in K. discriminate. }
    rewrite (stale_refused _ _ N) in K. inversion K; subst. now left.
Qed.

Theorem retry_preserves_wait p prefix rest :
  Forall (declined p) prefix ->
  replies (Some p) (prefix ++ rest) = replies (Some p) rest.
Proof.
  intro Prior. induction Prior as [|x xs D All IH]; [reflexivity|].
  cbn [app replies]. destruct (declined_step p x D) as [No|[e No]];
    rewrite No; exact IH.
Qed.

Theorem first_saved_wins p prefix entry rest :
  Forall (declined p) prefix ->
  key p = key (supplied entry) ->
  persist entry (candidate entry p) = Success tt ->
  replies (Some p) (prefix ++ entry :: rest) = [candidate entry p].
Proof.
  intros Prior Key Saved. rewrite (retry_preserves_wait p _ _ Prior).
  assert (H : submit (Some p) entry = Stored (candidate entry p)).
  { unfold submit. apply stored_iff. exists p. auto. }
  cbn [replies]. rewrite H. cbn [remaining]. now rewrite no_owner_no_write.
Qed.
End History.

Section Prepare.
Context {State E : Type}.

Inductive acceptance :=
| Applied (next : State)
| Blocked (error : E)
| Superseded.

(** Synchronous hook output belongs to the current turn. With no previous
    wait it needs no extra checkpoint. Otherwise save that output and the
    removal of the original wait in one operation. *)
Definition accept (claim : option P -> P -> result P R) (prior current : option P)
    (output : bool) (build : unit -> State) (write : State -> result unit E) :=
  match prior, current with
  | None, None => Applied (build tt)
  | None, Some _ => Superseded
  | Some _, None =>
    (* A reply arrived while the hook ran. Its message is already part of
       [build]. Persist only if the hook has another observation to add. *)
    let next := build tt in
    if output then
      match write next with
      | Success _ => Applied next
      | Failure err => Blocked err
      end
    else Applied next
  | Some expected, Some _ =>
    match commit (fun _ => build tt) write (claim current expected) with
    | Refused _ => Superseded
    | Unwritten err => Blocked err
    | Stored next => Applied next
    end
  end.

Theorem no_previous_wait output build write :
  accept settle None None output build write = Applied (build tt).
Proof. reflexivity. Qed.

Theorem replacement_untouched prior p output build write :
  (forall expected, prior = Some expected -> key p <> key expected) ->
  accept settle prior (Some p) output build write = Superseded.
Proof.
  intro H. destruct prior as [old|]; [|reflexivity].
  unfold accept. rewrite (stale_refused p old (H old eq_refl)). reflexivity.
Qed.

Theorem acceptance_iff previous current output build write next :
  accept settle (Some previous) (Some current) output build write = Applied next <->
  key current = key previous /\ next = build tt /\ write next = Success tt.
Proof.
  unfold accept.
  destruct (settle (Some current) previous) as [p|r] eqn:H; cbn [commit].
  - apply settle_iff in H as [Owner Key]. inversion Owner; subst.
    destruct (write (build tt)) as [[]|e] eqn:S; intuition congruence.
  - split; [discriminate|]. intros [Eq _].
    rewrite (canonical_only _ _ Eq) in H. discriminate.
Qed.

Theorem failure_blocks p output build write err :
  write (build tt) = Failure err ->
  accept settle (Some p) (Some p) output build write = Blocked err.
Proof.
  intro H. unfold accept. rewrite (canonical_only p p eq_refl).
  cbn [commit]. now rewrite H.
Qed.

Theorem answered_during_hook p build write next :
  accept settle (Some p) None true build write = Applied next <->
  next = build tt /\ write next = Success tt.
Proof.
  unfold accept. destruct (write (build tt)) as [[]|e] eqn:S; intuition congruence.
Qed.

Theorem answered_without_output p build write :
  accept settle (Some p) None false build write = Applied (build tt).
Proof. reflexivity. Qed.
End Prepare.
End Owner.
End Input.

Module Slot.
Section Ownership.
Context {Token : Type}.
Variable same : Token -> Token -> bool.

Inductive command := Enter (caller : Token) | Leave (caller : Token).

(** One atomic observation. A successful caller must install the proposed
    value by compare-and-set or retry on the actual observed value. *)
Definition change (prior : option Token) (request : command) : option Token * bool :=
  match prior, request with
  | None, Enter caller => (Some caller, true)
  | Some owner, Leave caller =>
    if same owner caller then (None, true) else (prior, false)
  | None, Leave _ | Some _, Enter _ => (prior, false)
  end.

Theorem refused_preserves prior request :
  snd (change prior request) = false -> fst (change prior request) = prior.
Proof.
  destruct prior as [owner|], request as [c|c]; simpl; try reflexivity; try discriminate.
  destruct (same owner c); simpl; intuition discriminate.
Qed.

Theorem enter_iff prior caller :
  snd (change prior (Enter caller)) = true <-> prior = None.
Proof. destruct prior; simpl; intuition discriminate. Qed.

Theorem no_reentry owner caller :
  change (Some owner) (Enter caller) = (Some owner, false).
Proof. reflexivity. Qed.

Hypothesis eq_spec : forall x y, same x y = true <-> x = y.

Theorem leave_iff prior caller :
  snd (change prior (Leave caller)) = true <-> prior = Some caller.
Proof.
  destruct prior as [owner|]; simpl; [|intuition discriminate].
  destruct (same owner caller) eqn:H; simpl.
  - apply eq_spec in H. intuition congruence.
  - split; [discriminate|]. intro K. inversion K; subst.
    rewrite (proj2 (eq_spec caller caller) eq_refl) in H. discriminate.
Qed.

Theorem exact_release owner :
  change (Some owner) (Leave owner) = (None, true).
Proof. simpl. rewrite (proj2 (eq_spec owner owner) eq_refl). reflexivity. Qed.

Fixpoint history prior requests :=
  match requests with
  | [] => prior
  | request :: rest => history (fst (change prior request)) rest
  end.

Theorem held_until_release owner requests :
  ~ In (Leave owner) requests ->
  history (Some owner) requests = Some owner.
Proof.
  induction requests as [|request rest IH]; [reflexivity|].
  intro Absent. cbn [history].
  assert (K : snd (change (Some owner) request) = false).
  { destruct request as [c|c]; [reflexivity|].
    destruct (snd (change (Some owner) (Leave c))) eqn:H; [|reflexivity].
    apply leave_iff in H. inversion H; subst. exfalso. apply Absent. now left. }
  rewrite (refused_preserves _ _ K). apply IH. intro H. apply Absent. now right.
Qed.

Theorem next_call_after_release owner calls next :
  ~ In (Leave owner) calls ->
  change (fst (change (history (Some owner) calls) (Leave owner))) (Enter next) =
  (Some next, true).
Proof. intro H. rewrite (held_until_release owner calls H), exact_release. reflexivity. Qed.

End Ownership.
End Slot.

Module Handoff.
Section Targets.
Context {Name : Type}.
Variable equal : Name -> Name -> bool.
Variable blank : Name.
Variable reserved : Name -> bool.

Inductive decision := Available | Empty | Duplicate (name : Name) | Conflict (name : Name).

Fixpoint check seen names :=
  match names with
  | [] => Available
  | n :: rest =>
    if equal n blank then Empty
    else if existsb (equal n) seen then Duplicate n
    else if reserved n then Conflict n
    else check (n :: seen) rest
  end.

Definition validate := check [].

Hypothesis eq_spec : forall x y, equal x y = true <-> x = y.

Lemma seen_iff n seen : existsb (equal n) seen = true <-> In n seen.
Proof.
  rewrite existsb_exists. split.
  - intros [p [H K]]. apply eq_spec in K. now subst.
  - intro H. exists n. split; [exact H | now apply eq_spec].
Qed.

Definition admissible seen names :=
  NoDup names /\
  forall n, In n names -> n <> blank /\ ~ In n seen /\ reserved n = false.

Lemma admissible_cons seen n rest :
  admissible seen (n :: rest) <->
  n <> blank /\ ~ In n seen /\ reserved n = false /\ admissible (n :: seen) rest.
Proof.
  unfold admissible. rewrite NoDup_cons_iff. simpl.
  split.
  - intros [[New Distinct] All].
    destruct (All n (or_introl eq_refl)) as [Nonempty [Disjoint Free]].
    repeat split; try assumption.
    + apply (All _ (or_intror H)).
    + intros [E|Old].
      * subst. contradiction.
      * apply (proj1 (proj2 (All _ (or_intror H)))). exact Old.
    + apply (proj2 (proj2 (All _ (or_intror H)))).
  - intros [Nonempty [Disjoint [Free [Distinct All]]]]. split.
    + split; [|assumption]. intro H.
      apply (proj1 (proj2 (All n H))). now left.
    + intros x [<-|H]; auto.
      destruct (All x H) as [A [B C]]. repeat split; try assumption.
      intro Old. apply B. now right.
Qed.

Theorem check_iff seen names : check seen names = Available <-> admissible seen names.
Proof.
  revert seen. induction names as [|n rest IH]; intro seen.
  - unfold admissible. simpl. split; [|auto]. split; [constructor|tauto].
  - cbn [check]. rewrite admissible_cons.
    destruct (equal n blank) eqn:E.
    + apply eq_spec in E. intuition congruence.
    + assert (N : n <> blank) by (rewrite <- eq_spec; congruence).
      destruct (existsb (equal n) seen) eqn:S.
      * apply seen_iff in S. intuition congruence.
      * assert (D : ~ In n seen) by (rewrite <- seen_iff; congruence).
        destruct (reserved n) eqn:R.
        -- intuition congruence.
        -- rewrite IH. intuition congruence.
Qed.

Theorem available_iff names :
  validate names = Available <->
  NoDup names /\ forall n, In n names -> n <> blank /\ reserved n = false.
Proof.
  unfold validate. rewrite check_iff. unfold admissible. simpl. firstorder.
Qed.

Theorem reserved_excluded names n :
  validate names = Available -> reserved n = true -> ~ In n names.
Proof.
  rewrite available_iff. intros [_ All] Held InList.
  destruct (All n InList). congruence.
Qed.

End Targets.
End Handoff.

Module Fork.
Section Evidence.
Context {Trace Id : Type}.
Variable key : Trace -> Id.
Variable equal : Id -> Id -> bool.

(** The evidence supplied here belongs to this agent's successful finish.
    Another caller sharing the sink cannot replace it. *)
Definition evidence (current : option Id) (completed : option Trace) :=
  match current, completed with
  | Some id, Some run => if equal id (key run) then Some run else None
  | _, _ => None
  end.

Theorem fresh current : evidence current None = None.
Proof. destruct current; reflexivity. Qed.

Theorem evidence_iff (eq_spec : forall x y, equal x y = true <-> x = y)
    current completed run :
  evidence current completed = Some run <->
  completed = Some run /\ current = Some (key run).
Proof.
  destruct current as [id|], completed as [stored|]; simpl; try solve [intuition congruence].
  destruct (equal id (key stored)) eqn:H.
  - apply eq_spec in H. intuition congruence.
  - assert (D : id <> key stored) by (rewrite <- eq_spec; congruence).
    intuition congruence.
Qed.
End Evidence.

Section Copy.
Context {State : Type}.

(** A callback may fork its own agent before it returns a save result.
    It observes the frozen, still-current conversation. *)
Definition view (saving : option State) (read_locked : unit -> State) :=
  match saving with Some before => before | None => read_locked tt end.

Theorem during_save before read_locked : view (Some before) read_locked = before.
Proof. reflexivity. Qed.

Theorem after_save read_locked : view None read_locked = read_locked tt.
Proof. reflexivity. Qed.
End Copy.
End Fork.

Module Authority.

Inductive use := Pipeline | Reply | Delegate.
Section Caller.
Context {Token : Type}.
Variable same : Token -> Token -> bool.

(** The active token is held in the agent, the calling token in the
    fiber. Only a direct internal pipeline can use a journal without a
    public invocation on either side. *)
Definition permitted (purpose : use) (active calling : option Token) :=
  match active, calling with
  | Some expected, Some current => same expected current
  | None, None => match purpose with Pipeline => true | Reply | Delegate => false end
  | Some _, None | None, Some _ => false
  end.

Context {Sink Journal : Type}.
Inductive target := Memory | Caller (sink : Sink) | Durable (journal : Journal).

Definition destination purpose active calling (sink : option Sink) (journal : option Journal) :=
  match sink with
  | Some explicit => Caller explicit
  | None =>
    match journal with
    | Some scope => if permitted purpose active calling then Durable scope else Memory
    | None => Memory
    end
  end.

Theorem explicit_only purpose active calling sink journal :
  destination purpose active calling (Some sink) journal = Caller sink.
Proof. reflexivity. Qed.

Theorem durable_iff purpose active calling sink journal scope :
  destination purpose active calling sink journal = Durable scope <->
  sink = None /\ journal = Some scope /\ permitted purpose active calling = true.
Proof.
  destruct sink, journal, (permitted purpose active calling) eqn:P;
    cbn [destination]; try rewrite P; intuition congruence.
Qed.

Hypothesis eq_spec : forall x y, same x y = true <-> x = y.

Theorem public_use_iff purpose active calling :
  purpose <> Pipeline ->
  (permitted purpose active calling = true <->
   exists owner, active = Some owner /\ calling = Some owner).
Proof.
  intro Public. destruct active as [a|], calling as [b|]; cbn [permitted].
  - rewrite eq_spec. split.
    + intros ->. exists b. auto.
    + intros [t [A B]]. congruence.
  - split; [discriminate|]. intros [t [_ H]]. discriminate.
  - split; [discriminate|]. intros [t [H _]]. discriminate.
  - destruct purpose; try contradiction; split; try discriminate;
      intros [t [H _]]; discriminate.
Qed.

Theorem reply_requires_owner active calling sink journal scope :
  destination Reply active calling sink journal = Durable scope ->
  exists owner, active = Some owner /\ calling = Some owner.
Proof.
  rewrite durable_iff. intros [_ [_ H]].
  assert (N : Reply <> Pipeline) by discriminate.
  exact (proj1 (public_use_iff Reply active calling N) H).
Qed.

Theorem foreign_or_expired purpose active caller scope :
  active <> Some caller ->
  destination purpose active (Some caller) None (Some scope) = Memory.
Proof.
  intro H. destruct active as [owner|]; [|reflexivity].
  cbn [destination permitted]. destruct (same owner caller) eqn:E; [|reflexivity].
  apply eq_spec in E. congruence.
Qed.
End Caller.
End Authority.

Module Prompt.
Inductive decision := Valid | Unbound | Missing | Changed | Different.

Section Replay.
Context {Index Message Digest Content : Type}.
Variable lookup : Index -> option Message.
Variable fingerprint : Index -> Message -> Digest.
Variable same : Digest -> Digest -> bool.
Variable matches : Message -> Content -> bool.

(** A plain scope can continue a low-level turn without a caller prompt.
    A prompted replay must have an exact binding. A bound scope also
    checks its stored message when entered by a low-level driver. *)
Definition verify (binding : option (Index * Digest)) (supplied : option Content) :=
  match binding with
  | None => match supplied with None => Valid | Some _ => Unbound end
  | Some (i, expected) =>
    match lookup i with
    | None => Missing
    | Some stored =>
      if same expected (fingerprint i stored) then
        match supplied with
        | None => Valid
        | Some prompt => if matches stored prompt then Valid else Different
        end
      else Changed
    end
  end.

Theorem prompted_requires_binding prompt : verify None (Some prompt) = Unbound.
Proof. reflexivity. Qed.

Theorem prompted_iff binding prompt :
  verify binding (Some prompt) = Valid <->
  exists i digest stored, binding = Some (i, digest) /\ lookup i = Some stored /\
    same digest (fingerprint i stored) = true /\ matches stored prompt = true.
Proof.
  split.
  - destruct binding as [[i d]|]; [|discriminate]. cbn [verify].
    destruct (lookup i) as [m|] eqn:At; [|discriminate].
    destruct (same d (fingerprint i m)) eqn:Equal; [|discriminate].
    destruct (matches m prompt) eqn:Exact; [|discriminate].
    intro. exists i, d, m. auto.
  - intros [i [d [m [-> [At [Equal Exact]]]]]].
    cbn [verify]. now rewrite At, Equal, Exact.
Qed.

Theorem bound_turn_iff i d :
  verify (Some (i, d)) None = Valid <->
  exists m, lookup i = Some m /\ same d (fingerprint i m) = true.
Proof.
  split.
  - cbn [verify]. destruct (lookup i) as [m|] eqn:At; [|discriminate].
    destruct (same d (fingerprint i m)) eqn:Equal; [|discriminate].
    intro. exists m. auto.
  - intros [m [At Equal]]. cbn [verify]. now rewrite At, Equal.
Qed.
End Replay.

Section History.
Context {Message Digest Content : Type}.
Variable fingerprint : nat -> Message -> Digest.
Variable same : Digest -> Digest -> bool.
Variable matches : Message -> Content -> bool.
Hypothesis self : forall d, same d d = true.

Theorem append_position prefix (stored : Message) suffix :
  nth_error (prefix ++ stored :: suffix) (length prefix) = Some stored.
Proof. induction prefix; simpl; auto. Qed.

(** The exact appended position survives earlier conversations and any
    later context supplied as User messages. *)
Theorem replay_at_append prefix stored suffix prompt :
  let i := length prefix in
  verify (nth_error (prefix ++ stored :: suffix)) fingerprint same matches
         (Some (i, fingerprint i stored)) (Some prompt) =
  if matches stored prompt then Valid else Different.
Proof. cbn [verify]. rewrite append_position, self. reflexivity. Qed.
End History.
End Prompt.
