(** The pad that a Keeper holds, and the Keeper's own lifecycle.

    The host asks the registry for the holder's phase and gives it to [gone].
    The registry keeps [derive_phase] of the conditions that it stores beside
    it. The pad has its own phase type, and [seen_phase] repeats the map in
    [lib/keeper/keeper_machine_controller_authority.ml].

    Five things are outside these theorems. A turn that is already running
    when its Keeper is paused goes on. A Keeper that has a file but no registry
    entry also gives up its pad. A new registration replaces the conditions
    without an event. The host can withdraw a name, which frees its pad. A
    worker that starts again knows no holder.

    A paused Keeper whose fiber has crashed reads as [Crashed], not as
    [Paused], so it keeps its pad. The host does not restart it while it is
    paused, and refuses to resume it in that phase. *)

From Stdlib Require Import Bool List String.
From MascKeeperStateMachine Require KeeperStateMachineLaws.
From MascMachinePad Require MachinePadLaws.
Import ListNotations.
Module K := KeeperStateMachineLaws.
Module P := MachinePadLaws.

Definition seen_phase (p : K.phase) : P.phase :=
  match p with
  | K.Offline => P.Offline
  | K.Running => P.Running
  | K.Draining => P.Draining
  | K.Paused => P.Paused
  | K.Stopped => P.Stopped
  | K.Crashed => P.Crashed
  | K.Restarting => P.Restarting
  end.

(** Only the resume ends a pause. The start of a new fiber does not. *)
Lemma only_a_resume_ends_a_pause :
  forall evs p c p' c',
    p = K.derive_phase c -> K.operator_paused c = true ->
    K.apply_events p c evs = Some (p', c') ->
    In K.Operator_resume evs \/ (p' = K.derive_phase c' /\ K.operator_paused c' = true).
Proof.
  induction evs as [|ev evs IH]; intros p c p' c' Hp Hpaused H; cbn [K.apply_events] in H.
  - injection H as <- <-. right. split; assumption.
  - destruct (K.apply_event p c ev) as [step|err] eqn:Hstep; [|discriminate H].
    destruct (proj1 K.apply_event_ok_step_invariants p c ev step Hstep)
      as (_ & _ & Hconditions & Hphase & _).
    assert (D : ev = K.Operator_resume \/ K.operator_paused (K.updated_conditions step) = true).
    { rewrite Hconditions. destruct ev; first [left; reflexivity | right; first [reflexivity | exact Hpaused]]. }
    destruct D as [->|Hstill]; [left; left; reflexivity|].
    destruct (IH _ _ _ _ Hphase Hstill H) as [Hin|Hend]; [left; right; exact Hin | right; exact Hend].
Qed.

(** The rules free a registered Keeper's pad only while it is paused or
    stopped. After a pause it starts no new turn until its operator resumes it.
    An entry that stopped accepts no event, so it starts no turn again. *)
Theorem the_pad_is_taken_only_from_a_keeper_that_waits_for_its_operator :
  forall e name c,
    P.phase_of e name = Some (seen_phase (K.derive_phase c)) ->
    (P.gone e name <> None <-> K.derive_phase c = K.Paused \/ K.derive_phase c = K.Stopped) /\
    (P.gone e name <> None ->
     forall evs p' c',
       K.apply_events (K.derive_phase c) c evs = Some (p', c') ->
       K.can_execute_turn p' = true -> In K.Operator_resume evs).
Proof.
  intros e name c Hseen.
  assert (Hgone : P.gone e name <> None <->
    K.derive_phase c = K.Paused \/ K.derive_phase c = K.Stopped).
  { unfold P.gone. rewrite Hseen.
    destruct (K.derive_phase c); cbn; split; intros H;
      try (destruct H as [H|H]; discriminate H);
      try (exfalso; apply H; reflexivity);
      try (intros X; discriminate X);
      first [left; reflexivity | right; reflexivity]. }
  split; [exact Hgone|]. intros Hfree evs p' c' Hrun Hturn.
  apply K.work_capable_iff_running in Hturn. subst p'.
  apply Hgone in Hfree. destruct Hfree as [Hpaused|Hstopped].
  - destruct (K.derive_phase_authority_invariants c) as (_ & Hp & _).
    destruct (proj1 Hp Hpaused) as [Hop _].
    destruct (only_a_resume_ends_a_pause evs _ c _ _ eq_refl Hop Hrun) as [Hin|[Hend Hstill]];
      [exact Hin | exfalso].
    symmetry in Hend. apply K.derive_phase_running_iff in Hend.
    destruct Hend as (_ & _ & Hnot). rewrite Hstill in Hnot. discriminate Hnot.
  - exfalso. rewrite Hstopped in Hrun.
    destruct evs as [|ev evs]; cbn in Hrun; discriminate Hrun.
Qed.

(** Nobody else's call takes the pad from a Keeper that can run a turn. *)
Theorem a_keeper_that_can_run_keeps_the_pad :
  forall t name c,
    P.phase_of (P.sees t) name = Some (seen_phase (K.derive_phase c)) ->
    K.can_execute_turn (K.derive_phase c) = true ->
    P.caller t <> Some name ->
    P.play (Some name) t = Some name.
Proof.
  intros t name c Hseen Hturn Hcaller.
  apply P.a_player_who_is_here_keeps_the_pad; [exact Hcaller|].
  apply K.work_capable_iff_running in Hturn.
  unfold P.gone. rewrite Hseen, Hturn. reflexivity.
Qed.

Definition paused : K.conditions := K.mk_conditions false true true false false false.

(** The resume makes a paused Keeper run. *)
Example the_resume_ends_the_pause :
  option_map fst (K.apply_events (K.derive_phase paused) paused [K.Operator_resume]) =
    Some K.Running.
Proof. reflexivity. Qed.

(** A guest presses a key while a Keeper in this phase holds the pad. *)
Definition key (p : K.phase) : P.turn :=
  {| P.sees := {| P.phase_of := fun _ => Some (seen_phase p);
                  P.keeper_of := fun _ => P.Keeper_on_file;
                  P.account_of := fun _ => P.Browser_account;
                  P.seat_of := fun _ => P.Connected;
                  P.people_here := fun _ => P.People [] |};
     P.stands := P.Checked_seat;
     P.caller := Some "guest"%string;
     P.asks := P.Play;
     P.seen := Some "keeper"%string;
     P.ends := P.Ran;
     P.ejects := false |}.

(** The guest gets the pad of a paused Keeper, but not once the fiber of that
    Keeper has crashed. *)
Example a_guest_takes_the_pad_of_a_paused_keeper_only :
  let crashed := K.update_conditions paused K.Fiber_terminated in
  P.play (Some "keeper"%string) (key (K.derive_phase paused)) = Some "guest"%string /\
  P.play (Some "keeper"%string) (key (K.derive_phase crashed)) = Some "keeper"%string /\
  P.play (Some "keeper"%string) (key K.Running) = Some "keeper"%string.
Proof. repeat split; reflexivity. Qed.
