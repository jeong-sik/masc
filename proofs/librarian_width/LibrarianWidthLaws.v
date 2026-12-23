(** Keeper Librarian width memory. Unit counts ignore empty spans.
    Ranges are head-relative, innermost first. Each level consumes
    only its own coordinate. *)
From Stdlib Require Import Arith Bool Lia List.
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

(** The width asked: what the refusals allow, and at most [most] units.
    A width of items is inside one unit already. *)
Definition within most w :=
  match w with
  | All => Units most
  | Units n => Units (if n <=? most then n else most)
  | Items n => Items n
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
  destruct m as [[|u us] [|i items]]; cbn; intuition discriminate.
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
  destruct m as [[|u us] [|i items]]; cbn [unit_ranges item_ranges next fits] in *;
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
  destruct m as [[|u us] [|i items]]; intros [U I];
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
  destruct m as [us [|i items]]; intros [U I] F;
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

(** Capping the units keeps every rule above. A question asked at the
    capped width also fits the width the refusals allowed, and a refusal
    of it goes onto the same levels. *)
Lemma within_positive most w :
  0 < most -> positive w -> positive (within most w).
Proof.
  intros M P. destruct w as [|n|n]; cbn [within positive] in *.
  - exact M.
  - destruct (n <=? most); [exact P|exact M].
  - exact P.
Qed.

Lemma within_fits most w q : fits (within most w) q -> fits w q.
Proof.
  destruct w as [|n|n]; cbn [within fits]; intro F.
  - exact I.
  - destruct (n <=? most) eqn:E; [exact F|]. apply Nat.leb_gt in E. lia.
  - exact F.
Qed.

Lemma within_same_refusal most m w q :
  refused m (within most w) q = refused m w q.
Proof. destruct w; reflexivity. Qed.

(** The cap takes nothing else away: the units asked are the smaller of the
    two counts, and the items of the first unit are the same. *)
Theorem within_exact most w xs :
  0 < most ->
  units (offer (within most w) xs) = Nat.min most (units (offer w xs)) /\
  head_items (offer (within most w) xs) = head_items (offer w xs).
Proof.
  intro M. destruct xs as [|h rest].
  - cbn [offer units head_items]. split; [lia|reflexivity].
  - destruct w as [|n|n]; cbn [within offer units head_items].
    + split; reflexivity.
    + split; [destruct (Nat.leb_spec n most); lia|reflexivity].
    + split; [lia|reflexivity].
Qed.

Theorem within_never_passes_refused_end most m xs :
  ordered m -> xs <> [] -> bounded m (offer (within most (next m)) xs).
Proof.
  intros O N. apply never_passes_refused_end; [exact O|].
  apply (@within_fits most (next m) _). apply offer_fits. exact N.
Qed.

Theorem within_refusal_sound most m xs :
  sound m xs -> xs <> [] ->
  let w := within most (next m) in
  wider (offer w xs) = true ->
  sound (refused m w (offer w xs)) xs /\
  next (refused m w (offer w xs)) = smaller (offer w xs).
Proof.
  intros [[O P] S] N w W.
  assert (F : fits (next m) (offer w xs)).
  { apply (@within_fits most (next m) _). apply offer_fits. exact N. }
  split; [split; [split|]|].
  - unfold w at 1. rewrite within_same_refusal.
    apply refusal_preserves_order; [exact O|exact F|exact W].
  - destruct xs; [contradiction|]. apply pair_after_offer. exact P.
  - now apply substantial_after_refusal.
  - unfold w at 1. rewrite within_same_refusal.
    apply immediate_half; [exact W|exact F].
Qed.

(** Ghost memory pushes unconditionally and then collapses duplicates.
    It charges the full count to every overlapping range, deleting an
    entry exactly when truncated subtraction leaves zero. *)
Definition reference_push g w q :=
  let us := unit_ranges g in let items := item_ranges g in
  Memory (match w with Items _ => us | _ => once (Range (units q) (units q) :: us) end)
         (if 2 <=? units q then items
          else once (Range (head_items q) (head_items q) :: items)).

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

(** The old item counter uses [pad = 0] and nonempty readable units.
    In production [pad = 1] charges a physical span even when every row
    in it is missing. Neither case charges an empty control span. *)
Fixpoint mass pad (xs : list nat) :=
  match xs with [] => 0 | h :: rest => pad + h + mass pad rest end.
Definition countable pad xs := Forall (fun h => 0 < pad + h) xs.

Definition shown w xs :=
  match w with
  | All => xs
  | Units n => firstn n xs
  | Items n => match xs with [] => [] | h :: _ => [Nat.min n h] end
  end.

Lemma shown_units w xs : length (shown w xs) = units (offer w xs).
Proof.
  destruct xs as [|x xs], w; cbn [offer units shown];
    try rewrite length_firstn; try rewrite Nat.min_0_r; reflexivity.
Qed.

Lemma shown_single w h xs :
  units (offer w (h :: xs)) = 1 ->
  shown w (h :: xs) = [head_items (offer w (h :: xs))] /\
  head_items (offer w (h :: xs)) <= h.
Proof.
  destruct w as [|[|[|n]]|n]; cbn; try (destruct xs; cbn; intuition lia); intuition lia.
Qed.

Lemma multi_prefix w xs :
  2 <= units (offer w xs) -> exists tail, xs = shown w xs ++ tail.
Proof.
  destruct w as [|n|n].
  - exists []. now rewrite app_nil_r.
  - intro H. exists (skipn n xs). symmetry. apply firstn_skipn.
  - destruct xs; cbn; lia.
Qed.

Lemma countable_prefix pad xs ys :
  countable pad (xs ++ ys) -> countable pad xs.
Proof. intro H. now apply Forall_app in H as [K _]. Qed.

Lemma mass_app pad xs ys : mass pad (xs ++ ys) = mass pad xs + mass pad ys.
Proof. induction xs; cbn; lia. Qed.

Lemma proper_prefix_mass pad xs n :
  countable pad xs -> n < length xs ->
  mass pad (firstn n xs) < mass pad xs.
Proof.
  intros C N. assert (P : countable pad (skipn n xs)).
  { rewrite <- (firstn_skipn n xs) in C. apply Forall_app in C. tauto. }
  assert (L : 0 < length (skipn n xs)) by (rewrite length_skipn; lia).
  assert (K : 0 < mass pad (skipn n xs)).
  { destruct (skipn n xs); cbn in *; [lia|]. inversion P; lia. }
  pose proof (mass_app pad (firstn n xs) (skipn n xs)).
  rewrite firstn_skipn in H. lia.
Qed.

Theorem strictly_shorter pad xs w extra :
  countable pad xs -> wider (offer w xs) = true ->
  mass pad (shown (smaller (offer w xs)) (xs ++ extra)) < mass pad (shown w xs).
Proof.
  intros C W. apply breadth_exact in W.
  unfold smaller. destruct (units _ =? 1) eqn:E.
  - apply Nat.eqb_eq in E. destruct xs as [|h xs].
    + destruct w; discriminate.
    + destruct (@shown_single w h xs E) as [S L]. rewrite S.
      pose proof (@half_exact (head_items (offer w (h :: xs))) ltac:(lia)).
      cbn [shown mass app]. lia.
  - apply Nat.eqb_neq in E. assert (B : 2 <= units (offer w xs)) by lia.
    destruct (@multi_prefix w xs B) as [tail T].
    pose proof (@half_exact (units (offer w xs)) B) as D.
    pose proof (shown_units w xs) as L.
    remember (Nat.div2 (units (offer w xs))) as k.
    cbn [shown]. assert (V : xs ++ extra = shown w xs ++ tail ++ extra).
    { rewrite app_assoc, <- T. reflexivity. }
    rewrite V, firstn_app, (proj2 (Nat.sub_0_le k (length (shown w xs))) ltac:(lia)).
    cbn [firstn]. rewrite app_nil_r.
    apply proper_prefix_mass; [apply (@countable_prefix pad (shown w xs) tail); rewrite <- T; assumption|lia].
Qed.

Lemma drop_countable pad k xs :
  countable pad xs -> countable pad (skipn k xs).
Proof.
  intro C. rewrite <- (firstn_skipn k xs) in C. apply Forall_app in C. tauto.
Qed.

Lemma drop_shrinks pad k xs :
  countable pad xs -> xs <> [] -> 0 < k ->
  mass pad (skipn k xs) < mass pad xs.
Proof.
  intros C N K. rewrite <- (firstn_skipn k xs) at 2. rewrite mass_app.
  enough (0 < mass pad (firstn k xs)) by lia.
  destruct xs; [contradiction|]. inversion C. destruct k; [lia|cbn; lia].
Qed.

Definition debit pad xs w := mass pad xs - mass pad (drop_paid xs (bill w xs)).

Theorem payment_progress pad xs w :
  positive w -> xs <> [] -> countable pad xs ->
  let rest := drop_paid xs (bill w xs) in
  countable pad rest /\ mass pad rest < mass pad xs /\
  mass pad xs = debit pad xs w + mass pad rest.
Proof.
  intros W N C. unfold debit. destruct xs as [|h xs]; [contradiction|].
  pose proof (@billed_in_bounds w h xs W) as B.
  destruct (bill w (h :: xs)); cbn [drop_paid].
  - pose proof (@drop_shrinks pad n _ C N (proj1 B)).
    split; [apply drop_countable; auto|lia].
  - cbn [mass]. split; [inversion C; constructor; auto; lia|lia].
Qed.

(** An answer at the capped width keeps the memory sound and leaves
    strictly less unread, so a backlog read in parts still empties. *)
Theorem within_answer_progress pad most m xs :
  0 < most -> sound m xs -> xs <> [] -> countable pad xs ->
  let movement := bill (within most (next m)) xs in
  sound (committed m movement) (drop_paid xs movement) /\
  mass pad (drop_paid xs movement) < mass pad xs.
Proof.
  intros M H N C movement.
  assert (K : positive (within most (next m))).
  { apply within_positive; [exact M|]. apply next_positive. exact (proj1 (proj1 H)). }
  split.
  - unfold movement. apply movement_sound; [exact H|exact N|exact K].
  - pose proof (@payment_progress pad xs _ K N C) as L. cbv zeta in L.
    destruct L as [_ [L _]]. exact L.
Qed.

(** With no missing units, the position update is exactly the original
    sum of the item counts of all offered units. *)
Theorem committed_item_count xs w :
  xs <> [] -> debit 0 xs w = mass 0 (shown w xs).
Proof.
  destruct xs as [|h xs]; [contradiction|]. intro N. unfold debit, bill, passed_count.
  destruct w as [|n|n]; cbn [offer head_items units shown hd]; try rewrite Nat.ltb_irrefl.
  - cbn [drop_paid]. now rewrite skipn_all, Nat.sub_0_r.
  - cbn [drop_paid]. destruct (le_dec n (length (h :: xs))) as [A|A].
    + rewrite Nat.min_l by lia.
      pose proof (mass_app 0 (firstn n (h :: xs)) (skipn n (h :: xs))) as E.
      rewrite firstn_skipn in E. lia.
    + rewrite Nat.min_r by lia. rewrite skipn_all, firstn_all2 by lia. cbn [mass]. lia.
  - destruct (Nat.min n h <? h) eqn:E.
    + apply Nat.ltb_lt in E. cbn [drop_paid mass]. lia.
    + apply Nat.ltb_ge in E. cbn [drop_paid skipn mass]. lia.
Qed.

Lemma future_sound m xs extra :
  sound m xs -> sound m (xs ++ extra).
Proof.
  intros [[O P] S]. split; [split; [exact O|]|exact S].
  intros K. destruct (P K) as [e [I E]].
  destruct xs; [|exists e; auto].
  pose proof (nested_valid e (proj2 O) I) as V. unfold valid in V. cbn in E. lia.
Qed.

(** The refusal set keeps the starting position as well as the
    size. It survives arrival, silence and successful movement. *)
Definition protected pad m xs pos history :=
  forall start amount, In (start,amount) history ->
    start < pos \/ (start = pos /\
      forall extra, mass pad (shown (next m) (xs ++ extra)) < amount).

Record snapshot := State
  { pending : list nat
  ; remembered : memory
  ; position : nat
  ; refusals : list (nat * nat)
  }.

Definition question s := offer (next (remembered s)) (pending s).
Definition amount pad s := mass pad (shown (next (remembered s)) (pending s)).
Definition accept pad s :=
  let w := next (remembered s) in
  let xs := pending s in
  State (drop_paid xs (bill w xs)) (committed (remembered s) (bill w xs))
        (position s + debit pad xs w) (refusals s).
Definition reject pad s :=
  let m := remembered s in
  State (pending s) (refused m (next m) (question s)) (position s)
        ((position s, amount pad s) :: refusals s).
Definition arrive s h := State (pending s ++ [h]) (remembered s) (position s) (refusals s).

Inductive action pad : snapshot -> snapshot -> Prop :=
  | Answer s : pending s <> [] -> action pad s (accept pad s)
  | Refuse s : pending s <> [] -> wider (question s) = true -> action pad s (reject pad s)
  | Add s h : 0 < pad + h -> action pad s (arrive s h)
  | Silent s : action pad s s.

Definition safe pad s :=
  sound (remembered s) (pending s) /\ countable pad (pending s) /\
  protected pad (remembered s) (pending s) (position s) (refusals s).


Theorem safe_step pad s t :
  safe pad s -> action pad s t -> safe pad t.
Proof.
  intros [S [C P]] A. destruct A as [s N|s N W|s h D|s]; [| | |split; [exact S|split; assumption]].
  - pose proof (next_positive (proj1 (proj1 S))) as K.
    pose proof (@payment_progress pad (pending s) _ K N C) as [Cs [L R]].
    split; [now apply movement_sound|]. split; [exact Cs|].
    intros start n I. specialize (P _ _ I). cbn [accept position]. left. lia.
  - pose proof (proj1 (proj1 S)) as O.
    pose proof (@immediate_half _ _ W (@offer_fits (next (remembered s)) _ N)) as L.
    split; [now apply refusal_sound|]. split; [exact C|].
    intros start n I. cbn [reject position remembered pending refusals] in *.
    unfold question in *. rewrite L.
    destruct I as [E|I].
    + inversion E; subst. right. split; [reflexivity|intro more].
      exact (@strictly_shorter pad _ _ more C W).
    + destruct (P start n I) as [D|[E K]]; [auto|].
      right. split; [exact E|]. intro more. specialize (K []).
      rewrite app_nil_r in K. pose proof (@strictly_shorter pad _ _ more C W). lia.
  - split; [now apply future_sound|]. split.
    + unfold countable. cbn [arrive pending]. apply Forall_app. auto.
    + intros start n I. cbn [arrive position pending remembered].
      destruct (P start n I) as [L|[E K]]; [auto|].
      right. split; [exact E|intro more]. rewrite <- app_assoc. apply K.
Qed.

Inductive history pad : snapshot -> Prop :=
  | Initial xs : countable pad xs -> history pad (State xs empty 0 [])
  | Next s t : history pad s -> action pad s t -> history pad t.

Theorem all_safe pad s : history pad s -> safe pad s.
Proof.
  intros H. induction H; [|eapply safe_step; eauto].
  split; [apply empty_sound|]. split; [assumption|intros a b I; contradiction].
Qed.

Theorem not_refused_before pad s :
  history pad s -> ~ In (position s, amount pad s) (refusals s).
Proof.
  intros H I. destruct (all_safe H) as [_ [_ P]].
  destruct (P _ _ I) as [L|[_ K]]; [lia|].
  specialize (K []). rewrite app_nil_r in K. unfold amount in K. lia.
Qed.

Theorem physical_offer_bound s :
  history 1 s -> pending s <> [] ->
  let q := question s in
  (forall e, In e (unit_ranges (remembered s)) -> units q <= remaining e) /\
  (forall e, In e (item_ranges (remembered s)) ->
       units q = 1 /\ head_items q <= remaining e).
Proof.
  intros H N q. destruct (all_safe H) as [[[[U I] _] _] _].
  destruct (@never_passes_refused_end _ q (conj U I) (@offer_fits _ _ N)) as [A B].
  split; intros e K.
  - apply (proj1 (@inside_interval _ _ e U A K)).
  - destruct B as [L R]; [intro E; rewrite E in K; contradiction|].
    split; [exact L|apply (proj1 (@inside_interval _ _ e I R K))].
Qed.

(** A log slice is a half-open interval. Decide fit before computing
    the exclusive end. This is also safe at the OCaml machine limit. *)
Definition checked_end bound first count :=
  if first <=? bound then
    if count <=? bound - first then Some (first + count) else None
  else None.

Theorem checked_end_exact bound first count past :
  checked_end bound first count = Some past <->
  past = first + count /\ past <= bound.
Proof.
  unfold checked_end. destruct (first <=? bound) eqn:F.
  - apply Nat.leb_le in F. destruct (count <=? bound - first) eqn:C.
    + apply Nat.leb_le in C. split; [intro H; inversion H; lia|intros [-> _]; auto].
    + apply Nat.leb_gt in C. split; [discriminate|lia].
  - apply Nat.leb_gt in F. split; [discriminate|lia].
Qed.

Theorem cannot_wrap bound first count :
  checked_end bound first count = None <-> bound < first + count.
Proof.
  destruct (checked_end bound first count) eqn:E.
  - apply checked_end_exact in E. split; [discriminate|lia].
  - split; [intros _|auto].
    destruct (le_dec (first + count) bound) as [L|L]; [|lia].
    pose proof (proj2 (checked_end_exact bound first count (first + count))
                  (conj eq_refl L)). congruence.
Qed.

Theorem resumed_slice bound first skip take low past last :
  checked_end bound first take = Some past ->
  checked_end bound skip take = Some last ->
  first <= low < past ->
  skip <= skip + (low - first) <= bound /\
  checked_end bound (skip + (low - first)) (past - low) = Some last.
Proof.
  rewrite !checked_end_exact. lia.
Qed.

Theorem checked_successor bound first count past index :
  checked_end bound first count = Some past ->
  first <= index < past -> index + 1 <= bound.
Proof. rewrite checked_end_exact. lia. Qed.

(** [project] rejects signed offsets or lengths outside the natural
    numbers. Check both coordinates for every slice, including slices
    beyond the requested item. No bundle materialisation is needed. *)
Section Slices.
Context {A : Type}.
Variable project : A -> option (nat * nat).

Fixpoint checked_past bound first (xs : list A) :=
  match xs with
  | [] => if first <=? bound then Some first else None
  | x :: rest =>
    match project x with
    | None => None
    | Some (skip, take) =>
      if take =? 0 then None else
      match checked_end bound first take, checked_end bound skip take with
      | Some next, Some _ => checked_past bound next rest
      | _, _ => None
      end
    end
  end.

Definition fits_bundle bound x :=
  match project x with
  | Some (skip, take) => 0 < take /\ skip + take <= bound
  | None => False
  end.

Fixpoint messages (xs : list A) :=
  match xs with
  | [] => 0
  | x :: rest =>
    (match project x with Some (_, take) => take | None => 0 end) +
    messages rest
  end.

Theorem checked_past_exact bound first xs past :
  checked_past bound first xs = Some past <->
  Forall (fits_bundle bound) xs /\ past = first + messages xs /\ past <= bound.
Proof.
  revert first. induction xs as [|x xs IH]; intros first.
  - cbn. destruct (first <=? bound) eqn:F.
    + apply Nat.leb_le in F. split.
      * intro E. inversion E. split; [constructor|lia].
      * intros [_ [E _]]. f_equal. lia.
    + apply Nat.leb_gt in F. split; [discriminate|lia].
  - rewrite Forall_cons_iff. cbn [checked_past messages]. unfold fits_bundle at 1.
    destruct (project x) as [[skip take]|]; [|intuition discriminate].
    destruct (take =? 0) eqn:T.
    + apply Nat.eqb_eq in T. split; [discriminate|lia].
    + apply Nat.eqb_neq in T.
      destruct (checked_end bound first take) as [next|] eqn:F.
      * apply checked_end_exact in F.
        destruct (checked_end bound skip take) as [last|] eqn:S.
        -- apply checked_end_exact in S. rewrite IH. intuition lia.
        -- apply cannot_wrap in S. split; [discriminate|lia].
      * apply cannot_wrap in F. split; [discriminate|lia].
Qed.

Theorem checked_past_split bound first left right :
  checked_past bound first (left ++ right) =
  match checked_past bound first left with
  | None => None
  | Some next => checked_past bound next right
  end.
Proof.
  revert first. induction left as [|x xs IH]; intros first; cbn [app checked_past].
  - destruct (first <=? bound) eqn:F; [reflexivity|].
    destruct (checked_past bound first right) as [past|] eqn:H; [|reflexivity].
    apply checked_past_exact in H. apply Nat.leb_gt in F. lia.
  - destruct (project x) as [[skip take]|]; [|reflexivity].
    destruct (take =? 0); [reflexivity|].
    destruct (checked_end bound first take); [|reflexivity].
    destruct (checked_end bound skip take); auto.
Qed.
End Slices.

(** Event-labelled traces for progress. The lane may be silent whenever
    it likes. A speaking verdict is determined by the question at hand.
    A single item too large for any slot belongs to the bottom model. *)
Inductive event := Silence | Append (items : nat) | Speak (yes : bool).

Definition enabled (admits : snapshot -> bool) b s :=
  pending s <> [] /\ admits s = b /\ (b = false -> wider (question s) = true).

Definition scheduled pad admits s ev t :=
  match ev with
  | Silence => t = s
  | Append h => 0 < pad + h /\ t = arrive s h
  | Speak b => enabled admits b s /\
       if b then t = accept pad s else t = reject pad s
  end.

Lemma scheduled_action pad admits s ev t :
  scheduled pad admits s ev t -> action pad s t.
Proof.
  destruct ev as [|h|[|]]; cbn [scheduled enabled].
  - intros ->. constructor.
  - intros [P ->]. now apply Add.
  - intros [[N _] ->]. now apply Answer.
  - intros [[N [_ R]] ->]. apply Refuse; auto.
Qed.

Theorem silence_changes_nothing pad admits s t :
  scheduled pad admits s Silence t ->
  remembered t = remembered s /\ next (remembered t) = next (remembered s).
Proof. intros ->. auto. Qed.

Definition ghost_step g s ev :=
  match ev with
  | Silence | Append _ => g
  | Speak true => reference_commit g (bill (next g) (pending s))
  | Speak false => reference_push g (next g) (offer (next g) (pending s))
  end.

Theorem memory_is_reference pad admits s ev t g :
  safe pad s -> scheduled pad admits s ev t -> g = remembered s ->
  ghost_step g s ev = remembered t.
Proof.
  intros [[ [O _] _] _] S ->. destruct ev as [|h|[|]]; cbn [scheduled enabled] in S.
  - subst. reflexivity.
  - destruct S as [_ ->]. reflexivity.
  - destruct S as [[N _] ->]. cbn [ghost_step accept remembered].
    destruct (pending s) as [|x xs]; [contradiction|].
    symmetry. apply reference_payment. now apply next_positive.
  - destruct S as [[_ [_ W]] ->]. symmetry. apply reference_refusal. auto.
Qed.

Lemma mass_shown pad w xs : mass pad (shown w xs) <= mass pad xs.
Proof.
  destruct w as [|n|n]; [auto| |].
  - cbn [shown]. pose proof (mass_app pad (firstn n xs) (skipn n xs)).
    rewrite firstn_skipn in H. lia.
  - destruct xs; cbn; lia.
Qed.

Definition rank pad s :=
  let n := mass pad (pending s) in n*n + amount pad s.

Theorem spoken_descent pad admits s t b :
  safe pad s -> scheduled pad admits s (Speak b) t ->
  rank pad t < rank pad s.
Proof.
  intros [[ [O _] _] [C _]] [[N [_ K0]] H].
  destruct b.
  - subst t. pose proof (@payment_progress pad _ _ (next_positive O) N C) as [_ [L _]].
    assert (K : amount pad (accept pad s) <= mass pad (pending (accept pad s))) by
      (apply mass_shown).
    unfold rank. cbn [pending accept] in *. nia.
  - subst t. pose proof (K0 eq_refl) as W. unfold rank, amount.
    cbn [reject pending remembered]. unfold question in *.
    rewrite (@immediate_half _ _ W (@offer_fits (next (remembered s)) _ N)).
    pose proof (@strictly_shorter pad _ _ [] C W) as V. rewrite app_nil_r in V. lia.
Qed.

(** Weak fairness is separate for Answer and Refuse. After any prefix
    each becomes disabled or occurs. A refusal is enabled only when the
    current question is too wide for the lane. *)
Definition weak_fair (admits : snapshot -> bool) (run : nat -> snapshot)
           (events : nat -> event) b :=
  forall i, exists j, i <= j /\
    (~ enabled admits b (run j) \/ events j = Speak b).

Definition after_last (times : list nat) := S (fold_right Nat.max 0 times).
Lemma arrival_before times i : In i times -> i < after_last times.
Proof.
  unfold after_last. induction times as [|x xs IH]; [contradiction|].
  cbn [fold_right]. intros [->|J]; [lia|specialize (IH J); lia].
Qed.

Section Drain.
Variable pad : nat.
Variable admits : snapshot -> bool.
Variable run : nat -> snapshot.
Variable events : nat -> event.
Variable times : list nat.
Hypothesis Init : history pad (run 0).
Hypothesis Legal : forall i, scheduled pad admits (run i) (events i) (run (S i)).
Hypothesis Limited : forall i h, events i = Append h -> In i times.
Hypothesis Single_fits :
  forall s, safe pad s -> pending s <> [] -> wider (question s) = false -> admits s = true.
Hypothesis WFanswer : weak_fair admits run events true.
Hypothesis WFrefuse : weak_fair admits run events false.

Lemma reachable_at i : history pad (run i).
Proof.
  induction i; [exact Init|].
  eapply Next; [exact IHi|exact (@scheduled_action pad admits _ (events i) _ (Legal i))].
Qed.

Theorem reference_trace i (ghost : nat -> memory) :
  ghost 0 = remembered (run 0) ->
  (forall j, ghost (S j) = ghost_step (ghost j) (run j) (events j)) ->
  ghost i = remembered (run i).
Proof.
  intros E T. induction i; [exact E|].
  rewrite T. exact (@memory_is_reference pad admits _ (events i) _ _ (all_safe (reachable_at i)) (Legal i) IHi).
Qed.

Lemma stable_or_descends i j :
  after_last times <= i -> i <= j ->
  run j = run i \/ rank pad (run j) < rank pad (run i).
Proof.
  intros B L. induction L; [auto|].
  pose proof (Legal m) as D.
  destruct (events m) as [|h|b] eqn:E.
  - cbn [scheduled] in D. now rewrite D.
  - pose proof (@arrival_before times m (@Limited m h E)). lia.
  - pose proof (@spoken_descent pad admits _ _ b (all_safe (reachable_at m)) D) as V.
    right. destruct IHL as [K|K]; [rewrite K in V|]; lia.
Qed.

Lemma enabled_verdict i :
  pending (run i) <> [] -> enabled admits (admits (run i)) (run i).
Proof.
  intros N. split; [assumption|]. split; [auto|]. intros R.
  destruct (wider (question (run i))) eqn:W; [auto|].
  pose proof (@Single_fits _ (all_safe (reachable_at i)) N W). congruence.
Qed.

Lemma next_descent i :
  after_last times <= i -> pending (run i) <> [] ->
  exists j, i <= j /\ rank pad (run j) < rank pad (run i).
Proof.
  intros B N.
  assert (Fair : weak_fair admits run events (admits (run i)))
    by (destruct (admits (run i)); assumption).
  destruct (Fair i) as [j [L A]].
  destruct (@stable_or_descends i j B L) as [E|D]; [|eauto].
  destruct A as [Q|R].
  - exfalso. apply Q. rewrite E. now apply enabled_verdict.
  - pose proof (Legal j) as U. rewrite R in U.
    pose proof (@spoken_descent pad admits _ _ (admits (run i)) (all_safe (reachable_at j)) U) as D.
    exists (S j). rewrite E in D. split; [lia|exact D].
Qed.

Theorem drains :
  exists i, forall j, i <= j -> pending (run j) = [].
Proof.
  assert (D : forall n i, after_last times <= i -> rank pad (run i) = n ->
              exists k, after_last times <= k /\ pending (run k) = []).
  { intro n. induction n using lt_wf_ind. intros i B E.
    destruct (pending (run i)) eqn:P; [eauto|].
    destruct (@next_descent i B ltac:(rewrite P; discriminate)) as [j [L V]].
    exact (H _ ltac:(rewrite <- E; exact V) j ltac:(lia) eq_refl). }
  destruct (D _ (after_last times) (Nat.le_refl _) eq_refl) as [k [L P]].
  exists k. intros j K. destruct (@stable_or_descends k j L K) as [E|D0]; [now rewrite E|].
  unfold rank, amount in D0. rewrite P in D0.
  destruct (next (remembered (run k))); cbn in D0; try rewrite firstn_nil in D0; cbn in D0; lia.
Qed.
End Drain.

(** Instantiate the fixed lane from the original model. Item indices
    start at [position] and traverse all exposed spans in order.
    No uniformity or monotonicity of item weights is required. *)
Fixpoint cost (weight : nat -> nat) first n :=
  match n with
  | 0 => 0
  | S k => weight first + cost weight (S first) k
  end.

Definition within_capacity weight capacity s :=
  cost weight (position s) (amount 0 s) <=? capacity.

Lemma one_or_less pad s :
  safe pad s -> pending s <> [] -> wider (question s) = false ->
  amount 0 s <= 1.
Proof.
  intros [[[O _] _] _] N W. unfold amount, question in *.
  destruct (pending s) as [|h rest]; [contradiction|].
  pose proof (@valid_units h rest _ (next_positive O)) as U.
  pose proof (breadth_exact (offer (next (remembered s)) (h :: rest))) as B.
  rewrite W in B. assert (K : units (offer (next (remembered s)) (h :: rest)) = 1)
    by (destruct B as [_ B]; destruct (le_dec 2 (units (offer (next (remembered s)) (h :: rest))));
        [exfalso; specialize (B (or_introl l)); discriminate|lia]).
  rewrite (proj1 (@shown_single _ _ _ K)). cbn [mass].
  destruct B as [_ B]. destruct (le_dec 2 (head_items (offer (next (remembered s)) (h :: rest)))).
  - specialize (B (or_intror (conj K l))). discriminate.
  - lia.
Qed.

Theorem capacity_drains weight capacity run events times :
  (forall i, weight i <= capacity) ->
  history 0 (run 0) ->
  (forall i, scheduled 0 (within_capacity weight capacity)
       (run i) (events i) (run (S i))) ->
  (forall i h, events i = Append h -> In i times) ->
  weak_fair (within_capacity weight capacity) run events true ->
  weak_fair (within_capacity weight capacity) run events false ->
  exists i, forall j, i <= j -> pending (run j) = [].
Proof.
  intros W I L A Y R. refine (@drains 0 _ run events times I L A _ Y R).
  intros s H N B. unfold within_capacity. apply Nat.leb_le.
  pose proof (one_or_less H N B) as K. specialize (W (position s)).
  destruct (amount 0 s) as [|[|n]]; cbn; lia.
Qed.

(** Concrete positive and negative controls. The first two refusals
    reach both levels. After two items are committed, the remainder
    still exceeds capacity. Matching on remaining alone or forgetting
    the whole stack would both lose that boundary. *)
Definition example_start := State [5;2] empty 0 [].
Definition two_levels := reject 0 (reject 0 example_start).
Definition partly_paid := accept 0 two_levels.
Definition small_lane := within_capacity (fun _ => 1) 2.

Theorem reaches_both_levels :
  history 0 two_levels /\
  unit_ranges (remembered two_levels) = [Range 1 1; Range 2 2] /\
  item_ranges (remembered two_levels) = [Range 5 5] /\
  scheduled 0 small_lane example_start (Speak false) (reject 0 example_start) /\
  scheduled 0 small_lane (reject 0 example_start) (Speak false) two_levels /\
  scheduled 0 small_lane two_levels (Speak true) partly_paid.
Proof.
  split.
  - apply (@Next 0 (reject 0 example_start)); [|apply Refuse; [discriminate|reflexivity]].
    apply (@Next 0 example_start); [apply Initial; repeat constructor|apply Refuse; [discriminate|reflexivity]].
  - vm_compute. intuition discriminate.
Qed.

Theorem remembered_tail :
  history 0 partly_paid /\
  head_items (question partly_paid) = 3 /\
  In (Range 5 3) (item_ranges (remembered partly_paid)) /\
  next (remembered (reject 0 partly_paid)) = Items 1 /\
  In (Range 1 1) (unit_ranges (remembered partly_paid)) /\
  units (offer (next empty) (pending partly_paid)) > 1.
Proof.
  split.
  - eapply Next; [exact (proj1 reaches_both_levels)|apply Answer; discriminate].
  - vm_compute. intuition (discriminate || lia).
Qed.

Theorem sparse_spans :
  let first := State [1;0] empty 0 [] in
  let second := reject 1 first in
  history 1 second /\ amount 0 first = amount 0 second /\ amount 1 second < amount 1 first.
Proof.
  split.
  - apply (@Next 1 (State [1;0] empty 0 [])); [apply Initial; repeat constructor|apply Refuse; [discriminate|reflexivity]].
  - vm_compute. split; [reflexivity|lia].
Qed.

(** Replay each former mutant against the original weights. Keep the
    immediate width separate from the saved memory. A refusal halves
    the offer now, while silence consults memory at the next pulse. *)
Inductive change := Correct | Forget | Lose_on_commit | By_remaining | Cut_silence.
Record replay := Replay
  { data : snapshot
  ; reference : memory
  ; issued : width
  ; last : option event
  }.
Definition start xs := Replay (State xs empty 0 []) empty All None.
Definition request r := offer (issued r) (pending (data r)).
Definition sent r := mass 0 (shown (issued r) (pending (data r))).
Definition fits_lane weight cap r :=
  cost weight (position (data r)) (sent r) <=? cap.

Definition flawed_push c level n :=
  match c, level with
  | By_remaining, e :: _ =>
      if remaining e =? n then level else push level n
  | _, _ => push level n
  end.

Definition altered_refusal c m w q :=
  match c with
  | Forget => m
  | _ =>
      Memory
        (match w with
         | Items _ => unit_ranges m
         | _ => flawed_push c (unit_ranges m) (units q)
         end)
        (if units q =? 1 then flawed_push c (item_ranges m) (head_items q)
         else item_ranges m)
  end.

Definition add_once pos n seen :=
  if existsb (fun p => (fst p =? pos) && (snd p =? n)) seen
  then seen else (pos,n) :: seen.

Definition enact c r ev :=
  let s := data r in
  let w := issued r in
  let m := remembered s in
  let g := reference r in
  let xs := pending s in
  let p := position s in
  let f := refusals s in
  match ev with
  | Append h => Replay (arrive s h) g w (Some ev)
  | Speak true =>
      let paid := bill w xs in
      let k := match c with Lose_on_commit => empty | _ => committed m paid end in
      Replay (State (drop_paid xs paid) k (p + sent r) f)
             (reference_commit g paid) (next k) (Some ev)
  | Speak false =>
      let k := altered_refusal c m w (request r) in
      Replay (State xs k p (add_once p (sent r) f))
             (reference_push g w (request r))
             (match c with Forget => next m | _ => smaller (request r) end) (Some ev)
  | Silence =>
      match c with
      | Cut_silence =>
          if wider (request r) then
            Replay (State xs (refused m w (request r)) p f) g (smaller (request r)) (Some ev)
          else Replay s g (next m) (Some ev)
      | _ => Replay s g (next m) (Some ev)
      end
  end.

Definition permitted weight cap r ev :=
  match ev with
  | Append n => 0 < n
  | Silence => pending (data r) <> []
  | Speak yes =>
      pending (data r) <> [] /\ fits_lane weight cap r = yes /\
      (yes = false -> wider (request r) = true)
  end.

Fixpoint follows c weight cap r steps :=
  match steps with
  | [] => True
  | ev :: rest => permitted weight cap r ev /\
      follows c weight cap (enact c r ev) rest
  end.

Definition run_steps c r steps := fold_left (enact c) steps r.
Definition backlog_a := start [3;1;2;1].
Definition backlog_b := start [1;1;1;1;1;1;1;1].
Definition backlog_c := start [5;2].
Definition heavy i := if i =? 0 then 2 else 1.
Definition plain (_ : nat) := 1.
Definition refusal := Speak false.
Definition payment := Speak true.

Theorem item_and_unit_paths :
  let a := [refusal;refusal;refusal] in
  let b := [refusal;refusal] in
  follows Correct heavy 2 backlog_a a /\
  issued (run_steps Correct backlog_a a) = Items 1 /\
  follows Correct plain 2 backlog_b b /\
  unit_ranges (remembered (data (run_steps Correct backlog_b b))) =
    [Range 4 4; Range 8 8].
Proof. vm_compute. intuition discriminate. Qed.

Theorem silence_and_release_witnesses :
  let rest := enact Cut_silence backlog_a Silence in
  let path := [refusal;refusal;refusal;payment] in
  let lost := run_steps Lose_on_commit backlog_a path in
  permitted heavy 2 backlog_a Silence /\
  position (data rest) = position (data backlog_a) /\
  pending (data rest) = pending (data backlog_a) /\
  refusals (data rest) = refusals (data backlog_a) /\
  issued rest = Units 2 /\ issued rest <> issued backlog_a /\
  remembered (data rest) <> remembered (data backlog_a) /\
  follows Lose_on_commit heavy 2 backlog_a path /\
  In (Range 1 1) (unit_ranges (reference lost)) /\ units (request lost) > 1.
Proof. vm_compute. intuition (discriminate || lia). Qed.

Definition c_prefix := [Append 2;refusal;refusal;payment;payment].
Definition c_tail := run_steps By_remaining backlog_c c_prefix.
Definition c_half := enact By_remaining c_tail refusal.
Definition c_again := enact By_remaining c_half Silence.

Theorem nonempty_tail_must_push :
  follows By_remaining plain 3 backlog_c (c_prefix ++ [refusal; Silence]) /\
  unit_ranges (remembered (data c_tail)) = [Range 3 2] /\
  position (data c_tail) = 5 /\ sent c_tail = 4 /\
  issued c_half = Units 1 /\ issued c_again = Units 2 /\
  unit_ranges (reference c_again) = [Range 2 2; Range 3 2] /\
  In (position (data c_again), sent c_again) (refusals (data c_again)) /\
  issued (run_steps Correct backlog_c (c_prefix ++ [refusal; Silence])) = Units 1.
Proof. vm_compute. intuition (discriminate || lia). Qed.

(** A two-state cycle must change the state even on the silence edge.
    Answer is disabled at every wide phase, and Refuse actually occurs
    there. Alternating states therefore satisfy both weak fairness rules. *)
Definition fair_loop weight cap (r : nat -> replay) (ev : nat -> event) b :=
  forall i, exists j, i <= j /\
    (~ permitted weight cap (r j) (Speak b) \/
        (ev j = Speak b /\ r j <> r (S j))).

Definition stuck_run c weight cap r ev :=
  (forall i, permitted weight cap (r i) (ev i) /\
        enact c (r i) (ev i) = r (S i) /\ r i <> r (S i) /\
        pending (data (r i)) <> []) /\
  fair_loop weight cap r ev true /\ fair_loop weight cap r ev false /\
  ~ (exists i, forall j, i <= j -> pending (data (r j)) = []).

Lemma alternating c weight cap wide narrow :
  permitted weight cap wide refusal -> permitted weight cap narrow Silence ->
  enact c wide refusal = narrow -> enact c narrow Silence = wide ->
  wide <> narrow ->
  exists r ev, r 0 = wide /\ stuck_run c weight cap r ev.
Proof.
  intros R S1 F B N.
  set (r := fun i => if Nat.even i then wide else narrow).
  set (ev := fun i => if Nat.even i then refusal else Silence).
  assert (NextParity : forall i, Nat.even (S i) = negb (Nat.even i)).
  { intro i. rewrite Nat.even_succ. apply Nat.negb_even. }
  assert (Visit : forall i, exists j, i <= j /\ r j = wide /\ r (S j) = narrow /\ ev j = refusal).
  { intro i. unfold r, ev. destruct (Nat.even i) eqn:E.
    - exists i. rewrite NextParity, E. auto.
    - exists (S i). rewrite !NextParity, E. cbn. auto. }
  assert (D : forall i, permitted weight cap (r i) (ev i) /\
        enact c (r i) (ev i) = r (S i) /\ r i <> r (S i) /\
        pending (data (r i)) <> []).
  { intro i. unfold r, ev. rewrite NextParity. destruct (Nat.even i); cbn [negb].
    - split; [exact R|]. split; [exact F|]. split; [exact N|exact (proj1 R)].
    - split; [exact S1|]. split; [exact B|]. split; [congruence|exact S1]. }
  exists r,ev. split; [reflexivity|]. split; [exact D|]. split.
  - intro i. destruct (Visit i) as [j [L [J _]]]. exists j. split; [auto|].
    left. rewrite J. intros [_ [Y _]]. destruct R as [_ [X _]]. congruence.
  - split.
    + intro i. destruct (Visit i) as [j [L [J [K E]]]]. exists j.
      split; [auto|]. right. rewrite J,K,E. auto.
    + intros [i A]. apply (proj2 (proj2 (proj2 (D i)))). apply A. auto.
Qed.

Theorem wrong_push_never_drains :
  exists r ev, r 0 = c_again /\ stuck_run By_remaining plain 3 r ev.
Proof.
  apply (@alternating By_remaining plain 3 c_again c_half);
    vm_compute; intuition (discriminate || lia).
Qed.

Definition forgotten := enact Forget backlog_a refusal.
Definition forgotten_rest := enact Forget forgotten Silence.

Theorem no_carry_never_drains :
  follows Forget heavy 2 backlog_a [refusal; Silence] /\
  exists r ev, r 0 = forgotten_rest /\ stuck_run Forget heavy 2 r ev.
Proof.
  split; [vm_compute; intuition discriminate|].
  apply (@alternating Forget heavy 2 forgotten_rest forgotten);
    vm_compute; intuition (discriminate || lia).
Qed.
