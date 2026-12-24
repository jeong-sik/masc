(** An add-on action that a Keeper asks for in its own turn, from the words it
    read to the worker.

    The Keeper names the action and a request id in a call of
    [masc_lane_act]. Two decisions stand between the call and the worker.

    - Before a tool call runs, the host asks [answered_by] with what this
      session holds ([Keeper_outside_text.check]). An add-on action is
      [Writes_outside] ([Keeper_tool_effect_vocabulary]). When somebody has to
      answer, the call runs only with an approval that was given for it. The
      question goes out on one of two roads. One that only a person may answer
      is asked in the chat ([Keeper_tool_approval_gate]) when the turn runs on
      Agent Core and a person or an agent session opened it. Every other
      question waits in the Gate queue ([Keeper_outside_text.gate]): one of an
      official client's turn, of a turn that nobody opened or that another
      Keeper's message opened, and every one the judge model may answer.
    - The Lane asks [admission_of] with the receipt it keeps under the
      instance and the request id ([Lane_addon_action_dispatch.admit_action]), and
      calls the worker once for a receipt it took.

    [Session] follows one session of one Keeper, with every other caller of
    the Lane in between, until the session is replaced by a new one.

    What the product has to keep:
    - An approval answers for one call. In the Gate queue
      [Keeper_outside_text.gate] puts the tool, its whole input, the writers
      whose words can ask and the principal into the question. Before it takes
      an approval it puts the question again, for the principal of the turn
      that asked, and the two must have one hash. In the chat the answer
      settles the wait of the one call that asked
      ([Keeper_tool_approval_registry.await_reviewed]), and a late answer is
      found by the same hash and taken once
      ([Keeper_late_approval.take_reviewed]). [fits] asks for less: the same
      request and input, and [grant_applies].
    - Another turn than the one that asked can take an approval of the queue:
      the approval wakes a turn, which works for nobody on an Operator Keeper.
      Whom the question was asked for is read again at the call
      ([Keeper_turn_principal.of_question]). In the chat, and where the queue
      names no saved chat request, it is whom the calling turn works for.
    - An answer of the judge model counts only while that question would still
      go to the judge ([Keeper_outside_text.check_judge]). None does in a turn
      that a guest opened, or whose sender is not verified
      ([Keeper_outside_text.judge_on]).
    - An approval that outlives its question, a grant of the queue or a late
      answer, is spent on disk before the call runs.
    - Without a readable session record no call that has to be answered runs.
    - A writer is in the session record before the Keeper can act on the
      words ([Keeper_session_record]).
    - The Lane compares the caller and the hash of the input while it holds
      [action_mutex], and an instance that can run a request still has its
      receipt.

    Two inputs with one hash are taken for the same input. *)

From Stdlib Require Import List Bool Arith.
From MascOutsideText Require OutsideTextLaws.
From MascLaneAction Require LaneActionLaws.
Import ListNotations.
Module T := OutsideTextLaws.
Module L := LaneActionLaws.

Section Session.
  Context {P S K Request Input Question : Type}.
  Variable p_eqb : P -> P -> bool.
  Variable s_eqb : S -> S -> bool.
  Variable k_eqb : K -> K -> bool.
  Variable same_request : Request -> Request -> bool.
  Variable same_input : Input -> Input -> bool.
  Variable keeper : K.

  Inductive approver := Judge | A_person.

  (** What the host reads when it judges a call. All of it can differ from one
      call to the next. [judge_mode]: the operator's approval mode lets the
      judge model answer. [guest_turn]: a guest opened the turn. [managers]:
      who may order this Keeper. [asked_for]: whom the turn that put a question
      worked for, judged again now. *)
  Record reading := Reading
    { judge_mode : bool
    ; guest_turn : bool
    ; rules : T.rules_state K
    ; managers : T.managers P
    ; accounts : S -> S -> T.account_fact P
    ; opened_by : T.principal P
    ; asked_for : Question -> T.principal P
    }.

  Definition judge_on (g : reading) : bool := judge_mode g && negb (guest_turn g).

  Record approval := Approval
    { given_by : approver
    ; answers : Question
    ; asked_request : Request
    ; asked_input : Input
    ; granted : T.grant P S
    }.

  (** [by_keeper]: this Keeper asked. Every other caller of the Lane is
      [false]: another Keeper, the operator, a schedule, the patchbay. *)
  Record receipt := Receipt
    { by_keeper : bool
    ; taken_input : Input
    ; events : list L.event
    }.

  Record world := World
    { writers : list (T.identity P S)
    ; unspent : list approval
    ; kept : Request -> option receipt
    }.

  (** - [Session ev]: a text enters the session, or the session is compacted.
      - [Approves a]: a person or the judge model approves a call.
      - [Calls g r i live]: this Keeper calls the tool. [live]: the Lane has
        a worker that can take the action.
      - [Another_asks r i]: another caller sends the Lane a request.
      - [Lane_event r e]: a step of the receipt the Lane keeps for [r]. *)
  Inductive move :=
    | Session (ev : T.session_event P S)
    | Approves (a : approval)
    | Calls (g : reading) (r : Request) (i : Input) (live : bool)
    | Another_asks (r : Request) (i : Input)
    | Lane_event (r : Request) (e : L.event).

  (** Who has to answer a call for an add-on action that is made for [pr]. *)
  Definition asked (w : world) (g : reading) (pr : T.principal P) : T.answerer :=
    T.answered_by p_eqb k_eqb (managers g) (judge_on g) keeper (rules g)
      (T.Recorded (writers w)) (accounts g) pr T.Writes_outside.

  (** A person may answer every question, the judge model only one that goes to
      it. *)
  Definition may_answer (question : T.answerer) (by_whom : approver) : bool :=
    match question, by_whom with
    | T.Asks_judge, Judge => true
    | (T.No_question | T.Asks_person), Judge => false
    | (T.No_question | T.Asks_judge | T.Asks_person), A_person => true
    end.

  (** The approval is compared for the turn that asked, not for the turn that
      calls. *)
  Definition fits (w : world) (g : reading) (r : Request) (i : Input)
      (a : approval) : bool :=
    let pr := asked_for g (answers a) in
    same_request r (asked_request a) && same_input i (asked_input a) &&
    T.grant_applies p_eqb s_eqb (managers g) (accounts g) (granted a)
      (T.Recorded (writers w)) pr &&
    may_answer (asked w g pr) (given_by a).

  (** Takes the first approval that fits, and no other. *)
  Fixpoint spend (fit : approval -> bool) (given : list approval) :
      option (list approval) :=
    match given with
    | [] => None
    | a :: rest =>
      if fit a then Some rest else option_map (cons a) (spend fit rest)
    end.

  Definition put (f : Request -> option receipt) (r : Request) (x : receipt) :
      Request -> option receipt :=
    fun q => if same_request q r then Some x else f q.

  Definition arrives (w : world) (ours : bool) (r : Request) (i : Input)
      (live : bool) : world :=
    let answer :=
      match kept w r with
      | None => L.admission_of false false false
      | Some x =>
        L.admission_of true (Bool.eqb (by_keeper x) ours)
          (same_input (taken_input x) i)
      end in
    match answer with
    | L.Take_new =>
      if live
      then World (writers w) (unspent w) (put (kept w) r (Receipt ours i []))
      else w
    | L.Return_kept => w
    | L.Refuse_other_caller => w
    | L.Refuse_other_input => w
    end.

  Definition step (w : world) (m : move) : world :=
    match m with
    | Session ev => World (T.session_step (writers w) ev) (unspent w) (kept w)
    | Approves a => World (writers w) (a :: unspent w) (kept w)
    | Calls g r i live =>
      match asked w g (opened_by g) with
      | T.No_question => arrives w true r i live
      | T.Asks_judge | T.Asks_person =>
        match spend (fits w g r i) (unspent w) with
        | None => w
        | Some others => arrives (World (writers w) others (kept w)) true r i live
        end
      end
    | Another_asks r i => arrives w false r i true
    | Lane_event r e =>
      match kept w r with
      | None => w
      | Some x =>
        World (writers w) (unspent w)
          (put (kept w) r
             (Receipt (by_keeper x) (taken_input x) (events x ++ [e])))
      end
    end.

  Fixpoint run (w : world) (ms : list move) : world :=
    match ms with
    | [] => w
    | m :: rest => run (step w m) rest
    end.

  (** How often the worker was called for a request. *)
  Definition runs (f : option receipt) : nat :=
    match f with
    | None => 0
    | Some x => L.calls L.Queued (events x)
    end.

  Theorem a_request_runs_at_most_once w r : runs (kept w r) <= 1.
  Proof.
    unfold runs. destruct (kept w r) as [x |];
      [apply L.the_worker_is_called_at_most_once | apply Nat.le_0_l].
  Qed.

  Lemma run_app : forall ms ns w, run w (ms ++ ns) = run (run w ms) ns.
  Proof.
    induction ms as [| m rest IH]; intros ns w; simpl; [reflexivity | apply IH].
  Qed.

  Hypothesis p_exact : forall a b, p_eqb a b = true <-> a = b.
  Hypothesis s_exact : forall a b, s_eqb a b = true <-> a = b.
  Hypothesis k_exact : forall a b, k_eqb a b = true <-> a = b.
  Hypothesis request_exact : forall a b, same_request a b = true <-> a = b.
  Hypothesis input_exact : forall a b, same_input a b = true <-> a = b.

  Lemma put_same f r x : put f r x r = Some x.
  Proof.
    unfold put. rewrite (proj2 (request_exact r r) eq_refl). reflexivity.
  Qed.

  Lemma put_cases f r x q :
    (q = r /\ put f r x q = Some x) \/ (q <> r /\ put f r x q = f q).
  Proof.
    unfold put. destruct (same_request q r) eqn:Same.
    - left. split; [apply request_exact; exact Same | reflexivity].
    - right. split; [| reflexivity]. intros E.
      apply request_exact in E. rewrite E in Same. discriminate Same.
  Qed.

  Lemma arriving_leaves_the_session w ours r i live :
    writers (arrives w ours r i live) = writers w /\
    unspent (arrives w ours r i live) = unspent w.
  Proof.
    unfold arrives.
    destruct (match kept w r with
              | Some x => _
              | None => _
              end); try (split; reflexivity).
    destruct live; split; reflexivity.
  Qed.

  (** A request arrives at a receipt that is there and changes nothing, or
      finds none and may leave its own. *)
  Lemma arriving w ours r i live q :
    kept (arrives w ours r i live) q = kept w q \/
    (q = r /\ kept w r = None /\
     kept (arrives w ours r i live) q = Some (Receipt ours i [])).
  Proof.
    unfold arrives. destruct (kept w r) as [x |] eqn:Kept; simpl.
    - destruct (Bool.eqb (by_keeper x) ours), (same_input (taken_input x) i);
        left; reflexivity.
    - destruct live; [| left; reflexivity]. simpl.
      destruct (put_cases (kept w) r (Receipt ours i []) q)
        as [[E H] | [_ H]].
      + right. repeat split; assumption.
      + left. exact H.
  Qed.

  Lemma spending_takes_one_that_fits fit : forall given others,
    spend fit given = Some others ->
    (exists a, In a given /\ fit a = true) /\ incl others given.
  Proof.
    induction given as [| a rest IH]; intros others H; simpl in H;
      [discriminate H |].
    destruct (fit a) eqn:Fit.
    - injection H as H. subst others. split.
      + exists a. split; [left; reflexivity | exact Fit].
      + apply incl_tl, incl_refl.
    - destruct (spend fit rest) as [rest' |] eqn:Rest; [| discriminate H].
      simpl in H. injection H as H. subst others.
      destruct (IH rest' eq_refl) as [[b [Hb Fb]] Incl]. split.
      + exists b. split; [right; exact Hb | exact Fb].
      + apply incl_cons; [left; reflexivity | apply incl_tl; exact Incl].
  Qed.

  (** An approval is there to take only if it was given. *)
  Lemma an_unspent_approval_was_given w0 : forall ms a,
    In a (unspent (run w0 ms)) -> In a (unspent w0) \/ In (Approves a) ms.
  Proof.
    intros ms a. induction ms as [| m ms IH] using rev_ind; intros There.
    - left. exact There.
    - rewrite run_app in There. simpl in There. set (w := run w0 ms) in *.
      assert (Old : In a (unspent w) ->
                    In a (unspent w0) \/ In (Approves a) (ms ++ [m])).
      { intros H. destruct (IH H) as [Was | Given]; [left; exact Was | right].
        apply in_or_app. left. exact Given. }
      destruct m as [ev | b | g q i live | q i | q e]; simpl in There.
      + exact (Old There).
      + destruct There as [E | H]; [| exact (Old H)].
        subst b. right. apply in_or_app. right. left. reflexivity.
      + destruct (asked w g (opened_by g));
          [ rewrite (proj2 (arriving_leaves_the_session w true q i live)) in There;
            exact (Old There) | |];
          (destruct (spend (fits w g q i) (unspent w)) as [others |] eqn:Spent;
           [| exact (Old There)];
           rewrite (proj2 (arriving_leaves_the_session
                             (World (writers w) others (kept w)) true q i live))
             in There;
           exact (Old (proj2 (spending_takes_one_that_fits _ _ _ Spent) a There))).
      + rewrite (proj2 (arriving_leaves_the_session w false q i true)) in There.
        exact (Old There).
      + destruct (kept w q); exact (Old There).
  Qed.

  Section Watched.
    (** Someone whose words this session holds. *)
    Variable who : T.identity P S.

    (** What the writer is to this Keeper when it calls. [None]: the principal
        of the turn, or a person who may order the Keeper. *)
    Definition stands (g : reading) : option T.standing :=
      T.standing_of p_eqb (managers g) (accounts g) (opened_by g) who.

    (** A rule for this Keeper's outward actions names that writer's
        standing, or there is such a rule and the writer's account could not
        be read. When the rules could not be read, every writer with a
        standing counts. *)
    Definition asks_about (g : reading) : Prop :=
      match rules g with
      | T.Rules_unread => stands g <> None
      | T.Rules_read rows =>
        exists row,
          In row rows /\ T.rule_keeper row = keeper /\
          In T.Writes_outside (T.rule_ask row) /\
          (T.unread_account p_eqb (accounts g) (opened_by g) who = true \/
           exists standing,
             stands g = Some standing /\ In standing (T.rule_writers row))
      end.

    (** The approval answers a question from a turn of the writer's own. Their
        words ask for nothing there, so that question does not show them. *)
    Definition own_question (g : reading) (a : approval) : Prop :=
      T.same_as p_eqb (accounts g) (asked_for g (answers a)) who = true.

    (** The same session, and at every call the rules name the writer. *)
    Definition watched (m : move) : Prop :=
      match m with
      | Session ev => ev <> T.New_session
      | Calls g _ _ _ => asks_about g
      | Approves _ => True
      | Another_asks _ _ => True
      | Lane_event _ _ => True
      end.

    (** So an approval has to hold the writer to cover the call. *)
    Lemma a_writer_asked_about_has_a_standing g :
      asks_about g -> exists standing, stands g = Some standing.
    Proof.
      intros About. unfold asks_about in About.
      destruct (rules g) as [rows |].
      - destruct About as [_ [_ [_ [_ [Unread | [standing [Stands _]]]]]]];
          [| exists standing; exact Stands].
        unfold stands, T.standing_of.
        destruct (T.own_words p_eqb (managers g) (accounts g) (opened_by g) who)
          eqn:Own; [| eexists; reflexivity].
        rewrite (T.own_words_were_read _ _ _ _ _ Own) in Unread.
        discriminate Unread.
      - destruct (stands g) as [standing |];
          [exists standing; reflexivity | contradiction (About eq_refl)].
    Qed.

    (** It has one in every turn that is not its own, so also in the one that
        put the question. *)
    Lemma a_writer_asked_about_has_a_standing_in_the_question g a :
      asks_about g -> ~ own_question g a ->
      exists standing,
        T.standing_of p_eqb (managers g) (accounts g) (asked_for g (answers a))
          who = Some standing.
    Proof.
      intros About Others. apply not_true_is_false in Others.
      destruct (a_writer_asked_about_has_a_standing g About) as [standing Stands].
      unfold stands, T.standing_of, T.own_words in Stands.
      unfold T.standing_of, T.own_words. rewrite Others. cbn [orb].
      destruct (T.operator_identity (managers g) (accounts g) who);
        [rewrite orb_true_r in Stands; discriminate Stands | eexists; reflexivity].
    Qed.

    (** Whether an account could be read does not depend on whose turn it is. *)
    Lemma unread_in_every_turn g pr :
      T.unread_account p_eqb (accounts g) (opened_by g) who = true ->
      T.unread_account p_eqb (accounts g) pr who = true.
    Proof.
      unfold T.unread_account. intros H.
      apply andb_true_iff in H. destruct H as [_ Unread]. rewrite Unread, andb_true_r.
      destruct who as [[team |] user | | | | | | | |]; try discriminate Unread;
        cbn [T.same_as]; [| reflexivity].
      destruct (accounts g team user) as [? ? | | |]; try discriminate Unread.
      destruct pr; reflexivity.
    Qed.

    (** Two times when a question does not go to the judge model: the turn is
        closed to it ([judge_on]), or the writer's account could not be read. *)
    Lemma the_judge_is_not_asked w g pr :
      In who (writers w) ->
      judge_on g = false \/
      T.unread_account p_eqb (accounts g) (opened_by g) who = true ->
      asked w g pr <> T.Asks_judge.
    Proof.
      intros Held Left Answer. unfold asked in Answer.
      destruct (proj1 (T.the_judge_answers_exactly_readable_state
                         _ _ _ _ _ _ _ _ _ _) Answer)
        as [On [_ [rows [ids [_ [Ids AllRead]]]]]].
      injection Ids as Ids. subst ids.
      destruct Left as [Off | Unread].
      - rewrite Off in On. discriminate On.
      - assert (Found : existsb (T.unread_account p_eqb (accounts g) pr)
                          (writers w) = true).
        { apply existsb_exists. exists who.
          split; [exact Held | exact (unread_in_every_turn g pr Unread)]. }
        rewrite Found in AllRead. discriminate AllRead.
    Qed.

    Lemma a_watched_call_asks w g :
      In who (writers w) -> asks_about g ->
      asked w g (opened_by g) <> T.No_question.
    Proof.
      intros Held About.
      assert (Named :
        asked w g (opened_by g) = T.Asks_person \/
        T.decide p_eqb k_eqb (managers g) keeper (rules g)
          (T.Recorded (writers w)) (accounts g) (opened_by g)
          T.Writes_outside = T.Ask).
      { unfold asks_about in About. unfold asked.
        destruct (rules g) as [rows |].
        - destruct About as [row [Row [Owner [Effect About]]]].
          destruct About as [Unread | [standing [Stands Writer]]].
          + left.
            exact (@T.an_unread_account_is_left_to_a_person P S K p_eqb k_eqb
                     k_exact (managers g) (judge_on g) keeper rows row
                     (writers w) who
                     (accounts g) (opened_by g) T.Writes_outside Held Unread Row
                     Owner (proj2 (T.mem_effect_In _ _) Effect) eq_refl).
          + right.
            assert (Seen : In standing
                      (T.standings p_eqb (managers g) (accounts g) (opened_by g)
                         (writers w))).
            { apply T.standings_In. exists who. split; assumption. }
            exact (@T.rule_is_enforced P S K p_eqb k_eqb k_exact (managers g)
                     keeper rows (writers w) (accounts g) (opened_by g)
                     T.Writes_outside row standing Row Owner Writer Seen Effect
                     eq_refl).
        - right.
          destruct (stands g) as [standing |] eqn:Stands;
            [| contradiction (About eq_refl)].
          assert (Seen : In standing
                    (T.standings p_eqb (managers g) (accounts g) (opened_by g)
                       (writers w))).
          { apply T.standings_In. exists who. split; assumption. }
          unfold T.decide. simpl.
          destruct (T.standings p_eqb (managers g) (accounts g) (opened_by g)
                      (writers w));
            [contradiction Seen | reflexivity]. }
      destruct Named as [E | Asks]; [rewrite E; discriminate |].
      intros Answer. unfold asked in Answer.
      apply T.no_question_iff_run in Answer. destruct Answer as [Runs _].
      rewrite Asks in Runs. discriminate Runs.
    Qed.

    Lemma an_approval_that_fits w g r i a :
      In who (writers w) -> asks_about g -> fits w g r i a = true ->
      asked_request a = r /\ asked_input a = i /\
      (given_by a = Judge ->
       asked w g (asked_for g (answers a)) = T.Asks_judge) /\
      (In who (T.granted_record (granted a)) \/ own_question g a).
    Proof.
      intros Held About Fits. unfold fits in Fits. cbv zeta in Fits.
      apply andb_true_iff in Fits. destruct Fits as [Fits Answers].
      apply andb_true_iff in Fits. destruct Fits as [Same Applies].
      apply andb_true_iff in Same. destruct Same as [R I].
      apply request_exact in R. apply input_exact in I.
      split; [symmetry; exact R |]. split; [symmetry; exact I |]. split.
      - intros By. rewrite By in Answers.
        destruct (asked w g (asked_for g (answers a)));
          [discriminate Answers | reflexivity | discriminate Answers].
      - destruct (T.same_as p_eqb (accounts g) (asked_for g (answers a)) who)
          eqn:Own; [right; exact Own | left].
        destruct (@T.grant_holds_only_for_what_it_saw P S p_eqb p_exact s_eqb
                    s_exact (managers g) (accounts g) (granted a)
                    (T.Recorded (writers w)) (asked_for g (answers a)) Applies)
          as [_ [ids [E Covers]]].
        injection E as E. subst ids.
        destruct (a_writer_asked_about_has_a_standing_in_the_question g a About)
          as [standing Stands].
        { unfold own_question. rewrite Own. discriminate. }
        exact (Covers who standing Held Stands).
    Qed.

    Lemma the_writer_stays w m :
      watched m -> In who (writers w) -> In who (writers (step w m)).
    Proof.
      intros Watched Held.
      destruct m as [ev | a | g r i live | r i | r e]; simpl.
      - apply (@T.record_only_grows P S [ev] (writers w)); [| exact Held].
        intros [E | []]. apply Watched. exact E.
      - exact Held.
      - destruct (asked w g (opened_by g));
          [ rewrite (proj1 (arriving_leaves_the_session w true r i live));
            exact Held | |];
          (destruct (spend (fits w g r i) (unspent w)) as [others |];
           [| exact Held];
           rewrite (proj1 (arriving_leaves_the_session
                             (World (writers w) others (kept w)) true r i live));
           exact Held).
      - rewrite (proj1 (arriving_leaves_the_session w false r i true)).
        exact Held.
      - destruct (kept w r); exact Held.
    Qed.

    (** The Keeper called while nothing had been taken under the request, and
        an approval of this very action was there to take. The approval holds
        the writer, unless the writer put its question in a turn of their own.
        The judge model gave it only if the question, put again at the call,
        goes to it. *)
    Definition approved_first (w0 : world) (ms : list move) (r : Request)
        (i : Input) : Prop :=
      exists earlier a g live later,
        ms = earlier ++ Calls g r i live :: later /\
        kept (run w0 earlier) r = None /\
        In a (unspent (run w0 earlier)) /\
        asked_request a = r /\ asked_input a = i /\
        (given_by a = Judge ->
         asked (run w0 earlier) g (asked_for g (answers a)) = T.Asks_judge) /\
        (In who (T.granted_record (granted a)) \/ own_question g a).

    Lemma approved_first_stays w0 ms m r i :
      approved_first w0 ms r i -> approved_first w0 (ms ++ [m]) r i.
    Proof.
      intros [earlier [a [g [live [later [E Rest]]]]]].
      exists earlier, a, g, live, (later ++ [m]).
      split; [| exact Rest]. rewrite E, <- app_assoc. reflexivity.
    Qed.

    Lemma watched_history w0 : forall ms,
      In who (writers w0) -> Forall watched ms ->
      In who (writers (run w0 ms)) /\
      (forall r x,
         kept w0 r = None -> kept (run w0 ms) r = Some x ->
         by_keeper x = true -> approved_first w0 ms r (taken_input x)).
    Proof.
      intros ms Held.
      induction ms as [| m ms IH] using rev_ind; intros Watched.
      - split; [exact Held |].
        intros r x None Kept. simpl in Kept. rewrite None in Kept.
        discriminate Kept.
      - apply Forall_app in Watched. destruct Watched as [Before Last].
        inversion Last as [| ? ? Wm _]; subst.
        destruct (IH Before) as [Now Approved]. clear IH.
        rewrite run_app. simpl. set (w := run w0 ms) in *.
        split; [apply the_writer_stays; assumption |].
        assert (Same : forall r x,
                  kept w0 r = None -> kept w r = Some x ->
                  by_keeper x = true ->
                  approved_first w0 (ms ++ [m]) r (taken_input x)).
        { intros r x None Kept Ours. apply approved_first_stays.
          exact (Approved r x None Kept Ours). }
        destruct m as [ev | a | g q i live | q i | q e]; simpl in *.
        + exact Same.
        + exact Same.
        + pose proof (a_watched_call_asks w g Now Wm) as Asked.
          assert (Turn : step w (Calls g q i live) =
                    match spend (fits w g q i) (unspent w) with
                    | None => w
                    | Some others =>
                      arrives (World (writers w) others (kept w)) true q i live
                    end).
          { simpl. destruct (asked w g (opened_by g));
              [contradiction (Asked eq_refl) | reflexivity | reflexivity]. }
          simpl in Turn. rewrite Turn. clear Turn.
          destruct (spend (fits w g q i) (unspent w)) as [others |] eqn:Spent;
            [| exact Same].
          destruct (spending_takes_one_that_fits _ _ _ Spent)
            as [[a [Ha Fits]] _].
          set (v := World (writers w) others (kept w)) in *.
          intros r x None Kept Ours.
          destruct (arriving v true q i live r) as [H | [Q [Free H]]];
            rewrite H in Kept; [exact (Same r x None Kept Ours) |].
          injection Kept as Kept. subst x r. simpl.
          destruct (an_approval_that_fits w g q i a Now Wm Fits)
            as [R [I Rest]].
          exists ms, a, g, live, [].
          split; [reflexivity |]. split; [exact Free |]. split; [exact Ha |].
          split; [exact R |]. split; [exact I | exact Rest].
        + intros r x None Kept Ours.
          destruct (arriving w false q i true r) as [H | [Q [Free H]]];
            rewrite H in Kept; [exact (Same r x None Kept Ours) |].
          injection Kept as Kept. subst x. discriminate Ours.
        + destruct (kept w q) as [y |] eqn:Y; [| exact Same]. simpl.
          intros r x None Kept Ours.
          destruct (put_cases (kept w) q
                      (Receipt (by_keeper y) (taken_input y) (events y ++ [e])) r)
            as [[E H] | [_ H]]; rewrite H in Kept.
          * injection Kept as Kept. subst x r. simpl in *.
            exact (Same q y None Y Ours).
          * exact (Same r x None Kept Ours).
    Qed.

    (** Once the writer's words are in the session, the worker runs a request
        that has no receipt yet only after exactly that action was approved,
        and runs it once at most. The approval holds the writer, unless the
        writer put its question in a turn of their own. It is the judge
        model's only if the question goes to the judge at the call too, so a
        person gave it wherever only a person may answer. An approval names
        one request, so one approval never starts two runs.

        The approval may answer a question that an earlier turn put.

        [kept w0 r = None] leaves out an action that waited in the Lane's
        queue when the words came. It runs without a question, because the
        Keeper had asked for it before it read them. *)
    Theorem an_action_runs_only_after_its_approval w0 ms r x :
      In who (writers w0) ->
      Forall watched ms ->
      kept w0 r = None ->
      kept (run w0 ms) r = Some x -> by_keeper x = true ->
      runs (kept (run w0 ms) r) <= 1 /\
      approved_first w0 ms r (taken_input x).
    Proof.
      intros Held Watched None Kept Ours.
      split; [apply a_request_runs_at_most_once |].
      destruct (watched_history w0 ms Held Watched) as [_ Approved].
      exact (Approved r x None Kept Ours).
    Qed.

    (** While nobody approves a request, no call of this Keeper reaches the
        worker under it, whatever the Keeper tries. *)
    Corollary a_request_nobody_approved_does_not_run w0 ms r x :
      In who (writers w0) ->
      Forall watched ms ->
      kept w0 r = None ->
      (forall a, In a (unspent w0) \/ In (Approves a) ms ->
         asked_request a <> r) ->
      kept (run w0 ms) r = Some x -> by_keeper x = false.
    Proof.
      intros Held Watched None Silent Kept.
      destruct (by_keeper x) eqn:Ours; [| reflexivity]. exfalso.
      destruct (an_action_runs_only_after_its_approval w0 ms r x
                  Held Watched None Kept Ours)
        as [_ [earlier [a [g [live [later [E [_ [There [Asked _]]]]]]]]]].
      apply (Silent a); [| exact Asked].
      destruct (an_unspent_approval_was_given w0 earlier a There) as [H | H].
      - left. exact H.
      - right. rewrite E. apply in_or_app. left. exact H.
    Qed.
  End Watched.
End Session.

(** A guest opens the turn, and the rule names guests. The first call waits,
    and an approval of the judge model does not let it run. A person's
    approval lets the call it was given for run, not one with another input,
    and the worker runs once. The person approves the same call again, the
    Keeper repeats it, and the Lane answers with the receipt it has. *)
Theorem a_guest_asked_action_runs_once_after_an_approval :
  let guest : T.identity nat nat := T.Slack_account (Some 1) 7 in
  let g : @reading nat nat nat nat :=
    Reading true true (T.Rules_read [T.mk_rule 3 [T.Guest] [T.Writes_outside]])
      (T.mk_managers (fun _ => false) false) (fun _ _ => T.Admitted_guest)
      T.Nobody (fun _ => T.Nobody) in
  let approve by_whom : @move nat nat nat nat nat nat :=
    Approves (Approval by_whom 0 5 6 (T.mk_grant [guest] T.Nobody)) in
  let after :=
    run Nat.eqb Nat.eqb Nat.eqb Nat.eqb Nat.eqb 3 (World [guest] [] (fun _ => None)) in
  let call i := Calls g 5 i true in
  let worker e := Lane_event 5 e in
  let once :=
    [call 6; approve A_person; call 8; call 6; worker L.Dispatch_recorded;
     worker (L.Package_answered L.Package_confirmed)] in
  let again := [approve A_person; call 6; worker L.Dispatch_recorded] in
  kept (after [call 6]) 5 = None /\
  kept (after [approve Judge; call 6]) 5 = None /\
  kept (after [call 6; approve A_person; call 8]) 5 = None /\
  runs (kept (after once) 5) = 1 /\
  option_map (fun x => (by_keeper x, taken_input x))
    (kept (after (once ++ again)) 5) = Some (true, 6) /\
  runs (kept (after (once ++ again)) 5) = 1.
Proof. repeat split. Qed.

(** The same rule with the account unread: the rule names guests only, and the
    call still waits for a person. In a turn that somebody else opened, the
    guest's words and a stranger's can be left to the judge model, when the
    operator's mode lets it answer. *)
Example who_may_let_a_call_run :
  let writer : T.identity nat nat := T.Slack_account (Some 1) 7 in
  let runs_after judge guests standing account by_whom :=
    let g : @reading nat nat nat nat :=
      Reading judge guests
        (T.Rules_read [T.mk_rule 3 [standing] [T.Writes_outside]])
        (T.mk_managers (fun _ => false) false) (fun _ _ => account) T.Nobody
        (fun _ => T.Nobody) in
    let w :=
      run Nat.eqb Nat.eqb Nat.eqb Nat.eqb Nat.eqb 3
        (World [writer] [] (fun _ => None))
        [ Approves (Approval by_whom 0 5 6 (T.mk_grant [writer] T.Nobody))
        ; Calls g 5 6 true ] in
    match kept w 5 with Some _ => true | None => false end in
  runs_after true false T.Guest T.Not_read Judge = false /\
  runs_after true false T.Guest T.Not_read A_person = true /\
  runs_after true true T.Guest T.Admitted_guest Judge = false /\
  runs_after true false T.Guest T.Admitted_guest Judge = true /\
  runs_after true false T.Stranger T.No_grant Judge = true /\
  runs_after false false T.Stranger T.No_grant Judge = false.
Proof. repeat split. Qed.

(** Person 1 is asked about a guest's words in a turn of their own. The
    approval wakes a turn that works for nobody, and the same call runs there.
    It holds the guest and not the account that person 1 linked, whose words
    were their own in the question ([own_question]). Compared for the woken
    turn it would let no call run, because the question was put for person 1. *)
Example an_approval_answers_for_the_turn_that_asked :
  let guest : T.identity nat nat := T.Slack_account (Some 1) 7 in
  let own : T.identity nat nat := T.Slack_account (Some 1) 8 in
  let account (_ user : nat) :=
    if Nat.eqb user 8 then T.Linked 1 true else T.Admitted_guest in
  let runs_when compared_for :=
    let woken : @reading nat nat nat nat :=
      Reading false false
        (T.Rules_read
           [T.mk_rule 3 [T.Guest; T.Linked_person] [T.Writes_outside]])
        (T.mk_managers (fun _ => false) false) account T.Nobody
        (fun _ => compared_for) in
    let w :=
      run Nat.eqb Nat.eqb Nat.eqb Nat.eqb Nat.eqb 3
        (World [guest; own] [] (fun _ => None))
        [ Approves
            (Approval A_person 0 5 6 (T.mk_grant [guest] (T.Person 1)))
        ; Calls woken 5 6 true ] in
    match kept w 5 with Some _ => true | None => false end in
  runs_when (T.Person 1) = true /\ runs_when T.Nobody = false.
Proof. split; reflexivity. Qed.
