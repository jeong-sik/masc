(** A Librarian's last unread item. The question identifier and the
    Memory basis serve different purposes. Slot identity covers the
    target and its window as well as the configured name. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Inductive which := With_memory | Alone.
Inductive vote (Fact : Type) := Measured (fact : Fact) | Bare | Quiet.
Arguments Bare {Fact}.
Arguments Quiet {Fact}.
Inductive judgment := All_inputs | Every_size | Bare_left | Silent_left.

Section Evidence.
Context {Key Fact : Type}.
Variable eq_key : Key -> Key -> bool.
Hypothesis key_ok : forall k s, eq_key k s = true <-> k = s.

Definition votes := list (Key * vote Fact).
Definition matches {T} key (rows : list (Key * T)) :=
  filter (fun row => eq_key key (fst row)) rows.

(** Exactly one typed result can speak for a key. Neither an absent
    visit nor duplicate entries may authorize a skip or a new veto. *)
Definition read_vote key (rows : votes) :=
  match matches key rows with
  | [(_, v)] => v
  | _ => Quiet
  end.

Lemma matches_in T key (rows : list (Key * T)) s w :
  In (s,w) (matches key rows) <-> In (s,w) rows /\ key = s.
Proof. unfold matches. rewrite filter_In. cbn. now rewrite key_ok. Qed.

Theorem reported_once key rows w :
  w <> Quiet -> (read_vote key rows = w <-> matches key rows = [(key,w)]).
Proof.
  intro V. unfold read_vote.
  destruct (matches key rows) as [|[s u] [|x xs]] eqn:E; try (split; congruence).
  assert (K : In (s,u) (matches key rows)) by (rewrite E; now left).
  apply matches_in in K as [_ ->]. split; congruence.
Qed.

Definition learned (rows : votes) :=
  flat_map (fun row =>
      let key := fst row in
      match read_vote key rows with
      | Measured f => [(key,f)]
      | Bare | Quiet => []
      end)
    rows.

Theorem learned_exact rows key f :
  In (key,f) (learned rows) <-> matches key rows = [(key,Measured f)].
Proof.
  unfold learned. rewrite in_flat_map.
  rewrite <- (reported_once key rows (w := Measured f) ltac:(discriminate)).
  split.
  - intros [[k v] [I M]]. cbn [fst] in M.
    destruct (read_vote k rows) eqn:X; [|contradiction|contradiction].
    destruct M as [E|M]; [inversion E; subst; assumption|contradiction].
  - intro H. exists (key, Measured f). split.
    + apply (proj1 (@reported_once key rows (Measured f) ltac:(discriminate))) in H.
      assert (I : In (key,Measured f) (matches key rows)) by (rewrite H; now left).
      now apply matches_in in I as [I _].
    + cbn [fst]. rewrite H. now left.
Qed.

Definition find_fact key (facts : list (Key * Fact)) :=
  option_map snd (find (fun row => eq_key key (fst row)) facts).

Theorem find_fact_source key facts f :
  find_fact key facts = Some f -> In (key, f) facts.
Proof.
  unfold find_fact. destruct (find _ _) as [[k v]|] eqn:E; [|discriminate].
  intro H. inversion H; subst. apply find_some in E as [I K].
  cbn in K. now apply key_ok in K as ->.
Qed.

Theorem absent_iff key facts :
  find_fact key facts = None <-> forall f, ~ In (key,f) facts.
Proof.
  induction facts as [|[s v] facts IH]; [cbn; tauto|].
  unfold find_fact in *. cbn. destruct (eq_key key s) eqn:E.
  - apply key_ok in E. subst. split; [discriminate|]. intro H. exfalso. apply (H v). auto.
  - rewrite IH. assert (key <> s) as Ne by (intro X; subst; rewrite (proj2 (key_ok _ _) eq_refl) in E; discriminate).
    split; intros H f; specialize (H f); intuition congruence.
Qed.

Definition call_list facts (keys : list Key) :=
  filter (fun key => match find_fact key facts with Some _ => false | None => true end) keys.

Theorem call_exact facts keys k :
  In k (call_list facts keys) <-> In k keys /\ find_fact k facts = None.
Proof.
  unfold call_list. rewrite filter_In. destruct (find_fact _ _); intuition discriminate.
Qed.

Theorem no_call_on_fact facts keys k f :
  In (k,f) facts -> ~ In k (call_list facts keys).
Proof. intros I C. apply call_exact in C as [_ C]. rewrite absent_iff in C. now apply (C f). Qed.

Variable input : Fact -> bool.

Definition has_size (v : vote Fact) :=
  match v with Measured _ => true | Bare | Quiet => false end.
Definition too_large (v : vote Fact) :=
  match v with Measured f => input f | Bare | Quiet => false end.
Definition withheld (v : vote Fact) :=
  match v with Quiet => true | Bare | Measured _ => false end.

Definition silent unadmitted keys rows :=
  unadmitted || existsb (fun k => withheld (read_vote k rows)) keys.

Definition judge (unadmitted : bool) keys rows :=
  match keys with
  | [] => Silent_left
  | _ =>
      if unadmitted then Silent_left
      else if forallb (fun k => has_size (read_vote k rows)) keys then
        if forallb (fun k => too_large (read_vote k rows)) keys then All_inputs
        else Every_size
      else if silent false keys rows then Silent_left else Bare_left
  end.

Theorem silent_exact u ks rows :
  silent u ks rows = true <->
    u = true \/ exists k, In k ks /\ read_vote k rows = Quiet.
Proof.
  unfold silent. rewrite orb_true_iff, existsb_exists.
  assert (E : forall k, withheld (read_vote k rows) = true <-> read_vote k rows = Quiet).
  { intro k. destruct (read_vote k rows); cbn; intuition discriminate. }
  setoid_rewrite E. tauto.
Qed.

Theorem all_sized u ks rows :
  (judge u ks rows = All_inputs \/ judge u ks rows = Every_size) <->
  u = false /\ ks <> [] /\ forall k, In k ks ->
    exists f, matches k rows = [(k,Measured f)].
Proof.
  assert (S : forall k, has_size (read_vote k rows) = true <->
      exists f, matches k rows = [(k,Measured f)]).
  { intro k. split.
    - destruct (read_vote k rows) eqn:E; try discriminate.
      intro H. eexists. apply reported_once; [discriminate|exact E].
    - intros [f H]. unfold read_vote. rewrite H. reflexivity. }
  setoid_rewrite <- S. rewrite <- forallb_forall.
  unfold judge. destruct ks; [intuition discriminate|].
  destruct u; [intuition discriminate|].
  destruct (forallb (fun x => has_size (read_vote x rows)) (k :: ks)),
    (forallb (fun x => too_large (read_vote x rows)) (k :: ks)), (silent false (k :: ks) rows);
      intuition discriminate.
Qed.

Theorem all_inputs u ks rows :
  judge u ks rows = All_inputs <->
    u = false /\ ks <> [] /\ forall k, In k ks ->
      exists f, matches k rows = [(k,Measured f)] /\ input f = true.
Proof.
  assert (S : forall k, too_large (read_vote k rows) = true <->
       exists f, matches k rows = [(k,Measured f)] /\ input f = true).
  { intro k. split.
    - destruct (read_vote k rows) eqn:E; try discriminate.
      intro H. eexists. split; [apply reported_once; [discriminate|exact E]|exact H].
    - intros [f [H I]]. unfold read_vote. now rewrite H. }
  setoid_rewrite <- S. split.
  - intro E. destruct (proj1 (all_sized u ks rows) (or_introl E)) as [U [N A]].
    split; [exact U|]. split; [exact N|]. apply forallb_forall.
    unfold judge in E. destruct ks; [contradiction|].
    subst u. destruct (forallb (fun x => has_size (read_vote x rows)) (k :: ks)) eqn:M.
    + destruct (forallb (fun x => too_large (read_vote x rows)) (k :: ks)); [auto|discriminate].
    + destruct (silent _ _ _); discriminate.
  - intros [-> [N H]]. assert (M : forallb (fun k => has_size (read_vote k rows)) ks = true).
    { apply forallb_forall. intros k I. specialize (H k I).
      destruct (read_vote k rows); auto; discriminate. }
    rewrite <- forallb_forall in H.
    destruct ks; [contradiction|]. unfold judge. now rewrite M,H.
Qed.

Theorem bare_exact u ks rows :
  judge u ks rows = Bare_left <->
    u = false /\ ks <> [] /\
    (forall k, In k ks -> read_vote k rows <> Quiet) /\
    (exists k, In k ks /\ read_vote k rows = Bare).
Proof.
  unfold judge. destruct ks as [|k ks]; [intuition discriminate|].
  destruct u; [intuition discriminate|].
  set (D := k :: ks).
  assert (N : D <> []) by discriminate.
  assert (NoQuiet : silent false D rows = false <->
                    forall x, In x D -> read_vote x rows <> Quiet).
  { rewrite <- not_true_iff_false, silent_exact. firstorder discriminate. }
  destruct (forallb (fun x => has_size (read_vote x rows)) D) eqn:S.
  - rewrite forallb_forall in S.
    destruct (forallb _ _); split; try discriminate;
      intros [_ [_ [_ [x [I E]]]]]; specialize (S x I); rewrite E in S; discriminate.
  - assert (B : exists x, In x D /\ has_size (read_vote x rows) = false).
    { clear N NoQuiet. induction D as [|x rest IH]; [discriminate|].
      cbn [forallb] in S. destruct (has_size (read_vote x rows)) eqn:E.
      - destruct (IH S) as [y [I A]]. exists y. split; [now right|exact A].
      - exists x. split; [now left|exact E]. }
    destruct (silent false D rows) eqn:E.
    + split; [discriminate|intros [_ [_ [J _]]]; apply NoQuiet in J; discriminate].
    + split; [|auto]. intro H. specialize (proj1 NoQuiet eq_refl) as J. split; [auto|]. split; [auto|].
      split; [exact J|]. destruct B as [x [I A]]. exists x. split; [assumption|].
      specialize (J _ I). destruct (read_vote x rows); try discriminate; tauto.
Qed.

Context {Question : Type}.
Variable same : Question -> Question -> bool.
Hypothesis same_ok : forall q r, same q r = true <-> q = r.

Definition facts := list (Key * Fact).
Definition record_of := option (Question * facts).
Record memory := { with_memory : record_of; alone : record_of }.

Definition empty := {| with_memory := None; alone := None |}.

Definition held m w :=
  match w with With_memory => with_memory m | Alone => alone m end.

Definition put m w record :=
  match w with
  | With_memory => {| with_memory := record; alone := alone m |}
  | Alone => {| with_memory := with_memory m; alone := record |}
  end.

Definition known m w q : facts :=
  match held m w with
  | Some (id,fs) => if same id q then fs else []
  | None => []
  end.

Definition retain (fresh : facts) (row : Key * Fact) :=
  match find_fact (fst row) fresh with None => true | Some _ => false end.

Definition learn m w q rows :=
  let fresh := learned rows in
  match fresh with
  | [] => m
  | _ => put m w (Some (q, fresh ++ filter (retain fresh) (known m w q)))
  end.

Theorem cleared w q : known empty w q = [].
Proof. now destruct w. Qed.

Theorem changed_id m w q r fs :
  held m w = Some (r,fs) -> q <> r -> known m w q = [].
Proof.
  intros H N. unfold known. rewrite H. destruct (same r q) eqn:E; auto.
  now apply same_ok in E as ->.
Qed.

Theorem independent m w q rows w' q' :
  w <> w' -> known (learn m w q rows) w' q' = known m w' q'.
Proof.
  destruct w,w'; try contradiction; unfold learn; destruct (learned rows); reflexivity.
Qed.

Theorem no_new_size m w q rows :
  (forall k f, matches k rows <> [(k,Measured f)]) -> learn m w q rows = m.
Proof.
  intro H. unfold learn. destruct (learned rows) as [|[s f] rest] eqn:E; auto.
  exfalso. apply (H s f). rewrite <- learned_exact, E. now left.
Qed.

Theorem replace_id m w q r rows :
  learned rows <> [] -> q <> r -> known (learn m w q rows) w r = [].
Proof.
  intros H N. unfold learn. destruct (learned rows); [contradiction|].
  eapply changed_id; [now destruct w|congruence].
Qed.

Theorem renew m w q rows :
  known (learn m w q rows) w q =
  learned rows ++ filter (retain (learned rows)) (known m w q).
Proof.
  unfold learn. destruct (learned rows) as [|r rs].
  - simpl. induction (known m w q) as [|[k f] fs IH]; cbn; now try rewrite <- IH.
  - unfold known at 1. destruct w; cbn [held put with_memory alone];
      now rewrite (proj2 (same_ok _ _) eq_refl).
Qed.

Theorem learned_or_held m w q rows k f :
  In (k,f) (known (learn m w q rows) w q) <->
  matches k rows = [(k,Measured f)] \/
  (In (k,f) (known m w q) /\ forall v, matches k rows <> [(k,Measured v)]).
Proof.
  rewrite renew, in_app_iff, filter_In, learned_exact.
  unfold retain. cbn [fst].
  assert (Z : find_fact k (learned rows) = None <->
              forall v, matches k rows <> [(k,Measured v)]).
  { rewrite absent_iff. setoid_rewrite learned_exact. tauto. }
  rewrite <- Z. destruct (find_fact _ _); intuition discriminate.
Qed.

Theorem fact_source m w q rows w' q' k f :
  In (k,f) (known (learn m w q rows) w' q') ->
  In (k,f) (known m w' q') \/
  (w = w' /\ q = q' /\ matches k rows = [(k,Measured f)]).
Proof.
  destruct (same q q') eqn:E.
  - apply same_ok in E as ->. destruct w,w';
      try (rewrite independent by discriminate; tauto);
      rewrite learned_or_held; tauto.
  - assert (D : q <> q') by (intro X; subst; rewrite (proj2 (same_ok _ _) eq_refl) in E; discriminate).
    destruct (learned rows) as [|s rest] eqn:F.
    + unfold learn. rewrite F. tauto.
    + assert (N : learned rows <> []) by (rewrite F; discriminate).
      destruct w,w'; try (rewrite independent by discriminate; tauto);
        rewrite replace_id by assumption; contradiction.
Qed.
End Evidence.
