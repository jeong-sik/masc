(** What four suites decide about one quiz, taken together.

    [record_reading] says which record is read next, [quiz_questions] which
    questions of the author can be asked, [quiz_course] how a quiz goes on, and
    [quiz_grades] what an answer is worth. The worker of the operator quiz
    (lib/operator_quiz) hands what one of them says to the next one. These are
    the sentences that none of the four can say alone.

    One worker writes the log, one write after another. A write that is cut
    keeps its first whole lines ([Addon_records.Log.append]). *)

From Stdlib Require Import List Bool Arith Lia Permutation.
From MascQuizQuestions Require QuizQuestionLaws.
From MascRecordReading Require RecordReadingLaws.
From MascQuizCourse Require QuizCourseLaws.
From MascQuizGrades Require QuizGradeLaws.
Import ListNotations.
Module Q := QuizQuestionLaws.
Module R := RecordReadingLaws.
Module C := QuizCourseLaws.
Module G := QuizGradeLaws.

(** ---- One item, one question on the screen ---- *)

Section Asking.
Context {text id cite item record source question reason answer failure name : Type}.
Variable same_id : id -> id -> bool.
Variable is_blank : text -> bool.
Variable quotes_nothing : cite -> bool.
Variable holds : record -> cite -> bool.
Variable taken_from : record -> cite -> source.
Variable is_the_same : cite -> source -> bool.
Variable same : item -> item -> bool.
Hypothesis id_is_equal : forall a b, same_id a b = true <-> a = b.
Hypothesis item_is_equal : forall a b, same a b = true <-> a = b.

(** A quiz of the log: where it stands, and the item of each of its questions. *)
Record quiz := A_quiz { stands : C.state answer failure name; about : list item }.

(** An item that was asked before, with what it was asked with. *)
Abbreviation asked_before := (item * list source)%type.

Definition asks (one : quiz) (which : asked_before) : bool :=
  existsb (fun its => same its (fst which)) (about one).

(** [Operator_quiz_store.history]. The author is told of this list, and a
    question that asks an item again is looked up in it. *)
Definition history (others : list quiz) (items : list asked_before) : list asked_before :=
  C.free_to_ask stands asks others items.

Definition known (others : list quiz) (items : list asked_before) (which : item) : option (list source) :=
  option_map snd (find (fun one => same (fst one) which) (history others items)).

(** One question of the author, as [Operator_quiz_flow.deliver_drafts] looks at
    it. [new_item]: the item that a question starts when it asks none again. *)
Definition look (sources_of : item -> option (list source)) (record_of : cite -> option record)
    (new_item : nat -> item) (index : nat) (one : Q.draft text id cite item)
    : C.looked item (list source) (Q.fault cite item) :=
  match Q.check same_id is_blank quotes_nothing record_of holds taken_from is_the_same sources_of one with
  | Q.Fit found => C.Fits (match Q.asks_again one with Some which => which | None => new_item index end) found
  | Q.Unfit why => C.Unfit why
  end.

Abbreviation maker := (nat -> item -> list source -> Q.draft text id cite item -> C.written question (Q.fault cite item)).

(** The questions that a quiz asks. *)
Definition chosen (others : list quiz) (items : list asked_before) (record_of : cite -> option record)
    (new_item : nat -> item) (make : maker) (questions : nat) (drafts : list (Q.draft text id cite item))
    : list (item * question) :=
  snd (C.choose same (look (known others items) record_of new_item) make questions 0 1 [] drafts).

(** Every question that the operator sees passed the check, and it is asked about
    the item and with the sources that were checked. *)
Theorem a_question_is_asked_as_it_was_checked :
  forall others items record_of new_item (make : maker) questions drafts spot which written_one,
    nth_error (chosen others items record_of new_item make questions drafts) spot = Some (which, written_one) ->
    exists index one found,
      nth_error drafts index = Some one
      /\ Q.check same_id is_blank quotes_nothing record_of holds taken_from is_the_same (known others items) one
         = Q.Fit found
      /\ which = match Q.asks_again one with Some again => again | None => new_item index end
      /\ make (S spot) which found one = C.Readable written_one.
Proof.
  intros others items record_of new_item make questions drafts spot which written_one H. unfold chosen in H.
  apply C.questions_are_numbered_in_order in H. destruct H as (index & one & found & D & L & M).
  cbn [Nat.add] in L, M. unfold look in L.
  destruct (Q.check same_id is_blank quotes_nothing record_of holds taken_from is_the_same (known others items) one)
    as [them|why] eqn:K; [|discriminate L].
  injection L as L1 L2. subst found. exists index, one, them.
  split; [exact D|]. split; [exact K|]. split; [symmetry; exact L1 | exact M].
Qed.

(** The items of the questions whose answer still counts. The host shows them to
    the operator. It can hold more: when it refuses at a later start what it
    showed before, the quiz fails, and the old questions stay on its list. No
    answer to them is graded. *)
Definition on_the_screen (quizzes : list quiz) : list item :=
  flat_map about (filter (fun one => C.waits_for_an_answer (stands one)) quizzes).

(** What can happen to the quizzes of one log. [items]: what the other quizzes
    asked about. [kept]: how many of the questions the log holds, when the write
    was cut. A new item belongs to no other quiz: [Operator_quiz_draft.item_id]
    makes its name from the session and the place of the question, and the log
    opens a session once. *)
Inductive happens : list quiz -> list quiz -> Prop :=
  | Another_opens : forall quizzes by_which,
      happens quizzes
        (map (fun one => A_quiz (C.when_another_opens by_which (stands one)) (about one)) quizzes
         ++ [A_quiz C.Writing []])
  | It_asks : forall before one after items record_of new_item (make : maker) questions drafts kept,
      C.still_writing (stands one) = true ->
      (forall index other, In other (before ++ after) -> ~ In (new_item index) (about other)) ->
      happens (before ++ one :: after)
        (before
         ++ A_quiz C.Asked
              (map fst (firstn kept (chosen (before ++ after) items record_of new_item make questions drafts)))
         :: after)
  | It_ends : forall before one after next,
      (exists what, C.when_answered what (stands one) = Some next)
      \/ (exists why, C.when_failed why (stands one) = Some next) ->
      happens (before ++ one :: after) (before ++ A_quiz next (about one) :: after).

Lemma screen_of_two : forall these those, on_the_screen (these ++ those) = on_the_screen these ++ on_the_screen those.
Proof. intros these those. unfold on_the_screen. rewrite filter_app, flat_map_app. reflexivity. Qed.

Lemma screen_of_one :
  forall one rest,
    on_the_screen (one :: rest) = (if C.waits_for_an_answer (stands one) then about one else []) ++ on_the_screen rest.
Proof.
  intros one rest. unfold on_the_screen. cbn [filter]. destruct (C.waits_for_an_answer (stands one)); reflexivity.
Qed.

(** Whatever the log holds, a quiz asks about its own new items and about items
    that no question on the screen is about. *)
Lemma asked_about :
  forall others items record_of new_item (make : maker) questions drafts which,
    In which (map fst (chosen others items record_of new_item make questions drafts)) ->
    (exists index, which = new_item index) \/ ~ In which (on_the_screen others).
Proof.
  intros others items record_of new_item make questions drafts which I.
  apply in_map_iff in I. destruct I as ((its, written_one) & E & I). cbn [fst] in E. subst its.
  apply In_nth_error in I. destruct I as (spot & N).
  apply a_question_is_asked_as_it_was_checked in N. destruct N as (index & one & found & _ & K & W & _).
  destruct (Q.asks_again one) as [again|] eqn:A; [|left; exists index; exact W]. subst which. right.
  apply Q.what_fits in K. destruct K as (_ & _ & _ & before & _ & B). rewrite A in B. unfold known in B.
  destruct (find (fun it => same (fst it) again) (history others items)) as [(its, them)|] eqn:F; [|discriminate B].
  apply find_some in F. destruct F as (F & S). cbn [fst] in S. apply item_is_equal in S. subst its.
  unfold history in F.
  apply (proj1 (C.only_an_item_that_waits_is_left_out _ _ _ _ _ unit stands (fun _ => None) asks others items _)) in F.
  destruct F as (_ & Free). intros Seen. unfold on_the_screen in Seen. apply in_flat_map in Seen.
  destruct Seen as (other & O & T). apply filter_In in O. destruct O as (O & Waits).
  apply (Free other O).
  - unfold asks. cbn [fst]. apply existsb_exists. exists again. split; [exact T | apply item_is_equal; reflexivity].
  - destruct (stands other); try discriminate Waits. reflexivity.
Qed.

(** No two questions whose answers count are about one item. So the answer to
    one question never shows the key or the sources of another that still waits.
    The screen is empty before the first quiz, and everything that happens keeps
    this. *)
Theorem no_item_waits_on_the_screen_twice :
  forall quizzes later, happens quizzes later -> NoDup (on_the_screen quizzes) -> NoDup (on_the_screen later).
Proof.
  intros quizzes later H N.
  destruct H as [quizzes by_which
                |before one after items record_of new_item make questions drafts kept W New
                |before one after next Ends].
  - assert (Same : on_the_screen (map (fun one => A_quiz (C.when_another_opens by_which (stands one)) (about one)) quizzes)
                   = on_the_screen quizzes).
    { clear N. induction quizzes as [|one rest IH]; [reflexivity|]. cbn [map]. rewrite !screen_of_one, IH.
      cbn [stands about]. destruct (stands one); reflexivity. }
    rewrite screen_of_two, Same. unfold on_the_screen at 2. cbn. rewrite app_nil_r. exact N.
  - rewrite screen_of_two, screen_of_one in N |- *. cbn [stands about C.waits_for_an_answer].
    assert (Quiet : C.waits_for_an_answer (stands one) = false) by (destruct (stands one); try discriminate W; reflexivity).
    rewrite Quiet in N. cbn [app] in N. rewrite <- screen_of_two in N.
    set (all := chosen (before ++ after) items record_of new_item make questions drafts) in *.
    assert (Part : exists lost, map fst all = map fst (firstn kept all) ++ lost)
      by (exists (map fst (skipn kept all)); rewrite <- map_app, firstn_skipn; reflexivity).
    destruct Part as (lost & Part).
    assert (Once : NoDup (map fst (firstn kept all))).
    { apply (NoDup_app_remove_r _ lost). rewrite <- Part.
      exact (proj1 (C.no_item_twice_in_one_quiz same item_is_equal
                      (look (known (before ++ after) items) record_of new_item) make drafts questions 0 1 [])). }
    apply (Permutation_NoDup (Permutation_app_swap_app _ _ _)). rewrite <- screen_of_two.
    apply NoDup_app; [exact Once | exact N|]. intros which I Seen.
    assert (All : In which (map fst all)) by (rewrite Part; apply in_app_iff; left; exact I).
    apply asked_about in All. destruct All as [(index & ->) | Not]; [|exact (Not Seen)].
    unfold on_the_screen in Seen. apply in_flat_map in Seen. destruct Seen as (other & O & T).
    apply filter_In in O. exact (New index other (proj1 O) T).
  - rewrite screen_of_two, screen_of_one in N |- *. cbn [stands about].
    assert (Quiet : C.waits_for_an_answer next = false).
    { destruct Ends as [(what & E) | (why & E)]; destruct (stands one); try discriminate E; injection E as <-;
        reflexivity. }
    rewrite Quiet. cbn [app].
    apply (Permutation_NoDup (Permutation_app_swap_app _ _ _)) in N. exact (NoDup_app_remove_l _ _ N).
Qed.

(** The key as [Operator_quiz_draft.posed] keeps it and [Operator_quiz_grading]
    reads it. *)
Definition key_of (one : Q.draft text id cite item) : G.key id :=
  match Q.way_to_answer one with
  | Q.One_choice | Q.Some_choices => G.Choices (Q.key one)
  | Q.In_words => G.Points
  end.

(** What the operator can choose: some of the choices, and one of them where the
    question is for one choice. *)
Definition can_be_chosen (one : Q.draft text id cite item) (these : list id) : Prop :=
  these <> [] /\ incl these (Q.choices one) /\ (Q.way_to_answer one = Q.One_choice -> length these = 1).

(** A question with choices never grades every choice the same: one that can be
    made is right, and one that can be made is wrong. *)
Theorem a_question_with_choices_can_be_right_and_wrong :
  forall sources_of record_of one found,
    Q.check same_id is_blank quotes_nothing record_of holds taken_from is_the_same sources_of one = Q.Fit found ->
    Q.way_to_answer one <> Q.In_words ->
    (exists these, can_be_chosen one these /\ G.by_key same_id (G.Chose these) (key_of one) = G.Worth G.Correct)
    /\ (exists these, can_be_chosen one these /\ G.by_key same_id (G.Chose these) (key_of one) = G.Worth G.Incorrect).
Proof.
  intros sources_of record_of one found K W.
  destruct (Q.a_question_with_choices_can_be_answered _ _ _ _ _ _ _ _ id_is_equal one found K W)
    as (Two & Apart & Some_key & Once & Among & Single).
  assert (Key : key_of one = G.Choices (Q.key one))
    by (unfold key_of; destruct (Q.way_to_answer one); [reflexivity | reflexivity | contradiction W; reflexivity]).
  rewrite Key. split.
  - exists (Q.key one). split.
    + split; [exact Some_key|]. split; [exact Among|]. intros Way.
      destruct (Single Way) as (right & _ & -> & _). reflexivity.
    + apply (proj1 (G.a_choice_counts_in_any_order id same_id id_is_equal (Q.key one) (Q.key one))).
      intros which. reflexivity.
  - assert (Wrong : exists which, In which (Q.choices one) /\ ~ (forall it, In it [which] <-> In it (Q.key one))).
    { destruct (Q.key one) as [|k [|k' more]] eqn:Ks; [contradiction Some_key; reflexivity| |].
      - destruct (Q.choices one) as [|c [|c' others]]; [cbn in Two; lia | cbn in Two; lia|].
        destruct (same_id c k) eqn:S.
        + apply id_is_equal in S. subst c. exists c'. split; [right; left; reflexivity|]. intros Same.
          assert (E : In c' [k]) by (apply Same; left; reflexivity). destruct E as [E | []]. subst c'.
          inversion Apart as [|x l Not _]. apply Not. left. reflexivity.
        + exists c. split; [left; reflexivity|]. intros Same.
          assert (E : In c [k]) by (apply Same; left; reflexivity). destruct E as [E | []]. subst c.
          rewrite (proj2 (id_is_equal k k) eq_refl) in S. discriminate S.
      - exists k. split; [apply Among; left; reflexivity|]. intros Same.
        assert (E : In k' [k]) by (apply Same; right; left; reflexivity). destruct E as [E | []]. subst k'.
        inversion Once as [|x l Not _]. apply Not. left. reflexivity. }
    destruct Wrong as (which & I & Differs). exists [which]. split.
    + split; [discriminate|]. split; [intros it [<- | []]; exact I | intros _; reflexivity].
    + destruct (G.a_choice_counts_in_any_order id same_id id_is_equal [which] (Q.key one)) as (Right & [Yes | No]).
      * contradiction Differs. apply Right. exact Yes.
      * exact No.
Qed.

End Asking.

(** The first quiz still waits for an answer about item 7, and the author of the
    second one asks item 7 again. If every item of the other quizzes could be
    asked again, both questions would be on the screen, and the answer to one
    would show the key of the other. *)
Example an_item_that_waits_is_asked_again_after_its_answer :
  let again := {| Q.words := [tt]; Q.way_to_answer := Q.One_choice; Q.choices := [1; 2]; Q.key := [1];
                  Q.points := []; Q.quotes := ([] : list unit); Q.asks_again := Some 7 |} in
  let look_in := fun known =>
    look Nat.eqb (fun _ => false) (fun _ => false) (fun (_ _ : unit) => true) (fun (_ _ : unit) => tt)
      (fun _ _ => true) known (fun _ => None) (fun index => index) in
  let make := fun _ which (_ : list unit) _ => C.Readable which in
  let ask := fun known => C.choose Nat.eqb (look_in known) make 5 0 1 [] [again] in
  let first := fun stands : C.state unit unit nat => [A_quiz stands [7]] in
  let items := [(7, [tt])] in
  let every_item := fun which => option_map snd (find (fun one => Nat.eqb (fst one) which) items) in
  ask (known Nat.eqb (first C.Asked) items) = ([(0, C.Is_unfit (Q.Asks_again_what_is_not_there 7))], [])
  /\ ask (known Nat.eqb (first (C.Answered tt)) items) = ([], [(7, 7)])
  /\ ask every_item = ([], [(7, 7)])
  /\ on_the_screen (first C.Asked ++ [A_quiz C.Asked (map fst (snd (ask every_item)))]) = [7; 7].
Proof. repeat split. Qed.

(** ---- What was missed comes back ---- *)

(** [tries]: how the answers about an item went, the latest first
    ([Operator_quiz_grading.tries]). *)
Definition is_missed {item : Type} (tries : item -> list G.verdict) (one : item) : bool := G.owed (tries one).

(** Leaving out the items on the screen hides nothing else. An item that was
    missed is told to the author in every request, also in one that was cut down
    because the first was too large. *)
Theorem a_missed_item_is_told_unless_it_waits :
  forall (quiz item answer failure name : Type) (state_of : quiz -> C.state answer failure name)
         (asks : quiz -> item -> bool) (tries : item -> list G.verdict) quizzes items how one latest older,
    In one items -> tries one = latest :: older -> G.missed latest = true ->
    (forall this, In this quizzes -> asks this one = true -> C.waits_for_an_answer (state_of this) = false) ->
    In one (C.told (is_missed tries) how (C.free_to_ask state_of asks quizzes items)).
Proof.
  intros quiz item answer failure name state_of asks tries quizzes items how one latest older I T M Free.
  assert (F : In one (C.free_to_ask state_of asks quizzes items)).
  { apply (C.only_an_item_that_waits_is_left_out _ _ _ _ _ unit state_of (fun _ => None)). split; [exact I|].
    intros this Q A W. specialize (Free this Q A). destruct (state_of this); try discriminate W. discriminate Free. }
  destruct how; cbn [C.told]; [exact F|]. apply filter_In. split; [exact F|].
  unfold is_missed. rewrite T. exact M.
Qed.

(** ---- A write that was cut ---- *)

Section The_last_read.
Context {source place file rest grant request answer failure name : Type}.
Variable same_source : source -> source -> bool.
Variable same_file : file -> file -> bool.
Variable name_of : grant -> source.

Abbreviation read := (R.asked_for source place file * R.came place file rest)%type.

(** The lines that a quiz gets while it is written. *)
Inductive line :=
  | It_read (what : read)
  | The_author_is_asked (which : request)
  | What_the_author_is_told
  | It_failed (why : failure).

(** What [Operator_quiz_session.fold] keeps of them. *)
Record written := Written {
  stands_at : C.state answer failure name;
  latest : option request;
  reads : list read
}.

Definition with_line (one : written) (next : line) : written :=
  match next with
  | It_read what => Written (stands_at one) (latest one) (reads one ++ [what])
  | The_author_is_asked which => Written (stands_at one) (Some which) (reads one)
  | What_the_author_is_told => one
  | It_failed why =>
    Written (match C.when_failed why (stands_at one) with Some ended => ended | None => stands_at one end)
      (latest one) (reads one)
  end.

(** What is left when only the first [kept] lines of one write reached the log. *)
Definition when_cut (one : written) (kept : nat) (lines : list line) : written :=
  fold_left with_line (firstn kept lines) one.

Abbreviation next_read := (@R.next_read source place file rest same_source same_file grant name_of).

(** Whether [Operator_quiz_listing] asks the host for something for this quiz. *)
Definition goes_on (granted : list grant) (one : written) : bool :=
  match C.wanted (stands_at one) (latest one) with
  | Some C.The_next_record => match next_read granted (reads one) with Some _ => true | None => false end
  | Some (C.The_questions _ | C.The_grades | C.The_answer) => true
  | None => false
  end.

(** The write that holds the last read can be cut anywhere. When it asks the
    author, the quiz goes on. When it says why there will be no question, the
    quiz goes on or ends with that reason, except when the log kept the read and
    lost the reason. Nothing is left to read then, and the quiz stays [Writing]
    until another one replaces it. *)
Theorem a_cut_write_loses_at_most_a_reason :
  forall granted one what kept,
    C.still_writing (stands_at one) = true -> goes_on granted one = true ->
    (forall which,
       goes_on granted (when_cut one kept
         (C.with_the_last_read (It_read what) (C.The_request (The_author_is_asked which) [What_the_author_is_told])))
       = true)
    /\ (forall why,
          let left := when_cut one kept (C.with_the_last_read (It_read what) (C.The_reason (It_failed why))) in
          goes_on granted left = true
          \/ stands_at left = C.Failed why
          \/ (kept = 1 /\ next_read granted (reads one ++ [what]) = None)).
Proof.
  intros granted one what kept W On. destruct one as [now asked these]. cbn [stands_at reads] in *.
  destruct now; try discriminate W. split.
  - intros which. destruct kept as [|[|[|kept]]]; [exact On | reflexivity | reflexivity | destruct kept; reflexivity].
  - intros why. destruct kept as [|[|kept]].
    + left. exact On.
    + unfold when_cut, goes_on. cbn. destruct asked; [left; reflexivity|].
      destruct (next_read granted (these ++ [what])); [left; reflexivity | right; right; split; reflexivity].
    + right. left. destruct kept; reflexivity.
Qed.

End The_last_read.

(** Were the last read written before the request, a cut between them would leave
    a quiz that is still written and that nothing is asked for. The source has
    one page. *)
Example the_read_first_would_stop_the_quiz :
  let page := (R.A_page_of tt 0, R.A_whole_page 1 true ([] : list nat)) in
  let start := Written (C.Writing : C.state unit unit nat) (None : option nat) [] in
  let left := when_cut start 1 [It_read page; The_author_is_asked 5; What_the_author_is_told] in
  let on := goes_on (rest := unit) (fun _ _ => true) Nat.eqb (fun _ : unit => tt) [tt] in
  on start = true /\ on left = false /\ stands_at left = C.Writing.
Proof. repeat split. Qed.

(** ---- Where the next quiz starts to read ---- *)

Section The_next_quiz.
Context {source place file rest answer failure name : Type}.
Variable same_source : source -> source -> bool.
Variable same_place : place -> place -> bool.
Hypothesis place_is_equal : forall a b, same_place a b = true <-> a = b.

Abbreviation read := (R.asked_for source place file * R.came place file rest)%type.

(** Whether a quiz posed a question, which [Operator_quiz_store.next_read] hands
    to [look_back] for each earlier quiz. *)
Definition it_asked (happened : list (C.happening answer failure name)) : bool :=
  existsb (fun one => match one with
                      | C.Posed => true
                      | C.Worked | C.Could_not _ | C.Answer_came _ | C.Another_opened _ => false
                      end) happened.

Lemma a_quiz_that_asked_was_not_replaced :
  forall (happened : list (C.happening answer failure name)) now,
    C.goes C.Writing happened = Some now -> it_asked happened = true ->
    now <> C.Writing /\ (forall by_which, now <> C.Superseded by_which).
Proof.
  intros happened. induction happened as [|one rest_of IH]; intros now H A; [discriminate A|].
  destruct one as [| |why|what|other]; cbn in H, A; try discriminate H.
  - exact (IH now H A).
  - apply C.a_question_on_the_screen_stays in H.
    destruct H as [-> | [(what & _ & ->) | (why & _ & ->)]]; split; discriminate.
  - apply C.an_ended_quiz_never_changes in H; [|reflexivity]. subst now. split; discriminate.
  - assert (Quiet : forall left : list (C.happening answer failure name),
                      C.goes (C.Superseded other) left = Some now -> it_asked left = false).
    { intros left. induction left as [|next more Same]; intros G; [reflexivity|].
      destruct next; cbn in G |- *; try discriminate G. exact (Same G). }
    destruct (eq_true_false_abs _ A (Quiet rest_of H)).
Qed.

(** The next quiz starts where an earlier one that asked its questions stopped.
    A quiz that was replaced before it asked is passed over, so its records are
    read again. A quiz that asked is passed over only when the host refused the
    place where it stopped. [earlier]: what happened to each earlier quiz and
    what it read, the latest first. *)
Theorem the_next_quiz_starts_after_one_that_asked :
  forall whose (earlier : list (list (C.happening answer failure name) * list read)) from,
    (forall one, In one earlier -> exists now, C.goes C.Writing (fst one) = Some now) ->
    R.start_of same_source same_place whose [] (map (fun one => (it_asked (fst one), snd one)) earlier) = Some from ->
    exists later one older now,
      earlier = later ++ one :: older
      /\ C.goes C.Writing (fst one) = Some now
      /\ now <> C.Writing /\ (forall by_which, now <> C.Superseded by_which)
      /\ (exists ended names, R.last_of (R.pages_of same_source whose (snd one)) = Some (from, ended, names))
      /\ (forall other where_ ended names, In other later -> it_asked (fst other) = true ->
            R.last_of (R.pages_of same_source whose (snd other)) = Some (where_, ended, names) ->
            In where_ (flat_map (fun this => R.refused_of same_source whose (snd this)) later)).
Proof.
  intros whose earlier from Real H.
  apply (R.a_session_starts_where_the_last_one_stopped _ _ place_is_equal) in H.
  destruct H as (later & session & older & E & (Asked & Stopped) & _ & Passed).
  apply map_eq_app in E. destruct E as (later' & others & E1 & E2 & E3). subst earlier later.
  destruct others as [|one older']; [discriminate E3|]. cbn [map] in E3. injection E3 as E4 E5. subst session older.
  cbn [fst snd] in Asked, Stopped.
  destruct (Real one) as (now & Goes); [apply in_app_iff; right; left; reflexivity|].
  exists later', one, older', now. split; [reflexivity|]. split; [exact Goes|].
  destruct (a_quiz_that_asked_was_not_replaced (fst one) now Goes Asked) as (Not_writing & Not_replaced).
  split; [exact Not_writing|]. split; [exact Not_replaced|]. split; [exact Stopped|].
  intros other where_ ended names I A L.
  specialize (Passed (it_asked (fst other), snd other) where_).
  unfold R.refused_in in Passed. rewrite flat_map_concat_map, map_map, <- flat_map_concat_map in Passed.
  apply Passed; [apply (in_map (fun this => (it_asked (fst this), snd this))); exact I|].
  split; [exact A | exists ended, names; exact L].
Qed.

End The_next_quiz.

(** ---- A judgment lands on the question that it names ---- *)

Section Naming.
Context {quiz ask word id request answer failure name : Type}.
Variable same_quiz : quiz -> quiz -> bool.
Variable same_ask : ask -> ask -> bool.
Variable same_word : word -> word -> bool.
Variable same_id : id -> id -> bool.
Hypothesis quiz_is_equal : forall a b, same_quiz a b = true <-> a = b.
Hypothesis ask_is_equal : forall a b, same_ask a b = true <-> a = b.
Hypothesis word_is_equal : forall a b, same_word a b = true <-> a = b.

(** A question that a quiz posed: the ask that shows it, and its name there. *)
Record posed := { of_quiz : quiz; under : ask; called : word }.

(** The quiz that an ask belongs to. The questions are given newest first. *)
Definition owner (log : list posed) (which : ask) : option quiz :=
  option_map of_quiz (find (fun one => same_ask (under one) which) log).

Definition of_the_same_quiz (log : list posed) (one : posed) : list posed :=
  filter (fun old => same_quiz (of_quiz old) (of_quiz one)) log.

(** The questions that a log can hold: [may_pose] let each of them in, with what
    [Operator_quiz_session.pose] tells it about the questions before. *)
Inductive can_hold : list posed -> Prop :=
  | Nothing_posed : can_hold []
  | One_more_question : forall log one (now next : C.state answer failure name),
      can_hold log ->
      C.may_pose now (option_map (same_quiz (of_quiz one)) (owner log (under one)))
        (forallb (fun old => same_ask (under old) (under one)) (of_the_same_quiz log one))
        (existsb (fun old => same_word (called old) (called one)) (of_the_same_quiz log one))
      = C.Pose_it next ->
      can_hold (one :: log).

(** A line about a grade names an ask and a question. The quiz of the ask keeps
    it, and it is found there by the name of the question
    ([Operator_quiz_session.lines_of]). *)
Definition lines_of (log : list posed) (grading : list (ask * word * G.line request)) (one : posed)
    : list (G.line request) :=
  map snd (filter (fun this =>
      match owner log (fst (fst this)) with Some its => same_quiz its (of_quiz one) | None => false end
      && same_word (snd (fst this)) (called one)) grading).

Lemma a_question_has_its_own_name :
  forall log, can_hold log ->
    (forall one, In one log -> owner log (under one) = Some (of_quiz one))
    /\ (forall one other, In one log -> In other log -> of_quiz one = of_quiz other -> called one = called other ->
          one = other).
Proof.
  intros log H. induction H as [|log one now next H (Owned & Apart) P].
  - split; [intros one [] | intros one other []].
  - unfold C.may_pose in P. destruct (C.when_posed now) as [there|]; [|discriminate P].
    assert (Mine : forall old, In old log -> under old = under one -> of_quiz old = of_quiz one).
    { intros old I U. rewrite <- U, (Owned old I) in P. cbn [option_map] in P.
      destruct (same_quiz (of_quiz one) (of_quiz old)) eqn:S; [|discriminate P]. apply quiz_is_equal in S. auto. }
    assert (Fresh : forall old, In old log -> of_quiz old = of_quiz one -> called old <> called one).
    { intros old I Same Name.
      assert (B : existsb (fun this => same_word (called this) (called one)) (of_the_same_quiz log one) = true).
      { apply existsb_exists. exists old. split; [|apply word_is_equal; exact Name].
        apply filter_In. split; [exact I | apply quiz_is_equal; exact Same]. }
      rewrite B in P. destruct (option_map (same_quiz (of_quiz one)) (owner log (under one))) as [[|]|];
        try discriminate P; destruct (forallb _ _); discriminate P. }
    split.
    + intros this I. unfold owner. cbn [find]. destruct (same_ask (under one) (under this)) eqn:S.
      * cbn [option_map]. apply ask_is_equal in S. destruct I as [<- | I]; [reflexivity|].
        f_equal. symmetry. apply (Mine this I). auto.
      * destruct I as [<- | I]; [|exact (Owned this I)].
        rewrite (proj2 (ask_is_equal (under one) (under one)) eq_refl) in S. discriminate S.
    + intros this other [<- | I] [<- | J] Same Name; [reflexivity| | |exact (Apart this other I J Same Name)].
      * destruct (Fresh other J (eq_sym Same) (eq_sym Name)).
      * destruct (Fresh this I Same Name).
Qed.

(** A judgment changes the grade of the question that it names, and no other
    question of any quiz. Each quiz calls its questions q1, q2 and so on. *)
Theorem a_judgment_lands_on_one_question :
  forall log grading one other which how (given : G.response id) right,
    can_hold log -> In one log -> In other log ->
    let after := (under one, called one, G.Judged which how) :: grading in
    G.worth_of same_id given right (lines_of log after one) = G.Worth (G.judged how)
    /\ (one <> other ->
        G.worth_of same_id given right (lines_of log after other)
        = G.worth_of same_id given right (lines_of log grading other)
        /\ G.standing_of (lines_of log after other) = G.standing_of (lines_of log grading other)).
Proof.
  intros log grading one other which how given right H I J after.
  destruct (a_question_has_its_own_name log H) as (Owned & Apart). unfold after, lines_of. cbn [filter fst snd].
  rewrite (Owned one I). split.
  - rewrite (proj2 (quiz_is_equal _ _) eq_refl), (proj2 (word_is_equal _ _) eq_refl). reflexivity.
  - intros Two. destruct (same_quiz (of_quiz one) (of_quiz other)) eqn:S; [|split; reflexivity].
    destruct (same_word (called one) (called other)) eqn:T; [|split; reflexivity].
    apply quiz_is_equal in S. apply word_is_equal in T. destruct (Two (Apart one other I J S T)).
Qed.

End Naming.

(** Two quizzes can both have a question of the same name. *)
Example two_quizzes_name_their_questions_alike :
  can_hold (answer := unit) (failure := unit) (name := unit) Nat.eqb Nat.eqb Nat.eqb
    [{| of_quiz := 2; under := 20; called := 1 |}; {| of_quiz := 1; under := 10; called := 2 |};
     {| of_quiz := 1; under := 10; called := 1 |}].
Proof.
  repeat (apply (One_more_question _ _ _ _ _ C.Writing C.Asked); [|reflexivity]). apply Nothing_posed.
Qed.
