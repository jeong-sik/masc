(** Where a Keeper's conversation starts, and what may be shown of the one
    before it.

    A Keeper keeps its name when its history is cleared, and so do the stores
    beside that history: the saved messages, the chat, the failed calls, the
    summary and the results that arrive later. The session record is a file of
    the same kind. It names who wrote the text the conversation read, and a
    clear adds a line to it and takes none out.

    That one line does two things. It starts the record again, and it hides
    the rows that were there. Were they two writes, a crash between them could
    leave a guest's text in front of the model and the guest out of the
    record.

    [lib/keeper/keeper_session_record.ml] reads and writes the lines. Text of
    a conversation that ended could still reach a prompt in three ways, and
    [move] below has a constructor for each.

    - A store that outlives the clear keeps its rows, and its reader asks
      [shown] before it gives one ([Row_shown]): the saved messages in the
      excerpt of recent work, in the history search and in the status tail,
      the failed calls, the recent chat, and the room a channel fork is given.
    - A store is cut with the history, and its reader asks nothing: the stored
      turns and the summary ([History_cleared]), and what the Librarian works
      on ([Composition]).
    - Text enters with its writers, older than the clear or not
      ([Text_enters]): a chat line nobody has answered, and what the tools read
      from the chat record, Slack or Discord. The Keeper's own rows name no
      writer. A result that comes late ([Result_left]) and a row of the chat
      record that a tool gives back ([Row_read_back]) bring what [late_writers]
      says.

    [everybody_who_is_read_is_named] holds for all of them in any order. It
    speaks of a record that starts with the conversation. One that begins
    midway names [unknown] for what was read before it. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

Section Lines.
  (** A trace, a number (of a turn, or of a byte in the chat file), who wrote
      a text, and the name for whoever wrote what nobody noted down. *)
  Context {T N W : Type}.
  Variable same_trace : T -> T -> bool.
  Variable leb : N -> N -> bool.
  Variable unknown : W.

  (** A turn: the trace it ran in and its number there. A Keeper made again
      under the same name starts a new trace, and its numbers start again. *)
  Record turn := Turn
    { trace : T
    ; number : N
    }.

  (** The first turn that has not run, and where the next chat row goes. *)
  Record mark := Mark
    { next_turn : turn
    ; chat_end : N
    }.

  (** What a row says of when it was written: the turn that left it, and where
      it starts in the chat file. *)
  Record place := Place
    { in_turn : option turn
    ; in_chat : option N
    }.

  (** The lines of the session record.

      - [Started]: nothing was read before this line.
      - [Started_midway]: something was, and nobody noted who wrote it.
      - [Cleared at_ kept]: the conversation is over. The one that starts here
        holds text of [kept], which the clear left in place.
      - [Entered ws]: text of [ws] enters. The line is written first. *)
  Inductive line :=
    | Started
    | Started_midway
    | Cleared (at_ : mark) (kept : list W)
    | Entered (ws : list W).

  (** * Reading the file *)

  Definition opens (l : line) : bool :=
    match l with
    | Started => true
    | Started_midway => true
    | Cleared _ _ => false
    | Entered _ => false
    end.

  Fixpoint every_line (read : list (option line)) : option (list line) :=
    match read with
    | [] => Some []
    | None :: _ => None
    | Some l :: rest =>
      match every_line rest with
      | Some lines => Some (l :: lines)
      | None => None
      end
    end.

  (** The lines of a file that reads. A file with a line that does not decode,
      or one that does not begin with a start line, had text enter that no
      line names. *)
  Definition whole (read : list (option line)) : option (list line) :=
    match every_line read with
    | Some (l :: rest) => if opens l then Some (l :: rest) else None
    | Some [] => None
    | None => None
    end.

  (** The lines a record begins with. [nothing_before]: the name has no saved
      message, no stored turn, no client's session and no stored result. A store
      that goes by the name can still hold rows of a Keeper that had it before
      and was deleted, so the conversation starts at [at_], with the turn that
      begins the record. *)
  Definition first_lines (nothing_before : bool) (at_ : mark) : list line :=
    if nothing_before then [Started; Cleared at_ []] else [Started_midway].

  (** * Where the conversation starts *)

  Definition start_after (now : option mark) (l : line) : option mark :=
    match l with
    | Started => now
    | Started_midway => now
    | Cleared at_ _ => Some at_
    | Entered _ => now
    end.

  (** [None]: no clear was noted, so every row is the conversation's own. *)
  Definition start_of (lines : list line) : option mark :=
    fold_left start_after lines None.

  (** Whether turn [t] ran since [first], as far as the two can tell. Numbers
      compare inside one trace. Traces compare only for equality, so of the
      others only the running one is known to have begun after the clear. A
      trace between the two looks like one from before it, and its rows are
      hidden ([a_trace_in_between_is_hidden]). *)
  Definition ran_since (running : T) (first t : turn) : bool :=
    if same_trace (trace t) (trace first)
    then leb (number first) (number t)
    else same_trace (trace t) running.

  (** Whether a row belongs to the running conversation. A row that says
      nothing of when it was written does not once there was a clear. *)
  Definition shown (running : T) (now : option mark) (p : place) : bool :=
    match now with
    | None => true
    | Some m =>
      match in_turn p, in_chat p with
      | None, None => false
      | Some t, None => ran_since running (next_turn m) t
      | None, Some c => leb (chat_end m) c
      | Some t, Some c => ran_since running (next_turn m) t && leb (chat_end m) c
      end
    end.

  (** * Who wrote it *)

  (** Who wrote the text of the running conversation, and of those before. *)
  Record known := Known
    { here : list W
    ; earlier : list W
    }.

  Definition know (k : known) (l : line) : known :=
    match l with
    | Started => k
    | Started_midway => Known (unknown :: here k) (earlier k)
    | Cleared _ kept => Known kept (here k ++ earlier k)
    | Entered ws => Known (ws ++ here k) (earlier k)
    end.

  Definition known_of (lines : list line) : known :=
    fold_left know lines (Known [] []).

  (** Whose text a clear leaves in the conversation. [everything_went]: no
      message, no summary and no result that waits to be read is left. *)
  Definition kept_by_a_clear (everything_went : bool) (lines : list line) : list W :=
    if everything_went then [] else here (known_of lines).

  (** Whose names go on the record with text of this Keeper that comes back:
      the arguments of a call whose result arrives after its turn ended, a
      schedule's message, a chat row that a tool gives back. The model wrote it
      after it read its conversation, and it keeps no record of whose text that
      was. [p] says when it was written. When that was not in the running
      conversation, or nobody can say, everybody of the earlier ones comes
      along. *)
  Definition late_writers (running : T) (p : place) (lines : list line) : list W :=
    if shown running (start_of lines) p
    then []
    else earlier (known_of lines).

  (** ** What the lines say *)

  Lemma start_of_snoc lines l :
    start_of (lines ++ [l]) = start_after (start_of lines) l.
  Proof. unfold start_of. rewrite fold_left_app. reflexivity. Qed.

  Lemma known_of_snoc lines l :
    known_of (lines ++ [l]) = know (known_of lines) l.
  Proof. unfold known_of. rewrite fold_left_app. reflexivity. Qed.

  Lemma every_line_reads read lines :
    every_line read = Some lines <-> read = map Some lines.
  Proof.
    split.
    - revert lines. induction read as [|[l|] rest IH]; intros lines H.
      + inversion H. reflexivity.
      + simpl in H. destruct (every_line rest) as [ls|]; [| discriminate].
        inversion H. simpl. f_equal. exact (IH ls eq_refl).
      + discriminate.
    - intros H. subst read. induction lines as [|l rest IH]; [reflexivity |].
      simpl. rewrite IH. reflexivity.
  Qed.

  (** A file that reads begins with a start line and has no line missing. *)
  Theorem a_file_that_reads_is_whole read lines :
    whole read = Some lines ->
    read = map Some lines /\
    exists first rest, lines = first :: rest /\ opens first = true.
  Proof.
    unfold whole. destruct (every_line read) as [[|l rest]|] eqn:E;
      try discriminate.
    destruct (opens l) eqn:O; [| discriminate].
    intros H. inversion H. subst lines. split.
    - apply every_line_reads. exact E.
    - exists l, rest. split; [reflexivity | exact O].
  Qed.

  (** A line added to a file that reads leaves the lines before it as they
      were. *)
  Theorem a_line_added_changes_nothing_before_it read l lines :
    whole read = Some lines ->
    whole (read ++ [Some l]) = Some (lines ++ [l]).
  Proof.
    intros H. destruct (a_file_that_reads_is_whole read lines H)
      as [R [first [rest [L O]]]].
    unfold whole.
    assert (E : every_line (read ++ [Some l]) = Some (lines ++ [l])).
    { apply every_line_reads. rewrite R, map_app. reflexivity. }
    rewrite E, L. simpl. rewrite O. reflexivity.
  Qed.

  (** Only a clear moves the start. *)
  Theorem only_a_clear_starts_again lines l :
    start_of (lines ++ [l]) <> start_of lines ->
    exists at_ kept, l = Cleared at_ kept.
  Proof.
    rewrite start_of_snoc.
    destruct l; simpl; intros H; try (contradiction H; reflexivity).
    do 2 eexists. reflexivity.
  Qed.

  (** The file keeps every name. A clear only moves it from the running
      conversation to the earlier ones. *)
  Theorem no_line_forgets_a_writer lines l w :
    In w (here (known_of lines)) \/ In w (earlier (known_of lines)) ->
    In w (here (known_of (lines ++ [l])))
    \/ In w (earlier (known_of (lines ++ [l]))).
  Proof.
    rewrite known_of_snoc.
    destruct l; simpl; rewrite ?in_app_iff; tauto.
  Qed.

  (** While nothing was cleared, everything is shown and text that comes back
      puts nobody on the record. *)
  Theorem without_a_clear_nothing_changes running lines p :
    start_of lines = None ->
    shown running (start_of lines) p = true /\
    late_writers running p lines = [].
  Proof.
    intros H. unfold late_writers. rewrite H. split; reflexivity.
  Qed.

  (** Neither does text of the running conversation. *)
  Theorem text_of_this_conversation_adds_nobody running p lines :
    shown running (start_of lines) p = true ->
    late_writers running p lines = [].
  Proof. unfold late_writers. intros H. rewrite H. reflexivity. Qed.

  (** Text whose turn nobody noted brings everybody of the earlier
      conversations. The running trace has no part in it, so a host that
      cannot read that trace may count every turn as such a one. *)
  Theorem a_turn_nobody_noted_brings_everybody_earlier running lines :
    late_writers running (Place None None) lines = earlier (known_of lines).
  Proof.
    unfold late_writers, shown. destruct (start_of lines) eqn:S; [reflexivity |].
    symmetry. revert S. induction lines as [|l rest IH] using rev_ind; [reflexivity |].
    rewrite start_of_snoc, known_of_snoc.
    destruct l; cbn [start_after know earlier]; [exact IH | exact IH | discriminate | exact IH].
  Qed.
End Lines.

Arguments turn : clear implicits.
Arguments mark : clear implicits.
Arguments place : clear implicits.
Arguments line : clear implicits.
Arguments known : clear implicits.

(** * One Keeper's life

    Traces and numbers count up here. The host's trace ids only compare for
    equality, and [ran_since] asks no more of them. *)
Section Life.
  Context {W : Type}.
  Variable unknown : W.

  Local Abbreviation row_place := (place nat nat).
  Local Abbreviation file_line := (line nat nat W).

  (** A row that a turn left in some store. The model wrote it, or the host
      copied it, out of the text the conversation held: [from] names everybody
      who wrote that text. *)
  Record row := Row
    { written : row_place
    ; from : list W
    }.

  (** - [running], [spent]: the trace and the last turn number given out. A
        number is given out once, and before anything is written under it.
      - [chat]: where the chat file ends.
      - [summary]: who wrote what the summary holds.
      - [waiting]: who wrote each result that waits to be read.
      - [read]: who wrote what the model has in front of it. *)
  Record life := Life
    { file : list file_line
    ; running : nat
    ; spent : nat
    ; chat : nat
    ; rows : list row
    ; summary : list W
    ; waiting : list (list W)
    ; read : list W
    }.

  Definition born : life := Life [Started] 0 0 0 [] [] [] [].

  (** - [Made_again]: the Keeper is made again under the same name.
      - [Text_enters ws]: text of [ws] is read, or a call whose result [ws]
        writes is made. The names go on the record first.
      - [Row_left]: a turn leaves a row that names it.
      - [Chat_row_left size named]: it leaves one at the end of the chat file,
        which grows by at least one byte. [named]: the row names its turn.
      - [Chat_row_late n size]: a chat row made from the text of row [n], and
        stored only now. It names the turn that row [n] names. When row [n]
        names none, the new one tells nothing of when its text was read: the
        byte it starts at says when it was stored. A channel fork's answer is
        such a row.
      - [Row_shown n]: a prompt takes row [n], if the rule lets it.
      - [Row_read_back n]: a tool gives row [n] back, of whichever conversation
        it is. The names go on the record first.
      - [Result_left n known_turn]: the result of a call that is row [n] is
        put where the next turn finds it. [known_turn] says whether the result
        names the turn of its call.
      - [Results_read]: a turn reads the results that wait.
      - [Results_taken]: those results are done with.
      - [Summarized]: older text goes into the summary.
      - [Summary_shown]: a prompt takes the summary.
      - [History_cleared messages summary]: whether every message went, and
        whether the summary did.
      - [Clear_cut_short messages summary]: the same, and the line of the
        record was not written. *)
  Inductive move :=
    | Next_turn
    | Made_again
    | Text_enters (ws : list W)
    | Row_left
    | Chat_row_left (size : nat) (named : bool)
    | Chat_row_late (n size : nat)
    | Row_shown (n : nat)
    | Row_read_back (n : nat)
    | Result_left (n : nat) (known_turn : bool)
    | Results_read
    | Results_taken
    | Summarized
    | Summary_shown
    | History_cleared (messages_went summary_went : bool)
    | Clear_cut_short (messages_went summary_went : bool).

  Definition visible (l : life) (r : row) : bool :=
    shown Nat.eqb Nat.leb (running l) (start_of (file l)) (written r).

  Definition this_turn (l : life) : turn nat nat := Turn (running l) (spent l).

  Definition nothing_waits (l : life) : bool :=
    match waiting l with [] => true | _ :: _ => false end.

  Definition kept_now (l : life) (messages_went summary_went : bool) : list W :=
    kept_by_a_clear unknown (messages_went && summary_went && nothing_waits l) (file l).

  Definition step (l : life) (m : move) : life :=
    match m with
    | Next_turn =>
      Life (file l) (running l) (S (spent l)) (chat l) (rows l) (summary l)
        (waiting l) (read l)
    | Made_again =>
      Life (file l) (S (running l)) 0 (chat l) (rows l) (summary l) (waiting l)
        (read l)
    | Text_enters ws =>
      Life (file l ++ [Entered ws]) (running l) (spent l) (chat l) (rows l)
        (summary l) (waiting l) (ws ++ read l)
    | Row_left =>
      Life (file l) (running l) (spent l) (chat l)
        (rows l ++ [Row (Place (Some (this_turn l)) None) (read l)])
        (summary l) (waiting l) (read l)
    | Chat_row_left size named =>
      Life (file l) (running l) (spent l) (chat l + S size)
        (rows l ++
           [Row (Place (if named then Some (this_turn l) else None) (Some (chat l)))
              (read l)])
        (summary l) (waiting l) (read l)
    | Chat_row_late n size =>
      match nth_error (rows l) n with
      | Some r =>
        Life (file l) (running l) (spent l) (chat l + S size)
          (rows l ++
             [Row
                (Place (in_turn (written r))
                   (option_map (fun _ => chat l) (in_turn (written r))))
                (from r)])
          (summary l) (waiting l) (read l)
      | None => l
      end
    | Row_shown n =>
      match nth_error (rows l) n with
      | Some r =>
        if visible l r
        then Life (file l) (running l) (spent l) (chat l) (rows l) (summary l)
               (waiting l) (from r ++ read l)
        else l
      | None => l
      end
    | Row_read_back n =>
      match nth_error (rows l) n with
      | Some r =>
        Life
          (file l ++
             [Entered
                (late_writers Nat.eqb Nat.leb unknown (running l) (written r) (file l))])
          (running l) (spent l) (chat l) (rows l) (summary l) (waiting l)
          (from r ++ read l)
      | None => l
      end
    | Result_left n known_turn =>
      match nth_error (rows l) n with
      | Some r =>
        Life
          (file l ++
             [Entered
                (late_writers Nat.eqb Nat.leb unknown (running l)
                   (Place (if known_turn then in_turn (written r) else None) None)
                   (file l))])
          (running l) (spent l) (chat l) (rows l) (summary l)
          (from r :: waiting l) (read l)
      | None => l
      end
    | Results_read =>
      Life (file l) (running l) (spent l) (chat l) (rows l) (summary l)
        (waiting l) (concat (waiting l) ++ read l)
    | Results_taken =>
      Life (file l) (running l) (spent l) (chat l) (rows l) (summary l) []
        (read l)
    | Summarized =>
      Life (file l) (running l) (spent l) (chat l) (rows l) (read l ++ summary l)
        (waiting l) (read l)
    | Summary_shown =>
      Life (file l) (running l) (spent l) (chat l) (rows l) (summary l)
        (waiting l) (summary l ++ read l)
    | History_cleared messages_went summary_went =>
      (* The next turn gets a number of its own. *)
      Life
        (file l ++
           [Cleared (Mark (Turn (running l) (S (spent l))) (chat l))
              (kept_now l messages_went summary_went)])
        (running l) (S (spent l)) (chat l) (rows l)
        (if summary_went then [] else summary l) (waiting l)
        (if messages_went then [] else read l)
    | Clear_cut_short messages_went summary_went =>
      Life (file l) (running l) (spent l) (chat l) (rows l)
        (if summary_went then [] else summary l) (waiting l)
        (if messages_went then [] else read l)
    end.

  Definition live (moves : list move) : life := fold_left step moves born.

  (** ** Everybody who is read is named *)

  Definition named_here (l : life) : list W := here (known_of unknown (file l)).
  Definition named_ever (l : life) : list W :=
    named_here l ++ earlier (known_of unknown (file l)).

  Definition ran (l : life) (t : turn nat nat) : Prop :=
    trace t < running l \/ (trace t = running l /\ number t <= spent l).

  Definition was_written (l : life) (p : row_place) : Prop :=
    match in_turn p with Some t => ran l t | None => True end /\
    match in_chat p with Some c => c < chat l | None => True end.

  (** The running conversation left the row, by its turn when it names one and
      by its place in the chat file when it does not. *)
  Definition its_own (l : life) (p : row_place) : Prop :=
    match start_of (file l) with
    | None => True
    | Some m =>
      match in_turn p with
      | Some t => ran_since Nat.eqb Nat.leb (running l) (next_turn m) t = true
      | None => match in_chat p with Some c => chat_end m <= c | None => False end
      end
    end.

  Definition row_is_accounted (l : life) (r : row) : Prop :=
    was_written l (written r) /\
    (its_own l (written r) -> incl (from r) (named_here l)) /\
    incl (from r) (named_ever l).

  Definition start_is_past (l : life) : Prop :=
    match start_of (file l) with
    | None => True
    | Some m =>
      (trace (next_turn m) < running l
       \/ (trace (next_turn m) = running l /\ number (next_turn m) <= spent l))
      /\ chat_end m <= chat l
    end.

  Definition accounted (l : life) : Prop :=
    incl (read l) (named_here l) /\
    incl (summary l) (named_here l) /\
    incl (concat (waiting l)) (named_here l) /\
    Forall (row_is_accounted l) (rows l) /\
    start_is_past l.

  Lemma born_is_accounted : accounted born.
  Proof.
    unfold accounted, start_is_past, start_of. simpl.
    repeat split; auto using incl_nil_l.
  Qed.

  Lemma what_is_visible_is_its_own l r : visible l r = true -> its_own l (written r).
  Proof.
    unfold visible, shown, its_own. destruct (start_of (file l)) as [m|]; [| tauto].
    destruct (in_turn (written r)), (in_chat (written r)); try discriminate.
    - intros V. apply andb_prop in V. exact (proj1 V).
    - tauto.
    - intros V. apply Nat.leb_le in V. exact V.
  Qed.

  Lemma named_after_a_line x l added :
    file x = file l ++ [added] ->
    known_of unknown (file x) = know unknown (known_of unknown (file l)) added /\
    start_of (file x) = start_after (start_of (file l)) added.
  Proof.
    intros F. rewrite F. split; [apply known_of_snoc | apply start_of_snoc].
  Qed.

  (** Text that enters, whoever wrote it, keeps every row accounted for. *)
  Lemma entering_keeps_a_row l ws x r :
    file x = file l ++ [Entered ws] ->
    running x = running l -> spent x = spent l -> chat x = chat l ->
    row_is_accounted l r -> row_is_accounted x r.
  Proof.
    intros F R S C [U [H A]].
    destruct (named_after_a_line x l _ F) as [N K]. simpl in N, K.
    unfold row_is_accounted, was_written, ran, its_own, named_ever, named_here in *.
    rewrite N, K, R, S, C. simpl. split; [exact U | split].
    - intros V. apply incl_appr. exact (H V).
    - intros w I. specialize (A w I). rewrite !in_app_iff in *. tauto.
  Qed.

  (** Nothing that a turn does later than a row makes the row its own again. *)
  Lemma a_new_trace_keeps_a_row l x r :
    file x = file l -> running x = S (running l) -> chat x = chat l ->
    row_is_accounted l r -> row_is_accounted x r.
  Proof.
    intros F R C [U [H A]].
    unfold row_is_accounted, was_written, ran, its_own, named_ever, named_here in *.
    rewrite F, R, C. split; [| split; [| exact A]].
    - destruct U as [T O]. split; [| exact O].
      destruct (in_turn (written r)); [lia | exact I].
    - intros V. apply H. revert V.
      destruct (start_of (file l)) as [m|]; [| tauto].
      destruct (in_turn (written r)) as [t|]; [| tauto].
      unfold ran_since. destruct (Nat.eqb (trace t) (trace (next_turn m))); [tauto |].
      intros V. apply Nat.eqb_eq in V. exfalso. destruct U as [T _]. simpl in T. lia.
  Qed.

  Lemma a_new_number_keeps_a_row l x r :
    file x = file l -> running x = running l -> spent l <= spent x -> chat l <= chat x ->
    row_is_accounted l r -> row_is_accounted x r.
  Proof.
    intros F R S C [U B].
    unfold row_is_accounted, its_own, named_ever, named_here in *. rewrite F, R.
    split; [| exact B]. unfold was_written, ran in *. rewrite R.
    destruct (in_turn (written r)), (in_chat (written r)); lia.
  Qed.

  (** A clear hides every row that was there. *)
  Lemma a_clear_disowns_a_row l x r added kept :
    file x = file l ++ [added] ->
    added = Cleared (Mark (Turn (running l) (S (spent l))) (chat l)) kept ->
    running x = running l ->
    was_written l (written r) -> ~ its_own x (written r).
  Proof.
    intros F L R [T O]. destruct (named_after_a_line x l _ F) as [_ K].
    subst added. cbn [start_after] in K. unfold its_own. rewrite K, R.
    cbn [next_turn chat_end].
    destruct (in_turn (written r)) as [t|].
    - unfold ran_since. cbn [trace number]. unfold ran in T.
      destruct (Nat.eqb_spec (trace t) (running l)); intros V.
      + apply Nat.leb_le in V. lia.
      + discriminate.
    - destruct (in_chat (written r)); [lia | tauto].
  Qed.

  (** Whose text comes back is on the record once its line is, when what [p]
      says of the row is enough to tell its conversation. *)
  Lemma what_comes_back_is_named l r p :
    (shown Nat.eqb Nat.leb (running l) (start_of (file l)) p = true ->
     its_own l (written r)) ->
    row_is_accounted l r ->
    incl (from r)
      (late_writers Nat.eqb Nat.leb unknown (running l) p (file l) ++ named_here l).
  Proof.
    intros Own [_ [H A]] w I. unfold late_writers.
    destruct (shown _ _ _ _ _) eqn:V.
    - simpl. exact (H (Own eq_refl) w I).
    - specialize (A w I). unfold named_ever, named_here in *.
      rewrite !in_app_iff in *. tauto.
  Qed.

  Lemma the_turn_of_a_result_tells l r (known_turn : bool) :
    shown Nat.eqb Nat.leb (running l) (start_of (file l))
      (Place (if known_turn then in_turn (written r) else None) None) = true ->
    its_own l (written r).
  Proof.
    unfold shown, its_own. simpl. destruct (start_of (file l)) as [m|]; [| tauto].
    destruct known_turn; [| discriminate].
    destruct (in_turn (written r)); [tauto | discriminate].
  Qed.

  Lemma forall_app_one {A} (P : A -> Prop) xs x :
    Forall P xs -> P x -> Forall P (xs ++ [x]).
  Proof. intros H K. apply Forall_app. auto. Qed.

  Lemma what_stays_is_named l (messages_went summary_went : bool) :
    accounted l ->
    let kept := kept_now l messages_went summary_went in
    incl (if messages_went then [] else read l) kept /\
    incl (if summary_went then [] else summary l) kept /\
    incl (concat (waiting l)) kept.
  Proof.
    intros [Hr [Hs [Hw _]]]. unfold kept_now, kept_by_a_clear, nothing_waits.
    destruct messages_went, summary_went; simpl;
      try (repeat split; auto using incl_nil_l; fail).
    destruct (waiting l); simpl; repeat split; auto using incl_nil_l.
  Qed.

  Ltac parts := split; [| split; [| split; [| split]]]; try assumption.

  Lemma step_is_accounted l m : accounted l -> accounted (step l m).
  Proof.
    intros H. pose proof H as [Hr [Hs [Hw [Hrows Hst]]]].
    destruct m as [| | ws | | size named | n size | n | n | n known_turn | | | |
                   | messages_went summary_went | messages_went summary_went];
      unfold step.
    - (* Next_turn *)
      parts.
      + eapply Forall_impl; [| exact Hrows]. intros r K.
        apply (a_new_number_keeps_a_row l); simpl; auto; lia.
      + unfold start_is_past in *. simpl. destruct (start_of (file l)); [lia | exact I].
    - (* Made_again *)
      parts.
      + eapply Forall_impl; [| exact Hrows]. intros r K.
        apply (a_new_trace_keeps_a_row l); simpl; auto.
      + unfold start_is_past in *. simpl. destruct (start_of (file l)); [lia | exact I].
    - (* Text_enters *)
      set (x := Life _ _ _ _ _ _ _ _).
      destruct (named_after_a_line x l (Entered ws) eq_refl) as [N K].
      unfold accounted, named_here, start_is_past in *. rewrite N, K. simpl.
      parts; auto using incl_appr.
      + apply incl_app; [apply incl_appl, incl_refl | apply incl_appr; exact Hr].
      + eapply Forall_impl; [| exact Hrows]. intros r Q.
        apply (entering_keeps_a_row l ws); auto.
    - (* Row_left *)
      parts.
      apply forall_app_one; [exact Hrows |].
      split; [| split].
      + unfold was_written, ran, this_turn. simpl. lia.
      + intros _. exact Hr.
      + apply incl_appl. exact Hr.
    - (* Chat_row_left *)
      parts.
      + apply forall_app_one.
        * eapply Forall_impl; [| exact Hrows]. intros r K.
          apply (a_new_number_keeps_a_row l); simpl; auto; lia.
        * split; [| split].
          -- unfold was_written, ran, this_turn. destruct named; simpl; lia.
          -- intros _. exact Hr.
          -- apply incl_appl. exact Hr.
      + unfold start_is_past in *. simpl. destruct (start_of (file l)); [lia | exact I].
    - (* Chat_row_late *)
      destruct (nth_error (rows l) n) as [r|] eqn:E; [| exact H].
      apply nth_error_In in E.
      pose proof (proj1 (Forall_forall _ _) Hrows r E) as Q.
      parts.
      + apply forall_app_one.
        * eapply Forall_impl; [| exact Hrows]. intros r' K.
          apply (a_new_number_keeps_a_row l); simpl; auto; lia.
        * destruct Q as [[U _] [O A]].
          split; [| split; [| exact A]].
          -- unfold was_written. simpl. split; [exact U |].
             destruct (in_turn (written r)); simpl; [lia | exact I].
          -- intros V. apply O. unfold its_own in *. simpl in V.
             destruct (start_of (file l)); [| exact I].
             destruct (in_turn (written r)); [exact V | destruct V].
      + unfold start_is_past in *. simpl. destruct (start_of (file l)); [lia | exact I].
    - (* Row_shown *)
      destruct (nth_error (rows l) n) as [r|] eqn:E; [| exact H].
      destruct (visible l r) eqn:V; [| exact H].
      apply nth_error_In in E.
      destruct (proj1 (Forall_forall _ _) Hrows r E) as [_ [O _]].
      parts.
      apply incl_app; [| exact Hr]. apply O, what_is_visible_is_its_own, V.
    - (* Row_read_back *)
      destruct (nth_error (rows l) n) as [r|] eqn:E; [| exact H].
      apply nth_error_In in E.
      pose proof (what_comes_back_is_named l r (written r)
                    (what_is_visible_is_its_own l r)
                    (proj1 (Forall_forall _ _) Hrows r E)) as L.
      set (ws := late_writers _ _ _ _ _ _) in *.
      set (x := Life _ _ _ _ _ _ _ _).
      destruct (named_after_a_line x l (Entered ws) eq_refl) as [N K].
      unfold accounted, named_here, start_is_past in *. rewrite N, K. simpl.
      parts; auto using incl_appr.
      + apply incl_app; [exact L | apply incl_appr; exact Hr].
      + eapply Forall_impl; [| exact Hrows]. intros r' Q.
        apply (entering_keeps_a_row l ws); auto.
    - (* Result_left *)
      destruct (nth_error (rows l) n) as [r|] eqn:E; [| exact H].
      apply nth_error_In in E.
      pose proof (what_comes_back_is_named l r _
                    (the_turn_of_a_result_tells l r known_turn)
                    (proj1 (Forall_forall _ _) Hrows r E)) as L.
      set (ws := late_writers _ _ _ _ _ _) in *.
      set (x := Life _ _ _ _ _ _ _ _).
      destruct (named_after_a_line x l (Entered ws) eq_refl) as [N K].
      unfold accounted, named_here, start_is_past in *. rewrite N, K. simpl.
      parts; auto using incl_appr.
      + apply incl_app; [exact L | apply incl_appr; exact Hw].
      + eapply Forall_impl; [| exact Hrows]. intros r' Q.
        apply (entering_keeps_a_row l ws); auto.
    - (* Results_read *)
      parts. apply incl_app; assumption.
    - (* Results_taken *)
      parts. apply incl_nil_l.
    - (* Summarized *)
      parts. apply incl_app; assumption.
    - (* Summary_shown *)
      parts. apply incl_app; assumption.
    - (* History_cleared *)
      destruct (what_stays_is_named l messages_went summary_went H) as [Kr [Ks Kw]].
      set (x := Life _ _ _ _ _ _ _ _).
      destruct (named_after_a_line x l _ eq_refl) as [N K].
      split; [| split; [| split; [| split]]].
      + unfold named_here. rewrite N. exact Kr.
      + unfold named_here. rewrite N. exact Ks.
      + unfold named_here. rewrite N. exact Kw.
      + eapply Forall_impl; [| exact Hrows]. intros r [U [_ A]].
        split; [| split].
        * unfold was_written, ran in *. simpl.
          destruct (in_turn (written r)), (in_chat (written r)); lia.
        * intros V. exfalso.
          exact (a_clear_disowns_a_row l x r _ _ eq_refl eq_refl eq_refl U V).
        * unfold named_ever, named_here in *. rewrite N. simpl. apply incl_appr. exact A.
      + unfold start_is_past. rewrite K. simpl. lia.
    - (* Clear_cut_short *)
      parts; [destruct messages_went | destruct summary_went];
        auto using incl_nil_l.
  Qed.

  Lemma a_life_is_accounted moves : accounted (live moves).
  Proof.
    unfold live. generalize born_is_accounted. generalize born.
    induction moves as [|m rest IH]; intros l H; [exact H |].
    simpl. apply IH. apply step_is_accounted. exact H.
  Qed.

  (** Whatever the order of turns, rows, summaries, late results, rows read
      back, clears and clears that were cut short, the record of the running
      conversation names everybody whose text the model has in front of it. The
      host has to give each text its writers: [ws] of [Text_enters] is what it
      says, and where it can only say [unknown], only that name is there. *)
  Theorem everybody_who_is_read_is_named moves w :
    In w (read (live moves)) ->
    In w (here (known_of unknown (file (live moves)))).
  Proof.
    intros H. destruct (a_life_is_accounted moves) as [Hr _]. exact (Hr w H).
  Qed.

  (** ** What a clear leaves *)

  (** No row that was there before a clear is shown after it, whichever part
      of the history went. *)
  Theorem a_clear_hides_every_row moves messages_went summary_went n :
    let l := live (moves ++ [History_cleared messages_went summary_went]) in
    step l (Row_shown n) = l.
  Proof.
    unfold live. rewrite fold_left_app. cbn [fold_left]. cbv zeta.
    pose proof (a_life_is_accounted moves) as [_ [_ [_ [Hrows _]]]].
    unfold live in Hrows. set (l := fold_left step moves born) in *.
    set (x := step l _). unfold step at 1.
    destruct (nth_error (rows x) n) as [r|] eqn:E; [| reflexivity].
    destruct (visible x r) eqn:V; [| reflexivity]. exfalso.
    apply nth_error_In in E.
    destruct (proj1 (Forall_forall _ _) Hrows r E) as [U _].
    exact (a_clear_disowns_a_row l x r _ _ eq_refl eq_refl eq_refl U
             (what_is_visible_is_its_own x r V)).
  Qed.

  (** When every message and the summary went and no result waits, the record
      names nobody and the model has nobody's text in front of it. *)
  Theorem a_clear_of_everything_leaves_nobody moves :
    waiting (live moves) = [] ->
    let l := live (moves ++ [History_cleared true true]) in
    here (known_of unknown (file l)) = [] /\ read l = [] /\ summary l = [].
  Proof.
    intros none. unfold live. rewrite fold_left_app. cbn [fold_left].
    fold (live moves). unfold step. cbn [file read summary].
    rewrite known_of_snoc. unfold kept_now, nothing_waits. rewrite none.
    repeat split.
  Qed.

  (** A clear does not hide the conversation from itself: what a turn leaves,
      in a store or in the chat, is shown while its trace runs. *)
  Theorem a_turn_sees_what_it_leaves moves size (named : bool) :
    let l := live moves in
    shown Nat.eqb Nat.leb (running l) (start_of (file l))
      (Place (Some (this_turn l)) None) = true /\
    shown Nat.eqb Nat.leb (running l) (start_of (file l))
      (Place (if named then Some (this_turn l) else None) (Some (chat l))) = true /\
    file (step l (Chat_row_left size named)) = file l.
  Proof.
    cbv zeta. pose proof (a_life_is_accounted moves) as [_ [_ [_ [_ P]]]].
    unfold start_is_past in P. set (l := live moves) in *.
    assert (since : forall m, start_of (file l) = Some m ->
              ran_since Nat.eqb Nat.leb (running l) (next_turn m) (this_turn l) = true
              /\ (chat_end m <=? chat l) = true).
    { intros m E. rewrite E in P. unfold ran_since, this_turn. simpl.
      split; [| apply Nat.leb_le; lia].
      destruct (Nat.eqb_spec (running l) (trace (next_turn m))) as [Q|Q].
      - apply Nat.leb_le. lia.
      - apply Nat.eqb_refl. }
    unfold shown. destruct (start_of (file l)) as [m|]; [| repeat split].
    destruct (since m eq_refl) as [A B]. simpl. rewrite A.
    repeat split. destruct named; rewrite ?A, B; reflexivity.
  Qed.

  (** ** A name that was used before *)

  (** A record that begins with nothing before it is the record of a Keeper
      cleared before its first turn. What is proved of every life holds for
      it. *)
  Theorem a_new_record_is_one_cleared_at_once :
    file (live [History_cleared true true])
    = first_lines true (Mark (Turn 0 1) 0).
  Proof. reflexivity. Qed.

  Lemma a_start_stays moves : forall l,
    start_of (file l) <> None -> start_of (file (fold_left step moves l)) <> None.
  Proof.
    induction moves as [|m rest IH]; intros l H; [exact H |].
    cbn [fold_left]. apply IH.
    destruct m; cbn [step file]; try exact H;
      try (rewrite start_of_snoc; cbn [start_after]; first [exact H | discriminate]).
    - destruct (nth_error (rows l) n) as [r|]; [| exact H].
      destruct (in_turn (written r)); exact H.
    - destruct (nth_error (rows l) n) as [r|]; [| exact H].
      destruct (visible l r); exact H.
    - destruct (nth_error (rows l) n) as [r|]; [| exact H].
      cbn [file]. rewrite start_of_snoc. exact H.
    - destruct (nth_error (rows l) n) as [r|]; [| exact H].
      cbn [file]. rewrite start_of_snoc. exact H.
  Qed.

  (** A Keeper made under the name of a deleted one is shown no row that the
      deleted one left, whatever happens to the new one later. The row names a
      turn of a trace that the new Keeper never ran in: its own are the numbers
      up to [running]. *)
  Theorem a_new_keeper_is_shown_nothing_of_the_old_one moves r t :
    let l := live (History_cleared true true :: moves) in
    in_turn (written r) = Some t -> running l < trace t -> visible l r = false.
  Proof.
    cbv zeta. intros T Other.
    pose proof (a_life_is_accounted (History_cleared true true :: moves))
      as [_ [_ [_ [_ P]]]].
    pose proof (a_start_stays moves (step born (History_cleared true true))) as S.
    unfold live in *. cbn [fold_left] in *.
    set (l := fold_left step moves _) in *.
    unfold visible, shown. unfold start_is_past in P. rewrite T.
    destruct (start_of (file l)) as [m|]; [| exfalso; apply S; [discriminate | reflexivity]].
    assert (hidden : ran_since Nat.eqb Nat.leb (running l) (next_turn m) t = false).
    { unfold ran_since.
      destruct (Nat.eqb_spec (trace t) (trace (next_turn m))); [lia |].
      apply Nat.eqb_neq. lia. }
    destruct (in_chat (written r)); rewrite hidden; reflexivity.
  Qed.

  (** ** What the rule cannot tell *)

  (** A Keeper that is made again twice after a clear is no longer shown what
      it left in the trace between, though nothing was cleared since. Text is
      missing there, and nobody goes unnamed. *)
  Theorem a_trace_in_between_is_hidden :
    let l := live [History_cleared true true; Made_again; Next_turn] in
    let left := Row (Place (Some (this_turn l)) None) [] in
    visible l left = true /\ visible (step l Made_again) left = false.
  Proof. split; reflexivity. Qed.

  (** ** What goes wrong without the rule *)

  (** A record that begins with [Started] alone shows whatever the name still
      holds. The deleted Keeper read a guest, and the new record names nobody. *)
  Theorem a_start_alone_shows_the_old_one guest :
    let old := Row (Place (Some (Turn 1 3)) None) [guest] in
    visible born old = true /\
    visible (live [History_cleared true true]) old = false /\
    here (known_of unknown (file born)) = [].
  Proof. repeat split. Qed.

  Definition a_guest_wrote (guest : W) : list move :=
    [Next_turn; Text_enters [guest]; Row_left; Summarized].

  (** A store or a tool that shows its rows by the Keeper's name alone: the
      model reads a guest, and the record names nobody. *)
  Definition shown_by_name (l : life) (n : nat) : life :=
    match nth_error (rows l) n with
    | Some r =>
      Life (file l) (running l) (spent l) (chat l) (rows l) (summary l)
        (waiting l) (from r ++ read l)
    | None => l
    end.

  Theorem a_store_read_by_name_brings_back_a_nameless_guest guest :
    let l := shown_by_name (live (a_guest_wrote guest ++ [History_cleared true true])) 0 in
    In guest (read l) /\ here (known_of unknown (file l)) = [].
  Proof. simpl. split; [left; reflexivity | reflexivity]. Qed.

  (** A clear that starts the record again and leaves the summary. *)
  Definition cleared_as_if_everything_went (l : life) (summary_went : bool) : life :=
    Life
      (file l ++ [Cleared (Mark (Turn (running l) (S (spent l))) (chat l)) []])
      (running l) (S (spent l)) (chat l) (rows l)
      (if summary_went then [] else summary l) (waiting l) [].

  Theorem a_summary_that_stays_brings_back_a_nameless_guest guest :
    let l := step (cleared_as_if_everything_went (live (a_guest_wrote guest)) false)
               Summary_shown in
    In guest (read l) /\ here (known_of unknown (file l)) = [].
  Proof. simpl. split; [left; reflexivity | reflexivity]. Qed.

  (** A clear that starts the record again while a result waits to be read. *)
  Theorem a_result_that_waits_brings_back_a_nameless_guest guest :
    let l :=
      step
        (cleared_as_if_everything_went
           (live (a_guest_wrote guest ++ [Result_left 0 true])) true)
        Results_read in
    In guest (read l) /\ here (known_of unknown (file l)) = [].
  Proof. simpl. split; [left; reflexivity | reflexivity]. Qed.

  (** A result that comes after the clear and puts nobody on the record. Its
      arguments hold the guest's text. *)
  Definition left_bare (l : life) (n : nat) : life :=
    match nth_error (rows l) n with
    | Some r =>
      Life (file l) (running l) (spent l) (chat l) (rows l) (summary l)
        (from r :: waiting l) (read l)
    | None => l
    end.

  Theorem a_late_result_left_bare_brings_a_nameless_guest guest :
    let l :=
      step
        (left_bare (live (a_guest_wrote guest ++ [History_cleared true true])) 0)
        Results_read in
    In guest (read l) /\ here (known_of unknown (file l)) = [].
  Proof. simpl. split; [left; reflexivity | reflexivity]. Qed.

  (** Comparing numbers alone. The Keeper is made again after a clear, its
      numbers start over, and the row its first turn leaves is hidden from it. *)
  Theorem numbers_alone_hide_a_turn_from_itself :
    let l := live [Next_turn; Next_turn; History_cleared true true; Made_again;
                   Next_turn] in
    let number_only := fun (_ _ : nat) => true in
    shown number_only Nat.leb (running l) (start_of (file l))
      (Place (Some (this_turn l)) None) = false.
  Proof. reflexivity. Qed.
End Life.

Arguments row : clear implicits.
Arguments life : clear implicits.
Arguments move : clear implicits.
