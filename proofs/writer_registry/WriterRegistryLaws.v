(** One Keeper in the process writer registry. Membership is sampled
    independently of the table. A candidate does not own files until
    its reservation is visible AND a subsequent sample succeeds. *)
From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Inductive route_to (Writer : Type) :=
| Unavailable
| Use (w : Writer)
| Reserve.
Arguments Unavailable {Writer}.
Arguments Use {Writer} _.
Arguments Reserve {Writer}.

(** Existing writers take events until they process Retire. The
    registry callback can raise, and is only needed on a miss. *)
Definition route {Writer} (closed : bool) (live : option Writer)
    (registered : unit -> bool) :=
  if closed then Unavailable else
  match live with
  | Some writer => Use writer
  | None => if registered tt then Reserve else Unavailable
  end.

Definition start (closed : bool) (registered : unit -> bool) :=
  negb closed && registered tt.

Inductive miss := Table_closed | Not_registered.
Definition explain (closed : bool) := if closed then Table_closed else Not_registered.

Theorem missing_while_open {W} closed (current : option W) reg :
  route closed current reg = Unavailable ->
  explain closed = Not_registered <-> closed = false /\ current = None /\ reg tt = false.
Proof. destruct closed,current; cbn; try destruct (reg tt); intuition congruence. Qed.

Theorem refused_start closed reg :
  start closed reg = false ->
  explain closed = Not_registered <-> closed = false /\ reg tt = false.
Proof. destruct closed; cbn; destruct (reg tt); intuition congruence. Qed.

Definition detach {Writer} (same : Writer -> Writer -> bool) retiring current :=
  match current with None => false | Some w => same w retiring end.

Inductive retirement (Writer : Type) :=
| Protected
| Release
| Wait (w : Writer).
Arguments Protected {Writer}.
Arguments Release {Writer}.
Arguments Wait {Writer} _.

Definition removal {Writer} (registered : bool) (entry : option Writer) :=
  if registered then Protected else
  match entry with None => Release | Some w => Wait w end.

Theorem existing {W} closed current registered (w : W) :
  route closed current registered = Use w <->
  closed = false /\ current = Some w.
Proof. destruct current,closed; cbn; try destruct (registered tt); intuition congruence. Qed.

Theorem reserve_only {W} closed (current : option W) reg :
  route closed current reg = Reserve <->
  closed = false /\ current = None /\ reg tt = true.
Proof. destruct current,closed; cbn; destruct (reg tt); intuition congruence. Qed.

Theorem registered_write_has_route {W} (current : option W) reg :
  reg tt = true -> route false current reg <> Unavailable.
Proof. intros H. destruct current; cbn; congruence || now rewrite H. Qed.

Theorem registered_before_start closed reg :
  start closed reg = true <-> closed = false /\ reg tt = true.
Proof. unfold start. now rewrite andb_true_iff,negb_true_iff. Qed.

Theorem held_until_gone {W} reg (current : option W) :
  removal reg current = Release <-> reg = false /\ current = None.
Proof. destruct reg,current; cbn; intuition congruence. Qed.

Theorem retire_after_queue {W} reg (current : option W) :
  removal reg current = Protected <-> reg = true.
Proof. destruct reg,current; cbn; intuition congruence. Qed.

Theorem only_its_own_slot {W} eq (spec : forall x y : W, eq x y = true <-> x = y)
    retiring current :
  detach eq retiring current = true <-> current = Some retiring.
Proof. destruct current; cbn; [rewrite spec|]; intuition congruence. Qed.


Module Table.
Inductive phase := Pending | Launched | Retiring | Retired.
Definition slot := option (nat * phase).

Record state := State {
  registered : bool;
  closed : bool;
  entry : slot;
  owners : list nat
}.

Definition live (s : slot) :=
  match s with
  | Some (id,Pending) | Some (id,Launched) | Some (id,Retiring) => Some id
  | _ => None
  end.
Definition holds (s : slot) :=
  match s with Some (id,Launched) | Some (id,Retiring) => [id] | _ => [] end.
Definition replace s item ids := State (registered s) (closed s) item ids.
Definition membership s b := State b (closed s) (entry s) (owners s).
Definition change s candidate :=
  replace s (Some (candidate,Pending)) (owners s).

(** [owners] contains the writers entitled to touch the files. The
    waiter stays in the table until the lock is released. Neither a
    stale cleanup nor a competing domain can retire a replacement. *)
Inductive action :=
| Registry | Install | Boot | Drop | Decide | Ended | Forget | Shutdown | Observe.

Inductive step : action -> state -> state -> Prop :=
| Register s b : step Registry s (membership s b)
| Claim s observed first candidate :
    route false (live observed) first = Reserve ->
    entry s = observed ->
    step Install s (change s candidate)
| Launch s id :
    entry s = Some (id,Pending) ->
    start (closed s) (fun _ => registered s) = true ->
    step Boot s (replace s (Some (id,Launched)) (id :: owners s))
| Abort s id :
    entry s = Some (id,Pending) ->
    step Drop s (replace s (Some (id,Retired)) (owners s))
| Decide_retire s id :
    entry s = Some (id,Launched) ->
    registered s = false \/ closed s = true ->
    step Decide s (replace s (Some (id,Retiring)) (owners s))
| Release_after_lock s id :
    entry s = Some (id,Retiring) ->
    step Ended s (replace s (Some (id,Retired)) (remove Nat.eq_dec id (owners s)))
| Cleanup s id :
    entry s = Some (id,Retired) ->
    step Forget s (replace s None (owners s))
| Close s :
    step Shutdown s (State (registered s) true (entry s) (owners s))
| Stay s : step Observe s s.

Definition blank := State false false None [].
Inductive reachable : state -> Prop :=
| Init : reachable blank
| Next s t a : reachable s -> step a s t -> reachable t.

Lemma valid_install s t :
  step Install s t -> live (entry s) = None /\ owners t = owners s.
Proof.
  intros H. inversion H; subst.
  match goal with E : route _ _ _ = Reserve |- _ => apply reserve_only in E end.
  cbn. tauto.
Qed.

Theorem one_live_writer s : reachable s -> owners s = holds (entry s).
Proof.
  induction 1 as [|s t a P A H]; [reflexivity|].
  destruct H; cbn; auto.
  - apply reserve_only in H. destruct H as [_ [L _]].
    rewrite A,H0. destruct observed as [[id []]|]; auto; discriminate.
  - now rewrite A,H.
  - now rewrite A,H.
  - now rewrite A,H.
  - rewrite A,H. cbn. now destruct (Nat.eq_dec id id).
  - now rewrite A,H.
Qed.

Theorem release_safe s :
  reachable s -> removal (registered s) (entry s) = Release ->
  registered s = false /\ owners s = [].
Proof.
  intros H E. apply held_until_gone in E. rewrite (one_live_writer H), (proj2 E).
  split; [tauto|reflexivity].
Qed.

Theorem no_new_owner a s t :
  step a s t -> registered s = false ->
  incl (owners t) (owners s).
Proof.
  intros E F. destruct E; cbn; try apply incl_refl.
  - apply registered_before_start in H0. destruct H0. congruence.
  - intros z I. apply in_remove in I. tauto.
Qed.

Inductive absent_steps : state -> state -> Prop :=
| Here s : absent_steps s s
| More s t u a : registered s = false -> step a s t -> absent_steps t u -> absent_steps s u.

Theorem no_reopening_after_release s t :
  reachable s -> removal (registered s) (entry s) = Release ->
  absent_steps s t -> owners t = [].
Proof.
  intros R F A. pose proof (proj2 (release_safe R F)) as E. clear R F.
  induction A; [exact E|]. apply IHA.
  pose proof (no_new_owner H0 H) as I. rewrite E in I.
  destruct (owners t) as [|x xs]; [reflexivity|exfalso; apply (I x); now left].
Qed.

Definition off (_ : unit) := false.
Definition on (_ : unit) := true.

Theorem stale_reservation :
  let sampled := membership blank true in
  let gone := membership sampled false in
  let reserved := change gone 9 in
  route false (live (entry sampled)) on = Reserve /\
  reachable reserved /\ removal (registered gone) (entry gone) = Release /\
  start false on = true /\ start false (fun _ => registered reserved) = false /\
  (forall t, ~step Boot reserved t).
Proof.
  intros sampled gone reserved. split; [reflexivity|]. split.
  - eapply Next with (s:=gone).
    + eapply Next with (s:=sampled); [eapply Next; [apply Init|apply Register]|apply Register].
    + eapply Claim with (observed:=None) (first:=on); reflexivity.
  - repeat split. intros t H. inversion H; subst. discriminate.
Qed.

Theorem ensure_two_steps (a b : nat) :
  a <> b ->
  let seen := @None (nat * phase) in
  let busy := State true false (Some (a,Launched)) [a] in
  route false (live seen) on = Reserve /\
  route false (live (entry busy)) on = Use a /\
  entry busy <> seen /\
  owners (change busy b) <> holds (entry (change busy b)) /\
  (forall t, ~step Install busy t).
Proof.
  intros N seen busy. repeat split; try discriminate.
  intros t H. pose proof (valid_install H). cbn in *. intuition discriminate.
Qed.

Theorem ensure_any :
  route false (@None nat) off = Unavailable /\
  route false (@None nat) on = Reserve /\
  removal true (@None nat) = Protected /\
  removal false (@None nat) = Release.
Proof. repeat split. Qed.

Theorem fresh_writer_survives id successor :
  id <> successor -> detach Nat.eqb id (Some successor) = false.
Proof. intro H. cbn. apply Nat.eqb_neq. congruence. Qed.
(** Membership can change during a lookup. Detecting the absence
    before consulting the table is safe under the removal fence.
    A stale empty table sampled first would miss this intervening boot. *)
Theorem removal_race :
  let sampled := membership blank true in
  let reserved := change sampled 7 in
  let launched := replace reserved (Some (7,Launched)) [7] in
  let gone := membership launched false in
  reachable gone /\
  removal (registered gone) (entry sampled) = Release /\
  owners gone <> [] /\ removal (registered gone) (entry gone) = Wait (7,Launched).
Proof.
  intros sampled reserved launched gone. split; [|cbn; intuition congruence].
  eapply Next with (s:=launched); [|apply Register].
  eapply Next with (s:=reserved); [|apply Launch; reflexivity].
  eapply Next with (s:=sampled); [|eapply Claim with (observed:=None) (first:=on); reflexivity].
  eapply Next; [apply Init|apply Register].
Qed.

Theorem recheck_after_absence s t u :
  registered s = false -> absent_steps s t -> registered t = false ->
  reachable t -> removal (registered s) (entry t) = Release ->
  absent_steps t u -> owners t = [] /\ owners u = [].
Proof.
  intros A _ B H R G. rewrite A,<- B in R.
  split; [apply (proj2 (release_safe H R))|eapply no_reopening_after_release; eauto].
Qed.

(** Re-registration can occur during asynchronous cancellation. Until
    the old switch releases the lock, a queued write still sees the
    original owner. Once the lock is released it can retry. *)
Theorem register_during_retirement id :
  let active := State false false (Some (id,Launched)) [id] in
  let closing := replace active (Some (id,Retiring)) [id] in
  let back := membership closing true in
  let done := replace back (Some (id,Retired)) [] in
  step Decide active closing /\ step Registry closing back /\
  route false (live (entry back)) on = Use id /\
  (forall t, ~step Install back t) /\
  removal (registered back) (entry back) = Protected /\
  step Ended back done /\ route false (live (entry done)) on = Reserve.
Proof.
  intros a b c d. split; [apply Decide_retire; auto|]. split; [apply Register|].
  split; [reflexivity|]. split.
  - intros t H. pose proof (valid_install H). cbn in *. intuition discriminate.
  - split; [reflexivity|]. split; [|reflexivity].
    pose proof (@Release_after_lock c id eq_refl) as R. cbn in R.
    destruct (Nat.eq_dec id id); [exact R|congruence].
Qed.
End Table.

(** The writer answers before declaring the switch gone. Even if
    Fiber.first chose the end signal, the first answer still wins.
    [None] is the only permission to resend to another writer. *)
Definition first_answer {A} (won : option A) (peek : unit -> option A) :=
  match won with
  | Some a => Some a
  | None => peek tt
  end.

Theorem reply_wins {A} won peek (x : A) :
  peek tt = Some x -> (won = None \/ won = Some x) ->
  first_answer won peek = Some x.
Proof. intros H [->| ->]; exact H || reflexivity. Qed.

Theorem retry_only_without_reply {A} (won : option A) peek :
  first_answer won peek = None <-> won = None /\ peek tt = None.
Proof. destruct won; cbn; intuition congruence. Qed.

Module Mailbox.
(** Project the FIFO onto one caller. An ordinary predecessor may
    itself be a Write. Boot precedes the whole queue. Events added
    later cannot enter this prefix. A stopped writer stays available
    to refuse a request or perform a Resume. *)
Inductive predecessor := Ordinary | Retire.
Inductive mode := Booting | Running | Stopped.
Inductive result := Refused | Unchanged | Committed | Journaled | Unknown.
Inductive phase :=
| Looking
| Waiting (m : mode) (ahead : list predecessor)
| Taken (m : mode)
| Changed
| Answer (r : result)
| Done (r : result).

Definition receipt (s : phase) :=
  match s with
  | Answer r | Done r => Some r
  | _ => None
  end.

Inductive departure := Retirement | Cancelled | Unstarted.
Inductive event :=
| Send | Unregistered | Shutdown | Boot | Handle | Take | Write | Respond
| Interrupt | Depart (why : departure) | Collect | Other.

Inductive step (registered : bool) : event -> phase -> phase -> Prop :=
| Queue m ahead : step registered Send Looking (Waiting m ahead)
| Missing : registered = false -> step registered Unregistered Looking (Done Refused)
| Closed : step registered Shutdown Looking (Done Refused)
| Open ahead m : m <> Booting -> step registered Boot (Waiting Booting ahead) (Waiting m ahead)
| Earlier m m' ahead :
    m <> Booting -> m' <> Booting ->
    step registered Handle (Waiting m (Ordinary :: ahead)) (Waiting m' ahead)
| Protected m ahead :
    m <> Booting -> registered = true ->
    step registered Handle (Waiting m (Retire :: ahead)) (Waiting m ahead)
| Lookup_failed m ahead :
    m <> Booting ->
    step registered Handle (Waiting m (Retire :: ahead)) (Waiting Stopped ahead)
| Gone m ahead :
    m <> Booting -> registered = false ->
    step registered (Depart Retirement) (Waiting m (Retire :: ahead)) Looking
| Aborted ahead :
    step registered (Depart Unstarted) (Waiting Booting ahead) Looking
| Terminated m ahead :
    step registered (Depart Cancelled) (Waiting m ahead) Looking
| Receive m : m <> Booting -> step registered Take (Waiting m []) (Taken m)
| Append : step registered Write (Taken Running) Changed
| Refuse m : step registered Respond (Taken m) (Answer Refused)
| Same : step registered Respond (Taken Running) (Answer Unchanged)
| Acknowledge : step registered Respond Changed (Answer Committed)
| Snapshot_failure : step registered Respond Changed (Answer Journaled)
| Fail m : step registered Interrupt (Taken m) (Answer Unknown)
| After_line : step registered Interrupt Changed (Answer Unknown)
| Observe r won :
    (won = None \/ won = Some r) ->
    first_answer won (fun _ => receipt (Answer r)) = Some r ->
    step registered Collect (Answer r) (Done r)
| Delay s : step registered Other s s.

 (** Count actual [Take] and [Write] events independently of the
    answer the caller sees, including on interrupted writes. *)
Inductive trace : phase -> nat -> nat -> Prop :=
| Begin : trace Looking 0 0
| Later s n k b a t :
    trace s n k -> step b a s t ->
    trace t (match a with Take => S n | _ => n end)
            (match a with Write => S k | _ => k end).

Definition counts s n k :=
  match s with
  | Looking | Waiting _ _ => n = 0 /\ k = 0
  | Taken m => m <> Booting /\ n = 1 /\ k = 0
  | Changed | Answer Committed | Done Committed | Answer Journaled | Done Journaled =>
    n = 1 /\ k = 1
  | Done Refused => n <= 1 /\ k = 0
  | Answer Refused | Answer Unchanged | Done Unchanged => n = 1 /\ k = 0
  | Answer Unknown | Done Unknown => n = 1 /\ k <= 1
  end.

Theorem exact_effect s n k : trace s n k -> counts s n k.
Proof.
  induction 1 as [|s n k b a t R IH T]; [now cbn|].
  destruct T; try destruct r; cbn in *; intuition (lia || congruence).
Qed.

Theorem at_most_once s n k : trace s n k -> k <= n /\ n <= 1.
Proof.
  intros R. apply exact_effect in R.
  destruct s; try destruct r; cbn in *; lia.
Qed.

Theorem no_resend_after_take s n k :
  trace s n k -> 0 < n ->
  forall b a t why, step b a s t -> a <> Depart why /\ a <> Send /\ a <> Take.
Proof.
  intros R N b a t why T. apply exact_effect in R.
  destruct T; cbn in *; intuition (discriminate || lia).
Qed.

Theorem interrupted_after_commit :
  trace (Done Unknown) 1 1 /\ trace (Done Unknown) 1 0 /\
  first_answer None (fun _ => receipt Changed) = None.
Proof.
  assert (T : trace (Taken Running) 1 0).
  { exact (Later (Later Begin (Queue true Running [])) (Receive true (m:=Running) ltac:(discriminate))). }
  assert (E : step true Collect (Answer Unknown) (Done Unknown)).
  { apply Observe with (won:=None); auto. }
  split; [exact (Later (Later (Later T (Append true)) (After_line true)) E)|].
  split; [exact (Later (Later T (Fail true Running)) E)|reflexivity].
Qed.


(** The end of a pending boot releases work. A Retire already
    in the prefix samples membership at service, after boot. *)
Theorem retire_waits m ahead b a t :
  step b a (Waiting m (Retire :: ahead)) t ->
  a = Handle \/ a = Other \/ a = Boot \/ exists why, a = Depart why.
Proof. inversion 1; eauto 7. Qed.

Theorem boot_blocks_service b ahead a t :
  step b a (Waiting Booting ahead) t ->
  a = Other \/ a = Boot \/ a = Depart Cancelled \/ a = Depart Unstarted.
Proof. inversion 1; subst; intuition. Qed.

Theorem registered_rejects_retire m ahead t :
  step true Handle (Waiting m (Retire :: ahead)) t ->
  t = Waiting m ahead \/ t = Waiting Stopped ahead.
Proof. inversion 1; auto. Qed.

Theorem retirement_at_head b m ahead t :
  step b (Depart Retirement) (Waiting m ahead) t ->
  m <> Booting /\ b = false /\ t = Looking /\
  exists rest, ahead = Retire :: rest.
Proof. inversion 1; subst; eauto 7. Qed.

Theorem retry_never_observes_an_answer b s t why :
  step b (Depart why) s t ->
  first_answer None (fun _ => receipt s) = None /\ t = Looking.
Proof. inversion 1; auto. Qed.

Theorem ended_during_boot :
  trace (Done Refused) 0 0 /\
  step true (Depart Unstarted) (Waiting Booting []) Looking /\
  step true Shutdown Looking (Done Refused).
Proof.
  split; [|split; constructor].
  exact (Later (Later (Later Begin (Queue true Booting [])) (Aborted true []))
    (Closed true)).
Qed.

Theorem stable_member s t :
  step true Unregistered s t -> False.
Proof. inversion 1; discriminate. Qed.

Theorem end_is_final r b a t :
  step b a (Done r) t -> t = Done r.
Proof. inversion 1; auto. Qed.

Definition left s :=
  match s with
  | Looking => 0
  | Waiting m ahead =>
    (match m with Booting => 6 | _ => 5 end) + length ahead
  | Taken _ => 4
  | Changed => 3
  | Answer _ => 2
  | Done _ => 0
  end.

Lemma decreases s t a b :
  step b a s t -> (forall why, a <> Depart why) -> a <> Other -> s <> Looking ->
  t <> Looking /\ left t < left s.
Proof.
  intros T H D P. destruct T; try congruence; try (exfalso; eapply H; reflexivity);
  try destruct m; try destruct m'; cbn in *; intuition (discriminate || lia).
Qed.

Section Fair.
Variable run : nat -> phase.
Variable action : nat -> event.
Variable member : nat -> bool.
Hypothesis legal : forall i, step (member i) (action i) (run i) (run (S i)).

(** Scheduling and I/O termination, including the waiter itself.
    If this projection stays pending, eventually its next operation
    executes. Other keepers, later arrivals and spurious wakeups
    can take arbitrarily many intervening steps. *)
Hypothesis fair : forall i,
  (forall r, run i <> Done r) ->
  exists j, i <= j /\ action j <> Other.

Lemma next_work i :
  (forall r, run i <> Done r) ->
  exists j, i <= j /\ run j = run i /\ action j <> Other.
Proof.
  intros P. destruct (@fair i P) as [j [L W]].
  assert (G : forall n, i <= n ->
    run n = run i \/ exists j, i <= j /\ run j = run i /\ action j <> Other).
  { intros n N. induction N as [|n N IH]; [now left|].
    destruct IH as [E|]; [|auto].
    pose proof (legal n) as D.
    destruct (action n) eqn:A; try (right; exists n; intuition congruence).
    inversion D; subst. left. congruence. }
  destruct (G j L) as [E|]; [exists j; auto|auto].
Qed.

Variable stable : nat.
Hypothesis finite_disruptions : forall i, stable <= i -> forall why, action i <> Depart why.

Lemma queue_after_send i : stable <= i -> run i <> Looking ->
  exists j r, i <= j /\ run j = Done r.
Proof.
  remember (left (run i)) as n eqn:E.
  revert i E. induction n using (well_founded_induction lt_wf).
  intros i E N A.
  destruct (run i) eqn:S0; try solve [exists i,r; auto]; try contradiction.
  all: assert (P : forall r, run i <> Done r) by (rewrite S0; discriminate).
  all: destruct (@next_work i P) as [j [L [R D]]].
  all: pose proof (decreases (legal j) (@finite_disruptions j ltac:(lia)) D
          ltac:(rewrite R,S0; discriminate)) as [B C].
  all: rewrite R,S0 in C.
  all: destruct (H (left (run (S j))) ltac:(rewrite E; exact C) (S j) eq_refl ltac:(lia) B)
         as [k [r' [I F]]]; exists k,r'; split; [lia|exact F].
Qed.

Theorem queued_write_ends prefix :
  exists j r, prefix <= j /\ run j = Done r.
Proof.
  set (i := stable + prefix).
  assert (G : forall n, i <= n -> run n <> Looking ->
    exists j r, prefix <= j /\ run j = Done r).
  { intros n L H. destruct (@queue_after_send n ltac:(unfold i in *; lia) H)
      as [j [r [J F]]]. exists j,r; unfold i in *; split; [lia|auto]. }
  destruct (run i) eqn:H; try (apply (G i); [lia|congruence]).
  destruct (@next_work i ltac:(rewrite H; discriminate)) as [j [L [R D]]].
  apply (G (S j)); [lia|].
  pose proof (legal j) as T. rewrite R,H in T. inversion T; subst; congruence.
Qed.
End Fair.

(** Writes queued at boot can commit or be refused. The last
    example also services a Retire that found the Keeper back. *)
Theorem boot_witnesses :
  let queued := Waiting Booting [Retire] in
  trace queued 0 0 /\
  trace (Done Committed) 1 1 /\ trace (Done Refused) 1 0.
Proof.
  intros q.
  assert (Q : trace q 0 0) by exact (Later Begin (Queue true Booting [Retire])).
  assert (S : forall m, m <> Booting -> trace (Taken m) 1 0).
  { intros m H. exact (Later (Later (Later Q (Open true [Retire] H))
         (Protected [] H eq_refl)) (Receive true H)). }
  assert (C : forall r, step true Collect (Answer r) (Done r)).
  { intros r. apply Observe with (won:=None); auto. }
  split; [exact Q|]. split.
  - exact (Later (Later (Later (S Running ltac:(discriminate)) (Append true))
      (Acknowledge true)) (C Committed)).
  - exact (Later (Later (S Stopped ltac:(discriminate)) (Refuse true Stopped))
      (C Refused)).
Qed.

Theorem refused_retired_only_after_unregister
    (b : nat -> bool) (s : nat -> phase) (a : nat -> event)
    (legal : forall i, step (b i) (a i) (s i) (s (S i))) i j :
  i <= j -> (forall n, i <= n <= j -> b n = true) -> a j <> Unregistered.
Proof.
  intros L H U. pose proof (legal j) as T. rewrite (H j ltac:(lia)),U in T.
  exact (stable_member T).
Qed.
End Mailbox.

Module Pulse.
Import Table.
Definition needs_writer s :=
  registered s = true /\ live (entry s) = None.
Definition served s :=
  registered s = false \/ exists id, live (entry s) = Some id.

(** One registered Keeper in an open registry. A pulse covering it
    eventually gets a turn at the reservation CAS while needed, or
    membership / competing callers have already removed the need. *)
Theorem registered_has_writer (s : nat -> state) (a : nat -> action)
    (legal : forall i, step (a i) (s i) (s (S i)))
    (pulse : forall i, needs_writer (s i) ->
      exists j, i <= j /\ (~ needs_writer (s j) \/ a j = Install)) i :
  needs_writer (s i) -> exists j, i <= j /\ served (s j).
Proof.
  intros H. destruct (pulse i H) as [j [L [P|P]]].
  - exists j. split; auto.
    unfold served,needs_writer in *. destruct (registered (s j)), (live (entry (s j))); eauto.
    exfalso; auto.
  - exists (S j). split; [lia|]. pose proof (legal j) as T.
    rewrite P in T. inversion T; subst. right. eexists. reflexivity.
Qed.
End Pulse.

(** "The store stopped" describes the next request's precondition.
    The request that caused the stop also needs evidence about its
    own append, to decide whether the caller can retry. *)
Inductive recovery (Stop Line : Type) :=
| Append_unconfirmed (reason : Stop)
| Snapshot_pending (durable : Line).
Arguments Append_unconfirmed {Stop Line} _.
Arguments Snapshot_pending {Stop Line} _.

Definition recovery_stop {S L} (unwritable : S) (r : recovery S L) :=
  match r with
  | Append_unconfirmed reason => reason
  | Snapshot_pending _ => unwritable
  end.

Definition recovered_line {S L} (r : recovery S L) :=
  match r with
  | Append_unconfirmed _ => None
  | Snapshot_pending line => Some line
  end.

Theorem exact_journal_receipt {S L} (r : recovery S L) line :
  recovered_line r = Some line <-> r = Snapshot_pending line.
Proof. destruct r; cbn; intuition congruence. Qed.

Theorem recovery_retains_reason {S L} (r : recovery S L) failure :
  recovered_line r = None ->
  r = Append_unconfirmed (recovery_stop failure r).
Proof. destruct r; cbn; intuition congruence. Qed.

Definition result_of {S L} (r : recovery S L) :=
  match recovered_line r with
  | None => Mailbox.Unknown
  | Some _ => Mailbox.Journaled
  end.

Theorem journaled_is_post_effect {S L} (r : recovery S L) n k line :
  Mailbox.trace (Mailbox.Done (result_of r)) n k ->
  recovered_line r = Some line -> k = 1 /\ n = 1.
Proof.
  unfold result_of. intros T E. rewrite E in T. apply Mailbox.exact_effect in T.
  cbn in T. tauto.
Qed.

Theorem unconfirmed_is_ambiguous {S L} (r : recovery S L) :
  recovered_line r = None ->
  Mailbox.trace (Mailbox.Done (result_of r)) 1 0 /\
  Mailbox.trace (Mailbox.Done (result_of r)) 1 1.
Proof.
  unfold result_of. intros E. rewrite E.
  pose proof Mailbox.interrupted_after_commit as H. tauto.
Qed.

(** Maintenance pulses can originate on any domain. Only the consumer
    of this queue may start a fiber on the registry switch. A cancelled
    command discharges its own reservation, never a different one. *)
Module Owner.

Inductive work (key writer : Type) :=
| Start (w : writer)
| Retire (k : key) (w : writer).
Arguments Start {key writer} _.
Arguments Retire {key writer} _ _.

Inductive action (key writer : Type) :=
| Run (w : writer)
| Wait (k : key) (w : writer)
| Abort (w : writer)
| Release (k : key).
Arguments Run {key writer} _.
Arguments Wait {key writer} _ _.
Arguments Abort {key writer} _.
Arguments Release {key writer} _.

Definition route {K W} (closed : bool) (job : work K W) : action K W :=
  match job with
  | Start w => if closed then Abort w else Run w
  | Retire k w => if closed then Release k else Wait k w
  end.

Definition eligible (closed claimed : bool) (registered : unit -> bool) :=
  negb closed && negb claimed && negb (registered tt).

Theorem eligibility closed claimed registered :
  eligible closed claimed registered = true <->
  closed = false /\ claimed = false /\ registered tt = false.
Proof.
  unfold eligible. rewrite !andb_true_iff, !negb_true_iff. tauto.
Qed.

Theorem shutdown_pair {K W} (k : K) (w : W) :
  route true (Start w) = @Abort K W w /\
  route true (Retire k w) = Release k /\
  route false (Start w) = @Run K W w /\
  route false (Retire k w) = Wait k w.
Proof. repeat split; reflexivity. Qed.

(** Project all unstarted work onto the obligations that must be released.
    On shutdown every job is either still queued or was removed by the
    consumer. A failed fork must release the removed item as well. *)
Definition cleanup {K W} (job : work K W) : K + W :=
  match job with Start w => inr w | Retire k _ => inl k end.

Definition released {K W} (a : action K W) : option (K + W) :=
  match a with Abort w => Some (inr w) | Release k => Some (inl k) | _ => None end.

Theorem owner_or_cleanup {K W} closed (job : work K W) :
  released (route closed job) = if closed then Some (cleanup job) else None.
Proof. destruct job, closed; reflexivity. Qed.

Theorem shutdown_partition {K W} (taken queued : list (work K W)) :
  map (fun job => released (route true job)) taken ++
  map (fun job => released (route true job)) queued =
  map (fun job => Some (cleanup job)) (taken ++ queued).
Proof.
  rewrite <- map_app. apply map_ext. intro a. exact (owner_or_cleanup true a).
Qed.

Inductive phase := Free | Queued | Running.
Inductive event := Pulse (closed registered : bool) | Fork | Cancel | Finish.
Definition claimed p := match p with Free => false | _ => true end.
Definition step p e :=
  match e with
  | Pulse c r =>
      if eligible c (claimed p) (fun _ => r) then (Queued,true) else (p,false)
  | Fork => match p with Queued => (Running,false) | _ => (p,false) end
  | Cancel => match p with Queued => (Free,false) | _ => (p,false) end
  | Finish => match p with Running => (Free,false) | _ => (p,false) end
  end.

Theorem enqueue_exact p e :
  snd (step p e) = true <-> p = Free /\ e = Pulse false false.
Proof.
  destruct p, e as [c r| | |]; try destruct c, r; cbn; intuition discriminate.
Qed.

Theorem dedup_until_release p (pulses : list (bool * bool)) :
  claimed p = true ->
  fold_left (fun state sample => fst (step state (Pulse (fst sample) (snd sample))))
            pulses p = p.
Proof.
  intro C. induction pulses as [|[c r] rest IH]; [reflexivity|].
  assert (stable : fst (step p (Pulse c r)) = p).
  { destruct p, c, r; cbn in *; congruence. }
  change (fold_left (fun state sample => fst (step state (Pulse (fst sample) (snd sample))))
                    rest (fst (step p (Pulse c r))) = p).
  now rewrite stable.
Qed.

Theorem reusable_after_drop_or_finish :
  step Free (Pulse false false) = (Queued,true) /\
  fst (step Queued Cancel) = Free /\
  fst (step Queued Fork) = Running /\
  fst (step Running Finish) = Free.
Proof. repeat split; reflexivity. Qed.
End Owner.
