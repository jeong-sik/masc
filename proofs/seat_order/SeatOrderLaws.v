(** Who gets the next free seat of one model account, for any number of
    callers.

    An account answers a fixed number of requests at once. Every Keeper turn,
    judge and librarian call that shares it takes a seat or joins the line of
    its class. The functions of sections 1 to 3 are the whole decision of
    [Llm_provider.Slot_scheduler]. The scheduler keeps the mutex, the
    promises and the compare-and-set between a grant and a departure.

    A proof about one Keeper does not say what happens when another joins.
    The statements here are about lines of any length and callers that keep
    arriving:
    - a class is served oldest first, and no later arrival passes a waiter
      of the same class (7);
    - no seat is lost, handed out twice or left empty beside a waiter, in
      whatever order requests, grants, departures and new numbers come (8, 11);
    - while the run limit stays [L], a waiting request sees a bounded number
      of seats go to others, and one more request in its class raises that
      bound by a fixed number (9, 10);
    - without a run limit the highest waiting class is served first, so a
      lower class has no such bound (9.6). *)

From Stdlib Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Classes, lines and seats *)

Inductive seat_class : Type :=
| Priority
| Standard
| Background.

Definition all_seat_classes : list seat_class :=
  [ Priority; Standard; Background ].

Theorem all_seat_classes_complete_and_nodup :
  (forall c, In c all_seat_classes) /\ NoDup all_seat_classes.
Proof.
  split.
  - intros []; simpl; tauto.
  - repeat constructor; simpl; intuition discriminate.
Qed.

(** One class's waiters. [ln_back] holds the newest first, so joining costs
    one cons. *)
Record line (W : Type) : Type := mk_line
  { ln_front : list W
  ; ln_back : list W
  }.
Arguments mk_line {W} _ _.
Arguments ln_front {W} _.
Arguments ln_back {W} _.

Definition empty_line {W : Type} : line W := mk_line [] [].

(** The waiters of a line, oldest first. *)
Definition waiting_in {W : Type} (l : line W) : list W :=
  ln_front l ++ rev_append (ln_back l) [].

Definition line_is_empty {W : Type} (l : line W) : bool :=
  match ln_front l with
  | [] =>
    match ln_back l with
    | [] => true
    | _ :: _ => false
    end
  | _ :: _ => false
  end.

Definition join_line {W : Type} (w : W) (l : line W) : line W :=
  mk_line (ln_front l) (w :: ln_back l).

(** The oldest waiter that [claim] accepts, and those behind it. A waiter
    that gave up in the same instant refuses the claim and is dropped. *)
Fixpoint first_claimed {W : Type} (claim : W -> bool) (waiting : list W)
    : option W * list W :=
  match waiting with
  | [] => (None, [])
  | w :: later => if claim w then (Some w, later) else first_claimed claim later
  end.

Definition take_oldest {W : Type} (claim : W -> bool) (l : line W)
    : option W * line W :=
  match first_claimed claim (ln_front l) with
  | (Some w, later) => (Some w, mk_line later (ln_back l))
  | (None, _) =>
    match first_claimed claim (rev_append (ln_back l) []) with
    | (Some w, later) => (Some w, mk_line later [])
    | (None, _) => (None, empty_line)
    end
  end.

Fixpoint without_first {W : Type} (gone : W -> bool) (waiting : list W)
    : list W :=
  match waiting with
  | [] => []
  | w :: later => if gone w then later else w :: without_first gone later
  end.

(** [priority_run] counts priority grants made over a waiting standard
    request, [foreground_run] the grants made over a waiting background one.
    Both are counted only under a run limit. *)
Record seats (W : Type) : Type := mk_seats
  { priority_line : line W
  ; standard_line : line W
  ; background_line : line W
  ; priority_run : nat
  ; foreground_run : nat
  ; held : nat
  ; allowance : nat
  ; run_limit : option nat
  }.
Arguments mk_seats {W} _ _ _ _ _ _ _ _.
Arguments priority_line {W} _.
Arguments standard_line {W} _.
Arguments background_line {W} _.
Arguments priority_run {W} _.
Arguments foreground_run {W} _.
Arguments held {W} _.
Arguments allowance {W} _.
Arguments run_limit {W} _.

Definition open_seats {W : Type} (allowed : nat) (limit : option nat) : seats W :=
  mk_seats empty_line empty_line empty_line 0 0 0 allowed limit.

Definition line_of {W : Type} (c : seat_class) (s : seats W) : line W :=
  match c with
  | Priority => priority_line s
  | Standard => standard_line s
  | Background => background_line s
  end.

Definition with_line {W : Type} (c : seat_class) (l : line W) (s : seats W)
    : seats W :=
  match c with
  | Priority =>
    mk_seats l (standard_line s) (background_line s) (priority_run s)
      (foreground_run s) (held s) (allowance s) (run_limit s)
  | Standard =>
    mk_seats (priority_line s) l (background_line s) (priority_run s)
      (foreground_run s) (held s) (allowance s) (run_limit s)
  | Background =>
    mk_seats (priority_line s) (standard_line s) l (priority_run s)
      (foreground_run s) (held s) (allowance s) (run_limit s)
  end.

Definition with_runs {W : Type} (over_standard over_background : nat)
    (s : seats W) : seats W :=
  mk_seats (priority_line s) (standard_line s) (background_line s)
    over_standard over_background (held s) (allowance s) (run_limit s).

Definition with_held {W : Type} (n : nat) (s : seats W) : seats W :=
  mk_seats (priority_line s) (standard_line s) (background_line s)
    (priority_run s) (foreground_run s) n (allowance s) (run_limit s).

Definition nobody_waits {W : Type} (s : seats W) : bool :=
  line_is_empty (priority_line s) && line_is_empty (standard_line s)
  && line_is_empty (background_line s).

Definition waiting_count {W : Type} (s : seats W) : nat :=
  length (waiting_in (priority_line s)) + length (waiting_in (standard_line s))
  + length (waiting_in (background_line s)).

(** * 2. Which class is next *)

Definition limit_reached (limit : option nat) (run : nat) : bool :=
  match limit with
  | Some most => Nat.leb most run
  | None => false
  end.

(** Priority before standard before background. Under a limit [L] a standard
    request goes next after [L] priority grants passed it, and a background
    one after [L] grants of the other two did. *)
Definition next_class {W : Type} (s : seats W) : option seat_class :=
  let priority_waits := negb (line_is_empty (priority_line s)) in
  let standard_waits := negb (line_is_empty (standard_line s)) in
  let background_waits := negb (line_is_empty (background_line s)) in
  if background_waits
     && (limit_reached (run_limit s) (foreground_run s)
         || negb (priority_waits || standard_waits))
  then Some Background
  else if priority_waits
  then
    if standard_waits && limit_reached (run_limit s) (priority_run s)
    then Some Standard
    else Some Priority
  else if standard_waits
  then Some Standard
  else None.

(** A grant over a waiting lower class is counted; nothing is counted
    without a limit or without anyone passed. *)
Definition passed_over {W : Type} (s : seats W) (passed : line W) (run : nat)
    : nat :=
  match run_limit s with
  | Some _ => if line_is_empty passed then 0 else S run
  | None => 0
  end.

Definition count_grant {W : Type} (c : seat_class) (s : seats W) : seats W :=
  match c with
  | Priority =>
    with_runs (passed_over s (standard_line s) (priority_run s))
      (passed_over s (background_line s) (foreground_run s)) s
  | Standard =>
    with_runs 0 (passed_over s (background_line s) (foreground_run s)) s
  | Background => with_runs (priority_run s) 0 s
  end.

(** A run counts grants over somebody who is waiting. It starts again when
    that line is empty. *)
Definition settle_runs {W : Type} (s : seats W) : seats W :=
  with_runs
    (if line_is_empty (standard_line s) then 0 else priority_run s)
    (if line_is_empty (background_line s) then 0 else foreground_run s)
    s.

(** Each try that finds nobody to claim empties one line, so three tries
    reach every waiter. *)
Fixpoint grant_within {W A : Type} (claim : W -> bool) (tries : list A)
    (s : seats W) : option W * seats W :=
  match tries with
  | [] => (None, settle_runs s)
  | _ :: more =>
    let settled := settle_runs s in
    match next_class settled with
    | None => (None, settled)
    | Some c =>
      match take_oldest claim (line_of c settled) with
      | (Some w, later) => (Some w, count_grant c (with_line c later settled))
      | (None, emptied) => grant_within claim more (with_line c emptied settled)
      end
    end
  end.

Definition grant {W : Type} (claim : W -> bool) (s : seats W)
    : option W * seats W :=
  grant_within claim all_seat_classes s.

(** * 3. What a caller does *)

(** A free seat is taken at once only when nobody waits, so a newcomer never
    passes a waiter. *)
Definition seat_is_free {W : Type} (s : seats W) : bool :=
  Nat.ltb (held s) (allowance s) && nobody_waits s.

Definition take_free_seat {W : Type} (s : seats W) : seats W :=
  with_held (S (held s)) s.

Definition join {W : Type} (c : seat_class) (w : W) (s : seats W) : seats W :=
  with_line c (join_line w (line_of c s)) s.

(** One waiter of a line gives up. *)
Definition leave {W : Type} (gone : W -> bool) (c : seat_class) (s : seats W)
    : seats W :=
  settle_runs
    (with_line c (mk_line (without_first gone (waiting_in (line_of c s))) []) s).

(** A returned seat goes to the next waiter. Above a lowered allowance it is
    not handed on: the count comes down first. *)
Definition give_back {W : Type} (claim : W -> bool) (s : seats W)
    : option W * seats W :=
  if Nat.ltb (allowance s) (held s)
  then (None, with_held (Nat.pred (held s)) s)
  else
    match grant claim s with
    | (Some w, after) => (Some w, after)
    | (None, after) => (None, with_held (Nat.pred (held after)) after)
    end.

Fixpoint hand_out {W : Type} (claim : W -> bool) (free : nat) (s : seats W)
    : list W * seats W :=
  match free with
  | 0 => ([], s)
  | S rest =>
    match grant claim s with
    | (None, after) => ([], after)
    | (Some w, after) =>
      match hand_out claim rest (take_free_seat after) with
      | (others, last) => (w :: others, last)
      end
    end
  end.

(** New numbers for an account that may have holders and waiters. A raised
    allowance hands its new seats to waiters at once. *)
Definition set_allowance {W : Type} (claim : W -> bool) (allowed : nat)
    (limit : option nat) (s : seats W) : list W * seats W :=
  let runs_kept :=
    match limit with
    | Some _ => s
    | None => with_runs 0 0 s
    end in
  hand_out claim (allowed - held s)
    (mk_seats (priority_line s) (standard_line s) (background_line s)
       (priority_run runs_kept) (foreground_run runs_kept) (held s) allowed limit).

(** * 4. Lines keep arrival order *)

Lemma rev_append_nil : forall {W : Type} (l : list W), rev_append l [] = rev l.
Proof. intros. rewrite rev_append_rev. apply app_nil_r. Qed.

Lemma waiting_in_eq : forall {W : Type} (l : line W),
  waiting_in l = ln_front l ++ rev (ln_back l).
Proof. intros. unfold waiting_in. now rewrite rev_append_nil. Qed.

Lemma line_is_empty_iff : forall {W : Type} (l : line W),
  line_is_empty l = true <-> waiting_in l = [].
Proof.
  intros W [f b]. rewrite waiting_in_eq. unfold line_is_empty; simpl.
  destruct f as [|x f]; simpl.
  - destruct b as [|y b]; simpl; split; intro H; try reflexivity; try discriminate.
    destruct (rev b); discriminate.
  - split; discriminate.
Qed.

Lemma line_not_empty_iff : forall {W : Type} (l : line W),
  line_is_empty l = false <-> waiting_in l <> [].
Proof.
  intros W l. split.
  - intros H E. apply line_is_empty_iff in E. congruence.
  - intro H. destruct (line_is_empty l) eqn:E; [|reflexivity].
    apply line_is_empty_iff in E. contradiction.
Qed.

Theorem joining_goes_to_the_end : forall {W : Type} (w : W) (l : line W),
  waiting_in (join_line w l) = waiting_in l ++ [w].
Proof.
  intros. rewrite !waiting_in_eq. unfold join_line; simpl.
  now rewrite app_assoc.
Qed.

Lemma first_claimed_some : forall {W : Type} claim (waiting : list W) w later,
  first_claimed claim waiting = (Some w, later) ->
  claim w = true /\
  exists gone, waiting = gone ++ w :: later /\ Forall (fun x => claim x = false) gone.
Proof.
  intros W claim waiting. induction waiting as [|x rest IH]; simpl; intros w later H.
  - discriminate.
  - destruct (claim x) eqn:C.
    + inversion H; subst. split; [assumption|]. exists []. split; [reflexivity|constructor].
    + destruct (IH _ _ H) as [Hw [gone [-> Hg]]]. split; [assumption|].
      exists (x :: gone). split; [reflexivity|]. constructor; assumption.
Qed.

Lemma first_claimed_none : forall {W : Type} claim (waiting : list W) rest,
  first_claimed claim waiting = (None, rest) ->
  Forall (fun x => claim x = false) waiting.
Proof.
  intros W claim waiting. induction waiting as [|x later IH]; simpl; intros rest H.
  - constructor.
  - destruct (claim x) eqn:C; [discriminate|]. constructor; eauto.
Qed.

Lemma take_oldest_some : forall {W : Type} claim (l : line W) w later,
  take_oldest claim l = (Some w, later) ->
  claim w = true /\
  exists gone, waiting_in l = gone ++ w :: waiting_in later /\
               Forall (fun x => claim x = false) gone.
Proof.
  intros W claim [f b] w later. unfold take_oldest; simpl.
  destruct (first_claimed claim f) as [[x|] fl] eqn:F.
  - intro H; inversion H; subst.
    destruct (first_claimed_some _ _ _ _ F) as [Hw [gone [-> Hg]]].
    split; [assumption|]. exists gone. split; [|assumption].
    rewrite !waiting_in_eq; simpl. now rewrite <- app_assoc.
  - pose proof (first_claimed_none _ _ _ F) as Hf.
    destruct (first_claimed claim (rev_append b [])) as [[y|] bl] eqn:B.
    + intro H; inversion H; subst.
      destruct (first_claimed_some _ _ _ _ B) as [Hw [gone [Hb Hg]]].
      split; [assumption|]. exists (f ++ gone). split.
      * rewrite !waiting_in_eq; simpl. rewrite app_nil_r.
        rewrite rev_append_nil in Hb. rewrite Hb. now rewrite app_assoc.
      * apply Forall_app; split; assumption.
    + discriminate.
Qed.

Lemma take_oldest_none : forall {W : Type} claim (l : line W) rest,
  take_oldest claim l = (None, rest) ->
  Forall (fun x => claim x = false) (waiting_in l) /\ waiting_in rest = [].
Proof.
  intros W claim [f b] rest. unfold take_oldest; simpl.
  destruct (first_claimed claim f) as [[x|] fl] eqn:F; [discriminate|].
  destruct (first_claimed claim (rev_append b [])) as [[y|] bl] eqn:B; [discriminate|].
  intro H; inversion H; subst. split; [|reflexivity].
  rewrite waiting_in_eq; simpl. apply Forall_app; split.
  - eapply first_claimed_none; eassumption.
  - rewrite rev_append_nil in B. eapply first_claimed_none; eassumption.
Qed.

(** * 5. Reading a state after a change *)

Lemma seat_class_eq_dec : forall a b : seat_class, {a = b} + {a <> b}.
Proof. decide equality. Qed.

Lemma line_of_with_line_same : forall {W : Type} c (l : line W) s,
  line_of c (with_line c l s) = l.
Proof. intros W [] l s; reflexivity. Qed.

Lemma line_of_with_line_other : forall {W : Type} c d (l : line W) s,
  c <> d -> line_of d (with_line c l s) = line_of d s.
Proof. intros W [] [] l s H; try reflexivity; now elim H. Qed.

Lemma line_of_settle : forall {W : Type} c (s : seats W),
  line_of c (settle_runs s) = line_of c s.
Proof. intros W [] s; reflexivity. Qed.

Lemma line_of_count : forall {W : Type} c d (s : seats W),
  line_of d (count_grant c s) = line_of d s.
Proof. intros W [] [] s; reflexivity. Qed.

Lemma line_of_with_held : forall {W : Type} c n (s : seats W),
  line_of c (with_held n s) = line_of c s.
Proof. intros W [] n s; reflexivity. Qed.

Lemma run_limit_with_line : forall {W : Type} c (l : line W) s,
  run_limit (with_line c l s) = run_limit s.
Proof. intros W [] l s; reflexivity. Qed.

Lemma run_limit_settle : forall {W : Type} (s : seats W),
  run_limit (settle_runs s) = run_limit s.
Proof. reflexivity. Qed.

Lemma run_limit_count : forall {W : Type} c (s : seats W),
  run_limit (count_grant c s) = run_limit s.
Proof. intros W [] s; reflexivity. Qed.

Lemma held_with_line : forall {W : Type} c (l : line W) s,
  held (with_line c l s) = held s.
Proof. intros W [] l s; reflexivity. Qed.

Lemma allowance_with_line : forall {W : Type} c (l : line W) s,
  allowance (with_line c l s) = allowance s.
Proof. intros W [] l s; reflexivity. Qed.

Lemma held_count : forall {W : Type} c (s : seats W),
  held (count_grant c s) = held s.
Proof. intros W [] s; reflexivity. Qed.

Lemma allowance_count : forall {W : Type} c (s : seats W),
  allowance (count_grant c s) = allowance s.
Proof. intros W [] s; reflexivity. Qed.

Lemma nobody_waits_iff : forall {W : Type} (s : seats W),
  nobody_waits s = true <-> forall c, waiting_in (line_of c s) = [].
Proof.
  intros W s. unfold nobody_waits. rewrite !andb_true_iff, !line_is_empty_iff. split.
  - intros [[P S] B] []; assumption.
  - intro H. repeat split; [apply (H Priority)|apply (H Standard)|apply (H Background)].
Qed.

(** * 6. The next class is one that waits, and by which rule *)

Lemma next_class_none_iff : forall {W : Type} (s : seats W),
  next_class s = None <-> nobody_waits s = true.
Proof.
  intros W s. unfold next_class, nobody_waits.
  destruct (line_is_empty (priority_line s)), (line_is_empty (standard_line s)),
    (line_is_empty (background_line s)), (limit_reached (run_limit s) (foreground_run s)),
    (limit_reached (run_limit s) (priority_run s)); simpl;
    split; intro H; try reflexivity; discriminate.
Qed.

Lemma next_class_waits : forall {W : Type} (s : seats W) c,
  next_class s = Some c -> line_is_empty (line_of c s) = false.
Proof.
  intros W s c. unfold next_class.
  destruct (line_is_empty (priority_line s)) eqn:P, (line_is_empty (standard_line s)) eqn:S,
    (line_is_empty (background_line s)) eqn:B, (limit_reached (run_limit s) (foreground_run s)),
    (limit_reached (run_limit s) (priority_run s)); simpl;
    intro H; inversion H; subst; simpl; assumption.
Qed.

(** Background goes next only when its run is up or nobody else waits. *)
Lemma next_class_background : forall {W : Type} (s : seats W),
  next_class s = Some Background ->
  limit_reached (run_limit s) (foreground_run s) = true \/
  (line_is_empty (priority_line s) = true /\ line_is_empty (standard_line s) = true).
Proof.
  intros W s. unfold next_class.
  destruct (line_is_empty (priority_line s)), (line_is_empty (standard_line s)),
    (line_is_empty (background_line s)), (limit_reached (run_limit s) (foreground_run s)),
    (limit_reached (run_limit s) (priority_run s)); simpl;
    intro H; try discriminate; auto.
Qed.

(** Over a waiting background request, another class goes next only while
    the foreground run is not up. *)
Lemma next_class_foreground : forall {W : Type} (s : seats W) c,
  next_class s = Some c -> c <> Background ->
  line_is_empty (background_line s) = false ->
  limit_reached (run_limit s) (foreground_run s) = false.
Proof.
  intros W s c. unfold next_class. intros H Hc B. rewrite B in H. simpl in H.
  destruct (limit_reached (run_limit s) (foreground_run s)); [|reflexivity].
  simpl in H. inversion H; subst. now elim Hc.
Qed.

(** Over a waiting standard request, priority goes next only while the
    priority run is not up. *)
Lemma next_class_priority : forall {W : Type} (s : seats W),
  next_class s = Some Priority ->
  line_is_empty (standard_line s) = false ->
  limit_reached (run_limit s) (priority_run s) = false.
Proof.
  intros W s. unfold next_class. intros H S. rewrite S in H.
  destruct (line_is_empty (priority_line s)), (line_is_empty (background_line s)),
    (limit_reached (run_limit s) (foreground_run s)),
    (limit_reached (run_limit s) (priority_run s)); simpl in H;
    try discriminate; reflexivity.
Qed.

(** Over a waiting priority request, standard goes next only when the
    priority run is up. *)
Lemma next_class_standard : forall {W : Type} (s : seats W),
  next_class s = Some Standard ->
  line_is_empty (priority_line s) = false ->
  limit_reached (run_limit s) (priority_run s) = true.
Proof.
  intros W s. unfold next_class. intros H P. rewrite P in H.
  destruct (line_is_empty (standard_line s)), (line_is_empty (background_line s)),
    (limit_reached (run_limit s) (foreground_run s)),
    (limit_reached (run_limit s) (priority_run s)); simpl in H;
    try discriminate; reflexivity.
Qed.

(** * 7. One grant *)

(** How many lines still hold somebody. Every unsuccessful try empties one. *)
Definition lines_left {W : Type} (s : seats W) : nat :=
  (if line_is_empty (priority_line s) then 0 else 1)
  + (if line_is_empty (standard_line s) then 0 else 1)
  + (if line_is_empty (background_line s) then 0 else 1).

Lemma lines_left_settle : forall {W : Type} (s : seats W),
  lines_left (settle_runs s) = lines_left s.
Proof. reflexivity. Qed.

Lemma lines_left_emptied : forall {W : Type} c (l : line W) s,
  line_is_empty (line_of c s) = false -> line_is_empty l = true ->
  S (lines_left (with_line c l s)) = lines_left s.
Proof.
  intros W c l s H E. unfold lines_left.
  destruct c; simpl in *; rewrite H, E;
    destruct (line_is_empty (priority_line s)), (line_is_empty (standard_line s)),
      (line_is_empty (background_line s)); simpl; lia.
Qed.

Lemma lines_left_zero : forall {W : Type} (s : seats W),
  lines_left s = 0 -> forall c, waiting_in (line_of c s) = [].
Proof.
  intros W s H. apply nobody_waits_iff. unfold lines_left in H. unfold nobody_waits.
  destruct (line_is_empty (priority_line s)), (line_is_empty (standard_line s)),
    (line_is_empty (background_line s)); simpl in *; try reflexivity; lia.
Qed.

(** What one line looks like after a grant to somebody else: untouched, or
    emptied because everybody in it had given up. *)
Definition kept_or_all_gone {W : Type} (claim : W -> bool) (before after : line W)
    : Prop :=
  waiting_in after = waiting_in before \/
  (Forall (fun x => claim x = false) (waiting_in before) /\ waiting_in after = []).

Lemma kept_or_all_gone_trans : forall {W : Type} claim (a b c : line W),
  kept_or_all_gone claim a b -> kept_or_all_gone claim b c -> kept_or_all_gone claim a c.
Proof.
  intros W claim a b c [H1|[F1 E1]] [H2|[F2 E2]]; unfold kept_or_all_gone.
  - left. congruence.
  - right. rewrite <- H1. auto.
  - right. split; [assumption|]. congruence.
  - right. auto.
Qed.

Lemma grant_within_some : forall {W A : Type} claim (tries : list A) (s : seats W) w after,
  grant_within claim tries s = (Some w, after) ->
  claim w = true /\
  exists c gone,
    waiting_in (line_of c s) = gone ++ w :: waiting_in (line_of c after) /\
    Forall (fun x => claim x = false) gone /\
    forall d, d <> c -> kept_or_all_gone claim (line_of d s) (line_of d after).
Proof.
  intros W A claim tries. induction tries as [|t more IH]; intros s w after; simpl.
  - discriminate.
  - destruct (next_class (settle_runs s)) as [c|] eqn:N; [|discriminate].
    rewrite line_of_settle.
    destruct (take_oldest claim (line_of c s)) as [[x|] later] eqn:T.
    + intro H; inversion H; subst.
      destruct (take_oldest_some _ _ _ _ T) as [Hw [gone [Hl Hg]]].
      split; [assumption|]. exists c, gone.
      rewrite line_of_count, line_of_with_line_same.
      split; [assumption|]. split; [assumption|].
      intros d Hd. left. rewrite line_of_count, line_of_with_line_other by congruence.
      now rewrite line_of_settle.
    + intro H. destruct (take_oldest_none _ _ _ T) as [Hall Hempty].
      destruct (IH _ _ _ H) as [Hw [c' [gone [Hl [Hg Ho]]]]].
      split; [assumption|].
      destruct (seat_class_eq_dec c c') as [<-|Hc].
      * rewrite line_of_with_line_same, Hempty in Hl. destruct gone; discriminate.
      * exists c', gone. rewrite line_of_with_line_other, line_of_settle in Hl by assumption.
        split; [assumption|]. split; [assumption|]. intros d Hd.
        destruct (seat_class_eq_dec c d) as [<-|Hcd].
        { specialize (Ho c Hd). rewrite line_of_with_line_same in Ho.
          right. split; [assumption|].
          destruct Ho as [Ho|[_ Ho]]; [now rewrite Ho|assumption]. }
        { specialize (Ho d Hd).
          now rewrite line_of_with_line_other, line_of_settle in Ho by assumption. }
Qed.

Lemma grant_within_none : forall {W A : Type} claim (tries : list A) (s : seats W) after,
  lines_left s <= length tries ->
  grant_within claim tries s = (None, after) ->
  forall c, Forall (fun x => claim x = false) (waiting_in (line_of c s)) /\
            waiting_in (line_of c after) = [].
Proof.
  intros W A claim tries. induction tries as [|t more IH]; intros s after Hn; simpl in *.
  - intro H; inversion H; subst. intro c. rewrite line_of_settle.
    assert (E : waiting_in (line_of c s) = []) by (apply lines_left_zero; lia).
    rewrite E. split; [constructor|reflexivity].
  - destruct (next_class (settle_runs s)) as [c|] eqn:N.
    + pose proof (next_class_waits _ _ N) as Hwaits. rewrite line_of_settle in Hwaits.
      rewrite line_of_settle.
      destruct (take_oldest claim (line_of c s)) as [[x|] later] eqn:T; [discriminate|].
      destruct (take_oldest_none _ _ _ T) as [Hall Hempty].
      intros H d.
      assert (Hl : lines_left (with_line c later (settle_runs s)) <= length more).
      { pose proof (lines_left_emptied c later (settle_runs s)) as L.
        rewrite line_of_settle, lines_left_settle in L.
        specialize (L Hwaits (proj2 (line_is_empty_iff later) Hempty)). lia. }
      destruct (IH _ _ Hl H d) as [Fd Ed].
      split; [|assumption].
      destruct (seat_class_eq_dec c d) as [<-|Hcd]; [assumption|].
      now rewrite line_of_with_line_other, line_of_settle in Fd by assumption.
    + intro H; inversion H; subst. intro c. rewrite line_of_settle.
      apply next_class_none_iff in N. rewrite nobody_waits_iff in N.
      specialize (N c). rewrite line_of_settle in N. rewrite N.
      split; [constructor|reflexivity].
Qed.

Lemma lines_left_at_most_three : forall {W : Type} (s : seats W), lines_left s <= 3.
Proof.
  intros W s. unfold lines_left.
  destruct (line_is_empty (priority_line s)), (line_is_empty (standard_line s)),
    (line_is_empty (background_line s)); simpl; lia.
Qed.

(** The seat goes to the oldest live waiter of one class. Those behind it
    keep their places, and the other classes lose only waiters that had
    given up. *)
Theorem a_seat_goes_to_the_oldest_of_its_class :
  forall {W : Type} claim (s : seats W) w after,
  grant claim s = (Some w, after) ->
  claim w = true /\
  exists c gone,
    waiting_in (line_of c s) = gone ++ w :: waiting_in (line_of c after) /\
    Forall (fun x => claim x = false) gone /\
    forall d, d <> c -> kept_or_all_gone claim (line_of d s) (line_of d after).
Proof. intros. eapply grant_within_some; eassumption. Qed.

(** Nobody gets the seat only when nobody is left to take it. *)
Theorem a_seat_is_left_only_when_nobody_waits :
  forall {W : Type} claim (s : seats W) after,
  grant claim s = (None, after) ->
  forall c, Forall (fun x => claim x = false) (waiting_in (line_of c s)) /\
            waiting_in (line_of c after) = [].
Proof.
  intros W claim s after H. eapply grant_within_none; [|exact H].
  simpl. apply lines_left_at_most_three.
Qed.

Lemma grant_within_numbers : forall {W A : Type} claim (tries : list A) (s : seats W) r after,
  grant_within claim tries s = (r, after) ->
  held after = held s /\ allowance after = allowance s /\ run_limit after = run_limit s.
Proof.
  intros W A claim tries. induction tries as [|t more IH]; intros s r after; simpl.
  - intro H; inversion H; subst; auto.
  - destruct (next_class (settle_runs s)) as [c|].
    + destruct (take_oldest claim (line_of c (settle_runs s))) as [[x|] later].
      * intro H; inversion H; subst.
        rewrite held_count, allowance_count, run_limit_count, held_with_line,
          allowance_with_line, run_limit_with_line. auto.
      * intro H. destruct (IH _ _ _ H) as [A1 [A2 A3]].
        rewrite held_with_line in A1. rewrite allowance_with_line in A2.
        rewrite run_limit_with_line in A3. auto.
    + intro H; inversion H; subst; auto.
Qed.

Lemma grant_numbers : forall {W : Type} claim (s : seats W) r after,
  grant claim s = (r, after) ->
  held after = held s /\ allowance after = allowance s /\ run_limit after = run_limit s.
Proof. intros. eapply grant_within_numbers; eassumption. Qed.

(** * 8. Seats are neither lost nor invented *)

Theorem a_free_seat_is_within_the_allowance : forall {W : Type} (s : seats W),
  seat_is_free s = true ->
  held (take_free_seat s) <= allowance (take_free_seat s) /\
  forall c, waiting_in (line_of c s) = [].
Proof.
  intros W s H. unfold seat_is_free in H. apply andb_true_iff in H as [L N].
  apply Nat.ltb_lt in L. split; [simpl; lia|]. now apply nobody_waits_iff.
Qed.

(** A returned seat is passed on or given up, one for one. *)
Theorem a_returned_seat_is_passed_on_or_given_up :
  forall {W : Type} claim (s : seats W) r after,
  0 < held s -> give_back claim s = (r, after) ->
  allowance after = allowance s /\
  match r with
  | Some _ => held after = held s /\ held s <= allowance s
  | None => S (held after) = held s
  end.
Proof.
  intros W claim s r after Hpos. unfold give_back.
  destruct (Nat.ltb (allowance s) (held s)) eqn:L.
  - intro H; inversion H; subst; simpl. split; [reflexivity|lia].
  - apply Nat.ltb_ge in L.
    destruct (grant claim s) as [[w|] middle] eqn:G; intro H; inversion H; subst;
      destruct (grant_numbers _ _ _ _ G) as [A1 [A2 _]].
    + auto.
    + simpl. rewrite A1. split; [assumption|lia].
Qed.

(** Nobody is kept waiting beside an unused seat: a seat is given up only
    above a lowered allowance or with every line empty. *)
Theorem a_seat_is_given_up_only_without_need :
  forall {W : Type} claim (s : seats W) after,
  give_back claim s = (None, after) ->
  allowance s < held s \/ forall c, waiting_in (line_of c after) = [].
Proof.
  intros W claim s after. unfold give_back.
  destruct (Nat.ltb (allowance s) (held s)) eqn:L.
  - intros _. left. now apply Nat.ltb_lt.
  - destruct (grant claim s) as [[w|] middle] eqn:G; [discriminate|].
    intro H; inversion H; subst. right. intro c. rewrite line_of_with_held.
    apply (a_seat_is_left_only_when_nobody_waits _ _ _ G c).
Qed.

Lemma hand_out_numbers : forall {W : Type} claim free (s : seats W) woken after,
  hand_out claim free s = (woken, after) ->
  held after = held s + length woken /\ length woken <= free /\
  allowance after = allowance s.
Proof.
  intros W claim free. induction free as [|free IH]; intros s woken after; simpl.
  - intro H; inversion H; subst; simpl. lia.
  - destruct (grant claim s) as [[w|] middle] eqn:G;
      destruct (grant_numbers _ _ _ _ G) as [A1 [A2 _]].
    + destruct (hand_out claim free (take_free_seat middle)) as [others last] eqn:R.
      intro H; inversion H; subst. destruct (IH _ _ _ R) as [B1 [B2 B3]].
      simpl in *. lia.
    + intro H; inversion H; subst; simpl. lia.
Qed.

Lemma hand_out_leaves_nobody : forall {W : Type} claim free (s : seats W) woken after,
  hand_out claim free s = (woken, after) -> length woken < free ->
  forall c, waiting_in (line_of c after) = [].
Proof.
  intros W claim free. induction free as [|free IH]; intros s woken after; simpl.
  - lia.
  - destruct (grant claim s) as [[w|] middle] eqn:G.
    + destruct (hand_out claim free (take_free_seat middle)) as [others last] eqn:R.
      intro H; inversion H; subst; simpl. intro L. eapply IH; [exact R|lia].
    + intro H; inversion H; subst. intros _ c.
      apply (a_seat_is_left_only_when_nobody_waits _ _ _ G c).
Qed.

(** A changed allowance never puts more callers on the account than it
    allows, except those already there, and wakes as many as fit. *)
Theorem a_changed_allowance_fills_exactly_the_new_seats :
  forall {W : Type} claim allowed limit (s : seats W) woken after,
  set_allowance claim allowed limit s = (woken, after) ->
  allowance after = allowed /\
  held after = held s + length woken /\
  held after <= Nat.max (held s) allowed /\
  (held after < allowed -> forall c, waiting_in (line_of c after) = []).
Proof.
  intros W claim allowed limit s woken after H. unfold set_allowance in H.
  destruct (hand_out_numbers _ _ _ _ _ H) as [A1 [A2 A3]]. simpl in A1, A3.
  split; [assumption|]. split; [assumption|]. split; [lia|].
  intros L c. eapply hand_out_leaves_nobody; [exact H|lia].
Qed.

(** * 9. How often a waiting request is passed *)

(** The same lines and runs with other numbers of taken and allowed seats. *)
Definition with_numbers {W : Type} (taken allowed : nat) (s : seats W) : seats W :=
  mk_seats (priority_line s) (standard_line s) (background_line s)
    (priority_run s) (foreground_run s) taken allowed (run_limit s).

(** What can happen to an account while one request waits and the run limit
    stays the same: others join any class, others leave their line, seats are
    taken, returned, added or removed, and a free seat is handed on. [claim]
    refuses the requests that gave up and are still in line. *)
Inductive event (W : Type) : Type :=
| Joins (c : seat_class) (w : W)
| Leaves (c : seat_class) (gone : W -> bool)
| Numbers_change (taken allowed : nat)
| Seat_freed (claim : W -> bool).
Arguments Joins {W} _ _.
Arguments Leaves {W} _ _.
Arguments Numbers_change {W} _ _.
Arguments Seat_freed {W} _.

(** [passed me events s n]: [me] is still waiting after [events], and [n]
    seats went to others meanwhile. *)
Inductive passed {W : Type} (me : W) : list (event W) -> seats W -> nat -> Prop :=
| passed_so_far s : passed me [] s 0
| passed_joins c x events s n :
    passed me events (join c x s) n -> passed me (Joins c x :: events) s n
| passed_leaves c gone events s n :
    gone me = false -> passed me events (leave gone c s) n ->
    passed me (Leaves c gone :: events) s n
| passed_numbers taken allowed events s n :
    passed me events (with_numbers taken allowed s) n ->
    passed me (Numbers_change taken allowed :: events) s n
| passed_by x claim after events s n :
    claim me = true -> grant claim s = (Some x, after) -> x <> me ->
    passed me events after n -> passed me (Seat_freed claim :: events) s (S n).

(** Where [me] stands: [ahead] older requests of its class are before it. *)
Definition stands {W : Type} (me : W) (c : seat_class) (ahead : nat) (s : seats W)
    : Prop :=
  exists before later,
    waiting_in (line_of c s) = before ++ me :: later /\ length before = ahead.

Lemma stands_waits : forall {W : Type} (me : W) c ahead s,
  stands me c ahead s -> line_is_empty (line_of c s) = false.
Proof.
  intros W me c ahead s [before [later [E _]]]. apply line_not_empty_iff. rewrite E.
  destruct before; discriminate.
Qed.

Lemma stands_join : forall {W : Type} (me : W) c ahead s d x,
  stands me c ahead s -> stands me c ahead (join d x s).
Proof.
  intros W me c ahead s d x [before [later [E L]]]. unfold join, stands.
  destruct (seat_class_eq_dec d c) as [->|H].
  - rewrite line_of_with_line_same, joining_goes_to_the_end, E.
    exists before, (later ++ [x]). split; [|assumption]. now rewrite <- app_assoc.
  - rewrite line_of_with_line_other by assumption. eauto.
Qed.

Lemma stands_numbers : forall {W : Type} (me : W) c ahead s taken allowed,
  stands me c ahead s -> stands me c ahead (with_numbers taken allowed s).
Proof. intros W me [] ahead s taken allowed St; exact St. Qed.

Lemma without_first_keeps : forall {W : Type} gone (before : list W) me later,
  gone me = false ->
  exists before' later',
    without_first gone (before ++ me :: later) = before' ++ me :: later' /\
    length before' <= length before.
Proof.
  intros W gone before me later Hme. induction before as [|x before IH]; simpl.
  - rewrite Hme. exists [], (without_first gone later). split; [reflexivity|simpl; lia].
  - destruct (gone x).
    + exists before, later. split; [reflexivity|lia].
    + destruct IH as [b [l [E L]]]. rewrite E. exists (x :: b), l. split; [reflexivity|simpl; lia].
Qed.

Lemma stands_leave : forall {W : Type} (me : W) c ahead s d gone,
  gone me = false -> stands me c ahead s ->
  exists fewer, fewer <= ahead /\ stands me c fewer (leave gone d s).
Proof.
  intros W me c ahead s d gone Hme [before [later [E L]]]. unfold leave, stands.
  destruct (seat_class_eq_dec d c) as [->|H].
  - destruct (without_first_keeps gone before me later Hme) as [b [l [E' L']]].
    exists (length b). split; [lia|]. exists b, l. split; [|reflexivity].
    rewrite line_of_settle, line_of_with_line_same, E.
    unfold waiting_in; simpl. now rewrite app_nil_r.
  - exists ahead. split; [lia|]. exists before, later.
    rewrite line_of_settle, line_of_with_line_other by assumption. auto.
Qed.

(** ** 9.1 The tries behind one grant *)

(** Classes whose waiters have all given up are emptied on the way to the
    class that is served. *)
Inductive tried {W : Type} (claim : W -> bool) (x : W) : seats W -> seats W -> Prop :=
| tried_served s c later :
    next_class (settle_runs s) = Some c ->
    take_oldest claim (line_of c s) = (Some x, later) ->
    tried claim x s (count_grant c (with_line c later (settle_runs s)))
| tried_emptied s c emptied after :
    next_class (settle_runs s) = Some c ->
    take_oldest claim (line_of c s) = (None, emptied) ->
    tried claim x (with_line c emptied (settle_runs s)) after ->
    tried claim x s after.

Lemma grant_is_tried : forall {W : Type} claim (s : seats W) x after,
  grant claim s = (Some x, after) -> tried claim x s after.
Proof.
  intros W claim s x after. unfold grant. generalize all_seat_classes as tries.
  intro tries. revert s. induction tries as [|t more IH]; intros s; simpl; [discriminate|].
  destruct (next_class (settle_runs s)) as [c|] eqn:N; [|discriminate].
  rewrite line_of_settle.
  destruct (take_oldest claim (line_of c s)) as [[y|] later] eqn:T; intro H.
  - inversion H; subst. now apply tried_served.
  - eapply tried_emptied; [exact N|exact T|now apply IH].
Qed.

Lemma split_before : forall {W : Type} (me x : W) gone before later rest,
  before ++ me :: rest = gone ++ x :: later -> ~ In me gone -> x <> me ->
  exists between, before = gone ++ x :: between /\ later = between ++ me :: rest.
Proof.
  intros W me x gone. induction gone as [|g gone IH]; intros [|b before] later rest E Hg Hx;
    simpl in E; inversion E; subst.
  - now elim Hx.
  - exists before. split; reflexivity.
  - elim Hg. now left.
  - destruct (IH before later rest H1) as [between [-> ->]]; [|assumption|].
    + intro I. apply Hg. now right.
    + exists between. split; reflexivity.
Qed.

(** A seat given to somebody else of its own class brings [me] forward. *)
Lemma own_line_served : forall {W : Type} (me x : W) claim c ahead s later,
  stands me c ahead s -> claim me = true -> x <> me ->
  take_oldest claim (line_of c s) = (Some x, later) ->
  exists fewer, fewer < ahead /\
    stands me c fewer (count_grant c (with_line c later (settle_runs s))).
Proof.
  intros W me x claim c ahead s later [before [rest [E L]]] Hme Hx T.
  destruct (take_oldest_some _ _ _ _ T) as [_ [gone [Hl Hg]]]. rewrite E in Hl.
  destruct (split_before me x gone before (waiting_in later) rest Hl) as [between [B R]];
    [|assumption|].
  - intro I. rewrite Forall_forall in Hg. specialize (Hg _ I). congruence.
  - exists (length between). split.
    + rewrite <- L, B, length_app. simpl. lia.
    + exists between, rest. rewrite line_of_count, line_of_with_line_same.
      split; [assumption|reflexivity].
Qed.

Lemma own_line_is_not_emptied : forall {W : Type} (me : W) claim c ahead s emptied,
  stands me c ahead s -> claim me = true ->
  take_oldest claim (line_of c s) = (None, emptied) -> False.
Proof.
  intros W me claim c ahead s emptied [before [rest [E _]]] Hme T.
  destruct (take_oldest_none _ _ _ T) as [H _]. rewrite E, Forall_forall in H.
  specialize (H me). rewrite H in Hme; [discriminate|]. apply in_or_app. right. now left.
Qed.

Lemma other_line_served : forall {W : Type} (me : W) c d ahead s later,
  stands me c ahead s -> d <> c ->
  stands me c ahead (count_grant d (with_line d later (settle_runs s))).
Proof.
  intros W me c d ahead s later [before [rest [E L]]] H. exists before, rest.
  rewrite line_of_count, line_of_with_line_other, line_of_settle by assumption. auto.
Qed.

Lemma other_line_emptied : forall {W : Type} (me : W) c d ahead s emptied,
  stands me c ahead s -> d <> c -> stands me c ahead (with_line d emptied (settle_runs s)).
Proof.
  intros W me c d ahead s emptied [before [rest [E L]]] H. exists before, rest.
  rewrite line_of_with_line_other, line_of_settle by assumption. auto.
Qed.

(** ** 9.2 Counting down *)

(** If joining, leaving and other numbers never raise [wait], and every seat
    that goes to somebody else lowers it, then it bounds how often [me] is
    passed. *)
Lemma passes_are_bounded :
  forall {W : Type} (me : W) c (fits : seats W -> Prop) (may_happen : event W -> Prop)
         (wait : nat -> seats W -> nat),
  (forall d x s ahead, fits s -> may_happen (Joins d x) -> stands me c ahead s ->
     fits (join d x s) /\ wait ahead (join d x s) <= wait ahead s) ->
  (forall d gone s ahead fewer, fits s -> fewer <= ahead ->
     stands me c fewer (leave gone d s) ->
     fits (leave gone d s) /\ wait fewer (leave gone d s) <= wait ahead s) ->
  (forall taken allowed s ahead, fits s ->
     fits (with_numbers taken allowed s) /\
     wait ahead (with_numbers taken allowed s) <= wait ahead s) ->
  (forall claim x s after, tried claim x s after -> claim me = true -> x <> me ->
     forall ahead, fits s -> stands me c ahead s ->
     fits after /\
     exists fewer, stands me c fewer after /\ S (wait fewer after) <= wait ahead s) ->
  forall events s n, passed me events s n ->
  forall ahead, Forall may_happen events -> fits s -> stands me c ahead s ->
  n <= wait ahead s.
Proof.
  intros W me c fits may_happen wait Hjoin Hleave Hnumbers Hgrant events s n P.
  induction P as [s|d x events s n _ IH|d gone events s n Hme _ IH
                 |taken allowed events s n _ IH
                 |x claim after events s n Hme G Hx _ IH];
    intros ahead Hall Hfits St.
  - lia.
  - inversion Hall as [|e es He Hes]; subst.
    destruct (Hjoin d x s ahead Hfits He St) as [Hfits' Hle].
    specialize (IH ahead Hes Hfits' (stands_join _ _ _ _ _ _ St)). lia.
  - inversion Hall as [|e es _ Hes]; subst.
    destruct (stands_leave me c ahead s d gone Hme St) as [fewer [Hf St']].
    destruct (Hleave d gone s ahead fewer Hfits Hf St') as [Hfits' Hle].
    specialize (IH fewer Hes Hfits' St'). lia.
  - inversion Hall as [|e es _ Hes]; subst.
    destruct (Hnumbers taken allowed s ahead Hfits) as [Hfits' Hle].
    specialize (IH ahead Hes Hfits' (stands_numbers _ _ _ _ _ _ St)). lia.
  - inversion Hall as [|e es _ Hes]; subst.
    destruct (Hgrant claim x s after (grant_is_tried _ _ _ _ G) Hme Hx ahead Hfits St)
      as [Hfits' [fewer [St' Hle]]].
    specialize (IH fewer Hes Hfits' St'). lia.
Qed.

Lemma anything_may_happen : forall {W : Type} (events : list (event W)),
  Forall (fun _ => True) events.
Proof. intros W events. induction events; constructor; auto. Qed.

(** What joining, leaving and settling do to the two runs. *)
Lemma run_limit_join : forall {W : Type} (s : seats W) c x,
  run_limit (join c x s) = run_limit s.
Proof. intros W s [] x; reflexivity. Qed.

Lemma run_limit_leave : forall {W : Type} (s : seats W) c gone,
  run_limit (leave gone c s) = run_limit s.
Proof. intros W s [] gone; reflexivity. Qed.

Lemma priority_run_join : forall {W : Type} (s : seats W) c x,
  priority_run (join c x s) = priority_run s.
Proof. intros W s [] x; reflexivity. Qed.

Lemma foreground_run_join : forall {W : Type} (s : seats W) c x,
  foreground_run (join c x s) = foreground_run s.
Proof. intros W s [] x; reflexivity. Qed.

Lemma priority_run_with_line : forall {W : Type} c (l : line W) s,
  priority_run (with_line c l s) = priority_run s.
Proof. intros W [] l s; reflexivity. Qed.

Lemma foreground_run_with_line : forall {W : Type} c (l : line W) s,
  foreground_run (with_line c l s) = foreground_run s.
Proof. intros W [] l s; reflexivity. Qed.

Lemma priority_run_settle_le : forall {W : Type} (s : seats W),
  priority_run (settle_runs s) <= priority_run s.
Proof. intros W s. simpl. destruct (line_is_empty (standard_line s)); lia. Qed.

Lemma foreground_run_settle_le : forall {W : Type} (s : seats W),
  foreground_run (settle_runs s) <= foreground_run s.
Proof. intros W s. simpl. destruct (line_is_empty (background_line s)); lia. Qed.

Lemma priority_run_settle_waiting : forall {W : Type} (s : seats W),
  line_is_empty (line_of Standard s) = false ->
  priority_run (settle_runs s) = priority_run s.
Proof. intros W s H. simpl in *. now rewrite H. Qed.

Lemma foreground_run_settle_waiting : forall {W : Type} (s : seats W),
  line_is_empty (line_of Background s) = false ->
  foreground_run (settle_runs s) = foreground_run s.
Proof. intros W s H. simpl in *. now rewrite H. Qed.

Lemma priority_run_leave_le : forall {W : Type} (s : seats W) c gone,
  priority_run (leave gone c s) <= priority_run s.
Proof.
  intros W s c gone. unfold leave.
  eapply Nat.le_trans; [apply priority_run_settle_le|]. now rewrite priority_run_with_line.
Qed.

Lemma foreground_run_leave_le : forall {W : Type} (s : seats W) c gone,
  foreground_run (leave gone c s) <= foreground_run s.
Proof.
  intros W s c gone. unfold leave.
  eapply Nat.le_trans; [apply foreground_run_settle_le|]. now rewrite foreground_run_with_line.
Qed.

Lemma priority_run_leave_waiting : forall {W : Type} (s : seats W) c gone,
  line_is_empty (line_of Standard (leave gone c s)) = false ->
  priority_run (leave gone c s) = priority_run s.
Proof.
  intros W s c gone H. unfold leave in *. rewrite line_of_settle in H.
  now rewrite priority_run_settle_waiting, priority_run_with_line.
Qed.

Lemma foreground_run_leave_waiting : forall {W : Type} (s : seats W) c gone,
  line_is_empty (line_of Background (leave gone c s)) = false ->
  foreground_run (leave gone c s) = foreground_run s.
Proof.
  intros W s c gone H. unfold leave in *. rewrite line_of_settle in H.
  now rewrite foreground_run_settle_waiting, foreground_run_with_line.
Qed.

(** ** 9.3 Background under a run limit *)

Definition background_wait {W : Type} (L ahead : nat) (s : seats W) : nat :=
  ahead * S L + (L - foreground_run s).

Lemma background_counts_down : forall {W : Type} (me : W) L claim x s after,
  tried claim x s after -> claim me = true -> x <> me ->
  forall ahead, run_limit s = Some L -> stands me Background ahead s ->
  run_limit after = Some L /\
  exists fewer, stands me Background fewer after /\
    S (background_wait L fewer after) <= background_wait L ahead s.
Proof.
  intros W me L claim x s after T Hme Hx.
  induction T as [s c later N K|s c emptied after N K _ IH]; intros ahead HL St;
    pose proof (stands_waits _ _ _ _ St) as Wt.
  - split; [now rewrite run_limit_count, run_limit_with_line|].
    destruct (seat_class_eq_dec c Background) as [->|Hc].
    + destruct (own_line_served me x claim Background ahead s later St Hme Hx K)
        as [fewer [Lt St']].
      exists fewer. split; [exact St'|]. unfold background_wait. simpl foreground_run.
      pose proof (Nat.mul_le_mono_r (S fewer) ahead (S L) Lt) as M.
      rewrite Nat.mul_succ_l in M. lia.
    + exists ahead. split; [now apply other_line_served|].
      pose proof (next_class_foreground (settle_runs s) c N Hc) as Q.
      simpl in Q, Wt. rewrite Wt in Q. specialize (Q eq_refl). rewrite HL in Q. simpl in Q.
      apply Nat.leb_gt in Q. unfold background_wait.
      destruct c; [| |now elim Hc]; simpl; unfold passed_over; simpl;
        rewrite HL, Wt; lia.
  - destruct (seat_class_eq_dec c Background) as [->|Hc];
      [now elim (own_line_is_not_emptied me claim Background ahead s emptied)|].
    destruct (IH ahead) as [R [fewer [St' Le]]].
    + now rewrite run_limit_with_line.
    + now apply other_line_emptied.
    + split; [exact R|]. exists fewer. split; [exact St'|].
      unfold background_wait in *.
      rewrite foreground_run_with_line, (foreground_run_settle_waiting s Wt) in Le. exact Le.
Qed.

(** However many callers arrive, a background request with [ahead] older
    ones before it sees at most [ahead * (L + 1) + L] seats go to others. *)
Theorem background_is_passed_a_bounded_number_of_times :
  forall {W : Type} (me : W) events s n L ahead,
  passed me events s n -> run_limit s = Some L -> stands me Background ahead s ->
  n <= background_wait L ahead s.
Proof.
  intros W me events s n L ahead P HL St.
  apply (passes_are_bounded me Background (fun s => run_limit s = Some L) (fun _ => True)
           (background_wait L)) with (events := events); try assumption.
  - intros d x s' a H _ _. rewrite run_limit_join. split; [exact H|].
    unfold background_wait. now rewrite foreground_run_join.
  - intros d gone s' a fewer H Hf St'. rewrite run_limit_leave. split; [exact H|].
    unfold background_wait.
    rewrite foreground_run_leave_waiting by exact (stands_waits _ _ _ _ St').
    pose proof (Nat.mul_le_mono_r fewer a (S L) Hf). lia.
  - intros taken allowed s' a H. split; [exact H|apply le_n].
  - intros claim x s' after T Hme Hx a H St'.
    exact (background_counts_down me L claim x s' after T Hme Hx a H St').
  - apply anything_may_happen.
Qed.

(** ** 9.4 Standard under a run limit *)

(** Whether the next background request is owed a seat. *)
Definition due (L run : nat) : nat := if Nat.leb L run then 1 else 0.

Lemma due_le_1 : forall L run, due L run <= 1.
Proof. intros; unfold due; destruct (Nat.leb L run); lia. Qed.

Lemma due_mono : forall L a b, a <= b -> due L a <= due L b.
Proof.
  intros L a b H. unfold due.
  destruct (Nat.leb L a) eqn:A; [|lia]. apply Nat.leb_le in A.
  assert (B : Nat.leb L b = true) by (apply Nat.leb_le; lia). now rewrite B.
Qed.

Lemma due_reached : forall L run, L <= run -> due L run = 1.
Proof. intros L run H. unfold due. now rewrite (proj2 (Nat.leb_le L run) H). Qed.

Lemma due_again : forall L, 0 < L -> due L 0 = 0.
Proof. intros [|L] H; [lia|reflexivity]. Qed.

(** Background is served over a waiting class only when it is owed. *)
Lemma background_was_due : forall {W : Type} (s : seats W) L c,
  next_class (settle_runs s) = Some Background -> run_limit s = Some L ->
  Background <> c -> line_is_empty (line_of c s) = false ->
  L <= foreground_run s.
Proof.
  intros W s L c N HL Hc Wt. destruct (next_class_background _ N) as [Q|[P S]].
  - simpl in Q. rewrite HL in Q. simpl in Q. apply Nat.leb_le in Q.
    pose proof (foreground_run_settle_le s) as F. simpl in F. lia.
  - simpl in P, S. destruct c; simpl in Wt; [congruence|congruence|now elim Hc].
Qed.

Definition standard_wait {W : Type} (L ahead : nat) (s : seats W) : nat :=
  2 * (ahead * S L + (L - priority_run s)) + due L (foreground_run s).

Lemma standard_counts_down : forall {W : Type} (me : W) L claim x s after,
  tried claim x s after -> claim me = true -> x <> me ->
  forall ahead, run_limit s = Some L /\ 0 < L -> stands me Standard ahead s ->
  (run_limit after = Some L /\ 0 < L) /\
  exists fewer, stands me Standard fewer after /\
    S (standard_wait L fewer after) <= standard_wait L ahead s.
Proof.
  intros W me L claim x s after T Hme Hx.
  induction T as [s c later N K|s c emptied after N K _ IH]; intros ahead [HL HL0] St;
    pose proof (stands_waits _ _ _ _ St) as Wt.
  - split; [now rewrite run_limit_count, run_limit_with_line|].
    destruct (seat_class_eq_dec c Standard) as [->|Hc].
    + destruct (own_line_served me x claim Standard ahead s later St Hme Hx K)
        as [fewer [Lt St']].
      exists fewer. split; [exact St'|]. unfold standard_wait.
      match goal with |- S (_ + due _ ?r) <= _ => pose proof (due_le_1 L r) end.
      simpl priority_run.
      pose proof (Nat.mul_le_mono_r (S fewer) ahead (S L) Lt) as M.
      rewrite Nat.mul_succ_l in M. lia.
    + exists ahead. split; [now apply other_line_served|]. unfold standard_wait.
      destruct c; [|now elim Hc|].
      * pose proof (next_class_priority (settle_runs s) N) as Q.
        simpl in Q, Wt. rewrite Wt in Q. specialize (Q eq_refl). rewrite HL in Q. simpl in Q.
        apply Nat.leb_gt in Q.
        simpl priority_run. unfold passed_over. simpl. rewrite HL, Wt.
        match goal with |- S (_ + due _ ?r) <= _ => pose proof (due_le_1 L r) end.
        lia.
      * pose proof (background_was_due s L Standard N HL Hc Wt) as Q.
        rewrite (due_reached L _ Q). simpl foreground_run. rewrite (due_again L HL0).
        simpl priority_run. simpl in Wt. rewrite Wt. lia.
  - destruct (seat_class_eq_dec c Standard) as [->|Hc];
      [now elim (own_line_is_not_emptied me claim Standard ahead s emptied)|].
    destruct (IH ahead) as [R [fewer [St' Le]]].
    + now rewrite run_limit_with_line.
    + now apply other_line_emptied.
    + split; [exact R|]. exists fewer. split; [exact St'|].
      unfold standard_wait in *.
      rewrite priority_run_with_line, foreground_run_with_line,
        (priority_run_settle_waiting s Wt) in Le.
      pose proof (due_mono L _ _ (foreground_run_settle_le s)). lia.
Qed.

(** A standard request with [ahead] older ones before it sees at most
    [2 * (ahead * (L + 1) + L) + 1] seats go to others. *)
Theorem standard_is_passed_a_bounded_number_of_times :
  forall {W : Type} (me : W) events s n L ahead,
  passed me events s n -> run_limit s = Some L -> 0 < L -> stands me Standard ahead s ->
  n <= standard_wait L ahead s.
Proof.
  intros W me events s n L ahead P HL HL0 St.
  apply (passes_are_bounded me Standard (fun s => run_limit s = Some L /\ 0 < L)
           (fun _ => True) (standard_wait L)) with (events := events); try assumption.
  - intros d x s' a H _ _. rewrite run_limit_join. split; [exact H|].
    unfold standard_wait. now rewrite foreground_run_join, priority_run_join.
  - intros d gone s' a fewer H Hf St'. rewrite run_limit_leave. split; [exact H|].
    unfold standard_wait.
    rewrite priority_run_leave_waiting by exact (stands_waits _ _ _ _ St').
    pose proof (due_mono L _ _ (foreground_run_leave_le s' d gone)).
    pose proof (Nat.mul_le_mono_r fewer a (S L) Hf). lia.
  - intros taken allowed s' a H. split; [exact H|apply le_n].
  - intros claim x s' after T Hme Hx a H St'.
    exact (standard_counts_down me L claim x s' after T Hme Hx a H St').
  - apply anything_may_happen.
  - split; assumption.
Qed.

(** ** 9.5 Priority under a run limit *)

Definition priority_wait {W : Type} (L ahead : nat) (s : seats W) : nat :=
  4 * ahead + 2 * due L (priority_run s) + due L (foreground_run s).

Lemma priority_counts_down : forall {W : Type} (me : W) L claim x s after,
  tried claim x s after -> claim me = true -> x <> me ->
  forall ahead, run_limit s = Some L /\ 0 < L -> stands me Priority ahead s ->
  (run_limit after = Some L /\ 0 < L) /\
  exists fewer, stands me Priority fewer after /\
    S (priority_wait L fewer after) <= priority_wait L ahead s.
Proof.
  intros W me L claim x s after T Hme Hx.
  induction T as [s c later N K|s c emptied after N K _ IH]; intros ahead [HL HL0] St;
    pose proof (stands_waits _ _ _ _ St) as Wt.
  - split; [now rewrite run_limit_count, run_limit_with_line|].
    destruct (seat_class_eq_dec c Priority) as [->|Hc].
    + destruct (own_line_served me x claim Priority ahead s later St Hme Hx K)
        as [fewer [Lt St']].
      exists fewer. split; [exact St'|]. unfold priority_wait.
      match goal with
      | |- S (_ + 2 * due _ ?p + due _ ?f) <= _ =>
        pose proof (due_le_1 L p); pose proof (due_le_1 L f)
      end.
      lia.
    + exists ahead. split; [now apply other_line_served|]. unfold priority_wait.
      destruct c; [now elim Hc| |].
      * pose proof (next_class_standard (settle_runs s) N Wt) as Q.
        simpl in Q. rewrite HL in Q. simpl in Q. apply Nat.leb_le in Q.
        pose proof (priority_run_settle_le s) as F. simpl in F.
        rewrite (due_reached L (priority_run s)) by lia.
        match goal with
        | |- S (_ + _ + due _ ?f) <= _ => pose proof (due_le_1 L f)
        end.
        simpl priority_run. rewrite (due_again L HL0). lia.
      * pose proof (background_was_due s L Priority N HL Hc Wt) as Q.
        rewrite (due_reached L _ Q). simpl foreground_run. rewrite (due_again L HL0).
        pose proof (due_mono L _ _ (priority_run_settle_le s)) as F.
        simpl priority_run in *. lia.
  - destruct (seat_class_eq_dec c Priority) as [->|Hc];
      [now elim (own_line_is_not_emptied me claim Priority ahead s emptied)|].
    destruct (IH ahead) as [R [fewer [St' Le]]].
    + now rewrite run_limit_with_line.
    + now apply other_line_emptied.
    + split; [exact R|]. exists fewer. split; [exact St'|].
      unfold priority_wait in *.
      rewrite priority_run_with_line, foreground_run_with_line in Le.
      pose proof (due_mono L _ _ (foreground_run_settle_le s)).
      pose proof (due_mono L _ _ (priority_run_settle_le s)). lia.
Qed.

(** A priority request with [ahead] older ones before it sees at most
    [4 * ahead + 3] seats go to others, whatever the limit. *)
Theorem priority_is_passed_a_bounded_number_of_times :
  forall {W : Type} (me : W) events s n L ahead,
  passed me events s n -> run_limit s = Some L -> 0 < L -> stands me Priority ahead s ->
  n <= priority_wait L ahead s.
Proof.
  intros W me events s n L ahead P HL HL0 St.
  apply (passes_are_bounded me Priority (fun s => run_limit s = Some L /\ 0 < L)
           (fun _ => True) (priority_wait L)) with (events := events); try assumption.
  - intros d x s' a H _ _. rewrite run_limit_join. split; [exact H|].
    unfold priority_wait. now rewrite foreground_run_join, priority_run_join.
  - intros d gone s' a fewer H Hf St'. rewrite run_limit_leave. split; [exact H|].
    unfold priority_wait.
    pose proof (due_mono L _ _ (foreground_run_leave_le s' d gone)).
    pose proof (due_mono L _ _ (priority_run_leave_le s' d gone)). lia.
  - intros taken allowed s' a H. split; [exact H|apply le_n].
  - intros claim x s' after T Hme Hx a H St'.
    exact (priority_counts_down me L claim x s' after T Hme Hx a H St').
  - apply anything_may_happen.
  - split; assumption.
Qed.

(** ** 9.6 Without a run limit *)

Theorem without_a_run_limit_the_order_is_strict : forall {W : Type} (s : seats W),
  run_limit s = None ->
  next_class s =
    if line_is_empty (priority_line s)
    then
      if line_is_empty (standard_line s)
      then if line_is_empty (background_line s) then None else Some Background
      else Some Standard
    else Some Priority.
Proof.
  intros W s H. unfold next_class. rewrite H.
  destruct (line_is_empty (priority_line s)), (line_is_empty (standard_line s)),
    (line_is_empty (background_line s)); reflexivity.
Qed.

(** Nothing passes a priority request but older priority requests. *)
Theorem strict_order_keeps_priority_behind_older_priority_only :
  forall {W : Type} (me : W) events s n ahead,
  passed me events s n -> run_limit s = None -> stands me Priority ahead s -> n <= ahead.
Proof.
  intros W me events s n ahead P HL St.
  apply (passes_are_bounded me Priority (fun s => run_limit s = None) (fun _ => True)
           (fun a _ => a)) with (events := events) (s := s); try assumption.
  - intros d x s' a H _ _. rewrite run_limit_join. split; [exact H|lia].
  - intros d gone s' a fewer H Hf _. rewrite run_limit_leave. split; [exact H|lia].
  - intros taken allowed s' a H. split; [exact H|apply le_n].
  - intros claim x s' after T Hme Hx a H St'. pose proof (stands_waits _ _ _ _ St') as Wt.
    destruct T as [s' c later N K|s' c emptied after N K _];
      rewrite (without_a_run_limit_the_order_is_strict (settle_runs s') H) in N;
      simpl in N, Wt; rewrite Wt in N; inversion N; subst.
    + split; [now rewrite run_limit_count, run_limit_with_line|].
      destruct (own_line_served me x claim Priority a s' later St' Hme Hx K)
        as [fewer [Lt Sf]].
      exists fewer. split; [exact Sf|lia].
    + now elim (own_line_is_not_emptied me claim Priority a s' emptied).
  - apply anything_may_happen.
Qed.

Definition not_priority {W : Type} (e : event W) : Prop :=
  match e with
  | Joins Priority _ => False
  | Joins Standard _ => True
  | Joins Background _ => True
  | Leaves _ _ => True
  | Numbers_change _ _ => True
  | Seat_freed _ => True
  end.

(** While no priority request is about, nothing passes a standard request
    but older standard requests. Every request of a turn that a person opened
    asks for priority, so this is how the other turns and the judges meet
    between two such turns. *)
Theorem strict_order_without_priority_is_arrival_order :
  forall {W : Type} (me : W) events s n ahead,
  passed me events s n -> run_limit s = None -> waiting_in (priority_line s) = [] ->
  Forall not_priority events -> stands me Standard ahead s -> n <= ahead.
Proof.
  intros W me events s n ahead P HL Hp Hall St.
  apply (passes_are_bounded me Standard
           (fun s => run_limit s = None /\ waiting_in (priority_line s) = [])
           not_priority (fun a _ => a)) with (events := events) (s := s);
    try assumption; [| | | |now split].
  - intros d x s' a [H Hp'] He _. rewrite run_limit_join.
    split; [split; [exact H|]|lia]. destruct d; [now elim He|exact Hp'|exact Hp'].
  - intros d gone s' a fewer [H Hp'] Hf _. rewrite run_limit_leave.
    split; [split; [exact H|]|lia]. destruct d; simpl; [|exact Hp'|exact Hp'].
    now rewrite Hp'.
  - intros taken allowed s' a H. split; [exact H|apply le_n].
  - intros claim x s' after T Hme Hx a [H Hp'] St'.
    pose proof (stands_waits _ _ _ _ St') as Wt.
    assert (E : line_is_empty (priority_line s') = true) by now apply line_is_empty_iff.
    destruct T as [s' c later N K|s' c emptied after N K _];
      rewrite (without_a_run_limit_the_order_is_strict (settle_runs s') H) in N;
      simpl in N, Wt; rewrite E, Wt in N; inversion N; subst.
    + split; [split; [now rewrite run_limit_count, run_limit_with_line|exact Hp']|].
      destruct (own_line_served me x claim Standard a s' later St' Hme Hx K)
        as [fewer [Lt Sf]].
      exists fewer. split; [exact Sf|lia].
    + now elim (own_line_is_not_emptied me claim Standard a s' emptied).
Qed.

Definition anyone {W : Type} (_ : W) : bool := true.

(** One request of class [c] waits for the only seat. *)
Definition alone (c : seat_class) : seats nat :=
  join c 0 (take_free_seat (open_seats 1 None)).

(** Without a run limit no number bounds the wait of a lower class: from this
    one start it is passed as often as priority requests keep arriving. *)
Theorem without_a_run_limit_a_lower_class_is_passed_as_often_as_others_arrive :
  forall c, c <> Priority ->
  run_limit (alone c) = None /\ stands 0 c 0 (alone c) /\
  forall times, exists events, passed 0 events (alone c) times.
Proof.
  intros c Hc. split; [now destruct c|]. split.
  - exists [], []. split; [|reflexivity]. now destruct c.
  - induction times as [|times [events IH]]; [exists []; constructor|].
    exists (Joins Priority 1 :: Seat_freed anyone :: events). constructor.
    apply passed_by with (x := 1) (after := alone c); [reflexivity| |discriminate|exact IH].
    destruct c; [now elim Hc|reflexivity|reflexivity].
Qed.

(** * 10. From N callers to N + 1 *)

(** When each caller has at most one request in a line, at most the other
    callers stand before it. A Keeper with forks counts once for each request
    it has in the line. *)
Lemma ahead_is_below_callers :
  forall {W : Type} (caller : W -> nat) callers (me : W) c ahead s,
  stands me c ahead s ->
  NoDup (map caller (waiting_in (line_of c s))) ->
  (forall x, In x (waiting_in (line_of c s)) -> caller x < callers) ->
  S ahead <= callers.
Proof.
  intros W caller callers me c ahead s [before [later [E L]]] Hn Hin.
  assert (I : incl (map caller (waiting_in (line_of c s))) (seq 0 callers)).
  { intros k Hk. apply in_map_iff in Hk as [x [<- Hx]]. apply in_seq. specialize (Hin x Hx). lia. }
  pose proof (NoDup_incl_length Hn I) as Len. rewrite length_map, length_seq, E in Len.
  rewrite length_app in Len. simpl in Len. lia.
Qed.

(** How many seats [callers] callers of one class can see go to others
    under the run limit [L]. *)
Definition most_passes (c : seat_class) (L callers : nat) : nat :=
  match c with
  | Priority => 4 * callers
  | Standard => 2 * (callers * S L)
  | Background => callers * S L
  end.

(** With one request each, a caller is passed fewer times than
    [most_passes], whatever the other classes do. *)
Theorem any_number_of_callers_wait_a_bounded_time :
  forall {W : Type} (caller : W -> nat) callers (me : W) events s n L c ahead,
  passed me events s n -> run_limit s = Some L -> 0 < L -> stands me c ahead s ->
  NoDup (map caller (waiting_in (line_of c s))) ->
  (forall x, In x (waiting_in (line_of c s)) -> caller x < callers) ->
  n < most_passes c L callers.
Proof.
  intros W caller callers me events s n L c ahead P HL HL0 St Hn Hin.
  pose proof (ahead_is_below_callers caller callers me c ahead s St Hn Hin) as A.
  pose proof (Nat.mul_le_mono_r (S ahead) callers (S L) A) as M.
  rewrite Nat.mul_succ_l in M. destruct c; unfold most_passes.
  - pose proof (priority_is_passed_a_bounded_number_of_times me events s n L ahead P HL HL0 St) as B.
    unfold priority_wait in B.
    pose proof (due_le_1 L (priority_run s)). pose proof (due_le_1 L (foreground_run s)). lia.
  - pose proof (standard_is_passed_a_bounded_number_of_times me events s n L ahead P HL HL0 St) as B.
    unfold standard_wait in B. pose proof (due_le_1 L (foreground_run s)). lia.
  - pose proof (background_is_passed_a_bounded_number_of_times me events s n L ahead P HL St) as B.
    unfold background_wait in B. lia.
Qed.

(** One more caller adds the same number of seats however many there are. *)
Theorem one_more_caller_adds_a_fixed_number_of_seats : forall c L callers,
  most_passes c L (S callers) = most_passes c L 1 + most_passes c L callers.
Proof. intros [] L callers; unfold most_passes; lia. Qed.

(** Without a limit, fewer seats than the class has callers go to others
    before a priority request, and before a standard one while no priority
    request is about. Nothing is said about the background class. *)
Theorem callers_of_one_class_go_first_at_most_once :
  forall {W : Type} (caller : W -> nat) callers (me : W) events s n c ahead,
  passed me events s n -> run_limit s = None ->
  match c with
  | Priority => True
  | Standard => waiting_in (priority_line s) = [] /\ Forall not_priority events
  | Background => False
  end ->
  stands me c ahead s ->
  NoDup (map caller (waiting_in (line_of c s))) ->
  (forall x, In x (waiting_in (line_of c s)) -> caller x < callers) ->
  n < callers.
Proof.
  intros W caller callers me events s n c ahead P HL Hc St Hn Hin.
  pose proof (ahead_is_below_callers caller callers me c ahead s St Hn Hin) as A.
  destruct c.
  - pose proof (strict_order_keeps_priority_behind_older_priority_only _ _ _ _ _ P HL St). lia.
  - destruct Hc as [Hp E].
    pose proof (strict_order_without_priority_is_arrival_order _ _ _ _ _ P HL Hp E St). lia.
  - destruct Hc.
Qed.

(** * 11. Every order in which callers can move *)

(** Requests are numbers here. The scheduler keeps one word for each request
    in a line. A grant moves it from "waiting" to "granted" and a departure
    from "waiting" to "cancelled", both by compare-and-set. So whoever owns
    a seat did not give up, and a grant refuses a request that did, also
    while it is still in line. *)
Record account : Type := mk_account
  { acc_seats : seats nat
  ; acc_owners : list nat
  ; acc_gave_up : list nat
  }.

Definition open_account (allowed : nat) (limit : option nat) : account :=
  mk_account (open_seats allowed limit) [] [].

Definition waits (w : nat) (s : seats nat) : Prop :=
  exists c, In w (waiting_in (line_of c s)).

Definition can_be_granted (gave_up : list nat) (w : nat) : bool :=
  negb (existsb (Nat.eqb w) gave_up).

Definition is_new (w : nat) (a : account) : Prop :=
  ~ In w (acc_owners a) /\ ~ In w (acc_gave_up a) /\ ~ waits w (acc_seats a).

Definition the_next (next : option nat) : list nat :=
  match next with
  | Some w => [w]
  | None => []
  end.

Inductive moves : account -> account -> Prop :=
| asks_and_gets_a_seat s owners gave_up w :
    is_new w (mk_account s owners gave_up) -> seat_is_free s = true ->
    moves (mk_account s owners gave_up)
      (mk_account (take_free_seat s) (w :: owners) gave_up)
| asks_and_joins s owners gave_up c w :
    is_new w (mk_account s owners gave_up) -> seat_is_free s = false ->
    moves (mk_account s owners gave_up) (mk_account (join c w s) owners gave_up)
| gives_up s owners gave_up w :
    ~ In w owners ->
    moves (mk_account s owners gave_up) (mk_account s owners (w :: gave_up))
| leaves_its_line s owners gave_up c w :
    In w gave_up ->
    moves (mk_account s owners gave_up)
      (mk_account (leave (Nat.eqb w) c s) owners gave_up)
| returns_its_seat s older w newer gave_up next after :
    give_back (can_be_granted gave_up) s = (next, after) ->
    moves (mk_account s (older ++ w :: newer) gave_up)
      (mk_account after (the_next next ++ older ++ newer) gave_up)
| gets_new_numbers s owners gave_up allowed limit woken after :
    0 < allowed -> set_allowance (can_be_granted gave_up) allowed limit s = (woken, after) ->
    moves (mk_account s owners gave_up) (mk_account after (woken ++ owners) gave_up).

Inductive reachable (allowed : nat) (limit : option nat) : account -> Prop :=
| at_the_start : reachable allowed limit (open_account allowed limit)
| after_a_move a b : reachable allowed limit a -> moves a b -> reachable allowed limit b.

(** ** 11.1 Who is where *)

Lemma can_be_granted_iff : forall gave_up w,
  can_be_granted gave_up w = true <-> ~ In w gave_up.
Proof.
  intros gave_up w. unfold can_be_granted. rewrite negb_true_iff. split.
  - intros H I. apply not_true_iff_false in H. apply H. apply existsb_exists.
    exists w. split; [exact I|apply Nat.eqb_refl].
  - intro H. apply not_true_iff_false. intro E. apply existsb_exists in E as [x [I Q]].
    apply Nat.eqb_eq in Q. subst. contradiction.
Qed.

Lemma everyone_empty_iff : forall s : seats nat,
  (forall c, waiting_in (line_of c s) = []) <-> forall w, ~ waits w s.
Proof.
  intros s. split.
  - intros H w [c I]. rewrite H in I. exact I.
  - intros H c. destruct (waiting_in (line_of c s)) as [|x l] eqn:E; [reflexivity|].
    elim (H x). exists c. rewrite E. now left.
Qed.

(** How often [w] is in the lines. *)
Definition places (w : nat) (s : seats nat) : nat :=
  count_occ Nat.eq_dec (waiting_in (line_of Priority s)) w
  + count_occ Nat.eq_dec (waiting_in (line_of Standard s)) w
  + count_occ Nat.eq_dec (waiting_in (line_of Background s)) w.

Lemma places_zero_iff : forall w s, places w s = 0 <-> ~ waits w s.
Proof.
  intros w s. unfold places. split.
  - intros H [c I]. rewrite (count_occ_In Nat.eq_dec) in I. destruct c; lia.
  - intro H.
    assert (Z : forall c, count_occ Nat.eq_dec (waiting_in (line_of c s)) w = 0).
    { intro c. apply count_occ_not_In. intro I. apply H. now exists c. }
    now rewrite (Z Priority), (Z Standard), (Z Background).
Qed.

Lemma places_join : forall c x w s,
  places w (join c x s) = places w s + (if Nat.eq_dec x w then 1 else 0).
Proof.
  intros c x w s. unfold places, join.
  destruct c; cbn [line_of with_line priority_line standard_line background_line];
    rewrite joining_goes_to_the_end, count_occ_app; simpl;
    destruct (Nat.eq_dec x w); lia.
Qed.

Lemma count_without_first : forall gone w l,
  count_occ Nat.eq_dec (without_first gone l) w <= count_occ Nat.eq_dec l w.
Proof.
  intros gone w l. induction l as [|x l IH]; simpl; [lia|].
  destruct (gone x); simpl; destruct (Nat.eq_dec x w); lia.
Qed.

Lemma waiting_in_front : forall {W : Type} (l : list W), waiting_in (mk_line l []) = l.
Proof. intros W l. unfold waiting_in. simpl. apply app_nil_r. Qed.

Lemma places_leave : forall gone c w s, places w (leave gone c s) <= places w s.
Proof.
  intros gone c w s. unfold places, leave. rewrite !line_of_settle.
  pose proof (count_without_first gone w (waiting_in (line_of c s))).
  destruct c; simpl in *; rewrite waiting_in_front; lia.
Qed.

Lemma waits_after_leave : forall w x c s,
  w <> x -> waits x s -> waits x (leave (Nat.eqb w) c s).
Proof.
  intros w x c s H [d I]. exists d. unfold leave. rewrite line_of_settle.
  destruct (seat_class_eq_dec c d) as [<-|N].
  - rewrite line_of_with_line_same, waiting_in_front.
    induction (waiting_in (line_of c s)) as [|y l IH]; simpl; [exact I|].
    destruct (Nat.eqb w y) eqn:E.
    + apply Nat.eqb_eq in E. destruct I as [->|I]; [now elim H|exact I].
    + destruct I as [->|I]; [now left|right; now apply IH].
  - now rewrite line_of_with_line_other.
Qed.

(** ** 11.2 What one grant moves *)

Lemma count_kept_or_all_gone : forall claim (before after : line nat) w,
  kept_or_all_gone claim before after ->
  count_occ Nat.eq_dec (waiting_in after) w <= count_occ Nat.eq_dec (waiting_in before) w.
Proof. intros claim before after w [->|[_ ->]]; simpl; lia. Qed.

(** Whoever is granted a seat leaves the lines, and nobody enters them. *)
Lemma grant_only_removes : forall claim s x after w,
  grant claim s = (Some x, after) ->
  (if Nat.eq_dec x w then 1 else 0) + places w after <= places w s.
Proof.
  intros claim s x after w G.
  destruct (a_seat_goes_to_the_oldest_of_its_class _ _ _ _ G) as [_ [c [gone [E [_ O]]]]].
  apply (f_equal (fun l => count_occ Nat.eq_dec l w)) in E.
  rewrite count_occ_app in E. simpl in E.
  assert (H : forall d, d <> c ->
    count_occ Nat.eq_dec (waiting_in (line_of d after)) w
    <= count_occ Nat.eq_dec (waiting_in (line_of d s)) w).
  { intros d N. eapply count_kept_or_all_gone. now apply O. }
  unfold places. destruct c.
  - pose proof (H Standard ltac:(discriminate)). pose proof (H Background ltac:(discriminate)).
    destruct (Nat.eq_dec x w); lia.
  - pose proof (H Priority ltac:(discriminate)). pose proof (H Background ltac:(discriminate)).
    destruct (Nat.eq_dec x w); lia.
  - pose proof (H Priority ltac:(discriminate)). pose proof (H Standard ltac:(discriminate)).
    destruct (Nat.eq_dec x w); lia.
Qed.

(** A request that did not give up is granted the seat or keeps waiting. *)
Lemma grant_loses_nobody : forall claim s next after w,
  grant claim s = (next, after) -> claim w = true -> waits w s ->
  In w (the_next next) \/ waits w after.
Proof.
  intros claim s [x|] after w G C [d I].
  - destruct (a_seat_goes_to_the_oldest_of_its_class _ _ _ _ G) as [_ [c [gone [E [D O]]]]].
    destruct (seat_class_eq_dec d c) as [->|N].
    + rewrite E in I. apply in_app_or in I as [I|[->|I]].
      * rewrite Forall_forall in D. specialize (D _ I). congruence.
      * left. now left.
      * right. now exists c.
    + destruct (O d N) as [K|[K _]].
      * right. exists d. now rewrite K.
      * rewrite Forall_forall in K. specialize (K _ I). congruence.
  - destruct (a_seat_is_left_only_when_nobody_waits _ _ _ G d) as [D _].
    rewrite Forall_forall in D. specialize (D _ I). congruence.
Qed.

Lemma hand_out_moves : forall claim free s woken after,
  hand_out claim free s = (woken, after) ->
  Forall (fun w => claim w = true) woken /\
  (forall w, count_occ Nat.eq_dec woken w + places w after <= places w s) /\
  (forall w, claim w = true -> waits w s -> In w woken \/ waits w after).
Proof.
  intros claim free. induction free as [|free IH]; intros s woken after; simpl.
  - intro H; inversion H; subst. split; [constructor|]. split; [simpl; lia|auto].
  - destruct (grant claim s) as [[x|] middle] eqn:G.
    + destruct (hand_out claim free (take_free_seat middle)) as [others last] eqn:R.
      intro H; inversion H; subst.
      destruct (IH _ _ _ R) as [F [C K]].
      assert (Same : forall w, places w (take_free_seat middle) = places w middle) by reflexivity.
      split; [|split].
      * constructor; [|exact F].
        apply (a_seat_goes_to_the_oldest_of_its_class _ _ _ _ G).
      * intro w. specialize (C w). rewrite Same in C.
        pose proof (grant_only_removes _ _ _ _ w G). simpl.
        destruct (Nat.eq_dec x w); lia.
      * intros w Cw W. destruct (grant_loses_nobody _ _ _ _ w G Cw W) as [[->|[]]|W'].
        { left. now left. }
        { destruct (K w Cw) as [I|W2]; [|left; now right|now right].
          destruct W' as [c I]. exists c. unfold take_free_seat.
          now rewrite line_of_with_held. }
    + intro H; inversion H; subst. split; [constructor|]. split.
      * intro w. simpl.
        assert (Z : places w after = 0).
        { apply places_zero_iff. apply everyone_empty_iff. intro c.
          apply (a_seat_is_left_only_when_nobody_waits _ _ _ G c). }
        lia.
      * intros w Cw W. now destruct (grant_loses_nobody _ _ _ _ w G Cw W) as [[]|W'];
          [right].
Qed.

(** ** 11.3 A run is about somebody who waits *)

(** A line that is empty has no run, so whoever joins it is not charged for
    grants made before. *)
Definition runs_are_about_waiters {W : Type} (s : seats W) : Prop :=
  (line_is_empty (standard_line s) = true -> priority_run s = 0) /\
  (line_is_empty (background_line s) = true -> foreground_run s = 0).

Lemma runs_after_settling : forall {W : Type} (s : seats W),
  runs_are_about_waiters (settle_runs s).
Proof. intros W s. split; simpl; intros ->; reflexivity. Qed.

Lemma runs_after_a_grant : forall {W : Type} claim (s : seats W) next after,
  grant claim s = (next, after) -> runs_are_about_waiters after.
Proof.
  intros W claim s next after. unfold grant. generalize all_seat_classes as tries.
  intro tries. revert s. induction tries as [|t more IH]; intros s; simpl.
  - intro H; inversion H; subst. apply runs_after_settling.
  - destruct (next_class (settle_runs s)) as [c|].
    + destruct (take_oldest claim (line_of c (settle_runs s))) as [[x|] later].
      * intro H; inversion H; subst.
        destruct c; split; simpl; unfold passed_over; simpl; intro E;
          try rewrite E; try reflexivity; destruct (run_limit s); reflexivity.
      * apply IH.
    + intro H; inversion H; subst. apply runs_after_settling.
Qed.

Lemma runs_after_joining : forall {W : Type} c (w : W) s,
  runs_are_about_waiters s -> runs_are_about_waiters (join c w s).
Proof.
  intros W c w s [S B]. unfold join, runs_are_about_waiters.
  destruct c; simpl; split; auto; intro E;
    apply line_is_empty_iff in E; rewrite joining_goes_to_the_end in E;
    destruct (waiting_in _); discriminate.
Qed.

Lemma runs_after_giving_back : forall {W : Type} claim (s : seats W) next after,
  runs_are_about_waiters s -> give_back claim s = (next, after) ->
  runs_are_about_waiters after.
Proof.
  intros W claim s next after R. unfold give_back.
  destruct (Nat.ltb (allowance s) (held s)).
  - intro H; inversion H; subst. exact R.
  - destruct (grant claim s) as [[x|] middle] eqn:G; intro H; inversion H; subst;
      exact (runs_after_a_grant _ _ _ _ G).
Qed.

Lemma runs_after_new_numbers : forall {W : Type} claim allowed limit (s : seats W) woken after,
  runs_are_about_waiters s -> set_allowance claim allowed limit s = (woken, after) ->
  runs_are_about_waiters after.
Proof.
  intros W claim allowed limit s woken after R. unfold set_allowance.
  assert (Hand : forall free (t : seats W) others last,
    runs_are_about_waiters t -> hand_out claim free t = (others, last) ->
    runs_are_about_waiters last).
  { intro free. induction free as [|free IH]; intros t others last Rt; simpl.
    - intro H; inversion H; subst. exact Rt.
    - destruct (grant claim t) as [[x|] middle] eqn:G.
      + destruct (hand_out claim free (take_free_seat middle)) as [o l] eqn:E.
        intro H; inversion H; subst.
        apply (IH _ _ _ (runs_after_a_grant _ _ _ _ G : runs_are_about_waiters (take_free_seat middle)) E).
      + intro H; inversion H; subst. exact (runs_after_a_grant _ _ _ _ G). }
  apply Hand. destruct limit; [exact R|]. split; reflexivity.
Qed.

(** ** 11.4 What every reachable account keeps *)

Record sound (a : account) : Prop := mk_sound
  { seats_are_owned : held (acc_seats a) = length (acc_owners a)
  ; seats_exist : 0 < allowance (acc_seats a)
  ; a_free_seat_has_no_line :
      held (acc_seats a) < allowance (acc_seats a) -> forall w, ~ waits w (acc_seats a)
  ; each_is_in_one_place : forall w,
      count_occ Nat.eq_dec (acc_owners a) w + places w (acc_seats a) <= 1
  ; owners_did_not_give_up : forall w, In w (acc_owners a) -> ~ In w (acc_gave_up a)
  ; an_empty_line_has_no_run : runs_are_about_waiters (acc_seats a)
  }.

Lemma new_is_nowhere : forall w s owners gave_up,
  is_new w (mk_account s owners gave_up) ->
  count_occ Nat.eq_dec owners w = 0 /\ places w s = 0 /\ ~ In w gave_up.
Proof.
  intros w s owners gave_up [O [G N]]. simpl in *. split; [now apply count_occ_not_In|].
  split; [now apply places_zero_iff|exact G].
Qed.

Lemma sound_at_the_start : forall allowed limit,
  0 < allowed -> sound (open_account allowed limit).
Proof.
  intros allowed limit H. constructor; simpl.
  - reflexivity.
  - exact H.
  - intros _ w [[] []].
  - intro w. unfold places. simpl. lia.
  - intros w [].
  - split; reflexivity.
Qed.

Lemma sound_after_a_move : forall a b, sound a -> moves a b -> sound b.
Proof.
  intros a b [Hheld Hpos Hfree Hone Hgave Hruns] M.
  destruct M as [s owners gave_up w New F|s owners gave_up c w New F|s owners gave_up w No
                |s owners gave_up c w G|s older w newer gave_up next after B
                |s owners gave_up allowed limit woken after Pos B]; simpl in *.
  - destruct (new_is_nowhere _ _ _ _ New) as [Zo [Zp Zg]].
    destruct (a_free_seat_is_within_the_allowance s F) as [L N].
    constructor; cbn [acc_seats acc_owners acc_gave_up].
    + simpl. lia.
    + exact Hpos.
    + intros _. apply everyone_empty_iff. exact N.
    + intro x. specialize (Hone x). change (places x (take_free_seat s)) with (places x s).
      simpl. destruct (Nat.eq_dec w x) as [<-|]; lia.
    + intros x [<-|I]; [exact Zg|now apply Hgave].
    + exact Hruns.
  - destruct (new_is_nowhere _ _ _ _ New) as [Zo [Zp Zg]].
    assert (Hh : held (join c w s) = held s) by apply held_with_line.
    assert (Ha : allowance (join c w s) = allowance s) by apply allowance_with_line.
    constructor; cbn [acc_seats acc_owners acc_gave_up].
    + now rewrite Hh.
    + now rewrite Ha.
    + rewrite Hh, Ha. intro L. exfalso. unfold seat_is_free in F.
      rewrite (proj2 (Nat.ltb_lt _ _) L) in F. simpl in F.
      rewrite (proj2 (nobody_waits_iff s)) in F; [discriminate|].
      apply everyone_empty_iff. now apply Hfree.
    + intro x. rewrite places_join. specialize (Hone x).
      destruct (Nat.eq_dec w x) as [<-|]; lia.
    + exact Hgave.
    + now apply runs_after_joining.
  - constructor; simpl; auto. intros x I [<-|J]; [contradiction|]. now apply (Hgave x).
  - assert (Hh : held (leave (Nat.eqb w) c s) = held s) by apply held_with_line.
    assert (Ha : allowance (leave (Nat.eqb w) c s) = allowance s) by apply allowance_with_line.
    constructor; cbn [acc_seats acc_owners acc_gave_up].
    + now rewrite Hh.
    + now rewrite Ha.
    + rewrite Hh, Ha. intros L x W.
      pose proof (places_leave (Nat.eqb w) c x s) as Le.
      rewrite (proj2 (places_zero_iff x s) (Hfree L x)) in Le.
      apply (proj1 (places_zero_iff x (leave (Nat.eqb w) c s))); [lia|exact W].
    + intro x. specialize (Hone x). pose proof (places_leave (Nat.eqb w) c x s). lia.
    + exact Hgave.
    + apply runs_after_settling.
  - assert (Zw : count_occ Nat.eq_dec (older ++ w :: newer) w <= 1)
      by (specialize (Hone w); lia).
    assert (Pheld : 0 < held s) by (rewrite Hheld, length_app; simpl; lia).
    destruct (a_returned_seat_is_passed_on_or_given_up _ _ _ _ Pheld B) as [Ha Hn].
    pose proof (runs_after_giving_back _ _ _ _ Hruns B) as Runs.
    assert (Olen : length (older ++ w :: newer) = S (length (older ++ newer)))
      by (rewrite !length_app; simpl; lia).
    assert (Ocount : forall x, count_occ Nat.eq_dec (older ++ newer) x
                               <= count_occ Nat.eq_dec (older ++ w :: newer) x).
    { intro x. rewrite !count_occ_app. simpl. destruct (Nat.eq_dec w x); lia. }
    assert (Kept : forall x, In x (older ++ newer) -> ~ In x gave_up).
    { intros x I. apply Hgave. apply in_app_or in I. apply in_or_app. simpl. tauto. }
    destruct next as [n|]; simpl.
    + destruct Hn as [Hh Hle].
      assert (G : grant (can_be_granted gave_up) s = (Some n, after)).
      { unfold give_back in B. rewrite (proj2 (Nat.ltb_ge _ _) Hle) in B.
        destruct (grant (can_be_granted gave_up) s) as [[y|] middle]; inversion B; reflexivity. }
      destruct (a_seat_goes_to_the_oldest_of_its_class _ _ _ _ G) as [Cn [d [gone [E _]]]].
      assert (Wn : waits n s).
      { exists d. rewrite E. apply in_or_app. right. now left. }
      constructor; cbn [acc_seats acc_owners acc_gave_up].
      * cbn [the_next app length]. lia.
      * lia.
      * rewrite Hh, Ha. intros L. elim (Hfree L n Wn).
      * intro x. specialize (Hone x). specialize (Ocount x).
        pose proof (grant_only_removes _ _ _ _ x G). cbn [the_next app count_occ].
        destruct (Nat.eq_dec n x); lia.
      * intros x [<-|I]; [now apply can_be_granted_iff|now apply Kept].
      * exact Runs.
    + unfold give_back in B. destruct (Nat.ltb (allowance s) (held s)) eqn:Q.
      * apply Nat.ltb_lt in Q. inversion B; subst.
        constructor; cbn [acc_seats acc_owners acc_gave_up the_next app].
        { simpl. lia. } { exact Hpos. } { simpl. lia. }
        { intro x. specialize (Hone x). specialize (Ocount x).
          change (places x (with_held (Nat.pred (held s)) s)) with (places x s). lia. }
        { exact Kept. }
        { exact Runs. }
      * destruct (grant (can_be_granted gave_up) s) as [[y|] middle] eqn:G;
          inversion B; subst.
        assert (Z : forall x, ~ waits x (with_held (Nat.pred (held middle)) middle)).
        { apply everyone_empty_iff. intro c. rewrite line_of_with_held.
          apply (a_seat_is_left_only_when_nobody_waits _ _ _ G c). }
        constructor; cbn [acc_seats acc_owners acc_gave_up the_next app].
        { lia. } { lia. } { intros _. exact Z. }
        { intro x. specialize (Hone x). specialize (Ocount x).
          rewrite (proj2 (places_zero_iff x _) (Z x)). lia. }
        { exact Kept. }
        { exact Runs. }
  - destruct (a_changed_allowance_fills_exactly_the_new_seats _ _ _ _ _ _ B)
      as [Ha [Hh [_ Hempty]]].
    pose proof (runs_after_new_numbers _ _ _ _ _ _ Hruns B) as Runs.
    unfold set_allowance in B. destruct (hand_out_moves _ _ _ _ _ B) as [F [C _]].
    constructor; cbn [acc_seats acc_owners acc_gave_up].
    + rewrite length_app. lia.
    + lia.
    + rewrite Ha. intro L. apply everyone_empty_iff. now apply Hempty.
    + intro x. specialize (Hone x). specialize (C x). rewrite count_occ_app.
      match type of C with _ <= ?p => change p with (places x s) in C end. lia.
    + intros x I. apply in_app_or in I as [I|I]; [|now apply Hgave].
      rewrite Forall_forall in F. apply can_be_granted_iff. now apply F.
    + exact Runs.
Qed.

Theorem every_reachable_account_is_sound : forall allowed limit a,
  0 < allowed -> reachable allowed limit a -> sound a.
Proof.
  intros allowed limit a H R. induction R as [|a b _ IH M].
  - now apply sound_at_the_start.
  - now apply (sound_after_a_move a b).
Qed.

(** Whatever the order of requests, grants, departures and new numbers, a
    seat counts as taken exactly when somebody owns it. A departure at the
    instant of a grant neither loses the seat nor doubles it. *)
Theorem every_taken_seat_has_exactly_one_owner : forall allowed limit a,
  0 < allowed -> reachable allowed limit a ->
  held (acc_seats a) = length (acc_owners a) /\ NoDup (acc_owners a) /\
  (forall w, In w (acc_owners a) -> ~ waits w (acc_seats a) /\ ~ In w (acc_gave_up a)).
Proof.
  intros allowed limit a H R.
  destruct (every_reachable_account_is_sound _ _ _ H R) as [Hheld _ _ Hone Hgave _].
  split; [exact Hheld|]. split.
  - apply (NoDup_count_occ Nat.eq_dec). intro w. specialize (Hone w). lia.
  - intros w I. split; [|now apply Hgave]. apply places_zero_iff.
    apply (count_occ_In Nat.eq_dec) in I. specialize (Hone w). lia.
Qed.

(** While somebody waits, every seat is owned, so the wait ends with a
    returned seat: the next one, or, above a lowered allowance, the first one
    after the count has come down. No request waits for a wake-up that nobody
    owes. *)
Theorem somebody_owes_every_waiter_a_seat : forall allowed limit a w,
  0 < allowed -> reachable allowed limit a -> waits w (acc_seats a) ->
  allowance (acc_seats a) <= length (acc_owners a) /\ acc_owners a <> [].
Proof.
  intros allowed limit a w H R W.
  destruct (every_reachable_account_is_sound _ _ _ H R) as [Hheld Hpos Hfree _ _ _].
  assert (L : allowance (acc_seats a) <= length (acc_owners a)).
  { rewrite <- Hheld. apply Nat.nlt_ge. intro L. exact (Hfree L w W). }
  split; [exact L|]. intro E. rewrite E in L. simpl in L. lia.
Qed.

(** A request that did not give up keeps its place until it owns a seat. *)
Theorem a_waiting_request_is_never_lost : forall a b w,
  moves a b -> waits w (acc_seats a) -> ~ In w (acc_gave_up a) ->
  waits w (acc_seats b) \/ In w (acc_owners b).
Proof.
  intros a b w M W N.
  destruct M as [s owners gave_up x New F|s owners gave_up c x New F|s owners gave_up x No
                |s owners gave_up c x G|s older x newer gave_up next after B
                |s owners gave_up allowed limit woken after Pos B]; simpl in *.
  - left. exact W.
  - left. apply not_true_iff_false in F. destruct W as [d I]. exists d. unfold join.
    destruct (seat_class_eq_dec c d) as [<-|H].
    + rewrite line_of_with_line_same, joining_goes_to_the_end. apply in_or_app. now left.
    + now rewrite line_of_with_line_other.
  - left. exact W.
  - left. apply waits_after_leave; [|exact W]. intros ->. contradiction.
  - apply can_be_granted_iff in N. unfold give_back in B.
    destruct (Nat.ltb (allowance s) (held s)).
    + inversion B; subst. left. exact W.
    + destruct (grant (can_be_granted gave_up) s) as [[y|] middle] eqn:G; inversion B; subst;
        destruct (grant_loses_nobody _ _ _ _ w G N W) as [I|W'].
      * right. simpl in I |- *. tauto.
      * now left.
      * destruct I.
      * left. destruct W' as [d I]. exists d. now rewrite line_of_with_held.
  - apply can_be_granted_iff in N. unfold set_allowance in B.
    destruct (hand_out_moves _ _ _ _ _ B) as [_ [_ K]].
    destruct (K w N) as [I|W'].
    + exact W.
    + right. apply in_or_app. now left.
    + now left.
Qed.

Lemma handed_out_seats_pass : forall me claim free s woken after events n,
  claim me = true -> ~ In me woken -> waits me s ->
  hand_out claim free s = (woken, after) -> passed me events after n ->
  exists earlier, passed me (earlier ++ events) s (length woken + n).
Proof.
  intros me claim free.
  induction free as [|free IH]; intros s woken after events n Cm Nm Wm H P; simpl in H.
  - inversion H; subst. now exists [].
  - destruct (grant claim s) as [[x|] middle] eqn:G.
    + destruct (hand_out claim free (take_free_seat middle)) as [others last] eqn:R.
      inversion H; subst.
      assert (Hx : x <> me) by (intros ->; apply Nm; now left).
      assert (No : ~ In me others) by (intro I; apply Nm; now right).
      assert (Wm' : waits me (take_free_seat middle)).
      { destruct (grant_loses_nobody _ _ _ _ me G Cm Wm) as [[E|[]]|[c I]];
          [contradiction|].
        exists c. unfold take_free_seat. now rewrite line_of_with_held. }
      destruct (IH _ _ _ events n Cm No Wm' R P) as [earlier E].
      exists (Seat_freed claim
                :: Numbers_change (S (held middle)) (allowance middle) :: earlier).
      simpl. eapply passed_by; [exact Cm|exact G|exact Hx|]. constructor. exact E.
    + destruct (grant_loses_nobody _ _ _ _ me G Cm Wm) as [[]|[c I]].
      destruct (a_seat_is_left_only_when_nobody_waits _ _ _ G c) as [_ Z].
      rewrite Z in I. destruct I.
Qed.

(** With the same run limit, a raised allowance hands its new seats out by the
    same grants. The bounds of sections 9 and 10 count them as they count
    returned seats, so only a changed run limit is outside those bounds. *)
Theorem added_seats_count_as_returned_ones :
  forall me claim allowed L s woken after events n,
  claim me = true -> ~ In me woken -> waits me s -> run_limit s = Some L ->
  set_allowance claim allowed (Some L) s = (woken, after) -> passed me events after n ->
  exists earlier, passed me (earlier ++ events) s (length woken + n).
Proof.
  intros me claim allowed L s woken after events n Cm Nm Wm HL H P.
  unfold set_allowance in H. rewrite <- HL in H.
  assert (Wm' : waits me (with_numbers (held s) allowed s)).
  { destruct Wm as [c I]. exists c. now destruct c. }
  assert (H' : hand_out claim (allowed - held s) (with_numbers (held s) allowed s)
               = (woken, after)).
  { rewrite <- H. unfold with_numbers. now rewrite HL. }
  destruct (handed_out_seats_pass me claim _ _ woken after events n Cm Nm Wm' H' P)
    as [earlier E].
  exists (Numbers_change (held s) allowed :: earlier). simpl. constructor. exact E.
Qed.

(** An empty line has no run, so a request that joins an empty line is not
    served earlier for seats that went to others before it came. When a
    request leaves and another stands behind it, the run goes on. *)
Theorem a_run_counts_only_grants_over_a_waiter : forall allowed limit a,
  0 < allowed -> reachable allowed limit a ->
  (waiting_in (standard_line (acc_seats a)) = [] -> priority_run (acc_seats a) = 0) /\
  (waiting_in (background_line (acc_seats a)) = [] -> foreground_run (acc_seats a) = 0).
Proof.
  intros allowed limit a H R.
  destruct (every_reachable_account_is_sound _ _ _ H R) as [_ _ _ _ _ [S B]].
  split; intro E; [apply S|apply B]; now apply line_is_empty_iff.
Qed.

(** When every owner has returned its seat, nobody is left in line. *)
Theorem an_account_that_nobody_uses_has_no_line : forall allowed limit a,
  0 < allowed -> reachable allowed limit a -> acc_owners a = [] ->
  held (acc_seats a) = 0 /\ forall w, ~ waits w (acc_seats a).
Proof.
  intros allowed limit a H R E.
  destruct (every_reachable_account_is_sound _ _ _ H R) as [Hheld Hpos Hfree _ _ _].
  rewrite E in Hheld. simpl in Hheld. split; [exact Hheld|]. apply Hfree. lia.
Qed.

(** * 12. Checks by computation *)

(** An account with an owner and a waiter is reached, so the statements
    above speak about something. *)
Theorem two_requests_on_one_seat :
  reachable 1 None
    (mk_account (join Standard 2 (take_free_seat (open_seats 1 None))) [1] []) /\
  waits 2 (join Standard 2 (take_free_seat (open_seats 1 None))).
Proof.
  split; [|exists Standard; now left].
  eapply after_a_move; [eapply after_a_move; [apply at_the_start|]|].
  - apply asks_and_gets_a_seat; [|reflexivity].
    split; [intros []|]. split; [intros []|]. intros [[] []].
  - apply asks_and_joins; [|reflexivity].
    split; [intros [H|[]]; discriminate|]. split; [intros []|]. intros [[] []].
Qed.

Definition queued_as (limit : option nat) (requests : list (seat_class * nat))
    : seats nat :=
  fold_left (fun s r => match r with (c, w) => join c w s end) requests
    (take_free_seat (open_seats 1 limit)).

Fixpoint served (seats_freed : nat) (s : seats nat) : list nat :=
  match seats_freed with
  | 0 => []
  | S more =>
    match give_back anyone s with
    | (None, _) => []
    | (Some w, after) => w :: served more after
    end
  end.

(** 10s are priority, 20s standard, 30s background. The tests of
    [Slot_scheduler] expect the first and the third order. *)
Example strict_class_order :
  served 6 (queued_as None
    [ (Background, 31); (Standard, 21); (Priority, 11); (Standard, 22);
      (Background, 32); (Priority, 12) ])
  = [ 11; 12; 21; 22; 31; 32 ].
Proof. reflexivity. Qed.

Example background_after_two_foreground_grants :
  served 5 (queued_as (Some 2)
    [ (Background, 31); (Background, 32); (Standard, 21); (Standard, 22);
      (Standard, 23) ])
  = [ 21; 22; 31; 23; 32 ].
Proof. reflexivity. Qed.

Example background_does_not_reset_what_standard_is_owed :
  served 12 (queued_as (Some 2)
    [ (Standard, 21); (Standard, 22); (Standard, 23);
      (Priority, 11); (Priority, 12); (Priority, 13); (Priority, 14);
      (Priority, 15); (Priority, 16);
      (Background, 31); (Background, 32); (Background, 33) ])
  = [ 11; 12; 31; 21; 13; 32; 14; 22; 33; 15; 16; 23 ].
Proof. reflexivity. Qed.
