(** What a TRPG campaign opens with, what its scenes offer, and its pictures.

    A model writes the scenes, and a scenario designer writes proposals. Both
    write things that cannot be played now and then: a choice on an ability
    that nobody has, or twice the same choice. The operator pays for that with
    a scene that asks nothing, so it is refused before anybody reads it.

    What a text says and what the numbers of a ruleset allow enter here as
    measured facts: proofs/trpg_rules counts the numbers.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 4. *)

From Stdlib Require Import Arith Bool List Lia.
Import ListNotations.

(** ---- The choices of a scene ---- *)

Inductive scene_flaw (choice : Type) :=
  | Too_few_or_too_many
  | Rolls_no_ability (one : choice)
  | Difficulty_outside (one : choice)
  | Stakes_outside (one : choice)
  | All_roll_one_ability
  | Two_are_alike.
Arguments Too_few_or_too_many {choice}.
Arguments Rolls_no_ability {choice} _.
Arguments Difficulty_outside {choice} _.
Arguments Stakes_outside {choice} _.
Arguments All_roll_one_ability {choice}.
Arguments Two_are_alike {choice}.

Section Scene.
Context {choice : Type}.
(** Where the ruleset lists the ability that a choice rolls, if it does. *)
Variable ability : choice -> option nat.
(** Whether the difficulty, and what is won and lost, lie in the ruleset's ranges. *)
Variables difficulty_fits stakes_fit : choice -> bool.
(** Whether two choices hold the same ability, numbers and item. *)
Variable alike : choice -> choice -> bool.

Definition choice_flaw (one : choice) : option (scene_flaw choice) :=
  match ability one with
  | None => Some (Rolls_no_ability one)
  | Some _ =>
    if difficulty_fits one then if stakes_fit one then None else Some (Stakes_outside one)
    else Some (Difficulty_outside one)
  end.

Fixpoint first_flaw (offered : list choice) : option (scene_flaw choice) :=
  match offered with
  | [] => None
  | one :: rest =>
    match choice_flaw one with
    | Some flaw => Some flaw
    | None => first_flaw rest
    end
  end.

Definition other_ability (one another : choice) : bool :=
  match ability one, ability another with
  | Some a, Some b => negb (a =? b)
  | Some _, None => true
  | None, Some _ => true
  | None, None => false
  end.

Definition two_abilities (offered : list choice) : bool :=
  match offered with
  | [] => false
  | one :: rest => existsb (other_ability one) rest
  end.

Fixpoint some_alike (offered : list choice) : bool :=
  match offered with
  | [] => false
  | one :: rest => existsb (alike one) rest || some_alike rest
  end.

Definition flaw_of (least most : nat) (offered : list choice) : option (scene_flaw choice) :=
  if (least <=? length offered) && (length offered <=? most) then
    match first_flaw offered with
    | Some flaw => Some flaw
    | None =>
      if two_abilities offered then if some_alike offered then Some Two_are_alike else None
      else Some All_roll_one_ability
    end
  else Some Too_few_or_too_many.

Lemma no_first_flaw : forall offered one, first_flaw offered = None -> In one offered -> choice_flaw one = None.
Proof.
  induction offered as [| first rest IH]; intros one F I; [destruct I |]. cbn [first_flaw] in F.
  destruct (choice_flaw first) eqn:E; [discriminate F |]. destruct I as [I | I]; [subst first; exact E | exact (IH one F I)].
Qed.

(** Whatever a scene offers can be rolled: the ability is one that the
    characters have, and the numbers are the ruleset's. *)
Theorem every_choice_can_be_rolled : forall least most offered, flaw_of least most offered = None ->
  least <= length offered <= most /\
  forall one, In one offered ->
    (exists place, ability one = Some place) /\ difficulty_fits one = true /\ stakes_fit one = true.
Proof.
  intros least most offered F. unfold flaw_of in F.
  destruct ((least <=? length offered) && (length offered <=? most)) eqn:E; [| discriminate F].
  apply andb_true_iff in E. destruct E as [L M]. apply Nat.leb_le in L. apply Nat.leb_le in M.
  split; [split; assumption |]. intros one I. destruct (first_flaw offered) eqn:G; [discriminate F |].
  pose proof (no_first_flaw offered one G I) as N. unfold choice_flaw in N.
  destruct (ability one) as [place |]; [| discriminate N]. destruct (difficulty_fits one); [| discriminate N].
  destruct (stakes_fit one); [| discriminate N]. split; [exists place; reflexivity | split; reflexivity].
Qed.

Lemma none_alike : forall offered i j one another, some_alike offered = false -> i < j ->
  nth_error offered i = Some one -> nth_error offered j = Some another -> alike one another = false.
Proof.
  induction offered as [| first rest IH]; intros i j one another N L Hi Hj; [destruct i; discriminate Hi |].
  cbn [some_alike] in N. apply orb_false_iff in N. destruct N as [N R].
  destruct j as [| j]; [lia |]. cbn [nth_error] in Hj. destruct i as [| i]; cbn [nth_error] in Hi.
  - injection Hi as Hi. subst first. apply nth_error_In in Hj.
    destruct (alike one another) eqn:E; [| reflexivity]. rewrite <- N. symmetry. apply existsb_exists.
    exists another. split; assumption.
  - apply (IH i j one another R); [lia | exact Hi | exact Hj].
Qed.

(** A scene gives the party something to choose between: two abilities at
    least, and no choice twice. *)
Theorem a_scene_offers_different_choices : forall least most offered, flaw_of least most offered = None ->
  (exists one another, In one offered /\ In another offered /\ ability one <> ability another) /\
  (forall i j one another, i < j -> nth_error offered i = Some one -> nth_error offered j = Some another ->
     alike one another = false).
Proof.
  intros least most offered F. unfold flaw_of in F.
  destruct ((least <=? length offered) && (length offered <=? most)); [| discriminate F].
  destruct (first_flaw offered); [discriminate F |]. destruct (two_abilities offered) eqn:T; [| discriminate F].
  destruct (some_alike offered) eqn:A; [discriminate F |]. split.
  - destruct offered as [| one rest]; [discriminate T |]. cbn [two_abilities] in T. apply existsb_exists in T.
    destruct T as [another [I O]]. exists one, another. split; [left; reflexivity | split; [right; exact I |]].
    intros E. unfold other_ability in O. rewrite <- E in O. destruct (ability one) as [a |]; [| discriminate O].
    rewrite Nat.eqb_refl in O. discriminate O.
  - intros i j one another L Hi Hj. exact (none_alike offered i j one another A L Hi Hj).
Qed.

End Scene.

(** Whether any scene can be told in a ruleset that lists this many abilities:
    the choices of one roll two. That two are enough is in Composition.v. *)
Definition can_be_told (abilities : nat) : bool := 2 <=? abilities.

(** ---- What a campaign opens with ---- *)

Record sitter (seat : Type) := Sitter {
  sits : seat;
  for_the_operator : bool;
  has_names : bool;    (** The seat and the character both have one. *)
  scores_fit : bool    (** A score for each ability of the ruleset, in its range. *)
}.
Arguments Sitter {seat} _ _ _ _.
Arguments sits {seat} _.
Arguments for_the_operator {seat} _.
Arguments has_names {seat} _.
Arguments scores_fit {seat} _.

(** What the call that opens it says. *)
Record says := Says { a_premise : bool; a_goal : bool; one_line : bool; a_language : bool; a_known_theme : bool }.

Inductive opening_flaw (seat : Type) :=
  | Shares_a_seat (one : sitter seat)
  | Two_operators
  | Has_no_name (one : sitter seat)
  | Scores_do_not_fit (one : sitter seat)
  | No_premise
  | No_goal
  | Goal_of_many_lines
  | No_language
  | No_such_theme.
Arguments Shares_a_seat {seat} _.
Arguments Two_operators {seat}.
Arguments Has_no_name {seat} _.
Arguments Scores_do_not_fit {seat} _.
Arguments No_premise {seat}.
Arguments No_goal {seat}.
Arguments Goal_of_many_lines {seat}.
Arguments No_language {seat}.
Arguments No_such_theme {seat}.

Section Opening.
Context {seat : Type}.
Variable same : seat -> seat -> bool.

Fixpoint party_flaw (party : list (sitter seat)) : option (opening_flaw seat) :=
  match party with
  | [] => None
  | one :: rest =>
    if existsb (fun other => same (sits one) (sits other)) rest then Some (Shares_a_seat one)
    else if for_the_operator one && existsb for_the_operator rest then Some Two_operators
    else if has_names one then if scores_fit one then party_flaw rest else Some (Scores_do_not_fit one)
    else Some (Has_no_name one)
  end.

Definition opens (party : list (sitter seat)) (call : says) : option (opening_flaw seat) :=
  match party_flaw party with
  | Some flaw => Some flaw
  | None =>
    if a_premise call then
      if a_goal call then
        if one_line call then
          if a_language call then if a_known_theme call then None else Some No_such_theme
          else Some No_language
        else Some Goal_of_many_lines
      else Some No_goal
    else Some No_premise
  end.

Hypothesis same_is_equal : forall a b, same a b = true <-> a = b.

Lemma party_fits : forall party, party_flaw party = None ->
  NoDup (map sits party) /\
  (forall one, In one party -> has_names one = true /\ scores_fit one = true) /\
  (forall one another, In one party -> In another party ->
     for_the_operator one = true -> for_the_operator another = true -> sits one = sits another).
Proof.
  induction party as [| first rest IH]; intros F.
  - split; [constructor | split; [intros one [] | intros one another []]].
  - cbn [party_flaw] in F. destruct (existsb (fun other => same (sits first) (sits other)) rest) eqn:S; [discriminate F |].
    destruct (for_the_operator first && existsb for_the_operator rest) eqn:T; [discriminate F |].
    destruct (has_names first) eqn:N; [| discriminate F]. destruct (scores_fit first) eqn:C; [| discriminate F].
    destruct (IH F) as [D [W O]].
    assert (Alone : for_the_operator first = true -> forall one, In one rest -> for_the_operator one = false).
    { intros P one I. rewrite P in T. cbn [andb] in T. destruct (for_the_operator one) eqn:Q; [| reflexivity].
      rewrite <- T. symmetry. apply existsb_exists. exists one. split; assumption. }
    split; [| split].
    + cbn [map]. constructor; [| exact D]. intros I. apply in_map_iff in I. destruct I as [other [E I]].
      assert (X : existsb (fun other => same (sits first) (sits other)) rest = true).
      { apply existsb_exists. exists other. split; [exact I | apply same_is_equal; symmetry; exact E]. }
      rewrite X in S. discriminate S.
    + intros one [E | I]; [subst one; split; assumption | exact (W one I)].
    + intros one another [E | I] [E' | I'] P P'.
      * subst one another. reflexivity.
      * subst one. rewrite (Alone P another I') in P'. discriminate P'.
      * subst another. rewrite (Alone P' one I) in P. discriminate P.
      * exact (O one another I I' P P').
Qed.

(** A campaign opens with a party that can play it: every seat is somebody's
    own, with scores that the ruleset rolls, and the operator has one at most. *)
Theorem a_campaign_opens_with_what_it_needs : forall party call, opens party call = None ->
  NoDup (map sits party) /\
  (forall one, In one party -> has_names one = true /\ scores_fit one = true) /\
  (forall one another, In one party -> In another party ->
     for_the_operator one = true -> for_the_operator another = true -> sits one = sits another) /\
  a_premise call = true /\ a_goal call = true /\ one_line call = true /\ a_language call = true /\ a_known_theme call = true.
Proof.
  intros party call F. unfold opens in F. destruct (party_flaw party) eqn:P; [discriminate F |].
  destruct (party_fits party P) as [D [W O]]. split; [exact D | split; [exact W | split; [exact O |]]].
  destruct (a_premise call); [| discriminate F]. destruct (a_goal call); [| discriminate F].
  destruct (one_line call); [| discriminate F]. destruct (a_language call); [| discriminate F].
  destruct (a_known_theme call); [| discriminate F]. repeat split; reflexivity.
Qed.

End Opening.

(** ---- What a scenario designer proposes ---- *)

(** The number of the campaign that it is for, and its place among the
    proposals for that campaign. *)
Record proposal := Proposal { for_campaign : nat; place : nat }.

Inductive design_line :=
  | Proposes (one : proposal)
  | Notes_on (one : proposal).

Inductive design_flaw :=
  | Never_proposed
  | For_another_campaign
  | Followed_by (later : proposal)
  | Note_says_nothing
  | Ruleset_is_gone
  | Outside_the_ruleset.

Definition same_proposal (one another : proposal) : bool :=
  (for_campaign one =? for_campaign another) && (place one =? place another).

(** [said]: the proposals so far, newest first. *)
Definition latest_for (said : list proposal) (campaign : nat) : option proposal :=
  find (fun one => for_campaign one =? campaign) said.

Definition next_proposal (said : list proposal) (campaign : nat) : proposal :=
  Proposal campaign (match latest_for said campaign with Some one => S (place one) | None => 1 end).

Definition is_latest (said : list proposal) (one : proposal) : bool :=
  match latest_for said (for_campaign one) with
  | Some latest => same_proposal latest one
  | None => false
  end.

(** The proposals after one more line of the log, unless the line is out of place. *)
Definition design_read (said : list proposal) (line : design_line) : option (list proposal) :=
  match line with
  | Proposes one => if same_proposal (next_proposal said (for_campaign one)) one then Some (one :: said) else None
  | Notes_on one => if is_latest said one then Some said else None
  end.

(** [opening]: the campaign that opens next. *)
Definition note_flaw (said : list proposal) (opening : nat) (one : proposal) (says_something : bool)
    : option design_flaw :=
  if existsb (same_proposal one) said then
    if for_campaign one =? opening then
      match latest_for said opening with
      | None => Some Never_proposed
      | Some latest =>
        if same_proposal latest one then if says_something then None else Some Note_says_nothing
        else Some (Followed_by latest)
      end
    else Some For_another_campaign
  else Some Never_proposed.

(** [kept]: the package still holds the ruleset. [within]: the proposal
    narrows it, as trpg_rules decides. *)
Definition opens_from (said : list proposal) (opening : nat) (one : proposal) (kept within : bool)
    : option design_flaw :=
  if existsb (same_proposal one) said then
    if for_campaign one =? opening then
      if kept then if within then None else Some Outside_the_ruleset else Some Ruleset_is_gone
    else Some For_another_campaign
  else Some Never_proposed.

Lemma same_proposal_is_equal : forall a b, same_proposal a b = true <-> a = b.
Proof.
  intros [c p] [d q]. unfold same_proposal. cbn. rewrite andb_true_iff, !Nat.eqb_eq. split.
  - intros [E F]. subst. reflexivity.
  - intros E. injection E as E F. split; assumption.
Qed.

(** The proposals that a log holds, read from its first line on. *)
Inductive designs_read : list proposal -> Prop :=
  | Nothing_proposed : designs_read []
  | One_more_line : forall said line after, designs_read said -> design_read said line = Some after -> designs_read after.

Lemma latest_is_highest : forall said, designs_read said -> forall one, In one said ->
  exists latest, latest_for said (for_campaign one) = Some latest /\ place one <= place latest.
Proof.
  intros said R. induction R as [| said line after R IH E]; intros one I; [destruct I |].
  destruct line as [new | noted]; cbn [design_read] in E.
  - destruct (same_proposal (next_proposal said (for_campaign new)) new) eqn:S; [| discriminate E].
    injection E as E. subst after. unfold latest_for. cbn [find].
    destruct (for_campaign new =? for_campaign one) eqn:C.
    + exists new. split; [reflexivity |]. destruct I as [I | I]; [subst one; apply Nat.le_refl |].
      apply Nat.eqb_eq in C. destruct (IH one I) as [latest [F L]]. apply same_proposal_is_equal in S.
      rewrite <- S. unfold next_proposal. cbn [place]. rewrite C, F. lia.
    + destruct I as [I | I]; [subst one; rewrite Nat.eqb_refl in C; discriminate C | exact (IH one I)].
  - destruct (is_latest said noted); [| discriminate E]. injection E as E. subst after. exact (IH one I).
Qed.

(** A number names one proposal. The next one can always be written, and it
    never takes the number of another. *)
Theorem two_proposals_never_share_a_number : forall said, designs_read said ->
  NoDup said /\
  (forall campaign, ~ In (next_proposal said campaign) said /\
     design_read said (Proposes (next_proposal said campaign)) = Some (next_proposal said campaign :: said)).
Proof.
  intros said R.
  assert (Fresh : forall known, designs_read known -> forall campaign, ~ In (next_proposal known campaign) known).
  { intros known K campaign I. destruct (latest_is_highest known K _ I) as [latest [F L]].
    unfold next_proposal in F, L. cbn [for_campaign place] in F, L. rewrite F in L. lia. }
  split.
  - induction R as [| said line after R IH E]; [constructor |]. destruct line as [new | noted]; cbn [design_read] in E.
    + destruct (same_proposal (next_proposal said (for_campaign new)) new) eqn:S; [| discriminate E].
      injection E as E. subst after. apply same_proposal_is_equal in S. constructor; [| exact IH].
      rewrite <- S. exact (Fresh said R (for_campaign new)).
    + destruct (is_latest said noted); [| discriminate E]. injection E as E. subst after. exact IH.
  - intros campaign. split; [exact (Fresh said R campaign) |]. cbn [design_read].
    replace (for_campaign (next_proposal said campaign)) with campaign by reflexivity.
    replace (same_proposal (next_proposal said campaign) (next_proposal said campaign)) with true; [reflexivity |].
    symmetry. apply same_proposal_is_equal. reflexivity.
Qed.

(** The designer reads a note as said about its last proposal, so a note goes
    on no other. The log takes it. *)
Theorem a_note_is_on_the_latest_proposal : forall said opening one says_something,
  note_flaw said opening one says_something = None ->
  latest_for said opening = Some one /\ says_something = true /\ design_read said (Notes_on one) = Some said.
Proof.
  intros said opening one says_something F. unfold note_flaw in F.
  destruct (existsb (same_proposal one) said); [| discriminate F].
  destruct (for_campaign one =? opening) eqn:C; [| discriminate F]. apply Nat.eqb_eq in C.
  destruct (latest_for said opening) as [latest |] eqn:L; [| discriminate F].
  destruct (same_proposal latest one) eqn:S; [| discriminate F]. destruct says_something; [| discriminate F].
  assert (E : latest = one) by (apply same_proposal_is_equal; exact S). subst latest.
  split; [reflexivity | split; [reflexivity |]]. cbn [design_read]. unfold is_latest. rewrite C, L, S. reflexivity.
Qed.

(** A campaign opens from a proposal that was made for it, and that the
    ruleset still allows. *)
Theorem a_campaign_opens_only_from_its_own_proposal : forall said opening one kept within,
  opens_from said opening one kept within = None ->
  In one said /\ for_campaign one = opening /\ kept = true /\ within = true.
Proof.
  intros said opening one kept within F. unfold opens_from in F.
  destruct (existsb (same_proposal one) said) eqn:X; [| discriminate F].
  destruct (for_campaign one =? opening) eqn:C; [| discriminate F]. destruct kept; [| discriminate F].
  destruct within; [| discriminate F]. apply existsb_exists in X. destruct X as [found [I S]].
  apply same_proposal_is_equal in S. subst found. apply Nat.eqb_eq in C. repeat split; assumption.
Qed.

(** Whether the campaign that opens next still waits for its designer.
    [designed]: it opens from a proposal. [noted]: the proposal that the last
    note for it is on. *)
Definition waits_for_a_design (designed : bool) (said : list proposal) (opening : nat) (noted : option proposal)
    : bool :=
  if designed then
    match latest_for said opening with
    | None => true
    | Some latest => match noted with Some one => same_proposal latest one | None => false end
    end
  else false.

(** When the designer is not waited for, the game master has a proposal that
    it can open from and that it did not answer yet. *)
Theorem the_designer_or_the_game_master_can_go_on : forall said opening noted,
  waits_for_a_design true said opening noted = false ->
  exists one, latest_for said opening = Some one /\ noted <> Some one /\
    opens_from said opening one true true = None /\ note_flaw said opening one true = None.
Proof.
  intros said opening noted W. unfold waits_for_a_design in W.
  destruct (latest_for said opening) as [one |] eqn:L; [| discriminate W]. exists one.
  assert (Same : same_proposal one one = true) by (apply same_proposal_is_equal; reflexivity).
  pose proof L as F. unfold latest_for in F. apply find_some in F. destruct F as [I C].
  assert (X : existsb (same_proposal one) said = true) by (apply existsb_exists; exists one; split; assumption).
  split; [reflexivity |]. split; [| split].
  - intros N. subst noted. change (same_proposal one one = false) in W. rewrite Same in W. discriminate W.
  - unfold opens_from. rewrite X, C. reflexivity.
  - unfold note_flaw. rewrite X, C, L. cbn iota beta. rewrite Same. reflexivity.
Qed.

(** ---- The pictures of the scenes ---- *)

Record asked (request : Type) := Asked { by_name : request; of_round : nat }.
Arguments Asked {request} _ _.
Arguments by_name {request} _.
Arguments of_round {request} _.

Record pictures (request : Type) := Pictures {
  waited_for : list (asked request);  (** Oldest first. *)
  last_round : nat                    (** Of the last picture that was asked for. *)
}.
Arguments Pictures {request} _ _.
Arguments waited_for {request} _.
Arguments last_round {request} _.

Section Drawing.
Context {request : Type}.
Variable same : request -> request -> bool.

Definition is_ask (one another : asked request) : bool :=
  same (by_name one) (by_name another) && (of_round one =? of_round another).

(** [told]: the round of the scene or the epilogue that was just told. *)
Definition ask_picture (now : pictures request) (told : nat) (one : asked request) : option (pictures request) :=
  if (of_round one =? told) && (last_round now <? of_round one) then
    Some (Pictures (waited_for now ++ [one]) (of_round one))
  else None.

(** The picture came, or was refused. *)
Definition picture_came (now : pictures request) (one : asked request) : option (pictures request) :=
  if existsb (is_ask one) (waited_for now) then
    Some (Pictures (filter (fun other => negb (is_ask one other)) (waited_for now)) (last_round now))
  else None.

Definition no_pictures : pictures request := Pictures [] 0.

Inductive drawn_to : pictures request -> pictures request -> Prop :=
  | Same_pictures : forall now, drawn_to now now
  | One_asked : forall before now told one after, drawn_to before now -> ask_picture now told one = Some after ->
      drawn_to before after
  | One_came : forall before now one after, drawn_to before now -> picture_came now one = Some after ->
      drawn_to before after.

Lemma rounds_go_up : forall before after, drawn_to before after -> last_round before <= last_round after.
Proof.
  intros before after D. induction D as [now | before now told one after D IH E | before now one after D IH E].
  - apply Nat.le_refl.
  - unfold ask_picture in E. destruct ((of_round one =? told) && (last_round now <? of_round one)) eqn:X; [| discriminate E].
    injection E as E. subst after. apply andb_true_iff in X. destruct X as [_ X]. apply Nat.ltb_lt in X. cbn [last_round]. lia.
  - unfold picture_came in E. destruct (existsb (is_ask one) (waited_for now)); [| discriminate E].
    injection E as E. subst after. exact IH.
Qed.

(** One picture for a scene, however the campaign goes on. *)
Theorem a_scene_is_drawn_once : forall now told one after later told' again,
  ask_picture now told one = Some after -> drawn_to after later -> of_round again = of_round one ->
  ask_picture later told' again = None.
Proof.
  intros now told one after later told' again E D S. pose proof (rounds_go_up after later D) as L.
  unfold ask_picture in E. destruct ((of_round one =? told) && (last_round now <? of_round one)); [| discriminate E].
  injection E as E. subst after. cbn [last_round] in L. unfold ask_picture.
  replace (last_round later <? of_round again) with false; [rewrite andb_false_r; reflexivity |].
  symmetry. apply Nat.ltb_ge. rewrite S. exact L.
Qed.

(** A picture that was asked for is waited for until it comes, whatever else
    is asked or comes, and it comes once. *)
Theorem a_picture_is_waited_for_until_it_comes : forall now one,
  In one (waited_for now) -> is_ask one one = true ->
  (forall told other after, ask_picture now told other = Some after -> In one (waited_for after)) /\
  (forall other after, picture_came now other = Some after -> is_ask other one = false -> In one (waited_for after)) /\
  (exists after, picture_came now one = Some after /\ picture_came after one = None).
Proof.
  intros now one I R. split; [| split].
  - intros told other after E. unfold ask_picture in E.
    destruct ((of_round other =? told) && (last_round now <? of_round other)); [| discriminate E].
    injection E as E. subst after. cbn [waited_for]. apply in_app_iff. left. exact I.
  - intros other after E N. unfold picture_came in E. destruct (existsb (is_ask other) (waited_for now)); [| discriminate E].
    injection E as E. subst after. cbn [waited_for]. apply filter_In. split; [exact I | rewrite N; reflexivity].
  - unfold picture_came. replace (existsb (is_ask one) (waited_for now)) with true.
    + eexists. split; [reflexivity |]. cbn [waited_for last_round].
      replace (existsb (is_ask one) (filter (fun other => negb (is_ask one other)) (waited_for now))) with false; [reflexivity |].
      symmetry. apply not_true_is_false. intros X. apply existsb_exists in X. destruct X as [other [J S]].
      apply filter_In in J. destruct J as [_ J]. rewrite S in J. discriminate J.
    + symmetry. apply existsb_exists. exists one. split; assumption.
Qed.

End Drawing.
