(** Reverse a finite sequence of observed changes from a certified end
    count. The display sorts by time, then revision. Its reverse must be
    nonincreasing in revision and every row must have a usable date. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

Record change := {
  revision : nat;
  placed : bool;
  added : nat;
  removed : nat
}.

Definition before_count cap after row :=
  if (added row <=? after) && (after <=? cap) then
    let kept := after - added row in
    if removed row <=? cap - kept then Some (kept + removed row)
    else None
  else None.

Definition transition cap before row after :=
  before <= cap /\ after <= cap /\ removed row <= before /\
  after = before - removed row + added row.

Theorem before_iff cap after row before :
  before_count cap after row = Some before <->
  transition cap before row after.
Proof.
  unfold before_count, transition.
  destruct (Nat.leb_spec0 (added row) after), (Nat.leb_spec0 after cap); cbn [andb].
  - destruct (Nat.leb_spec0 (removed row) (cap - (after - added row))).
    + split; [intro E; inversion E; lia | intro; f_equal; lia].
    + split; [discriminate|lia].
  - split; [discriminate|lia].
  - split; [discriminate|lia].
  - split; [discriminate|lia].
Qed.

Theorem no_wrap cap after row prior :
  before_count cap after row = Some prior ->
  added row <= after /\ after - added row + removed row <= cap.
Proof. rewrite before_iff. unfold transition. lia. Qed.

(** [rows] is newest first. [posts] is oldest first. Each element is
    the count immediately after the corresponding change. *)
Inductive history (cap : nat) : nat -> nat -> list change -> nat -> list nat -> Prop :=
| Empty : forall ceiling total, total <= cap -> history cap ceiling total [] total []
| Latest : forall ceiling total row older opening prior posts,
    placed row = true -> revision row <= ceiling ->
    transition cap prior row total ->
    history cap (revision row) prior older opening posts ->
    history cap ceiling total (row :: older) opening (posts ++ [total]).

Fixpoint collect (cap ceiling total : nat) rows acc :=
  match rows with
  | [] => if total <=? cap then Some (total, acc) else None
  | row :: older =>
    if placed row && (revision row <=? ceiling) then
      match before_count cap total row with
      | None => None
      | Some prior => collect cap (revision row) prior older (total :: acc)
      end
    else None
  end.

Theorem collect_sound cap rows ceiling total acc opening values :
  collect cap ceiling total rows acc = Some (opening, values) ->
  exists posts, history cap ceiling total rows opening posts /\ values = posts ++ acc.
Proof.
  revert ceiling total acc. induction rows as [|row older IH]; intros ceiling total acc E.
  - cbn in E. destruct (total <=? cap) eqn:B; [|discriminate].
    apply Nat.leb_le in B. inversion E; subst. exists []; split; [constructor|]; auto.
  - cbn [collect] in E.
    destruct (placed row && (revision row <=? ceiling)) eqn:B; [|discriminate].
    apply andb_true_iff in B as [P R]. apply Nat.leb_le in R.
    destruct (before_count cap total row) as [prior|] eqn:T; [|discriminate].
    apply before_iff in T. destruct (IH _ _ _ E) as [posts [H K]].
    exists (posts ++ [total]). split; [econstructor; eauto|].
    now rewrite <- app_assoc.
Qed.

Theorem collect_complete cap rows ceiling total posts opening :
  history cap ceiling total rows opening posts ->
  forall acc, collect cap ceiling total rows acc = Some (opening, posts ++ acc).
Proof.
  intro H. induction H as [ceiling total B|ceiling total row older opening prior posts P R T L IH];
    intro acc; cbn [collect].
  - now rewrite (proj2 (Nat.leb_le total cap) B).
  - rewrite P, (proj2 (Nat.leb_le _ _) R), (proj2 (before_iff _ _ _ _) T).
    rewrite <- app_assoc. apply IH.
Qed.

Definition reconstruct cap total rows := collect cap cap total rows [].

Theorem reconstruct_iff cap total rows opening posts :
  reconstruct cap total rows = Some (opening, posts) <->
  history cap cap total rows opening posts.
Proof.
  unfold reconstruct. split; intro H.
  - apply collect_sound in H as [values [G K]]. now rewrite K, app_nil_r.
  - now rewrite (collect_complete _ _ _ _ _ _ H []), app_nil_r.
Qed.

Theorem deterministic cap total rows a b xs ys :
  history cap cap total rows a xs -> history cap cap total rows b ys ->
  a = b /\ xs = ys.
Proof. rewrite <- !reconstruct_iff. intros E F. rewrite E in F. inversion F. auto. Qed.

Theorem all_bounded cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  opening <= cap /\ total <= cap /\ Forall (fun n => n <= cap) posts.
Proof.
  intro H. induction H; [auto|]. unfold transition in *.
  rewrite Forall_app. repeat split; intuition auto.
Qed.

Theorem one_count_per_row cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  length rows = length posts /\ Forall (fun r => placed r = true) rows.
Proof.
  intro H. induction H; [auto|]. rewrite length_app. cbn. split; [lia|].
  constructor; intuition.
Qed.

Theorem endpoint cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  last posts opening = total.
Proof.
  intro H. inversion H; subst; [reflexivity|].
  match goal with |- last (?xs ++ _) _ = _ => clear; induction xs as [|h t IH] end.
  - reflexivity.
  - destruct t; [reflexivity|exact IH].
Qed.

Fixpoint sum_by (f : change -> nat) rows :=
  match rows with [] => 0 | row :: more => f row + sum_by f more end.

Theorem conservation cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  opening + sum_by added rows = total + sum_by removed rows.
Proof. intro H. induction H; cbn; unfold transition in *; lia. Qed.

Theorem ordered cap ceiling total rows opening posts :
  history cap ceiling total rows opening posts ->
  Forall (fun r => revision r <= ceiling) rows.
Proof.
  intro H. induction H; constructor; [assumption|].
  eapply Forall_impl; [|eassumption]. cbn. intros. lia.
Qed.

Theorem rollback_denied cap total row previous rest :
  revision row < revision previous ->
  reconstruct cap total (row :: previous :: rest) = None.
Proof.
  intro R. destruct (reconstruct _ _ _) as [[opening posts]|] eqn:E; [|reflexivity].
  apply reconstruct_iff in E. inversion E; subst.
  match goal with H : history _ _ _ (previous :: _) _ _ |- _ =>
    apply ordered in H; inversion H; lia end.
Qed.

Theorem same_time_order :
  reconstruct 9 0 [Build_change 2 true 0 1; Build_change 1 true 1 0] =
  Some (0, [1;0]).
Proof. reflexivity. Qed.

Theorem missing_middle :
  reconstruct 9 3 [Build_change 3 true 1 0; Build_change 2 false 1 0;
                   Build_change 1 true 1 0] = None.
Proof. reflexivity. Qed.

Module Window.
(** The database and the Keeper log emit a contiguous sequence, although
    the snapshot revision need not advance at every step. An unreported
    private or administrative change still occupies its sequence number. *)

Record entry := {
  number : nat;
  linked : bool;
  delta : change
}.

Record state := {
  head : nat;
  ceiling : nat;
  count : nat
}.

Definition back cap s item :=
  match head s with
  | 0 => None
  | S previous =>
    if linked item && (number item =? head s) && placed (delta item)
        && (revision (delta item) <=? ceiling s) then
      match before_count cap (count s) (delta item) with
      | None => None
      | Some prior => Some (Build_state previous (revision (delta item)) prior)
      end
    else None
  end.

Fixpoint rewind cap s rows :=
  match rows with
  | [] => if count s <=? cap then Some s else None
  | row :: rest =>
    match back cap s row with
    | None => None
    | Some prior => rewind cap prior rest
    end
  end.

(** [future] consists of entries strictly after the window. Both lists
    start with their newest entry. The caller establishes the cut and
    compares the emitted deltas with the selected rows. *)
Definition end_total cap anchor covered s future selected :=
  if anchor && covered then
    match rewind cap s future with
    | None => None
    | Some at_end =>
      match rewind cap at_end selected with
      | None => None
      | Some _ => Some (count at_end)
      end
    end
  else None.

Inductive chain (cap : nat) : state -> list entry -> state -> Prop :=
| Base : forall s, count s <= cap -> chain cap s [] s
| Link : forall s x rows next initial,
    linked x = true -> number x = head s -> head s = S (head next) ->
    placed (delta x) = true -> revision (delta x) <= ceiling s ->
    ceiling next = revision (delta x) ->
    transition cap (count next) (delta x) (count s) ->
    chain cap next rows initial -> chain cap s (x :: rows) initial.

Theorem back_iff cap s x next :
  back cap s x = Some next <->
  linked x = true /\ number x = head s /\ head s = S (head next) /\
  placed (delta x) = true /\ revision (delta x) <= ceiling s /\
  ceiling next = revision (delta x) /\
  transition cap (count next) (delta x) (count s).
Proof.
  destruct s as [[|h] r n], next as [h' r' n']; cbn [back head ceiling count].
  - split; [discriminate|intros [_ [_ [E _]]]; discriminate].
  - rewrite <- Nat.eqb_eq, <- Nat.leb_le, <- before_iff.
    destruct (linked x), (number x =? S h), (placed (delta x)),
      (revision (delta x) <=? r); cbn [andb]; try (split; [discriminate|intuition discriminate]).
    destruct (before_count cap n (delta x)) as [v|]; intuition congruence.
Qed.

Theorem rewind_iff cap rows s initial :
  rewind cap s rows = Some initial <-> chain cap s rows initial.
Proof.
  revert s. induction rows as [|x rest IH]; intros s; cbn [rewind].
  - split.
    + destruct (Nat.leb_spec0 (count s) cap); [intro E; inversion E; subst; constructor; auto|discriminate].
    + intro C. inversion C; subst. destruct (Nat.leb_spec0 (count initial) cap); congruence || lia.
  - split.
    + destruct (back cap s x) as [prev|] eqn:B; [|discriminate].
      rewrite back_iff in B. rewrite IH. intro C. destruct B as [? [? [? [? [? [? ?]]]]]].
      econstructor; eauto.
    + intro C. inversion C; subst.
      match goal with H : chain _ ?prev _ _ |- _ =>
        assert (B : back cap s x = Some prev) by (apply back_iff; auto 8);
        rewrite B, IH; exact H end.
Qed.

Theorem cut_iff cap anchor covered s future selected total :
  end_total cap anchor covered s future selected = Some total <->
  anchor = true /\ covered = true /\
  exists at_end initial, chain cap s future at_end /\
    chain cap at_end selected initial /\ count at_end = total.
Proof.
  unfold end_total. split.
  - destruct (anchor && covered) eqn:G; [|discriminate].
    destruct (rewind cap s future) as [at_end|] eqn:F; [|discriminate].
    destruct (rewind cap at_end selected) as [initial|] eqn:W; [|discriminate].
    apply andb_true_iff in G. apply rewind_iff in F. apply rewind_iff in W.
    intro E. inversion E. intuition eauto.
  - intros [-> [-> [at_end [initial [F [W <-]]]]]].
    apply rewind_iff in F. apply rewind_iff in W. now rewrite F, W.
Qed.

Theorem chain_bound cap s rows initial :
  chain cap s rows initial ->
  count s <= cap /\ count initial <= cap /\ ceiling initial <= ceiling s.
Proof. intro C. induction C; unfold transition in *; lia. Qed.

Theorem exact_span cap s rows initial :
  chain cap s rows initial ->
  head s = length rows + head initial /\ Forall (fun x => linked x = true) rows.
Proof. intro C. induction C; cbn; [auto|]. split; [lia|constructor; intuition]. Qed.

Theorem contiguous cap s rows initial :
  chain cap s rows initial ->
  forall i x, nth_error rows i = Some x -> number x + i = head s.
Proof.
  intro C. induction C; intros [|i] y E; cbn in E; try discriminate.
  - inversion E; subst. lia.
  - specialize (IHC _ _ E). lia.
Qed.

Theorem joined cap s a mid b initial :
  chain cap s a mid -> chain cap mid b initial -> chain cap s (a ++ b) initial.
Proof. intros A B. induction A; cbn; eauto using chain. Qed.

Theorem projected cap s rows initial :
  chain cap s rows initial ->
  exists posts, history cap (ceiling s) (count s) (map delta rows) (count initial) posts.
Proof.
  intro C. induction C.
  - exists []. constructor. assumption.
  - destruct IHC as [posts P]. exists (posts ++ [count s]).
    cbn. econstructor; try eassumption. congruence.
Qed.

Theorem exact_endpoint cap s future selected total :
  end_total cap true true s future selected = Some total ->
  exists prior,
    prior + sum_by added (map delta selected) =
      total + sum_by removed (map delta selected) /\
    total + sum_by added (map delta future) =
      count s + sum_by removed (map delta future).
Proof.
  rewrite cut_iff. intros [_ [_ [edge [initial [F [W <-]]]]]].
  destruct (projected _ _ _ _ F) as [newer H].
  destruct (projected _ _ _ _ W) as [older K].
  eexists. split; eapply conservation; eassumption.
Qed.

Theorem missing_evidence cap s future rows :
  end_total cap false true s future rows = None /\
  end_total cap true false s future rows = None.
Proof. auto. Qed.

Theorem no_gap cap s future selected i x :
  nth_error (future ++ selected) i = Some x ->
  number x + i <> head s ->
  end_total cap true true s future selected = None.
Proof.
  intros H G. destruct (end_total _ _ _ _ _ _) eqn:E; [|reflexivity].
  apply cut_iff in E as [_ [_ [edge [initial [F [W K]]]]]].
  exact (False_rect _ (G (contiguous _ _ _ _ (joined _ _ _ _ _ _ F W) i x H))).
Qed.

Theorem cut_unique cap s future selected edge initial :
  chain cap s future edge -> chain cap edge selected initial ->
  end_total cap true true s future selected = Some (count edge).
Proof. intros. rewrite cut_iff. eauto 8. Qed.
End Window.

Module World.
(** Classify one fact event by the change it actually makes to the active
    public inventory. Auxiliary rows occupy a sequence without affecting
    that inventory. A visibility crossing is not a public delta. *)
Inductive visibility := Absent | Private | Active | Retired.
Inductive operation := Insert | Update | Retract | Hidden | Auxiliary | Unresolved.

Definition stock v :=
  match v with Active => 1 | Absent | Private | Retired => 0 end.

Definition contribution op old new : option (nat * nat) :=
  match op, old, new with
  | Insert, Absent, Active => Some (1, 0)
  | Update, Active, Active => Some (0, 0)
  | Retract, Active, Retired => Some (0, 1)
  | Hidden, Absent, Private | Hidden, Private, Private
  | Auxiliary, Absent, Absent => Some (0, 0)
  | _, _, _ => None
  end.

Inductive accounted : operation -> visibility -> visibility -> nat -> nat -> Prop :=
| New : accounted Insert Absent Active 1 0
| Edit : accounted Update Active Active 0 0
| Retire : accounted Retract Active Retired 0 1
| Local : accounted Hidden Absent Private 0 0
| Still_local : accounted Hidden Private Private 0 0
| Other : accounted Auxiliary Absent Absent 0 0.

Theorem contribution_iff op old new a r :
  contribution op old new = Some (a, r) <-> accounted op old new a r.
Proof.
  split.
  - destruct op, old, new; cbn; try discriminate; intro H; inversion H; constructor.
  - intro H. now inversion H.
Qed.

Theorem public_stock op old new a r :
  contribution op old new = Some (a, r) ->
  r <= stock old /\ stock old + a = stock new + r.
Proof. rewrite contribution_iff. intro H. inversion H; cbn; lia. Qed.

Theorem lifted_transition op old new a r cap others n placed :
  contribution op old new = Some (a, r) ->
  others + stock old <= cap -> others + stock new <= cap ->
  before_count cap (others + stock new) (Build_change n placed a r) =
    Some (others + stock old).
Proof.
  intro H. apply public_stock in H. rewrite before_iff.
  unfold transition; cbn. lia.
Qed.

Theorem hidden_neutral old new a r :
  contribution Hidden old new = Some (a, r) ->
  a = 0 /\ r = 0 /\ stock old = 0 /\ stock new = 0.
Proof. rewrite contribution_iff. intro H. inversion H; auto. Qed.

Theorem changed_visibility op :
  contribution op Active Private = None /\
  contribution op Private Active = None /\
  contribution op Private Retired = None /\
  contribution op Retired Private = None.
Proof. destruct op; repeat split. Qed.

Theorem missing_version op new :
  (op = Update \/ op = Retract) -> contribution op Absent new = None.
Proof. intros [->| ->]; reflexivity. Qed.

Theorem unknown_denied old new : contribution Unresolved old new = None.
Proof. reflexivity. Qed.
End World.

Module Hour.

(** Compare with the predecessor of the observed number so that even
    the maximum native integer can be observed without incrementing it. *)
Definition next previous observed :=
  match observed with 0 => false | S p => previous =? p end.

Theorem next_iff p n : next p n = true <-> n = S p.
Proof. destruct n; cbn; [intuition discriminate|rewrite Nat.eqb_eq; intuition congruence]. Qed.

Record edge := {
  serial : nat;
  version : nat;
  base_matches : bool;
  unchanged : bool
}.

Definition follows seq rev e :=
  next seq (serial e) && negb (rev =? 0) && base_matches e &&
  (if unchanged e then rev =? version e else next rev (version e)).

Theorem follows_iff seq rev e :
  follows seq rev e = true <->
  serial e = S seq /\ rev <> 0 /\ base_matches e = true /\
  ((unchanged e = true /\ version e = rev) \/
   (unchanged e = false /\ version e = S rev)).
Proof.
  unfold follows. rewrite !andb_true_iff, negb_true_iff, Nat.eqb_neq, next_iff.
  destruct (unchanged e); [rewrite Nat.eqb_eq|rewrite next_iff]; intuition congruence.
Qed.

Inductive attachment := Extend | Genesis | Cut.

(** A Started line is a predecessor at sequence zero. A legacy log
    without that header can start from zero only at its first rewrite.
    Adoption and compaction establish a new, unknown opening stock. *)
Definition attach (prior : option (nat * nat)) (reset : bool) e :=
  if reset then Cut else
  match prior with
  | Some (s, r) => if follows s r e then Extend else Cut
  | None => if (serial e =? 1) && (version e =? 1) && negb (unchanged e)
            then Genesis else Cut
  end.

Theorem extend_iff prior reset e :
  attach prior reset e = Extend <->
  reset = false /\ exists s r, prior = Some (s, r) /\ follows s r e = true.
Proof.
  destruct reset; [cbn; intuition discriminate|].
  destruct prior as [[s r]|]; cbn [attach].
  - destruct (follows s r e) eqn:F.
    + split; [intros; split; [auto|eauto]|auto].
    + split; [discriminate|intros [_ [? [? [E H]]]]; inversion E; subst; congruence].
  - destruct (_ && _); split; try discriminate; intros [_ [? [? [E _]]]]; discriminate.
Qed.

Theorem genesis_iff prior reset e :
  attach prior reset e = Genesis <->
  reset = false /\ prior = None /\ serial e = 1 /\ version e = 1 /\ unchanged e = false.
Proof.
  destruct reset; [cbn; intuition discriminate|].
  destruct prior as [[s r]|]; cbn [attach].
  - destruct (follows s r e); intuition discriminate.
  - destruct (_ && _) eqn:E.
    + rewrite !andb_true_iff, !Nat.eqb_eq, negb_true_iff in E. intuition.
    + split; [discriminate|]. intros [_ [_ [S [V U]]]]. rewrite S, V, U in E. discriminate.
Qed.

Theorem no_bridge s r reset e :
  base_matches e = false \/ serial e <> S s \/ version e < r ->
  attach (Some (s,r)) reset e = Cut.
Proof.
  intro gap. destruct reset; [reflexivity|].
  cbn [attach]. destruct (follows s r e) eqn:F; [|reflexivity].
  apply follows_iff in F. intuition (congruence || lia).
Qed.

Inductive observation :=
| Exact | Preceding | Different (seen : nat) | Missing | Invalid.
Inductive plan := Snapshot | Apply_tail | Inspect_successor | From_zero | Uncertain.

(** An unequal file is never itself evidence about a previous stock.
    Inspect_successor requires independent evidence from the next line.
    Never mask a conflicting base during the publication interval. *)
Definition choose (empty_opening : bool) named file :=
  match file with
  | Exact => Snapshot
  | Preceding => Apply_tail
  | Different seen =>
    if named <=? seen then
      if empty_opening then From_zero
      else if next named seen then Inspect_successor else Uncertain
    else Uncertain
  | Missing => if empty_opening then From_zero else Uncertain
  | Invalid => Uncertain
  end.

Theorem snapshot_iff b n file : choose b n file = Snapshot <-> file = Exact.
Proof.
  destruct file, b; cbn [choose]; repeat (destruct (_ <=? _) || destruct (next _ _));
    intuition discriminate.
Qed.

Theorem apply_iff b n file : choose b n file = Apply_tail <-> file = Preceding.
Proof.
  destruct file, b; cbn [choose]; repeat (destruct (_ <=? _) || destruct (next _ _));
    intuition discriminate.
Qed.

Theorem zero_iff b n file :
  choose b n file = From_zero <->
  b = true /\ (file = Missing \/ exists r, file = Different r /\ n <= r).
Proof.
  destruct file as [| |r| |], b; cbn [choose];
    try (split; [discriminate|intros [E [F|[? [G _]]]]; discriminate]);
    try solve [intuition eauto].
  - destruct (Nat.leb_spec0 n r).
    + split; [intros; split; [auto|right; eauto]|auto].
    + split; [discriminate|intros [_ [E|[r' [E L]]]]; inversion E; subst; lia].
  - destruct (n <=? r), (next n r); intuition discriminate.
Qed.

Theorem inspect_iff b n file :
  choose b n file = Inspect_successor <-> b = false /\ file = Different (S n).
Proof.
  destruct file as [| |r| |], b; cbn [choose]; try solve [intuition discriminate].
  - destruct (n <=? r); intuition discriminate.
  - destruct (Nat.leb_spec0 n r).
    + destruct (next n r) eqn:N.
      * apply next_iff in N. subst. intuition.
      * split; [discriminate|intros [_ E]]. injection E as E.
        apply (proj2 (next_iff _ _)) in E. congruence.
    + split; [discriminate|intros [_ E]]. injection E as E. lia.
Qed.

Theorem earlier_conflict b n r : r < n -> choose b n (Different r) = Uncertain.
Proof. intro L. cbn [choose]. destruct (Nat.leb_spec0 n r); [lia|reflexivity]. Qed.

Theorem gap_mutant :
  let x := {|serial := 3; version := 4; base_matches := false; unchanged := false|} in
  next 2 (serial x) = true /\ attach (Some (2,3)) false x = Cut.
Proof. split; reflexivity. Qed.
End Hour.

Module Projection.

Definition after_count cap before row :=
  before_count cap before
    {| revision := revision row; placed := placed row;
       added := removed row; removed := added row |}.

Theorem after_iff cap before row after :
  after_count cap before row = Some after <-> transition cap before row after.
Proof. unfold after_count. rewrite before_iff. unfold transition. cbn. lia. Qed.

Theorem inverse cap before row after :
  after_count cap before row = Some after <-> before_count cap after row = Some before.
Proof. now rewrite after_iff, before_iff. Qed.

(** A later snapshot can close a suffix with no known opening only if
    an independently observed immediate successor links it to the cut. *)
Definition successor prior (file : Hour.observation) reset e :=
  match file, Hour.attach (Some prior) reset e with
  | Hour.Exact, Hour.Extend => true
  | _, _ => false
  end.

Theorem successor_iff s r file reset e :
  successor (s,r) file reset e = true <->
  file = Hour.Exact /\ reset = false /\ Hour.follows s r e = true.
Proof.
  assert (E : Hour.attach (Some (s,r)) reset e = Hour.Extend <->
              reset = false /\ Hour.follows s r e = true).
  { rewrite Hour.extend_iff. split.
    - intros [A [? [? [B C]]]]. inversion B. subst. auto.
    - intros [A B]. split; [auto|eauto]. }
  unfold successor. rewrite <- E. destruct file, (Hour.attach _ _ _); intuition discriminate.
Qed.

Theorem invalid_withdrawal cap n row :
  n < removed row -> after_count cap n row = None.
Proof.
  intro L. destruct (after_count _ _ _) eqn:E; [|reflexivity].
  apply after_iff in E. unfold transition in E. lia.
Qed.
End Projection.

Module Pending.

(** [rebuilt] counts ordinary facts only after checking the complete
    regenerated snapshot, including its private contents. *)
Definition confirm cap before row (rebuilt : option nat) :=
  match rebuilt, Projection.after_count cap before row with
  | Some n, Some m => if n =? m then Some n else None
  | _, _ => None
  end.

Theorem confirmed_iff cap before row rebuilt n :
  confirm cap before row rebuilt = Some n <->
  rebuilt = Some n /\ transition cap before row n.
Proof.
  rewrite <- Projection.after_iff. unfold confirm.
  destruct rebuilt as [x|], (Projection.after_count _ _ _) as [y|]; try intuition congruence.
  destruct (Nat.eqb_spec x y); intuition congruence.
Qed.

Theorem reversible cap before row rebuilt n :
  confirm cap before row rebuilt = Some n ->
  before_count cap n row = Some before.
Proof. rewrite confirmed_iff, before_iff. tauto. Qed.

Theorem forged_output_mutant :
  let delta := {|revision := 3; placed := true; added := 1; removed := 0|} in
  Projection.after_count 2 1 delta = Some 2 /\
  confirm 2 1 delta None = None /\ confirm 2 1 delta (Some 1) = None.
Proof. repeat split; reflexivity. Qed.
End Pending.

Module Stock.
Section Inventory.
Context {K S : Type}.

(** One journal entry after the ordinary projection. Touches must
    survive the removal phase and precede the additions. *)
Record movement := {
  at_revision : nat;
  dated : bool;
  losses : list K;
  touches : list K;
  gains : list K
}.

Definition counts m :=
  {|revision := at_revision m; placed := dated m;
    added := length (gains m); removed := length (losses m)|}.

Definition reverse m :=
  {|at_revision := at_revision m; dated := dated m;
    losses := gains m; touches := touches m; gains := losses m|}.

Theorem involution m : reverse (reverse m) = m.
Proof. now destruct m. Qed.

Theorem quantity_inverse cap m before after :
  Projection.after_count cap after (counts (reverse m)) = Some before <->
  transition cap before (counts m) after.
Proof. change (before_count cap after (counts m) = Some before <-> transition cap before (counts m) after). apply before_iff. Qed.

Variable has : K -> S -> bool.
Variables erase put : K -> S -> S.

Fixpoint edit (guard : K -> S -> bool) (op : K -> S -> S) (s : S) keys :=
  match keys with
  | [] => Some s
  | k :: tail => if guard k s then edit guard op (op k s) tail else None
  end.

Inductive steps (guard : K -> S -> bool) (op : K -> S -> S) : S -> list K -> S -> Prop :=
| Done : forall s, steps guard op s [] s
| Accepted : forall k ks s t,
    guard k s = true -> steps guard op (op k s) ks t ->
    steps guard op s (k :: ks) t.

Theorem edit_iff guard op s keys t :
  edit guard op s keys = Some t <-> steps guard op s keys t.
Proof.
  revert s. induction keys as [|k ks IH]; intro s; cbn [edit].
  - split; intro E; inversion E; subst; constructor.
  - split.
    + destruct (guard k s) eqn:G; [|discriminate]. rewrite IH.
      intro E. now constructor.
    + intro E. inversion E; subst.
      match goal with G : guard _ _ = true |- _ => rewrite G, IH; assumption end.
Qed.

Definition absent k s := negb (has k s).

Definition update cap (stock : S * nat) m :=
  let '(s,n) := stock in
  match Projection.after_count cap n (counts m) with
  | None => None
  | Some next =>
    match edit has erase s (losses m) with
    | None => None
    | Some kept =>
      if forallb (fun k => has k kept) (touches m) then
        match edit absent put kept (gains m) with
        | Some t => Some (t, next)
        | None => None
        end
      else None
    end
  end.

Theorem update_iff cap s n m t total :
  update cap (s,n) m = Some (t,total) <->
  transition cap n (counts m) total /\
  exists kept, steps has erase s (losses m) kept /\
    (forall k, In k (touches m) -> has k kept = true) /\
    steps absent put kept (gains m) t.
Proof.
  unfold update. rewrite <- Projection.after_iff. split.
  - destruct (Projection.after_count _ _ _) as [next|] eqn:N; [|discriminate].
    destruct (edit has erase _ _) as [kept|] eqn:E; [|discriminate].
    destruct (forallb _ _) eqn:T; [|discriminate].
    destruct (edit absent put _ _) as [final|] eqn:P; [|discriminate].
    intro A; inversion A; subst. apply edit_iff in E, P. rewrite forallb_forall in T.
    split; [reflexivity|]. exists kept. auto.
  - intros [N [kept [E [T P]]]].
    rewrite <- edit_iff in E, P.
    assert (A : forallb (fun k => has k kept) (touches m) = true)
      by (apply forallb_forall; assumption).
    now rewrite N, E, A, P.
Qed.

Theorem touch_held cap s n m t total k :
  update cap (s,n) m = Some (t,total) ->
  In k (touches m) ->
  exists kept, edit has erase s (losses m) = Some kept /\ has k kept = true.
Proof. rewrite update_iff. intros [_ [kept [E [T _]]]] I.
  exists kept. rewrite edit_iff. auto.
Qed.

Theorem keyed_total cap s n m t total :
  update cap (s,n) m = Some (t,total) ->
  n + length (gains m) = total + length (losses m) /\ total <= cap.
Proof. rewrite update_iff. unfold transition. cbn. lia. Qed.

(** These are the cardinality laws of the finite set operations used
    by the adapter. The running count avoids a full scan per row. *)
Variable size : S -> nat.
Hypothesis removes : forall k s, has k s = true -> size s = 1 + size (erase k s).
Hypothesis inserts : forall k s, has k s = false -> size (put k s) = 1 + size s.

Theorem withdrawn s keys t :
  steps has erase s keys t -> size s = length keys + size t.
Proof.
  intro E. induction E; [reflexivity|]. rewrite (removes _ _ H), IHE. reflexivity.
Qed.

Theorem credited s keys t :
  steps absent put s keys t -> size t = length keys + size s.
Proof.
  intro E. induction E; [reflexivity|].
  unfold absent in H. apply negb_true_iff in H.
  rewrite IHE, (inserts _ _ H). cbn. lia.
Qed.

Theorem inventory_count cap s m t total :
  update cap (s,size s) m = Some (t,total) -> size t = total.
Proof.
  rewrite update_iff. intros [N [kept [E [_ P]]]].
  apply withdrawn in E. apply credited in P. unfold transition in N. cbn in N. lia.
Qed.

Theorem unknown_withdrawal cap s n m k rest :
  losses m = k :: rest -> has k s = false -> update cap (s,n) m = None.
Proof.
  intros E A. unfold update. rewrite E. cbn [edit]. rewrite A.
  now destruct (Projection.after_count _ _ _).
Qed.

Theorem reject_repeat s k ks (idempotent : has k (put k s) = true) :
  edit absent put s (k :: k :: ks) = None.
Proof. cbn [edit]. unfold absent. rewrite idempotent. now destruct (has k s). Qed.
End Inventory.

(** Removing a different key can agree on every number, including the
    final count, and still be impossible in this inventory. *)
Theorem count_only_mutant :
  let m := {|at_revision := 3; dated := true; losses := [true];
             touches := []; gains := []|} in
  Projection.after_count 1 1 (counts m) = Some 0 /\
  update Bool.eqb (fun _ s => s) (fun k _ => k) 1 (false,1) m = None.
Proof. split; reflexivity. Qed.
End Stock.

Module Series.

(** Traverse newest first. The image at a rewrite witnesses the previous
    stock only if its change is consistent. An image with a different
    timestamp cannot date the row. Stable rows do not consume an image. *)
Inductive link := Stable | Image (same_time : bool) | Indirect.

Definition extends evidence :=
  match evidence with Stable | Image _ => true | Indirect => false end.

Section Output.
Context {A : Type}.

Record stream := {
  supported : bool;
  all_points : list A;
  witnessed : list A
}.

Definition start := {|supported := true; all_points := []; witnessed := []|}.

Definition dated evidence (point : option A) :=
  match evidence with Image false => None | Stable | Image true | Indirect => point end.

Definition keep (point : option A) acc :=
  match point with None => acc | Some x => x :: acc end.

Definition push state evidence point :=
  let item := dated evidence point in
  {| supported := supported state && extends evidence;
     all_points := keep item (all_points state);
     witnessed := if supported state then keep item (witnessed state)
                  else witnessed state |}.

Definition finish (consistent : bool) state :=
  if consistent then all_points state else witnessed state.

Definition step state (event : link * option A) :=
  push state (fst event) (snd event).

Fixpoint display (events : list (link * option A)) :=
  match events with
  | [] => []
  | (e,p) :: more => keep (dated e p) (display more)
  end.

(** The point at the first uncorroborated rewrite is still its closing
    stock. Earlier points require the entire reverse walk to succeed. *)
Fixpoint backed (events : list (link * option A)) :=
  match events with
  | [] => []
  | (e,p) :: more =>
    keep (dated e p) (if extends e then backed more else [])
  end.

Theorem all_after events state :
  all_points (fold_left step events state) =
    rev (display events) ++ all_points state.
Proof.
  revert state. induction events as [|[e p] more IH]; intro state; [reflexivity|].
  cbn [fold_left display]. rewrite IH. unfold step, push. cbn [all_points fst snd].
  destruct (dated e p); cbn [keep rev]; [now rewrite <- app_assoc|reflexivity].
Qed.

Theorem witnessed_after events state :
  witnessed (fold_left step events state) =
  if supported state then rev (backed events) ++ witnessed state else witnessed state.
Proof.
  revert state. induction events as [|[e p] more IH]; intro state.
  - now destruct state as [[] a b].
  - cbn [fold_left backed]. rewrite IH. unfold step, push.
    cbn [supported witnessed fst snd].
    destruct (supported state), (extends e), (dated e p);
      cbn; try reflexivity; now rewrite <- app_assoc.
Qed.

Theorem closing_series consistent events :
  finish consistent (fold_left step events start) =
  rev (if consistent then display events else backed events).
Proof.
  unfold finish. rewrite all_after, witnessed_after.
  destruct consistent; cbn [supported all_points witnessed start]; apply app_nil_r.
Qed.

Theorem conflict_freezes events state :
  supported state = false ->
  finish false (fold_left step events state) = finish false state.
Proof. intro F. cbn [finish]. now rewrite witnessed_after, F. Qed.

Theorem bad_clock state point :
  push state (Image false) point = state.
Proof. destruct state as [[] a b]; reflexivity. Qed.

Theorem two_images p q :
  finish false (push (push start (Image true) (Some p)) (Image true) (Some q)) = [q;p].
Proof. reflexivity. Qed.
End Output.

Theorem overreach_mutant :
  let events := [(Image true, Some 3); (Indirect, Some 2); (Indirect, Some 1)] in
  finish true (fold_left step events start) = [1;2;3] /\
  finish false (fold_left step events start) = [2;3].
Proof. split; reflexivity. Qed.
End Series.

Module Direct.
Section Writes.
Context {K : Type}.
Variable same : K -> K -> bool.

Inductive request := Remember (id : K) | Supersede (old fresh : K) | Retract (id : K).
Inductive reason := Replacement (target : K) | Retraction (matched : bool)
                  | Support_lost | Other.

Definition names id (gains touches : list K) :=
  match gains, touches with
  | [actual], [] | [], [actual] => same id actual
  | _, _ => false
  end.

Definition support (item : K * reason) :=
  match snd item with Support_lost => true | _ => false end.

Definition removes old (target : option K) (losses : list (K * reason)) :=
  match losses with
  | [] => false
  | (id, why) :: more =>
    same old id &&
    (match target, why with
     | None, Retraction ok => ok
     | Some fresh, Replacement actual => same fresh actual
     | _, _ => false
     end) && forallb support more
  end.

(** Check the evidence carried by the raw write before filtering out
    personal IDs. Only support maintenance can remove additional IDs. *)
Definition consistent write gains touches losses :=
  match write with
  | Remember id => names id gains touches && match losses with [] => true | _ => false end
  | Supersede old fresh => negb (same old fresh) && names fresh gains touches &&
                           removes old (Some fresh) losses
  | Retract old => match gains, touches with
                   | [], [] => removes old None losses
                   | _, _ => false
                   end
  end.

Hypothesis eq : forall x y, same x y = true <-> x = y.

Theorem names_iff id gains touches :
  names id gains touches = true <->
  (gains = [id] /\ touches = []) \/ (gains = [] /\ touches = [id]).
Proof.
  destruct gains as [|a [|b rest]], touches as [|u [|v tail]];
    cbn; try rewrite eq; intuition congruence.
Qed.

Theorem support_only xs :
  forallb support xs = true <-> Forall (fun item => snd item = Support_lost) xs.
Proof.
  rewrite forallb_forall, Forall_forall.
  assert (E : forall item, support item = true <-> snd item = Support_lost).
  { intros [k r]. destruct r; cbn; intuition discriminate. }
  now setoid_rewrite E.
Qed.

Definition required target :=
  match target with Some fresh => Replacement fresh | None => Retraction true end.

Theorem removes_iff old target losses :
  removes old target losses = true <->
  exists more, losses = (old, required target) :: more /\
               Forall (fun item => snd item = Support_lost) more.
Proof.
  destruct losses as [|[key why] rest]; [split; [discriminate|intros [? [E _]]; discriminate]|].
  cbn [removes]. rewrite !andb_true_iff, eq, support_only.
  split.
  - intros [[-> H] S]. exists rest. split; [|assumption].
    destruct target, why; cbn in *; try discriminate;
      try apply eq in H; congruence.
  - intros [more [E S]]. inversion E; subst.
    destruct target; cbn; intuition; now apply eq.
Qed.

Theorem remember_iff id g t l :
  consistent (Remember id) g t l = true <->
  names id g t = true /\ l = [].
Proof. cbn. rewrite andb_true_iff. destruct l; intuition congruence. Qed.

Theorem replace_iff old fresh g t l :
  consistent (Supersede old fresh) g t l = true <->
  old <> fresh /\ names fresh g t = true /\
  exists more, l = (old, Replacement fresh) :: more /\
               Forall (fun item => snd item = Support_lost) more.
Proof.
  cbn [consistent]. rewrite !andb_true_iff, removes_iff, negb_true_iff.
  assert (D : same old fresh = false <-> old <> fresh).
  { rewrite <- eq. destruct (same old fresh); intuition discriminate. }
  rewrite D. cbn. tauto.
Qed.

Theorem retract_iff old g t l :
  consistent (Retract old) g t l = true <->
  g = [] /\ t = [] /\
  exists more, l = (old, Retraction true) :: more /\
               Forall (fun item => snd item = Support_lost) more.
Proof.
  destruct g,t; cbn [consistent]; try intuition discriminate.
  rewrite removes_iff. cbn. tauto.
Qed.
End Writes.

Theorem same_count_mutant :
  consistent Nat.eqb (Remember 7) [7] [] [] = true /\
  consistent Nat.eqb (Remember 7) [8] [] [] = false /\
  consistent Nat.eqb (Supersede 7 8) [] [8] [(7,Replacement 9)] = false.
Proof. repeat split; reflexivity. Qed.
End Direct.

Module Support.
Section Facts.
Context {K : Type}.

(** A fact can have several alternative derivations. All premises in
    at least one rule must be held. Observations have no rules. *)
Definition available (held : K -> bool) (rules : list (list K)) :=
  existsb (forallb held) rules.

Theorem available_iff held rules :
  available held rules = true <->
  exists premises, In premises rules /\ (forall p, In p premises -> held p = true).
Proof.
  unfold available. rewrite existsb_exists.
  now setoid_rewrite forallb_forall.
Qed.

Definition justified (same : list K -> list K -> bool)
    (prior current : K -> bool) id rules expected reported :=
  prior id && negb (current id) && available prior rules &&
  negb (available current rules) &&
  match reported with [] => false | _ :: _ => same expected reported end.

Variable same : list K -> list K -> bool.
Hypothesis eq : forall xs ys, same xs ys = true <-> xs = ys.

Theorem justified_iff prior current id rules expected reported :
  justified same prior current id rules expected reported = true <->
  prior id = true /\ current id = false /\
  available prior rules = true /\ available current rules = false /\
  reported <> [] /\ expected = reported.
Proof.
  unfold justified. rewrite !andb_true_iff, !negb_true_iff.
  destruct reported; [intuition discriminate|rewrite eq; intuition discriminate].
Qed.

Theorem loses_premise prior current id rules expected reported :
  justified same prior current id rules expected reported = true ->
  exists rule p, In rule rules /\ In p rule /\ prior p = true /\ current p = false.
Proof.
  rewrite justified_iff. intros [_ [_ [was [gone _]]]].
  apply available_iff in was as [r [R A]].
  destruct (forallb current r) eqn:F.
  - assert (T : available current rules = true)
      by (apply available_iff; exists r; rewrite <- forallb_forall; auto).
    congruence.
  - assert (L : existsb (fun p => negb (current p)) r = true).
    { clear R A. induction r; [discriminate|].
      cbn in F |- *. destruct (current a); cbn in *; auto. }
    apply existsb_exists in L as [p [P N]]. apply negb_true_iff in N.
    exists r,p. auto.
Qed.

Theorem observations_never_expire prior current id expected reported :
  justified same prior current id [] expected reported = false.
Proof.
  unfold justified. now destruct (prior id), (current id).
Qed.

Theorem surviving_rule prior current id rules expected reported rule :
  In rule rules -> (forall p, In p rule -> current p = true) ->
  justified same prior current id rules expected reported = false.
Proof.
  intros R A. assert (T : available current rules = true)
    by (apply available_iff; eauto).
  unfold justified. rewrite T. now destruct (prior id), (current id), (available prior rules).
Qed.
End Facts.

(** One alternative was already missing 0. The other loses 1 now.
    Fact 3 was supported by 1 and 2. The report includes both 0 and 1. *)
Theorem earlier_absence_allowed :
  let prior := fun k => negb (k =? 0) in
  let current := Nat.eqb 2 in
  let matches := fun xs ys => if list_eq_dec Nat.eq_dec xs ys then true else false in
  justified matches prior current 3 [[0];[1;2]] [0;1] [0;1] = true /\
  justified matches prior current 3 [[0];[1;2]] [0;1] [1] = false /\
  justified matches prior current 3 [[0];[1;2]] [0;1] [] = false.
Proof. repeat split; reflexivity. Qed.
End Support.

Module Detail.
(** A compacted detail records the source class, additions and removal
    reasons. The formation record still supplies reobservations. A
    direct command is no longer available. Check that a command of the
    recorded kind could have produced the observed ordinary effects. *)
Import Direct.
Inductive kind := Write | Withdrawal.

Section Projection.
Context {K : Type}.
Variable same : K -> K -> bool.
Hypothesis eq : forall a b, same a b = true <-> a = b.

Definition family (r : @request K) :=
  match r with Remember _ | Supersede _ _ => Write | Retract _ => Withdrawal end.

Definition infer source (g t : list K) (l : list (K * @reason K)) :=
  match source, l with
  | Write, [] =>
    match g, t with
    | [k], [] | [], [k] => Some (Remember k)
    | _, _ => None
    end
  | Write, (x, Replacement y) :: _ => Some (Supersede x y)
  | Withdrawal, (x, Retraction _) :: _ => Some (Retract x)
  | _, _ => None
  end.

Definition possible source g t l :=
  match g, t, l with
  | [], [], [] => true
  | _, _, _ =>
    match infer source g t l with
    | Some r => consistent same r g t l
    | None => false
    end
  end.

Theorem inferred_kind source g t l r :
  infer source g t l = Some r -> family r = source.
Proof.
  destruct source, l as [|[x why] tail]; cbn;
    try destruct why; try (intros E; inversion E; reflexivity).
  destruct g as [|a [|b rest]], t as [|u [|v more]]; cbn;
    intros E; inversion E; reflexivity.
Qed.

Theorem recover r g t l :
  consistent same r g t l = true -> infer (family r) g t l = Some r.
Proof.
  destruct r as [k|x y|x].
  - rewrite remember_iff. intros [N ->]. apply (names_iff same eq) in N.
    destruct N as [[-> ->]|[-> ->]]; reflexivity.
  - rewrite (replace_iff same eq). intros [_ [_ [more [-> _]]]]. reflexivity.
  - rewrite (retract_iff same eq). intros [-> [-> [more [-> _]]]]. reflexivity.
Qed.

Theorem unique r s g t l :
  family r = family s -> consistent same r g t l = true ->
  consistent same s g t l = true -> r = s.
Proof.
  intros F R S. apply recover in R. apply recover in S. congruence.
Qed.

Theorem possible_iff source g t l :
  possible source g t l = true <->
    (g = [] /\ t = [] /\ l = []) \/
    exists r, family r = source /\ consistent same r g t l = true.
Proof.
  assert (P : match infer source g t l with
              | Some r => consistent same r g t l | None => false end = true <->
              exists r, family r = source /\ consistent same r g t l = true).
  { split.
    - destruct (infer source g t l) as [r|] eqn:H; [|discriminate].
      intro C. exists r. split; [eapply inferred_kind; eassumption|exact C].
    - intros [r [<- C]]. now rewrite (recover r g t l C). }
  destruct g,t,l; unfold possible; try rewrite P; intuition discriminate.
Qed.

(** Ordinary additions are appended, including a replacement with the
    same identity. Compare the suffix in the writer's original order. *)
Fixpoint prefix (wanted observed : list K) :=
  match wanted, observed with
  | [], _ => true
  | x :: xs, y :: ys => same x y && prefix xs ys
  | _ :: _, [] => false
  end.
Definition appended gains final := prefix (rev gains) (rev final).

Theorem prefix_iff a b :
  prefix a b = true <-> exists extra, b = a ++ extra.
Proof.
  revert b. induction a as [|x xs IH]; intro b; cbn.
  - split; eauto.
  - destruct b as [|y ys]; cbn.
    + split; [discriminate|intros [extra E]; discriminate].
    + rewrite andb_true_iff, eq, IH. split.
      * intros [-> [extra ->]]. eauto.
      * intros [extra H]. inversion H; subst. eauto.
Qed.

Theorem appended_iff gains final :
  appended gains final = true <-> exists kept, final = kept ++ gains.
Proof.
  unfold appended. rewrite prefix_iff. split.
  - intros [more H]. exists (rev more). apply (f_equal (@rev K)) in H.
    now rewrite rev_involutive, rev_app_distr, rev_involutive in H.
  - intros [kept ->]. exists (rev kept). now rewrite rev_app_distr.
Qed.

End Projection.

Theorem reversed_pair :
  appended Nat.eqb [1;2] [0;1;2] = true /\ appended Nat.eqb [2;1] [0;1;2] = false.
Proof. split; reflexivity. Qed.
End Detail.
