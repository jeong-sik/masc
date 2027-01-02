(** A support loss in the journal names a real withdrawal. Replay
    checks the same support report in either direction. The carrier S
    implements the StringSet operations used by the inventory. *)
From Stdlib Require Import List Bool Arith.
From MascMemorySupport Require MemorySupportLaws.
From MascMemoryBalance Require MemoryBalanceLaws.
Import ListNotations.
Module M := MemorySupportLaws.
Module B := MemoryBalanceLaws.
Module S := B.Stock.
Module J := B.Support.

Module Inventory.
Section Changes.
Context {K Store : Type}.
Variable has : K -> Store -> bool.
Variables erase put : K -> Store -> Store.
Hypothesis deletes : forall k x s,
  has k (erase x s) = true <-> k <> x /\ has k s = true.
Hypothesis inserts : forall k x s,
  has k (put x s) = true <-> k = x \/ has k s = true.

Lemma deletion k s keys t :
  S.steps has erase s keys t ->
  has k t = true <-> ~ In k keys /\ has k s = true.
Proof.
  intro E. induction E; cbn; [tauto|].
  rewrite IHE, deletes. intuition congruence.
Qed.

Lemma insertion k s keys t :
  S.steps (S.absent has) put s keys t ->
  has k t = true <-> In k keys \/ has k s = true.
Proof.
  intro E. induction E; cbn; [tauto|].
  rewrite IHE, inserts. intuition congruence.
Qed.

Lemma membership cap s n m t total k :
  S.update has erase put cap (s,n) m = Some (t,total) ->
  has k t = true <->
    In k (S.gains m) \/ (~ In k (S.losses m) /\ has k s = true).
Proof.
  rewrite S.update_iff. intros [_ [kept [D [_ I]]]].
  rewrite (insertion k _ _ _ I), (deletion k _ _ _ D). reflexivity.
Qed.

Definition checked cap s n m t total :=
  S.update has erase put cap (s,n) m = Some (t,total) \/
  S.update has erase put cap (t,total) (S.reverse m) = Some (s,n).

Variable equal : forall x y : K, {x = y} + {x <> y}.
Theorem withdrawn cap s n m t total k :
  checked cap s n m t total -> has k s = true -> has k t = false ->
  In k (S.losses m).
Proof.
  intros [E|E] Was Gone.
  - destruct (in_dec equal k (S.losses m)) as [I|N]; [exact I|].
    assert (has k t = true) by (apply (membership _ _ _ _ _ _ k E); auto).
    congruence.
  - apply (membership _ _ _ _ _ _ k E) in Was. simpl in Was.
    intuition congruence.
Qed.


Section Reports.
Context {Rule : Type}.
Variable premises : Rule -> list K.
Variable empty : Store.
Variable elements : Store -> list K.
Variable same : list K -> list K -> bool.
Hypothesis empty_spec : forall k, has k empty = false.
Hypothesis elements_spec : forall k s, In k (elements s) <-> has k s = true.
Hypothesis same_spec : forall x y, same x y = true <-> x = y.

Definition held s k := has k s.
Definition expected t rules :=
  elements (M.Missing.collect put (held t) premises empty rules).
Definition accepted s t id rules report :=
  J.justified same (held s) (held t) id (map premises rules) (expected t rules) report.

Theorem report_exact s t id rules report :
  accepted s t id rules report = true ->
  forall p, In p report <->
    (exists ps, In ps (map premises rules) /\ In p ps) /\ has p t = false.
Proof.
  unfold accepted. rewrite J.justified_iff by assumption.
  intros [_ [_ [_ [_ [_ <-]]]]] p. unfold expected.
  exact (M.Missing.reported put (held t) premises has inserts empty elements
    empty_spec elements_spec p rules).
Qed.

Theorem loss_witness cap s n m t total id rules report :
  checked cap s n m t total -> accepted s t id rules report = true ->
  In id (S.losses m) /\
  exists p, In p report /\ In p (S.losses m) /\ has p s = true /\ has p t = false.
Proof.
  intros Step Loss. split.
  - unfold accepted in Loss. apply (J.justified_iff _ same_spec) in Loss as [Was [Gone _]].
    eapply withdrawn; eauto.
  - destruct (J.loses_premise _ same_spec _ _ _ _ _ _ Loss)
      as [ps [p [RuleIn [Prem [Was Gone]]]]].
    exists p. split.
    + apply (report_exact _ _ _ _ _ Loss). split; eauto.
    + split; [eapply withdrawn; eauto|auto].
Qed.

(** A reverse replay checks the new targets against their original
    alternatives. A rule supporting a deleted target must have had a
    real derivation in the earlier inventory. Merely listing its own ID
    among the losses of the same edit cannot ground that derivation. *)
Theorem restored_loss s n m t total cap id rules report known local targets order :
  S.update has erase put cap (t,total) (S.reverse m) = Some (s,n) ->
  accepted s t id rules report = true ->
  M.certify has put local known targets order = true ->
  In id targets -> (forall k, In k targets -> has k known = false) ->
  local id = map premises rules ->
  (forall k, has k known = true -> has k s = true) ->
  (forall k ps, In ps (local k) -> has k s = true) ->
  exists ps p, In ps (map premises rules) /\ In p ps /\
    M.grounded has local known p /\ In p (S.losses m) /\ In p report.
Proof.
  intros Reverse Loss Cert Target New Rules Seeds Derived.
  pose proof (M.sound has put local inserts known targets order Cert id Target) as G.
  assert (Held : forall k, M.grounded has local known k -> has k s = true).
  { apply M.least. exact Seeds. intros. eapply Derived; eauto. }
  specialize (New id Target).
  inversion G as [k Root|k ps RuleIn Basis]; subst; [congruence|].
  rewrite Rules in RuleIn.
  assert (SomeMissing : existsb (fun p => negb (held t p)) ps = true).
  { assert (No : forallb (held t) ps = false).
    { destruct (forallb (held t) ps) eqn:All; [|reflexivity].
      assert (Ok : J.available (held t) (map premises rules) = true)
        by (apply J.available_iff; exists ps; rewrite <- forallb_forall; auto).
      unfold accepted in Loss. apply (J.justified_iff _ same_spec) in Loss.
      intuition congruence. }
    clear - No. induction ps as [|p ps IH]; [discriminate|].
    cbn in No |- *. destruct (held t p); cbn in *; auto. }
  apply existsb_exists in SomeMissing as [p [Member Absent]].
  apply negb_true_iff in Absent. exists ps, p.
  split; [assumption|]. split; [assumption|]. split; [auto|]. split.
  - eapply (withdrawn cap s n m t total); [now right|apply Held; auto|assumption].
  - apply (report_exact _ _ _ _ _ Loss). split; eauto.
Qed.

(** Follow one of the premises of a derivation down to an observation.
    Groundedness already requires every premise of the selected rule. *)
Inductive depends (rules : K -> list (list K)) : K -> K -> Prop :=
| Here k : depends rules k k
| Via k ps p root : In ps (rules k) -> In p ps -> depends rules p root ->
    depends rules k root.

Lemma observation rules roots :
  (forall k, has k roots = true -> rules k = []) ->
  (forall k ps, In ps (rules k) -> ps <> []) ->
  forall p, M.grounded has rules roots p ->
  exists r, has r roots = true /\ rules r = [] /\ depends rules p r.
Proof.
  intros Base Nonempty. apply M.least.
  - intros k H. exists k. repeat split; auto. constructor.
  - intros k ps RuleIn IH.
    destruct ps as [|p ps]; [now destruct (Nonempty k [] RuleIn)|].
    destruct (IH p (or_introl eq_refl)) as [r [Present [Observed Path]]].
    exists r. split; [assumption|]. split; [assumption|].
    eapply Via; [exact RuleIn|left; reflexivity|exact Path].
Qed.

(** The reader takes seeds only from held premises outside the whole
    recheck set. Rechecking a derived ID includes visiting every
    dependent of a changed premise. The untouched frontier supplies
    earlier derivations. A retained premise is not a new observation. *)
Theorem rooted_loss s n m t total cap id rules report known local targets order
    check previous current earlier now (changed : K -> Prop) :
  S.update has erase put cap (t,total) (S.reverse m) = Some (s,n) ->
  accepted s t id rules report = true ->
  M.certify has put local known targets order = true ->
  In id targets -> local id = map premises rules ->
  (forall k, check k = true <-> In k targets) ->
  (forall k, has k known = true -> M.Frontier.external_root (held s) check k = true) ->
  (forall k ps, In ps (local k) -> In k targets /\ In ps (current k)) ->
  (forall k ps, In ps (current k) -> has k s = true /\ ps <> []) ->
  (forall k, has k now = true -> has k s = true /\ current k = []) ->
  (forall k, has k s = true -> check k = false ->
     has k now = true \/ (M.grounded has previous earlier k /\ ~ changed k)) ->
  (forall k, ~ changed k -> has k earlier = true -> has k now = true) ->
  (forall k ps, ~ changed k -> In ps (previous k) ->
     In ps (current k) /\ forall p, In p ps -> ~ changed p) ->
  exists ps p, In ps (current id) /\ In p ps /\
    M.grounded has current now p /\ In p (S.losses m) /\ In p report /\
    exists r, has r now = true /\ has r s = true /\ current r = [] /\ depends current p r.
Proof.
  intros Undo Loss Cert Target Rules Tags Seeds Derived Valid Observed External Roots Stable.
  assert (Outside : forall k, has k known = true -> has k s = true /\ check k = false).
  { intros k H. apply (M.Frontier.external_iff (held s) check). now apply Seeds. }
  assert (NotSeeded : forall k, In k targets -> has k known = false).
  { intros k T. apply Tags in T. destruct (has k known) eqn:E; [|reflexivity].
    destruct (Outside k E). congruence. }
  destruct (restored_loss s n m t total cap id rules report known local targets order
    Undo Loss Cert Target NotSeeded Rules
    (fun k H => proj1 (Outside k H)) (fun k ps H => proj1 (Valid k ps (proj2 (Derived k ps H)))))
    as [ps [p [RuleIn [Prem [Ground [Lost Report]]]]]].
  exists ps,p. rewrite <- Rules in RuleIn.
  split; [exact (proj2 (Derived id ps RuleIn))|]. split; [assumption|].
  assert (Global : M.grounded has current now p).
  { eapply (M.Frontier.extend has previous current local earlier now known changed Roots Stable).
    - intros k H. destruct (Outside k H). now apply External.
    - intros k xs H. exact (proj2 (Derived k xs H)).
    - exact Ground. }
  split; [exact Global|]. split; [exact Lost|]. split; [exact Report|].
  destruct (observation current now (fun k H => proj2 (Observed k H))
      (fun k xs H => proj2 (Valid k xs H)) p Global) as [r [Root [Leaf Path]]].
  exists r. split; [exact Root|]. split; [exact (proj1 (Observed r Root))|auto].
Qed.
End Reports.

End Changes.
End Inventory.

(** A syntactically valid journal and a complete loss list can still
    describe two facts that had no independent support. Only the addition
    of the observed root changes the certification result below. *)
Module Cycle.
Definition remove k (s : bool -> bool) x := negb (Bool.eqb k x) && s x.
Definition empty (_ : bool) := false.
Definition both (_ : bool) := true.
Definition movement : @S.movement bool :=
  {| S.at_revision := 1; S.dated := true; S.losses := [true; false];
     S.touches := []; S.gains := [] |}.
Definition earlier := M.add_bool false (M.add_bool true empty).
Definition ids (s : bool -> bool) := filter s [false; true].
Definition same (xs ys : list bool) :=
  if list_eq_dec Bool.bool_dec xs ys then true else false.
Definition report := Inventory.accepted M.mem_bool M.add_bool (@id (list bool))
  empty ids same both empty true.

Theorem nominal_cycle :
  S.update M.mem_bool remove M.add_bool 2 (empty,0) (S.reverse movement) =
    Some (earlier,2) /\
  report [[false]] [false] = true /\
  M.certify M.mem_bool M.add_bool (fun k => [[negb k]]) empty [true;false] [true;false] = false.
Proof. repeat split; reflexivity. Qed.

Theorem grounded_alternative :
  report [[true];[false]] [false;true] = true /\
  report [[true];[false]] [false] = false /\
  M.certify M.mem_bool M.add_bool (fun k => if k then [[true];[false]] else []) negb [true] [true] = true.
Proof. repeat split; reflexivity. Qed.

Theorem other_target_as_root_mutant :
  let rules k := [[negb k]] in
  M.certify M.mem_bool M.add_bool rules negb [true;false] [true;false] = true /\
  M.Frontier.external_root both both false = false /\
  M.certify M.mem_bool M.add_bool rules (M.Frontier.external_root both both)
    [true;false] [true;false] = false.
Proof. repeat split; reflexivity. Qed.
End Cycle.

(** Proposed ordinary memory delivery after compaction. This composition
    does not add an extraction target. A natural number stands for one exact
    identity, never a count or threshold. [version] identifies all rendered
    bytes, including source and category. [lifetime] changes on removal and
    reinsertion even when the claim and its memory ID return unchanged. *)
Module AfterCompaction.

Record row := Row { key : nat; lifetime : nat; version : nat }.
Record boundary := Boundary {
  workspace : nat; principal : nat; keeper : nat; runtime : nat;
  account : nat; session : nat; settlement : nat; window : nat
}.

Definition same_row (x y : row) : {x = y} + {x <> y}.
Proof. decide equality; apply Nat.eq_dec. Defined.
Definition same_boundary (x y : boundary) : {x = y} + {x <> y}.
Proof. decide equality; apply Nat.eq_dec. Defined.

Definition present (rs : list row) (r : row) : bool :=
  if in_dec same_row r rs then true else false.

Lemma present_iff rs r : present rs r = true <-> In r rs.
Proof. unfold present. destruct (in_dec same_row r rs); intuition congruence. Qed.

(** Only a settled client attestation can identify surviving rows. A
    compaction event, a successful call and a transcript match cannot. *)
Inductive evidence :=
| Unknown
| Attested (where_ : boundary) (survivors : list row).

Definition usable (wanted : boundary) (e : evidence) : list row :=
  match e with
  | Unknown => []
  | Attested actual rows =>
      if same_boundary wanted actual then rows else []
  end.

(** At settlement retain only rows of the authorized digest that the
    client attests at the exact resulting boundary. Never union windows. *)
Definition settle (expected : boundary) (current : list row) (e : evidence) :=
  match e with
  | Unknown => Unknown
  | Attested actual rows =>
      if same_boundary expected actual
      then Attested expected (filter (present rows) current)
      else Unknown
  end.

Theorem settled_origin wanted expected current evidence_in r :
  In r (usable wanted (settle expected current evidence_in)) ->
  wanted = expected /\ In r current /\
  exists rows, evidence_in = Attested expected rows /\ In r rows.
Proof.
  destruct evidence_in as [|actual rows]; [intros []|].
  unfold settle. destruct (same_boundary expected actual) as [E|N]; [|intros []].
  subst actual. unfold usable. destruct (same_boundary wanted expected) as [D|F]; [|intros []].
  intro H. apply filter_In in H as [A B]. apply present_iff in B.
  split; [exact D|]. split; [exact A|]. exists rows. auto.
Qed.

(** The header, withdrawals and lookup notices stay outside the split.
    [can_name] means the codec can name each reference unambiguously.
    The partitions retain order within each list. No order between the
    two lists, or model understanding of either, is assumed. *)
Definition named can_name known r := andb can_name (present known r).
Definition bodies can_name known := filter (fun r => negb (named can_name known r)).
Definition references can_name known := filter (named can_name known).

Definition faithful (current resident sent refs : list row) :=
  (forall r, In r current <-> In r sent \/ In r refs) /\
  (forall r, In r refs -> In r resident /\ ~ In r sent).

Theorem partition_safe current resident known can_name :
  incl known resident ->
  faithful current resident (bodies can_name known current)
    (references can_name known current).
Proof.
  intro Sub. unfold faithful, bodies, references. split.
  - intro r. rewrite !filter_In, negb_true_iff.
    destruct (named can_name known r); intuition discriminate.
  - intros r H. apply filter_In in H as [_ E]. split.
    + apply Sub. unfold named in E. apply andb_true_iff in E as [_ P].
      now apply present_iff.
    + intro Bad. apply filter_In in Bad as [_ B]. rewrite E in B. discriminate.
Qed.

(** Minimal by inclusion of row bodies, not by bytes. If the client could
    hold exactly the attested set, no universally safe plan can omit a row
    outside it. In particular the client could hold nothing. *)
Theorem minimum_bodies current known sent refs :
  (forall resident, incl known resident -> faithful current resident sent refs) ->
  incl (bodies true known current) sent.
Proof.
  intro Safe. destruct (Safe known (incl_refl _)) as [All Valid].
  intros r H. apply filter_In in H as [I B].
  destruct (proj1 (All r) I) as [Snt|Ref]; [exact Snt|].
  apply Valid in Ref as [Kept _]. apply present_iff in Kept.
  unfold named in B. rewrite Kept in B. discriminate.
Qed.

Theorem unproved_sends_all current wanted can_name :
  bodies can_name (usable wanted Unknown) current = current /\
  references can_name (usable wanted Unknown) current = [].
Proof.
  unfold bodies, references, named, usable.
  induction current as [|r rs [Send Name]]; [split; reflexivity|].
  destruct can_name; cbn in *; now rewrite Send, Name.
Qed.

Theorem render_failure_sends_all current known :
  bodies false known current = current /\ references false known current = [].
Proof.
  unfold bodies, references, named.
  induction current as [|r rs [Send Name]]; [split; reflexivity|].
  cbn in *. now rewrite Send, Name.
Qed.

(** Bind both kinds of output to the actual inventory movement and its
    derivability certificate. An observation of an older version cannot
    authorize it. Current membership alone need not imply selection. *)
Section Authority.
Context {Store : Type}.
Variable has : nat -> Store -> bool.
Variables erase put : nat -> Store -> Store.
Hypothesis deletes : forall k x s,
  has k (erase x s) = true <-> k <> x /\ has k s = true.
Hypothesis inserts : forall k x s,
  has k (put x s) = true <-> k = x \/ has k s = true.

Theorem authorized_after_update cap before n movement after total
    rules seeds targets order current can_name known r :
  S.update has erase put cap (before,n) movement = Some (after,total) ->
  M.certify has put rules seeds targets order = true ->
  (forall x, In x current -> has (key x) after = true /\ In (key x) targets) ->
  In r (bodies can_name known current) \/ In r (references can_name known current) ->
  M.grounded has rules seeds (key r) /\
  (In (key r) (S.gains movement) \/
   (~ In (key r) (S.losses movement) /\ has (key r) before = true)).
Proof.
  intros Move Cert Current Out.
  pose proof (partition_safe current known known can_name (incl_refl _)) as [Parts _].
  destruct (Current r (proj2 (Parts r) Out)) as [Present Target].
  split.
  - exact (M.sound has put rules inserts seeds targets order Cert (key r) Target).
  - exact (proj1 (Inventory.membership has erase put deletes inserts
      cap before n movement after total (key r) Move) Present).
Qed.
End Authority.

(** The adapter must authenticate the evidence. [resident] names the rows
    actually available at each boundary. Failed attempts and windows with
    no authoritative survivor list supply [Unknown]. *)
Definition valid (resident : boundary -> list row) (e : evidence) :=
  forall b, incl (usable b e) (resident b).

Record turn := Turn {
  incoming : boundary; outgoing : boundary; digest : list row;
  labels : bool; receipt : evidence
}.

Definition next (t : turn) := settle (outgoing t) (digest t) (receipt t).

Lemma next_valid resident t :
  valid resident (receipt t) -> valid resident (next t).
Proof.
  intros V b r H. unfold next in H.
  apply settled_origin in H as [E [_ [rows [R Kept]]]].
  subst b. apply (V (outgoing t)). rewrite R. unfold usable.
  destruct (same_boundary (outgoing t) (outgoing t)); [exact Kept|contradiction].
Qed.

Fixpoint safe_trace (resident : boundary -> list row) (e : evidence) (ts : list turn) : Prop :=
  match ts with
  | [] => True
  | t :: rest =>
    let known := usable (incoming t) e in
    faithful (digest t) (resident (incoming t))
      (bodies (labels t) known (digest t)) (references (labels t) known (digest t)) /\
    safe_trace resident (next t) rest
  end.

Theorem across_turns resident ts e :
  valid resident e ->
  Forall (fun t => valid resident (receipt t)) ts ->
  safe_trace resident e ts.
Proof.
  revert e. induction ts as [|t rest IH]; intros e Valid Receipts.
  - exact I.
  - inversion Receipts as [|u us Head Tail]; subst.
    cbn [safe_trace]. split.
    + apply partition_safe. apply Valid.
    + apply IH; [now apply next_valid|exact Tail].
Qed.

(** A concrete counterexample to using just the matching ID or the recorded
    session. Compaction can leave the ID in a summary without its row. *)
Definition old := Row 1 1 1.
Definition later := Row 1 2 1.
Definition changed := Row 1 1 2.
Definition here := Boundary 1 2 3 4 5 6 7 8.
Definition there := Boundary 1 2 3 4 5 6 7 9.

Theorem id_only_fails : ~ faithful [old] [] [] [old].
Proof. intros [_ H]. exact (proj1 (H old (or_introl eq_refl))). Qed.

Theorem stale_evidence :
  settle there [old] (Attested here [old]) = Unknown /\
  bodies true [old] [later; changed] = [later; changed] /\
  usable here (settle here [later] (Attested here [old; later])) = [later].
Proof. repeat split; reflexivity. Qed.
End AfterCompaction.
