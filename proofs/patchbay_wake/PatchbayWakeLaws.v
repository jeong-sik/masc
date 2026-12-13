(** Formally verified wake decision for one patch cable's Sample & Hold check
    ([docs/rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md] §6.2,
    [docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.14).

    Scope of extracted OCaml code ([lib/patchbay_stage/patchbay_wake_laws.{ml,mli}]):
    - [wake_mode] (4), [target_kind] (2), [hold] (4 values), [decision] (4),
      [hold_update] (3), [content_seen] (3), [progress_step] (2), and their
      canonical finite enumerations.
    - [decide]: the total 4 x 2 x 2 x 4 = 64-cell decision table, with no
      catch-all over a constructor.
    - [Selection.order] and [Selection.combine]: pick the first strongest
      wake and retain secondary contributors including passive carries.
    - [Delivery.plan], [Delivery.bound], [Delivery.cue] and [Delivery.replay]:
      plan the deadline and recover each Keeper offer from the frozen row.
    - [Occurrence.accepts] checks the scheduled window. [Issuance.original]
      and [Cue.intake] check receipt attachment. [Cue.current], [Cue.marked],
      [Cue.notice] and [Cue.arrival] govern the active-turn preview.
    - [History.original] and [History.queued] distinguish legacy system
      requests, edited definitions and exact issued queue rows.
    - [hold_update_of], [pending_after], and [progress_of]: transition and
      content-comparison functions for the abstract model below. Extraction
      does not establish that the engine uses these helpers to update its
      state or register committed work.

    Proof-only mechanization (not extracted):
    - One cable's Sample & Hold slot ([cable_state]) driven by an arbitrary
      trace of arrivals and turn starts ([event], [step], [run_decisions],
      [final_state]).
    - The empty-loop brake, one stall announcement per stored value, no missed
      announcement, progress reopening the cable, unbounded rounds while there
      is progress, and coalesced arrivals waiting on a delivered wake whose
      turn has not started.
    - Decisions are unchanged by any injective renaming of comparison values,
      so the numbering chosen for the digests of a trace does not matter.
    - Refutation of the rule the engine used before state v3: comparing a
      ref-less envelope by its fresh event id, with no pending wake and a stall
      announcement on every block.

    Outside the proof boundary (the engine's correspondence duties):
    - Building [hold] from actual inputs: subject revisions, retained state,
      or causal roots and the cable/recipient visits carried by a receipt.
      The engine calls [decide] with [pending=false]; this does not establish
      a correspondence between its queues and the model's pending flag.
    - Selecting a recipient and the input actually read by its turn; keeping
      independent occurrences, joining causes, acknowledging delivery, and
      consuming or retaining that input after the turn's outcome.
    - Computing digests, sha256 collisions, the Goal ledger, state-file I/O,
      locking, restart recovery, and routing a stall announcement.

    The single-slot trace uses equality with its last stored natural number.
    Its theorems do not prove an engine with causal visit history refines that
    trace: an old root may return after another input and still be held at a
    recipient which already read it. Injective renaming preserves the abstract
    equality decisions, not arbitrary receipt or consumption transitions.
    Concrete engine, queue, and scheduler tests must establish those separate
    correspondences. These proofs also make no liveness claim that a retained
    input will eventually run. *)

From Coq Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Decision domain *)

(** The cable's [wake] attribute. Only turn-bearing targets read it. *)
Inductive wake_mode : Set :=
| Wake_steer
| Wake_now
| Wake_at_tick
| Wake_carry.

Definition all_wake_modes : list wake_mode :=
  [ Wake_steer; Wake_now; Wake_at_tick; Wake_carry ].

(** [Turn_bearing]: [Mod_keeper] and [Mod_group]. [Turnless]: [Mod_addon] and
    [Mod_fusion]. *)
Inductive target_kind : Set :=
| Turn_bearing
| Turnless.

Definition all_target_kinds : list target_kind :=
  [ Turn_bearing; Turnless ].

(** The value stored for [(patch_id, cable_id, subject_key)] compared with this
    envelope's comparison value. The caller compares the two values; the
    decision only sees the result. [announced] says whether a stall was
    already announced for the stored value. *)
Inductive hold : Set :=
| No_hold
| Held_same (announced : bool)
| Held_other.

Definition all_holds : list hold :=
  [ No_hold; Held_same false; Held_same true; Held_other ].

(** [Deliver]: send the envelope and store its comparison value.
    [Coalesce]: a wake was delivered from this slot and no turn of a woken
    Keeper has started since; send no new wake, announce nothing, keep the
    stored value.
    [Block_announce]: blocked; emit [Patch_stalled] once for this stored value.
    [Block_quiet]: blocked; emit nothing. *)
Inductive decision : Set :=
| Deliver
| Coalesce
| Block_announce
| Block_quiet.

Definition all_decisions : list decision :=
  [ Deliver; Coalesce; Block_announce; Block_quiet ].

(** [Store_new_value]: stored value := this comparison value, announced := false.
    [Keep_hold]: leave the stored value and its mark alone.
    [Mark_announced]: keep the stored value and set announced := true. *)
Inductive hold_update : Set :=
| Store_new_value
| Keep_hold
| Mark_announced.

Definition all_hold_updates : list hold_update :=
  [ Store_new_value; Keep_hold; Mark_announced ].

(** Newly committed content compared with the last content digest kept for
    [(Keeper, kind, ref id)] (stages RFC §7.5). *)
Inductive content_seen : Set :=
| Content_unseen
| Content_same
| Content_changed.

Definition all_content_seen : list content_seen :=
  [ Content_unseen; Content_same; Content_changed ].

Inductive progress_step : Set :=
| Count_progress
| Skip_progress.

Definition all_progress_steps : list progress_step :=
  [ Count_progress; Skip_progress ].

(** * 2. Decision table *)

(** Every constructor is listed explicitly (the only wildcard is the [bool]
    under [Held_same] in the carry row, where both values give [Block_quiet])
    so the extracted OCaml compiles cleanly under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy, and a new constructor makes
    the table incomplete instead of silently joining an existing row.

    - Turn-bearing target, [Wake_steer], [Wake_now] or [Wake_at_tick]: [pending] is read
      first. A wake that has not started its turn will read the current state
      when it runs, so another arrival is not a stall.
    - Turn-bearing target, [Wake_carry]: carry does not wake, so it never
      coalesces and never announces a stall.
    - Turnless target: [wake] and [pending] are not read. *)
Definition decide (w : wake_mode) (t : target_kind) (pending : bool) (h : hold)
    : decision :=
  match t with
  | Turn_bearing =>
    match w with
    | Wake_steer | Wake_now =>
      if pending then Coalesce
      else
        match h with
        | No_hold => Deliver
        | Held_same announced => if announced then Block_quiet else Block_announce
        | Held_other => Deliver
        end
    | Wake_at_tick =>
      if pending then Coalesce
      else
        match h with
        | No_hold => Deliver
        | Held_same announced => if announced then Block_quiet else Block_announce
        | Held_other => Deliver
        end
    | Wake_carry =>
      match h with
      | No_hold => Deliver
      | Held_same _ => Block_quiet
      | Held_other => Deliver
      end
    end
  | Turnless =>
    match h with
    | No_hold => Deliver
    | Held_same announced => if announced then Block_quiet else Block_announce
    | Held_other => Deliver
    end
  end.

Definition hold_update_of (d : decision) : hold_update :=
  match d with
  | Deliver => Store_new_value
  | Coalesce => Keep_hold
  | Block_announce => Mark_announced
  | Block_quiet => Keep_hold
  end.

(** [pending] after the decision. Only a delivered wake of a turn-bearing
    target with [Wake_steer], [Wake_now] or [Wake_at_tick] sets it. Nothing here clears it:
    the caller clears it when that wake starts a turn. *)
Definition pending_after (w : wake_mode) (t : target_kind) (d : decision)
    (pending : bool) : bool :=
  match d with
  | Deliver =>
    match t with
    | Turn_bearing =>
      match w with
      | Wake_steer | Wake_now => true
      | Wake_at_tick => true
      | Wake_carry => pending
      end
    | Turnless => pending
    end
  | Coalesce => pending
  | Block_announce => pending
  | Block_quiet => pending
  end.

(** The same content is not counted twice (stages RFC §7.5). *)
Definition progress_of (c : content_seen) : progress_step :=
  match c with
  | Content_unseen => Count_progress
  | Content_same => Skip_progress
  | Content_changed => Count_progress
  end.

(** * 3. Decision table theorems *)

Ltac prove_nodup :=
  repeat (constructor; [ simpl; intuition discriminate | ]); constructor.

Theorem all_enumerations_complete_and_nodup :
  (forall w, In w all_wake_modes) /\ NoDup all_wake_modes /\
  (forall t, In t all_target_kinds) /\ NoDup all_target_kinds /\
  (forall h, In h all_holds) /\ NoDup all_holds /\
  (forall d, In d all_decisions) /\ NoDup all_decisions /\
  (forall u, In u all_hold_updates) /\ NoDup all_hold_updates /\
  (forall c, In c all_content_seen) /\ NoDup all_content_seen /\
  (forall p, In p all_progress_steps) /\ NoDup all_progress_steps.
Proof.
  repeat split.
  - intro w; destruct w; simpl; auto 10.
  - prove_nodup.
  - intro t; destruct t; simpl; auto 10.
  - prove_nodup.
  - intro h; destruct h as [ | [ | ] | ]; simpl; auto 10.
  - prove_nodup.
  - intro d; destruct d; simpl; auto 10.
  - prove_nodup.
  - intro u; destruct u; simpl; auto 10.
  - prove_nodup.
  - intro c; destruct c; simpl; auto 10.
  - prove_nodup.
  - intro p; destruct p; simpl; auto 10.
  - prove_nodup.
Qed.

(** Each of the four decisions, as an exact condition on the inputs. *)

Theorem decide_deliver_iff :
  forall w t p h,
    decide w t p h = Deliver <->
    (h = No_hold \/ h = Held_other) /\
    (t = Turnless \/ w = Wake_carry \/ p = false).
Proof.
  intros w t p h.
  destruct w, t, p, h as [ | [ | ] | ]; simpl; intuition congruence.
Qed.

Theorem decide_coalesce_iff :
  forall w t p h,
    decide w t p h = Coalesce <->
    t = Turn_bearing /\ (w = Wake_steer \/ w = Wake_now \/ w = Wake_at_tick) /\ p = true.
Proof.
  intros w t p h.
  destruct w, t, p, h as [ | [ | ] | ]; simpl; intuition congruence.
Qed.

Theorem decide_block_announce_iff :
  forall w t p h,
    decide w t p h = Block_announce <->
    h = Held_same false /\
    (t = Turnless \/ ((w = Wake_steer \/ w = Wake_now \/ w = Wake_at_tick) /\ p = false)).
Proof.
  intros w t p h.
  destruct w, t, p, h as [ | [ | ] | ]; simpl; intuition congruence.
Qed.

Theorem decide_block_quiet_iff :
  forall w t p h,
    decide w t p h = Block_quiet <->
    (h = Held_same true /\ (t = Turnless \/ w = Wake_carry \/ p = false)) \/
    (h = Held_same false /\ t = Turn_bearing /\ w = Wake_carry).
Proof.
  intros w t p h.
  destruct w, t, p, h as [ | [ | ] | ]; simpl; intuition congruence.
Qed.

(** Carry does not wake a turn-bearing target, so it never coalesces, never
    announces a stall, and does not read [pending]. *)
Theorem turn_bearing_carry_never_coalesces_or_announces :
  forall p h,
    decide Wake_carry Turn_bearing p h <> Coalesce /\
    decide Wake_carry Turn_bearing p h <> Block_announce /\
    (forall p', decide Wake_carry Turn_bearing p' h = decide Wake_carry Turn_bearing p h).
Proof.
  intros p h.
  destruct p, h as [ | [ | ] | ]; simpl; repeat split; try discriminate;
    intro p'; destruct p'; reflexivity.
Qed.

(** A turnless target never coalesces, and neither the wake mode nor
    [pending] changes its decision. *)
Theorem turnless_never_coalesces_and_reads_only_the_hold :
  forall w p h,
    decide w Turnless p h <> Coalesce /\
    (forall w' p', decide w' Turnless p' h = decide w Turnless p h).
Proof.
  intros w p h.
  destruct w, p, h as [ | [ | ] | ]; simpl; split; try discriminate;
    intros w' p'; destruct w', p'; reflexivity.
Qed.

Theorem hold_update_of_laws :
  forall d,
    (hold_update_of d = Store_new_value <-> d = Deliver) /\
    (hold_update_of d = Mark_announced <-> d = Block_announce) /\
    (hold_update_of d = Keep_hold <-> d = Coalesce \/ d = Block_quiet).
Proof.
  intro d; destruct d; simpl; intuition congruence.
Qed.

(** [pending] is set only by a delivered wake of a turn-bearing target with
    [Wake_steer], [Wake_now] or [Wake_at_tick], and [pending_after] never clears it. *)
Theorem pending_after_laws :
  forall w t d p,
    pending_after w t d p = true <->
    (d = Deliver /\ t = Turn_bearing /\ (w = Wake_steer \/ w = Wake_now \/ w = Wake_at_tick)) \/
    p = true.
Proof.
  intros w t d p.
  destruct w, t, d, p; simpl; intuition congruence.
Qed.

Theorem progress_of_skips_only_same_content :
  forall c, progress_of c = Skip_progress <-> c = Content_same.
Proof.
  intro c; destruct c; simpl; intuition congruence.
Qed.

(** * 4. Proof-only trace model of one cable's Sample & Hold slot *)

(** The slot kept for one [(patch_id, cable_id, subject_key)]. The engine keys
    [pending] the same way, so all three fields share one key.

    Comparison values are [nat]. The decision reads a comparison value only
    through [hold_of], that is, only through equality with the stored value,
    and [decisions_depend_only_on_value_equality] shows that an injective
    renaming of the values changes no decision. Replaying a trace of sha256
    digests here therefore needs only that the engine builds [hold] by
    equality alone, which is a correspondence duty. Hash collisions are
    outside the model. *)
Record cable_state : Set := mk_cable_state {
  stored : option nat;
  announced : bool;
  pending : bool
}.

(** [Arrive v]: an envelope whose comparison value is [v] reaches this slot.
    [Turn_started]: a turn of a woken Keeper started, whatever started it; the
    wake could not be created or was dropped; or the server booted. Each
    clears [pending]. It may appear anywhere in a trace, including when no
    wake is pending. *)
Inductive event : Set :=
| Arrive (v : nat)
| Turn_started.

(** The caller's comparison, as the engine must build it. *)
Definition hold_of (s : cable_state) (v : nat) : hold :=
  match stored s with
  | None => No_hold
  | Some u => if Nat.eqb u v then Held_same (announced s) else Held_other
  end.

Definition apply_hold_update (u : hold_update) (v : nat) (s : cable_state)
    : cable_state :=
  match u with
  | Store_new_value => mk_cable_state (Some v) false (pending s)
  | Keep_hold => s
  | Mark_announced => mk_cable_state (stored s) true (pending s)
  end.

Definition arrive_decision (w : wake_mode) (t : target_kind) (s : cable_state)
    (v : nat) : decision :=
  decide w t (pending s) (hold_of s v).

(** The stored value, its mark, and [pending] change in one step, as one
    engine state write. *)
Definition arrive_state (w : wake_mode) (t : target_kind) (s : cable_state)
    (v : nat) : cable_state :=
  let d := arrive_decision w t s v in
  let s1 := apply_hold_update (hold_update_of d) v s in
  mk_cable_state (stored s1) (announced s1) (pending_after w t d (pending s)).

Definition turn_started_state (s : cable_state) : cable_state :=
  mk_cable_state (stored s) (announced s) false.

Definition step (w : wake_mode) (t : target_kind) (s : cable_state) (e : event)
    : cable_state * option decision :=
  match e with
  | Arrive v => (arrive_state w t s v, Some (arrive_decision w t s v))
  | Turn_started => (turn_started_state s, None)
  end.

Fixpoint final_state (w : wake_mode) (t : target_kind) (s : cable_state)
    (es : list event) : cable_state :=
  match es with
  | [] => s
  | e :: es' => final_state w t (fst (step w t s e)) es'
  end.

(** The decisions taken along a trace, one per arrival. *)
Fixpoint run_decisions (w : wake_mode) (t : target_kind) (s : cable_state)
    (es : list event) : list decision :=
  match es with
  | [] => []
  | Arrive v :: es' =>
    arrive_decision w t s v :: run_decisions w t (arrive_state w t s v) es'
  | Turn_started :: es' => run_decisions w t (turn_started_state s) es'
  end.

Definition decision_eqb (a b : decision) : bool :=
  match a, b with
  | Deliver, Deliver => true
  | Coalesce, Coalesce => true
  | Block_announce, Block_announce => true
  | Block_quiet, Block_quiet => true
  | _, _ => false
  end.

Fixpoint count_decision (d : decision) (ds : list decision) : nat :=
  match ds with
  | [] => 0
  | d' :: ds' => (if decision_eqb d d' then 1 else 0) + count_decision d ds'
  end.

(** An empty loop as the cable sees it: every arrival carries the same
    comparison value, because neither side left progress. *)
Definition arrivals_all (v : nat) (es : list event) : Prop :=
  forall u, In (Arrive u) es -> u = v.

(** The first decision that is not [Coalesce]. *)
Fixpoint first_not_coalesced (ds : list decision) : option decision :=
  match ds with
  | [] => None
  | Coalesce :: ds' => first_not_coalesced ds'
  | d :: _ => Some d
  end.

(** One round per value of [vs]: the value arrives, then a turn starts. *)
Definition rounds (vs : list nat) : list event :=
  flat_map (fun v => [Arrive v; Turn_started]) vs.

(** Every round brings a comparison value different from the previous one. *)
Fixpoint changes_every_round (prev : option nat) (vs : list nat) : Prop :=
  match vs with
  | [] => True
  | v :: vs' => prev <> Some v /\ changes_every_round (Some v) vs'
  end.

(** ** Step lemmas *)

Lemma arrivals_all_cons :
  forall v e es, arrivals_all v (e :: es) -> arrivals_all v es.
Proof.
  intros v e es H u Hin; apply H; right; exact Hin.
Qed.

Lemma arrivals_all_head :
  forall v u es, arrivals_all v (Arrive u :: es) -> u = v.
Proof.
  intros v u es H; apply H; left; reflexivity.
Qed.

Lemma hold_of_stored_same :
  forall s v, stored s = Some v -> hold_of s v = Held_same (announced s).
Proof.
  intros s v Hs; unfold hold_of; rewrite Hs, Nat.eqb_refl; reflexivity.
Qed.

Lemma hold_of_not_stored :
  forall s v,
    stored s <> Some v -> hold_of s v = No_hold \/ hold_of s v = Held_other.
Proof.
  intros s v Hs; unfold hold_of.
  destruct (stored s) as [u | ]; [ | left; reflexivity ].
  destruct (Nat.eqb u v) eqn:E; [ | right; reflexivity ].
  apply Nat.eqb_eq in E; subst u; contradiction.
Qed.

Lemma arrive_stored_when_held :
  forall w t s v,
    stored s = Some v ->
    arrive_decision w t s v <> Deliver /\
    stored (arrive_state w t s v) = Some v.
Proof.
  intros w t [st an pe] v Hs; simpl in Hs; subst st.
  unfold arrive_state, arrive_decision, hold_of; simpl; rewrite Nat.eqb_refl.
  destruct w, t, pe, an; simpl; split; solve [ discriminate | reflexivity ].
Qed.

Lemma arrive_stored_and_announced_kept :
  forall w t s v,
    stored s = Some v -> announced s = true ->
    arrive_decision w t s v <> Deliver /\
    arrive_decision w t s v <> Block_announce /\
    stored (arrive_state w t s v) = Some v /\
    announced (arrive_state w t s v) = true.
Proof.
  intros w t [st an pe] v Hs Ha; simpl in Hs, Ha; subst st an.
  unfold arrive_state, arrive_decision, hold_of; simpl; rewrite Nat.eqb_refl.
  destruct w, t, pe; simpl; repeat split; solve [ discriminate | reflexivity ].
Qed.

Lemma pending_after_true :
  forall w t d, pending_after w t d true = true.
Proof.
  intros w t d; destruct w, t, d; reflexivity.
Qed.

Lemma final_state_app :
  forall w t s l1 l2,
    final_state w t s (l1 ++ l2) = final_state w t (final_state w t s l1) l2.
Proof.
  intros w t s l1; revert s.
  induction l1 as [ | e l1 IH ]; intros s l2; simpl; [ reflexivity | apply IH ].
Qed.

Lemma final_state_snoc :
  forall w t s l e,
    final_state w t s (l ++ [e]) = fst (step w t (final_state w t s l) e).
Proof.
  intros w t s l e; rewrite final_state_app; reflexivity.
Qed.

Lemma decision_eqb_refl : forall d, decision_eqb d d = true.
Proof. intro d; destruct d; reflexivity. Qed.

Lemma decision_eqb_neq :
  forall a b, a <> b -> decision_eqb a b = false.
Proof.
  intros a b H; destruct a, b; try reflexivity; contradiction H; reflexivity.
Qed.

Lemma decision_eqb_eq : forall a b, decision_eqb a b = true <-> a = b.
Proof.
  intros a b; destruct a, b; simpl; split; intro H;
    solve [ reflexivity | discriminate ].
Qed.

Lemma count_repeat_same : forall d n, count_decision d (repeat d n) = n.
Proof.
  intros d n; induction n as [ | n IH ]; simpl; [ reflexivity | ].
  rewrite decision_eqb_refl, IH; reflexivity.
Qed.

Lemma pending_arrive_state :
  forall w t s v,
    pending (arrive_state w t s v) =
    pending_after w t (arrive_decision w t s v) (pending s).
Proof. reflexivity. Qed.

Lemma arrive_deliver_stores :
  forall w t s v,
    arrive_decision w t s v = Deliver ->
    stored (arrive_state w t s v) = Some v /\
    announced (arrive_state w t s v) = false.
Proof.
  intros w t s v Hd; unfold arrive_state; rewrite Hd; split; reflexivity.
Qed.

Lemma arrive_block_announce_marks :
  forall w t s v,
    arrive_decision w t s v = Block_announce ->
    stored (arrive_state w t s v) = stored s /\
    announced (arrive_state w t s v) = true.
Proof.
  intros w t s v Hd; unfold arrive_state; rewrite Hd; split; reflexivity.
Qed.

Lemma arrive_coalesce_keeps :
  forall w t s v,
    arrive_decision w t s v = Coalesce ->
    stored (arrive_state w t s v) = stored s /\
    announced (arrive_state w t s v) = announced s /\
    pending (arrive_state w t s v) = pending s.
Proof.
  intros w t s v Hd; unfold arrive_state; rewrite Hd; repeat split.
Qed.

Lemma arrive_not_held :
  forall w t s v,
    stored s <> Some v ->
    arrive_decision w t s v = Deliver \/ arrive_decision w t s v = Coalesce.
Proof.
  intros w t s v Hs; unfold arrive_decision.
  destruct (hold_of_not_stored s v Hs) as [Hh | Hh]; rewrite Hh;
    destruct w, t, (pending s); simpl; auto.
Qed.

Lemma arrive_fresh_mark :
  forall w t s v,
    (t = Turnless \/ w <> Wake_carry) ->
    stored s = Some v -> announced s = false ->
    arrive_decision w t s v = Block_announce \/
    arrive_decision w t s v = Coalesce.
Proof.
  intros w t s v Hwt Hs Ha; unfold arrive_decision.
  rewrite (hold_of_stored_same s v Hs), Ha.
  destruct w, t, (pending s); simpl; auto;
    destruct Hwt as [Ht | Hw]; solve [ discriminate | contradiction Hw; reflexivity ].
Qed.

Lemma pending_kept_without_turn_start :
  forall w t es s,
    pending s = true -> ~ In Turn_started es ->
    pending (final_state w t s es) = true.
Proof.
  intros w t es; induction es as [ | e es IH ]; intros s Hp Hnin;
    cbn [final_state].
  - exact Hp.
  - destruct e as [ u | ].
    + apply IH.
      * cbn [fst step]; rewrite pending_arrive_state, Hp.
        apply pending_after_true.
      * intro H; apply Hnin; right; exact H.
    + exfalso; apply Hnin; left; reflexivity.
Qed.

Lemma arrive_in_rounds :
  forall u vs, In (Arrive u) (rounds vs) -> In u vs.
Proof.
  intros u vs H; unfold rounds in H; apply in_flat_map in H.
  destruct H as [x [Hx Hin]]; simpl in Hin.
  destruct Hin as [H | [H | []]]; [ injection H as Hxu; subst x; exact Hx | discriminate ].
Qed.

(** ** What one step writes back *)

(** Delivery stores the value and clears the mark; only [Block_announce] sets
    the mark and only [Deliver] clears it; only a delivered wake of a
    turn-bearing [steer]/[now]/[at_tick] cable sets [pending], an arrival never clears
    it, and a turn start clears only [pending]. *)
Theorem step_state_laws :
  forall w t s v,
    (arrive_decision w t s v = Deliver ->
       stored (arrive_state w t s v) = Some v /\
       announced (arrive_state w t s v) = false) /\
    (arrive_decision w t s v <> Deliver ->
       stored (arrive_state w t s v) = stored s) /\
    (announced s = false -> announced (arrive_state w t s v) = true ->
       arrive_decision w t s v = Block_announce) /\
    (announced s = true -> announced (arrive_state w t s v) = false ->
       arrive_decision w t s v = Deliver) /\
    (pending (arrive_state w t s v) = true ->
       pending s = true \/
       (arrive_decision w t s v = Deliver /\ t = Turn_bearing /\
        (w = Wake_steer \/ w = Wake_now \/ w = Wake_at_tick))) /\
    (pending s = true -> pending (arrive_state w t s v) = true) /\
    stored (turn_started_state s) = stored s /\
    announced (turn_started_state s) = announced s /\
    pending (turn_started_state s) = false.
Proof.
  intros w t [st an pe] v.
  unfold arrive_state, arrive_decision, hold_of, turn_started_state; simpl.
  destruct st as [ u | ].
  - destruct (Nat.eqb u v) eqn:E.
    + apply Nat.eqb_eq in E; subst u.
      destruct w, t, pe, an; simpl; intuition congruence.
    + destruct w, t, pe, an; simpl; intuition congruence.
  - destruct w, t, pe, an; simpl; intuition congruence.
Qed.

(** ** The empty-loop brake *)

Lemma held_value_never_delivers :
  forall w t es s v,
    stored s = Some v -> arrivals_all v es ->
    count_decision Deliver (run_decisions w t s es) = 0.
Proof.
  intros w t es; induction es as [ | e es IH ]; intros s v Hs Hall;
    cbn [run_decisions count_decision].
  - reflexivity.
  - destruct e as [ u | ]; cbn [run_decisions count_decision].
    + pose proof (arrivals_all_head v u es Hall) as Hu; subst u.
      destruct (arrive_stored_when_held w t s v Hs) as [Hnd Hst].
      rewrite (decision_eqb_neq _ _ (not_eq_sym Hnd)).
      exact (IH _ v Hst (arrivals_all_cons _ _ _ Hall)).
    + exact (IH (turn_started_state s) v Hs (arrivals_all_cons _ _ _ Hall)).
Qed.

(** If every arrival carries the same comparison value, the cable delivers at
    most once, and never when that value is already stored. Turn starts may be
    interleaved anywhere. *)
Theorem empty_loop_delivers_at_most_once :
  forall w t s v es,
    arrivals_all v es ->
    count_decision Deliver (run_decisions w t s es) <= 1 /\
    (stored s = Some v -> count_decision Deliver (run_decisions w t s es) = 0).
Proof.
  intros w t s v es Hall; split.
  - revert s Hall; induction es as [ | e es IH ]; intros s Hall;
      cbn [run_decisions count_decision].
    + lia.
    + destruct e as [ u | ]; cbn [run_decisions count_decision].
      * pose proof (arrivals_all_head v u es Hall) as Hu; subst u.
        pose proof (arrivals_all_cons _ _ _ Hall) as Hrest.
        destruct (decision_eqb Deliver (arrive_decision w t s v)) eqn:Hd.
        -- apply decision_eqb_eq in Hd; symmetry in Hd.
           destruct (arrive_deliver_stores w t s v Hd) as [Hst _].
           rewrite (held_value_never_delivers w t es _ v Hst Hrest); lia.
        -- exact (IH _ Hrest).
      * exact (IH _ (arrivals_all_cons _ _ _ Hall)).
  - intro Hs; exact (held_value_never_delivers w t es s v Hs Hall).
Qed.

(** ** One stall announcement per stored value *)

Lemma announced_hold_stays_silent :
  forall w t es s v,
    stored s = Some v -> announced s = true -> arrivals_all v es ->
    count_decision Block_announce (run_decisions w t s es) = 0.
Proof.
  intros w t es; induction es as [ | e es IH ]; intros s v Hs Ha Hall;
    cbn [run_decisions count_decision].
  - reflexivity.
  - destruct e as [ u | ]; cbn [run_decisions count_decision].
    + pose proof (arrivals_all_head v u es Hall) as Hu; subst u.
      destruct (arrive_stored_and_announced_kept w t s v Hs Ha)
        as [_ [Hna [Hst Han]]].
      rewrite (decision_eqb_neq _ _ (not_eq_sym Hna)).
      exact (IH _ v Hst Han (arrivals_all_cons _ _ _ Hall)).
    + exact (IH (turn_started_state s) v Hs Ha (arrivals_all_cons _ _ _ Hall)).
Qed.

Lemma held_value_announces_at_most_once :
  forall w t es s v,
    stored s = Some v -> arrivals_all v es ->
    count_decision Block_announce (run_decisions w t s es) <= 1.
Proof.
  intros w t es; induction es as [ | e es IH ]; intros s v Hs Hall;
    cbn [run_decisions count_decision].
  - lia.
  - destruct e as [ u | ]; cbn [run_decisions count_decision].
    + pose proof (arrivals_all_head v u es Hall) as Hu; subst u.
      pose proof (arrivals_all_cons _ _ _ Hall) as Hrest.
      destruct (arrive_stored_when_held w t s v Hs) as [_ Hst].
      destruct (decision_eqb Block_announce (arrive_decision w t s v)) eqn:Hd.
      * apply decision_eqb_eq in Hd; symmetry in Hd.
        destruct (arrive_block_announce_marks w t s v Hd) as [_ Han].
        rewrite (announced_hold_stays_silent w t es _ v Hst Han Hrest); lia.
      * exact (IH _ v Hst Hrest).
    + exact (IH (turn_started_state s) v Hs (arrivals_all_cons _ _ _ Hall)).
Qed.

Theorem empty_loop_announces_stall_at_most_once :
  forall w t s v es,
    arrivals_all v es ->
    count_decision Block_announce (run_decisions w t s es) <= 1.
Proof.
  intros w t s v es; revert s; induction es as [ | e es IH ]; intros s Hall.
  - cbn [run_decisions count_decision]; lia.
  - destruct e as [ u | ]; cbn [run_decisions count_decision].
    + pose proof (arrivals_all_head v u es Hall) as Hu; subst u.
      pose proof (arrivals_all_cons _ _ _ Hall) as Hrest.
      assert (Hcase : stored s = Some v \/ stored s <> Some v).
      { destruct (stored s) as [ x | ]; [ | right; discriminate ].
        destruct (Nat.eq_dec x v) as [ E | E ];
          [ left; rewrite E; reflexivity | right; congruence ]. }
      destruct Hcase as [ Hs | Hneq ].
      * exact (held_value_announces_at_most_once w t _ s v Hs Hall).
      * destruct (arrive_not_held w t s v Hneq) as [Hd | Hd]; rewrite Hd;
          cbn [decision_eqb Nat.add].
        -- destruct (arrive_deliver_stores w t s v Hd) as [Hst _].
           exact (held_value_announces_at_most_once w t es _ v Hst Hrest).
        -- exact (IH _ Hrest).
    + exact (IH _ (arrivals_all_cons _ _ _ Hall)).
Qed.

(** ** No missed announcement *)

Lemma first_not_coalesced_from_fresh_mark :
  forall w t es s v,
    (t = Turnless \/ w <> Wake_carry) ->
    stored s = Some v -> announced s = false -> arrivals_all v es ->
    first_not_coalesced (run_decisions w t s es) = None \/
    first_not_coalesced (run_decisions w t s es) = Some Block_announce.
Proof.
  intros w t es; induction es as [ | e es IH ]; intros s v Hwt Hs Ha Hall;
    cbn [run_decisions].
  - left; reflexivity.
  - destruct e as [ u | ]; cbn [run_decisions].
    + pose proof (arrivals_all_head v u es Hall) as Hu; subst u.
      destruct (arrive_fresh_mark w t s v Hwt Hs Ha) as [Hd | Hd]; rewrite Hd;
        cbn [first_not_coalesced].
      * right; reflexivity.
      * destruct (arrive_coalesce_keeps w t s v Hd) as [Hst [Han _]].
        apply (IH _ v Hwt).
        -- rewrite Hst; exact Hs.
        -- rewrite Han; exact Ha.
        -- exact (arrivals_all_cons _ _ _ Hall).
    + exact (IH (turn_started_state s) v Hwt Hs Ha (arrivals_all_cons _ _ _ Hall)).
Qed.

(** After a delivery of [v] on a cable that is not a turn-bearing carry cable,
    the first arrival of [v] that is not coalesced announces the stall. *)
Theorem stall_announcement_is_not_missed :
  forall w t s v es,
    (t = Turnless \/ w <> Wake_carry) ->
    arrive_decision w t s v = Deliver ->
    arrivals_all v es ->
    first_not_coalesced (run_decisions w t (arrive_state w t s v) es) = None \/
    first_not_coalesced (run_decisions w t (arrive_state w t s v) es) =
      Some Block_announce.
Proof.
  intros w t s v es Hwt Hd Hall.
  destruct (arrive_deliver_stores w t s v Hd) as [Hst Han].
  exact (first_not_coalesced_from_fresh_mark w t es _ v Hwt Hst Han Hall).
Qed.

(** ** Progress reopens the cable, with no hop limit *)

Theorem progress_reopens_the_cable :
  forall w t s v,
    (pending s = false \/ t = Turnless \/ w = Wake_carry) ->
    stored s <> Some v ->
    arrive_decision w t s v = Deliver.
Proof.
  intros w t s v Hp Hs; unfold arrive_decision.
  apply decide_deliver_iff; split.
  - exact (hold_of_not_stored s v Hs).
  - tauto.
Qed.

(** Every round whose comparison value differs from the last one delivers,
    for any number of rounds. *)
Theorem progress_rounds_deliver_every_round :
  forall w t vs s,
    pending s = false ->
    changes_every_round (stored s) vs ->
    run_decisions w t s (rounds vs) = repeat Deliver (length vs).
Proof.
  intros w t vs; induction vs as [ | v vs IH ]; intros s Hp Hch.
  - reflexivity.
  - destruct Hch as [Hneq Hrest].
    assert (Hd : arrive_decision w t s v = Deliver)
      by (apply progress_reopens_the_cable; [ left; exact Hp | exact Hneq ]).
    cbn [rounds flat_map app run_decisions repeat length].
    rewrite Hd; f_equal.
    apply IH; [ reflexivity | ].
    destruct (arrive_deliver_stores w t s v Hd) as [Hst _].
    cbn [turn_started_state stored]; rewrite Hst; exact Hrest.
Qed.

(** ** A coalesced arrival waits on a delivered wake that has not started *)

Theorem pending_iff_unstarted_delivered_wake :
  forall w t s0 pre,
    pending s0 = false ->
    (pending (final_state w t s0 pre) = true <->
     exists pre1 u pre2,
       pre = pre1 ++ Arrive u :: pre2 /\
       arrive_decision w t (final_state w t s0 pre1) u = Deliver /\
       t = Turn_bearing /\ (w = Wake_steer \/ w = Wake_now \/ w = Wake_at_tick) /\
       ~ In Turn_started pre2).
Proof.
  intros w t s0 pre Hp0; split.
  - induction pre as [ | e pre IH ] using rev_ind; intro Hp.
    + simpl in Hp; congruence.
    + rewrite final_state_snoc in Hp.
      destruct e as [ u | ].
      * cbn [fst step] in Hp; rewrite pending_arrive_state in Hp.
        apply pending_after_laws in Hp.
        destruct Hp as [ [Hd [Ht Hw]] | Hp' ].
        -- exists pre, u, []; split; [ reflexivity | ].
           split; [ exact Hd | ]; split; [ exact Ht | ]; split; [ exact Hw | ].
           intro H; inversion H.
        -- destruct (IH Hp') as [pre1 [u' [pre2 [Heq [Hd [Ht [Hw Hnin]]]]]]].
           exists pre1, u', (pre2 ++ [Arrive u]).
           split; [ rewrite Heq, <- app_assoc; reflexivity | ].
           split; [ exact Hd | ]; split; [ exact Ht | ]; split; [ exact Hw | ].
           intro H; apply in_app_or in H; destruct H as [H | H];
             [ contradiction | ].
           destruct H as [H | []]; discriminate.
      * cbn [fst step turn_started_state pending] in Hp; discriminate.
  - intros [pre1 [u [pre2 [Heq [Hd [Ht [Hw Hnin]]]]]]]; subst pre.
    rewrite final_state_app; cbn [final_state fst step].
    apply pending_kept_without_turn_start; [ | exact Hnin ].
    rewrite pending_arrive_state, Hd; subst t.
    destruct Hw as [Hw | [Hw | Hw]]; subst w; reflexivity.
Qed.

(** Before any coalesced arrival there is a delivered wake with no turn start
    after it: the coalesced arrival is read by a turn that has not begun. *)
Theorem coalesce_waits_on_an_unstarted_delivered_wake :
  forall w t s0 pre v,
    pending s0 = false ->
    arrive_decision w t (final_state w t s0 pre) v = Coalesce ->
    exists pre1 u pre2,
      pre = pre1 ++ Arrive u :: pre2 /\
      arrive_decision w t (final_state w t s0 pre1) u = Deliver /\
      ~ In Turn_started pre2.
Proof.
  intros w t s0 pre v Hp0 Hc.
  unfold arrive_decision in Hc; apply decide_coalesce_iff in Hc.
  destruct Hc as [_ [_ Hp]].
  destruct (proj1 (pending_iff_unstarted_delivered_wake w t s0 pre Hp0) Hp)
    as [pre1 [u [pre2 [Heq [Hd [_ [_ Hnin]]]]]]].
  exists pre1, u, pre2; split; [ exact Heq | split; [ exact Hd | exact Hnin ] ].
Qed.

(** ** Comparison values matter only through equality *)

Definition rename_state (f : nat -> nat) (s : cable_state) : cable_state :=
  mk_cable_state (option_map f (stored s)) (announced s) (pending s).

Definition rename_event (f : nat -> nat) (e : event) : event :=
  match e with
  | Arrive v => Arrive (f v)
  | Turn_started => Turn_started
  end.

Lemma hold_of_rename :
  forall f s v,
    (forall a b, f a = f b -> a = b) ->
    hold_of (rename_state f s) (f v) = hold_of s v.
Proof.
  intros f [st an pe] v Hinj; unfold hold_of, rename_state; simpl.
  destruct st as [ u | ]; simpl; [ | reflexivity ].
  destruct (Nat.eqb u v) eqn:E.
  - apply Nat.eqb_eq in E; subst u; rewrite Nat.eqb_refl; reflexivity.
  - destruct (Nat.eqb (f u) (f v)) eqn:F; [ | reflexivity ].
    apply Nat.eqb_eq, Hinj in F; subst u; rewrite Nat.eqb_refl in E; discriminate.
Qed.

(** Renaming comparison values injectively does not change any decision, so
    the numbering chosen for the finitely many digests of a trace does not
    matter. *)
Theorem decisions_depend_only_on_value_equality :
  forall f w t es s,
    (forall a b, f a = f b -> a = b) ->
    run_decisions w t (rename_state f s) (map (rename_event f) es) =
    run_decisions w t s es.
Proof.
  intros f w t es; induction es as [ | e es IH ]; intros s Hinj; [ reflexivity | ].
  destruct e as [ v | ]; cbn [map rename_event run_decisions].
  - assert (Hd : arrive_decision w t (rename_state f s) (f v) =
                 arrive_decision w t s v).
    { unfold arrive_decision; rewrite (hold_of_rename f s v Hinj); reflexivity. }
    assert (Hs : arrive_state w t (rename_state f s) (f v) =
                 rename_state f (arrive_state w t s v)).
    { unfold arrive_state; rewrite Hd.
      destruct (hold_update_of (arrive_decision w t s v)); reflexivity. }
    rewrite Hd, Hs, (IH _ Hinj); reflexivity.
  - exact (IH (turn_started_state s) Hinj).
Qed.

(** * 5. The rule before engine state v3, refuted *)

(** Before v3 the engine compared [envelope_revision_digest] alone
    ([check_sample_hold] in [lib/patchbay/patchbay_engine.ml] at
    [ce019b5dcdd]). For a ref-less envelope ([turn_closed], tool events) that
    digest is ["event:<len>:<event_id>"], so the key is the fresh event id.
    The rule had no pending wake and emitted [Patch_stalled] on every block
    ([emit_stalled_for_cable]). *)
Definition legacy_decide (stored_key : option nat) (key : nat) : decision :=
  match stored_key with
  | None => Deliver
  | Some u => if Nat.eqb u key then Block_announce else Deliver
  end.

Definition legacy_store (stored_key : option nat) (key : nat) : option nat :=
  match legacy_decide stored_key key with
  | Deliver => Some key
  | Coalesce => stored_key
  | Block_announce => stored_key
  | Block_quiet => stored_key
  end.

Fixpoint legacy_run (stored_key : option nat) (keys : list nat)
    : list decision :=
  match keys with
  | [] => []
  | k :: ks =>
    legacy_decide stored_key k :: legacy_run (legacy_store stored_key k) ks
  end.

(** A ref-less envelope as both rules see it: the legacy key is its event id,
    the v3 comparison value comes from progress. *)
Record refless_envelope : Set := mk_refless_envelope {
  event_id : nat;
  progress_value : nat
}.

(** [n] rounds of a loop in which nobody leaves progress: each round's
    envelope has a new event id and the same progress value [v]. *)
Definition empty_loop_envelopes (v n : nat) : list refless_envelope :=
  map (fun i => mk_refless_envelope i v) (seq 0 n).

Definition legacy_keys (envs : list refless_envelope) : list nat :=
  map event_id envs.

(** The same envelopes under the v3 rule: each arrives with its progress
    value, then the turn it woke starts. *)
Definition v3_events (envs : list refless_envelope) : list event :=
  rounds (map progress_value envs).

Lemma legacy_run_fresh_keys :
  forall len start prev,
    (forall u, prev = Some u -> u < start) ->
    legacy_run prev (seq start len) = repeat Deliver len.
Proof.
  intro len; induction len as [ | len IH ]; intros start prev Hprev.
  - reflexivity.
  - assert (Hd : legacy_decide prev start = Deliver).
    { destruct prev as [ u | ]; [ | reflexivity ].
      specialize (Hprev u eq_refl); cbn [legacy_decide].
      destruct (Nat.eqb u start) eqn:E; [ apply Nat.eqb_eq in E; lia | reflexivity ]. }
    cbn [seq legacy_run repeat]; rewrite Hd; f_equal.
    unfold legacy_store; rewrite Hd.
    apply IH; intros u Hu; injection Hu as Hu; subst u; lia.
Qed.

Lemma legacy_run_same_key :
  forall k n, legacy_run (Some k) (repeat k n) = repeat Block_announce n.
Proof.
  intros k n; induction n as [ | n IH ]; [ reflexivity | ].
  cbn [repeat legacy_run].
  assert (Hd : legacy_decide (Some k) k = Block_announce)
    by (cbn [legacy_decide]; rewrite Nat.eqb_refl; reflexivity).
  rewrite Hd; f_equal.
  unfold legacy_store; rewrite Hd; exact IH.
Qed.

Lemma empty_loop_arrivals_all :
  forall v n, arrivals_all v (v3_events (empty_loop_envelopes v n)).
Proof.
  intros v n u H; apply arrive_in_rounds in H.
  unfold empty_loop_envelopes in H; rewrite map_map in H.
  apply in_map_iff in H; destruct H as [i [Hi _]]; simpl in Hi.
  symmetry; exact Hi.
Qed.

(** The event-id rule delivers every round of an empty loop, more than any
    bound [N]; the v3 rule delivers the same envelopes at most once. *)
Theorem bug_event_id_compare_delivers_every_empty_round :
  forall N v,
    N < count_decision Deliver
          (legacy_run None (legacy_keys (empty_loop_envelopes v (S N)))) /\
    (forall w t s,
       count_decision Deliver
         (run_decisions w t s (v3_events (empty_loop_envelopes v (S N)))) <= 1).
Proof.
  intros N v; split.
  - assert (Hkeys : legacy_keys (empty_loop_envelopes v (S N)) = seq 0 (S N)).
    { unfold legacy_keys, empty_loop_envelopes; rewrite map_map; apply map_id. }
    rewrite Hkeys, (legacy_run_fresh_keys (S N) 0 None);
      [ rewrite count_repeat_same; lia | intros u Hu; discriminate ].
  - intros w t s.
    exact (proj1 (empty_loop_delivers_at_most_once w t s v _
                    (empty_loop_arrivals_all v (S N)))).
Qed.

(** Announcing on every block repeats [Patch_stalled] more than any bound [N]
    on one stored value; the v3 rule announces the same trace at most once. *)
Theorem bug_announce_every_block_repeats_stall :
  forall N k,
    N < count_decision Block_announce (legacy_run None (repeat k (S (S N)))) /\
    (forall w t s,
       count_decision Block_announce
         (run_decisions w t s (rounds (repeat k (S (S N))))) <= 1).
Proof.
  intros N k; split.
  - change (repeat k (S (S N))) with (k :: repeat k (S N)).
    cbn [legacy_run].
    replace (legacy_decide None k) with Deliver by reflexivity.
    replace (legacy_store None k) with (Some k) by reflexivity.
    rewrite legacy_run_same_key.
    cbn [count_decision decision_eqb].
    rewrite count_repeat_same; lia.
  - intros w t s.
    apply (empty_loop_announces_stall_at_most_once w t s k).
    intros u Hu; apply arrive_in_rounds in Hu.
    exact (repeat_spec (S (S N)) k u Hu).
Qed.

(** A steering cue never changes a Sample & Hold decision. The original
    mode remains observable for subsequent selection and delivery. *)
Theorem steer_step t s e :
  step Wake_steer t s e = step Wake_now t s e.
Proof.
  destruct e; reflexivity.
Qed.

Theorem steer_trace t s es :
  run_decisions Wake_steer t s es = run_decisions Wake_now t s es /\
  final_state Wake_steer t s es = final_state Wake_now t s es.
Proof.
  revert s. induction es as [|e rest IH]; intro s; [split; reflexivity|].
  destruct e as [v |]; cbn [run_decisions final_state fst step].
  - destruct (IH (arrive_state Wake_steer t s v)) as [D F].
    rewrite D, F. split; reflexivity.
  - apply IH.
Qed.

(** For a fixed (Keeper, event) group, prefer the first cable with
    maximal urgency. Keep every other path as a contributor, and track
    active visits separately from passive carries. Reference merging,
    grouping and the final canonicalization of cable sets are adapters. *)
Module Selection.

Definition active w :=
  match w with
  | Wake_steer | Wake_now | Wake_at_tick => true
  | Wake_carry => false
  end.

Definition priority w :=
  match w with
  | Wake_steer => 3 | Wake_now => 2 | Wake_at_tick => 1 | Wake_carry => 0
  end.

Definition outranks incoming current :=
  match incoming with
  | Wake_steer =>
    match current with
    | Wake_steer => false
    | Wake_now | Wake_at_tick | Wake_carry => true
    end
  | Wake_now =>
    match current with
    | Wake_steer | Wake_now => false
    | Wake_at_tick | Wake_carry => true
    end
  | Wake_at_tick =>
    match current with
    | Wake_steer | Wake_now | Wake_at_tick => false
    | Wake_carry => true
    end
  | Wake_carry => false
  end.

Theorem outranks_iff incoming current :
  outranks incoming current = true <-> priority current < priority incoming.
Proof. destruct incoming, current; cbn; intuition discriminate || lia. Qed.

Theorem active_iff w :
  active w = true <-> w <> Wake_carry.
Proof. destruct w; cbn; intuition congruence. Qed.

Section Ordering.
Context {A : Type} (mode : A -> wake_mode).

Definition order (previous next : A) :=
  if outranks (mode next) (mode previous) then (next, previous) else (previous, next).

Definition score (x : A) := priority (mode x).
Definition winner previous next := fst (order previous next).

Lemma stable previous next :
  score next <= score previous -> order previous next = (previous, next).
Proof.
  unfold order, score. destruct (outranks (mode next) (mode previous)) eqn:E.
  - apply outranks_iff in E. lia.
  - reflexivity.
Qed.

Lemma promote previous next :
  score previous < score next -> order previous next = (next, previous).
Proof.
  unfold order, score. intro H. rewrite (proj2 (outranks_iff _ _) H). reflexivity.
Qed.

Theorem winner_max previous next :
  score (winner previous next) = Nat.max (score previous) (score next).
Proof.
  unfold winner. destruct (le_lt_dec (score next) (score previous)) as [L|L].
  - rewrite (stable _ _ L), Nat.max_l by assumption. reflexivity.
  - rewrite (promote _ _ L), Nat.max_r by lia. reflexivity.
Qed.

(** Ties keep the entire earlier value, including its cable and endpoints. *)
Theorem first_maximum first others :
  let selected := fold_left winner others first in
  exists before after,
    first :: others = before ++ selected :: after /\
    Forall (fun w => score w < score selected) before /\
    Forall (fun w => score w <= score selected) after.
Proof.
  induction others as [|last others IH] using rev_ind.
  - exists [], []. simpl. auto.
  - rewrite fold_left_app. cbn [fold_left].
    remember (fold_left winner others first) as current in *.
    destruct IH as [before [after [E [L R]]]].
    replace (first :: others ++ [last]) with ((first :: others) ++ [last]) by reflexivity.
    unfold winner. destruct (le_lt_dec (score last) (score current)) as [H|H].
    + rewrite (stable _ _ H). cbn [fst]. exists before, (after ++ [last]).
      rewrite E, <- app_assoc. split; [reflexivity|].
      split; [assumption|]. apply Forall_app. split; auto.
    + rewrite (promote _ _ H). cbn [fst]. exists (first :: others), [].
      split; [reflexivity | split; [|constructor]].
      rewrite E. apply Forall_app. split.
      * eapply Forall_impl; [|exact L]. cbn. intros x Hx; lia.
      * constructor; [exact H|].
        eapply Forall_impl; [|exact R]. cbn. intros x Hx; lia.
Qed.
End Ordering.

Section Contributors.
Context {Cable : Type}.

Definition combine (secondary_mode : wake_mode) (secondary : Cable)
    (others visits primary_others primary_visits : list Cable) :=
  (secondary :: rev_append others primary_others,
   (if active secondary_mode then secondary :: visits else visits) ++ primary_visits).

Theorem contributions w c rest seen other visited x :
  In x (fst (combine w c rest seen other visited)) <->
  x = c \/ In x rest \/ In x other.
Proof.
  unfold combine. cbn [fst In].
  rewrite rev_append_rev, in_app_iff, <- in_rev. intuition congruence.
Qed.

Theorem visits w c rest seen other visited x :
  In x (snd (combine w c rest seen other visited)) <->
  (x = c /\ w <> Wake_carry) \/ In x seen \/ In x visited.
Proof.
  unfold combine. cbn [snd]. rewrite in_app_iff.
  destruct w; cbn [active In]; intuition congruence.
Qed.

Theorem visits_subset w c rest seen other visited :
  incl seen rest -> incl visited other ->
  incl (snd (combine w c rest seen other visited)) (fst (combine w c rest seen other visited)).
Proof.
  intros S V x H. apply contributions. apply visits in H.
  unfold incl in *. firstorder.
Qed.
End Contributors.
End Selection.

(** The outbox saves an absolute deadline, not the Keeper's tick setting.
    Replay must never recompute a deadline against the current setting. *)
Module Delivery.

Definition cue w :=
  match w with
  | Wake_steer => true
  | Wake_now | Wake_at_tick | Wake_carry => false
  end.

Section Binding.
Context {Source Keeper : Type}.
Variable same_source : Source -> Source -> bool.
Variable same_keeper : Keeper -> Keeper -> bool.

(** [selected] is present only for a direct, named add-on output to a Keeper
    inbox. [output] is present only for a committed add-on output. *)
Definition bound (selected : option (Source * Keeper)) (output : option Source)
    (recipient : Keeper) :=
  match selected, output with
  | Some (s, k), Some o => same_source s o && same_keeper k recipient
  | None, _ | Some _, None => false
  end.

Hypothesis source_exact : forall x y, same_source x y = true <-> x = y.
Hypothesis keeper_exact : forall x y, same_keeper x y = true <-> x = y.

Theorem bound_iff selected output recipient :
  bound selected output recipient = true <->
  exists s, selected = Some (s, recipient) /\ output = Some s.
Proof.
  destruct selected as [[s k]|], output as [o|]; cbn [bound].
  - rewrite andb_true_iff, source_exact, keeper_exact. split.
    + intros [-> ->]. exists o. auto.
    + intros [x [H G]]. inversion H. inversion G. auto.
  - split; [discriminate|intros [? [_ H]]; discriminate].
  - split; [discriminate|intros [? [H _]]; discriminate].
  - split; [discriminate|intros [? [H _]]; discriminate].
Qed.
End Binding.

Inductive offer (T : Type) :=
| Carried
| Scheduled (due : T) (steer : bool).
Arguments Carried {T}.
Arguments Scheduled {T} _ _.

Section Clock.
Context {T : Type}.
Variable finite : T -> bool.
Variable same no_later : T -> T -> bool.

Definition plan (w : wake_mode) (now : T) (next_tick : unit -> T) :=
  match w with
  | Wake_steer | Wake_now => Some now
  | Wake_at_tick => Some (next_tick tt)
  | Wake_carry => None
  end.

Definition replay (w : wake_mode) (direct has_active : bool) (now : T)
    (due : option T) : option (offer T) :=
  if finite now then
    match w, due with
    | Wake_carry, None => if has_active then None else Some Carried
    | Wake_steer, Some t =>
        if direct && finite t && same now t then Some (Scheduled t true) else None
    | Wake_now, Some t =>
        if finite t && same now t then Some (Scheduled t false) else None
    | Wake_at_tick, Some t =>
        if finite t && no_later now t then Some (Scheduled t false) else None
    | Wake_carry, Some _ | Wake_steer, None | Wake_now, None | Wake_at_tick, None => None
    end
  else None.

Theorem carried_iff w direct active now due :
  replay w direct active now due = Some Carried <->
  finite now = true /\ w = Wake_carry /\ due = None /\ active = false.
Proof.
  unfold replay. destruct (finite now), w, due, active;
    repeat match goal with |- context [if ?b then _ else _] => destruct b end;
    intuition congruence.
Qed.

Theorem scheduled_iff w direct active now due t steer :
  replay w direct active now due = Some (Scheduled t steer) <->
  finite now = true /\ due = Some t /\ finite t = true /\ steer = cue w /\
  ((w = Wake_steer /\ direct = true /\ same now t = true) \/
   (w = Wake_now /\ same now t = true) \/
   (w = Wake_at_tick /\ no_later now t = true)).
Proof.
  unfold replay. destruct (finite now), w, due as [d|]; cbn [cue]; try intuition congruence.
  all: repeat match goal with
       | |- context [if ?b then _ else _] => destruct b eqn:?
       end; rewrite ?andb_true_iff, ?andb_false_iff in *; intuition congruence.
Qed.

Theorem steer_bound w direct active now due t :
  replay w direct active now due = Some (Scheduled t true) ->
  w = Wake_steer /\ direct = true /\ same now t = true.
Proof.
  rewrite scheduled_iff. destruct w; cbn [cue]; intuition congruence.
Qed.

Theorem accepted_active w direct active now due result :
  replay w direct active now due = Some result ->
  Selection.active w = match result with Carried => false | Scheduled _ _ => true end.
Proof.
  destruct result; [rewrite carried_iff | rewrite scheduled_iff];
    destruct w; cbn [Selection.active]; intuition congruence.
Qed.

Theorem plan_replays w direct active now tick :
  finite now = true -> same now now = true ->
  (w = Wake_at_tick -> finite (tick tt) = true /\ no_later now (tick tt) = true) ->
  (w = Wake_steer -> direct = true) -> (w = Wake_carry -> active = false) ->
  replay w direct active now (plan w now tick) =
  Some (match w with
        | Wake_steer => Scheduled now true
        | Wake_now => Scheduled now false
        | Wake_at_tick => Scheduled (tick tt) false
        | Wake_carry => Carried
        end).
Proof.
  intros F E L D A. destruct w; cbn [plan].
  - apply scheduled_iff. cbn [cue]. auto 9.
  - apply scheduled_iff. cbn [cue]. auto 9.
  - destruct (L eq_refl). apply scheduled_iff. cbn [cue]. auto 9.
  - apply carried_iff. auto.
Qed.

Theorem stable_tick w direct active now next next' :
  w <> Wake_at_tick ->
  plan w now next = plan w now next' /\
  replay w direct active now (plan w now next) =
  replay w direct active now (plan w now next').
Proof. destruct w; cbn [plan]; intuition congruence. Qed.
End Clock.
End Delivery.

(** The scheduler owns the original occurrence and persists only its chosen
    deadline and contributors. The old tick setting and wake mode are gone. *)
Module Occurrence.
Section Window.
Context {T : Type}.
Variable valid : T -> bool.
Variable no_later : T -> T -> bool.

Definition accepts (start wake : T) :=
  valid start && valid wake && no_later start wake.

Theorem window_iff start wake :
  accepts start wake = true <->
  valid start = true /\ valid wake = true /\ no_later start wake = true.
Proof. unfold accepts. rewrite !andb_true_iff. tauto. Qed.

Theorem selected_in_window (same : T -> T -> bool) w direct active start due wake cue :
  (forall a b, same a b = true -> no_later a b = true) ->
  Delivery.replay valid same no_later w direct active start due =
    Some (Delivery.Scheduled wake cue) ->
  accepts start wake = true.
Proof.
  intros E R. apply Delivery.scheduled_iff in R. apply window_iff. intuition eauto.
Qed.
End Window.
End Occurrence.

(** A schedule receipt is attached at intake. A pending occurrence can be
    displayed during an active turn, but the display never acknowledges it. *)
Module Cue.
Inductive admission (R : Type) :=
| Detached
| Attached (row : R)
| Wrong_cable
| Wrong_schedule.
Arguments Detached {R}.
Arguments Attached {R} _.
Arguments Wrong_cable {R}.
Arguments Wrong_schedule {R}.

Section Request.
Context {R I : Type}.
Variable same : I -> I -> bool.
Variable primary : R -> I.
Variable matches : R -> bool.

Definition intake (system actor : bool) (requester : I) (raw : option R) :=
  if system && actor then
    match raw with
    | None => Detached
    | Some row =>
        if same requester (primary row) then
          if matches row then Attached row else Wrong_schedule
        else Wrong_cable
    end
  else Detached.

Theorem attached_iff system actor requester raw row :
  intake system actor requester raw = Attached row <->
  system = true /\ actor = true /\ raw = Some row /\
  same requester (primary row) = true /\ matches row = true.
Proof.
  unfold intake. destruct system, actor, raw as [r|]; cbn; try intuition congruence.
  destruct (same requester (primary r)) eqn:?, (matches r) eqn:?; intuition congruence.
Qed.

Theorem foreign_detached requester raw :
  intake false true requester raw = Detached /\
  intake true false requester raw = Detached /\
  intake false false requester raw = Detached.
Proof. repeat split. Qed.

Theorem system_conflict requester row :
  (intake true true requester (Some row) = Wrong_cable <->
    same requester (primary row) = false) /\
  (intake true true requester (Some row) = Wrong_schedule <->
    same requester (primary row) = true /\ matches row = false).
Proof.
  unfold intake. cbn. destruct (same requester (primary row)), (matches row);
    intuition congruence.
Qed.
End Request.

Definition current {I : Type} (same : I -> I -> bool) (post recorded expected : I) :=
  same post recorded && same recorded expected.

Theorem current_iff {I} (same : I -> I -> bool) post recorded expected :
  (forall a b, same a b = true <-> a = b) ->
  (current same post recorded expected = true <->
    post = expected /\ recorded = expected).
Proof.
  intros E. unfold current. rewrite andb_true_iff, E, E. intuition congruence.
Qed.

Definition marked {A : Type} (steer : bool) (committed : option A) :=
  if steer then committed else None.

(** Hash the occurrence only when a cue could actually be shown. *)
Definition notice {A : Type} (immediate : bool) (exact : unit -> bool) (output : option A) :=
  match output with
  | Some o => if immediate && exact tt then Some o else None
  | None => None
  end.

Theorem notice_iff {A} immediate exact steer (event : option A) output :
  notice immediate exact (marked steer event) = Some output <->
  immediate = true /\ exact tt = true /\ steer = true /\ event = Some output.
Proof.
  destruct immediate, steer, event; cbn [notice marked];
    destruct (exact tt); cbn; intuition congruence.
Qed.

Definition arrival {A T : Type} (cue : option A) (observed : option T) (original : T) :=
  match cue, observed with
  | Some _, Some t => t
  | None, _ | Some _, None => original
  end.

Theorem arrival_changed {A T} (cue : option A) (observed : option T) original :
  arrival cue observed original <> original <->
  exists o t, cue = Some o /\ observed = Some t /\ t <> original.
Proof.
  destruct cue as [o|], observed as [t|]; cbn [arrival].
  - split; [intros H; exists o, t; auto | intros [x [y [H [G N]]]]; congruence].
  - split; [congruence|intros [x [y [H [G N]]]]; congruence].
  - split; [congruence|intros [x [y [H [G N]]]]; congruence].
  - split; [congruence|intros [x [y [H [G N]]]]; congruence].
Qed.

(** Chain the handoff marker and intake to what a running turn sees.
    The queue adapter must preserve the attached row and its marker. *)
Theorem visible_origin {T R I A} (finite : T -> bool) same leq mode direct active now due t steer
    (id_eq : I -> I -> bool) primary matches system actor requester raw (row : R)
    immediate exact (event : option A) output :
  Delivery.replay finite same leq mode direct active now due = Some (Delivery.Scheduled t steer) ->
  intake id_eq primary matches system actor requester raw = Attached row ->
  notice immediate exact (marked steer event) = Some output ->
  mode = Wake_steer /\ direct = true /\ same now t = true /\
  system = true /\ actor = true /\ raw = Some row /\
  id_eq requester (primary row) = true /\ matches row = true /\
  immediate = true /\ exact tt = true /\ event = Some output.
Proof.
  intros plan request cue.
  apply attached_iff in request. apply notice_iff in cue.
  destruct cue as [H [E [-> F]]]. apply Delivery.steer_bound in plan. tauto.
Qed.
End Cue.

(** The stable wake schedule ID uses the due second. The original subsecond
    plan time still matters when the request claims a steering cue. *)
Module Issuance.
Section Identity.
Context {T : Type}.
Variable valid : T -> bool.
Variable same : T -> T -> bool.

Definition original (once matched : bool) (planned due : T) :=
  once && matched && valid planned && valid due && same planned due.

Theorem original_iff once matched planned due :
  original once matched planned due = true <->
  once = true /\ matched = true /\ valid planned = true /\ valid due = true /\
  same planned due = true.
Proof. unfold original. rewrite !andb_true_iff. tauto. Qed.

Theorem steering_handoff no_later mode direct active planned due :
  Delivery.replay valid same no_later mode direct active planned (Some due) =
    Some (Delivery.Scheduled due true) ->
  original true true planned due = true.
Proof.
  intros H. apply original_iff. apply Delivery.scheduled_iff in H.
  destruct mode; cbn [Delivery.cue] in *; intuition congruence.
Qed.
End Identity.
End Issuance.

(** Cable history has to distinguish the absence of a receipt on a legacy
    request from the absence of routing evidence after an edit. *)
Module History.
Inductive evidence (A : Type) :=
| Legacy
| Issued (receipt : A).
Arguments Legacy {A}.
Arguments Issued {A} _.

Definition original {A : Type} (edited : bool) (receipt : option A) :=
  match receipt with
  | Some row => Some (Issued row)
  | None => if edited then None else Some Legacy
  end.

Theorem legacy_iff {A} edited (receipt : option A) :
  original edited receipt = Some Legacy <-> edited = false /\ receipt = None.
Proof. destruct edited, receipt; cbn; intuition congruence. Qed.

Theorem issued_iff {A} edited (receipt : option A) row :
  original edited receipt = Some (Issued row) <-> receipt = Some row.
Proof. destruct edited, receipt; cbn; intuition congruence. Qed.

Section Match.
Context {R T I : Type}.
Variable same_receipt : R -> R -> bool.
Variable same_time : T -> T -> bool.
Variable same_id : I -> I -> bool.

(** Same-instance candidates only. A legacy schedule has no original routing
    receipt and cannot vouch for an attached one. For an issued wake, compare
    with the schedule's digest and deadline as well as both occurrence IDs. *)
Definition queued (origin : evidence R) (due : T) (digest expected : I)
    (row : option R) (at_time : T) (payload post occurrence : I) :=
  match origin, row with
  | Legacy, None => true
  | Issued r, Some x =>
      same_time due at_time && same_id digest payload &&
      Cue.current same_id post occurrence expected && same_receipt r x
  | Legacy, Some _ | Issued _, None => false
  end.

Hypothesis receipt_eq : forall x y, same_receipt x y = true <-> x = y.
Hypothesis time_eq : forall x y, same_time x y = true <-> x = y.
Hypothesis id_eq : forall x y, same_id x y = true <-> x = y.

Theorem queued_iff origin due digest expected row at_time payload post occurrence :
  queued origin due digest expected row at_time payload post occurrence = true <->
  (origin = Legacy /\ row = None) \/
  (exists r, origin = Issued r /\ row = Some r /\
    due = at_time /\ digest = payload /\ post = expected /\ occurrence = expected).
Proof.
  destruct origin as [|r], row as [x|]; cbn [queued].
  - split; [discriminate|intros [[_ H]|[? [H _]]]; discriminate].
  - intuition.
  - rewrite !andb_true_iff, time_eq, id_eq, receipt_eq, Cue.current_iff by assumption.
    split.
    + intros [[[D G] [P O]] E]. right. exists r. intuition congruence.
    + intros [[H _]|[y [H [J Remainder]]]]; [discriminate|].
      intuition congruence.
  - split; [discriminate|intros [[H _]|[? [_ [H _]]]]; discriminate].
Qed.

Theorem observed_receipt edited receipt origin due digest expected row at_time payload post occurrence :
  original edited receipt = Some origin ->
  queued origin due digest expected row at_time payload post occurrence = true ->
  row = receipt /\ (edited = true -> exists r, row = Some r).
Proof.
  intros O Q. apply queued_iff in Q.
  destruct Q as [[-> ->]|[r [-> [-> _]]]].
  - apply legacy_iff in O. intuition congruence.
  - apply issued_iff in O. split; [congruence | intros _; exists r; reflexivity].
Qed.
End Match.
End History.
