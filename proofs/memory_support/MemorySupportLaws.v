(** Check the order in which the ordinary facts of an earlier
    inventory became derivable. In particular a set of claims which
    support each other cannot be used as the initial observations. *)
From Stdlib Require Import List Bool Arith.
Import ListNotations.

Section Grounding.
Context {K S : Type}.
Variable member : K -> S -> bool.
Variable insert : K -> S -> S.
Variable rules : K -> list (list K).

Definition enabled known key :=
  existsb (forallb (fun k => member k known)) (rules key).

(** The producer offers each key when some rule becomes ready.
    The checker reads the alternatives from the original facts.
    An untrusted order cannot introduce new rules or new roots. *)
Fixpoint replay known order :=
  match order with
  | [] => Some known
  | key :: rest =>
    if member key known then replay known rest
    else if enabled known key then replay (insert key known) rest
    else None
  end.

Definition certify seeds targets order :=
  match replay seeds order with
  | None => false
  | Some known => forallb (fun k => member k known) targets
  end.

Definition extends s t := forall k, member k s = true -> member k t = true.

Inductive grounded (seeds : S) : K -> Prop :=
| Root : forall k, member k seeds = true -> grounded seeds k
| Step : forall k ps, In ps (rules k) ->
    (forall p, In p ps -> grounded seeds p) -> grounded seeds k.

Theorem least seeds (P : K -> Prop) :
  (forall k, member k seeds = true -> P k) ->
  (forall k ps, In ps (rules k) -> (forall p, In p ps -> P p) -> P k) ->
  forall k, grounded seeds k -> P k.
Proof. intros roots derive k H. induction H; eauto. Qed.

Theorem enabled_iff known k :
  enabled known k = true <->
  exists ps, In ps (rules k) /\ forall p, In p ps -> member p known = true.
Proof. unfold enabled. rewrite existsb_exists. now setoid_rewrite forallb_forall. Qed.

Theorem accepts seeds targets order :
  certify seeds targets order = true <->
  exists final, replay seeds order = Some final /\
    (forall k, In k targets -> member k final = true).
Proof.
  unfold certify. destruct (replay seeds order) as [known|].
  - rewrite forallb_forall. split; [intro H; eauto|].
    intros [final [E H]]. inversion E; subst; auto.
  - split; [discriminate|intros [? [E _]]; discriminate].
Qed.

Theorem concatenate s left mid right final :
  replay s left = Some mid -> replay mid right = Some final ->
  replay s (left ++ right) = Some final.
Proof.
  revert s. induction left as [|k ks IH]; intros s L R; cbn in *.
  - now inversion L.
  - destruct (member k s); [eauto|].
    destruct (enabled s k); [eauto|discriminate].
Qed.

Hypothesis set_law : forall k x s,
  member k (insert x s) = true <-> k = x \/ member k s = true.

Theorem monotone s order final : replay s order = Some final -> extends s final.
Proof.
  revert s. induction order as [|x xs IH]; intros s run; cbn in run.
  - inversion run; subst. unfold extends. auto.
  - destruct (member x s); [auto|].
    destruct (enabled s x); [|discriminate].
    intros k K0. apply (IH _ run). apply set_law. auto.
Qed.

Theorem replay_sound seeds s order final :
  (forall k, member k s = true -> grounded seeds k) ->
  replay s order = Some final ->
  forall k, member k final = true -> grounded seeds k.
Proof.
  revert s. induction order as [|x xs IH]; intros s prior E; cbn in E.
  - now inversion E; subst.
  - destruct (member x s); [eauto|].
    destruct (enabled s x) eqn:X; [|discriminate].
    eapply IH; [|exact E]. intros k K0. apply set_law in K0 as [->|H]; [|auto].
    apply enabled_iff in X as [ps [R A]]. eapply Step; eauto.
Qed.

Theorem sound seeds targets order :
  certify seeds targets order = true -> forall k, In k targets -> grounded seeds k.
Proof.
  rewrite accepts. intros [final [E H]] k I.
  eapply replay_sound; [apply Root|exact E|auto].
Qed.

(** Reachability does not impose a particular queue order. *)
Definition attainable seeds k :=
  forall s, extends seeds s ->
    exists order final, replay s order = Some final /\ member k final = true.

Theorem realize seeds keys :
  (forall k, In k keys -> attainable seeds k) ->
  forall s, extends seeds s ->
  exists order final, replay s order = Some final /\
    (forall k, In k keys -> member k final = true).
Proof.
  induction keys as [|x xs IH]; intros A s E.
  - exists [],s. cbn. tauto.
  - destruct (A x (or_introl eq_refl) s E) as [first [mid [L K0]]].
    assert (U : extends seeds mid) by
      (intros k I; eapply monotone; [eassumption|apply E; exact I]).
    destruct (IH (fun k i => A k (or_intror i)) mid U) as [later [final [R H]]].
    exists (first ++ later), final. split; [eapply concatenate; eauto|].
    intros k [<-|I]; [eapply monotone; eauto|auto].
Qed.

Theorem attainable_iff seeds k : attainable seeds k <-> grounded seeds k.
Proof.
  split.
  - intro A. destruct (A seeds (fun _ p => p)) as [order [final [E H]]].
    eapply replay_sound; [apply Root|eassumption|eassumption].
  - intro G. induction G as [x M|x ps R _ IH]; intros s E.
    + exists [],s. split; [reflexivity|auto].
    + destruct (realize seeds ps IH s E) as [order [mid [L H]]].
      destruct (member x mid) eqn:M.
      * exists order,mid. auto.
      * exists (order ++ [x]), (insert x mid). split; [|apply set_law; auto].
        eapply concatenate; [exact L|].
        assert (B : enabled mid x = true) by (apply enabled_iff; eauto).
        cbn. now rewrite M, B.
Qed.

Theorem certificate_iff seeds targets :
  (exists order, certify seeds targets order = true) <->
  forall k, In k targets -> grounded seeds k.
Proof.
  split; [intros [order E]; now apply (sound _ _ order)|].
  intro H. assert (A : forall k, In k targets -> attainable seeds k)
    by (intros k I; apply attainable_iff; auto).
  destruct (realize seeds targets A seeds (fun _ p => p)) as [order [final [E K0]]].
  exists order. apply accepts. eauto.
Qed.

Theorem unsupported_cycle seeds (blocked : K -> Prop) :
  (forall k, blocked k -> member k seeds = false) ->
  (forall k ps, blocked k -> In ps (rules k) -> exists x, In x ps /\ blocked x) ->
  forall targets order k, In k targets -> blocked k -> certify seeds targets order = false.
Proof.
  intros absent circular targets order k I B.
  assert (outside : forall x, grounded seeds x -> ~ blocked x).
  { apply least.
    - intros x R H. rewrite (absent _ H) in R. discriminate.
    - intros x ps R A H. destruct (circular x ps H R) as [p [P D]]. now apply (A p P). }
  destruct (certify _ _ _) eqn:C; [|reflexivity].
  exact (False_rect _ (outside k (sound _ _ _ C _ I) B)).
Qed.
End Grounding.

(** One external alternative suffices, while simply returning all
    nominal keys would also accept a mutually recursive pair. *)
Definition add_bool (x : bool) (s : bool -> bool) :=
  fun y => Bool.eqb y x || s y.
Definition mem_bool (x : bool) (s : bool -> bool) := s x.

Theorem self_support_mutant :
  certify mem_bool add_bool (fun k => [[k]]) (fun _ => false) [true] [true] = false /\
  certify mem_bool add_bool (fun k => [[negb k]]) (fun _ => false)
    [true;false] [true;false] = false.
Proof. split; reflexivity. Qed.

Theorem independent_alternative :
  certify mem_bool add_bool (fun k => [[k];[false]]) negb [true] [true] = true.
Proof. reflexivity. Qed.

Module Notification.
Inductive update := Spent | Wait (remaining : nat) | Fire.

(** One notification per newly activated premise of one rule.
    Reaching zero forwards the rule's conclusion exactly once. *)
Definition receive n :=
  match n with
  | 0 => Spent
  | 1 => Fire
  | S rest => Wait rest
  end.

Definition remaining u :=
  match u with Spent | Fire => 0 | Wait n => n end.

Definition fires u :=
  match u with Fire => 1 | Spent | Wait _ => 0 end.

Fixpoint tally n delivered :=
  match delivered with
  | 0 => 0
  | S k => fires (receive n) + tally (remaining (receive n)) k
  end.

Theorem fire_iff n : receive n = Fire <-> n = 1.
Proof. destruct n as [|[|n]]; cbn; intuition discriminate. Qed.

Theorem unspent n left : receive n = Wait left -> left <> 0 /\ n = S left.
Proof. destruct n as [|[|n]]; cbn; intuition congruence. Qed.

Theorem counts_down n : remaining (receive n) = Nat.pred n.
Proof. now destruct n as [|[|n]]. Qed.

Theorem no_repeat k : tally 0 k = 0.
Proof. induction k; cbn; auto. Qed.

Theorem delivered_once n k :
  tally (S n) k = if n <? k then 1 else 0.
Proof.
  revert n. induction k as [|k IH]; intros n; [reflexivity|].
  destruct n as [|n].
  - cbn. now rewrite no_repeat.
  - cbn [tally receive fires remaining Nat.add]. rewrite IH. reflexivity.
Qed.

Theorem at_most_once n k : tally n k <= 1.
Proof.
  destruct n; [rewrite no_repeat; auto|].
  rewrite delivered_once. destruct (n <? k); auto.
Qed.
End Notification.

Module Opening.
(** An adoption cuts the link to the current snapshot. Recover one
    candidate starting stock for the older segment, solely to check
    feasibility by replay. Rows are supplied newest first. *)
Section Model.
Context {K S : Type}.

Record evidence := Evidence {
  withdrawn : list K;
  touched : list K;
  gained : list K;
  reported_premises : list K;
  missing : list K
}.

Variable add erase : K -> S -> S.
Definition mark (op : K -> S -> S) stock keys := fold_left (fun s k => op k s) keys stock.
Definition undo s row :=
  let post := mark erase (mark add s (reported_premises row)) (missing row) in
  let kept := mark erase post (gained row) in
  mark add (mark add kept (touched row)) (withdrawn row).
Definition candidate fallback rows := fold_left undo rows fallback.

Variable eqb : K -> K -> bool.
Variable has : K -> S -> bool.
Hypothesis add_spec : forall k x s,
  has k (add x s) = if eqb k x then true else has k s.
Hypothesis erase_spec : forall k x s,
  has k (erase x s) = if eqb k x then false else has k s.

Theorem mark_spec op v :
  (forall k x s, has k (op x s) = if eqb k x then v else has k s) ->
  forall k keys s, has k (mark op s keys) =
    if existsb (eqb k) keys then v else has k s.
Proof.
  intros law k keys. induction keys as [|x xs IH]; intro s; [reflexivity|].
  change (has k (mark op (op x s) xs) = if existsb (eqb k) (x :: xs) then v else has k s).
  rewrite IH, law. cbn. now destruct (eqb k x), (existsb (eqb k) xs).
Qed.

(** Before the edit, a withdrawal or a touch requires presence.
    Only a gain with no withdrawal requires absence. Unedited IDs
    mentioned by a support report keep their post-edit membership. *)
Definition demands k row :=
  if existsb (eqb k) (withdrawn row) then Some true else
  if existsb (eqb k) (touched row) then Some true else
  if existsb (eqb k) (gained row) then Some false else
  if existsb (eqb k) (missing row) then Some false else
  if existsb (eqb k) (reported_premises row) then Some true else None.

Theorem undo_spec k s row :
  has k (undo s row) =
  match demands k row with Some v => v | None => has k s end.
Proof.
  unfold undo, demands.
  rewrite (mark_spec add true add_spec), (mark_spec add true add_spec),
          (mark_spec erase false erase_spec), (mark_spec erase false erase_spec),
          (mark_spec add true add_spec).
  now repeat match goal with |- context [if ?b then _ else _] => destruct b end.
Qed.

Fixpoint earliest k rows :=
  match rows with
  | [] => None
  | r :: older =>
    match earliest k older with Some v => Some v | None => demands k r end
  end.

Theorem candidate_spec k rows s :
  has k (candidate s rows) =
  match earliest k rows with Some v => v | None => has k s end.
Proof.
  revert s. induction rows as [|r rs IH]; intro s; [reflexivity|].
  change (has k (candidate (undo s r) rs) =
    match earliest k (r :: rs) with Some v => v | None => has k s end).
  rewrite IH. cbn [earliest]. destruct (earliest k rs); [reflexivity|].
  apply undo_spec.
Qed.

Theorem determined k rows v : earliest k rows = Some v ->
  forall s, has k (candidate s rows) = v.
Proof. intros E s. now rewrite candidate_spec, E. Qed.

Theorem unrestricted k rows : earliest k rows = None ->
  forall s, has k (candidate s rows) = has k s.
Proof. intros E s. now rewrite candidate_spec, E. Qed.

Theorem greatest rows optional actual :
  (forall k v, earliest k rows = Some v -> has k actual = v) ->
  forall k, has k optional = true -> has k actual = true ->
            has k (candidate optional rows) = true.
Proof.
  intros H k O A. rewrite candidate_spec.
  destruct (earliest k rows) as [v|] eqn:E; [|assumption].
  now rewrite <- (H k v E).
Qed.

Theorem added_later k s r older :
  demands k r = Some false -> earliest k older = None ->
  has k (candidate s (r :: older)) = false.
Proof. intros D E. rewrite candidate_spec. cbn. now rewrite E, D. Qed.

End Model.
End Opening.

Module Frontier.
(** A local support check can reuse derivations outside the changed
    region. Edges point from premises to dependent conclusions. This
    works equally well for a forward edit and its reverse. *)
Definition external_root {K} (held recheck : K -> bool) key :=
  held key && negb (recheck key).

Section Region.
Context {K S : Type}.
Variable member : K -> S -> bool.
Variable insert : K -> S -> S.
Hypothesis set_law : forall k x s,
  member k (insert x s) = true <-> k = x \/ member k s = true.
Variable previous current local : K -> list (list K).
Variable earlier now seeds : S.
Variable affected : K -> Prop.

(** The adapter visits every dependent of each changed ID. A retained
    conclusion outside this region keeps its alternatives and no
    member of one of these alternatives can be in the region. *)
Hypothesis retained_root : forall x, ~affected x ->
  member x earlier = true -> member x now = true.
Hypothesis retained_rule : forall x ps, ~affected x -> In ps (previous x) ->
  In ps (current x) /\ forall p, In p ps -> ~affected p.

Theorem untouched k :
  grounded member previous earlier k -> ~affected k -> grounded member current now k.
Proof.
  intro G. induction G as [x M|x ps R D IH]; intro stable.
  - apply Root. auto.
  - destruct (retained_rule x ps stable R) as [H F].
    eapply Step; [exact H|]. intros p I. apply IH; auto.
Qed.

Theorem external_iff held check (k : K) :
  external_root held check k = true <-> held k = true /\ check k = false.
Proof. unfold external_root. rewrite andb_true_iff, negb_true_iff. reflexivity. Qed.

Hypothesis available : forall k, member k seeds = true ->
  member k now = true \/ (grounded member previous earlier k /\ ~affected k).
Hypothesis subset : forall k ps, In ps (local k) -> In ps (current k).

Theorem extend k : grounded member local seeds k -> grounded member current now k.
Proof.
  intro G. induction G as [x M|x ps R D IH].
  - destruct (available x M) as [O|[P U]]; [apply Root; exact O|].
    now apply untouched.
  - eapply Step; [apply subset; exact R|exact IH].
Qed.

Theorem rechecked targets order :
  certify member insert local seeds targets order = true ->
  forall k, In k targets -> grounded member current now k.
Proof.
  intros C k I. apply extend.
  eapply sound; [exact set_law|exact C|exact I].
Qed.

Theorem all_held targets order (held : K -> Prop) :
  certify member insert local seeds targets order = true ->
  (forall k, held k -> member k now = true \/ In k targets \/
       (grounded member previous earlier k /\ ~affected k)) ->
  forall k, held k -> grounded member current now k.
Proof.
  intros C H k P. destruct (H k P) as [O|[T|[G F]]].
  - apply Root. exact O.
  - eapply rechecked; eauto.
  - now apply untouched.
Qed.
End Region.
End Frontier.

Module Seen.
(** A reobservation retains all fields except last_seen and takes its
    maximum with the event time. Running this backwards may give only
    an upper bound on the preceding value. *)
Section Times.
Context {T : Type}.
Variable le : T -> T -> bool.

Inductive limit := Exact (value : T) | At_most (value : T).
Definition accepts bound value :=
  match bound with
  | None => false
  | Some (Exact k) => le value k && le k value
  | Some (At_most k) => le value k
  end.

Definition touch previous stamp := if le previous stamp then stamp else previous.

Definition rewind stamp bound :=
  match bound with
  | Exact last =>
    if le stamp last then Some (if le last stamp then At_most last else Exact last)
    else None
  | At_most last => if le stamp last then Some (At_most last) else None
  end.

Hypothesis total : forall a b, le a b = false -> le b a = true.
Hypothesis transitive : forall a b c, le a b = true -> le b c = true -> le a c = true.

Theorem rewind_exact stamp last value :
  accepts (rewind stamp (Exact last)) value =
  accepts (Some (Exact last)) (touch value stamp).
Proof.
  unfold rewind, touch. destruct (le value stamp) eqn:VA.
  - destruct (le stamp last) eqn:AL; cbn; rewrite AL; [|reflexivity].
    destruct (le last stamp) eqn:LA; cbn.
    + eauto.
    + destruct (le last value) eqn:LV; [|now rewrite andb_false_r].
      pose proof (transitive _ _ _ LV VA) as X. congruence.
  - assert (AV := total _ _ VA).
    destruct (le stamp last) eqn:AL.
    + destruct (le last stamp) eqn:LA; cbn; [|reflexivity].
      now rewrite (transitive _ _ _ LA AV), andb_true_r.
    + cbn. destruct (le value last) eqn:VL; [|reflexivity].
      pose proof (transitive _ _ _ AV VL) as X. congruence.
Qed.

Theorem rewind_bound stamp last value :
  accepts (rewind stamp (At_most last)) value =
  accepts (Some (At_most last)) (touch value stamp).
Proof.
  unfold rewind, touch. destruct (le value stamp) eqn:VA.
  - destruct (le stamp last) eqn:AL; cbn; rewrite AL; eauto.
  - destruct (le stamp last) eqn:AL; [reflexivity|].
    cbn. destruct (le value last) eqn:VL; [|reflexivity].
    pose proof (transitive _ _ _ (total _ _ VA) VL) as X. congruence.
Qed.

Theorem rewind_iff stamp bound value :
  accepts (rewind stamp bound) value = true <->
  accepts (Some bound) (touch value stamp) = true.
Proof. destruct bound; [now rewrite rewind_exact|now rewrite rewind_bound]. Qed.

Theorem earlier_than_touch stamp last :
  le stamp last = false -> rewind stamp (Exact last) = None /\ rewind stamp (At_most last) = None.
Proof. intro H. unfold rewind. now rewrite H. Qed.

End Times.
End Seen.

Module Witness.
Section Before.
Context {T : Type}.
Variables le same : T -> T -> bool.
Hypothesis reflected : forall x y, same x y = true <-> x = y.

(** On a matched image the old payload is available exactly when it
    changed. No delta for a touch means equality, even at a clock tie. *)
Definition prior (latest : T) (recorded : option T) :=
  match recorded with Some value => value | None => latest end.

Definition restore stamp latest recorded :=
  let earlier := prior latest recorded in
  if same (Seen.touch le earlier stamp) latest
  then Some (Seen.Exact earlier) else None.

Theorem exact_iff stamp latest recorded bound :
  restore stamp latest recorded = Some bound <->
  Seen.touch le (prior latest recorded) stamp = latest /\
  bound = Seen.Exact (prior latest recorded).
Proof.
  unfold restore. rewrite <- reflected.
  destruct (same _ _); intuition congruence.
Qed.

Theorem unchanged stamp latest bound :
  restore stamp latest None = Some bound -> bound = Seen.Exact latest.
Proof. rewrite exact_iff. now intros [_ H]. Qed.

Theorem retained_payload stamp latest recorded bound :
  restore stamp latest (Some recorded) = Some bound -> bound = Seen.Exact recorded.
Proof. rewrite exact_iff. now intros [_ H]. Qed.

Theorem consistent stamp latest recorded bound :
  restore stamp latest recorded = Some bound ->
  exists old, bound = Seen.Exact old /\ Seen.touch le old stamp = latest.
Proof. rewrite exact_iff. intros [H E]. eauto. Qed.

Theorem same_time latest :
  restore latest latest None = Some (Seen.Exact latest).
Proof. rewrite exact_iff. cbn [prior Seen.touch]. unfold Seen.touch.
  now destruct (le latest latest).
Qed.

End Before.
End Witness.

(** Support loss is reported for every missing premise, including
    alternatives that were already unavailable before the last edit.
    The set provided by the adapter deduplicates shared premises. *)
Module Missing.
Section Mark.
Context {K S rule : Type}.
Variable put : K -> S -> S.
Variable held : K -> bool.
Variable premises : rule -> list K.

Definition mark (s : S) (p : K) := if held p then s else put p s.
Definition collect empty (rules : list rule) :=
  fold_left (fun s d => fold_left mark (premises d) s) rules empty.

Variable has : K -> S -> bool.
Hypothesis inserts : forall k x s,
  has k (put x s) = true <-> k = x \/ has k s = true.

Lemma one k ps s :
  has k (fold_left mark ps s) = true <->
  has k s = true \/ (In k ps /\ held k = false).
Proof.
  revert s. induction ps as [|p ps IH]; intro s; simpl; [tauto|].
  rewrite IH. unfold mark at 1. destruct (held p) eqn:P.
  - split; [tauto|]. intros [A|[[E|I] M]]; [auto|congruence|auto].
  - rewrite inserts. intuition congruence.
Qed.

Theorem collected k rules s :
  has k (collect s rules) = true <->
  has k s = true \/ (In k (concat (map premises rules)) /\ held k = false).
Proof.
  unfold collect. revert s. induction rules as [|d rules IH]; intro s; simpl; [tauto|].
  rewrite IH, one, in_app_iff. tauto.
Qed.

Variable empty : S.
Variable elements : S -> list K.
Hypothesis empty_spec : forall k, has k empty = false.
Hypothesis elements_spec : forall k s, In k (elements s) <-> has k s = true.

Theorem reported k rules :
  In k (elements (collect empty rules)) <->
  (exists ps, In ps (map premises rules) /\ In k ps) /\ held k = false.
Proof.
  rewrite elements_spec, collected, empty_spec, in_concat.
  intuition discriminate.
Qed.
End Mark.
End Missing.
