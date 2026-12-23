(** Formally verified laws for MASC [Tool_dispatch] / [Dispatch_outcome] and its
    pre-hook chain, continuation correlation, and turn-evidence chain models.

    Scope of extracted OCaml code:
    - [dispatch_outcome], [all_dispatch_outcomes], and [outcome_of_option]
    - [tool_surface], [all_tool_surfaces], and [observer_for_surface]
    - [pre_hook_decision], [sample_pre_hook_decisions], [run_pre_hook_chain],
      [execute_selected] and [execute_dispatch_core]
    - [response_stop_class], [all_response_stop_classes], and
      [tool_execution_admitted] for canonical response admission
    - [scope_end], [keeps_tool_row] and [rows_after]: which tool rows stay
      when a provider's stream ends
    - [rows_owed]: which rows a request still lacks when it is settled from
      its journal

    Proof-only models (not extracted):
    - Unbounded-hook mechanization of the pre-hook dispatch chain plus
      refinement to [run_pre_hook_chain] and short-circuit bypass refutation.
      Scope boundary: the proof-only chain model captures the
      [dispatch_structured] contract where pre-hook short-circuit skips
      observers ([ObserversAfterHandler]) and a handler is always present.
      In the product, [execute_selected] handles endpoint refusal, hooks
      and an optional result. [execute_dispatch_core] instantiates it for
      a direct or selected total handler. [observer_for_surface] gives
      observer ownership to the Keeper bridge or the local dispatcher.
    - Unbounded lane/channel/operation mechanization of continuation correlation
      plus correlation-drift and provenance-as-authorization refutations.
    - Unbounded-turn mechanization of the turn-evidence chain plus missing-leg
      ([TerminalWithoutReceipt] / [TerminalWithoutCheckpoint]) refutations.
    - [ToolRows]: a turn that opens calls, accepts results, and has its rows
      ended any number of times, for any set of rows. *)

From Stdlib Require Import Bool List Arith Sorting.Permutation.
Import ListNotations.

(** * 1. Core extracted types and functions *)

Inductive dispatch_outcome : Type :=
| Outcome_handled
| Outcome_no_handler.

Definition all_dispatch_outcomes : list dispatch_outcome :=
  [ Outcome_handled; Outcome_no_handler ].

Definition outcome_of_option {R : Type} (r : option R) : dispatch_outcome :=
  match r with
  | Some _ => Outcome_handled
  | None => Outcome_no_handler
  end.

Inductive tool_surface : Type :=
| Surface_mcp
| Surface_keeper
| Surface_internal.

Definition all_tool_surfaces : list tool_surface :=
  [ Surface_mcp; Surface_keeper; Surface_internal ].

(** The caller selects the entry point. A tool's spelling cannot select
    who observes its result. *)
Inductive observer_owner := Dispatch_here | Keeper_bridge.
Definition observer_for_surface (surface : tool_surface) : observer_owner :=
  match surface with
  | Surface_mcp | Surface_internal => Dispatch_here
  | Surface_keeper => Keeper_bridge
  end.

Inductive pre_hook_decision (A R : Type) : Type :=
| Hook_pass
| Hook_proceed (new_args : A)
| Hook_reject (err : R).

Arguments Hook_pass {A R}.
Arguments Hook_proceed {A R} _.
Arguments Hook_reject {A R} _.

Definition sample_pre_hook_decisions {A R : Type}
    (sample_arg : A) (sample_err : R) : list (pre_hook_decision A R) :=
  [ Hook_pass; Hook_proceed sample_arg; Hook_reject sample_err ].

Fixpoint run_pre_hook_chain {A R H : Type}
    (eval_hook : H -> A -> pre_hook_decision A R)
    (current_args : A)
    (hooks : list H)
    : option R * A :=
  match hooks with
  | [] => (None, current_args)
  | hook :: rest =>
    match eval_hook hook current_args with
    | Hook_reject err => (Some err, current_args)
    | Hook_proceed next_args => run_pre_hook_chain eval_hook next_args rest
    | Hook_pass => run_pre_hook_chain eval_hook current_args rest
    end
  end.

(** A Keeper call for a registered tag has a total handler, even if
    there is no directly registered implementation. Select a function
    before running hooks, without evaluating either handler. *)
Definition select_handler {H : Type} (direct : option H) (tag : H) : H :=
  match direct with Some h => h | None => tag end.

(** A tag the endpoint refuses is settled before argument inspection.
    An admitted tag can still return no result. Only an admitted call
    whose hooks all continued may enter [run]. *)
Definition execute_selected {A R H : Type}
    (before_arguments : option R)
    (eval_hook : H -> A -> pre_hook_decision A R)
    (hooks : list H) (initial_args : A) (run : A -> option R)
    : option R * dispatch_outcome :=
  let res :=
    match before_arguments with
    | Some refusal => Some refusal
    | None =>
      match run_pre_hook_chain eval_hook initial_args hooks with
      | (Some err, _) => Some err
      | (None, prepared) => run prepared
      end
    end
  in (res, outcome_of_option res).

Definition execute_dispatch_core {A R H : Type}
    (eval_hook : H -> A -> pre_hook_decision A R)
    (hooks : list H) (initial_args : A) (run_handler : option (A -> R))
    : option R * dispatch_outcome :=
  execute_selected None eval_hook hooks initial_args
    (fun prepared =>
       match run_handler with Some f => Some (f prepared) | None => None end).

(** Only a response whose final reason actually enters the tool-execution
    branch may retain ToolUse in its canonical transcript. Provider-specific
    unknown strings are intentionally outside this decision. *)
Inductive response_stop_class : Type :=
| Stop_tool_use
| End_turn
| Max_tokens
| Stop_sequence
| Refusal
| Content_filter
| Repetition_truncation
| Pause_turn
| Compaction
| Context_window_exceeded
| Unmatched_tool_calls
| Unknown_stop.

Definition all_response_stop_classes : list response_stop_class :=
  [ Stop_tool_use; End_turn; Max_tokens; Stop_sequence; Refusal; Content_filter
  ; Repetition_truncation; Pause_turn; Compaction; Context_window_exceeded
  ; Unmatched_tool_calls; Unknown_stop ].

Definition tool_execution_admitted (s : response_stop_class) : bool :=
  match s with
  | Stop_tool_use => true
  | End_turn | Max_tokens | Stop_sequence | Refusal | Content_filter
  | Repetition_truncation | Pause_turn | Compaction | Context_window_exceeded
  | Unmatched_tool_calls | Unknown_stop => false
  end.

(** What ended the stream that a tool call was announced in. [Cut_off] is
    every end without a provider's stop: a stream that broke or contradicted
    itself, another attempt, a cancelled turn, a stopping server. *)
Inductive scope_end : Type :=
| Provider_stopped (reason : response_stop_class)
| Cut_off.

(** Whether a call keeps its row. [ran] is an accepted result. An official
    client runs its tools while its stream is still open, so the end of a
    stream does not say that its calls did not run. A call without a result
    keeps its row only when the stop starts its execution. *)
Definition keeps_tool_row (ran : bool) (how : scope_end) : bool :=
  if ran then true
  else match how with
       | Provider_stopped reason => tool_execution_admitted reason
       | Cut_off => false
       end.

(** The rows left after an end that concerns the rows [ended] names. *)
Definition rows_after {row : Type} (ran ended : row -> bool) (how : scope_end)
    (rows : list row) : list row :=
  filter (fun one => if ended one then keeps_tool_row (ran one) how else true) rows.

(** The rows a request still lacks. [calls] are the calls of its journal with
    the execution each result names, [held] the executions that have a row.
    A second row of one execution would refuse the delivery of both, so an
    execution leaves the list as soon as one row is owed for it. *)
Fixpoint rows_owed {call id : Type} (same : id -> id -> bool) (held : list id)
    (calls : list (call * option id)) : list (call * id) :=
  match calls with
  | [] => []
  | (_, None) :: rest => rows_owed same held rest
  | (one, Some ran) :: rest =>
    if existsb (same ran) held then rows_owed same held rest
    else (one, ran) :: rows_owed same (ran :: held) rest
  end.

Theorem selected_dispatch {A R H : Type}
    (check : H -> A -> pre_hook_decision A R)
    hooks initial (direct : option (A -> R)) tagged :
  execute_dispatch_core check hooks initial (Some (select_handler direct tagged)) =
  (Some (match run_pre_hook_chain check initial hooks with
         | (Some refusal, _) => refusal
         | (None, prepared) =>
           match direct with Some run => run prepared | None => tagged prepared end
         end), Outcome_handled).
Proof.
  unfold execute_dispatch_core, execute_selected. destruct (run_pre_hook_chain _ _ _) as [[r|] prepared];
    destruct direct; reflexivity.
Qed.

(** * 2. Core theorems on extracted functions (Theorems 1-7) *)

Ltac prove_nodup :=
  repeat (constructor; [ simpl; intuition discriminate | ]); constructor.

Theorem enumerations_complete_and_nodup :
  (forall o, In o all_dispatch_outcomes) /\
  NoDup all_dispatch_outcomes /\
  length all_dispatch_outcomes = 2 /\
  (forall s, In s all_tool_surfaces) /\
  NoDup all_tool_surfaces /\
  length all_tool_surfaces = 3 /\
  (forall A R (a : A) (e : R),
     length (sample_pre_hook_decisions a e) = 3 /\
     In Hook_pass (sample_pre_hook_decisions a e) /\
     In (Hook_proceed a) (sample_pre_hook_decisions a e) /\
     In (Hook_reject e) (sample_pre_hook_decisions a e)).
Proof.
  repeat split; try reflexivity.
  - intros []; simpl; tauto.
  - prove_nodup.
  - intros []; simpl; tauto.
  - prove_nodup.
  - simpl; tauto.
  - simpl; tauto.
  - simpl; tauto.
Qed.

Theorem outcome_of_option_exact_iff_and_surjective :
  (forall R (r : option R),
     outcome_of_option r = Outcome_handled <-> exists v, r = Some v) /\
  (forall R (r : option R),
     outcome_of_option r = Outcome_no_handler <-> r = None) /\
  (forall o : dispatch_outcome,
     exists r : option unit, outcome_of_option r = o).
Proof.
  split; [| split].
  - intros R [v |]; simpl; split; intros H.
    + exists v; reflexivity.
    + reflexivity.
    + discriminate.
    + destruct H as [v Hv]; discriminate.
  - intros R [v |]; simpl; split; intros H; try discriminate; reflexivity.
  - intros [].
    + exists (Some tt); reflexivity.
    + exists None; reflexivity.
Qed.

Theorem observer_owner_iff : forall surface,
  (observer_for_surface surface = Keeper_bridge <-> surface = Surface_keeper) /\
  (observer_for_surface surface = Dispatch_here <->
    surface = Surface_internal \/ surface = Surface_mcp).
Proof. intros []; simpl; intuition discriminate. Qed.

Theorem selected_endpoint_refusal {A R H : Type}
    (eval : H -> A -> pre_hook_decision A R) refusal hooks args run :
  execute_selected (Some refusal) eval hooks args run =
    (Some refusal, Outcome_handled).
Proof. reflexivity. Qed.

Theorem selected_no_handler_iff {A R H : Type}
    (eval : H -> A -> pre_hook_decision A R) before hooks args run :
  execute_selected before eval hooks args run = (None, Outcome_no_handler) <->
  before = None /\ exists prepared,
    run_pre_hook_chain eval args hooks = (None, prepared) /\ run prepared = None.
Proof.
  unfold execute_selected. destruct before as [refused|].
  - split; [discriminate|intros [E _]; discriminate].
  - destruct (run_pre_hook_chain eval args hooks) as [[refused|] prepared].
    + split; [discriminate|intros [_ [a [E _]]]; discriminate].
    + split.
      * intros E. inversion E; subst. split; [reflexivity|exists prepared; auto].
      * intros [_ [a [E Missing]]]. inversion E; subst. rewrite Missing. reflexivity.
Qed.

Theorem selected_after_hooks {A R H : Type}
    (eval : H -> A -> pre_hook_decision A R) hooks args run :
  execute_selected None eval hooks args run =
  match run_pre_hook_chain eval args hooks with
  | (Some err, _) => (Some err, Outcome_handled)
  | (None, prepared) => (run prepared, outcome_of_option (run prepared))
  end.
Proof.
  unfold execute_selected.
  destruct (run_pre_hook_chain eval args hooks) as [[refused|] prepared]; reflexivity.
Qed.

Theorem run_pre_hook_chain_app_short_circuit_and_threading :
  forall A R H (eval : H -> A -> pre_hook_decision A R) h1 h2 a0,
    (forall err a_stop,
       run_pre_hook_chain eval a0 h1 = (Some err, a_stop) ->
       run_pre_hook_chain eval a0 (h1 ++ h2) = (Some err, a_stop)) /\
    (forall a_mid,
       run_pre_hook_chain eval a0 h1 = (None, a_mid) ->
       run_pre_hook_chain eval a0 (h1 ++ h2) = run_pre_hook_chain eval a_mid h2).
Proof.
  intros A R H eval h1 h2.
  induction h1 as [| h rest IH]; intros a0; simpl.
  - split.
    + intros err a_stop Hbad; discriminate.
    + intros a_mid Hmid; injection Hmid as Ha; subst a_mid; reflexivity.
  - destruct (eval h a0) as [| next_a | err0] eqn:Hev.
    + exact (IH a0).
    + exact (IH next_a).
    + split.
      * intros err a_stop Hrej; exact Hrej.
      * intros a_mid Hbad; discriminate.
Qed.

Theorem run_pre_hook_chain_reject_prefix_witness_iff :
  forall A R H (eval : H -> A -> pre_hook_decision A R) hooks a0 err a_stop,
    run_pre_hook_chain eval a0 hooks = (Some err, a_stop) <->
    exists prefix reject_hook suffix,
      hooks = prefix ++ reject_hook :: suffix /\
      run_pre_hook_chain eval a0 prefix = (None, a_stop) /\
      eval reject_hook a_stop = Hook_reject err.
Proof.
  intros A R H eval hooks.
  induction hooks as [| h rest IH]; intros a0 err a_stop.
  - simpl; split; [intros Hbad; discriminate | ].
    intros ([| p ps] & rh & suf & Heq & _); discriminate.
  - simpl; split.
    + destruct (eval h a0) as [| next_a | r0] eqn:Hev; intros Hres.
      * destruct (proj1 (IH a0 err a_stop) Hres) as (pref & rh & suf & Hrest & Hpref & Hrh).
        exists (h :: pref), rh, suf.
        split; [simpl; f_equal; exact Hrest | ].
        simpl; rewrite Hev; split; assumption.
      * destruct (proj1 (IH next_a err a_stop) Hres) as (pref & rh & suf & Hrest & Hpref & Hrh).
        exists (h :: pref), rh, suf.
        split; [simpl; f_equal; exact Hrest | ].
        simpl; rewrite Hev; split; assumption.
      * injection Hres as Herr Ha; subst r0 a_stop.
        exists [], h, rest.
        simpl; repeat split; assumption.
    + intros (pref & rh & suf & Heq & Hpref & Hrh).
      destruct pref as [| p ps]; simpl in Heq.
      * injection Heq as Hh Hrest; subst rh suf.
        simpl in Hpref; injection Hpref as Ha; subst a_stop.
        rewrite Hrh; reflexivity.
      * injection Heq as Hp Hrest; subst p rest.
        simpl in Hpref.
        destruct (eval h a0) as [| next_a | r0] eqn:Hev.
        -- apply (proj2 (IH a0 err a_stop)).
           exists ps, rh, suf; repeat split; assumption.
        -- apply (proj2 (IH next_a err a_stop)).
           exists ps, rh, suf; repeat split; assumption.
        -- discriminate Hpref.
Qed.

Theorem run_pre_hook_chain_all_pass_preserves_initial_args :
  forall A R H (eval : H -> A -> pre_hook_decision A R) hooks a0,
    (forall h a, In h hooks -> eval h a = Hook_pass) ->
    run_pre_hook_chain eval a0 hooks = (None, a0).
Proof.
  intros A R H eval hooks.
  induction hooks as [| h rest IH]; intros a0 Hall; simpl.
  - reflexivity.
  - rewrite (Hall h a0 (or_introl eq_refl)).
    apply IH; intros h' a' Hin; apply Hall; right; exact Hin.
Qed.

Theorem execute_dispatch_core_outcome_and_handler_skip_laws :
  forall A R H (eval : H -> A -> pre_hook_decision A R) hooks a0,
    (forall h,
       snd (execute_dispatch_core eval hooks a0 h) =
       outcome_of_option (fst (execute_dispatch_core eval hooks a0 h))) /\
    (forall h,
       execute_dispatch_core eval hooks a0 h = (None, Outcome_no_handler) <->
       ((exists a_final, run_pre_hook_chain eval a0 hooks = (None, a_final)) /\
        h = None)) /\
    (forall err a_stop h1 h2,
       run_pre_hook_chain eval a0 hooks = (Some err, a_stop) ->
       execute_dispatch_core eval hooks a0 h1 = (Some err, Outcome_handled) /\
       execute_dispatch_core eval hooks a0 h1 = execute_dispatch_core eval hooks a0 h2) /\
    (forall a_final f,
       run_pre_hook_chain eval a0 hooks = (None, a_final) ->
       execute_dispatch_core eval hooks a0 (Some f) = (Some (f a_final), Outcome_handled)).
Proof.
  intros A R H eval hooks a0.
  unfold execute_dispatch_core, execute_selected.
  split; [| split; [| split]].
  - intros h; simpl; reflexivity.
  - intros h.
    destruct (run_pre_hook_chain eval a0 hooks) as [[err |] a_cur].
    + simpl; split.
      * intros Hbad; discriminate.
      * intros ([a_final Hbad] & _); discriminate.
    + destruct h as [f |]; simpl; split.
      * intros Hbad; discriminate.
      * intros (_ & Hbad); discriminate.
      * intros _; split; [exists a_cur; reflexivity | reflexivity].
      * intros _; reflexivity.
  - intros err a_stop h1 h2 Hrej.
    rewrite Hrej; simpl; split; reflexivity.
  - intros a_final f Hpass.
    rewrite Hpass; simpl; reflexivity.
Qed.

(** * 3. Proof-only pre-hook dispatch chain (unbounded hook chains, Theorems 8-10)

    Scope boundary: [dhc_step] models the [dispatch_structured] state
    machine where [PreHooksDone] jumps straight to [Dhc_done] on
    [short_circuited = true] (skipping [Dhc_observers]) and assumes a handler
    is registered. It does NOT claim that production
    [Tool_dispatch.dispatch_with_handler] skips observers on [Reject] or lacks
    a [No_handler] branch; production dispatch runs [notify_dispatch_observers]
    on both [Handled] (including pre-hook [Reject]) and [No_handler]
    ([handler = None]), as specified by [execute_dispatch_core] in Section 1
    and [execute_dispatch_core_outcome_and_handler_skip_laws] in Section 2. *)

Inductive dhc_action : Type :=
| Dhc_pass
| Dhc_proceed
| Dhc_reject.

Inductive dhc_phase : Type :=
| Dhc_pre_hooks
| Dhc_handler
| Dhc_observers
| Dhc_done.

Record dhc_state : Type := mk_dhc_state {
  dhc_hook_idx : nat;
  dhc_actions : list dhc_action;
  dhc_args_version : nat;
  dhc_short_circuited : bool;
  dhc_handler_ran : bool;
  dhc_observers_ran : bool;
  dhc_phase_field : dhc_phase
}.

Definition dhc_init (actions : list dhc_action) : dhc_state :=
  mk_dhc_state 0 actions 0 false false false Dhc_pre_hooks.

Inductive dhc_step : dhc_state -> dhc_state -> Prop :=
| Dhc_run_pass : forall s,
    dhc_phase_field s = Dhc_pre_hooks ->
    dhc_short_circuited s = false ->
    nth_error (dhc_actions s) (dhc_hook_idx s) = Some Dhc_pass ->
    dhc_step s
      (mk_dhc_state (S (dhc_hook_idx s)) (dhc_actions s) (dhc_args_version s)
                    false (dhc_handler_ran s) (dhc_observers_ran s) Dhc_pre_hooks)
| Dhc_run_proceed : forall s,
    dhc_phase_field s = Dhc_pre_hooks ->
    dhc_short_circuited s = false ->
    nth_error (dhc_actions s) (dhc_hook_idx s) = Some Dhc_proceed ->
    dhc_step s
      (mk_dhc_state (S (dhc_hook_idx s)) (dhc_actions s) (S (dhc_args_version s))
                    false (dhc_handler_ran s) (dhc_observers_ran s) Dhc_pre_hooks)
| Dhc_run_reject : forall s,
    dhc_phase_field s = Dhc_pre_hooks ->
    dhc_short_circuited s = false ->
    nth_error (dhc_actions s) (dhc_hook_idx s) = Some Dhc_reject ->
    dhc_step s
      (mk_dhc_state (S (dhc_hook_idx s)) (dhc_actions s) (dhc_args_version s)
                    true (dhc_handler_ran s) (dhc_observers_ran s) Dhc_pre_hooks)
| Dhc_pre_hooks_done : forall s,
    dhc_phase_field s = Dhc_pre_hooks ->
    (length (dhc_actions s) <= dhc_hook_idx s \/ dhc_short_circuited s = true) ->
    dhc_step s
      (mk_dhc_state (dhc_hook_idx s) (dhc_actions s) (dhc_args_version s)
                    (dhc_short_circuited s) (dhc_handler_ran s) (dhc_observers_ran s)
                    (if dhc_short_circuited s then Dhc_done else Dhc_handler))
| Dhc_run_handler : forall s,
    dhc_phase_field s = Dhc_handler ->
    dhc_step s
      (mk_dhc_state (dhc_hook_idx s) (dhc_actions s) (dhc_args_version s)
                    (dhc_short_circuited s) true (dhc_observers_ran s) Dhc_observers)
| Dhc_run_observers : forall s,
    dhc_phase_field s = Dhc_observers ->
    dhc_step s
      (mk_dhc_state (dhc_hook_idx s) (dhc_actions s) (dhc_args_version s)
                    (dhc_short_circuited s) (dhc_handler_ran s) true Dhc_done).

Inductive dhc_reachable : dhc_state -> dhc_state -> Prop :=
| Dhc_reach_refl : forall s, dhc_reachable s s
| Dhc_reach_step : forall s1 s2 s3,
    dhc_step s1 s2 ->
    dhc_reachable s2 s3 ->
    dhc_reachable s1 s3.

(** Buggy relation for the pre-hook dispatch chain: [BuggyPreHooksDone] always
    transitions to [Dhc_handler] even when [short_circuited = true]. *)
Inductive dhc_step_buggy : dhc_state -> dhc_state -> Prop :=
| Dhc_buggy_lift : forall s1 s2,
    dhc_step s1 s2 ->
    dhc_step_buggy s1 s2
| Dhc_buggy_pre_hooks_done : forall s,
    dhc_phase_field s = Dhc_pre_hooks ->
    (length (dhc_actions s) <= dhc_hook_idx s \/ dhc_short_circuited s = true) ->
    dhc_step_buggy s
      (mk_dhc_state (dhc_hook_idx s) (dhc_actions s) (dhc_args_version s)
                    (dhc_short_circuited s) (dhc_handler_ran s) (dhc_observers_ran s)
                    Dhc_handler).

Inductive dhc_reachable_buggy : dhc_state -> dhc_state -> Prop :=
| Dhc_buggy_refl : forall s, dhc_reachable_buggy s s
| Dhc_buggy_step : forall s1 s2 s3,
    dhc_step_buggy s1 s2 ->
    dhc_reachable_buggy s2 s3 ->
    dhc_reachable_buggy s1 s3.

Definition dhc_inductive_inv (s : dhc_state) : Prop :=
  match dhc_phase_field s with
  | Dhc_pre_hooks =>
    dhc_handler_ran s = false /\ dhc_observers_ran s = false
  | Dhc_handler =>
    dhc_short_circuited s = false /\
    dhc_handler_ran s = false /\
    dhc_observers_ran s = false
  | Dhc_observers =>
    dhc_short_circuited s = false /\
    dhc_handler_ran s = true /\
    dhc_observers_ran s = false
  | Dhc_done =>
    (dhc_short_circuited s = true ->
     dhc_handler_ran s = false /\ dhc_observers_ran s = false) /\
    (dhc_observers_ran s = true -> dhc_handler_ran s = true) /\
    (dhc_handler_ran s = true -> dhc_short_circuited s = false)
  end.

Lemma dhc_inv_step : forall s1 s2,
  dhc_inductive_inv s1 ->
  dhc_step s1 s2 ->
  dhc_inductive_inv s2.
Proof.
  intros s1 s2 Hinv Hstep.
  destruct Hstep; unfold dhc_inductive_inv in *; rewrite H in Hinv; simpl in *.
  - exact Hinv.
  - exact Hinv.
  - exact Hinv.
  - destruct Hinv as [Hhr Hob].
    destruct (dhc_short_circuited s) eqn:Hsc; simpl.
    + split; [intros _; split; assumption | split].
      * intros Hbad; rewrite Hob in Hbad; discriminate.
      * intros Hbad; rewrite Hhr in Hbad; discriminate.
    + repeat split; assumption.
  - destruct Hinv as [Hsc [_ Hob]].
    repeat split; assumption.
  - destruct Hinv as [Hsc [Hhr _]].
    split; [intros Hbad; rewrite Hsc in Hbad; discriminate | split].
    + intros _; exact Hhr.
    + intros _; exact Hsc.
Qed.

Theorem dispatch_hook_chain_safety_unbounded :
  forall actions s,
    dhc_reachable (dhc_init actions) s ->
    ((dhc_short_circuited s = true /\ dhc_phase_field s = Dhc_done) ->
     dhc_handler_ran s = false) /\
    (dhc_observers_ran s = true -> dhc_handler_ran s = true) /\
    (dhc_handler_ran s = true -> dhc_short_circuited s = false).
Proof.
  intros actions s Hreach.
  assert (Hinv : dhc_inductive_inv s).
  { remember (dhc_init actions) as s0 eqn:Hs0.
    assert (Hinv0 : dhc_inductive_inv s0).
    { subst s0; unfold dhc_inductive_inv, dhc_init; simpl; split; reflexivity. }
    clear Hs0.
    induction Hreach as [x | x y z Hst _ IH]; [exact Hinv0 | exact (IH (dhc_inv_step _ _ Hinv0 Hst))]. }
  destruct (dhc_phase_field s) eqn:Hph; unfold dhc_inductive_inv in Hinv; rewrite Hph in Hinv.
  - destruct Hinv as [Hhr Hob]; split; [intros [_ Hbad]; discriminate | split].
    + intros Hbad; rewrite Hob in Hbad; discriminate.
    + intros Hbad; rewrite Hhr in Hbad; discriminate.
  - destruct Hinv as [Hsc [Hhr Hob]]; split; [intros [_ Hbad]; discriminate | split].
    + intros Hbad; rewrite Hob in Hbad; discriminate.
    + intros Hbad; rewrite Hhr in Hbad; discriminate.
  - destruct Hinv as [Hsc [Hhr Hob]]; split; [intros [_ Hbad]; discriminate | split].
    + intros _; exact Hhr.
    + intros _; exact Hsc.
  - destruct Hinv as [H1 [H2 H3]]; repeat split.
    + intros [Hsc _]; exact (proj1 (H1 Hsc)).
    + exact H2.
    + exact H3.
Qed.

Theorem bug_dispatch_hook_chain_short_circuit_bypass_refuted :
  exists s_bad,
    dhc_reachable_buggy (dhc_init [Dhc_proceed; Dhc_reject]) s_bad /\
    dhc_args_version s_bad = 1 /\
    dhc_short_circuited s_bad = true /\
    dhc_phase_field s_bad = Dhc_done /\
    dhc_handler_ran s_bad = true /\
    dhc_observers_ran s_bad = true.
Proof.
  set (acts := [Dhc_proceed; Dhc_reject]).
  exists (mk_dhc_state 2 acts 1 true true true Dhc_done).
  repeat split; try reflexivity.
  eapply Dhc_buggy_step; [apply Dhc_buggy_lift; apply Dhc_run_proceed; reflexivity |].
  eapply Dhc_buggy_step; [apply Dhc_buggy_lift; apply Dhc_run_reject; reflexivity |].
  eapply Dhc_buggy_step; [apply Dhc_buggy_pre_hooks_done; [reflexivity | right; reflexivity] |].
  eapply Dhc_buggy_step; [apply Dhc_buggy_lift; apply Dhc_run_handler; reflexivity |].
  eapply Dhc_buggy_step; [apply Dhc_buggy_lift; apply Dhc_run_observers; reflexivity |].
  apply Dhc_buggy_refl.
Qed.

Definition eval_dhc_action (act : dhc_action) (ver : nat) : pre_hook_decision nat unit :=
  match act with
  | Dhc_pass => Hook_pass
  | Dhc_proceed => Hook_proceed (S ver)
  | Dhc_reject => Hook_reject tt
  end.

Lemma nth_error_app_right_exact : forall A (pref suf : list A),
  nth_error (pref ++ suf) (length pref) = hd_error suf.
Proof.
  intros A pref suf; induction pref as [| x xs IH]; simpl; [destruct suf; reflexivity | exact IH].
Qed.

Lemma dhc_sim_suffix : forall suf pref ver,
  exists s_end,
    dhc_reachable
      (mk_dhc_state (length pref) (pref ++ suf) ver false false false Dhc_pre_hooks)
      s_end /\
    dhc_phase_field s_end = Dhc_done /\
    match run_pre_hook_chain eval_dhc_action ver suf with
    | (Some _, ver_out) =>
      dhc_short_circuited s_end = true /\
      dhc_args_version s_end = ver_out /\
      dhc_handler_ran s_end = false /\
      dhc_observers_ran s_end = false
    | (None, ver_out) =>
      dhc_short_circuited s_end = false /\
      dhc_args_version s_end = ver_out /\
      dhc_handler_ran s_end = true /\
      dhc_observers_ran s_end = true
    end.
Proof.
  induction suf as [| act rest IH]; intros pref ver; simpl.
  - rewrite app_nil_r.
    exists (mk_dhc_state (length pref) pref ver false true true Dhc_done).
    split.
    + eapply Dhc_reach_step; [apply Dhc_pre_hooks_done; [reflexivity | left; simpl; apply Nat.le_refl] |].
      eapply Dhc_reach_step; [apply Dhc_run_handler; reflexivity |].
      eapply Dhc_reach_step; [apply Dhc_run_observers; reflexivity |].
      apply Dhc_reach_refl.
    + repeat split; reflexivity.
  - assert (Hnth : nth_error (pref ++ act :: rest) (length pref) = Some act).
    { apply nth_error_app_right_exact. }
    assert (Heq_app : (pref ++ [act]) ++ rest = pref ++ act :: rest).
    { rewrite <- app_assoc; reflexivity. }
    assert (Hlen_app : length (pref ++ [act]) = S (length pref)).
    { rewrite length_app; simpl; rewrite Nat.add_1_r; reflexivity. }
    destruct act; simpl.
    + destruct (IH (pref ++ [Dhc_pass]) ver) as [s_end [Hr Hend]].
      rewrite Heq_app, Hlen_app in Hr.
      exists s_end; split; [| exact Hend].
      eapply Dhc_reach_step; [apply Dhc_run_pass; try reflexivity; exact Hnth | exact Hr].
    + destruct (IH (pref ++ [Dhc_proceed]) (S ver)) as [s_end [Hr Hend]].
      rewrite Heq_app, Hlen_app in Hr.
      exists s_end; split; [| exact Hend].
      eapply Dhc_reach_step; [apply Dhc_run_proceed; try reflexivity; exact Hnth | exact Hr].
    + exists (mk_dhc_state (S (length pref)) (pref ++ Dhc_reject :: rest) ver true false false Dhc_done).
      split.
      * eapply Dhc_reach_step; [apply Dhc_run_reject; try reflexivity; exact Hnth |].
        eapply Dhc_reach_step; [apply Dhc_pre_hooks_done; [reflexivity | right; reflexivity] |].
        apply Dhc_reach_refl.
      * repeat split; reflexivity.
Qed.

Lemma dhc_done_stuck : forall s s',
  dhc_phase_field s = Dhc_done ->
  ~ dhc_step s s'.
Proof.
  intros s s' Hd Hst; destruct Hst; rewrite Hd in *; discriminate.
Qed.

Lemma dhc_step_deterministic : forall s s1 s2,
  dhc_step s s1 ->
  dhc_step s s2 ->
  s1 = s2.
Proof.
  intros s s1 s2 H1 H2.
  destruct H1; destruct H2;
    try (rewrite H in H2; discriminate);
    try (rewrite H in H0; discriminate);
    try (rewrite H in H1; discriminate);
    try reflexivity.
  - rewrite H1 in H4; discriminate.
  - rewrite H1 in H4; discriminate.
  - destruct H3 as [Hle | Hsc].
    + apply (proj2 (nth_error_None (dhc_actions s) (dhc_hook_idx s))) in Hle.
      rewrite H1 in Hle; discriminate.
    + rewrite H0 in Hsc; discriminate.
  - rewrite H1 in H4; discriminate.
  - rewrite H1 in H4; discriminate.
  - destruct H3 as [Hle | Hsc].
    + apply (proj2 (nth_error_None (dhc_actions s) (dhc_hook_idx s))) in Hle.
      rewrite H1 in Hle; discriminate.
    + rewrite H0 in Hsc; discriminate.
  - rewrite H1 in H4; discriminate.
  - rewrite H1 in H4; discriminate.
  - destruct H3 as [Hle | Hsc].
    + apply (proj2 (nth_error_None (dhc_actions s) (dhc_hook_idx s))) in Hle.
      rewrite H1 in Hle; discriminate.
    + rewrite H0 in Hsc; discriminate.
  - destruct H0 as [Hle | Hsc].
    + apply (proj2 (nth_error_None (dhc_actions s) (dhc_hook_idx s))) in Hle.
      rewrite H3 in Hle; discriminate.
    + rewrite H2 in Hsc; discriminate.
  - destruct H0 as [Hle | Hsc].
    + apply (proj2 (nth_error_None (dhc_actions s) (dhc_hook_idx s))) in Hle.
      rewrite H3 in Hle; discriminate.
    + rewrite H2 in Hsc; discriminate.
  - destruct H0 as [Hle | Hsc].
    + apply (proj2 (nth_error_None (dhc_actions s) (dhc_hook_idx s))) in Hle.
      rewrite H3 in Hle; discriminate.
    + rewrite H2 in Hsc; discriminate.
Qed.

Lemma dhc_reach_done_unique : forall s s1 s2,
  dhc_reachable s s1 ->
  dhc_reachable s s2 ->
  dhc_phase_field s1 = Dhc_done ->
  dhc_phase_field s2 = Dhc_done ->
  s1 = s2.
Proof.
  intros s s1 s2 Hr1; revert s2.
  induction Hr1 as [x | x y z Hxy Hyz IH]; intros s2 Hr2 Hd1 Hd2.
  - destruct Hr2 as [| x' y' z' Hxy' _];
      [reflexivity | exfalso; exact (dhc_done_stuck _ _ Hd1 Hxy')].
  - destruct Hr2 as [| x' y' z' Hxy' Hyz'];
      [exfalso; exact (dhc_done_stuck _ _ Hd2 Hxy) |].
    assert (Heq : y = y') by exact (dhc_step_deterministic _ _ _ Hxy Hxy').
    subst y'; exact (IH z' Hyz' Hd1 Hd2).
Qed.

Definition dhc_matches_chain (actions : list dhc_action) (s_end : dhc_state) : Prop :=
  match run_pre_hook_chain eval_dhc_action 0 actions with
  | (Some _, ver_out) =>
    dhc_short_circuited s_end = true /\
    dhc_args_version s_end = ver_out /\
    dhc_handler_ran s_end = false /\
    dhc_observers_ran s_end = false
  | (None, ver_out) =>
    dhc_short_circuited s_end = false /\
    dhc_args_version s_end = ver_out /\
    dhc_handler_ran s_end = true /\
    dhc_observers_ran s_end = true
  end.

Theorem dhc_refines_run_pre_hook_chain :
  forall actions,
    (exists s_end,
       dhc_reachable (dhc_init actions) s_end /\
       dhc_phase_field s_end = Dhc_done /\
       dhc_matches_chain actions s_end) /\
    (forall s_end,
       dhc_reachable (dhc_init actions) s_end ->
       dhc_phase_field s_end = Dhc_done ->
       dhc_matches_chain actions s_end).
Proof.
  intros actions.
  destruct (dhc_sim_suffix actions [] 0) as [s_w [Hrw [Hdw Hmw]]].
  split.
  - exists s_w; exact (conj Hrw (conj Hdw Hmw)).
  - intros s_end Hre Hde.
    rewrite (dhc_reach_done_unique _ _ _ Hre Hrw Hde Hdw).
    exact Hmw.
Qed.

(** * 4. Proof-only continuation correlation model (unbounded IDs, Theorems 11-13) *)

Inductive cc_phase : Type :=
| Cc_idle
| Cc_resumed
| Cc_requested
| Cc_decided
| Cc_executed
| Cc_done.

Record cc_state : Type := mk_cc_state {
  cc_phase_field : cc_phase;
  cc_origin_lane : nat;
  cc_active_lane : nat;
  cc_origin_channel : nat;
  cc_active_channel : nat;
  cc_presented_op : option nat;
  cc_decided_req : option nat;
  cc_executed_req : option nat
}.

Definition cc_init (lane chan : nat) : cc_state :=
  mk_cc_state Cc_idle lane lane chan chan None None None.

Inductive cc_step : cc_state -> cc_state -> Prop :=
| Cc_resume : forall s,
    cc_phase_field s = Cc_idle ->
    cc_step s
      (mk_cc_state Cc_resumed
                   (cc_origin_lane s) (cc_origin_lane s)
                   (cc_origin_channel s) (cc_origin_channel s)
                   None None None)
| Cc_present_op : forall s op,
    cc_phase_field s = Cc_resumed ->
    cc_step s
      (mk_cc_state Cc_requested
                   (cc_origin_lane s) (cc_active_lane s)
                   (cc_origin_channel s) (cc_active_channel s)
                   (Some op) (cc_decided_req s) (cc_executed_req s))
| Cc_decide_op : forall s op,
    cc_phase_field s = Cc_requested ->
    cc_presented_op s = Some op ->
    cc_step s
      (mk_cc_state Cc_decided
                   (cc_origin_lane s) (cc_active_lane s)
                   (cc_origin_channel s) (cc_active_channel s)
                   (Some op) (Some op) (cc_executed_req s))
| Cc_execute_op : forall s op,
    cc_phase_field s = Cc_decided ->
    cc_presented_op s = Some op ->
    cc_decided_req s = Some op ->
    cc_step s
      (mk_cc_state Cc_executed
                   (cc_origin_lane s) (cc_active_lane s)
                   (cc_origin_channel s) (cc_active_channel s)
                   (Some op) (Some op) (Some op))
| Cc_finish : forall s,
    (cc_phase_field s = Cc_resumed \/
     cc_phase_field s = Cc_requested \/
     cc_phase_field s = Cc_decided \/
     cc_phase_field s = Cc_executed) ->
    cc_step s
      (mk_cc_state Cc_done
                   (cc_origin_lane s) (cc_active_lane s)
                   (cc_origin_channel s) (cc_active_channel s)
                   (cc_presented_op s) (cc_decided_req s) (cc_executed_req s))
| Cc_reset : forall s,
    cc_phase_field s = Cc_done ->
    cc_step s
      (mk_cc_state Cc_idle
                   (cc_origin_lane s) (cc_origin_lane s)
                   (cc_origin_channel s) (cc_origin_channel s)
                   None None None).

Inductive cc_reachable : cc_state -> cc_state -> Prop :=
| Cc_reach_refl : forall s, cc_reachable s s
| Cc_reach_step : forall s1 s2 s3,
    cc_step s1 s2 ->
    cc_reachable s2 s3 ->
    cc_reachable s1 s3.

Definition cc_preserves_correlation (s : cc_state) : Prop :=
  cc_active_lane s = cc_origin_lane s /\
  cc_active_channel s = cc_origin_channel s.

Definition cc_never_authorizes_operation (s : cc_state) : Prop :=
  cc_executed_req s = None \/
  (cc_executed_req s = cc_presented_op s /\
   cc_decided_req s = cc_presented_op s /\
   cc_presented_op s <> None).

Inductive cc_buggy_step : cc_state -> cc_state -> Prop :=
| Cc_bug_wrong_correlation : forall s wrong_lane wrong_chan,
    cc_phase_field s = Cc_idle ->
    (wrong_lane <> cc_origin_lane s \/ wrong_chan <> cc_origin_channel s) ->
    cc_buggy_step s
      (mk_cc_state Cc_resumed
                   (cc_origin_lane s) wrong_lane
                   (cc_origin_channel s) wrong_chan
                   None None None)
| Cc_bug_execute_from_provenance : forall s op eff,
    cc_phase_field s = Cc_resumed ->
    cc_buggy_step s
      (mk_cc_state Cc_executed
                   (cc_origin_lane s) (cc_active_lane s)
                   (cc_origin_channel s) (cc_active_channel s)
                   (Some op) None (Some eff)).

Definition cc_inductive_inv (lane0 chan0 : nat) (s : cc_state) : Prop :=
  cc_origin_lane s = lane0 /\
  cc_origin_channel s = chan0 /\
  cc_active_lane s = lane0 /\
  cc_active_channel s = chan0 /\
  match cc_phase_field s with
  | Cc_idle =>
    cc_presented_op s = None /\ cc_decided_req s = None /\ cc_executed_req s = None
  | Cc_resumed =>
    cc_presented_op s = None /\ cc_decided_req s = None /\ cc_executed_req s = None
  | Cc_requested =>
    cc_presented_op s <> None /\ cc_decided_req s = None /\ cc_executed_req s = None
  | Cc_decided =>
    cc_presented_op s <> None /\
    cc_decided_req s = cc_presented_op s /\
    cc_executed_req s = None
  | Cc_executed =>
    cc_presented_op s <> None /\
    cc_decided_req s = cc_presented_op s /\
    cc_executed_req s = cc_presented_op s
  | Cc_done =>
    (cc_decided_req s <> None -> cc_decided_req s = cc_presented_op s /\ cc_presented_op s <> None) /\
    cc_never_authorizes_operation s
  end.

Lemma cc_inv_step : forall lane0 chan0 s1 s2,
  cc_inductive_inv lane0 chan0 s1 ->
  cc_step s1 s2 ->
  cc_inductive_inv lane0 chan0 s2.
Proof.
  intros lane0 chan0 s1 s2 [Hol [Hoc [Hal [Hac Hph]]]] Hstep.
  destruct Hstep; unfold cc_inductive_inv, cc_never_authorizes_operation in *; simpl in *.
  - split; [exact Hol | split; [exact Hoc | split; [exact Hol | split; [exact Hoc | repeat split; reflexivity]]]].
  - rewrite H in Hph; destruct Hph as [_ [Hdec Hex]].
    split; [exact Hol | split; [exact Hoc | split; [exact Hal | split; [exact Hac | ]]]].
    split; [intros Hbad; discriminate Hbad | split; assumption].
  - rewrite H in Hph; destruct Hph as [_ [_ Hex]].
    split; [exact Hol | split; [exact Hoc | split; [exact Hal | split; [exact Hac | ]]]].
    split; [intros Hbad; discriminate Hbad | split; [reflexivity | exact Hex]].
  - split; [exact Hol | split; [exact Hoc | split; [exact Hal | split; [exact Hac | ]]]].
    split; [intros Hbad; discriminate Hbad | split; reflexivity].
  - split; [exact Hol | split; [exact Hoc | split; [exact Hal | split; [exact Hac | ]]]].
    destruct H as [Hp | [Hp | [Hp | Hp]]]; rewrite Hp in Hph;
      destruct Hph as [Hp1 [Hp2 Hp3]].
    + split; [intros Hbad; exfalso; apply Hbad; exact Hp2 | left; exact Hp3].
    + split; [intros Hbad; exfalso; apply Hbad; exact Hp2 | left; exact Hp3].
    + split; [intros _; split; [exact Hp2 | exact Hp1] | left; exact Hp3].
    + split; [intros _; split; [exact Hp2 | exact Hp1] | right; repeat split; assumption].
  - split; [exact Hol | split; [exact Hoc | split; [exact Hol | split; [exact Hoc | repeat split; reflexivity]]]].
Qed.

Theorem continuation_correlation_safety_unbounded :
  forall lane0 chan0 s,
    cc_reachable (cc_init lane0 chan0) s ->
    cc_origin_lane s = lane0 /\
    cc_origin_channel s = chan0 /\
    cc_preserves_correlation s /\
    cc_never_authorizes_operation s /\
    (cc_decided_req s <> None -> cc_decided_req s = cc_presented_op s).
Proof.
  intros lane0 chan0 s Hreach.
  assert (Hinv : cc_inductive_inv lane0 chan0 s).
  { remember (cc_init lane0 chan0) as s0 eqn:Hs0.
    assert (Hinv0 : cc_inductive_inv lane0 chan0 s0).
    { subst s0; unfold cc_inductive_inv, cc_init; simpl; repeat split; reflexivity. }
    clear Hs0.
    induction Hreach as [x | x y z Hst _ IH]; [exact Hinv0 | exact (IH (cc_inv_step _ _ _ _ Hinv0 Hst))]. }
  destruct Hinv as [Hol [Hoc [Hal [Hac Hph]]]].
  repeat split.
  - exact Hol.
  - exact Hoc.
  - rewrite Hal, Hol; reflexivity.
  - rewrite Hac, Hoc; reflexivity.
  - destruct (cc_phase_field s); unfold cc_never_authorizes_operation in *;
      try (destruct Hph as [_ [_ Hex]]; left; exact Hex);
      try (destruct Hph as [Hp [Hd He]]; right; repeat split; assumption);
      exact (proj2 Hph).
  - intros Hne.
    destruct (cc_phase_field s);
      try (destruct Hph as [_ [Hd _]]; exfalso; apply Hne; exact Hd);
      try (destruct Hph as [_ [Hd _]]; exact Hd).
    exact (proj1 (proj1 Hph Hne)).
Qed.

Theorem bug_continuation_correlation_and_decision_bypass_refuted :
  (forall lane0 chan0 wrong_lane wrong_chan,
     (wrong_lane <> lane0 \/ wrong_chan <> chan0) ->
     exists s_bad,
       cc_buggy_step (cc_init lane0 chan0) s_bad /\
       ~ cc_preserves_correlation s_bad) /\
  (forall lane0 chan0 (op eff : nat),
     exists s_resumed s_bad,
       cc_reachable (cc_init lane0 chan0) s_resumed /\
       cc_buggy_step s_resumed s_bad /\
       ~ cc_never_authorizes_operation s_bad).
Proof.
  split.
  - intros lane0 chan0 wl wc Hdiff.
    exists (mk_cc_state Cc_resumed lane0 wl chan0 wc None None None).
    split.
    + apply Cc_bug_wrong_correlation; [reflexivity | exact Hdiff].
    + unfold cc_preserves_correlation; simpl; intros [Hl Hc].
      destruct Hdiff as [Hnl | Hnc]; [apply Hnl; exact Hl | apply Hnc; exact Hc].
  - intros lane0 chan0 op eff.
    set (s_res := mk_cc_state Cc_resumed lane0 lane0 chan0 chan0 None None None).
    set (s_bad := mk_cc_state Cc_executed lane0 lane0 chan0 chan0 (Some op) None (Some eff)).
    exists s_res, s_bad.
    split; [| split].
    + eapply Cc_reach_step; [apply Cc_resume; reflexivity | apply Cc_reach_refl].
    + apply Cc_bug_execute_from_provenance; reflexivity.
    + unfold cc_never_authorizes_operation; simpl.
      intros [Hnone | [_ [Hdec _]]]; discriminate.
Qed.

Theorem continuation_correlation_cycle_liveness :
  forall lane0 chan0 (op : nat),
    exists s_exec,
      cc_reachable (cc_init lane0 chan0) s_exec /\
      cc_phase_field s_exec = Cc_executed /\
      cc_executed_req s_exec = Some op /\
      cc_reachable s_exec (cc_init lane0 chan0).
Proof.
  intros lane0 chan0 op.
  set (s_exec := mk_cc_state Cc_executed lane0 lane0 chan0 chan0 (Some op) (Some op) (Some op)).
  exists s_exec.
  repeat split; try reflexivity.
  - eapply Cc_reach_step; [apply Cc_resume; reflexivity |].
    eapply Cc_reach_step; [apply (Cc_present_op _ op); reflexivity |].
    eapply Cc_reach_step; [apply (Cc_decide_op _ op); reflexivity |].
    eapply Cc_reach_step; [apply (Cc_execute_op _ op); reflexivity |].
    apply Cc_reach_refl.
  - eapply Cc_reach_step; [apply Cc_finish; right; right; right; reflexivity |].
    eapply Cc_reach_step; [apply Cc_reset; reflexivity |].
    apply Cc_reach_refl.
Qed.

(** * 5. Proof-only turn-evidence chain model (unbounded turns, Theorems 14-15) *)

Definition tec_set_true (f : nat -> bool) (t : nat) (x : nat) : bool :=
  if Nat.eqb x t then true else f x.

Record tec_state : Type := mk_tec_state {
  tec_next_turn : nat;
  tec_started : nat -> bool;
  tec_checkpoint : nat -> bool;
  tec_tool_log : nat -> bool;
  tec_raw_trace : nat -> bool;
  tec_exec_receipt : nat -> bool;
  tec_runtime_lens : nat -> bool;
  tec_terminal : nat -> bool
}.

Definition tec_init : tec_state :=
  mk_tec_state 0
    (fun _ => false) (fun _ => false) (fun _ => false)
    (fun _ => false) (fun _ => false) (fun _ => false) (fun _ => false).

Definition tec_chain_complete (s : tec_state) (t : nat) : Prop :=
  tec_checkpoint s t = true /\
  tec_tool_log s t = true /\
  tec_raw_trace s t = true /\
  tec_exec_receipt s t = true /\
  tec_runtime_lens s t = true.

Inductive tec_step : tec_state -> tec_state -> Prop :=
| Tec_start_turn : forall s,
    tec_step s
      (mk_tec_state (S (tec_next_turn s))
        (tec_set_true (tec_started s) (tec_next_turn s))
        (tec_checkpoint s) (tec_tool_log s) (tec_raw_trace s)
        (tec_exec_receipt s) (tec_runtime_lens s) (tec_terminal s))
| Tec_observe_checkpoint : forall s t,
    tec_started s t = true ->
    tec_checkpoint s t = false ->
    tec_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_set_true (tec_checkpoint s) t)
        (tec_tool_log s) (tec_raw_trace s)
        (tec_exec_receipt s) (tec_runtime_lens s) (tec_terminal s))
| Tec_observe_tool_log : forall s t,
    tec_started s t = true ->
    tec_tool_log s t = false ->
    tec_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s)
        (tec_set_true (tec_tool_log s) t)
        (tec_raw_trace s) (tec_exec_receipt s) (tec_runtime_lens s) (tec_terminal s))
| Tec_observe_raw_trace : forall s t,
    tec_started s t = true ->
    tec_raw_trace s t = false ->
    tec_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s) (tec_tool_log s)
        (tec_set_true (tec_raw_trace s) t)
        (tec_exec_receipt s) (tec_runtime_lens s) (tec_terminal s))
| Tec_append_receipt : forall s t,
    tec_started s t = true ->
    tec_exec_receipt s t = false ->
    tec_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s) (tec_tool_log s) (tec_raw_trace s)
        (tec_set_true (tec_exec_receipt s) t)
        (tec_runtime_lens s) (tec_terminal s))
| Tec_publish_lens : forall s t,
    tec_started s t = true ->
    tec_runtime_lens s t = false ->
    tec_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s) (tec_tool_log s) (tec_raw_trace s) (tec_exec_receipt s)
        (tec_set_true (tec_runtime_lens s) t)
        (tec_terminal s))
| Tec_mark_terminal : forall s t,
    tec_started s t = true ->
    tec_terminal s t = false ->
    tec_chain_complete s t ->
    tec_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s) (tec_tool_log s) (tec_raw_trace s)
        (tec_exec_receipt s) (tec_runtime_lens s)
        (tec_set_true (tec_terminal s) t))
| Tec_stutter_done : forall s,
    tec_step s s.

Inductive tec_reachable : tec_state -> tec_state -> Prop :=
| Tec_reach_refl : forall s, tec_reachable s s
| Tec_reach_step : forall s1 s2 s3,
    tec_step s1 s2 ->
    tec_reachable s2 s3 ->
    tec_reachable s1 s3.

Inductive tec_buggy_step : tec_state -> tec_state -> Prop :=
| Tec_terminal_without_receipt : forall s t,
    tec_started s t = true ->
    tec_terminal s t = false ->
    tec_checkpoint s t = true ->
    tec_tool_log s t = true ->
    tec_raw_trace s t = true ->
    tec_runtime_lens s t = true ->
    tec_exec_receipt s t = false ->
    tec_buggy_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s) (tec_tool_log s) (tec_raw_trace s)
        (tec_exec_receipt s) (tec_runtime_lens s)
        (tec_set_true (tec_terminal s) t))
| Tec_terminal_without_checkpoint : forall s t,
    tec_started s t = true ->
    tec_terminal s t = false ->
    tec_checkpoint s t = false ->
    tec_tool_log s t = true ->
    tec_raw_trace s t = true ->
    tec_exec_receipt s t = true ->
    tec_runtime_lens s t = true ->
    tec_buggy_step s
      (mk_tec_state (tec_next_turn s) (tec_started s)
        (tec_checkpoint s) (tec_tool_log s) (tec_raw_trace s)
        (tec_exec_receipt s) (tec_runtime_lens s)
        (tec_set_true (tec_terminal s) t)).

Definition tec_inv (s : tec_state) : Prop :=
  forall t,
    (tec_terminal s t = true -> tec_chain_complete s t) /\
    (tec_checkpoint s t = true -> tec_started s t = true) /\
    (tec_tool_log s t = true -> tec_started s t = true) /\
    (tec_raw_trace s t = true -> tec_started s t = true) /\
    (tec_exec_receipt s t = true -> tec_started s t = true) /\
    (tec_runtime_lens s t = true -> tec_started s t = true) /\
    (tec_terminal s t = true -> tec_started s t = true) /\
    (tec_started s t = true -> t < tec_next_turn s).

Lemma tec_set_true_mono : forall f x y,
  f y = true -> tec_set_true f x y = true.
Proof.
  intros f x y Hy; unfold tec_set_true; destruct (Nat.eqb y x); [reflexivity | exact Hy].
Qed.

Lemma tec_chain_complete_mono : forall s1 s2 t,
  tec_chain_complete s1 t ->
  (forall u, tec_checkpoint s1 u = true -> tec_checkpoint s2 u = true) ->
  (forall u, tec_tool_log s1 u = true -> tec_tool_log s2 u = true) ->
  (forall u, tec_raw_trace s1 u = true -> tec_raw_trace s2 u = true) ->
  (forall u, tec_exec_receipt s1 u = true -> tec_exec_receipt s2 u = true) ->
  (forall u, tec_runtime_lens s1 u = true -> tec_runtime_lens s2 u = true) ->
  tec_chain_complete s2 t.
Proof.
  intros s1 s2 t [Hc [Ht [Hr [He Hl]]]] Fc Ft Fr Fe Fl.
  repeat split; auto.
Qed.

Ltac split8 :=
  split; [| split; [| split; [| split; [| split; [| split; [| split]]]]]].

Lemma tec_inv_step : forall s1 s2,
  tec_inv s1 ->
  tec_step s1 s2 ->
  tec_inv s2.
Proof.
  intros s1 s2 Hinv Hstep t0.
  destruct (Hinv t0) as [Hterm [Hcp [Htl [Hrt [Her [Hrl [Hts Hlt]]]]]]].
  destruct Hstep;
    try exact (conj Hterm (conj Hcp (conj Htl (conj Hrt (conj Her (conj Hrl (conj Hts Hlt))))))).
  - (* Tec_start_turn *)
    split8; unfold tec_chain_complete in *; simpl.
    + exact Hterm.
    + intros H; apply tec_set_true_mono; exact (Hcp H).
    + intros H; apply tec_set_true_mono; exact (Htl H).
    + intros H; apply tec_set_true_mono; exact (Hrt H).
    + intros H; apply tec_set_true_mono; exact (Her H).
    + intros H; apply tec_set_true_mono; exact (Hrl H).
    + intros H; apply tec_set_true_mono; exact (Hts H).
    + unfold tec_set_true; destruct (Nat.eqb t0 (tec_next_turn s)) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; apply Nat.lt_succ_diag_r.
      * intros Hs; apply Nat.lt_lt_succ_r; exact (Hlt Hs).
  - (* Tec_observe_checkpoint *)
    split8; simpl; try assumption.
    + intros Ht; eapply tec_chain_complete_mono; [exact (Hterm Ht) | | | | |]; simpl; intros u Hu;
        try exact Hu; apply tec_set_true_mono; exact Hu.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H.
      * exact Hcp.
  - (* Tec_observe_tool_log *)
    split8; simpl; try assumption.
    + intros Ht; eapply tec_chain_complete_mono; [exact (Hterm Ht) | | | | |]; simpl; intros u Hu;
        try exact Hu; apply tec_set_true_mono; exact Hu.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H.
      * exact Htl.
  - (* Tec_observe_raw_trace *)
    split8; simpl; try assumption.
    + intros Ht; eapply tec_chain_complete_mono; [exact (Hterm Ht) | | | | |]; simpl; intros u Hu;
        try exact Hu; apply tec_set_true_mono; exact Hu.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H.
      * exact Hrt.
  - (* Tec_append_receipt *)
    split8; simpl; try assumption.
    + intros Ht; eapply tec_chain_complete_mono; [exact (Hterm Ht) | | | | |]; simpl; intros u Hu;
        try exact Hu; apply tec_set_true_mono; exact Hu.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H.
      * exact Her.
  - (* Tec_publish_lens *)
    split8; simpl; try assumption.
    + intros Ht; eapply tec_chain_complete_mono; [exact (Hterm Ht) | | | | |]; simpl; intros u Hu;
        try exact Hu; apply tec_set_true_mono; exact Hu.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H.
      * exact Hrl.
  - (* Tec_mark_terminal *)
    split8; simpl; try assumption.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H1.
      * exact Hterm.
    + unfold tec_set_true; destruct (Nat.eqb t0 t) eqn:Heq.
      * apply Nat.eqb_eq in Heq; subst t0; intros _; exact H.
      * exact Hts.
Qed.

Theorem turn_evidence_chain_safety_unbounded :
  forall s t,
    tec_reachable tec_init s ->
    (tec_terminal s t = true -> tec_chain_complete s t) /\
    (tec_terminal s t = true -> tec_runtime_lens s t = true) /\
    (tec_checkpoint s t = true -> tec_started s t = true) /\
    (tec_tool_log s t = true -> tec_started s t = true) /\
    (tec_raw_trace s t = true -> tec_started s t = true) /\
    (tec_exec_receipt s t = true -> tec_started s t = true) /\
    (tec_runtime_lens s t = true -> tec_started s t = true) /\
    (tec_terminal s t = true -> tec_started s t = true) /\
    (tec_started s t = true -> t < tec_next_turn s).
Proof.
  intros s t Hreach.
  assert (Hinv : tec_inv s).
  { remember tec_init as s0 eqn:Hs0.
    assert (Hinv0 : tec_inv s0).
    { subst s0; intros u; unfold tec_init; split8; simpl; intros Hbad; discriminate. }
    clear Hs0.
    induction Hreach as [x | x y z Hst _ IH]; [exact Hinv0 | exact (IH (tec_inv_step _ _ Hinv0 Hst))]. }
  destruct (Hinv t) as [Hterm [Hcp [Htl [Hrt [Her [Hrl [Hts Hlt]]]]]]].
  split; [exact Hterm |].
  split; [intros Ht; destruct (Hterm Ht) as [_ [_ [_ [_ Hlens]]]]; exact Hlens |].
  exact (conj Hcp (conj Htl (conj Hrt (conj Her (conj Hrl (conj Hts Hlt)))))).
Qed.

Theorem bug_turn_evidence_missing_leg_refuted :
  (exists s_pre s_bad,
     tec_reachable tec_init s_pre /\
     tec_buggy_step s_pre s_bad /\
     tec_terminal s_bad 0 = true /\
     ~ tec_chain_complete s_bad 0) /\
  (exists s_pre2 s_bad2,
     tec_reachable tec_init s_pre2 /\
     tec_buggy_step s_pre2 s_bad2 /\
     tec_checkpoint s_bad2 0 = false /\
     tec_terminal s_bad2 0 = true /\
     ~ tec_chain_complete s_bad2 0).
Proof.
  split.
  - set (f1 := tec_set_true (fun _ => false) 0).
    set (s_pre := mk_tec_state 1 f1 f1 f1 f1 (fun _ => false) f1 (fun _ => false)).
    set (s_bad := mk_tec_state 1 f1 f1 f1 f1 (fun _ => false) f1 f1).
    exists s_pre, s_bad.
    split; [| split; [| split]].
    + eapply Tec_reach_step; [apply Tec_start_turn |].
      eapply Tec_reach_step; [apply (Tec_observe_checkpoint _ 0); reflexivity |].
      eapply Tec_reach_step; [apply (Tec_observe_tool_log _ 0); reflexivity |].
      eapply Tec_reach_step; [apply (Tec_observe_raw_trace _ 0); reflexivity |].
      eapply Tec_reach_step; [apply (Tec_publish_lens _ 0); reflexivity |].
      apply Tec_reach_refl.
    + apply (Tec_terminal_without_receipt s_pre 0); reflexivity.
    + reflexivity.
    + intros [_ [_ [_ [Hrec _]]]]; simpl in Hrec; discriminate.
  - set (f1 := tec_set_true (fun _ => false) 0).
    set (s_pre2 := mk_tec_state 1 f1 (fun _ => false) f1 f1 f1 f1 (fun _ => false)).
    set (s_bad2 := mk_tec_state 1 f1 (fun _ => false) f1 f1 f1 f1 f1).
    exists s_pre2, s_bad2.
    split; [| split; [| split; [| split]]].
    + eapply Tec_reach_step; [apply Tec_start_turn |].
      eapply Tec_reach_step; [apply (Tec_observe_tool_log _ 0); reflexivity |].
      eapply Tec_reach_step; [apply (Tec_observe_raw_trace _ 0); reflexivity |].
      eapply Tec_reach_step; [apply (Tec_append_receipt _ 0); reflexivity |].
      eapply Tec_reach_step; [apply (Tec_publish_lens _ 0); reflexivity |].
      apply Tec_reach_refl.
    + apply (Tec_terminal_without_checkpoint s_pre2 0); reflexivity.
    + reflexivity.
    + reflexivity.
    + intros [Hcp _]; simpl in Hcp; discriminate.
Qed.

Theorem response_stop_enumeration_complete_and_nodup :
  (forall s, In s all_response_stop_classes) /\
  NoDup all_response_stop_classes /\
  length all_response_stop_classes = 12.
Proof.
  split; [| split].
  - intros []; simpl; tauto.
  - prove_nodup.
  - reflexivity.
Qed.

Theorem tool_execution_admitted_iff_stop_tool_use :
  forall s, tool_execution_admitted s = true <-> s = Stop_tool_use.
Proof.
  intros []; simpl; split; intro H; try discriminate; reflexivity.
Qed.

Theorem non_tool_stop_cannot_execute :
  forall s, s <> Stop_tool_use -> tool_execution_admitted s = false.
Proof.
  intros [] H; simpl; try reflexivity; contradiction.
Qed.

(** * Rows of tool calls *)

(** An end takes exactly the rows it concerns whose call never ran, and only
    when it does not start their execution. Every other row stays. *)
Theorem only_a_call_that_never_ran_loses_its_row :
  forall (row : Type) (ran ended : row -> bool) how rows one,
    In one rows ->
    (~ In one (rows_after ran ended how rows) <->
     ended one = true /\ ran one = false /\ how <> Provider_stopped Stop_tool_use).
Proof.
  intros row ran ended how rows one Here. unfold rows_after. rewrite filter_In.
  destruct (ended one), (ran one); simpl; split; intro H.
  - exfalso. apply H. auto.
  - destruct H as [_ [H _]]. discriminate.
  - repeat split. intros ->. apply H. auto.
  - destruct H as [_ [_ Other]]. intros [_ Kept].
    destruct how as [reason|]; [|discriminate].
    apply Other. simpl in Kept. apply tool_execution_admitted_iff_stop_tool_use in Kept.
    now subst.
  - exfalso. apply H. auto.
  - destruct H as [H _]. discriminate.
  - exfalso. apply H. auto.
  - destruct H as [H _]. discriminate.
Qed.

Module ToolRows.
Section Turn.
Context {occ id : Type}.
Variable same_occ : occ -> occ -> bool.
Variable same_id : id -> id -> bool.
Hypothesis same_occ_spec : forall a b, same_occ a b = true <-> a = b.
Hypothesis same_id_spec : forall a b, same_id a b = true <-> a = b.

(** [Opened] announces a call in the stream. [Result] offers a result for it:
    the turn accepts it when the call is known, has none yet, and the
    execution belongs to no other call. [Ended] ends any set of rows in any
    way: a stop reason, a broken stream, a conflict on one call, another
    attempt or a stop of the server. *)
Inductive event : Type :=
| Opened (one : occ)
| Result (one : occ) (ran : id)
| Ended (which : occ * option id -> bool) (how : scope_end).

(** [rows] is the memory of the running turn. [journal] is written as the turn
    goes on and no end takes anything out of it. [accepted] lists the results
    the turn accepted, in the order they finished. *)
Record turn : Type := Turn
  { rows : list (occ * option id)
  ; journal : list (occ * option id)
  ; accepted : list (occ * id)
  }.

Definition started : turn := Turn [] [] [].

Definition has_run (row : occ * option id) : bool :=
  match snd row with Some _ => true | None => false end.

Definition join (one : occ) (ran : id) (row : occ * option id) : occ * option id :=
  if same_occ (fst row) one then (fst row, Some ran) else row.

Definition known (one : occ) (table : list (occ * option id)) : bool :=
  existsb (fun row => same_occ (fst row) one) table.

Definition waits (one : occ) (table : list (occ * option id)) : bool :=
  existsb (fun row => same_occ (fst row) one && negb (has_run row)) table.

(** [ran] is what the turn tells [rows_after] about a row. *)
Definition step (ran : occ * option id -> bool) (now : turn) (next : event) : turn :=
  match next with
  | Opened one =>
    if known one (journal now) then now
    else Turn (rows now ++ [(one, None)]) (journal now ++ [(one, None)]) (accepted now)
  | Result one execution =>
    if waits one (rows now)
       && negb (existsb (fun row => same_id (snd row) execution) (accepted now))
    then Turn (map (join one execution) (rows now)) (map (join one execution) (journal now))
              (accepted now ++ [(one, execution)])
    else now
  | Ended which how => Turn (rows_after ran which how (rows now)) (journal now) (accepted now)
  end.

Definition run (ran : occ * option id -> bool) (events : list event) : turn :=
  fold_left (step ran) events started.

Definition executed (table : list (occ * option id)) : list (occ * id) :=
  flat_map (fun row => match snd row with Some ran => [(fst row, ran)] | None => [] end) table.

Lemma executed_app left right : executed (left ++ right) = executed left ++ executed right.
Proof. apply flat_map_app. Qed.

Lemma known_spec one table : known one table = true <-> In one (map fst table).
Proof.
  unfold known. rewrite existsb_exists, in_map_iff. split.
  - intros [row [Here Same]]. apply same_occ_spec in Same. eauto.
  - intros [row [Same Here]]. exists row. split; [assumption|]. now apply same_occ_spec.
Qed.

Lemma waits_spec one table : waits one table = true <-> In (one, None) table.
Proof.
  unfold waits. rewrite existsb_exists. split.
  - intros [[other [ran|]] [Here Same]]; simpl in Same; rewrite ?andb_false_r in Same;
      [discriminate|].
    rewrite andb_true_r in Same. apply same_occ_spec in Same. now subst.
  - intro Here. exists (one, None). split; [assumption|]. simpl.
    rewrite andb_true_r. now apply same_occ_spec.
Qed.

Lemma join_keeps_calls one ran table : map fst (map (join one ran) table) = map fst table.
Proof.
  rewrite map_map. apply map_ext. intros [other execution]. unfold join. simpl.
  destruct (same_occ other one); reflexivity.
Qed.

Lemma join_elsewhere one ran table :
  ~ In one (map fst table) -> map (join one ran) table = table.
Proof.
  intro Absent. rewrite <- (map_id table) at 2. apply map_ext_in. intros [other execution] Here.
  unfold join. simpl. destruct (same_occ other one) eqn:Same; [|reflexivity].
  apply same_occ_spec in Same. subst. exfalso. apply Absent. apply in_map_iff.
  exists (one, execution). auto.
Qed.

(** One accepted result adds its own row's execution and changes no other. *)
Lemma join_adds_one one ran table :
  NoDup (map fst table) -> In (one, None) table ->
  Permutation (executed (map (join one ran) table)) ((one, ran) :: executed table).
Proof.
  induction table as [|[other execution] table IH]; simpl; intros Distinct Here; [contradiction|].
  inversion Distinct as [|? ? Absent Rest]; subst.
  destruct Here as [Same|Here].
  - inversion Same; subst. rewrite join_elsewhere by assumption.
    unfold join. simpl. replace (same_occ one one) with true by (symmetry; now apply same_occ_spec).
    reflexivity.
  - assert (Other : same_occ other one = false).
    { destruct (same_occ other one) eqn:Same; [|reflexivity]. apply same_occ_spec in Same. subst.
      exfalso. apply Absent. apply in_map_iff. exists (one, None). auto. }
    assert (Stays : join one ran (other, execution) = (other, execution)).
    { unfold join. simpl. now rewrite Other. }
    rewrite Stays. destruct execution as [before|]; simpl; [|now apply IH].
    rewrite (IH Rest Here). apply perm_swap.
Qed.

(** An end takes no row of a call that ran. *)
Lemma an_end_keeps_what_ran which how table :
  executed (rows_after has_run which how table) = executed table.
Proof.
  unfold rows_after. induction table as [|[one [ran|]] table IH]; simpl; [reflexivity| |].
  - destruct (which (one, Some ran)); simpl; now rewrite IH.
  - destruct (which (one, None)); simpl; [|exact IH].
    destruct (match how with Provider_stopped reason => tool_execution_admitted reason
                           | Cut_off => false end); simpl; exact IH.
Qed.

Lemma rows_after_part which how table row :
  In row (rows_after has_run which how table) -> In row table.
Proof. unfold rows_after. rewrite filter_In. tauto. Qed.

Lemma filtered_calls_distinct (keep : occ * option id -> bool) table :
  NoDup (map fst table) -> NoDup (map fst (filter keep table)).
Proof.
  induction table as [|row table IH]; simpl; intro Distinct; [constructor|].
  inversion Distinct as [|? ? Absent Rest]; subst.
  destruct (keep row); simpl; [|now apply IH].
  constructor; [|now apply IH]. intro Here. apply Absent.
  apply in_map_iff in Here as [other [Same Here]]. apply filter_In in Here as [Here _].
  apply in_map_iff. eauto.
Qed.

Definition sound (now : turn) : Prop :=
  NoDup (map fst (rows now)) /\
  NoDup (map fst (journal now)) /\
  (forall row, In row (rows now) -> In row (journal now)) /\
  Permutation (executed (rows now)) (accepted now) /\
  Permutation (executed (journal now)) (accepted now) /\
  NoDup (map snd (accepted now)).

Lemma step_sound now next : sound now -> sound (step has_run now next).
Proof.
  intros [Rows [Journal [Part [Kept [Written Once]]]]]. destruct next as [one|one ran|which how]; simpl.
  - destruct (known one (journal now)) eqn:Known; [repeat split; assumption|].
    assert (Fresh : ~ In one (map fst (journal now))).
    { intro Here. apply known_spec in Here. congruence. }
    assert (Absent : ~ In one (map fst (rows now))).
    { intro Here. apply Fresh. apply in_map_iff in Here as [row [Same Here]].
      apply in_map_iff. eauto. }
    unfold sound. simpl. rewrite !map_app, !executed_app. simpl. rewrite !app_nil_r.
    repeat split; try assumption.
    + apply NoDup_app; [assumption|repeat constructor; simpl; tauto|].
      intros other Here [->|[]]. contradiction.
    + apply NoDup_app; [assumption|repeat constructor; simpl; tauto|].
      intros other Here [->|[]]. contradiction.
    + intros row Here. apply in_app_iff in Here as [Here|Here]; apply in_app_iff; auto.
  - destruct (waits one (rows now)) eqn:Waits; [|repeat split; assumption].
    destruct (existsb (fun row => same_id (snd row) ran) (accepted now)) eqn:Used;
      [repeat split; assumption|].
    apply waits_spec in Waits.
    assert (Fresh : ~ In ran (map snd (accepted now))).
    { intro Here. apply in_map_iff in Here as [row [Same Here]].
      assert (existsb (fun row => same_id (snd row) ran) (accepted now) = true) as Found.
      { apply existsb_exists. exists row. split; [assumption|]. now apply same_id_spec. }
      congruence. }
    unfold sound. simpl. rewrite !join_keeps_calls. repeat split; try assumption.
    + intros row Here. apply in_map_iff in Here as [before [<- Here]].
      apply in_map. auto.
    + rewrite join_adds_one by assumption. rewrite Kept. apply Permutation_cons_append.
    + rewrite join_adds_one by auto. rewrite Written. apply Permutation_cons_append.
    + rewrite map_app. simpl. apply NoDup_app; [assumption|repeat constructor; simpl; tauto|].
      intros other Here [->|[]]. contradiction.
  - unfold sound. simpl. rewrite an_end_keeps_what_ran. repeat split; try assumption.
    + now apply filtered_calls_distinct.
    + intros row Here. apply Part. eauto using rows_after_part.
Qed.

Lemma run_sound events : sound (run has_run events).
Proof.
  unfold run. assert (Start : sound started).
  { unfold sound, started. simpl. repeat split; try constructor. contradiction. }
  revert Start. generalize started. induction events as [|next events IH]; simpl; intros now Now;
    [assumption|]. apply IH. now apply step_sound.
Qed.

(** Whatever ends the stream, for whichever rows and however often, the calls
    whose results were accepted are exactly the calls whose rows name an
    execution, each once. The rows stand in the order the calls opened and the
    results in the order they finished, so the two are compared as bags. *)
Theorem an_executed_call_keeps_its_row events :
  Permutation (executed (rows (run has_run events))) (accepted (run has_run events)).
Proof. exact (proj1 (proj2 (proj2 (proj2 (run_sound events))))). Qed.
End Turn.
End ToolRows.

(** ** The rows a settlement writes from a journal *)
Section Owed.
Context {call id : Type}.
Variable same : id -> id -> bool.
Hypothesis same_spec : forall a b, same a b = true <-> a = b.

Lemma held_spec ran held : existsb (same ran) held = true <-> In ran held.
Proof.
  rewrite existsb_exists. split.
  - intros [other [Here Same]]. apply same_spec in Same. now subst.
  - intro Here. exists ran. split; [assumption|]. now apply same_spec.
Qed.

Lemma owed_ran held (calls : list (call * option id)) one ran :
  In (one, ran) (rows_owed same held calls) -> In (one, Some ran) calls /\ ~ In ran held.
Proof.
  revert held. induction calls as [|[other [execution|]] calls IH]; simpl; intros held Here;
    [contradiction| |].
  - destruct (existsb (same execution) held) eqn:Held.
    + destruct (IH held Here). auto.
    + destruct Here as [Same|Here].
      * inversion Same; subst. split; [auto|]. intro Has. apply held_spec in Has. congruence.
      * destruct (IH _ Here) as [Ran Free]. split; [auto|]. intro Has. apply Free. now right.
  - destruct (IH held Here). auto.
Qed.

Lemma owed_once held (calls : list (call * option id)) :
  NoDup (map snd (rows_owed same held calls)).
Proof.
  revert held. induction calls as [|[one [ran|]] calls IH]; simpl; intro held; [constructor| |auto].
  destruct (existsb (same ran) held); [auto|]. simpl. constructor; [|auto].
  intro Here. apply in_map_iff in Here as [[other again] [Same Here]]. simpl in Same. subst.
  apply owed_ran in Here as [_ Free]. apply Free. now left.
Qed.

Lemma owed_covers held (calls : list (call * option id)) one ran :
  In (one, Some ran) calls -> In ran held \/ In ran (map snd (rows_owed same held calls)).
Proof.
  revert held. induction calls as [|[other [execution|]] calls IH]; simpl; intros held Here;
    [contradiction| |].
  - destruct (existsb (same execution) held) eqn:Held.
    + destruct Here as [Same|Here]; [|now apply IH].
      inversion Same; subst. left. now apply held_spec.
    + simpl. destruct Here as [Same|Here]; [inversion Same; subst; auto|].
      destruct (IH (execution :: held) Here) as [[->|Has]|Has]; auto.
  - destruct Here as [Same|Here]; [discriminate|now apply IH].
Qed.

(** After a settlement every execution the journal names has exactly one row,
    and a row that was there is not written again: [held] only grows. *)
Theorem a_settlement_writes_each_run_call_once held (calls : list (call * option id)) :
  NoDup held ->
  let after := held ++ map snd (rows_owed same held calls) in
  NoDup after /\
  (forall one ran, In (one, Some ran) calls -> In ran after) /\
  (forall one ran, In (one, ran) (rows_owed same held calls) ->
     In (one, Some ran) calls /\ ~ In ran held).
Proof.
  intros Once after. unfold after. repeat split.
  - apply NoDup_app; [assumption|apply owed_once|]. intros ran Has Owed.
    apply in_map_iff in Owed as [[one again] [Same Owed]]. simpl in Same. subst.
    now apply owed_ran in Owed.
  - intros one ran Here. apply in_app_iff. eauto using owed_covers.
  - now apply (owed_ran held calls one ran).
  - now apply (owed_ran held calls one ran).
Qed.

(** Every start of the server settles every failed request again. *)
Theorem a_second_settlement_adds_nothing held (calls : list (call * option id)) :
  rows_owed same (held ++ map snd (rows_owed same held calls)) calls = [].
Proof.
  destruct (rows_owed same (held ++ map snd (rows_owed same held calls)) calls)
    as [|[one ran] more] eqn:Again; [reflexivity|].
  exfalso. assert (Here : In (one, ran)
    (rows_owed same (held ++ map snd (rows_owed same held calls)) calls)).
  { rewrite Again. now left. }
  apply owed_ran in Here as [Ran Free]. apply Free. apply in_app_iff.
  eauto using owed_covers.
Qed.
End Owed.

(** A turn that ends saves its own rows. A turn whose process died left only
    its journal, and the settlement at the next start writes the rows that the
    journal owes. Both show the same tools. [ToolRows.step] writes the journal
    in the step that accepts a result. The host accepts the result and then
    queues its event, so the theorem does not cover a result whose event had
    not reached the journal when the process died. *)
Theorem a_crash_shows_the_tools_a_finished_turn_shows
    {occ id : Type} (same_occ : occ -> occ -> bool) (same_id : id -> id -> bool)
    (occ_spec : forall a b, same_occ a b = true <-> a = b)
    (id_spec : forall a b, same_id a b = true <-> a = b) events :
  let ended := ToolRows.run same_occ same_id ToolRows.has_run events in
  Permutation (rows_owed same_id [] (ToolRows.journal ended))
              (ToolRows.executed (ToolRows.rows ended)).
Proof.
  intro ended.
  destruct (ToolRows.run_sound same_occ same_id occ_spec id_spec events)
    as [_ [_ [_ [Kept [Written Once]]]]]. fold ended in Kept, Written, Once.
  assert (All : rows_owed same_id [] (ToolRows.journal ended)
                = ToolRows.executed (ToolRows.journal ended)).
  { assert (Distinct : NoDup (map snd (ToolRows.executed (ToolRows.journal ended)))).
    { apply (Permutation_NoDup (Permutation_sym (Permutation_map snd Written)) Once). }
    assert (Free : forall ran, In ran (map snd (ToolRows.executed (ToolRows.journal ended))) ->
                               ~ In ran (@nil id)) by (intros ran _ []).
    clear Kept Written Once. revert Distinct Free. generalize (@nil id) as held.
    generalize (ToolRows.journal ended) as calls.
    induction calls as [|[one [ran|]] calls IH]; simpl; intros held Distinct Free; [reflexivity| |auto].
    inversion Distinct as [|? ? Absent Rest]; subst.
    destruct (existsb (same_id ran) held) eqn:Held.
    - apply (held_spec same_id id_spec) in Held. exfalso. now apply (Free ran (or_introl eq_refl)).
    - f_equal. apply IH; [assumption|]. intros other Here [->|Has]; [contradiction|].
      exact (Free other (or_intror Here) Has). }
  rewrite All, Written, Kept. reflexivity.
Qed.

(** Witnesses. Two calls open in one stream, the second finishes first, the
    third never runs, and the client stops the stream with [Pause_turn]. *)
Definition three_calls : list (@ToolRows.event nat nat) :=
  [ ToolRows.Opened 1; ToolRows.Opened 2; ToolRows.Opened 3
  ; ToolRows.Result 2 20; ToolRows.Result 1 10
  ; ToolRows.Ended (fun _ => true) (Provider_stopped Pause_turn) ].

Example the_two_calls_that_ran_stay :
  ToolRows.rows (ToolRows.run Nat.eqb Nat.eqb ToolRows.has_run three_calls)
  = [ (1, Some 10); (2, Some 20) ] /\
  ToolRows.accepted (ToolRows.run Nat.eqb Nat.eqb ToolRows.has_run three_calls)
  = [ (2, 20); (1, 10) ].
Proof. split; reflexivity. Qed.

(** Deciding from the end alone is telling [rows_after] that nothing ran. *)
Example deciding_by_the_stop_alone_loses_the_tools_that_ran :
  ToolRows.rows (ToolRows.run Nat.eqb Nat.eqb (fun _ => false) three_calls) = [] /\
  ToolRows.accepted (ToolRows.run Nat.eqb Nat.eqb (fun _ => false) three_calls)
  = [ (2, 20); (1, 10) ].
Proof. split; reflexivity. Qed.

(** The process died after the results: the request holds one row of an
    earlier run, and its journal names three executions. *)
Example a_settlement_after_a_crash :
  rows_owed Nat.eqb [10] [(1, Some 10); (2, Some 20); (3, None); (4, Some 40)]
  = [ (2, 20); (4, 40) ].
Proof. reflexivity. Qed.
