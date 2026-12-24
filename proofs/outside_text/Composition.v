(** The Execute descriptor takes its sandbox pair from the turn. The sandbox
    establishes offline operation, and the call's typed input says whether the
    command reads a stored result. The tool records the command's writers
    before dispatch, even when dispatch later refuses it. *)
From Stdlib Require Import List.
From MascSandboxProfile Require SandboxProfileLaws.
From MascOutsideText Require OutsideTextLaws.
Import ListNotations.
Module B := SandboxProfileLaws.
Module T := OutsideTextLaws.

Section Command.
  Context {P S : Type}.

  Definition writers p m stored_stdin : list (T.identity P S) :=
    T.command_writers (B.command_is_offline p m) stored_stdin.

  Theorem workspace_command_exact p m stored_stdin :
    writers p m stored_stdin = [T.Workspace] <->
    B.network_mode_rejection p m = None /\ m = B.Net_none /\ stored_stdin = false.
  Proof.
    unfold writers.
    rewrite (proj1 (@T.command_output_is_the_workspace_only_offline P S _ _)),
      B.command_offline_exact.
    apply and_assoc.
  Qed.

  Theorem default_command_exact p :
    writers p (B.default_network_mode_for_profile p) false = [T.Workspace] <->
    p = B.Prof_docker \/ p = B.Prof_micro_vm.
  Proof.
    destruct B.default_network_mode_characterization_and_self_consistency
      as [offline [_ [_ admitted]]].
    rewrite workspace_command_exact, offline.
    split.
    - intros [_ [H _]]. exact H.
    - intro H. split; [apply admitted | split; [exact H | reflexivity]].
  Qed.

  Theorem command_without_offline_evidence p m stored_stdin :
    (B.network_mode_rejection p m <> None \/ m <> B.Net_none) ->
    writers p m stored_stdin = [T.Unknown_writer].
  Proof.
    intro H. unfold writers.
    apply (proj2 (@T.command_output_is_the_workspace_only_offline P S _ _)).
    intro valid. apply B.command_offline_exact in valid.
    destruct valid as [allowed mode]. destruct H; contradiction.
  Qed.

  (** A compaction can occur anywhere in [later]. Resetting the session
      is the explicit exception to the retention guarantee. *)
  Theorem unknown_command_writer_remains p m stored_stdin record later :
    (B.network_mode_rejection p m <> None \/ m <> B.Net_none \/ stored_stdin = true) ->
    ~ In T.New_session later ->
    In T.Unknown_writer
      (T.session_run record (T.Entered (writers p m stored_stdin) :: later)).
  Proof.
    intros other same_session.
    assert (In T.Unknown_writer (writers p m stored_stdin)) as entered.
    { destruct other as [refused | [open | ->]].
      - rewrite (command_without_offline_evidence p m stored_stdin (or_introl refused)).
        now left.
      - rewrite (command_without_offline_evidence p m stored_stdin (or_intror open)).
        now left.
      - apply (@T.a_piped_result_enters_as_an_unstamped_row P S). now left. }
    cbn [T.session_run].
    apply (T.record_only_grows later _ same_session).
    apply T.entered_writers_are_recorded. exact entered.
  Qed.
End Command.
