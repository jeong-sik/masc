(** How one quiz goes on: it is written, asked, answered and graded.

    A quiz can stop on the way. A record may be gone, the author may refuse a
    request that is too large, or the operator may start another quiz. The
    operator must always see a question, or why there is none. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** ---- Where a quiz stands ---- *)

Inductive state (answer failure name : Type) :=
  | Writing
  | Asked
  | Answered (what : answer)
  | Failed (why : failure)
  | Superseded (by_which : name).
Arguments Writing {answer failure name}. Arguments Asked {answer failure name}.
Arguments Answered {answer failure name}. Arguments Failed {answer failure name}.
Arguments Superseded {answer failure name}.

(** Records are read and questions are requested only while it is written. *)
Definition still_writing {answer failure name : Type} (now : state answer failure name) : bool :=
  match now with
  | Writing => true
  | Asked | Answered _ | Failed _ | Superseded _ => false
  end.

(** Whether an answer to its questions still counts. None does for a quiz that
    failed: it never asked, or the host refused to show them, or their answer was
    too large to read. *)
Definition waits_for_an_answer {answer failure name : Type} (now : state answer failure name) : bool :=
  match now with
  | Asked => true
  | Writing | Answered _ | Failed _ | Superseded _ => false
  end.

Definition when_posed {answer failure name : Type} (now : state answer failure name)
    : option (state answer failure name) :=
  match now with
  | Writing | Asked => Some Asked
  | Answered _ | Failed _ | Superseded _ => None
  end.

Definition when_answered {answer failure name : Type} (what : answer) (now : state answer failure name)
    : option (state answer failure name) :=
  match now with
  | Asked => Some (Answered what)
  | Writing | Answered _ | Failed _ | Superseded _ => None
  end.

(** An asked quiz fails when the host refuses to show it. *)
Definition when_failed {answer failure name : Type} (why : failure) (now : state answer failure name)
    : option (state answer failure name) :=
  match now with
  | Writing | Asked => Some (Failed why)
  | Answered _ | Failed _ | Superseded _ => None
  end.

(** What the opening of another quiz does to this one. *)
Definition when_another_opens {answer failure name : Type} (by_which : name) (now : state answer failure name)
    : state answer failure name :=
  match now with
  | Writing => Superseded by_which
  | Asked => Asked
  | Answered what => Answered what
  | Failed why => Failed why
  | Superseded first => Superseded first
  end.

Inductive posing (answer failure name : Type) :=
  | Pose_it (next : state answer failure name)
  | Too_late
  | Anothers_ask
  | Under_two_asks
  | Posed_before.
Arguments Pose_it {answer failure name}. Arguments Too_late {answer failure name}.
Arguments Anothers_ask {answer failure name}. Arguments Under_two_asks {answer failure name}.
Arguments Posed_before {answer failure name}.

(** Whether the log may hold one more question of this quiz. [owned]: whether
    the ask it names is this quiz's, when some quiz already used the ask.
    [one_ask]: every earlier question was posed under the same ask. [before]:
    a question of this name was posed. *)
Definition may_pose {answer failure name : Type} (now : state answer failure name)
    (owned : option bool) (one_ask before : bool) : posing answer failure name :=
  match when_posed now with
  | None => Too_late
  | Some next =>
    match owned with
    | Some false => Anothers_ask
    | Some true | None =>
      if one_ask then if before then Posed_before else Pose_it next else Under_two_asks
    end
  end.

(** ---- What is asked of the host next ---- *)

Inductive want (request : Type) :=
  | The_next_record
  | The_questions (which : request)
  | The_grades
  | The_answer.
Arguments The_next_record {request}. Arguments The_questions {request}.
Arguments The_grades {request}. Arguments The_answer {request}.

(** [latest]: the last request for questions, when one was made. *)
Definition wanted {answer failure name request : Type} (now : state answer failure name) (latest : option request)
    : option (want request) :=
  match now with
  | Writing => match latest with Some which => Some (The_questions which) | None => Some The_next_record end
  | Asked => Some The_answer
  | Answered _ => Some The_grades
  | Failed _ | Superseded _ => None
  end.

Definition is_written {request : Type} (one : want request) : bool :=
  match one with The_next_record | The_questions _ => true | The_grades | The_answer => false end.
Definition is_graded {request : Type} (one : want request) : bool :=
  match one with The_grades => true | The_next_record | The_questions _ | The_answer => false end.
Definition is_answered {request : Type} (one : want request) : bool :=
  match one with The_answer => true | The_next_record | The_questions _ | The_grades => false end.

Fixpoint pick {quiz request : Type} (which : want request -> bool) (want_of : quiz -> option (want request))
    (quizzes : list quiz) : list (quiz * want request) :=
  match quizzes with
  | [] => []
  | one :: rest =>
    match want_of one with
    | Some what => if which what then (one, what) :: pick which want_of rest else pick which want_of rest
    | None => pick which want_of rest
    end
  end.

(** An open question waits for the operator with no end, so it comes last. *)
Definition in_order {quiz request : Type} (want_of : quiz -> option (want request)) (quizzes : list quiz)
    : list (quiz * want request) :=
  pick is_written want_of quizzes ++ pick is_graded want_of quizzes ++ pick is_answered want_of quizzes.

(** ---- What may be asked again ---- *)

(** The items without those that a question on the screen is about. [asks]: the
    quiz has a question about the item. The author is told of these items, and a
    question may ask one of these again. *)
Definition free_to_ask {answer failure name quiz item : Type} (state_of : quiz -> state answer failure name)
    (asks : quiz -> item -> bool) (quizzes : list quiz) (items : list item) : list item :=
  filter (fun one => negb (existsb (fun this => waits_for_an_answer (state_of this) && asks this one) quizzes)) items.

(** ---- After reading ---- *)

Inductive read_kind := A_page | A_file | A_piece.

(** A file that a commit deleted, or one too large to capture, is refused by
    the host. That is one file less, not the end of the quiz. *)
Definition refusal_ends_it (what : read_kind) : bool :=
  match what with
  | A_page | A_piece => true
  | A_file => false
  end.

Inductive after_reading := Ask_for_questions | Nothing_to_ask.

(** With no new record an item asked before can still be asked again. *)
Definition when_all_is_read {record item : Type} (records : list record) (history : list item) : after_reading :=
  match records, history with
  | [], [] => Nothing_to_ask
  | _ :: _, _ | [], _ :: _ => Ask_for_questions
  end.

(** What the log gets once nothing is left to read: the lines of a request for
    questions, or the line that says why there will be none. *)
Inductive once_read (line : Type) :=
  | The_request (first : line) (more : list line)
  | The_reason (why : line).
Arguments The_request {line}. Arguments The_reason {line}.

(** The one write that holds the last read as well. A write that is cut keeps
    its first lines. The request comes before the read, so whatever is kept, the
    author is asked. A reason comes after the read, because a quiz that ended
    reads nothing more. *)
Definition with_the_last_read {line : Type} (read : line) (next : once_read line) : list line :=
  match next with
  | The_request first more => first :: more ++ [read]
  | The_reason why => [read; why]
  end.

(** ---- A request for questions that is too large ---- *)

Inductive scope := All | Open_debt_only.

(** The items the author is told about. *)
Definition told {item : Type} (owes : item -> bool) (how : scope) (history : list item) : list item :=
  match how with
  | All => history
  | Open_debt_only => filter owes history
  end.

(** Drops one record for every two of [pace]. *)
Fixpoint drop_half {record : Type} (records pace : list record) {struct pace} : list record :=
  match pace with
  | _ :: _ :: slower =>
    match records with
    | _ :: newer => drop_half newer slower
    | [] => []
    end
  | [_] | [] => records
  end.

(** The newer half of the records, oldest first; none when one is left. *)
Definition smaller {record : Type} (records : list record) : option (list record) :=
  match records with
  | _ :: _ :: _ => Some (drop_half records records)
  | [_] | [] => None
  end.

(** What to send after the author refused a request: first only what is still
    owed, then the newer half of the records. *)
Definition after_a_refusal {item record : Type} (owes : item -> bool) (history : list item) (how : scope)
    (records : list record) : option (scope * list record) :=
  let fewer := match smaller records with Some less => Some (how, less) | None => None end in
  match how with
  | All => if forallb owes history then fewer else Some (Open_debt_only, records)
  | Open_debt_only => fewer
  end.

(** ---- Which of the author's questions are asked ---- *)

(** What the check of one question found: [which] item it is about. *)
Inductive looked (item checked reason : Type) :=
  | Unfit (why : reason)
  | Fits (which : item) (found : checked).
Arguments Unfit {item checked reason}. Arguments Fits {item checked reason}.

(** Whether the log can keep it. *)
Inductive written (question reason : Type) :=
  | Unreadable (why : reason)
  | Readable (one : question).
Arguments Unreadable {question reason}. Arguments Readable {question reason}.

Inductive refusal (item reason : Type) :=
  | Is_unfit (why : reason)
  | One_too_many
  | Asked_already (which : item)
  | Is_unreadable (why : reason).
Arguments Is_unfit {item reason}. Arguments One_too_many {item reason}.
Arguments Asked_already {item reason}. Arguments Is_unreadable {item reason}.

Inductive place (item question reason : Type) :=
  | Refuse (why : refusal item reason)
  | Take (which : item) (one : question).
Arguments Refuse {item question reason}. Arguments Take {item question reason}.

Section Choosing.
Context {draft item checked question reason : Type}.
Variable same : item -> item -> bool.
Variable look : nat -> draft -> looked item checked reason.
Variable make : nat -> item -> checked -> draft -> written question reason.

(** [room]: how many more questions the operator asked for. [index]: which of
    the author's questions this is. [number]: which question of the quiz it
    would be. [taken]: the items this quiz asks already. *)
Definition place_of (room index number : nat) (taken : list item) (one : draft) : place item question reason :=
  match look index one with
  | Unfit why => Refuse (Is_unfit why)
  | Fits which found =>
    match room with
    | 0 => Refuse One_too_many
    | S _ =>
      if existsb (same which) taken then Refuse (Asked_already which)
      else match make number which found one with
           | Unreadable why => Refuse (Is_unreadable why)
           | Readable written_one => Take which written_one
           end
    end
  end.

Fixpoint choose (room index number : nat) (taken : list item) (drafts : list draft)
    : list (nat * refusal item reason) * list (item * question) :=
  match drafts with
  | [] => ([], [])
  | one :: rest =>
    match place_of room index number taken one with
    | Refuse why =>
      let (refused, asked) := choose room (S index) number taken rest in ((index, why) :: refused, asked)
    | Take which written_one =>
      let (refused, asked) := choose (pred room) (S index) (S number) (which :: taken) rest in
      (refused, (which, written_one) :: asked)
    end
  end.

End Choosing.

Inductive ending := No_question_left | Too_large_to_ask | Ask_them.

Definition when_chosen {question : Type} (fits : list question -> bool) (asked : list question) : ending :=
  match asked with
  | [] => No_question_left
  | _ :: _ => if fits asked then Ask_them else Too_large_to_ask
  end.

(** ---- What the operator can count on ---- *)

Inductive happening (answer failure name : Type) :=
  | Worked
  | Posed
  | Could_not (why : failure)
  | Answer_came (what : answer)
  | Another_opened (by_which : name).
Arguments Worked {answer failure name}. Arguments Posed {answer failure name}.
Arguments Could_not {answer failure name}. Arguments Answer_came {answer failure name}.
Arguments Another_opened {answer failure name}.

Definition after {answer failure name : Type} (now : state answer failure name)
    (what : happening answer failure name) : option (state answer failure name) :=
  match what with
  | Worked => if still_writing now then Some now else None
  | Posed => when_posed now
  | Could_not why => when_failed why now
  | Answer_came given => when_answered given now
  | Another_opened by_which => Some (when_another_opens by_which now)
  end.

Fixpoint goes {answer failure name : Type} (now : state answer failure name)
    (happened : list (happening answer failure name)) : option (state answer failure name) :=
  match happened with
  | [] => Some now
  | one :: rest => match after now one with Some next => goes next rest | None => None end
  end.

Definition is_over {answer failure name : Type} (now : state answer failure name) : bool :=
  match now with
  | Writing | Asked => false
  | Answered _ | Failed _ | Superseded _ => true
  end.

(** Whatever is written later, an answer stays the answer that was given and a
    failure keeps its reason. *)
Theorem an_ended_quiz_never_changes :
  forall (answer failure name : Type) (happened : list (happening answer failure name)) ended now,
    is_over ended = true -> goes ended happened = Some now -> now = ended.
Proof.
  intros answer failure name happened. induction happened as [|one rest IH]; intros ended now O G.
  - cbn in G. injection G as <-. reflexivity.
  - destruct ended as [| |given|why|first]; try discriminate O;
      destruct one as [| |reason|what|by_which]; cbn in G; try discriminate G;
      apply (IH _ _ O G).
Qed.

(** A question on the screen goes away only by an answer, or because the host
    refused to show it. A new quiz does not take it away. *)
Theorem a_question_on_the_screen_stays :
  forall (answer failure name : Type) (happened : list (happening answer failure name)) now,
    goes Asked happened = Some now ->
    now = Asked
    \/ (exists what, In (Answer_came what) happened /\ now = Answered what)
    \/ (exists why, In (Could_not why) happened /\ now = Failed why).
Proof.
  intros answer failure name happened. induction happened as [|one rest IH]; intros now G.
  - cbn in G. injection G as <-. left. reflexivity.
  - assert (Later : goes Asked rest = Some now ->
        now = Asked
        \/ (exists what, In (Answer_came what) (one :: rest) /\ now = Answered what)
        \/ (exists why, In (Could_not why) (one :: rest) /\ now = Failed why)).
    { intros R. destruct (IH now R) as [E | [(what & I & E) | (why & I & E)]].
      - left. exact E.
      - right. left. exists what. split; [right; exact I | exact E].
      - right. right. exists why. split; [right; exact I | exact E]. }
    destruct one as [| |why|what|by_which]; cbn in G; try discriminate G.
    + exact (Later G).
    + right. right. exists why. split; [left; reflexivity|].
      exact (an_ended_quiz_never_changes answer failure name rest (Failed why) now eq_refl G).
    + right. left. exists what. split; [left; reflexivity|].
      exact (an_ended_quiz_never_changes answer failure name rest (Answered what) now eq_refl G).
    + exact (Later G).
Qed.

(** One quiz is written at a time, and starting another one costs nothing that
    the operator has already seen. *)
Theorem a_new_quiz_replaces_only_an_unwritten_one :
  forall (answer failure name : Type) (by_which : name) (now : state answer failure name),
    still_writing (when_another_opens by_which now) = false
    /\ (still_writing now = false -> when_another_opens by_which now = now)
    /\ (still_writing now = true -> when_another_opens by_which now = Superseded by_which).
Proof.
  intros answer failure name by_which now.
  destruct now; repeat split; intros H; try discriminate H; reflexivity.
Qed.

(** As long as a quiz is not over, something is asked for. It never stands
    still without a reason on the screen. *)
Theorem only_an_ended_quiz_waits_for_nothing :
  forall (answer failure name request : Type) (now : state answer failure name) (latest : option request),
    wanted now latest = None <-> (exists why, now = Failed why) \/ (exists by_which, now = Superseded by_which).
Proof.
  intros answer failure name request now latest. split.
  - destruct now as [| |what|why|by_which]; cbn; intros H; try discriminate H.
    + destruct latest; discriminate H.
    + left. exists why. reflexivity.
    + right. exists by_which. reflexivity.
  - intros [(why & ->) | (by_which & ->)]; reflexivity.
Qed.

(** An item is left out only while the host is asked for the answer to a question
    about it. As soon as that answer is there, the item can be asked again. *)
Theorem only_an_item_that_waits_is_left_out :
  forall (answer failure name quiz item request : Type) (state_of : quiz -> state answer failure name)
         (latest : quiz -> option request) (asks : quiz -> item -> bool) quizzes items one,
    In one (free_to_ask state_of asks quizzes items) <->
    In one items
    /\ (forall this, In this quizzes -> asks this one = true -> wanted (state_of this) (latest this) <> Some The_answer).
Proof.
  intros answer failure name quiz item request state_of latest asks quizzes items one. unfold free_to_ask.
  rewrite filter_In, negb_true_iff. split; intros (I & W); (split; [exact I|]).
  - intros this Q A E.
    assert (S : waits_for_an_answer (state_of this) = true)
      by (destruct (state_of this); cbn in E |- *; try reflexivity; try destruct (latest this); discriminate E).
    assert (T : existsb (fun other => waits_for_an_answer (state_of other) && asks other one) quizzes = true)
      by (apply existsb_exists; exists this; split; [exact Q | rewrite S, A; reflexivity]).
    rewrite T in W. discriminate W.
  - destruct (existsb (fun this => waits_for_an_answer (state_of this) && asks this one) quizzes) eqn:T; [|reflexivity].
    apply existsb_exists in T. destruct T as (this & Q & B). apply andb_true_iff in B. destruct B as (S & A).
    exfalso. apply (W this Q A). destruct (state_of this); try discriminate S. reflexivity.
Qed.

Lemma picked :
  forall (quiz request : Type) (which : want request -> bool) (want_of : quiz -> option (want request)) quizzes one what,
    In (one, what) (pick which want_of quizzes) <->
    In one quizzes /\ want_of one = Some what /\ which what = true.
Proof.
  intros quiz request which want_of quizzes one what.
  induction quizzes as [|first rest IH]; cbn [pick].
  - split; [intros [] | intros ([] & _)].
  - destruct (want_of first) as [its|] eqn:W; [destruct (which its) eqn:K|].
    + cbn [In]. rewrite IH. split.
      * intros [E | (I & E & T)].
        -- injection E as E1 E2. subst one what. auto.
        -- auto.
      * intros ([E | I] & E1 & T).
        -- subst one. left. congruence.
        -- right. auto.
    + cbn [In]. rewrite IH. split.
      * intros (I & E & T). auto.
      * intros ([E | I] & E1 & T); [subst one; congruence | auto].
    + cbn [In]. rewrite IH. split.
      * intros (I & E & T). auto.
      * intros ([E | I] & E1 & T); [subst one; congruence | auto].
Qed.

(** Everything a quiz waits for is asked of the host, and nothing else. *)
Theorem everything_wanted_is_asked_for :
  forall (quiz request : Type) (want_of : quiz -> option (want request)) quizzes one what,
    In (one, what) (in_order want_of quizzes) <-> In one quizzes /\ want_of one = Some what.
Proof.
  intros quiz request want_of quizzes one what. unfold in_order. rewrite !in_app_iff, !picked. split.
  - intros [(I & E & _) | [(I & E & _) | (I & E & _)]]; auto.
  - intros (I & E). destruct what; cbn; auto.
Qed.

(** A grade or a new quiz never waits behind a question that nobody answers. *)
Theorem nothing_waits_behind_an_open_question :
  forall (quiz request : Type) (want_of : quiz -> option (want request)) quizzes,
  exists first last, in_order want_of quizzes = first ++ last
    /\ (forall one what, In (one, what) first -> what <> The_answer)
    /\ (forall one what, In (one, what) last -> what = The_answer).
Proof.
  intros quiz request want_of quizzes.
  exists (pick is_written want_of quizzes ++ pick is_graded want_of quizzes), (pick is_answered want_of quizzes).
  split; [unfold in_order; rewrite app_assoc; reflexivity|]. split; intros one what I.
  - apply in_app_iff in I. rewrite !picked in I. intros ->.
    destruct I as [(_ & _ & T) | (_ & _ & T)]; discriminate T.
  - apply picked in I. destruct I as (_ & _ & T). destruct what; try discriminate T. reflexivity.
Qed.

(** Reading ends a quiz without a question only when there is no record and no
    item to ask again, or when the host does not allow the reading. *)
Theorem a_quiz_gives_up_only_with_nothing_to_ask :
  (forall (record item : Type) (records : list record) (history : list item),
     when_all_is_read records history = Nothing_to_ask <-> records = [] /\ history = [])
  /\ (forall what, refusal_ends_it what = false <-> what = A_file).
Proof.
  split.
  - intros record item records history. destruct records, history; cbn; split; intros H;
      try discriminate H; try (destruct H as (H1 & H2); try discriminate H1; discriminate H2); auto.
  - intros what. destruct what; cbn; split; intros H; try discriminate H; reflexivity.
Qed.

Lemma half_is_dropped :
  forall (record : Type) (most : nat) (pace records : list record),
    length pace <= most -> length pace <= length records ->
    exists older, records = older ++ drop_half records pace
      /\ 2 * length older <= length pace /\ length pace <= 2 * length older + 1.
Proof.
  intros record most. induction most as [|most IH]; intros pace records M L.
  - destruct pace as [|a pace]; [|cbn [length] in M; lia].
    exists []. cbn [drop_half app length]. repeat split; lia.
  - destruct pace as [|a [|b pace]].
    + exists []. cbn [drop_half app length]. repeat split; lia.
    + exists []. cbn [drop_half app length]. repeat split; lia.
    + destruct records as [|c records]; [cbn [length] in L; lia|].
      cbn [length] in M, L.
      assert (M1 : length pace <= most) by lia.
      assert (L1 : length pace <= length records) by lia.
      destruct (IH pace records M1 L1) as (older & E & B1 & B2).
      exists (c :: older). cbn [drop_half app length]. split; [f_equal; exact E|]. split; lia.
Qed.

Lemma smaller_is_the_newer_part :
  forall (record : Type) (records less : list record),
    smaller records = Some less ->
    (exists older, records = older ++ less) /\ length less < length records /\ less <> [].
Proof.
  intros record records less H. destruct records as [|a [|b rest]]; try discriminate H.
  assert (D : drop_half (a :: b :: rest) (a :: b :: rest) = less)
    by exact (f_equal (fun found => match found with Some it => it | None => [] end) H).
  destruct (half_is_dropped record (length (a :: b :: rest)) (a :: b :: rest) (a :: b :: rest) (le_n _) (le_n _))
    as (older & E & B1 & B2).
  rewrite D in E.
  assert (N : length (a :: b :: rest) = length older + length less) by (rewrite E at 1; apply length_app).
  cbn [length] in N, B1, B2 |- *. split; [exists older; exact E|]. split; [lia|].
  intros Z. rewrite Z in N. cbn [length] in N. lia.
Qed.

Lemma fewer_are_owed :
  forall (item : Type) (owes : item -> bool) history,
    forallb owes history = false -> length (filter owes history) < length history.
Proof.
  intros item owes history. induction history as [|one rest IH]; intros H; [discriminate H|].
  cbn [forallb filter length] in *. pose proof (filter_length_le owes rest) as B.
  destruct (owes one); cbn [andb length] in *; [specialize (IH H)|]; lia.
Qed.

(** With the same items, a request the author refused is never sent again as it
    was. *)
Theorem a_refused_request_comes_back_smaller :
  forall (item record : Type) (owes : item -> bool) history how (records : list record) how' records',
    after_a_refusal owes history how records = Some (how', records') ->
    length (told owes how' history) + length records' < length (told owes how history) + length records.
Proof.
  intros item record owes history how records how' records' H. unfold after_a_refusal in H.
  destruct (smaller records) as [less|] eqn:S; destruct how; cbn in H;
    try (destruct (forallb owes history) eqn:F); try discriminate H; injection H as <- <-;
    try (pose proof (fewer_are_owed item owes history F)); try (apply smaller_is_the_newer_part in S);
    cbn [told]; lia.
Qed.

(** The author refuses one request after another. [histories]: the items as they
    are at each refusal, because the operator can answer another quiz in
    between. *)
Fixpoint refused_again {item record : Type} (owes : item -> bool) (histories : list (list item))
    (how : scope) (records : list record) : option (scope * list record) :=
  match histories with
  | [] => Some (how, records)
  | now :: later =>
    match after_a_refusal owes now how records with
    | Some (how', records') => refused_again owes later how' records'
    | None => None
    end
  end.

(** An author that refuses everything is not asked for ever, whatever is answered
    in between: the quiz ends, and says so. *)
Theorem asking_the_author_ends :
  forall (item record : Type) (owes : item -> bool) histories how (records : list record),
    2 + length records <= length histories -> refused_again owes histories how records = None.
Proof.
  intros item record owes.
  assert (Enough : forall histories how (records : list record),
    (match how with All => 1 | Open_debt_only => 0 end) + length records < length histories ->
    refused_again owes histories how records = None).
  { intros histories. induction histories as [|now later IH]; intros how records B; [cbn [length] in B; lia|].
    cbn [refused_again length] in *. unfold after_a_refusal.
    destruct (smaller records) as [less|] eqn:S; [apply smaller_is_the_newer_part in S|];
      destruct how; try destruct (forallb owes now); try reflexivity; apply IH; lia. }
  intros histories how records B. apply Enough. destruct how; lia.
Qed.

(** An answer in between can make a request larger than the one before. Here the
    author was told of one item, and by its refusal two more were missed. The
    items are numbers, and those above 1 are owed. *)
Example an_answer_can_make_the_next_request_larger :
  let owes := Nat.ltb 1 in
  after_a_refusal owes [1; 2; 3] All [tt] = Some (Open_debt_only, [tt])
  /\ length (told owes All [1]) < length (told owes Open_debt_only [1; 2; 3]).
Proof. split; [reflexivity | cbn; lia]. Qed.

(** What is left out to make a request smaller is the oldest records and what
    the operator already knows. *)
Theorem what_is_owed_and_new_is_kept :
  forall (item record : Type) (owes : item -> bool) history how (records : list record) how' records',
    after_a_refusal owes history how records = Some (how', records') ->
    (exists older, records = older ++ records')
    /\ (records <> [] -> records' <> [])
    /\ (forall one, In one (told owes how history) -> owes one = true -> In one (told owes how' history)).
Proof.
  intros item record owes history how records how' records' H. unfold after_a_refusal in H.
  destruct (smaller records) as [less|] eqn:S; destruct how; cbn in H;
    try (destruct (forallb owes history) eqn:F); try discriminate H; injection H as <- <-;
    try (apply smaller_is_the_newer_part in S; destruct S as (O & _ & N));
    (split; [first [exact O | exists []; reflexivity]|]);
    (split; [first [intros _; exact N | intros K; exact K]|]);
    intros one I W; cbn [told] in *; first [exact I | apply filter_In; split; assumption].
Qed.

Section What_is_chosen.
Context {draft item checked question reason : Type}.
Variable same : item -> item -> bool.
Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.
Variable look : nat -> draft -> looked item checked reason.
Variable make : nat -> item -> checked -> draft -> written question reason.

Lemma taken_means :
  forall room index number taken one which written_one,
    place_of same look make room index number taken one = Take which written_one ->
    room = S (pred room) /\ existsb (same which) taken = false
    /\ exists found, look index one = Fits which found /\ make number which found one = Readable written_one.
Proof.
  intros room index number taken one which written_one H. unfold place_of in H.
  destruct (look index one) as [why|its found]; [discriminate H|].
  destruct room as [|less]; [discriminate H|].
  destruct (existsb (same its) taken) eqn:T; [discriminate H|].
  destruct (make number its found one) as [why|made] eqn:M; [discriminate H|].
  injection H as <- <-. split; [reflexivity|]. split; [exact T|]. exists found. split; [reflexivity | exact M].
Qed.

(** The quiz has at most as many questions as the operator asked for. *)
Theorem never_more_than_asked_for :
  forall drafts room index number taken,
    length (snd (choose same look make room index number taken drafts)) <= room.
Proof.
  intros drafts. induction drafts as [|one rest IH]; intros room index number taken; cbn [choose].
  - cbn. lia.
  - destruct (place_of same look make room index number taken one) as [why|which written_one] eqn:P.
    + specialize (IH room (S index) number taken).
      destruct (choose same look make room (S index) number taken rest) as (refused, asked). exact IH.
    + specialize (IH (pred room) (S index) (S number) (which :: taken)).
      destruct (choose same look make (pred room) (S index) (S number) (which :: taken) rest) as (refused, asked).
      apply taken_means in P. destruct P as (R & _). cbn [snd length] in *. lia.
Qed.

(** No quiz asks about the same item twice. *)
Theorem no_item_twice_in_one_quiz :
  forall drafts room index number taken,
    NoDup (map fst (snd (choose same look make room index number taken drafts)))
    /\ (forall which, In which (map fst (snd (choose same look make room index number taken drafts))) ->
        existsb (same which) taken = false).
Proof.
  intros drafts. induction drafts as [|one rest IH]; intros room index number taken; cbn [choose].
  - cbn. split; [constructor | intros which []].
  - destruct (place_of same look make room index number taken one) as [why|its written_one] eqn:P.
    + specialize (IH room (S index) number taken).
      destruct (choose same look make room (S index) number taken rest) as (refused, asked). exact IH.
    + specialize (IH (pred room) (S index) (S number) (its :: taken)).
      destruct (choose same look make (pred room) (S index) (S number) (its :: taken) rest) as (refused, asked).
      apply taken_means in P. destruct P as (_ & T & _). destruct IH as (N & F).
      cbn [snd map fst] in *. split.
      * constructor; [|exact N]. intros I. specialize (F its I). cbn [existsb] in F.
        assert (R : same its its = true) by (apply same_is_equal; reflexivity). rewrite R in F. discriminate F.
      * intros which [<- | I]; [exact T|]. specialize (F which I). cbn [existsb] in F.
        apply orb_false_iff in F. exact (proj2 F).
Qed.

(** Each question of the author is either asked or refused with a reason. *)
Theorem every_question_is_accounted_for :
  forall drafts room index number taken,
    length (fst (choose same look make room index number taken drafts))
    + length (snd (choose same look make room index number taken drafts)) = length drafts.
Proof.
  intros drafts. induction drafts as [|one rest IH]; intros room index number taken; cbn [choose].
  - reflexivity.
  - destruct (place_of same look make room index number taken one) as [why|which written_one].
    + specialize (IH room (S index) number taken).
      destruct (choose same look make room (S index) number taken rest) as (refused, asked).
      cbn [fst snd length] in *. lia.
    + specialize (IH (pred room) (S index) (S number) (which :: taken)).
      destruct (choose same look make (pred room) (S index) (S number) (which :: taken) rest) as (refused, asked).
      cbn [fst snd length] in *. lia.
Qed.

(** A reason to refuse is always true: the quiz really is full, it really asks
    about that item, or the check really failed. *)
Theorem a_question_is_refused_only_for_its_reason :
  forall drafts room index number taken at_ why,
    In (at_, why) (fst (choose same look make room index number taken drafts)) ->
    match why with
    | One_too_many => length (snd (choose same look make room index number taken drafts)) = room
    | Asked_already which =>
      existsb (same which) taken = true
      \/ In which (map fst (snd (choose same look make room index number taken drafts)))
    | Is_unfit reason_given => exists one, In one drafts /\ look at_ one = Unfit reason_given
    | Is_unreadable reason_given =>
      exists one its found place_in_quiz, In one drafts /\ make place_in_quiz its found one = Unreadable reason_given
    end.
Proof.
  intros drafts. induction drafts as [|one rest IH]; intros room index number taken at_ why I; [destruct I|].
  cbn [choose] in *.
  destruct (place_of same look make room index number taken one) as [now|its written_one] eqn:P.
  - specialize (IH room (S index) number taken at_ why).
    pose proof (never_more_than_asked_for rest room (S index) number taken) as Most.
    destruct (choose same look make room (S index) number taken rest) as (refused, asked).
    cbn [fst snd] in *. destruct I as [E | I].
    + injection E as <- <-. unfold place_of in P.
      destruct (look index one) as [bad|which found] eqn:L.
      { injection P as <-. exists one. split; [left; reflexivity | exact L]. }
      destruct room as [|less]; [injection P as <-; lia|].
      destruct (existsb (same which) taken) eqn:T; [injection P as <-; left; exact T|].
      destruct (make number which found one) as [bad|made] eqn:M; [|discriminate P].
      injection P as <-. exists one, which, found, number. split; [left; reflexivity | exact M].
    + specialize (IH I). destruct why as [bad| |which|bad].
      * destruct IH as (other & O & L). exists other. split; [right; exact O | exact L].
      * exact IH.
      * exact IH.
      * destruct IH as (other & which & found & spot & O & L). exists other, which, found, spot.
        split; [right; exact O | exact L].
  - specialize (IH (pred room) (S index) (S number) (its :: taken) at_ why).
    destruct (choose same look make (pred room) (S index) (S number) (its :: taken) rest) as (refused, asked).
    apply taken_means in P. destruct P as (R & _ & _). cbn [fst snd] in *. specialize (IH I).
    destruct why as [bad| |which|bad].
    + destruct IH as (other & O & L). exists other. split; [right; exact O | exact L].
    + cbn [length]. lia.
    + cbn [existsb map fst] in *. destruct IH as [T | O].
      * apply orb_true_iff in T. destruct T as [T | T]; [|left; exact T].
        apply same_is_equal in T. right. left. symmetry. exact T.
      * right. right. exact O.
    + destruct IH as (other & which & found & spot & O & L). exists other, which, found, spot.
      split; [right; exact O | exact L].
Qed.

(** The questions are numbered one after another, with none left out. Each is a
    question of the author that passed the check, about the item that the check
    named. *)
Theorem questions_are_numbered_in_order :
  forall drafts room index number taken spot which written_one,
    nth_error (snd (choose same look make room index number taken drafts)) spot = Some (which, written_one) ->
    exists at_ one found, nth_error drafts at_ = Some one
      /\ look (index + at_) one = Fits which found
      /\ make (number + spot) which found one = Readable written_one.
Proof.
  intros drafts. induction drafts as [|one rest IH]; intros room index number taken spot which written_one H.
  - destruct spot; discriminate H.
  - cbn [choose] in H. destruct (place_of same look make room index number taken one) as [why|its made] eqn:P.
    + specialize (IH room (S index) number taken spot which written_one).
      destruct (choose same look make room (S index) number taken rest) as (refused, asked).
      destruct (IH H) as (at_ & other & found & O & L & M). exists (S at_), other, found.
      split; [exact O|]. rewrite Nat.add_succ_r. split; [exact L | exact M].
    + specialize (IH (pred room) (S index) (S number) (its :: taken)).
      destruct (choose same look make (pred room) (S index) (S number) (its :: taken) rest) as (refused, asked).
      cbn [snd] in *. destruct spot as [|spot]; cbn [nth_error] in H.
      * injection H as <- <-. apply taken_means in P. destruct P as (_ & _ & found & L & M).
        exists 0, one, found. rewrite !Nat.add_0_r. split; [reflexivity|]. split; [exact L | exact M].
      * destruct (IH spot which written_one H) as (at_ & other & found & O & L & M).
        exists (S at_), other, found. split; [exact O|]. rewrite !Nat.add_succ_r. split; [exact L | exact M].
Qed.

End What_is_chosen.

(** A quiz is shown whole or not at all, and never without a question. *)
Theorem a_quiz_is_asked_whole :
  forall (question : Type) (fits : list question -> bool) asked,
    (when_chosen fits asked = Ask_them <-> asked <> [] /\ fits asked = true)
    /\ (when_chosen fits asked = No_question_left <-> asked = []).
Proof.
  intros question fits asked. destruct asked as [|one rest]; cbn [when_chosen].
  - split; split; intros H; try discriminate H; try reflexivity.
    destruct H as (H & _). contradiction H. reflexivity.
  - destruct (fits (one :: rest)); split; split; intros H; try discriminate H; try reflexivity;
      try (split; [discriminate | reflexivity]); destruct H as (_ & H); discriminate H.
Qed.
