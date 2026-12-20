(** Reasoning replay laws: which stored assistant reasoning a request sends
    back, which it may leave out, and when it must refuse to go out at all.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to
    [lib/reasoning_replay_laws/reasoning_replay_laws.{ml,mli}].

    The callers are in [packages/agent_core/lib/llm_provider]:
    - [Reasoning_dialect.replay_capability_for_provider_config] applies the
      request-tools gate ([effective_policy]).
    - [Reasoning_history_projection.validate_replay_continuity_for_provider_config]
      admits or refuses a history before dispatch ([check_continuity]).
    - [Reasoning_history_projection.project] decides what each assistant
      message's reasoning becomes on the wire ([project_reasoning]).

    Outside the Rocq proof boundary:
    - Comparing a stored source with the target ([rotation_admits]), which
      gives [Source_compatible] or [Source_incompatible] here.
    - Classifying source metadata ([Absent], [Invalid], [Duplicate]).
    - Mapping message role and origin to caller coordinates and comparing
      the host indices. The search and the relative position are extracted.
    - The caller's own exclusion ([preserve_thinking = Some false]) and
      reasoning blocks the target wire cannot carry.
    - How a provider treats a request: DeepSeek's thinking-mode docs say a
      tools request without every earlier turn's [reasoning_content] gets a
      400 (api-docs.deepseek.com/guides/thinking_mode/, read 2026-12-18). *)

From Stdlib Require Import Bool List.
Import ListNotations.

(** The replay policy a request applies, after the catalog row's override.
    [Provider_opaque_state] keeps provider-held handles and never sends
    reasoning text. *)
Inductive replay_policy :=
| No_replay
| All_assistant_messages
| Tool_call_assistant_messages_all_history
| Tool_call_assistant_messages_latest_user_turn
| Provider_opaque_state.

(** What the target wire refuses to go without: every selected message, or
    only the selected messages after the latest caller query. *)
Inductive replay_obligation :=
| Every_selected_message
| Open_exchange_messages.

(** Where an assistant message sits relative to the latest caller query.
    [Unbounded] is a history whose window holds no caller query: nothing
    shows that its exchange is closed. *)
Inductive position :=
| Closed_prior
| Open_exchange
| Unbounded.

(** Keep the caller coordinate optional. An omitted history prefix is not
    evidence of a turn boundary. The host compares its own index type,
    without conversion to an extracted unary natural. *)
Section Coordinate.
  Context {Index : Type}.
  Variable earlier : Index -> Index -> bool.

  Definition position_at (index : Index) (latest : option Index) : position :=
    match latest with
    | None => Unbounded
    | Some caller => if earlier caller index then Open_exchange else Closed_prior
    end.

  Theorem unbounded_iff index latest :
    position_at index latest = Unbounded <-> latest = None.
  Proof.
    destruct latest as [caller|]; cbn; [destruct (earlier caller index)|];
      split; congruence.
  Qed.

  Theorem open_exchange_iff index caller :
    position_at index (Some caller) = Open_exchange <-> earlier caller index = true.
  Proof. cbn. destruct (earlier caller index); split; congruence. Qed.

  Theorem closed_prior_iff index caller :
    position_at index (Some caller) = Closed_prior <-> earlier caller index = false.
  Proof. cbn. destruct (earlier caller index); split; congruence. Qed.
End Coordinate.

(** The wire and the continuity check both read canonical coordinates.
    Each caller supersedes every earlier occurrence, including an earlier
    caller with the same payload. A row without a coordinate is transparent. *)
Fixpoint latest_from {Row Index : Type} (coordinate : Row -> option Index)
    (prior : option Index) (rows : list Row) : option Index :=
  match rows with
  | [] => prior
  | row :: rest =>
    let current := coordinate row in
    latest_from coordinate
      (match current with Some _ => current | None => prior end) rest
  end.

(** The validator already accumulates the rows newest first. Stop at the
    first caller in that accumulator and never allocate a reversed copy. *)
Fixpoint newest_caller {Row Index : Type} (coordinate : Row -> option Index)
    (rows : list Row) : option Index :=
  match rows with
  | [] => None
  | row :: rest =>
    let current := coordinate row in
    match current with
    | Some _ => current
    | None => newest_caller coordinate rest
    end
  end.

Section Caller.
  Context {Row Index : Type}.
  Variable coordinate : Row -> option Index.

  Definition latest_caller (rows : list Row) := latest_from coordinate None rows.

  Lemma latest_append left right prior :
    latest_from coordinate prior (left ++ right) = latest_from coordinate (latest_from coordinate prior left) right.
  Proof.
    revert prior. induction left as [|row rest IH]; intro prior; cbn.
    - reflexivity.
    - apply IH.
  Qed.

  Theorem newest_caller_correct rows :
    newest_caller coordinate (rev rows) = latest_caller rows.
  Proof.
    induction rows using rev_ind.
    - reflexivity.
    - rewrite rev_app_distr. unfold latest_caller in *.
      rewrite latest_append. cbn. destruct (coordinate x); auto.
  Qed.

  Lemma controls_preserve_boundary rows prior :
    Forall (fun row => coordinate row = None) rows ->
    latest_from coordinate prior rows = prior.
  Proof.
    intro H. induction H as [|row rows Hrow _ IH]; cbn; [reflexivity|].
    now rewrite Hrow.
  Qed.

  Theorem last_caller_at prefix row suffix index :
    coordinate row = Some index ->
    Forall (fun next => coordinate next = None) suffix ->
    latest_caller (prefix ++ row :: suffix) = Some index.
  Proof.
    intros Hcaller Htail. unfold latest_caller. rewrite latest_append.
    cbn. rewrite Hcaller. now apply controls_preserve_boundary.
  Qed.

  Theorem latest_caller_iff rows index :
    latest_caller rows = Some index <->
    exists prefix row suffix,
      rows = prefix ++ row :: suffix /\ coordinate row = Some index /\
      Forall (fun next => coordinate next = None) suffix.
  Proof.
    split.
    - induction rows using rev_ind.
      + discriminate.
      + unfold latest_caller at 1. rewrite latest_append. cbn.
        destruct (coordinate x) as [i|] eqn:E.
        * intro H. exists rows, x, []. split; [reflexivity|].
          split; [congruence|constructor].
        * intro H. apply IHrows in H.
          destruct H as [prefix [row [suffix [-> [Hcaller Htail]]]]].
          exists prefix, row, (suffix ++ [x]). split.
          -- now rewrite <- app_assoc.
          -- split; [exact Hcaller|].
             apply Forall_app. split; [exact Htail|]. repeat constructor; assumption.
    - intros [prefix [row [suffix [-> [Hcaller Htail]]]]].
      now apply last_caller_at.
  Qed.

  Theorem filter_preserves_boundary keep rows :
    (forall row i, coordinate row = Some i -> keep row = true) ->
    latest_caller (filter keep rows) = latest_caller rows.
  Proof.
    intro all_callers. unfold latest_caller. generalize (@None Index).
    induction rows as [|row rest IH]; intro prior; cbn; [reflexivity|].
    destruct (keep row) eqn:K; cbn.
    - apply IH.
    - destruct (coordinate row) as [i|] eqn:E; [|apply IH].
      rewrite (all_callers row i E) in K. discriminate.
  Qed.
End Caller.

(** The stored source of an assistant message that carries reasoning.
    [Source_invalid] covers a malformed and a duplicated source stamp. An
    incompatible source carries the stored identity, so a refusal or an
    exclusion can name it. *)
Inductive stored_source (A : Type) :=
| Source_absent
| Source_invalid
| Source_incompatible (stored : A)
| Source_compatible.

Arguments Source_absent {A}.
Arguments Source_invalid {A}.
Arguments Source_incompatible {A} stored.
Arguments Source_compatible {A}.

Inductive boundary :=
| Checkpoint_restore
| Provider_dispatch.

Inductive source_change_policy :=
| Reject_incompatible
| Exclude_unselected.

(** A catalog row that replays only on tools requests sends no reasoning
    text without tools. DeepSeek ignores replayed reasoning on a request
    without tools and requires it on one with tools. Opaque provider state is
    a separate protocol and keeps its policy. *)
Definition effective_policy (request_tools_gate tools_present : bool)
    (policy : replay_policy) : replay_policy :=
  if request_tools_gate && negb tools_present then
    match policy with
    | Provider_opaque_state => Provider_opaque_state
    | No_replay
    | All_assistant_messages
    | Tool_call_assistant_messages_all_history
    | Tool_call_assistant_messages_latest_user_turn => No_replay
    end
  else policy.

Definition in_open_exchange (pos : position) : bool :=
  match pos with
  | Closed_prior => false
  | Open_exchange | Unbounded => true
  end.

(** Whether the policy sends this message's reasoning text. *)
Definition selects_text (policy : replay_policy) (tool_call : bool)
    (pos : position) : bool :=
  match policy with
  | No_replay | Provider_opaque_state => false
  | All_assistant_messages => true
  | Tool_call_assistant_messages_all_history => tool_call
  | Tool_call_assistant_messages_latest_user_turn =>
      tool_call && in_open_exchange pos
  end.

(** Selection for the continuity check: opaque state selects every message,
    because its handles must come from the same source. *)
Definition selects (policy : replay_policy) (tool_call : bool)
    (pos : position) : bool :=
  match policy with
  | Provider_opaque_state => true
  | No_replay
  | All_assistant_messages
  | Tool_call_assistant_messages_all_history
  | Tool_call_assistant_messages_latest_user_turn =>
      selects_text policy tool_call pos
  end.

Definition requires (obligation : replay_obligation) (policy : replay_policy)
    (tool_call : bool) (pos : position) : bool :=
  selects policy tool_call pos
  && match obligation with
     | Every_selected_message => true
     | Open_exchange_messages => in_open_exchange pos
     end.

(** The continuity check for one assistant message that carries reasoning. *)
Inductive admission (A : Type) :=
| Admit_compatible
| Admit_excluded (stored : A)
| Refuse_unbound
| Refuse_invalid_source
| Refuse_incompatible (stored : A)
| Refuse_required (stored : A).

Arguments Admit_compatible {A}.
Arguments Admit_excluded {A} stored.
Arguments Refuse_unbound {A}.
Arguments Refuse_invalid_source {A}.
Arguments Refuse_incompatible {A} stored.
Arguments Refuse_required {A} stored.

(** A closed prior turn may lose reasoning from another source at dispatch.
    A required message in the open exchange may not: the request is refused
    and the binding is not tried with that history. *)
Definition check_continuity {A : Type} (change : source_change_policy)
    (at_boundary : boundary) (obligation : replay_obligation)
    (policy : replay_policy) (tool_call : bool) (pos : position)
    (source : stored_source A) : admission A :=
  match source with
  | Source_absent => Refuse_unbound
  | Source_invalid => Refuse_invalid_source
  | Source_compatible => Admit_compatible
  | Source_incompatible stored =>
      match change with
      | Reject_incompatible => Refuse_incompatible stored
      | Exclude_unselected =>
          match at_boundary with
          | Checkpoint_restore => Admit_excluded stored
          | Provider_dispatch =>
              match pos with
              | Closed_prior => Admit_excluded stored
              | Open_exchange | Unbounded =>
                  if requires obligation policy tool_call pos
                  then Refuse_required stored
                  else Admit_excluded stored
              end
          end
      end
  end.

Definition admitted {A : Type} (a : admission A) : bool :=
  match a with
  | Admit_compatible | Admit_excluded _ => true
  | Refuse_unbound | Refuse_invalid_source | Refuse_incompatible _
  | Refuse_required _ => false
  end.

(** What one assistant message's reasoning becomes on the wire. *)
Inductive projection (A : Type) :=
| Replay_reasoning
| Strip_opaque_text
| Drop_by_policy
| Drop_incompatible (stored : A)
| Drop_missing_source
| Drop_invalid_source.

Arguments Replay_reasoning {A}.
Arguments Strip_opaque_text {A}.
Arguments Drop_by_policy {A}.
Arguments Drop_incompatible {A} stored.
Arguments Drop_missing_source {A}.
Arguments Drop_invalid_source {A}.

Definition project_reasoning {A : Type} (policy : replay_policy)
    (tool_call : bool) (pos : position) (source : stored_source A)
    : projection A :=
  match source with
  | Source_incompatible stored => Drop_incompatible stored
  | Source_absent => Drop_missing_source
  | Source_invalid => Drop_invalid_source
  | Source_compatible =>
      match policy with
      | Provider_opaque_state => Strip_opaque_text
      | No_replay
      | All_assistant_messages
      | Tool_call_assistant_messages_all_history
      | Tool_call_assistant_messages_latest_user_turn =>
          if selects_text policy tool_call pos
          then Replay_reasoning
          else Drop_by_policy
      end
  end.

(** * The request-tools gate *)

Theorem gate_without_tools_sends_no_reasoning_text :
  forall (A : Type) policy tool_call pos (source : stored_source A),
    project_reasoning (effective_policy true false policy) tool_call pos source
    <> Replay_reasoning.
Proof.
  intros A policy tool_call pos source.
  destruct policy, tool_call, pos, source; simpl; discriminate.
Qed.

Theorem gate_with_tools_keeps_the_policy :
  forall policy, effective_policy true true policy = policy.
Proof. intros policy; reflexivity. Qed.

Theorem no_gate_keeps_the_policy :
  forall tools_present policy, effective_policy false tools_present policy = policy.
Proof. intros tools_present policy; reflexivity. Qed.

Theorem gate_keeps_opaque_state :
  forall request_tools_gate tools_present,
    effective_policy request_tools_gate tools_present Provider_opaque_state
    = Provider_opaque_state.
Proof.
  intros request_tools_gate tools_present.
  destruct request_tools_gate, tools_present; reflexivity.
Qed.

(** DeepSeek's rule on a tools request: every earlier turn's reasoning goes
    back, including turns that made no tool call. *)
Theorem tools_request_replays_every_compatible_message :
  forall (A : Type) tool_call pos,
    @project_reasoning A (effective_policy true true All_assistant_messages)
      tool_call pos Source_compatible = Replay_reasoning.
Proof. intros A tool_call pos; reflexivity. Qed.

(** * The continuity check and the wire agree *)

(** A request that passes the check never leaves out the reasoning of a
    required message outside closed prior turns. *)
Theorem admitted_required_open_message_is_replayed :
  forall (A : Type) change obligation policy tool_call pos
         (source : stored_source A),
    policy <> Provider_opaque_state ->
    pos <> Closed_prior ->
    requires obligation policy tool_call pos = true ->
    admitted (check_continuity change Provider_dispatch obligation policy tool_call pos source)
      = true ->
    project_reasoning policy tool_call pos source = Replay_reasoning.
Proof.
  intros A change obligation policy tool_call pos source Hopaque Hpos Hreq Hadm.
  destruct change, obligation, policy, tool_call, pos, source;
    simpl in *; try discriminate;
    try (exfalso; apply Hopaque; reflexivity);
    try (exfalso; apply Hpos; reflexivity);
    reflexivity.
Qed.

(** The check lets a closed prior turn lose reasoning from another source,
    whatever the obligation. Every_selected_message binds the open exchange
    only. *)
Theorem closed_prior_source_change_is_excluded :
  forall (A : Type) (stored : A) obligation policy tool_call,
    check_continuity Exclude_unselected Provider_dispatch obligation policy tool_call
      Closed_prior (Source_incompatible stored) = Admit_excluded stored.
Proof. intros; reflexivity. Qed.

(** Under [Exclude_unselected], which Keeper turns use, a policy that
    replays nothing never refuses a source change: a change of the row's
    contract drops old reasoning without blocking a request.
    [Reject_incompatible] still refuses it. *)
Theorem no_replay_admits_every_source_change :
  forall (A : Type) (stored : A) at_boundary obligation tool_call pos,
    check_continuity Exclude_unselected at_boundary obligation No_replay tool_call pos
      (Source_incompatible stored) = Admit_excluded stored.
Proof.
  intros A stored at_boundary obligation tool_call pos.
  destruct at_boundary, pos; reflexivity.
Qed.

(** A refusal for an unreadable required message happens only at dispatch,
    in the open exchange, for a message the policy requires. *)
Theorem refuse_required_only_for_a_required_open_message :
  forall (A : Type) (stored : A) change at_boundary obligation policy
         tool_call pos (source : stored_source A),
    check_continuity change at_boundary obligation policy tool_call pos source
      = Refuse_required stored ->
    change = Exclude_unselected
    /\ at_boundary = Provider_dispatch
    /\ in_open_exchange pos = true
    /\ requires obligation policy tool_call pos = true
    /\ source = Source_incompatible stored.
Proof.
  intros A stored change at_boundary obligation policy tool_call pos source H.
  destruct change, at_boundary, obligation, policy, tool_call, pos, source;
    simpl in *; try discriminate; injection H as Hstored; subst;
    repeat split; reflexivity.
Qed.

(** * What the wire carries *)

(** Reasoning goes out only from a compatible source. *)
Theorem replayed_reasoning_has_a_compatible_source :
  forall (A : Type) policy tool_call pos (source : stored_source A),
    project_reasoning policy tool_call pos source = Replay_reasoning ->
    source = Source_compatible.
Proof.
  intros A policy tool_call pos source H.
  destruct source; simpl in H; try discriminate; reflexivity.
Qed.

Theorem replayed_reasoning_is_selected :
  forall (A : Type) policy tool_call pos (source : stored_source A),
    project_reasoning policy tool_call pos source = Replay_reasoning ->
    selects_text policy tool_call pos = true.
Proof.
  intros A policy tool_call pos source H.
  destruct policy, tool_call, pos, source; simpl in *; try discriminate;
    reflexivity.
Qed.

Theorem opaque_state_never_sends_reasoning_text :
  forall (A : Type) tool_call pos (source : stored_source A),
    project_reasoning Provider_opaque_state tool_call pos source <> Replay_reasoning.
Proof. intros A tool_call pos source; destruct source; simpl; discriminate. Qed.

(** The tool-call policies select a subset of everything: the latest turn's
    tool calls, then every tool call, then every message. *)
Theorem latest_turn_selection_within_all_history :
  forall tool_call pos,
    selects_text Tool_call_assistant_messages_latest_user_turn tool_call pos = true ->
    selects_text Tool_call_assistant_messages_all_history tool_call pos = true.
Proof.
  intros tool_call pos H.
  destruct tool_call, pos; simpl in *; try discriminate; reflexivity.
Qed.

Theorem all_history_selection_within_every_message :
  forall tool_call pos,
    selects_text Tool_call_assistant_messages_all_history tool_call pos = true ->
    selects_text All_assistant_messages tool_call pos = true.
Proof.
  intros tool_call pos H.
  destruct tool_call, pos; simpl in *; try discriminate; reflexivity.
Qed.

Theorem required_messages_are_selected :
  forall obligation policy tool_call pos,
    requires obligation policy tool_call pos = true ->
    selects policy tool_call pos = true.
Proof.
  intros obligation policy tool_call pos H.
  destruct obligation, policy, tool_call, pos; simpl in *; try discriminate;
    reflexivity.
Qed.
