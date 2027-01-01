(** What a TRPG table asks the host, and what becomes of each answer.

    The turns know that a story, a decision or a declaration is waited for. Its
    name, its time and its words stand beside them in the table that
    lib/trpg_table/trpg_state.ml folds from the log, and the host is asked by
    those. If the two went apart, a campaign would wait for an answer that
    nobody was asked for. A seat is asked by its number and its round, which
    the turns know themselves.

    The answers know that something is always written, as long as the line that
    ends a campaign is one that ends it. Which line that is, and whether the
    log takes it, the rules of a round, of the campaigns and of the turns say. *)

From Stdlib Require Import Arith Bool BinInt List Lia.
From MascTrpgRules Require TrpgRulesLaws.
From MascTrpgScenes Require TrpgSceneLaws.
From MascTrpgCampaigns Require TrpgCampaignsLaws.
From MascTrpgTurns Require TrpgTurnLaws Composition.
From MascTrpgAnswers Require TrpgAnswerLaws.
Import ListNotations.
Module R := TrpgRulesLaws.
Module S := TrpgSceneLaws.
Module C := TrpgCampaignsLaws.
Module T := TrpgTurnLaws.
Module Play := MascTrpgTurns.Composition.
Module A := TrpgAnswerLaws.

(** ---- Whatever the turns wait for is asked for ---- *)

Section Asking.
Context {seat name : Type}.
Variable same : seat -> seat -> bool.
Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.

(** What the table keeps beside the turns: trpg_state.ml, [asks], [stall] and
    [scenes]. A name stands for all that a request says of itself. *)
Record facts := Facts {
  story : option name;
  decision : option name;
  declaration : option name;
  refused : option name;   (** The story that the operator decides about. *)
  told : list nat          (** The scenes, by their rounds. *)
}.

Definition nothing : facts := Facts None None None None [].

(** What one event adds: trpg_state.ml, [step]. *)
Definition hears (f : facts) (called : name) (one : T.event seat R.decision) : facts :=
  match one with
  | T.Next_asked _ _ _ => Facts (Some called) (decision f) (declaration f) (refused f) (told f)
  | T.Decision_asked => Facts (story f) (Some called) (declaration f) (refused f) (told f)
  | T.Operator_asked => Facts (story f) (decision f) (Some called) (refused f) (told f)
  | T.Telling_refused => Facts (story f) (decision f) (declaration f) (Some called) (told f)
  | T.Scene_told number _ => Facts (story f) (decision f) (declaration f) None (number :: told f)
  | T.End_told _ | T.Ended _ => Facts (story f) (decision f) (declaration f) None (told f)
  | T.Decision_answered | T.Declared _ _ _ | T.Operator_answered | T.Closed_by_hand_or_all | T.Joined _
  | T.Plays_nothing => f
  end.

(** A table and what stands beside it, folded from the same lines. *)
Inductive logged : T.table seat R.decision -> facts -> Prop :=
  | Begins : forall party, logged (T.opened party) nothing
  | Reads : forall t f one called after, logged t f -> T.read same Play.same_end t one = T.Reads after ->
      logged after (hears f called one).

Record knows (t : T.table seat R.decision) (f : facts) : Prop := Knows {
  the_story : T.next t = T.The_host_tells -> story f <> None;
  the_decision : T.next t = T.The_operator_decides -> decision f <> None;
  the_declaration : T.question t = true -> declaration f <> None;
  the_refused : T.next t = T.Told_badly \/ T.next t = T.The_operator_decides -> refused f <> None;
  the_scene : T.round t <> 0 -> In (T.round t) (told f)
}.

Lemma the_facts_are_there : forall t f, logged t f -> knows t f.
Proof.
  intros t f L. induction L as [party | t f one called after L IH R].
  - constructor; cbn; try discriminate; try (intros [E | E]; discriminate E). intros N. contradiction N. reflexivity.
  - destruct IH as [St De Dn Re Sc]. unfold T.read in R. destruct (T.ended t); [discriminate R |].
    destruct one as [target fallen comes_to | number offers | number | | | | number s choice | | | | m | how |].
    + injection R as R. subst after. destruct (T.counts t target); constructor; cbn; try discriminate; try exact Dn;
        try exact Sc; intros [E | E]; discriminate E.
    + destruct (T.decided t); [discriminate R |]. destruct (number =? S (T.round t)); [| discriminate R].
      destruct (1 <=? offers); [| discriminate R]. injection R as R. subst after.
      constructor; cbn; try discriminate; try exact Dn; try (intros [E | E]; discriminate E). intros _. left. reflexivity.
    + destruct (T.decided t); [| discriminate R]. destruct (T.end_told t); [discriminate R |].
      destruct (number =? S (T.round t)); [| discriminate R]. injection R as R. subst after.
      constructor; cbn; try discriminate; try exact Dn; try exact Sc; intros [E | E]; discriminate E.
    + injection R as R. subst after. constructor; cbn; try discriminate; assumption.
    + destruct (T.next t) eqn:N; try discriminate R. injection R as R. subst after.
      constructor; cbn; try discriminate; try assumption. intros _. apply Re. left. reflexivity.
    + destruct (T.next t) eqn:N; try discriminate R. injection R as R. subst after.
      constructor; cbn; try discriminate; try assumption. intros _. apply Re. right. reflexivity.
    + destruct (T.decided t); [discriminate R |]. destruct (T.round t) eqn:Q; [discriminate R |].
      destruct (number =? S n); [| discriminate R]. unfold T.read_declaration in R.
      destruct (T.member_of same t s) as [m |]; [| discriminate R]. destruct (T.down m); [discriminate R |].
      destruct (T.has_declared same t s); [discriminate R |].
      assert (M : after = T.marked t s).
      { destruct choice as [picked |]; [destruct (T.offered t picked) |]; try discriminate R;
          injection R as R; symmetry; exact R. }
      subst after. constructor; cbn; try assumption. rewrite Q. exact Sc.
    + injection R as R. subst after. constructor; cbn; try discriminate; assumption.
    + injection R as R. subst after. constructor; cbn; try discriminate; assumption.
    + destruct (T.decided t); [discriminate R |]. injection R as R. subst after. constructor; cbn; assumption.
    + destruct (T.decided t); [discriminate R |]. injection R as R. subst after. constructor; cbn; assumption.
    + assert (E : after = T.finished t).
      { destruct (T.decided t) as [truly |], how as [claimed |]; try discriminate R;
          [destruct (Play.same_end truly claimed); [| discriminate R] |]; injection R as R; symmetry; exact R. }
      subst after. constructor; cbn; try discriminate; try exact Sc; intros [E | E]; discriminate E.
    + injection R as R. subst after. constructor; assumption.
Qed.

(** ---- What is asked ---- *)

Inductive request :=
  | Tells (called : name)
  | Draws (called : name)
  | Decides (called : name)
  | Declares (called : name)
  | Acts (number : nat) (who : seat)
  | Goes_on (called : name).

(** trpg_seats.ml, [requests]: each seat is shown the scene. *)
Definition asks_the_seats (t : T.table seat R.decision) (f : facts) : list request :=
  if existsb (Nat.eqb (T.round t)) (told f) then map (fun one => Acts (fst one) (snd one)) (T.asked_seats same t)
  else [].

(** trpg_ask.ml, [decision]: a decision shows why the story was refused. *)
Definition asks_a_decision (t : T.table seat R.decision) (f : facts) : option request :=
  match T.open_decision t (decision f) with
  | None => None
  | Some called => match refused f with Some _ => Some (Decides called) | None => None end
  end.

(** trpg_ask.ml, [declaration]: it shows the choices of the scene to the
    operator's character. *)
Definition asks_a_declaration (t : T.table seat R.decision) (f : facts) : option request :=
  match T.open_question t (declaration f) with
  | None => None
  | Some called =>
    match T.operator_up t with
    | None => None
    | Some _ => if existsb (Nat.eqb (T.round t)) (told f) then Some (Declares called) else None
    end
  end.

(** trpg_flow.ml, [requests]. [picture]: the oldest one that is waited for.
    [next]: the story of the next campaign, while it is asked for. *)
Definition asked_for (t : T.table seat R.decision) (f : facts) (picture next : option name) : list request :=
  A.listed (T.ended t) (option_map Tells (T.open_story t (story f))) (option_map Draws picture) (asks_the_seats t f)
    (asks_a_decision t f) (asks_a_declaration t f) (option_map Goes_on next).

(** What the turns make of the answer: trpg_play.ml, [story], [decision],
    [declaration] and [seat]. A picture plays nothing, and the next campaign
    is another table. *)
Definition taken (t : T.table seat R.decision) (one : request) : Prop :=
  match one with
  | Tells _ =>
    (exists lines, T.telling_told t = T.Write lines) /\
    (forall again, exists lines, T.telling_failed t again = T.Write lines)
  | Draws _ => True
  | Decides _ => forall again, exists lines, T.deciding t again = T.Write lines
  | Declares _ => exists s lines, T.operator_declaring same t = Some (s, lines)
  | Acts _ s => exists lines, T.declaring same t s = Some lines
  | Goes_on _ => True
  end.

Lemma listed_is : forall over story picture seats decision declaration next (one : request),
  In one (A.listed over story picture seats decision declaration next) <->
  picture = Some one \/ (over = true /\ next = Some one) \/
  (over = false /\ (story = Some one \/ In one seats \/ decision = Some one \/ declaration = Some one)).
Proof.
  intros over s p seats d q n one. unfold A.listed. destruct over; rewrite ?in_app_iff, ?A.held_is; intuition discriminate.
Qed.

(** Nothing is asked that the turns would not take the answer to. *)
Theorem the_turns_take_every_answer : forall t f picture next one, In one (asked_for t f picture next) -> taken t one.
Proof.
  intros t f picture next one I. unfold asked_for in I. apply listed_is in I.
  destruct I as [E | [[_ E] | [_ [E | [E | [E | E]]]]]].
  - destruct picture as [called |]; [| discriminate E]. injection E as E. subst one. exact Logic.I.
  - destruct next as [called |]; [| discriminate E]. injection E as E. subst one. exact Logic.I.
  - unfold T.open_story in E. destruct (T.next t) eqn:N; try discriminate E.
    destruct (story f) as [called |]; [| discriminate E]. injection E as E. subst one. cbn [taken].
    unfold T.telling_told, T.telling_failed. rewrite N.
    split; [destruct (T.decided t) | intros [|]]; eexists; reflexivity.
  - unfold asks_the_seats in E. destruct (existsb (Nat.eqb (T.round t)) (told f)); [| destruct E].
    apply in_map_iff in E. destruct E as [[n s] [E I]]. cbn [fst snd] in E. subst one. cbn [taken].
    rewrite (T.an_asked_seat_declares same same_is_equal t n s I). eexists. reflexivity.
  - unfold asks_a_decision, T.open_decision in E.
    destruct (T.next t) eqn:N; try discriminate E.
    destruct (decision f) as [called |], (refused f); try discriminate E. injection E as E. subst one. cbn [taken].
    intros again. unfold T.deciding. rewrite N. eexists. reflexivity.
  - unfold asks_a_declaration, T.open_question in E.
    destruct (T.question t) eqn:Q; [| discriminate E].
    destruct (declaration f) as [called |], (T.operator_up t) as [m |] eqn:U; try discriminate E.
    destruct (existsb (Nat.eqb (T.round t)) (told f)); [| discriminate E]. injection E as E. subst one. cbn [taken].
    unfold T.operator_declaring. rewrite Q, U. eexists. eexists. reflexivity.
Qed.

(** ---- A campaign that goes on ---- *)

Variable rs : R.ruleset.
Variable checks : R.range.
Variables least many most_seats : nat.
Hypothesis kept : R.kept_assumptions rs = [true; true; true; true; true; true; true; true; true].

(** At every table of a campaign that goes on, the host is asked for more than a
    picture. Whatever the turns wait for is on the list, so the campaign needs
    nobody who looks at the table by themselves. *)
Theorem a_campaign_always_asks_somebody : forall t f picture next,
  Play.played same rs checks least many most_seats t -> logged t f -> T.ended t = false ->
  (T.next t = T.The_host_tells -> exists called, In (Tells called) (asked_for t f picture next)) /\
  (T.next t = T.The_operator_decides -> exists called, In (Decides called) (asked_for t f picture next)) /\
  (T.question t = true -> exists called, In (Declares called) (asked_for t f picture next)) /\
  (forall n s, In (n, s) (T.asked_seats same t) -> In (Acts n s) (asked_for t f picture next)) /\
  exists one, In one (asked_for t f picture next) /\ forall called, one <> Draws called.
Proof.
  intros t f picture next P L O.
  assert (Sound : T.sound same t).
  { destruct (Play.a_campaign_goes_on_until_its_end same same_is_equal rs checks least many most_seats kept t P) as [E | E];
      [rewrite E in O; discriminate O | exact E]. }
  destruct (the_facts_are_there t f L) as [St De Dn Re Sc].
  assert (Told : T.next t = T.The_host_tells -> exists called, In (Tells called) (asked_for t f picture next)).
  { intros N. destruct (story f) as [called |] eqn:F; [| contradiction (St N eq_refl)]. exists called.
    apply listed_is. right. right. split; [exact O |]. left. unfold T.open_story. rewrite N, F. reflexivity. }
  assert (Chosen : T.next t = T.The_operator_decides -> exists called, In (Decides called) (asked_for t f picture next)).
  { intros N. destruct (decision f) as [called |] eqn:F; [| contradiction (De N eq_refl)].
    destruct (refused f) as [why |] eqn:G; [| contradiction (Re (or_intror N) eq_refl)]. exists called.
    apply listed_is. right. right. split; [exact O |]. right. right. left.
    unfold asks_a_decision, T.open_decision. rewrite N, F, G. reflexivity. }
  assert (The_scene : T.next t = T.Nothing_asked -> existsb (Nat.eqb (T.round t)) (told f) = true).
  { intros N. apply existsb_exists. exists (T.round t).
    split; [exact (Sc (T.a_scene_is_played same t Sound N)) | apply Nat.eqb_refl]. }
  assert (Seat : T.question t = true -> exists called, In (Declares called) (asked_for t f picture next)).
  { intros Q. destruct (declaration f) as [called |] eqn:F; [| contradiction (Dn Q eq_refl)]. exists called.
    pose proof (T.asked_only_while_playing same t Sound Q) as N.
    destruct (T.operator_up_owes same t Sound N Q) as [m [U _]].
    apply listed_is. right. right. split; [exact O |]. right. right. right.
    unfold asks_a_declaration, T.open_question. rewrite Q, F, U, (The_scene N). reflexivity. }
  assert (Seats : forall n s, In (n, s) (T.asked_seats same t) -> In (Acts n s) (asked_for t f picture next)).
  { intros n s I. destruct (T.asked_seats_are same t n s I) as [_ [_ [_ [N _]]]].
    apply listed_is. right. right. split; [exact O |]. right. left. unfold asks_the_seats. rewrite (The_scene N).
    apply in_map_iff. exists (n, s). split; [reflexivity | exact I]. }
  split; [exact Told |]. split; [exact Chosen |]. split; [exact Seat |]. split; [exact Seats |].
  destruct (T.a_campaign_always_waits_for_somebody same t Sound) as [W | [W | [W | W]]].
  - destruct (Told W) as [called I]. eexists. split; [exact I | intros c E; discriminate E].
  - destruct (Chosen W) as [called I]. eexists. split; [exact I | intros c E; discriminate E].
  - destruct W as [s [lines W]]. unfold T.operator_declaring in W. destruct (T.question t) eqn:Q; [| discriminate W].
    destruct (Seat eq_refl) as [called I]. eexists. split; [exact I | intros c E; discriminate E].
  - destruct (T.asked_seats same t) as [| [n s] rest] eqn:E; [contradiction W; reflexivity |].
    exists (Acts n s). split; [apply Seats; left; reflexivity | intros c X; discriminate X].
Qed.

(** Why a decision is read only behind a story that was refused: the table
    could not say what it is about, and would wait for an answer that nobody
    is asked for. *)
Example a_decision_about_nothing_would_be_asked_of_nobody : forall party called,
  asked_for (T.with_next (T.opened party) T.The_operator_decides) (hears nothing called T.Decision_asked) None None = [].
Proof. reflexivity. Qed.

End Asking.

(** ---- The end that stands for an answer ---- *)

(** trpg_ending.ml, [of_decision] and [decision]. *)
Definition of_decision (how : R.decision) : C.ending :=
  match how with
  | R.GoalMet => C.GoalMet
  | R.GoalMissed => C.GoalMissed
  | R.PartyDown => C.PartyDown
  end.

Definition decision_of (how : C.ending) : option R.decision :=
  match how with
  | C.GoalMet => Some R.GoalMet
  | C.GoalMissed => Some R.GoalMissed
  | C.PartyDown => Some R.PartyDown
  | C.StoppedByOperator => None
  | C.Broken _ => None
  end.

(** trpg_write.ml, [escape]. *)
Definition by_escape (how : A.escape) : C.ending :=
  match how with
  | A.The_operator_stops => C.StoppedByOperator
  | A.An_answer_does_not_fit => C.Broken C.AnswerUnkeepable
  | A.No_decision_came => C.Broken C.DecisionUnanswered
  | A.The_request_does_not_fit => C.Broken C.NarrationRequestUnfit
  | A.The_story_does_not_fit => C.Broken C.NarrationAnswerUnkeepable
  end.

(** trpg_flow.ml, [ended_as]. *)
Definition ended_as (how : A.ending) : C.ending :=
  match how with
  | A.As_decided how => of_decision how
  | A.By_escape how => by_escape how
  end.

(** Every end that a write leaves room for is one that the log takes, whatever
    was decided. So an answer that is too long can always end the campaign. *)
Theorem every_end_that_may_come_is_read : forall {seat : Type} (same : seat -> seat -> bool) t one,
  T.ended t = false -> In one (A.ends T.decided t) ->
  T.read same Play.same_end t (T.Ended (decision_of (ended_as one))) = T.Reads (T.finished t).
Proof.
  intros seat same t one O I. unfold A.ends in I. unfold T.read. rewrite O.
  destruct (T.decided t) as [how |] eqn:D.
  - destruct I as [I | []]. subst one. destruct how; reflexivity.
  - apply in_map_iff in I. destruct I as [escape [E _]]. subst one. destruct escape; reflexivity.
Qed.

(** A campaign that an answer ended before anything was decided opens the next
    one by itself only when the operator chose to stop it. One that broke opens
    none, or campaign after campaign could break the same way. *)
Theorem a_broken_campaign_opens_no_other : forall {seat : Type} (t : T.table seat R.decision) follows what,
  T.decided t = None ->
  (C.opens_next follows (ended_as (A.ending_of T.decided t (A.ends_as what))) = true <->
   what = A.A_decision A.Stops /\ follows <> C.Stop).
Proof.
  intros seat t follows what D. unfold A.ending_of. rewrite D.
  destruct what as [| | | [] |], follows; cbn; intuition congruence.
Qed.

(** ---- An answer is always kept ---- *)

Section Keeping.
Context {seat name shapes words time other rest reason : Type}.
Variable same : seat -> seat -> bool.
Variable same_name : name -> name -> bool.
Hypothesis a_name_is_itself : forall one, same_name one one = true.

(** What is measured of a campaign: trpg_state.ml, [t]. An end writes [turns]
    and [how], a picture [pictures] and [undrawn], and an answer that gave no
    next campaign [untold]. [beside] is the rest. *)
Record shown := Shown {
  turns : T.table seat R.decision;
  pictures : S.pictures name;
  undrawn : option (S.asked name * words * time);
  how : option (C.ending * time);
  untold : option (words * time);
  beside : rest
}.

Inductive write :=
  | Ends (one : C.ending) (ends_at : time)
  | Drawn (asked : S.asked name) (what : shapes)
  | Undrawn (asked : S.asked name) (why : words) (refused_at : time)
  | Untold (why : words) (refused_at : time)
  | Plays (what : other).

(** What any other write leaves. *)
Variable played : shown -> other -> option shown.
(** What follows the campaign: trpg_state.ml, [follows]. *)
Variable follows : rest -> C.choice.

(** Where the campaign of this number stands: trpg_campaigns.ml, [state_of]. *)
Variable number : nat.
Definition stands (s : shown) : C.state :=
  match how s with
  | None => C.Playing number
  | Some (one, _) => C.Over number one
  end.

Definition without (s : shown) (asked : S.asked name) (last : option (S.asked name * words * time)) : option shown :=
  match C.step (stands s) C.Picture, S.picture_came same_name (pictures s) asked with
  | Some _, Some others => Some (Shown (turns s) others last (how s) (untold s) (beside s))
  | Some _, None => None
  | None, _ => None
  end.

(** trpg_state.ml, [asks_next]. *)
Definition asks_next (s : shown) : bool :=
  T.ended (turns s) &&
  match how s with
  | Some (one, _) =>
    C.asks_next (follows (beside s)) one (match S.waited_for (pictures s) with [] => false | _ :: _ => true end)
      (match untold s with Some _ => true | None => false end)
  | None => false
  end.

(** trpg_flow.ml, [left]: the campaign takes the write, and the log folds it
    into the table. *)
Definition left (s : shown) (one : write) : option shown :=
  match one with
  | Ends one ends_at =>
    match C.step (stands s) (C.Finish one), T.read same Play.same_end (turns s) (T.Ended (decision_of one)) with
    | Some _, T.Reads after => Some (Shown after (pictures s) (undrawn s) (Some (one, ends_at)) (untold s) (beside s))
    | Some _, T.Misread _ => None
    | None, _ => None
    end
  | Drawn asked _ => without s asked (undrawn s)
  | Undrawn asked why refused_at => without s asked (Some (asked, why, refused_at))
  | Untold why refused_at =>
    if asks_next s then
      match C.step (stands s) C.Follow with
      | Some _ => Some (Shown (turns s) (pictures s) (undrawn s) (how s) (Some (why, refused_at)) (beside s))
      | None => None
      end
    else None
  | Plays what => played s what
  end.

(** The time whose text is the longest, and the words of a refusal that room is
    left for: trpg_flow.ml, [widest_time], and trpg_play.ml, [unkept_picture]
    and [unkept_story]. *)
Variables widest now : time.
Variable unkept : words.

(** Which reply or request cannot show this table after a write, whose campaign
    took so long: trpg_flow.ml, [too_long] and [requests]. *)
Variable shows : shown -> write * option time -> option reason.
(** Whether the log could read the line back: trpg_log.ml, [unreadable]. *)
Variable unreadable : write -> option reason.
Variable not_taken : reason.

(** The refusal that room is left for: of the oldest picture that is waited
    for, and once there is none, of the story of the next campaign. *)
Definition refusal (at_time : time) (s : shown) : option write :=
  match S.waited_for (pictures s) with
  | asked :: _ => Some (Undrawn asked unkept at_time)
  | [] => if asks_next s then Some (Untold unkept at_time) else None
  end.

(** trpg_flow.ml, [misfit]. Whatever the host brings for a picture or for the
    next campaign, the table without it has to fit too. *)
Fixpoint misfit_of (owed : nat) (s : shown) (said : write * option time) : option reason :=
  match shows s said with
  | Some why => Some why
  | None =>
    match owed, refusal widest s with
    | O, _ => None
    | S _, None => None
    | S fewer, Some one =>
      match left s one with
      | Some after => misfit_of fewer after said
      | None => Some not_taken
      end
    end
  end.
Definition owes (s : shown) : nat := 
  length (S.waited_for (pictures s)) + match untold s with Some _ => 0 | None => 1 end.
Definition misfit (s : shown) : write * option time -> option reason := misfit_of (owes s) s.

(** trpg_flow.ml, [measure]. *)
Definition measure (s : shown) (one : write) : A.measured :=
  match left s one with
  | None => A.Too_long not_taken
  | Some after =>
    match unreadable one with
    | Some why => A.Too_long why
    | None => match misfit after (one, None) with Some why => A.Too_long why | None => A.Fits after end
    end
  end.

(** trpg_flow.ml, [end_misfit]. *)
Definition end_misfit (s : shown) (one : A.ending) : option reason :=
  let ends := Ends (ended_as one) widest in
  match left s ends with
  | None => Some not_taken
  | Some after => misfit after (ends, Some widest)
  end.

Definition end_now (one : A.ending) : write := Ends (ended_as one) now.
Definition decided (s : shown) : option R.decision := T.decided (turns s).
Definition ended (s : shown) : bool := T.ended (turns s).

(** trpg_flow.ml, [kept]. *)
Definition keep (s : shown) : A.answered -> write -> (reason -> option write) -> A.kept :=
  A.keep decided ended measure end_misfit end_now s.
Definition reached : shown -> shown -> Prop := A.reached decided ended measure end_misfit.

(** ---- What the measure of the host has to keep ---- *)

(** The same table, which holds the widest time where the other holds any. *)
Definition no_wider {what : Type} (one wide : option (what * time)) : Prop :=
  match one, wide with
  | Some (what, at_time), Some (as_wide, at_widest) => what = as_wide /\ (at_time = at_widest \/ at_widest = widest)
  | None, None => True
  | Some _, None => False
  | None, Some _ => False
  end.
Definition narrower (s wide : shown) : Prop :=
  turns s = turns wide /\ pictures s = pictures wide /\ beside s = beside wide /\
  no_wider (undrawn s) (undrawn wide) /\ no_wider (how s) (how wide) /\ no_wider (untold s) (untold wide).

(** The receipt of a write names the end and never its time, and that of a
    picture or of a story that did not come names nothing:
    trpg_table_worker_state.ml, [said]. *)
Inductive says_no_more : write * option time -> write * option time -> Prop :=
  | The_same : forall said, says_no_more said said
  | An_end_now : forall one, says_no_more (Ends one now, None) (Ends one widest, Some widest)
  | A_refusal : forall asked why refused_at one, says_no_more (Undrawn asked why refused_at, None) (one, None)
  | No_story : forall why refused_at one, says_no_more (Untold why refused_at, None) (one, None).

(** A reply is not longer for a shorter time or for less that it says. The
    seconds that a campaign took follow from its end, so for another end they
    have to be given at their widest: trpg_tally.ml, [to_json]. *)
Definition no_more_seconds (s wide : shown) (more : write * option time) : Prop :=
  how s = how wide \/ snd more = Some widest.
Hypothesis a_shorter_reply_fits : forall s wide said more,
  narrower s wide -> says_no_more said more -> no_more_seconds s wide more -> shows wide more = None -> shows s said = None.
(** The log reads the line of an end, of a picture that was not kept, and of a
    story that was not. *)
Hypothesis an_end_is_readable : forall one, unreadable (Ends one now) = None.
Hypothesis a_refusal_is_readable : forall asked, unreadable (Undrawn asked unkept now) = None.
Hypothesis no_story_is_readable : unreadable (Untold unkept now) = None.

(** ---- *)

(** A campaign takes its pictures while it is played and after its end. *)
Lemma a_picture_may_come : forall s asked last, without s asked last =
  match S.picture_came same_name (pictures s) asked with
  | Some others => Some (Shown (turns s) others last (how s) (untold s) (beside s))
  | None => None
  end.
Proof. intros s asked last. unfold without, stands. destruct (how s) as [[one at_time] |]; reflexivity. Qed.

Lemma fewer_are_owed : forall s asked last after, without s asked last = Some after ->
  length (S.waited_for (pictures after)) < length (S.waited_for (pictures s)).
Proof.
  intros s asked last after W. rewrite a_picture_may_come in W. unfold S.picture_came in W.
  destruct (existsb (S.is_ask same_name asked) (S.waited_for (pictures s))) eqn:E; [| discriminate W].
  injection W as W. subst after. cbn [pictures S.waited_for].
  pose proof (filter_length (S.is_ask same_name asked) (S.waited_for (pictures s))) as L.
  apply existsb_exists in E. destruct E as [one [I E]].
  assert (F : In one (filter (S.is_ask same_name asked) (S.waited_for (pictures s)))) by (apply filter_In; split; assumption).
  destruct (filter (S.is_ask same_name asked) (S.waited_for (pictures s))); [destruct F |]. cbn [length] in L. lia.
Qed.

Lemma a_refusal_is_owed_once : forall s one after, refusal widest s = Some one -> left s one = Some after ->
  owes after < owes s.
Proof.
  intros s one after R L. unfold refusal in R. destruct (S.waited_for (pictures s)) as [| asked others] eqn:W.
  - destruct (asks_next s) eqn:N; [| discriminate R]. injection R as R. subst one. cbn [left] in L. rewrite N in L.
    destruct (C.step (stands s) C.Follow); [| discriminate L]. injection L as L. subst after. unfold owes. cbn [pictures untold].
    destruct (untold s) eqn:U; [| lia]. exfalso. unfold asks_next in N. rewrite U in N.
    apply andb_true_iff in N. destruct N as [_ N]. destruct (how s) as [[one at_time] |]; [| discriminate N].
    unfold C.asks_next in N. rewrite andb_false_r in N. discriminate N.
  - injection R as R. subst one. cbn [left] in L. pose proof (fewer_are_owed s asked _ after L) as F. unfold owes.
    rewrite a_picture_may_come in L. destruct (S.picture_came same_name (pictures s) asked); [| discriminate L].
    injection L as L. subst after. cbn [pictures untold] in *. lia.
Qed.

Lemma nothing_owed : forall s, owes s = 0 -> refusal widest s = None.
Proof.
  intros s O. unfold owes in O. unfold refusal. destruct (S.waited_for (pictures s)) as [| asked others]; [| cbn in O; lia].
  destruct (untold s) eqn:U; [| cbn in O; lia]. unfold asks_next. rewrite U.
  destruct (how s) as [[one at_time] |]; [| rewrite andb_false_r; reflexivity].
  unfold C.asks_next. rewrite !andb_false_r. reflexivity.
Qed.

Lemma counted_once_enough : forall n m s said, owes s <= n -> owes s <= m -> misfit_of n s said = misfit_of m s said.
Proof.
  induction n as [| n IH]; intros m s said N M; destruct m as [| m]; cbn [misfit_of];
    destruct (shows s said); try reflexivity; destruct (refusal widest s) as [one |] eqn:R; try reflexivity;
    try (rewrite nothing_owed in R; [discriminate R | lia]).
  destruct (left s one) as [after |] eqn:L; [| reflexivity]. pose proof (a_refusal_is_owed_once s one after R L). apply IH; lia.
Qed.

Lemma room_for_a_refusal : forall s said, misfit s said = None -> shows s said = None /\
  forall one, refusal widest s = Some one -> exists after, left s one = Some after /\ misfit after said = None.
Proof.
  intros s said M. unfold misfit in M. destruct (owes s) as [| n] eqn:O; cbn [misfit_of] in M;
    destruct (shows s said); try discriminate M; (split; [reflexivity |]); intros one R;
    [rewrite (nothing_owed s O) in R; discriminate R |]. rewrite R in M.
  destruct (left s one) as [after |] eqn:L; [| discriminate M]. exists after. split; [reflexivity |].
  rewrite <- M. pose proof (a_refusal_is_owed_once s one after R L). apply counted_once_enough; lia.
Qed.

Lemma the_same_is_asked : forall s wide, narrower s wide -> asks_next s = asks_next wide.
Proof.
  intros s wide [Tu [Pi [Be [_ [Ho Unt]]]]]. unfold asks_next. rewrite Tu, Pi, Be.
  destruct (how s) as [[one t] |], (how wide) as [[as_wide u] |]; cbn in Ho; try contradiction; [| reflexivity].
  destruct Ho as [E _]. subst as_wide. f_equal. f_equal.
  destruct (untold s) as [[a x] |], (untold wide) as [[b y] |]; cbn in Unt; try contradiction; reflexivity.
Qed.

Lemma as_wide : forall {what : Type} (one : option (what * time)), no_wider one one.
Proof. intros what [[a t] |]; cbn; [split; [reflexivity | left; reflexivity] | exact Logic.I]. Qed.

Lemma a_narrower_table_fits : forall n s wide said more, narrower s wide -> says_no_more said more ->
  no_more_seconds s wide more -> misfit_of n wide more = None -> misfit_of n s said = None.
Proof.
  induction n as [| n IH]; intros s wide said more W L N M; cbn [misfit_of] in *;
    (destruct (shows wide more) eqn:X; [discriminate M |]); rewrite (a_shorter_reply_fits s wide said more W L N X); [reflexivity |].
  pose proof (the_same_is_asked s wide W) as Same. unfold refusal in *. rewrite Same.
  pose proof W as [Tu [Pi [Be [Un [Ho Unt]]]]]. rewrite Pi. destruct (S.waited_for (pictures wide)) as [| asked others].
  - destruct (asks_next wide) eqn:K; [| reflexivity]. cbn [left] in *. rewrite Same. rewrite K in M.
    assert (Both : forall t : shown, C.step (stands t) C.Follow = Some (stands t)).
    { intros t. unfold stands. destruct (how t) as [[one at_time] |]; reflexivity. }
    rewrite Both in *. apply (IH _ _ _ _) with (2 := L) (4 := M); [| exact N].
    repeat split; cbn; try assumption. left. reflexivity.
  - cbn [left] in *. rewrite a_picture_may_come in *. rewrite Pi.
    destruct (S.picture_came same_name (pictures wide) asked) as [later |]; [| discriminate M].
    apply (IH _ _ _ _) with (2 := L) (4 := M); [| exact N]. repeat split; cbn; try assumption. left. reflexivity.
Qed.

Lemma narrower_fits : forall s wide said more, narrower s wide -> says_no_more said more ->
  no_more_seconds s wide more -> misfit wide more = None -> misfit s said = None.
Proof.
  intros s wide said more W L N M. unfold misfit in *. replace (owes s) with (owes wide).
  - exact (a_narrower_table_fits _ s wide said more W L N M).
  - destruct W as [_ [Pi [_ [_ [_ Unt]]]]]. unfold owes. rewrite Pi. f_equal.
    destruct (untold s) as [[a x] |], (untold wide) as [[b y] |]; cbn in Unt; try contradiction; reflexivity.
Qed.

(** The answers suppose this of the host. Here it is what the turns read and
    what the host measures. *)
Lemma the_end_ends : forall s one, end_misfit s one = None ->
  exists after, measure s (end_now one) = A.Fits after /\ ended after = true.
Proof.
  intros s one M. unfold end_misfit, measure, end_now in *. cbn [left] in *.
  destruct (C.step (stands s) (C.Finish (ended_as one))); [| discriminate M].
  destruct (T.read same Play.same_end (turns s) (T.Ended (decision_of (ended_as one)))) as [after | why] eqn:E; [| discriminate M].
  rewrite an_end_is_readable. eexists. rewrite (narrower_fits _ _ _ _) with (4 := M).
  - split; [reflexivity |]. unfold ended. cbn [turns]. unfold T.read in E. destruct (T.ended (turns s)); [discriminate E |].
    destruct (T.decided (turns s)) as [truly |], (decision_of (ended_as one)) as [claimed |]; try discriminate E;
      [destruct (Play.same_end truly claimed); [| discriminate E] |]; injection E as E; subst after; reflexivity.
  - unfold narrower. cbn. repeat (split; [first [reflexivity | apply as_wide | split; [reflexivity | right; reflexivity]] |]). apply as_wide.
  - apply An_end_now.
  - right. reflexivity.
Qed.

(** While a campaign goes on, whatever the host brings is kept. *)
Theorem an_answer_is_always_kept : forall first s, reached first s -> ended s = false ->
  forall what came instead, exists one after, keep s what came instead = A.Written one after /\ reached first after.
Proof. exact (A.an_answer_is_always_kept decided ended measure end_misfit end_now the_end_ends). Qed.

Lemma what_was_taken_fits : forall s one after, A.takes decided ended measure end_misfit s one = A.Fits after ->
  misfit after (one, None) = None.
Proof.
  intros s one after K. unfold A.takes, measure in K. destruct (left s one) as [next |]; [| discriminate K].
  destruct (unreadable one); [discriminate K |]. destruct (misfit next (one, None)) eqn:M; [discriminate K |].
  destruct (ended next); [injection K as K; subst after; exact M |].
  destruct (A.first_misfit end_misfit next (A.ends decided next)); [discriminate K |]. injection K as K. subst after. exact M.
Qed.

Lemma an_undrawn_picture_is_taken : forall first s asked others, reached first s ->
  S.waited_for (pictures s) = asked :: others ->
  exists after, A.takes decided ended measure end_misfit s (Undrawn asked unkept now) = A.Fits after.
Proof.
  intros first s asked others Re W.
  assert (Fits : exists before, misfit s (before, None) = None).
  { destruct Re as [one s K | before one s _ K]; exists one; exact (what_was_taken_fits _ _ _ K). }
  destruct Fits as [before Fits]. destruct (room_for_a_refusal s _ Fits) as [_ Room].
  destruct (Room (Undrawn asked unkept widest)) as [wide [L M]]; [unfold refusal; rewrite W; reflexivity |]. unfold A.takes, measure. cbn [left] in *.
  rewrite a_picture_may_come in *.
  destruct (S.picture_came same_name (pictures s) asked) as [later |] eqn:P; [| discriminate L]. injection L as L. subst wide.
  rewrite a_refusal_is_readable.
  rewrite (narrower_fits _ _ _ _) with (4 := M);
    [| unfold narrower; cbn; repeat (split; [first [reflexivity | apply as_wide | split; [reflexivity | right; reflexivity]] |]); apply as_wide
     | apply A_refusal | left; reflexivity].
  unfold ended. cbn [turns]. destruct (T.ended (turns s)) eqn:O; [eexists; reflexivity |].
  replace (A.first_misfit end_misfit _ _) with (@None reason); [eexists; reflexivity |]. symmetry. apply A.no_misfit.
  intros one J. change (In one (A.ends decided s)) in J.
  destruct (A.there_is_always_room_for_the_end decided ended measure end_misfit first s Re) as [E | Ends_fit];
    [unfold ended in E; rewrite O in E; discriminate E |].
  specialize (Ends_fit one J). unfold end_misfit in *. cbn [left turns pictures undrawn beside] in *.
  change (stands (Shown (turns s) later (Some (asked, unkept, now)) (how s) (untold s) (beside s))) with (stands s).
  destruct (C.step (stands s) (C.Finish (ended_as one))); [| discriminate Ends_fit].
  destruct (T.read same Play.same_end (turns s) (T.Ended (decision_of (ended_as one)))) as [over | why]; [| discriminate Ends_fit].
  destruct (room_for_a_refusal _ _ Ends_fit) as [_ Later]. destruct (Later (Undrawn asked unkept widest)) as [wide [L Fit]]; [unfold refusal; cbn [pictures]; rewrite W; reflexivity |].
  cbn [left] in L. rewrite a_picture_may_come in L. cbn [pictures turns how beside] in L. rewrite P in L.
  injection L as L. subst wide.
  apply (narrower_fits _ _ _ _) with (4 := Fit); [| apply The_same | left; reflexivity].
  unfold narrower. cbn. repeat (split; [first [reflexivity | split; [reflexivity | right; reflexivity]] |]). apply as_wide.
Qed.

(** What the host brings for a picture is always kept too, as it came or as a
    refusal, also once the campaign has ended. It never ends a campaign, and
    the picture is not waited for any more. *)
Theorem a_picture_is_always_kept : forall first s asked others came, reached first s ->
  S.waited_for (pictures s) = asked :: others ->
  (exists what, came = Drawn asked what) \/ (exists why, came = Undrawn asked why now) ->
  exists one after, keep s A.A_picture came (fun _ => Some (Undrawn asked unkept now)) = A.Written one after /\
    reached first after /\ turns after = turns s /\ S.picture_came same_name (pictures after) asked = None.
Proof.
  intros first s asked others came Re W Came.
  assert (Gone : forall one after, one = came \/ one = Undrawn asked unkept now ->
    A.takes decided ended measure end_misfit s one = A.Fits after ->
    turns after = turns s /\ S.picture_came same_name (pictures after) asked = None).
  { intros one after Which K.
    assert (Left : left s one = Some after).
    { unfold A.takes, measure in K. destruct (left s one) as [next |]; [| discriminate K].
      destruct (unreadable one); [discriminate K |]. destruct (misfit next (one, None)); [discriminate K |].
      destruct (ended next); [injection K as K; subst next; reflexivity |].
      destruct (A.first_misfit end_misfit next (A.ends decided next)); [discriminate K |]. injection K as K. subst next. reflexivity. }
    assert (Off : exists last, without s asked last = Some after).
    { destruct Which as [Which | Which]; [destruct Came as [[what Came] | [why Came]] |]; subst; eexists; exact Left. }
    destruct Off as [last Off]. rewrite a_picture_may_come in Off.
    destruct (S.picture_came same_name (pictures s) asked) as [later |] eqn:P; [| discriminate Off].
    injection Off as Off. subst after. split; [reflexivity |]. cbn [pictures].
    destruct (S.a_picture_is_waited_for_until_it_comes same_name (pictures s) asked) as [_ [_ [once [P' N]]]].
    - rewrite W. left. reflexivity.
    - unfold S.is_ask. rewrite a_name_is_itself, Nat.eqb_refl. reflexivity.
    - rewrite P in P'. injection P' as P'. subst once. exact N. }
  destruct (an_undrawn_picture_is_taken first s asked others Re W) as [after K]. unfold keep, A.keep.
  destruct (A.takes decided ended measure end_misfit s came) as [kept_so | why] eqn:G.
  - exists came, kept_so. split; [reflexivity |]. split; [exact (A.Goes _ _ _ _ first s came kept_so Re G) |].
    exact (Gone came kept_so (or_introl eq_refl) G).
  - rewrite K. exists (Undrawn asked unkept now), after. split; [reflexivity |].
    split; [exact (A.Goes _ _ _ _ first s _ after Re K) |]. exact (Gone _ after (or_intror eq_refl) K).
Qed.

(** So is what it brings for the next campaign: the campaign that opens from it,
    or a refusal behind the end. The refusal is not asked about again until the
    operator says what follows. *)
Theorem a_next_story_is_always_kept : forall first s came, reached first s -> asks_next s = true ->
  exists one after, keep s A.A_next_story came (fun _ => Some (Untold unkept now)) = A.Written one after /\
    reached first after /\ (one = came \/ (turns after = turns s /\ asks_next after = false)).
Proof.
  intros first s came Re N.
  assert (W : S.waited_for (pictures s) = []).
  { unfold asks_next in N. apply andb_true_iff in N. destruct N as [_ N]. destruct (how s) as [[one t] |]; [| discriminate N].
    destruct (S.waited_for (pictures s)); [reflexivity |]. unfold C.asks_next in N. rewrite andb_false_r in N. discriminate N. }
  assert (O : T.ended (turns s) = true) by (unfold asks_next in N; apply andb_true_iff in N; exact (proj1 N)).
  assert (Fits : exists before, misfit s (before, None) = None).
  { destruct Re as [one s K | before one s _ K]; exists one; exact (what_was_taken_fits _ _ _ K). }
  destruct Fits as [before Fits]. destruct (room_for_a_refusal s _ Fits) as [_ Room].
  destruct (Room (Untold unkept widest)) as [wide [L M]]; [unfold refusal; rewrite W, N; reflexivity |].
  assert (K : A.takes decided ended measure end_misfit s (Untold unkept now) =
    A.Fits (Shown (turns s) (pictures s) (undrawn s) (how s) (Some (unkept, now)) (beside s))).
  { unfold A.takes, measure. cbn [left] in *. rewrite N in *.
    assert (Step : C.step (stands s) C.Follow = Some (stands s)) by (unfold stands; destruct (how s) as [[one t] |]; reflexivity).
    rewrite Step in *. injection L as L. subst wide. rewrite no_story_is_readable.
    rewrite (narrower_fits _ _ _ _) with (4 := M);
      [| unfold narrower; cbn; repeat (split; [first [reflexivity | apply as_wide | right; reflexivity] |]); right; reflexivity
       | apply No_story | left; reflexivity].
    unfold ended. cbn [turns]. rewrite O. reflexivity. }
  unfold keep, A.keep. destruct (A.takes decided ended measure end_misfit s came) as [kept_so | why] eqn:G.
  - exists came, kept_so. split; [reflexivity |]. split; [exact (A.Goes _ _ _ _ first s came kept_so Re G) | left; reflexivity].
  - rewrite K. eexists. eexists. split; [reflexivity |]. split; [exact (A.Goes _ _ _ _ first s _ _ Re K) |]. right.
    split; [reflexivity |]. unfold asks_next. cbn [turns how untold beside pictures]. destruct (how s) as [[one t] |]; [| apply andb_false_r].
    unfold C.asks_next. rewrite !andb_false_r. reflexivity.
Qed.

End Keeping.

(** ---- Why a picture and the next campaign need room ---- *)

(** A measure that keeps what is supposed of it: a time takes one place, or two
    at its widest, and a refusal three more. *)
Module Small.

Definition table : Type := @shown nat nat unit bool nat.
Definition line : Type := @write nat unit unit bool unit.
Definition width (at_time : bool) : nat := if at_time then 2 else 1.
Definition size (s : table) : nat :=
  beside s + (match undrawn s with Some (_, at_time) => 3 + width at_time | None => 0 end)
  + (match how s with Some (_, at_time) => width at_time | None => 0 end)
  + (match untold s with Some (_, at_time) => 3 + width at_time | None => 0 end).
Definition shows (most : nat) (s : table) (said : line * option bool) : option unit :=
  if size s <=? most then None else Some tt.

Lemma a_shorter_time_fits : forall most s wide said more, narrower true s wide -> says_no_more true false said more ->
  no_more_seconds true s wide more -> shows most wide more = None -> shows most s said = None.
Proof.
  intros most s wide said more [_ [_ [B [U [H N]]]]] _ _ F. unfold shows in *.
  destruct (size wide <=? most) eqn:E; [| discriminate F]. apply Nat.leb_le in E.
  replace (size s <=? most) with true; [reflexivity |]. symmetry. apply Nat.leb_le. unfold size in *. rewrite B.
  assert (W : forall one wider, one = wider \/ wider = true -> width one <= width wider).
  { intros one wider [X | X]; subst; [apply Nat.le_refl | destruct one; cbn; lia]. }
  destruct (undrawn s) as [[a t] |], (undrawn wide) as [[a' t'] |]; try contradiction;
    destruct (how s) as [[b u] |], (how wide) as [[b' u'] |]; try contradiction;
    destruct (untold s) as [[c v] |], (untold wide) as [[c' v'] |]; try contradiction; cbn in U, H, N;
    repeat match goal with X : _ /\ _ |- _ => destruct X as [_ X]; apply W in X end; lia.
Qed.

(** A campaign that ended while its last picture is waited for. *)
Definition picture : S.asked nat := S.Asked 7 3.
Definition playing : table := Shown (T.opened []) (S.Pictures [picture] 3) None None None 10.
Definition over : table :=
  Shown (T.finished (T.opened [])) (S.Pictures [picture] 3) None (Some (C.StoppedByOperator, false)) None 10.
Definition refusal : line := Undrawn picture tt false.
(** What the campaign itself holds says what follows it. *)
Definition follows (beside : nat) : C.choice := if beside =? 10 then C.Stop else C.Next.
Definition kept_at (most : nat) : A.kept :=
  keep Nat.eqb Nat.eqb (fun _ _ => None) follows 1 true false tt (shows most) (fun _ => None) tt over A.A_picture refusal
    (fun _ => Some refusal).

(** Where every reply shows the table and nothing more, nothing that came for
    the picture could be kept, and the host would bring it again and again. So
    the write that leaves such a table is not taken. *)
Example a_picture_needs_room :
  shows 12 over (refusal, None) = None /\ kept_at 12 = A.Not_written tt /\
  misfit Nat.eqb Nat.eqb (fun _ _ => None) follows 1 true tt (shows 12) tt over (refusal, None) = Some tt.
Proof. repeat split. Qed.

(** With that room the campaign ends, and the refusal is kept behind it. *)
Example a_picture_with_room_is_kept :
  reached Nat.eqb Nat.eqb (fun _ _ => None) follows 1 true tt (shows 16) (fun _ => None) tt playing over /\
  kept_at 16 = A.Written refusal
    (Shown (turns over) (S.Pictures [] 3) (Some (picture, tt, false)) (how over) None (beside over)).
Proof. split; [apply (A.Opens _ _ _ _ _ (Ends C.StoppedByOperator false)) |]; reflexivity. Qed.

(** A campaign that ended while another is to follow it. Room for its end alone
    is not enough: an answer that opens no campaign could not be refused. *)
Definition followed : table := Shown (T.finished (T.opened [])) (S.Pictures [] 0) None (Some (C.GoalMet, false)) None 9.
Example a_next_story_needs_room :
  asks_next follows followed = true /\ shows 13 followed (refusal, None) = None /\
  misfit Nat.eqb Nat.eqb (fun _ _ => None) follows 1 true tt (shows 13) tt followed (refusal, None) = Some tt /\
  misfit Nat.eqb Nat.eqb (fun _ _ => None) follows 1 true tt (shows 15) tt followed (refusal, None) = None.
Proof. repeat split. Qed.

End Small.
