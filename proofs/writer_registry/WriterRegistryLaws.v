(** One Keeper in the process writer registry. Membership is sampled
    independently of the table. A candidate does not own files until
    its reservation is visible AND a subsequent sample succeeds. *)
From Coq Require Import List Bool Arith Lia.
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
