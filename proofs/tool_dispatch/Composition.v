(** The Keeper resolves a tagged tool before running pre-hooks. Evidence
    here describes which branch supplied a result. It cannot be recovered
    from a successful JSON response or the label Handled alone. *)
From Coq Require Import List Bool.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascToolDispatch Require ToolDispatchLaws.
Import ListNotations.
Module D := ToolDispatchLaws.
Module T := TaskLifecycleLaws.

Module Registered.
Section Path.
Context {A H R V : Type}.
Variable check : H -> A -> D.pre_hook_decision A R.
Inductive evidence :=
| Refused (why : R)
| Direct (result : R)
| Tagged (result : V).

Definition observe_hook h a : D.pre_hook_decision A evidence :=
  match check h a with
  | D.Hook_pass => D.Hook_pass
  | D.Hook_proceed next => D.Hook_proceed next
  | D.Hook_reject reason => D.Hook_reject (Refused reason)
  end.

Definition run hooks initial (direct : option (A -> R)) (tag : A -> V) :=
  D.execute_dispatch_core observe_hook hooks initial
    (Some (D.select_handler
       (option_map (fun handler a => Direct (handler a)) direct)
       (fun a => Tagged (tag a)))).

Theorem projection hooks initial :
  D.run_pre_hook_chain observe_hook initial hooks =
  let '(failure, args) := D.run_pre_hook_chain check initial hooks in
  (option_map Refused failure, args).
Proof.
  revert initial. induction hooks as [|h hooks IH]; intro initial; [reflexivity|].
  simpl. unfold observe_hook at 1. destruct (check h initial); auto.
Qed.

Theorem route hooks initial direct tag :
  run hooks initial direct tag =
    (Some (match D.run_pre_hook_chain check initial hooks with
     | (Some r, _) => Refused r
     | (None, prepared) =>
       match direct with Some h => Direct (h prepared) | None => Tagged (tag prepared) end
     end), D.Outcome_handled).
Proof.
  unfold run. rewrite D.selected_dispatch, projection.
  destruct (D.run_pre_hook_chain check initial hooks) as [[reason|] a], direct; reflexivity.
Qed.

Theorem tagged_iff hooks initial direct tag r :
  run hooks initial direct tag = (Some (Tagged r), D.Outcome_handled) <->
  direct = None /\ exists prepared,
     D.run_pre_hook_chain check initial hooks = (None, prepared) /\ tag prepared = r.
Proof.
  rewrite route. destruct (D.run_pre_hook_chain check initial hooks) as [[reason|] a], direct;
    split; try discriminate; try (intros [E _]; discriminate).
  - intros [_ [b [E _]]]. discriminate.
  - intro E. inversion E; subst. split; [reflexivity|exists a; auto].
  - intros [_ [b [E Done]]]. inversion E; subst. reflexivity.
Qed.
End Path.

(** The task ID and action both come from the prepared arguments.
    The actor comes from the trusted caller context. [request] includes
    decoding, workspace and version checks and resolving a unique Task.
    This boundary precedes the durable transition executor. *)
Section Task.
Context {A H R Actor Id Time Ticket Text : Type}.
Variable check : H -> A -> D.pre_hook_decision A R.
Variable request : A -> option (Id * T.action * option Text).
Variable lookup : Id -> T.status Actor Time Ticket Text.
Variable fresh : unit -> Ticket.
Variable same : Actor -> bool.
Variable actor : Actor.
Variable now : Time.
Definition decide id act reason :=
  T.decide Actor Id Time Ticket Text fresh same actor id (lookup id) act now reason.

Definition task prepared :=
  match request prepared with
  | None => None
  | Some (id, act, reason) => Some (id, act, reason, decide id act reason)
  end.

Theorem prepared_request hooks initial direct id act why result :
  run check hooks initial direct task =
    (Some (Tagged (Some (id,act,why,result))), D.Outcome_handled) <->
  direct = None /\ result = decide id act why /\
    exists prepared, D.run_pre_hook_chain check initial hooks = (None, prepared) /\
                     request prepared = Some (id,act,why).
Proof.
  rewrite tagged_iff. split.
  - intros [Empty [args [Pass E]]]. unfold task in E.
    destruct (request args) as [[[tid action] reason]|] eqn:Read; [|discriminate].
    inversion E; subst. repeat split; auto. exists args; auto.
  - intros [Empty [-> [args [Pass Read]]]]. split; [assumption|].
    exists args. split; [assumption|]. unfold task. now rewrite Read.
Qed.

Theorem ownership_and_verdict hooks initial direct id act why d :
  run check hooks initial direct task =
    (Some (Tagged (Some (id,act,why,T.Ok_out d))), D.Outcome_handled) ->
  (forall owner, T.holder_of Actor Time Ticket Text (lookup id) = Some owner ->
                 same owner = true) /\
  (T.is_done Actor Time Ticket Text (lookup id) = false ->
   T.is_done Actor Time Ticket Text (T.new_status d) = false).
Proof.
  rewrite prepared_request. intros [_ [E _]]. symmetry in E. unfold decide in E.
  split.
  - intros owner Own. destruct (same owner) eqn:Match; [reflexivity|].
    destruct (T.held_by_other_refused_across_all_actions Actor Id Time Ticket Text
      fresh same actor id (lookup id) act now why owner Own Match) as [No _].
    contradiction (No d).
  - exact (proj1 (T.no_agent_action_enters_done Actor Id Time Ticket Text
      fresh same actor id (lookup id) act now why d E)).
Qed.
(** [Mcp_server_eio_execute.dispatch_by_tag] for Mod_task, after
    endpoint admission. [allowed] is the access judgment on [prepared].
    Refusals before and after hooks never reach Task decoding. *)
Variable allowed : A -> bool.

Definition mcp hooks initial :=
  match D.run_pre_hook_chain check initial hooks with
  | (Some _, _) => None
  | (None, prepared) => if allowed prepared then task prepared else None
  end.

Theorem mcp_projection hooks initial r :
  mcp hooks initial = Some r <->
  (exists a, D.run_pre_hook_chain check initial hooks = (None, a) /\ allowed a = true) /\
  run check hooks initial None task =
    (Some (Tagged (Some r)), D.Outcome_handled).
Proof.
  rewrite route. unfold mcp.
  destruct (D.run_pre_hook_chain check initial hooks) as [[err|] a].
  - split; [discriminate|intros [_ E]; discriminate].
  - destruct (allowed a) eqn:Allow.
    + split; [intro E; split; [exists a; auto|now rewrite E]|].
      intros [_ E]. now inversion E.
    + split; [discriminate|]. intros [[b [E Allowed]] _].
      inversion E; subst. congruence.
Qed.

Theorem mcp_transition hooks initial id act why result :
  mcp hooks initial = Some (id, act, why, result) <->
  result = decide id act why /\
    exists prepared, D.run_pre_hook_chain check initial hooks = (None, prepared) /\
                     allowed prepared = true /\ request prepared = Some (id,act,why).
Proof.
  rewrite mcp_projection, prepared_request. split.
  - intros [[a [Pass Allow]] [_ [Eq [b [Pass' Read]]]]].
    rewrite Pass in Pass'. inversion Pass'; subst. eauto 6.
  - intros [Eq [a [Pass [Allow Read]]]]. split.
    + exists a; auto.
    + split; [reflexivity|]. split; [assumption|]. exists a; auto.
Qed.

Theorem mcp_authority hooks initial id act why d :
  mcp hooks initial = Some (id,act,why,T.Ok_out d) ->
  (forall owner, T.holder_of Actor Time Ticket Text (lookup id) = Some owner ->
                 same owner = true) /\
  (T.is_done Actor Time Ticket Text (lookup id) = false ->
   T.is_done Actor Time Ticket Text (T.new_status d) = false).
Proof.
  rewrite mcp_projection. intros [_ Hrun]. now apply ownership_and_verdict in Hrun.
Qed.

Theorem mcp_refused hooks initial prepared :
  D.run_pre_hook_chain check initial hooks = (None, prepared) ->
  allowed prepared = false -> mcp hooks initial = None.
Proof. intros Pass Denied. unfold mcp. now rewrite Pass, Denied. Qed.
End Task.

(** Replaying the raw request on an absent direct-handler branch can
    successfully claim a different Task. The two replies both look handled. *)
Definition claim id :=
  T.decide unit bool unit unit unit (fun _ => tt) (fun _ => true) tt id T.Todo T.Claim tt None.

Theorem raw_fallthrough_control :
  let check := fun (_ : unit) (_ : bool) => @D.Hook_proceed bool unit true in
  let decision := run check [tt] false None claim in
  decision = (Some (Tagged (claim true)), D.Outcome_handled) /\
  decision <> (Some (Tagged (claim false)), D.Outcome_handled) /\
  D.execute_dispatch_core check [tt] false None = (None, D.Outcome_no_handler).
Proof. cbv. intuition discriminate. Qed.
End Registered.
