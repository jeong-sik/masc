(** The Keeper resolves a tagged tool before running pre-hooks. Evidence
    here describes which branch supplied a result. It cannot be recovered
    from a successful JSON response or the label Handled alone. *)
From Stdlib Require Import List Bool.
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

(** Project only a Task decision from the selected endpoint. Endpoint and
    hook refusals settle as handled, and an access refusal has no Task.
    The adapter supplies [allowed] for the prepared arguments and supplies
    the result of the endpoint check before any hook. *)
Definition endpoint before hooks initial :=
  D.execute_selected (option_map Refused before) (observe_hook check) hooks initial
    (fun a => Some (Tagged (if allowed a then task a else None))).

Theorem endpoint_task before hooks initial id act why result :
  endpoint before hooks initial =
    (Some (Tagged (Some (id, act, why, result))), D.Outcome_handled) <->
  before = None /\ result = decide id act why /\
    exists prepared, D.run_pre_hook_chain check initial hooks = (None, prepared) /\
                     allowed prepared = true /\ request prepared = Some (id,act,why).
Proof.
  rewrite <- mcp_transition. unfold endpoint. destruct before as [refused|].
  - split; [discriminate|intros [E _]; discriminate].
  - simpl option_map. rewrite D.selected_after_hooks, projection.
    unfold mcp. destruct (D.run_pre_hook_chain check initial hooks) as [[err|] a].
    + split; [discriminate|intros [_ E]; discriminate].
    + simpl. destruct (allowed a); split; try discriminate.
      * intro E. inversion E; auto.
      * intros [_ E]. now rewrite E.
      * intros [_ E]. discriminate.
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

(** [Workspace_metric_hooks] installs the verification preparation
    callback used by [Task.Tool.handle_transition]. The caller supplies
    an artifact reference from this handoff. The status in [lookup] is
    the row at transition time, after the version check. *)
From MascTaskLifecycle Require Composition.
Module SubmittedArtifact.
Module C := MascTaskLifecycle.Composition.Capture.

Section Path.
Context {A H R actor task_id stamp verification text snapshot error : Type}.
Variable check : H -> A -> D.pre_hook_decision A R.
Variable allowed : A -> bool.
Variable request : A -> option (task_id * T.action * option text).
Variable lookup : task_id -> T.status actor stamp verification text.
Variable allocate : unit -> verification.
Variable same : actor -> bool.
Variable sender : actor.
Variable now : stamp.
Variable resolve : actor -> C.E.origin C.S.sandbox_profile snapshot error.
Variable profile : snapshot -> C.S.sandbox_profile.
Variable owns : actor -> snapshot -> bool.

Definition capture hooks input :=
  match Registered.mcp check request lookup allocate same sender now allowed hooks input with
  | Some (id,T.Submit_for_verification,_,T.Ok_out d) =>
    match T.new_status d with
    | T.AwaitingVerification a t _ v =>
      let reader := C.tree resolve profile owns a in
      if C.permitted reader then Some (id,a,t,v,reader) else None
    | _ => None
    end
  | _ => None
  end.

Theorem projection hooks input id a t v reader :
  capture hooks input = Some (id,a,t,v,reader) <->
  (exists args why,
    D.run_pre_hook_chain check input hooks = (None,args) /\
    allowed args = true /\ request args = Some (id,T.Submit_for_verification,why)) /\
  C.prepare resolve profile owns allocate same sender id now (lookup id) =
    Some (a,t,v,reader).
Proof.
  unfold capture, Registered.mcp, Registered.task, Registered.decide.
  destruct (D.run_pre_hook_chain check input hooks) as [[refused|] args].
  { split; [discriminate|intros [[? [? [F _]]] _]; discriminate]. }
  destruct (allowed args) eqn:Access.
  2: { split; [discriminate|]. intros [[b [w [Eq [Yes _]]]] _].
       inversion Eq; subst. congruence. }
  destruct (request args) as [[[row action] reason]|] eqn:Read.
  2: { split; [discriminate|]. intros [[b [w [Eq [_ Parsed]]]] _].
       inversion Eq; subst. congruence. }
  destruct action; try (split; [discriminate|intros [[b [w [Eq [_ Parsed]]]] _];
                                inversion Eq; subst; congruence]).
  assert (Agree : forall key, (exists b w, (None, args) = (@None R, b) /\
       allowed b = true /\ request b = Some (key,T.Submit_for_verification,w)) <-> row = key).
  { intro key. split.
    - intros [b [w [Eq [_ Parsed]]]]. inversion Eq; subst. congruence.
    - intro Eq; subst. exists args, reason; auto. }
  rewrite Agree.
  assert (Same : T.decide actor task_id stamp verification text allocate same sender row
         (lookup row) T.Submit_for_verification now reason =
         T.decide actor task_id stamp verification text allocate same sender row
         (lookup row) T.Submit_for_verification now None).
  { destruct (lookup row); reflexivity. }
  rewrite Same.
  assert (Product :
    match T.decide actor task_id stamp verification text allocate same sender row
                  (lookup row) T.Submit_for_verification now None with
    | T.Ok_out d =>
      match T.new_status d with
      | T.AwaitingVerification b u _ w =>
        let r := C.tree resolve profile owns b in
        if C.permitted r then Some (row,b,u,w,r) else None
      | _ => None
      end
    | _ => None end =
    option_map (fun '(b,u,w,r) => (row,b,u,w,r))
      (C.prepare resolve profile owns allocate same sender row now (lookup row))).
  { unfold C.prepare, C.candidate.
    destruct (T.decide _ _ _ _ _ _ _ _ _ _ _ _ _) as [d|e]; [|reflexivity].
    destruct (T.new_status d) as [| | |b u sub w| |]; try reflexivity.
    simpl. destruct (C.permitted (C.tree resolve profile owns b)); reflexivity. }
  cbn beta iota zeta in Product |- *. rewrite Product. split.
  - destruct (C.prepare resolve profile owns allocate same sender row now (lookup row))
       as [[[[b u] w] r]|] eqn:Ready; [|discriminate].
    intro Eq. inversion Eq; subst; auto.
  - intros [-> Ready]. rewrite Ready. reflexivity.
Qed.

Theorem remote_origin hooks input id a t v m :
  capture hooks input = Some (id,a,t,v,C.E.Endpoint_tree m) ->
  C.held (lookup id) = Some (a,t) /\ same a = true /\ v = allocate tt /\
  resolve a = C.E.Current m /\ owns a m = true /\
  (profile m = C.S.Prof_micro_vm \/ profile m = C.S.Prof_remote_ssh).
Proof.
  rewrite projection, C.endpoint_submission_iff. tauto.
Qed.
End Path.
End SubmittedArtifact.
