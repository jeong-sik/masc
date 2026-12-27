From Stdlib Require Import List Bool Arith Lia.
From MascTurnPhase Require Composition.
From MascRuntimeConcurrency Require RuntimeConcurrencyLaws.
Import ListNotations.
Module R := RuntimeConcurrencyLaws.

(** A subscribed Keeper turn. The scope and subscription are fixed
    before execution. Materialize only the retained tool events in
    delivery order. Polling can affect overflow, so two schedules can
    be compared on the same retained events, never on raw publishes. *)
Module TurnDrain.
Module T := MascTurnPhase.Composition.
Module D := T.Drain.
Module P := T.Pairing.
Module B := T.F.ToolBus.

Section Turn.
Context {Key : Type} (same : forall x y : Key, {x = y} + {x <> y}).
Definition item := (Key * B.event)%type.
Record cursor := at_read {
  slots : @P.slots Key;
  pending : nat;
  trace : list (T.F.transition_action * T.F.composite_state);
  unmatched : nat
}.
Definition empty := at_read (fun _ => 0) 0 [] 0.

(** [record_turn_tool_event] forwards calls and matched returns.
    Exactly the discarded returns set the sticky integrity error. *)
Definition read s (events : list item) :=
  let '(next, forwarded) := P.route same (slots s) events in
  let '(n, emitted) := D.drain (pending s) forwarded in
  at_read next n (trace s ++ emitted)
    (unmatched s + (length events - length forwarded)).

Lemma forwarded_bound m (events : list item) :
  length (snd (P.route same m events)) <= length events.
Proof.
  revert m. induction events as [|x xs IH]; intro m; [reflexivity|].
  cbn [P.route]. destruct (P.step same m x) as [next f].
  specialize (IH next). destruct (P.route same next xs).
  destruct f; simpl in *; lia.
Qed.

Theorem split s left right :
  read (read s left) right = read s (left ++ right).
Proof.
  unfold read, item in *.
  pose proof (P.split_reads same (slots s) left right) as Join.
  pose proof (forwarded_bound (slots s) left) as L.
  destruct (P.route same (slots s) left) as [mid first].
  pose proof (forwarded_bound mid right) as Rgt.
  destruct (P.route same mid right) as [last second] eqn:Right.
  rewrite Join.
  pose proof (D.split_poll first second (pending s)) as Fold.
  destruct (D.drain (pending s) first) as [n front].
  cbn [slots pending trace unmatched]. rewrite Right.
  destruct (D.drain n second) as [k back].
  rewrite Fold, app_assoc, !length_app. cbn [snd] in L, Rgt. f_equal.
  change (length first <= length left) in L.
  change (length second <= length right) in Rgt. lia.
Qed.

(** Foreground reads need no worker. A background read needs a
    selected switch and a started worker that won the claim. A lost
    race leaves the retained events queued for a later read. The input
    order is the one under [drain_mutex]. Final read follows the join
    and closes the subscription under the producer lock. *)
Inductive site := Foreground | Poll.
Definition batch := (site * list item)%type.
Fixpoint retained (log : list batch) tail :=
  match log with
  | [] => tail
  | (_,xs) :: rest => xs ++ retained rest tail
  end.

Section Lifetime.
Context {Switch : Type} (live : Switch -> bool) (turn : option Switch)
        (root : unit -> option (bool * Switch)) (claimed : bool).
Definition takes where_ :=
  match where_ with
  | Foreground => true
  | Poll => match R.fork_switch live turn root with
            | None => false | Some _ => claimed end
  end.

Theorem worker_iff :
  takes Poll = true <-> claimed = true /\
    exists sw, live sw = true /\
      (turn = Some sw \/ (turn = None /\ root tt = Some (true,sw))).
Proof.
  unfold takes. setoid_rewrite <- R.fork_switch_iff.
  destruct (R.fork_switch live turn root) as [sw|].
  - split; [intro H; split; [assumption|exists sw; reflexivity]|tauto].
  - split; [discriminate|intros [_ [x E]]; discriminate].
Qed.

Fixpoint finish (log : list batch) tail s queued : cursor :=
  match log with
  | [] => read s (queued ++ tail)
  | (site, xs) :: rest =>
      if takes site
      then finish rest tail (read s (queued ++ xs)) []
      else finish rest tail s (queued ++ xs)
  end.

Theorem exactly_once log tail s queued :
  finish log tail s queued = read s (queued ++ retained log tail).
Proof.
  revert s queued. induction log as [|[at_site xs] rest IH]; intros s queued.
  - reflexivity.
  - cbn [finish retained]. destruct (takes at_site); rewrite IH.
    + rewrite split, app_nil_l, app_assoc. reflexivity.
    + rewrite app_assoc. reflexivity.
Qed.

Theorem stopped log tail why :
  let final := finish log tail empty [] in
  T.G.follows T.F.init_composite
    (T.G.transitions (T.K.Phase_executable T.K.Running) ++
       (T.F.Act_runtime_routed,T.Provider.waiting) ::
       (T.F.Act_provider_responded,T.Provider.streaming) ::
       (trace final ++ D.terminate (pending final) why)) (D.final why) /\
  T.F.ocaml_composite_safety_inv (D.final why).
Proof.
  rewrite exactly_once, app_nil_l. unfold read, empty.
  cbn [slots pending].
  destruct (P.route same (fun _ => 0) (retained log tail)) as [m events].
  pose proof (D.close events why) as Closed.
  destruct (D.drain 0 events). exact Closed.
Qed.

Definition complete final dropped :=
  B.complete (B.view (pending final) dropped (negb (Nat.eqb (unmatched final) 0))).

Theorem coverage_iff keys log tail dropped :
  NoDup keys ->
  Forall (fun x => In (fst x) keys) (retained log tail) ->
  let final := finish log tail empty [] in
  pending final = P.total keys (slots final) /\
  (complete final dropped = true <->
    P.total keys (slots final) = 0 /\ dropped = 0 /\ unmatched final = 0).
Proof.
  intros Fresh All.
  assert (Start : P.total keys (fun _ => 0) = 0).
  { clear. induction keys as [|k keys IH]; simpl; auto. }
  pose proof (P.conserved same keys (fun _ => 0) (retained log tail) Fresh All) as Inv.
  rewrite Start in Inv. rewrite exactly_once, app_nil_l.
  unfold read, empty. cbn [slots pending].
  destruct (P.route same (fun _ => 0) (retained log tail)) as [last events].
  destruct (D.drain 0 events) as [n rows].
  cbn [fst] in Inv. split; [exact Inv|].
  unfold complete. rewrite B.complete_iff.
  cbn [B.pending_calls B.dropped_events B.orphan_return pending slots unmatched].
  rewrite negb_false_iff, Nat.eqb_eq, Inv. tauto.
Qed.

(** A read that never acquired a worker consumes nothing. Sending its
    prefix to a different subscription or losing the final suffix would
    both leave incorrect evidence. *)
Theorem failed_claim_returns k :
  takes Poll = false ->
  let final := finish [(Poll,[(k,B.Called)])] [(k,B.Completed)] empty [] in
  pending final = 0 /\ complete final 0 = true /\
  trace final = [D.row B.Enter_awaiting; D.row B.Leave_awaiting] /\
  complete (finish [(Poll,[(k,B.Called)])] [] empty []) 0 = false /\
  complete (finish [] [(k,B.Completed)] empty []) 0 = false.
Proof.
  intro Skipped. cbn [finish]. rewrite Skipped. simpl.
  unfold complete, read, empty. simpl. unfold P.set. destruct (same k k); intuition.
Qed.

End Lifetime.

End Turn.
End TurnDrain.
