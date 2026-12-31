(** Patch walk laws: the closed decisions of a named Keeper walk that a patch
    cable runs, with mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable core to [lib/patch_walk_laws/patch_walk_laws.{ml,mli}].
    [lib/patchbay/patchbay_walks.ml] maps a patch's cables to these laws.
    [config/patch-templates/connector-path-reviewed.toml] wires an answer
    through a review walk.

    The file has seven parts.
    - Tools: the closed sum of lookup tools a walk may hold.
    - Wiring: the check a patch save runs over every walk and cable of the
      enabled patches, what a passing check guarantees, and the tools each
      stage of a run holds.
    - Outcome: what a walk run and its review decide, which output jack
      carries what, and what the review of a connector answer lets through.
    - Release: whether a connector answer that waited for its cable goes to
      the writer.
    - Receipt: when a walk runs, settles and emits for one event, and which
      recipients an answer is sent to again.
    - Intake: a proof-only model of how a Keeper turn takes events.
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
      utility, Switch, Gate, panel, webhook and connector jack is
      [To_other]. Walk references carry their patch, because a walk address
      resolves only in the patch that declares it.
    - [check] takes the caller's equality on walk and Keeper names, and
      [stage_tools] and [review_tools] the one on walk names; each must
      decide equality. A caller
      may carry more beside a Keeper's name, such as whose cable it is, as
      long as its equality is that of the names: no rule reads the rest.
    - Following the connector cables: for each connector message and each
      answer to one, the host reads the enabled patches and follows the one
      path these laws leave. The engine routes nothing for them. The host also
      reads whether the cable is for this writer, what its patch may do for the
      Keeper, whether its gate is open, and whether the writer may still hear
      the Keeper. It hands [release] these facts as it read them. Which
      writers' answers must pass a cable is
      [answer_route_of] in [proofs/outside_text].
    - The answer of a walk to an add-on's exact request. The host reads it for
      the add-on and no cable carries it, so the caller gives it to [check] as
      a cable from that walk's [Walk_answered] to [To_other].
    - The loop check and the operator authority a patch write needs; both
      stay in the patch store.
    - Whether each [walk_tool] value is what [reads_private],
      [sends_outside] and [opens_sites] say of it, and that a tool which
      [opens_sites] opens no address outside the sites its walk names, nor
      follows a page to one. MASC's browser stops that request before it is
      sent ([tools/browser/src/host.ts]).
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
    - That the runtime client a run uses offers the model no tool but the
      ones MASC hands it. *)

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

(** The lookup tools a walk may hold. A search reads nothing private, uses no
    account of a person and changes nothing. A look through masc's browser
    does all three to a degree, and each has the rule that takes its place:
    - it reads what a signed-in page shows, so the answer goes only to the
      host Keeper ([private_answer_rule]);
    - the sign-ins are the operator's, so the host is an operator Keeper
      ([host_rule]);
    - an address may change something by being opened, so the patch names the
      sites ([sites_rule]). The tool opens a page, reads it and closes it.
    Membership is never derived from a tool catalog field. *)
Inductive walk_tool : Set :=
| Web_search
| Browser_look.

Definition all_walk_tools : list walk_tool := [Web_search; Browser_look].

Definition walk_tool_eqb (a b : walk_tool) : bool :=
  match a, b with
  | Web_search, Web_search => true
  | Web_search, Browser_look => false
  | Browser_look, Web_search => false
  | Browser_look, Browser_look => true
  end.

(** A tool that sends text the walk wrote out of masc. *)
Definition sends_outside (t : walk_tool) : bool :=
  match t with
  | Web_search => true
  | Browser_look => true
  end.

(** A tool that shows the walk what only the operator may see. *)
Definition reads_private (t : walk_tool) : bool :=
  match t with
  | Web_search => false
  | Browser_look => true
  end.

(** A tool that opens addresses the walk chooses. *)
Definition opens_sites (t : walk_tool) : bool :=
  match t with
  | Web_search => false
  | Browser_look => true
  end.

Lemma all_walk_tools_complete : forall t, In t all_walk_tools.
Proof. intros []; simpl; auto. Qed.

Lemma walk_tool_eqb_eq : forall a b, walk_tool_eqb a b = true <-> a = b.
Proof.
  intros [] []; simpl; split; intro H; first [reflexivity | discriminate H].
Qed.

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
  constructor; [simpl; intros [H | []]; discriminate H|].
  constructor; [simpl; intros [] | constructor].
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
    operator Keeper; the caller resolves it. [wd_names_a_site] says the patch
    names at least one site for the walk. *)
Record walk_decl (W A : Type) := {
  wd_id : W;
  wd_keeper : A;
  wd_host_is_operator : bool;
  wd_tools : list walk_tool;
  wd_names_a_site : bool;
  wd_memory : memory_mode;
  wd_review : option W
}.
Arguments Build_walk_decl {W A}.
Arguments wd_id {W A}.
Arguments wd_keeper {W A}.
Arguments wd_host_is_operator {W A}.
Arguments wd_tools {W A}.
Arguments wd_names_a_site {W A}.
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
    or Switch. A global add-on or panel can still link two patches. *)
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
    Gate, panel, webhooks and other connectors. A Switch or a Gate passes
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
| Private_answer_elsewhere (w : W)
| Sites_missing (w : W)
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
Arguments Private_answer_elsewhere {W A}.
Arguments Sites_missing {W A}.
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
| Rule_private_answer
| Rule_sites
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
      only to its own Keeper's inbox, so no Switch, Gate, panel, webhook,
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

  Definition reads_something_private (d : walk_decl W A) : bool :=
    existsb reads_private (wd_tools d).

  (** What a walk saw signed in as the operator is as private as the memory of
      its Keeper, and its answer has the same one place to go. *)
  Definition private_answer_rule (cs : list (cable W A)) (d : walk_decl W A)
      : list (refusal W A) :=
    if reads_something_private d
       && existsb (fun c => answers_from (wd_id d) c && negb (answer_stays c)) cs
    then [Private_answer_elsewhere (wd_id d)] else [].

  Definition sites_rule (d : walk_decl W A) : list (refusal W A) :=
    if existsb opens_sites (wd_tools d) && negb (wd_names_a_site d)
    then [Sites_missing (wd_id d)] else [].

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
    ++ gate on Rule_reviewer (reviewer_rule ws cs d)
    ++ gate on Rule_private_answer (private_answer_rule cs d)
    ++ gate on Rule_sites (sites_rule d).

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
      /\ review_target_rule ws d = [] /\ reviewer_rule ws cs d = []
      /\ private_answer_rule cs d = [] /\ sites_rule d = [].
  Proof.
    intros ws cs d H. unfold walk_refusals_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H]. apply app_eq_nil in H as [H4 H].
    apply app_eq_nil in H as [H5 H]. apply app_eq_nil in H as [H6 H7].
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

  Lemma private_answer_rule_nil : forall cs d, private_answer_rule cs d = [] ->
      reads_something_private d = true ->
      forall c, In c cs -> answers_from (wd_id d) c = true -> answer_stays c = true.
  Proof.
    intros cs d H Hp c Hc Hf. unfold private_answer_rule in H. apply if_nil in H.
    rewrite Hp in H. simpl in H.
    pose proof (existsb_false _ _ _ H Hc) as Hx. cbv beta in Hx.
    rewrite Hf in Hx. simpl in Hx. apply negb_false_iff in Hx. exact Hx.
  Qed.

  Lemma sites_rule_nil : forall d t, sites_rule d = [] -> In t (wd_tools d) ->
      opens_sites t = true -> wd_names_a_site d = true.
  Proof.
    intros d t H Ht Ho. unfold sites_rule in H. apply if_nil in H.
    assert (existsb opens_sites (wd_tools d) = true) as Hx.
    { apply existsb_exists. exists t. split; [exact Ht | exact Ho]. }
    rewrite Hx in H. simpl in H. apply negb_false_iff in H. exact H.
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

  (** What takes the place of a tool that reads nothing private: the walk runs
      on an operator Keeper, whose sign-ins these are, and its answer goes only
      to that Keeper. *)
  Theorem checked_private_reads_stay_with_their_operator_keeper : forall ws cs d t,
      check ws cs = [] -> In d ws -> In t (wd_tools d) -> reads_private t = true ->
      wd_host_is_operator d = true
      /\ forall c, In c cs -> cable_from c = From_walk (wd_id d) Walk_answered ->
           cable_to c = To_host_inbox.
  Proof.
    intros ws cs d t H Hd Ht Hr.
    split; [exact (checked_walks_run_on_operator_keepers ws cs d H Hd)|].
    intros c Hc Hf. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [_ [_ [_ [Hp _]]]]]].
    assert (reads_something_private d = true) as Hx.
    { unfold reads_something_private. apply existsb_exists. exists t.
      split; [exact Ht | exact Hr]. }
    pose proof (private_answer_rule_nil cs d Hp Hx c Hc (proj2 (answers_from_iff _ _) Hf)) as Hs.
    unfold answer_stays in Hs. destruct (cable_to c) as [w | a | a | |];
      try discriminate Hs; reflexivity.
  Qed.

  Theorem checked_walks_that_open_sites_name_them : forall ws cs d t,
      check ws cs = [] -> In d ws -> In t (wd_tools d) -> opens_sites t = true ->
      wd_names_a_site d = true.
  Proof.
    intros ws cs d t H Hd Ht Ho. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [_ [_ [_ [_ Hs]]]]]].
    exact (sites_rule_nil d t Hs Ht Ho).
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
    destruct (walk_refusals_parts ws cs rd (Hw rd Hrd)) as [_ [_ [_ [_ [Hv _]]]]].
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

(** Which refusal said the input was too large. *)
Inductive size_refusal :=
| Size_context_overflow
| Size_body_refused.

(** Why a provider ended the model's turn with no answer that can be used:
    the output limit was reached, the answer was declined or filtered, or
    output that repeated itself was cut. The same input ends the same way. *)
Inductive model_stop :=
| Stop_output_limit
| Stop_withheld
| Stop_repeating.

(** [T] is the time a provider stated. The laws carry it and never read it.
    A size or a stated wait is the same failure in either stage, because what
    the host does next is the same. *)
Inductive failure (T : Type) :=
| Runtime_refused
| Walk_error
| Review_runtime_refused
| Review_error
| Review_no_verdict
| Review_many_verdicts
| Input_too_large (s : size_refusal)
| Provider_held (until : T)
| Model_stopped (m : model_stop).
Arguments Runtime_refused {T}.
Arguments Walk_error {T}.
Arguments Review_runtime_refused {T}.
Arguments Review_error {T}.
Arguments Review_no_verdict {T}.
Arguments Review_many_verdicts {T}.
Arguments Input_too_large {T}.
Arguments Provider_held {T}.
Arguments Model_stopped {T}.

(** How a walk's run ended. [Walk_refused] is a run its settings do not
    allow: every runtime candidate refused it, or its host or its tools could
    not be set up as they are written. *)
Inductive walk_end (D T : Type) :=
| Walk_answer (d : D)
| Walk_refused
| Walk_too_large (s : size_refusal)
| Walk_held (until : T)
| Walk_stopped (m : model_stop)
| Walk_crashed.
Arguments Walk_answer {D T}.
Arguments Walk_refused {D T}.
Arguments Walk_too_large {D T}.
Arguments Walk_held {D T}.
Arguments Walk_stopped {D T}.
Arguments Walk_crashed {D T}.

(** How the reviewer's run ended: the verdicts it submitted, in order. A
    reviewer whose model stopped is [Review_crashed]: the next review reads
    another draft, so the same end is not to be expected. *)
Inductive review_end (T : Type) :=
| Review_verdicts (vs : list verdict)
| Review_refused
| Review_too_large (s : size_refusal)
| Review_held (until : T)
| Review_crashed.
Arguments Review_verdicts {T}.
Arguments Review_refused {T}.
Arguments Review_too_large {T}.
Arguments Review_held {T}.
Arguments Review_crashed {T}.

(** What one event's walk, or the review of one connector answer, decided.
    Only [after_review] makes [Answered_reviewed]. *)
Inductive outcome (D T : Type) :=
| Answered (d : D)
| Answered_reviewed (d : D)
| Blocked (r : block_reason)
| Failed (f : failure T).
Arguments Answered {D T}.
Arguments Answered_reviewed {D T}.
Arguments Blocked {D T}.
Arguments Failed {D T}.

(** After the walk stage: decided, or a draft that waits for the review the
    declaration names. The draft is stored before the review runs. *)
Inductive walk_step (D T : Type) :=
| Decided (o : outcome D T)
| Needs_review (d : D).
Arguments Decided {D T}.
Arguments Needs_review {D T}.

Definition after_walk {W A D T : Type} (decl : walk_decl W A) (e : walk_end D T)
    : walk_step D T :=
  match e with
  | Walk_answer d =>
      match wd_review decl with
      | Some _ => Needs_review d
      | None => Decided (Answered d)
      end
  | Walk_refused => Decided (Failed Runtime_refused)
  | Walk_too_large s => Decided (Failed (Input_too_large s))
  | Walk_held t => Decided (Failed (Provider_held t))
  | Walk_stopped m => Decided (Failed (Model_stopped m))
  | Walk_crashed => Decided (Failed Walk_error)
  end.

(** Exactly one verdict decides. A second verdict fails the review even
    when the first was [Pass]. *)
Definition verdict_outcome {D T : Type} (d : D) (vs : list verdict) : outcome D T :=
  match vs with
  | [] => Failed Review_no_verdict
  | [Pass] => Answered_reviewed d
  | [Block b] => Blocked b
  | _ :: _ :: _ => Failed Review_many_verdicts
  end.

Definition after_review {D T : Type} (d : D) (r : review_end T) : outcome D T :=
  match r with
  | Review_verdicts vs => verdict_outcome d vs
  | Review_refused => Failed Review_runtime_refused
  | Review_too_large s => Failed (Input_too_large s)
  | Review_held t => Failed (Provider_held t)
  | Review_crashed => Failed Review_error
  end.

(** The two stages put together, with [review] standing for the reviewer's
    run on a draft. [review_step] is [after_review]; the bug part puts wrong
    versions in its place. *)
Definition decide_with {W A D T : Type} (review_step : D -> review_end T -> outcome D T)
    (decl : walk_decl W A) (e : walk_end D T) (review : D -> review_end T) : outcome D T :=
  match after_walk decl e with
  | Decided o => o
  | Needs_review d => review_step d (review d)
  end.

Definition decide_outcome {W A D T : Type} (decl : walk_decl W A) (e : walk_end D T)
    (review : D -> review_end T) : outcome D T :=
  decide_with after_review decl e review.

Definition outcome_port {D T : Type} (o : outcome D T) : walk_out :=
  match o with
  | Answered _ => Walk_answered
  | Answered_reviewed _ => Walk_answered
  | Blocked _ => Walk_blocked
  | Failed _ => Walk_failed
  end.

Definition outcome_draft {D T : Type} (o : outcome D T) : option D :=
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
Definition connector_answer_outcome {W D T : Type} (reviewer : option W) (d : D)
    (review : D -> review_end T) : outcome D T :=
  match reviewer with
  | Some _ => after_review d (review d)
  | None => Answered d
  end.

Lemma decide_outcome_cases : forall (W A D T : Type) (decl : walk_decl W A) (e : walk_end D T)
    review o,
    decide_outcome decl e review = o ->
    (exists d, e = Walk_answer d /\ wd_review decl = None /\ o = Answered d)
    \/ (exists d r, e = Walk_answer d /\ wd_review decl = Some r /\ o = after_review d (review d))
    \/ (e = Walk_refused /\ o = Failed Runtime_refused)
    \/ (exists s, e = Walk_too_large s /\ o = Failed (Input_too_large s))
    \/ (exists t, e = Walk_held t /\ o = Failed (Provider_held t))
    \/ (exists m, e = Walk_stopped m /\ o = Failed (Model_stopped m))
    \/ (e = Walk_crashed /\ o = Failed Walk_error).
Proof.
  intros W A D T decl e review o H. unfold decide_outcome, decide_with, after_walk in H.
  destruct e as [d | | s | t | m |].
  - revert H. destruct (wd_review decl) as [r|] eqn:Er; intros H; cbn in H.
    + right; left. exists d, r. split; [reflexivity|]. split; [reflexivity | symmetry; exact H].
    + left. exists d. split; [reflexivity|]. split; [reflexivity | symmetry; exact H].
  - right; right; left. cbn in H. split; [reflexivity | symmetry; exact H].
  - right; right; right; left. exists s. cbn in H. split; [reflexivity | symmetry; exact H].
  - right; right; right; right; left. exists t. cbn in H.
    split; [reflexivity | symmetry; exact H].
  - right; right; right; right; right; left. exists m. cbn in H.
    split; [reflexivity | symmetry; exact H].
  - right; right; right; right; right; right. cbn in H.
    split; [reflexivity | symmetry; exact H].
Qed.

Lemma after_review_pass : forall (D T : Type) (d0 d : D) (r : review_end T),
    after_review d0 r = Answered_reviewed d <-> d = d0 /\ r = Review_verdicts [Pass].
Proof.
  intros D T d0 d r. split.
  - intros H. destruct r as [vs | | s | t |]; cbn in H; try discriminate H.
    destruct vs as [|v vs]; cbn in H; [discriminate H|].
    destruct v as [|b]; destruct vs as [|v' vs]; cbn in H; try discriminate H.
    injection H as H. split; [symmetry; exact H | reflexivity].
  - intros [Hd Hr]. subst. reflexivity.
Qed.

Lemma after_review_block : forall (D T : Type) (d0 : D) (r : review_end T) b,
    after_review d0 r = Blocked b <-> r = Review_verdicts [Block b].
Proof.
  intros D T d0 r b. split.
  - intros H. destruct r as [vs | | s | t |]; cbn in H; try discriminate H.
    destruct vs as [|v vs]; cbn in H; [discriminate H|].
    destruct v as [|b']; destruct vs as [|v' vs]; cbn in H; try discriminate H.
    injection H as H. subst b'. reflexivity.
  - intros Hr. subst. reflexivity.
Qed.

Lemma after_review_not_plain : forall (D T : Type) (d0 d : D) (r : review_end T),
    after_review d0 r <> Answered d.
Proof.
  intros D T d0 d r H. destruct r as [vs | | s | t |]; cbn in H; try discriminate H.
  destruct vs as [|v vs]; cbn in H; [discriminate H|].
  destruct v; destruct vs; cbn in H; discriminate H.
Qed.

Theorem reviewed_answer_needs_one_pass :
  forall (W A D T : Type) (decl : walk_decl W A) (e : walk_end D T) review (d : D),
    decide_outcome decl e review = Answered_reviewed d <->
    (exists r, wd_review decl = Some r) /\ e = Walk_answer d /\ review d = Review_verdicts [Pass].
Proof.
  intros W A D T decl e review d. split.
  - intros H. destruct (decide_outcome_cases W A D T decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]]
        | [[He Ho] | [[s [He Ho]] | [[t [He Ho]] | [[m [He Ho]] | [He Ho]]]]]]];
      try discriminate Ho.
    symmetry in Ho. apply after_review_pass in Ho. destruct Ho as [Hd Hv]. subst d0.
    split; [exists r; exact Hr | split; [exact He | exact Hv]].
  - intros [[r Hr] [He Hv]]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. cbn. rewrite Hv. reflexivity.
Qed.

Theorem blocked_needs_one_block :
  forall (W A D T : Type) (decl : walk_decl W A) (e : walk_end D T) review b,
    decide_outcome decl e review = Blocked b <->
    exists d r, wd_review decl = Some r /\ e = Walk_answer d
                /\ review d = Review_verdicts [Block b].
Proof.
  intros W A D T decl e review b. split.
  - intros H. destruct (decide_outcome_cases W A D T decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]]
        | [[He Ho] | [[s [He Ho]] | [[t [He Ho]] | [[m [He Ho]] | [He Ho]]]]]]];
      try discriminate Ho.
    symmetry in Ho. apply after_review_block in Ho.
    exists d0, r. split; [exact Hr | split; [exact He | exact Ho]].
  - intros [d [r [Hr [He Hv]]]]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. cbn. rewrite Hv. reflexivity.
Qed.

Theorem plain_answers_come_only_from_unreviewed_walks :
  forall (W A D T : Type) (decl : walk_decl W A) (e : walk_end D T) review (d : D),
    decide_outcome decl e review = Answered d <-> wd_review decl = None /\ e = Walk_answer d.
Proof.
  intros W A D T decl e review d. split.
  - intros H. destruct (decide_outcome_cases W A D T decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]]
        | [[He Ho] | [[s [He Ho]] | [[t [He Ho]] | [[m [He Ho]] | [He Ho]]]]]]];
      try discriminate Ho.
    + injection Ho as Ho. subst. split; [exact Hr | reflexivity].
    + exfalso. symmetry in Ho. exact (after_review_not_plain D T d0 d (review d0) Ho).
  - intros [Hr He]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. reflexivity.
Qed.

Theorem a_second_verdict_fails_the_review : forall (D T : Type) (d : D) v1 v2 vs,
    after_review (T := T) d (Review_verdicts (v1 :: v2 :: vs)) = Failed Review_many_verdicts.
Proof. intros D T d [|b] v2 vs; reflexivity. Qed.

(** The time a provider stated leaves as it came, whichever stage it stopped.
    The type alone only keeps the laws from making one up. *)
Theorem walk_held_time_is_carried :
  forall (W A D T : Type) (decl : walk_decl W A) (t : T) (review : D -> review_end T),
    decide_outcome decl (Walk_held t) review = Failed (Provider_held t).
Proof. reflexivity. Qed.

Theorem review_held_time_is_carried : forall (D T : Type) (d : D) (t : T),
    after_review d (Review_held t) = Failed (Provider_held t).
Proof. reflexivity. Qed.

Theorem only_answers_carry_drafts : forall (D T : Type) (o : outcome D T),
    outcome_draft o = None <-> outcome_port o <> Walk_answered.
Proof.
  intros D T [d | d | b | f]; simpl; split; intros H;
    first [ discriminate H | discriminate | reflexivity | (exfalso; apply H; reflexivity) ].
Qed.

(** What reaches a guest is what the turn wrote: a review passes or stops
    an answer and never rewrites it. *)
Theorem connector_answers_go_as_the_turn_wrote_them :
  forall (W D T : Type) (reviewer : option W) (d d' : D) (review : D -> review_end T),
    outcome_draft (connector_answer_outcome reviewer d review) = Some d' -> d' = d.
Proof.
  intros W D T reviewer d d' review H. unfold connector_answer_outcome in H.
  destruct reviewer as [r|]; cbv beta iota in H.
  - destruct (after_review d (review d)) as [x | x | b | f] eqn:E; cbn in H;
      try discriminate H.
    + exfalso. exact (after_review_not_plain D T d x (review d) E).
    + injection H as H. subst d'. apply after_review_pass in E. exact (proj1 E).
  - cbn in H. injection H as H. symmetry. exact H.
Qed.

(** On a reviewed connector path an answer goes only after exactly one
    [Pass]. *)
Theorem reviewed_connector_answers_need_one_pass :
  forall (W D T : Type) (r : W) (d d' : D) (review : D -> review_end T),
    outcome_draft (connector_answer_outcome (Some r) d review) = Some d' ->
    review d = Review_verdicts [Pass].
Proof.
  intros W D T r d d' review H. unfold connector_answer_outcome in H. cbv beta iota in H.
  destruct (after_review d (review d)) as [x | x | b | f] eqn:E; cbn in H;
    try discriminate H.
  - exfalso. exact (after_review_not_plain D T d x (review d) E).
  - apply after_review_pass in E. exact (proj2 E).
Qed.

Theorem unreviewed_connector_answers_go_unchanged :
  forall (W D T : Type) (d : D) (review : D -> review_end T),
    connector_answer_outcome (None : option W) d review = Answered d.
Proof. reflexivity. Qed.

(** * Release

    A connector answer that waits for its cable leaves only through
    [release]. The host reads the cable, has its reviewer read the draft,
    reads the cable again, and reads last whether the writer may still hear
    the Keeper. The later readings are functions, so each is made only when
    the answer depends on it. *)

(** Whether the writer may hear the Keeper, as one reading of the accounts
    says. *)
Inductive writer_access :=
| Let_in
| Let_out
| Access_unread.

(** The answer cable as one reading of the patches found it. [C] names the
    cable together with its patch, since two patches may use one cable id.
    [ac_closed] is why it carries nothing now: its patch may not speak for the
    Keeper, it is not for this writer, or its gate is shut or unread. *)
Record answer_cable (C W B : Type) := {
  ac_id : C;
  ac_reviewer : option W;
  ac_closed : option B
}.
Arguments ac_id {C W B}.
Arguments ac_reviewer {C W B}.
Arguments ac_closed {C W B}.

(** Why an answer stays. *)
Inductive held_answer (B T : Type) :=
| Held_closed (why : B)
| Held_blocked (r : block_reason)
| Held_failed (f : failure T)
| Held_path_changed
| Held_let_out
| Held_access_unread.
Arguments Held_closed {B T}.
Arguments Held_blocked {B T}.
Arguments Held_failed {B T}.
Arguments Held_path_changed {B T}.
Arguments Held_let_out {B T}.
Arguments Held_access_unread {B T}.

Inductive release_decision (D B T : Type) :=
| Goes_out (d : D)
| Stays (why : held_answer B T).
Arguments Goes_out {D B T}.
Arguments Stays {D B T}.

Section Release.
  Context {C W B D T : Type}.
  Variable same_cable : C -> C -> bool.
  Variable same_reviewer : W -> W -> bool.

  Definition held_by_access (now : writer_access) : option (held_answer B T) :=
    match now with
    | Let_in => None
    | Let_out => Some Held_let_out
    | Access_unread => Some Held_access_unread
    end.

  (** Whether the draft stays before its reviewer is asked. The reviewer is a
      model: it reads only an answer that could still go. *)
  Definition held_before_review (first : answer_cable C W B)
      (now : unit -> writer_access) : option (held_answer B T) :=
    match ac_closed first with
    | Some why => Some (Held_closed why)
    | None =>
        match ac_reviewer first with
        | None => None
        | Some _ => held_by_access (now tt)
        end
    end.

  (** Why the reading after the review of [reviewer] does not carry the
      answer that review passed. *)
  Definition held_by_second_reading (first : answer_cable C W B) (reviewer : W)
      (second : option (answer_cable C W B)) : option (held_answer B T) :=
    match second with
    | None => Some Held_path_changed
    | Some again =>
        match ac_closed again with
        | Some why => Some (Held_closed why)
        | None =>
            match ac_reviewer again with
            | None => Some Held_path_changed
            | Some other =>
                if same_cable (ac_id first) (ac_id again) && same_reviewer reviewer other
                then None else Some Held_path_changed
            end
        end
    end.

  (** Whether the answer [o] of [connector_answer_outcome] goes out. An
      outcome that does not fit the cable, a plain answer where a reviewer is
      named or a passed one where none is, stays. *)
  Definition release (first : answer_cable C W B) (o : outcome D T)
      (second : unit -> option (answer_cable C W B)) (now : unit -> writer_access)
      : release_decision D B T :=
    let to_the_writer d :=
      match held_by_access (now tt) with
      | None => Goes_out d
      | Some why => Stays why
      end in
    match ac_closed first with
    | Some why => Stays (Held_closed why)
    | None =>
        match o with
        | Blocked r => Stays (Held_blocked r)
        | Failed f => Stays (Held_failed f)
        | Answered d =>
            match ac_reviewer first with
            | None => to_the_writer d
            | Some _ => Stays (Held_failed Review_no_verdict)
            end
        | Answered_reviewed d =>
            match ac_reviewer first with
            | None => Stays Held_path_changed
            | Some reviewer =>
                match held_by_second_reading first reviewer (second tt) with
                | Some why => Stays why
                | None => to_the_writer d
                end
            end
        end
    end.

  (** Nothing that would have gone is lost by not asking the reviewer, as
      long as the writer's access stays as it was read. *)
  Theorem an_answer_held_before_its_review_could_not_go :
    forall first now why, held_before_review first now = Some why ->
    forall o second d, release first o second now <> Goes_out d.
  Proof.
    intros first now why Held o second d. unfold held_before_review in Held.
    unfold release. destruct (ac_closed first); [discriminate|].
    destruct (ac_reviewer first) as [r|]; [|discriminate Held].
    rewrite Held. destruct o as [x|x|b|f]; try discriminate.
    destruct (held_by_second_reading first r (second tt)); discriminate.
  Qed.

  Hypothesis same_cable_exact : forall a b, same_cable a b = true <-> a = b.
  Hypothesis same_reviewer_exact : forall a b, same_reviewer a b = true <-> a = b.

  Lemma held_by_second_reading_exact : forall first reviewer second,
      held_by_second_reading first reviewer second = None <->
      second = Some {| ac_id := ac_id first; ac_reviewer := Some reviewer; ac_closed := None |}.
  Proof.
    intros first reviewer second. split.
    - intros H. destruct second as [[id [other|] [why|]]|]; cbn in H; try discriminate H.
      destruct (same_cable (ac_id first) id) eqn:Ec; cbn in H; [|discriminate H].
      destruct (same_reviewer reviewer other) eqn:Er; [|discriminate H].
      apply same_cable_exact in Ec. apply same_reviewer_exact in Er. subst. reflexivity.
    - intros ->. cbn.
      rewrite (proj2 (same_cable_exact _ _) eq_refl).
      rewrite (proj2 (same_reviewer_exact _ _) eq_refl). reflexivity.
  Qed.

  (** What goes out is what the turn wrote, on a cable that was open, to a
      writer who may hear it now. When the cable names a reviewer, that
      reviewer passed this very draft, and the reading after it found the
      same open cable with the same reviewer. An answer with all of that does
      go out. *)
  Theorem what_goes_out_passed_every_check :
    forall first d review second now d',
      release first (connector_answer_outcome (ac_reviewer first) d review) second now
        = Goes_out d' <->
      d' = d /\ ac_closed first = None /\ now tt = Let_in /\
      (ac_reviewer first <> None ->
         review d = Review_verdicts [Pass] /\ second tt = Some first).
  Proof.
    intros first d review second now d'.
    unfold release. destruct first as [id [reviewer|] [why|]]; cbn.
    - split; [discriminate | intros [_ [H _]]; discriminate H].
    - split.
      + intros H.
        destruct (after_review d (review d)) as [x | x | b | f] eqn:E; try discriminate H.
        apply after_review_pass in E as [-> Passed].
        destruct (held_by_second_reading _ reviewer (second tt)) eqn:Es; [discriminate H|].
        apply held_by_second_reading_exact in Es. cbn in Es.
        destruct (now tt); try discriminate H. cbn in H. injection H as <-.
        repeat split; [exact Passed | exact Es].
      + intros [-> [_ [Now Checked]]].
        destruct (Checked ltac:(discriminate)) as [Passed Same].
        rewrite Passed. cbn. rewrite Same.
        match goal with
        | |- context [held_by_second_reading ?f ?r ?s] =>
            replace (held_by_second_reading f r s) with (@None (held_answer B T))
              by (symmetry; apply held_by_second_reading_exact; reflexivity)
        end.
        rewrite Now. reflexivity.
    - split; [discriminate | intros [_ [H _]]; discriminate H].
    - split.
      + intros H. destruct (now tt); try discriminate H. cbn in H. injection H as <-.
        split; [reflexivity|]. split; [reflexivity|]. split; [reflexivity|].
        intros No. contradiction No. reflexivity.
      + intros [-> [_ [Now _]]]. rewrite Now. reflexivity.
  Qed.
End Release.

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

(** * Intake *)

(** A proof-only model of how a Keeper turn takes waiting events today
    ([keeper_heartbeat_stimulus_intake.ml], [source_scope] and
    [extended_source_scope]). The turn takes events in order, at most [n] of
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
  {| wd_id := id; wd_keeper := 0; wd_host_is_operator := true; wd_tools := tools; wd_names_a_site := false;
     wd_memory := Memory_none; wd_review := None |}.

(** Walk 0, which walk 1 reviews. *)
Definition reviewed_walk : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := []; wd_names_a_site := false;
     wd_memory := Memory_none; wd_review := Some 1 |}.

(** Walk 1 on Keeper 0: no review of its own, no tool and no cable. *)
Definition quiet_reviewer : walk_decl nat nat :=
  {| wd_id := 1; wd_keeper := 0; wd_host_is_operator := true; wd_tools := []; wd_names_a_site := false;
     wd_memory := Memory_digest; wd_review := None |}.

(** The request cable in [config/patch-templates/connector-path.toml],
    with Keeper 0 at both ends. *)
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
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := false; wd_tools := []; wd_names_a_site := false;
     wd_memory := Memory_none; wd_review := None |}.

Theorem bug_dropping_the_host_rule_runs_a_walk_on_a_person_keeper :
  check_with Nat.eqb Nat.eqb (all_but Rule_host) [person_keeper_walk] [] = []
  /\ check Nat.eqb Nat.eqb [person_keeper_walk] [] <> []
  /\ wd_host_is_operator person_keeper_walk = false.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|]. reflexivity.
Qed.

Definition digest_search_walks : list (walk_decl nat nat) :=
  [ {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [Web_search]; wd_names_a_site := false;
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
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := []; wd_names_a_site := false;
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

Definition looking_walk (names_a_site : bool) : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [Browser_look];
     wd_names_a_site := names_a_site; wd_memory := Memory_none; wd_review := None |}.

Theorem a_looking_walk_that_answers_its_keeper_is_accepted :
  check Nat.eqb Nat.eqb [looking_walk true]
    [{| cable_from := From_other; cable_to := To_walk_run 0 |};
     {| cable_from := From_walk 0 Walk_answered; cable_to := To_host_inbox |}] = [].
Proof. vm_compute. reflexivity. Qed.

Theorem bug_dropping_the_private_answer_rule_lets_a_signed_in_page_into_a_switch :
  check_with Nat.eqb Nat.eqb (all_but Rule_private_answer)
    [looking_walk true; plain_walk 1 [Web_search]] [digest_to_switch; switch_to_search] = []
  /\ check Nat.eqb Nat.eqb [looking_walk true; plain_walk 1 [Web_search]]
       [digest_to_switch; switch_to_search] <> []
  /\ reads_something_private (looking_walk true) = true
  /\ cable_from digest_to_switch = From_walk (wd_id (looking_walk true)) Walk_answered
  /\ cable_to digest_to_switch <> To_host_inbox.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. split; [reflexivity | discriminate].
Qed.

Theorem bug_dropping_the_sites_rule_lets_a_page_choose_where_a_walk_goes :
  check_with Nat.eqb Nat.eqb (all_but Rule_sites) [looking_walk false] [] = []
  /\ check Nat.eqb Nat.eqb [looking_walk false] [] <> []
  /\ In Browser_look (wd_tools (looking_walk false)) /\ opens_sites Browser_look = true
  /\ wd_names_a_site (looking_walk false) = false.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [left; reflexivity|]. split; reflexivity.
Qed.

Definition dangling_review_walk : walk_decl nat nat :=
  {| wd_id := 0; wd_keeper := 0; wd_host_is_operator := true; wd_tools := []; wd_names_a_site := false;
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
  {| wd_id := 1; wd_keeper := 0; wd_host_is_operator := true; wd_tools := [Web_search]; wd_names_a_site := false;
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
  {| wd_id := 1; wd_keeper := 5; wd_host_is_operator := true; wd_tools := []; wd_names_a_site := false;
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
  - destruct bug_dropping_the_private_answer_rule_lets_a_signed_in_page_into_a_switch
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_sites_rule_lets_a_page_choose_where_a_walk_goes as [H1 [H2 _]].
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

Definition after_review_no_verdict_passes {D T : Type} (d : D) (r : review_end T)
    : outcome D T :=
  match r with
  | Review_verdicts [] => Answered_reviewed d
  | Review_verdicts (_ :: _) => after_review d r
  | Review_refused => after_review d r
  | Review_too_large _ => after_review d r
  | Review_held _ => after_review d r
  | Review_crashed => after_review d r
  end.

Theorem bug_a_missing_verdict_sends_the_draft :
  ~ (forall (decl : walk_decl nat nat) (e : walk_end nat unit) review d,
       decide_with after_review_no_verdict_passes decl e review = Answered_reviewed d ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H reviewed_walk (Walk_answer 7) (fun _ => Review_verdicts []) 7 eq_refl) as Hv.
  discriminate Hv.
Qed.

Definition after_review_block_sends_draft {D T : Type} (d : D) (r : review_end T)
    : outcome D T :=
  match r with
  | Review_verdicts [Block _] => Answered_reviewed d
  | Review_verdicts [] => after_review d r
  | Review_verdicts [Pass] => after_review d r
  | Review_verdicts (_ :: _ :: _) => after_review d r
  | Review_refused => after_review d r
  | Review_too_large _ => after_review d r
  | Review_held _ => after_review d r
  | Review_crashed => after_review d r
  end.

Theorem bug_a_blocked_draft_is_sent :
  ~ (forall (decl : walk_decl nat nat) (e : walk_end nat unit) review d,
       decide_with after_review_block_sends_draft decl e review = Answered_reviewed d ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H reviewed_walk (Walk_answer 7) (fun _ => Review_verdicts [Block Secret]) 7 eq_refl)
    as Hv.
  discriminate Hv.
Qed.

Definition connector_answer_skipping_review {W D T : Type} (reviewer : option W) (d : D)
    (review : D -> review_end T) : outcome D T :=
  Answered d.

Theorem bug_a_connector_answer_that_skips_its_review_sends_a_blocked_answer :
  ~ (forall (r d d' : nat) (review : nat -> review_end unit),
       outcome_draft (connector_answer_skipping_review (Some r) d review) = Some d' ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H 1 7 7 (fun _ => Review_verdicts [Block Secret]) eq_refl) as Hv.
  discriminate Hv.
Qed.

(** In the examples a cable is a patch and an id in it, and a reviewer is a
    number. *)
Definition same_pair (a b : nat * nat) : bool :=
  Nat.eqb (fst a) (fst b) && Nat.eqb (snd a) (snd b).
Definition reviewed_cable (patch reviewer : nat) : answer_cable (nat * nat) nat unit :=
  {| ac_id := (patch, 0); ac_reviewer := Some reviewer; ac_closed := None |}.

Example a_passed_answer_goes_out :
  release same_pair Nat.eqb (reviewed_cable 0 1)
    (connector_answer_outcome (Some 1) 7 (fun _ => (Review_verdicts [Pass] : review_end unit)))
    (fun _ => Some (reviewed_cable 0 1)) (fun _ => Let_in) = Goes_out 7.
Proof. reflexivity. Qed.

(** The cable is read once, before the review. *)
Definition release_on_one_reading (first : answer_cable (nat * nat) nat unit)
    (o : outcome nat unit) (now : unit -> writer_access) : release_decision nat unit unit :=
  release same_pair Nat.eqb first o (fun _ => Some first) now.

Theorem bug_one_reading_sends_what_the_new_reviewer_never_read :
  release_on_one_reading (reviewed_cable 0 1) (Answered_reviewed 7) (fun _ => Let_in)
    = Goes_out 7 /\
  release same_pair Nat.eqb (reviewed_cable 0 1) (Answered_reviewed 7 : outcome nat unit)
    (fun _ => Some (reviewed_cable 0 2)) (fun _ => Let_in) = Stays Held_path_changed.
Proof. split; reflexivity. Qed.

(** A cable is known by its id alone, so another patch's cable stands in for
    the one the review was for. *)
Definition same_id_only (a b : nat * nat) : bool := Nat.eqb (snd a) (snd b).

Theorem bug_a_cable_id_without_its_patch_takes_another_patchs_cable :
  release same_id_only Nat.eqb (reviewed_cable 0 1) (Answered_reviewed 7 : outcome nat unit)
    (fun _ => Some (reviewed_cable 1 1)) (fun _ => Let_in) = Goes_out 7 /\
  release same_pair Nat.eqb (reviewed_cable 0 1) (Answered_reviewed 7 : outcome nat unit)
    (fun _ => Some (reviewed_cable 1 1)) (fun _ => Let_in) = Stays Held_path_changed.
Proof. split; reflexivity. Qed.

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
