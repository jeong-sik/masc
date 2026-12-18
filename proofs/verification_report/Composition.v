(** Live source observation, server verification and client reply.
    A native notification is an instruction to invalidate a comparison.
    Coverage, a freshly delivered answer and a verified report are three
    separate facts. A pending request is keyed by workspace and generation. *)
From Stdlib Require Import Bool List.
From MascRuntimeConcurrency Require RuntimeConcurrencyLaws.
From MascVerificationReport Require VerificationReportLaws.
Import ListNotations.
Module R := RuntimeConcurrencyLaws.
Module V := VerificationReportLaws.
Module F := V.Refresh.
Module Q := V.Reply.

Module Observation.
Section Worker.
Context {G E : Type}.
Inductive health := Starting | Available | Unavailable (why : E) | Stopped.

Definition coverage (action : @F.action G E) :=
  match action with
  | F.Listen _ _ => Available
  | F.Rebind => Starting
  | F.Retry e => Unavailable e
  end.

(** A failed CAS means the slot no longer belongs to the retiring
    worker: only one fiber publishes for a worker. *)
Definition publish (current : bool) (next : health) :=
  R.settle_slot current (@R.Published health unit next).

Definition event current generation incoming :=
  publish current (coverage (F.decide generation incoming)).

Theorem superseded next :
  publish false next = R.Preserve.
Proof. reflexivity. Qed.

Theorem live_iff current generation incoming :
  event current generation incoming = R.Install Available <->
  current = true /\
  ((exists fresh, incoming = F.Armed fresh true) \/
   (exists live notice, generation = Some live /\ incoming = F.Batch notice false)).
Proof.
  split.
  - unfold event. destruct current; [|discriminate].
    destruct (F.decide generation incoming) as [g notice| |err] eqn:Plan; try discriminate.
    apply F.listen_iff in Plan. intros _. split; [reflexivity|].
    destruct Plan as [[Arm _]|Batch]; [left; exists g|right; exists g,notice]; auto.
  - intros [-> [[g ->]|[g [notice [-> ->]]]]]; reflexivity.
Qed.

(** This projection counts confirmed coverage notifications only. A
    change in operator health can additionally cause an invalidation. *)
Definition signals current generation incoming :=
  match event current generation incoming, F.decide generation incoming with
  | R.Install Available, F.Listen _ F.Invalidate => true
  | _, _ => false
  end.

Theorem signal_exact current generation incoming :
  signals current generation incoming = true <->
  current = true /\
  ((exists fresh, incoming = F.Armed fresh true) \/
   (exists live, generation = Some live /\ incoming = F.Batch F.Invalidate false)).
Proof.
  split.
  - unfold signals, event. destruct current; [|discriminate].
    destruct (F.decide generation incoming) as [g [|]| |err] eqn:Plan; try discriminate.
    apply F.listen_iff in Plan. intros _. split; [reflexivity|].
    destruct Plan as [[Arm _]|Batch]; [left|right]; exists g; auto.
  - intros [-> [[g ->]|[g [-> ->]]]]; reflexivity.
Qed.

Theorem late_exit_control :
  publish true Stopped = R.Install Stopped /\
  publish false Stopped = R.Preserve /\
  forall (fresh : G), event true None (F.Armed fresh true) = R.Install Available.
Proof. repeat split; reflexivity. Qed.
End Worker.

Section Read.
Context {Ticket Text Suite : Type}.
Variable ticket_eq : Ticket -> Ticket -> bool.
Variable exact_ticket : forall a b, ticket_eq a b = true <-> a = b.
Variable same : Text -> Text -> bool.
Variable describe : Suite -> V.descriptor Text.
Variable limit : nat.
Variable equality : forall a b, same a b = true <-> a = b.

(** Project a newly received Verified value only if its read is still
    current. A stale value can remain visible as history. A successfully
    delivered NOT_RUN or STALE also updates the store, without a verdict. *)
Definition receive (slot : @Q.slot Ticket) incoming (result : V.verdict Suite) :=
  if Q.accepts ticket_eq (Q.outstanding slot) incoming then
    match Q.step ticket_eq slot (Q.Answer incoming true), result with
    | Q.Fresh _, V.Accept counts => Some counts
    | _, _ => None
    end
  else None.

Theorem receive_iff slot incoming result counts :
  receive slot incoming result = Some counts <->
  slot = Q.Reading incoming false /\ result = V.Accept counts.
Proof.
  split.
  - unfold receive. destruct (Q.accepts ticket_eq (Q.outstanding slot) incoming) eqn:Read;
      [|discriminate].
    unfold Q.step. rewrite Read. apply Q.accepts_iff in Read; [|assumption].
    destruct slot as [|t changed|]; try discriminate.
    simpl in Read. inversion Read; subst.
    destruct changed, result; simpl; try discriminate. intro Eq. inversion Eq. auto.
  - intros [-> ->]. unfold receive. simpl.
    rewrite (proj2 (exact_ticket incoming incoming) eq_refl). reflexivity.
Qed.

Theorem verified_iff slot incoming suites rows original published confirm counts :
  receive slot incoming (V.Publication.complete same describe limit suites rows
      original published confirm) = Some counts <->
  slot = Q.Reading incoming false /\
  published = Some original /\ suites <> [] /\
  Forall2 (V.matches describe limit) suites rows /\
  counts = combine suites (map snd rows) /\ confirm tt = V.Compared (Some original).
Proof. rewrite receive_iff, V.Publication.complete_iff by assumption. tauto. Qed.

Theorem delivered_invalidation {G E : Type} current (generation : option G)
    (incoming : @F.event G E) slot ticket result :
  signals current generation incoming = true ->
  let after_notice :=
    if signals current generation incoming then Q.step ticket_eq slot Q.Invalidated else slot in
  receive after_notice ticket result = None.
Proof.
  intro Signal. rewrite Signal. cbn zeta.
  destruct (receive _ _ _) as [counts|] eqn:Rx; [|reflexivity].
  apply receive_iff in Rx. destruct slot; simpl in Rx; intuition discriminate.
Qed.

Theorem rebound_rejects_old_answer {G E : Type} (fresh : G) slot ticket result :
  let next :=
    if @signals G E true None (F.Armed fresh true)
    then Q.step ticket_eq slot Q.Invalidated else slot in
  receive next ticket result = None.
Proof.
  apply (@delivered_invalidation G E true None (F.Armed fresh true) slot ticket result).
  reflexivity.
Qed.
End Read.
End Observation.
