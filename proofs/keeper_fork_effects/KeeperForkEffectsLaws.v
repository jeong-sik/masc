(** A Keeper branch may call tools. Every effect it intends enters
    [Acting] at most once, a stop request is never forgotten, and a
    recovered writer reruns the model only when no effect was intended.
    The tables are in docs/rfc/RFC-a-keeper-branch-uses-tools-and-joins-back.md
    section 2.2. Every phase and event pair is written out, so a new
    constructor makes [branch_step] fail to compile until its cells exist. *)

From Stdlib Require Import List Bool Lia.
Import ListNotations.

(** What the destination said about one effect. *)
Inductive receipt := Confirmed | Not_applied | Unknown_receipt.

Section Branch.

Context {D P E : Type}.

(** Effects that have their receipt, in the order they were intended. *)
Definition journal := list (E * receipt).

Inductive outcome :=
| Answered (d : D) (j : journal)
| Handed_back (j : journal)
| Failed (p : P) (j : journal)
| Cancelled (j : journal)
| Interrupted (p : P) (j : journal).

Inductive phase :=
| Awaiting_snapshot
| Waiting
| Running (j : journal)
| Acting (j : journal) (e : E)
| Draining (j : journal) (e : E)
| Stopping (j : journal)
| Ready (o : outcome)
| Joined (o : outcome).

(** [Intend_granted] and [Intend_refused] carry the arbiter's answer.
    [Settle] carries the receipt of the effect in flight. *)
Inductive event :=
| Seal_accepted
| Seal_refused (p : P)
| Start
| Intend_granted (e : E)
| Intend_refused (e : E)
| Settle (r : receipt)
| Return (d : D)
| Hand_back
| Fail (p : P)
| Stop
| Stopped
| Recover (p : P)
| Join_accepted
| Join_failed (p : P).

(** [None] refuses the event and leaves the row unchanged. [Some s] with
    the same phase accepts it without a change. *)
Definition branch_step (s : phase) (a : event) : option phase :=
  match s with
  | Awaiting_snapshot =>
      match a with
      | Seal_accepted => Some Waiting
      | Seal_refused p => Some (Ready (Failed p []))
      | Start => None
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle _ => None
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Ready (Cancelled []))
      | Stopped => None
      | Recover _ => Some Awaiting_snapshot
      | Join_accepted => None
      | Join_failed _ => None
      end
  | Waiting =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => Some (Running [])
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle _ => None
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Ready (Cancelled []))
      | Stopped => None
      | Recover _ => Some Waiting
      | Join_accepted => None
      | Join_failed _ => None
      end
  | Running j =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => None
      | Intend_granted e => Some (Acting j e)
      | Intend_refused _ => Some (Running j)
      | Settle _ => None
      | Return d => Some (Ready (Answered d j))
      | Hand_back => Some (Ready (Handed_back j))
      | Fail p => Some (Ready (Failed p j))
      | Stop => Some (Stopping j)
      | Stopped => None
      | Recover p =>
          (* Only a model run with no intended effect may be recomputed. *)
          match j with
          | [] => Some Waiting
          | _ :: _ => Some (Ready (Interrupted p j))
          end
      | Join_accepted => None
      | Join_failed _ => None
      end
  | Acting j e =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => None
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle r => Some (Running (j ++ [(e, r)]))
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Draining j e)
      | Stopped => None
      | Recover p => Some (Ready (Interrupted p (j ++ [(e, Unknown_receipt)])))
      | Join_accepted => None
      | Join_failed _ => None
      end
  | Draining j e =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => None
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle r => Some (Ready (Cancelled (j ++ [(e, r)])))
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Draining j e)
      | Stopped => None
      | Recover _ => Some (Ready (Cancelled (j ++ [(e, Unknown_receipt)])))
      | Join_accepted => None
      | Join_failed _ => None
      end
  | Stopping j =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => None
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle _ => None
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Stopping j)
      | Stopped => Some (Ready (Cancelled j))
      | Recover _ => Some (Ready (Cancelled j))
      | Join_accepted => None
      | Join_failed _ => None
      end
  | Ready o =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => None
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle _ => None
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Ready o)
      | Stopped => None
      | Recover _ => Some (Ready o)
      | Join_accepted => Some (Joined o)
      | Join_failed _ => Some (Ready o)
      end
  | Joined o =>
      match a with
      | Seal_accepted => None
      | Seal_refused _ => None
      | Start => None
      | Intend_granted _ => None
      | Intend_refused _ => None
      | Settle _ => None
      | Return _ => None
      | Hand_back => None
      | Fail _ => None
      | Stop => Some (Joined o)
      | Stopped => None
      | Recover _ => Some (Joined o)
      | Join_accepted => None
      | Join_failed _ => None
      end
  end.

(** A refused event leaves the row as it was. *)
Definition next (s : phase) (a : event) : phase :=
  match branch_step s a with
  | Some s' => s'
  | None => s
  end.

Fixpoint run (s : phase) (es : list event) : phase :=
  match es with
  | [] => s
  | a :: rest => run (next s a) rest
  end.

Definition acting (s : phase) : bool :=
  match s with
  | Acting _ _ => true
  | Awaiting_snapshot | Waiting | Running _ | Draining _ _ | Stopping _
  | Ready _ | Joined _ => false
  end.

Definition live (s : phase) : bool :=
  match s with
  | Running _ | Acting _ _ | Draining _ _ | Stopping _ => true
  | Awaiting_snapshot | Waiting | Ready _ | Joined _ => false
  end.

Definition before_ready (s : phase) : bool :=
  match s with
  | Awaiting_snapshot | Waiting | Running _ | Acting _ _ | Draining _ _
  | Stopping _ => true
  | Ready _ | Joined _ => false
  end.

Definition outcome_journal (o : outcome) : journal :=
  match o with
  | Answered _ j | Handed_back j | Failed _ j | Cancelled j | Interrupted _ j => j
  end.

(** The number of effects already intended. An effect in flight counts. *)
Definition intended (s : phase) : nat :=
  match s with
  | Awaiting_snapshot | Waiting => 0
  | Running j | Stopping j => length j
  | Acting j _ | Draining j _ => S (length j)
  | Ready o | Joined o => length (outcome_journal o)
  end.

(** The position of each effect that enters [Acting] along a run. *)
Fixpoint entered (s : phase) (es : list event) : list nat :=
  match es with
  | [] => []
  | a :: rest =>
      (if acting (next s a) && negb (acting s) then [intended s] else [])
        ++ entered (next s a) rest
  end.

Lemma step_keeps_intended : forall s a, intended s <= intended (next s a).
Proof.
  intros s a. unfold next.
  destruct s as [| | j | j e | j e | j | o | o]; destruct a; simpl;
    try lia; try (rewrite length_app; simpl; lia).
  destruct j; simpl; lia.
Qed.

Lemma entry_adds_one : forall s a,
  acting (next s a) = true -> acting s = false -> intended (next s a) = S (intended s).
Proof.
  intros s a Hnext Hs. unfold next in *.
  destruct s as [| | j | j e | j e | j | o | o]; destruct a; simpl in *;
    try discriminate; try reflexivity.
  destruct j; discriminate.
Qed.

Lemma entered_from_here : forall es s n, In n (entered s es) -> intended s <= n.
Proof.
  induction es as [| a rest IH]; intros s n Hin; simpl in Hin.
  - contradiction.
  - apply in_app_or in Hin. destruct Hin as [Hhead | Hrest].
    + destruct (acting (next s a) && negb (acting s)); simpl in Hhead.
      * destruct Hhead as [<- | []]. lia.
      * contradiction.
    + pose proof (step_keeps_intended s a). pose proof (IH _ _ Hrest). lia.
Qed.

(** Once any effect is intended, no sequence of events returns the
    branch to [Waiting], so the model never runs again from the start. *)
Theorem no_rerun_after_effect : forall es s,
  0 < intended s -> run s es <> Waiting.
Proof.
  induction es as [| a rest IH]; intros s Hpos; simpl.
  - intro Heq. subst s. simpl in Hpos. lia.
  - apply IH. pose proof (step_keeps_intended s a). lia.
Qed.

(** Over any sequence of events, including recovery and repeated
    events, each effect position enters [Acting] at most once. *)
Theorem effect_at_most_once : forall es s, NoDup (entered s es).
Proof.
  induction es as [| a rest IH]; intros s; simpl.
  - constructor.
  - destruct (acting (next s a) && negb (acting s)) eqn:Hentry; simpl.
    + constructor; [| apply IH].
      apply andb_prop in Hentry. destruct Hentry as [Hnext Hs].
      apply negb_true_iff in Hs.
      pose proof (entry_adds_one s a Hnext Hs) as Hup.
      intro Hin. apply entered_from_here in Hin. lia.
    + apply IH.
Qed.

(** An event in [Acting] either leaves the row as it was or leaves
    [Acting]. It never swaps the effect in flight for another one, which
    [entered] would not count. *)
Theorem acting_moves_out : forall s a,
  acting s = true -> acting (next s a) = true -> next s a = s.
Proof.
  intros s a Hs Hn. unfold next in *.
  destruct s as [| | j | j e | j e | j | o | o]; simpl in Hs; try discriminate;
    destruct a; simpl in *; try discriminate; reflexivity.
Qed.

(** A refused intent stores no intent and no journal change. *)
Theorem refused_intent_stores_nothing : forall s e s',
  branch_step s (Intend_refused e) = Some s' -> s' = s.
Proof.
  intros s e s' H.
  destruct s as [| | j | j e0 | j e0 | j | o | o]; simpl in H;
    try discriminate; congruence.
Qed.

(** States reached after a stop request. *)
Definition latched (s : phase) : bool :=
  match s with
  | Draining _ _ | Stopping _ => true
  | Ready o | Joined o =>
      match o with
      | Cancelled _ => true
      | Answered _ _ | Handed_back _ | Failed _ _ | Interrupted _ _ => false
      end
  | Awaiting_snapshot | Waiting | Running _ | Acting _ _ => false
  end.

Lemma latched_step : forall s a,
  latched s = true -> latched (next s a) = true /\ acting (next s a) = false.
Proof.
  intros s a H. unfold next.
  destruct s as [| | j | j e | j e | j | o | o]; simpl in H; try discriminate;
    [| | destruct o; try discriminate | destruct o; try discriminate];
    destruct a; simpl; auto.
Qed.

Lemma latched_run : forall es s,
  latched s = true -> latched (run s es) = true /\ entered s es = [].
Proof.
  induction es as [| a rest IH]; intros s H; simpl.
  - auto.
  - destruct (latched_step s a H) as [Hl Ha].
    destruct (IH _ Hl) as [Hrun Hrest].
    rewrite Ha, Hrest. simpl. auto.
Qed.

(** Every phase before [Ready] accepts a stop request, and an accepted
    stop is never forgotten: no later intent is granted, and any outcome
    the branch reaches is [Cancelled]. This is a safety statement. It does
    not say that the branch finishes. *)
Theorem stop_latched : forall s es,
  before_ready s = true ->
  exists s', branch_step s Stop = Some s' /\
    latched (run s' es) = true /\ entered s' es = [].
Proof.
  intros s es Hbefore.
  destruct s as [| | j | j e | j e | j | o | o]; simpl in Hbefore;
    try discriminate; eexists; (split; [reflexivity | apply latched_run; reflexivity]).
Qed.

(** Recovery is accepted in every phase. A model run with no intended
    effect waits again. Every other live branch ends [Ready]. *)
Theorem recover_total : forall s p,
  exists s', branch_step s (Recover p) = Some s' /\
    (s = Running [] -> s' = Waiting) /\
    (live s = true -> s <> Running [] -> exists o, s' = Ready o) /\
    (live s = false -> s' = s).
Proof.
  intros s p.
  destruct s as [| | [| x j] | j e | j e | j | o | o];
    eexists; (split; [reflexivity |]);
    repeat split; intros; simpl in *;
    first [ discriminate | reflexivity | (eexists; reflexivity) | (exfalso; congruence) ].
Qed.

(** Recovery records the effect in flight as unknown, never as
    confirmed. A later join reads confirmed as "the reply went out". *)
Theorem recover_marks_unknown : forall j e p o,
  (branch_step (Acting j e) (Recover p) = Some (Ready o) \/
   branch_step (Draining j e) (Recover p) = Some (Ready o)) ->
  outcome_journal o = j ++ [(e, Unknown_receipt)].
Proof.
  intros j e p o [H | H]; simpl in H; inversion H; reflexivity.
Qed.

(** A settled outcome never changes. [Ready o] can only become [Joined o],
    and [Joined] is final. *)
Theorem settled_fixed : forall o a s',
  (branch_step (Ready o) a = Some s' -> s' = Ready o \/ s' = Joined o) /\
  (branch_step (Joined o) a = Some s' -> s' = Joined o).
Proof.
  intros o a s'. split; intro H; destruct a; simpl in H;
    try discriminate; inversion H; auto.
Qed.

(** [Settle] records the receipt it carries, in [Acting] and in
    [Draining]. The join reads [Confirmed] as "the reply went out", so a
    row must never record a receipt it did not get. *)
Theorem settle_records_its_receipt : forall j e r,
  branch_step (Acting j e) (Settle r) = Some (Running (j ++ [(e, r)])) /\
  branch_step (Draining j e) (Settle r) = Some (Ready (Cancelled (j ++ [(e, r)]))).
Proof. intros j e r. split; reflexivity. Qed.

(** A row with an effect in flight leaves [Acting] and [Draining] only
    when the receipt arrives or the server recovers. A stop request waits
    in [Draining], so the row stays live, and keeps its claim, until the
    tool call is over. *)
Theorem in_flight_ends_by_settle_or_recover : forall j e a s',
  (branch_step (Acting j e) a = Some s' \/ branch_step (Draining j e) a = Some s') ->
  s' = Draining j e \/ (exists r, a = Settle r) \/ (exists p, a = Recover p).
Proof.
  intros j e a s' [H | H]; destruct a; simpl in H; try discriminate;
    first [ left; congruence
          | right; left; eexists; reflexivity
          | right; right; eexists; reflexivity ].
Qed.

(** A row first runs the model on [Start] from [Waiting], the room-order
    wait. Otherwise [Running] is kept, or reached again from [Acting]
    when the effect's receipt arrives. *)
Theorem running_only_after_start : forall s a j,
  branch_step s a = Some (Running j) ->
  (s = Waiting /\ a = Start /\ j = []) \/
  (exists j0, s = Running j0) \/
  (exists j0 e r, s = Acting j0 e /\ a = Settle r).
Proof.
  intros s a j H.
  destruct s as [| | j0 | j0 e | j0 e | j0 | o | o]; destruct a; simpl in H;
    try discriminate; try (destruct j0; discriminate).
  - left. inversion H. subst. repeat split.
  - right. left. eexists. reflexivity.
  - right. right. do 3 eexists. split; reflexivity.
Qed.

(** A stopping row stays [Stopping] or ends [Cancelled] with the journal
    it had, and the tool's stop report ends it. *)
Theorem stopping_ends_cancelled : forall j,
  (forall a s', branch_step (Stopping j) a = Some s' ->
     s' = Stopping j \/ s' = Ready (Cancelled j)) /\
  branch_step (Stopping j) Stopped = Some (Ready (Cancelled j)).
Proof.
  intros j. split; [| reflexivity].
  intros a s' H. destruct a; simpl in H; try discriminate; inversion H; auto.
Qed.

(** An accepted join moves [Ready o] to [Joined o]. *)
Theorem ready_joins_on_accept : forall o,
  branch_step (Ready o) Join_accepted = Some (Joined o).
Proof. reflexivity. Qed.

(** A row that has not started leaves [Awaiting_snapshot] and [Waiting]
    only by sealing, by [Start] from the room-order wait, or by a stop.
    Every other event is refused or kept, so no effect begins before the
    row runs. *)
Theorem unstarted_row_exits : forall s a s',
  (s = Awaiting_snapshot \/ s = Waiting) -> branch_step s a = Some s' ->
  s' = s \/
  (s = Awaiting_snapshot /\ a = Seal_accepted /\ s' = Waiting) \/
  (exists p, s = Awaiting_snapshot /\ a = Seal_refused p /\ s' = Ready (Failed p [])) \/
  (s = Waiting /\ a = Start /\ s' = Running []) \/
  (a = Stop /\ s' = Ready (Cancelled [])).
Proof.
  intros s a s' [-> | ->] H; destruct a; simpl in H; try discriminate; injection H as <-;
    first [ solve [left; reflexivity]
          | solve [right; left; repeat split]
          | solve [right; right; left; eexists; repeat split]
          | solve [right; right; right; left; repeat split]
          | solve [right; right; right; right; repeat split] ].
Qed.

(** The outcome of a live row names the event that ended it, and keeps
    what that event carried: the answer of [Return], the reason of [Fail]
    or [Recover]. A row ends [Cancelled] only after a stop request, and
    [Interrupted] only by recovery without one. *)
Theorem outcome_names_its_end : forall s a o,
  live s = true -> branch_step s a = Some (Ready o) ->
  match o with
  | Answered d _ => a = Return d
  | Handed_back _ => a = Hand_back
  | Failed p _ => a = Fail p
  | Interrupted p _ => a = Recover p /\ latched s = false
  | Cancelled _ => latched s = true
  end.
Proof.
  intros s a o Hl H.
  destruct s as [| | [| x j] | j e | j e | j | o' | o']; simpl in Hl; try discriminate;
    destruct a; simpl in H; try discriminate; injection H as <-; simpl; try split; reflexivity.
Qed.

(** Bug model: recovery reruns the model even after an effect. *)
Inductive rerun_buggy_step : phase -> event -> phase -> Prop :=
| Rerun_clean : forall s a s', branch_step s a = Some s' -> rerun_buggy_step s a s'
| Rerun_bug : forall j p, rerun_buggy_step (Running j) (Recover p) Waiting.

(** After its receipt, the first effect enters [Acting] again at
    position 0, because [Recover] dropped the journal that held the
    receipt. Entering [Acting] with the same [e] is legal in the correct
    model too; there the journal stays and the next entry is position 1. *)
Theorem buggy_rerun_reissues : forall (e : E) (p : P),
  rerun_buggy_step Waiting Start (Running []) /\
  rerun_buggy_step (Running []) (Intend_granted e) (Acting [] e) /\
  rerun_buggy_step (Acting [] e) (Settle Confirmed) (Running [(e, Confirmed)]) /\
  rerun_buggy_step (Running [(e, Confirmed)]) (Recover p) Waiting /\
  rerun_buggy_step Waiting Start (Running []) /\
  rerun_buggy_step (Running []) (Intend_granted e) (Acting [] e).
Proof.
  intros e p.
  repeat split; try (apply Rerun_clean; reflexivity).
  apply Rerun_bug.
Qed.

(** Bug model: a stop request that arrives while a tool runs is refused.
    [Acting] then has no step for [Stop]. *)
Inductive lost_stop_buggy_step : phase -> event -> phase -> Prop :=
| Lost_clean : forall s a s',
    branch_step s a = Some s' -> a <> Stop -> lost_stop_buggy_step s a s'
| Lost_stop_elsewhere : forall s s',
    branch_step s Stop = Some s' -> acting s = false -> lost_stop_buggy_step s Stop s'.

(** [Acting] is before [Ready] but accepts no stop, which breaks the
    totality in [stop_latched]. The tool's receipt then returns the branch
    to [Running], where a new effect is granted. *)
Theorem buggy_lost_stop : forall j (e e' : E) r,
  before_ready (Acting j e) = true /\
  (forall s', ~ lost_stop_buggy_step (Acting j e) Stop s') /\
  lost_stop_buggy_step (Acting j e) (Settle r) (Running (j ++ [(e, r)])) /\
  lost_stop_buggy_step (Running (j ++ [(e, r)])) (Intend_granted e')
    (Acting (j ++ [(e, r)]) e').
Proof.
  intros j e e' r.
  split; [reflexivity |].
  split; [intros s' H; inversion H; subst; simpl in *; congruence |].
  split; apply Lost_clean; solve [reflexivity | discriminate].
Qed.

End Branch.

(** The arbiter decides who holds which claim. Section 2.3 of the RFC has
    the table. Branches are granted or refused and never wait. Only the
    current lifetime's main turn waits, one request at a time. A claim is
    held until its holder ends. *)
Section Arbiter.
Context {S L T B : Type}.
Context (scope_conflicts : S -> S -> bool).
Context (scope_conflicts_sym : forall x y, scope_conflicts x y = scope_conflicts y x).
Context (L_eq_dec : forall x y : L, {x = y} + {x <> y}).
Context (T_eq_dec : forall x y : T, {x = y} + {x <> y}).
Context (B_eq_dec : forall x y : B, {x = y} + {x <> y}).

(** [Scoped] carries at least one scope, so an empty scope list cannot
    be written. *)
Inductive claim := Whole | Scoped (x : S) (xs : list S) | Ordered.

Definition scopes_meet (xs ys : list S) : bool :=
  existsb (fun x => existsb (scope_conflicts x) ys) xs.

(** [Ordered] conflicts with no claim, [Whole] included: its receiver
    applies writes one at a time and judges conflicts itself (RFC §2.3).
    Two holders of one scope conflict only if [scope_conflicts] is
    reflexive, which the callers keep (README, Keeper fork effects). *)
Definition conflict (c d : claim) : bool :=
  match c, d with
  | Whole, Whole => true
  | Whole, Scoped _ _ => true
  | Whole, Ordered => false
  | Scoped _ _, Whole => true
  | Scoped x xs, Scoped y ys => scopes_meet (x :: xs) (y :: ys)
  | Scoped _ _, Ordered => false
  | Ordered, Whole => false
  | Ordered, Scoped _ _ => false
  | Ordered, Ordered => false
  end.

(** A branch is named by its fork row and its lifetime. A main turn is
    named by its lifetime and its turn, so a late end of one turn never
    touches the claims or the wait of the next. *)
Inductive holder := Branch_holder (b : B) (l : L) | Main_holder (l : L) (t : T).

Inductive main_slot_state := Main_free | Main_waiting (l : L) (t : T) (c : claim).

Record arbiter := { held : list (holder * claim); cur : option L; main_slot : main_slot_state }.

Inductive arbiter_event :=
| Branch_asks (b : B) (l : L) (c : claim)
| Main_asks (l : L) (t : T) (c : claim)
| Branch_done (b : B) (l : L)
| Main_done (l : L) (t : T)
| Main_withdraws (l : L) (t : T)
| Lifetime_begins (l : L)
| Server_start.

(** [Unknown_scope] refuses [Whole] to a branch. [Already_waiting]
    refuses a second main request while one waits. *)
Inductive reason := Held_elsewhere | Unknown_scope | Not_authorized | Already_waiting.

Inductive answer :=
| Granted | Queued | Refused (r : reason) | Released | Main_granted | Wait_ended | Recorded.

Definition same_holder (h h' : holder) : bool :=
  match h, h' with
  | Branch_holder b l, Branch_holder b' l' =>
      if B_eq_dec b b' then (if L_eq_dec l l' then true else false) else false
  | Branch_holder _ _, Main_holder _ _ => false
  | Main_holder _ _, Branch_holder _ _ => false
  | Main_holder l t, Main_holder l' t' =>
      if L_eq_dec l l' then (if T_eq_dec t t' then true else false) else false
  end.

(** Every claim except those of [h]. *)
Definition without (h : holder) (hs : list (holder * claim)) : list (holder * claim) :=
  filter (fun hc => negb (same_holder (fst hc) h)) hs.

Definition clashes (c : claim) (hs : list (holder * claim)) : bool :=
  existsb (fun hc => conflict c (snd hc)) hs.

Definition current (cr : option L) (l : L) : bool :=
  match cr with
  | Some l' => if L_eq_dec l l' then true else false
  | None => false
  end.

Definition grant (h : holder) (c : claim) (s : arbiter) : arbiter :=
  {| held := (h, c) :: held s; cur := cur s; main_slot := main_slot s |}.

Definition empty_arbiter : arbiter := {| held := []; cur := None; main_slot := Main_free |}.

(** A holder other than the waiting main turn has released. The waiting
    turn gets its claim when no other holder's claim conflicts with it. *)
Definition wake (hs : list (holder * claim)) (cr : option L) (lw : L) (tw : T) (cw : claim)
    : arbiter * answer :=
  if clashes cw (without (Main_holder lw tw) hs)
  then ({| held := hs; cur := cr; main_slot := Main_waiting lw tw cw |}, Released)
  else ({| held := (Main_holder lw tw, cw) :: hs; cur := cr; main_slot := Main_free |}, Main_granted).

Definition arbiter_step (s : arbiter) (a : arbiter_event) : arbiter * answer :=
  match a with
  | Branch_asks b l c =>
      if current (cur s) l then
        match c with
        | Whole => (s, Refused Unknown_scope)
        | Scoped _ _ =>
            if clashes c (without (Branch_holder b l) (held s)) then (s, Refused Held_elsewhere)
            else match main_slot s with
                 | Main_free => (grant (Branch_holder b l) c s, Granted)
                 | Main_waiting _ _ cw =>
                     if conflict c cw then (s, Refused Held_elsewhere)
                     else (grant (Branch_holder b l) c s, Granted)
                 end
        | Ordered => (grant (Branch_holder b l) c s, Granted)
        end
      else (s, Refused Not_authorized)
  | Main_asks l t c =>
      if current (cur s) l then
        match main_slot s with
        | Main_free =>
            if clashes c (without (Main_holder l t) (held s))
            then ({| held := held s; cur := cur s; main_slot := Main_waiting l t c |}, Queued)
            else (grant (Main_holder l t) c s, Granted)
        | Main_waiting _ _ _ => (s, Refused Already_waiting)
        end
      else (s, Refused Not_authorized)
  | Branch_done b l =>
      match main_slot s with
      | Main_free =>
          ({| held := without (Branch_holder b l) (held s); cur := cur s; main_slot := Main_free |},
           Released)
      | Main_waiting lw tw cw => wake (without (Branch_holder b l) (held s)) (cur s) lw tw cw
      end
  | Main_done l t =>
      match main_slot s with
      | Main_free =>
          ({| held := without (Main_holder l t) (held s); cur := cur s; main_slot := Main_free |},
           Released)
      | Main_waiting lw tw cw =>
          if same_holder (Main_holder l t) (Main_holder lw tw)
          then ({| held := without (Main_holder l t) (held s); cur := cur s; main_slot := Main_free |},
                Wait_ended)
          else wake (without (Main_holder l t) (held s)) (cur s) lw tw cw
      end
  | Main_withdraws l t =>
      match main_slot s with
      | Main_free => (s, Recorded)
      | Main_waiting lw tw _ =>
          if same_holder (Main_holder l t) (Main_holder lw tw)
          then ({| held := held s; cur := cur s; main_slot := Main_free |}, Wait_ended)
          else (s, Recorded)
      end
  | Lifetime_begins l =>
      (* The lifetime already current changes nothing. A lifetime begins
         once, so this cell only absorbs a repeated write. *)
      if current (cur s) l then (s, Recorded)
      else match main_slot s with
           | Main_free => ({| held := held s; cur := Some l; main_slot := Main_free |}, Recorded)
           | Main_waiting _ _ _ =>
               ({| held := held s; cur := Some l; main_slot := Main_free |}, Wait_ended)
           end
  | Server_start =>
      match main_slot s with
      | Main_free => (empty_arbiter, Recorded)
      | Main_waiting _ _ _ => (empty_arbiter, Wait_ended)
      end
  end.

Lemma scopes_meet_spec : forall xs ys,
  scopes_meet xs ys = true <->
  exists x y, In x xs /\ In y ys /\ scope_conflicts x y = true.
Proof.
  intros xs ys. unfold scopes_meet. rewrite existsb_exists. split.
  - intros [x [Hx Hy]]. apply existsb_exists in Hy. destruct Hy as [y [Hy Hc]].
    exists x, y. auto.
  - intros (x & y & Hx & Hy & Hc). exists x. split; [exact Hx |].
    apply existsb_exists. exists y. auto.
Qed.

Lemma conflict_sym : forall c d, conflict c d = conflict d c.
Proof.
  intros [| x xs |] [| y ys |]; try reflexivity. cbn [conflict].
  apply eq_true_iff_eq. rewrite !scopes_meet_spec.
  split; intros (u & v & Hu & Hv & Hc); exists v, u;
    rewrite scope_conflicts_sym; auto.
Qed.

Lemma same_holder_spec : forall h h', same_holder h h' = true <-> h = h'.
Proof.
  intros [b l | l t] [b' l' | l' t']; simpl; split; intro H; try discriminate;
    repeat match goal with
           | H : context [if ?d then _ else _] |- _ => destruct d; subst; try discriminate
           | |- context [if ?d then _ else _] => destruct d; subst; try congruence
           end; try congruence; reflexivity.
Qed.

Lemma same_holder_refl : forall h, same_holder h h = true.
Proof. intro h. apply same_holder_spec. reflexivity. Qed.

Lemma without_sub : forall h hs x, In x (without h hs) -> In x hs.
Proof. intros h hs x Hin. unfold without in Hin. apply filter_In in Hin. tauto. Qed.

Lemma without_keeps : forall h hs h' c, In (h', c) hs -> h' <> h -> In (h', c) (without h hs).
Proof.
  intros h hs h' c Hin Hne. unfold without. apply filter_In. split; [exact Hin |]. simpl.
  destruct (same_holder h' h) eqn:E; [apply same_holder_spec in E; contradiction | reflexivity].
Qed.

Lemma without_drops : forall h hs c, ~ In (h, c) (without h hs).
Proof.
  intros h hs c Hin. unfold without in Hin. apply filter_In in Hin. destruct Hin as [_ Hf].
  simpl in Hf. rewrite same_holder_refl in Hf. discriminate.
Qed.

Lemma clashes_none : forall c hs h d, clashes c hs = false -> In (h, d) hs -> conflict c d = false.
Proof.
  intros c hs h d Hc Hin. destruct (conflict c d) eqn:E; [| reflexivity].
  assert (clashes c hs = true) as Ht.
  { unfold clashes. apply existsb_exists. exists (h, d). auto. }
  congruence.
Qed.

Lemma clashes_ordered : forall hs, clashes Ordered hs = false.
Proof. induction hs as [| [h d] rest IH]; [reflexivity |]. destruct d; exact IH. Qed.

(** A new claim of any holder keeps every clash the waiting turn had. *)
Lemma clashes_grant : forall c h d hs lw tw,
  clashes c (without (Main_holder lw tw) hs) = true ->
  clashes c (without (Main_holder lw tw) ((h, d) :: hs)) = true.
Proof.
  intros c h d hs lw tw H. unfold without, clashes in *. cbn [filter fst].
  destruct (negb (same_holder h (Main_holder lw tw))); cbn [existsb];
    [rewrite H; apply orb_true_r | exact H].
Qed.

Lemma current_some : forall cr l, current cr l = true -> cr = Some l.
Proof.
  intros [l' |] l H; simpl in H; [| discriminate].
  destruct (L_eq_dec l l'); [subst; reflexivity | discriminate].
Qed.

Lemma current_self : forall l, current (Some l) l = true.
Proof. intro l. simpl. destruct (L_eq_dec l l); [reflexivity | contradiction]. Qed.

Lemma current_other : forall cr l, cr <> Some l -> current cr l = false.
Proof.
  intros [l' |] l H; simpl; [| reflexivity].
  destruct (L_eq_dec l l'); [subst; contradiction | reflexivity].
Qed.

(** Break every decision in an arbiter step into its cases. Constructor
    matches go first, so a condition is split only once its claim and slot
    are known. The last reduction runs after the loop, because a failing
    pass of [repeat] undoes its own reduction. *)
Ltac arbiter_cases :=
  repeat (try unfold wake in *; cbn [arbiter_step fst snd held cur main_slot grant] in *;
          match goal with
          | |- context [match ?x with Whole => _ | Scoped _ _ => _ | Ordered => _ end] => destruct x
          | |- context [match ?x with Main_free => _ | Main_waiting _ _ _ => _ end] => destruct x
          | |- context [if ?x then _ else _] => let E := fresh "E" in destruct x eqn:E
          end);
  cbn [arbiter_step fst snd held cur main_slot grant] in *.

(** Two different holders never hold conflicting claims. *)
Definition compatible (hs : list (holder * claim)) : Prop :=
  forall h1 c1 h2 c2, In (h1, c1) hs -> In (h2, c2) hs -> h1 <> h2 -> conflict c1 c2 = false.

Lemma compatible_without : forall h hs, compatible hs -> compatible (without h hs).
Proof.
  unfold compatible. intros h hs H h1 c1 h2 c2 H1 H2 Hne.
  apply without_sub in H1. apply without_sub in H2. exact (H h1 c1 h2 c2 H1 H2 Hne).
Qed.

Lemma compatible_grant : forall h c hs,
  compatible hs -> clashes c (without h hs) = false -> compatible ((h, c) :: hs).
Proof.
  unfold compatible. intros h c hs H Hc h1 c1 h2 c2 H1 H2 Hne.
  destruct H1 as [E1 | H1]; destruct H2 as [E2 | H2].
  - inversion E1; inversion E2; subst. contradiction.
  - inversion E1; subst.
    eapply clashes_none; [exact Hc | apply without_keeps; [exact H2 | congruence]].
  - inversion E2; subst. rewrite conflict_sym.
    eapply clashes_none; [exact Hc | apply without_keeps; [exact H1 | congruence]].
  - exact (H h1 c1 h2 c2 H1 H2 Hne).
Qed.

Theorem claims_compatible : forall s a,
  compatible (held s) -> compatible (held (fst (arbiter_step s a))).
Proof.
  intros [hs cr sl] a H. destruct a; arbiter_cases;
    first [ exact H
          | apply compatible_without; exact H
          | apply compatible_grant; [exact H | first [assumption | apply clashes_ordered]]
          | apply compatible_grant; [apply compatible_without; exact H | assumption]
          | intros h1 c1 h2 c2 [] ].
Qed.

(** The events that end holder [h]. Server start ends every holder. *)
Definition ends (h : holder) (a : arbiter_event) : Prop :=
  match a with
  | Branch_done b l => h = Branch_holder b l
  | Main_done l t => h = Main_holder l t
  | Branch_asks _ _ _ | Main_asks _ _ _ | Main_withdraws _ _ | Lifetime_begins _ => False
  | Server_start => True
  end.

(** A claim stays until its holder ends. A lifetime change is not an end. *)
Theorem claims_kept : forall s a h c,
  In (h, c) (held s) -> ~ ends h a -> In (h, c) (held (fst (arbiter_step s a))).
Proof.
  intros [hs cr sl] a h c Hin Hn. destruct a; cbn [ends] in Hn; arbiter_cases;
    first [ exact Hin
          | right; exact Hin
          | apply without_keeps; [exact Hin | exact Hn]
          | right; apply without_keeps; [exact Hin | exact Hn]
          | exfalso; exact (Hn I) ].
Qed.

(** After a holder ends, it holds nothing. *)
Theorem done_releases : forall s c,
  (forall b l, ~ In (Branch_holder b l, c) (held (fst (arbiter_step s (Branch_done b l))))) /\
  (forall l t, ~ In (Main_holder l t, c) (held (fst (arbiter_step s (Main_done l t))))).
Proof.
  intros [hs cr sl] c. split; intros; arbiter_cases; intro Hin;
    first [ exact (without_drops _ _ _ Hin)
          | destruct Hin as [Heq | Hin];
            [ inversion Heq; subst; rewrite same_holder_refl in *; discriminate
            | exact (without_drops _ _ _ Hin) ] ].
Qed.

(** A branch's request is granted or refused. It never queues and never
    changes the main turn's slot. *)
Theorem branch_never_waits : forall s b l c,
  main_slot (fst (arbiter_step s (Branch_asks b l c))) = main_slot s /\
  snd (arbiter_step s (Branch_asks b l c)) <> Queued.
Proof.
  intros [hs cr sl] b l c. arbiter_cases; split; solve [reflexivity | discriminate].
Qed.

(** A branch of the current lifetime is granted any claim but [Whole] when
    no other holder's claim and no waited-for claim conflicts with it. *)
Theorem branch_granted_when_free : forall s b l c,
  cur s = Some l -> c <> Whole ->
  clashes c (without (Branch_holder b l) (held s)) = false ->
  (forall lw tw cw, main_slot s = Main_waiting lw tw cw -> conflict c cw = false) ->
  arbiter_step s (Branch_asks b l c) = (grant (Branch_holder b l) c s, Granted).
Proof.
  intros [hs cr sl] b l c Hcur Hw Hcl Hslot. cbn [held cur main_slot] in *. subst cr.
  cbn [arbiter_step cur held main_slot]. rewrite current_self.
  destruct c as [| x xs |]; [contradiction | | reflexivity].
  rewrite Hcl. destruct sl as [| lw tw cw]; [reflexivity |].
  rewrite (Hslot lw tw cw eq_refl). reflexivity.
Qed.

(** No branch ever holds [Whole]. *)
Definition no_branch_whole (hs : list (holder * claim)) : Prop :=
  forall b l, ~ In (Branch_holder b l, Whole) hs.

Lemma no_branch_whole_without : forall h hs, no_branch_whole hs -> no_branch_whole (without h hs).
Proof. intros h hs H b l Hin. apply without_sub in Hin. exact (H b l Hin). Qed.

Lemma no_branch_whole_cons : forall h c hs,
  no_branch_whole hs -> (forall b l, (h, c) <> (Branch_holder b l, Whole)) ->
  no_branch_whole ((h, c) :: hs).
Proof.
  intros h c hs H Hne b l [E | Hin]; [exact (Hne b l E) | exact (H b l Hin)].
Qed.

Theorem whole_never_to_branch : forall s a,
  no_branch_whole (held s) -> no_branch_whole (held (fst (arbiter_step s a))).
Proof.
  intros [hs cr sl] a H. destruct a; arbiter_cases;
    first [ exact H
          | apply no_branch_whole_without; exact H
          | apply no_branch_whole_cons; [exact H | intros ? ?; discriminate]
          | apply no_branch_whole_cons;
              [apply no_branch_whole_without; exact H | intros ? ?; discriminate]
          | intros ? ? [] ].
Qed.

(** While the main turn waits for [cw], no branch is granted a claim that
    conflicts with [cw]. *)
Theorem main_not_overtaken : forall s b l c lw tw cw,
  main_slot s = Main_waiting lw tw cw ->
  snd (arbiter_step s (Branch_asks b l c)) = Granted ->
  conflict c cw = false.
Proof.
  intros [hs cr sl] b l c lw tw cw Hslot. cbn [main_slot] in Hslot. subst sl.
  arbiter_cases; intro Hg; first [discriminate Hg | assumption | destruct cw; reflexivity].
Qed.

(** A main request of the current lifetime with a free slot is granted
    when nothing conflicts, and queued otherwise. It is never refused. *)
Theorem main_queues_only_when_blocked : forall s l t c,
  cur s = Some l -> main_slot s = Main_free ->
  arbiter_step s (Main_asks l t c) =
    if clashes c (without (Main_holder l t) (held s))
    then ({| held := held s; cur := cur s; main_slot := Main_waiting l t c |}, Queued)
    else (grant (Main_holder l t) c s, Granted).
Proof.
  intros [hs cr sl] l t c Hcur Hfree. cbn [cur main_slot held] in *. subst cr sl.
  cbn [arbiter_step cur held main_slot]. rewrite current_self. reflexivity.
Qed.

(** The main turn waits only while another holder's claim conflicts with
    the claim it waits for. *)
Definition wait_justified (s : arbiter) : Prop :=
  forall lw tw cw, main_slot s = Main_waiting lw tw cw ->
    clashes cw (without (Main_holder lw tw) (held s)) = true.

Theorem wait_is_justified : forall s a, wait_justified s -> wait_justified (fst (arbiter_step s a)).
Proof.
  intros [hs cr sl] a H. unfold wait_justified in *. cbn [main_slot held] in H.
  destruct a; arbiter_cases; intros lw' tw' cw' Hw; cbn in Hw;
    first [ discriminate Hw
          | exact (H _ _ _ Hw)
          | apply clashes_grant; exact (H _ _ _ Hw)
          | inversion Hw; subst; first [assumption | apply clashes_grant; exact (H _ _ _ eq_refl)] ].
Qed.

(** When a branch, or another main turn, releases while the main turn
    waits for [cw], the main turn gets [cw] in that same event if no other
    holder's claim conflicts with it, and keeps waiting otherwise. *)
Theorem main_granted_when_free : forall hs cr lw tw cw a rest,
  (exists b l, a = Branch_done b l /\ rest = without (Branch_holder b l) hs) \/
  (exists l t, a = Main_done l t /\ Main_holder l t <> Main_holder lw tw /\
               rest = without (Main_holder l t) hs) ->
  arbiter_step {| held := hs; cur := cr; main_slot := Main_waiting lw tw cw |} a =
    if clashes cw (without (Main_holder lw tw) rest)
    then ({| held := rest; cur := cr; main_slot := Main_waiting lw tw cw |}, Released)
    else ({| held := (Main_holder lw tw, cw) :: rest; cur := cr; main_slot := Main_free |},
          Main_granted).
Proof.
  intros hs cr lw tw cw a rest [(b & l & -> & ->) | (l & t & -> & Hne & ->)];
    cbn [arbiter_step main_slot held cur].
  - unfold wake. reflexivity.
  - destruct (same_holder (Main_holder l t) (Main_holder lw tw)) eqn:E.
    + apply same_holder_spec in E. contradiction.
    + unfold wake. reflexivity.
Qed.

(** Only the current lifetime's main turn waits. A lifetime change ends
    the old main turn's wait, so a wait never points at a turn that is
    itself waiting under another lifetime. *)
Definition waiter_current (s : arbiter) : Prop :=
  forall lw tw cw, main_slot s = Main_waiting lw tw cw -> cur s = Some lw.

Theorem waiter_is_current : forall s a,
  waiter_current s -> waiter_current (fst (arbiter_step s a)).
Proof.
  intros [hs cr sl] a H. unfold waiter_current in *. cbn [main_slot cur] in H.
  destruct a; arbiter_cases; intros lw' tw' cw' Hw; cbn in Hw;
    first [ discriminate Hw
          | exact (H _ _ _ Hw)
          | inversion Hw; subst; apply current_some; assumption
          | inversion Hw; subst; exact (H _ _ _ eq_refl) ].
Qed.

(** A main turn that ends or withdraws is not waiting after that event,
    whether or not it held a claim. *)
Theorem wait_ends_with_its_turn : forall s l t c,
  main_slot (fst (arbiter_step s (Main_done l t))) <> Main_waiting l t c /\
  main_slot (fst (arbiter_step s (Main_withdraws l t))) <> Main_waiting l t c.
Proof.
  intros [hs cr sl] l t c. split; arbiter_cases; intro Heq;
    first [ discriminate Heq | inversion Heq; subst; rewrite same_holder_refl in *; discriminate ].
Qed.

(** The wait stays through another main request, another turn's
    withdrawal and a repeated start of the current lifetime. *)
Theorem wait_kept_by_others : forall s a lw tw cw,
  main_slot s = Main_waiting lw tw cw ->
  (exists l t c, a = Main_asks l t c) \/
  (exists l t, a = Main_withdraws l t /\ Main_holder l t <> Main_holder lw tw) \/
  (exists l, a = Lifetime_begins l /\ cur s = Some l) ->
  main_slot (fst (arbiter_step s a)) = Main_waiting lw tw cw.
Proof.
  intros [hs cr sl] a lw tw cw Hslot Ha. cbn [main_slot cur] in *. subst sl.
  destruct Ha as [(l & t & c & ->) | [(l & t & -> & Hne) | (l & -> & ->)]].
  - arbiter_cases; reflexivity.
  - cbn [arbiter_step main_slot].
    destruct (same_holder (Main_holder l t) (Main_holder lw tw)) eqn:E;
      [apply same_holder_spec in E; contradiction | reflexivity].
  - cbn [arbiter_step cur]. rewrite current_self. reflexivity.
Qed.

(** After [Lifetime_begins l], the current lifetime is [l]. *)
Theorem lifetime_sets_cur : forall s l, cur (fst (arbiter_step s (Lifetime_begins l))) = Some l.
Proof.
  intros [hs cr sl] l. arbiter_cases; first [reflexivity | apply current_some; assumption].
Qed.

(** A request from any lifetime other than [cur] is neither granted nor
    queued, and changes nothing. *)
Theorem old_lifetime_gets_nothing : forall s b l t c,
  cur s <> Some l ->
  arbiter_step s (Branch_asks b l c) = (s, Refused Not_authorized) /\
  arbiter_step s (Main_asks l t c) = (s, Refused Not_authorized).
Proof.
  intros s b l t c H. cbn [arbiter_step]. rewrite (current_other _ _ H). split; reflexivity.
Qed.

(** Server start leaves no claim, no waiting main turn and no lifetime. *)
Theorem reset_clears : forall s, fst (arbiter_step s Server_start) = empty_arbiter.
Proof. intros [hs cr [| lw tw cw]]; reflexivity. Qed.

(** Only [Lifetime_begins] and [Server_start] change the current
    lifetime. A release, a request, a withdrawal or a refusal leaves it as
    it was, so a branch of an old lifetime never makes that lifetime
    current again. *)
Theorem cur_moves_only_by_lifetime_or_start : forall s a,
  (forall l, a <> Lifetime_begins l) -> a <> Server_start ->
  cur (fst (arbiter_step s a)) = cur s.
Proof.
  intros [hs cr sl] a Hl Hs.
  destruct a as [b l c | l t c | b l | l t | l t | l |];
    [| | | | | exfalso; exact (Hl l eq_refl) | exfalso; exact (Hs eq_refl)];
    arbiter_cases; reflexivity.
Qed.

(** While a main request waits, a second request of the current lifetime
    is refused with [Already_waiting] and changes nothing, whatever it
    asks. A request of another lifetime gets [Not_authorized]
    ([old_lifetime_gets_nothing]). *)
Theorem second_main_ask_refused : forall s l t c lw tw cw,
  main_slot s = Main_waiting lw tw cw -> cur s = Some l ->
  arbiter_step s (Main_asks l t c) = (s, Refused Already_waiting).
Proof.
  intros [hs cr sl] l t c lw tw cw Hslot Hcur. cbn [main_slot cur] in *. subst sl cr.
  cbn [arbiter_step cur main_slot]. rewrite current_self. reflexivity.
Qed.

(** A refusal changes nothing and names its cause. [Not_authorized]: the
    request's lifetime is not current. [Unknown_scope]: a current branch
    asked [Whole]. [Already_waiting]: a current main turn asked while one
    waits. [Held_elsewhere]: a current branch asked a [Scoped] claim. *)
Theorem refusal_names_its_cause : forall s a r,
  snd (arbiter_step s a) = Refused r ->
  fst (arbiter_step s a) = s /\
  match r with
  | Not_authorized =>
      exists l, cur s <> Some l /\
        ((exists b c, a = Branch_asks b l c) \/ (exists t c, a = Main_asks l t c))
  | Unknown_scope => exists b l, a = Branch_asks b l Whole /\ cur s = Some l
  | Already_waiting =>
      exists l t c lw tw cw, a = Main_asks l t c /\ cur s = Some l /\
        main_slot s = Main_waiting lw tw cw
  | Held_elsewhere => exists b l x xs, a = Branch_asks b l (Scoped x xs) /\ cur s = Some l
  end.
Proof.
  intros [hs cr sl] a r H.
  destruct a as [b l c | l t c | b l | l t | l t | l |]; arbiter_cases;
    try discriminate H; injection H as <-; split; try reflexivity; cbn [cur main_slot];
    first
      [ exists l; split;
          [ intro Heq; subst cr; rewrite current_self in *; discriminate
          | first [ left; do 2 eexists; reflexivity | right; do 2 eexists; reflexivity ] ]
      | do 2 eexists; split; [reflexivity | apply current_some; assumption]
      | do 6 eexists; split; [reflexivity | split; [apply current_some; assumption | reflexivity]]
      | do 4 eexists; split; [reflexivity | apply current_some; assumption] ].
Qed.

(** [Wait_ended] says that a main turn's wait is over without a claim:
    the waiting turn ended or withdrew, a new lifetime began, or the
    server started. It answers nothing else. *)
Theorem wait_ended_exactly : forall s a,
  snd (arbiter_step s a) = Wait_ended <->
  exists lw tw cw, main_slot s = Main_waiting lw tw cw /\
    (a = Main_done lw tw \/ a = Main_withdraws lw tw \/ a = Server_start \/
     exists l, a = Lifetime_begins l /\ cur s <> Some l).
Proof.
  intros [hs cr sl] a. split.
  - destruct a as [b l c | l t c | b l | l t | l t | l |]; arbiter_cases; intro H;
      try discriminate H; cbn [main_slot cur];
      try (apply same_holder_spec in E; injection E as -> ->);
      do 3 eexists; split; try reflexivity;
      first [ left; reflexivity | right; left; reflexivity | right; right; left; reflexivity
            | right; right; right; exists l; split;
                [reflexivity | intro Heq; subst cr; rewrite current_self in *; discriminate] ].
  - intros (lw & tw & cw & Hslot & Ha). cbn [main_slot cur] in *. subst sl.
    destruct Ha as [-> | [-> | [-> | (l & -> & Hl)]]]; cbn [arbiter_step main_slot cur snd];
      try rewrite same_holder_refl; try rewrite (current_other _ _ Hl); reflexivity.
Qed.

(** [Released] answers only a branch's end or a main turn's end. *)
Theorem released_only_on_done : forall s a,
  snd (arbiter_step s a) = Released ->
  (exists b l, a = Branch_done b l) \/ (exists l t, a = Main_done l t).
Proof.
  intros [hs cr sl] a.
  destruct a as [b l c | l t c | b l | l t | l t | l |]; arbiter_cases; intro H;
    try discriminate H; eauto.
Qed.

(** Decide every equality test on concrete names in the goal. *)
Ltac decide_names :=
  repeat (match goal with
          | |- context [L_eq_dec ?x ?y] => destruct (L_eq_dec x y)
          | |- context [B_eq_dec ?x ?y] => destruct (B_eq_dec x y)
          | |- context [T_eq_dec ?x ?y] => destruct (T_eq_dec x y)
          end; try congruence).

(** Bug model: a branch's scoped request ignores the waiting main turn. *)
Inductive no_priority_step : arbiter -> arbiter_event -> arbiter * answer -> Prop :=
| No_priority_clean : forall s a r, arbiter_step s a = r -> no_priority_step s a r
| No_priority_bug : forall s b l x xs,
    current (cur s) l = true ->
    clashes (Scoped x xs) (without (Branch_holder b l) (held s)) = false ->
    no_priority_step s (Branch_asks b l (Scoped x xs))
      (grant (Branch_holder b l) (Scoped x xs) s, Granted).

(** The main turn waits for [Whole] because branch [b1] holds [x]. Branch
    [b2] takes [y] ahead of it, which [main_not_overtaken] forbids. When
    [b1] then ends, the main turn still waits, because [b2] holds [y]. *)
Theorem buggy_no_priority_overtakes : forall b1 b2 l t x y,
  b1 <> b2 -> scope_conflicts y x = false ->
  no_priority_step
    {| held := [(Branch_holder b1 l, Scoped x [])]; cur := Some l;
       main_slot := Main_waiting l t Whole |}
    (Branch_asks b2 l (Scoped y []))
    (grant (Branch_holder b2 l) (Scoped y [])
       {| held := [(Branch_holder b1 l, Scoped x [])]; cur := Some l;
          main_slot := Main_waiting l t Whole |}, Granted) /\
  conflict (Scoped y []) Whole = true /\
  main_slot (fst (arbiter_step
    {| held := [(Branch_holder b2 l, Scoped y []); (Branch_holder b1 l, Scoped x [])];
       cur := Some l; main_slot := Main_waiting l t Whole |} (Branch_done b1 l)))
    = Main_waiting l t Whole.
Proof.
  intros b1 b2 l t x y Hne Hyx. split; [| split; [reflexivity |]].
  - apply No_priority_bug; [apply current_self |].
    cbn. decide_names. cbn. rewrite Hyx. reflexivity.
  - cbn. decide_names. cbn. decide_names; reflexivity.
Qed.

(** Bug model: a branch's request skips the lifetime check. *)
Inductive old_grant_step : arbiter -> arbiter_event -> arbiter * answer -> Prop :=
| Old_grant_clean : forall s a r, arbiter_step s a = r -> old_grant_step s a r
| Old_grant_bug : forall s b l,
    old_grant_step s (Branch_asks b l Ordered) (grant (Branch_holder b l) Ordered s, Granted).

(** Two lifetimes begin in turn. A branch of the first is then granted a
    claim, which [old_lifetime_gets_nothing] forbids. *)
Theorem buggy_old_lifetime_granted : forall b l_old l_new s2,
  l_old <> l_new ->
  s2 = fst (arbiter_step (fst (arbiter_step empty_arbiter (Lifetime_begins l_old)))
                         (Lifetime_begins l_new)) ->
  cur s2 <> Some l_old /\
  old_grant_step s2 (Branch_asks b l_old Ordered) (grant (Branch_holder b l_old) Ordered s2, Granted).
Proof.
  intros b l_old l_new s2 Hne Hs2. split; [| apply Old_grant_bug].
  subst s2. cbn. decide_names. cbn. decide_names; congruence.
Qed.

(** Branches and the arbiter together. Section 2.5 of the RFC writes each
    row change and its arbiter change as one transaction, so one event of
    [sys_step] is one transaction. A branch asks the arbiter only from
    [Running], an effect enters [Acting] only when its claim is granted,
    and a row releases every claim when it stops being live. Server start
    recovers every row and clears the arbiter in one step, because the
    writers of the previous process have all ended. *)
Section Compose.
Context {D P E : Type}.
(** The claim each effect takes. Layer L2 of the RFC tests it per tool. *)
Context (claim_of : E -> claim).

Definition row : Type := (L * @phase D P E)%type.

Record system := { arb : arbiter; rows : B -> option row }.

Definition set_row (b : B) (r : option row) (rs : B -> option row) : B -> option row :=
  fun b' => if B_eq_dec b b' then r else rs b'.

(** [Intend] asks the arbiter for the effect's claim. [Row_event] carries
    every other branch event; the arbiter's answers reach a row only
    through [Intend]. [Main_event] carries the main turn's and the
    lifetime's events; the branch events of the arbiter reach it only
    through the rows. *)
Inductive sys_event :=
| Fork (b : B) (l : L)
| Intend (b : B) (e : E)
| Row_event (b : B) (a : @event D P E)
| Main_event (a : arbiter_event)
| Restart (p : P).

(** Row [b] takes phase [s']. A row that is no longer live releases its
    claims in the same step. *)
Definition move_row (sys : system) (b : B) (l : L) (s' : @phase D P E) : system :=
  {| arb := if live s' then arb sys else fst (arbiter_step (arb sys) (Branch_done b l));
     rows := set_row b (Some (l, s')) (rows sys) |}.

Definition sys_step (sys : system) (ev : sys_event) : system :=
  match ev with
  | Fork b l =>
      match rows sys b with
      | None => {| arb := arb sys; rows := set_row b (Some (l, Awaiting_snapshot)) (rows sys) |}
      | Some _ => sys
      end
  | Intend b e =>
      match rows sys b with
      | Some (l, Running j) =>
          match arbiter_step (arb sys) (Branch_asks b l (claim_of e)) with
          | (a', Granted) => {| arb := a'; rows := set_row b (Some (l, Acting j e)) (rows sys) |}
          | (_, Queued) | (_, Refused _) | (_, Released) | (_, Main_granted)
          | (_, Wait_ended) | (_, Recorded) => sys
          end
      | Some (_, (Awaiting_snapshot | Waiting | Acting _ _ | Draining _ _ | Stopping _
                 | Ready _ | Joined _)) | None => sys
      end
  | Row_event b a =>
      match a with
      | Intend_granted _ | Intend_refused _ => sys
      | Seal_accepted | Seal_refused _ | Start | Settle _ | Return _ | Hand_back | Fail _
      | Stop | Stopped | Recover _ | Join_accepted | Join_failed _ =>
          match rows sys b with
          | Some (l, s) =>
              match branch_step s a with
              | Some s' => move_row sys b l s'
              | None => sys
              end
          | None => sys
          end
      end
  | Main_event a =>
      match a with
      | Main_asks _ _ _ | Main_done _ _ | Main_withdraws _ _ | Lifetime_begins _ =>
          {| arb := fst (arbiter_step (arb sys) a); rows := rows sys |}
      | Branch_asks _ _ _ | Branch_done _ _ | Server_start => sys
      end
  | Restart p =>
      {| arb := fst (arbiter_step (arb sys) Server_start);
         rows := fun b => match rows sys b with
                          | Some (l, s) => Some (l, next s (Recover p))
                          | None => None
                          end |}
  end.

Definition init_system : system := {| arb := empty_arbiter; rows := fun _ => None |}.

Fixpoint run_with (step : system -> sys_event -> system) (sys : system)
    (evs : list sys_event) : system :=
  match evs with
  | [] => sys
  | ev :: rest => run_with step (step sys ev) rest
  end.

(** The effects a row has taken claims for and not yet released: its
    journal and the effect in flight. *)
Definition intends (s : @phase D P E) (e : E) : Prop :=
  match s with
  | Running j | Stopping j => In e (map fst j)
  | Acting j e' | Draining j e' => e = e' \/ In e (map fst j)
  | Awaiting_snapshot | Waiting | Ready _ | Joined _ => False
  end.

Record sound (sys : system) : Prop := {
  sound_compatible : compatible (held (arb sys));
  sound_owner : forall b l c, In (Branch_holder b l, c) (held (arb sys)) ->
    exists s, rows sys b = Some (l, s) /\ live s = true;
  sound_cover : forall b l s e, rows sys b = Some (l, s) -> intends s e ->
    In (Branch_holder b l, claim_of e) (held (arb sys))
}.

Lemma intends_live : forall s e, intends s e -> live s = true.
Proof. intros [| | j | j e' | j e' | j | o | o] e H; cbn in H; solve [reflexivity | contradiction]. Qed.

Lemma recover_not_live : forall (s : @phase D P E) p, live (next s (Recover p)) = false.
Proof. intros [| | [| hd tl] | j e' | j e' | j | o | o] p; reflexivity. Qed.

(** Apart from a granted intent, a step never adds an intended effect. *)
Lemma intends_step : forall s a s' e,
  branch_step s a = Some s' -> (forall e', a <> Intend_granted e') ->
  intends s' e -> intends s e.
Proof.
  intros s a s' e H Hn Hi.
  destruct s as [| | j | j e0 | j e0 | j | o | o], a; cbn in H; try discriminate;
    try (match type of H with context [match ?x with [] => _ | _ :: _ => _ end] => destruct x end);
    inversion H; subst; cbn in Hi |- *; try contradiction; try exact Hi.
  all: first [ exfalso; eapply Hn; reflexivity
             | rewrite map_app, in_app_iff in Hi; cbn in Hi; intuition congruence ].
Qed.

Lemma set_row_same : forall b r rs, set_row b r rs b = r.
Proof. intros b r rs. unfold set_row. destruct (B_eq_dec b b); congruence. Qed.

Lemma set_row_other : forall b b' r rs, b <> b' -> set_row b r rs b' = rs b'.
Proof. intros b b' r rs H. unfold set_row. destruct (B_eq_dec b b'); congruence. Qed.

Lemma branch_ask_granted : forall s b l c,
  snd (arbiter_step s (Branch_asks b l c)) = Granted ->
  fst (arbiter_step s (Branch_asks b l c)) = grant (Branch_holder b l) c s.
Proof. intros [hs cr sl] b l c H. arbiter_cases; solve [reflexivity | discriminate]. Qed.

(** A claim after a step was held before, belongs to a main turn, or was
    just granted to the branch that asked. *)
Lemma held_after : forall s a h c,
  In (h, c) (held (fst (arbiter_step s a))) ->
  In (h, c) (held s) \/ (exists l t, h = Main_holder l t) \/
  (exists b l, a = Branch_asks b l c /\ h = Branch_holder b l).
Proof.
  intros [hs cr sl] a h c Hin. revert Hin. destruct a; arbiter_cases; intro Hin;
    first [ left; exact Hin
          | left; eapply without_sub; exact Hin
          | destruct Hin as [Heq | Hin];
            [ inversion Heq; subst; solve [right; left; eauto | right; right; eauto]
            | left; first [exact Hin | eapply without_sub; exact Hin] ]
          | destruct Hin ].
Qed.

Lemma sound_move : forall sys b l s a s',
  sound sys -> rows sys b = Some (l, s) -> branch_step s a = Some s' ->
  (forall e', a <> Intend_granted e') -> sound (move_row sys b l s').
Proof.
  intros sys b l s a s' [Hc Ho Hv] Hb Hstep Hn. unfold move_row.
  destruct (live s') eqn:Hl; split; cbn [arb rows].
  - exact Hc.
  - intros b0 l0 c Hin. destruct (Ho b0 l0 c Hin) as (s0 & Hs0 & Hl0).
    destruct (B_eq_dec b b0) as [-> | Hne].
    + rewrite Hb in Hs0. inversion Hs0; subst. exists s'. rewrite set_row_same. auto.
    + exists s0. rewrite set_row_other by exact Hne. auto.
  - intros b0 l0 s0 e1 Hs0 Hi. destruct (B_eq_dec b b0) as [-> | Hne].
    + rewrite set_row_same in Hs0. inversion Hs0; subst.
      exact (Hv b0 l0 s e1 Hb (intends_step s a s0 e1 Hstep Hn Hi)).
    + rewrite set_row_other in Hs0 by exact Hne. exact (Hv b0 l0 s0 e1 Hs0 Hi).
  - apply claims_compatible. exact Hc.
  - intros b0 l0 c Hin.
    destruct (held_after _ _ _ _ Hin) as [Hold | [(l1 & t1 & Heq) | (b1 & l1 & Heq & _)]];
      [| discriminate | discriminate].
    destruct (Ho b0 l0 c Hold) as (s0 & Hs0 & Hl0).
    destruct (B_eq_dec b b0) as [-> | Hne].
    + rewrite Hb in Hs0. inversion Hs0; subst.
      exfalso. exact (proj1 (done_releases (arb sys) c) b0 l0 Hin).
    + exists s0. rewrite set_row_other by exact Hne. auto.
  - intros b0 l0 s0 e1 Hs0 Hi. destruct (B_eq_dec b b0) as [-> | Hne].
    + rewrite set_row_same in Hs0. inversion Hs0; subst.
      rewrite (intends_live s0 e1 Hi) in Hl. discriminate.
    + rewrite set_row_other in Hs0 by exact Hne.
      apply claims_kept; [exact (Hv b0 l0 s0 e1 Hs0 Hi) | cbn [ends]; congruence].
Qed.

Lemma sound_init : sound init_system.
Proof.
  split; cbn.
  - intros h1 c1 h2 c2 [].
  - intros b l c [].
  - intros b l s e H. discriminate.
Qed.

Lemma sound_step : forall sys ev, sound sys -> sound (sys_step sys ev).
Proof.
  intros sys ev [Hc Ho Hv]. destruct ev as [b l | b e | b a | a | p].
  - (* Fork *)
    cbn [sys_step]. destruct (rows sys b) as [r |] eqn:Hb; [split; assumption |].
    split; cbn; [exact Hc | |].
    + intros b0 l0 c Hin. destruct (Ho b0 l0 c Hin) as (s & Hs & Hl).
      destruct (B_eq_dec b b0) as [-> | Hne]; [congruence |].
      exists s. rewrite set_row_other by exact Hne. auto.
    + intros b0 l0 s e Hs Hi. destruct (B_eq_dec b b0) as [-> | Hne].
      * rewrite set_row_same in Hs. inversion Hs; subst. contradiction.
      * rewrite set_row_other in Hs by exact Hne. exact (Hv b0 l0 s e Hs Hi).
  - (* Intend *)
    cbn [sys_step]. destruct (rows sys b) as [[l s] |] eqn:Hb; [| split; assumption].
    destruct s as [| | j | j e0 | j e0 | j | o | o]; try (split; assumption).
    destruct (arbiter_step (arb sys) (Branch_asks b l (claim_of e))) as [a' ans] eqn:Hst.
    destruct ans; try (split; assumption).
    assert (Ha : a' = grant (Branch_holder b l) (claim_of e) (arb sys)).
    { pose proof (branch_ask_granted (arb sys) b l (claim_of e)) as G.
      rewrite Hst in G. apply G. reflexivity. }
    assert (Hcomp : compatible (held a')).
    { pose proof (claims_compatible (arb sys) (Branch_asks b l (claim_of e)) Hc) as G.
      rewrite Hst in G. exact G. }
    subst a'. split; cbn [arb rows held grant]; [exact Hcomp | |].
    + intros b0 l0 c [Heq | Hin].
      * inversion Heq; subst. exists (Acting j e). rewrite set_row_same. split; reflexivity.
      * destruct (Ho b0 l0 c Hin) as (s & Hs & Hl).
        destruct (B_eq_dec b b0) as [-> | Hne].
        -- rewrite Hb in Hs. inversion Hs; subst. exists (Acting j e).
           rewrite set_row_same. auto.
        -- exists s. rewrite set_row_other by exact Hne. auto.
    + intros b0 l0 s e1 Hs Hi. destruct (B_eq_dec b b0) as [-> | Hne].
      * rewrite set_row_same in Hs. inversion Hs; subst. destruct Hi as [-> | Hi]; [left; reflexivity |].
        right. exact (Hv b0 l0 (Running j) e1 Hb Hi).
      * rewrite set_row_other in Hs by exact Hne. right. exact (Hv b0 l0 s e1 Hs Hi).
  - (* Row_event *)
    destruct a; cbn [sys_step]; try (split; assumption);
      destruct (rows sys b) as [[l s] |] eqn:Hb; try (split; assumption);
      match goal with
      | |- sound (match branch_step s ?a with Some _ => _ | None => _ end) =>
          destruct (branch_step s a) as [s' |] eqn:Hstep;
          [ eapply sound_move; [split; eassumption | exact Hb | exact Hstep | intros e' Heq; discriminate]
          | split; assumption ]
      end.
  - (* Main_event *)
    destruct a; cbn [sys_step]; try (split; assumption); split; cbn [arb rows];
      first
        [ apply claims_compatible; exact Hc
        | intros b0 l0 c0 Hin;
          destruct (held_after _ _ _ _ Hin) as [Hold | [(l1 & t1 & Heq) | (b1 & l1 & Heq & _)]];
          [ exact (Ho b0 l0 c0 Hold) | discriminate | discriminate ]
        | intros b0 l0 s0 e1 Hs0 Hi;
          apply claims_kept; [exact (Hv b0 l0 s0 e1 Hs0 Hi) | cbn [ends]; first [congruence | tauto]] ].
  - (* Restart *)
    cbn [sys_step]. rewrite reset_clears. split; cbn.
    + intros h1 c1 h2 c2 [].
    + intros b0 l0 c [].
    + intros b0 l0 s0 e1 Hs0 Hi. destruct (rows sys b0) as [[l s] |]; [| discriminate].
      inversion Hs0; subst. pose proof (intends_live _ e1 Hi) as Hl.
      rewrite recover_not_live in Hl. discriminate.
Qed.

Lemma sound_run : forall evs sys, sound sys -> sound (run_with sys_step sys evs).
Proof.
  induction evs as [| ev rest IH]; intros sys H; [exact H |].
  cbn [run_with]. apply IH. apply sound_step. exact H.
Qed.

Lemma sound_reached : forall evs, sound (run_with sys_step init_system evs).
Proof. intro evs. apply sound_run. apply sound_init. Qed.

(** Every branch claim belongs to a live row of the same lifetime. So a
    row in [Awaiting_snapshot], [Waiting], [Ready] or [Joined] holds no
    claim, and no claim outlives its row or names a row that does not
    exist. *)
Theorem holds_only_while_live : forall evs b l c,
  In (Branch_holder b l, c) (held (arb (run_with sys_step init_system evs))) ->
  exists s, rows (run_with sys_step init_system evs) b = Some (l, s) /\ live s = true.
Proof. intros evs. exact (sound_owner _ (sound_reached evs)). Qed.

(** The effect in flight is under its claim, held by its own branch. *)
Theorem effect_under_claim : forall evs b l j e,
  rows (run_with sys_step init_system evs) b = Some (l, Acting j e) ->
  In (Branch_holder b l, claim_of e) (held (arb (run_with sys_step init_system evs))).
Proof.
  intros evs b l j e Hs. apply (sound_cover _ (sound_reached evs) b l (Acting j e) e Hs).
  left. reflexivity.
Qed.

(** From the grant of an effect's claim until its row stops being live,
    no other holder holds a claim that conflicts with it. For an
    [Ordered] effect this says nothing; a reply is safe only if [claim_of]
    gives it its conversation key as [Scoped], which L2 tests. *)
Theorem isolation_per_resource : forall evs b l s e h d,
  rows (run_with sys_step init_system evs) b = Some (l, s) -> intends s e ->
  In (h, d) (held (arb (run_with sys_step init_system evs))) -> h <> Branch_holder b l ->
  conflict (claim_of e) d = false.
Proof.
  intros evs b l s e h d Hs Hi Hin Hne.
  pose proof (sound_reached evs) as [Hc _ Hv].
  exact (Hc (Branch_holder b l) (claim_of e) h d (Hv b l s e Hs Hi) Hin (not_eq_sym Hne)).
Qed.

(** Run a concrete trace one event at a time. Each state is reduced and
    its name tests decided before the next event, so no undecided test is
    copied into later states. *)
Ltac claims_in H :=
  repeat match goal with
         | E : claim_of _ = _ |- _ => progress rewrite E in H
         | E : scope_conflicts _ _ = _ |- _ => progress rewrite E in H
         end.

Ltac trace_step st :=
  match goal with
  | |- context [st ?s ?ev] =>
      lazymatch s with context [st _ _] => fail | _ => idtac end;
      let r := fresh "s" in
      let Hr := fresh "Hs" in
      remember (st s ev) as r eqn:Hr;
      repeat (progress (cbn in Hr; try unfold set_row in Hr; claims_in Hr;
                        revert Hr; decide_names; intro Hr));
      subst r
  end.

(** Bug model: a settled effect releases its claim at once, as if each
    call took and released its own claim. *)
Definition per_call_step (sys : system) (ev : sys_event) : system :=
  match ev with
  | Row_event b (Settle r) =>
      match rows sys b with
      | Some (l, Acting j e) =>
          {| arb := fst (arbiter_step (arb sys) (Branch_done b l));
             rows := set_row b (Some (l, Running (j ++ [(e, r)]))) (rows sys) |}
      | Some (_, (Awaiting_snapshot | Waiting | Running _ | Draining _ _ | Stopping _
                 | Ready _ | Joined _)) | None => sys_step sys ev
      end
  | Row_event _ (Seal_accepted | Seal_refused _ | Start | Intend_granted _ | Intend_refused _
                | Return _ | Hand_back | Fail _ | Stop | Stopped | Recover _ | Join_accepted
                | Join_failed _)
  | Fork _ _ | Intend _ _ | Main_event _ | Restart _ => sys_step sys ev
  end.

(** Branch [b1] settles a step on a browser session and so releases the
    session. Branch [b2] then acts on the same session while [b1] is still
    live with that step in its journal, which [isolation_per_resource]
    forbids. *)
Theorem buggy_per_call_claims_interleave : forall b1 b2 l e1 e2,
  b1 <> b2 -> claim_of e1 <> Whole -> claim_of e2 <> Whole ->
  conflict (claim_of e1) (claim_of e2) = true ->
  let sys := run_with per_call_step init_system
    [Main_event (Lifetime_begins l); Fork b1 l; Row_event b1 Seal_accepted; Row_event b1 Start;
     Intend b1 e1; Row_event b1 (Settle Confirmed);
     Fork b2 l; Row_event b2 Seal_accepted; Row_event b2 Start; Intend b2 e2] in
  rows sys b1 = Some (l, Running [(e1, Confirmed)]) /\ intends (Running [(e1, Confirmed)]) e1 /\
  rows sys b2 = Some (l, Acting [] e2) /\
  In (Branch_holder b2 l, claim_of e2) (held (arb sys)).
Proof.
  intros b1 b2 l e1 e2 Hne H1 H2 Hc sys. subst sys.
  destruct (claim_of e1) as [| x xs |] eqn:E1;
    [contradiction | | destruct (claim_of e2); cbn in Hc; discriminate].
  destruct (claim_of e2) as [| y ys |] eqn:E2; [contradiction | | cbn in Hc; discriminate].
  cbn [run_with]. repeat trace_step per_call_step.
  cbn. decide_names. cbn.
  split; [reflexivity |]. split; [left; reflexivity |]. split; [reflexivity | left; reflexivity].
Qed.

(** A reply whose claim is [Ordered] does not name its conversation. The
    branch posts in thread [x] while the main turn holds [x], so both post
    into one thread at once. With the conversation key as the reply's
    claim, [isolation_per_resource] makes this state unreachable. The
    model does not know which thread an effect posts to: [e] stands for
    the reply in thread [x], and the trace works for any [Ordered] effect,
    because [Ordered] keeps nothing apart. *)
Theorem buggy_unclaimed_reply_interleaves : forall b l t e x,
  claim_of e = Ordered ->
  let sys := run_with sys_step init_system
    [Main_event (Lifetime_begins l); Main_event (Main_asks l t (Scoped x []));
     Fork b l; Row_event b Seal_accepted; Row_event b Start; Intend b e] in
  rows sys b = Some (l, Acting [] e) /\ In (Main_holder l t, Scoped x []) (held (arb sys)).
Proof.
  intros b l t e x He sys. subst sys.
  cbn [run_with]. repeat trace_step sys_step.
  cbn. decide_names. cbn.
  split; [reflexivity | right; left; reflexivity].
Qed.

(** Who waits for whom. A party is a branch row or a main turn. A row
    party drops the lifetime: fork row ids are not reused (RFC §4). *)
Inductive party := Row_party (b : B) | Turn_party (l : L) (t : T).

Definition party_of (h : holder) : party :=
  match h with
  | Branch_holder b _ => Row_party b
  | Main_holder l t => Turn_party l t
  end.

(** The waiting main turn waits for every other holder whose claim
    conflicts with the claim it waits for. *)
Inductive claim_waits (a : arbiter) : party -> party -> Prop :=
| Claim_wait : forall lw tw cw h c,
    main_slot a = Main_waiting lw tw cw -> In (h, c) (held a) -> h <> Main_holder lw tw ->
    conflict cw c = true -> claim_waits a (Turn_party lw tw) (party_of h).

Section Waits.
(** The room and the arrival order of each party's message. *)
Context {R : Type} (room_of : party -> option R) (arrival : party -> nat).

(** Room order holds a turn back only before it starts. A row has not
    started in [Awaiting_snapshot] or [Waiting]. A main turn that has not
    started holds no claim and does not wait for one; the edges below
    allow every such turn, which only adds edges. *)
Definition not_started (sys : system) (p : party) : Prop :=
  match p with
  | Row_party b => exists l, rows sys b = Some (l, Awaiting_snapshot) \/ rows sys b = Some (l, Waiting)
  | Turn_party l t => (forall c, ~ In (Main_holder l t, c) (held (arb sys))) /\
                      (forall cw, main_slot (arb sys) <> Main_waiting l t cw)
  end.

(** A party waits for an earlier message of its room, or the main turn
    waits for a claim. *)
Inductive waits (sys : system) : party -> party -> Prop :=
| Room_wait : forall p q r,
    not_started sys p -> room_of p = Some r -> room_of q = Some r -> arrival q < arrival p ->
    waits sys p q
| Claim_edge : forall p q, claim_waits (arb sys) p q -> waits sys p q.

(** A holder other than the waiting main turn has started and waits for
    nothing: a branch never waits for a claim, and only one main turn
    waits. *)
Lemma holder_waits_for_nothing : forall sys lw tw cw h c q,
  sound sys -> main_slot (arb sys) = Main_waiting lw tw cw ->
  In (h, c) (held (arb sys)) -> h <> Main_holder lw tw -> ~ waits sys (party_of h) q.
Proof.
  intros sys lw tw cw h c q Hs Hslot Hin Hne Hw. inversion Hw; subst.
  - match goal with Hx : not_started _ _ |- _ => rename Hx into Hns end.
    destruct h as [b l | l t]; cbn in Hns.
    + destruct Hns as (l' & [Hr | Hr]);
        destruct (sound_owner _ Hs b l c Hin) as (s & Hs' & Hl);
        rewrite Hr in Hs'; inversion Hs'; subst; discriminate.
    + exact (proj1 Hns c Hin).
  - match goal with Hc : claim_waits _ _ _ |- _ => inversion Hc; subst end.
    match goal with Hs' : main_slot (arb sys) = Main_waiting _ _ _ |- _ =>
      rewrite Hslot in Hs'; inversion Hs'; subst end.
    match goal with Hp : Turn_party _ _ = party_of h |- _ =>
      destruct h as [b l | l t]; cbn in Hp; [discriminate | inversion Hp; subst] end.
    contradiction.
Qed.

(** A party that a claim wait points at waits for nothing. *)
Lemma claim_target_waits_for_nothing : forall sys p q q',
  sound sys -> claim_waits (arb sys) p q -> ~ waits sys q q'.
Proof.
  intros sys p q q' Hs Hc. destruct Hc as [lw tw cw h c Hslot Hin Hne _].
  exact (holder_waits_for_nothing sys lw tw cw h c q' Hs Hslot Hin Hne).
Qed.

(** Room order and claims together never make a cycle: room waits point
    at earlier messages, and a claim wait points at a party that waits for
    nothing. Only these two kinds of wait are in [waits]; waiting for a
    tool receipt or for a delivery is not a wait for another party. That
    a started turn never waits in room order is the room scheduler's
    duty, written into [Room_wait]. *)
Theorem no_wait_cycle : forall evs k (path : nat -> party),
  (forall i, i <= k -> waits (run_with sys_step init_system evs) (path i) (path (Datatypes.S i))) ->
  path (Datatypes.S k) = path 0 -> False.
Proof.
  intros evs k path Hpath Hloop.
  pose proof (sound_reached evs) as Hs.
  assert (Hdown : forall i, i <= k -> arrival (path (Datatypes.S i)) < arrival (path i)).
  { intros i Hi. pose proof (Hpath i Hi) as Hw.
    remember (path i) as p eqn:Hp. remember (path (Datatypes.S i)) as q eqn:Hq.
    destruct Hw as [p0 q0 r _ _ _ Hlt | p0 q0 Hc]; [exact Hlt |].
    exfalso. assert (i = k \/ i < k) as [-> | Hik] by lia.
    - rewrite Hq, Hloop in Hc. exact (claim_target_waits_for_nothing _ _ _ _ Hs Hc (Hpath 0 ltac:(lia))).
    - rewrite Hq in Hc. exact (claim_target_waits_for_nothing _ _ _ _ Hs Hc (Hpath (Datatypes.S i) ltac:(lia))). }
  assert (Hchain : forall j, j <= Datatypes.S k -> arrival (path j) + j <= arrival (path 0)).
  { induction j as [| j IH]; intros Hj; [lia |].
    pose proof (Hdown j ltac:(lia)). pose proof (IH ltac:(lia)). lia. }
  pose proof (Hchain (Datatypes.S k) (le_n _)) as H. rewrite Hloop in H. lia.
Qed.

End Waits.

(** Bug model, on its own relation [queued_waits]: a branch whose claim
    conflicts with a held claim waits for
    it in a queue instead of being refused. *)
Record queued_arbiter := { base : arbiter; branch_queue : list (holder * claim) }.

Definition queued_step (s : queued_arbiter) (a : arbiter_event) : queued_arbiter :=
  match a with
  | Branch_asks b l c =>
      match arbiter_step (base s) a with
      | (_, Refused Held_elsewhere) =>
          {| base := base s; branch_queue := (Branch_holder b l, c) :: branch_queue s |}
      | (a', Refused (Unknown_scope | Not_authorized | Already_waiting))
      | (a', (Granted | Queued | Released | Main_granted | Wait_ended | Recorded)) =>
          {| base := a'; branch_queue := branch_queue s |}
      end
  | Main_asks _ _ _ | Branch_done _ _ | Main_done _ _ | Main_withdraws _ _
  | Lifetime_begins _ | Server_start =>
      {| base := fst (arbiter_step (base s) a); branch_queue := branch_queue s |}
  end.

Inductive queued_waits (s : queued_arbiter) : party -> party -> Prop :=
| Queued_main : forall p q, claim_waits (base s) p q -> queued_waits s p q
| Queued_branch : forall b l c h d,
    In (Branch_holder b l, c) (branch_queue s) -> In (h, d) (held (base s)) ->
    h <> Branch_holder b l -> conflict c d = true -> queued_waits s (Row_party b) (party_of h).

(** Branch [b] holds [x] and queues for [y]; the main turn holds [y] and
    waits for [x]. Each waits for the other, which [no_wait_cycle] rules
    out when branches are refused instead. *)
Theorem buggy_waiting_branch_deadlocks : forall b l t x y,
  scope_conflicts x x = true -> scope_conflicts y y = true -> scope_conflicts x y = false ->
  let s := fold_left queued_step
    [Lifetime_begins l; Branch_asks b l (Scoped x []); Main_asks l t (Scoped y []);
     Branch_asks b l (Scoped y []); Main_asks l t (Scoped x [])]
    {| base := empty_arbiter; branch_queue := [] |} in
  queued_waits s (Turn_party l t) (Row_party b) /\ queued_waits s (Row_party b) (Turn_party l t).
Proof.
  intros b l t x y Hxx Hyy Hxy s. subst s.
  assert (Hyx : scope_conflicts y x = false) by (rewrite scope_conflicts_sym; exact Hxy).
  cbn [fold_left]. repeat trace_step queued_step.
  cbn. decide_names. cbn. split.
  - apply Queued_main. change (Row_party b) with (party_of (Branch_holder b l)).
    eapply Claim_wait with (c := Scoped x []);
      [reflexivity | right; left; reflexivity | discriminate | cbn; rewrite Hxx; reflexivity].
  - change (Turn_party l t) with (party_of (Main_holder l t)).
    eapply Queued_branch with (c := Scoped y []) (d := Scoped y []);
      [left; reflexivity | left; reflexivity | discriminate | cbn; rewrite Hyy; reflexivity].
Qed.

End Compose.

End Arbiter.

(** * Where a settled branch's outcome goes

    The join writes a settled outcome to one place, once. A channel
    branch's place depends only on the receipts of its reply posts. The
    kind of outcome is a name, not evidence. *)
Section Join.
Context {D P E B : Type}.
Context (B_eq_dec : forall x y : B, {x = y} + {x <> y}).
(** Which effects post a reply in the branch's channel. *)
Context (is_reply : E -> bool).

Inductive origin := Channel | Not_channel.

(** [Answer_confirmed] and [Answer_unknown] append the user message and
    the result to the turn log; the second marks the reply unconfirmed.
    [Hand_to_turn] hands the original message back to its main turn.
    [Parent_queue] puts the result in the parent Keeper's queue. *)
Inductive target := Answer_confirmed | Answer_unknown | Hand_to_turn | Parent_queue.

Inductive reply_seen := Seen_none | Seen_unknown | Seen_confirmed.

Definition stronger (x y : reply_seen) : reply_seen :=
  match x, y with
  | Seen_confirmed, (Seen_none | Seen_unknown | Seen_confirmed)
  | (Seen_none | Seen_unknown), Seen_confirmed => Seen_confirmed
  | Seen_unknown, (Seen_none | Seen_unknown) | Seen_none, Seen_unknown => Seen_unknown
  | Seen_none, Seen_none => Seen_none
  end.

Definition receipt_seen (r : receipt) : reply_seen :=
  match r with
  | Confirmed => Seen_confirmed
  | Unknown_receipt => Seen_unknown
  | Not_applied => Seen_none
  end.

(** The strongest receipt among the reply posts. *)
Fixpoint replies_seen (j : list (E * receipt)) : reply_seen :=
  match j with
  | [] => Seen_none
  | (e, r) :: rest => if is_reply e then stronger (receipt_seen r) (replies_seen rest) else replies_seen rest
  end.

Definition after_join (g : origin) (o : @outcome D P E) : target :=
  match g with
  | Not_channel => Parent_queue
  | Channel =>
      match replies_seen (outcome_journal o) with
      | Seen_confirmed => Answer_confirmed
      | Seen_unknown => Answer_unknown
      | Seen_none => Hand_to_turn
      end
  end.

Definition has_reply (r : receipt) (j : list (E * receipt)) : Prop :=
  exists e, In (e, r) j /\ is_reply e = true.

Lemma has_reply_cons : forall r e r' j,
  has_reply r ((e, r') :: j) <-> (r' = r /\ is_reply e = true) \/ has_reply r j.
Proof.
  intros r e r' j. unfold has_reply. split.
  - intros (e0 & [Heq | Hin] & Hr); [inversion Heq; subst; left; auto | right; eauto].
  - intros [[-> Hr] | (e0 & Hin & Hr)]; [exists e; split; [left |]; auto | exists e0; split; [right |]; auto].
Qed.

Lemma replies_seen_cases : forall j,
  (replies_seen j = Seen_confirmed /\ has_reply Confirmed j) \/
  (replies_seen j = Seen_unknown /\ ~ has_reply Confirmed j /\ has_reply Unknown_receipt j) \/
  (replies_seen j = Seen_none /\ ~ has_reply Confirmed j /\ ~ has_reply Unknown_receipt j).
Proof.
  induction j as [| [e r] j IH].
  - right; right. cbn. split; [reflexivity |]. split; intros (e & [] & _).
  - cbn. rewrite !has_reply_cons.
    destruct (is_reply e) eqn:He; destruct r;
      destruct IH as [(-> & Hc) | [(-> & Hc & Hu) | (-> & Hc & Hu)]]; cbn;
      first [ left; split; [reflexivity | tauto]
            | right; left; split; [reflexivity |]; split; [intros [[? ?] | ?]; [discriminate | tauto] | tauto]
            | right; right; split; [reflexivity |]; split;
                intros [[? ?] | ?]; first [discriminate | congruence | tauto] ].
Qed.

(** The join reads only the reply receipts: confirmed if any reply was
    confirmed, unknown if none was confirmed and one is unknown, and the
    main turn's otherwise. *)
Lemma after_join_channel : forall o, let j := outcome_journal o in
  (after_join Channel o = Answer_confirmed <-> has_reply Confirmed j) /\
  (after_join Channel o = Answer_unknown <-> ~ has_reply Confirmed j /\ has_reply Unknown_receipt j) /\
  (after_join Channel o = Hand_to_turn <-> ~ has_reply Confirmed j /\ ~ has_reply Unknown_receipt j).
Proof.
  intros o j. unfold after_join. subst j.
  destruct (replies_seen_cases (outcome_journal o)) as [(-> & Hc) | [(-> & Hc & Hu) | (-> & Hc & Hu)]];
    repeat split; intros; try discriminate; try tauto; reflexivity.
Qed.

(** A row carries its origin. The destination is append-only; each
    destination drops a write whose row and target it already has. *)
(** The parent queue gets a branch's result exactly when the branch did
    not come from a channel message. A channel branch always ends in one
    of the three message answers. *)
Theorem parent_queue_only_off_channel : forall g o,
  after_join g o = Parent_queue <-> g = Not_channel.
Proof.
  intros [|] o; simpl.
  - split.
    + destruct (replies_seen (outcome_journal o)); intro H; discriminate H.
    + intro H; discriminate H.
  - split; intros _; reflexivity.
Qed.

Definition join_row : Type := (origin * @phase D P E)%type.
Record join_world := { jrows : B -> option join_row; dest : list (B * target) }.

Definition init_join : join_world := {| jrows := fun _ => None; dest := [] |}.

Definition set_jrow b r (rs : B -> option join_row) := fun b' => if B_eq_dec b b' then r else rs b'.

Definition target_eq_dec (t u : target) : {t = u} + {t <> u}.
Proof. decide equality. Defined.

Definition written (b : B) (t : target) (ds : list (B * target)) : bool :=
  existsb (fun x => if B_eq_dec b (fst x) then if target_eq_dec t (snd x) then true else false else false) ds.

Definition write_once (ds : list (B * target)) (b : B) (t : target) : list (B * target) :=
  if written b t ds then ds else ds ++ [(b, t)].

(** [J_write] is the outside write; it reads only a [Ready] row, as the
    runtime resends only those. [J_accept] is [Y -> J]; it needs the
    destination's acknowledgement. Row events carry no [Join_accepted]. *)
Inductive join_event :=
| J_fork (b : B) (g : origin)
| J_row (b : B) (a : @event D P E)
| J_write (b : B)
| J_accept (b : B).

Definition join_step (w : join_world) (ev : join_event) : join_world :=
  match ev with
  | J_fork b g =>
      match jrows w b with
      | None => {| jrows := set_jrow b (Some (g, Awaiting_snapshot)) (jrows w); dest := dest w |}
      | Some _ => w
      end
  | J_row b a =>
      match a with
      | Join_accepted => w
      | Seal_accepted | Seal_refused _ | Start | Intend_granted _ | Intend_refused _ | Settle _
      | Return _ | Hand_back | Fail _ | Stop | Stopped | Recover _ | Join_failed _ =>
          match jrows w b with
          | Some (g, s) => {| jrows := set_jrow b (Some (g, next s a)) (jrows w); dest := dest w |}
          | None => w
          end
      end
  | J_write b =>
      match jrows w b with
      | Some (g, Ready o) => {| jrows := jrows w; dest := write_once (dest w) b (after_join g o) |}
      | Some (_, (Awaiting_snapshot | Waiting | Running _ | Acting _ _ | Draining _ _ | Stopping _ | Joined _))
      | None => w
      end
  | J_accept b =>
      match jrows w b with
      | Some (g, Ready o) =>
          if written b (after_join g o) (dest w)
          then {| jrows := set_jrow b (Some (g, Joined o)) (jrows w); dest := dest w |}
          else w
      | Some (_, (Awaiting_snapshot | Waiting | Running _ | Acting _ _ | Draining _ _ | Stopping _ | Joined _))
      | None => w
      end
  end.

Definition run_join (step : join_world -> join_event -> join_world) (evs : list join_event) :=
  fold_left step evs init_join.

Lemma written_spec : forall b t ds, written b t ds = true <-> In (b, t) ds.
Proof.
  intros b t ds. unfold written. rewrite existsb_exists. split.
  - intros ([b' t'] & Hin & Hx). cbn in Hx.
    destruct (B_eq_dec b b'); [| discriminate]. destruct (target_eq_dec t t'); [| discriminate].
    subst. exact Hin.
  - intros Hin. exists (b, t). split; [exact Hin |]. cbn.
    destruct (B_eq_dec b b); [| congruence]. destruct (target_eq_dec t t); congruence.
Qed.

Lemma write_once_keeps : forall ds b t x, In x ds -> In x (write_once ds b t).
Proof. intros. unfold write_once. destruct (written _ _ _); [| apply in_or_app]; auto. Qed.

Lemma write_once_in : forall ds b t x, In x (write_once ds b t) -> In x ds \/ x = (b, t).
Proof.
  intros ds b t x. unfold write_once. destruct (written _ _ _); [auto |].
  intros Hin. apply in_app_or in Hin. destruct Hin as [| [<- | []]]; auto.
Qed.

Lemma write_once_nodup : forall ds b t, NoDup ds -> NoDup (write_once ds b t).
Proof.
  intros ds b t Hnd. unfold write_once. destruct (written b t ds) eqn:Hw; [exact Hnd |].
  apply NoDup_app; [exact Hnd | constructor; [intros [] | constructor] |].
  intros x Hx [<- | []]. apply (proj2 (written_spec b t ds)) in Hx. congruence.
Qed.

Lemma next_ready : forall (o : @outcome D P E) a,
  a <> Join_accepted -> next (Ready o) a = Ready o.
Proof. intros o a Ha. destruct a; cbn; congruence. Qed.

Lemma next_joined : forall (o : @outcome D P E) a, next (Joined o) a = Joined o.
Proof. intros o a. destruct a; reflexivity. Qed.

(** Only [Join_accepted] on [Ready] reaches [Joined]. *)
Lemma next_to_joined : forall (s : @phase D P E) a o,
  next s a = Joined o -> s = Joined o \/ (s = Ready o /\ a = Join_accepted).
Proof.
  intros s a o H. unfold next in H.
  destruct (branch_step s a) as [s' |] eqn:Hs; [| left; exact H]. subst s'.
  destruct s; destruct a; cbn in Hs;
    repeat match type of Hs with
           | context [match ?x with _ => _ end] => destruct x
           end;
    try discriminate; inversion Hs; subst; auto.
Qed.

Record join_sound (w : join_world) : Prop := {
  dest_from_settled : forall b t, In (b, t) (dest w) ->
    exists g o, (jrows w b = Some (g, Ready o) \/ jrows w b = Some (g, Joined o)) /\ t = after_join g o;
  joined_written : forall b g o, jrows w b = Some (g, Joined o) -> In (b, after_join g o) (dest w);
  dest_nodup : NoDup (dest w)
}.

Lemma set_jrow_same : forall b r rs, set_jrow b r rs b = r.
Proof. intros. unfold set_jrow. destruct (B_eq_dec b b); congruence. Qed.

Lemma set_jrow_other : forall b b' r rs, b <> b' -> set_jrow b r rs b' = rs b'.
Proof. intros. unfold set_jrow. destruct (B_eq_dec b b'); congruence. Qed.

Lemma join_sound_step : forall w ev, join_sound w -> join_sound (join_step w ev).
Proof.
  intros w ev [Hd Hj Hn]. destruct ev as [b g | b a | b | b]; cbn.
  - destruct (jrows w b) as [r |] eqn:Hb; [constructor; assumption |].
    constructor; cbn; [| | exact Hn].
    + intros b' t Hin. destruct (Hd b' t Hin) as (g' & o & Hr & Ht).
      destruct (B_eq_dec b b') as [<- | Hne]; [destruct Hr as [Hr | Hr]; congruence |].
      rewrite !set_jrow_other by exact Hne. eauto.
    + intros b' g' o Hr. destruct (B_eq_dec b b') as [<- | Hne].
      * rewrite set_jrow_same in Hr. discriminate.
      * rewrite set_jrow_other in Hr by exact Hne. eauto.
  - destruct a; try (constructor; assumption);
      (destruct (jrows w b) as [[g s] |] eqn:Hb; [| constructor; assumption]);
      (constructor; cbn;
      [ intros b' t Hin; destruct (Hd b' t Hin) as (g' & o & Hr & Ht);
        destruct (B_eq_dec b b') as [<- | Hne];
        [ rewrite set_jrow_same; rewrite Hb in Hr;
          destruct Hr as [Hr | Hr]; inversion Hr; subst; do 2 eexists; (split; [| reflexivity]);
          [left; f_equal; f_equal; apply next_ready; discriminate
          | right; f_equal; f_equal; apply next_joined]
        | rewrite !set_jrow_other by exact Hne; eauto ]
      | intros b' g' o Hr; destruct (B_eq_dec b b') as [<- | Hne];
        [ rewrite set_jrow_same in Hr; inversion Hr; subst;
          match goal with Hx : next _ _ = Joined _ |- _ =>
            destruct (next_to_joined _ _ _ Hx) as [-> | [_ Habs]]; [| discriminate] end;
          exact (Hj b g' o Hb)
        | rewrite set_jrow_other in Hr by exact Hne; eauto ]
      | exact Hn ]).
  - destruct (jrows w b) as [[g s] |] eqn:Hb; [| constructor; assumption].
    destruct s; try (constructor; assumption).
    constructor; cbn.
    + intros b' t Hin. apply write_once_in in Hin. destruct Hin as [Hin | Heq]; [eauto |].
      inversion Heq; subst. exists g, o. auto.
    + intros b' g' o' Hr. apply write_once_keeps. eauto.
    + apply write_once_nodup. exact Hn.
  - destruct (jrows w b) as [[g s] |] eqn:Hb; [| constructor; assumption].
    destruct s; try (constructor; assumption).
    destruct (written b (after_join g o) (dest w)) eqn:Hw; [| constructor; assumption].
    constructor; cbn; [| | exact Hn].
    + intros b' t Hin. destruct (Hd b' t Hin) as (g' & o' & Hr & Ht).
      destruct (B_eq_dec b b') as [<- | Hne].
      * rewrite set_jrow_same. rewrite Hb in Hr. destruct Hr as [Hr | Hr]; inversion Hr; subst; eauto.
      * rewrite !set_jrow_other by exact Hne. eauto.
    + intros b' g' o' Hr. destruct (B_eq_dec b b') as [<- | Hne].
      * rewrite set_jrow_same in Hr. inversion Hr; subst. apply written_spec. exact Hw.
      * rewrite set_jrow_other in Hr by exact Hne. eauto.
Qed.

Lemma join_sound_run : forall evs w, join_sound w -> join_sound (fold_left join_step evs w).
Proof. induction evs as [| ev evs IH]; intros w Hw; [exact Hw |]. apply IH, join_sound_step, Hw. Qed.

Lemma join_sound_reached : forall evs, join_sound (run_join join_step evs).
Proof.
  intros evs. apply join_sound_run. constructor; cbn; [intros ? ? [] | intros ? ? ? Hr; discriminate | constructor].
Qed.

Lemma only_one : forall (A : Type) (l : list A) x,
  NoDup l -> (forall y, In y l -> y = x) -> In x l -> l = [x].
Proof.
  intros A l x Hnd Hall Hin. destruct l as [| y [| z l]]; [destruct Hin | |].
  - rewrite (Hall y (or_introl eq_refl)). reflexivity.
  - exfalso. inversion Hnd; subst.
    rewrite (Hall y (or_introl eq_refl)), (Hall z (or_intror (or_introl eq_refl))) in *.
    match goal with Hx : ~ In _ _ |- _ => apply Hx; left; reflexivity end.
Qed.

Definition key_of (b : B) (x : B * target) : bool := if B_eq_dec b (fst x) then true else false.

(** Every channel row that reached [J] wrote exactly one entry: the
    confirmed answer, the unknown answer, or the hand-back, chosen by its
    reply receipts alone. [Y -> J] follows the outside write. *)
Theorem message_settled_once : forall evs b o,
  let w := run_join join_step evs in
  jrows w b = Some (Channel, Joined o) ->
  exists t, filter (key_of b) (dest w) = [(b, t)] /\ t = after_join Channel o /\
    let j := outcome_journal o in
    (t = Answer_confirmed <-> has_reply Confirmed j) /\
    (t = Answer_unknown <-> ~ has_reply Confirmed j /\ has_reply Unknown_receipt j) /\
    (t = Hand_to_turn <-> ~ has_reply Confirmed j /\ ~ has_reply Unknown_receipt j).
Proof.
  intros evs b o w Hr. destruct (join_sound_reached evs) as [Hd Hj Hn]. fold w in Hd, Hj, Hn.
  exists (after_join Channel o). split; [| split; [reflexivity | apply after_join_channel]].
  apply only_one.
  - apply NoDup_filter. exact Hn.
  - intros [b' t] Hin. apply filter_In in Hin. destruct Hin as [Hin Hk]. unfold key_of in Hk. cbn in Hk.
    destruct (B_eq_dec b b') as [<- | ]; [| discriminate].
    destruct (Hd b t Hin) as (g & o' & [Hr' | Hr'] & Ht); rewrite Hr in Hr'; inversion Hr'; subst; reflexivity.
  - apply filter_In. split; [exact (Hj b Channel o Hr) |]. unfold key_of. cbn.
    destruct (B_eq_dec b b); congruence.
Qed.

(** Bug model: [Y -> J] before the outside write. *)
Definition buggy_join_step (w : join_world) (ev : join_event) : join_world :=
  match ev with
  | J_accept b =>
      match jrows w b with
      | Some (g, Ready o) => {| jrows := set_jrow b (Some (g, Joined o)) (jrows w); dest := dest w |}
      | Some (_, (Awaiting_snapshot | Waiting | Running _ | Acting _ _ | Draining _ _ | Stopping _ | Joined _))
      | None => w
      end
  | J_fork _ _ | J_row _ _ | J_write _ => join_step w ev
  end.

Lemma buggy_lost_stays : forall evs w b o,
  jrows w b = Some (Channel, Joined o) -> (forall t, ~ In (b, t) (dest w)) ->
  let w' := fold_left buggy_join_step evs w in
  jrows w' b = Some (Channel, Joined o) /\ forall t, ~ In (b, t) (dest w').
Proof.
  induction evs as [| ev evs IH]; intros w b o Hr Hn; [split; assumption |].
  apply IH; clear IH.
  - destruct ev as [b' g | b' a | b' | b']; cbn;
      [ destruct (jrows w b') eqn:Hb'
      | destruct a; try exact Hr; destruct (jrows w b') as [[g s] |] eqn:Hb'
      | destruct (jrows w b') as [[g s] |] eqn:Hb'; [destruct s |]
      | destruct (jrows w b') as [[g s] |] eqn:Hb'; [destruct s |] ];
      try exact Hr; cbn;
      destruct (B_eq_dec b' b) as [<- | Hne];
      try (rewrite set_jrow_same; rewrite Hb' in Hr; inversion Hr; subst);
      try (rewrite set_jrow_other by exact Hne; exact Hr);
      try (rewrite next_joined; reflexivity);
      try (rewrite Hr in Hb'; discriminate);
      try exact Hr; try discriminate;
      destruct (written _ _ _); exact Hr.
  - intros t. destruct ev as [b' g | b' a | b' | b']; cbn;
      [ destruct (jrows w b')
      | destruct a; try exact (Hn t); destruct (jrows w b') as [[g s] |]
      | destruct (jrows w b') as [[g s] |] eqn:Hb'; [destruct s |]
      | destruct (jrows w b') as [[g s] |]; [destruct s |] ]; cbn; try exact (Hn t).
    intros Hin. apply write_once_in in Hin. destruct Hin as [Hin | Heq]; [exact (Hn t Hin) |].
    inversion Heq; subst. rewrite Hr in Hb'. discriminate.
Qed.

(** If [Y -> J] comes first and the outside write is lost, the message
    has neither an answer nor a hand-back, and no later event writes one:
    the runtime resends only [Ready] rows. *)
Theorem buggy_join_before_destination : forall b (p : P) evs,
  let w := run_join buggy_join_step ([J_fork b Channel; J_row b (Seal_refused p); J_accept b] ++ evs) in
  jrows w b = Some (Channel, Joined (Failed p [])) /\ forall t, ~ In (b, t) (dest w).
Proof.
  intros b p evs w. subst w. unfold run_join. rewrite fold_left_app.
  apply buggy_lost_stays.
  - repeat (progress (cbn; unfold set_jrow; try (destruct (B_eq_dec b b) as [_ | Hbb]; [| congruence]))).
    reflexivity.
  - intros t.
    repeat (progress (cbn; unfold set_jrow; try (destruct (B_eq_dec b b) as [_ | Hbb]; [| congruence]))).
    tauto.
Qed.

End Join.
