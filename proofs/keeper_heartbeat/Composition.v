(** A committed Task cancellation reaches the queue of the Keeper that filed
    the Task. The commit hands its actor to the wake: the operator that
    stopped the Task, or the agent whose Cancel was accepted. The workspace's
    Keeper records answer whether that agent's name is a Keeper's. A record
    that does not decode still names its Keeper. One that could not be read is
    no answer: the host then reports the lookup and chooses no wake. *)
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascKeeperHeartbeat Require KeeperHeartbeatLaws.
Module T := TaskLifecycleLaws.
Module H := KeeperHeartbeatLaws.

Section Cancellation.
Context {actor task_id timestamp vrf_id text : Type}.
Variable actor_eqb : actor -> actor -> bool.
Variable vrf_eqb : vrf_id -> vrf_id -> bool.
Hypothesis actors : forall x y, actor_eqb x y = true <-> x = y.
Variable names_a_keeper : actor -> bool.

Local Abbreviation audit := (T.audit actor vrf_id).
Local Abbreviation accepted :=
  (T.accepted actor task_id timestamp vrf_id text actor_eqb vrf_eqb).

Definition canceller_of (e : audit) : option H.canceller :=
  match e with
  | T.Stopped _ _ _ => Some H.Canceller_operator
  | T.By_worker _ _ who T.Cancel => Some (H.Canceller_agent (names_a_keeper who))
  | T.By_worker _ _ _ (T.Claim | T.Start | T.Done_action | T.Release
                      | T.Submit_for_verification)
  | T.Submitted _ _ _ _ | T.Answered _ _ _ _ | T.Interrupted _ _ _
  | T.Recovered _ _ _ => None
  end.

(** [who] is the canceller that the committed row names. The author is woken
    at once exactly when that is a person: an operator, or an agent whose name
    is no Keeper's. *)
Theorem the_committed_cancellation_decides_the_wake tid s e who now why :
  accepted tid s e (T.Cancelled who now why) -> ~ T.terminal _ _ _ _ s ->
  exists c,
    canceller_of e = Some c /\
    H.cancellation_wake_policy c <> H.Wp_carry /\
    (H.cancellation_wake_policy c = H.Wp_now <->
     e = T.Stopped _ _ who \/ names_a_keeper who = false).
Proof.
  intros E Open.
  destruct (T.cancellation_standing _ _ _ _ _ _ _ actors tid s e who now why E Open)
    as [-> | [-> _]].
  - exists H.Canceller_operator. cbn. intuition discriminate.
  - exists (H.Canceller_agent (names_a_keeper who)).
    split; [reflexivity|].
    destruct (H.a_cancellation_wakes_at_once_iff_a_person_cancelled
                (H.Canceller_agent (names_a_keeper who))) as [Waits Now].
    split; [exact Waits|]. rewrite Now.
    split.
    + intros [Is | Is]; [discriminate|right; congruence].
    + intros [Is | Is]; [discriminate|right; congruence].
Qed.
End Cancellation.

(** Both kinds happen. Actor 1 is a Keeper, 2 is an operator and 3 is an
    agent that is no Keeper. *)
Definition only_one_is_a_keeper (who : nat) := Nat.eqb who 1.

Abbreviation committed :=
  (T.accepted nat nat nat nat nat Nat.eqb Nat.eqb 0).
Abbreviation wake e :=
  (option_map H.cancellation_wake_policy (canceller_of only_one_is_a_keeper e)).

Example an_operator_stops_a_task_in_progress :
  committed (T.InProgress 1 0) (T.Stopped nat nat 2) (T.Cancelled 2 5 (Some 7)) /\
  wake (T.Stopped nat nat 2) = Some H.Wp_now.
Proof.
  split; [|reflexivity].
  exact (T.Operator _ _ _ _ _ _ _ 0 2 5 (Some 7) (T.InProgress 1 0) _ eq_refl).
Qed.

Example a_keeper_cancels_an_unclaimed_task :
  committed T.Todo (T.By_worker nat nat 1 T.Cancel) (T.Cancelled 1 5 (Some 7)) /\
  wake (T.By_worker nat nat 1 T.Cancel) = Some H.Wp_at_tick.
Proof.
  split; [|reflexivity].
  exact (T.Worker _ _ _ _ _ _ _ 0 (fun _ => 0) 1 T.Cancel 5 (Some 7) T.Todo _ eq_refl).
Qed.

Example an_agent_that_is_no_keeper_wakes_like_a_person :
  wake (T.By_worker nat nat 3 T.Cancel) = Some H.Wp_now.
Proof. reflexivity. Qed.

(** One wake for every cancellation is wrong for one of these two. *)
Example no_single_wake_fits_every_cancellation :
  ~ exists policy, forall e c,
      canceller_of only_one_is_a_keeper (e : T.audit nat nat) = Some c ->
      H.cancellation_wake_policy c = policy.
Proof.
  intros [policy Fits].
  pose proof (Fits (T.Stopped nat nat 2) _ eq_refl) as Operator.
  pose proof (Fits (T.By_worker nat nat 1 T.Cancel) _ eq_refl) as Keeper.
  cbn in Operator, Keeper. congruence.
Qed.
