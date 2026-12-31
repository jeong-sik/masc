(** The Execute descriptor takes its sandbox pair from the turn. The sandbox
    establishes offline operation, and the call's typed input says whether the
    command reads a stored result. The tool records the command's writers
    before dispatch, even when dispatch later refuses it. *)
From Stdlib Require Import List.
From MascSandboxProfile Require SandboxProfileLaws.
From MascPatchWalk Require PatchWalkLaws.
From MascOutsideText Require OutsideTextLaws.
Import ListNotations.
Module B := SandboxProfileLaws.
Module W := PatchWalkLaws.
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

(** What a turn puts into the channel conversation it works in. A tool can post
    there or show a question, and the chat adapter of a direct turn sends the
    final reply. A woken turn has no adapter, so its posts are all it says.
    Where a text lands decides whether it is asked about at all. One that is
    asked for its route and passes the cable is asked for its release. Both of
    these decisions read the reviewer that the answer cable names. *)
Module Answers.
Section Conversation.
  Context {C R B D Until : Type}.
  Variable same_cable : C -> C -> bool.
  Variable same_reviewer : R -> R -> bool.
  Variable required : bool.
  Variable selection : T.connector_selection.
  Variable writer : T.standing.

  (** One text of the turn, and what the host knows of where it goes. *)
  Record answer := {
    draft : D;
    same_address : bool;
    same_channel : bool;
    gated : bool;
    authorized : bool;
    cable : W.answer_cable C R B;
    review : D -> W.review_end Until;
    second : unit -> option (W.answer_cable C R B);
    access : unit -> W.writer_access
  }.

  Definition reviewed (a : answer) : bool :=
    match W.ac_reviewer (cable a) with Some _ => true | None => false end.

  Definition heard (a : answer) : list D :=
    if T.asks_answer_cable (T.landing_of (same_address a) (same_channel a)) then
      match T.answer_route_of required selection writer (gated a) (reviewed a)
              (authorized a) with
      | T.Goes_direct => [draft a]
      | T.Passes_cable =>
          match W.release same_cable same_reviewer (cable a)
                  (W.connector_answer_outcome (W.ac_reviewer (cable a)) (draft a) (review a))
                  (second a) (access a) with
          | W.Goes_out d => [d]
          | W.Stays _ => []
          end
      end
    else [draft a].

  (** What is read at the conversation's address. *)
  Definition conversation (answers : list answer) : list D :=
    flat_map heard (filter same_address answers).

  Hypothesis same_cable_exact : forall a b, same_cable a b = true <-> a = b.
  Hypothesis same_reviewer_exact : forall a b, same_reviewer a b = true <-> a = b.

  (** The cable is for this writer, and something holds each text that goes to
      the conversation's address: the writer needs a cable, or the cable names
      a gate or a reviewer, or its patch may not speak for the Keeper. Then the
      conversation hears only drafts that an open cable let through to a writer
      who may hear them, and that its reviewer passed when it names one. This
      holds whatever [same_channel] says. *)
  Theorem a_held_conversation_hears_only_what_was_released answers d :
    T.choose_connector required selection writer <> T.Ordinary_route ->
    (forall a, In a answers -> same_address a = true ->
       required = true \/ gated a = true \/ reviewed a = true \/ authorized a = false) ->
    In d (conversation answers) ->
    exists a, In a answers /\ draft a = d /\
      W.ac_closed (cable a) = None /\ access a tt = W.Let_in /\
      (W.ac_reviewer (cable a) <> None ->
         review a d = W.Review_verdicts [W.Pass] /\ second a tt = Some (cable a)).
  Proof.
    intros Selected Holds Heard. apply in_flat_map in Heard as [a [Member Said]].
    apply filter_In in Member as [Member Here].
    exists a. split; [exact Member|]. specialize (Holds a Member Here). unfold heard in Said.
    rewrite Here in Said. cbn [T.landing_of T.asks_answer_cable] in Said.
    destruct (T.answer_route_of _ _ _ _ _ _) eqn:Route.
    - exfalso. apply T.an_answer_goes_direct_only_where_nothing_holds_it in Route
        as [NotRequired [Ordinary | [_ [NoGate [NoReview Allowed]]]]].
      + rewrite NotRequired in Selected. exact (Selected Ordinary).
      + destruct Holds as [H | [H | [H | H]]]; congruence.
    - destruct (W.release _ _ _ _ _ _) eqn:Released; [|contradiction Said].
      destruct Said as [<- | []].
      apply (W.what_goes_out_passed_every_check _ _ same_cable_exact same_reviewer_exact)
        in Released as [-> [Open [Now Checked]]].
      split; [reflexivity|]. split; [exact Open|]. split; [exact Now | exact Checked].
  Qed.

  (** A writer whom no cable is for hears every answer as the turn wrote it. *)
  Theorem without_a_cable_every_answer_is_heard answers :
    T.choose_connector required selection writer = T.Ordinary_route ->
    conversation answers = map draft (filter same_address answers).
  Proof.
    intros Ordinary. unfold conversation.
    induction (filter same_address answers) as [|a here IH]; [reflexivity|].
    cbn. rewrite IH. unfold heard, T.answer_route_of. rewrite Ordinary.
    destruct (T.asks_answer_cable _); reflexivity.
  Qed.

  (** Only the final reply is asked, and the posts of tools go as they are. *)
  Definition conversation_asking_only_the_reply (posts reply : list answer) : list D :=
    map draft posts ++ conversation reply.
End Conversation.

(** A text into the conversation's own thread while the gateway does not know
    which channel that thread is in. *)
Definition reviewed_answer (d : nat) (v : W.verdict)
    : @answer nat nat unit nat unit :=
  let cable := {| W.ac_id := 0; W.ac_reviewer := Some 1; W.ac_closed := None |} in
  {| draft := d; same_address := true; same_channel := false;
     gated := false; authorized := true; cable := cable;
     review := fun _ => W.Review_verdicts [v];
     second := fun _ => Some cable; access := fun _ => W.Let_in |}.

Definition for_strangers := T.Selected_writers [T.Guest; T.Stranger].

Example a_woken_turns_post_is_heard_once_its_reviewer_passed_it :
  conversation Nat.eqb Nat.eqb false for_strangers T.Stranger
    [reviewed_answer 7 W.Pass] = [7].
Proof. reflexivity. Qed.

Theorem bug_a_post_goes_around_the_reviewer :
  conversation_asking_only_the_reply Nat.eqb Nat.eqb false for_strangers T.Stranger
    [reviewed_answer 7 (W.Block W.Secret)] [] = [7] /\
  conversation Nat.eqb Nat.eqb false for_strangers T.Stranger
    [reviewed_answer 7 (W.Block W.Secret)] = [].
Proof. split; reflexivity. Qed.
End Answers.

(** [Patchbay_walks.check] reads the endpoints and the pair on the whole
    wiring. It checks multiplicity only among cables selected by the
    original writer. The request and the reply can have different filters. *)
Module ChannelPaths.

Definition per_writer r :=
  match r with
  | W.Rule_one_connector_message | W.Rule_one_connector_answer => true
  | _ => false
  end.

Section Paths.
Context {Walk Keeper : Type}.
Variable same_walk : Walk -> Walk -> bool.
Variable same_keeper : Keeper -> Keeper -> bool.
Hypothesis exact_keeper : forall a b, same_keeper a b = true <-> a = b.

Definition row := (T.connector_selection * W.cable Walk Keeper)%type.
Definition selected writer (entry : row) :=
  match W.cable_from (snd entry) with
  | W.From_connector_message _ | W.From_connector_answer _ _ =>
      match T.choose_connector false (fst entry) writer with
      | T.Test_gate => true
      | T.Ordinary_route | T.Path_required => false
      end
  | W.From_walk _ _ | W.From_other => false
  end.
Definition paths writer rows := map snd (filter (selected writer) rows).

Theorem one_path_per_direction writer rows k :
  let cs := paths writer rows in
  W.check_with same_walk same_keeper per_writer [] cs = [] ->
  length (filter (W.keyed same_keeper W.message_keeper k) cs) <= 1 /\
  length (filter (W.keyed same_keeper W.answer_keeper k) cs) <= 1.
Proof.
  intros cs Checked. unfold W.check_with in Checked.
  apply app_eq_nil in Checked as [_ Checked].
  apply app_eq_nil in Checked as [_ Checked].
  apply app_eq_nil in Checked as [_ Checked].
  apply app_eq_nil in Checked as [Messages Checked].
  apply app_eq_nil in Checked as [Answers _].
  unfold W.gate in Messages, Answers.
  cbn [per_writer] in Messages, Answers.
  apply map_eq_nil in Messages. apply map_eq_nil in Answers.
  split; apply (W.keyed_once same_keeper exact_keeper).
  - exact (proj1 (W.repeated_nil same_keeper exact_keeper _ [] Messages)).
  - exact (proj1 (W.repeated_nil same_keeper exact_keeper _ [] Answers)).
Qed.

Theorem selected_endpoints_stay_with_the_keeper decls rows writer c k :
  W.check_with same_walk same_keeper (fun rule => negb (per_writer rule))
    decls (map snd rows) = [] ->
  In c (paths writer rows) ->
  (W.cable_from c = W.From_connector_message k -> W.cable_to c = W.To_connector_turn k) /\
  (forall r, W.cable_from c = W.From_connector_answer k r ->
             W.cable_to c = W.To_connector_reply k).
Proof.
  intros Checked Selected. unfold paths in Selected.
  apply in_map_iff in Selected as [entry [<- Selected]].
  apply filter_In in Selected as [Member _].
  unfold W.check_with in Checked.
  apply app_eq_nil in Checked as [_ Checked].
  apply app_eq_nil in Checked as [_ Checked].
  apply app_eq_nil in Checked as [Cables _].
  assert (Here : In (snd entry) (map snd rows)) by (apply in_map; exact Member).
  pose proof (W.flat_map_nil _ _ Cables _ Here) as Cable.
  change (W.cable_refusals_with same_walk same_keeper W.all_rules decls (snd entry) = []) in Cable.
  destruct (W.cable_refusals_parts same_walk same_keeper _ _ Cable)
    as [_ [Message [_ [Answer _]]]].
  split.
  - exact (W.connector_message_target_rule_nil same_keeper exact_keeper _ _ Message).
  - intro r. exact (W.connector_answer_target_rule_nil same_keeper exact_keeper _ _ r Answer).
Qed.
End Paths.
End ChannelPaths.
