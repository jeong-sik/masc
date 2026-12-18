(** A Librarian's last unread item. The question identifier and the
    Memory basis serve different purposes. Slot identity covers the
    target and its window as well as the configured name. *)
From Stdlib Require Import List Bool Arith Lia.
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

(** A missing solo item was read as one item, but the receipt must
    still name the solo request. Only the width check changes. The
    caller supplies the question module's missing-content policy. *)
Definition missing_offer
    (accept : bool -> bool -> nat -> nat -> bool -> bool)
    issued reported units items whole :=
  let limit := match issued with Item_alone => Item_limit 1 | _ => issued end in
  accept (same_request issued reported) (within limit units items) units items whole.

Theorem missing_echo accept issued reported units items whole :
  (forall same inside, accept same inside units items whole = true -> same = true) ->
  missing_offer accept issued reported units items whole = true ->
  issued = reported.
Proof.
  intros needs accepted. unfold missing_offer in accepted.
  apply echo_exact. eapply needs. exact accepted.
Qed.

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

Local Abbreviation store := (@memory Key Fact Question).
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

(** Projection for one head item. Issuance freezes the declared walk,
    then the question captures a basis. A write can occur on either side
    of that capture. Changes of question content cancel the issued ask.
    A slots-only change lets it finish under the new declaration. *)
Section Head.
Context {Basis Lane : Type}.
Variable same_basis : Basis -> Basis -> bool.
Variable same_lane : Lane -> Lane -> bool.
Hypothesis basis_ok : forall b b', same_basis b b' = true <-> b = b'.
Hypothesis lane_ok : forall d d', same_lane d d' = true <-> d = d'.
Variable keys : Lane -> list Key.
Variable missing : Lane -> bool.

Inductive passage := Read (w : which) | Size_skip | Operator_skip.
Inductive phase :=
| Starting (w : which) (launch : Lane)
| Asking (w : which) (launch : Lane) (basis : Basis) (question : Question)
| Resting | At_bottom | Passed (how : passage).

Record note := {
  judged : Lane;
  against : Basis;
  question_of : Question;
  form : which;
  evidence : @votes Key Fact;
  took : action
}.

Record head := {
  snapshot : Basis;
  declared : Lane;
  position : phase;
  cache : store;
  testimony : claims;
  last : option note
}.

Definition start d := Starting With_memory d.
Definition begin_head v d :=
  Build_head v d (start d) empty none_said None.

Definition stays s v d p :=
  Build_head v d p (cache s) (testimony s) (last s).
Definition finish s why :=
  Build_head (snapshot s) (declared s) (Passed why) empty (testimony s) None.

Definition answered_alone s :=
  match position s with Passed (Read Alone) => true | _ => false end.

Definition unmoved p := match p with Passed _ => False | _ => True end.
Definition writing d p :=
  match p with At_bottom => start d | _ => p end.
Definition publishing d (changed : bool) p :=
  match p with
  | Starting _ _ | Asking _ _ _ _ => if changed then start d else p
  | Resting | At_bottom => start d
  | Passed r => Passed r
  end.

Definition active s a origin basis :=
  position s = Asking (kind a) origin basis (asked a) /\
  issued a = keys origin.

Definition replaced s a origin :=
  negb (same_lane origin (declared s)) &&
  match select eq_key (keys (declared s)) (report (cache s) a) with
  | [] => true
  | _ => false
  end.

Definition verdict s a origin v :=
  resolve (cache s) a (same_basis v (snapshot s)) (replaced s a origin)
    (missing (declared s)) (keys (declared s)).

Definition resume_after d action :=
  match action with
  | Ask_again => start d
  | Start_alone => Starting Alone d
  | Stop_sized => At_bottom
  | Rest_unsized | Rest_silent => Resting
  | Skip_size => Passed Size_skip
  end.

Definition retained action (m : store) :=
  match action with Skip_size => empty | _ => m end.

(** Projection of the last completed request onto possible bottom
    verdicts. An immediate retry records a lane result in the writer
    but that result can never justify E4 or a size stop. *)
Definition remember s a v action :=
  match action with
  | Ask_again | Skip_size => None
  | _ => Some (Build_note (declared s) v (asked a) (kind a) (report (cache s) a) action)
  end.

Definition commit s a origin v :=
  let act := verdict s a origin v in
  Build_head (snapshot s) (declared s) (resume_after (declared s) act)
    (retained act (after (cache s) a)) (extend (testimony s) (cache s) a)
    (remember s a v act).

(** Only completed successful writes and skips move the cursor. A late
    result, a held pulse or a rejected operator act is a stutter here.
    Other writer phases and failures belong to the writer projection. *)
Inductive step : head -> head -> Prop :=
| Stutter : forall s, step s s
| Construct : forall s w origin q,
    position s = Starting w origin ->
    step s (stays s (snapshot s) (declared s) (Asking w origin (snapshot s) q))
| Answer : forall s a origin v k,
    active s a origin v -> In k (scheduled (cache s) a) ->
    step s (finish s (Read (kind a)))
| Refuse : forall s a origin v,
    active s a origin v -> typed (cache s) a ->
    step s (commit s a origin v)
| Write : forall s v,
    unmoved (position s) ->
    step s (stays s v (declared s) (writing (declared s) (position s)))
| Declare : forall s d changed,
    unmoved (position s) -> declared s <> d ->
    step s (stays s (snapshot s) d (publishing d changed (position s)))
| Pulse : forall s,
    position s = Resting -> step s (stays s (snapshot s) (declared s) (start (declared s)))
| Resume : forall s,
    position s = Resting \/ position s = At_bottom ->
    step s (Build_head (snapshot s) (declared s) (start (declared s)) empty (testimony s) (last s))
| Skip : forall s,
    unmoved (position s) -> step s (finish s Operator_skip).

Inductive reachable : head -> Prop :=
| First : forall v d, reachable (begin_head v d)
| Next : forall s t, reachable s -> step s t -> reachable t.

Theorem history_of_head s :
  reachable s -> history (cache s) (testimony s).
Proof.
  intro H. induction H as [v d|s t H IH E].
  - apply Boot.
  - destruct E; try exact IH; try (apply Cleared with (m := cache s); exact IH).
    cbn [commit cache testimony]. apply Walked with (a := a) in IH; [|assumption].
    destruct (verdict s a origin v); try exact IH.
    apply Cleared with (m := after (cache s) a). exact IH.
Qed.

Theorem no_call_on_head s a origin v k f :
  reachable s -> active s a origin v ->
  In (k,f) (known same (cache s) (kind a) (asked a)) ->
  ~ In k (scheduled (cache s) a).
Proof. intros _ _ I. now apply (no_cached_request (cache s) a k f). Qed.

Theorem productive_step s a origin v :
  reachable s -> active s a origin v -> typed (cache s) a ->
  uses_size (verdict s a origin v) ->
  v = snapshot s /\ missing (declared s) = false /\ keys (declared s) <> [] /\
  forall k, In k (keys (declared s)) ->
    exists f, testimony (commit s a origin v) (kind a) (asked a) k f /\ capable k f.
Proof.
  intros H _ T V.
  destruct (all_size_evidence _ _ _ _ (history_of_head H) T V)
    as [C [_ [D [N P]]]]. apply basis_ok in C. auto.
Qed.

Theorem no_stale_use s a origin v :
  v <> snapshot s ->
  verdict s a origin v = Ask_again /\
  last (commit s a origin v) = None /\
  cache (commit s a origin v) = after (cache s) a.
Proof.
  intro N. assert (E : same_basis v (snapshot s) = false).
  { rewrite <- not_true_iff_false, basis_ok. exact N. }
  assert (V : verdict s a origin v = Ask_again).
  { unfold verdict, resolve, decision. rewrite E. reflexivity. }
  unfold commit. rewrite V. auto.
Qed.

Definition stopping s :=
  position s = At_bottom ->
  exists r, last s = Some r /\ took r = Stop_sized /\
    against r = snapshot s /\ judged r = declared s /\
    missing (declared s) = false /\ keys (declared s) <> [] /\
    forall k, In k (keys (declared s)) ->
      exists f, testimony s (form r) (question_of r) k f /\ capable k f.

Theorem bottom_only_when_all_sized s :
  reachable s -> stopping s.
Proof.
  intro H. induction H as [v d|s t H IH E].
  - intro B. discriminate.
  - destruct E; try exact IH; try (intro B; discriminate).
    + intro B. cbn [commit position] in B.
      destruct (verdict s a origin v) eqn:V; try discriminate.
      assert (D : uses_size (verdict s a origin v)) by (right; exact V).
      destruct (productive_step H H0 H1 D) as [C [M [N P]]].
      cbn [commit testimony] in P. unfold commit. rewrite V.
      eexists. split; [reflexivity|]. cbn. auto 8.
    + intro B. cbn [stays position] in B. destruct (position s); discriminate.
    + intro B. cbn [stays position] in B.
      destruct (position s), changed; discriminate.
Qed.

(** Ask issuance is separate from capturing a snapshot. Only crossing
    into the new phase counts. A pulse or a write while already issuing
    the item alone is not another descent. *)
Definition below p :=
  match p with Starting Alone _ | Passed Size_skip => True | _ => False end.
Definition boundary s t :=
  position s <> position t /\ (below (position t) \/ position t = At_bottom).

Theorem boundary_origin s t :
  step s t -> boundary s t ->
  exists a origin v,
    active s a origin v /\ typed (cache s) a /\
    t = commit s a origin v /\ uses_size (verdict s a origin v) /\
    (below (position t) -> lower (verdict s a origin v)).
Proof.
  intros E [N B]. destruct E; try contradiction;
    try (destruct B as [B|B]; [contradiction|discriminate]).
  - exists a,origin,v. split; [assumption|]. split; [assumption|].
    split; [reflexivity|]. cbn [commit position] in *.
    destruct (verdict s a origin v); cbn [resume_after below start] in *;
      unfold uses_size, lower; intuition discriminate.
  - cbn [stays position] in *. destruct (position s); try contradiction.
    destruct B as [B|B]; [contradiction|discriminate].
  - cbn [stays position] in *. destruct (position s),changed;
      cbn [publishing start below] in *; intuition discriminate.
Qed.

Theorem descends_only s t :
  reachable s -> step s t -> position s <> position t -> below (position t) ->
  exists a origin v,
    active s a origin v /\ v = snapshot t /\
    missing (declared t) = false /\ keys (declared t) <> [] /\
    (forall k, In k (keys (declared t)) ->
       exists f, testimony t (kind a) (asked a) k f /\ input f = true) /\
    ((kind a = With_memory /\ position t = Starting Alone (declared t)) \/
     (kind a = Alone /\ position t = Passed Size_skip)).
Proof.
  intros H E N B. destruct (boundary_origin E (conj N (or_introl B)))
    as [a [d [v [A [T [-> [U L]]]]]]].
  specialize (L B).
  destruct (descends_only_on_input a _ _ _ _ (history_of_head H) L)
    as [C [M [K P]]]. apply basis_ok in C.
  exists a,d,v. split; [exact A|]. split; [exact C|]. split; [exact M|].
  split; [exact K|]. split; [exact P|]. cbn [commit declared position].
  unfold verdict, resolve, decision in *. destruct L as [L|L]; rewrite L.
  - left. split; [now apply alone_requires_range in L as [L _]|reflexivity].
  - right. split; [now apply skip_requires_alone in L as [L _]|reflexivity].
Qed.

Theorem fresh_and_capable s t :
  reachable s -> step s t -> boundary s t ->
  exists a d v, active s a d v /\ v = snapshot t /\
    missing (declared t) = false /\
    forall k, In k (keys (declared t)) -> exists f, capable k f.
Proof.
  intros H E B. destruct (boundary_origin E B) as [a [d [v [A [T [-> [U _]]]]]]].
  destruct (productive_step H A T U) as [C [M [N P]]].
  exists a,d,v. split; [exact A|]. split; [exact C|]. split; [exact M|].
  intros k I. destruct (P k I) as [f [_ F]]. now exists f.
Qed.

Definition accurate row :=
  match row with
  | None => True
  | Some r =>
      took r = Rest_unsized <->
      judge eq_key input (missing (judged r)) (keys (judged r)) (evidence r) = Bare_left
  end.

Theorem accurate_result s a d v :
  accurate (last s) -> accurate (last (commit s a d v)).
Proof.
  intro H. cbn [commit last]. unfold verdict, resolve, decision.
  destruct (same_basis v (snapshot s)), (replaced s a d);
    try exact I.
  cbn [choose negb orb].
  destruct (judge _ _ _ _ _) eqn:J; try destruct (kind a);
    cbn [accurate remember took judged evidence]; intuition congruence.
Qed.

Theorem last_is_accurate s : reachable s -> accurate (last s).
Proof.
  intro H. induction H as [v d|s t H IH E]; [exact I|].
  destruct E; try exact IH; try exact I. now apply accurate_result.
Qed.

Definition alarm s unread :=
  match last s with
  | Some r =>
      match took r with
      | Rest_unsized =>
          e4 unread (same_basis (against r) (snapshot s))
            (same_lane (judged r) (declared s))
      | _ => false
      end
  | None => false
  end.

Theorem alarm_stamp s unread :
  alarm s unread = true <->
    unread = true /\ exists r, last s = Some r /\ took r = Rest_unsized /\
      against r = snapshot s /\ judged r = declared s.
Proof.
  unfold alarm. destruct (last s) as [r|].
  - assert (R : (exists q, Some r = Some q /\ took q = Rest_unsized /\
       against q = snapshot s /\ judged q = declared s) <->
       took r = Rest_unsized /\ against r = snapshot s /\ judged r = declared s).
    { split.
      - intros [q [E H]]. now inversion E; subst.
      - intros T. exists r. auto. }
    rewrite R. destruct (took r); try (intuition discriminate).
    now rewrite e4_held, basis_ok, lane_ok.
  - split; [discriminate|]. intros [_ [r [E _]]]. discriminate.
Qed.

Theorem e4_exact s unread :
  reachable s ->
  (alarm s unread = true <->
   unread = true /\ exists r, last s = Some r /\ against r = snapshot s /\
     judged r = declared s /\ missing (declared s) = false /\ keys (declared s) <> [] /\
     (forall k, In k (keys (declared s)) -> read_vote eq_key k (evidence r) <> Quiet) /\
     (exists k, In k (keys (declared s)) /\ read_vote eq_key k (evidence r) = Bare)).
Proof.
  intro H. pose proof (last_is_accurate H) as A. rewrite alarm_stamp.
  split.
  - intros [U [r [R [T [B D]]]]]. rewrite R in A. cbn [accurate] in A.
    apply A in T. rewrite D in T. apply (bare_exact eq_key key_ok) in T.
    split; [exact U|]. exists r. tauto.
  - intros [U [r [R [B [D T]]]]]. rewrite R in A. cbn [accurate] in A.
    split; [exact U|]. exists r. split; [exact R|]. split; [|tauto].
    apply A. rewrite D. now apply (bare_exact eq_key key_ok).
Qed.

Theorem e4_ends_on_change s t unread unread' :
  step s t -> alarm s unread = true ->
  (snapshot s <> snapshot t \/ declared s <> declared t) ->
  alarm t unread' = false.
Proof.
  intros E H N. assert (K : last t = last s).
  { destruct E; try reflexivity; destruct N as [D|D]; exfalso; apply D; reflexivity. }
  rewrite <- not_true_iff_false. intro V. rewrite alarm_stamp in V,H.
  destruct H as [_ [r [R [_ [B D]]]]]. destruct V as [_ [q [Q [_ [B' D']]]]].
  rewrite K,R in Q. inversion Q; subst. intuition congruence.
Qed.

Theorem pulse_keeps_refusal s unread :
  alarm (stays s (snapshot s) (declared s) (start (declared s))) unread = alarm s unread.
Proof. reflexivity. Qed.

Theorem passed_forgets s :
  reachable s -> forall how, position s = Passed how ->
  cache s = empty /\ last s = None.
Proof.
  intro H. induction H as [v d|s t H IH E]; intros how P; [discriminate|].
  destruct E; try (eapply IH; eassumption); try discriminate; try (split; reflexivity).
  - cbn [commit position] in P. unfold commit. destruct (verdict s a origin v);
      try discriminate; auto.
  - cbn [stays position] in P. destruct (position s); try discriminate; contradiction.
  - cbn [stays position] in P. destruct (position s),changed; try discriminate; contradiction.
Qed.

Theorem request_suppression_is_grounded s a d v k :
  reachable s -> active s a d v -> In k (keys d) -> ~ In k (scheduled (cache s) a) ->
  exists f, testimony s (kind a) (asked a) k f /\ capable k f.
Proof.
  intros H [_ I] K N. eapply suppressed_with_evidence; [apply history_of_head; exact H| |exact N].
  now rewrite I.
Qed.

Theorem type_ok s (admitted : forall d, keys d <> [] /\ NoDup (keys d)) :
  reachable s ->
  keys (declared s) <> [] /\ NoDup (keys (declared s)) /\
  (forall w q k f, In (k,f) (known same (cache s) w q) ->
     testimony s w q k f /\ capable k f) /\
  (forall how, position s = Passed how -> cache s = empty /\ last s = None).
Proof.
  intro H. destruct (admitted (declared s)) as [N U]. split; [exact N|].
  split; [exact U|]. split; [|now apply passed_forgets].
  intros w q k f I. pose proof (history_of_head H) as R.
  pose proof (support_history R w q k f I) as E.
  split; [exact E|exact (said_by_provider R _ _ _ _ E)].
Qed.

Theorem read_alone_only_after_answer s t :
  step s t -> answered_alone s = false -> answered_alone t = true ->
  exists d v q, position s = Asking Alone d v q /\ position t = Passed (Read Alone).
Proof.
  intros E N A. unfold answered_alone in *. destruct E; try congruence; try discriminate.
  - destruct H as [P _]. cbn [finish position] in *. destruct (kind a); try discriminate.
    eauto.
  - cbn [commit position] in A. destruct (verdict s a origin v); discriminate.
  - cbn [stays position] in A. destruct (position s); try discriminate; contradiction.
  - cbn [stays position] in A. destruct (position s), changed; try discriminate; contradiction.
Qed.

End Head.
End Walks.

(** Concrete controls for the retired bounded configurations. Slots 0,
    1, 2 and 3 count, type, refuse bare and remain silent respectively.
    The fifth slot is declared but not admitted. *)
Module Controls.
Inductive lane := A | B | Pair | WithBare | Only | WithMissing | Disjoint.
Definition slots d :=
  match d with
  | A => [0;1;2]
  | B | WithMissing => [0;1;3]
  | Pair => [0;1]
  | WithBare => [0;2]
  | Only => [0]
  | Disjoint => [3]
  end.
Definition absent d := match d with WithMissing => true | _ => false end.
Definition lane_eq x y :=
  match x,y with
  | A,A | B,B | Pair,Pair | WithBare,WithBare | Only,Only
  | WithMissing,WithMissing | Disjoint,Disjoint => true
  | _,_ => false
  end.
Inductive size := Input | Output | Window.
Definition excess f := match f with Input => true | _ => false end.
Definition can (k : nat) f := (k = 0 /\ f <> Window) \/ k = 1.
Definition seen (v : vote size) := v.
Definition state := @head nat size nat nat lane.
Definition attempt := @walk nat nat (vote size).
Definition executes :=
  reachable Nat.eqb Nat.eqb excess seen (@Measured size) Quiet can Nat.eqb lane_eq slots absent.
Definition run :=
  commit Nat.eqb Nat.eqb excess seen (@Measured size) Quiet Nat.eqb lane_eq slots absent.
Definition signal (s : state) := alarm Nat.eqb lane_eq s true.
Definition keys_to_call := @scheduled nat size nat (vote size) Nat.eqb Nat.eqb.
Definition set_lane (s : state) d := stays s (snapshot s) d (publishing d false (position s)).
Definition change (s : state) v := stays s v (declared s) (writing (declared s) (position s)).
Definition issue (s : state) w d q :=
  stays s (snapshot s) (declared s) (Asking w d (snapshot s) q).

Definition first (d : lane) : state := begin_head 1 d.
Definition launched d := issue (first d) With_memory d 1.
Definition replies k : option (vote size) :=
  match k with
  | 0 | 1 => Some (Measured Input)
  | 2 => Some Bare
  | _ => Some Quiet
  end.
Definition initial d : attempt := Build_walk With_memory 1 (slots d) replies.
Definition quiet d : attempt :=
  Build_walk With_memory 1 (slots d) (fun k => if k =? 1 then Some Quiet else replies k).
Definition later : attempt :=
  Build_walk With_memory 2 (slots Pair)
    (fun k => if k =? 1 then Some (Measured Window) else replies k).
Definition single : attempt := Build_walk Alone 0 (slots Only) replies.

Lemma initial_execution d : executes (launched d).
Proof.
  unfold executes, launched, issue. eapply Next; [apply First|].
  apply Construct. reflexivity.
Qed.

Lemma removing s d :
  executes s -> unmoved (position s) -> declared s <> d -> executes (set_lane s d).
Proof.
  intros H V N. unfold set_lane. eapply Next; [exact H|now apply Declare].
Qed.

Lemma moving s v :
  executes s -> unmoved (position s) -> executes (change s v).
Proof. intros H V. eapply Next; [exact H|now apply Write]. Qed.

Lemma observed_initial s d :
  executes s -> position s = Asking With_memory d 1 1 ->
  executes (run s (initial d) d 1).
Proof.
  intros H A. eapply Next; [exact H|]. apply Refuse.
  - split; [exact A|reflexivity].
  - intros k f _ [v [O F]]. cbn [initial observed] in O.
    destruct k as [|[|[|k]]]; inversion O; subst; cbn in F; try discriminate;
      inversion F; unfold can; intuition discriminate.
Qed.

Definition bare := run (launched A) (initial A) A 1.
Definition alone s := issue s Alone (declared s) 0.
Definition to_pair := set_lane (launched A) Pair.
Definition to_one := set_lane to_pair Only.
Definition narrow := run to_one (initial A) A 1.
Definition first_alone := alone narrow.
Definition skipped := run first_alone single Only 1.

Lemma pair_open : executes to_pair.
Proof. apply removing; [apply initial_execution|exact I|discriminate]. Qed.

Lemma one_open : executes to_one.
Proof. apply removing; [apply pair_open|exact I|discriminate]. Qed.

Lemma reached_bare : executes bare.
Proof. apply observed_initial; [apply initial_execution|reflexivity]. Qed.

Theorem reaches_alone :
  executes first_alone /\ position first_alone = Asking Alone Only 1 0 /\
  keys_to_call (cache first_alone) single = [0].
Proof.
  split; [|split; reflexivity]. unfold first_alone, alone.
  eapply Next; [apply observed_initial; [apply one_open|reflexivity]|].
  apply Construct. reflexivity.
Qed.

Theorem reaches_size_skip :
  executes skipped /\ position skipped = Passed Size_skip /\
  cache skipped = empty /\ answered_alone skipped = false.
Proof.
  split; [|repeat split]. unfold skipped.
  eapply Next; [exact (proj1 reaches_alone)|]. apply Refuse.
  - split; reflexivity.
  - intros k f I [v [O F]]. change (In k [0]) in I.
    destruct I as [<-|[]]. inversion O; subst; cbn in F.
    inversion F. left. split; [reflexivity|discriminate].
Qed.

Definition answer_walk : attempt := Build_walk Alone 0 (slots Pair) (fun _ => None).
Definition reading := alone (run to_pair (initial A) A 1).
Theorem reaches_alone_read :
  executes (finish reading (Read Alone)) /\
  answered_alone (finish reading (Read Alone)) = true.
Proof.
  split; [|reflexivity].
  assert (R : executes reading).
  { unfold reading, alone. eapply Next; [apply observed_initial; [apply pair_open|reflexivity]|].
    apply Construct. reflexivity. }
  eapply Next; [exact R|].
  eapply Answer with (a := answer_walk) (origin := Pair) (v := 1) (k := 1).
  - split; reflexivity.
  - change (In 1 [0;1]). now right; left.
Qed.

Definition stale := change to_pair 2.
Definition renewed := run stale (initial A) A 1.
Definition retry := issue renewed With_memory Pair 2.
Definition stuck := run retry later Pair 2.

(** Mutate just the freshness check. The in-flight question and the
    recorded result both keep basis 1 while the store has moved to 2. *)
Definition ignores_basis :=
  commit Nat.eqb Nat.eqb excess seen (@Measured size) Quiet
    (fun _ _ => true) lane_eq slots absent stale (initial A) A 1.

Theorem stale_basis_control :
  executes renewed /\ position renewed = Starting With_memory Pair /\
  last renewed = None /\ keys_to_call (cache renewed) (initial A) = [2] /\
  position ignores_basis = Starting Alone Pair /\
  exists r, last ignores_basis = Some r /\ against r = 1 /\
            took r = Start_alone /\ snapshot ignores_basis <> against r.
Proof.
  split; [|repeat split; eexists; repeat split; discriminate].
  apply observed_initial; [apply moving; [apply pair_open|exact I]|reflexivity].
Qed.

Theorem reaches_refused :
  executes stuck /\ position stuck = At_bottom /\ signal stuck = false /\
  position (change stuck 3) = Starting With_memory Pair.
Proof.
  split; [|repeat split]. unfold stuck.
  assert (R : executes retry).
  { unfold retry, issue. eapply Next; [exact (proj1 stale_basis_control)|].
    apply Construct. reflexivity. }
  eapply Next; [exact R|]. apply Refuse.
  - split; reflexivity.
  - intros k f I [v [O F]]. change (In k [0;1]) in I.
    destruct I as [<-|[<-|[]]]; inversion O; subst; cbn in F;
      inversion F; unfold can; intuition discriminate.
Qed.

Theorem reaches_one_item_silent :
  let silent := run (launched B) (initial B) B 1 in
  executes silent /\ position silent = Resting /\ signal silent = false /\
  keys_to_call (cache silent) (initial B) = [3].
Proof. cbv zeta. split; [|repeat split]. apply observed_initial; [apply initial_execution|reflexivity]. Qed.

Definition pulse (s : state) := stays s (snapshot s) (declared s) (start (declared s)).
Definition rewind (s : state) :=
  Build_head (snapshot s) (declared s) (start (declared s)) empty (testimony s) (last s).
Definition again := issue (pulse bare) With_memory A 1.
Definition split_result := run (set_lane (launched A) WithBare) (initial A) A 1.

Theorem reaches_e4 :
  executes bare /\ position bare = Resting /\ signal bare = true /\
  executes again /\ signal again = true /\
  signal (change bare 2) = false /\ signal (set_lane bare Pair) = false /\
  signal (finish again Operator_skip) = false.
Proof.
  assert (R : executes again).
  { unfold again, issue. eapply Next.
    - unfold pulse. eapply Next; [apply reached_bare|apply Pulse; reflexivity].
    - apply Construct. reflexivity. }
  split; [apply reached_bare|]. split; [reflexivity|]. split; [reflexivity|].
  split; [exact R|]. repeat split.
Qed.

Theorem judged_not_asked_control :
  executes split_result /\ position split_result = Resting /\
  signal split_result = true /\
  e4 true true (lane_eq A (declared split_result)) = false.
Proof.
  split; [|repeat split]. apply observed_initial; [|reflexivity].
  apply removing; [apply initial_execution|exact I|discriminate].
Qed.

Theorem recall_on_fact_control :
  executes again /\ keys_to_call (cache again) (initial A) = [2] /\
  In 0 (issued (initial A)) /\ In (0,Input) (known Nat.eqb (cache again) With_memory 1) /\
  executes (rewind bare) /\ keys_to_call (cache (rewind bare)) (initial A) = [0;1;2].
Proof.
  split; [exact (proj1 (proj2 (proj2 (proj2 reaches_e4))))|].
  split; [reflexivity|]. split; [now left|]. split; [now left|].
  split; [|reflexivity]. eapply Next; [apply reached_bare|apply Resume; now left].
Qed.

Definition current_rows :=
  report Nat.eqb Nat.eqb seen (@Measured size) Quiet.
Definition any_input rows :=
  existsb (fun p => too_large excess (snd p)) (rows : list (nat * vote size)).

Theorem one_slot_enough_control :
  let rows := current_rows (cache (launched A)) (initial A) in
  any_input rows = true /\ position bare = Resting /\
  (forall f, ~ testimony bare With_memory 1 2 f).
Proof.
  split; [reflexivity|]. split; [reflexivity|].
  intros f [N|[_ [_ [_ [v [E F]]]]]]; [contradiction|].
  inversion E. subst. discriminate.
Qed.

Definition mistaken_cache :=
  put (cache again) With_memory
    (Some (1,[(0,Input);(1,Input);(2,Window)])).
Definition mistaken :=
  Build_head 1 A (position again) mistaken_cache (testimony again) (last again).

(** Encoding a replayed bare refusal as a sized, non-input vote would
    make a stop possible with no genuine size evidence for slot 2. *)
Theorem remember_unsized_control :
  executes again /\
  position (run again (initial A) A 1) = Resting /\
  position (run mistaken (initial A) A 1) = At_bottom /\
  (forall f, ~ testimony (run mistaken (initial A) A 1) With_memory 1 2 f).
Proof.
  split; [exact (proj1 recall_on_fact_control)|]. split; [reflexivity|].
  split; [reflexivity|].
  intros f [O|[_ [_ [I _]]]]; [|contradiction].
  exact (proj2 (proj2 one_slot_enough_control) f O).
Qed.

Definition reduced := set_lane bare Pair.
Definition grown := set_lane (issue reduced With_memory Pair 1) A.
Definition now_silent := run grown (initial Pair) Pair 1.
Definition old_fold :=
  decision Nat.eqb excess With_memory true false false (slots Pair)
    (current_rows (cache grown) (initial Pair)).

Theorem fold_over_result_control :
  executes now_silent /\ position now_silent = Resting /\ signal now_silent = false /\
  old_fold = Start_alone /\ In 2 (slots (declared grown)) /\
  (forall f, ~ testimony now_silent With_memory 1 2 f).
Proof.
  assert (R : executes reduced) by (apply removing; [apply reached_bare|exact I|discriminate]).
  assert (G : executes grown).
  { apply removing; try (exact I); try discriminate.
    eapply Next; [exact R|]. apply Construct. reflexivity. }
  split; [now apply observed_initial|].
  split; [reflexivity|]. split; [reflexivity|]. split; [reflexivity|].
  split; [right; right; now left|].
  intros f [O|[_ [_ [I _]]]]; [|contradiction].
  exact (proj2 (proj2 one_slot_enough_control) f O).
Qed.

Theorem unadmitted_control :
  let expanded := set_lane (launched B) WithMissing in
  let held := run expanded (initial B) B 1 in
  executes held /\ absent (declared held) = true /\
  position held = Resting /\ signal held = false /\
  judge Nat.eqb excess true [0;1]
    [(0,Measured Input);(1,Measured Input)] = Silent_left.
Proof.
  cbv zeta. split; [|repeat split]. apply observed_initial; [|reflexivity].
  apply removing; [apply initial_execution|exact I|discriminate].
Qed.

Theorem transient_silence_control :
  let paused := run to_pair (quiet A) A 1 in
  executes paused /\ position paused = Resting /\ signal paused = false /\
  keys_to_call (cache paused) (initial Pair) = [1].
Proof.
  cbv zeta. split; [|repeat split].
  eapply Next; [apply pair_open|]. apply Refuse.
  - split; reflexivity.
  - intros k f _ [v [O F]]. destruct k as [|[|[|k]]];
      inversion O; subst; cbn in F; try discriminate.
    inversion F. left. split; [reflexivity|discriminate].
Qed.

Theorem unanswered_without_visit :
  let absent_visit := Build_walk With_memory 1 (slots Pair)
      (fun k => if k =? 1 then None else replies k) in
  let waiting := run (issue (first Pair) With_memory Pair 1) absent_visit Pair 1 in
  position waiting = Resting /\ signal waiting = false /\
  keys_to_call (cache waiting) (initial Pair) = [1].
Proof. repeat split. Qed.

(** The previous verdict is about A. A disjoint walk completes after
    A returns. The old refusal is visible until the completion: the
    walk is silent on A and the retry replaces the previous result. *)
Definition other := set_lane bare Disjoint.
Definition returned := set_lane (issue other With_memory Disjoint 1) A.
Definition retry_original := run returned (initial Disjoint) Disjoint 1.

Theorem unrelated_completion_ends_e4 :
  executes retry_original /\ signal other = false /\
  signal returned = true /\ signal retry_original = false /\
  last retry_original = None /\ position retry_original = Starting With_memory A.
Proof.
  assert (O : executes other) by (apply removing; [apply reached_bare|exact I|discriminate]).
  assert (R : executes returned).
  { apply removing; try (exact I); try discriminate.
    eapply Next; [exact O|]. apply Construct. reflexivity. }
  split; [now apply observed_initial|repeat split].
Qed.
End Controls.
