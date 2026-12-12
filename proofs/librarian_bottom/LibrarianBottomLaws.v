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

(** A verdict is about the snapshot at question construction, not the
    one at the fibre's launch and not the identifier used by the cache. *)
Inductive action :=
  | Ask_again | Start_alone | Skip_size | Stop_sized | Rest_unsized | Rest_silent.

Definition choose (w : which) (current replaced : bool) j :=
  if negb current || replaced then Ask_again
  else match j with
       | All_inputs => match w with With_memory => Start_alone | Alone => Skip_size end
       | Every_size => Stop_sized
       | Bare_left => Rest_unsized
       | Silent_left => Rest_silent
       end.

Definition lower a := a = Start_alone \/ a = Skip_size.
Definition uses_size a := lower a \/ a = Stop_sized.

Theorem stale_ignored w b j : choose w false b j = Ask_again.
Proof. reflexivity. Qed.

Theorem all_replaced w c j : choose w c true j = Ask_again.
Proof. now destruct c. Qed.

Theorem fresh_iff w c b j : choose w c b j <> Ask_again <-> c = true /\ b = false.
Proof. destruct w,c,b,j; intuition discriminate. Qed.

Theorem alone_requires_range w c b j :
  choose w c b j = Start_alone <->
  w = With_memory /\ c = true /\ b = false /\ j = All_inputs.
Proof. destruct w,c,b,j; intuition discriminate. Qed.

Theorem skip_requires_alone w c b j :
  choose w c b j = Skip_size <->
  w = Alone /\ c = true /\ b = false /\ j = All_inputs.
Proof. destruct w,c,b,j; intuition discriminate. Qed.

Theorem rest_without_size w c b j :
  choose w c b j = Rest_unsized <-> c = true /\ b = false /\ j = Bare_left.
Proof. destruct w,c,b,j; intuition discriminate. Qed.

Theorem silent_outcome w c b j :
  choose w c b j = Rest_silent <-> c = true /\ b = false /\ j = Silent_left.
Proof. destruct w,c,b,j; intuition discriminate. Qed.

Theorem lower_iff w c b j :
  lower (choose w c b j) <-> c = true /\ b = false /\ j = All_inputs.
Proof. unfold lower. rewrite alone_requires_range, skip_requires_alone. destruct w; tauto. Qed.

Theorem sized_iff w c b j :
  uses_size (choose w c b j) <->
  c = true /\ b = false /\ (j = All_inputs \/ j = Every_size).
Proof.
  unfold uses_size. rewrite lower_iff.
  assert (E : choose w c b j = Stop_sized <-> c = true /\ b = false /\ j = Every_size).
  { destruct w,c,b,j; intuition discriminate. }
  rewrite E. tauto.
Qed.

(** The ask number alone cannot turn a range into permission to skip.
    Check both independent projections of the result against the ask. *)
Definition consistent (outstanding reported shown : which) (one : bool) :=
  match outstanding, reported, shown with
  | With_memory, With_memory, With_memory => true
  | Alone, Alone, Alone => one
  | _, _, _ => false
  end.

Theorem consistent_exact outstanding reported shown one :
  consistent outstanding reported shown one = true <->
  outstanding = reported /\ reported = shown /\ (outstanding = Alone -> one = true).
Proof. destruct outstanding, reported, shown, one; intuition discriminate. Qed.

Theorem skip_only_if_issued outstanding reported shown one c b j :
  consistent outstanding reported shown one = true ->
  choose reported c b j = Skip_size ->
  outstanding = Alone /\ shown = Alone /\ one = true /\ c = true /\ j = All_inputs.
Proof.
  rewrite consistent_exact, skip_requires_alone.
  intros [-> [<- E]] [-> [C [_ F]]]. auto.
Qed.

Section Declaration.
Context {Key T : Type}.
Variable eq_key : Key -> Key -> bool.
Hypothesis key_ok : forall k s, eq_key k s = true <-> k = s.

Definition select (keys : list Key) (rows : list (Key * T)) :=
  filter (fun p => existsb (eq_key (fst p)) keys) rows.

Theorem select_exact keys rows k v :
  In (k,v) (select keys rows) <-> In (k,v) rows /\ In k keys.
Proof.
  unfold select. rewrite filter_In. cbn [fst]. rewrite existsb_exists.
  setoid_rewrite key_ok. firstorder congruence.
Qed.

Theorem present_now issued keys rows k v :
  In (k,v) (select keys (select issued rows)) <->
  In (k,v) rows /\ In k issued /\ In k keys.
Proof. rewrite !select_exact. tauto. Qed.

Theorem unissued_absent issued rows k :
  ~ In k issued -> matches eq_key k (select issued rows) = [].
Proof.
  intro N. destruct (matches eq_key k (select issued rows)) as [|[s v] rest] eqn:M; auto.
  assert (I : In (s,v) (matches eq_key k (select issued rows))) by (rewrite M; now left).
  apply (matches_in eq_key key_ok) in I as [I ->].
  apply select_exact in I as [_ I]. contradiction.
Qed.
End Declaration.

(** The operator row is keyed by the lane that was judged, held across
    pulses and suppressed while the writer has no corresponding work. *)
Definition e4 (unread current same_lane : bool) := unread && current && same_lane.

Theorem e4_held unread current same_lane :
  e4 unread current same_lane = true <->
  unread = true /\ current = true /\ same_lane = true.
Proof. unfold e4. rewrite !andb_true_iff. tauto. Qed.

Theorem e4_ends unread current same_lane :
  current = false \/ same_lane = false -> e4 unread current same_lane = false.
Proof. destruct unread,current,same_lane; intuition discriminate. Qed.

Section Guard.
Context {Key Fact : Type}.
Variable eq_key : Key -> Key -> bool.
Hypothesis key_ok : forall k s, eq_key k s = true <-> k = s.
Variable input : Fact -> bool.

Definition decision w current replaced unadmitted keys (rows : votes (Key:=Key) (Fact:=Fact)) :=
  choose w current replaced (judge eq_key input unadmitted keys rows).

Theorem descends_exact w c b u ks rows :
  lower (decision w c b u ks rows) <->
  c = true /\ b = false /\ u = false /\ ks <> [] /\
  forall k, In k ks ->
    exists f, matches eq_key k rows = [(k,Measured f)] /\ input f = true.
Proof. unfold decision. rewrite lower_iff, (all_inputs eq_key key_ok). tauto. Qed.

Theorem sizing_exact w c b u ks rows :
  uses_size (decision w c b u ks rows) <->
  c = true /\ b = false /\ u = false /\ ks <> [] /\
  forall k, In k ks -> exists f, matches eq_key k rows = [(k,Measured f)].
Proof. unfold decision. rewrite sized_iff, (all_sized eq_key key_ok). tauto. Qed.

Theorem missing_never_counts w c b u ks issued rows k :
  In k ks -> ~ In k issued ->
  ~ uses_size (decision w c b u ks (select eq_key issued rows)).
Proof.
  intros I N D. apply sizing_exact in D as [_ [_ [_ [_ H]]]].
  destruct (H k I) as [f E]. rewrite (unissued_absent eq_key key_ok issued rows k N) in E.
  discriminate.
Qed.
End Guard.

(** The ask carries its own limit. On a slots-only change the in-flight
    ask survives even though the writer has reset its narrowing memory. *)
Inductive request :=
  | Unbounded | Unit_limit (n : nat) | Item_limit (n : nat) | Item_alone.

Definition request_kind r := match r with Item_alone => Alone | _ => With_memory end.
Definition same_request r s :=
  match r,s with
  | Unbounded, Unbounded | Item_alone, Item_alone => true
  | Unit_limit n, Unit_limit m | Item_limit n, Item_limit m => Nat.eqb n m
  | _,_ => false
  end.

Definition within r u h :=
  match r with
  | Unbounded => true
  | Unit_limit n => u <=? n
  | Item_limit n => (u =? 1) && (h <=? n)
  | Item_alone => (u =? 1) && (h =? 1)
  end.

Definition readable u h := (1 <? u) || ((u =? 1) && (0 <? h)).
Definition fits r s shown u h :=
  same_request r s && readable u h && within r u h &&
  consistent (request_kind r) (request_kind s) shown ((u =? 1) && (h =? 1)).

Theorem echo_exact r s : same_request r s = true <-> r = s.
Proof. destruct r,s; cbn; try rewrite Nat.eqb_eq; intuition congruence. Qed.

Theorem can_show u h :
  readable u h = true <-> 1 < u \/ (u = 1 /\ 0 < h).
Proof.
  unfold readable. rewrite orb_true_iff, andb_true_iff, Nat.eqb_eq, !Nat.ltb_lt. tauto.
Qed.

Theorem fits_issued r s shown u h :
  fits r s shown u h = true ->
  r = s /\ shown = request_kind r /\ within r u h = true /\
  (1 < u \/ (u = 1 /\ 0 < h)).
Proof.
  unfold fits. rewrite !andb_true_iff, echo_exact, can_show, consistent_exact.
  intros [[[<- R] W] [_ [<- _]]]. auto.
Qed.

Theorem bottom_shape r s shown u h :
  fits r s shown u h = true ->
  ~ (1 < u \/ (u = 1 /\ 1 < h)) -> u = 1 /\ h = 1.
Proof. intro E. apply fits_issued in E. lia. Qed.

Theorem alone_shape s shown u h :
  fits Item_alone s shown u h = true ->
  s = Item_alone /\ shown = Alone /\ u = 1 /\ h = 1.
Proof.
  intro H. apply fits_issued in H as [E [V [A _]]].
  unfold within in A. rewrite andb_true_iff, !Nat.eqb_eq in A. now subst.
Qed.

Theorem item_bound n s shown u h :
  fits (Item_limit n) s shown u h = true -> u = 1 /\ 1 <= h <= n.
Proof.
  intro H. apply fits_issued in H as [_ [_ [A R]]].
  unfold within in A. rewrite andb_true_iff, Nat.eqb_eq, Nat.leb_le in A. lia.
Qed.

Theorem unit_bound n s shown u h :
  fits (Unit_limit n) s shown u h = true -> 1 <= u <= n.
Proof.
  intro H. apply fits_issued in H as [_ [_ [A R]]].
  unfold within in A. rewrite Nat.leb_le in A. lia.
Qed.

Theorem missing_head n :
  1 < n -> fits Unbounded Unbounded With_memory n 0 = true.
Proof.
  intro H. unfold fits. rewrite (proj2 (can_show n 0) (or_introl H)). reflexivity.
Qed.

(** Provenance across arbitrary interleavings of completed walks, retries,
    declarations, writes and explicit clears. A slot that the walk does
    not reach supplies a quiet observation. Only an actual typed refusal
    of a key on the call list can introduce a new fact. *)
Section Walks.
Context {Key Fact Question Observation : Type}.
Variable eq_key : Key -> Key -> bool.
Hypothesis key_ok : forall k s, eq_key k s = true <-> k = s.
Variable same : Question -> Question -> bool.
Hypothesis same_ok : forall q r, same q r = true <-> q = r.
Variable input : Fact -> bool.
Variable classify : Observation -> vote Fact.
Variable replay : Fact -> Observation.
Hypothesis replay_ok : forall f, classify (replay f) = Measured f.

Variable not_called : Observation.
Hypothesis not_called_ok : classify not_called = Quiet.

Definition fill (cached : @facts Key Fact) (visit : Key -> option Observation) k :=
  (k, match find_fact eq_key k cached with
      | Some f => replay f
      | None => match visit k with Some v => v | None => not_called end
      end).

Definition to_votes (rows : list (Key * Observation)) :=
  map (fun row => (fst row, classify (snd row))) rows.

Record walk := {
  kind : which;
  asked : Question;
  issued : list Key;
  observed : Key -> option Observation
}.

Local Notation store := (@memory Key Fact Question).
Definition prior (m : store) a := known same m (kind a) (asked a).
Definition scheduled m a := call_list eq_key (prior m a) (issued a).
Definition results m a :=
  map (fill (prior m a) (observed a)) (issued a).
Definition report m a := to_votes (select eq_key (issued a) (results m a)).
Definition after m a := learn eq_key same m (kind a) (asked a) (report m a).

(** Events carry the memory at the time of the call. Replaying from it
    does not add an observation to the history. *)
Definition claims := which -> Question -> Key -> Fact -> Prop.
Definition measured a k f :=
  exists v, observed a k = Some v /\ classify v = Measured f.

Definition extend (said : claims) m a : claims :=
  fun w q k f =>
    said w q k f \/
    (w = kind a /\ q = asked a /\ In k (scheduled m a) /\
     measured a k f).

Definition supported (m : store) (said : claims) :=
  forall w q k f, In (k,f) (known same m w q) -> said w q k f.

Theorem filled_source m a k f :
  In (k, Measured f) (report m a) ->
  In (k,f) (prior m a) \/
  (In k (scheduled m a) /\ measured a k f).
Proof.
  unfold report, to_votes. rewrite in_map_iff.
  intros [[x v] [E I]]. cbn in E. inversion E; subst x.
  apply (select_exact eq_key key_ok) in I as [I K].
  unfold results in I. apply in_map_iff in I as [s [H _]].
  unfold fill in H. inversion H; subst s v.
  destruct (find_fact eq_key k (prior m a)) as [g|] eqn:Z.
  - rewrite replay_ok in *. left. replace f with g by congruence.
    now apply (find_fact_source eq_key key_ok).
  - right. split; [unfold scheduled; now apply call_exact|].
    destruct (observed a k) as [value|] eqn:V.
    + exists value. split; congruence.
    + rewrite not_called_ok in *. discriminate.
Qed.

Theorem report_source m said a k f :
  supported m said ->
  matches eq_key k (report m a) = [(k, Measured f)] ->
  extend said m a (kind a) (asked a) k f.
Proof.
  intros S M. assert (I : In (k,Measured f) (matches eq_key k (report m a)))
    by (rewrite M; now left).
  apply (matches_in eq_key key_ok) in I as [I _].
  apply filled_source in I as [I|I]; [left; now apply S|right; tauto].
Qed.

Theorem preserve_support m said a :
  supported m said -> supported (after m a) (extend said m a).
Proof.
  intros S w q k f I. unfold after in I.
  apply (fact_source eq_key key_ok input same same_ok) in I as [I|[<- [<- M]]].
  - left. now apply S.
  - now apply report_source.
Qed.

(** This is the provider boundary. The capability table only restricts
    measured observations, never quiet, missing or unsized outcomes. A
    provider need not give a deterministic answer to a retry. *)
Variable capable : Key -> Fact -> Prop.
Definition typed m a :=
  forall k f, In k (scheduled m a) -> measured a k f -> capable k f.

Definition none_said : claims := fun _ _ _ _ => False.

Inductive history : store -> claims -> Prop :=
| Boot : history empty none_said
| Walked : forall m said a, history m said -> typed m a ->
    history (after m a) (extend said m a)
| Cleared : forall m said, history m said -> history empty said.

Theorem support_history m said : history m said -> supported m said.
Proof.
  intro H. induction H; try (intros w q k f I; destruct w; contradiction).
  now apply preserve_support.
Qed.

Theorem said_by_provider m said :
  history m said -> forall w q k f, said w q k f -> capable k f.
Proof.
  intro H. induction H as [|m said a H IH T|m said H IH]; intros w q k f F.
  - contradiction.
  - destruct F as [F|[_ [_ [I S]]]]; [now apply (IH _ _ _ _ F)|now apply T].
  - now apply (IH _ _ _ _ F).
Qed.

Theorem no_cached_request m a k f :
  In (k,f) (prior m a) -> ~ In k (scheduled m a).
Proof. unfold scheduled. now apply (no_call_on_fact eq_key key_ok). Qed.

Theorem suppressed_exact m a k :
  In k (issued a) ->
  (~ In k (scheduled m a) <-> exists f, In (k,f) (prior m a)).
Proof.
  intro I. split.
  - intro N. destruct (find_fact eq_key k (prior m a)) as [v|] eqn:F.
    + exists v. now apply (find_fact_source eq_key key_ok).
    + exfalso. apply N. unfold scheduled. rewrite call_exact. auto.
  - intros [f F]. now apply (no_cached_request m a k f).
Qed.

Theorem suppressed_with_evidence m said a k :
  history m said -> In k (issued a) -> ~ In k (scheduled m a) ->
  exists f, said (kind a) (asked a) k f /\ capable k f.
Proof.
  intros H I N. apply (suppressed_exact m a k I) in N as [f N].
  exists f. assert (E : said (kind a) (asked a) k f) by (now apply (support_history H)).
  split; [assumption|exact (said_by_provider H _ _ _ _ E)].
Qed.

Definition resolve m a current replaced u ks :=
  decision eq_key input (kind a) current replaced u ks (report m a).

Theorem descends_only_on_input m said a c b u ks :
  history m said ->
  lower (resolve m a c b u ks) ->
  c = true /\ u = false /\ ks <> [] /\
  forall k, In k ks ->
    exists f, extend said m a (kind a) (asked a) k f /\ input f = true.
Proof.
  intros H D. unfold resolve in D.
  apply (descends_exact eq_key key_ok) in D as [C [_ [U [N D]]]].
  repeat split; try assumption.
  intros k I. destruct (D k I) as [f [E T]].
  exists f. split; [|assumption]. apply report_source; [now apply (support_history H)|exact E].
Qed.

Theorem all_size_evidence m said a c b u ks :
  history m said -> typed m a -> uses_size (resolve m a c b u ks) ->
  c = true /\ b = false /\ u = false /\ ks <> [] /\
  forall k, In k ks ->
    exists f, extend said m a (kind a) (asked a) k f /\ capable k f.
Proof.
  intros H T D. unfold resolve in D.
  apply (sizing_exact eq_key key_ok) in D as [C [B [U [N D]]]].
  repeat split; try assumption.
  intros k I. destruct (D k I) as [f E]. exists f.
  assert (F : extend said m a (kind a) (asked a) k f).
  { apply report_source; [now apply (support_history H)|exact E]. }
  split; [exact F|exact (said_by_provider (Walked H T) _ _ _ _ F)].
Qed.

Theorem unsized_lane_stays_above m said a c b u ks k :
  history m said -> typed m a -> In k ks -> (forall f, ~ capable k f) ->
  ~ uses_size (resolve m a c b u ks).
Proof.
  intros H T I N S.
  destruct (all_size_evidence c b u ks H T S) as [_ [_ [_ [_ P]]]].
  destruct (P k I) as [f [_ F]]. now apply (N f).
Qed.

Theorem no_silence_as_fact m a k f :
  ~ measured a k f ->
  In (k,f) (prior (after m a) a) -> In (k,f) (prior m a).
Proof.
  intros N I. unfold prior, after in I.
  apply (fact_source eq_key key_ok input same same_ok) in I as [I|[_ [_ M]]]; [exact I|].
  assert (E : In (k,Measured f) (matches eq_key k (report m a))) by (rewrite M; now left).
  apply (matches_in eq_key key_ok) in E as [E _].
  apply filled_source in E. tauto.
Qed.

Theorem no_repeat_on_unique_size m a k f :
  matches eq_key k (report m a) = [(k,Measured f)] ->
  ~ In k (scheduled (after m a) a).
Proof.
  intro E. apply (no_cached_request (after m a) a k f).
  unfold prior, after. apply (learned_or_held eq_key key_ok input same same_ok).
  left. exact E.
Qed.

Theorem reset_reopens a k :
  In k (scheduled empty a) <-> In k (issued a).
Proof.
  unfold scheduled, prior. rewrite call_exact. destruct (kind a); cbn; tauto.
Qed.
Theorem unvisited_stays_unknown m a k :
  observed a k = None -> find_fact eq_key k (prior m a) = None ->
  find_fact eq_key k (prior (after m a) a) = None.
Proof.
  intros V F. rewrite (absent_iff eq_key key_ok) in *.
  intros f I. apply (F f). apply no_silence_as_fact; [|exact I].
  intros [v [H _]]. congruence.
Qed.

Theorem unvisited_blocks m a k c b u ks :
  In k (scheduled m a) -> observed a k = None -> In k ks ->
  ~ uses_size (resolve m a c b u ks).
Proof.
  intros S V I D. unfold resolve in D.
  apply (sizing_exact eq_key key_ok) in D as [_ [_ [_ [_ E]]]].
  destruct (E k I) as [f F].
  assert (H : In (k,Measured f) (matches eq_key k (report m a))) by (rewrite F; now left).
  apply (matches_in eq_key key_ok) in H as [H _].
  apply filled_source in H as [C|[_ [v [P _]]]].
  - exact (no_cached_request m a k f C S).
  - congruence.
Qed.

Theorem visited_subset m a k f :
  ~ In k (scheduled m a) ->
  ~ extend none_said m a (kind a) (asked a) k f.
Proof. unfold extend, none_said. tauto. Qed.
End Walks.
