(** What a tool cable may join, and what becomes of a call that one takes.

    A patch plugs the [out.tool_input] jack of a Keeper into the [in.tool_run]
    jack of the same Keeper and names a judge. A judge is a model with
    instructions of its own, declared in the same patch. It is no Keeper: it
    has no persona, memory, session or tools. The host asks it about one call
    and it answers once: run the call, stop it, or ask a person. The design is
    [docs/rfc/RFC-a-patch-chooses-what-sits-in-an-agent-core-hook.md].

    - Wiring: the check that a patch save runs over the cables of the enabled
      patches, and exactly which cables pass it.
    - One call: whether a call is judged at all, what becomes of it, and how
      often one call can run that its Keeper makes again and again.

    Decided outside:
    - The kind of effect that a call has, and whether the call reaches the
      Gate. One that never does has no cable.
    - The permissions that the Gate had before, and which open question is
      about this very call. It has to be one whose yes runs the call, so the
      Gate looks for a question of the same request. Whoever was asked answers
      it: the Gate's own judge too, if it was asked before the cable was there.
    - What the judge reads and says. That it was asked about this very call,
      with the instructions of its patch, is the host's part. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

Section Membership.
  Context {T : Type} (same : T -> T -> bool).
  Hypothesis same_exact : forall x y, same x y = true <-> x = y.

  Definition member (x : T) (l : list T) : bool := existsb (same x) l.

  Lemma member_In : forall x l, member x l = true <-> In x l.
  Proof.
    intros x l. unfold member. rewrite existsb_exists. split.
    - intros [y [Listed Same]]. apply same_exact in Same. subst. exact Listed.
    - intros Listed. exists x. split; [exact Listed | apply same_exact; reflexivity].
  Qed.

  Lemma member_not_In : forall x l, member x l = false <-> ~ In x l.
  Proof.
    intros x l. rewrite <- member_In. destruct (member x l); split; intros H; try reflexivity.
    - discriminate H.
    - contradiction H. reflexivity.
    - discriminate.
  Qed.
End Membership.

(** * Wiring *)

(** Where a cable starts. [From_tool_input k j] is the jack that the host fires
    for a tool call of Keeper [k] that reached the Gate, before the call runs,
    and [j] is the judge that the cable names. [From_elsewhere] is every other
    out jack. *)
Inductive cable_source (K J : Type) :=
| From_tool_input (keeper : K) (judge : option J)
| From_elsewhere.
Arguments From_tool_input {K J}.
Arguments From_elsewhere {K J}.

(** Where a cable ends. [To_tool_run k] lets a tool call of Keeper [k] run.
    [To_elsewhere] is every other in jack. *)
Inductive cable_target (K : Type) :=
| To_tool_run (keeper : K)
| To_elsewhere.
Arguments To_tool_run {K}.
Arguments To_elsewhere {K}.

Record cable (K J : Type) := {
  cable_from : cable_source K J;
  cable_to : cable_target K
}.
Arguments cable_from {K J}.
Arguments cable_to {K J}.

(** Why a save is refused. Each names the Keeper whose jack is plugged
    wrongly. *)
Inductive refusal (K J : Type) :=
| Tool_input_elsewhere (keeper : K)
| Tool_run_other_input (keeper : K)
| Tool_input_unjudged (keeper : K)
| Tool_judge_unknown (keeper : K) (judge : J)
| Tool_input_twice (keeper : K).
Arguments Tool_input_elsewhere {K J}.
Arguments Tool_run_other_input {K J}.
Arguments Tool_input_unjudged {K J}.
Arguments Tool_judge_unknown {K J}.
Arguments Tool_input_twice {K J}.

Section Wiring.
  Context {K J : Type}.
  Variable same_keeper : K -> K -> bool.
  Variable same_judge : J -> J -> bool.

  (** The Keeper whose calls a cable carries. *)
  Definition carried (c : cable K J) : list K :=
    match cable_from c with
    | From_tool_input k _ => [k]
    | From_elsewhere => []
    end.

  (** A call goes to the tool-run jack of its own Keeper and nowhere else: a
      call carried to another Keeper or to an inbox would show its arguments
      there. A tool-run jack hears nothing but the calls of its own Keeper,
      since no other event names a call to run. *)
  Definition jack_refusals (c : cable K J) : list (refusal K J) :=
    match cable_from c, cable_to c with
    | From_elsewhere, To_elsewhere => []
    | From_elsewhere, To_tool_run k => [Tool_run_other_input k]
    | From_tool_input k _, To_elsewhere => [Tool_input_elsewhere k]
    | From_tool_input k _, To_tool_run k' =>
        if same_keeper k k' then [] else [Tool_input_elsewhere k; Tool_run_other_input k']
    end.

  (** A cable names one of the [judges] that the enabled patches declare. The
      Gate gives up its own answer for the calls that the cable takes, so a
      cable without a judge would let them all run. *)
  Definition judge_refusals (judges : list J) (c : cable K J) : list (refusal K J) :=
    match cable_from c with
    | From_tool_input k None => [Tool_input_unjudged k]
    | From_tool_input k (Some j) =>
        if member same_judge j judges then [] else [Tool_judge_unknown k j]
    | From_elsewhere => []
    end.

  (** A Keeper has one tool cable, so no call has two judges. The later of two
      is refused: [carried_before] lists the Keepers of the cables before this
      one. *)
  Definition repeat_refusals (carried_before : list K) (c : cable K J) : list (refusal K J) :=
    map Tool_input_twice (filter (fun k => member same_keeper k carried_before) (carried c)).

  Fixpoint check_after (carried_before : list K) (judges : list J) (cs : list (cable K J))
      : list (refusal K J) :=
    match cs with
    | [] => []
    | c :: rest =>
        jack_refusals c ++ judge_refusals judges c ++ repeat_refusals carried_before c
        ++ check_after (carried c ++ carried_before) judges rest
    end.

  (** Every refusal of the cables [cs] of the enabled patches, in their order.
      A save goes through only when this is empty. *)
  Definition check (judges : list J) (cs : list (cable K J)) : list (refusal K J) :=
    check_after [] judges cs.

  (** What the cables of the enabled patches keep. *)
  Record sound (judges : list J) (cs : list (cable K J)) : Prop := {
    a_call_reaches_its_own_run : forall c k j,
      In c cs -> cable_from c = From_tool_input k j -> cable_to c = To_tool_run k;
    a_run_hears_its_own_calls : forall c k,
      In c cs -> cable_to c = To_tool_run k -> exists j, cable_from c = From_tool_input k j;
    a_call_has_a_declared_judge : forall c k named,
      In c cs -> cable_from c = From_tool_input k named ->
      exists j, named = Some j /\ In j judges;
    a_keeper_has_one_cable : NoDup (flat_map carried cs)
  }.

  Hypothesis same_keeper_exact : forall x y, same_keeper x y = true <-> x = y.
  Hypothesis same_judge_exact : forall x y, same_judge x y = true <-> x = y.

  Lemma jacks_pass : forall c, jack_refusals c = [] <->
      (forall k j, cable_from c = From_tool_input k j -> cable_to c = To_tool_run k)
      /\ (forall k, cable_to c = To_tool_run k -> exists j, cable_from c = From_tool_input k j).
  Proof.
    intros [[k j | ] [k' | ]]; unfold jack_refusals; cbn; split; intros H.
    - destruct (same_keeper k k') eqn:Same; [|discriminate H].
      apply same_keeper_exact in Same. subst k'. split.
      + intros k0 j0 Eq. injection Eq as <- _. reflexivity.
      + intros k0 Eq. injection Eq as <-. exists j. reflexivity.
    - destruct H as [Own _]. specialize (Own k j eq_refl). injection Own as ->.
      rewrite (proj2 (same_keeper_exact k k) eq_refl). reflexivity.
    - discriminate H.
    - destruct H as [Own _]. discriminate (Own k j eq_refl).
    - discriminate H.
    - destruct H as [_ Heard]. destruct (Heard k' eq_refl) as [j Eq]. discriminate Eq.
    - split; intros k; discriminate.
    - reflexivity.
  Qed.

  Lemma judge_passes : forall judges c, judge_refusals judges c = [] <->
      (forall k named, cable_from c = From_tool_input k named ->
                       exists j, named = Some j /\ In j judges).
  Proof.
    intros judges [[k [j | ] | ] to]; unfold judge_refusals; cbn; split; intros H.
    - destruct (member same_judge j judges) eqn:Declared; [|discriminate H].
      apply (member_In _ same_judge_exact) in Declared.
      intros k0 named Eq. injection Eq as _ <-. exists j. split; [reflexivity | exact Declared].
    - destruct (H k (Some j) eq_refl) as [j0 [Eq Declared]]. injection Eq as <-.
      apply (member_In _ same_judge_exact) in Declared. rewrite Declared. reflexivity.
    - discriminate H.
    - destruct (H k None eq_refl) as [j0 [Eq _]]. discriminate Eq.
    - intros k named Eq. discriminate Eq.
    - reflexivity.
  Qed.

  Lemma no_repeat : forall before c, repeat_refusals before c = [] <->
      (forall k, In k (carried c) -> ~ In k before).
  Proof.
    intros before c. unfold repeat_refusals, carried.
    destruct (cable_from c) as [k j | ]; cbn; split; intros H; try reflexivity; try easy.
    - destruct (member same_keeper k before) eqn:Seen; [discriminate H|].
      apply (member_not_In _ same_keeper_exact) in Seen. intros k0 [<- | []]. exact Seen.
    - specialize (H k (or_introl eq_refl)). apply (member_not_In _ same_keeper_exact) in H.
      rewrite H. reflexivity.
  Qed.

  Lemma at_most_one_carried : forall c, NoDup (carried c).
  Proof.
    intros c. unfold carried. destruct (cable_from c) as [k j | ]; constructor; [easy | constructor].
  Qed.

  Lemma nodup_app_iff : forall l m : list K,
      NoDup (l ++ m) <-> NoDup l /\ NoDup m /\ (forall k, In k l -> ~ In k m).
  Proof.
    induction l as [|x l IH]; intros m; cbn.
    - split; [intros H; repeat split; [constructor | exact H | easy] | intros [_ [H _]]; exact H].
    - rewrite !NoDup_cons_iff, IH, in_app_iff. split.
      + intros [New [Hl [Hm Apart]]]. repeat split; try tauto.
        intros k [<- | Listed]; [tauto | exact (Apart k Listed)].
      + intros [[New Hl] [Hm Apart]]. repeat split; try assumption.
        * intros [Listed | Listed]; [exact (New Listed) | exact (Apart x (or_introl eq_refl) Listed)].
        * intros k Listed. exact (Apart k (or_intror Listed)).
  Qed.

  Lemma check_after_exact : forall judges cs before,
      check_after before judges cs = [] <->
      sound judges cs /\ (forall k, In k (flat_map carried cs) -> ~ In k before).
  Proof.
    intros judges cs. induction cs as [|c rest IH]; intros before; cbn.
    - split; [intros _|reflexivity]. split; [|easy].
      split; try (intros; contradiction). constructor.
    - split.
      + intros H. apply app_eq_nil in H as [Hj H]. apply app_eq_nil in H as [Hd H].
        apply app_eq_nil in H as [Ho H]. apply IH in H as [[Own Heard Named One] New].
        apply jacks_pass in Hj as [Own1 Heard1]. pose proof (proj1 (judge_passes _ _) Hd) as Named1.
        pose proof (proj1 (no_repeat _ _) Ho) as New1. split; [split|].
        * intros c0 k j [<- | In0]; [apply Own1 | exact (Own c0 k j In0)].
        * intros c0 k [<- | In0]; [apply Heard1 | exact (Heard c0 k In0)].
        * intros c0 k named [<- | In0]; [apply Named1 | exact (Named c0 k named In0)].
        * cbn. apply nodup_app_iff. split; [apply at_most_one_carried|]. split; [exact One|].
          intros k Here Later. apply (New k Later). apply in_or_app. left. exact Here.
        * intros k Listed. apply in_app_or in Listed as [Here | Later]; [exact (New1 k Here)|].
          intros Before. apply (New k Later). apply in_or_app. right. exact Before.
      + intros [[Own Heard Named One] New]. cbn in One. apply nodup_app_iff in One as [_ [One Apart]].
        rewrite (proj2 (jacks_pass c)), (proj2 (judge_passes judges c)),
          (proj2 (no_repeat before c)); cbn.
        * apply IH. split; [split|].
          -- intros c0 k j In0. exact (Own c0 k j (or_intror In0)).
          -- intros c0 k In0. exact (Heard c0 k (or_intror In0)).
          -- intros c0 k named In0. exact (Named c0 k named (or_intror In0)).
          -- exact One.
          -- intros k Later Seen. apply in_app_or in Seen as [Here | Before].
             ++ exact (Apart k Here Later).
             ++ apply (New k); [apply in_or_app; right; exact Later | exact Before].
        * intros k Here. apply New. apply in_or_app. left. exact Here.
        * intros k named. exact (Named c k named (or_introl eq_refl)).
        * split; [intros k j; exact (Own c k j (or_introl eq_refl)) |
                  intros k; exact (Heard c k (or_introl eq_refl))].
  Qed.

  (** The check refuses no sound wiring and passes no other. *)
  Theorem the_check_passes_exactly_the_sound_cables : forall judges cs,
      check judges cs = [] <-> sound judges cs.
  Proof.
    intros judges cs. unfold check. rewrite check_after_exact. split; [tauto|].
    intros Sound. split; [exact Sound | intros k _ []].
  Qed.
End Wiring.

(** * One call

    The host reads the tool cable of the Keeper that made the call. The Gate
    answers a call that no cable takes, as it does without patches. A call that
    the cable takes runs if a permission names this very call, or the Keeper
    itself. Without one it runs only after the cable's judge said so and a
    second reading found the same open cable, so the Gate's blanket permission
    for the workspace never reaches it. A call that waits for a person is not
    judged again: made once more, it waits for the same answer. *)

(** What the judge says of one call. [R] is the closed list of reasons, which a
    record may name. [N] is the judge's own sentence, for the Keeper whose call
    stops or for the person who is asked. *)
Inductive verdict (R N : Type) :=
| Run_it
| Stop_it (why : R) (note : N)
| Ask_a_person (note : N).
Arguments Run_it {R N}.
Arguments Stop_it {R N}.
Arguments Ask_a_person {R N}.

(** How asking the judge ended: with its one verdict or with none, for the
    reason [F]. *)
Inductive judgment (R N F : Type) :=
| Said (v : verdict R N)
| Said_nothing (why : F).
Arguments Said {R N F}.
Arguments Said_nothing {R N F}.

(** The tool cable as one reading of the patches found it. [tc_id] names the
    patch and the cable in it. [tc_judge] is the judge as its patch declares it
    now, instructions and all. [tc_takes] lists the kinds of effect the cable is
    for. [tc_closed] says why no call passes it, when none does. *)
Record tool_cable (C J E B : Type) := {
  tc_id : C;
  tc_judge : J;
  tc_takes : list E;
  tc_closed : option B
}.
Arguments tc_id {C J E B}.
Arguments tc_judge {C J E B}.
Arguments tc_takes {C J E B}.
Arguments tc_closed {C J E B}.

(** One reading of the patches for one call. [Patches_unread] cannot rule out a
    cable that takes it. *)
Inductive reading (C J E B : Type) :=
| Patches_unread
| Not_wired
| Wired (c : tool_cable C J E B).
Arguments Patches_unread {C J E B}.
Arguments Not_wired {C J E B}.
Arguments Wired {C J E B}.

(** Why a call stops. Its Keeper is told in the same turn and nobody waits: the
    Keeper may call again. *)
Inductive call_stop (B R N F : Type) :=
| Stop_closed (why : B)
| Stop_judged (why : R) (note : N)
| Stop_unjudged (why : F)
| Stop_path_changed
| Stop_path_unread.
Arguments Stop_closed {B R N F}.
Arguments Stop_judged {B R N F}.
Arguments Stop_unjudged {B R N F}.
Arguments Stop_path_changed {B R N F}.
Arguments Stop_path_unread {B R N F}.

(** What becomes of a call that the cable takes. [Q] is the open question about
    the same call. *)
Inductive taken_end (B R N F Q : Type) :=
| Runs_judged
| Asks_person (note : N)
| Waits_already (question : Q)
| Call_stops (why : call_stop B R N F).
Arguments Runs_judged {B R N F Q}.
Arguments Asks_person {B R N F Q}.
Arguments Waits_already {B R N F Q}.
Arguments Call_stops {B R N F Q}.

(** What becomes of one call. [G] names the permission that it already had.
    [Gate_answers] leaves it to the Gate as it is without patches.
    [Asks_for_unread_patches] asks a person, since nobody knows whose the call
    is, and [Waits_unread] waits for the question that is open about it already.
    [Cable_answers] names the cable as the first reading found it. *)
Inductive decision (C J E B R N F G Q : Type) :=
| Runs_permitted (g : G)
| Gate_answers
| Asks_for_unread_patches
| Waits_unread (question : Q)
| Cable_answers (c : tool_cable C J E B) (ended : taken_end B R N F Q).
Arguments Runs_permitted {C J E B R N F G Q}.
Arguments Gate_answers {C J E B R N F G Q}.
Arguments Asks_for_unread_patches {C J E B R N F G Q}.
Arguments Waits_unread {C J E B R N F G Q}.
Arguments Cable_answers {C J E B R N F G Q}.

(** Whether the call runs in this turn. [gate] is the Gate's own answer. *)
Definition runs {C J E B R N F G Q : Type} (gate : bool)
    (d : decision C J E B R N F G Q) : bool :=
  match d with
  | Runs_permitted _ => true
  | Gate_answers => gate
  | Asks_for_unread_patches => false
  | Waits_unread _ => false
  | Cable_answers _ Runs_judged => true
  | Cable_answers _ (Asks_person _) => false
  | Cable_answers _ (Waits_already _) => false
  | Cable_answers _ (Call_stops _) => false
  end.

(** One call that its Keeper may make again and again. [open_question] says that
    a person's answer to it is still to come, or that a yes has still to run it.
    [at_the_judge] counts the judgments of it that are under way: two may
    overlap. [ran] counts its runs, and [asked] how often it was made while no
    question about it was open. *)
Record repeated_call := {
  open_question : bool;
  at_the_judge : nat;
  ran : nat;
  asked : nat
}.
Definition never_made : repeated_call :=
  {| open_question := false; at_the_judge := 0; ran := 0; asked := 0 |}.

Section One_call.
  Context {C J E B R N F G Q : Type}.
  Variable same_cable : C -> C -> bool.
  Variable same_judge : J -> J -> bool.
  Variable same_kind : E -> E -> bool.

  (** Whether the cable is for calls of kind [e]. *)
  Definition takes (c : tool_cable C J E B) (e : E) : bool := member same_kind e (tc_takes c).

  (** Why the reading after the judgment does not let the call run that the
      judge of [first] passed. *)
  Definition stopped_by_second_reading (first : tool_cable C J E B) (e : E)
      (second : reading C J E B) : option (call_stop B R N F) :=
    match second with
    | Patches_unread => Some Stop_path_unread
    | Not_wired => Some Stop_path_changed
    | Wired again =>
        match tc_closed again with
        | Some why => Some (Stop_closed why)
        | None =>
            if same_cable (tc_id first) (tc_id again)
               && same_judge (tc_judge first) (tc_judge again)
               && takes again e
            then None else Some Stop_path_changed
        end
    end.

  (** Only a verdict that runs the call has the patches read again. If they let
      it run, [asked_since] looks for a question that was asked about the same
      call while this judgment of it was under way. *)
  Definition after_judgment (first : tool_cable C J E B) (e : E) (ended : judgment R N F)
      (second : unit -> reading C J E B) (asked_since : unit -> option Q)
      : taken_end B R N F Q :=
    match ended with
    | Said Run_it =>
        match stopped_by_second_reading first e (second tt) with
        | Some why => Call_stops why
        | None =>
            match asked_since tt with
            | Some question => Waits_already question
            | None => Runs_judged
            end
        end
    | Said (Stop_it why note) => Call_stops (Stop_judged why note)
    | Said (Ask_a_person note) => Asks_person note
    | Said_nothing why => Call_stops (Stop_unjudged why)
    end.

  (** What becomes of a call of kind [e]. [permitted] looks for a permission for
      this very call, or the Keeper's own. [waiting] looks for an open question
      about the same call of the same request, and [asked_since] does so again
      after the judgment. A yes to that question runs the call, so a judgment
      that let it run now would have it run twice. The readings,
      the lookups and the judgment are functions, so each is made only when the
      call depends on it. A call that no cable takes looks for no permission
      here, since the Gate does, and a permitted call asks no model. *)
  Definition decide (first : unit -> reading C J E B) (permitted : unit -> option G)
      (waiting : unit -> option Q) (e : E) (judge : tool_cable C J E B -> judgment R N F)
      (second : unit -> reading C J E B) (asked_since : unit -> option Q)
      : decision C J E B R N F G Q :=
    match first tt with
    | Not_wired => Gate_answers
    | Patches_unread =>
        match permitted tt with
        | Some g => Runs_permitted g
        | None =>
            match waiting tt with
            | Some question => Waits_unread question
            | None => Asks_for_unread_patches
            end
        end
    | Wired c =>
        if takes c e then
          match permitted tt with
          | Some g => Runs_permitted g
          | None =>
              Cable_answers c
                match tc_closed c with
                | Some why => Call_stops (Stop_closed why)
                | None =>
                    match waiting tt with
                    | Some question => Waits_already question
                    | None => after_judgment c e (judge c) second asked_since
                    end
                end
          end
        else Gate_answers
    end.

  (** No cable takes the call: there is none, or it is for other kinds. *)
  Definition untaken (found : reading C J E B) (e : E) : Prop :=
    found = Not_wired \/ exists c, found = Wired c /\ takes c e = false.

  (** The reading after the judgment found the cable that the judge spoke for:
      the same cable with the same judge, open, and still for calls of kind
      [e]. *)
  Definition same_path (first : tool_cable C J E B) (e : E) (second : reading C J E B) : Prop :=
    exists again, second = Wired again
      /\ tc_id again = tc_id first /\ tc_judge again = tc_judge first
      /\ tc_closed again = None /\ takes again e = true.

  Hypothesis same_cable_exact : forall a b, same_cable a b = true <-> a = b.
  Hypothesis same_judge_exact : forall a b, same_judge a b = true <-> a = b.
  Hypothesis same_kind_exact : forall a b, same_kind a b = true <-> a = b.

  Theorem a_cable_takes_exactly_the_kinds_it_lists : forall c e,
      takes c e = true <-> In e (tc_takes c).
  Proof. intros c e. apply member_In. exact same_kind_exact. Qed.

  Lemma second_reading_exact : forall first e second,
      stopped_by_second_reading first e second = None <-> same_path first e second.
  Proof.
    intros first e second. unfold same_path. split.
    - intros H. destruct second as [| |again]; try discriminate H. cbn in H.
      destruct (tc_closed again) eqn:Open; [discriminate H|].
      destruct (same_cable _ _) eqn:Ec; [|discriminate H].
      destruct (same_judge _ _) eqn:Ej; [|discriminate H].
      destruct (takes again e) eqn:Et; [|discriminate H].
      apply same_cable_exact in Ec. apply same_judge_exact in Ej.
      exists again. repeat split; congruence.
    - intros [again [-> [Hc [Hj [Open Takes]]]]]. cbn. rewrite Open, Hc, Hj, Takes.
      rewrite (proj2 (same_cable_exact _ _) eq_refl).
      rewrite (proj2 (same_judge_exact _ _) eq_refl). reflexivity.
  Qed.

  Lemma after_judgment_runs : forall first e ended second asked_since,
      after_judgment first e ended second asked_since = Runs_judged <->
      ended = Said Run_it /\ same_path first e (second tt) /\ asked_since tt = None.
  Proof.
    intros first e ended second asked_since. rewrite <- second_reading_exact. split.
    - intros H. destruct ended as [[|r n|n]|f]; cbn in H; try discriminate H.
      destruct (stopped_by_second_reading first e (second tt)); [discriminate H|].
      destruct (asked_since tt); [discriminate H|]. repeat split; reflexivity.
    - intros [-> [Same Nobody]]. cbn. rewrite Same, Nobody. reflexivity.
  Qed.

  Lemma after_judgment_asks : forall first e ended second asked_since note,
      after_judgment first e ended second asked_since = Asks_person note <->
      ended = Said (Ask_a_person note).
  Proof.
    intros first e ended second asked_since note. split.
    - intros H. destruct ended as [[|r n|n]|f]; cbn in H; try discriminate H.
      + destruct (stopped_by_second_reading first e (second tt)); [discriminate H|].
        destruct (asked_since tt); discriminate H.
      + injection H as <-. reflexivity.
    - intros ->. reflexivity.
  Qed.

  Lemma after_judgment_waits : forall first e ended second asked_since q,
      after_judgment first e ended second asked_since = Waits_already q <->
      ended = Said Run_it /\ same_path first e (second tt) /\ asked_since tt = Some q.
  Proof.
    intros first e ended second asked_since q. rewrite <- second_reading_exact. split.
    - intros H. destruct ended as [[|r n|n]|f]; cbn in H; try discriminate H.
      destruct (stopped_by_second_reading first e (second tt)); [discriminate H|].
      destruct (asked_since tt); [|discriminate H]. injection H as <-.
      repeat split; reflexivity.
    - intros [-> [Same Asked]]. cbn. rewrite Same, Asked. reflexivity.
  Qed.

  (** Plugging in a cable changes nothing for the calls that it does not take:
      the Gate answers them, and only them, as it does without patches. *)
  Theorem the_gate_answers_exactly_the_calls_no_cable_takes :
    forall first permitted waiting e judge second asked_since,
      decide first permitted waiting e judge second asked_since = Gate_answers <->
      untaken (first tt) e.
  Proof.
    intros first permitted waiting e judge second asked_since. unfold decide, untaken. split.
    - destruct (first tt) as [| |c]; intros H.
      + destruct (permitted tt); [discriminate H|]. destruct (waiting tt); discriminate H.
      + left. reflexivity.
      + right. exists c. split; [reflexivity|].
        destruct (takes c e); [|reflexivity]. destruct (permitted tt); discriminate H.
    - intros [-> | [c [-> Takes]]]; [reflexivity|]. rewrite Takes. reflexivity.
  Qed.

  (** A call runs in exactly three cases. No cable takes it and the Gate lets it
      run. It had a permission of its own. Or the judge of the open cable that
      takes it said to run this very call, and the reading after that found the
      same path. In the third case no question about the call was open, neither
      before the judgment nor after it, and the Gate's own answer [gate] does not
      matter, so a workspace that allows everything opens no call that a cable
      takes. *)
  Theorem what_runs_was_permitted_or_judged :
    forall gate first permitted waiting e judge second asked_since,
      runs gate (decide first permitted waiting e judge second asked_since) = true <->
      (untaken (first tt) e /\ gate = true)
      \/ (~ untaken (first tt) e /\ exists g, permitted tt = Some g)
      \/ (permitted tt = None
          /\ exists c, first tt = Wired c /\ takes c e = true /\ tc_closed c = None
              /\ waiting tt = None /\ judge c = Said Run_it /\ same_path c e (second tt)
              /\ asked_since tt = None).
  Proof.
    intros gate first permitted waiting e judge second asked_since.
    unfold decide, untaken. split.
    - destruct (first tt) as [| |c]; cbn; intros H.
      + destruct (permitted tt) as [g|]; [|destruct (waiting tt); discriminate H].
        right; left. split; [|exists g; reflexivity].
        intros [No | [c [No _]]]; discriminate No.
      + left. auto.
      + destruct (takes c e) eqn:Takes.
        * destruct (permitted tt) as [g|]; cbn in H.
          { right; left. split; [|exists g; reflexivity].
            intros [No | [c' [Same No]]]; [discriminate No|].
            injection Same as <-. rewrite Takes in No. discriminate No. }
          destruct (tc_closed c) eqn:Open; [discriminate H|].
          destruct (waiting tt) as [q|] eqn:Asked; [discriminate H|].
          destruct (after_judgment c e (judge c) second asked_since) as [|note|q|why] eqn:Ended;
            try discriminate H.
          apply after_judgment_runs in Ended as [Passed [Same Nobody]].
          right; right. split; [reflexivity|]. exists c. repeat split; assumption.
        * left. split; [|exact H]. right. exists c. split; [reflexivity | exact Takes].
    - intros [[[-> | [c [-> Takes]]] ->] | [[Taken [g ->]] |
                [-> [c [-> [Takes [Open [Asked [Passed [Same Nobody]]]]]]]]]].
      + reflexivity.
      + rewrite Takes. reflexivity.
      + destruct (first tt) as [| |c]; [reflexivity | |].
        * exfalso. apply Taken. left. reflexivity.
        * destruct (takes c e) eqn:Takes; [reflexivity|].
          exfalso. apply Taken. right. exists c. split; [reflexivity | exact Takes].
      + rewrite Takes, Open, Asked.
        rewrite (proj2 (after_judgment_runs c e (judge c) second asked_since)
                   (conj Passed (conj Same Nobody))).
        reflexivity.
  Qed.

  (** A person is asked about a call in exactly two cases, and in both no
      question about it was open when it came: the patches could not be read, or
      the judge left this very call to a person. A judge that gives no verdict, a
      verdict that stops the call and a cable that changed ask nobody. The same
      call may have been left to a person while the judge read this one; the host
      joins the two questions. *)
  Theorem a_person_is_asked_only_by_the_judge_or_for_unread_patches :
    forall first permitted waiting e judge second asked_since,
      (decide first permitted waiting e judge second asked_since = Asks_for_unread_patches <->
       first tt = Patches_unread /\ permitted tt = None /\ waiting tt = None)
      /\ forall c note,
          decide first permitted waiting e judge second asked_since
            = Cable_answers c (Asks_person note) <->
          first tt = Wired c /\ takes c e = true /\ permitted tt = None
          /\ tc_closed c = None /\ waiting tt = None /\ judge c = Said (Ask_a_person note).
  Proof.
    intros first permitted waiting e judge second asked_since. unfold decide. split.
    - split.
      + destruct (first tt) as [| |c].
        * destruct (permitted tt); [intros H; discriminate H|].
          destruct (waiting tt); intros H; [discriminate H | repeat split; reflexivity].
        * intros H. discriminate H.
        * destruct (takes c e); [destruct (permitted tt)|]; intros H; discriminate H.
      + intros [-> [-> ->]]. reflexivity.
    - intros c note. split.
      + destruct (first tt) as [| |c'].
        * destruct (permitted tt); [|destruct (waiting tt)]; intros H; discriminate H.
        * intros H. discriminate H.
        * destruct (takes c' e) eqn:Takes; [|intros H; discriminate H].
          destruct (permitted tt); [intros H; discriminate H|].
          intros H. injection H as <- H.
          destruct (tc_closed c') eqn:Open; [discriminate H|].
          destruct (waiting tt) eqn:Asked; [discriminate H|].
          apply after_judgment_asks in H. repeat split; assumption.
      + intros [-> [Takes [-> [Open [-> Left]]]]]. rewrite Takes, Open. f_equal.
        apply after_judgment_asks. exact Left.
  Qed.

  (** A call that the open cable takes, or that a cable nobody could read may
      take, waits for an older answer exactly while a question about the same
      call is open. No model is asked then: the decision is the same whatever
      [judge] would say. A call that its judge let run waits as well when the
      question was asked during the judgment. *)
  Theorem a_call_waits_for_the_answer_it_already_asked_for :
    forall first permitted waiting e judge second asked_since q,
      (decide first permitted waiting e judge second asked_since = Waits_unread q <->
       first tt = Patches_unread /\ permitted tt = None /\ waiting tt = Some q)
      /\ forall c,
          decide first permitted waiting e judge second asked_since
            = Cable_answers c (Waits_already q) <->
          first tt = Wired c /\ takes c e = true /\ permitted tt = None
          /\ tc_closed c = None
          /\ (waiting tt = Some q
              \/ (waiting tt = None /\ judge c = Said Run_it /\ same_path c e (second tt)
                  /\ asked_since tt = Some q)).
  Proof.
    intros first permitted waiting e judge second asked_since q. unfold decide. split.
    - split.
      + destruct (first tt) as [| |c].
        * destruct (permitted tt); [intros H; discriminate H|].
          destruct (waiting tt) as [q'|]; intros H; [|discriminate H].
          injection H as <-. repeat split; reflexivity.
        * intros H. discriminate H.
        * destruct (takes c e); [destruct (permitted tt)|]; intros H; discriminate H.
      + intros [-> [-> ->]]. reflexivity.
    - intros c. split.
      + destruct (first tt) as [| |c'].
        * destruct (permitted tt); [|destruct (waiting tt)]; intros H; discriminate H.
        * intros H. discriminate H.
        * destruct (takes c' e) eqn:Takes; [|intros H; discriminate H].
          destruct (permitted tt); [intros H; discriminate H|].
          intros H. injection H as <- H.
          destruct (tc_closed c') eqn:Open; [discriminate H|].
          destruct (waiting tt) as [q'|].
          -- injection H as <-. repeat split; try assumption. left. reflexivity.
          -- apply after_judgment_waits in H. repeat split; try assumption.
             right. split; [reflexivity | exact H].
      + intros [-> [Takes [-> [Open Asked]]]]. rewrite Takes, Open. f_equal.
        destruct Asked as [-> | [-> Since]]; [reflexivity|].
        apply after_judgment_waits. exact Since.
  Qed.

  (** A permission for this very call, or for the Keeper, stands whatever the
      patches and the judge would say. The Gate honours it for a call that no
      cable takes, so its own answer to a permitted call is yes. A person who
      approved the call is not overruled by a model. *)
  Theorem a_permission_already_given_stands :
    forall g first permitted waiting e judge second asked_since,
      permitted tt = Some g ->
      runs true (decide first permitted waiting e judge second asked_since) = true.
  Proof.
    intros g first permitted waiting e judge second asked_since Given. unfold decide.
    destruct (first tt) as [| |c]; rewrite ?Given; [reflexivity | reflexivity |].
    destruct (takes c e); reflexivity.
  Qed.

  (** What can happen to one call that the open cable [c] takes: its Keeper
      makes it, or makes it while the patches cannot be read, a judgment of it
      ends, or a person answers. *)
  Inductive call_event :=
  | Made
  | Made_while_unread
  | Judgment_ended (ended : judgment R N F) (second : reading C J E B)
  | Person_allows
  | Person_refuses.

  (** [sees] is what the host's lookup finds when the call is made, while a
      question is open or not, and [sees_since] what it finds after a judgment.
      A call that finds none is judged, and the judgment ends at some later
      event. While the patches cannot be read, a person is asked at once. A yes
      runs the call that it was asked about. *)
  Definition call_step (sees sees_since : bool -> option Q) (c : tool_cable C J E B) (e : E)
      (s : repeated_call) (event : call_event) : repeated_call :=
    match event with
    | Made =>
        match sees (open_question s) with
        | Some _ => s
        | None =>
            {| open_question := open_question s; at_the_judge := S (at_the_judge s);
               ran := ran s; asked := if open_question s then asked s else S (asked s) |}
        end
    | Made_while_unread =>
        match sees (open_question s) with
        | Some _ => s
        | None =>
            {| open_question := true; at_the_judge := at_the_judge s; ran := ran s;
               asked := if open_question s then asked s else S (asked s) |}
        end
    | Judgment_ended ended second =>
        match at_the_judge s with
        | 0 => s
        | S others =>
            match after_judgment c e ended (fun _ => second)
                    (fun _ => sees_since (open_question s)) with
            | Runs_judged =>
                {| open_question := open_question s; at_the_judge := others; ran := S (ran s);
                   asked := asked s |}
            | Asks_person _ =>
                {| open_question := true; at_the_judge := others; ran := ran s;
                   asked := asked s |}
            | Waits_already _ | Call_stops _ =>
                {| open_question := open_question s; at_the_judge := others; ran := ran s;
                   asked := asked s |}
            end
        end
    | Person_allows =>
        if open_question s
        then {| open_question := false; at_the_judge := at_the_judge s; ran := S (ran s);
                asked := asked s |}
        else s
    | Person_refuses =>
        {| open_question := false; at_the_judge := at_the_judge s; ran := ran s;
           asked := asked s |}
    end.

  (** [Made] and [Judgment_ended] are the two halves of [decide]: the lookup
      decides whether the call is judged, and the judgment what becomes of
      it. *)
  Lemma a_taken_call_waits_or_is_judged : forall c e waiting judge second asked_since,
      takes c e = true -> tc_closed c = None ->
      decide (fun _ => Wired c) (fun _ => None) waiting e judge second asked_since
      = Cable_answers c
          match waiting tt with
          | Some question => Waits_already question
          | None => after_judgment c e (judge c) second asked_since
          end.
  Proof.
    intros c e waiting judge second asked_since Takes Open. cbn. rewrite Takes, Open. reflexivity.
  Qed.

  (** [Made_while_unread] is [decide] where the patches cannot be read. *)
  Lemma an_unread_call_waits_or_is_asked_about : forall e waiting judge second asked_since,
      decide (fun _ => Patches_unread) (fun _ => None) waiting e judge second asked_since
      = match waiting tt with
        | Some question => Waits_unread question
        | None => Asks_for_unread_patches
        end.
  Proof. reflexivity. Qed.

  (** However often its Keeper makes the call, however its judgments end and
      overlap, whether or not the patches can be read each time, and whatever a
      person answers, the call runs at most as often as it was made with no
      question about it open. A call that waits for a person and is made again
      runs once, not once for each time it was made. Two that are judged at the
      same time were each made with no question open, so both can run. The host
      looks only for a question that the same request asked, so one call that two
      requests make can be asked about, and run, for each of them. *)
  Theorem a_call_made_again_while_it_waits_runs_once :
    forall sees sees_since c e events,
      (exists question, sees true = Some question) ->
      let s := fold_left (call_step sees sees_since c e) events never_made in
      ran s <= asked s.
  Proof.
    intros sees sees_since c e events [question Seen].
    assert (Kept : forall events s,
        ran s + at_the_judge s + (if open_question s then 1 else 0) <= asked s ->
        let s' := fold_left (call_step sees sees_since c e) events s in
        ran s' + at_the_judge s' + (if open_question s' then 1 else 0) <= asked s').
    { clear events. induction events as [|event rest IH]; intros s Holds; cbn; [exact Holds|].
      apply IH. destruct event as [| |ended second| |]; cbn.
      - destruct (open_question s) eqn:Waits.
        + rewrite Seen, Waits. exact Holds.
        + destruct (sees false); cbn; rewrite ?Waits; lia.
      - destruct (open_question s) eqn:Waits.
        + rewrite Seen, Waits. exact Holds.
        + destruct (sees false); cbn; rewrite ?Waits; lia.
      - destruct (at_the_judge s) as [|others] eqn:Judging; [rewrite Judging; exact Holds|].
        destruct (after_judgment c e ended (fun _ => second)
                    (fun _ => sees_since (open_question s))); cbn;
          destruct (open_question s); lia.
      - destruct (open_question s) eqn:Waits; cbn; [lia | rewrite Waits; exact Holds].
      - destruct (open_question s); lia. }
    specialize (Kept events never_made (le_n 0)). cbn in *. lia.
  Qed.

  (** While a person is asked about the call, nothing but that person's yes runs
      it. Another judgment of the same call that is still under way does not,
      whatever its judge says. A question that is asked after the other call ran
      is one about a call that has run once: its yes runs the call again. *)
  Theorem while_a_person_is_asked_only_a_yes_runs_the_call :
    forall sees sees_since c e s event,
      (exists question, sees_since true = Some question) ->
      open_question s = true ->
      ran (call_step sees sees_since c e s event) = ran s \/ event = Person_allows.
  Proof.
    intros sees sees_since c e s event [question Seen] Waits.
    destruct event as [| |ended second| |]; cbn; rewrite ?Waits.
    - left. destruct (sees true); reflexivity.
    - left. destruct (sees true); reflexivity.
    - left. destruct (at_the_judge s) as [|others]; [reflexivity|].
      destruct (after_judgment c e ended (fun _ => second) (fun _ => sees_since true))
        eqn:Ended; try reflexivity.
      apply after_judgment_runs in Ended as [_ [_ Nobody]]. rewrite Seen in Nobody.
      discriminate Nobody.
    - right. reflexivity.
    - left. reflexivity.
  Qed.
End One_call.

(** * What goes wrong without a rule

    A Keeper, a judge, a kind of effect and a sentence are numbers here, and a
    cable is named by its patch and its number in it. *)

Definition same_pair (a b : nat * nat) : bool :=
  Nat.eqb (fst a) (fst b) && Nat.eqb (snd a) (snd b).

(** The calls of Keeper 0 reach their run past judge 1. *)
Definition judged_input : cable nat nat :=
  {| cable_from := From_tool_input 0 (Some 1); cable_to := To_tool_run 0 |}.

Example a_judged_cable_passes : check Nat.eqb Nat.eqb [1] [judged_input] = [].
Proof. reflexivity. Qed.

Example a_judge_that_no_patch_declares_is_refused :
  check Nat.eqb Nat.eqb [2] [judged_input] = [Tool_judge_unknown 0 1].
Proof. reflexivity. Qed.

Definition kind_five : nat := 5.
Definition numbered_cable (patch judge : nat) : tool_cable (nat * nat) nat nat unit :=
  {| tc_id := (patch, 0); tc_judge := judge; tc_takes := [kind_five]; tc_closed := None |}.
Definition numbered_reading : Type := reading (nat * nat) nat nat unit.
Definition numbered_judgment : Type := judgment nat nat nat.
Definition decide_numbered (first : numbered_reading) (permitted : option nat) (e : nat)
    (ended : numbered_judgment) (second : numbered_reading)
    : decision (nat * nat) nat nat unit nat nat nat nat nat :=
  decide same_pair Nat.eqb Nat.eqb (fun _ => first) (fun _ => permitted) (fun _ => None) e
    (fun _ => ended) (fun _ => second) (fun _ => None).

Example a_call_its_judge_let_run_runs :
  decide_numbered (Wired (numbered_cable 0 1)) None kind_five (Said Run_it)
    (Wired (numbered_cable 0 1)) = Cable_answers (numbered_cable 0 1) Runs_judged.
Proof. reflexivity. Qed.

Example a_call_of_another_kind_is_the_gates :
  decide_numbered (Wired (numbered_cable 0 1)) None 6 (Said (Stop_it 3 0))
    (Wired (numbered_cable 0 1)) = Gate_answers.
Proof. reflexivity. Qed.

(** The Gate is asked first, as it is without patches, and the cable only where
    the Gate does not allow. *)
Definition decide_after_the_gate (gate : bool) (first : numbered_reading) (e : nat)
    (ended : numbered_judgment) (second : numbered_reading)
    : decision (nat * nat) nat nat unit nat nat nat nat nat :=
  if gate then Gate_answers else decide_numbered first None e ended second.

Theorem bug_a_workspace_that_allows_everything_runs_a_stopped_call :
  runs true
    (decide_after_the_gate true (Wired (numbered_cable 0 1)) kind_five (Said (Stop_it 3 0))
       (Wired (numbered_cable 0 1))) = true
  /\ runs true
       (decide_numbered (Wired (numbered_cable 0 1)) None kind_five (Said (Stop_it 3 0))
          (Wired (numbered_cable 0 1))) = false.
Proof. split; reflexivity. Qed.

(** Patches that could not be read count as patches without a cable. *)
Definition unread_as_not_wired (r : numbered_reading) : numbered_reading :=
  match r with
  | Patches_unread => Not_wired
  | Not_wired => Not_wired
  | Wired c => Wired c
  end.

Theorem bug_unread_patches_run_a_call_the_cable_would_have_taken :
  forall ended second,
    runs true (decide_numbered (unread_as_not_wired Patches_unread) None kind_five ended second)
      = true
    /\ decide_numbered Patches_unread None kind_five ended second = Asks_for_unread_patches.
Proof. intros ended second. split; reflexivity. Qed.

(** The patches are read once, before the judgment. *)
Definition decide_on_one_reading (first : numbered_reading) (e : nat)
    (ended : numbered_judgment) : decision (nat * nat) nat nat unit nat nat nat nat nat :=
  decide_numbered first None e ended first.

Theorem bug_one_reading_runs_a_call_the_new_judge_never_read :
  decide_on_one_reading (Wired (numbered_cable 0 1)) kind_five (Said Run_it)
    = Cable_answers (numbered_cable 0 1) Runs_judged
  /\ decide_numbered (Wired (numbered_cable 0 1)) None kind_five (Said Run_it)
       (Wired (numbered_cable 0 2))
     = Cable_answers (numbered_cable 0 1) (Call_stops Stop_path_changed).
Proof. split; reflexivity. Qed.

(** A judge that gave no verdict counts as one that found nothing wrong. *)
Definition silence_runs_it (ended : numbered_judgment) : numbered_judgment :=
  match ended with
  | Said v => Said v
  | Said_nothing _ => Said Run_it
  end.

Theorem bug_a_silent_judge_lets_a_call_run :
  decide_numbered (Wired (numbered_cable 0 1)) None kind_five (silence_runs_it (Said_nothing 4))
    (Wired (numbered_cable 0 1)) = Cable_answers (numbered_cable 0 1) Runs_judged
  /\ decide_numbered (Wired (numbered_cable 0 1)) None kind_five (Said_nothing 4)
       (Wired (numbered_cable 0 1))
     = Cable_answers (numbered_cable 0 1) (Call_stops (Stop_unjudged 4)).
Proof. split; reflexivity. Qed.

(** The host does not look for the permission that the call already has. *)
Definition decide_unasked_permission (first : numbered_reading) (_ : option nat) (e : nat)
    (ended : numbered_judgment) (second : numbered_reading)
    : decision (nat * nat) nat nat unit nat nat nat nat nat :=
  decide_numbered first None e ended second.

Theorem bug_a_model_stops_the_call_a_person_approved :
  decide_unasked_permission (Wired (numbered_cable 0 1)) (Some 9) kind_five (Said (Stop_it 3 0))
    (Wired (numbered_cable 0 1))
    = Cable_answers (numbered_cable 0 1) (Call_stops (Stop_judged 3 0))
  /\ decide_numbered (Wired (numbered_cable 0 1)) (Some 9) kind_five (Said (Stop_it 3 0))
       (Wired (numbered_cable 0 1)) = Runs_permitted 9.
Proof. split; reflexivity. Qed.

(** The judge leaves the call to a person. The Keeper makes it again before the
    answer, the judge lets it run this time, and then the person says yes to the
    first question. *)
Definition left_to_a_person_then_made_again
    : list (@call_event (nat * nat) nat nat unit nat nat nat) :=
  [Made; Judgment_ended (Said (Ask_a_person 0)) (Wired (numbered_cable 0 1));
   Made; Judgment_ended (Said Run_it) (Wired (numbered_cable 0 1));
   Person_allows].
Definition blind (_ : bool) : option unit := None.
Definition sees_it (waits : bool) : option unit := if waits then Some tt else None.
Definition numbered_events (sees sees_since : bool -> option unit)
    (events : list (@call_event (nat * nat) nat nat unit nat nat nat)) : repeated_call :=
  fold_left (call_step same_pair Nat.eqb Nat.eqb sees sees_since (numbered_cable 0 1) kind_five)
    events never_made.

(** The host does not look for an open question at all. *)
Theorem bug_a_call_left_to_a_person_runs_twice :
  let made sees sees_since :=
    let s := numbered_events sees sees_since left_to_a_person_then_made_again in
    (ran s, asked s) in
  made blind blind = (2, 1) /\ made sees_it sees_it = (1, 1).
Proof. split; reflexivity. Qed.

(** The call is made twice at once and judged twice. The first judgment leaves
    it to a person, and then the second lets it run. *)
Definition made_twice_at_once : list (@call_event (nat * nat) nat nat unit nat nat nat) :=
  [Made; Made;
   Judgment_ended (Said (Ask_a_person 0)) (Wired (numbered_cable 0 1));
   Judgment_ended (Said Run_it) (Wired (numbered_cable 0 1))].

(** The host looks for an open question only before it asks the judge. *)
Theorem bug_a_call_runs_while_a_person_is_asked_about_it :
  let made sees_since :=
    let s := numbered_events sees_it sees_since made_twice_at_once in
    (open_question s, ran s) in
  made blind = (true, 1) /\ made sees_it = (true, 0).
Proof. split; reflexivity. Qed.
