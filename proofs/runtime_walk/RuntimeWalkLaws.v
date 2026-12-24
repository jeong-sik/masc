(** What one attempt at a turn did outside, whether the turn may go out again,
    and who gets its input when a runtime failed.

    While an attempt runs, its host reports what it sees: a call that may
    change something outside, a call that the client ran by itself, text that a
    reader was shown. The reports come in the order they are made and only the
    last word on a matter counts. A turn is sent again only when nothing of the
    failed attempt can happen twice. *)
From Stdlib Require Import List Bool Lia Sorting.Permutation.
Import ListNotations.

(** What the reports of one attempt come to. *)
Inductive effect_reading :=
| No_effect_observed
| Effect_attempted
| Observation_unavailable.

(** [call] is the name a client gives to a call that it runs by itself. *)
Inductive report (call : Type) :=
| Reached_outside
| Own_call (c : call)
| Own_session_work (c : call)
| Out_of_sight
| Nothing_ran
| Text_shown.
Arguments Reached_outside {call}.
Arguments Own_call {call}.
Arguments Own_session_work {call}.
Arguments Out_of_sight {call}.
Arguments Nothing_ran {call}.
Arguments Text_shown {call}.

Record seen (call : Type) := {
  reached : bool;
  unexplained : list call;
  out_of_sight : bool;
  shown : bool
}.
Arguments reached {call}.
Arguments unexplained {call}.
Arguments out_of_sight {call}.
Arguments shown {call}.

Definition nothing_yet {call : Type} : seen call :=
  {| reached := false; unexplained := []; out_of_sight := false; shown := false |}.

Definition effect_of {call : Type} (s : seen call) : effect_reading :=
  if reached s then Effect_attempted
  else match unexplained s with
       | _ :: _ => Effect_attempted
       | [] => if out_of_sight s || shown s then Observation_unavailable
               else No_effect_observed
       end.

(** Where a failed turn stands. [callers_own_input]: the caller made the input,
    and nobody may cut it. [goes_on]: the turn goes on from one that the client
    keeps, and has to stay in that session. [step_saved]: a step of the turn is
    saved, and the next cycle goes on from there. *)
Record turn := {
  callers_own_input : bool;
  goes_on : bool;
  step_saved : bool;
  reading : effect_reading
}.

(** [Same_request] is the request that was lost, over a new connection.
    [Smaller_request] is a new start with less of the Keeper's history. *)
Inductive resend := Same_request | Smaller_request.

Definition nothing_to_repeat (r : effect_reading) : bool :=
  match r with
  | No_effect_observed => true
  | Effect_attempted | Observation_unavailable => false
  end.

Definition may_resend (what : resend) (t : turn) : bool :=
  nothing_to_repeat (reading t) && negb (step_saved t) &&
  match what with
  | Same_request => true
  | Smaller_request => negb (callers_own_input t) && negb (goes_on t)
  end.

Section Reading.
Context {call : Type} (same : call -> call -> bool).
Hypothesis same_name : forall a b, same a b = true <-> a = b.

Definition note (s : seen call) (r : report call) : seen call :=
  match r with
  | Reached_outside =>
      {| reached := true; unexplained := unexplained s;
         out_of_sight := out_of_sight s; shown := shown s |}
  | Own_call c =>
      if existsb (same c) (unexplained s) then s
      else {| reached := reached s; unexplained := c :: unexplained s;
              out_of_sight := out_of_sight s; shown := shown s |}
  | Own_session_work c =>
      {| reached := reached s;
         unexplained := filter (fun other => negb (same c other)) (unexplained s);
         out_of_sight := out_of_sight s; shown := shown s |}
  | Out_of_sight =>
      {| reached := reached s; unexplained := unexplained s;
         out_of_sight := true; shown := shown s |}
  | Nothing_ran =>
      {| reached := reached s; unexplained := unexplained s;
         out_of_sight := false; shown := shown s |}
  | Text_shown =>
      {| reached := reached s; unexplained := unexplained s;
         out_of_sight := out_of_sight s; shown := true |}
  end.

Definition after (rs : list (report call)) : seen call := fold_left note rs nothing_yet.
Definition read (rs : list (report call)) : effect_reading := effect_of (after rs).

(** The last word of [rs] on a matter is [raised]: no later report settled it. *)
Definition left_open (raised settled : report call) (rs : list (report call)) : Prop :=
  exists before later, rs = before ++ raised :: later /\ ~ In settled later.

(** The client ran this call by itself and never said that it was work on its
    own session. *)
Definition unexplained_call (c : call) : list (report call) -> Prop :=
  left_open (Own_call c) (Own_session_work c).

(** Nothing of the attempt can happen twice. *)
Definition nothing_left (rs : list (report call)) : Prop :=
  ~ In Reached_outside rs /\
  ~ In Text_shown rs /\
  ~ left_open Out_of_sight Nothing_ran rs /\
  (forall c, ~ unexplained_call c rs).

Lemma left_open_nil raised settled : ~ left_open raised settled [].
Proof. intros [before [later [E _]]]. destruct before; discriminate E. Qed.

Lemma left_open_snoc raised settled rs r :
  raised <> settled ->
  (left_open raised settled (rs ++ [r]) <->
   r = raised \/ (r <> settled /\ left_open raised settled rs)).
Proof.
  intro D. split.
  - intros [before [later [E N]]].
    destruct later as [|x later] using rev_ind.
    + apply app_inj_tail in E. left. exact (proj2 E).
    + clear IHlater. rewrite app_comm_cons, app_assoc in E.
      apply app_inj_tail in E. destruct E as [E ->].
      right. split.
      * intros ->. apply N, in_or_app. right. now left.
      * exists before, later. split; [exact E|].
        intro I. apply N, in_or_app. now left.
  - intros [->|[S [before [later [-> N]]]]].
    + exists rs, []. split; [reflexivity|]. intros [].
    + exists before, (later ++ [r]). split.
      * now rewrite <- app_assoc.
      * intro I. apply in_app_or in I. destruct I as [I|[->|[]]]; contradiction.
Qed.

Lemma left_open_filter keep raised settled rs :
  raised <> settled -> keep raised = true -> keep settled = true ->
  (left_open raised settled (filter keep rs) <-> left_open raised settled rs).
Proof.
  intros D R S. induction rs as [|r rs IH] using rev_ind; [reflexivity|].
  rewrite filter_app, left_open_snoc by exact D. simpl.
  destruct (keep r) eqn:K.
  - rewrite left_open_snoc by exact D. now rewrite IH.
  - rewrite app_nil_r, IH. split.
    + intro O. right. split; [|exact O]. intros ->. congruence.
    + intros [->|[_ O]]; [congruence|exact O].
Qed.

Lemma after_snoc rs r : after (rs ++ [r]) = note (after rs) r.
Proof. unfold after. now rewrite fold_left_app. Qed.

Lemma in_snoc (x r : report call) rs : In x (rs ++ [r]) <-> r = x \/ In x rs.
Proof. rewrite in_app_iff. simpl. tauto. Qed.

Lemma reached_iff rs : reached (after rs) = true <-> In Reached_outside rs.
Proof.
  induction rs as [|r rs IH] using rev_ind.
  - simpl. split; [discriminate|intros []].
  - rewrite after_snoc, in_snoc, <- IH.
    destruct r; simpl; try destruct (existsb _ _); simpl;
      intuition (try discriminate; try congruence).
Qed.

Lemma shown_iff rs : shown (after rs) = true <-> In Text_shown rs.
Proof.
  induction rs as [|r rs IH] using rev_ind.
  - simpl. split; [discriminate|intros []].
  - rewrite after_snoc, in_snoc, <- IH.
    destruct r; simpl; try destruct (existsb _ _); simpl;
      intuition (try discriminate; try congruence).
Qed.

Lemma out_of_sight_iff rs :
  out_of_sight (after rs) = true <-> left_open Out_of_sight Nothing_ran rs.
Proof.
  induction rs as [|r rs IH] using rev_ind.
  - simpl. split; [discriminate|]. intro O. now apply left_open_nil in O.
  - rewrite after_snoc, left_open_snoc, <- IH by discriminate.
    destruct r; simpl; try destruct (existsb _ _); simpl;
      intuition (try discriminate; try congruence).
Qed.

Lemma unexplained_iff c rs : In c (unexplained (after rs)) <-> unexplained_call c rs.
Proof.
  unfold unexplained_call.
  induction rs as [|r rs IH] using rev_ind.
  - simpl. split; [intros []|]. intro O. now apply left_open_nil in O.
  - rewrite after_snoc, left_open_snoc, <- IH by discriminate.
    destruct r as [|d|d| | |]; simpl.
    + intuition discriminate.
    + destruct (existsb (same d) (unexplained (after rs))) eqn:E; simpl.
      * apply existsb_exists in E. destruct E as [e [I S]]. apply same_name in S. subst e.
        split; [|intros [E|[_ O]]; [congruence|exact O]].
        intro O. right. split; [discriminate|exact O].
      * split.
        -- intros [->|O]; [now left|]. right. split; [discriminate|exact O].
        -- intros [E'|[_ O]]; [left; congruence|now right].
    + rewrite filter_In, negb_true_iff, <- not_true_iff_false, same_name.
      split.
      * intros [O N]. right. split; [congruence|exact O].
      * intros [E|[N O]]; [discriminate E|]. split; [exact O|congruence].
    + intuition discriminate.
    + intuition discriminate.
    + intuition discriminate.
Qed.

(** One call that may have reached outside is enough, whatever is reported
    later. The only calls that stop counting are the client's own, and only when
    it says that they were work on its own session. *)
Theorem attempted_exactly_when rs :
  read rs = Effect_attempted <->
  In Reached_outside rs \/ exists c, unexplained_call c rs.
Proof.
  unfold read, effect_of. rewrite <- reached_iff.
  setoid_rewrite <- unexplained_iff.
  destruct (reached (after rs)); [tauto|].
  destruct (unexplained (after rs)) as [|c cs].
  - destruct (out_of_sight (after rs) || shown (after rs));
      (split; [discriminate|]; intros [E|[c []]]; discriminate E).
  - split; [|reflexivity]. intros _. right. exists c. now left.
Qed.

Theorem nothing_observed_exactly_when rs :
  read rs = No_effect_observed <-> nothing_left rs.
Proof.
  unfold read, effect_of, nothing_left.
  rewrite <- reached_iff, <- shown_iff, <- out_of_sight_iff.
  setoid_rewrite <- unexplained_iff.
  destruct (reached (after rs)); [intuition discriminate|].
  destruct (unexplained (after rs)) as [|c cs].
  - destruct (out_of_sight (after rs)), (shown (after rs)); simpl;
      intuition (try discriminate; try congruence).
  - split; [discriminate|]. intros [_ [_ [_ N]]]. exfalso. apply (N c). now left.
Qed.

(** The client's later word about itself takes back neither a handler of ours
    that was entered nor text that somebody read. *)
Theorem nothing_takes_these_back rs :
  (In Reached_outside rs -> read rs = Effect_attempted) /\
  (In Text_shown rs -> read rs <> No_effect_observed).
Proof.
  split.
  - intro I. apply attempted_exactly_when. now left.
  - intros I E. apply nothing_observed_exactly_when in E.
    destruct E as [_ [N _]]. contradiction.
Qed.

Definition about (c : call) (r : report call) : bool :=
  match r with
  | Own_call d | Own_session_work d => same c d
  | Reached_outside | Out_of_sight | Nothing_ran | Text_shown => false
  end.

(** A call that turned out to be work on the client's own session counts as one
    that was never reported, wherever its reports stand among the others. *)
Theorem session_work_counts_as_never_reported c rs :
  ~ unexplained_call c rs ->
  read rs = read (filter (fun r => negb (about c r)) rs).
Proof.
  intro Explained. set (keep := fun r => negb (about c r)).
  assert (Kept : forall x, keep x = true -> (In x (filter keep rs) <-> In x rs)).
  { intros x K. rewrite filter_In. tauto. }
  assert (Sight : left_open Out_of_sight Nothing_ran (filter keep rs)
                  <-> left_open Out_of_sight Nothing_ran rs).
  { apply left_open_filter; [discriminate|reflexivity|reflexivity]. }
  assert (Calls : forall d, unexplained_call d (filter keep rs) <-> unexplained_call d rs).
  { intro d. destruct (same c d) eqn:S.
    - apply same_name in S. subst d. split; [|contradiction].
      intros [before [later [E _]]].
      assert (I : In (Own_call c) (filter keep rs))
        by (rewrite E; apply in_or_app; right; now left).
      apply filter_In in I. destruct I as [_ K]. unfold keep in K. simpl in K.
      rewrite (proj2 (same_name c c) eq_refl) in K. discriminate K.
    - unfold unexplained_call. apply left_open_filter; [discriminate| |];
        unfold keep; simpl; now rewrite S. }
  assert (Attempted : read rs = Effect_attempted <-> read (filter keep rs) = Effect_attempted).
  { rewrite !attempted_exactly_when, (Kept Reached_outside eq_refl).
    setoid_rewrite Calls. reflexivity. }
  assert (Quiet : read rs = No_effect_observed <-> read (filter keep rs) = No_effect_observed).
  { rewrite !nothing_observed_exactly_when. unfold nothing_left.
    rewrite (Kept Reached_outside eq_refl), (Kept Text_shown eq_refl), Sight.
    setoid_rewrite Calls. reflexivity. }
  destruct (read rs), (read (filter keep rs)); try reflexivity;
    solve [ discriminate (proj1 Attempted eq_refl) | discriminate (proj2 Attempted eq_refl)
          | discriminate (proj1 Quiet eq_refl) | discriminate (proj2 Quiet eq_refl) ].
Qed.

(** Every host asks this one question before it sends a turn again. *)
Theorem resend_exactly_when what t rs :
  reading t = read rs ->
  (may_resend what t = true <->
   nothing_left rs /\ step_saved t = false /\
   (what = Smaller_request -> callers_own_input t = false /\ goes_on t = false)).
Proof.
  intro R. rewrite <- nothing_observed_exactly_when, <- R.
  unfold may_resend, nothing_to_repeat.
  destruct (reading t), (step_saved t), what, (callers_own_input t), (goes_on t); simpl;
    intuition (try discriminate; try congruence).
Qed.

(** A client that only compacted its context, searched its tools or waited has
    left nothing behind, so the turn can go out again. *)
Theorem a_turn_of_session_work_alone_may_go_again what t rs :
  (forall r, In r rs -> exists c, r = Own_call c \/ r = Own_session_work c) ->
  (forall c, ~ unexplained_call c rs) ->
  reading t = read rs ->
  step_saved t = false -> callers_own_input t = false -> goes_on t = false ->
  may_resend what t = true.
Proof.
  intros Only Explained R S I G. apply (resend_exactly_when what t rs R).
  split; [|split; [exact S|intros _; split; [exact I|exact G]]].
  split; [|split; [|split; [|exact Explained]]].
  - intro H. apply Only in H. destruct H as [c [E|E]]; discriminate E.
  - intro H. apply Only in H. destruct H as [c [E|E]]; discriminate E.
  - intros [before [later [E _]]].
    destruct (Only Out_of_sight) as [c [E'|E']]; try discriminate E'.
    rewrite E. apply in_or_app. right. now left.
Qed.

End Reading.

(** A host may ask first as if nothing had been observed, and read the store that
    knows better only when the answer is yes. *)
Theorem a_worse_reading_permits_nothing_more what t :
  may_resend what t = true ->
  may_resend what
    {| callers_own_input := callers_own_input t; goes_on := goes_on t;
       step_saved := step_saved t; reading := No_effect_observed |} = true.
Proof.
  unfold may_resend. simpl. destruct (reading t); simpl; [tauto|discriminate|discriminate].
Qed.

(** ** From one runtime to the next

    A turn asks the runtimes of its lane one after another. When one fails, the
    walk decides who gets the input now, and with whom a later turn starts.

    [settled_only_here]: the request is still open at this runtime, and nobody
    else may answer it.
    [another_may_serve]: the failure is one of this runtime or its account, not
    one of the input.
    [progress_saved]: a step of the turn is saved, and only a later turn goes on
    from it.
    [new_turn_follows]: the Keeper takes the same input into a new turn.
    Otherwise the turn belongs to one operation, which goes on from its
    checkpoint or not at all.
    [untried_asked]: the walk asked a runtime that no turn before it had tried. *)
Record failure := {
  settled_only_here : bool;
  another_may_serve : bool;
  progress_saved : bool;
  new_turn_follows : bool;
  untried_asked : bool;
  left_behind : effect_reading
}.

(** [Ask]: the walk goes on with [next], and [others] come after it.
    [Nobody_to_ask]: each of the others was asked, or waits for a time that its
    provider stated.
    [Hand_over]: this turn ends, and the next one starts with these runtimes.
    [Resume_here]: this turn ends, and its operation may go on with the runtime
    that failed. *)
Inductive step (runtime : Type) :=
| Ask (next : runtime) (others : list runtime)
| Nobody_to_ask
| Hand_over (next : runtime) (others : list runtime)
| Resume_here
| End_turn.
Arguments Ask {runtime}.
Arguments Nobody_to_ask {runtime}.
Arguments Hand_over {runtime}.
Arguments Resume_here {runtime}.
Arguments End_turn {runtime}.

Section Walk.
Context {runtime : Type} (untried : runtime -> bool).

(** Only runtimes that no turn has tried are handed on, and only by a walk that
    tried one of them: the turns that follow one another then come to an end. *)
Definition hand_over (f : failure) (remaining : list runtime)
    (otherwise : step runtime) : step runtime :=
  if another_may_serve f && untried_asked f then
    match filter untried remaining with
    | next :: others => Hand_over next others
    | [] => otherwise
    end
  else otherwise.

(** [callable] can be called now. [waiting] are inside a time that their
    provider stated. Both are in the order of the walk. *)
Definition next_step (f : failure) (callable waiting : list runtime) : step runtime :=
  let remaining := callable ++ waiting in
  if settled_only_here f then End_turn
  else match left_behind f with
  | No_effect_observed =>
      match remaining with
      | [] => Nobody_to_ask
      | _ :: _ =>
          if negb (another_may_serve f) then End_turn
          else if progress_saved f then
            hand_over f remaining (if new_turn_follows f then End_turn else Resume_here)
          else match callable with
               | next :: others => Ask next (others ++ waiting)
               | [] => Nobody_to_ask
               end
      end
  | Effect_attempted =>
      if new_turn_follows f then hand_over f remaining End_turn else End_turn
  | Observation_unavailable =>
      if new_turn_follows f then hand_over f remaining End_turn else Resume_here
  end.

Lemma hand_over_asks_nobody f remaining otherwise next others :
  hand_over f remaining otherwise = Ask next others -> otherwise = Ask next others.
Proof.
  unfold hand_over. destruct (another_may_serve f && untried_asked f); [|tauto].
  destruct (filter untried remaining); [tauto|discriminate].
Qed.

Lemma hand_over_names_the_untried f remaining otherwise next others :
  hand_over f remaining otherwise = Hand_over next others ->
  otherwise = Hand_over next others \/
  (untried_asked f = true /\ next :: others = filter untried remaining).
Proof.
  unfold hand_over. destruct (another_may_serve f), (untried_asked f); simpl; try tauto.
  destruct (filter untried remaining) as [|n o]; [tauto|].
  intros [= -> ->]. right. split; reflexivity.
Qed.

Lemma gives_up_only_without_a_callable f callable waiting :
  next_step f callable waiting = Nobody_to_ask -> callable = [].
Proof.
  unfold next_step, hand_over. destruct callable as [|c cs]; [reflexivity|]. simpl.
  destruct (settled_only_here f), (left_behind f), (another_may_serve f), (progress_saved f),
    (new_turn_follows f), (untried_asked f); simpl; try discriminate;
    destruct (untried c); simpl; try discriminate;
    destruct (filter untried (cs ++ waiting)); discriminate.
Qed.

(** The walk and the hosts give one answer: the next runtime gets the request
    exactly when the same request could go out again here, the failure is not one
    of the input, and somebody can be called. The walk then goes on with all the
    others. *)
Theorem asked_exactly_when f t callable waiting next others :
  step_saved t = progress_saved f -> reading t = left_behind f ->
  (next_step f callable waiting = Ask next others <->
   may_resend Same_request t = true /\ settled_only_here f = false /\
   another_may_serve f = true /\
   callable <> [] /\ next :: others = callable ++ waiting).
Proof.
  intros S R. unfold next_step, may_resend. rewrite S, R.
  destruct (settled_only_here f); [split; [discriminate|intros [_ [E _]]; discriminate E]|].
  destruct (left_behind f); simpl.
  - destruct callable as [|c cs]; simpl.
    + split; [|intros [_ [_ [_ [N _]]]]; now contradiction N].
      destruct waiting; [discriminate|].
      destruct (another_may_serve f); simpl; [|discriminate].
      destruct (progress_saved f); [|discriminate].
      intro H. apply hand_over_asks_nobody in H.
      destruct (new_turn_follows f); discriminate H.
    + destruct (another_may_serve f); simpl;
        [|split; [discriminate|intros [_ [_ [E _]]]; discriminate E]].
      destruct (progress_saved f); simpl.
      * split; [|intros [E _]; discriminate E].
        intro H. apply hand_over_asks_nobody in H.
        destruct (new_turn_follows f); discriminate H.
      * split.
        -- intros [= -> <-]. repeat split; discriminate.
        -- intros [_ [_ [_ [_ [= -> ->]]]]]. reflexivity.
  - split; [|intros [E _]; discriminate E].
    destruct (new_turn_follows f); [|discriminate].
    intro H. apply hand_over_asks_nobody in H. discriminate H.
  - split; [|intros [E _]; discriminate E].
    destruct (new_turn_follows f); [|discriminate].
    intro H. apply hand_over_asks_nobody in H. discriminate H.
Qed.

(** A runtime was at fault, one is left that no turn has tried, and this walk
    tried one itself. Whatever the attempt did, the walk then asks the next
    runtime, hands on a list that begins with an untried one, or has only runtimes
    left that wait for a time their provider stated. Composition.v says with whom
    and when a turn takes the list up. *)
Theorem the_input_moves_on f callable waiting c :
  settled_only_here f = false -> another_may_serve f = true ->
  new_turn_follows f = true -> untried_asked f = true ->
  In c (callable ++ waiting) -> untried c = true ->
  (exists next others, next_step f callable waiting = Ask next others) \/
  (exists next others,
     next_step f callable waiting = Hand_over next others /\ untried next = true) \/
  (next_step f callable waiting = Nobody_to_ask /\ callable = []).
Proof.
  intros H A N U I C.
  assert (Handed : forall otherwise, exists next others,
             hand_over f (callable ++ waiting) otherwise = Hand_over next others /\
             untried next = true).
  { intro otherwise. unfold hand_over. rewrite A, U. simpl.
    destruct (filter untried (callable ++ waiting)) as [|n o] eqn:E.
    - assert (F : In c []) by (rewrite <- E; apply filter_In; now split).
      destruct F.
    - exists n, o. split; [reflexivity|].
      assert (F : In n (filter untried (callable ++ waiting))) by (rewrite E; now left).
      apply filter_In in F. exact (proj2 F). }
  unfold next_step. rewrite H, A, N. simpl.
  destruct (left_behind f).
  - destruct (callable ++ waiting) as [|r rs] eqn:E; [destruct I|].
    destruct (progress_saved f).
    + right. left. apply Handed.
    + destruct callable as [|n o].
      * right. right. now split.
      * left. now exists n, (o ++ waiting).
  - right. left. apply Handed.
  - right. left. apply Handed.
Qed.

Lemma filter_same_length keep (xs ys : list runtime) :
  Permutation xs ys -> length (filter keep xs) = length (filter keep ys).
Proof.
  induction 1 as [|x l l' _ IH|x y l|l l' l'' _ IH _ IH']; simpl.
  - reflexivity.
  - destruct (keep x); simpl; congruence.
  - destruct (keep x), (keep y); reflexivity.
  - congruence.
Qed.

Lemma the_handed_list_is_the_untried f callable waiting next others :
  next_step f callable waiting = Hand_over next others ->
  untried_asked f = true /\ next :: others = filter untried (callable ++ waiting).
Proof.
  intro H. unfold next_step in H. destruct (settled_only_here f); [discriminate H|].
  destruct (left_behind f).
  - destruct (callable ++ waiting) as [|r rs]; [discriminate H|].
    destruct (another_may_serve f); [|discriminate H]. simpl negb in H. cbv iota in H.
    destruct (progress_saved f).
    + apply hand_over_names_the_untried in H. destruct H as [H|H]; [|exact H].
      destruct (new_turn_follows f); discriminate H.
    + destruct callable; discriminate H.
  - destruct (new_turn_follows f); [|discriminate H].
    apply hand_over_names_the_untried in H. destruct H as [H|H]; [discriminate H|exact H].
  - destruct (new_turn_follows f); [|discriminate H].
    apply hand_over_names_the_untried in H. destruct H as [H|H]; [discriminate H|exact H].
Qed.

(** Turns that hand runtimes to one another come to an end: each list names fewer
    runtimes than the one that its own turn started from. *)
Theorem a_handed_list_is_shorter f lane asked callable waiting next others :
  Permutation lane (asked ++ callable ++ waiting) ->
  untried_asked f = existsb untried asked ->
  next_step f callable waiting = Hand_over next others ->
  length (next :: others) < length (filter untried lane).
Proof.
  intros P U H. apply the_handed_list_is_the_untried in H.
  destruct H as [Asked ->]. rewrite Asked in U. symmetry in U.
  apply existsb_exists in U. destruct U as [a [Ia Ua]].
  rewrite (filter_same_length untried _ _ P), (filter_app untried asked), length_app.
  assert (F : In a (filter untried asked)) by (apply filter_In; now split).
  destruct (filter untried asked); [destruct F|]. simpl. lia.
Qed.

(** A runtime that only worked on its own session before it failed does not hold
    the turn: the request goes to the next one that can be called. *)
Theorem session_work_alone_does_not_hold_the_turn {call : Type} (same : call -> call -> bool)
    (same_name : forall a b, same a b = true <-> a = b) f rs next later waiting :
  (forall r, In r rs -> exists c, r = Own_call c \/ r = Own_session_work c) ->
  (forall c, ~ unexplained_call c rs) ->
  left_behind f = read same rs ->
  settled_only_here f = false -> another_may_serve f = true -> progress_saved f = false ->
  next_step f (next :: later) waiting = Ask next (later ++ waiting).
Proof.
  intros Only Explained L H A S.
  set (t := {| callers_own_input := false; goes_on := false;
               step_saved := progress_saved f; reading := left_behind f |}).
  apply (asked_exactly_when f t); [reflexivity|reflexivity|].
  split; [|repeat split; try assumption; discriminate].
  exact (a_turn_of_session_work_alone_may_go_again same same_name Same_request t rs
           Only Explained L S eq_refl eq_refl).
Qed.

End Walk.

Module Examples.
Definition same (a b : bool) := Bool.eqb a b.
Definition compaction := true.
Definition another := false.

Definition from_history r :=
  {| callers_own_input := false; goes_on := false; step_saved := false; reading := r |}.

Definition compacted : list (report bool) := [Own_call compaction; Own_session_work compaction].

Example a_compaction_lets_the_turn_go_again :
  may_resend Smaller_request (from_history (read same compacted)) = true.
Proof. reflexivity. Qed.

Example another_call_still_counts :
  read same (Own_call another :: compacted) = Effect_attempted.
Proof. reflexivity. Qed.

Example shown_text_outlasts_a_quiet_record :
  read same [Out_of_sight; Text_shown; Nothing_ran] = Observation_unavailable.
Proof. reflexivity. Qed.

(** A reading that takes every call of the client for one that reached outside
    breaks [session_work_counts_as_never_reported]. *)
Definition taken_for_an_effect (r : report bool) : report bool :=
  match r with
  | Own_call _ => Reached_outside
  | Reached_outside => Reached_outside
  | Own_session_work c => Own_session_work c
  | Out_of_sight => Out_of_sight
  | Nothing_ran => Nothing_ran
  | Text_shown => Text_shown
  end.

Example such_a_reading_fences_a_compaction :
  read same (map taken_for_an_effect compacted) = Effect_attempted /\
  read same (filter (fun r => negb (about same compaction r)) compacted) = No_effect_observed.
Proof. split; reflexivity. Qed.

(** A host that does not look at the shown text breaks [resend_exactly_when]. *)
Definition not_told_of_shown_text (rs : list (report bool)) :=
  filter (fun r => match r with
                   | Text_shown => false
                   | Reached_outside | Own_call _ | Own_session_work _
                   | Out_of_sight | Nothing_ran => true
                   end) rs.

Example such_a_host_answers_twice :
  let rs := [Text_shown] in
  may_resend Smaller_request (from_history (read same (not_told_of_shown_text rs))) = true /\
  ~ nothing_left rs.
Proof. split; [reflexivity|]. intros [_ [N _]]. apply N. now left. Qed.

(** One cycle of a Keeper with three runtimes, none of them tried before. *)
Inductive runtime := First | Second | Third.
Definition never_tried (_ : runtime) := true.
Definition failed r :=
  {| settled_only_here := false; another_may_serve := true; progress_saved := false;
     new_turn_follows := true; untried_asked := true; left_behind := r |}.

Example after_a_compaction_the_next_runtime_is_asked :
  next_step never_tried (failed (read same compacted)) [Second] [Third] = Ask Second [Third].
Proof. reflexivity. Qed.

Example after_an_effect_the_others_are_handed_on :
  next_step never_tried (failed Effect_attempted) [Second] [Third] = Hand_over Second [Third].
Proof. reflexivity. Qed.

(** A walk that ends in silence on every possible effect breaks
    [the_input_moves_on]: the next turn starts with the runtime that failed. *)
Definition silent_after_an_effect (f : failure) callable waiting : step runtime :=
  match left_behind f with
  | No_effect_observed => next_step never_tried f callable waiting
  | Effect_attempted | Observation_unavailable => End_turn
  end.

Example such_a_walk_keeps_the_input_where_it_failed :
  silent_after_an_effect (failed Effect_attempted) [Second] [Third] = End_turn.
Proof. reflexivity. Qed.

(** A walk that hands on what it was handed, without a try of its own, breaks
    [a_handed_list_is_shorter]. Here [First] was tried before and failed again. *)
Example such_a_walk_never_ends :
  let untried r := match r with First => false | Second | Third => true end in
  existsb untried [First] = false /\
  next_step untried (failed Effect_attempted) [Second] [Third] = Hand_over Second [Third] /\
  length [Second; Third] = length (filter untried [First; Second; Third]).
Proof. repeat split. Qed.
End Examples.
