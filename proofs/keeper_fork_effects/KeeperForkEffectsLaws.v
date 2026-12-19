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

(** Bug model: recovery reruns the model even after an effect. *)
Inductive rerun_buggy_step : phase -> event -> phase -> Prop :=
| Rerun_clean : forall s a s', branch_step s a = Some s' -> rerun_buggy_step s a s'
| Rerun_bug : forall j p, rerun_buggy_step (Running j) (Recover p) Waiting.

(** The same first effect enters [Acting] twice, after its receipt. *)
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
