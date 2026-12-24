(** Who writes a shared file next, for any number of fibers.

    The Task list, the schedules and the Goals are one file each, and every
    Keeper of a server writes them. A fiber that wants such a file takes it
    or stands in its line. The functions of sections 1 to 3 are the whole
    decision of [Workspace_lease_line], which keeps the mutex and the
    promises that wake the fibers.

    A fiber may already have files when it asks for another one. Of two
    fibers that wait for each other neither can go on before one of their
    leases runs out, so the one whose question closes such a circle is
    refused, and nobody else is. A wait needs no limit of its own then:
    - a file is handed to the fiber that has stood longest, and a newcomer
      passes nobody (5);
    - fibers never wait in a circle, so somebody ahead of every waiter is
      always at work (6);
    - a refusal names a circle that is really there (7);
    - a waiting fiber waits for the turn that has the file and, at most, for
      those that stood before it when it came, so one more Keeper adds one
      turn to those behind it and none to those before it (8). *)

From Stdlib Require Import Bool List Arith Lia Relations.
Import ListNotations.

Section Files.

(** [K] names a file. [P] is what wakes a waiting fiber: the line keeps it
    and gives it back, and no decision reads it. *)
Variable K : Type.
Variable P : Type.
Variable same : K -> K -> bool.

(** * 1. Turns, holders and lines *)

(** A turn is one request for one file, from the question until the file is
    given back. Every request has a number of its own. [has] lists the turns
    whose files the asking fiber still holds while it waits for this one. *)
Record waiter : Type := mk_waiter
  { who : nat
  ; wants : K
  ; has : list nat
  ; wake : P
  }.

(** [standing] holds the waiters of every file, oldest first. *)
Record lines : Type := mk_lines
  { holders : list (K * nat)
  ; standing : list waiter
  }.

Definition nobody : lines := mk_lines [] [].

Fixpoint holder_of (key : K) (hs : list (K * nat)) : option nat :=
  match hs with
  | [] => None
  | (k, t) :: rest => if same key k then Some t else holder_of key rest
  end.

Fixpoint without_file (key : K) (hs : list (K * nat)) : list (K * nat) :=
  match hs with
  | [] => []
  | (k, t) :: rest =>
    if same key k then without_file key rest else (k, t) :: without_file key rest
  end.

(** The oldest waiter of a file, and the others in their order. *)
Fixpoint first_wanting (key : K) (ws : list waiter) : option (waiter * list waiter) :=
  match ws with
  | [] => None
  | w :: rest =>
    if same key (wants w)
    then Some (w, rest)
    else
      match first_wanting key rest with
      | Some (oldest, others) => Some (oldest, w :: others)
      | None => None
      end
  end.

Fixpoint without_turn (me : nat) (ws : list waiter) : list waiter :=
  match ws with
  | [] => []
  | w :: rest =>
    if Nat.eqb (who w) me then without_turn me rest else w :: without_turn me rest
  end.

(** * 2. Would a wait close a circle *)

Definition shares (xs ys : list nat) : bool :=
  existsb (fun x => existsb (Nat.eqb x) ys) xs.

(** A waiter that has a file of one of [turns], and the other waiters. *)
Fixpoint first_having (turns : list nat) (ws : list waiter)
    : option (waiter * list waiter) :=
  match ws with
  | [] => None
  | w :: rest =>
    if shares (has w) turns
    then Some (w, rest)
    else
      match first_having turns rest with
      | Some (found, others) => Some (found, w :: others)
      | None => None
      end
  end.

(** [turns] and every turn they are waiting for, directly or through others.
    Each try uses up one waiter, so as many tries as there are waiters find
    them all. *)
Fixpoint waited_for (tries : list waiter) (hs : list (K * nat)) (turns : list nat)
    (ws : list waiter) : list nat :=
  match tries with
  | [] => turns
  | _ :: more =>
    match first_having turns ws with
    | None => turns
    | Some (w, others) =>
      match holder_of (wants w) hs with
      | Some t => waited_for more hs (t :: turns) others
      | None => waited_for more hs turns others
      end
    end
  end.

(** Whether [holder] is, or waits for, one of [mine]. A fiber that has no
    file closes no circle. *)
Definition closes_a_circle (mine : list nat) (holder : nat) (s : lines) : bool :=
  match mine with
  | [] => false
  | _ :: _ =>
    shares mine (waited_for (standing s) (holders s) [holder] (standing s))
  end.

(** * 3. What a fiber does *)

Inductive answer : Type :=
| Taken
| Stands
| Refused.

(** Turn [me], of a fiber that has the files of [mine], asks for a file. *)
Definition ask (me : nat) (mine : list nat) (key : K) (call : P) (s : lines)
    : answer * lines :=
  match holder_of key (holders s) with
  | None => (Taken, mk_lines ((key, me) :: holders s) (standing s))
  | Some holder =>
    if closes_a_circle mine holder s
    then (Refused, s)
    else (Stands, mk_lines (holders s) (standing s ++ [mk_waiter me key mine call]))
  end.

(** For a fiber that does not wait. *)
Definition ask_without_waiting (me : nat) (key : K) (s : lines) : option lines :=
  match holder_of key (holders s) with
  | None => Some (mk_lines ((key, me) :: holders s) (standing s))
  | Some _ => None
  end.

(** Turn [me] is over: its work is done, its time with the file is up, or
    its fiber was stopped, waiting or not. The answer is the waiter to wake,
    which has the file from now on. A second call changes nothing. *)
Definition leave (me : nat) (key : K) (s : lines) : option waiter * lines :=
  match holder_of key (holders s) with
  | Some holder =>
    if Nat.eqb holder me
    then
      match first_wanting key (standing s) with
      | Some (next, others) =>
        (Some next,
         mk_lines ((key, who next) :: without_file key (holders s)) others)
      | None => (None, mk_lines (without_file key (holders s)) (standing s))
      end
    else (None, mk_lines (holders s) (without_turn me (standing s)))
  | None => (None, mk_lines (holders s) (without_turn me (standing s)))
  end.

(** * 4. What stays true *)

Hypothesis same_iff : forall a b, same a b = true <-> a = b.

Lemma same_refl : forall a, same a a = true.
Proof. intro a. now apply same_iff. Qed.

Lemma same_false : forall a b, same a b = false <-> a <> b.
Proof.
  intros a b. destruct (same a b) eqn:E.
  - apply same_iff in E. split; [discriminate|contradiction].
  - split; [|reflexivity]. intros _ H. apply same_iff in H. congruence.
Qed.

Lemma shares_iff : forall xs ys,
  shares xs ys = true <-> exists x, In x xs /\ In x ys.
Proof.
  intros xs ys. unfold shares. rewrite existsb_exists. split.
  - intros [x [I E]]. apply existsb_exists in E as [y [J E]].
    apply Nat.eqb_eq in E as ->. now exists y.
  - intros [x [I J]]. exists x. split; [exact I|].
    apply existsb_exists. exists x. split; [exact J|apply Nat.eqb_refl].
Qed.

Lemma holder_of_in : forall key hs t, holder_of key hs = Some t -> In (key, t) hs.
Proof.
  intros key hs t. induction hs as [|[k x] hs IH]; simpl; [discriminate|].
  destruct (same key k) eqn:E.
  - apply same_iff in E as ->. intro H; inversion H; subst. now left.
  - intro H. right. now apply IH.
Qed.

Lemma holder_of_none : forall key hs, holder_of key hs = None <-> ~ In key (map fst hs).
Proof.
  intros key hs. induction hs as [|[k x] hs IH]; simpl; [tauto|].
  destruct (same key k) eqn:E.
  - apply same_iff in E as ->. split; [discriminate|tauto].
  - apply same_false in E. rewrite IH. intuition congruence.
Qed.

Lemma in_holder_of : forall key hs t,
  NoDup (map fst hs) -> In (key, t) hs -> holder_of key hs = Some t.
Proof.
  intros key hs t. induction hs as [|[k x] hs IH]; simpl; [tauto|].
  intros N [E|I]; inversion N as [|? ? Nk Nd]; subst.
  - inversion E; subst. now rewrite same_refl.
  - destruct (same key k) eqn:E; [|now apply IH].
    apply same_iff in E as ->. elim Nk. apply in_map_iff. now exists (k, t).
Qed.

Lemma holder_of_without_same : forall key hs, holder_of key (without_file key hs) = None.
Proof.
  intros key hs. induction hs as [|[k x] hs IH]; simpl; [reflexivity|].
  destruct (same key k) eqn:E; [exact IH|]. simpl. now rewrite E.
Qed.

Lemma holder_of_without_other : forall key other hs,
  key <> other -> holder_of other (without_file key hs) = holder_of other hs.
Proof.
  intros key other hs H. induction hs as [|[k x] hs IH]; simpl; [reflexivity|].
  destruct (same key k) eqn:E; simpl.
  - apply same_iff in E as <-. rewrite IH.
    assert (same other key = false) as -> by (apply same_false; congruence). reflexivity.
  - now rewrite IH.
Qed.

Lemma without_file_incl : forall key hs x, In x (without_file key hs) -> In x hs.
Proof.
  intros key hs x. induction hs as [|[k t] hs IH]; simpl; [tauto|].
  destruct (same key k); simpl; tauto.
Qed.

Lemma without_file_keys : forall key hs,
  NoDup (map fst hs) -> NoDup (map fst (without_file key hs)).
Proof.
  intros key hs. induction hs as [|[k t] hs IH]; simpl; intro N; [constructor|].
  inversion N as [|? ? Nk Nd]; subst. destruct (same key k); [now apply IH|].
  simpl. constructor; [|now apply IH].
  intro I. apply Nk. apply in_map_iff in I as [[k' t'] [E I]]. simpl in E; subst.
  apply in_map_iff. exists (k, t'). split; [reflexivity|]. eapply without_file_incl; eauto.
Qed.

Lemma without_file_drops_key : forall key hs, ~ In key (map fst (without_file key hs)).
Proof. intros key hs. apply holder_of_none, holder_of_without_same. Qed.

Lemma first_wanting_some : forall key ws w others,
  first_wanting key ws = Some (w, others) ->
  wants w = key /\
  exists before later,
    ws = before ++ w :: later /\ others = before ++ later /\
    Forall (fun x => wants x <> key) before.
Proof.
  intros key ws. induction ws as [|x ws IH]; intros w others; simpl; [discriminate|].
  destruct (same key (wants x)) eqn:E.
  - intro H; inversion H; subst. apply same_iff in E as ->.
    split; [reflexivity|]. exists [], others. auto.
  - destruct (first_wanting key ws) as [[y rest]|]; [|discriminate].
    intro H; inversion H; subst.
    destruct (IH w rest eq_refl) as [W [before [later [-> [-> F]]]]].
    split; [exact W|]. exists (x :: before), later.
    repeat split. constructor; [|exact F]. apply same_false in E. congruence.
Qed.

Lemma first_wanting_none : forall key ws,
  first_wanting key ws = None -> Forall (fun x => wants x <> key) ws.
Proof.
  intros key ws. induction ws as [|x ws IH]; simpl; [constructor|].
  destruct (same key (wants x)) eqn:E; [discriminate|].
  destruct (first_wanting key ws) as [[y rest]|]; [discriminate|].
  intros _. constructor; [|now apply IH]. apply same_false in E. congruence.
Qed.

Lemma without_turn_incl : forall me ws w,
  In w (without_turn me ws) <-> In w ws /\ who w <> me.
Proof.
  intros me ws w. induction ws as [|x ws IH]; simpl; [tauto|].
  destruct (Nat.eqb (who x) me) eqn:E.
  - apply Nat.eqb_eq in E. rewrite IH. intuition congruence.
  - apply Nat.eqb_neq in E. simpl. rewrite IH. intuition congruence.
Qed.

(** [behind s h t]: the work of turn [h] cannot end before turn [t] gives its
    file back, since it stands in the line of that file. *)
Definition behind (s : lines) (h t : nat) : Prop :=
  exists w, In w (standing s) /\ In h (has w) /\
            holder_of (wants w) (holders s) = Some t.

Record settled (s : lines) : Prop :=
  { one_holder_each : NoDup (map fst (holders s))
  ; a_holder_in_front : forall w, In w (standing s) ->
      exists t, holder_of (wants w) (holders s) = Some t
  ; turns_differ : NoDup (map who (standing s) ++ map snd (holders s))
  ; nobody_has_a_standing_turn : forall w v,
      In w (standing s) -> In v (standing s) -> ~ In (who w) (has v)
  ; no_circle : exists rank, forall h t, behind s h t -> rank h < rank t
  }.

(** What a fiber can ask. Its turn is new, and the files it has were taken
    before: none of [mine] is still standing. *)
Definition may_ask (me : nat) (mine : list nat) (s : lines) : Prop :=
  ~ In me (map who (standing s) ++ map snd (holders s)) /\
  ~ In me mine /\
  (forall w, In w (standing s) -> ~ In me (has w)) /\
  (forall t, In t mine -> ~ In t (map who (standing s))).

Lemma settled_nobody : settled nobody.
Proof.
  constructor; simpl; try constructor; try tauto.
  exists (fun _ => 0). intros h t [w [[] _]].
Qed.

(** ** 4.1 The search finds every turn that is waited for *)

Lemma first_having_some : forall turns ws w others,
  first_having turns ws = Some (w, others) ->
  shares (has w) turns = true /\ (forall x, In x ws <-> x = w \/ In x others) /\
  length ws = S (length others).
Proof.
  intros turns ws. induction ws as [|x ws IH]; intros w others; simpl; [discriminate|].
  destruct (shares (has x) turns) eqn:E.
  - intro H; inversion H; subst. repeat split; intuition congruence.
  - destruct (first_having turns ws) as [[y rest]|]; [|discriminate].
    intro H; inversion H; subst. destruct (IH w rest eq_refl) as [S [M L]].
    split; [exact S|]. split; [|simpl; lia].
    intro z. simpl. rewrite M. intuition congruence.
Qed.

Lemma first_having_none : forall turns ws,
  first_having turns ws = None -> forall w, In w ws -> shares (has w) turns = false.
Proof.
  intros turns ws. induction ws as [|x ws IH]; simpl; [tauto|].
  destruct (shares (has x) turns) eqn:E; [discriminate|].
  destruct (first_having turns ws) as [[y rest]|]; [discriminate|].
  intros _ w [->|I]; [exact E|now apply IH].
Qed.

Lemma waited_for_starts_with : forall tries hs turns ws t,
  In t turns -> In t (waited_for tries hs turns ws).
Proof.
  intro tries. induction tries as [|x tries IH]; intros hs turns ws t I; simpl; [exact I|].
  destruct (first_having turns ws) as [[w others]|]; [|exact I].
  destruct (holder_of (wants w) hs); apply IH; [now right|exact I].
Qed.

Lemma waited_for_is_closed : forall tries hs turns ws,
  length ws <= length tries ->
  forall w t, In w ws -> shares (has w) (waited_for tries hs turns ws) = true ->
  holder_of (wants w) hs = Some t -> In t (waited_for tries hs turns ws).
Proof.
  intro tries. induction tries as [|x tries IH]; intros hs turns ws L w t I S H; simpl in *.
  - destruct ws; [destruct I|simpl in L; lia].
  - destruct (first_having turns ws) as [[v others]|] eqn:F.
    + destruct (first_having_some _ _ _ _ F) as [_ [M N]].
      assert (L' : length others <= length tries) by lia.
      destruct (proj1 (M w) I) as [Ev|I'].
      * subst v. rewrite H. apply waited_for_starts_with. now left.
      * destruct (holder_of (wants v) hs) as [u|]; eapply IH; eauto.
    + pose proof (first_having_none _ _ F w I). congruence.
Qed.

Lemma waited_for_is_waited_for : forall s tries turns ws t,
  (forall w, In w ws -> In w (standing s)) ->
  In t (waited_for tries (holders s) turns ws) ->
  exists h, In h turns /\ clos_refl_trans nat (behind s) h t.
Proof.
  intros s tries. induction tries as [|x tries IH]; intros turns ws t W I; simpl in I.
  - exists t. split; [exact I|apply rt_refl].
  - destruct (first_having turns ws) as [[v others]|] eqn:F.
    + destruct (first_having_some _ _ _ _ F) as [S [M _]].
      assert (W' : forall w, In w others -> In w (standing s)).
      { intros w J. apply W, M. now right. }
      destruct (holder_of (wants v) (holders s)) as [u|] eqn:H.
      * destruct (IH _ _ _ W' I) as [h [[<-|J] R]]; [|now exists h].
        apply shares_iff in S as [h [J1 J2]]. exists h. split; [exact J2|].
        eapply rt_trans; [|exact R]. apply rt_step. exists v.
        split; [apply W, M; now left|]. now split.
      * destruct (IH _ _ _ W' I) as [h [J R]]. now exists h.
    + exists t. split; [exact I|apply rt_refl].
Qed.

Lemma closes_a_circle_false : forall mine holder s,
  closes_a_circle mine holder s = false ->
  forall t, In t mine -> ~ In t (waited_for (standing s) (holders s) [holder] (standing s)).
Proof.
  intros mine holder s H t I J. unfold closes_a_circle in H.
  destruct mine as [|m mine]; [destruct I|].
  assert (E : shares (m :: mine) (waited_for (standing s) (holders s) [holder] (standing s))
              = true).
  { apply shares_iff. now exists t. }
  congruence.
Qed.

(** ** 4.2 Every step keeps it *)

Definition highest (rank : nat -> nat) (turns : list nat) : nat := list_max (map rank turns).

Lemma below_highest : forall rank turns t, In t turns -> rank t <= highest rank turns.
Proof.
  intros rank turns t I. unfold highest.
  pose proof (proj1 (list_max_le (map rank turns) (list_max (map rank turns))) (le_n _)) as F.
  rewrite Forall_forall in F. apply F. now apply in_map.
Qed.

Lemma settled_take : forall me mine key s,
  settled s -> may_ask me mine s -> holder_of key (holders s) = None ->
  settled (mk_lines ((key, me) :: holders s) (standing s)).
Proof.
  intros me mine key s [One Front Differ Has [rank Rank]] [New [_ [_ _]]] Free.
  assert (Other : forall w, In w (standing s) -> same (wants w) key = false).
  { intros w I. apply same_false. intro Q. destruct (Front w I) as [t E].
    rewrite Q in E. congruence. }
  constructor; simpl.
  - constructor; [now apply holder_of_none|exact One].
  - intros w I. rewrite (Other w I). now apply Front.
  - apply NoDup_app_remove_l in Differ as Dh.
    pose proof (NoDup_Add (l := map who (standing s) ++ map snd (holders s))
                  (a := me)
                  (l' := map who (standing s) ++ me :: map snd (holders s))) as A.
    apply A; [apply Add_app|]. now split.
  - exact Has.
  - exists rank. intros h t [w [I [J H]]]. simpl in H. rewrite (Other w I) in H.
    apply Rank. now exists w.
Qed.

Lemma settled_stand : forall me mine key call holder s,
  settled s -> may_ask me mine s -> holder_of key (holders s) = Some holder ->
  closes_a_circle mine holder s = false ->
  settled (mk_lines (holders s) (standing s ++ [mk_waiter me key mine call])).
Proof.
  intros me mine key call holder s [One Front Differ Has [rank Rank]] [New [Mine [Fresh Old]]] H C.
  constructor; simpl.
  - exact One.
  - intros w I. apply in_app_or in I as [I|[<-|[]]]; [now apply Front|]. simpl. now exists holder.
  - rewrite map_app. simpl. rewrite <- app_assoc. simpl.
    pose proof (NoDup_Add (l := map who (standing s) ++ map snd (holders s))
                  (a := me)
                  (l' := map who (standing s) ++ me :: map snd (holders s))) as A.
    apply A; [apply Add_app|]. now split.
  - intros w v I J. apply in_app_or in I as [I|[<-|[]]]; apply in_app_or in J as [J|[<-|[]]]; simpl.
    + now apply Has.
    + intro M. apply (Old _ M). now apply in_map.
    + now apply Fresh.
    + exact Mine.
  - set (far := waited_for (standing s) (holders s) [holder] (standing s)).
    pose proof (closes_a_circle_false _ _ _ C) as Apart. fold far in Apart.
    set (lift := S (highest rank mine)).
    exists (fun t => if existsb (Nat.eqb t) far then rank t + lift else rank t).
    assert (Far : forall t, existsb (Nat.eqb t) far = true <-> In t far).
    { intro t. rewrite existsb_exists. split.
      - intros [x [I E]]. apply Nat.eqb_eq in E as ->. exact I.
      - intro I. exists t. split; [exact I|apply Nat.eqb_refl]. }
    intros h t [w [I [J E]]]. simpl in I, E. apply in_app_or in I as [I|[<-|[]]].
    + assert (B : rank h < rank t) by (apply Rank; now exists w).
      destruct (existsb (Nat.eqb h) far) eqn:Eh.
      * apply Far in Eh.
        assert (Et : In t far).
        { unfold far. eapply waited_for_is_closed; [apply le_n|exact I| |exact E].
          apply shares_iff. exists h. split; [exact J|exact Eh]. }
        apply Far in Et. rewrite Et. lia.
      * destruct (existsb (Nat.eqb t) far); lia.
    + simpl in J, E. rewrite H in E. inversion E; subst t.
      assert (Ef : In holder far) by (apply waited_for_starts_with; now left).
      apply Far in Ef. rewrite Ef.
      destruct (existsb (Nat.eqb h) far) eqn:Eh.
      * apply Far in Eh. now elim (Apart h J).
      * pose proof (below_highest rank mine h J). unfold lift. lia.
Qed.

Lemma who_is_unique : forall s w v, settled s ->
  In w (standing s) -> In v (standing s) -> who w = who v -> w = v.
Proof.
  intros s w v S I J E. pose proof (turns_differ s S) as D. apply NoDup_app_remove_r in D.
  induction (standing s) as [|x ws IH]; [destruct I|]. simpl in D.
  inversion D as [|? ? Nx Nd]; subst. destruct I as [->|I], J as [->|J]; auto.
  - elim Nx. rewrite E. now apply in_map.
  - elim Nx. rewrite <- E. now apply in_map.
Qed.

Lemma a_waiter_holds_nothing : forall s w key, settled s ->
  In w (standing s) -> holder_of key (holders s) <> Some (who w).
Proof.
  intros s w key S I H. pose proof (turns_differ s S) as D.
  apply holder_of_in in H.
  assert (J : In (who w) (map snd (holders s))).
  { apply in_map_iff. now exists (key, who w). }
  apply (in_map who) in I. revert D I J.
  generalize (map who (standing s)) as ts, (map snd (holders s)) as hs.
  induction ts as [|t ts IH]; intros hs D I J; [destruct I|]. simpl in D.
  inversion D as [|? ? Nt Nd]; subst. destruct I as [->|I].
  - apply Nt. apply in_or_app. now right.
  - now apply (IH hs).
Qed.

Lemma settled_hand_on : forall key holder s next others,
  settled s -> holder_of key (holders s) = Some holder ->
  first_wanting key (standing s) = Some (next, others) ->
  settled (mk_lines ((key, who next) :: without_file key (holders s)) others).
Proof.
  intros key holder s next others Good H F.
  destruct (first_wanting_some _ _ _ _ F) as [W [before [later [E [-> _]]]]].
  assert (Inext : In next (standing s)) by (rewrite E; apply in_or_app; right; now left).
  assert (Sub : forall w, In w (before ++ later) -> In w (standing s)).
  { intros w I. rewrite E. apply in_app_or in I as [I|I]; apply in_or_app; [now left|].
    right. now right. }
  assert (Apart : forall w, In w (before ++ later) -> who w <> who next).
  { intros w I Q. pose proof (turns_differ s Good) as D. rewrite E, map_app in D. simpl in D.
    apply NoDup_app_remove_r in D. apply NoDup_remove_2 in D. apply D.
    rewrite <- Q. rewrite <- map_app. now apply in_map. }
  destruct (no_circle s Good) as [rank Rank].
  pose proof (one_holder_each s Good) as One. pose proof (a_holder_in_front s Good) as Front.
  pose proof (turns_differ s Good) as Differ. pose proof (nobody_has_a_standing_turn s Good) as Has.
  constructor; simpl.
  - constructor; [apply without_file_drops_key|now apply without_file_keys].
  - intros w I. destruct (same (wants w) key) eqn:K1; [now exists (who next)|].
    apply same_false in K1. rewrite holder_of_without_other by congruence. now apply Front, Sub.
  - rewrite E in Differ. rewrite map_app in Differ. simpl in Differ.
    rewrite <- app_assoc in Differ. simpl in Differ.
    apply NoDup_remove in Differ as [D1 D2].
    pose proof (NoDup_Add (l := map who (before ++ later) ++ map snd (without_file key (holders s)))
                  (a := who next)
                  (l' := map who (before ++ later) ++ who next :: map snd (without_file key (holders s))))
      as A. apply A; [apply Add_app|]. clear A.
    rewrite map_app, <- app_assoc.
    assert (Less : forall x, In x (map snd (without_file key (holders s))) ->
                             In x (map snd (holders s))).
    { intros x I. apply in_map_iff in I as [y [<- I]]. apply in_map.
      eapply without_file_incl; eauto. }
    split.
    + rewrite app_assoc in *. clear D2. induction (map who before ++ map who later) as [|x xs IH];
        simpl in *.
      * clear - D1. induction (holders s) as [|[k t] hs IH]; simpl in *; [constructor|].
        inversion D1 as [|? ? Nt Nd]; subst. destruct (same key k); [now apply IH|].
        simpl. constructor; [|now apply IH]. intro I. apply Nt.
        apply in_map_iff in I as [y [<- I]]. apply in_map. eapply without_file_incl; eauto.
      * inversion D1 as [|? ? Nx Nd]; subst. constructor; [|now apply IH].
        intro I. apply Nx. apply in_app_or in I as [I|I]; apply in_or_app; auto.
    + intro I. apply D2. rewrite app_assoc in *.
      apply in_app_or in I as [I|I]; apply in_or_app; auto.
  - intros w v I J. now apply Has; apply Sub.
  - exists (fun t => if Nat.eqb t (who next)
                     then S (highest rank (flat_map has (before ++ later))) else rank t).
    intros h t [w [I [J G]]]. simpl in I, G.
    assert (Hh : Nat.eqb h (who next) = false).
    { apply Nat.eqb_neq. intros ->. now apply (Has next w Inext (Sub w I)). }
    rewrite Hh. destruct (same (wants w) key) eqn:K1.
    + inversion G; subst t. rewrite Nat.eqb_refl. apply Nat.lt_succ_r.
      apply below_highest. apply in_flat_map. now exists w.
    + apply same_false in K1. rewrite holder_of_without_other in G by congruence.
      assert (Ht : Nat.eqb t (who next) = false).
      { apply Nat.eqb_neq. intros ->.
        now apply (a_waiter_holds_nothing s next (wants w) Good Inext). }
      rewrite Ht. apply Rank. exists w. split; [now apply Sub|]. now split.
Qed.

Lemma settled_put_down : forall key s,
  settled s -> first_wanting key (standing s) = None ->
  settled (mk_lines (without_file key (holders s)) (standing s)).
Proof.
  intros key s [One Front Differ Has [rank Rank]] F.
  pose proof (first_wanting_none _ _ F) as N. rewrite Forall_forall in N.
  assert (Keep : forall w, In w (standing s) ->
            holder_of (wants w) (without_file key (holders s)) = holder_of (wants w) (holders s)).
  { intros w I. apply holder_of_without_other. specialize (N w I). congruence. }
  constructor; simpl.
  - now apply without_file_keys.
  - intros w I. rewrite Keep by exact I. now apply Front.
  - clear - Differ. induction (map who (standing s)) as [|x xs IH]; simpl in *.
    + induction (holders s) as [|[k t] hs IH]; simpl in *; [constructor|].
      inversion Differ as [|? ? Nt Nd]; subst. destruct (same key k); [now apply IH|].
      simpl. constructor; [|now apply IH]. intro I. apply Nt.
      apply in_map_iff in I as [y [<- I]]. apply in_map. eapply without_file_incl; eauto.
    + inversion Differ as [|? ? Nx Nd]; subst. constructor; [|now apply IH].
      intro I. apply Nx. apply in_app_or in I as [I|I]; apply in_or_app; [now left|right].
      apply in_map_iff in I as [y [<- I]]. apply in_map. eapply without_file_incl; eauto.
  - exact Has.
  - exists rank. intros h t [w [I [J G]]]. simpl in G. rewrite Keep in G by exact I.
    apply Rank. now exists w.
Qed.

Lemma without_turn_differ : forall me ws ts,
  NoDup (map who ws ++ ts) -> NoDup (map who (without_turn me ws) ++ ts).
Proof.
  intros me ws ts. induction ws as [|x ws IH]; simpl; intro N; [exact N|].
  inversion N as [|? ? Nx Nd]; subst.
  destruct (Nat.eqb (who x) me); [now apply IH|]. simpl. constructor; [|now apply IH].
  intro I. apply Nx. apply in_app_or in I as [I|I]; apply in_or_app; [left|now right].
  apply in_map_iff in I as [y [<- I]]. apply in_map. now apply without_turn_incl in I as [I _].
Qed.

Lemma settled_give_up : forall me s,
  settled s -> settled (mk_lines (holders s) (without_turn me (standing s))).
Proof.
  intros me s [One Front Differ Has [rank Rank]].
  constructor; simpl.
  - exact One.
  - intros w I. apply without_turn_incl in I as [I _]. now apply Front.
  - now apply without_turn_differ.
  - intros w v I J. apply without_turn_incl in I as [I _]. apply without_turn_incl in J as [J _].
    now apply Has.
  - exists rank. intros h t [w [I J]]. simpl in I. apply without_turn_incl in I as [I _].
    apply Rank. now exists w.
Qed.

Lemma settled_ask : forall me mine key call s,
  settled s -> may_ask me mine s -> settled (snd (ask me mine key call s)).
Proof.
  intros me mine key call s S M. unfold ask.
  destruct (holder_of key (holders s)) as [holder|] eqn:H.
  - destruct (closes_a_circle mine holder s) eqn:C; [exact S|].
    simpl. now apply settled_stand with (holder := holder).
  - simpl. now apply settled_take with (mine := mine).
Qed.

Lemma settled_leave : forall me key s, settled s -> settled (snd (leave me key s)).
Proof.
  intros me key s S. unfold leave.
  destruct (holder_of key (holders s)) as [holder|] eqn:H; [|now apply settled_give_up].
  destruct (Nat.eqb holder me); [|now apply settled_give_up].
  destruct (first_wanting key (standing s)) as [[next others]|] eqn:F.
  - simpl. now apply settled_hand_on with (holder := holder).
  - simpl. now apply settled_put_down.
Qed.

(** What can happen to the files: a new turn asks, or a turn is over. *)
Inductive event : Type :=
| Asks (me : nat) (mine : list nat) (key : K) (call : P)
| Leaves (me : nat) (key : K).

Definition after (e : event) (s : lines) : lines :=
  match e with
  | Asks me mine key call => snd (ask me mine key call s)
  | Leaves me key => snd (leave me key s)
  end.

Definition may_happen (e : event) (s : lines) : Prop :=
  match e with
  | Asks me mine _ _ => may_ask me mine s
  | Leaves _ _ => True
  end.

Inductive reached : lines -> Prop :=
| reached_nobody : reached nobody
| reached_next e s : reached s -> may_happen e s -> reached (after e s).

Lemma settled_after : forall e s, settled s -> may_happen e s -> settled (after e s).
Proof.
  intros [me mine key call|me key] s S M; [now apply settled_ask|now apply settled_leave].
Qed.

Theorem every_reached_state_is_settled : forall s, reached s -> settled s.
Proof.
  intros s R. induction R as [|e s _ IH M]; [apply settled_nobody|now apply settled_after].
Qed.

(** * 5. The longest waiter is next *)

(** The turns in the line of a file, oldest first. *)
Definition line_of (key : K) (s : lines) : list nat :=
  map who (filter (fun w => same key (wants w)) (standing s)).

Lemma line_of_in : forall key s w,
  In w (standing s) -> wants w = key -> In (who w) (line_of key s).
Proof.
  intros key s w I E. unfold line_of. apply in_map. apply filter_In.
  split; [exact I|]. now apply same_iff.
Qed.

Lemma line_of_member : forall key s t,
  In t (line_of key s) -> exists w, In w (standing s) /\ who w = t /\ wants w = key.
Proof.
  intros key s t I. unfold line_of in I. apply in_map_iff in I as [w [E I]].
  apply filter_In in I as [I W]. apply same_iff in W. exists w. auto.
Qed.

Lemma filter_none : forall key ws,
  Forall (fun x => wants x <> key) ws -> filter (fun w => same key (wants w)) ws = [].
Proof.
  intros key ws F. induction F as [|x ws N _ IH]; simpl; [reflexivity|].
  assert (same key (wants x) = false) as -> by (apply same_false; congruence). exact IH.
Qed.

Lemma line_never_repeats : forall key s, settled s -> NoDup (line_of key s).
Proof.
  intros key s S. pose proof (turns_differ s S) as D. apply NoDup_app_remove_r in D.
  unfold line_of. induction (standing s) as [|x ws IH]; simpl in *; [constructor|].
  inversion D as [|? ? Nx Nd]; subst. destruct (same key (wants x)); [|now apply IH].
  simpl. constructor; [|now apply IH]. intro I. apply Nx.
  apply in_map_iff in I as [y [<- I]]. apply filter_In in I as [I _]. now apply in_map.
Qed.

(** A newcomer goes to the end of the line and passes nobody. *)
Theorem a_newcomer_stands_behind_everybody : forall me mine key call s s',
  ask me mine key call s = (Stands, s') ->
  line_of key s' = line_of key s ++ [me] /\
  (forall other, other <> key -> line_of other s' = line_of other s) /\
  holders s' = holders s.
Proof.
  intros me mine key call s s'. unfold ask.
  destruct (holder_of key (holders s)) as [holder|]; [|discriminate].
  destruct (closes_a_circle mine holder s); [discriminate|].
  intro H; inversion H; subst. unfold line_of. simpl. split; [|split].
  - rewrite filter_app, map_app. simpl. now rewrite same_refl.
  - intros other N. rewrite filter_app, map_app. simpl.
    assert (same other key = false) as -> by now apply same_false.
    apply app_nil_r.
  - reflexivity.
Qed.

(** A file is taken at once only when nobody has it and nobody waits for it. *)
Theorem a_file_is_taken_at_once_only_when_nobody_waits : forall me mine key call s s',
  settled s -> ask me mine key call s = (Taken, s') ->
  holder_of key (holders s) = None /\ line_of key s = [] /\
  holder_of key (holders s') = Some me /\
  (forall other, other <> key ->
     holder_of other (holders s') = holder_of other (holders s)) /\
  forall any, line_of any s' = line_of any s.
Proof.
  intros me mine key call s s' S. unfold ask.
  destruct (holder_of key (holders s)) as [holder|] eqn:H.
  - destruct (closes_a_circle mine holder s); discriminate.
  - intro E; inversion E; subst. simpl. rewrite same_refl. split; [reflexivity|]. split; [|split].
    + unfold line_of. rewrite filter_none; [reflexivity|]. apply Forall_forall.
      intros w I W. destruct (a_holder_in_front s S w I) as [t F]. rewrite W in F. congruence.
    + reflexivity.
    + split; [|reflexivity]. intros other N.
      assert (same other key = false) as -> by now apply same_false. reflexivity.
Qed.

(** The end of a turn hands its file to the turn that has stood longest in
    its line. The other files and lines stay as they are. *)
Theorem the_longest_waiter_is_next : forall me key s next s',
  holder_of key (holders s) = Some me -> leave me key s = (next, s') ->
  match line_of key s with
  | [] => next = None /\ holder_of key (holders s') = None /\ line_of key s' = []
  | oldest :: later =>
    option_map who next = Some oldest /\ holder_of key (holders s') = Some oldest /\
    line_of key s' = later
  end /\
  forall other, other <> key ->
    line_of other s' = line_of other s /\
    holder_of other (holders s') = holder_of other (holders s).
Proof.
  intros me key s next s' H. unfold leave. rewrite H, Nat.eqb_refl.
  destruct (first_wanting key (standing s)) as [[w others]|] eqn:F.
  - destruct (first_wanting_some _ _ _ _ F) as [W [before [later [E [-> N]]]]].
    intro Q; inversion Q; subst. unfold line_of. simpl. rewrite E, same_refl.
    rewrite !filter_app. rewrite (filter_none _ _ N). simpl. rewrite same_refl. simpl.
    split; [auto|]. intros other D. split.
    + rewrite !filter_app. simpl.
      assert (same other (wants w) = false) as -> by now apply same_false. reflexivity.
    + assert (same other (wants w) = false) as -> by now apply same_false.
      apply holder_of_without_other. congruence.
  - pose proof (first_wanting_none _ _ F) as N. intro Q; inversion Q; subst.
    unfold line_of. simpl. rewrite (filter_none _ _ N). simpl.
    rewrite holder_of_without_same. split; [auto|]. intros other D. split; [reflexivity|].
    apply holder_of_without_other. congruence.
Qed.

(** A turn that stops waiting leaves its line, and nothing else changes. *)
Theorem a_turn_that_stops_waiting_changes_nothing_for_the_others : forall me key s,
  holder_of key (holders s) <> Some me ->
  fst (leave me key s) = None /\
  holders (snd (leave me key s)) = holders s /\
  forall any, line_of any (snd (leave me key s)) = remove Nat.eq_dec me (line_of any s).
Proof.
  intros me key s H.
  assert (E : leave me key s = (None, mk_lines (holders s) (without_turn me (standing s)))).
  { unfold leave. destruct (holder_of key (holders s)) as [holder|]; [|reflexivity].
    assert (Nat.eqb holder me = false) as -> by (apply Nat.eqb_neq; congruence). reflexivity. }
  rewrite E. simpl. split; [reflexivity|]. split; [reflexivity|].
  intro any. unfold line_of. simpl. clear E.
  induction (standing s) as [|x ws IH]; simpl; [reflexivity|].
  destruct (Nat.eqb (who x) me) eqn:Q.
  - apply Nat.eqb_eq in Q. rewrite IH. destruct (same any (wants x)); simpl; [|reflexivity].
    destruct (Nat.eq_dec me (who x)); [reflexivity|congruence].
  - apply Nat.eqb_neq in Q. simpl. destruct (same any (wants x)); simpl; [|exact IH].
    destruct (Nat.eq_dec me (who x)); [congruence|]. now rewrite IH.
Qed.

Lemma without_turn_absent : forall me ws, ~ In me (map who ws) -> without_turn me ws = ws.
Proof.
  intros me ws. induction ws as [|x ws IH]; simpl; intro N; [reflexivity|].
  assert (Nat.eqb (who x) me = false) as -> by (apply Nat.eqb_neq; tauto).
  now rewrite IH by tauto.
Qed.

(** The end of the work and the end of its time with the file may both say
    that a turn is over. Only the first one gives the file to anybody. *)
Theorem a_file_is_given_back_once : forall me key s,
  settled s -> holder_of key (holders s) = Some me ->
  leave me key (snd (leave me key s)) = (None, snd (leave me key s)).
Proof.
  intros me key s S H.
  pose proof (turns_differ s S) as D.
  assert (Me : In me (map snd (holders s))).
  { apply in_map_iff. exists (key, me). split; [reflexivity|]. now apply holder_of_in. }
  assert (Out : ~ In me (map who (standing s))).
  { intro I. revert D I Me. generalize (map who (standing s)) as ts, (map snd (holders s)) as hs.
    induction ts as [|t ts IH]; intros hs D I J; [destruct I|]. simpl in D.
    inversion D as [|? ? Nt Nd]; subst. destruct I as [->|I]; [|now apply (IH hs)].
    apply Nt. apply in_or_app. now right. }
  destruct (leave me key s) as [next s'] eqn:L.
  assert (Holder : holder_of key (holders s') <> Some me).
  { pose proof (the_longest_waiter_is_next _ _ _ _ _ H L) as [M _].
    destruct (line_of key s) as [|oldest later] eqn:E; [destruct M as [_ [-> _]]; discriminate|].
    destruct M as [_ [-> _]]. intro Q; inversion Q; subst oldest.
    destruct (line_of_member key s me) as [w [I [W _]]]; [rewrite E; now left|].
    apply Out. rewrite <- W. now apply in_map. }
  assert (Out' : ~ In me (map who (standing s'))).
  { intro I. apply Out. revert L I. unfold leave. rewrite H, Nat.eqb_refl.
    destruct (first_wanting key (standing s)) as [[w others]|] eqn:F.
    - destruct (first_wanting_some _ _ _ _ F) as [_ [before [later [-> [-> _]]]]].
      intros L I. inversion L; subst. simpl in I. rewrite map_app in *. simpl.
      apply in_app_or in I as [I|I]; apply in_or_app; [now left|right; now right].
    - intros L I. inversion L; subst. exact I. }
  simpl. unfold leave.
  destruct (holder_of key (holders s')) as [holder|] eqn:Q.
  - assert (Nat.eqb holder me = false) as -> by (apply Nat.eqb_neq; congruence).
    rewrite without_turn_absent by exact Out'. now destruct s'.
  - rewrite without_turn_absent by exact Out'. now destruct s'.
Qed.

(** A fiber that does not wait takes a file exactly when a waiting one would
    have taken it at once. *)
Theorem asking_without_waiting_is_the_same_question : forall me key call s,
  ask_without_waiting me key s =
  match ask me [] key call s with
  | (Taken, s') => Some s'
  | (Stands, _) | (Refused, _) => None
  end.
Proof.
  intros me key call s. unfold ask_without_waiting, ask.
  now destruct (holder_of key (holders s)).
Qed.

(** * 6. Nobody waits in a circle *)

Lemma behind_climbs : forall s rank, (forall h t, behind s h t -> rank h < rank t) ->
  forall h t, clos_trans nat (behind s) h t -> rank h < rank t.
Proof. intros s rank R h t C. induction C; [now apply R|lia]. Qed.

Theorem waits_never_form_a_circle : forall s t,
  reached s -> ~ clos_trans nat (behind s) t t.
Proof.
  intros s t R C. destruct (no_circle s (every_reached_state_is_settled s R)) as [rank H].
  pose proof (behind_climbs s rank H t t C). lia.
Qed.

(** Follow the files from any waiter: its holder, then the holder of the
    file that one waits for, and so on. The way ends at a turn that holds a
    file and waits for nothing. While every such turn ends, every wait ends. *)
Theorem somebody_ahead_is_always_at_work : forall s w,
  reached s -> In w (standing s) ->
  exists first t,
    holder_of (wants w) (holders s) = Some first /\
    clos_refl_trans nat (behind s) first t /\
    (exists key, holder_of key (holders s) = Some t) /\
    forall v, In v (standing s) -> ~ In t (has v).
Proof.
  intros s w R I. pose proof (every_reached_state_is_settled s R) as Good.
  destruct (no_circle s Good) as [rank Rank].
  destruct (a_holder_in_front s Good w I) as [first F]. exists first.
  set (top := highest rank (map snd (holders s))).
  assert (Below : forall key t, holder_of key (holders s) = Some t -> rank t <= top).
  { intros key t H. apply below_highest. apply in_map_iff. exists (key, t).
    split; [reflexivity|]. now apply holder_of_in. }
  assert (Climb : forall n t, top - rank t < n ->
            (exists key, holder_of key (holders s) = Some t) ->
            exists u, clos_refl_trans nat (behind s) t u /\
                      (exists key, holder_of key (holders s) = Some u) /\
                      forall v, In v (standing s) -> ~ In u (has v)).
  { intro n. induction n as [|n IH]; intros t L [key H]; [lia|].
    destruct (existsb (fun v => existsb (Nat.eqb t) (has v)) (standing s)) eqn:E.
    - apply existsb_exists in E as [v [J E]]. apply existsb_exists in E as [x [M E]].
      apply Nat.eqb_eq in E as <-. destruct (a_holder_in_front s Good v J) as [u G].
      assert (B : behind s t u) by now exists v.
      pose proof (Rank t u B). pose proof (Below _ _ G). pose proof (Below _ _ H).
      destruct (IH u) as [z [C [Hz Nz]]]; [lia|now exists (wants v)|].
      exists z. split; [|now split]. eapply rt_trans; [apply rt_step; exact B|exact C].
    - exists t. split; [apply rt_refl|]. split; [now exists key|].
      intros v J M. assert (T : existsb (fun v => existsb (Nat.eqb t) (has v)) (standing s) = true).
      { apply existsb_exists. exists v. split; [exact J|]. apply existsb_exists.
        exists t. split; [exact M|apply Nat.eqb_refl]. }
      congruence. }
  destruct (Climb (S (top - rank first)) first) as [t [C [H N]]];
    [lia|now exists (wants w)|].
  exists t. now repeat split.
Qed.

(** * 7. A refusal is never a guess *)

(** A refused fiber has the file already, or it has a file that the holder in
    front of it waits for, itself or through others. *)
Theorem a_refusal_names_a_real_circle : forall me mine key call s s',
  ask me mine key call s = (Refused, s') ->
  s' = s /\
  exists first t, holder_of key (holders s) = Some first /\ In t mine /\
                  clos_refl_trans nat (behind s) first t.
Proof.
  intros me mine key call s s'. unfold ask.
  destruct (holder_of key (holders s)) as [holder|]; [|discriminate].
  destruct (closes_a_circle mine holder s) eqn:C; [|discriminate].
  intro H; inversion H; subst. split; [reflexivity|]. exists holder.
  unfold closes_a_circle in C. destruct mine as [|m mine]; [discriminate|].
  apply shares_iff in C as [t [I J]].
  destruct (waited_for_is_waited_for s' (standing s') [holder] (standing s') t) as [h [[<-|[]] Way]];
    [auto|exact J|]. now exists t.
Qed.

(** And every such fiber is refused. *)
Theorem a_real_circle_is_refused : forall me mine key call s first t,
  holder_of key (holders s) = Some first -> In t mine ->
  clos_refl_trans nat (behind s) first t ->
  ask me mine key call s = (Refused, s).
Proof.
  intros me mine key call s first t H I C. unfold ask. rewrite H.
  assert (closes_a_circle mine first s = true) as ->; [|reflexivity].
  unfold closes_a_circle. destruct mine as [|m mine]; [destruct I|].
  apply shares_iff. exists t. split; [exact I|].
  set (far := waited_for (standing s) (holders s) [first] (standing s)).
  assert (Closed : forall x y, behind s x y -> In x far -> In y far).
  { intros x y [w [J [M G]]] X. unfold far. eapply waited_for_is_closed;
      [apply le_n|exact J| |exact G]. apply shares_iff. now exists x. }
  assert (Start : In first far) by (apply waited_for_starts_with; now left).
  clearbody far. clear H I. apply clos_rt_rt1n in C.
  induction C as [x|x y z B _ IH]; [exact Start|]. apply IH. now apply (Closed x).
Qed.

Theorem a_fiber_without_files_is_never_refused : forall me key call s,
  fst (ask me [] key call s) <> Refused.
Proof.
  intros me key call s. unfold ask. destruct (holder_of key (holders s)); simpl; discriminate.
Qed.

(** * 8. From N fibers to N + 1 *)

Definition stands_behind (me : nat) (key : K) (ahead : nat) (s : lines) : Prop :=
  exists before later, line_of key s = before ++ me :: later /\ length before = ahead.

(** 1 when the event ends a turn with the file [key], else 0. *)
Definition ends_a_turn (key : K) (e : event) (s : lines) : nat :=
  match e with
  | Asks _ _ _ _ => 0
  | Leaves t file =>
    if same key file
    then
      match holder_of key (holders s) with
      | Some holder => if Nat.eqb holder t then 1 else 0
      | None => 0
      end
    else 0
  end.

(** [sees me key events s n]: turn [me] still waits for the file after
    [events], and saw [n] turns with the file end. *)
Inductive sees (me : nat) (key : K) : list event -> lines -> nat -> Prop :=
| sees_nothing s : sees me key [] s 0
| sees_next e events s n :
    may_happen e s -> In me (line_of key (after e s)) ->
    sees me key events (after e s) n ->
    sees me key (e :: events) s (ends_a_turn key e s + n).

Lemma one_event_seen : forall me key e s ahead,
  settled s -> stands_behind me key ahead s -> In me (line_of key (after e s)) ->
  exists fewer, stands_behind me key fewer (after e s) /\ ends_a_turn key e s + fewer <= ahead.
Proof.
  intros me key e s ahead S [before [later [E L]]] Still. destruct e as [t mine file call|t file]; simpl in *.
  - destruct (ask t mine file call s) as [reply s'] eqn:A. simpl in *. exists ahead. split; [|lia].
    destruct reply.
    + destruct (a_file_is_taken_at_once_only_when_nobody_waits _ _ _ _ _ _ S A) as [_ [_ [_ [_ Q]]]].
      exists before, later. now rewrite Q.
    + destruct (a_newcomer_stands_behind_everybody _ _ _ _ _ _ A) as [Q [N _]].
      destruct (same key file) eqn:K1.
      * apply same_iff in K1 as <-. exists before, (later ++ [t]). rewrite Q, E.
        rewrite <- app_assoc. now split.
      * apply same_false in K1. exists before, later. now rewrite N.
    + destruct (a_refusal_names_a_real_circle _ _ _ _ _ _ A) as [-> _]. now exists before, later.
  - destruct (holder_of file (holders s)) as [holder|] eqn:H.
    + destruct (Nat.eq_dec holder t) as [->|N].
      * destruct (leave t file s) as [next s'] eqn:Q. simpl in *.
        destruct (the_longest_waiter_is_next _ _ _ _ _ H Q) as [M O].
        destruct (same key file) eqn:K1.
        -- apply same_iff in K1 as <-. rewrite H, Nat.eqb_refl. rewrite E in M.
           destruct before as [|x before]; simpl in M.
           ++ destruct M as [_ [_ M]]. rewrite M in Still.
              pose proof (line_never_repeats key s S) as D. rewrite E in D. simpl in D.
              now inversion D.
           ++ destruct M as [_ [_ M]]. exists (length before). simpl in L. split; [|lia].
              now exists before, later.
        -- apply same_false in K1. exists ahead. split; [|lia].
           exists before, later. destruct (O key K1) as [-> _]. now split.
      * assert (Z : (if same key file
                     then match holder_of key (holders s) with
                          | Some h => if Nat.eqb h t then 1 else 0
                          | None => 0
                          end
                     else 0) = 0).
        { destruct (same key file) eqn:K1; [|reflexivity]. apply same_iff in K1 as ->.
          rewrite H. now apply Nat.eqb_neq in N as ->. }
        rewrite Z. destruct (a_turn_that_stops_waiting_changes_nothing_for_the_others t file s)
          as [_ [_ M]]; [congruence|].
        rewrite M in *. rewrite E in *.
        assert (Me : t <> me).
        { intros ->. now apply remove_In in Still. }
        rewrite remove_app in *. simpl. destruct (Nat.eq_dec t me); [contradiction|].
        exists (length (remove Nat.eq_dec t before)). split.
        -- eexists _, _. split; [|reflexivity]. rewrite M, E, remove_app. simpl.
           destruct (Nat.eq_dec t me); [contradiction|reflexivity].
        -- pose proof (remove_length_le Nat.eq_dec before t). lia.
    + assert (Z : (if same key file
                   then match holder_of key (holders s) with
                        | Some h => if Nat.eqb h t then 1 else 0
                        | None => 0
                        end
                   else 0) = 0).
      { destruct (same key file) eqn:K1; [|reflexivity]. apply same_iff in K1 as ->. now rewrite H. }
      rewrite Z. destruct (a_turn_that_stops_waiting_changes_nothing_for_the_others t file s)
        as [_ [_ M]]; [congruence|].
      rewrite M in *. rewrite E in *.
      assert (Me : t <> me).
      { intros ->. now apply remove_In in Still. }
      exists (length (remove Nat.eq_dec t before)). split.
      * eexists _, _. split; [|reflexivity]. rewrite M, E, remove_app. simpl.
        destruct (Nat.eq_dec t me); [contradiction|reflexivity].
      * pose proof (remove_length_le Nat.eq_dec before t). lia.
Qed.

(** However many fibers come later, a waiting fiber sees at most as many
    turns end as stood before it. The next one that ends is its own cue. *)
Theorem a_waiter_sees_only_the_turns_before_it : forall me key events s n ahead,
  settled s -> stands_behind me key ahead s -> sees me key events s n -> n <= ahead.
Proof.
  intros me key events s n ahead S B H. revert ahead S B.
  induction H as [s|e events s n M Still _ IH]; intros ahead S B; [lia|].
  destruct (one_event_seen me key e s ahead S B Still) as [fewer [B' L]].
  specialize (IH fewer (settled_after e s S M) B'). lia.
Qed.

(** One more fiber stands behind all the others: they wait as before, and it
    waits for one turn of each. *)
Theorem one_more_fiber_adds_one_turn_behind_it : forall me mine key call s s',
  ask me mine key call s = (Stands, s') ->
  stands_behind me key (length (line_of key s)) s' /\
  forall other ahead, stands_behind other key ahead s -> stands_behind other key ahead s'.
Proof.
  intros me mine key call s s' A.
  destruct (a_newcomer_stands_behind_everybody _ _ _ _ _ _ A) as [Q _]. split.
  - exists (line_of key s), []. now split.
  - intros other ahead [before [later [E L]]]. exists before, (later ++ [me]).
    rewrite Q, E, <- app_assoc. now split.
Qed.

(** A waiting turn stays in its line until it has the file or stops. *)
Theorem a_waiting_turn_is_never_lost : forall me key e s,
  settled s -> In me (line_of key s) ->
  In me (line_of key (after e s)) \/ holder_of key (holders (after e s)) = Some me \/
  exists file, e = Leaves me file.
Proof.
  intros me key e s S I. destruct e as [t mine file call|t file]; simpl.
  - left. destruct (ask t mine file call s) as [reply s'] eqn:A. simpl. destruct reply.
    + destruct (a_file_is_taken_at_once_only_when_nobody_waits _ _ _ _ _ _ S A) as [_ [_ [_ [_ Q]]]].
      now rewrite Q.
    + destruct (a_newcomer_stands_behind_everybody _ _ _ _ _ _ A) as [Q [N _]].
      destruct (same key file) eqn:K1.
      * apply same_iff in K1 as <-. rewrite Q. apply in_or_app. now left.
      * apply same_false in K1. now rewrite N.
    + now destruct (a_refusal_names_a_real_circle _ _ _ _ _ _ A) as [-> _].
  - destruct (Nat.eq_dec t me) as [->|N]; [right; right; now exists file|].
    destruct (holder_of file (holders s)) as [holder|] eqn:H.
    + destruct (Nat.eq_dec holder t) as [->|D].
      * destruct (leave t file s) as [next s'] eqn:Q. simpl.
        destruct (the_longest_waiter_is_next _ _ _ _ _ H Q) as [M O].
        destruct (same key file) eqn:K1.
        -- apply same_iff in K1 as <-. destruct (line_of key s) as [|x xs]; [destruct I|].
           destruct M as [_ [F M]]. destruct I as [->|I]; [right; now left|left; now rewrite M].
        -- apply same_false in K1. left. destruct (O key K1) as [-> _]. exact I.
      * left. destruct (a_turn_that_stops_waiting_changes_nothing_for_the_others t file s)
          as [_ [_ ->]]; [congruence|]. apply in_in_remove; [congruence|exact I].
    + left. destruct (a_turn_that_stops_waiting_changes_nothing_for_the_others t file s)
        as [_ [_ ->]]; [congruence|]. apply in_in_remove; [congruence|exact I].
Qed.

(** * 9. Why the question is asked *)

(** The same line without the question of section 2. *)
Definition wait_anyway (me : nat) (mine : list nat) (key : K) (call : P) (s : lines)
    : lines :=
  match holder_of key (holders s) with
  | None => mk_lines ((key, me) :: holders s) (standing s)
  | Some _ => mk_lines (holders s) (standing s ++ [mk_waiter me key mine call])
  end.

(** Two fibers that take two files in opposite orders: each has one and
    stands in the line of the other. Every turn with a file is waiting, so
    neither gives its file back by itself. *)
Theorem without_the_question_two_fibers_wait_for_each_other : forall a b call, a <> b ->
  let s := wait_anyway 4 [2] a call (wait_anyway 3 [1] b call
             (wait_anyway 2 [] b call (wait_anyway 1 [] a call nobody))) in
  standing s <> [] /\
  forall key t, holder_of key (holders s) = Some t ->
    exists w, In w (standing s) /\ In t (has w).
Proof.
  intros a b call N.
  assert (Ab : same a b = false) by now apply same_false.
  assert (Ba : same b a = false) by (apply same_false; congruence).
  unfold wait_anyway, nobody. simpl. rewrite Ba. simpl. rewrite same_refl. simpl.
  rewrite Ab, same_refl. simpl. split; [discriminate|].
  intros key t. destruct (same key b); [|destruct (same key a); [|discriminate]].
  - intro H; inversion H; subst. eexists. split; [right; left; reflexivity|]. now left.
  - intro H; inversion H; subst. eexists. split; [left; reflexivity|]. now left.
Qed.

(** With it the second of the two is refused at once, and the first one goes
    on when the second gives its file back. *)
Theorem the_second_of_two_opposite_fibers_is_refused : forall a b call, a <> b ->
  let s := snd (ask 3 [1] b call (snd (ask 2 [] b call (snd (ask 1 [] a call nobody))))) in
  ask 4 [2] a call s = (Refused, s) /\ option_map who (fst (leave 2 b s)) = Some 3.
Proof.
  intros a b call N.
  assert (Ab : same a b = false) by now apply same_false.
  assert (Ba : same b a = false) by (apply same_false; congruence).
  unfold ask, nobody. simpl. rewrite Ba. simpl. rewrite same_refl. simpl.
  unfold ask, leave, closes_a_circle. simpl. rewrite Ab, !same_refl. simpl.
  rewrite !same_refl. simpl. rewrite ?Ab, ?same_refl. simpl. now split.
Qed.

End Files.
