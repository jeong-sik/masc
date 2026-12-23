(** Patch walk laws: the closed decisions of a named Keeper walk that a patch
    cable runs, with mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable core to [lib/patch_walk_laws/patch_walk_laws.{ml,mli}]. The
    design is [docs/rfc/RFC-a-patch-cable-runs-a-named-keeper-walk.md], and
    for the connector jacks
    [docs/rfc/RFC-connector-requests-and-human-approval.md].

    The file has seven parts.
    - Tools: the closed sum of lookup tools a walk may hold.
    - Wiring: the check a patch save runs over every walk and cable of the
      enabled patches, what a passing check guarantees, and the tools each
      stage of a run holds.
    - Outcome: what a walk run and its review decide, which output jack
      carries what, and what the review of a connector answer lets through.
    - Receipt: when a walk runs, settles and emits for one event, and which
      recipients an answer is sent to again.
    - Runtime: which runtime client a walk may run on, for
      [docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md].
      [walk_hook] and [admits_walk] are extracted; what a client does with
      a call is a proof-only model.
    - Intake: a proof-only model of how a Keeper turn takes events today,
      for the comparison in RFC section 4.
    - Bugs: for each wiring rule, the same check with that rule switched off,
      and for each other decision one wrong version, each shown to reach a
      state that breaks the law the right version keeps. A last theorem
      checks that every wiring rule has such a patch.

    Outside the Rocq proof boundary:
    - Reading [[walks]] TOML and turning tool names into [walk_tool]; a name
      that does not turn into one is refused there.
    - Resolving a walk's Keeper in the registry ([wd_host_is_operator]) and
      reading the enabled patches' cables into the endpoints below. Only a
      cable from a walk into the inbox of the walk's own Keeper is
      [To_host_inbox]; another Keeper's inbox and every group, Add-on,
      utility, Switch, Gate, Fusion, webhook and connector jack is
      [To_other]. Walk references carry their patch, because a walk address
      resolves only in the patch that declares it.
    - [check] takes the caller's equality on walk and Keeper names, and
      [stage_tools] and [review_tools] the one on walk names; each must
      decide equality. A caller
      may carry more beside a Keeper's name, such as whose cable it is, as
      long as its equality is that of the names: no rule reads the rest.
    - Following the connector cables: for each connector message and each answer to
      a guest, the host reads the enabled patches and follows the one path
      these laws leave. The engine routes nothing for them. A condition or a
      gate on a connector cable is refused by the save check outside these laws,
      as conditions are not part of the cables here.
    - The loop check and the operator authority a patch write needs; both
      stay in the patch store.
    - Whether each [walk_tool] value reads nothing private and needs no
      Keeper identity.
    - What the reviewer of a connector answer reads: the connector message and the
      answer, assembled in OCaml. The order of one originating conversation's
      messages is kept by the Keeper's chat queue.
    - The review run itself: which event, recipient and draft revision a
      [Pass] answers, and what the reviewer model decides.
    - OCaml code can build any [outcome] value. The consumer keeps
      [Answered_reviewed] behind a private type that only [after_review]
      makes, and joins [after_walk] and [after_review] as [decide_with]
      does; the laws about [decide_outcome] hold for it only then.
    - Receipt and answer store writes and their atomicity: each receipt step
      is one compare-and-set on the current receipt, so a claim is never a
      read followed by a run. The answer store is written before the receipt
      settles and again on a rerun; the receipt, not the store, settles at
      most once. Also
      [stored_complete], a recipient's [allowed] (the wiring revision),
      the recipients' stored statuses a [Step_emit]
      carries, the output event id derived from the receipt key,
      the policy hash that makes a changed declaration run under its new
      policy, and each recipient's own duplicate suppression.
    - Which tools of its own an installed runtime client has, and the state
      of each for a run ([surface_state]). The Runtime part takes both as
      given. A tool the reading leaves out is not covered by its laws, so
      the reading must be of the client that runs, not of its documents.
      The OCaml caller of [admits_walk] does not list a client's tools. It
      hands over one entry that stands for every tool of the client's own
      but its session tools: [Surface_asked] when it reads each of them as
      off or asked, [Surface_unasked] otherwise. So [admits_walk] answers
      for the client only when that reading is right.
    - That a client asks its hook before every call of a [Surface_asked]
      tool, wherever the call is made from, a session tool's script
      included, and runs a call only on an allow. A hosted tool, which the
      model provider runs, asks no hook of the client's.
    - That the hook can tell a call of a supplied tool from a call of the
      client's own. [walk_hook] reads a [call], which says which it is. The
      hook that runs is told one name, and a client does not always tell it
      the name the model used, so the names it is told for the supplied
      tools must be read from the client that runs and be none of the names
      it is told for that client's own tools.
    - That the client follows the answer of this hook alone: no other hook
      and no other approval of the client's turns a refusal into an allow.
    - That a client's own tools and their states stay as read for the whole
      run. The laws use one [state] for every call of a run.
    - That a tool read as [Surface_session] stays inside the session. No
      measurement of a client proves that; it rests on the client's own
      isolation.
    - What a client does outside the calls of a run: what it keeps of the
      run's input in the home of the server's account, and what it starts
      from that home before the first call. The Runtime laws speak of calls
      only. *)

From Stdlib Require Import List Bool Lia.
Import ListNotations.

(** * List facts *)

Lemma if_nil {X : Type} (b : bool) (x : X) : (if b then [x] else []) = [] -> b = false.
Proof. destruct b; intros H; [discriminate H | reflexivity]. Qed.

Section Lists.
  Context {T : Type}.

  Lemma flat_map_nil {S : Type} (f : S -> list T) (l : list S) :
    flat_map f l = [] -> forall x, In x l -> f x = [].
  Proof.
    induction l as [|y l IH]; simpl; intros H x Hx.
    - contradiction.
    - apply app_eq_nil in H as [Hy Hl]. destruct Hx as [<- | Hx].
      + exact Hy.
      + apply IH; assumption.
  Qed.

  Lemma existsb_false (f : T -> bool) (l : list T) (x : T) :
    existsb f l = false -> In x l -> f x = false.
  Proof.
    intros H Hx. destruct (f x) eqn:E; [|reflexivity].
    assert (existsb f l = true) as Ht.
    { apply existsb_exists. exists x. split; assumption. }
    congruence.
  Qed.

  (** [two_or_more p false l] says at least two members of [l] satisfy [p].
      It reads booleans only, so the extracted check needs no numbers. *)
  Fixpoint two_or_more (p : T -> bool) (seen_one : bool) (l : list T) : bool :=
    match l with
    | [] => false
    | x :: l' =>
        if p x then (if seen_one then true else two_or_more p true l')
        else two_or_more p seen_one l'
    end.

  Lemma two_or_more_after_one (p : T -> bool) (l : list T) :
    two_or_more p true l = false -> filter p l = [].
  Proof.
    induction l as [|y l IH]; simpl; intros H.
    - reflexivity.
    - revert H. destruct (p y); intros H; [discriminate H | exact (IH H)].
  Qed.

  Lemma two_or_more_length (p : T -> bool) (l : list T) :
    two_or_more p false l = false -> length (filter p l) <= 1.
  Proof.
    induction l as [|y l IH]; simpl; intros H.
    - lia.
    - revert H. destruct (p y); intros H.
      + rewrite (two_or_more_after_one p l H). simpl. lia.
      + exact (IH H).
  Qed.

  Lemma filter_is_one (p : T -> bool) (l : list T) (g : T) :
    length (filter p l) <= 1 -> In g l -> p g = true -> filter p l = [g].
  Proof.
    intros Hlen Hg Pg.
    assert (In g (filter p l)) as Hin by (apply filter_In; split; assumption).
    revert Hlen Hin. destruct (filter p l) as [|x [|y r]]; intros Hlen Hin.
    - contradiction.
    - destruct Hin as [Hx | []]. subst x. reflexivity.
    - simpl in Hlen. lia.
  Qed.
End Lists.

Section Repeated.
  Context {T : Type} (eqb : T -> T -> bool).
  Hypothesis eqb_eq : forall x y, eqb x y = true <-> x = y.

  (** The members of [l] that already occurred in [seen] or earlier in [l],
      in order. *)
  Fixpoint repeated (seen : list T) (l : list T) : list T :=
    match l with
    | [] => []
    | x :: l' =>
        if existsb (eqb x) seen then x :: repeated (x :: seen) l'
        else repeated (x :: seen) l'
    end.

  Lemma repeated_nil (l : list T) :
    forall seen, repeated seen l = [] ->
    NoDup l /\ (forall x, In x l -> ~ In x seen).
  Proof.
    induction l as [|x l IH]; simpl; intros seen H.
    - split; [constructor | intros x []].
    - destruct (existsb (eqb x) seen) eqn:E; [discriminate|].
      destruct (IH (x :: seen) H) as [Hnd Hout].
      split.
      + constructor; [|exact Hnd].
        intros Hin. apply (Hout x Hin). left. reflexivity.
      + intros y [<- | Hy] Hs.
        * assert (existsb (eqb x) seen = true) as Ht.
          { apply existsb_exists. exists x. split; [exact Hs | apply eqb_eq; reflexivity]. }
          congruence.
        * apply (Hout y Hy). right. exact Hs.
  Qed.
End Repeated.

(** * Tools *)

(** The lookup tools a walk may hold. A value joins only when its tool reads
    nothing private, runs without a Keeper identity and changes nothing; the
    pull request that adds it states why. Membership is never derived from a
    tool catalog field. The sort is written out: a one-constructor type left
    to inference would land in Prop and extract to nothing. *)
Inductive walk_tool : Set :=
| Web_search.

Definition all_walk_tools : list walk_tool := [Web_search].

Definition walk_tool_eqb (a b : walk_tool) : bool :=
  match a, b with
  | Web_search, Web_search => true
  end.

(** A tool that sends text the walk wrote out of masc. *)
Definition sends_outside (t : walk_tool) : bool :=
  match t with
  | Web_search => true
  end.

Lemma all_walk_tools_complete : forall t, In t all_walk_tools.
Proof. intros []; simpl; auto. Qed.

Lemma walk_tool_eqb_eq : forall a b, walk_tool_eqb a b = true <-> a = b.
Proof. intros [] []; simpl; split; auto. Qed.

Definition declares_tool (declared : list walk_tool) (t : walk_tool) : bool :=
  existsb (walk_tool_eqb t) declared.

(** The tools a run holds: the declared ones, once each, in the order of
    [all_walk_tools]. The order keeps the prompt prefix the same between
    runs of one walk. *)
Definition run_tools (declared : list walk_tool) : list walk_tool :=
  filter (declares_tool declared) all_walk_tools.

Lemma declares_tool_iff : forall d t, declares_tool d t = true <-> In t d.
Proof.
  intros d t. unfold declares_tool. rewrite existsb_exists. split.
  - intros [x [Hin Heq]]. apply walk_tool_eqb_eq in Heq. subst. exact Hin.
  - intros Hin. exists t. split; [exact Hin | apply walk_tool_eqb_eq; reflexivity].
Qed.

Theorem run_tools_are_the_declared_tools :
  forall d t, In t (run_tools d) <-> In t d.
Proof.
  intros d t. unfold run_tools. rewrite filter_In, declares_tool_iff. split.
  - intros [_ H]. exact H.
  - intros H. split; [apply all_walk_tools_complete | exact H].
Qed.

Theorem run_tools_ignore_declaration_order :
  forall d1 d2, (forall t, In t d1 <-> In t d2) -> run_tools d1 = run_tools d2.
Proof.
  intros d1 d2 H. unfold run_tools. apply filter_ext. intros t.
  destruct (declares_tool d1 t) eqn:E1, (declares_tool d2 t) eqn:E2; auto.
  - apply declares_tool_iff, H, declares_tool_iff in E1. congruence.
  - apply declares_tool_iff, H, declares_tool_iff in E2. congruence.
Qed.

Theorem run_tools_hold_each_tool_once : forall d, NoDup (run_tools d).
Proof.
  intros d. unfold run_tools. apply NoDup_filter.
  constructor; [simpl; tauto | constructor].
Qed.

(** A run has two stages. Only the review stage holds the verdict tool. *)
Inductive stage :=
| Stage_walk
| Stage_review.

Inductive offered_tool :=
| Offer_verdict
| Offer_lookup (t : walk_tool).

Lemma lookup_in_map : forall t l, In (Offer_lookup t) (map Offer_lookup l) <-> In t l.
Proof.
  intros t l. rewrite in_map_iff. split.
  - intros [x [Hx Hin]].
    apply (f_equal (fun o => match o with Offer_lookup a => a | Offer_verdict => t end)) in Hx.
    simpl in Hx. subst x. exact Hin.
  - intros Hin. exists t. split; [reflexivity | exact Hin].
Qed.

Lemma verdict_not_in_map : forall l, ~ In Offer_verdict (map Offer_lookup l).
Proof.
  intros l Hin. apply in_map_iff in Hin. destruct Hin as [x [Hx _]]. discriminate.
Qed.

(** * Wiring *)

Inductive memory_mode :=
| Memory_none
| Memory_digest.

(** A walk as the save check reads it. [wd_keeper] is the Keeper the walk
    runs on, and [wd_host_is_operator] says that Keeper is a registered
    operator Keeper; the caller resolves it. *)
Record walk_decl (W A : Type) := {
  wd_id : W;
  wd_keeper : A;
  wd_host_is_operator : bool;
  wd_tools : list walk_tool;
  wd_memory : memory_mode;
  wd_review : option W
}.
Arguments Build_walk_decl {W A}.
Arguments wd_id {W A}.
Arguments wd_keeper {W A}.
Arguments wd_host_is_operator {W A}.
Arguments wd_tools {W A}.
Arguments wd_memory {W A}.
Arguments wd_review {W A}.

(** A walk makes three events and nothing else. *)
Inductive walk_out :=
| Walk_answered
| Walk_blocked
| Walk_failed.

(** A named walk is local to its declaring patch. The loop index
    looks up the module kind and slug first. Scope that bucket before
    following an emitted event, including an event relayed by a Gate
    or Switch. A global add-on or Fusion can still link two patches. *)
Module Fanout.
Section Bucket.
Context {Patch Wire : Type}.
Variable eqb : Patch -> Patch -> bool.
Hypothesis same : forall p q, eqb p q = true <-> p = q.
Variable patch : Wire -> Patch.

Definition on_patch owner wires :=
  filter (fun w => eqb (patch w) owner) wires.

Theorem on_patch_iff owner wires w :
  In w (on_patch owner wires) <-> In w wires /\ patch w = owner.
Proof. unfold on_patch. now rewrite filter_In, same. Qed.

Theorem insert_foreign owner prefix suffix w :
  patch w <> owner ->
  on_patch owner (prefix ++ w :: suffix) = on_patch owner (prefix ++ suffix).
Proof.
  intro Distinct. unfold on_patch. rewrite !filter_app. simpl.
  destruct (eqb (patch w) owner) eqn:E; [apply same in E; contradiction|reflexivity].
Qed.
End Bucket.
End Fanout.

(** Where a cable starts. [W] names a walk with its patch, [A] a Keeper.
    [From_connector_message a] is the jack the host fires once for each guest
    message in Keeper [a]'s chat queue. [From_connector_answer a r] is the jack
    the host fires once for each answer [a]'s turn gives to a guest
    conversation, with the walk [r] that reviews it when the cable names
    one. Only this cable takes a review, so no other cable has room for one.
    [From_other] is every other out jack. *)
Inductive cable_source (W A : Type) :=
| From_walk (w : W) (p : walk_out)
| From_connector_message (keeper : A)
| From_connector_answer (keeper : A) (review : option W)
| From_other.
Arguments From_walk {W A}.
Arguments From_connector_message {W A}.
Arguments From_connector_answer {W A}.
Arguments From_other {W A}.

(** Where a cable ends. [To_connector_turn a] makes a connector message the input
    of Keeper [a]'s connector turn, and [To_connector_reply a] posts an answer to
    [a]'s originating conversation. [To_host_inbox] is the inbox of the Keeper
    that hosts the walk the cable leaves. [To_other] is every other in
    jack: another Keeper's inbox, group, Add-on and utility jacks, Switch,
    Gate, Fusion, webhooks and other connectors. A Switch or a Gate passes
    its event on, so [To_other] may lead anywhere. *)
Inductive cable_target (W A : Type) :=
| To_walk_run (w : W)
| To_connector_turn (keeper : A)
| To_connector_reply (keeper : A)
| To_host_inbox
| To_other.
Arguments To_walk_run {W A}.
Arguments To_connector_turn {W A}.
Arguments To_connector_reply {W A}.
Arguments To_host_inbox {W A}.
Arguments To_other {W A}.

Record cable (W A : Type) := {
  cable_from : cable_source W A;
  cable_to : cable_target W A
}.
Arguments Build_cable {W A}.
Arguments cable_from {W A}.
Arguments cable_to {W A}.

(** Why a save is refused. Each names the walk or the Keeper it is
    about. *)
Inductive refusal (W A : Type) :=
| Duplicate_walk (w : W)
| Host_not_operator (w : W)
| Digest_sends_outside (w : W)
| Digest_answer_elsewhere (w : W)
| Review_missing (w : W)
| Reviewer_has_review (w : W)
| Reviewer_sends_outside (w : W)
| Reviewer_wired (w : W)
| Unknown_walk (w : W)
| Connector_message_elsewhere (keeper : A)
| Connector_turn_other_input (keeper : A)
| Connector_answer_elsewhere (keeper : A)
| Connector_reply_other_input (keeper : A)
| Connector_reviewer_elsewhere (keeper : A)
| Connector_message_twice (keeper : A)
| Connector_answer_twice (keeper : A)
| Connector_path_unpaired (keeper : A).
Arguments Duplicate_walk {W A}.
Arguments Host_not_operator {W A}.
Arguments Digest_sends_outside {W A}.
Arguments Digest_answer_elsewhere {W A}.
Arguments Review_missing {W A}.
Arguments Reviewer_has_review {W A}.
Arguments Reviewer_sends_outside {W A}.
Arguments Reviewer_wired {W A}.
Arguments Unknown_walk {W A}.
Arguments Connector_message_elsewhere {W A}.
Arguments Connector_turn_other_input {W A}.
Arguments Connector_answer_elsewhere {W A}.
Arguments Connector_reply_other_input {W A}.
Arguments Connector_reviewer_elsewhere {W A}.
Arguments Connector_message_twice {W A}.
Arguments Connector_answer_twice {W A}.
Arguments Connector_path_unpaired {W A}.

(** The rules of the save check. The check runs every rule; the bug part
    switches one off at a time. *)
Inductive wiring_rule :=
| Rule_unique_walks
| Rule_host
| Rule_digest_tools
| Rule_digest_answer
| Rule_review_target
| Rule_reviewer
| Rule_endpoint
| Rule_connector_message_target
| Rule_connector_turn_input
| Rule_connector_answer_target
| Rule_connector_reply_input
| Rule_connector_reviewer
| Rule_one_connector_message
| Rule_one_connector_answer
| Rule_connector_pair.

Definition all_rules : wiring_rule -> bool := fun _ => true.

Section Wiring.
  Context {W A : Type} (W_eqb : W -> W -> bool) (A_eqb : A -> A -> bool).
  Hypothesis W_eqb_eq : forall x y, W_eqb x y = true <-> x = y.
  Hypothesis A_eqb_eq : forall x y, A_eqb x y = true <-> x = y.

  Definition declares (ws : list (walk_decl W A)) (w : W) : bool :=
    existsb (fun d => W_eqb (wd_id d) w) ws.

  Fixpoint find_walk (ws : list (walk_decl W A)) (w : W) : option (walk_decl W A) :=
    match ws with
    | [] => None
    | d :: ws' => if W_eqb (wd_id d) w then Some d else find_walk ws' w
    end.

  Definition reviews (w : W) (d : walk_decl W A) : bool :=
    match wd_review d with
    | Some r => W_eqb r w
    | None => false
    end.

  (** The walk an answer cable names as its reviewer. *)
  Definition cable_review (c : cable W A) : option W :=
    match cable_from c with
    | From_connector_answer _ r => r
    | From_walk _ _ => None
    | From_connector_message _ => None
    | From_other => None
    end.

  Definition cable_reviews (w : W) (c : cable W A) : bool :=
    match cable_review c with
    | Some r => W_eqb r w
    | None => false
    end.

  Definition is_digest (d : walk_decl W A) : bool :=
    match wd_memory d with
    | Memory_digest => true
    | Memory_none => false
    end.

  Definition plugs_run (w : W) (c : cable W A) : bool :=
    match cable_to c with
    | To_walk_run x => W_eqb x w
    | To_connector_turn _ => false
    | To_connector_reply _ => false
    | To_host_inbox => false
    | To_other => false
    end.

  Definition from_walk (w : W) (c : cable W A) : bool :=
    match cable_from c with
    | From_walk x _ => W_eqb x w
    | From_connector_message _ => false
    | From_connector_answer _ _ => false
    | From_other => false
    end.

  Definition answers_from (w : W) (c : cable W A) : bool :=
    match cable_from c with
    | From_walk x Walk_answered => W_eqb x w
    | From_walk _ Walk_blocked => false
    | From_walk _ Walk_failed => false
    | From_connector_message _ => false
    | From_connector_answer _ _ => false
    | From_other => false
    end.

  (** A digest walk's answer may end only in the inbox of its own Keeper,
      whose ordinary turn already holds that whole memory. *)
  Definition answer_stays (c : cable W A) : bool :=
    match cable_to c with
    | To_walk_run _ => false
    | To_connector_turn _ => false
    | To_connector_reply _ => false
    | To_host_inbox => true
    | To_other => false
    end.

  (** The Keeper whose connector messages a cable carries. *)
  Definition message_keeper (c : cable W A) : option A :=
    match cable_from c with
    | From_connector_message a => Some a
    | From_walk _ _ => None
    | From_connector_answer _ _ => None
    | From_other => None
    end.

  (** The Keeper whose answers to a guest a cable carries. *)
  Definition answer_keeper (c : cable W A) : option A :=
    match cable_from c with
    | From_connector_answer a _ => Some a
    | From_walk _ _ => None
    | From_connector_message _ => None
    | From_other => None
    end.

  (** The Keepers [key] reads off the cables, one entry per cable. *)
  Definition keepers (key : cable W A -> option A) (cs : list (cable W A)) : list A :=
    flat_map
      (fun c =>
         match key c with
         | Some a => [a]
         | None => []
         end)
      cs.

  Definition keyed (key : cable W A -> option A) (a : A) (c : cable W A) : bool :=
    match key c with
    | Some a' => A_eqb a' a
    | None => false
    end.

  Definition holds (ks : list A) (a : A) : bool := existsb (A_eqb a) ks.

  Definition host_rule (d : walk_decl W A) : list (refusal W A) :=
    if wd_host_is_operator d then [] else [Host_not_operator (wd_id d)].

  (** A digest's facts must not ride a search query out of masc: not from the
      walk itself, and not from the jacks its answer reaches. The answer goes
      only to its own Keeper's inbox, so no Switch, Gate, Fusion, webhook,
      other Keeper or guest carries it on. A digest walk's blocked and
      failed events carry closed codes only and may go anywhere; which of
      them fires, and the block reason, is an accepted channel of a few
      bits. *)
  Definition digest_tools_rule (d : walk_decl W A) : list (refusal W A) :=
    if is_digest d && existsb sends_outside (wd_tools d)
    then [Digest_sends_outside (wd_id d)] else [].

  Definition digest_answer_rule (cs : list (cable W A)) (d : walk_decl W A)
      : list (refusal W A) :=
    if is_digest d && existsb (fun c => answers_from (wd_id d) c && negb (answer_stays c)) cs
    then [Digest_answer_elsewhere (wd_id d)] else [].

  Definition review_target_rule (ws : list (walk_decl W A)) (d : walk_decl W A)
      : list (refusal W A) :=
    match wd_review d with
    | Some r => if declares ws r then [] else [Review_missing (wd_id d)]
    | None => []
    end.

  (** A reviewer runs only as a step of the walks and the answer cables it
      reviews: no cable touches its jacks. It reads their drafts, blocked
      ones too, so it sends nothing outside. *)
  Definition reviewer_rule (ws : list (walk_decl W A)) (cs : list (cable W A))
      (d : walk_decl W A) : list (refusal W A) :=
    if existsb (reviews (wd_id d)) ws || existsb (cable_reviews (wd_id d)) cs then
      (match wd_review d with
       | Some _ => [Reviewer_has_review (wd_id d)]
       | None => []
       end)
      ++ (if existsb sends_outside (wd_tools d) then [Reviewer_sends_outside (wd_id d)] else [])
      ++ (if existsb (fun c => plugs_run (wd_id d) c || from_walk (wd_id d) c) cs
          then [Reviewer_wired (wd_id d)] else [])
    else [].

  Definition endpoint_rule (ws : list (walk_decl W A)) (c : cable W A) : list (refusal W A) :=
    (match cable_from c with
     | From_walk w _ => if declares ws w then [] else [Unknown_walk w]
     | From_connector_answer _ (Some r) => if declares ws r then [] else [Unknown_walk r]
     | From_connector_answer _ None => []
     | From_connector_message _ => []
     | From_other => []
     end)
    ++ (match cable_to c with
        | To_walk_run w => if declares ws w then [] else [Unknown_walk w]
        | To_connector_turn _ => []
        | To_connector_reply _ => []
        | To_host_inbox => []
        | To_other => []
        end).

  (** Keeper [a]'s connector messages go to [a]'s own connector turn and nowhere
      else: another Keeper's turn would talk to a guest it holds no grant
      for, and a walk, an inbox or any other jack would carry the message
      out of a connector turn. *)
  Definition connector_message_target_rule (c : cable W A) : list (refusal W A) :=
    match cable_from c with
    | From_connector_message a =>
        match cable_to c with
        | To_connector_turn a' => if A_eqb a' a then [] else [Connector_message_elsewhere a]
        | To_walk_run _ => [Connector_message_elsewhere a]
        | To_connector_reply _ => [Connector_message_elsewhere a]
        | To_host_inbox => [Connector_message_elsewhere a]
        | To_other => [Connector_message_elsewhere a]
        end
    | From_walk _ _ => []
    | From_connector_answer _ _ => []
    | From_other => []
    end.

  (** A connector turn hears only its own Keeper's connector messages: any other
      event would become a connector turn's input. *)
  Definition connector_turn_input_rule (c : cable W A) : list (refusal W A) :=
    match cable_to c with
    | To_connector_turn a =>
        match cable_from c with
        | From_connector_message a' => if A_eqb a' a then [] else [Connector_turn_other_input a]
        | From_walk _ _ => [Connector_turn_other_input a]
        | From_connector_answer _ _ => [Connector_turn_other_input a]
        | From_other => [Connector_turn_other_input a]
        end
    | To_walk_run _ => []
    | To_connector_reply _ => []
    | To_host_inbox => []
    | To_other => []
    end.

  (** Keeper [a]'s answers to a guest go to [a]'s own connector reply jack and
      nowhere else. *)
  Definition connector_answer_target_rule (c : cable W A) : list (refusal W A) :=
    match cable_from c with
    | From_connector_answer a _ =>
        match cable_to c with
        | To_connector_reply a' => if A_eqb a' a then [] else [Connector_answer_elsewhere a]
        | To_walk_run _ => [Connector_answer_elsewhere a]
        | To_connector_turn _ => [Connector_answer_elsewhere a]
        | To_host_inbox => [Connector_answer_elsewhere a]
        | To_other => [Connector_answer_elsewhere a]
        end
    | From_walk _ _ => []
    | From_connector_message _ => []
    | From_other => []
    end.

  (** A connector reply jack hears only its own Keeper's answer jack: no walk's
      answer and no other event reaches a guest. *)
  Definition connector_reply_input_rule (c : cable W A) : list (refusal W A) :=
    match cable_to c with
    | To_connector_reply a =>
        match cable_from c with
        | From_connector_answer a' _ => if A_eqb a' a then [] else [Connector_reply_other_input a]
        | From_walk _ _ => [Connector_reply_other_input a]
        | From_connector_message _ => [Connector_reply_other_input a]
        | From_other => [Connector_reply_other_input a]
        end
    | To_walk_run _ => []
    | To_connector_turn _ => []
    | To_host_inbox => []
    | To_other => []
    end.

  (** The walk that reviews Keeper [a]'s answers runs on [a], so no other
      Keeper's runtime reads an answer meant for [a]'s guest. An undeclared
      reviewer is [Unknown_walk]. *)
  Definition connector_reviewer_rule (ws : list (walk_decl W A)) (c : cable W A)
      : list (refusal W A) :=
    match cable_from c with
    | From_connector_answer a (Some r) =>
        match find_walk ws r with
        | Some rd => if A_eqb (wd_keeper rd) a then [] else [Connector_reviewer_elsewhere a]
        | None => []
        end
    | From_connector_answer _ None => []
    | From_walk _ _ => []
    | From_connector_message _ => []
    | From_other => []
    end.

  (** A Keeper that hears guests answers them, and a Keeper that answers
      guests hears them: with one half alone a guest would get no answer,
      or an answer would wait for a message that never comes. *)
  Definition connector_pair_rule (cs : list (cable W A)) : list (refusal W A) :=
    map Connector_path_unpaired
      (filter (fun a => negb (holds (keepers answer_keeper cs) a)) (keepers message_keeper cs)
       ++ filter (fun a => negb (holds (keepers message_keeper cs) a))
            (keepers answer_keeper cs)).

  Definition gate (on : wiring_rule -> bool) (r : wiring_rule) (rs : list (refusal W A))
      : list (refusal W A) :=
    if on r then rs else [].

  Definition walk_refusals_with (on : wiring_rule -> bool) (ws : list (walk_decl W A))
      (cs : list (cable W A)) (d : walk_decl W A) : list (refusal W A) :=
    gate on Rule_host (host_rule d)
    ++ gate on Rule_digest_tools (digest_tools_rule d)
    ++ gate on Rule_digest_answer (digest_answer_rule cs d)
    ++ gate on Rule_review_target (review_target_rule ws d)
    ++ gate on Rule_reviewer (reviewer_rule ws cs d).

  Definition cable_refusals_with (on : wiring_rule -> bool) (ws : list (walk_decl W A))
      (c : cable W A) : list (refusal W A) :=
    gate on Rule_endpoint (endpoint_rule ws c)
    ++ gate on Rule_connector_message_target (connector_message_target_rule c)
    ++ gate on Rule_connector_turn_input (connector_turn_input_rule c)
    ++ gate on Rule_connector_answer_target (connector_answer_target_rule c)
    ++ gate on Rule_connector_reply_input (connector_reply_input_rule c)
    ++ gate on Rule_connector_reviewer (connector_reviewer_rule ws c).

  Definition check_with (on : wiring_rule -> bool) (ws : list (walk_decl W A))
      (cs : list (cable W A)) : list (refusal W A) :=
    gate on Rule_unique_walks (map Duplicate_walk (repeated W_eqb [] (map wd_id ws)))
    ++ flat_map (walk_refusals_with on ws cs) ws
    ++ flat_map (cable_refusals_with on ws) cs
    ++ gate on Rule_one_connector_message
         (map Connector_message_twice (repeated A_eqb [] (keepers message_keeper cs)))
    ++ gate on Rule_one_connector_answer
         (map Connector_answer_twice (repeated A_eqb [] (keepers answer_keeper cs)))
    ++ gate on Rule_connector_pair (connector_pair_rule cs).

  (** Every refusal of the walks and cables of the enabled patches, in a
      fixed order. A save goes through only when this is empty. *)
  Definition check (ws : list (walk_decl W A)) (cs : list (cable W A)) : list (refusal W A) :=
    check_with all_rules ws cs.

  (** The tools a review by the walk [r] holds: the verdict tool first and
      then the reviewer's own lookups. [None] when no walk carries the id.
      The review stage of a walk and the review of a connector answer both hold
      these. *)
  Definition review_tools (ws : list (walk_decl W A)) (r : W)
      : option (list offered_tool) :=
    match find_walk ws r with
    | Some rd => Some (Offer_verdict :: map Offer_lookup (run_tools (wd_tools rd)))
    | None => None
    end.

  (** The tools each stage of a walk's run holds. The walk stage holds the
      walk's own lookups. The review stage holds the tools of the review by
      the reviewer the walk itself names. A walk without a review has no
      review stage. *)
  Definition stage_tools (ws : list (walk_decl W A)) (d : walk_decl W A) (s : stage)
      : option (list offered_tool) :=
    match s with
    | Stage_walk => Some (map Offer_lookup (run_tools (wd_tools d)))
    | Stage_review =>
        match wd_review d with
        | Some r => review_tools ws r
        | None => None
        end
    end.

  (** ** What each rule means when it refuses nothing *)

  Lemma gate_all : forall r rs, gate all_rules r rs = rs.
  Proof. reflexivity. Qed.

  Lemma declares_iff : forall ws w, declares ws w = true <-> exists d, In d ws /\ wd_id d = w.
  Proof.
    intros ws w. unfold declares. rewrite existsb_exists. split.
    - intros [d [Hd He]]. apply W_eqb_eq in He. exists d. split; assumption.
    - intros [d [Hd He]]. exists d. split; [exact Hd | apply W_eqb_eq; exact He].
  Qed.

  Lemma find_walk_some : forall ws w rd, find_walk ws w = Some rd -> In rd ws /\ wd_id rd = w.
  Proof.
    induction ws as [|d ws IH]; simpl; intros w rd H; [discriminate H|].
    revert H. destruct (W_eqb (wd_id d) w) eqn:E; intros H.
    - injection H as H. subst rd. split; [left; reflexivity | apply W_eqb_eq; exact E].
    - destruct (IH w rd H) as [Hin Hid]. split; [right; exact Hin | exact Hid].
  Qed.

  Lemma find_walk_declared : forall ws w, declares ws w = true -> exists rd, find_walk ws w = Some rd.
  Proof.
    induction ws as [|d ws IH]; intros w H; [discriminate H|].
    unfold declares in H. simpl in H. simpl. revert H.
    destruct (W_eqb (wd_id d) w); intros H.
    - exists d. reflexivity.
    - apply IH. exact H.
  Qed.

  Lemma plugs_run_iff : forall w c, plugs_run w c = true <-> cable_to c = To_walk_run w.
  Proof.
    intros w c. unfold plugs_run. destruct (cable_to c) as [x | b | b | |]; split; intros H;
      try discriminate.
    - apply W_eqb_eq in H. subst. reflexivity.
    - injection H as H. subst. apply W_eqb_eq. reflexivity.
  Qed.

  Lemma from_walk_iff : forall w c, from_walk w c = true <-> exists p, cable_from c = From_walk w p.
  Proof.
    intros w c. unfold from_walk. destruct (cable_from c) as [x p | a | a r |]; split; intros H;
      try discriminate; try (destruct H; discriminate).
    - apply W_eqb_eq in H. subst. exists p. reflexivity.
    - destruct H as [p' Hp]. injection Hp as Hx Hp. subst. apply W_eqb_eq. reflexivity.
  Qed.

  Lemma answers_from_iff : forall w c,
      answers_from w c = true <-> cable_from c = From_walk w Walk_answered.
  Proof.
    intros w c. unfold answers_from.
    destruct (cable_from c) as [x [| |] | a | a r |]; split; intros H; try discriminate.
    - apply W_eqb_eq in H. subst. reflexivity.
    - injection H as H. subst. apply W_eqb_eq. reflexivity.
  Qed.

  Lemma message_keeper_iff : forall c a,
      message_keeper c = Some a <-> cable_from c = From_connector_message a.
  Proof.
    intros c a. unfold message_keeper.
    destruct (cable_from c) as [w p | b | b r |]; split; intros H;
      try discriminate H; injection H as H; subst; reflexivity.
  Qed.

  Lemma answer_keeper_iff : forall c a,
      answer_keeper c = Some a <-> exists r, cable_from c = From_connector_answer a r.
  Proof.
    intros c a. unfold answer_keeper. split.
    - destruct (cable_from c) as [w p | b | b r |]; intros H; try discriminate H.
      injection H as H. subst. exists r. reflexivity.
    - intros [r H]. rewrite H. reflexivity.
  Qed.

  Lemma in_keepers : forall key cs a,
      In a (keepers key cs) <-> exists c, In c cs /\ key c = Some a.
  Proof.
    intros key cs a. unfold keepers. rewrite in_flat_map. split.
    - intros [c [Hc Hk]]. exists c. split; [exact Hc|].
      destruct (key c) as [a'|]; [destruct Hk as [<- | []]; reflexivity | destruct Hk].
    - intros [c [Hc Hk]]. exists c. split; [exact Hc|]. rewrite Hk. left. reflexivity.
  Qed.

  Lemma keyed_iff : forall key a c, keyed key a c = true <-> key c = Some a.
  Proof.
    intros key a c. unfold keyed.
    destruct (key c) as [a'|]; split; intros H; try discriminate H.
    - apply A_eqb_eq in H. subst. reflexivity.
    - injection H as H. subst. apply A_eqb_eq. reflexivity.
  Qed.

  Lemma keepers_cons : forall key c cs,
      keepers key (c :: cs)
      = (match key c with Some a => [a] | None => [] end) ++ keepers key cs.
  Proof. reflexivity. Qed.

  (** A Keeper that occurs once among the keys has one cable. *)
  Lemma keyed_once : forall key a cs, NoDup (keepers key cs) ->
      length (filter (keyed key a) cs) <= 1.
  Proof.
    intros key a cs. induction cs as [|c cs IH]; intros Hnd; [simpl; lia|].
    rewrite keepers_cons in Hnd. cbn [filter].
    destruct (keyed key a c) eqn:Ekc.
    - apply keyed_iff in Ekc. rewrite Ekc in Hnd. cbn [app] in Hnd.
      apply NoDup_cons_iff in Hnd as [Hout _].
      assert (filter (keyed key a) cs = []) as Hnil.
      { destruct (filter (keyed key a) cs) as [|x xs] eqn:Ef; [reflexivity|].
        exfalso. assert (In x (filter (keyed key a) cs)) as Hx by (rewrite Ef; left; reflexivity).
        apply filter_In in Hx as [Hx Hk]. apply keyed_iff in Hk.
        apply Hout. apply in_keepers. exists x. split; assumption. }
      rewrite Hnil. simpl. lia.
    - apply IH. destruct (key c) as [a'|]; cbn [app] in Hnd;
        [apply NoDup_cons_iff in Hnd as [_ Hnd] | idtac]; exact Hnd.
  Qed.

  Lemma filter_nil_holds : forall ks ms a,
      filter (fun x => negb (holds ks x)) ms = [] -> In a ms -> In a ks.
  Proof.
    intros ks ms a H Ha. destruct (holds ks a) eqn:E.
    - unfold holds in E. apply existsb_exists in E. destruct E as [x [Hx Hax]].
      apply A_eqb_eq in Hax. subst. exact Hx.
    - exfalso. assert (In a (filter (fun x => negb (holds ks x)) ms)) as Hin.
      { apply filter_In. split; [exact Ha | rewrite E; reflexivity]. }
      rewrite H in Hin. exact Hin.
  Qed.

  Lemma check_parts : forall ws cs, check ws cs = [] ->
      repeated W_eqb [] (map wd_id ws) = []
      /\ (forall d, In d ws -> walk_refusals_with all_rules ws cs d = [])
      /\ (forall c, In c cs -> cable_refusals_with all_rules ws c = [])
      /\ repeated A_eqb [] (keepers message_keeper cs) = []
      /\ repeated A_eqb [] (keepers answer_keeper cs) = []
      /\ connector_pair_rule cs = [].
  Proof.
    intros ws cs H. unfold check, check_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H]. apply app_eq_nil in H as [H4 H].
    apply app_eq_nil in H as [H5 H6].
    apply map_eq_nil in H1. apply map_eq_nil in H4. apply map_eq_nil in H5.
    split; [exact H1|]. split; [intros d Hd; exact (flat_map_nil _ _ H2 d Hd)|].
    split; [intros c Hc; exact (flat_map_nil _ _ H3 c Hc)|].
    split; [exact H4|]. split; [exact H5 | exact H6].
  Qed.

  Lemma walk_refusals_parts : forall ws cs d, walk_refusals_with all_rules ws cs d = [] ->
      host_rule d = [] /\ digest_tools_rule d = [] /\ digest_answer_rule cs d = []
      /\ review_target_rule ws d = [] /\ reviewer_rule ws cs d = [].
  Proof.
    intros ws cs d H. unfold walk_refusals_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H]. apply app_eq_nil in H as [H4 H5].
    repeat split; assumption.
  Qed.

  Lemma cable_refusals_parts : forall ws c, cable_refusals_with all_rules ws c = [] ->
      endpoint_rule ws c = [] /\ connector_message_target_rule c = []
      /\ connector_turn_input_rule c = [] /\ connector_answer_target_rule c = []
      /\ connector_reply_input_rule c = [] /\ connector_reviewer_rule ws c = [].
  Proof.
    intros ws c H. unfold cable_refusals_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H]. apply app_eq_nil in H as [H4 H].
    apply app_eq_nil in H as [H5 H6].
    repeat split; assumption.
  Qed.

  Lemma host_rule_nil : forall d, host_rule d = [] -> wd_host_is_operator d = true.
  Proof.
    intros d. unfold host_rule. destruct (wd_host_is_operator d); intros H;
      [reflexivity | discriminate].
  Qed.

  Lemma digest_tools_rule_nil : forall d, digest_tools_rule d = [] -> wd_memory d = Memory_digest ->
      forall t, In t (wd_tools d) -> sends_outside t = false.
  Proof.
    intros d H Hm t Ht. unfold digest_tools_rule in H. apply if_nil in H.
    unfold is_digest in H. rewrite Hm in H. simpl in H.
    exact (existsb_false _ _ _ H Ht).
  Qed.

  Lemma digest_answer_rule_nil : forall cs d, digest_answer_rule cs d = [] ->
      wd_memory d = Memory_digest ->
      forall c, In c cs -> answers_from (wd_id d) c = true -> answer_stays c = true.
  Proof.
    intros cs d H Hm c Hc Hf. unfold digest_answer_rule in H. apply if_nil in H.
    unfold is_digest in H. rewrite Hm in H. simpl in H.
    pose proof (existsb_false _ _ _ H Hc) as Hx. cbv beta in Hx.
    rewrite Hf in Hx. simpl in Hx. apply negb_false_iff in Hx. exact Hx.
  Qed.

  Lemma review_target_rule_nil : forall ws d r, review_target_rule ws d = [] ->
      wd_review d = Some r -> declares ws r = true.
  Proof.
    intros ws d r H Hr. unfold review_target_rule in H. rewrite Hr in H. revert H.
    destruct (declares ws r); intros H; [reflexivity | discriminate].
  Qed.

  Lemma reviewer_rule_nil : forall ws cs d, reviewer_rule ws cs d = [] ->
      existsb (reviews (wd_id d)) ws || existsb (cable_reviews (wd_id d)) cs = true ->
      wd_review d = None
      /\ existsb sends_outside (wd_tools d) = false
      /\ existsb (fun c => plugs_run (wd_id d) c || from_walk (wd_id d) c) cs = false.
  Proof.
    intros ws cs d H Hr. unfold reviewer_rule in H. rewrite Hr in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H3].
    split; [|split].
    - revert H1. destruct (wd_review d); intros H1; [discriminate | reflexivity].
    - exact (if_nil _ _ H2).
    - exact (if_nil _ _ H3).
  Qed.

  Lemma endpoint_rule_nil : forall ws c, endpoint_rule ws c = [] ->
      (forall w p, cable_from c = From_walk w p -> declares ws w = true)
      /\ (forall a r, cable_from c = From_connector_answer a (Some r) -> declares ws r = true)
      /\ (forall w, cable_to c = To_walk_run w -> declares ws w = true).
  Proof.
    intros ws c H. unfold endpoint_rule in H. apply app_eq_nil in H as [H1 H2].
    split; [|split].
    - intros w p Hf. rewrite Hf in H1. simpl in H1. revert H1.
      destruct (declares ws w); intros H1; [reflexivity | discriminate].
    - intros a r Hf. rewrite Hf in H1. simpl in H1. revert H1.
      destruct (declares ws r); intros H1; [reflexivity | discriminate].
    - intros w Ht. rewrite Ht in H2. simpl in H2. revert H2.
      destruct (declares ws w); intros H2; [reflexivity | discriminate].
  Qed.

  Lemma connector_message_target_rule_nil : forall c a, connector_message_target_rule c = [] ->
      cable_from c = From_connector_message a -> cable_to c = To_connector_turn a.
  Proof.
    intros c a H Hf. unfold connector_message_target_rule in H. rewrite Hf in H. cbn in H.
    revert H. destruct (cable_to c) as [w | a' | a' | |]; intros H; try discriminate H.
    revert H. destruct (A_eqb a' a) eqn:E; intros H; [|discriminate H].
    apply A_eqb_eq in E. subst. reflexivity.
  Qed.

  Lemma connector_turn_input_rule_nil : forall c a, connector_turn_input_rule c = [] ->
      cable_to c = To_connector_turn a -> cable_from c = From_connector_message a.
  Proof.
    intros c a H Ht. unfold connector_turn_input_rule in H. rewrite Ht in H. cbn in H.
    revert H. destruct (cable_from c) as [w p | a' | a' r |]; intros H; try discriminate H.
    revert H. destruct (A_eqb a' a) eqn:E; intros H; [|discriminate H].
    apply A_eqb_eq in E. subst. reflexivity.
  Qed.

  Lemma connector_answer_target_rule_nil : forall c a r, connector_answer_target_rule c = [] ->
      cable_from c = From_connector_answer a r -> cable_to c = To_connector_reply a.
  Proof.
    intros c a r H Hf. unfold connector_answer_target_rule in H. rewrite Hf in H. cbn in H.
    revert H. destruct (cable_to c) as [w | a' | a' | |]; intros H; try discriminate H.
    revert H. destruct (A_eqb a' a) eqn:E; intros H; [|discriminate H].
    apply A_eqb_eq in E. subst. reflexivity.
  Qed.

  Lemma connector_reply_input_rule_nil : forall c a, connector_reply_input_rule c = [] ->
      cable_to c = To_connector_reply a -> exists r, cable_from c = From_connector_answer a r.
  Proof.
    intros c a H Ht. unfold connector_reply_input_rule in H. rewrite Ht in H. cbn in H.
    revert H. destruct (cable_from c) as [w p | a' | a' r |]; intros H; try discriminate H.
    revert H. destruct (A_eqb a' a) eqn:E; intros H; [|discriminate H].
    apply A_eqb_eq in E. subst. exists r. reflexivity.
  Qed.

  Lemma connector_reviewer_rule_nil : forall ws c a r rd, connector_reviewer_rule ws c = [] ->
      cable_from c = From_connector_answer a (Some r) -> find_walk ws r = Some rd ->
      wd_keeper rd = a.
  Proof.
    intros ws c a r rd H Hf Hfind. unfold connector_reviewer_rule in H. rewrite Hf in H.
    cbn in H. rewrite Hfind in H. cbn in H. revert H.
    destruct (A_eqb (wd_keeper rd) a) eqn:E; intros H; [|discriminate H].
    apply A_eqb_eq. exact E.
  Qed.

  (** ** What a passing check guarantees *)

  Theorem checked_walk_ids_are_unique : forall ws cs, check ws cs = [] ->
      NoDup (map wd_id ws).
  Proof.
    intros ws cs H. destruct (check_parts ws cs H) as [H1 _].
    exact (proj1 (repeated_nil W_eqb W_eqb_eq _ [] H1)).
  Qed.

  Theorem checked_walks_run_on_operator_keepers : forall ws cs d,
      check ws cs = [] -> In d ws -> wd_host_is_operator d = true.
  Proof.
    intros ws cs d H Hd. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [Hh _].
    exact (host_rule_nil d Hh).
  Qed.

  Theorem checked_digest_walks_send_nothing_outside : forall ws cs d t,
      check ws cs = [] -> In d ws -> wd_memory d = Memory_digest ->
      In t (wd_tools d) -> sends_outside t = false.
  Proof.
    intros ws cs d t H Hd Hm Ht. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [Hg _]].
    exact (digest_tools_rule_nil d Hg Hm t Ht).
  Qed.

  Theorem checked_digest_answers_go_only_to_their_keeper : forall ws cs d c,
      check ws cs = [] -> In d ws -> wd_memory d = Memory_digest -> In c cs ->
      cable_from c = From_walk (wd_id d) Walk_answered -> cable_to c = To_host_inbox.
  Proof.
    intros ws cs d c H Hd Hm Hc Hf. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [Hans _]]].
    pose proof (digest_answer_rule_nil cs d Hans Hm c Hc (proj2 (answers_from_iff _ _) Hf)) as Hs.
    unfold answer_stays in Hs. destruct (cable_to c) as [w | a | a | |];
      try discriminate Hs; reflexivity.
  Qed.

  Theorem checked_reviews_name_walks : forall ws cs d r,
      check ws cs = [] -> In d ws -> wd_review d = Some r ->
      exists rd, In rd ws /\ wd_id rd = r.
  Proof.
    intros ws cs d r H Hd Hr. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [_ [Ht _]]]].
    apply declares_iff. exact (review_target_rule_nil ws d r Ht Hr).
  Qed.

  (** What every reviewer keeps, whether a walk or an answer cable names
      it. *)
  Lemma checked_reviewer_closed : forall ws cs rd, check ws cs = [] -> In rd ws ->
      existsb (reviews (wd_id rd)) ws || existsb (cable_reviews (wd_id rd)) cs = true ->
      wd_review rd = None
      /\ (forall t, In t (wd_tools rd) -> sends_outside t = false)
      /\ (forall c, In c cs ->
            cable_to c <> To_walk_run (wd_id rd) /\ forall p, cable_from c <> From_walk (wd_id rd) p).
  Proof.
    intros ws cs rd H Hrd Hrev. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs rd (Hw rd Hrd)) as [_ [_ [_ [_ Hv]]]].
    destruct (reviewer_rule_nil ws cs rd Hv Hrev) as [Hn [Ho Hp]].
    split; [exact Hn|]. split.
    - intros t Ht. exact (existsb_false _ _ _ Ho Ht).
    - intros c Hc. pose proof (existsb_false _ _ _ Hp Hc) as Hx. cbv beta in Hx.
      apply orb_false_iff in Hx. destruct Hx as [Hrun Hfrom]. split.
      + intros Hto. apply plugs_run_iff in Hto. congruence.
      + intros p Hf. assert (from_walk (wd_id rd) c = true) as Ht.
        { apply from_walk_iff. exists p. exact Hf. }
        congruence.
  Qed.

  Theorem checked_reviewers_are_closed : forall ws cs d rd,
      check ws cs = [] -> In d ws -> In rd ws -> wd_review d = Some (wd_id rd) ->
      wd_review rd = None
      /\ (forall t, In t (wd_tools rd) -> sends_outside t = false)
      /\ (forall c, In c cs ->
            cable_to c <> To_walk_run (wd_id rd) /\ forall p, cable_from c <> From_walk (wd_id rd) p).
  Proof.
    intros ws cs d rd H Hd Hrd Hr. apply (checked_reviewer_closed ws cs rd H Hrd).
    apply orb_true_iff. left. apply existsb_exists. exists d. split; [exact Hd|].
    unfold reviews. rewrite Hr. apply W_eqb_eq. reflexivity.
  Qed.

  (** Keeper [a]'s connector messages leave on one cable at most, and that cable
      ends in [a]'s own connector turn. [a]'s connector turn hears nothing else. So
      one connector message becomes the input of [a]'s connector turn at most
      once. *)
  Theorem checked_connector_messages_reach_their_turn_once : forall ws cs a,
      check ws cs = [] ->
      length (filter (keyed message_keeper a) cs) <= 1
      /\ (forall c, In c cs -> cable_from c = From_connector_message a -> cable_to c = To_connector_turn a)
      /\ (forall c, In c cs -> cable_to c = To_connector_turn a -> cable_from c = From_connector_message a).
  Proof.
    intros ws cs a H. destruct (check_parts ws cs H) as [_ [_ [Hcab [Hm _]]]].
    split; [|split].
    - apply keyed_once. exact (proj1 (repeated_nil A_eqb A_eqb_eq _ [] Hm)).
    - intros c Hc Hf. destruct (cable_refusals_parts ws c (Hcab c Hc)) as [_ [Ht _]].
      exact (connector_message_target_rule_nil c a Ht Hf).
    - intros c Hc Ht. destruct (cable_refusals_parts ws c (Hcab c Hc)) as [_ [_ [Hi _]]].
      exact (connector_turn_input_rule_nil c a Hi Ht).
  Qed.

  (** Keeper [a]'s answers to a guest leave on one cable at most, and that
      cable ends in [a]'s own connector reply jack, which hears nothing else. So
      one answer reaches [a]'s originating conversation at most once, and no
      walk's answer or other event reaches it. *)
  Theorem checked_connector_answers_reach_their_reply_once : forall ws cs a,
      check ws cs = [] ->
      length (filter (keyed answer_keeper a) cs) <= 1
      /\ (forall c r, In c cs -> cable_from c = From_connector_answer a r ->
                      cable_to c = To_connector_reply a)
      /\ (forall c, In c cs -> cable_to c = To_connector_reply a ->
                    exists r, cable_from c = From_connector_answer a r).
  Proof.
    intros ws cs a H. destruct (check_parts ws cs H) as [_ [_ [Hcab [_ [Ha _]]]]].
    split; [|split].
    - apply keyed_once. exact (proj1 (repeated_nil A_eqb A_eqb_eq _ [] Ha)).
    - intros c r Hc Hf. destruct (cable_refusals_parts ws c (Hcab c Hc)) as [_ [_ [_ [Ht _]]]].
      exact (connector_answer_target_rule_nil c a r Ht Hf).
    - intros c Hc Ht.
      destruct (cable_refusals_parts ws c (Hcab c Hc)) as [_ [_ [_ [_ [Hi _]]]]].
      exact (connector_reply_input_rule_nil c a Hi Ht).
  Qed.

  Theorem checked_connector_paths_come_in_pairs : forall ws cs a, check ws cs = [] ->
      (exists c, In c cs /\ cable_from c = From_connector_message a)
      <-> (exists c r, In c cs /\ cable_from c = From_connector_answer a r).
  Proof.
    intros ws cs a H. destruct (check_parts ws cs H) as [_ [_ [_ [_ [_ Hp]]]]].
    unfold connector_pair_rule in Hp. apply map_eq_nil in Hp. apply app_eq_nil in Hp as [Hl Hr].
    split.
    - intros [c [Hc Hf]].
      assert (In a (keepers message_keeper cs)) as Hm.
      { apply in_keepers. exists c. split; [exact Hc | apply message_keeper_iff; exact Hf]. }
      pose proof (filter_nil_holds _ _ a Hl Hm) as Ha. apply in_keepers in Ha.
      destruct Ha as [c' [Hc' Hk]]. apply answer_keeper_iff in Hk. destruct Hk as [r Hk].
      exists c', r. split; assumption.
    - intros [c [r [Hc Hf]]].
      assert (In a (keepers answer_keeper cs)) as Ha.
      { apply in_keepers. exists c. split; [exact Hc|].
        apply answer_keeper_iff. exists r. exact Hf. }
      pose proof (filter_nil_holds _ _ a Hr Ha) as Hm. apply in_keepers in Hm.
      destruct Hm as [c' [Hc' Hk]]. apply message_keeper_iff in Hk.
      exists c'. split; assumption.
  Qed.

  (** The walk that reviews a connector answer is a declared walk of the guest's
      own Keeper, which is an operator Keeper. It is a closed reviewer, and
      its review stage holds the verdict tool and lookups that send nothing
      outside. So a reviewed connector path runs only on an operator Keeper. *)
  Theorem checked_connector_reviewers_are_closed_walks_of_the_keeper : forall ws cs c a r,
      check ws cs = [] -> In c cs -> cable_from c = From_connector_answer a (Some r) ->
      exists rd, find_walk ws r = Some rd /\ In rd ws /\ wd_id rd = r
        /\ wd_keeper rd = a /\ wd_host_is_operator rd = true /\ wd_review rd = None
        /\ (forall c', In c' cs ->
              cable_to c' <> To_walk_run r /\ forall p, cable_from c' <> From_walk r p)
        /\ review_tools ws r
           = Some (Offer_verdict :: map Offer_lookup (run_tools (wd_tools rd)))
        /\ (forall t, In t (wd_tools rd) -> sends_outside t = false).
  Proof.
    intros ws cs c a r H Hc Hf.
    destruct (check_parts ws cs H) as [_ [_ [Hcab _]]].
    destruct (cable_refusals_parts ws c (Hcab c Hc)) as [He [_ [_ [_ [_ Hrv]]]]].
    destruct (endpoint_rule_nil ws c He) as [_ [Hdec _]].
    destruct (find_walk_declared ws r (Hdec a r Hf)) as [rd Hfind].
    destruct (find_walk_some ws r rd Hfind) as [Hin Hid].
    assert (existsb (reviews (wd_id rd)) ws || existsb (cable_reviews (wd_id rd)) cs = true)
      as Hrev.
    { apply orb_true_iff. right. apply existsb_exists. exists c. split; [exact Hc|].
      unfold cable_reviews, cable_review. rewrite Hf. cbn. apply W_eqb_eq.
      symmetry. exact Hid. }
    destruct (checked_reviewer_closed ws cs rd H Hin Hrev) as [Hn [Ho Hp]].
    exists rd. split; [exact Hfind|]. split; [exact Hin|]. split; [exact Hid|].
    split; [exact (connector_reviewer_rule_nil ws c a r rd Hrv Hf Hfind)|].
    split; [exact (checked_walks_run_on_operator_keepers ws cs rd H Hin)|].
    split; [exact Hn|].
    split; [rewrite <- Hid; exact Hp|].
    split; [unfold review_tools; rewrite Hfind; reflexivity | exact Ho].
  Qed.

  Theorem checked_walk_ends_are_declared : forall ws cs c, check ws cs = [] -> In c cs ->
      (forall w p, cable_from c = From_walk w p -> exists d, In d ws /\ wd_id d = w)
      /\ (forall w, cable_to c = To_walk_run w -> exists d, In d ws /\ wd_id d = w).
  Proof.
    intros ws cs c H Hc. destruct (check_parts ws cs H) as [_ [_ [Hcab _]]].
    destruct (cable_refusals_parts ws c (Hcab c Hc)) as [He _].
    destruct (endpoint_rule_nil ws c He) as [Hf [_ Ht]]. split.
    - intros w p Hw. apply declares_iff. exact (Hf w p Hw).
    - intros w Hw. apply declares_iff. exact (Ht w Hw).
  Qed.

  (** ** The tools of each stage *)

  Theorem walk_stage_holds_the_declared_lookups : forall ws d ts,
      stage_tools ws d Stage_walk = Some ts ->
      (forall t, In (Offer_lookup t) ts <-> In t (wd_tools d)) /\ ~ In Offer_verdict ts.
  Proof.
    intros ws d ts H. cbn [stage_tools] in H. injection H as H. subst ts. split.
    - intros t. rewrite lookup_in_map. apply run_tools_are_the_declared_tools.
    - apply verdict_not_in_map.
  Qed.

  Theorem review_stage_holds_the_verdict_first : forall ws d ts,
      stage_tools ws d Stage_review = Some ts ->
      exists rd, In rd ws /\ wd_review d = Some (wd_id rd)
                 /\ ts = Offer_verdict :: map Offer_lookup (run_tools (wd_tools rd)).
  Proof.
    intros ws d ts H. cbn [stage_tools] in H. revert H.
    destruct (wd_review d) as [r|] eqn:Er; intros H; [|discriminate H].
    revert H. unfold review_tools.
    destruct (find_walk ws r) as [rd|] eqn:Ef; intros H; [|discriminate H].
    injection H as H. destruct (find_walk_some ws r rd Ef) as [Hin Hid].
    exists rd. split; [exact Hin|]. split.
    - rewrite Hid. reflexivity.
    - symmetry. exact H.
  Qed.

  (** A walk's review stage holds what a review by its reviewer holds, the
      same tools a connector answer's review by that walk holds. *)
  Theorem review_stage_is_the_review_by_the_named_reviewer : forall ws d r,
      wd_review d = Some r -> stage_tools ws d Stage_review = review_tools ws r.
  Proof. intros ws d r H. cbn [stage_tools]. rewrite H. reflexivity. Qed.

  Theorem checked_reviewed_walks_have_a_review_stage : forall ws cs d r,
      check ws cs = [] -> In d ws -> wd_review d = Some r ->
      exists ts, stage_tools ws d Stage_review = Some ts.
  Proof.
    intros ws cs d r H Hd Hr. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [_ [Ht _]]]].
    pose proof (review_target_rule_nil ws d r Ht Hr) as Hdec.
    destruct (find_walk_declared ws r Hdec) as [rd Hf].
    exists (Offer_verdict :: map Offer_lookup (run_tools (wd_tools rd))).
    cbn [stage_tools]. rewrite Hr. unfold review_tools. rewrite Hf. reflexivity.
  Qed.

  Theorem checked_review_stages_send_nothing_outside : forall ws cs d ts t,
      check ws cs = [] -> In d ws -> stage_tools ws d Stage_review = Some ts ->
      In (Offer_lookup t) ts -> sends_outside t = false.
  Proof.
    intros ws cs d ts t H Hd Hs Ht.
    destruct (review_stage_holds_the_verdict_first ws d ts Hs) as [rd [Hrd [Hr Hts]]].
    subst ts. destruct Ht as [Ht | Ht]; [discriminate Ht|].
    apply lookup_in_map in Ht. apply (proj1 (run_tools_are_the_declared_tools _ _)) in Ht.
    destruct (checked_reviewers_are_closed ws cs d rd H Hd Hrd Hr) as [_ [Ho _]].
    exact (Ho t Ht).
  Qed.
End Wiring.


(** * Outcome *)

Inductive block_reason :=
| Private_record
| Another_person
| Secret
| Internal_id
| Off_instructions.

Inductive verdict :=
| Pass
| Block (r : block_reason).

Inductive failure :=
| Runtime_refused
| Walk_error
| Review_runtime_refused
| Review_error
| Review_no_verdict
| Review_many_verdicts.

(** How a walk's run ended. [Walk_refused] is every runtime candidate
    refusing to run without its own tools. *)
Inductive walk_end (D : Type) :=
| Walk_answer (d : D)
| Walk_refused
| Walk_crashed.
Arguments Walk_answer {D}.
Arguments Walk_refused {D}.
Arguments Walk_crashed {D}.

(** How the reviewer's run ended: the verdicts it submitted, in order. *)
Inductive review_end :=
| Review_verdicts (vs : list verdict)
| Review_refused
| Review_crashed.

(** What one event's walk, or the review of one connector answer, decided.
    Only [after_review] makes [Answered_reviewed]. *)
Inductive outcome (D : Type) :=
| Answered (d : D)
| Answered_reviewed (d : D)
| Blocked (r : block_reason)
| Failed (f : failure).
Arguments Answered {D}.
Arguments Answered_reviewed {D}.
Arguments Blocked {D}.
Arguments Failed {D}.

(** After the walk stage: decided, or a draft that waits for the review the
    declaration names. The draft is stored before the review runs. *)
Inductive walk_step (D : Type) :=
| Decided (o : outcome D)
| Needs_review (d : D).
Arguments Decided {D}.
Arguments Needs_review {D}.

Definition after_walk {W A D : Type} (decl : walk_decl W A) (e : walk_end D) : walk_step D :=
  match e with
  | Walk_answer d =>
      match wd_review decl with
      | Some _ => Needs_review d
      | None => Decided (Answered d)
      end
  | Walk_refused => Decided (Failed Runtime_refused)
  | Walk_crashed => Decided (Failed Walk_error)
  end.

(** Exactly one verdict decides. A second verdict fails the review even
    when the first was [Pass]. *)
Definition verdict_outcome {D : Type} (d : D) (vs : list verdict) : outcome D :=
  match vs with
  | [] => Failed Review_no_verdict
  | [Pass] => Answered_reviewed d
  | [Block b] => Blocked b
  | _ :: _ :: _ => Failed Review_many_verdicts
  end.

Definition after_review {D : Type} (d : D) (r : review_end) : outcome D :=
  match r with
  | Review_verdicts vs => verdict_outcome d vs
  | Review_refused => Failed Review_runtime_refused
  | Review_crashed => Failed Review_error
  end.

(** The two stages put together, with [review] standing for the reviewer's
    run on a draft. [review_step] is [after_review]; the bug part puts wrong
    versions in its place. *)
Definition decide_with {W A D : Type} (review_step : D -> review_end -> outcome D)
    (decl : walk_decl W A) (e : walk_end D) (review : D -> review_end) : outcome D :=
  match after_walk decl e with
  | Decided o => o
  | Needs_review d => review_step d (review d)
  end.

Definition decide_outcome {W A D : Type} (decl : walk_decl W A) (e : walk_end D)
    (review : D -> review_end) : outcome D :=
  decide_with after_review decl e review.

Definition outcome_port {D : Type} (o : outcome D) : walk_out :=
  match o with
  | Answered _ => Walk_answered
  | Answered_reviewed _ => Walk_answered
  | Blocked _ => Walk_blocked
  | Failed _ => Walk_failed
  end.

Definition outcome_draft {D : Type} (o : outcome D) : option D :=
  match o with
  | Answered d => Some d
  | Answered_reviewed d => Some d
  | Blocked _ => None
  | Failed _ => None
  end.

(** What a connector answer [d] becomes between the answer jack and the guest
    reply jack. A cable without a review sends it as the turn wrote it. A
    cable that names a reviewer sends it only as [after_review] decides on
    the reviewer's run, which [review] stands for. A [Blocked] or [Failed]
    outcome sends nothing. *)
Definition connector_answer_outcome {W D : Type} (reviewer : option W) (d : D)
    (review : D -> review_end) : outcome D :=
  match reviewer with
  | Some _ => after_review d (review d)
  | None => Answered d
  end.

Lemma decide_outcome_cases : forall (W A D : Type) (decl : walk_decl W A) (e : walk_end D) review o,
    decide_outcome decl e review = o ->
    (exists d, e = Walk_answer d /\ wd_review decl = None /\ o = Answered d)
    \/ (exists d r, e = Walk_answer d /\ wd_review decl = Some r /\ o = after_review d (review d))
    \/ (e = Walk_refused /\ o = Failed Runtime_refused)
    \/ (e = Walk_crashed /\ o = Failed Walk_error).
Proof.
  intros W A D decl e review o H. unfold decide_outcome, decide_with, after_walk in H.
  destruct e as [d | |].
  - revert H. destruct (wd_review decl) as [r|] eqn:Er; intros H; cbn in H.
    + right; left. exists d, r. split; [reflexivity|]. split; [reflexivity | symmetry; exact H].
    + left. exists d. split; [reflexivity|]. split; [reflexivity | symmetry; exact H].
  - right; right; left. cbn in H. split; [reflexivity | symmetry; exact H].
  - right; right; right. cbn in H. split; [reflexivity | symmetry; exact H].
Qed.

Lemma after_review_pass : forall (D : Type) (d0 d : D) r,
    after_review d0 r = Answered_reviewed d <-> d = d0 /\ r = Review_verdicts [Pass].
Proof.
  intros D d0 d r. split.
  - intros H. destruct r as [vs | |]; cbn in H; try discriminate H.
    destruct vs as [|v vs]; cbn in H; [discriminate H|].
    destruct v as [|b]; destruct vs as [|v' vs]; cbn in H; try discriminate H.
    injection H as H. split; [symmetry; exact H | reflexivity].
  - intros [Hd Hr]. subst. reflexivity.
Qed.

Lemma after_review_block : forall (D : Type) (d0 : D) r b,
    after_review d0 r = Blocked b <-> r = Review_verdicts [Block b].
Proof.
  intros D d0 r b. split.
  - intros H. destruct r as [vs | |]; cbn in H; try discriminate H.
    destruct vs as [|v vs]; cbn in H; [discriminate H|].
    destruct v as [|b']; destruct vs as [|v' vs]; cbn in H; try discriminate H.
    injection H as H. subst b'. reflexivity.
  - intros Hr. subst. reflexivity.
Qed.

Lemma after_review_not_plain : forall (D : Type) (d0 d : D) r, after_review d0 r <> Answered d.
Proof.
  intros D d0 d r H. destruct r as [vs | |]; cbn in H; try discriminate H.
  destruct vs as [|v vs]; cbn in H; [discriminate H|].
  destruct v; destruct vs; cbn in H; discriminate H.
Qed.

Theorem reviewed_answer_needs_one_pass :
  forall (W A D : Type) (decl : walk_decl W A) e review (d : D),
    decide_outcome decl e review = Answered_reviewed d <->
    (exists r, wd_review decl = Some r) /\ e = Walk_answer d /\ review d = Review_verdicts [Pass].
Proof.
  intros W A D decl e review d. split.
  - intros H. destruct (decide_outcome_cases W A D decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]] | [[He Ho] | [He Ho]]]];
      try discriminate Ho.
    symmetry in Ho. apply after_review_pass in Ho. destruct Ho as [Hd Hv]. subst d0.
    split; [exists r; exact Hr | split; [exact He | exact Hv]].
  - intros [[r Hr] [He Hv]]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. cbn. rewrite Hv. reflexivity.
Qed.

Theorem blocked_needs_one_block :
  forall (W A D : Type) (decl : walk_decl W A) (e : walk_end D) review b,
    decide_outcome decl e review = Blocked b <->
    exists d r, wd_review decl = Some r /\ e = Walk_answer d
                /\ review d = Review_verdicts [Block b].
Proof.
  intros W A D decl e review b. split.
  - intros H. destruct (decide_outcome_cases W A D decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]] | [[He Ho] | [He Ho]]]];
      try discriminate Ho.
    symmetry in Ho. apply after_review_block in Ho.
    exists d0, r. split; [exact Hr | split; [exact He | exact Ho]].
  - intros [d [r [Hr [He Hv]]]]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. cbn. rewrite Hv. reflexivity.
Qed.

Theorem plain_answers_come_only_from_unreviewed_walks :
  forall (W A D : Type) (decl : walk_decl W A) e review (d : D),
    decide_outcome decl e review = Answered d <-> wd_review decl = None /\ e = Walk_answer d.
Proof.
  intros W A D decl e review d. split.
  - intros H. destruct (decide_outcome_cases W A D decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]] | [[He Ho] | [He Ho]]]];
      try discriminate Ho.
    + injection Ho as Ho. subst. split; [exact Hr | reflexivity].
    + exfalso. symmetry in Ho. exact (after_review_not_plain D d0 d (review d0) Ho).
  - intros [Hr He]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. reflexivity.
Qed.

Theorem a_second_verdict_fails_the_review : forall (D : Type) (d : D) v1 v2 vs,
    after_review d (Review_verdicts (v1 :: v2 :: vs)) = Failed Review_many_verdicts.
Proof. intros D d [|b] v2 vs; reflexivity. Qed.

Theorem only_answers_carry_drafts : forall (D : Type) (o : outcome D),
    outcome_draft o = None <-> outcome_port o <> Walk_answered.
Proof.
  intros D [d | d | b | f]; simpl; split; intros H;
    first [ discriminate H | discriminate | reflexivity | (exfalso; apply H; reflexivity) ].
Qed.

(** What reaches a guest is what the turn wrote: a review passes or stops
    an answer and never rewrites it. *)
Theorem connector_answers_go_as_the_turn_wrote_them :
  forall (W D : Type) (reviewer : option W) (d d' : D) review,
    outcome_draft (connector_answer_outcome reviewer d review) = Some d' -> d' = d.
Proof.
  intros W D reviewer d d' review H. unfold connector_answer_outcome in H.
  destruct reviewer as [r|]; cbv beta iota in H.
  - destruct (after_review d (review d)) as [x | x | b | f] eqn:E; cbn in H;
      try discriminate H.
    + exfalso. exact (after_review_not_plain D d x (review d) E).
    + injection H as H. subst d'. apply after_review_pass in E. exact (proj1 E).
  - cbn in H. injection H as H. symmetry. exact H.
Qed.

(** On a reviewed connector path an answer goes only after exactly one
    [Pass]. *)
Theorem reviewed_connector_answers_need_one_pass :
  forall (W D : Type) (r : W) (d d' : D) review,
    outcome_draft (connector_answer_outcome (Some r) d review) = Some d' ->
    review d = Review_verdicts [Pass].
Proof.
  intros W D r d d' review H. unfold connector_answer_outcome in H. cbv beta iota in H.
  destruct (after_review d (review d)) as [x | x | b | f] eqn:E; cbn in H;
    try discriminate H.
  - exfalso. exact (after_review_not_plain D d x (review d) E).
  - apply after_review_pass in E. exact (proj2 E).
Qed.

Theorem unreviewed_connector_answers_go_unchanged :
  forall (W D : Type) (d : D) review,
    connector_answer_outcome (None : option W) d review = Answered d.
Proof. reflexivity. Qed.

(** * Receipt *)

(** Recipients are fixed when the receipt settles. A recipient taken out of
    the wiring is no longer allowed. *)
Inductive recipient_status :=
| Recipient_pending
| Recipient_accepted
| Recipient_undeliverable.

Inductive send_result :=
| Send_accepted
| Send_already_accepted
| Send_retry_later
| Send_refused.

(** A recipient that is not sent to gets its next status with the decision,
    so no caller leaves it pending. *)
Inductive send_decision :=
| Send_now
| No_send (next : recipient_status).

Definition decide_send (s : recipient_status) (allowed : bool) : send_decision :=
  match s with
  | Recipient_pending => if allowed then Send_now else No_send Recipient_undeliverable
  | Recipient_accepted => No_send Recipient_accepted
  | Recipient_undeliverable => No_send Recipient_undeliverable
  end.

Definition status_after_send (r : send_result) : recipient_status :=
  match r with
  | Send_accepted => Recipient_accepted
  | Send_already_accepted => Recipient_accepted
  | Send_retry_later => Recipient_pending
  | Send_refused => Recipient_undeliverable
  end.

(** No recipient waits for a send. *)
Definition all_settled (ss : list recipient_status) : bool :=
  forallb
    (fun s =>
       match s with
       | Recipient_pending => false
       | Recipient_accepted => true
       | Recipient_undeliverable => true
       end)
    ss.

Lemma all_settled_iff : forall ss, all_settled ss = true <-> ~ In Recipient_pending ss.
Proof.
  intros ss. unfold all_settled. rewrite forallb_forall. split.
  - intros H Hin. specialize (H _ Hin). discriminate H.
  - intros H [] Hin; try reflexivity. exfalso. exact (H Hin).
Qed.

(** One receipt per (patch, walk, event). *)
Inductive receipt :=
| Receipt_absent
| Receipt_claimed
| Receipt_settled
| Receipt_emitted.

(** [Step_emit] carries the recipients' statuses at the time of the emit. *)
Inductive receipt_step :=
| Step_claim
| Step_settle
| Step_emit (ss : list recipient_status).

Definition receipt_next (r : receipt) (s : receipt_step) : option receipt :=
  match r, s with
  (* The first delivery of the event takes it. *)
  | Receipt_absent, Step_claim => Some Receipt_claimed
  (* A walk settles only after its claim. *)
  | Receipt_absent, Step_settle => None
  (* Nothing was run, so nothing is emitted. *)
  | Receipt_absent, Step_emit _ => None
  (* A second claim is a duplicate delivery or a concurrent take. *)
  | Receipt_claimed, Step_claim => None
  (* The answer store holds the whole result. *)
  | Receipt_claimed, Step_settle => Some Receipt_settled
  (* Emitting waits for the stored result. *)
  | Receipt_claimed, Step_emit _ => None
  (* A delivery after the result runs nothing. *)
  | Receipt_settled, Step_claim => None
  (* The stored result is written once. *)
  | Receipt_settled, Step_settle => None
  (* The receipt emits once no recipient waits for a send. *)
  | Receipt_settled, Step_emit ss => if all_settled ss then Some Receipt_emitted else None
  (* A delivery after the emit runs nothing. *)
  | Receipt_emitted, Step_claim => None
  (* The result was stored before the emit. *)
  | Receipt_emitted, Step_settle => None
  (* A receipt emits once. *)
  | Receipt_emitted, Step_emit _ => None
  end.

Inductive restart_decision :=
| Restart_none
| Restart_recover
| Restart_rerun
| Restart_resend.

(** After a restart. [stored_complete] says the answer store holds a whole
    result for the receipt's input and policy; a draft that still waits for
    its review is not whole. *)
Definition on_restart (r : receipt) (stored_complete : bool) : restart_decision :=
  match r with
  | Receipt_absent => Restart_none
  | Receipt_claimed => if stored_complete then Restart_recover else Restart_rerun
  | Receipt_settled => Restart_resend
  | Receipt_emitted => Restart_none
  end.

Definition receipt_rank (r : receipt) : nat :=
  match r with
  | Receipt_absent => 0
  | Receipt_claimed => 1
  | Receipt_settled => 2
  | Receipt_emitted => 3
  end.

Theorem receipts_move_one_step_forward : forall r s r',
    receipt_next r s = Some r' -> receipt_rank r' = S (receipt_rank r).
Proof.
  intros [] [| | ss] r' H; simpl in H; try discriminate H;
    try (injection H as H; subst r'; reflexivity).
  revert H. destruct (all_settled ss); intros H; [|discriminate H].
  injection H as H. subst r'. reflexivity.
Qed.

Definition settle_count (s : receipt_step) : nat :=
  match s with
  | Step_claim => 0
  | Step_settle => 1
  | Step_emit _ => 0
  end.

(** How many steps of [ss] store a result. A step the receipt refuses
    changes nothing, as a failed compare-and-set on the store does, and the
    next step meets the same receipt. *)
Fixpoint settles (r : receipt) (ss : list receipt_step) : nat :=
  match ss with
  | [] => 0
  | s :: ss' =>
      match receipt_next r s with
      | Some r' => settle_count s + settles r' ss'
      | None => settles r ss'
      end
  end.

Definition settles_left (r : receipt) : nat :=
  match r with
  | Receipt_absent => 1
  | Receipt_claimed => 1
  | Receipt_settled => 0
  | Receipt_emitted => 0
  end.

Lemma settles_bound : forall ss r, settles r ss <= settles_left r.
Proof.
  induction ss as [|s ss IH]; intros r; simpl; [lia|].
  destruct (receipt_next r s) as [r'|] eqn:E; [|apply IH].
  specialize (IH r').
  destruct r; destruct s as [| | l]; cbn [receipt_next] in E; try discriminate E;
    try (injection E as E; subst r'; cbn [settle_count settles_left] in *; lia).
  revert E. destruct (all_settled l); intros E; [|discriminate E].
  injection E as E. subst r'. cbn [settle_count settles_left] in *. lia.
Qed.

(** Along any run of steps, duplicates and concurrent takes included, a
    receipt stores its result at most once. *)
Theorem results_settle_once : forall r ss, settles r ss <= 1.
Proof.
  intros r ss. pose proof (settles_bound ss r) as H. destruct r; cbn [settles_left] in H; lia.
Qed.

Theorem emit_waits_for_every_pending_recipient : forall r ss r',
    receipt_next r (Step_emit ss) = Some r' -> r = Receipt_settled /\ ~ In Recipient_pending ss.
Proof.
  intros [] ss r' H; simpl in H; try discriminate H.
  revert H. destruct (all_settled ss) eqn:E; intros H; [|discriminate H].
  split; [reflexivity | apply all_settled_iff; exact E].
Qed.

Theorem a_walk_runs_again_only_without_a_result : forall r b,
    (receipt_next r Step_claim <> None <-> r = Receipt_absent)
    /\ (on_restart r b = Restart_rerun <-> r = Receipt_claimed /\ b = false).
Proof.
  intros [] []; simpl; split; split; intros H;
    first [ reflexivity
          | discriminate H
          | discriminate
          | (exfalso; apply H; reflexivity)
          | (destruct H; discriminate)
          | (split; reflexivity) ].
Qed.

Theorem settled_receipts_resend_without_running : forall b,
    on_restart Receipt_settled b = Restart_resend.
Proof. reflexivity. Qed.

Theorem sends_go_only_to_pending_allowed_recipients : forall s a,
    decide_send s a = Send_now <-> s = Recipient_pending /\ a = true.
Proof.
  intros [] []; simpl; split; intros H;
    first [ (split; reflexivity)
          | reflexivity
          | discriminate H
          | (destruct H; discriminate) ].
Qed.

Theorem unsent_recipients_are_settled : forall s a s',
    decide_send s a = No_send s' ->
    s' <> Recipient_pending /\ (s <> Recipient_pending -> s' = s).
Proof.
  intros [] [] s' H; simpl in H; try discriminate H; injection H as H; subst s';
    split; first [ discriminate
                 | (intros Hs; reflexivity)
                 | (intros Hs; exfalso; apply Hs; reflexivity) ].
Qed.

Theorem only_retry_later_keeps_a_recipient_pending : forall r,
    status_after_send r = Recipient_pending <-> r = Send_retry_later.
Proof. intros []; simpl; split; intros H; first [reflexivity | discriminate H]. Qed.

(** * Runtime *)

(** Which runtime client a walk may run on. [stage_tools] is what MASC hands
    the model for a stage. A walk reads and changes nothing outside its run
    but through those tools, so a client is admitted only when the tools it
    brings itself can do neither. [V] names the client's own tools. This
    part is for [docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md].
    [walk_hook] and [admits_walk] are extracted. [heard], [call_runs],
    [reaches_out] and [shown] model a client and are not.

    For one run, each tool of the client's own is in one of four states.
    - [Surface_off]: the run does not show it to the model, and a call to it
      finds no tool.
    - [Surface_asked]: the model is shown it. Before a call runs, the client
      asks the hook MASC wrote and runs the call only on an allow.
    - [Surface_session]: the model is shown it, and a call runs without
      asking. The tool reads and changes nothing outside the session of the
      run: it computes, keeps values for later calls of the same session and
      hands text back to the model. What it starts through another tool is a
      call of that tool in its own right.
    - [Surface_unasked]: the model is shown it, a call runs without asking,
      and the tool is not known to stay inside the session. *)
Inductive surface_state :=
| Surface_off
| Surface_asked
| Surface_session
| Surface_unasked.

Definition surface_closed (s : surface_state) : bool :=
  match s with
  | Surface_off => true
  | Surface_asked => true
  | Surface_session => true
  | Surface_unasked => false
  end.

Definition surface_shown (s : surface_state) : bool :=
  match s with
  | Surface_off => false
  | Surface_asked => true
  | Surface_session => true
  | Surface_unasked => true
  end.

(** What a client that asked hears back. [Hook_silent] is a hook that
    crashed, ran out of time or printed nothing the client reads as an
    answer. *)
Inductive hook_reply :=
| Hook_allow
| Hook_deny
| Hook_silent.

(** [Hook_down] is a hook that was asked and gave no answer. A hook the
    client never asks, because it does not trust it or has hooks switched
    off, is not a hook that is down: the tools it was to answer for are
    [Surface_unasked]. *)
Inductive hook_health :=
| Hook_up
| Hook_down.

(** A client runs an asked call only on an allow. *)
Definition reply_runs (r : hook_reply) : bool :=
  match r with
  | Hook_allow => true
  | Hook_deny => false
  | Hook_silent => false
  end.

Definition offered_tool_eqb (a b : offered_tool) : bool :=
  match a, b with
  | Offer_verdict, Offer_verdict => true
  | Offer_lookup x, Offer_lookup y => walk_tool_eqb x y
  | Offer_verdict, Offer_lookup _ => false
  | Offer_lookup _, Offer_verdict => false
  end.

Lemma offered_tool_eqb_eq : forall a b, offered_tool_eqb a b = true <-> a = b.
Proof.
  intros [|x] [|y]; simpl; split; intros H; try reflexivity; try discriminate H.
  - apply walk_tool_eqb_eq in H. subst. reflexivity.
  - injection H as H. apply walk_tool_eqb_eq. exact H.
Qed.

Definition stage_holds (held : list offered_tool) (t : offered_tool) : bool :=
  existsb (offered_tool_eqb t) held.

Lemma stage_holds_iff : forall held t, stage_holds held t = true <-> In t held.
Proof.
  intros held t. unfold stage_holds. rewrite existsb_exists. split.
  - intros [x [Hin Heq]]. apply offered_tool_eqb_eq in Heq. subst. exact Hin.
  - intros Hin. exists t. split; [exact Hin | apply offered_tool_eqb_eq; reflexivity].
Qed.

Lemma forallb_false_witness {T : Type} (f : T -> bool) : forall l,
    forallb f l = false -> exists x, In x l /\ f x = false.
Proof.
  induction l as [|a l IH]; simpl; intros H; [discriminate H|].
  destruct (f a) eqn:Ea.
  - simpl in H. destruct (IH H) as [x [Hin Hx]].
    exists x. split; [right; exact Hin | exact Hx].
  - exists a. split; [left; reflexivity | exact Ea].
Qed.

(** A call the model makes during a run: one of the tools MASC supplies,
    which the stage may hold or not, or one of the client's own. *)
Inductive call (V : Type) :=
| Call_supplied (t : offered_tool)
| Call_own (v : V).
Arguments Call_supplied {V} t.
Arguments Call_own {V} v.

Section Runtime.
  Context {V : Type}.

  (** What MASC's hook answers. It reads the tools the stage holds and no
      name of the client's own, so it refuses a tool that a later client
      version adds as it refuses every other. *)
  Definition walk_hook (held : list offered_tool) (c : call V) : hook_reply :=
    match c with
    | Call_supplied t => if stage_holds held t then Hook_allow else Hook_deny
    | Call_own _ => Hook_deny
    end.

  (** What the client hears from a hook [g]: its answer, or nothing when the
      hook is down. *)
  Definition heard (g : list offered_tool -> call V -> hook_reply) (h : hook_health)
      (held : list offered_tool) (c : call V) : hook_reply :=
    match h with
    | Hook_up => g held c
    | Hook_down => Hook_silent
    end.

  (** Whether a call runs. MASC itself runs the tools it supplies, so one
      the stage does not hold has nothing to run it. A client that
      [asks_supplied] asks its hook before it hands MASC a call of a supplied
      tool, as it asks before a [Surface_asked] tool of its own; another
      client hands the call straight over. *)
  Definition call_runs_with (runs : hook_reply -> bool)
      (g : list offered_tool -> call V -> hook_reply) (asks_supplied : bool)
      (state : V -> surface_state) (h : hook_health) (held : list offered_tool)
      (c : call V) : bool :=
    match c with
    | Call_supplied t =>
        stage_holds held t && (if asks_supplied then runs (heard g h held c) else true)
    | Call_own v =>
        match state v with
        | Surface_off => false
        | Surface_asked => runs (heard g h held c)
        | Surface_session => true
        | Surface_unasked => true
        end
    end.

  Definition call_runs := call_runs_with reply_runs walk_hook.

  (** Whether a call can read or change something outside the session of the
      run: every call but one of a session tool. *)
  Definition reaches_out (state : V -> surface_state) (c : call V) : bool :=
    match c with
    | Call_supplied _ => true
    | Call_own v =>
        match state v with
        | Surface_off => true
        | Surface_asked => true
        | Surface_session => false
        | Surface_unasked => true
        end
    end.

  (** A walk may run on a client when each of the client's own tools, [own],
      is off, asks first or stays inside the session. *)
  Definition admits_with (closed : surface_state -> bool) (own : list V)
      (state : V -> surface_state) : bool :=
    forallb (fun v => closed (state v)) own.

  Definition admits_walk := admits_with surface_closed.

  (** What the model is shown for a stage. *)
  Definition shown (own : list V) (state : V -> surface_state)
      (held : list offered_tool) : list (call V) :=
    map Call_supplied held ++ map Call_own (filter (fun v => surface_shown (state v)) own).

  (** R1. A client with no tool of its own is admitted. *)
  Theorem a_client_with_no_tool_of_its_own_is_admitted : forall state,
      admits_walk [] state = true.
  Proof. intros state. reflexivity. Qed.

  (** R2. The hook allows a call when, and only when, it is a call of a
      supplied tool the stage holds. *)
  Theorem the_walk_hook_allows_exactly_what_the_stage_holds : forall held c,
      walk_hook held c = Hook_allow <-> exists t, c = Call_supplied t /\ In t held.
  Proof.
    intros held c. split.
    - destruct c as [t|v]; simpl; intros H; [|discriminate H].
      destruct (stage_holds held t) eqn:E; [|discriminate H].
      exists t. split; [reflexivity | apply stage_holds_iff; exact E].
    - intros [t [Hc Hin]]. subst c. simpl.
      apply stage_holds_iff in Hin. rewrite Hin. reflexivity.
  Qed.

  (** R3. While the hook answers, a tool the stage holds runs, on a client
      that asks about supplied tools and on one that does not. *)
  Theorem a_held_tool_runs_while_the_hook_answers : forall asks state held t,
      In t held -> call_runs asks state Hook_up held (Call_supplied t) = true.
  Proof.
    intros asks state held t H. apply stage_holds_iff in H.
    unfold call_runs, call_runs_with, heard, walk_hook. rewrite H.
    destruct asks; reflexivity.
  Qed.

  (** R4. A supplied tool the stage does not hold runs on no client, whatever
      the hook answers. *)
  Theorem a_supplied_tool_the_stage_does_not_hold_never_runs : forall asks state h held t,
      ~ In t held -> call_runs asks state h held (Call_supplied t) = false.
  Proof.
    intros asks state h held t H. unfold call_runs, call_runs_with.
    destruct (stage_holds held t) eqn:E; [|reflexivity].
    exfalso. apply H. apply stage_holds_iff. exact E.
  Qed.

  (** R5. A session tool runs without asking, on an admitted client too. The
      laws below do not say that nothing of the client's own runs. *)
  Theorem a_session_tool_runs_without_asking : forall asks state h held v,
      state v = Surface_session -> call_runs asks state h held (Call_own v) = true.
  Proof.
    intros asks state h held v H. unfold call_runs, call_runs_with. rewrite H. reflexivity.
  Qed.

  Variable own : list V.
  Hypothesis own_complete : forall v, In v own.

  Lemma admitted_surfaces_are_closed : forall state v,
      admits_walk own state = true -> surface_closed (state v) = true.
  Proof.
    intros state v H. unfold admits_walk, admits_with in H.
    rewrite forallb_forall in H. apply H. apply own_complete.
  Qed.

  (** R6. On an admitted client, with the hook up or down, a call that runs
      is a call of a tool the stage holds or of a session tool. *)
  Theorem an_admitted_client_runs_only_held_and_session_calls : forall asks state h held c,
      admits_walk own state = true ->
      call_runs asks state h held c = true ->
      (exists t, c = Call_supplied t /\ In t held)
      \/ (exists v, c = Call_own v /\ state v = Surface_session).
  Proof.
    intros asks state h held c Ha Hr. destruct c as [t|v].
    - left. exists t. split; [reflexivity|].
      unfold call_runs, call_runs_with in Hr. apply andb_prop in Hr.
      destruct Hr as [Hr _]. apply stage_holds_iff. exact Hr.
    - right. exists v. split; [reflexivity|].
      pose proof (admitted_surfaces_are_closed state v Ha) as Hc.
      unfold call_runs, call_runs_with in Hr. revert Hc Hr.
      destruct (state v); cbn; intros Hc Hr.
      + discriminate Hr.
      + destruct h; cbn in Hr; discriminate Hr.
      + reflexivity.
      + discriminate Hc.
  Qed.

  (** R7. With the hook down, an admitted client that asks about supplied
      tools runs session tools and nothing else: no tool of MASC's either. *)
  Theorem with_the_hook_down_a_client_that_asks_runs_only_session_tools :
    forall state held c,
      admits_walk own state = true ->
      call_runs true state Hook_down held c = true ->
      exists v, c = Call_own v /\ state v = Surface_session.
  Proof.
    intros state held c Ha Hr.
    destruct (an_admitted_client_runs_only_held_and_session_calls true state Hook_down held c Ha Hr)
      as [[t [Hc _]] | Hs]; [|exact Hs].
    exfalso. subst c. unfold call_runs, call_runs_with, heard in Hr. simpl in Hr.
    rewrite andb_false_r in Hr. discriminate Hr.
  Qed.

  (** R8. So over a whole run on an admitted client, every call that runs
      and can reach outside the session is a call of a tool the stage
      holds. *)
  Theorem an_admitted_run_reaches_out_only_through_held_calls :
    forall asks state h held calls,
      admits_walk own state = true ->
      Forall (fun c => exists t, c = Call_supplied t /\ In t held)
             (filter (fun c => andb (call_runs asks state h held c) (reaches_out state c)) calls).
  Proof.
    intros asks state h held calls Ha. apply Forall_forall. intros c Hin.
    apply filter_In in Hin. destruct Hin as [_ Hb].
    apply andb_prop in Hb. destruct Hb as [Hr Ho].
    destruct (an_admitted_client_runs_only_held_and_session_calls asks state h held c Ha Hr)
      as [Hheld | [v [Hc Hs]]]; [exact Hheld|].
    exfalso. subst c. unfold reaches_out in Ho. rewrite Hs in Ho. discriminate Ho.
  Qed.

  (** R9. A client is refused only for a tool of its own that runs unasked,
      whatever the hook answers, and is not known to stay inside the
      session. *)
  Theorem a_refused_client_has_a_tool_that_runs_unasked : forall state,
      admits_walk own state = false ->
      exists v, In v own /\ state v = Surface_unasked
                /\ forall asks h held, call_runs asks state h held (Call_own v) = true.
  Proof.
    intros state H. unfold admits_walk, admits_with in H.
    destruct (forallb_false_witness _ _ H) as [v [Hin Hv]].
    exists v. split; [exact Hin|]. revert Hv.
    destruct (state v) eqn:Es; cbn; intros Hv; try discriminate Hv.
    split; [reflexivity|]. intros asks h held.
    unfold call_runs, call_runs_with. rewrite Es. reflexivity.
  Qed.

  (** R10. So admission is exact: a client is admitted when, and only when,
      whatever of its own can run is a session tool. *)
  Theorem admission_is_exact : forall state,
      admits_walk own state = true <->
      (forall v asks h held, call_runs asks state h held (Call_own v) = true ->
                             state v = Surface_session).
  Proof.
    intros state. split.
    - intros Ha v asks h held Hr.
      destruct (an_admitted_client_runs_only_held_and_session_calls asks state h held _ Ha Hr)
        as [[t [Ht _]] | [v' [Hv Hs]]]; [discriminate Ht|].
      injection Hv as Hv. subst v'. exact Hs.
    - intros Hn. destruct (admits_walk own state) eqn:Ea; [reflexivity|].
      destruct (a_refused_client_has_a_tool_that_runs_unasked state Ea) as [v [_ [Hu Hv]]].
      pose proof (Hn v true Hook_up [] (Hv true Hook_up [])) as Hs.
      rewrite Hu in Hs. discriminate Hs.
  Qed.

  (** R11. With every tool of the client's own off, the model is shown what
      the stage holds and nothing else. *)
  Theorem with_every_tool_off_the_model_is_shown_what_the_stage_holds : forall state held,
      (forall v, state v = Surface_off) ->
      shown own state held = map Call_supplied held.
  Proof.
    intros state held H. unfold shown.
    assert (Hf : forall l : list V, filter (fun v => surface_shown (state v)) l = []).
    { induction l as [|a l IH]; simpl; [reflexivity|]. rewrite (H a). simpl. exact IH. }
    rewrite Hf. simpl. apply app_nil_r.
  Qed.

  (** R12. An admitted client may still show the model tools of its own. Each
      of those asks first or stays inside the session. *)
  Theorem an_admitted_client_shows_of_its_own_only_what_asks_or_stays_inside :
    forall state held v,
      admits_walk own state = true ->
      In (Call_own v) (shown own state held) ->
      state v = Surface_asked \/ state v = Surface_session.
  Proof.
    intros state held v Ha Hin. unfold shown in Hin. apply in_app_or in Hin.
    destruct Hin as [Hin|Hin].
    - apply in_map_iff in Hin. destruct Hin as [t [Ht _]]. discriminate Ht.
    - apply in_map_iff in Hin. destruct Hin as [x [Hx Hf]]. injection Hx as Hx. subst x.
      apply filter_In in Hf. destruct Hf as [_ Ho].
      pose proof (admitted_surfaces_are_closed state v Ha) as Hc. revert Ho Hc.
      destruct (state v); cbn; intros Ho Hc;
        [discriminate Ho | left; reflexivity | right; reflexivity | discriminate Hc].
  Qed.
End Runtime.

(** * Intake *)

(** A proof-only model of how a Keeper turn takes waiting events today
    ([keeper_heartbeat_stimulus_intake.ml], [source_scope] and
    [merge_source_scope]). The turn takes events in order, at most [n] of
    them ([turn.admission_max_events], 32 by default, at least 1). An event
    whose scope does not merge with what the turn already took is skipped
    and waits for its own turn. A Patchbay event names no conversation, so
    its scope is [Scope_general]. *)
Inductive intake_scope :=
| Scope_general
| Scope_routed
| Scope_unrouted_work
| Scope_delivery (route : nat).

Definition merge_scope (l r : intake_scope) : option intake_scope :=
  match l, r with
  | Scope_general, Scope_general => Some Scope_general
  | Scope_general, Scope_routed => Some Scope_routed
  | Scope_routed, Scope_general => Some Scope_routed
  | Scope_routed, Scope_routed => Some Scope_routed
  | Scope_general, Scope_unrouted_work => Some Scope_unrouted_work
  | Scope_unrouted_work, Scope_general => Some Scope_unrouted_work
  | Scope_unrouted_work, Scope_unrouted_work => Some Scope_unrouted_work
  | Scope_delivery x, Scope_delivery y =>
      if Nat.eqb x y then Some (Scope_delivery x) else None
  | Scope_routed, Scope_unrouted_work => None
  | Scope_unrouted_work, Scope_routed => None
  | Scope_delivery _, Scope_general => None
  | Scope_delivery _, Scope_routed => None
  | Scope_delivery _, Scope_unrouted_work => None
  | Scope_general, Scope_delivery _ => None
  | Scope_routed, Scope_delivery _ => None
  | Scope_unrouted_work, Scope_delivery _ => None
  end.

Definition extend_scope (taken : option intake_scope) (s : intake_scope) : option intake_scope :=
  match taken with
  | None => Some s
  | Some cur => merge_scope cur s
  end.

Record waiting_event := {
  we_scope : intake_scope;
  we_cable_tools : list walk_tool
}.

Fixpoint take_turn (n : nat) (taken : option intake_scope) (q : list waiting_event)
    : list waiting_event :=
  match n with
  | 0 => []
  | S n' =>
      match q with
      | [] => []
      | e :: q' =>
          match extend_scope taken (we_scope e) with
          | Some s => e :: take_turn n' (Some s) q'
          | None => take_turn n taken q'
          end
      end
  end.

(** When a turn may take two events, no tool list for the turn agrees with
    the cable of every event it took: the turn's tools cannot be the waking
    cable's tools. The witness puts a scheduled delivery between two
    Patchbay events; the turn skips it without spending its cap. *)
Theorem a_turn_has_no_single_waking_cable : forall n, 2 <= n ->
  exists q, forall turn_tools : list waiting_event -> list walk_tool,
    exists e, In e (take_turn n None q) /\ turn_tools (take_turn n None q) <> we_cable_tools e.
Proof.
  intros n Hn. destruct n as [|[|n]]; [lia | lia |].
  set (e1 := {| we_scope := Scope_general; we_cable_tools := [Web_search] |}).
  set (e3 := {| we_scope := Scope_delivery 0; we_cable_tools := [] |}).
  set (e2 := {| we_scope := Scope_general; we_cable_tools := [] |}).
  exists [e1; e3; e2]. intros f.
  assert (take_turn (S (S n)) None [e1; e3; e2] = [e1; e2]) as Ht.
  { simpl. destruct n; reflexivity. }
  rewrite Ht. destruct (f [e1; e2]) as [|t ts].
  - exists e1. split; [left; reflexivity | simpl; discriminate].
  - exists e2. split; [right; left; reflexivity | simpl; discriminate].
Qed.

(** * Bugs *)

Lemma wiring_rule_eq_dec : forall a b : wiring_rule, {a = b} + {a <> b}.
Proof. decide equality. Defined.

(** Every rule but [x]. *)
Definition all_but (x r : wiring_rule) : bool :=
  if wiring_rule_eq_dec x r then false else true.

Definition plain_walk (id : nat) (tools : list walk_tool) : walk_decl nat nat :=
  {| wd_id := id; wd_keeper := 0; wd_host_is_operator := true; wd_tools := tools;
     wd_memory := Memory_none; wd_review := None |}.

(** Walk 0, which walk 1 reviews. *)
Definition reviewed_walk : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_none; wd_review := Some 1 |}.

(** Walk 1 on Keeper 0: no review of its own, no tool and no cable. *)
Definition quiet_reviewer : walk_decl nat nat :=
  {| wd_id := 1; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_digest; wd_review := None |}.

(** Keeper 0's two connector jacks joined straight, as the template of the guest
    jack RFC 3.9 does. *)
Definition message_in : cable nat nat :=
  {| cable_from := From_connector_message 0; cable_to := To_connector_turn 0 |}.

Definition answer_out : cable nat nat :=
  {| cable_from := From_connector_answer 0 None; cable_to := To_connector_reply 0 |}.

(** Keeper 0's answers, reviewed by walk 1. *)
Definition reviewed_answer_out : cable nat nat :=
  {| cable_from := From_connector_answer 0 (Some 1); cable_to := To_connector_reply 0 |}.

Theorem the_connector_path_template_is_accepted :
  check Nat.eqb Nat.eqb [] [message_in; answer_out] = [].
Proof. vm_compute. reflexivity. Qed.

Theorem the_reviewed_connector_path_is_accepted :
  check Nat.eqb Nat.eqb [quiet_reviewer] [message_in; reviewed_answer_out] = [].
Proof. vm_compute. reflexivity. Qed.

Definition twin_walks : list (walk_decl nat nat) := [plain_walk 0 []; plain_walk 0 [Web_search]].

Theorem bug_dropping_the_unique_walks_rule_lets_two_walks_share_an_address :
  check_with Nat.eqb Nat.eqb (all_but Rule_unique_walks) twin_walks [] = []
  /\ check Nat.eqb Nat.eqb twin_walks [] <> []
  /\ ~ NoDup (map wd_id twin_walks).
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  cbn. intros Hn. apply NoDup_cons_iff in Hn. destruct Hn as [Hx _].
  apply Hx. left. reflexivity.
Qed.

Definition person_keeper_walk : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := false; wd_tools := [];
     wd_memory := Memory_none; wd_review := None |}.

Theorem bug_dropping_the_host_rule_runs_a_walk_on_a_person_keeper :
  check_with Nat.eqb Nat.eqb (all_but Rule_host) [person_keeper_walk] [] = []
  /\ check Nat.eqb Nat.eqb [person_keeper_walk] [] <> []
  /\ wd_host_is_operator person_keeper_walk = false.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|]. reflexivity.
Qed.

Definition digest_search_walks : list (walk_decl nat nat) :=
  [ {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [Web_search];
       wd_memory := Memory_digest; wd_review := None |} ].

Theorem bug_dropping_the_digest_tools_rule_lets_search_carry_memory :
  check_with Nat.eqb Nat.eqb (all_but Rule_digest_tools) digest_search_walks [] = []
  /\ check Nat.eqb Nat.eqb digest_search_walks [] <> []
  /\ exists d t, In d digest_search_walks /\ wd_memory d = Memory_digest
                 /\ In t (wd_tools d) /\ sends_outside t = true.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  eexists. exists Web_search. split; [left; reflexivity|].
  repeat split; simpl; auto.
Qed.

Definition digest_walk : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_digest; wd_review := None |}.

(** The digest walk's answer goes into a Switch. The second cable only shows
    where a Switch may lead, here a walk that searches the web; the check
    reads each cable on its own. *)
Definition digest_to_switch : cable nat nat :=
  {| cable_from := From_walk 0 Walk_answered; cable_to := To_other |}.

Definition switch_to_search : cable nat nat :=
  {| cable_from := From_other; cable_to := To_walk_run 1 |}.

Theorem bug_dropping_the_digest_answer_rule_lets_a_digest_answer_into_a_switch :
  check_with Nat.eqb Nat.eqb (all_but Rule_digest_answer)
    [digest_walk; plain_walk 1 [Web_search]] [digest_to_switch; switch_to_search] = []
  /\ check Nat.eqb Nat.eqb [digest_walk; plain_walk 1 [Web_search]]
       [digest_to_switch; switch_to_search] <> []
  /\ wd_memory digest_walk = Memory_digest
  /\ cable_from digest_to_switch = From_walk (wd_id digest_walk) Walk_answered
  /\ cable_to digest_to_switch <> To_host_inbox.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. split; [reflexivity | discriminate].
Qed.

Definition dangling_review_walk : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_none; wd_review := Some 9 |}.

Theorem bug_dropping_the_review_target_rule_leaves_a_review_without_a_stage :
  check_with Nat.eqb Nat.eqb (all_but Rule_review_target) [dangling_review_walk] [] = []
  /\ check Nat.eqb Nat.eqb [dangling_review_walk] [] <> []
  /\ wd_review dangling_review_walk = Some 9
  /\ stage_tools Nat.eqb [dangling_review_walk] dangling_review_walk Stage_review = None.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; reflexivity.
Qed.

Definition search_reviewer : walk_decl nat nat :=
  {| wd_id := 1; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [Web_search];
     wd_memory := Memory_none; wd_review := None |}.

Theorem bug_dropping_the_reviewer_rule_lets_a_reviewer_search :
  check_with Nat.eqb Nat.eqb (all_but Rule_reviewer) [reviewed_walk; search_reviewer] [] = []
  /\ check Nat.eqb Nat.eqb [reviewed_walk; search_reviewer] [] <> []
  /\ wd_review reviewed_walk = Some (wd_id search_reviewer)
  /\ In Web_search (wd_tools search_reviewer) /\ sends_outside Web_search = true.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. split; [left; reflexivity | reflexivity].
Qed.

(** The same rule holds a walk that an answer cable names. *)
Theorem bug_dropping_the_reviewer_rule_lets_a_connector_answer_reviewer_search :
  check_with Nat.eqb Nat.eqb (all_but Rule_reviewer)
    [search_reviewer] [message_in; reviewed_answer_out] = []
  /\ check Nat.eqb Nat.eqb [search_reviewer] [message_in; reviewed_answer_out] <> []
  /\ review_tools Nat.eqb [search_reviewer] 1
     = Some [Offer_verdict; Offer_lookup Web_search]
  /\ sends_outside Web_search = true.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; reflexivity.
Qed.

(** The answer cable names walk 1, which no patch declares: the answer
    would wait for a review that has no stage. *)
Theorem bug_dropping_the_endpoint_rule_reviews_connector_answers_with_an_undeclared_walk :
  check_with Nat.eqb Nat.eqb (all_but Rule_endpoint) [] [message_in; reviewed_answer_out] = []
  /\ check Nat.eqb Nat.eqb [] [message_in; reviewed_answer_out] <> []
  /\ review_tools Nat.eqb ([] : list (walk_decl nat nat)) 1 = None.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|]. reflexivity.
Qed.

(** Keeper 0's connector messages go to another jack, such as another Keeper's
    inbox. *)
Definition message_elsewhere : cable nat nat :=
  {| cable_from := From_connector_message 0; cable_to := To_other |}.

Theorem bug_dropping_the_message_target_rule_lets_a_connector_message_leave_the_connector_turn :
  check_with Nat.eqb Nat.eqb (all_but Rule_connector_message_target)
    [] [message_elsewhere; answer_out] = []
  /\ check Nat.eqb Nat.eqb [] [message_elsewhere; answer_out] <> []
  /\ cable_from message_elsewhere = From_connector_message 0
  /\ cable_to message_elsewhere <> To_connector_turn 0.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity | discriminate].
Qed.

Definition other_to_turn : cable nat nat :=
  {| cable_from := From_other; cable_to := To_connector_turn 0 |}.

Theorem bug_dropping_the_turn_input_rule_makes_another_event_a_connector_turn :
  check_with Nat.eqb Nat.eqb (all_but Rule_connector_turn_input)
    [] [message_in; other_to_turn; answer_out] = []
  /\ check Nat.eqb Nat.eqb [] [message_in; other_to_turn; answer_out] <> []
  /\ cable_to other_to_turn = To_connector_turn 0
  /\ cable_from other_to_turn <> From_connector_message 0.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity | discriminate].
Qed.

Definition answer_elsewhere : cable nat nat :=
  {| cable_from := From_connector_answer 0 None; cable_to := To_other |}.

Theorem bug_dropping_the_answer_target_rule_lets_a_connector_answer_reach_another_jack :
  check_with Nat.eqb Nat.eqb (all_but Rule_connector_answer_target)
    [] [message_in; answer_elsewhere] = []
  /\ check Nat.eqb Nat.eqb [] [message_in; answer_elsewhere] <> []
  /\ cable_from answer_elsewhere = From_connector_answer 0 None
  /\ cable_to answer_elsewhere <> To_connector_reply 0.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity | discriminate].
Qed.

(** Walk 2's answer goes to Keeper 0's connector reply jack. *)
Definition walk_to_reply : cable nat nat :=
  {| cable_from := From_walk 2 Walk_answered; cable_to := To_connector_reply 0 |}.

Theorem bug_dropping_the_reply_input_rule_sends_a_connector_a_walk_answer :
  check_with Nat.eqb Nat.eqb (all_but Rule_connector_reply_input)
    [plain_walk 2 []] [message_in; answer_out; walk_to_reply] = []
  /\ check Nat.eqb Nat.eqb [plain_walk 2 []] [message_in; answer_out; walk_to_reply] <> []
  /\ cable_to walk_to_reply = To_connector_reply 0
  /\ forall r, cable_from walk_to_reply <> From_connector_answer 0 r.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. intros r H. discriminate H.
Qed.

(** Walk 1 runs on Keeper 5. *)
Definition other_keeper_reviewer : walk_decl nat nat :=
  {| wd_id := 1; wd_keeper := 5; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_none; wd_review := None |}.

Theorem bug_dropping_the_connector_reviewer_rule_lets_another_keeper_read_a_connector_answer :
  check_with Nat.eqb Nat.eqb (all_but Rule_connector_reviewer)
    [other_keeper_reviewer] [message_in; reviewed_answer_out] = []
  /\ check Nat.eqb Nat.eqb [other_keeper_reviewer] [message_in; reviewed_answer_out] <> []
  /\ wd_keeper other_keeper_reviewer <> 0.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  cbn. discriminate.
Qed.

Theorem bug_dropping_the_one_message_rule_makes_one_connector_message_two_inputs :
  check_with Nat.eqb Nat.eqb (all_but Rule_one_connector_message)
    [] [message_in; message_in; answer_out] = []
  /\ check Nat.eqb Nat.eqb [] [message_in; message_in; answer_out] <> []
  /\ length (filter (keyed Nat.eqb message_keeper 0) [message_in; message_in; answer_out]) = 2.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  reflexivity.
Qed.

Theorem bug_dropping_the_one_answer_rule_answers_a_connector_twice :
  check_with Nat.eqb Nat.eqb (all_but Rule_one_connector_answer)
    [] [message_in; answer_out; answer_out] = []
  /\ check Nat.eqb Nat.eqb [] [message_in; answer_out; answer_out] <> []
  /\ length (filter (keyed Nat.eqb answer_keeper 0) [message_in; answer_out; answer_out]) = 2.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  reflexivity.
Qed.

Theorem bug_dropping_the_pair_rule_hears_a_connector_it_never_answers :
  check_with Nat.eqb Nat.eqb (all_but Rule_connector_pair) [] [message_in] = []
  /\ check Nat.eqb Nat.eqb [] [message_in] <> []
  /\ ~ (exists c r, In c [message_in] /\ cable_from c = From_connector_answer 0 r).
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  intros [c [r [Hc Hf]]]. destruct Hc as [<- | []]. discriminate Hf.
Qed.

(** No rule is redundant: for each, a patch that it alone refuses. *)
Theorem every_wiring_rule_refuses_a_patch_the_others_pass : forall r,
  exists ws cs, check_with Nat.eqb Nat.eqb (all_but r) ws cs = []
                /\ check Nat.eqb Nat.eqb ws cs <> [].
Proof.
  intros r. destruct r.
  - destruct bug_dropping_the_unique_walks_rule_lets_two_walks_share_an_address as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_host_rule_runs_a_walk_on_a_person_keeper as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_digest_tools_rule_lets_search_carry_memory as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_digest_answer_rule_lets_a_digest_answer_into_a_switch
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_review_target_rule_leaves_a_review_without_a_stage as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_reviewer_rule_lets_a_reviewer_search as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_endpoint_rule_reviews_connector_answers_with_an_undeclared_walk
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_message_target_rule_lets_a_connector_message_leave_the_connector_turn
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_turn_input_rule_makes_another_event_a_connector_turn as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_answer_target_rule_lets_a_connector_answer_reach_another_jack
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_reply_input_rule_sends_a_connector_a_walk_answer as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_connector_reviewer_rule_lets_another_keeper_read_a_connector_answer
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_one_message_rule_makes_one_connector_message_two_inputs
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_one_answer_rule_answers_a_connector_twice as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_pair_rule_hears_a_connector_it_never_answers as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
Qed.

Definition after_review_no_verdict_passes {D : Type} (d : D) (r : review_end) : outcome D :=
  match r with
  | Review_verdicts [] => Answered_reviewed d
  | Review_verdicts (_ :: _) => after_review d r
  | Review_refused => after_review d r
  | Review_crashed => after_review d r
  end.

Theorem bug_a_missing_verdict_sends_the_draft :
  ~ (forall (decl : walk_decl nat nat) (e : walk_end nat) review d,
       decide_with after_review_no_verdict_passes decl e review = Answered_reviewed d ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H reviewed_walk (Walk_answer 7) (fun _ => Review_verdicts []) 7 eq_refl) as Hv.
  discriminate Hv.
Qed.

Definition after_review_block_sends_draft {D : Type} (d : D) (r : review_end) : outcome D :=
  match r with
  | Review_verdicts [Block _] => Answered_reviewed d
  | Review_verdicts [] => after_review d r
  | Review_verdicts [Pass] => after_review d r
  | Review_verdicts (_ :: _ :: _) => after_review d r
  | Review_refused => after_review d r
  | Review_crashed => after_review d r
  end.

Theorem bug_a_blocked_draft_is_sent :
  ~ (forall (decl : walk_decl nat nat) (e : walk_end nat) review d,
       decide_with after_review_block_sends_draft decl e review = Answered_reviewed d ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H reviewed_walk (Walk_answer 7) (fun _ => Review_verdicts [Block Secret]) 7 eq_refl)
    as Hv.
  discriminate Hv.
Qed.

Definition connector_answer_skipping_review {W D : Type} (reviewer : option W) (d : D)
    (review : D -> review_end) : outcome D :=
  Answered d.

Theorem bug_a_connector_answer_that_skips_its_review_sends_a_blocked_answer :
  ~ (forall (r d d' : nat) review,
       outcome_draft (connector_answer_skipping_review (Some r) d review) = Some d' ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H 1 7 7 (fun _ => Review_verdicts [Block Secret]) eq_refl) as Hv.
  discriminate Hv.
Qed.

Definition decide_send_to_every_allowed (s : recipient_status) (allowed : bool)
    : send_decision :=
  if allowed then Send_now else No_send s.

Theorem bug_a_recipient_gets_one_output_twice :
  ~ (forall s a, decide_send_to_every_allowed s a = Send_now -> s = Recipient_pending).
Proof.
  intros H. pose proof (H Recipient_accepted true eq_refl) as Hs. discriminate Hs.
Qed.

Definition on_restart_rerun_unemitted (r : receipt) (stored_complete : bool)
    : restart_decision :=
  match r with
  | Receipt_absent => Restart_none
  | Receipt_claimed => if stored_complete then Restart_recover else Restart_rerun
  | Receipt_settled => Restart_rerun
  | Receipt_emitted => Restart_none
  end.

Theorem bug_a_settled_walk_runs_again :
  ~ (forall r b, on_restart_rerun_unemitted r b = Restart_rerun -> r = Receipt_claimed).
Proof.
  intros H. pose proof (H Receipt_settled true eq_refl) as Hr. discriminate Hr.
Qed.

Definition receipt_next_emit_early (r : receipt) (s : receipt_step) : option receipt :=
  match s with
  | Step_emit _ =>
      match r with
      | Receipt_settled => Some Receipt_emitted
      | Receipt_absent => receipt_next r s
      | Receipt_claimed => receipt_next r s
      | Receipt_emitted => receipt_next r s
      end
  | Step_claim => receipt_next r s
  | Step_settle => receipt_next r s
  end.

Theorem bug_a_receipt_emits_while_a_recipient_waits :
  ~ (forall r ss r', receipt_next_emit_early r (Step_emit ss) = Some r' ->
                     ~ In Recipient_pending ss).
Proof.
  intros H. apply (H Receipt_settled [Recipient_pending] Receipt_emitted eq_refl).
  left. reflexivity.
Qed.

(** ** Runtime *)

(** A client that runs the call when its hook gives no answer. *)
Definition reply_runs_when_silent (r : hook_reply) : bool :=
  match r with
  | Hook_allow => true
  | Hook_deny => false
  | Hook_silent => true
  end.

Theorem bug_a_client_that_runs_on_a_silent_hook_runs_a_tool_of_its_own :
  admits_walk [tt] (fun _ => Surface_asked) = true
  /\ call_runs_with reply_runs_when_silent walk_hook true (fun _ : unit => Surface_asked)
       Hook_down [] (Call_own tt) = true
  /\ call_runs true (fun _ : unit => Surface_asked) Hook_down [] (Call_own tt) = false.
Proof. repeat split. Qed.

Theorem bug_admitting_a_tool_that_runs_unasked_runs_it :
  admits_with (fun _ => true) [tt] (fun _ => Surface_unasked) = true
  /\ admits_walk [tt] (fun _ => Surface_unasked) = false
  /\ call_runs true (fun _ : unit => Surface_unasked) Hook_up [] (Call_own tt) = true.
Proof. repeat split. Qed.

(** A hook that refuses every call. On a client that asks about supplied
    tools it stops the tool the stage holds, which [walk_hook] lets run. *)
Definition hook_refuses_all (_ : list offered_tool) (_ : call unit) : hook_reply := Hook_deny.

Theorem bug_a_hook_that_refuses_every_call_stops_a_tool_the_stage_holds :
  call_runs_with reply_runs hook_refuses_all true (fun _ : unit => Surface_off)
    Hook_up [Offer_verdict] (Call_supplied Offer_verdict) = false
  /\ call_runs true (fun _ : unit => Surface_off)
       Hook_up [Offer_verdict] (Call_supplied Offer_verdict) = true.
Proof. split; reflexivity. Qed.

(** A hook that allows every supplied tool, held by the stage or not. *)
Definition hook_allows_supplied (_ : list offered_tool) (c : call unit) : hook_reply :=
  match c with
  | Call_supplied _ => Hook_allow
  | Call_own _ => Hook_deny
  end.

Theorem bug_a_hook_that_allows_every_supplied_tool_allows_one_the_stage_does_not_hold :
  hook_allows_supplied [] (Call_supplied Offer_verdict) = Hook_allow
  /\ walk_hook [] (Call_supplied Offer_verdict : call unit) = Hook_deny.
Proof. split; reflexivity. Qed.

(** A hook that refuses the client's own tools by a list of their names and
    allows the rest. *)
Definition hook_by_name (known : list nat) (held : list offered_tool) (c : call nat)
    : hook_reply :=
  match c with
  | Call_supplied t => if stage_holds held t then Hook_allow else Hook_deny
  | Call_own v => if existsb (Nat.eqb v) known then Hook_deny else Hook_allow
  end.

Lemma a_number_above_a_list : forall l : list nat, exists v, forall x, In x l -> x < v.
Proof.
  induction l as [|a l [v Hv]].
  - exists 0. intros x [].
  - exists (S (a + v)). intros x [Hx|Hx]; [subst; lia | pose proof (Hv x Hx); lia].
Qed.

(** Whatever names the list holds, some tool is outside it, and that tool
    runs. [walk_hook] refuses the same call. *)
Theorem bug_a_hook_that_refuses_by_name_runs_a_tool_it_does_not_know : forall known,
    exists v,
      call_runs_with reply_runs (hook_by_name known) true (fun _ => Surface_asked)
        Hook_up [] (Call_own v) = true
      /\ call_runs true (fun _ : nat => Surface_asked) Hook_up [] (Call_own v) = false.
Proof.
  intros known. destruct (a_number_above_a_list known) as [v Hv].
  exists v. split; [|reflexivity].
  unfold call_runs_with, heard, hook_by_name.
  destruct (existsb (Nat.eqb v) known) eqn:He; [|reflexivity].
  exfalso. apply existsb_exists in He. destruct He as [x [Hin Hx]].
  apply PeanoNat.Nat.eqb_eq in Hx. subst x. pose proof (Hv v Hin). lia.
Qed.
