(** Keeper Librarian width memory. Unit counts ignore empty spans.
    Ranges are head-relative, innermost first. Each level consumes
    only its own coordinate. *)
From Coq Require Import Arith Bool Lia List.
Import ListNotations.
Set Implicit Arguments.

Inductive width := All | Units (n : nat) | Items (n : nat).
Record offered := Offer { units : nat; head_items : nat }.
Inductive passed := Whole_units (n : nat) | Head_items (n : nat).
Record range := Range { size : nat; remaining : nat }.
Record memory := Memory
  { unit_ranges : list range
  ; item_ranges : list range
  }.

Definition empty := Memory [] [].
Definition wider q :=
  (1 <? units q) || (Nat.eqb (units q) 1 && (1 <? head_items q)).

Definition passed_count q (partial : bool) :=
  if partial then Head_items (head_items q) else Whole_units (units q).

Definition push (level : list range) n :=
  match level with
  | [] => [Range n n]
  | e :: _ =>
      if Nat.eqb (size e) n && Nat.eqb (remaining e) n
      then level else Range n n :: level
  end.

Definition refused m asked q :=
  let u := match asked with
    | Items _ => unit_ranges m
    | All | Units _ => push (unit_ranges m) (units q)
    end in
  let i := if Nat.eqb (units q) 1
           then push (item_ranges m) (head_items q)
           else item_ranges m in
  Memory u i.

Fixpoint sub (level : list range) k :=
  match level with
  | [] => []
  | e :: rest =>
      if k <? remaining e
      then Range (size e) (remaining e - k) :: sub rest k
      else sub rest k
  end.

Definition committed m movement :=
  match movement with
  | Whole_units n =>
      if 0 <? n then Memory (sub (unit_ranges m) n) [] else m
  | Head_items n =>
      if 0 <? n then Memory (unit_ranges m) (sub (item_ranges m) n) else m
  end.

Definition limit e :=
  if Nat.eqb (remaining e) (size e) && (1 <? size e)
  then Nat.div2 (size e) else remaining e.

Definition next m :=
  match item_ranges m, unit_ranges m with
  | e :: _, _ => Items (limit e)
  | [], e :: _ => Units (limit e)
  | [], [] => All
  end.

Theorem breadth_exact q :
  wider q = true <-> 2 <= units q \/ (units q = 1 /\ 2 <= head_items q).
Proof.
  unfold wider. rewrite orb_true_iff, andb_true_iff, Nat.eqb_eq, !Nat.ltb_lt.
  lia.
Qed.

Theorem no_entry_offers_all m :
  next m = All <-> unit_ranges m = [] /\ item_ranges m = [].
Proof.
  destruct m as [[|u us] [|i is]]; cbn; intuition discriminate.
Qed.

Theorem no_progress m :
  committed m (Whole_units 0) = m /\ committed m (Head_items 0) = m.
Proof. split; reflexivity. Qed.

Theorem partial_keeps_outer m k :
  unit_ranges (committed m (Head_items k)) = unit_ranges m.
Proof. unfold committed. now destruct (0 <? k). Qed.

Theorem entire_releases_inner m k :
  0 < k -> item_ranges (committed m (Whole_units k)) = [].
Proof. intros K. unfold committed. now rewrite (proj2 (Nat.ltb_lt _ _) K). Qed.

Theorem sub_exact rs k e :
  In e (sub rs k) <->
  exists old, In old rs /\ k < remaining old /\
    e = Range (size old) (remaining old - k).
Proof.
  induction rs as [|r rs IH]; cbn [sub In].
  - split; [contradiction|intros [old [I _]]; contradiction].
  - destruct (k <? remaining r) eqn:K.
    + apply Nat.ltb_lt in K. cbn [In]. rewrite IH. split.
      * intros [E|[o [I R]]]; [exists r|exists o]; auto.
      * intros [o [[E|I] [L H]]]; [subst; auto|right; exists o; auto].
    + apply Nat.ltb_ge in K. rewrite IH. split.
      * intros [o [I R]]. exists o. auto.
      * intros [o [[E|I] [L H]]]; [subst; lia|exists o; auto].
Qed.

(** Independent specification. Prepend a full range, then collapse
    exactly equal adjacent records. Equal unread tails with different
    original sizes must remain distinguishable. *)
Definition once rs :=
  match rs with
  | (Range a b) :: (Range c d) :: tail =>
      if Nat.eq_dec a c then
        if Nat.eq_dec b d then Range c d :: tail else rs
      else rs
  | _ => rs
  end.

Theorem push_once rs n : push rs n = once (Range n n :: rs).
Proof.
  destruct rs as [|[a b] rs]; [reflexivity|].
  cbn [once push size remaining]. destruct (Nat.eq_dec n a), (Nat.eq_dec n b),
    (a =? n) eqn:A, (b =? n) eqn:B;
    apply Nat.eqb_eq in A || apply Nat.eqb_neq in A;
    apply Nat.eqb_eq in B || apply Nat.eqb_neq in B; cbn; congruence.
Qed.

Lemma push_head rs n : exists tail, push rs n = Range n n :: tail.
Proof.
  rewrite push_once. destruct rs as [|[a b] rs]; [exists []; reflexivity|].
  cbn [once]. destruct (Nat.eq_dec n a), (Nat.eq_dec n b); subst; eexists; reflexivity.
Qed.

Lemma half_exact n :
  2 <= n -> 0 < Nat.div2 n < n /\ n <= 2 * Nat.div2 n + 1.
Proof.
  intro L. pose proof (Nat.lt_div2 n ltac:(lia)).
  pose proof (Nat.div2_odd n). destruct (Nat.odd n); cbn [Nat.b2n] in *; lia.
Qed.

Theorem whole_limit n :
  2 <= n -> limit (Range n n) = Nat.div2 n.
Proof.
  intros N. unfold limit. cbn [remaining size].
  now rewrite Nat.eqb_refl, (proj2 (Nat.ltb_lt _ _) N).
Qed.

(** Every real offer obeys the requested coordinate. A request for
    items cannot report that it carried several units. *)
Definition fits asked q :=
  match asked with
  | All => True
  | Units n => units q <= n
  | Items n => units q = 1 /\ head_items q <= n
  end.

Definition smaller q :=
  if Nat.eqb (units q) 1
  then Items (Nat.div2 (head_items q))
  else Units (Nat.div2 (units q)).

Theorem immediate_half m q :
  wider q = true -> fits (next m) q ->
  next (refused m (next m) q) = smaller q.
Proof.
  intros W F. apply breadth_exact in W.
  unfold smaller, refused. destruct (units q =? 1) eqn:E.
  - apply Nat.eqb_eq in E. destruct (push_head (item_ranges m) (head_items q)) as [i I].
    rewrite I. cbn [next item_ranges]. now rewrite whole_limit by lia.
  - apply Nat.eqb_neq in E.
    assert (D : 2 <= units q) by lia.
    destruct m as [us [|e es]].
    + destruct (push_head us (units q)) as [u U].
      destruct us; cbn [next item_ranges unit_ranges] in *;
        rewrite U; cbn [next item_ranges unit_ranges]; now rewrite whole_limit by lia.
    + cbn [next item_ranges unit_ranges fits] in F. lia.
Qed.

Theorem half_step q :
  wider q = true ->
  match smaller q with
  | Items k => units q = 1 /\ 0 < k < head_items q /\ head_items q <= 2*k + 1
  | Units k => 2 <= units q /\ 0 < k < units q /\ units q <= 2*k + 1
  | All => False
  end.
Proof.
  rewrite breadth_exact. intro W. unfold smaller. destruct (units q =? 1) eqn:E.
  - apply Nat.eqb_eq in E. split; [auto|apply half_exact; lia].
  - apply Nat.eqb_neq in E. split; [lia|apply half_exact; lia].
Qed.

(** The innermost remaining interval fits inside every outer interval's
    next allowed width, even at a partially consumed outer boundary. *)
Definition valid e := 0 < remaining e <= size e.
Inductive nested : list range -> Prop :=
  | Out : nested []
  | Inside e rs :
      valid e -> nested rs ->
      (forall outer, In outer rs -> remaining e <= limit outer) ->
      nested (e :: rs).

Lemma limit_bounds e :
  valid e -> 0 < limit e <= remaining e /\
    (remaining e = size e -> 2 <= size e -> limit e < size e).
Proof.
  intros V. unfold valid in V. unfold limit.
  destruct (remaining e =? size e) eqn:E; destruct (1 <? size e) eqn:L;
    cbn [andb]; apply Nat.eqb_eq in E || apply Nat.eqb_neq in E;
    apply Nat.ltb_lt in L || apply Nat.ltb_ge in L; try lia.
  pose proof (half_exact L). lia.
Qed.

Lemma nested_valid level e :
  nested level -> In e level -> valid e.
Proof.
  intros H. induction H; [contradiction|]. intros [E|I]; [subst|]; auto.
Qed.

Definition allows level n := forall e, In e level -> n <= limit e.

Lemma limit_all e level :
  nested (e :: level) -> allows (e :: level) (limit e).
Proof.
  intro N. inversion N; subst. pose proof (limit_bounds H1).
  intros r [E|I]; [subst; auto|]. specialize (H3 _ I). lia.
Qed.

Lemma nested_push level n :
  nested level -> 0 < n -> allows level n -> nested (push level n).
Proof.
  intros N P A. assert (K : nested (Range n n :: level)).
  { constructor; [unfold valid; cbn; lia|exact N|exact A]. }
  destruct level as [|e rs]; [exact K|]. unfold push.
  destruct (_ && _); auto.
Qed.

Theorem sub_preserves_ranges level k :
  nested level -> nested (sub level k).
Proof.
  intro H. induction H; [constructor|].
  cbn [sub]. destruct (k <? remaining e) eqn:K; [|auto].
  apply Nat.ltb_lt in K. unfold valid in H.
  constructor; [unfold valid; cbn; lia|assumption|].
  intros y I. apply sub_exact in I as [old [J [X ->]]].
  specialize (H1 old J).
  pose proof (nested_valid old H0 J) as V. pose proof (limit_bounds V) as L.
  destruct k.
  - cbn [remaining]. rewrite !Nat.sub_0_r. destruct old. exact H1.
  - unfold valid in V. unfold limit. cbn [size remaining].
    assert (E : remaining old - S k <> size old) by lia.
    rewrite (proj2 (Nat.eqb_neq _ _) E). cbn [andb]. lia.
Qed.

Definition ordered m := nested (unit_ranges m) /\ nested (item_ranges m).

Theorem refusal_preserves_order m q :
  ordered m -> fits (next m) q -> wider q = true ->
  ordered (refused m (next m) q).
Proof.
  intros [U I] F W. apply breadth_exact in W.
  unfold ordered, refused. cbn [unit_ranges item_ranges].
  destruct m as [[|u us] [|i is]]; cbn [unit_ranges item_ranges next fits] in *;
    destruct (units q =? 1) eqn:E;
    apply Nat.eqb_eq in E || apply Nat.eqb_neq in E; try lia; split; try assumption;
    apply nested_push; try assumption; try lia;
    try (intros e J; contradiction).
  all: intros e J; first [pose proof (@limit_all _ _ U e J)|pose proof (@limit_all _ _ I e J)]; lia.
Qed.

Theorem movement_preserves_order m p :
  ordered m -> ordered (committed m p).
Proof.
  intros [U I]. destruct p; unfold committed; destruct (0 <? _);
    split; cbn; auto using sub_preserves_ranges, Out.
Qed.

(** Readable item counts per span with a nonempty physical range.
    A missing store can leave zero readable items in such a span. A
    whole-unit skip still consumes the span. *)
Definition offer w xs :=
  match xs with
  | [] => Offer 0 0
  | h :: _ =>
    match w with
    | All => Offer (length xs) h
    | Units n => Offer (Nat.min n (length xs)) h
    | Items n => Offer 1 (Nat.min n h)
    end
  end.

Definition bill w xs :=
  let q := offer w xs in passed_count q (head_items q <? hd 0 xs).

Definition drop_paid xs movement :=
  match movement with
  | Whole_units n => skipn n xs
  | Head_items n =>
      match xs with
      | [] => []
      | h :: rest => (h - n) :: rest
      end
  end.

Definition positive w :=
  match w with All => True | Items n | Units n => 0 < n end.

Theorem next_positive m : ordered m -> positive (next m).
Proof.
  destruct m as [[|u us] [|i is]]; intros [U I];
    cbn [next positive unit_ranges item_ranges] in *; try tauto.
  all: first [exact (proj1 (proj1 (limit_bounds (nested_valid i I (or_introl eq_refl))))) |
              exact (proj1 (proj1 (limit_bounds (nested_valid u U (or_introl eq_refl)))))].
Qed.

Theorem offer_fits w xs : xs <> [] -> fits w (offer w xs).
Proof.
  destruct xs; [contradiction|]. destruct w; cbn; intuition lia.
Qed.

Lemma valid_units h rest w :
  positive w -> 1 <= units (offer w (h :: rest)) <= length (h :: rest).
Proof. destruct w; cbn; lia. Qed.

Lemma billed_in_bounds w h rest :
  positive w ->
  match bill w (h :: rest) with
  | Whole_units n => 1 <= n <= length (h :: rest)
  | Head_items k => 1 <= k < h
  end.
Proof.
  intros P. unfold bill, passed_count.
  destruct (head_items _ <? _) eqn:H; [|now apply valid_units].
  apply Nat.ltb_lt in H. destruct w; cbn [offer head_items hd positive] in *; lia.
Qed.

Definition bounded m q :=
  allows (unit_ranges m) (units q) /\
  (item_ranges m <> [] ->
     units q = 1 /\ allows (item_ranges m) (head_items q)).

Theorem never_passes_refused_end m q :
  ordered m -> fits (next m) q -> bounded m q.
Proof.
  destruct m as [us [|i is]]; intros [U I] F;
    unfold bounded; cbn [next unit_ranges item_ranges fits] in *.
  - split; [|contradiction]. destruct us as [|u us].
    + intros e K. contradiction.
    + cbn [fits] in F. intros e K. pose proof (@limit_all _ _ U e K). lia.
  - split.
    + intros e K. pose proof (limit_bounds (nested_valid e U K)). lia.
    + intros _. split; [tauto|]. intros e K. pose proof (@limit_all _ _ I e K). lia.
Qed.

Lemma inside_interval rs n e :
  nested rs -> allows rs n -> In e rs ->
  n <= remaining e /\ (remaining e = size e -> 2 <= size e -> n < size e).
Proof.
  intros N A I. specialize (A _ I).
  pose proof (limit_bounds (nested_valid e N I)). lia.
Qed.

(** A singleton unit range has a matching item range. A refusal of
    the tail of a partly consumed unit may add another item range.
    After the entire unit is committed, both leave together. *)
Definition paired m xs :=
  In (Range 1 1) (unit_ranges m) ->
  exists e, In e (item_ranges m) /\ remaining e = hd 0 xs.

Definition valid_memory m xs := ordered m /\ paired m xs.

Lemma paired_commit m xs k :
  ordered m -> 0 < k -> paired (committed m (Whole_units k)) xs.
Proof.
  intros [U _] K. unfold paired, committed. rewrite (proj2 (Nat.ltb_lt _ _) K).
  cbn [unit_ranges]. intro I. apply sub_exact in I as [[n l] [J [H E]]].
  pose proof (nested_valid _ U J) as V. unfold valid in V. cbn in *. inversion E. lia.
Qed.

Lemma push_retains e level n : In e level -> In e (push level n).
Proof. destruct level; [contradiction|]. unfold push. destruct (_ && _); cbn; auto. Qed.

Lemma unit_singleton_created level n :
  In (Range 1 1) (push level n) ->
  n = 1 \/ In (Range 1 1) level.
Proof.
  assert (K : In (Range 1 1) (Range n n :: level) -> n = 1 \/ In (Range 1 1) level).
  { intros [E|I]; [inversion E|]; auto. }
  destruct level; [apply K|]. unfold push. destruct (_ && _); auto.
Qed.

Lemma pair_after_offer m w h rest :
  paired m (h :: rest) -> paired (refused m w (offer w (h :: rest))) (h :: rest).
Proof.
  intros P. unfold paired, refused. cbn [unit_ranges item_ranges].
  destruct (units _ =? 1) eqn:E.
  - apply Nat.eqb_eq in E. destruct w.
    + intros _. destruct (push_head (item_ranges m) h) as [rs R].
      exists (Range h h). cbn [offer head_items]. rewrite R. split; [now left|reflexivity].
    + intros _. destruct (push_head (item_ranges m) h) as [rs R].
      exists (Range h h). cbn [offer head_items]. rewrite R. split; [now left|reflexivity].
    + intro I. destruct (P I) as [r [J K]]. exists r. split; auto using push_retains.
  - apply Nat.eqb_neq in E. destruct w; intro I.
    + apply unit_singleton_created in I as [N|I]; [contradiction|exact (P I)].
    + apply unit_singleton_created in I as [N|I]; [contradiction|exact (P I)].
    + apply P. exact I.
Qed.

Theorem commit_preserves_pair m xs w :
  valid_memory m xs -> positive w -> xs <> [] ->
  valid_memory (committed m (bill w xs)) (drop_paid xs (bill w xs)).
Proof.
  intros [O P] W N. split; [now apply movement_preserves_order|].
  destruct xs as [|h rest]; [contradiction|].
  pose proof (@billed_in_bounds w h rest W) as H.
  destruct (bill w (h :: rest)) as [k|k].
  - apply paired_commit; auto. lia.
  - unfold paired, committed. rewrite (proj2 (Nat.ltb_lt _ _) (proj1 H)).
    cbn [item_ranges unit_ranges drop_paid hd]. intro L.
    destruct (P L) as [e [E R]]. cbn [hd] in R.
    exists (Range (size e) (remaining e - k)). split; [apply sub_exact; exists e; repeat split; auto; lia|].
    cbn. lia.
Qed.

Definition full_units w xs :=
  match bill w xs with Whole_units n => n | Head_items _ => 0 end.

Theorem never_whole_refused_range_again m xs :
  valid_memory m xs -> xs <> [] ->
  let w := next m in
  (forall e, In e (unit_ranges m) -> remaining e = size e ->
        (2 <= size e \/ item_ranges m = []) -> full_units w xs < size e) /\
  (forall e, In e (item_ranges m) -> remaining e = size e ->
        2 <= size e -> head_items (offer w xs) < size e).
Proof.
  intros [O P] N w. destruct O as [U I].
  destruct (@never_passes_refused_end m (offer w xs) (conj U I) (@offer_fits w xs N)) as [A B].
  split.
  - intros e E R [L|Empty].
    + pose proof (@inside_interval _ _ _ U A E) as J.
      unfold full_units, bill, passed_count. destruct (_ <? _); lia.
    + pose proof (nested_valid e U E) as V. unfold valid in V.
      assert (2 <= size e) as L.
      { destruct e as [s l]. cbn in *. destruct (Nat.eq_dec s 1) as [S|S]; [|lia].
        subst. destruct (P E) as [r [J _]]. rewrite Empty in J. contradiction. }
      pose proof (@inside_interval _ _ _ U A E) as J.
      unfold full_units, bill, passed_count. destruct (_ <? _); lia.
  - intros e E R L. destruct B as [_ B]; [intro X; rewrite X in E; contradiction|].
    pose proof (@inside_interval _ _ _ I B E). lia.
Qed.

Definition substantial m := forall e, In e (item_ranges m) -> 2 <= size e.
Definition sound m xs := valid_memory m xs /\ substantial m.

Theorem empty_sound xs : sound empty xs.
Proof.
  unfold sound, valid_memory, ordered, paired, substantial.
  cbn. repeat split; try constructor; tauto.
Qed.

Lemma push_source level n e :
  In e (push level n) -> e = Range n n \/ In e level.
Proof.
  destruct level; unfold push; [cbn; intuition congruence|].
  destruct (_ && _); cbn; intuition congruence.
Qed.

Lemma substantial_after_refusal m w q :
  substantial m -> wider q = true -> substantial (refused m w q).
Proof.
  intros S W e. apply breadth_exact in W.
  unfold refused. cbn [item_ranges].
  destruct (units q =? 1) eqn:E; [|apply S].
  apply Nat.eqb_eq in E. intro I. apply push_source in I as [->|I]; [cbn; lia|auto].
Qed.

Lemma substantial_after_commit m p :
  substantial m -> substantial (committed m p).
Proof.
  intros S e. destruct p; unfold committed; destruct (0 <? _) eqn:E;
    cbn [item_ranges]; try apply S; [contradiction|].
  intro J. apply sub_exact in J as [old [I [_ ->]]]. exact (S old I).
Qed.

Theorem refusal_sound m xs :
  sound m xs -> xs <> [] -> wider (offer (next m) xs) = true ->
  sound (refused m (next m) (offer (next m) xs)) xs.
Proof.
  intros [[O P] S] N W. split; [split|].
  - apply refusal_preserves_order; [exact O|apply offer_fits; exact N|exact W].
  - destruct xs; [contradiction|]. apply pair_after_offer. exact P.
  - now apply substantial_after_refusal.
Qed.

Theorem movement_sound m xs w :
  sound m xs -> xs <> [] -> positive w ->
  sound (committed m (bill w xs)) (drop_paid xs (bill w xs)).
Proof.
  intros [V S] N W. split.
  - now apply commit_preserves_pair.
  - now apply substantial_after_commit.
Qed.

(** A declaration can clear the ranges during a question while leaving
    one of its original slots eligible. An in-flight Items refusal then
    creates an item range with no unit range. *)
Theorem changed_declaration w xs :
  xs <> [] -> wider (offer w xs) = true ->
  let m := refused empty w (offer w xs) in
  sound m xs /\ next m = smaller (offer w xs).
Proof.
  intros N R m. pose proof (@offer_fits w xs N) as F.
  assert (U : 2 <= units (offer w xs) \/
              (units (offer w xs) = 1 /\ 2 <= head_items (offer w xs)))
    by (now apply breadth_exact).
  split.
  - split; [split|].
    + unfold m, ordered, refused. cbn [unit_ranges item_ranges].
      destruct (units (offer w xs) =? 1) eqn:E;
        apply Nat.eqb_eq in E || apply Nat.eqb_neq in E;
        split; try destruct w; cbn [empty unit_ranges item_ranges push];
        try constructor; try constructor; try (unfold valid; cbn; lia);
        try (intros x J; contradiction).
    + destruct xs; [contradiction|]. apply pair_after_offer. apply empty_sound.
    + apply substantial_after_refusal; [exact (proj2 (empty_sound xs))|auto].
  - unfold m, refused, smaller. cbn [empty item_ranges unit_ranges].
    destruct (units (offer w xs) =? 1) eqn:E.
    + apply Nat.eqb_eq in E. cbn [push next item_ranges]. now rewrite whole_limit by lia.
    + apply Nat.eqb_neq in E. destruct w; [| |cbn [fits] in F; lia];
        cbn [next push item_ranges unit_ranges]; now rewrite whole_limit by lia.
Qed.

Theorem whole_or_inner m xs :
  sound m xs -> xs <> [] ->
  (forall e, In e (unit_ranges m) -> remaining e = size e ->
       (2 <= size e \/ item_ranges m = []) -> full_units (next m) xs < size e) /\
  (forall e, In e (item_ranges m) -> remaining e = size e ->
       head_items (offer (next m) xs) < size e).
Proof.
  intros [V S] N. destruct (@never_whole_refused_range_again m xs V N) as [U I].
  split; [exact U|]. intros e E H. apply I; auto.
Qed.

(** Ghost memory pushes unconditionally and then collapses duplicates.
    It charges the full count to every overlapping range, deleting an
    entry exactly when truncated subtraction leaves zero. *)
Definition reference_push g w q :=
  let us := unit_ranges g in let is := item_ranges g in
  Memory (match w with Items _ => us | _ => once (Range (units q) (units q) :: us) end)
         (if 2 <=? units q then is
          else once (Range (head_items q) (head_items q) :: is)).

Definition reference_sub rs n :=
  filter (fun e => 0 <? remaining e)
    (map (fun e => Range (size e) (remaining e - n)) rs).

Definition reference_commit g p :=
  match p with
  | Whole_units n => Memory (reference_sub (unit_ranges g) n) []
  | Head_items n => Memory (unit_ranges g) (reference_sub (item_ranges g) n)
  end.

Theorem reference_refusal m w q :
  wider q = true -> refused m w q = reference_push m w q.
Proof.
  rewrite breadth_exact. intro R. unfold refused, reference_push.
  destruct (units q =? 1) eqn:E, (2 <=? units q) eqn:L;
    apply Nat.eqb_eq in E || apply Nat.eqb_neq in E;
    apply Nat.leb_le in L || apply Nat.leb_gt in L; try lia;
    destruct w; now rewrite ?push_once.
Qed.

Lemma reference_sub_exact level k : sub level k = reference_sub level k.
Proof.
  unfold reference_sub. induction level as [|e rest IH]; [reflexivity|].
  cbn [sub filter map remaining]. rewrite IH.
  destruct (k <? remaining e) eqn:A, (0 <? remaining e - k) eqn:B;
    apply Nat.ltb_lt in A || apply Nat.ltb_ge in A;
    apply Nat.ltb_lt in B || apply Nat.ltb_ge in B; try lia; reflexivity.
Qed.

Theorem reference_payment m h rest w :
  positive w ->
  committed m (bill w (h :: rest)) = reference_commit m (bill w (h :: rest)).
Proof.
  intro P. pose proof (@billed_in_bounds w h rest P) as K.
  destruct (bill w (h :: rest)) as [k|k]; unfold committed, reference_commit;
    rewrite (proj2 (Nat.ltb_lt 0 k) (proj1 K)), reference_sub_exact; reflexivity.
Qed.
