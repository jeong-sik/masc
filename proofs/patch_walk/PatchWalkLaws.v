(** Patch walk laws: the closed decisions of a named Keeper walk that a patch
    cable runs, with mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable core to [lib/patch_walk_laws/patch_walk_laws.{ml,mli}]. The
    design is [docs/rfc/RFC-a-patch-cable-runs-a-named-keeper-walk.md].

    The file has seven parts.
    - Tools: the closed sum of lookup tools a walk may hold.
    - Wiring: the check a patch save runs over every walk and cable of the
      enabled patches, what a passing check guarantees, and the tools each
      stage of a run holds.
    - Outcome: what a walk run and its review decide, and which output jack
      carries what.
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
      [To_other]. A guest cable into the walk of a Keeper other than the
      guest's is read as [To_other] too, so that the walk which answers a
      guest is the guest's own Keeper's rests on that reading. Walk references
      carry their patch, because a walk address resolves only in the patch
      that declares it.
    - [check] and [stage_tools] take the caller's equality on walk and
      Keeper names; it must decide equality. A caller may carry more beside a
      Keeper's name, such as whose cable it is, as long as its equality is
      that of the names: no rule reads the rest.
    - Which walk answers a guest message: the guest inbox reads the two guest
      cables itself for each message, and the engine routes nothing for them.
    - The loop check and the operator authority a patch write needs; both
      stay in the patch store.
    - Whether each [walk_tool] value reads nothing private and needs no
      Keeper identity.
    - What a guest walk reads: the guest's conversation, the event record and
      the digest fixed at take time are assembled in OCaml. The order of one
      guest conversation's messages is kept by the guest inbox.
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
      [stored_complete], a recipient's [allowed] (the wiring revision and
      the guest grant), the recipients' stored statuses a [Step_emit]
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

(** A walk as the save check reads it. [wd_host_is_operator] says the named
    Keeper is a registered operator Keeper; the caller resolves it. *)
Record walk_decl (W : Type) := {
  wd_id : W;
  wd_host_is_operator : bool;
  wd_tools : list walk_tool;
  wd_memory : memory_mode;
  wd_review : option W
}.
Arguments Build_walk_decl {W}.
Arguments wd_id {W}.
Arguments wd_host_is_operator {W}.
Arguments wd_tools {W}.
Arguments wd_memory {W}.
Arguments wd_review {W}.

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

(** Where a cable starts. [W] names a walk with its patch, [A] a
    Keeper that Slack guests write to.
    [From_other] is every other out jack. *)
Inductive cable_source (W A : Type) :=
| From_walk (w : W) (p : walk_out)
| From_guest_message (keeper : A)
| From_other.
Arguments From_walk {W A}.
Arguments From_guest_message {W A}.
Arguments From_other {W A}.

(** Where a cable ends. [To_host_inbox] is the inbox of the Keeper that hosts
    the walk the cable leaves. [To_other] is every other in jack: another
    Keeper's inbox, group, Add-on and utility jacks, Switch, Gate, Fusion,
    webhooks and other connectors. A Switch or a Gate passes its event on,
    so [To_other] may lead anywhere. *)
Inductive cable_target (W A : Type) :=
| To_walk_run (w : W)
| To_guest_reply (keeper : A)
| To_host_inbox
| To_other.
Arguments To_walk_run {W A}.
Arguments To_guest_reply {W A}.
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
| Guest_message_not_to_walk (keeper : A)
| Guest_message_twice (keeper : A)
| Guest_walk_unreviewed (w : W)
| Guest_walk_other_input (w : W)
| Guest_answer_twice (w : W)
| Guest_walk_unanswered (w : W)
| Guest_answer_elsewhere (w : W)
| Reply_not_from_guest_walk (keeper : A).
Arguments Duplicate_walk {W A}.
Arguments Host_not_operator {W A}.
Arguments Digest_sends_outside {W A}.
Arguments Digest_answer_elsewhere {W A}.
Arguments Review_missing {W A}.
Arguments Reviewer_has_review {W A}.
Arguments Reviewer_sends_outside {W A}.
Arguments Reviewer_wired {W A}.
Arguments Unknown_walk {W A}.
Arguments Guest_message_not_to_walk {W A}.
Arguments Guest_message_twice {W A}.
Arguments Guest_walk_unreviewed {W A}.
Arguments Guest_walk_other_input {W A}.
Arguments Guest_answer_twice {W A}.
Arguments Guest_walk_unanswered {W A}.
Arguments Guest_answer_elsewhere {W A}.
Arguments Reply_not_from_guest_walk {W A}.

(** The rules of the save check. The check runs every rule; the bug part
    switches one off at a time. *)
Inductive wiring_rule :=
| Rule_unique_walks
| Rule_host
| Rule_digest_tools
| Rule_digest_answer
| Rule_review_target
| Rule_reviewer
| Rule_guest_reviewed
| Rule_guest_one_input
| Rule_guest_one_answer
| Rule_endpoint
| Rule_guest_target
| Rule_answer
| Rule_reply
| Rule_unique_guest_keepers.

Definition all_rules : wiring_rule -> bool := fun _ => true.

Section Wiring.
  Context {W A : Type} (W_eqb : W -> W -> bool) (A_eqb : A -> A -> bool).
  Hypothesis W_eqb_eq : forall x y, W_eqb x y = true <-> x = y.
  Hypothesis A_eqb_eq : forall x y, A_eqb x y = true <-> x = y.

  Definition declares (ws : list (walk_decl W)) (w : W) : bool :=
    existsb (fun d => W_eqb (wd_id d) w) ws.

  Fixpoint find_walk (ws : list (walk_decl W)) (w : W) : option (walk_decl W) :=
    match ws with
    | [] => None
    | d :: ws' => if W_eqb (wd_id d) w then Some d else find_walk ws' w
    end.

  Definition reviews (w : W) (d : walk_decl W) : bool :=
    match wd_review d with
    | Some r => W_eqb r w
    | None => false
    end.

  Definition is_digest (d : walk_decl W) : bool :=
    match wd_memory d with
    | Memory_digest => true
    | Memory_none => false
    end.

  Definition plugs_run (w : W) (c : cable W A) : bool :=
    match cable_to c with
    | To_walk_run x => W_eqb x w
    | To_guest_reply _ => false
    | To_host_inbox => false
    | To_other => false
    end.

  Definition from_walk (w : W) (c : cable W A) : bool :=
    match cable_from c with
    | From_walk x _ => W_eqb x w
    | From_guest_message _ => false
    | From_other => false
    end.

  Definition answers_from (w : W) (c : cable W A) : bool :=
    match cable_from c with
    | From_walk x Walk_answered => W_eqb x w
    | From_walk _ Walk_blocked => false
    | From_walk _ Walk_failed => false
    | From_guest_message _ => false
    | From_other => false
    end.

  (** A digest walk's answer may end here: the inbox of its own Keeper,
      whose ordinary turn already holds that whole memory, or a guest reply
      jack, which the guest wiring rules close further. *)
  Definition answer_stays (c : cable W A) : bool :=
    match cable_to c with
    | To_walk_run _ => false
    | To_guest_reply _ => true
    | To_host_inbox => true
    | To_other => false
    end.

  (** [c] carries the messages of Keeper [a]'s guests into walk [w]. *)
  Definition guest_input (a : A) (w : W) (c : cable W A) : bool :=
    match cable_from c with
    | From_guest_message a' =>
        match cable_to c with
        | To_walk_run w' => A_eqb a' a && W_eqb w' w
        | To_guest_reply _ => false
        | To_host_inbox => false
        | To_other => false
        end
    | From_walk _ _ => false
    | From_other => false
    end.

  (** Some Keeper's guest messages reach walk [w]. *)
  Definition is_guest_walk (cs : list (cable W A)) (w : W) : bool :=
    existsb
      (fun c =>
         match cable_from c with
         | From_guest_message _ => plugs_run w c
         | From_walk _ _ => false
         | From_other => false
         end)
      cs.

  Definition host_rule (d : walk_decl W) : list (refusal W A) :=
    if wd_host_is_operator d then [] else [Host_not_operator (wd_id d)].

  (** A digest's facts must not ride a search query out of masc: not from the
      walk itself, and not from the jacks its answer reaches. The answer goes
      only to its own Keeper's inbox or a guest reply jack, so no Switch,
      Gate, Fusion, webhook or other Keeper carries it on. A digest walk's
      blocked and failed events carry closed codes only and may go anywhere;
      which of them fires, and the block reason, is an accepted channel of a
      few bits. *)
  Definition digest_tools_rule (d : walk_decl W) : list (refusal W A) :=
    if is_digest d && existsb sends_outside (wd_tools d)
    then [Digest_sends_outside (wd_id d)] else [].

  Definition digest_answer_rule (cs : list (cable W A)) (d : walk_decl W) : list (refusal W A) :=
    if is_digest d && existsb (fun c => answers_from (wd_id d) c && negb (answer_stays c)) cs
    then [Digest_answer_elsewhere (wd_id d)] else [].

  Definition review_target_rule (ws : list (walk_decl W)) (d : walk_decl W)
      : list (refusal W A) :=
    match wd_review d with
    | Some r => if declares ws r then [] else [Review_missing (wd_id d)]
    | None => []
    end.

  (** A reviewer runs only as a step of the walks it reviews: no cable
      touches its jacks. It reads their drafts, blocked ones too, so it sends
      nothing outside. *)
  Definition reviewer_rule (ws : list (walk_decl W)) (cs : list (cable W A))
      (d : walk_decl W) : list (refusal W A) :=
    if existsb (reviews (wd_id d)) ws then
      (match wd_review d with
       | Some _ => [Reviewer_has_review (wd_id d)]
       | None => []
       end)
      ++ (if existsb sends_outside (wd_tools d) then [Reviewer_sends_outside (wd_id d)] else [])
      ++ (if existsb (fun c => plugs_run (wd_id d) c || from_walk (wd_id d) c) cs
          then [Reviewer_wired (wd_id d)] else [])
    else [].

  Definition guest_reviewed_rule (cs : list (cable W A)) (d : walk_decl W)
      : list (refusal W A) :=
    if is_guest_walk cs (wd_id d) then
      match wd_review d with
      | Some _ => []
      | None => [Guest_walk_unreviewed (wd_id d)]
      end
    else [].

  (** A guest walk's one input is the guest cable. *)
  Definition guest_one_input_rule (cs : list (cable W A)) (d : walk_decl W)
      : list (refusal W A) :=
    if is_guest_walk cs (wd_id d) && two_or_more (plugs_run (wd_id d)) false cs
    then [Guest_walk_other_input (wd_id d)] else [].

  (** A guest walk's answer leaves on one cable: on two a guest would be
      answered twice, and on none the walk would run and no guest would hear
      it. *)
  Definition guest_one_answer_rule (cs : list (cable W A)) (d : walk_decl W)
      : list (refusal W A) :=
    if is_guest_walk cs (wd_id d) then
      (if two_or_more (answers_from (wd_id d)) false cs
       then [Guest_answer_twice (wd_id d)] else [])
      ++ (if existsb (answers_from (wd_id d)) cs
          then [] else [Guest_walk_unanswered (wd_id d)])
    else [].

  Definition endpoint_rule (ws : list (walk_decl W)) (c : cable W A) : list (refusal W A) :=
    (match cable_from c with
     | From_walk w _ => if declares ws w then [] else [Unknown_walk w]
     | From_guest_message _ => []
     | From_other => []
     end)
    ++ (match cable_to c with
        | To_walk_run w => if declares ws w then [] else [Unknown_walk w]
        | To_guest_reply _ => []
        | To_host_inbox => []
        | To_other => []
        end).

  (** Guest messages go to a walk's run jack and nowhere else: a Keeper's
      inbox would open an ordinary turn on them. *)
  Definition guest_target_rule (c : cable W A) : list (refusal W A) :=
    match cable_from c with
    | From_guest_message a =>
        match cable_to c with
        | To_walk_run _ => []
        | To_guest_reply _ => [Guest_message_not_to_walk a]
        | To_host_inbox => [Guest_message_not_to_walk a]
        | To_other => [Guest_message_not_to_walk a]
        end
    | From_walk _ _ => []
    | From_other => []
    end.

  (** A guest walk's answer goes to the reply jack of the Keeper whose
      guests it hears. *)
  Definition answer_rule (cs : list (cable W A)) (c : cable W A) : list (refusal W A) :=
    match cable_from c with
    | From_walk w Walk_answered =>
        if is_guest_walk cs w then
          match cable_to c with
          | To_guest_reply a =>
              if existsb (guest_input a w) cs then [] else [Guest_answer_elsewhere w]
          | To_walk_run _ => [Guest_answer_elsewhere w]
          | To_host_inbox => [Guest_answer_elsewhere w]
          | To_other => [Guest_answer_elsewhere w]
          end
        else []
    | From_walk _ Walk_blocked => []
    | From_walk _ Walk_failed => []
    | From_guest_message _ => []
    | From_other => []
    end.

  (** A reply jack hears only the answer of the walk its own Keeper's guests
      reach. *)
  Definition reply_rule (cs : list (cable W A)) (c : cable W A) : list (refusal W A) :=
    match cable_to c with
    | To_guest_reply a =>
        match cable_from c with
        | From_walk w Walk_answered =>
            if existsb (guest_input a w) cs then [] else [Reply_not_from_guest_walk a]
        | From_walk _ Walk_blocked => [Reply_not_from_guest_walk a]
        | From_walk _ Walk_failed => [Reply_not_from_guest_walk a]
        | From_guest_message _ => [Reply_not_from_guest_walk a]
        | From_other => [Reply_not_from_guest_walk a]
        end
    | To_walk_run _ => []
    | To_host_inbox => []
    | To_other => []
    end.

  Definition guest_keepers (cs : list (cable W A)) : list A :=
    flat_map
      (fun c =>
         match cable_from c with
         | From_guest_message a => [a]
         | From_walk _ _ => []
         | From_other => []
         end)
      cs.

  Definition gate (on : wiring_rule -> bool) (r : wiring_rule) (rs : list (refusal W A))
      : list (refusal W A) :=
    if on r then rs else [].

  Definition walk_refusals_with (on : wiring_rule -> bool) (ws : list (walk_decl W))
      (cs : list (cable W A)) (d : walk_decl W) : list (refusal W A) :=
    gate on Rule_host (host_rule d)
    ++ gate on Rule_digest_tools (digest_tools_rule d)
    ++ gate on Rule_digest_answer (digest_answer_rule cs d)
    ++ gate on Rule_review_target (review_target_rule ws d)
    ++ gate on Rule_reviewer (reviewer_rule ws cs d)
    ++ gate on Rule_guest_reviewed (guest_reviewed_rule cs d)
    ++ gate on Rule_guest_one_input (guest_one_input_rule cs d)
    ++ gate on Rule_guest_one_answer (guest_one_answer_rule cs d).

  Definition cable_refusals_with (on : wiring_rule -> bool) (ws : list (walk_decl W))
      (cs : list (cable W A)) (c : cable W A) : list (refusal W A) :=
    gate on Rule_endpoint (endpoint_rule ws c)
    ++ gate on Rule_guest_target (guest_target_rule c)
    ++ gate on Rule_answer (answer_rule cs c)
    ++ gate on Rule_reply (reply_rule cs c).

  Definition check_with (on : wiring_rule -> bool) (ws : list (walk_decl W))
      (cs : list (cable W A)) : list (refusal W A) :=
    gate on Rule_unique_walks (map Duplicate_walk (repeated W_eqb [] (map wd_id ws)))
    ++ flat_map (walk_refusals_with on ws cs) ws
    ++ flat_map (cable_refusals_with on ws cs) cs
    ++ gate on Rule_unique_guest_keepers (map Guest_message_twice (repeated A_eqb [] (guest_keepers cs))).

  (** Every refusal of the walks and cables of the enabled patches, in a
      fixed order. A save goes through only when this is empty. *)
  Definition check (ws : list (walk_decl W)) (cs : list (cable W A)) : list (refusal W A) :=
    check_with all_rules ws cs.

  (** The tools each stage of a walk's run holds. The walk stage holds the
      walk's own lookups. The review stage holds the verdict tool first and
      then the lookups of the reviewer the walk itself names. A walk without
      a review has no review stage. *)
  Definition stage_tools (ws : list (walk_decl W)) (d : walk_decl W) (s : stage)
      : option (list offered_tool) :=
    match s with
    | Stage_walk => Some (map Offer_lookup (run_tools (wd_tools d)))
    | Stage_review =>
        match wd_review d with
        | Some r =>
            match find_walk ws r with
            | Some rd => Some (Offer_verdict :: map Offer_lookup (run_tools (wd_tools rd)))
            | None => None
            end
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
    intros w c. unfold plugs_run. destruct (cable_to c) as [x | b | |]; split; intros H;
      try discriminate.
    - apply W_eqb_eq in H. subst. reflexivity.
    - injection H as H. subst. apply W_eqb_eq. reflexivity.
  Qed.

  Lemma from_walk_iff : forall w c, from_walk w c = true <-> exists p, cable_from c = From_walk w p.
  Proof.
    intros w c. unfold from_walk. destruct (cable_from c) as [x p | a |]; split; intros H;
      try discriminate; try (destruct H; discriminate).
    - apply W_eqb_eq in H. subst. exists p. reflexivity.
    - destruct H as [p' Hp]. injection Hp as Hx Hp. subst. apply W_eqb_eq. reflexivity.
  Qed.

  Lemma answers_from_iff : forall w c,
      answers_from w c = true <-> cable_from c = From_walk w Walk_answered.
  Proof.
    intros w c. unfold answers_from. destruct (cable_from c) as [x [| |] | a |]; split; intros H;
      try discriminate.
    - apply W_eqb_eq in H. subst. reflexivity.
    - injection H as H. subst. apply W_eqb_eq. reflexivity.
  Qed.

  Lemma guest_input_iff : forall a w c, guest_input a w c = true <->
      cable_from c = From_guest_message a /\ cable_to c = To_walk_run w.
  Proof.
    intros a w c. unfold guest_input.
    destruct (cable_from c) as [x p | a' |]; destruct (cable_to c) as [y | b | |];
      split; intros H; try discriminate; try (destruct H; discriminate).
    - apply andb_true_iff in H. destruct H as [Ha Hw].
      apply A_eqb_eq in Ha. apply W_eqb_eq in Hw. subst. split; reflexivity.
    - destruct H as [Ha Hw]. injection Ha as Ha. injection Hw as Hw. subst.
      apply andb_true_iff. split; [apply A_eqb_eq | apply W_eqb_eq]; reflexivity.
  Qed.

  Lemma is_guest_walk_iff : forall cs w, is_guest_walk cs w = true <->
      exists c a, In c cs /\ cable_from c = From_guest_message a /\ cable_to c = To_walk_run w.
  Proof.
    intros cs w. unfold is_guest_walk. rewrite existsb_exists. split.
    - intros [c [Hc H]]. revert H. destruct (cable_from c) as [x p | a |] eqn:Ef; intros H;
        try discriminate.
      apply plugs_run_iff in H. exists c, a. repeat split; assumption.
    - intros [c [a [Hc [Hf Ht]]]]. exists c. split; [exact Hc|].
      rewrite Hf. apply plugs_run_iff. exact Ht.
  Qed.

  Lemma check_parts : forall ws cs, check ws cs = [] ->
      repeated W_eqb [] (map wd_id ws) = []
      /\ (forall d, In d ws -> walk_refusals_with all_rules ws cs d = [])
      /\ (forall c, In c cs -> cable_refusals_with all_rules ws cs c = [])
      /\ repeated A_eqb [] (guest_keepers cs) = [].
  Proof.
    intros ws cs H. unfold check, check_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H4].
    apply map_eq_nil in H1. apply map_eq_nil in H4.
    split; [exact H1|]. split; [|split; [|exact H4]].
    - intros d Hd. exact (flat_map_nil _ _ H2 d Hd).
    - intros c Hc. exact (flat_map_nil _ _ H3 c Hc).
  Qed.

  Lemma walk_refusals_parts : forall ws cs d, walk_refusals_with all_rules ws cs d = [] ->
      host_rule d = [] /\ digest_tools_rule d = [] /\ digest_answer_rule cs d = []
      /\ review_target_rule ws d = [] /\ reviewer_rule ws cs d = []
      /\ guest_reviewed_rule cs d = [] /\ guest_one_input_rule cs d = []
      /\ guest_one_answer_rule cs d = [].
  Proof.
    intros ws cs d H. unfold walk_refusals_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H]. apply app_eq_nil in H as [H4 H].
    apply app_eq_nil in H as [H5 H]. apply app_eq_nil in H as [H6 H].
    apply app_eq_nil in H as [H7 H8].
    repeat split; assumption.
  Qed.

  Lemma cable_refusals_parts : forall ws cs c, cable_refusals_with all_rules ws cs c = [] ->
      endpoint_rule ws c = [] /\ guest_target_rule c = [] /\ answer_rule cs c = []
      /\ reply_rule cs c = [].
  Proof.
    intros ws cs c H. unfold cable_refusals_with in H. rewrite !gate_all in H.
    apply app_eq_nil in H as [H1 H]. apply app_eq_nil in H as [H2 H].
    apply app_eq_nil in H as [H3 H4].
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
      existsb (reviews (wd_id d)) ws = true ->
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

  Lemma guest_reviewed_rule_nil : forall cs d, guest_reviewed_rule cs d = [] ->
      is_guest_walk cs (wd_id d) = true -> exists r, wd_review d = Some r.
  Proof.
    intros cs d H Hg. unfold guest_reviewed_rule in H. rewrite Hg in H. revert H.
    destruct (wd_review d) as [r|]; intros H; [exists r; reflexivity | discriminate].
  Qed.

  Lemma guest_one_input_rule_nil : forall cs d, guest_one_input_rule cs d = [] ->
      is_guest_walk cs (wd_id d) = true -> two_or_more (plugs_run (wd_id d)) false cs = false.
  Proof.
    intros cs d H Hg. unfold guest_one_input_rule in H. apply if_nil in H.
    rewrite Hg in H. exact H.
  Qed.

  Lemma guest_one_answer_rule_nil : forall cs d, guest_one_answer_rule cs d = [] ->
      is_guest_walk cs (wd_id d) = true ->
      two_or_more (answers_from (wd_id d)) false cs = false
      /\ existsb (answers_from (wd_id d)) cs = true.
  Proof.
    intros cs d H Hg. unfold guest_one_answer_rule in H. rewrite Hg in H.
    apply app_eq_nil in H as [H1 H2]. split; [exact (if_nil _ _ H1)|]. revert H2.
    destruct (existsb (answers_from (wd_id d)) cs); intros H2; [reflexivity | discriminate].
  Qed.

  Lemma endpoint_rule_nil : forall ws c, endpoint_rule ws c = [] ->
      (forall w p, cable_from c = From_walk w p -> declares ws w = true)
      /\ (forall w, cable_to c = To_walk_run w -> declares ws w = true).
  Proof.
    intros ws c H. unfold endpoint_rule in H. apply app_eq_nil in H as [H1 H2]. split.
    - intros w p Hf. rewrite Hf in H1. simpl in H1. revert H1.
      destruct (declares ws w); intros H1; [reflexivity | discriminate].
    - intros w Ht. rewrite Ht in H2. simpl in H2. revert H2.
      destruct (declares ws w); intros H2; [reflexivity | discriminate].
  Qed.

  Lemma guest_target_rule_nil : forall c a, guest_target_rule c = [] ->
      cable_from c = From_guest_message a -> exists w, cable_to c = To_walk_run w.
  Proof.
    intros c a H Hf. unfold guest_target_rule in H. rewrite Hf in H. simpl in H. revert H.
    destruct (cable_to c) as [w | b | |]; intros H;
      [exists w; reflexivity | discriminate | discriminate | discriminate].
  Qed.

  Lemma answer_rule_nil : forall cs c w, answer_rule cs c = [] ->
      cable_from c = From_walk w Walk_answered -> is_guest_walk cs w = true ->
      exists a, cable_to c = To_guest_reply a /\ existsb (guest_input a w) cs = true.
  Proof.
    intros cs c w H Hf Hg. unfold answer_rule in H. rewrite Hf in H. simpl in H.
    rewrite Hg in H. revert H.
    destruct (cable_to c) as [x | a | |]; intros H; try discriminate.
    exists a. split; [reflexivity|]. revert H.
    destruct (existsb (guest_input a w) cs); intros H; [reflexivity | discriminate].
  Qed.

  Lemma reply_rule_nil : forall cs c a, reply_rule cs c = [] ->
      cable_to c = To_guest_reply a ->
      exists w, cable_from c = From_walk w Walk_answered /\ existsb (guest_input a w) cs = true.
  Proof.
    intros cs c a H Ht. unfold reply_rule in H. rewrite Ht in H. simpl in H. revert H.
    destruct (cable_from c) as [w [| |] | b |]; intros H; try discriminate.
    exists w. split; [reflexivity|]. revert H.
    destruct (existsb (guest_input a w) cs); intros H; [reflexivity | discriminate].
  Qed.

  (** The guest walk a guest cable reaches. *)
  Lemma guest_cable_walk : forall ws cs g a w,
      check ws cs = [] -> In g cs -> cable_from g = From_guest_message a ->
      cable_to g = To_walk_run w ->
      exists d, In d ws /\ wd_id d = w /\ is_guest_walk cs (wd_id d) = true
                /\ walk_refusals_with all_rules ws cs d = [].
  Proof.
    intros ws cs g a w H Hg Hgf Hgt.
    destruct (check_parts ws cs H) as [_ [Hw [Hcab _]]].
    destruct (cable_refusals_parts ws cs g (Hcab g Hg)) as [He _].
    destruct (endpoint_rule_nil ws g He) as [_ Hto].
    pose proof (Hto w Hgt) as Hdec. apply declares_iff in Hdec.
    destruct Hdec as [d [Hd Hid]].
    exists d. split; [exact Hd|]. split; [exact Hid|]. split; [|exact (Hw d Hd)].
    apply is_guest_walk_iff. exists g, a. rewrite Hid. repeat split; assumption.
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

  Theorem checked_digest_answers_go_only_to_their_keeper_or_a_reply : forall ws cs d c,
      check ws cs = [] -> In d ws -> wd_memory d = Memory_digest -> In c cs ->
      cable_from c = From_walk (wd_id d) Walk_answered ->
      cable_to c = To_host_inbox \/ exists a, cable_to c = To_guest_reply a.
  Proof.
    intros ws cs d c H Hd Hm Hc Hf. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [Hans _]]].
    pose proof (digest_answer_rule_nil cs d Hans Hm c Hc (proj2 (answers_from_iff _ _) Hf)) as Hs.
    unfold answer_stays in Hs. destruct (cable_to c) as [w | a | |]; try discriminate Hs.
    - right. exists a. reflexivity.
    - left. reflexivity.
  Qed.

  Theorem checked_reviews_name_walks : forall ws cs d r,
      check ws cs = [] -> In d ws -> wd_review d = Some r ->
      exists rd, In rd ws /\ wd_id rd = r.
  Proof.
    intros ws cs d r H Hd Hr. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [_ [Ht _]]]].
    apply declares_iff. exact (review_target_rule_nil ws d r Ht Hr).
  Qed.

  Theorem checked_reviewers_are_closed : forall ws cs d rd,
      check ws cs = [] -> In d ws -> In rd ws -> wd_review d = Some (wd_id rd) ->
      wd_review rd = None
      /\ (forall t, In t (wd_tools rd) -> sends_outside t = false)
      /\ (forall c, In c cs ->
            cable_to c <> To_walk_run (wd_id rd) /\ forall p, cable_from c <> From_walk (wd_id rd) p).
  Proof.
    intros ws cs d rd H Hd Hrd Hr. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs rd (Hw rd Hrd)) as [_ [_ [_ [_ [Hv _]]]]].
    assert (existsb (reviews (wd_id rd)) ws = true) as Hrev.
    { apply existsb_exists. exists d. split; [exact Hd|].
      unfold reviews. rewrite Hr. apply W_eqb_eq. reflexivity. }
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

  Theorem checked_guest_messages_reach_reviewed_walks : forall ws cs c a,
      check ws cs = [] -> In c cs -> cable_from c = From_guest_message a ->
      exists d r, In d ws /\ cable_to c = To_walk_run (wd_id d) /\ wd_review d = Some r.
  Proof.
    intros ws cs c a H Hc Hf. destruct (check_parts ws cs H) as [_ [_ [Hcab _]]].
    destruct (cable_refusals_parts ws cs c (Hcab c Hc)) as [_ [Hg _]].
    destruct (guest_target_rule_nil c a Hg Hf) as [w Ht].
    destruct (guest_cable_walk ws cs c a w H Hc Hf Ht) as [d [Hd [Hid [Hgw Hwr]]]].
    destruct (walk_refusals_parts ws cs d Hwr) as [_ [_ [_ [_ [_ [Hgr _]]]]]].
    destruct (guest_reviewed_rule_nil cs d Hgr Hgw) as [r Hr].
    exists d, r. rewrite Hid. repeat split; assumption.
  Qed.

  Theorem checked_guest_keepers_are_unique : forall ws cs, check ws cs = [] ->
      NoDup (guest_keepers cs).
  Proof.
    intros ws cs H. destruct (check_parts ws cs H) as [_ [_ [_ H4]]].
    exact (proj1 (repeated_nil A_eqb A_eqb_eq _ [] H4)).
  Qed.

  Theorem checked_guest_walks_have_one_input : forall ws cs g a w,
      check ws cs = [] -> In g cs -> cable_from g = From_guest_message a ->
      cable_to g = To_walk_run w -> filter (plugs_run w) cs = [g].
  Proof.
    intros ws cs g a w H Hg Hgf Hgt.
    destruct (guest_cable_walk ws cs g a w H Hg Hgf Hgt) as [d [_ [Hid [Hgw Hwr]]]].
    destruct (walk_refusals_parts ws cs d Hwr) as [_ [_ [_ [_ [_ [_ [Hone _]]]]]]].
    pose proof (guest_one_input_rule_nil cs d Hone Hgw) as Htwo. rewrite Hid in Htwo.
    apply (filter_is_one _ _ g (two_or_more_length _ _ Htwo) Hg).
    apply plugs_run_iff. exact Hgt.
  Qed.

  Theorem checked_guest_walks_answer_on_one_cable : forall ws cs g a w,
      check ws cs = [] -> In g cs -> cable_from g = From_guest_message a ->
      cable_to g = To_walk_run w -> length (filter (answers_from w) cs) = 1.
  Proof.
    intros ws cs g a w H Hg Hgf Hgt.
    destruct (guest_cable_walk ws cs g a w H Hg Hgf Hgt) as [d [_ [Hid [Hgw Hwr]]]].
    destruct (walk_refusals_parts ws cs d Hwr) as [_ [_ [_ [_ [_ [_ [_ Hans]]]]]]].
    destruct (guest_one_answer_rule_nil cs d Hans Hgw) as [Htwo Hone].
    rewrite Hid in Htwo, Hone.
    pose proof (two_or_more_length _ _ Htwo) as Hle.
    apply existsb_exists in Hone. destruct Hone as [c [Hc Hans']].
    assert (In c (filter (answers_from w) cs)) as Hin by (apply filter_In; split; assumption).
    destruct (filter (answers_from w) cs) as [|x xs]; [destruct Hin | simpl in *; lia].
  Qed.

  Theorem checked_guest_answers_reach_their_reply : forall ws cs g a w c,
      check ws cs = [] -> In g cs -> cable_from g = From_guest_message a ->
      cable_to g = To_walk_run w -> In c cs -> cable_from c = From_walk w Walk_answered ->
      cable_to c = To_guest_reply a.
  Proof.
    intros ws cs g a w c H Hg Hgf Hgt Hc Hcf.
    destruct (check_parts ws cs H) as [_ [_ [Hcab _]]].
    destruct (cable_refusals_parts ws cs c (Hcab c Hc)) as [_ [_ [Ha _]]].
    assert (is_guest_walk cs w = true) as Hgw.
    { apply is_guest_walk_iff. exists g, a. repeat split; assumption. }
    destruct (answer_rule_nil cs c w Ha Hcf Hgw) as [a' [Hct Hex]].
    apply existsb_exists in Hex. destruct Hex as [g' [Hg' Hin]].
    apply guest_input_iff in Hin. destruct Hin as [Hg'f Hg't].
    pose proof (checked_guest_walks_have_one_input ws cs g a w H Hg Hgf Hgt) as Hone.
    assert (In g' (filter (plugs_run w) cs)) as Hin'.
    { apply filter_In. split; [exact Hg' | apply plugs_run_iff; exact Hg't]. }
    rewrite Hone in Hin'. destruct Hin' as [Heq | []]. subst g'.
    rewrite Hgf in Hg'f. injection Hg'f as Ha'. subst a'. exact Hct.
  Qed.

  Theorem checked_replies_come_from_guest_walks : forall ws cs c a,
      check ws cs = [] -> In c cs -> cable_to c = To_guest_reply a ->
      exists w g, cable_from c = From_walk w Walk_answered /\ In g cs
                  /\ cable_from g = From_guest_message a /\ cable_to g = To_walk_run w.
  Proof.
    intros ws cs c a H Hc Hct.
    destruct (check_parts ws cs H) as [_ [_ [Hcab _]]].
    destruct (cable_refusals_parts ws cs c (Hcab c Hc)) as [_ [_ [_ Hr]]].
    destruct (reply_rule_nil cs c a Hr Hct) as [w [Hcf Hex]].
    apply existsb_exists in Hex. destruct Hex as [g [Hg Hin]].
    apply guest_input_iff in Hin. destruct Hin as [Hgf Hgt].
    exists w, g. repeat split; assumption.
  Qed.

  Theorem checked_walk_ends_are_declared : forall ws cs c, check ws cs = [] -> In c cs ->
      (forall w p, cable_from c = From_walk w p -> exists d, In d ws /\ wd_id d = w)
      /\ (forall w, cable_to c = To_walk_run w -> exists d, In d ws /\ wd_id d = w).
  Proof.
    intros ws cs c H Hc. destruct (check_parts ws cs H) as [_ [_ [Hcab _]]].
    destruct (cable_refusals_parts ws cs c (Hcab c Hc)) as [He _].
    destruct (endpoint_rule_nil ws c He) as [Hf Ht]. split.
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
    revert H. destruct (find_walk ws r) as [rd|] eqn:Ef; intros H; [|discriminate H].
    injection H as H. destruct (find_walk_some ws r rd Ef) as [Hin Hid].
    exists rd. split; [exact Hin|]. split.
    - rewrite Hid. reflexivity.
    - symmetry. exact H.
  Qed.

  Theorem checked_reviewed_walks_have_a_review_stage : forall ws cs d r,
      check ws cs = [] -> In d ws -> wd_review d = Some r ->
      exists ts, stage_tools ws d Stage_review = Some ts.
  Proof.
    intros ws cs d r H Hd Hr. destruct (check_parts ws cs H) as [_ [Hw _]].
    destruct (walk_refusals_parts ws cs d (Hw d Hd)) as [_ [_ [_ [Ht _]]]].
    pose proof (review_target_rule_nil ws d r Ht Hr) as Hdec.
    destruct (find_walk_declared ws r Hdec) as [rd Hf].
    exists (Offer_verdict :: map Offer_lookup (run_tools (wd_tools rd))).
    cbn [stage_tools]. rewrite Hr, Hf. reflexivity.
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

(** What one event's walk decided. A guest reply jack takes only
    [Answered_reviewed], and only [after_review] makes it. *)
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

Definition after_walk {W D : Type} (decl : walk_decl W) (e : walk_end D) : walk_step D :=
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
Definition decide_with {W D : Type} (review_step : D -> review_end -> outcome D)
    (decl : walk_decl W) (e : walk_end D) (review : D -> review_end) : outcome D :=
  match after_walk decl e with
  | Decided o => o
  | Needs_review d => review_step d (review d)
  end.

Definition decide_outcome {W D : Type} (decl : walk_decl W) (e : walk_end D)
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

Definition reply_accepts {D : Type} (o : outcome D) : bool :=
  match o with
  | Answered _ => false
  | Answered_reviewed _ => true
  | Blocked _ => false
  | Failed _ => false
  end.

Lemma decide_outcome_cases : forall (W D : Type) (decl : walk_decl W) (e : walk_end D) review o,
    decide_outcome decl e review = o ->
    (exists d, e = Walk_answer d /\ wd_review decl = None /\ o = Answered d)
    \/ (exists d r, e = Walk_answer d /\ wd_review decl = Some r /\ o = after_review d (review d))
    \/ (e = Walk_refused /\ o = Failed Runtime_refused)
    \/ (e = Walk_crashed /\ o = Failed Walk_error).
Proof.
  intros W D decl e review o H. unfold decide_outcome, decide_with, after_walk in H.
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
  forall (W D : Type) (decl : walk_decl W) e review (d : D),
    decide_outcome decl e review = Answered_reviewed d <->
    (exists r, wd_review decl = Some r) /\ e = Walk_answer d /\ review d = Review_verdicts [Pass].
Proof.
  intros W D decl e review d. split.
  - intros H. destruct (decide_outcome_cases W D decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]] | [[He Ho] | [He Ho]]]];
      try discriminate Ho.
    symmetry in Ho. apply after_review_pass in Ho. destruct Ho as [Hd Hv]. subst d0.
    split; [exists r; exact Hr | split; [exact He | exact Hv]].
  - intros [[r Hr] [He Hv]]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. cbn. rewrite Hv. reflexivity.
Qed.

Theorem blocked_needs_one_block :
  forall (W D : Type) (decl : walk_decl W) (e : walk_end D) review b,
    decide_outcome decl e review = Blocked b <->
    exists d r, wd_review decl = Some r /\ e = Walk_answer d
                /\ review d = Review_verdicts [Block b].
Proof.
  intros W D decl e review b. split.
  - intros H. destruct (decide_outcome_cases W D decl e review _ H)
      as [[d0 [He [Hr Ho]]] | [[d0 [r [He [Hr Ho]]]] | [[He Ho] | [He Ho]]]];
      try discriminate Ho.
    symmetry in Ho. apply after_review_block in Ho.
    exists d0, r. split; [exact Hr | split; [exact He | exact Ho]].
  - intros [d [r [Hr [He Hv]]]]. subst e. unfold decide_outcome, decide_with, after_walk.
    rewrite Hr. cbn. rewrite Hv. reflexivity.
Qed.

Theorem plain_answers_come_only_from_unreviewed_walks :
  forall (W D : Type) (decl : walk_decl W) e review (d : D),
    decide_outcome decl e review = Answered d <-> wd_review decl = None /\ e = Walk_answer d.
Proof.
  intros W D decl e review d. split.
  - intros H. destruct (decide_outcome_cases W D decl e review _ H)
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

Theorem reply_takes_only_reviewed_answers : forall (D : Type) (o : outcome D),
    reply_accepts o = true <-> exists d, o = Answered_reviewed d.
Proof.
  intros D [d | d | b | f]; simpl; split; intros H;
    first [ discriminate H
          | (destruct H; discriminate)
          | (exists d; reflexivity)
          | reflexivity ].
Qed.

(** * Receipt *)

(** Recipients are fixed when the receipt settles. A recipient taken out of
    the wiring, or a guest whose grant was revoked, is no longer allowed. *)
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

Definition plain_walk (id : nat) (tools : list walk_tool) : walk_decl nat :=
  {| wd_id := id; wd_host_is_operator := true; wd_tools := tools;
     wd_memory := Memory_none; wd_review := None |}.

Definition guest_walk : walk_decl nat :=
  {| wd_id := 0; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_digest; wd_review := Some 1 |}.

Definition quiet_reviewer : walk_decl nat :=
  {| wd_id := 1; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_digest; wd_review := None |}.

Definition guest_in : cable nat nat :=
  {| cable_from := From_guest_message 0; cable_to := To_walk_run 0 |}.

Definition guest_out : cable nat nat :=
  {| cable_from := From_walk 0 Walk_answered; cable_to := To_guest_reply 0 |}.

(** The two walks of RFC 3.1, wired to a Keeper's guests as RFC 3.9 says. *)
Theorem the_rfc_example_patch_is_accepted :
  check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer] [guest_in; guest_out] = [].
Proof. vm_compute. reflexivity. Qed.

Definition twin_walks : list (walk_decl nat) := [plain_walk 0 []; plain_walk 0 [Web_search]].

Theorem bug_dropping_the_unique_walks_rule_lets_two_walks_share_an_address :
  check_with Nat.eqb Nat.eqb (all_but Rule_unique_walks) twin_walks [] = []
  /\ check Nat.eqb Nat.eqb twin_walks [] <> []
  /\ ~ NoDup (map wd_id twin_walks).
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  cbn. intros Hn. apply NoDup_cons_iff in Hn. destruct Hn as [Hx _].
  apply Hx. left. reflexivity.
Qed.

Definition person_keeper_walk : walk_decl nat :=
  {| wd_id := 0; wd_host_is_operator := false; wd_tools := [];
     wd_memory := Memory_none; wd_review := None |}.

Theorem bug_dropping_the_host_rule_runs_a_walk_on_a_person_keeper :
  check_with Nat.eqb Nat.eqb (all_but Rule_host) [person_keeper_walk] [] = []
  /\ check Nat.eqb Nat.eqb [person_keeper_walk] [] <> []
  /\ wd_host_is_operator person_keeper_walk = false.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|]. reflexivity.
Qed.

Definition digest_search_walks : list (walk_decl nat) :=
  [ {| wd_id := 0; wd_host_is_operator := true; wd_tools := [Web_search];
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

Definition digest_walk : walk_decl nat :=
  {| wd_id := 0; wd_host_is_operator := true; wd_tools := [];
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
  /\ cable_to digest_to_switch <> To_host_inbox
  /\ (forall a : nat, cable_to digest_to_switch <> To_guest_reply a).
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. split; [reflexivity|]. split; [discriminate|].
  intros a H. discriminate H.
Qed.

Definition dangling_review_walk : walk_decl nat :=
  {| wd_id := 0; wd_host_is_operator := true; wd_tools := [];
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

Definition search_reviewer : walk_decl nat :=
  {| wd_id := 1; wd_host_is_operator := true; wd_tools := [Web_search];
     wd_memory := Memory_none; wd_review := None |}.

Theorem bug_dropping_the_reviewer_rule_lets_a_reviewer_search :
  check_with Nat.eqb Nat.eqb (all_but Rule_reviewer)
    [guest_walk; search_reviewer] [guest_in; guest_out] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; search_reviewer] [guest_in; guest_out] <> []
  /\ wd_review guest_walk = Some (wd_id search_reviewer)
  /\ In Web_search (wd_tools search_reviewer) /\ sends_outside Web_search = true.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. split; [left; reflexivity | reflexivity].
Qed.

Definition unreviewed_guest_walk : walk_decl nat :=
  {| wd_id := 0; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_digest; wd_review := None |}.

Theorem bug_dropping_the_guest_review_rule_answers_guests_unreviewed :
  check_with Nat.eqb Nat.eqb (all_but Rule_guest_reviewed)
    [unreviewed_guest_walk] [guest_in; guest_out] = []
  /\ check Nat.eqb Nat.eqb [unreviewed_guest_walk] [guest_in; guest_out] <> []
  /\ cable_from guest_in = From_guest_message 0
  /\ cable_to guest_in = To_walk_run (wd_id unreviewed_guest_walk)
  /\ wd_review unreviewed_guest_walk = None.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. split; reflexivity.
Qed.

Definition other_in : cable nat nat :=
  {| cable_from := From_other; cable_to := To_walk_run 0 |}.

Theorem bug_dropping_the_one_input_rule_answers_events_without_a_guest :
  check_with Nat.eqb Nat.eqb (all_but Rule_guest_one_input)
    [guest_walk; quiet_reviewer] [guest_in; other_in; guest_out] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer] [guest_in; other_in; guest_out] <> []
  /\ length (filter (plugs_run Nat.eqb 0) [guest_in; other_in; guest_out]) = 2.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  reflexivity.
Qed.

Theorem bug_dropping_the_one_answer_rule_answers_a_guest_twice :
  check_with Nat.eqb Nat.eqb (all_but Rule_guest_one_answer)
    [guest_walk; quiet_reviewer] [guest_in; guest_out; guest_out] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer] [guest_in; guest_out; guest_out] <> []
  /\ length (filter (answers_from Nat.eqb 0) [guest_in; guest_out; guest_out]) = 2.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  reflexivity.
Qed.

(** The same rule refuses a guest walk whose answer has no cable. *)
Theorem bug_dropping_the_one_answer_rule_leaves_a_guest_unanswered :
  check_with Nat.eqb Nat.eqb (all_but Rule_guest_one_answer)
    [guest_walk; quiet_reviewer] [guest_in] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer] [guest_in] <> []
  /\ filter (answers_from Nat.eqb 0) [guest_in] = [].
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  reflexivity.
Qed.

(** The guest message goes to walk 5, which no patch declares. *)
Definition guest_to_undeclared : cable nat nat :=
  {| cable_from := From_guest_message 0; cable_to := To_walk_run 5 |}.

Definition undeclared_answer : cable nat nat :=
  {| cable_from := From_walk 5 Walk_answered; cable_to := To_guest_reply 0 |}.

Theorem bug_dropping_the_endpoint_rule_answers_guests_from_an_undeclared_walk :
  check_with Nat.eqb Nat.eqb (all_but Rule_endpoint)
    [guest_walk; quiet_reviewer] [guest_to_undeclared; undeclared_answer] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer] [guest_to_undeclared; undeclared_answer] <> []
  /\ cable_from guest_to_undeclared = From_guest_message 0
  /\ ~ (exists d r, In d [guest_walk; quiet_reviewer]
                    /\ cable_to guest_to_undeclared = To_walk_run (wd_id d)
                    /\ wd_review d = Some r).
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|].
  intros [d [r [Hd [Ht _]]]]. destruct Hd as [<- | [<- | []]]; cbn in Ht; discriminate Ht.
Qed.

Definition guest_to_inbox : cable nat nat :=
  {| cable_from := From_guest_message 0; cable_to := To_host_inbox |}.

Theorem bug_dropping_the_guest_target_rule_opens_an_ordinary_turn :
  check_with Nat.eqb Nat.eqb (all_but Rule_guest_target) [] [guest_to_inbox] = []
  /\ check Nat.eqb Nat.eqb [] [guest_to_inbox] <> []
  /\ cable_from guest_to_inbox = From_guest_message 0
  /\ forall w : nat, cable_to guest_to_inbox <> To_walk_run w.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity|]. intros w H. discriminate H.
Qed.

Definition answer_to_inbox : cable nat nat :=
  {| cable_from := From_walk 0 Walk_answered; cable_to := To_host_inbox |}.

Theorem bug_dropping_the_answer_rule_lets_a_guest_answer_reach_an_inbox :
  check_with Nat.eqb Nat.eqb (all_but Rule_answer)
    [guest_walk; quiet_reviewer] [guest_in; answer_to_inbox] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer] [guest_in; answer_to_inbox] <> []
  /\ cable_from answer_to_inbox = From_walk 0 Walk_answered
  /\ cable_to answer_to_inbox <> To_guest_reply 0.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [reflexivity | discriminate].
Qed.

Definition reply_from_other : cable nat nat :=
  {| cable_from := From_other; cable_to := To_guest_reply 0 |}.

Theorem bug_dropping_the_reply_rule_sends_a_guest_unreviewed_text :
  check_with Nat.eqb Nat.eqb (all_but Rule_reply) [] [reply_from_other] = []
  /\ check Nat.eqb Nat.eqb [] [reply_from_other] <> []
  /\ forall (w : nat) p, cable_from reply_from_other <> From_walk w p.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  intros w p H. discriminate H.
Qed.

(** A second guest walk hears the same Keeper's guests. *)
Definition second_guest_walk : walk_decl nat :=
  {| wd_id := 2; wd_host_is_operator := true; wd_tools := [];
     wd_memory := Memory_digest; wd_review := Some 1 |}.

Definition guest_in_2 : cable nat nat :=
  {| cable_from := From_guest_message 0; cable_to := To_walk_run 2 |}.

Definition guest_out_2 : cable nat nat :=
  {| cable_from := From_walk 2 Walk_answered; cable_to := To_guest_reply 0 |}.

Theorem bug_dropping_the_unique_guest_keepers_rule_answers_one_message_twice :
  check_with Nat.eqb Nat.eqb (all_but Rule_unique_guest_keepers)
    [guest_walk; quiet_reviewer; second_guest_walk]
    [guest_in; guest_out; guest_in_2; guest_out_2] = []
  /\ check Nat.eqb Nat.eqb [guest_walk; quiet_reviewer; second_guest_walk]
       [guest_in; guest_out; guest_in_2; guest_out_2] <> []
  /\ ~ NoDup (guest_keepers [guest_in; guest_out; guest_in_2; guest_out_2])
  /\ cable_to guest_out = cable_to guest_out_2.
Proof.
  split; [vm_compute; reflexivity|]. split; [vm_compute; discriminate|].
  split; [|reflexivity].
  cbn. intros Hn. apply NoDup_cons_iff in Hn. destruct Hn as [Hx _].
  apply Hx. left. reflexivity.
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
  - destruct bug_dropping_the_guest_review_rule_answers_guests_unreviewed as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_one_input_rule_answers_events_without_a_guest as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_one_answer_rule_answers_a_guest_twice as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_endpoint_rule_answers_guests_from_an_undeclared_walk
      as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_guest_target_rule_opens_an_ordinary_turn as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_answer_rule_lets_a_guest_answer_reach_an_inbox as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_reply_rule_sends_a_guest_unreviewed_text as [H1 [H2 _]].
    eexists. eexists. split; [exact H1 | exact H2].
  - destruct bug_dropping_the_unique_guest_keepers_rule_answers_one_message_twice as [H1 [H2 _]].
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
  ~ (forall (decl : walk_decl nat) (e : walk_end nat) review d,
       decide_with after_review_no_verdict_passes decl e review = Answered_reviewed d ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H guest_walk (Walk_answer 7) (fun _ => Review_verdicts []) 7 eq_refl) as Hv.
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
  ~ (forall (decl : walk_decl nat) (e : walk_end nat) review d,
       decide_with after_review_block_sends_draft decl e review = Answered_reviewed d ->
       review d = Review_verdicts [Pass]).
Proof.
  intros H.
  pose proof (H guest_walk (Walk_answer 7) (fun _ => Review_verdicts [Block Secret]) 7 eq_refl)
    as Hv.
  discriminate Hv.
Qed.

Definition reply_accepts_any_answer {D : Type} (o : outcome D) : bool :=
  match o with
  | Answered _ => true
  | Answered_reviewed _ => true
  | Blocked _ => false
  | Failed _ => false
  end.

Theorem bug_an_unreviewed_answer_reaches_a_guest :
  ~ (forall o : outcome nat, reply_accepts_any_answer o = true -> exists d, o = Answered_reviewed d).
Proof.
  intros H. destruct (H (Answered 7) eq_refl) as [d Hd]. discriminate Hd.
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
