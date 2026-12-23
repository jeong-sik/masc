(** Whose turn it is at a TRPG table, and how one campaign goes on.

    A Keeper reads that it is its turn, and declares. Once nobody is waited for
    the round closes and the next scene is asked of the host. A table that says
    one thing and does another leaves a Keeper waiting, and a line that the log
    does not take back ends the campaign for everybody.

    Scores, dice, hit points and the two tracks are counted by
    proofs/trpg_rules. What a round came to enters here as a measured fact: who
    fell, and the end that the tracks or the party decided.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 4. *)

From Stdlib Require Import Arith Bool List Lia.
Import ListNotations.

(** ---- The table ---- *)

Record member (seat : Type) := Member { who : seat; operators : bool; down : bool }.
Arguments Member {seat} _ _ _.
Arguments who {seat} _.
Arguments operators {seat} _.
Arguments down {seat} _.

(** Where the next scene stands, or the epilogue once the end is decided. *)
Inductive telling :=
  | Nothing_asked        (** The scene that was told is being played. *)
  | The_host_tells
  | Told_badly           (** The answer gave no scene. Only inside one line of the log. *)
  | The_operator_decides (** Whether to ask again or to end the campaign. *).

Record table (seat decision : Type) := Table {
  round : nat;                (** Of the last scene. 0 before the first. *)
  choices : nat;              (** How many that scene offers. *)
  party : list (member seat);
  whole : bool;               (** The campaign opened with its whole party. *)
  declared : list seat;       (** This round. *)
  closed : bool;              (** The round takes no more declarations of Keepers. *)
  counted : nat;              (** The last round whose result is counted. *)
  next : telling;
  question : bool;            (** The operator's seat is asked what it does. *)
  decided : option decision;  (** The end that the tracks or the party decided. *)
  end_told : bool;
  ended : bool
}.
Arguments Table {seat decision} _ _ _ _ _ _ _ _ _ _ _ _.
Arguments round {seat decision} _.
Arguments choices {seat decision} _.
Arguments party {seat decision} _.
Arguments whole {seat decision} _.
Arguments declared {seat decision} _.
Arguments closed {seat decision} _.
Arguments counted {seat decision} _.
Arguments next {seat decision} _.
Arguments question {seat decision} _.
Arguments decided {seat decision} _.
Arguments end_told {seat decision} _.
Arguments ended {seat decision} _.

(** Why something is not taken. *)
Inductive refusal :=
  | Over                     (** The end is decided, or the campaign ended. *)
  | Not_over
  | No_scene
  | Another_round
  | Round_closed
  | No_such_choice
  | Not_at_the_table
  | At_the_table_already
  | Answers_its_question     (** The operator's seat declares by answering. *)
  | The_operator_has_a_seat
  | Is_down
  | Has_declared
  | Says_nothing
  | Next_is_asked            (** The next scene is already asked of the host. *)
  | The_operator_owes        (** The round is closed and waits for the operator's seat. *)
  | Answer_first             (** The operator is asked something. *)
  | Nothing_is_asked
  | Nothing_was_refused      (** The operator decides about a telling that was refused. *)
  | Only_the_operator_holds_back
  | Another_end.

Inductive turn :=
  | Takes (sits_down : bool)
  | Refuses (why : refusal).

(** What one write puts on the log, in this order. *)
Inductive line :=
  | Sits_down
  | Declares
  | Closes_the_round
  | Asks_next
  | Asks_the_operator
  | Answers_the_question
  | Tells_the_scene
  | Tells_the_end
  | Refuses_the_telling
  | Asks_the_decision
  | Answers_the_decision
  | Ends.

Inductive answer :=
  | Write (lines : list line)
  | Refused (why : refusal).

(** What the operator's seat does with its two answers. *)
Inductive taken :=
  | Takes_choice (choice : nat)
  | Holds_back (words choice : bool) (** Which of the two answers it gave. *).

(** One event of the log, as far as the play reads it. *)
Inductive event (seat decision : Type) :=
  | Next_asked (target : nat) (fallen : seat -> bool) (comes_to : option decision)
  | Scene_told (number offers : nat)
  | End_told (number : nat)
  | Telling_refused
  | Decision_asked
  | Decision_answered
  | Declared (number : nat) (by_whom : seat) (choice : option nat)
  | Operator_asked
  | Operator_answered
  | Closed_by_hand_or_all
  | Joined (one : member seat)
  | Ended (how : option decision)
  | Plays_nothing.
Arguments Next_asked {seat decision} _ _ _.
Arguments Scene_told {seat decision} _ _.
Arguments End_told {seat decision} _.
Arguments Telling_refused {seat decision}.
Arguments Decision_asked {seat decision}.
Arguments Decision_answered {seat decision}.
Arguments Declared {seat decision} _ _ _.
Arguments Operator_asked {seat decision}.
Arguments Operator_answered {seat decision}.
Arguments Closed_by_hand_or_all {seat decision}.
Arguments Joined {seat decision} _.
Arguments Ended {seat decision} _.
Arguments Plays_nothing {seat decision}.

Inductive reading (seat decision : Type) :=
  | Reads (after : table seat decision)
  | Misread (why : refusal).
Arguments Reads {seat decision} _.
Arguments Misread {seat decision} _.

Section Play.
Context {seat decision : Type}.
Variable same : seat -> seat -> bool.
Variable same_end : decision -> decision -> bool.

(** ---- Whose turn it is ---- *)

Definition over (t : table seat decision) : bool :=
  match decided t with
  | Some _ => true
  | None => ended t
  end.

Definition has_declared (t : table seat decision) (s : seat) : bool := existsb (same s) (declared t).

Definition member_of (t : table seat decision) (s : seat) : option (member seat) :=
  find (fun m => same s (who m)) (party t).

(** A seat owes a declaration while it stands and has not declared. *)
Definition owes (t : table seat decision) (m : member seat) : bool :=
  negb (down m) && negb (has_declared t (who m)).

Definition seat_turn (t : table seat decision) (s : seat) : turn :=
  match member_of t s with
  | None => if whole t then Refuses Not_at_the_table else Takes true
  | Some m =>
    if operators m then Refuses Answers_its_question
    else if down m then Refuses Is_down
    else if has_declared t s then Refuses Has_declared
    else Takes false
  end.

Definition turn_of (t : table seat decision) (s : seat) : turn :=
  if over t then Refuses Over
  else match round t with
  | O => Refuses No_scene
  | S _ => if closed t then Refuses Round_closed else seat_turn t s
  end.

Definition offered (t : table seat decision) (choice : nat) : bool :=
  (1 <=? choice) && (choice <=? choices t).

(** [named]: the round that the caller read before it declared. *)
Definition declare (t : table seat decision) (s : seat) (named choice : nat) : turn :=
  if over t then Refuses Over
  else match round t with
  | O => Refuses No_scene
  | S _ =>
    if named =? round t then
      if closed t then Refuses Round_closed
      else if offered t choice then seat_turn t s else Refuses No_such_choice
    else Refuses Another_round
  end.

(** The seats that the round waits for. A round that was closed waits only for
    the operator's seat, and none is waited for while the next scene is told. *)
Definition waiting (t : table seat decision) : list seat :=
  if over t then []
  else match round t, next t with
  | S _, Nothing_asked =>
    map who (filter (fun m => owes t m && (negb (closed t) || operators m)) (party t))
  | _, _ => []
  end.

(** The operator's seat, while it stands. *)
Definition operator_up (t : table seat decision) : option (member seat) :=
  find (fun m => operators m && negb (down m)) (party t).

(** ---- How the table changes ---- *)

Definition joined (t : table seat decision) (one : member seat) : table seat decision :=
  Table (round t) (choices t) (party t ++ [one]) (whole t) (declared t) (closed t) (counted t) (next t)
    (question t) (decided t) (end_told t) (ended t).

Definition marked (t : table seat decision) (s : seat) : table seat decision :=
  Table (round t) (choices t) (party t) (whole t) (s :: declared t) (closed t) (counted t) (next t)
    (question t) (decided t) (end_told t) (ended t).

Definition shut (t : table seat decision) : table seat decision :=
  Table (round t) (choices t) (party t) (whole t) (declared t) true (counted t) (next t)
    (question t) (decided t) (end_told t) (ended t).

Definition with_next (t : table seat decision) (now : telling) : table seat decision :=
  Table (round t) (choices t) (party t) (whole t) (declared t) (closed t) (counted t) now
    (question t) (decided t) (end_told t) (ended t).

Definition with_question (t : table seat decision) (asked : bool) : table seat decision :=
  Table (round t) (choices t) (party t) (whole t) (declared t) (closed t) (counted t) (next t)
    asked (decided t) (end_told t) (ended t).

Definition falls (fallen : seat -> bool) (m : member seat) : member seat :=
  Member (who m) (operators m) (down m || fallen (who m)).

(** Whether asking for scene [target] counts the round before it. *)
Definition counts (t : table seat decision) (target : nat) : bool :=
  (1 <=? round t) && (target =? S (round t)) && (counted t <? round t).

Definition settled (t : table seat decision) (fallen : seat -> bool) (comes_to : option decision)
    : table seat decision :=
  Table (round t) (choices t) (map (falls fallen) (party t)) (whole t) (declared t) (closed t) (round t) (next t)
    (question t) comes_to (end_told t) (ended t).

(** ---- When a round is done ---- *)

Definition round_done (t : table seat decision) : bool :=
  match round t with
  | O => false
  | S _ =>
    if closed t then forallb (fun m => negb (operators m && owes t m)) (party t)
    else whole t && forallb (fun m => negb (owes t m)) (party t)
  end.

Definition goes_on (t : table seat decision) : list line :=
  if round_done t then if closed t then [Asks_next] else [Closes_the_round; Asks_next] else [].

(** ---- What is written ---- *)

(** [says]: the declaration says how the character goes about it. *)
Definition declaring (t : table seat decision) (s : seat) (named choice : nat) (says : bool) : answer :=
  match declare t s named choice with
  | Refuses why => Refused why
  | Takes sits =>
    if says then
      Write ((if sits then [Sits_down] else []) ++
        Declares :: goes_on (marked (if sits then joined t (Member s false false) else t) s))
    else Refused Says_nothing
  end.

(** [says]: the operator said what the character does. [picked]: the number it chose. *)
Definition operator_takes (t : table seat decision) (says : bool) (picked : option nat) : taken :=
  match picked with
  | None => Holds_back says false
  | Some choice =>
    if offered t choice then if says then Takes_choice choice else Holds_back false true
    else Holds_back says false
  end.

(** The seat that the operator's answer declares for, and what is written. *)
Definition operator_declaring (t : table seat decision) : option (seat * list line) :=
  if question t then
    match operator_up t with
    | None => None
    | Some m => Some (who m, Answers_the_question :: Declares :: goes_on (marked t (who m)))
    end
  else None.

Definition closing (t : table seat decision) (named : nat) : answer :=
  if over t then Refused Over
  else match round t with
  | O => Refused No_scene
  | S _ =>
    if named =? round t then
      match next t with
      | Nothing_asked =>
        if closed t then Refused The_operator_owes
        else Write (Closes_the_round :: if round_done (shut t) then [Asks_next] else [])
      | The_host_tells | Told_badly | The_operator_decides => Refused Next_is_asked
      end
    else Refused Another_round
  end.

(** The operator takes a seat. [says]: the seat and the character have names. *)
Definition sitting (t : table seat decision) (s : seat) (says : bool) : answer :=
  if over t then Refused Over
  else if existsb operators (party t) then Refused The_operator_has_a_seat
  else if says then
    match member_of t s with
    | Some _ => Refused At_the_table_already
    | None =>
      match round t, next t with
      | S _, Nothing_asked => Write [Sits_down; Asks_the_operator]
      | _, _ => Write [Sits_down]
      end
    end
  else Refused Says_nothing.

(** The host told what it was asked: the next scene, or the epilogue. *)
Definition telling_told (t : table seat decision) : answer :=
  match next t with
  | The_host_tells =>
    match decided t with
    | Some _ => Write [Tells_the_end; Ends]
    | None =>
      Write (Tells_the_scene :: match operator_up t with Some _ => [Asks_the_operator] | None => [] end)
    end
  | Nothing_asked | Told_badly | The_operator_decides => Refused Nothing_is_asked
  end.

Definition telling_failed (t : table seat decision) : answer :=
  match next t with
  | The_host_tells => Write [Refuses_the_telling; Asks_the_decision]
  | Nothing_asked | Told_badly | The_operator_decides => Refused Nothing_is_asked
  end.

Definition deciding (t : table seat decision) (again : bool) : answer :=
  match next t with
  | The_operator_decides => Write [Answers_the_decision; if again then Asks_next else Ends]
  | Nothing_asked | The_host_tells | Told_badly => Refused Nothing_is_asked
  end.

(** The operator ends the campaign. A question that is open is answered first:
    the host would keep it open for a campaign that is gone. *)
Definition ending (t : table seat decision) : answer :=
  if ended t then Refused Over
  else match next t with
  | The_operator_decides => Refused Answer_first
  | Nothing_asked | The_host_tells | Told_badly =>
    if question t then Refused Answer_first else Write [Ends]
  end.

Definition asks (one : line) : bool :=
  match one with
  | Asks_next => true
  | Sits_down | Declares | Closes_the_round | Asks_the_operator | Answers_the_question | Tells_the_scene
  | Tells_the_end | Refuses_the_telling | Asks_the_decision | Answers_the_decision | Ends => false
  end.

(** When even the shortest request does not fit, the campaign ends. The request
    stays on its line, because asking is what counts the round before it. *)
Definition when_measured (fits : bool) (lines : list line) : list line :=
  if fits then lines else if existsb asks lines then lines ++ [Ends] else lines.

(** ---- What the log takes ---- *)

Definition opened (sitting_down : list (member seat)) : table seat decision :=
  Table 0 0 sitting_down (match sitting_down with [] => false | _ :: _ => true end) [] false 0 Nothing_asked false
    None false false.

Definition read_declaration (t : table seat decision) (s : seat) (choice : option nat) : reading seat decision :=
  match member_of t s with
  | None => Misread Not_at_the_table
  | Some m =>
    if down m then Misread Is_down
    else if has_declared t s then Misread Has_declared
    else match choice with
    | Some number => if offered t number then Reads (marked t s) else Misread No_such_choice
    | None => if operators m then Reads (marked t s) else Misread Only_the_operator_holds_back
    end
  end.

Definition finished (t : table seat decision) : table seat decision :=
  Table (round t) (choices t) (party t) (whole t) (declared t) (closed t) (counted t) Nothing_asked
    false (decided t) (end_told t) true.

Definition read (t : table seat decision) (one : event seat decision) : reading seat decision :=
  if ended t then Misread Over
  else match one with
  | Next_asked target fallen comes_to =>
    Reads (with_next (if counts t target then settled t fallen comes_to else t) The_host_tells)
  | Scene_told number offers =>
    match decided t with
    | Some _ => Misread Over
    | None =>
      if number =? S (round t) then
        if 1 <=? offers then
          Reads (Table number offers (party t) (whole t) [] false (counted t) Nothing_asked (question t) None
            (end_told t) false)
        else Misread No_such_choice
      else Misread Another_round
    end
  | End_told number =>
    match decided t with
    | None => Misread Not_over
    | Some _ =>
      if end_told t then Misread Over
      else if number =? S (round t) then
        Reads (Table (round t) (choices t) (party t) (whole t) (declared t) (closed t) (counted t) Nothing_asked
          (question t) (decided t) true false)
      else Misread Another_round
    end
  | Telling_refused => Reads (with_next t Told_badly)
  | Decision_asked =>
    match next t with
    | Told_badly => Reads (with_next t The_operator_decides)
    | Nothing_asked | The_host_tells | The_operator_decides => Misread Nothing_was_refused
    end
  | Decision_answered =>
    match next t with
    | The_operator_decides => Reads (with_next t Told_badly)
    | Nothing_asked | The_host_tells | Told_badly => Misread Nothing_is_asked
    end
  | Declared number s choice =>
    match decided t, round t with
    | Some _, _ => Misread Over
    | None, O => Misread No_scene
    | None, S _ => if number =? round t then read_declaration t s choice else Misread Another_round
    end
  | Operator_asked => Reads (with_question t true)
  | Operator_answered => Reads (with_question t false)
  | Closed_by_hand_or_all =>
    match decided t with
    | Some _ => Misread Over
    | None => Reads (shut t)
    end
  | Joined m =>
    match decided t with
    | Some _ => Misread Over
    | None => Reads (joined t m)
    end
  | Ended how =>
    match decided t, how with
    | None, None => Reads (finished t)
    | Some truly, Some claimed => if same_end truly claimed then Reads (finished t) else Misread Another_end
    | Some _, None | None, Some _ => Misread Another_end
    end
  | Plays_nothing => Reads t
  end.

(** ---- What is open ---- *)

(** The caller keeps what was asked last, with its name, its time and its
    words. It is open while the table waits for the answer. *)
Definition open_story {asked : Type} (t : table seat decision) (last : option asked) : option asked :=
  match next t with
  | The_host_tells => last
  | Nothing_asked | Told_badly | The_operator_decides => None
  end.

Definition open_decision {asked : Type} (t : table seat decision) (last : option asked) : option asked :=
  match next t with
  | The_operator_decides => last
  | Nothing_asked | The_host_tells | Told_badly => None
  end.

Definition open_question {asked : Type} (t : table seat decision) (last : option asked) : option asked :=
  if question t then last else None.

(** The story of the end and the end are one line: no line stops between them. *)
Definition may_stop (t : table seat decision) : bool := negb (end_told t) || ended t.

(** ---- One write, as the log reads it back ---- *)

(** What the worker puts into the events of one write. [result] is what the
    round comes to at the table that asks for the next scene. *)
Record details := Details {
  newcomer : member seat;
  declarer : seat;
  choice_taken : option nat;
  offers_now : nat;
  result : table seat decision -> (seat -> bool) * option decision
}.

Definition event_of (d : details) (t : table seat decision) (one : line) : event seat decision :=
  match one with
  | Sits_down => Joined (newcomer d)
  | Declares => Declared (round t) (declarer d) (choice_taken d)
  | Closes_the_round => Closed_by_hand_or_all
  | Asks_next => Next_asked (S (round t)) (fst (result d t)) (snd (result d t))
  | Asks_the_operator => Operator_asked
  | Answers_the_question => Operator_answered
  | Tells_the_scene => Scene_told (S (round t)) (offers_now d)
  | Tells_the_end => End_told (S (round t))
  | Refuses_the_telling => Telling_refused
  | Asks_the_decision => Decision_asked
  | Answers_the_decision => Decision_answered
  | Ends => Ended (decided t)
  end.

Fixpoint read_all (d : details) (t : table seat decision) (lines : list line) : option (table seat decision) :=
  match lines with
  | [] => Some t
  | one :: rest =>
    match read t (event_of d t one) with
    | Reads after => read_all d after rest
    | Misread _ => None
    end
  end.

(** Everything that can happen to a campaign that was opened. *)
Inductive act :=
  | A_keeper_declares (s : seat) (named choice : nat) (says : bool)
  | The_operator_answers (says : bool) (picked : option nat)
  | The_game_master_closes (named : nat)
  | The_operator_sits (s : seat) (says : bool)
  | The_host_told (others : nat)  (** A scene offers one choice and these others. *)
  | The_host_failed
  | The_operator_decided (again : bool)
  | The_operator_ends
  | No_answer_fits  (** An answer came that the log cannot hold, nor what stands for it
                        (proofs/trpg_answers). The question may still be open. *).

Definition written (t : table seat decision) (a : act) : answer :=
  match a with
  | A_keeper_declares s named choice says => declaring t s named choice says
  | The_operator_answers _ _ =>
    match operator_declaring t with Some (_, lines) => Write lines | None => Refused Nothing_is_asked end
  | The_game_master_closes named => closing t named
  | The_operator_sits s says => sitting t s says
  | The_host_told _ => telling_told t
  | The_host_failed => telling_failed t
  | The_operator_decided again => deciding t again
  | The_operator_ends => ending t
  | No_answer_fits => if ended t then Refused Over else Write [Ends]
  end.

Definition nobody (s : seat) : member seat := Member s false false.

Definition details_of (stand_in : seat) (t : table seat decision) (a : act)
    (comes : table seat decision -> (seat -> bool) * option decision) : details :=
  match a with
  | A_keeper_declares s _ choice _ => Details (nobody s) s (Some choice) 0 comes
  | The_operator_answers says picked =>
    Details (nobody stand_in) (match operator_declaring t with Some (s, _) => s | None => stand_in end)
      (match operator_takes t says picked with Takes_choice c => Some c | Holds_back _ _ => None end) 0 comes
  | The_operator_sits s _ => Details (Member s true false) s None 0 comes
  | The_host_told others => Details (nobody stand_in) stand_in None (S others) comes
  | The_game_master_closes _ | The_host_failed | The_operator_decided _ | The_operator_ends | No_answer_fits =>
    Details (nobody stand_in) stand_in None 0 comes
  end.

(** Where a round is counted, a party of which nobody stands has decided the
    end. Composition.v has it from the rules of a round. *)
Definition fair (comes : table seat decision -> (seat -> bool) * option decision) : Prop :=
  forall t, counts t (S (round t)) = true -> NoDup (map who (party t)) -> party t <> [] ->
    (forall m, In m (party t) -> down m || fst (comes t) (who m) = true) -> snd (comes t) <> None.

(** ---- A campaign that goes on ---- *)

Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.
Hypothesis an_end_is_itself : forall e, same_end e e = true.

Record sound (t : table seat decision) : Prop := Sound {
  still_open : ended t = false;
  end_untold : end_told t = false;
  seats_differ : NoDup (map who (party t));
  one_operator : forall m n, In m (party t) -> In n (party t) ->
    operators m = true -> operators n = true -> who m = who n;
  a_whole_party : whole t = true -> party t <> [];
  somebody_stands : decided t = None -> whole t = true -> exists m, In m (party t) /\ down m = false;
  declarers_sit : forall s, In s (declared t) -> In s (map who (party t));
  not_told_badly : next t <> Told_badly;
  a_scene_is_played : next t = Nothing_asked -> round t <> 0;
  a_scene_offers : next t = Nothing_asked -> choices t <> 0;
  nothing_is_decided : next t = Nothing_asked -> decided t = None;
  somebody_owes : next t = Nothing_asked -> round_done t = false;
  not_counted_yet : next t = Nothing_asked -> counted t < round t;
  the_operator_is_asked : next t = Nothing_asked ->
    (question t = true <-> exists m, In m (party t) /\ operators m = true /\ owes t m = true);
  no_question : next t <> Nothing_asked -> question t = false;
  closed_meanwhile : next t <> Nothing_asked -> round t <> 0 -> closed t = true;
  counted_once : next t <> Nothing_asked -> counted t = round t
}.

Lemma declared_is_in : forall t s, has_declared t s = true <-> In s (declared t).
Proof.
  intros t s. unfold has_declared. rewrite existsb_exists. split.
  - intros [x [H E]]. apply same_is_equal in E. subst x. exact H.
  - intros H. exists s. split; [exact H | apply same_is_equal; reflexivity].
Qed.

Lemma member_of_some : forall t s m, member_of t s = Some m -> In m (party t) /\ who m = s.
Proof.
  intros t s m H. unfold member_of in H. apply find_some in H. destruct H as [H E].
  apply same_is_equal in E. split; [exact H | symmetry; exact E].
Qed.

Lemma member_of_none : forall t s, member_of t s = None -> ~ In s (map who (party t)).
Proof.
  intros t s H I. apply in_map_iff in I. destruct I as [m [E I]].
  unfold member_of in H. pose proof (find_none _ _ H m I) as F. cbv beta in F.
  assert (T : same s (who m) = true) by (apply same_is_equal; symmetry; exact E).
  rewrite T in F. discriminate F.
Qed.

Lemma differing_seats : forall (l : list (member seat)) m n,
  NoDup (map who l) -> In m l -> In n l -> who m = who n -> m = n.
Proof.
  induction l as [| x l IH]; intros m n D Hm Hn E.
  - destruct Hm.
  - cbn [map] in D. inversion D as [| y ys N D' [Y YS]]. subst y ys.
    destruct Hm as [Hm | Hm]; destruct Hn as [Hn | Hn].
    + congruence.
    + subst x. exfalso. apply N. rewrite E. apply in_map_iff. exists n. split; [reflexivity | exact Hn].
    + subst x. exfalso. apply N. rewrite <- E. apply in_map_iff. exists m. split; [reflexivity | exact Hm].
    + exact (IH m n D' Hm Hn E).
Qed.

Lemma member_of_itself : forall t m, NoDup (map who (party t)) -> In m (party t) -> member_of t (who m) = Some m.
Proof.
  intros t m D I. destruct (member_of t (who m)) as [n |] eqn:F.
  - apply member_of_some in F. destruct F as [In_n E]. f_equal. exact (differing_seats _ n m D In_n I E).
  - exfalso. apply (member_of_none _ _ F). apply in_map_iff. exists m. split; [reflexivity | exact I].
Qed.

Lemma who_after_falling : forall fallen l, map who (map (falls fallen) l) = map (@who seat) l.
Proof.
  intros fallen l. rewrite map_map. apply map_ext. intros m. reflexivity.
Qed.

(** ---- Asking for the next scene ---- *)

(** What holds just before the host is asked. *)
Record ready (t : table seat decision) : Prop := Ready {
  r_open : ended t = false;
  r_untold : end_told t = false;
  r_seats : NoDup (map who (party t));
  r_operator : forall m n, In m (party t) -> In n (party t) ->
    operators m = true -> operators n = true -> who m = who n;
  r_party : whole t = true -> party t <> [];
  r_stands : decided t = None -> whole t = true -> exists m, In m (party t) /\ down m = false;
  r_declarers : forall s, In s (declared t) -> In s (map who (party t));
  r_question : question t = false;
  r_closed : round t <> 0 -> closed t = true;
  r_counted : counted t <= round t
}.

Lemma counts_or_counted : forall t, counted t <= round t -> counts t (S (round t)) = false -> counted t = round t.
Proof.
  intros t L C. unfold counts in C. rewrite Nat.eqb_refl, andb_true_r in C.
  apply andb_false_iff in C. destruct C as [C | C].
  - apply Nat.leb_gt in C. lia.
  - apply Nat.ltb_ge in C. lia.
Qed.

Lemma asking_goes_well : forall d t, ready t -> fair (result d) ->
  exists after, read t (event_of d t Asks_next) = Reads after /\ sound after.
Proof.
  intros d t R F. destruct R as [Ro Ru Rs R1 Rp Rst Rd Rq Rc Rn].
  cbn [event_of]. unfold read. rewrite Ro. eexists. split; [reflexivity |].
  destruct (counts t (S (round t))) eqn:C.
  - constructor; cbn; try assumption; try discriminate; try reflexivity.
    + rewrite who_after_falling. exact Rs.
    + intros m n Hm Hn Om On. apply in_map_iff in Hm. destruct Hm as [m' [Em Hm]].
      apply in_map_iff in Hn. destruct Hn as [n' [En Hn]]. subst m n. cbn in *.
      exact (R1 m' n' Hm Hn Om On).
    + intros W E. apply (Rp W). destruct (party t); [reflexivity | discriminate E].
    + intros D W. pose proof (F t C Rs (Rp W)) as Fair. rewrite D in Fair.
      destruct (existsb (fun m => negb (down m || fst (result d t) (who m))) (party t)) eqn:X.
      * apply existsb_exists in X. destruct X as [m [I X]]. apply negb_true_iff in X.
        exists (falls (fst (result d t)) m). split; [apply in_map; exact I | exact X].
      * exfalso. apply Fair; [| reflexivity]. intros m I.
        destruct (down m || fst (result d t) (who m)) eqn:Y; [reflexivity |]. exfalso.
        assert (Z : existsb (fun m => negb (down m || fst (result d t) (who m))) (party t) = true).
        { apply existsb_exists. exists m. split; [exact I | rewrite Y; reflexivity]. }
        rewrite Z in X. discriminate X.
    + intros s I. rewrite who_after_falling. exact (Rd s I).
    + intros _. exact Rq.
    + intros _. exact Rc.
  - constructor; cbn; try assumption; try discriminate.
    + intros _. exact Rq.
    + intros _. exact Rc.
    + intros _. exact (counts_or_counted t Rn C).
Qed.

(** ---- What each write leaves ---- *)

Definition leaves (d : details) (t : table seat decision) (lines : list line) : Prop :=
  exists after, read_all d t lines = Some after /\
    (sound after \/ (ended after = true /\ existsb asks lines = false)).

Lemma read_all_app : forall d first t second,
  read_all d t (first ++ second) =
  match read_all d t first with Some after => read_all d after second | None => None end.
Proof.
  intros d first. induction first as [| one rest IH]; intros t second; [reflexivity |].
  cbn [app read_all]. destruct (read t (event_of d t one)) as [after | why]; [apply IH | reflexivity].
Qed.

Lemma ending_goes_well : forall d t, ended t = false ->
  exists after, read t (event_of d t Ends) = Reads after /\ ended after = true.
Proof.
  intros d t O. cbn [event_of]. unfold read. rewrite O. destruct (decided t) as [e |] eqn:D.
  - rewrite an_end_is_itself. eexists. split; reflexivity.
  - eexists. split; reflexivity.
Qed.

Lemma measured_well : forall d t lines fits, leaves d t lines ->
  exists after, read_all d t (when_measured fits lines) = Some after /\ (ended after = true \/ sound after).
Proof.
  intros d t lines fits [after [R G]]. unfold when_measured. destruct fits.
  - exists after. split; [exact R |]. destruct G as [G | [G _]]; [right | left]; exact G.
  - destruct (existsb asks lines) eqn:A.
    + destruct G as [G | [_ G]]; [| discriminate G].
      destruct (ending_goes_well d after (still_open _ G)) as [final [E1 E2]].
      exists final. split; [| left; exact E2]. rewrite read_all_app, R. cbn [read_all]. rewrite E1. reflexivity.
    + exists after. split; [exact R |]. destruct G as [G | [G _]]; [right | left]; exact G.
Qed.

Lemma no_operator_owes : forall t, closed t = true -> round t <> 0 -> round_done t = true ->
  forall m, In m (party t) -> operators m = true -> owes t m = false.
Proof.
  intros t C N D m I O. unfold round_done in D. destruct (round t); [contradiction N; reflexivity |].
  rewrite C in D. rewrite forallb_forall in D. pose proof (D m I) as E. rewrite O in E. cbn in E.
  apply negb_true_iff in E. exact E.
Qed.

Lemma nobody_owes : forall t, closed t = false -> round_done t = true ->
  whole t = true /\ forall m, In m (party t) -> owes t m = false.
Proof.
  intros t C D. unfold round_done in D. destruct (round t); [discriminate D |]. rewrite C in D.
  apply andb_true_iff in D. destruct D as [W D]. split; [exact W |].
  rewrite forallb_forall in D. intros m I. apply negb_true_iff. exact (D m I).
Qed.

(** A declaration was written: the round goes on, or the next scene is asked. *)
Record declared_well (t : table seat decision) : Prop := Declared_well {
  d_open : ended t = false;
  d_untold : end_told t = false;
  d_seats : NoDup (map who (party t));
  d_operator : forall m n, In m (party t) -> In n (party t) ->
    operators m = true -> operators n = true -> who m = who n;
  d_party : whole t = true -> party t <> [];
  d_stands : whole t = true -> exists m, In m (party t) /\ down m = false;
  d_declarers : forall s, In s (declared t) -> In s (map who (party t));
  d_next : next t = Nothing_asked;
  d_scene : round t <> 0;
  d_offers : choices t <> 0;
  d_decided : decided t = None;
  d_counted : counted t < round t;
  d_question : question t = true <-> exists m, In m (party t) /\ operators m = true /\ owes t m = true
}.

Lemma playing_is_declared_well : forall t, sound t -> next t = Nothing_asked -> declared_well t.
Proof.
  intros t H N. destruct H. constructor; auto.
Qed.

Lemma undone_is_sound : forall t, declared_well t -> round_done t = false -> sound t.
Proof.
  intros t H N. destruct H. constructor; auto; try (rewrite d_next0; discriminate);
    try (intros X; rewrite d_next0 in X; exfalso; apply X; reflexivity).
Qed.

Lemma done_is_ready : forall t, declared_well t -> closed t = true -> round_done t = true -> ready t.
Proof.
  intros t H C D. destruct H. constructor; auto; [| lia].
  destruct (question t) eqn:Q; [| reflexivity]. exfalso.
  destruct (proj1 d_question0 eq_refl) as [m [I [O W]]].
  rewrite (no_operator_owes t C d_scene0 D m I O) in W. discriminate W.
Qed.

Lemma shut_stays_well : forall t, declared_well t -> declared_well (shut t).
Proof.
  intros t H. destruct H. constructor; cbn; auto.
Qed.

Lemma shut_when_done : forall t, round_done t = true -> round_done (shut t) = true.
Proof.
  intros t D. destruct (closed t) eqn:C.
  - unfold round_done in *. cbn. destruct (round t); [discriminate D |]. rewrite C in D. exact D.
  - destruct (nobody_owes t C D) as [_ N]. unfold round_done in *. cbn. destruct (round t); [discriminate D |].
    apply forallb_forall. intros m I. pose proof (N m I) as E. unfold owes, has_declared in *. cbn.
    rewrite E. rewrite andb_false_r. reflexivity.
Qed.

Lemma asking_after : forall d t, declared_well t -> closed t = true -> round_done t = true -> fair (result d) ->
  exists after, read_all d t [Asks_next] = Some after /\ sound after.
Proof.
  intros d t H C D F. destruct (asking_goes_well d t (done_is_ready t H C D) F) as [after [R G]].
  exists after. split; [| exact G]. cbn [read_all]. rewrite R. reflexivity.
Qed.

Lemma going_on : forall d t, declared_well t -> fair (result d) ->
  exists after, read_all d t (goes_on t) = Some after /\ sound after.
Proof.
  intros d t H F. unfold goes_on. destruct (round_done t) eqn:D.
  - destruct (closed t) eqn:C.
    + exact (asking_after d t H C D F).
    + change [Closes_the_round; Asks_next] with ([Closes_the_round] ++ [Asks_next]).
      rewrite read_all_app. cbn [read_all event_of]. unfold read at 1.
      rewrite (d_open t H), (d_decided t H).
      exact (asking_after d (shut t) (shut_stays_well t H) eq_refl (shut_when_done t D) F).
  - exists t. split; [reflexivity | exact (undone_is_sound t H D)].
Qed.

(** ---- Each act ---- *)

Lemma over_is : forall t, over t = false -> decided t = None /\ ended t = false.
Proof.
  intros t H. unfold over in H. destruct (decided t); [discriminate H | split; [reflexivity | exact H]].
Qed.

Lemma takes_its_turn : forall t s named choice sits, declare t s named choice = Takes sits ->
  over t = false /\ round t <> 0 /\ closed t = false /\ offered t choice = true /\ seat_turn t s = Takes sits.
Proof.
  intros t s named choice sits H. unfold declare in H. destruct (over t); [discriminate H |].
  destruct (round t) eqn:N; [discriminate H |]. destruct (named =? S n); [| discriminate H].
  destruct (closed t); [discriminate H |]. destruct (offered t choice); [| discriminate H].
  split; [reflexivity |]. split; [discriminate |]. repeat (split; [reflexivity |]). exact H.
Qed.

Lemma playing_while_open : forall t, sound t -> round t <> 0 -> closed t = false -> next t = Nothing_asked.
Proof.
  intros t H N C. destruct (next t) eqn:X; [reflexivity | | |]; exfalso;
    assert (Y : next t <> Nothing_asked) by (rewrite X; discriminate);
    rewrite (closed_meanwhile t H Y N) in C; discriminate C.
Qed.

(** A Keeper's seat [s] that stands and has not declared, now marked. *)
Lemma marking_well : forall t m, declared_well t -> In m (party t) -> operators m = false ->
  declared_well (marked t (who m)).
Proof.
  intros t m H I O. destruct H. constructor; cbn; auto.
  - intros s [E | X]; [subst s; apply in_map; exact I | exact (d_declarers0 s X)].
  - rewrite d_question0. split; intros [n [In_n [On W]]]; exists n; split; [exact In_n | | exact In_n |];
      split; try exact On.
    + unfold owes, has_declared in *. cbn. destruct (same (who n) (who m)) eqn:E; [| exact W].
      apply same_is_equal in E. rewrite (differing_seats _ n m d_seats0 In_n I E) in On. rewrite O in On. discriminate On.
    + unfold owes, has_declared in *. cbn in W. destruct (same (who n) (who m)); [| exact W].
      cbn in W. rewrite andb_false_r in W. discriminate W.
Qed.

Lemma joining_well : forall t m, declared_well t -> ~ In (who m) (map who (party t)) -> operators m = false ->
  declared_well (joined t m).
Proof.
  intros t m H N O. destruct H. constructor; cbn; auto.
  - rewrite map_app. apply NoDup_app; [exact d_seats0 | constructor; [intros [] | constructor] |].
    intros s Is [E | []]. subst s. exact (N Is).
  - intros a b Ha Hb Oa Ob. apply in_app_iff in Ha. apply in_app_iff in Hb.
    destruct Ha as [Ha | [Ha | []]]; [| subst a; rewrite O in Oa; discriminate Oa].
    destruct Hb as [Hb | [Hb | []]]; [| subst b; rewrite O in Ob; discriminate Ob].
    exact (d_operator0 a b Ha Hb Oa Ob).
  - intros W E. apply app_eq_nil in E. destruct E as [_ E]. discriminate E.
  - intros W. destruct (d_stands0 W) as [a [Ia U]]. exists a. split; [apply in_app_iff; left; exact Ia | exact U].
  - intros s Is. rewrite map_app. apply in_app_iff. left. exact (d_declarers0 s Is).
  - rewrite d_question0. split; intros [a [Ia [Oa W]]].
    + exists a. split; [apply in_app_iff; left; exact Ia | split; [exact Oa | exact W]].
    + apply in_app_iff in Ia. destruct Ia as [Ia | [Ia | []]]; [| subst a; rewrite O in Oa; discriminate Oa].
      exists a. split; [exact Ia | split; [exact Oa | exact W]].
Qed.

Lemma a_seated_keeper : forall t s, seat_turn t s = Takes false ->
  exists m, member_of t s = Some m /\ In m (party t) /\ who m = s /\ operators m = false /\ down m = false /\
    has_declared t s = false.
Proof.
  intros t s H. unfold seat_turn in H. destruct (member_of t s) as [m |] eqn:M.
  - destruct (operators m) eqn:O; [discriminate H |]. destruct (down m) eqn:U; [discriminate H |].
    destruct (has_declared t s) eqn:Y; [discriminate H |]. destruct (member_of_some t s m M) as [I E].
    exists m. repeat (split; [first [reflexivity | assumption] |]). reflexivity.
  - destruct (whole t); discriminate H.
Qed.

Lemma a_newcomer : forall t s, seat_turn t s = Takes true -> member_of t s = None /\ whole t = false.
Proof.
  intros t s H. unfold seat_turn in H. destruct (member_of t s) as [m |].
  - destruct (operators m); [discriminate H |]. destruct (down m); [discriminate H |].
    destruct (has_declared t s); discriminate H.
  - destruct (whole t); [discriminate H | split; reflexivity].
Qed.

Lemma reading_a_declaration : forall d t s m rest,
  ended t = false -> decided t = None -> round t <> 0 -> declarer d = s -> member_of t s = Some m ->
  down m = false -> has_declared t s = false ->
  match choice_taken d with Some c => offered t c = true | None => operators m = true end ->
  read_all d t (Declares :: rest) = read_all d (marked t s) rest.
Proof.
  intros d t s m rest O D N S M U Y C. cbn [read_all event_of]. unfold read. rewrite O, D.
  destruct (round t) as [| r] eqn:Nr; [contradiction N; reflexivity |]. rewrite Nat.eqb_refl.
  unfold read_declaration. rewrite S, M, U, Y. destruct (choice_taken d) as [c |]; rewrite C; reflexivity.
Qed.

Lemma leaves_sound : forall d t lines,
  (exists after, read_all d t lines = Some after /\ sound after) -> leaves d t lines.
Proof.
  intros d t lines [after [R G]]. exists after. split; [exact R | left; exact G].
Qed.

Lemma a_keeper_declares_well : forall t s named choice says lines d, sound t -> fair (result d) ->
  declaring t s named choice says = Write lines ->
  newcomer d = nobody s -> declarer d = s -> choice_taken d = Some choice ->
  exists after, read_all d t lines = Some after /\ sound after.
Proof.
  intros t s named choice says lines d H F W Hn Hs Hc. unfold declaring in W.
  destruct (declare t s named choice) as [sits | why] eqn:T; [| discriminate W].
  destruct says; [| discriminate W]. injection W as W. subst lines.
  destruct (takes_its_turn _ _ _ _ _ T) as [Ov [N [C [Of Tn]]]]. destruct (over_is t Ov) as [D O].
  pose proof (playing_while_open t H N C) as P. pose proof (playing_is_declared_well t H P) as G.
  destruct sits.
  - destruct (a_newcomer t s Tn) as [M _].
    assert (J : declared_well (joined t (nobody s))).
    { apply joining_well; [exact G | exact (member_of_none t s M) | reflexivity]. }
    cbn [app]. cbn [read_all event_of]. unfold read at 1. rewrite O, D, Hn.
    assert (In_new : In (nobody s) (party (joined t (nobody s)))).
    { cbn. apply in_app_iff. right. left. reflexivity. }
    assert (Fresh : has_declared t s = false).
    { destruct (has_declared t s) eqn:Y; [| reflexivity]. exfalso. apply declared_is_in in Y.
      exact (member_of_none t s M (declarers_sit t H s Y)). }
    change (match read (joined t (nobody s)) (Declared (round (joined t (nobody s))) (declarer d) (choice_taken d)) with
            | Reads after => read_all d after (goes_on (marked (joined t (Member s false false)) s))
            | Misread _ => None end)
      with (read_all d (joined t (nobody s)) (Declares :: goes_on (marked (joined t (Member s false false)) s))).
    rewrite (reading_a_declaration d (joined t (nobody s)) s (nobody s) _ O D N Hs).
    + apply going_on; [| exact F]. exact (marking_well (joined t (nobody s)) (nobody s) J In_new eq_refl).
    + exact (member_of_itself (joined t (nobody s)) (nobody s) (d_seats _ J) In_new).
    + reflexivity.
    + exact Fresh.
    + rewrite Hc. exact Of.
  - destruct (a_seated_keeper t s Tn) as [m [M [I [E [Om [U Y]]]]]]. cbn [app].
    rewrite (reading_a_declaration d t s m _ O D N Hs M U Y).
    + apply going_on; [| exact F]. rewrite <- E. exact (marking_well t m G I Om).
    + rewrite Hc. exact Of.
Qed.

Lemma operator_up_is : forall t m, operator_up t = Some m -> In m (party t) /\ operators m = true /\ down m = false.
Proof.
  intros t m H. unfold operator_up in H. apply find_some in H. destruct H as [I E].
  apply andb_true_iff in E. destruct E as [O U]. apply negb_true_iff in U. split; [exact I | split; assumption].
Qed.

Lemma operator_up_owes : forall t, sound t -> next t = Nothing_asked -> question t = true ->
  exists m, operator_up t = Some m /\ In m (party t) /\ operators m = true /\ down m = false /\
    has_declared t (who m) = false.
Proof.
  intros t H P Q. destruct (proj1 (the_operator_is_asked t H P) Q) as [n [In_n [On W]]].
  destruct (operator_up t) as [m |] eqn:U.
  - destruct (operator_up_is t m U) as [Im [Om Dm]]. exists m. repeat (split; [first [reflexivity | assumption] |]).
    assert (E : m = n).
    { exact (differing_seats _ m n (seats_differ t H) Im In_n (one_operator t H m n Im In_n Om On)). }
    subst n. unfold owes in W. apply andb_true_iff in W. destruct W as [_ W]. apply negb_true_iff in W. exact W.
  - exfalso. unfold operator_up in U. pose proof (find_none _ _ U n In_n) as X. cbv beta in X. rewrite On in X.
    unfold owes in W. apply andb_true_iff in W. destruct W as [W _]. rewrite W in X. discriminate X.
Qed.

Lemma asked_only_while_playing : forall t, sound t -> question t = true -> next t = Nothing_asked.
Proof.
  intros t H Q. destruct (next t) eqn:X; [reflexivity | | |]; exfalso;
    assert (Y : next t <> Nothing_asked) by (rewrite X; discriminate);
    rewrite (no_question t H Y) in Q; discriminate Q.
Qed.

Lemma the_operator_answers_well : forall t s lines d, sound t -> fair (result d) ->
  operator_declaring t = Some (s, lines) -> declarer d = s ->
  match choice_taken d with Some c => offered t c = true | None => True end ->
  exists after, read_all d t lines = Some after /\ sound after.
Proof.
  intros t s lines d H F W Hs Hc. unfold operator_declaring in W. destruct (question t) eqn:Q; [| discriminate W].
  pose proof (asked_only_while_playing t H Q) as P.
  destruct (operator_up_owes t H P Q) as [m [U [I [Om [Dm Y]]]]]. rewrite U in W.
  injection W as W1 W2. subst s lines.
  pose proof (playing_is_declared_well t H P) as G. pose proof (still_open t H) as O.
  pose proof (nothing_is_decided t H P) as D. pose proof (a_scene_is_played t H P) as N.
  cbn [read_all event_of]. unfold read at 1. rewrite O.
  set (u := with_question t false).
  change (match read u (Declared (round u) (declarer d) (choice_taken d)) with
          | Reads after => read_all d after (goes_on (marked t (who m)))
          | Misread _ => None end)
    with (read_all d u (Declares :: goes_on (marked t (who m)))).
  rewrite (reading_a_declaration d u (who m) m _ O D N Hs).
  - change (goes_on (marked t (who m))) with (goes_on (marked u (who m))).
    apply going_on; [| exact F]. destruct G. constructor; cbn; auto.
    + intros x [E | X]; [subst x; apply in_map; exact I | exact (d_declarers0 x X)].
    + split; [discriminate |]. intros [n [In_n [On W]]]. exfalso.
      pose proof (d_operator0 m n I In_n Om On) as E. unfold owes, has_declared in W. cbn in W.
      assert (T : same (who n) (who m) = true) by (apply same_is_equal; symmetry; exact E).
      rewrite T in W. cbn in W. rewrite andb_false_r in W. discriminate W.
  - exact (member_of_itself t m (seats_differ t H) I).
  - exact Dm.
  - exact Y.
  - destruct (choice_taken d); [exact Hc | exact Om].
Qed.

Lemma the_game_master_closes_well : forall t named lines d, sound t -> fair (result d) ->
  closing t named = Write lines -> exists after, read_all d t lines = Some after /\ sound after.
Proof.
  intros t named lines d H F W. unfold closing in W. destruct (over t) eqn:Ov; [discriminate W |].
  destruct (over_is t Ov) as [D O]. destruct (round t) eqn:N; [discriminate W |].
  destruct (named =? S n); [| discriminate W]. destruct (next t) eqn:P; try discriminate W.
  destruct (closed t) eqn:C; [discriminate W |]. injection W as W. subst lines.
  pose proof (shut_stays_well t (playing_is_declared_well t H P)) as G.
  cbn [read_all event_of]. unfold read at 1. rewrite O, D.
  destruct (round_done (shut t)) eqn:Dn.
  - exact (asking_after d (shut t) G eq_refl Dn F).
  - exists (shut t). split; [reflexivity | exact (undone_is_sound _ G Dn)].
Qed.

Lemma has_no_operator : forall t : table seat decision, existsb operators (party t) = false ->
  forall m, In m (party t) -> operators m = false.
Proof.
  intros t X m I. destruct (operators m) eqn:O; [| reflexivity]. exfalso.
  assert (Y : existsb operators (party t) = true) by (apply existsb_exists; exists m; split; assumption).
  rewrite Y in X. discriminate X.
Qed.

Lemma the_operator_sits_well : forall t s says lines d, sound t ->
  sitting t s says = Write lines -> newcomer d = Member s true false ->
  exists after, read_all d t lines = Some after /\ sound after.
Proof.
  intros t s says lines d H W Hn. unfold sitting in W. destruct (over t) eqn:Ov; [discriminate W |].
  destruct (over_is t Ov) as [D O]. destruct (existsb operators (party t)) eqn:X; [discriminate W |].
  destruct says; [| discriminate W]. destruct (member_of t s) eqn:M; [discriminate W |].
  pose proof (member_of_none t s M) as Fresh. pose proof (has_no_operator t X) as None_yet.
  set (new := Member s true false) in *.
  assert (Undeclared : has_declared t s = false).
  { destruct (has_declared t s) eqn:Y; [| reflexivity]. exfalso. apply declared_is_in in Y.
    exact (Fresh (declarers_sit t H s Y)). }
  assert (Owing : owes (joined t new) new = true).
  { unfold owes, has_declared in *. cbn. rewrite Undeclared. reflexivity. }
  assert (In_new : In new (party t ++ [new])) by (apply in_app_iff; right; left; reflexivity).
  assert (Seats : NoDup (map who (party t ++ [new]))).
  { rewrite map_app. apply NoDup_app; [exact (seats_differ t H) | constructor; [intros [] | constructor] |].
    intros x Ix [E | []]. subst x. exact (Fresh Ix). }
  assert (One : forall a b, In a (party t ++ [new]) -> In b (party t ++ [new]) ->
    operators a = true -> operators b = true -> who a = who b).
  { intros a b Ha Hb Oa Ob. apply in_app_iff in Ha. apply in_app_iff in Hb.
    destruct Ha as [Ha | [Ha | []]]; [rewrite (None_yet a Ha) in Oa; discriminate Oa |].
    destruct Hb as [Hb | [Hb | []]]; [rewrite (None_yet b Hb) in Ob; discriminate Ob |]. congruence. }
  assert (Some_party : party t ++ [new] <> []).
  { intros E. apply app_eq_nil in E. destruct E as [_ E]. discriminate E. }
  assert (Up : exists a, In a (party t ++ [new]) /\ down a = false) by (exists new; split; [exact In_new | reflexivity]).
  assert (Sat : forall x, In x (declared t) -> In x (map who (party t ++ [new]))).
  { intros x Ix. rewrite map_app. apply in_app_iff. left. exact (declarers_sit t H x Ix). }
  destruct (next t) eqn:P.
  - destruct (round t) as [| r] eqn:N; [exfalso; exact (a_scene_is_played t H P N) |].
    injection W as W. subst lines. cbn [read_all event_of]. unfold read at 1. rewrite O, D, Hn.
    cbn [read_all event_of]. unfold read. cbn [ended joined]. rewrite O.
    eexists. split; [reflexivity |].
    constructor; cbn; auto; try (rewrite P; discriminate); try (rewrite P; intros Y; exfalso; apply Y; reflexivity).
    + rewrite (end_untold t H). reflexivity.
    + rewrite N. discriminate.
    + exact (a_scene_offers t H).
    + intros _. unfold round_done. cbn. rewrite N.
      assert (Not_all : forall f, f new = false -> forallb f (party t ++ [new]) = false).
      { intros f E. rewrite forallb_app. cbn. rewrite E. cbn. apply andb_false_r. }
      destruct (closed t).
      * apply Not_all. change (operators new) with true. cbn [andb].
        change (negb (owes (joined t new) new) = false). rewrite Owing. reflexivity.
      * rewrite Not_all; [apply andb_false_r |]. change (negb (owes (joined t new) new) = false).
        rewrite Owing. reflexivity.
    + intros _. exact (not_counted_yet t H P).
    + intros _. split; [intros _ | reflexivity]. exists new. split; [exact In_new | split; [reflexivity | exact Owing]].
  - assert (E : lines = [Sits_down]) by (destruct (round t); injection W as W; symmetry; exact W). subst lines.
    cbn [read_all event_of]. unfold read. rewrite O, D, Hn. eexists. split; [reflexivity |].
    destruct H. constructor; cbn; auto; try (rewrite P; discriminate).
  - exfalso. exact (not_told_badly t H P).
  - assert (E : lines = [Sits_down]) by (destruct (round t); injection W as W; symmetry; exact W). subst lines.
    cbn [read_all event_of]. unfold read. rewrite O, D, Hn. eexists. split; [reflexivity |].
    destruct H. constructor; cbn; auto; try (rewrite P; discriminate).
Qed.

Lemma the_host_told_well : forall t lines d, sound t -> offers_now d <> 0 -> telling_told t = Write lines ->
  leaves d t lines.
Proof.
  intros t lines d H Offers W. unfold telling_told in W. destruct (next t) eqn:P; try discriminate W.
  assert (Y : next t <> Nothing_asked) by (rewrite P; discriminate).
  pose proof (still_open t H) as O. pose proof (no_question t H Y) as Q. pose proof (end_untold t H) as E.
  destruct (decided t) as [e |] eqn:D; injection W as W; subst lines.
  - set (u := @Table seat decision (round t) (choices t) (party t) (whole t) (declared t) (closed t) (counted t) Nothing_asked
      (question t) (Some e) true false).
    destruct (ending_goes_well d u eq_refl) as [final [R1 R2]]. unfold leaves. cbn [read_all event_of]. unfold read at 1.
    rewrite O, D, E, Nat.eqb_refl. fold u. cbn [event_of] in R1. rewrite R1.
    exists final. split; [reflexivity | right; split; [exact R2 | reflexivity]].
  - apply leaves_sound. set (u := @Table seat decision (S (round t)) (offers_now d) (party t) (whole t) [] false (counted t)
      Nothing_asked (question t) None (end_told t) false).
    assert (Undone : round_done u = false).
    { unfold round_done. cbn. destruct (whole t) eqn:Wh; [| reflexivity]. cbn [andb].
      destruct (somebody_stands t H D Wh) as [m [I U]].
      destruct (forallb (fun m => negb (owes u m)) (party t)) eqn:A; [| reflexivity]. exfalso.
      rewrite forallb_forall in A. pose proof (A m I) as X. unfold owes, has_declared in X. cbn in X.
      rewrite U in X. discriminate X. }
    pose proof (counted_once t H Y) as Cn.
    assert (Counted : counted t < S (round t)) by lia.
    assert (Offer : (1 <=? offers_now d) = true) by (apply Nat.leb_le; lia).
    destruct (operator_up t) as [m |] eqn:U.
    + destruct (operator_up_is t m U) as [I [Om Dm]].
      cbn [read_all event_of]. unfold read at 1. rewrite O, D, Nat.eqb_refl, Offer. fold u.
      cbn [read_all event_of]. unfold read. cbn [ended u]. eexists. split; [reflexivity |].
      destruct H. constructor; cbn; auto; try discriminate; try (intros X; exfalso; apply X; reflexivity).
      * intros s [].
      * intros _. split; [intros _ | reflexivity]. exists m. split; [exact I | split; [exact Om |]].
        unfold owes, has_declared. cbn. rewrite Dm. reflexivity.
    + cbn [read_all event_of]. unfold read. rewrite O, D, Nat.eqb_refl, Offer. fold u. exists u. split; [reflexivity |].
      destruct H. constructor; cbn; auto; try discriminate; try (intros X; exfalso; apply X; reflexivity).
      * intros s [].
      * intros _. rewrite Q. split; [discriminate |]. intros [n [In_n [On Wn]]]. exfalso.
        unfold operator_up in U. pose proof (find_none _ _ U n In_n) as X. cbv beta in X. rewrite On in X.
        unfold owes in Wn. apply andb_true_iff in Wn. destruct Wn as [Wn _]. rewrite Wn in X. discriminate X.
Qed.

Lemma the_host_failed_well : forall t lines d, sound t -> telling_failed t = Write lines -> leaves d t lines.
Proof.
  intros t lines d H W. unfold telling_failed in W. destruct (next t) eqn:P; try discriminate W.
  injection W as W. subst lines. apply leaves_sound.
  assert (Y : next t <> Nothing_asked) by (rewrite P; discriminate).
  cbn [read_all event_of]. unfold read at 1. rewrite (still_open t H).
  cbn [read_all event_of]. unfold read. cbn [ended with_next]. rewrite (still_open t H).
  eexists. split; [reflexivity |]. destruct H. constructor; cbn; auto; try discriminate.
Qed.

Lemma the_operator_decided_well : forall t again lines d, sound t -> fair (result d) ->
  deciding t again = Write lines -> leaves d t lines.
Proof.
  intros t again lines d H F W. unfold deciding in W. destruct (next t) eqn:P; try discriminate W.
  injection W as W. subst lines. assert (Y : next t <> Nothing_asked) by (rewrite P; discriminate).
  set (u := with_next t Told_badly).
  assert (First : read t (event_of d t Answers_the_decision) = Reads u).
  { cbn [event_of]. unfold read. rewrite (still_open t H), P. reflexivity. }
  destruct again.
  - apply leaves_sound. cbn [read_all]. rewrite First.
    assert (R : ready u).
    { pose proof (counted_once t H Y) as Cn. pose proof (no_question t H Y) as Q.
      pose proof (closed_meanwhile t H Y) as C. destruct H. constructor; cbn; auto. rewrite Cn. apply le_n. }
    destruct (asking_goes_well d u R F) as [after [E G]]. exists after. rewrite E. split; [reflexivity | exact G].
  - destruct (ending_goes_well d u (still_open t H)) as [final [E1 E2]]. exists final. cbn [read_all].
    rewrite First, E1. split; [reflexivity | right; split; [exact E2 | reflexivity]].
Qed.

Lemma the_operator_ends_well : forall t lines d, sound t -> ending t = Write lines -> leaves d t lines.
Proof.
  intros t lines d H W. unfold ending in W. rewrite (still_open t H) in W.
  assert (E : lines = [Ends]).
  { destruct (next t); try discriminate W; destruct (question t); try discriminate W; injection W as W;
      symmetry; exact W. }
  subst lines. destruct (ending_goes_well d t (still_open t H)) as [final [E1 E2]]. exists final. cbn [read_all].
  rewrite E1. split; [reflexivity | right; split; [exact E2 | reflexivity]].
Qed.

Lemma an_end_instead_well : forall t lines d, sound t ->
  (if ended t then Refused Over else Write [Ends]) = Write lines -> leaves d t lines.
Proof.
  intros t lines d H W. rewrite (still_open t H) in W. injection W as W. subst lines.
  destruct (ending_goes_well d t (still_open t H)) as [final [E1 E2]]. exists final. cbn [read_all].
  rewrite E1. split; [reflexivity | right; split; [exact E2 | reflexivity]].
Qed.

Lemma an_offered_choice : forall t says picked,
  match (match operator_takes t says picked with Takes_choice c => Some c | Holds_back _ _ => None end) with
  | Some c => offered t c = true
  | None => True
  end.
Proof.
  intros t says picked. unfold operator_takes. destruct picked as [c |]; [| exact I].
  destruct (offered t c) eqn:O; [| exact I]. destruct says; [exact O | exact I].
Qed.

(** Whatever is written is read back, and leaves a campaign that goes on or has
    ended. A line that the log refuses would end the campaign for everybody. *)
Theorem what_is_written_is_read_back : forall stand_in t a comes fits lines,
  sound t -> fair comes -> written t a = Write lines ->
  exists after, read_all (details_of stand_in t a comes) t (when_measured fits lines) = Some after /\
    may_stop after = true /\ (ended after = true \/ sound after).
Proof.
  intros stand_in t a comes fits lines H F W.
  assert (L : leaves (details_of stand_in t a comes) t lines).
  { destruct a as [s named choice says | says picked | named | s says | others | | again | |]; cbn [written] in W.
    - apply leaves_sound. eapply a_keeper_declares_well; [exact H | exact F | exact W | | |]; reflexivity.
    - apply leaves_sound. destruct (operator_declaring t) as [[s found] |] eqn:E; [| discriminate W].
      injection W as W. subst found.
      apply (the_operator_answers_well t s lines
        (details_of stand_in t (The_operator_answers says picked) comes) H F E); cbn [details_of declarer choice_taken].
      + rewrite E. reflexivity.
      + apply an_offered_choice.
    - apply leaves_sound. exact (the_game_master_closes_well t named lines
        (details_of stand_in t (The_game_master_closes named) comes) H F W).
    - apply leaves_sound. apply (the_operator_sits_well t s says lines _ H W). reflexivity.
    - apply (the_host_told_well t lines _ H); [cbn [details_of offers_now]; discriminate | exact W].
    - exact (the_host_failed_well t lines _ H W).
    - exact (the_operator_decided_well t again lines
        (details_of stand_in t (The_operator_decided again) comes) H F W).
    - exact (the_operator_ends_well t lines _ H W).
    - exact (an_end_instead_well t lines _ H W). }
  destruct (measured_well _ t lines fits L) as [after [R G]]. exists after. split; [exact R |]. split; [| exact G].
  unfold may_stop. destruct G as [G | G]; [rewrite G; apply orb_true_r | rewrite (end_untold after G); reflexivity].
Qed.

(** ---- What the seats see ---- *)

(** [your_turn] on a Keeper's screen is this: a choice of the scene is taken
    exactly when it says so. *)
Theorem your_turn_takes_your_declaration : forall t s choice, offered t choice = true ->
  declare t s (round t) choice = turn_of t s.
Proof.
  intros t s choice O. unfold declare, turn_of. rewrite O. destruct (over t); [reflexivity |].
  destruct (round t) as [| r]; [reflexivity |]. rewrite Nat.eqb_refl. reflexivity.
Qed.

Lemma waited_for : forall t s, In s (waiting t) ->
  over t = false /\ round t <> 0 /\ next t = Nothing_asked /\
  exists m, In m (party t) /\ who m = s /\ owes t m = true /\ (closed t = false \/ operators m = true).
Proof.
  intros t s I. unfold waiting in I. destruct (over t); [destruct I |]. split; [reflexivity |].
  destruct (round t); [destruct I |]. split; [discriminate |].
  destruct (next t); try destruct I. split; [reflexivity |].
  apply in_map_iff in I. destruct I as [m [E I]]. apply filter_In in I. destruct I as [I C].
  apply andb_true_iff in C. destruct C as [W C]. exists m. split; [exact I |]. split; [exact E |]. split; [exact W |].
  apply orb_true_iff in C. destruct C as [C | C]; [left; apply negb_true_iff in C; exact C | right; exact C].
Qed.

Theorem the_fallen_are_not_waited_for : forall t s, NoDup (map who (party t)) -> In s (waiting t) ->
  exists m, member_of t s = Some m /\ down m = false.
Proof.
  intros t s D I. destruct (waited_for t s I) as [_ [_ [_ [m [Im [E [W _]]]]]]]. exists m. subst s.
  split; [exact (member_of_itself t m D Im) |]. unfold owes in W. apply andb_true_iff in W.
  destruct W as [W _]. apply negb_true_iff in W. exact W.
Qed.

(** A seat that is waited for has a choice to take. It has its turn, or it is
    the operator's and its question is open. *)
Theorem whoever_is_waited_for_can_act : forall t s, sound t -> In s (waiting t) ->
  offered t 1 = true /\
  (turn_of t s = Takes false \/ (exists lines, operator_declaring t = Some (s, lines))).
Proof.
  intros t s H I. destruct (waited_for t s I) as [Ov [N [P [m [Im [E [W C]]]]]]]. subst s.
  split.
  { unfold offered. apply andb_true_iff. split; [reflexivity |]. apply Nat.leb_le.
    pose proof (a_scene_offers t H P) as Offers. lia. }
  destruct (operators m) eqn:O.
  - right. assert (Q : question t = true).
    { apply (the_operator_is_asked t H P). exists m. split; [exact Im | split; [exact O | exact W]]. }
    destruct (operator_up_owes t H P Q) as [n [U [In_n [On _]]]]. unfold operator_declaring. rewrite Q, U.
    rewrite (one_operator t H m n Im In_n O On). eexists. reflexivity.
  - left. destruct C as [C | C]; [| discriminate C]. unfold turn_of. rewrite Ov.
    destruct (round t); [contradiction N; reflexivity |]. rewrite C. unfold seat_turn.
    rewrite (member_of_itself t m (seats_differ t H) Im), O. unfold owes in W. apply andb_true_iff in W.
    destruct W as [W1 W2]. apply negb_true_iff in W1. apply negb_true_iff in W2. rewrite W1, W2. reflexivity.
Qed.

(** A campaign never waits for nobody: the host tells, the operator decides or
    answers, a Keeper has its turn, or at a table that takes seats as they
    declare a game master can close the round. *)
Theorem a_campaign_always_waits_for_somebody : forall t, sound t ->
  next t = The_host_tells \/ next t = The_operator_decides \/ (exists s lines, operator_declaring t = Some (s, lines)) \/
  (exists s, turn_of t s = Takes false) \/
  (whole t = false /\ exists lines, closing t (round t) = Write lines).
Proof.
  intros t H. destruct (next t) eqn:P.
  - right. right. destruct (question t) eqn:Q.
    { left. destruct (operator_up_owes t H P Q) as [m [U _]]. unfold operator_declaring. rewrite Q, U.
      eexists. eexists. reflexivity. }
    pose proof (nothing_is_decided t H P) as D. pose proof (still_open t H) as O.
    assert (Ov : over t = false) by (unfold over; rewrite D; exact O).
    pose proof (a_scene_is_played t H P) as N. pose proof (somebody_owes t H P) as U.
    assert (Quiet : forall m, In m (party t) -> operators m = true -> owes t m = false).
    { intros m I Om. destruct (owes t m) eqn:W; [| reflexivity]. exfalso.
      assert (Q' : question t = true) by (apply (the_operator_is_asked t H P); exists m; repeat split; assumption).
      rewrite Q' in Q. discriminate Q. }
    destruct (closed t) eqn:C.
    + exfalso. unfold round_done in U. destruct (round t); [apply N; reflexivity |]. rewrite C in U.
      assert (A : forallb (fun m => negb (operators m && owes t m)) (party t) = true).
      { apply forallb_forall. intros m I. destruct (operators m) eqn:Om; [| reflexivity].
        rewrite (Quiet m I Om). reflexivity. }
      rewrite A in U. discriminate U.
    + destruct (whole t) eqn:Wh.
      * right. left. unfold round_done in U. destruct (round t) eqn:R; [exfalso; apply N; reflexivity |].
        rewrite C, Wh in U. cbn [andb] in U.
        destruct (existsb (owes t) (party t)) eqn:X.
        { apply existsb_exists in X. destruct X as [m [I W]]. exists (who m).
          assert (Om : operators m = false).
          { destruct (operators m) eqn:Om; [| reflexivity]. rewrite (Quiet m I Om) in W. discriminate W. }
          unfold turn_of. rewrite Ov, R, C. unfold seat_turn.
          rewrite (member_of_itself t m (seats_differ t H) I), Om. unfold owes in W. apply andb_true_iff in W.
          destruct W as [W1 W2]. apply negb_true_iff in W1. apply negb_true_iff in W2. rewrite W1, W2. reflexivity. }
        exfalso. assert (A : forallb (fun m => negb (owes t m)) (party t) = true).
        { apply forallb_forall. intros m I. destruct (owes t m) eqn:W; [| reflexivity]. exfalso.
          assert (Y : existsb (owes t) (party t) = true) by (apply existsb_exists; exists m; split; assumption).
          rewrite Y in X. discriminate X. }
        rewrite A in U. discriminate U.
      * right. right. split; [reflexivity |]. unfold closing. rewrite Ov.
        destruct (round t); [contradiction N; reflexivity |]. rewrite Nat.eqb_refl, P, C. eexists. reflexivity.
  - left. reflexivity.
  - exfalso. exact (not_told_badly t H P).
  - right. left. reflexivity.
Qed.

(** A round comes to one result, however often its next scene is asked for. *)
Theorem a_round_is_counted_once : forall t target fallen comes_to after,
  read t (Next_asked target fallen comes_to) = Reads after -> counts after target = false.
Proof.
  intros t target fallen comes_to after R. unfold read in R. destruct (ended t); [discriminate R |].
  injection R as R. subst after. destruct (counts t target) eqn:C.
  - unfold counts. change ((1 <=? round t) && (target =? S (round t)) && (round t <? round t) = false).
    rewrite Nat.ltb_irrefl. apply andb_false_r.
  - exact C.
Qed.

(** Once the end is decided no scene is told, no round closes, nobody declares
    and nobody sits. The campaign ends as it was decided and in no other way. *)
Theorem a_decided_end_is_the_only_end : forall t e, decided t = Some e -> ended t = false ->
  (forall s, turn_of t s = Refuses Over) /\ waiting t = [] /\
  (forall number offers, read t (Scene_told number offers) = Misread Over) /\
  read t Closed_by_hand_or_all = Misread Over /\
  (forall m, read t (Joined m) = Misread Over) /\
  (forall number s choice, read t (Declared number s choice) = Misread Over) /\
  (forall how after, read t (Ended how) = Reads after -> exists claimed, how = Some claimed /\ same_end e claimed = true).
Proof.
  intros t e D O. assert (Ov : over t = true) by (unfold over; rewrite D; reflexivity).
  split; [intros s; unfold turn_of; rewrite Ov; reflexivity |].
  split; [unfold waiting; rewrite Ov; reflexivity |].
  split; [intros number offers; unfold read; rewrite O, D; reflexivity |].
  split; [unfold read; rewrite O, D; reflexivity |].
  split; [intros m; unfold read; rewrite O, D; reflexivity |].
  split; [intros number s choice; unfold read; rewrite O, D; reflexivity |].
  intros how after R. unfold read in R. rewrite O, D in R. destruct how as [claimed |]; [| discriminate R].
  exists claimed. split; [reflexivity |]. destruct (same_end e claimed); [reflexivity | discriminate R].
Qed.

(** ---- From the open ---- *)

Record seated_well (sitting_down : list (member seat)) : Prop := Seated_well {
  s_differ : NoDup (map who sitting_down);
  s_operator : forall m n, In m sitting_down -> In n sitting_down ->
    operators m = true -> operators n = true -> who m = who n;
  s_stand : forall m, In m sitting_down -> down m = false
}.

(** Every table that the worker can reach. *)
Inductive reached : table seat decision -> Prop :=
  | Opens : forall sitting_down d fits after, seated_well sitting_down -> fair (result d) ->
      read_all d (opened sitting_down) (when_measured fits [Asks_next]) = Some after -> reached after
  | Goes_on : forall stand_in t a comes fits lines after, reached t -> ended t = false -> fair comes ->
      written t a = Write lines ->
      read_all (details_of stand_in t a comes) t (when_measured fits lines) = Some after -> reached after.

Lemma opening_is_ready : forall sitting_down, seated_well sitting_down -> ready (opened sitting_down).
Proof.
  intros sitting_down H. destruct H as [D O U].
  assert (Stands : (match sitting_down with [] => false | _ :: _ => true end) = true ->
    exists m, In m sitting_down /\ down m = false).
  { intros W. destruct sitting_down as [| m rest]; [discriminate W |]. exists m.
    split; [left; reflexivity | apply U; left; reflexivity]. }
  constructor; cbn; auto; try (intros W E; rewrite E in W; discriminate W);
    try (intros N; exfalso; apply N; reflexivity); try (intros x []; fail).
Qed.

(** From the open to the end, every table stays one that goes on. *)
Theorem every_table_goes_on_until_its_end : forall t, reached t -> ended t = true \/ sound t.
Proof.
  intros t R. induction R as [sitting_down d fits after S F E | stand_in t a comes fits lines after R IH O F W E].
  - destruct (asking_goes_well d (opened sitting_down) (opening_is_ready _ S) F) as [first [E1 G]].
    assert (L : leaves d (opened sitting_down) [Asks_next]).
    { apply leaves_sound. exists first. split; [cbn [read_all]; rewrite E1; reflexivity | exact G]. }
    destruct (measured_well d _ _ fits L) as [last [E2 G2]]. rewrite E2 in E. injection E as E. subst last. exact G2.
  - destruct IH as [IH | IH]; [rewrite IH in O; discriminate O |].
    destruct (what_is_written_is_read_back stand_in t a comes fits lines IH F W) as [last [E2 [_ G2]]].
    rewrite E2 in E. injection E as E. subst last. exact G2.
Qed.

End Play.
