(** What becomes of a Candle payout, also when a model judgment was lost.

    A payout asks a model several questions: which grade the Goal earns, whether
    each Task belongs to it, and who did how much. The store keeps for good how
    a request ended, under the id of that request. A request can end without a
    judgment, and reading it again never gives one. So the same question is
    asked again as a further attempt, once for each thing that happens. A
    question that every model slot refused ends the payout with that reason, and
    the ledger still accounts for every payout that it ever owed. Once every
    question is answered, the total is split, and what is credited, withheld for
    a delay and left unissued adds up to it. *)

From Stdlib Require Import List Arith BinInt Znat Lia Permutation Sorted.
Import ListNotations.

(** ---- The request id of an attempt ---- *)

(** What the id is made of. [captured]: the appraiser that is asked, the payout,
    the stage and all that the model is shown. The first attempt is named by that
    alone, a further one by its number too. *)
Definition named_by {field : Type} (numbered : nat -> field) (captured : list field) (attempt : nat) : list field :=
  match attempt with
  | 0 => captured
  | S _ => numbered attempt :: captured
  end.

(** [request_id] is the digest that the host takes: two captures share one only
    when they hold the same fields. The host captures no field that is a
    number. *)
Theorem a_request_id_names_one_attempt_of_one_question :
  forall (field id : Type) (request_id : list field -> id) (numbered : nat -> field),
    (forall left right, request_id left = request_id right -> Permutation left right) ->
    (forall m n, numbered m = numbered n -> m = n) ->
    forall here there, (forall n, ~ In (numbered n) here) -> (forall n, ~ In (numbered n) there) ->
    forall m n, request_id (named_by numbered here m) = request_id (named_by numbered there n) ->
      m = n /\ Permutation here there.
Proof.
  intros field id request_id numbered Digest Number here there Here There m n Same.
  apply Digest in Same. destruct m as [|m], n as [|n]; cbn [named_by] in Same.
  - split; [reflexivity | exact Same].
  - exfalso. apply (Here (S n)). apply (Permutation_in _ (Permutation_sym Same)). left. reflexivity.
  - exfalso. apply (There (S m)). apply (Permutation_in _ Same). left. reflexivity.
  - assert (I : In (numbered (S m)) (numbered (S n) :: there)) by (apply (Permutation_in _ Same); left; reflexivity).
    destruct I as [E | I]; [|exfalso; exact (There (S m) I)].
    split; [exact (eq_sym (Number _ _ E))|].
    rewrite E in Same. exact (Permutation_cons_inv Same).
Qed.

(** ---- What one call does about one question ---- *)

(** How an attempt stands. [Refused]: no model slot can take this input, so it
    cannot be taken another time either. [Lost]: it ended without a judgment
    that can be used, or nobody can tell how it ended.
    [Unanswered]: no ending can be read yet. *)
Inductive kept (answer refusal loss delay : Type) :=
  | Answered (its : answer)
  | Refused (why : refusal)
  | Lost (why : loss)
  | Unanswered (why : delay).
Arguments Answered {answer refusal loss delay}. Arguments Refused {answer refusal loss delay}.
Arguments Lost {answer refusal loss delay}. Arguments Unanswered {answer refusal loss delay}.

(** How one model slot ended an attempt that it did not answer. [Refused_it]: it
    refused the input itself. [Failed_otherwise]: it took the input and its
    answer is of no use, or nothing says that it refused the input. *)
Inductive slot := Refused_it | Failed_otherwise.

(** An attempt goes to the model slots of its lane until one of them answers.
    [slots]: how each one ended it, when none did. The input is refused only when
    every slot refused it. The list is empty when the attempt could not be handed
    to any slot, and then it cannot be handed over another time either. *)
Definition without_an_answer {answer refusal loss delay : Type}
    (slots : list slot) (why : refusal) (how : loss) : kept answer refusal loss delay :=
  if forallb (fun one => match one with Refused_it => true | Failed_otherwise => false end) slots
  then Refused why
  else Lost how.

(** Why a payout is looked at. An event can make another asking come out
    differently: the server or the worker of the appraiser started, somebody
    confirmed a Goal, a payout ended, or the policy, the appraiser or its prompt
    changed. A pulse only comes round. *)
Inductive wake := Event | Pulse.

(** [asked]: how many attempts the store has. [look n]: hands attempt [n] over
    if the store does not have it, and says how it stands. [learned again]: what
    the call learned, and whether it asked again to learn it. *)
Definition judge {answer refusal loss delay result : Type}
    (look : nat -> (kept answer refusal loss delay -> result) -> result)
    (learned : bool -> kept answer refusal loss delay -> result) (why : wake) (asked : nat) : result :=
  look (pred asked) (fun stands =>
    match stands with
    | Lost _ =>
      match why with
      | Event => look (S (pred asked)) (learned true)
      | Pulse => learned false stands
      end
    | Answered _ | Refused _ | Unanswered _ => learned false stands
    end).

(** ---- When the next call is made ---- *)

(** [Call Event]: something happened, and nothing was asked again since. *)
Inductive next_call := Call (why : wake) | Wait_for_an_event.

(** How a call ended that leaves the payout owed. *)
Inductive left_owed := Nothing_new | Asked_again | Rejected.

Definition woken (why : wake) (next : next_call) : next_call :=
  match why with Event => Call Event | Pulse => next end.

(** [meanwhile]: an event came while the call was made. *)
Definition after_call (why : wake) (how : left_owed) (meanwhile : bool) : next_call :=
  if meanwhile then Call Event
  else match how with
       | Nothing_new => Call why
       | Asked_again => Call Pulse
       | Rejected => Wait_for_an_event
       end.

(** ---- One question, from the first call to its end ---- *)

Section One_question.
Context {answer refusal loss delay : Type}.
(** What is said of an attempt that was just handed over. *)
Variable pending : delay.
Local Abbreviation standing := (kept answer refusal loss delay).

(** The attempts that the store has, the first one first. *)
Definition look_up {result : Type} (n : nat) (go_on : standing -> list standing -> result) (there : list standing)
  : result :=
  let there := if n <? length there then there else there ++ [Unanswered pending] in
  go_on (nth n there (Unanswered pending)) there.

Definition call (why : wake) (there : list standing) : list standing * bool * standing :=
  judge look_up (fun again stands there => (there, again, stands)) why (length there) there.

(** An ending that the store has is never replaced. *)
Fixpoint ended (how : standing) (there : list standing) : list standing :=
  match there with
  | [] => []
  | one :: rest =>
    match rest with
    | [] => match one with Unanswered _ => [how] | Answered _ | Refused _ | Lost _ => [one] end
    | _ :: _ => one :: ended how rest
    end
  end.

Inductive question :=
  | Open (there : list standing) (next : next_call)
  | Closed_by_an_answer (there : list standing) (its : answer)
  | Closed_by_a_refusal (there : list standing) (why : refusal).

Inductive happening :=
  | Something_happens
  | The_worker_passes
  | The_last_attempt_ends (how : standing).

(** [calls]: what one call does. *)
Definition advance_by (calls : wake -> list standing -> list standing * bool * standing)
    (now : question) (what : happening) : question :=
  match now with
  | Closed_by_an_answer _ _ | Closed_by_a_refusal _ _ => now
  | Open there next =>
    match what with
    | Something_happens => Open there (woken Event next)
    | The_last_attempt_ends how => Open (ended how there) next
    | The_worker_passes =>
      match next with
      | Wait_for_an_event => now
      | Call why =>
        let '(there, again, stands) := calls why there in
        match stands with
        | Answered its => Closed_by_an_answer there its
        | Refused why => Closed_by_a_refusal there why
        | Lost _ => Open there (after_call why Rejected false)
        | Unanswered _ => Open there (after_call why (if again then Asked_again else Nothing_new) false)
        end
      end
    end
  end.

Definition advance : question -> happening -> question := advance_by call.
Definition run (what : list happening) (now : question) : question := fold_left advance what now.

Definition attempts (now : question) : list standing :=
  match now with Open there _ | Closed_by_an_answer there _ | Closed_by_a_refusal there _ => there end.

Lemma look_up_the_last :
  forall (result : Type) before last (go_on : standing -> list standing -> result),
    look_up (length before) go_on (before ++ [last]) = go_on last (before ++ [last]).
Proof.
  intros result before last go_on. unfold look_up. rewrite length_app. cbn [length].
  replace (length before <? length before + 1) with true by (symmetry; apply Nat.ltb_lt; lia).
  rewrite nth_middle. reflexivity.
Qed.

Lemma look_up_a_new_one :
  forall (result : Type) there (go_on : standing -> list standing -> result),
    look_up (length there) go_on there = go_on (Unanswered pending) (there ++ [Unanswered pending]).
Proof.
  intros result there go_on. unfold look_up. rewrite Nat.ltb_irrefl. rewrite nth_middle. reflexivity.
Qed.

Lemma the_first_call : forall why, call why [] = ([Unanswered pending], false, Unanswered pending).
Proof. intros why. reflexivity. Qed.

Lemma a_later_call :
  forall why before last,
    call why (before ++ [last]) =
      match last, why with
      | Lost _, Event => (before ++ [last; Unanswered pending], true, Unanswered pending)
      | Lost _, Pulse | Answered _, _ | Refused _, _ | Unanswered _, _ => (before ++ [last], false, last)
      end.
Proof.
  intros why before last. unfold call, judge. rewrite length_app. cbn [length].
  replace (pred (length before + 1)) with (length before) by lia. rewrite look_up_the_last.
  destruct last as [its | its | its | its]; try reflexivity. destruct why; [|reflexivity].
  replace (S (length before)) with (length (before ++ [Lost (answer := answer) (refusal := refusal) (delay := delay) its]))
    by (rewrite length_app; cbn [length]; lia).
  rewrite look_up_a_new_one, <- app_assoc. reflexivity.
Qed.

Lemma ended_last :
  forall how before last,
    ended how (before ++ [last]) =
      before ++ [match last with Unanswered _ => how | Answered _ | Refused _ | Lost _ => last end].
Proof.
  intros how before last. induction before as [|one rest IH].
  - destruct last; reflexivity.
  - cbn [app ended]. destruct (rest ++ [last]) as [|next more] eqn:E.
    + destruct rest; discriminate E.
    + rewrite IH. reflexivity.
Qed.

(** Whatever the payout was waiting for, one event and one pass of the worker
    ask the lost question again. *)
Theorem a_lost_judgment_is_asked_again_when_something_happens :
  forall before why next,
    run [Something_happens; The_worker_passes] (Open (before ++ [Lost why]) next)
    = Open (before ++ [Lost why; Unanswered pending]) (Call Pulse).
Proof.
  intros before why next. unfold run, advance. cbn [fold_left advance_by woken]. rewrite a_later_call. reflexivity.
Qed.

(** The worker passes as often as it likes. Without an event it only reads. *)
Theorem a_pulse_asks_nothing_again :
  forall before last, fst (fst (call Pulse (before ++ [last]))) = before ++ [last].
Proof. intros before last. rewrite a_later_call. destruct last; reflexivity. Qed.

(** An event stays with the payout while the last attempt has no ending yet. So
    a call that a restart cut off is asked again by the event of that restart,
    however late the store learns that it was cut. *)
Theorem an_event_waits_for_the_ending_that_it_is_for :
  forall before slow why,
    run [Something_happens; The_worker_passes; The_last_attempt_ends (Lost why); The_worker_passes]
      (Open (before ++ [Unanswered slow]) Wait_for_an_event)
    = Open (before ++ [Lost why; Unanswered pending]) (Call Pulse).
Proof.
  intros before slow why. unfold run, advance. cbn [fold_left advance_by woken]. rewrite a_later_call.
  cbn [after_call advance_by]. rewrite ended_last, a_later_call. reflexivity.
Qed.

(** ---- None of the model slots answered ---- *)

(** One slot that did not refuse the input is enough. Whatever the others said,
    the next event asks the question again. *)
Theorem a_question_that_one_slot_did_not_refuse_is_asked_again :
  forall before slow slots why how next,
    In Failed_otherwise slots ->
    run [The_last_attempt_ends (without_an_answer slots why how); Something_happens; The_worker_passes]
      (Open (before ++ [Unanswered slow]) next)
    = Open (before ++ [Lost how; Unanswered pending]) (Call Pulse).
Proof.
  intros before slow slots why how next One. unfold run, advance. cbn [fold_left advance_by woken].
  rewrite ended_last. unfold without_an_answer. destruct (forallb _ slots) eqn:All.
  - rewrite forallb_forall in All. discriminate (All _ One).
  - rewrite a_later_call. reflexivity.
Qed.

(** When every slot refused the input, the same event closes the question with
    that reason, and nothing is asked. *)
Theorem a_question_that_every_slot_refused_is_closed :
  forall before slow slots why how next,
    (forall one, In one slots -> one = Refused_it) ->
    run [The_last_attempt_ends (without_an_answer slots why how); Something_happens; The_worker_passes]
      (Open (before ++ [Unanswered slow]) next)
    = Closed_by_a_refusal (before ++ [Refused why]) why.
Proof.
  intros before slow slots why how next Every. unfold run, advance. cbn [fold_left advance_by woken].
  rewrite ended_last. unfold without_an_answer.
  replace (forallb _ slots) with true
    by (symmetry; apply forallb_forall; intros one There; rewrite (Every one There); reflexivity).
  rewrite a_later_call. reflexivity.
Qed.

(** ---- An attempt may still answer, so nothing is asked beside it ---- *)

Definition only_the_last_may_answer (there : list standing) : Prop :=
  forall before one after, there = before ++ one :: after -> after <> [] -> exists why, one = Lost why.

Lemma only_one_is_fine : forall one, only_the_last_may_answer [one].
Proof.
  intros one before first after E More. destruct before as [|x [|y more]]; [|discriminate E|discriminate E].
  injection E as _ <-. exfalso. apply More. reflexivity.
Qed.

Lemma one_more_after_a_loss :
  forall before why last, only_the_last_may_answer (before ++ [Lost why]) ->
    only_the_last_may_answer (before ++ [Lost why; last]).
Proof.
  intros before why last H first one after E More.
  destruct (exists_last More) as [after' [z ->]].
  replace (before ++ [Lost why; last]) with ((before ++ [Lost why]) ++ [last]) in E by (rewrite <- app_assoc; reflexivity).
  rewrite app_comm_cons, app_assoc in E. apply app_inj_tail in E. destruct E as [E _].
  destruct after' as [|a more].
  - apply app_inj_tail in E. destruct E as [_ <-]. exists why. reflexivity.
  - apply (H first one (a :: more) E). discriminate.
Qed.

Lemma another_ending_changes_only_the_last :
  forall before last last', only_the_last_may_answer (before ++ [last]) -> only_the_last_may_answer (before ++ [last']).
Proof.
  intros before last last' H first one after E More.
  destruct (exists_last More) as [after' [z ->]].
  rewrite app_comm_cons, app_assoc in E. apply app_inj_tail in E. destruct E as [E _].
  apply (H first one (after' ++ [last])); [|destruct after'; discriminate].
  rewrite E, <- app_assoc. reflexivity.
Qed.

Lemma advancing_keeps_it :
  forall now what, only_the_last_may_answer (attempts now) -> only_the_last_may_answer (attempts (advance now what)).
Proof.
  intros [there next | there its | there why] what H; [|exact H|exact H].
  cbn [attempts] in H. destruct what as [| |how]; unfold advance; cbn [advance_by].
  - exact H.
  - destruct next as [why|]; [|exact H].
    destruct there as [|x xs] using rev_ind.
    + rewrite the_first_call. cbn [attempts]. apply only_one_is_fine.
    + rewrite a_later_call. destruct x as [its | its | its | its]; try exact H.
      destruct why; [|exact H]. cbn [attempts]. apply one_more_after_a_loss. exact H.
  - cbn [attempts]. destruct there as [|x xs] using rev_ind; [exact H|].
    rewrite ended_last. apply (another_ending_changes_only_the_last xs x). exact H.
Qed.

(** Only a question whose last attempt was lost is asked again. *)
Theorem nothing_is_asked_beside_an_attempt_that_may_still_answer :
  forall what next before one after,
    attempts (run what (Open [] next)) = before ++ one :: after -> after <> [] -> exists why, one = Lost why.
Proof.
  intros what next. enough (H : only_the_last_may_answer (attempts (run what (Open [] next)))) by exact H.
  assert (Start : only_the_last_may_answer (attempts (Open [] next))) by (intros [|x before] one after E; discriminate E).
  revert Start. generalize (Open [] next). unfold run. induction what as [|w ws IH]; intros now H; [exact H|].
  cbn [fold_left]. apply IH. apply advancing_keeps_it. exact H.
Qed.

(** ---- A lane that is down ---- *)

Fixpoint events (what : list happening) : nat :=
  match what with
  | [] => 0
  | Something_happens :: rest => S (events rest)
  | (The_worker_passes | The_last_attempt_ends _) :: rest => events rest
  end.

(** An event that has not been used yet. *)
Definition unused (now : question) : nat :=
  match now with
  | Open _ (Call Event) => 1
  | Open _ (Call Pulse) | Open _ Wait_for_an_event | Closed_by_an_answer _ _ | Closed_by_a_refusal _ _ => 0
  end.

(** The first asking is free, and each further one uses up an event. *)
Lemma asking_again_uses_up_an_event :
  forall now what,
    Nat.max 1 (length (attempts (advance now what))) + unused (advance now what)
    <= Nat.max 1 (length (attempts now)) + unused now + events [what].
Proof.
  intros [there next | there its | there why] what; [|unfold advance; cbn [advance_by attempts unused]; lia|unfold advance; cbn [advance_by attempts unused]; lia].
  destruct what as [| |how]; unfold advance; cbn [advance_by].
  - destruct next as [[|]|]; cbn [woken attempts unused events]; lia.
  - destruct next as [why|]; [|cbn [attempts unused events]; lia].
    destruct there as [|x xs] using rev_ind.
    + rewrite the_first_call. destruct why; cbn; lia.
    + rewrite a_later_call.
      destruct x as [its | its | its | its], why; cbn [after_call attempts unused events]; rewrite !length_app; cbn [length]; lia.
  - destruct there as [|x xs] using rev_ind; [cbn [ended attempts events]; lia|].
    rewrite ended_last. cbn [attempts events]. rewrite !length_app. cbn [length]. destruct next as [[|]|]; cbn [unused]; lia.
Qed.

(** A lane that loses every judgment is asked once for each thing that happens,
    and not once for each pass of the worker. *)
Theorem a_lane_that_is_down_is_asked_once_for_each_event :
  forall what now,
    length (attempts (run what now)) <= Nat.max 1 (length (attempts now)) + unused now + events what.
Proof.
  intros what now. enough (H : Nat.max 1 (length (attempts (run what now))) + unused (run what now)
    <= Nat.max 1 (length (attempts now)) + unused now + events what) by lia.
  revert now. unfold run. induction what as [|w ws IH]; intros now; cbn [fold_left]; [cbn [events]; lia|].
  specialize (IH (advance now w)). pose proof (asking_again_uses_up_an_event now w) as Step.
  assert (E : events (w :: ws) = events [w] + events ws) by (destruct w; cbn [events]; lia). lia.
Qed.

(** ---- The question ends ---- *)

Definition closed (now : question) : Prop :=
  match now with Open _ _ => False | Closed_by_an_answer _ _ | Closed_by_a_refusal _ _ => True end.

(** However often the judgment was lost before, and whatever the payout was
    waiting for: one event and one answer close the question, and so do one
    event and one refusal. *)
Theorem one_event_and_one_ending_close_the_question :
  forall there next how,
    (exists its, how = Answered its) \/ (exists why, how = Refused why) ->
    closed (run [Something_happens; The_worker_passes; The_last_attempt_ends how; The_worker_passes] (Open there next)).
Proof.
  intros there next how How. unfold run, advance. cbn [fold_left advance_by woken].
  destruct there as [|x xs] using rev_ind.
  - rewrite the_first_call. cbn [after_call advance_by ended].
    change [how] with (@nil standing ++ [how]). rewrite a_later_call.
    destruct How as [[its ->] | [why ->]]; exact I.
  - rewrite a_later_call. destruct x as [its | its | its | its]; try exact I; cbn [after_call advance_by].
    + replace (xs ++ [Lost its; Unanswered pending]) with ((xs ++ [Lost its]) ++ [Unanswered pending])
        by (rewrite <- app_assoc; reflexivity).
      rewrite ended_last, a_later_call. destruct How as [[got ->] | [why ->]]; exact I.
    + rewrite ended_last, a_later_call. destruct How as [[got ->] | [why ->]]; exact I.
Qed.

(** A rule with one attempt for each question reads its ending again each time.
    Once that ending is a loss, the payout is owed for ever. *)
Definition only_the_first_attempt (_ : wake) (there : list standing) : list standing * bool * standing :=
  look_up 0 (fun stands there => (there, false, stands)) there.

Example one_attempt_never_gets_past_a_loss :
  forall why what next, exists next',
    fold_left (advance_by only_the_first_attempt) (filter (fun one => match one with The_last_attempt_ends _ => false | Something_happens | The_worker_passes => true end) what)
      (Open [Lost why] next) = Open [Lost why] next'.
Proof.
  intros why what. induction what as [|w ws IH]; intros next; [exists next; reflexivity|].
  destruct w as [| |how]; cbn [filter fold_left advance_by].
  - apply IH.
  - destruct next as [reason|]; [|apply IH]. cbn. apply IH.
  - apply IH.
Qed.

End One_question.

(** A question is lost once and answered the second time. The restart that cut
    the first call is the event that asks again. *)
Example a_restart_cuts_a_call_and_asks_it_again :
  run (answer := nat) (refusal := nat) (loss := nat) (delay := unit) tt
    [Something_happens; The_worker_passes; Something_happens; The_worker_passes; The_last_attempt_ends (Lost 7);
     The_worker_passes; The_worker_passes; The_last_attempt_ends (Answered 3); The_worker_passes]
    (Open [] Wait_for_an_event)
  = Closed_by_an_answer [Lost 7; Answered 3] 3.
Proof. reflexivity. Qed.

(** A rule by which one refusal decides ends a question that another slot took
    and only answered badly. *)
Definition one_refusal_decides {answer refusal loss delay : Type}
    (slots : list slot) (why : refusal) (how : loss) : kept answer refusal loss delay :=
  if existsb (fun one => match one with Refused_it => true | Failed_otherwise => false end) slots
  then Refused why
  else Lost how.

Example one_refusal_would_end_a_question_that_another_slot_took :
  let after (rule : list slot -> nat -> nat -> kept nat nat nat unit) :=
    run tt [The_last_attempt_ends (rule [Refused_it; Failed_otherwise] 4 7); Something_happens; The_worker_passes]
      (Open [Unanswered tt] Wait_for_an_event) in
  after one_refusal_decides = Closed_by_a_refusal [Refused 4] 4
  /\ after without_an_answer = Open [Lost 7; Unanswered tt] (Call Pulse).
Proof. split; reflexivity. Qed.

(** Two attempts of one question, and the same attempt of two questions, with
    the captured fields and the numbers apart. *)
Example attempts_that_can_be_told_apart :
  map (named_by (fun n => 100 + n) [1; 2]) [0; 1; 2] = [[1; 2]; [101; 1; 2]; [102; 1; 2]]
  /\ (forall n, ~ In (100 + n) [1; 2]).
Proof. split; [reflexivity | intros n [E | [E | []]]; lia]. Qed.

(** ---- All the questions of a payout ---- *)

(** The id of an attempt names the appraiser that is asked too, and no other
    captured field does. So an appraiser finds only the attempts that it was
    given itself. *)
Theorem an_attempt_belongs_to_one_appraiser :
  forall (field id appraiser : Type) (request_id : list field -> id) (numbered : nat -> field)
      (asked_of : appraiser -> field),
    (forall left right, request_id left = request_id right -> Permutation left right) ->
    (forall m n, numbered m = numbered n -> m = n) ->
    (forall one other, asked_of one = asked_of other -> one = other) ->
    forall one other here there,
      (forall n, ~ In (numbered n) (asked_of one :: here)) -> (forall n, ~ In (numbered n) (asked_of other :: there)) ->
      ~ In (asked_of one) there ->
      forall m n,
        request_id (named_by numbered (asked_of one :: here) m) = request_id (named_by numbered (asked_of other :: there) n) ->
        one = other.
Proof.
  intros field id appraiser request_id numbered asked_of Digest Number Named one other here there Here There Apart m n Same.
  destruct (a_request_id_names_one_attempt_of_one_question _ _ request_id numbered Digest Number _ _ Here There m n Same)
    as [_ Both].
  destruct (Permutation_in _ Both (or_introl eq_refl)) as [E | I]; [symmetry; apply Named; exact E|].
  exfalso. exact (Apart I).
Qed.

(** A payout asks its questions in order, and they share one wake. What follows
    is the history of one appraiser: the others have attempts of their own. *)
Section One_payout.
Context {answer refusal loss delay : Type}.
Variable pending : delay.
Local Abbreviation standing := (kept answer refusal loss delay).

(** [asked]: the attempts of each question. *)
Inductive questioning :=
  | Asking (asked : list (list standing)) (next : next_call)
  | All_answered (asked : list (list standing))
  | One_refused (asked : list (list standing)) (why : refusal).

Definition questions (now : questioning) : list (list standing) :=
  match now with Asking asked _ | All_answered asked | One_refused asked _ => asked end.

Definition over (now : questioning) : Prop :=
  match now with Asking _ _ => False | All_answered _ | One_refused _ _ => True end.

Definition behind_an_answer (there : list standing) (later : questioning) : questioning :=
  match later with
  | Asking asked next => Asking (there :: asked) next
  | All_answered asked => All_answered (there :: asked)
  | One_refused asked why => One_refused (there :: asked) why
  end.

(** One call. It begins with the first question each time, and goes on to the
    next one only behind an answer. *)
Fixpoint go_through (why : wake) (asked : list (list standing)) : questioning :=
  match asked with
  | [] => All_answered []
  | there :: rest =>
    let '(there, again, stands) := call pending why there in
    match stands with
    | Answered _ => behind_an_answer there (go_through why rest)
    | Refused reason => One_refused (there :: rest) reason
    | Lost _ => Asking (there :: rest) (after_call why Rejected false)
    | Unanswered _ => Asking (there :: rest) (after_call why (if again then Asked_again else Nothing_new) false)
    end
  end.

(** At most one question has an attempt without an ending ([in_order]), so an
    ending may be told to all of them. *)
Definition go_on (now : questioning) (what : happening) : questioning :=
  match now with
  | All_answered _ | One_refused _ _ => now
  | Asking asked next =>
    match what with
    | Something_happens => Asking asked (woken Event next)
    | The_last_attempt_ends how => Asking (map (ended how) asked) next
    | The_worker_passes =>
      match next with
      | Wait_for_an_event => now
      | Call why => go_through why asked
      end
    end
  end.
Definition questioned (what : list happening) (now : questioning) : questioning := fold_left go_on what now.

Definition answered_last (there : list standing) : Prop := exists before its, there = before ++ [Answered its].

(** Each question before the one at hand has its answer, and nobody was asked
    the ones after it. *)
Inductive in_order : list (list standing) -> Prop :=
  | Nothing_left : in_order []
  | At_hand : forall there n, in_order (there :: repeat [] n)
  | Behind_an_answer : forall there rest, answered_last there -> in_order rest -> in_order (there :: rest).

Lemma from_the_start : forall n, in_order (repeat [] n).
Proof. intros [|n]; [apply Nothing_left | apply (At_hand [])]. Qed.

Lemma a_call_reads_an_answer :
  forall why there, answered_last there -> exists its, call pending why there = (there, false, Answered its).
Proof. intros why there [before [its ->]]. exists its. rewrite a_later_call. reflexivity. Qed.

Lemma an_answer_stays : forall (how : standing) there, answered_last there -> ended how there = there.
Proof. intros how there [before [its ->]]. rewrite ended_last. reflexivity. Qed.

Lemma nobody_asked_nothing_ends : forall (how : standing) n, map (ended how) (repeat [] n) = repeat [] n.
Proof. intros how n. induction n as [|n IH]; [reflexivity | cbn [repeat map ended]; rewrite IH; reflexivity]. Qed.

Lemma questions_behind_an_answer :
  forall there later, questions (behind_an_answer there later) = there :: questions later.
Proof. intros there [asked next | asked | asked why]; reflexivity. Qed.

Lemma going_through_keeps_the_order :
  forall why asked, in_order asked -> in_order (questions (go_through why asked)).
Proof.
  intros why asked Order. induction Order as [|there n|there rest Done Order IH].
  - apply Nothing_left.
  - cbn [go_through]. destruct there as [|x xs _] using rev_ind.
    + rewrite the_first_call. cbn [questions]. apply At_hand.
    + rewrite a_later_call. destruct x as [its | its | its | its]; [|cbn [questions]; apply At_hand| |cbn [questions]; apply At_hand].
      * rewrite questions_behind_an_answer. apply Behind_an_answer; [exists xs, its; reflexivity|].
        destruct n as [|n]; cbn [repeat go_through]; [apply Nothing_left|].
        rewrite the_first_call. cbn [questions]. apply At_hand.
      * destruct why; cbn [questions]; apply At_hand.
  - cbn [go_through]. destruct (a_call_reads_an_answer why there Done) as [its ->].
    rewrite questions_behind_an_answer. apply Behind_an_answer; [exact Done | exact IH].
Qed.

Lemma an_ending_keeps_the_order : forall (how : standing) asked, in_order asked -> in_order (map (ended how) asked).
Proof.
  intros how asked Order. induction Order as [|there n|there rest Done Order IH]; cbn [map].
  - apply Nothing_left.
  - rewrite nobody_asked_nothing_ends. apply At_hand.
  - rewrite (an_answer_stays how there Done). apply Behind_an_answer; [exact Done | exact IH].
Qed.

Lemma every_history_keeps_the_order :
  forall what now, in_order (questions now) -> in_order (questions (questioned what now)).
Proof.
  intros what. unfold questioned. induction what as [|w ws IH]; intros now Order; [exact Order|].
  cbn [fold_left]. apply IH. destruct now as [asked next | asked | asked why]; [|exact Order|exact Order].
  cbn [questions] in Order. destruct w as [| |how]; cbn [go_on].
  - exact Order.
  - destruct next as [why|]; [apply going_through_keeps_the_order; exact Order | exact Order].
  - cbn [questions]. apply an_ending_keeps_the_order. exact Order.
Qed.

(** [going k why asked]: [k] more answers are enough, and no question has to
    wait for another event. *)
Inductive going (k : nat) (why : wake) : list (list standing) -> Prop :=
  | Nothing_to_ask : going k why []
  | One_to_answer : forall there n, S n <= k ->
      (why = Event \/ (forall before how, there <> before ++ [Lost how])) -> going k why (there :: repeat [] n)
  | One_answered : forall there rest, answered_last there -> going k why rest -> going k why (there :: rest).

Definition ready (k : nat) (now : questioning) : Prop :=
  match now with
  | Asking asked (Call why) => going k why asked
  | Asking _ Wait_for_an_event => False
  | All_answered _ | One_refused _ _ => True
  end.

Lemma the_ones_after_it : forall k why n, n <= k -> going k why (repeat [] n).
Proof.
  intros k why [|n] Enough; [apply Nothing_to_ask|]. apply (One_to_answer k why []); [exact Enough|].
  right. intros [|x before] how E; discriminate E.
Qed.

Lemma ready_behind_an_answer :
  forall k there later, answered_last there -> ready k later -> ready k (behind_an_answer there later).
Proof.
  intros k there [asked [why|] | asked | asked why] Done Ready; try exact I; [|exact Ready].
  cbn [behind_an_answer ready] in *. apply One_answered; [exact Done | exact Ready].
Qed.

Lemma an_ending_behind_an_answer :
  forall how there later, answered_last there ->
    go_on (behind_an_answer there later) (The_last_attempt_ends how)
    = behind_an_answer there (go_on later (The_last_attempt_ends how)).
Proof.
  intros how there [asked next | asked | asked why] Done; try reflexivity.
  cbn [behind_an_answer go_on map]. rewrite (an_answer_stays how there Done). reflexivity.
Qed.

Lemma one_call_and_one_answer :
  forall k why asked its, going (S k) why asked ->
    ready k (go_on (go_through why asked) (The_last_attempt_ends (Answered its))).
Proof.
  intros k why asked its Going. induction Going as [|there n Enough Free|there rest Done Going IH].
  - exact I.
  - cbn [go_through]. destruct there as [|x xs _] using rev_ind.
    + rewrite the_first_call. cbn [after_call go_on map ended ready]. rewrite nobody_asked_nothing_ends.
      apply One_answered; [exists [], its; reflexivity | apply the_ones_after_it; lia].
    + rewrite a_later_call. destruct x as [old | old | old | old].
      * rewrite an_ending_behind_an_answer by (exists xs, old; reflexivity).
        apply ready_behind_an_answer; [exists xs, old; reflexivity|].
        destruct n as [|n]; cbn [repeat go_through]; [exact I|].
        rewrite the_first_call. cbn [after_call go_on map ended ready]. rewrite nobody_asked_nothing_ends.
        apply One_answered; [exists [], its; reflexivity | apply the_ones_after_it; lia].
      * exact I.
      * destruct Free as [-> | Free]; [|exfalso; exact (Free xs old eq_refl)].
        cbn [after_call go_on map ready]. rewrite nobody_asked_nothing_ends.
        replace (xs ++ [Lost old; Unanswered pending]) with ((xs ++ [Lost old]) ++ [Unanswered pending])
          by (rewrite <- app_assoc; reflexivity).
        rewrite ended_last. apply One_answered; [exists (xs ++ [Lost old]), its; reflexivity | apply the_ones_after_it; lia].
      * cbn [after_call go_on map ready]. rewrite nobody_asked_nothing_ends, ended_last.
        apply One_answered; [exists xs, its; reflexivity | apply the_ones_after_it; lia].
  - cbn [go_through]. destruct (a_call_reads_an_answer why there Done) as [old ->].
    rewrite (an_ending_behind_an_answer _ _ _ Done). apply ready_behind_an_answer; [exact Done | exact IH].
Qed.

Lemma the_last_call : forall why asked, going 0 why asked -> over (go_through why asked).
Proof.
  intros why asked Going. induction Going as [|there n Enough Free|there rest Done Going IH]; [exact I | lia|].
  cbn [go_through]. destruct (a_call_reads_an_answer why there Done) as [old ->].
  destruct (go_through why rest); exact IH.
Qed.

Lemma more_answers_do_no_harm : forall k m why asked, k <= m -> going k why asked -> going m why asked.
Proof.
  intros k m why asked More Going. induction Going as [|there n Enough Free|there rest Done Going IH].
  - apply Nothing_to_ask.
  - apply One_to_answer; [lia | exact Free].
  - apply One_answered; [exact Done | exact IH].
Qed.

Lemma an_event_lets_every_question_go_on : forall asked, in_order asked -> going (length asked) Event asked.
Proof.
  intros asked Order. induction Order as [|there n|there rest Done Order IH]; cbn [length].
  - apply Nothing_to_ask.
  - apply One_to_answer; [rewrite repeat_length; lia | left; reflexivity].
  - apply One_answered; [exact Done|]. apply (more_answers_do_no_harm (length rest)); [lia | exact IH].
Qed.

Lemma an_answer_for_each_ends_it :
  forall (answers : list answer) now, ready (length answers) now ->
    over (questioned (flat_map (fun its => [The_worker_passes; The_last_attempt_ends (Answered its)]) answers
      ++ [The_worker_passes]) now).
Proof.
  unfold questioned. intros answers. induction answers as [|its answers IH]; intros now Ready.
  - cbn [flat_map app fold_left]. destruct now as [asked [why|] | asked | asked why]; [|destruct Ready|exact I|exact I].
    apply the_last_call. exact Ready.
  - cbn [flat_map app fold_left]. apply IH.
    destruct now as [asked [why|] | asked | asked why]; [|destruct Ready|exact I|exact I].
    apply one_call_and_one_answer. exact Ready.
Qed.

Lemma what_is_over_stays : forall what now, over now -> questioned what now = now.
Proof.
  intros what now Over. unfold questioned. induction what as [|w ws IH]; [reflexivity|]. cbn [fold_left].
  destruct now as [asked next | asked | asked why]; [destruct Over | exact IH | exact IH].
Qed.

Lemma no_question_is_dropped :
  forall what now, length (questions (questioned what now)) = length (questions now).
Proof.
  unfold questioned. intros what. induction what as [|w ws IH]; intros now; [reflexivity|]. cbn [fold_left]. rewrite IH.
  destruct now as [asked next | asked | asked why]; [|reflexivity|reflexivity].
  destruct w as [| |how]; cbn [go_on questions]; [reflexivity | | apply length_map].
  destruct next as [why|]; [|reflexivity]. induction asked as [|there rest Rest]; [reflexivity|].
  cbn [go_through]. destruct (call pending why there) as [[there' again] stands].
  destruct stands; try reflexivity. rewrite questions_behind_an_answer. cbn [length]. rewrite Rest. reflexivity.
Qed.

(** Whatever happened to these questions before: after one event the payout needs
    an answer for each of them, and no other event. An appraiser that takes over
    was not asked anything yet, and its start is an event. *)
Theorem one_event_and_an_answer_for_each_question_end_a_payout :
  forall what next (answers : list answer),
    over (questioned
      (Something_happens :: flat_map (fun its => [The_worker_passes; The_last_attempt_ends (Answered its)]) answers
        ++ [The_worker_passes])
      (questioned what (Asking (repeat [] (length answers)) next))).
Proof.
  intros what next answers.
  pose proof (every_history_keeps_the_order what (Asking (repeat [] (length answers)) next)
    (from_the_start (length answers))) as Order.
  pose proof (no_question_is_dropped what (Asking (repeat [] (length answers)) next)) as Size.
  cbn [questions] in Size. rewrite repeat_length in Size.
  destruct (questioned what (Asking (repeat [] (length answers)) next)) as [asked after | asked | asked why].
  - change (over (questioned (flat_map (fun its => [The_worker_passes; The_last_attempt_ends (Answered its)]) answers
      ++ [The_worker_passes]) (Asking asked (Call Event)))).
    apply an_answer_for_each_ends_it. cbn [ready questions] in *. rewrite <- Size.
    apply an_event_lets_every_question_go_on. exact Order.
  - rewrite what_is_over_stays; exact I.
  - rewrite what_is_over_stays; exact I.
Qed.

(** ---- A payout whose lane is down ---- *)

(** How often its questions were asked. One that nobody was asked yet counts as
    asked once: its first asking is free. *)
Definition askings (asked : list (list standing)) : nat :=
  list_sum (map (fun there => Nat.max 1 (length there)) asked).
Definition kept_event (next : next_call) : nat :=
  match next with Call Event => 1 | Call Pulse | Wait_for_an_event => 0 end.
Definition event_of (now : questioning) : nat :=
  match now with Asking _ next => kept_event next | All_answered _ | One_refused _ _ => 0 end.

Lemma one_more_question : forall there rest, askings (there :: rest) = Nat.max 1 (length there) + askings rest.
Proof. reflexivity. Qed.

Lemma nobody_asked_counts_once : forall n, askings (repeat [] n) = n.
Proof.
  intros n. induction n as [|n IH]; [reflexivity|]. cbn [repeat]. rewrite one_more_question, IH. reflexivity.
Qed.

Lemma one_call_asks_again_at_most_once :
  forall why asked,
    askings (questions (go_through why asked)) + event_of (go_through why asked)
    <= askings asked + kept_event (Call why).
Proof.
  intros why asked. induction asked as [|there rest IH]; [cbn; lia|].
  cbn [go_through]. destruct there as [|x xs _] using rev_ind.
  - rewrite the_first_call. cbn [after_call questions event_of]. rewrite !one_more_question. cbn [length]. lia.
  - rewrite a_later_call. destruct x as [its | its | its | its].
    + rewrite questions_behind_an_answer.
      replace (event_of (behind_an_answer (xs ++ [Answered its]) (go_through why rest)))
        with (event_of (go_through why rest)) by (destruct (go_through why rest); reflexivity).
      rewrite !one_more_question. lia.
    + cbn [questions event_of]. lia.
    + destruct why; cbn [after_call questions event_of kept_event]; rewrite !one_more_question, ?length_app;
        cbn [length]; lia.
    + cbn [after_call questions event_of]. lia.
Qed.

Lemma an_ending_asks_nothing : forall (how : standing) asked, askings (map (ended how) asked) = askings asked.
Proof.
  intros how asked. unfold askings. rewrite map_map. f_equal. apply map_ext. intros there.
  destruct there as [|x xs _] using rev_ind; [reflexivity|]. rewrite ended_last, !length_app. reflexivity.
Qed.

(** A lane that loses every judgment is asked each question at most once, and one
    of them again for each thing that happens. It does not matter how often the
    worker passes. *)
Theorem a_payout_asks_again_once_for_each_event :
  forall what next n,
    askings (questions (questioned what (Asking (repeat [] n) next))) <= n + kept_event next + events what.
Proof.
  intros what next n.
  enough (H : forall now, askings (questions (questioned what now)) + event_of (questioned what now)
      <= askings (questions now) + event_of now + events what).
  { specialize (H (Asking (repeat [] n) next)). cbn [questions event_of] in H.
    rewrite nobody_asked_counts_once in H. lia. }
  unfold questioned. induction what as [|w ws IH]; intros now; cbn [fold_left]; [cbn [events]; lia|].
  specialize (IH (go_on now w)).
  enough (Step : askings (questions (go_on now w)) + event_of (go_on now w)
      <= askings (questions now) + event_of now + events [w]).
  { assert (E : events (w :: ws) = events [w] + events ws) by (destruct w; cbn [events]; lia). lia. }
  destruct now as [asked after | asked | asked why]; [|cbn [go_on questions event_of]; lia|cbn [go_on questions event_of]; lia].
  destruct w as [| |how]; cbn [go_on].
  - destruct after as [[|]|]; cbn [woken questions event_of kept_event events]; lia.
  - destruct after as [why|]; [|cbn [questions event_of events]; lia].
    pose proof (one_call_asks_again_at_most_once why asked). cbn [questions event_of events] in *. lia.
  - cbn [questions event_of events]. rewrite an_ending_asks_nothing. lia.
Qed.

End One_payout.

(** An id that does not name the appraiser. The new one finds the attempts of the
    old one, and nobody can tell it how they ended. One event asks one question
    again, and the payout waits for another event at the next one. *)
Example attempts_of_another_appraiser_cost_an_event_each :
  questioned (answer := nat) (refusal := nat) (loss := nat) (delay := unit) tt
    [Something_happens; The_worker_passes; The_last_attempt_ends (Answered 3); The_worker_passes; The_worker_passes]
    (Asking [[Lost 7]; [Lost 7]] Wait_for_an_event)
  = Asking [[Lost 7; Answered 3]; [Lost 7]] Wait_for_an_event.
Proof. reflexivity. Qed.

(** ---- What the ledger says about one Goal ---- *)

(** The rows of one Goal that move its payout. [Owed]: a confirmed run earned
    one. [Ended]: the payout of that run was paid, or it had nobody to go to.
    [Given_up]: it can never be judged, and the row says why. *)
Inductive row (owed name reason : Type) :=
  | Owed (it : owed)
  | Ended (which : name)
  | Given_up (which : name) (why : reason).
Arguments Owed {owed name reason}. Arguments Ended {owed name reason}. Arguments Given_up {owed name reason}.

(** How the payout of the Goal stands. [Failed]: the last run that earned one
    was given up. Another run can earn one again. *)
Inductive payout (owed reason : Type) :=
  | No_obligation
  | Waiting (it : owed)
  | Failed (it : owed) (why : reason)
  | Settled.
Arguments No_obligation {owed reason}. Arguments Waiting {owed reason}.
Arguments Failed {owed reason}. Arguments Settled {owed reason}.

Section One_goal.
Context {owed name reason : Type}.
(** The run that earned a payout, and whether two names are of one run. *)
Variable name_of : owed -> name.
Variable same : name -> name -> bool.
Local Abbreviation rows := (list (row owed name reason)).

Fixpoint settled (there : rows) : bool :=
  match there with
  | [] => false
  | Ended _ :: _ => true
  | (Owed _ | Given_up _ _) :: rest => settled rest
  end.

Fixpoint last_owed (there : rows) : option owed :=
  match there with
  | [] => None
  | Owed it :: rest => match last_owed rest with Some later => Some later | None => Some it end
  | (Ended _ | Given_up _ _) :: rest => last_owed rest
  end.

Fixpoint failure (which : name) (there : rows) : option reason :=
  match there with
  | [] => None
  | Given_up other why :: rest => if same other which then Some why else failure which rest
  | (Owed _ | Ended _) :: rest => failure which rest
  end.

Definition stands (there : rows) : payout owed reason :=
  if settled there then Settled
  else match last_owed there with
       | None => No_obligation
       | Some it => match failure (name_of it) there with Some why => Failed it why | None => Waiting it end
       end.

(** Whether a payout may be owed for the run [which]. *)
Definition may_owe (there : rows) (which : name) : bool :=
  match stands there with
  | No_obligation | Failed _ _ => match failure which there with Some _ => false | None => true end
  | Waiting _ | Settled => false
  end.

(** The open payout that an [Ended] or a [Given_up] row of [which] closes. *)
Definition closes (there : rows) (which : name) : option owed :=
  match stands there with
  | Waiting it => if same (name_of it) which then Some it else None
  | No_obligation | Failed _ _ | Settled => None
  end.

(** A ledger to which each row was added when these two allowed it. *)
Inductive written : rows -> Prop :=
  | Nothing_yet : written []
  | One_owed : forall there it, written there -> may_owe there (name_of it) = true -> written (there ++ [Owed it])
  | One_ended : forall there which it, written there -> closes there which = Some it -> written (there ++ [Ended which])
  | One_given_up : forall there which why it,
      written there -> closes there which = Some it -> written (there ++ [Given_up which why]).

Fixpoint earned (there : rows) : list name :=
  match there with
  | [] => []
  | Owed it :: rest => name_of it :: earned rest
  | (Ended _ | Given_up _ _) :: rest => earned rest
  end.

Fixpoint answered (there : rows) : list name :=
  match there with
  | [] => []
  | (Ended which | Given_up which _) :: rest => which :: answered rest
  | Owed _ :: rest => answered rest
  end.

Definition still_open (there : rows) : list name :=
  match stands there with Waiting it => [name_of it] | No_obligation | Failed _ _ | Settled => [] end.

Lemma settled_app : forall there more, settled (there ++ more) = (settled there || settled more)%bool.
Proof. intros there more. induction there as [|[it|which|which why] rest IH]; cbn [app settled orb]; auto. Qed.

Lemma last_owed_one_more :
  forall there one,
    last_owed (there ++ [one]) = match one with Owed it => Some it | Ended _ | Given_up _ _ => last_owed there end.
Proof.
  intros there one. induction there as [|[it|which|which why] rest IH]; cbn [app last_owed].
  - destruct one; reflexivity.
  - rewrite IH. destruct one; reflexivity.
  - exact IH.
  - exact IH.
Qed.

Lemma failure_app :
  forall which there more,
    failure which (there ++ more) = match failure which there with Some why => Some why | None => failure which more end.
Proof.
  intros which there more. induction there as [|[it|other|other why] rest IH]; cbn [app failure]; auto.
  destruct (same other which); auto.
Qed.

Lemma earned_app : forall there more, earned (there ++ more) = earned there ++ earned more.
Proof. intros there more. induction there as [|[it|which|which why] rest IH]; cbn [app earned]; congruence. Qed.

Lemma answered_app : forall there more, answered (there ++ more) = answered there ++ answered more.
Proof. intros there more. induction there as [|[it|which|which why] rest IH]; cbn [app answered]; congruence. Qed.

(** Two runs have one name only when they are the same run. *)
Hypothesis Names : forall a b, same a b = true <-> a = b.

Lemma same_itself : forall which, same which which = true.
Proof. intros which. apply Names. reflexivity. Qed.

Lemma an_open_payout :
  forall there it, stands there = Waiting it <->
    settled there = false /\ last_owed there = Some it /\ failure (name_of it) there = None.
Proof.
  intros there it. unfold stands. split.
  - destruct (settled there); [discriminate|]. destruct (last_owed there) as [last|]; [|discriminate].
    destruct (failure (name_of last) there) eqn:F; [discriminate|]. intros E. injection E as ->. auto.
  - intros [-> [-> ->]]. reflexivity.
Qed.

Lemma what_a_row_closes :
  forall there which it, closes there which = Some it -> stands there = Waiting it /\ name_of it = which.
Proof.
  intros there which it. unfold closes. destruct (stands there) as [|open| |]; try discriminate.
  destruct (same (name_of open) which) eqn:S; [|discriminate]. intros E. injection E as ->.
  split; [reflexivity | apply Names; exact S].
Qed.

(** A run that can never be judged ends its payout, and the ledger says why. The
    payout does not stay open. *)
Theorem a_payout_that_is_given_up_fails_with_its_reason :
  forall there it why, stands there = Waiting it -> stands (there ++ [Given_up (name_of it) why]) = Failed it why.
Proof.
  intros there it why Open. apply an_open_payout in Open. destruct Open as [S [L F]].
  unfold stands. rewrite settled_app, S, last_owed_one_more, L, failure_app, F. cbn [settled orb failure].
  rewrite same_itself. reflexivity.
Qed.

Lemma an_ending_settles : forall there which, stands (there ++ [Ended which]) = Settled.
Proof. intros there which. unfold stands. rewrite settled_app. cbn [settled]. rewrite Bool.orb_true_r. reflexivity. Qed.

Lemma an_obligation_opens :
  forall there it, may_owe there (name_of it) = true -> stands (there ++ [Owed it]) = Waiting it.
Proof.
  intros there it May. apply an_open_payout. rewrite settled_app, last_owed_one_more, failure_app.
  unfold may_owe in May. destruct (failure (name_of it) there) as [why|]; [destruct (stands there); discriminate May|].
  unfold stands in May. destruct (settled there); [discriminate May|]. repeat split.
Qed.

(** Every payout that was ever owed is answered by one row that names it, or it
    is the one that is still open. The rows answer them in the order in which
    they were owed. So none is dropped, none is answered twice, and nothing is
    paid that was not owed. *)
Theorem every_payout_is_answered_once_or_still_open :
  forall there, written there -> earned there = answered there ++ still_open there.
Proof.
  intros there W. induction W as [|there it W IH May|there which it W IH Closes|there which why it W IH Closes].
  - reflexivity.
  - unfold still_open. rewrite (an_obligation_opens there it May), earned_app, answered_app, IH.
    cbn [earned answered]. rewrite app_nil_r. unfold may_owe in May. unfold still_open.
    destruct (stands there); try discriminate May; rewrite app_nil_r; reflexivity.
  - destruct (what_a_row_closes there which it Closes) as [Open <-].
    unfold still_open. rewrite an_ending_settles, earned_app, answered_app, IH. unfold still_open. rewrite Open.
    cbn [earned answered]. rewrite !app_nil_r. reflexivity.
  - destruct (what_a_row_closes there which it Closes) as [Open <-].
    unfold still_open. rewrite (a_payout_that_is_given_up_fails_with_its_reason there it why Open), earned_app, answered_app, IH.
    unfold still_open. rewrite Open. cbn [earned answered]. rewrite !app_nil_r. reflexivity.
Qed.

(** What the ledger allows next. *)
Lemma the_next_row :
  forall there one, written (there ++ [one]) ->
    match one with
    | Owed it => may_owe there (name_of it) = true
    | Ended which | Given_up which _ => exists it, closes there which = Some it
    end.
Proof.
  intros there one W. inversion W as [E|before it Before May E|before which it Before Closes E|before which why it Before Closes E].
  - destruct there; discriminate E.
  - apply app_inj_tail in E. destruct E as [<- <-]. exact May.
  - apply app_inj_tail in E. destruct E as [<- <-]. exists it. exact Closes.
  - apply app_inj_tail in E. destruct E as [<- <-]. exists it. exact Closes.
Qed.

(** A Goal is paid once. After that its ledger takes no payout of this Goal any
    more, whatever else happens to the Goal. *)
Theorem nothing_is_owed_or_paid_after_a_payout_ended :
  forall there which after, written (there ++ Ended which :: after) -> after = [].
Proof.
  intros there which after W. destruct after as [|one more] using rev_ind; [reflexivity|]. exfalso.
  replace (there ++ Ended which :: more ++ [one]) with ((there ++ Ended which :: more) ++ [one]) in W
    by (rewrite <- app_assoc; reflexivity).
  apply the_next_row in W.
  assert (S : stands (there ++ Ended which :: more) = Settled)
    by (unfold stands; rewrite settled_app; cbn [settled]; rewrite Bool.orb_true_r; reflexivity).
  destruct one as [it|other|other why].
  - unfold may_owe in W. rewrite S in W. discriminate W.
  - destruct W as [it Closes]. unfold closes in Closes. rewrite S in Closes. discriminate Closes.
  - destruct W as [it Closes]. unfold closes in Closes. rewrite S in Closes. discriminate Closes.
Qed.

(** Confirming the same run once more does not bring its payout back. *)
Theorem a_run_that_was_given_up_is_not_owed_again :
  forall there which why after it, written (there ++ Given_up which why :: after ++ [Owed it]) -> name_of it <> which.
Proof.
  intros there which why after it W Same.
  replace (there ++ Given_up which why :: after ++ [Owed it]) with ((there ++ Given_up which why :: after) ++ [Owed it]) in W
    by (rewrite <- app_assoc; reflexivity).
  apply the_next_row in W. unfold may_owe in W. rewrite Same in W.
  assert (F : exists reason, failure which (there ++ Given_up which why :: after) = Some reason).
  { rewrite failure_app. destruct (failure which there) as [first|]; [exists first; reflexivity|].
    cbn [failure]. rewrite same_itself. exists why. reflexivity. }
  destruct F as [first F]. rewrite F in W. destruct (stands (there ++ Given_up which why :: after)); discriminate W.
Qed.

End One_goal.

(** The first run of a Goal is refused, a corrected one earns the payout again
    and is paid. Each step is one that the ledger allows. *)
Example a_corrected_run_is_paid_after_a_refusal :
  let name (it : nat) := it in
  let refused := [Owed 1; Given_up 1 7] in
  stands name Nat.eqb refused = Failed 1 7
  /\ may_owe name Nat.eqb refused 1 = false
  /\ may_owe name Nat.eqb refused 2 = true
  /\ closes name Nat.eqb (refused ++ [Owed 2]) 1 = None
  /\ closes name Nat.eqb (refused ++ [Owed 2]) 2 = Some 2
  /\ stands name Nat.eqb (refused ++ [Owed 2; Ended 2]) = Settled
  /\ written name Nat.eqb (refused ++ [Owed 2; Ended 2]).
Proof.
  repeat split; try reflexivity.
  apply (One_ended _ _ [Owed 1; Given_up 1 7; Owed 2] 2 2); [|reflexivity].
  apply (One_owed _ _ [Owed 1; Given_up 1 7] 2); [|reflexivity].
  apply (One_given_up _ _ [Owed 1] 1 7 1); [|reflexivity].
  apply (One_owed _ _ [] 1); [apply Nothing_yet | reflexivity].
Qed.

(** A ledger that takes an [Owed] row without asking [may_owe] can lose a payout.
    The second one takes the place of the open first one. Then no row answers the
    first, and it is not open either. *)
Example a_payout_owed_beside_an_open_one_is_never_answered :
  let name (it : nat) := it in
  let there : list (row nat nat nat) := [Owed 1; Owed 2; Ended 2] in
  may_owe name Nat.eqb (firstn 1 there) 2 = false
  /\ earned name there = [1; 2]
  /\ answered there = [2]
  /\ still_open name Nat.eqb there = [].
Proof. repeat split; reflexivity. Qed.

(** ---- What a payout pays ---- *)

(** Amounts are whole milli-candle and a deduction is told in thousandths. The
    numbers are exact: none of them wraps, however large it gets. *)
Section One_payment.
Local Open Scope Z_scope.

Definition thousand : Z := 1000.

(** How much of a share is paid: [rate] thousandths less for every hour after
    the due date, and never less than [floor]. *)
Definition deduction_coefficient (rate floor hours : Z) : Z := Z.max floor (thousand - rate * hours).

Inductive rounding := Floor | Ceil.

Definition deduct (how : rounding) (coefficient share : Z) : Z :=
  let exact := share * coefficient in
  match how with
  | Floor => exact / thousand
  | Ceil => if exact mod thousand =? 0 then exact / thousand else exact / thousand + 1
  end.

(** Every share is rounded down first. What is left goes out as one
    milli-candle each to the largest remainders, or to nobody. *)
Inductive share_rounding := Largest_remainder | Down.

Fixpoint sum (values : list Z) : Z :=
  match values with
  | [] => 0
  | value :: rest => value + sum rest
  end.

Context {name : Type}.
Variable same : name -> name -> bool.
(** Which of two names with equal remainders is served first. *)
Variable ahead : name -> name -> bool.
Local Abbreviation per_name := (list (name * Z)).

Definition total_of (there : per_name) : Z := sum (map snd there).

Definition each (change : Z -> Z) (there : per_name) : per_name :=
  map (fun '(who, value) => (who, change value)) there.

Definition served_first (one other : name * Z) : bool :=
  match snd one ?= snd other with
  | Gt => true
  | Eq => ahead (fst one) (fst other)
  | Lt => false
  end.

Fixpoint enter (one : name * Z) (line : per_name) : per_name :=
  match line with
  | [] => [one]
  | other :: rest => if served_first other one then other :: enter one rest else one :: line
  end.

(** The largest remainder comes first. *)
Fixpoint line_up (there : per_name) : per_name :=
  match there with
  | [] => []
  | one :: rest => enter one (line_up rest)
  end.

(** The first [left] names of a line. *)
Fixpoint serve (left : Z) (line : per_name) : list name :=
  match line with
  | [] => []
  | (who, _) :: rest => if 0 <? left then who :: serve (left - 1) rest else []
  end.

Definition one_more (served : list name) (shares : per_name) : per_name :=
  map (fun '(who, share) => (who, if existsb (same who) served then share + 1 else share)) shares.

(** The share of every name, in the order of [weights]. *)
Definition split (rule : share_rounding) (total : Z) (weights : per_name) : per_name :=
  let all := total_of weights in
  let rounded_down := each (fun weight => total * weight / all) weights in
  match rule with
  | Down => rounded_down
  | Largest_remainder =>
    let line := line_up (each (fun weight => (total * weight) mod all) weights) in
    one_more (serve (total - total_of rounded_down) line) rounded_down
  end.

(** ---- What the ledger keeps of a payment ---- *)

Record allocation := { keeper : name; weight : Z; share : Z; amount : Z }.

Record receipt := {
  share_rule : share_rounding;
  deduction_floor : Z;
  coefficient : Z;
  total : Z;
  unallocated : Z;
  allocations : list allocation
}.

Inductive flaw :=
  | Coefficient_outside_its_range
  | Unallocated_outside_the_total
  | Unallocated_after_a_full_split
  | Share_below_zero
  | Amount_outside_its_share
  | Share_without_a_weight
  | Shares_do_not_add_up.

Definition within (low high value : Z) : bool := ((low <=? value) && (value <=? high))%bool.

Definition allocation_flaw (one : allocation) : option flaw :=
  if share one <? 0 then Some Share_below_zero
  else if within 0 (share one) (amount one) then
    if ((weight one =? 0) && negb (share one =? 0))%bool then Some Share_without_a_weight else None
  else Some Amount_outside_its_share.

Fixpoint first_flaw (there : list allocation) : option flaw :=
  match there with
  | [] => None
  | one :: rest => match allocation_flaw one with Some found => Some found | None => first_flaw rest end
  end.

(** What is wrong with a receipt, told from its own numbers. Nothing is split or
    deducted again here. *)
Definition receipt_flaw (paper : receipt) : option flaw :=
  if within (deduction_floor paper) thousand (coefficient paper) then
    if within 0 (total paper) (unallocated paper) then
      if match share_rule paper with Largest_remainder => unallocated paper =? 0 | Down => true end then
        match first_flaw (allocations paper) with
        | Some found => Some found
        | None =>
          if sum (map share (allocations paper)) =? total paper - unallocated paper then None
          else Some Shares_do_not_add_up
        end
      else Some Unallocated_after_a_full_split
    else Some Unallocated_outside_the_total
  else Some Coefficient_outside_its_range.

(** A receipt that has no flaw accounts for its whole total: what is credited,
    what a delay withholds and what nobody gets add up to it, and none of the
    three is a debt. *)
Theorem a_receipt_without_a_flaw_adds_up :
  forall paper, receipt_flaw paper = None ->
    sum (map amount (allocations paper)) + sum (map (fun one => share one - amount one) (allocations paper))
      + unallocated paper = total paper
    /\ Forall (fun one => 0 <= amount one <= share one) (allocations paper)
    /\ 0 <= unallocated paper
    /\ (share_rule paper = Largest_remainder -> unallocated paper = 0).
Proof.
  intros paper Fine. unfold receipt_flaw in Fine.
  destruct (within (deduction_floor paper) thousand (coefficient paper)); [|discriminate Fine].
  destruct (within 0 (total paper) (unallocated paper)) eqn:Rest; [|discriminate Fine].
  destruct (match share_rule paper with Largest_remainder => unallocated paper =? 0 | Down => true end) eqn:Rule;
    [|discriminate Fine].
  destruct (first_flaw (allocations paper)) eqn:Every; [discriminate Fine|].
  destruct (sum (map share (allocations paper)) =? total paper - unallocated paper) eqn:Adds; [|discriminate Fine].
  unfold within in Rest. apply Bool.andb_true_iff in Rest. destruct Rest as [Low _]. apply Z.leb_le in Low.
  apply Z.eqb_eq in Adds.
  assert (Parts : forall there,
    sum (map amount there) + sum (map (fun one => share one - amount one) there) = sum (map share there)).
  { induction there as [|one rest IH]; cbn [map sum]; lia. }
  repeat split.
  - rewrite Parts. lia.
  - clear Adds. induction (allocations paper) as [|one rest IH]; [constructor|]. cbn [first_flaw] in Every.
    destruct (allocation_flaw one) eqn:One; [discriminate Every|]. constructor; [|apply IH; exact Every].
    unfold allocation_flaw in One. destruct (share one <? 0); [discriminate One|].
    destruct (within 0 (share one) (amount one)) eqn:In_share; [|discriminate One].
    unfold within in In_share. apply Bool.andb_true_iff in In_share. rewrite !Z.leb_le in In_share. exact In_share.
  - exact Low.
  - intros Full. rewrite Full in Rule. apply Z.eqb_eq. exact Rule.
Qed.

(** ---- A split hands out the total ---- *)

(** What a total can be split by: each name once, no weight below zero and one
    above it. *)
Definition fit_to_split (weights : per_name) : Prop :=
  NoDup (map fst weights) /\ Forall (fun one => 0 <= snd one) weights /\ 0 < total_of weights.

Hypothesis Names : forall a b, same a b = true <-> a = b.

Lemma is_named : forall who names, existsb (same who) names = true <-> In who names.
Proof.
  intros who names. rewrite existsb_exists. split.
  - intros [other [There Same]]. apply Names in Same. subst other. exact There.
  - intros There. exists who. split; [exact There | apply Names; reflexivity].
Qed.

Lemma names_of_each : forall change there, map fst (each change there) = map fst there.
Proof. intros change there. induction there as [|[who value] rest IH]; cbn; [reflexivity | f_equal; exact IH]. Qed.

Lemma one_value_for_a_name :
  forall (there : per_name) who one other,
    NoDup (map fst there) -> In (who, one) there -> In (who, other) there -> one = other.
Proof.
  intros there who one other. induction there as [|[first value] rest IH]; intros Once One Other; [destruct One|].
  cbn [map fst] in Once. apply NoDup_cons_iff in Once. destruct Once as [New Once].
  destruct One as [One | One], Other as [Other | Other].
  - congruence.
  - injection One as -> _. exfalso. apply New. apply (in_map fst) in Other. exact Other.
  - injection Other as -> _. exfalso. apply New. apply (in_map fst) in One. exact One.
  - apply IH; assumption.
Qed.

Lemma total_of_a_reordering : forall here there : per_name, Permutation here there -> total_of here = total_of there.
Proof.
  intros here there Moved. unfold total_of.
  induction Moved as [|one here there Moved IH|one other rest|here between there _ First _ Second]; cbn [map sum]; lia.
Qed.

(** Rounding every share down loses exactly the remainders. *)
Lemma rounding_down_loses_the_remainders :
  forall total all weights, all <> 0 ->
    all * total_of (each (fun weight => total * weight / all) weights)
      + total_of (each (fun weight => (total * weight) mod all) weights) = total * total_of weights.
Proof.
  intros whole all weights Some_weight. unfold total_of, each.
  induction weights as [|[who value] rest IH]; cbn [map snd sum]; [lia|].
  pose proof (Z.div_mod (whole * value) all Some_weight) as Parts. nia.
Qed.

Lemma entering_reorders : forall one line, Permutation (enter one line) (one :: line).
Proof.
  intros one line. induction line as [|other rest IH]; cbn [enter]; [reflexivity|].
  destruct (served_first other one); [|reflexivity]. rewrite IH. apply perm_swap.
Qed.

Lemma lining_up_reorders : forall there, Permutation (line_up there) there.
Proof.
  intros there. induction there as [|one rest IH]; cbn [line_up]; [reflexivity|].
  rewrite entering_reorders, IH. reflexivity.
Qed.

Local Abbreviation falling := (StronglySorted (fun one other : name * Z => snd other <= snd one)).

Lemma entering_keeps_the_order : forall one line, falling line -> falling (enter one line).
Proof.
  intros one line. induction line as [|other rest IH]; intros Order; cbn [enter]; [repeat constructor|].
  apply StronglySorted_inv in Order. destruct Order as [Order Below].
  destruct (served_first other one) eqn:First.
  - constructor; [apply IH; exact Order|]. rewrite entering_reorders. constructor; [|exact Below].
    unfold served_first in First. destruct (Z.compare_spec (snd other) (snd one)); [lia | discriminate First | lia].
  - assert (Before : snd other <= snd one).
    { unfold served_first in First. destruct (Z.compare_spec (snd other) (snd one)); [lia | lia | discriminate First]. }
    constructor; [constructor; [exact Order | exact Below]|]. constructor; [exact Before|].
    apply (Forall_impl _ (P := fun later => snd later <= snd other)); [|exact Below]. intros later Later. lia.
Qed.

Lemma a_line_is_in_order : forall there, falling (line_up there).
Proof.
  intros there. induction there as [|one rest IH]; cbn [line_up]; [constructor|].
  apply entering_keeps_the_order. exact IH.
Qed.

Lemma nothing_above_zero : forall there : per_name, Forall (fun one => snd one <= 0) there -> total_of there <= 0.
Proof.
  intros there. unfold total_of. induction there as [|one rest IH]; intros Low; cbn [map sum]; [lia|].
  inversion Low as [|first others Here Rest]. subst. specialize (IH Rest). lia.
Qed.

(** There is a name for every spare milli-candle, each that is served has a
    remainder, and nobody behind them has a larger one. *)
Lemma who_is_served :
  forall all line left, 0 < all -> 0 <= left -> falling line ->
    Forall (fun one => 0 <= snd one < all) line -> all * left <= total_of line ->
    exists front back,
      line = front ++ back /\ serve left line = map fst front /\ Z.of_nat (length front) = left
      /\ Forall (fun one => 0 < snd one) front
      /\ (forall one other, In one front -> In other back -> snd other <= snd one).
Proof.
  intros all line. induction line as [|[who rest_of_it] later IH]; intros left Some_weight Left Order Range Enough.
  - unfold total_of in Enough. cbn [map sum] in Enough. assert (left = 0) by nia. subst left.
    exists [], []. repeat split; [constructor | intros one other []].
  - apply StronglySorted_inv in Order. destruct Order as [Order Below].
    inversion Range as [|first others Here Later]. subst first others. cbn [snd] in Here, Below.
    destruct (Z.ltb_spec 0 left) as [Some_left | None_left].
    + assert (Sum : total_of ((who, rest_of_it) :: later) = rest_of_it + total_of later) by reflexivity.
      assert (Above : 0 < rest_of_it).
      { destruct (Z.ltb_spec 0 rest_of_it) as [Yes | No]; [exact Yes|]. exfalso.
        assert (total_of later <= 0).
        { apply nothing_above_zero. apply (Forall_impl _ (P := fun one => snd one <= rest_of_it)); [|exact Below].
          intros one One. lia. }
        nia. }
      destruct (IH (left - 1) Some_weight ltac:(lia) Order Later ltac:(nia)) as [front [back [Line [Served [Length [Owed_some First]]]]]].
      exists ((who, rest_of_it) :: front), back. repeat split.
      * cbn [app]. rewrite <- Line. reflexivity.
      * cbn [serve map fst]. replace (0 <? left) with true by (symmetry; apply Z.ltb_lt; exact Some_left).
        rewrite Served. reflexivity.
      * cbn [length]. lia.
      * constructor; [exact Above | exact Owed_some].
      * intros one other [<- | One] Other; [|apply First; assumption].
        cbn [snd]. rewrite Forall_forall in Below. apply Below. rewrite Line. apply in_or_app. right. exact Other.
    + assert (left = 0) by lia. subst left. exists [], ((who, rest_of_it) :: later).
      repeat split; [constructor | intros one other []].
Qed.

Lemma one_more_for_each_that_is_served :
  forall served shares, NoDup served -> NoDup (map fst shares) -> incl served (map fst shares) ->
    total_of (one_more served shares) = total_of shares + Z.of_nat (length served).
Proof.
  intros served shares Once Names_once There.
  assert (Counted : total_of (one_more served shares)
    = total_of shares + Z.of_nat (length (filter (fun who => existsb (same who) served) (map fst shares)))).
  { clear Names_once There. unfold total_of, one_more. induction shares as [|[who value] rest IH]; [reflexivity|].
    cbn [map fst snd sum filter]. destruct (existsb (same who) served); cbn [length]; lia. }
  rewrite Counted. f_equal. f_equal. apply Permutation_length. apply NoDup_Permutation.
  - apply NoDup_filter. exact Names_once.
  - exact Once.
  - intros who. rewrite filter_In, is_named. split; [intros [_ Served]; exact Served|].
    intros Served. split; [apply There; exact Served | exact Served].
Qed.

(** What a full split adds to the shares that were rounded down. *)
Lemma the_spare_milli :
  forall total weights, 0 <= total -> fit_to_split weights ->
    let all := total_of weights in
    let rounded_down := each (fun weight => total * weight / all) weights in
    let remainders := each (fun weight => (total * weight) mod all) weights in
    exists front back,
      Permutation (front ++ back) remainders
      /\ split Largest_remainder total weights = one_more (map fst front) rounded_down
      /\ total_of rounded_down + Z.of_nat (length front) = total
      /\ Forall (fun one => 0 < snd one) front
      /\ (forall one other, In one front -> In other back -> snd other <= snd one).
Proof.
  intros whole weights Whole [Once [Weights Some_weight]] all rounded_down remainders.
  assert (All : 0 < all) by exact Some_weight.
  pose proof (rounding_down_loses_the_remainders whole all weights ltac:(lia)) as Lost.
  fold rounded_down remainders in Lost. change (total_of weights) with all in Lost.
  assert (Range : Forall (fun one => 0 <= snd one < all) remainders).
  { apply Forall_forall. intros [who value] There. apply in_map_iff in There.
    destruct There as [[other given] [Same _]]. injection Same as _ <-. cbn [snd]. apply Z.mod_pos_bound. exact All. }
  assert (Not_below : 0 <= total_of remainders).
  { clear Lost. unfold total_of. induction Range as [|one rest Here Rest IH]; cbn [map sum]; lia. }
  pose proof (lining_up_reorders remainders) as Moved.
  destruct (who_is_served all (line_up remainders) (whole - total_of rounded_down) All ltac:(nia)
    (a_line_is_in_order remainders)) as [front [back [Line [Served [Length [Above First]]]]]].
  - apply (Permutation_Forall (Permutation_sym Moved)). exact Range.
  - rewrite (total_of_a_reordering _ _ Moved). nia.
  - exists front, back. repeat split; [rewrite <- Line; exact Moved | | lia | exact Above | exact First].
    unfold split. fold all rounded_down remainders. rewrite Served. reflexivity.
Qed.

(** Under the largest remainder the shares are the whole total, to the last
    milli-candle. *)
Theorem a_full_split_hands_out_the_whole_total :
  forall total weights, 0 <= total -> fit_to_split weights ->
    total_of (split Largest_remainder total weights) = total.
Proof.
  intros whole weights Whole Fit.
  destruct (the_spare_milli whole weights Whole Fit) as [front [back [Moved [Split [Adds _]]]]].
  destruct Fit as [Once _]. rewrite Split, one_more_for_each_that_is_served.
  - rewrite length_map. exact Adds.
  - apply (Permutation_map fst) in Moved. rewrite names_of_each, map_app in Moved.
    apply (NoDup_app_remove_r _ (map fst back)). apply (Permutation_NoDup (Permutation_sym Moved)). exact Once.
  - rewrite names_of_each. exact Once.
  - apply (Permutation_map fst) in Moved. rewrite names_of_each, map_app in Moved. rewrite names_of_each.
    intros who There. apply (Permutation_in _ Moved). apply in_or_app. left. exact There.
Qed.

(** Rounded down, the shares stay below the total. What is left is the rest that
    nobody gets, and never a debt. *)
Theorem rounding_down_never_hands_out_more :
  forall total weights, 0 <= total -> fit_to_split weights ->
    0 <= total_of (split Down total weights) <= total.
Proof.
  intros whole weights Whole Fit.
  destruct (the_spare_milli whole weights Whole Fit) as [front [back [_ [_ [Adds _]]]]].
  destruct Fit as [_ [Weights Some_weight]]. unfold split. split; [|lia]. clear Adds.
  set (all := total_of weights) in *. clearbody all. unfold total_of, each.
  induction Weights as [|[who value] rest Here Rest IH]; cbn [map snd sum]; [lia|]. cbn [snd] in Here.
  pose proof (Z.div_pos (whole * value) all ltac:(nia) Some_weight). lia.
Qed.

Lemma what_a_name_gets :
  forall change served there who value got,
    NoDup (map fst there) -> In (who, value) there -> In (who, got) (one_more served (each change there)) ->
    got = if existsb (same who) served then change value + 1 else change value.
Proof.
  intros change served there who value got Once There Got.
  apply in_map_iff in Got. destruct Got as [[other rounded] [Same Got]]. injection Same as -> <-.
  apply in_map_iff in Got. destruct Got as [[third given] [Same Got]]. injection Same as -> <-.
  rewrite (one_value_for_a_name there who given value Once Got There). reflexivity.
Qed.

Lemma the_remainder_of_a_name :
  forall change there who value rest,
    NoDup (map fst there) -> In (who, value) there -> In (who, rest) (each change there) -> rest = change value.
Proof.
  intros change there who value rest Once There Rest.
  apply in_map_iff in Rest. destruct Rest as [[other given] [Same Rest]]. injection Same as -> <-.
  rewrite (one_value_for_a_name there who given value Once Rest There). reflexivity.
Qed.

(** The check of a receipt cannot tell who should have got a spare milli-candle.
    The split can: nobody who goes without one has a larger remainder. *)
Theorem a_spare_milli_goes_to_the_larger_remainder :
  forall total weights served more other less,
    0 <= total -> fit_to_split weights -> In (served, more) weights -> In (other, less) weights ->
    let all := total_of weights in
    In (served, total * more / all + 1) (split Largest_remainder total weights) ->
    In (other, total * less / all) (split Largest_remainder total weights) ->
    (total * less) mod all <= (total * more) mod all.
Proof.
  intros whole weights served more other less Whole Fit Served_there Other_there all Served Other.
  destruct (the_spare_milli whole weights Whole Fit) as [front [back [Moved [Split [_ [_ First]]]]]].
  destruct Fit as [Once _]. fold all in Moved, Split. rewrite Split in Served, Other.
  apply (what_a_name_gets (fun weight => whole * weight / all) _ _ _ more _ Once Served_there) in Served.
  apply (what_a_name_gets (fun weight => whole * weight / all) _ _ _ less _ Once Other_there) in Other.
  destruct (existsb (same served) (map fst front)) eqn:In_front; [|lia].
  destruct (existsb (same other) (map fst front)) eqn:Not_in_front; [lia|].
  apply is_named, in_map_iff in In_front. destruct In_front as [[who rest] [Same In_front]]. cbn [fst] in Same. subst who.
  assert (Rest : rest = (whole * more) mod all).
  { apply (the_remainder_of_a_name (fun weight => (whole * weight) mod all) weights served more rest Once Served_there).
    apply (Permutation_in _ Moved). apply in_or_app. left. exact In_front. }
  assert (In_back : In (other, (whole * less) mod all) back).
  { assert (There : In (other, (whole * less) mod all) (front ++ back)).
    { apply (Permutation_in _ (Permutation_sym Moved)). apply in_map_iff. exists (other, less). split; [reflexivity | exact Other_there]. }
    apply in_app_or in There. destruct There as [There | There]; [|exact There].
    exfalso. apply (in_map fst), is_named in There. cbn [fst] in There. congruence. }
  specialize (First _ _ In_front In_back). cbn [snd] in First. lia.
Qed.

(** ---- The ledger takes every payout that is worked out ---- *)

(** What is written down for a payout: the weight and the share of each name,
    and what the delay leaves of that share. *)
Definition worked_out (rule : share_rounding) (how : rounding) (rate floor hours total : Z) (weights : per_name) : receipt :=
  let coefficient := deduction_coefficient rate floor hours in
  let shares := split rule total weights in
  {| share_rule := rule;
     deduction_floor := floor;
     coefficient := coefficient;
     total := total;
     unallocated := total - total_of shares;
     allocations :=
       map (fun '((who, weight), (_, share)) =>
              {| keeper := who; weight := weight; share := share; amount := deduct how coefficient share |})
         (combine weights shares) |}.

Lemma a_coefficient_is_between_the_floor_and_the_whole :
  forall rate floor hours, 0 <= rate -> 0 <= floor <= thousand -> 0 <= hours ->
    floor <= deduction_coefficient rate floor hours <= thousand.
Proof. intros rate floor hours Rate Floor Hours. unfold deduction_coefficient. nia. Qed.

Lemma a_deduction_stays_within_the_share :
  forall how coefficient share, 0 <= coefficient <= thousand -> 0 <= share -> 0 <= deduct how coefficient share <= share.
Proof.
  intros how kept_part part Kept Part. unfold deduct, thousand in *.
  pose proof (Z.div_mod (part * kept_part) 1000 ltac:(lia)) as Parts.
  pose proof (Z.mod_pos_bound (part * kept_part) 1000 ltac:(lia)) as Rest.
  assert (0 <= part * kept_part <= part * 1000) by nia.
  destruct how; [lia|]. destruct (Z.eqb_spec ((part * kept_part) mod 1000) 0); lia.
Qed.

(** No share is below zero, and a name without a weight gets nothing. *)
Lemma every_share :
  forall rule total weights, 0 <= total -> fit_to_split weights ->
    exists part,
      split rule total weights = map (fun '(who, weight) => (who, part who weight)) weights
      /\ (forall who weight, In (who, weight) weights -> 0 <= part who weight /\ (weight = 0 -> part who weight = 0)).
Proof.
  intros rule whole weights Whole Fit. pose proof (the_spare_milli whole weights Whole Fit) as Spare.
  destruct Fit as [Once [Weights Some_weight]]. cbv zeta in Spare. set (all := total_of weights) in *.
  assert (Rounded : forall who value, In (who, value) weights -> 0 <= whole * value / all /\ (value = 0 -> whole * value / all = 0)).
  { intros who value There. rewrite Forall_forall in Weights. specialize (Weights _ There). cbn [snd] in Weights. split.
    - apply Z.div_pos; nia.
    - intros ->. rewrite Z.mul_0_r. apply Z.div_0_l. lia. }
  destruct rule.
  - destruct Spare as [front [back [Moved [Split [_ [Above _]]]]]].
    exists (fun who value => if existsb (same who) (map fst front) then whole * value / all + 1 else whole * value / all). split.
    + rewrite Split. unfold one_more, each. rewrite map_map. apply map_ext. intros [who value]. reflexivity.
    + intros who value There. specialize (Rounded who value There).
      destruct (existsb (same who) (map fst front)) eqn:Served; [|exact Rounded]. split; [lia|]. intros ->. exfalso.
      apply is_named, in_map_iff in Served. destruct Served as [[other rest] [Same Served]]. cbn [fst] in Same. subst other.
      rewrite Forall_forall in Above. specialize (Above _ Served). cbn [snd] in Above.
      assert (Rest : rest = (whole * 0) mod all).
      { apply (the_remainder_of_a_name (fun weight => (whole * weight) mod all) weights who 0 rest Once There).
        apply (Permutation_in _ Moved). apply in_or_app. left. exact Served. }
      rewrite Z.mul_0_r, Z.mod_0_l in Rest by lia. lia.
  - exists (fun _ value => whole * value / all). split; [reflexivity | exact Rounded].
Qed.

Lemma every_row_is_fine : forall there, Forall (fun one => allocation_flaw one = None) there -> first_flaw there = None.
Proof. intros there Fine. induction Fine as [|one rest One _ IH]; cbn [first_flaw]; [reflexivity | rewrite One; exact IH]. Qed.

(** So a payout whose questions are all answered can always be written down: the
    check finds no flaw in one that these rules work out, whatever the policy,
    the weights and the delay are. *)
Theorem every_payout_that_is_worked_out_has_no_flaw :
  forall rule how rate floor hours total weights,
    0 <= rate -> 0 <= floor <= thousand -> 0 <= hours -> 0 <= total -> fit_to_split weights ->
    receipt_flaw (worked_out rule how rate floor hours total weights) = None.
Proof.
  intros rule how rate floor hours whole weights Rate Floor Hours Whole Fit.
  pose proof (a_coefficient_is_between_the_floor_and_the_whole rate floor hours Rate Floor Hours) as Kept.
  assert (Handed_out : 0 <= total_of (split rule whole weights) <= whole
    /\ (rule = Largest_remainder -> total_of (split rule whole weights) = whole)).
  { destruct rule.
    - rewrite (a_full_split_hands_out_the_whole_total whole weights Whole Fit). lia.
    - split; [exact (rounding_down_never_hands_out_more whole weights Whole Fit) | discriminate]. }
  destruct (every_share rule whole weights Whole Fit) as [part [Split Part]].
  unfold receipt_flaw, worked_out. cbn [share_rule deduction_floor coefficient total unallocated allocations].
  set (kept_part := deduction_coefficient rate floor hours) in *. unfold within at 1 2.
  rewrite (proj2 (Z.leb_le floor kept_part)), (proj2 (Z.leb_le kept_part thousand)) by lia.
  rewrite (proj2 (Z.leb_le 0 (whole - total_of (split rule whole weights)))),
    (proj2 (Z.leb_le (whole - total_of (split rule whole weights)) whole)) by lia.
  cbn [andb].
  replace (match rule with Largest_remainder => whole - total_of (split rule whole weights) =? 0 | Down => true end) with true
    by (destruct rule; [symmetry; apply Z.eqb_eq; destruct Handed_out as [_ Full]; rewrite Full by reflexivity; lia | reflexivity]).
  assert (Rows : map (fun '((who, weight), (_, share)) =>
        {| keeper := who; weight := weight; share := share; amount := deduct how kept_part share |})
      (combine weights (split rule whole weights))
    = map (fun '(who, weight) =>
        {| keeper := who; weight := weight; share := part who weight; amount := deduct how kept_part (part who weight) |}) weights).
  { rewrite Split. clear. induction weights as [|[who value] rest IH]; cbn [map combine]; [reflexivity | f_equal; exact IH]. }
  rewrite Rows.
  assert (Every : first_flaw (map (fun '(who, weight) =>
      {| keeper := who; weight := weight; share := part who weight; amount := deduct how kept_part (part who weight) |}) weights) = None).
  { apply every_row_is_fine. apply Forall_forall. intros one There. apply in_map_iff in There.
    destruct There as [[who value] [<- There]]. destruct (Part who value There) as [Not_below No_weight].
    pose proof (a_deduction_stays_within_the_share how kept_part (part who value) ltac:(lia) Not_below) as Within.
    unfold allocation_flaw, within. cbn [weight share amount].
    rewrite (proj2 (Z.ltb_ge (part who value) 0)) by lia.
    rewrite (proj2 (Z.leb_le 0 (deduct how kept_part (part who value)))),
      (proj2 (Z.leb_le (deduct how kept_part (part who value)) (part who value))) by lia.
    cbn [andb]. destruct (Z.eqb_spec value 0) as [None_given | Given]; cbn [andb]; [|reflexivity].
    rewrite (No_weight None_given). reflexivity. }
  rewrite Every.
  replace (sum (map share _)) with (total_of (split rule whole weights)).
  - replace (total_of (split rule whole weights) =? whole - (whole - total_of (split rule whole weights))) with true
      by (symmetry; apply Z.eqb_eq; lia).
    reflexivity.
  - rewrite Split. unfold total_of. rewrite !map_map. f_equal. apply map_ext. intros [who value]. reflexivity.
Qed.

End One_payment.

(** Three names with equal weights share ten milli-candle. The spare one goes to
    the name that is served first, or to nobody. The names keep their order. *)
Example ten_for_three_names :
  let weights := [(2%nat, 1%Z); (1%nat, 1%Z); (3%nat, 1%Z)] in
  split Nat.eqb Nat.ltb Largest_remainder 10 weights = [(2%nat, 3%Z); (1%nat, 4%Z); (3%nat, 3%Z)]
  /\ split Nat.eqb Nat.ltb Down 10 weights = [(2%nat, 3%Z); (1%nat, 3%Z); (3%nat, 3%Z)]
  /\ fit_to_split weights.
Proof.
  repeat split; try reflexivity; [|repeat constructor; discriminate].
  repeat constructor; cbn [map fst In]; intuition discriminate.
Qed.

(** A payout that is thirty hours late, and the same receipt with one
    milli-candle missing from a share. *)
Example a_late_payout_and_a_damaged_receipt :
  let late := worked_out Nat.eqb Nat.ltb Largest_remainder Floor 10 200 30 3001 [(1%nat, 2%Z); (2%nat, 1%Z)] in
  late = {| share_rule := Largest_remainder; deduction_floor := 200; coefficient := 700; total := 3001; unallocated := 0;
            allocations := [{| keeper := 1%nat; weight := 2; share := 2001; amount := 1400 |};
                            {| keeper := 2%nat; weight := 1; share := 1000; amount := 700 |}] |}
  /\ receipt_flaw late = None
  /\ receipt_flaw {| share_rule := Largest_remainder; deduction_floor := 200; coefficient := 700; total := 3001; unallocated := 0;
       allocations := [{| keeper := 1%nat; weight := 2; share := 2000; amount := 1400 |};
                       {| keeper := 2%nat; weight := 1; share := 1000; amount := 700 |}] |}
     = Some Shares_do_not_add_up.
Proof. repeat split. Qed.
