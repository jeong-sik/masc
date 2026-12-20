(** The Execute descriptor takes its sandbox pair from the turn. The sandbox
    establishes offline operation. The tool records the command's writers
    before dispatch, even when dispatch later refuses it. *)
From Stdlib Require Import List.
From MascSandboxProfile Require SandboxProfileLaws.
From MascOutsideText Require OutsideTextLaws.
Import ListNotations.
Module B := SandboxProfileLaws.
Module T := OutsideTextLaws.

Section Command.
  Context {P S : Type}.

  Definition writers p m : list (T.identity P S) :=
    T.command_writers (B.command_is_offline p m).

  Theorem workspace_command_exact p m :
    writers p m = [T.Workspace] <->
    B.network_mode_rejection p m = None /\ m = B.Net_none.
  Proof.
    unfold writers.
    rewrite (proj1 (@T.command_output_is_the_workspace_only_offline P S _)).
    apply B.command_offline_exact.
  Qed.

  Theorem default_command_exact p :
    writers p (B.default_network_mode_for_profile p) = [T.Workspace] <->
    p = B.Prof_docker \/ p = B.Prof_micro_vm.
  Proof.
    destruct B.default_network_mode_characterization_and_self_consistency
      as [offline [_ [_ admitted]]].
    rewrite workspace_command_exact, offline.
    split.
    - intros [_ H]. exact H.
    - intro H. split; [apply admitted | exact H].
  Qed.

  Theorem command_without_offline_evidence p m :
    (B.network_mode_rejection p m <> None \/ m <> B.Net_none) ->
    writers p m = [T.Unknown_writer].
  Proof.
    intro H. unfold writers.
    apply (proj2 (@T.command_output_is_the_workspace_only_offline P S _)).
    intro valid. apply B.command_offline_exact in valid.
    destruct valid as [allowed mode]. destruct H; contradiction.
  Qed.

  (** A compaction can occur anywhere in [later]. Resetting the session
      is the explicit exception to the retention guarantee. *)
  Theorem unknown_command_writer_remains p m record later :
    (B.network_mode_rejection p m <> None \/ m <> B.Net_none) ->
    ~ In T.New_session later ->
    In T.Unknown_writer
      (T.session_run record (T.Entered (writers p m) :: later)).
  Proof.
    intros other same_session.
    rewrite (command_without_offline_evidence p m other).
    cbn [T.session_run].
    apply (T.record_only_grows later _ same_session).
    apply T.entered_writers_are_recorded. now left.
  Qed.
End Command.
