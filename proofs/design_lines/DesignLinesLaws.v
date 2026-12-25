(** What the design studio does with the lines of a foundation.

    A foundation is the text that a design stands on, one decision a line. The line
    [ink.soft = mix(ink, paper, 35%)] makes a value out of others, and the line
    [keep contrast(ink, paper) >= 7] is a promise. The engine reads the text. Of a line it
    says which name it decides, under which heading it stands and which names it needs.
    What a line means is not known here: names are compared, all else is handed on.

    [order] finds the order in which the names get their values. [amend] changes lines.
    [take] gives a design the lines that another one has under some headings. [told] sorts
    what came out otherwise in a drawing by whether it hangs on what was edited. *)

From Stdlib Require Import Arith Bool Lia List Permutation.
Import ListNotations.

(** ---- Lines ---- *)

Section Foundation.

Variable name heading words : Type.
Variable same : name -> name -> bool.
Hypothesis same_is_equal : forall one other, same one other = true <-> one = other.

Record line := A_line {
  key : name;
  sort : heading;
  (** The names that have to have a value before this one. *)
  needs : list name;
  text : words
}.

Definition keys (lines : list line) : list name := map key lines.

Definition among (one : name) (names : list name) : bool := existsb (same one) names.

Definition line_of (one : name) (lines : list line) : option line :=
  find (fun it => same (key it) one) lines.

(** No name is on two lines. *)
Definition distinct (lines : list line) : Prop := NoDup (keys lines).

(** Every name that a line needs is there. *)
Definition complete (lines : list line) : Prop := forall it, In it lines -> incl (needs it) (keys lines).

Lemma same_as_itself : forall one, same one one = true.
Proof. intros one. apply same_is_equal. reflexivity. Qed.

Lemma differ : forall one other, same one other = false <-> one <> other.
Proof.
  intros one other. rewrite <- same_is_equal. destruct (same one other); split; intro H.
  - discriminate H.
  - destruct (H eq_refl).
  - intro N. discriminate N.
  - reflexivity.
Qed.

Lemma among_says : forall one names, among one names = true <-> In one names.
Proof.
  intros one names. unfold among. rewrite existsb_exists. split.
  - intros (other & I & E). apply same_is_equal in E. subst other. exact I.
  - intros I. exists one. split; [exact I | apply same_as_itself].
Qed.

Lemma not_among : forall one names, among one names = false <-> ~ In one names.
Proof.
  intros one names. rewrite <- among_says. destruct (among one names); split; intro H.
  - discriminate H.
  - destruct (H eq_refl).
  - intro N. discriminate N.
  - reflexivity.
Qed.

Lemma keys_app : forall above below, keys (above ++ below) = keys above ++ keys below.
Proof. intros above below. apply map_app. Qed.

Lemma has_a_key : forall it lines, In it lines -> In (key it) (keys lines).
Proof. intros it lines I. apply in_map. exact I. Qed.

Lemma of_a_key : forall one lines, In one (keys lines) -> exists it, In it lines /\ key it = one.
Proof. intros one lines I. apply in_map_iff in I. destruct I as (it & E & I). exists it. split; [exact I | exact E]. Qed.

Lemma one_line_a_name :
  forall lines one other, distinct lines -> In one lines -> In other lines -> key one = key other -> one = other.
Proof.
  intros lines one other D. unfold distinct in D. induction lines as [|first rest IH]; cbn [keys map] in D.
  - intros [].
  - inversion D as [|? ? New Rest]; subst. intros [<-|I] [<-|J] E.
    + reflexivity.
    + destruct New. rewrite E. apply has_a_key. exact J.
    + destruct New. rewrite <- E. apply has_a_key. exact I.
    + exact (IH Rest I J E).
Qed.

Lemma line_of_says :
  forall one lines,
    match line_of one lines with
    | Some it => In it lines /\ key it = one
    | None => ~ In one (keys lines)
    end.
Proof.
  intros one lines. unfold line_of. destruct (find _ lines) as [it|] eqn:F.
  - apply find_some in F. destruct F as [I E]. apply same_is_equal in E. split; [exact I | exact E].
  - intros I. apply of_a_key in I. destruct I as (it & I & E).
    pose proof (find_none _ _ F it I) as N. cbv beta in N. apply differ in N. destruct (N E).
Qed.

Lemma the_line_of : forall lines it, distinct lines -> In it lines -> line_of (key it) lines = Some it.
Proof.
  intros lines it D I. pose proof (line_of_says (key it) lines) as L. destruct (line_of (key it) lines) as [other|].
  - destruct L as [J E]. f_equal. exact (one_line_a_name _ _ _ D J I E).
  - destruct L. apply has_a_key. exact I.
Qed.

(** ---- In which order the names get their values ---- *)

Inductive ordering :=
  | Ordered (names : list name)
  (** The name that two lines have. *)
  | Twice (one : name)
  (** The line of [who] needs [what], which no line has. *)
  | Missing (who what : name)
  (** Each of these needs the next one, and the last one needs the first. *)
  | Circle (names : list name).

(** The first line whose name stands on a line above it. *)
Fixpoint twice (above : list name) (lines : list line) : option name :=
  match lines with
  | [] => None
  | it :: below => if among (key it) above then Some (key it) else twice (key it :: above) below
  end.

(** The first line that needs a name which is not [known], and the first such name. *)
Fixpoint missing (known : list name) (lines : list line) : option (name * name) :=
  match lines with
  | [] => None
  | it :: below =>
    match find (fun what => negb (among what known)) (needs it) with
    | Some what => Some (key it, what)
    | None => missing known below
    end
  end.

Inductive walk :=
  (** The names that have their place, the last one first. *)
  | Placed (names : list name)
  | Round (names : list name).

(** Gives each of [wanted] its place with [put], one after the other. *)
Fixpoint each (put : name -> list name -> walk) (wanted placed : list name) : walk :=
  match wanted with
  | [] => Placed placed
  | one :: more =>
    match put one placed with
    | Placed after => each put more after
    | Round names => Round names
    end
  end.

(** From the first of the names back to [one]. *)
Fixpoint back_to (one : name) (names : list name) : list name :=
  match names with
  | [] => []
  | last :: before => if same last one then [last] else last :: back_to one before
  end.

(** Gives [one] its place, after all that it needs. [open] are the names that wait for it,
    the last one first. No name is open twice, so there are at most as many as there are
    lines, and [deep] never runs out. *)
Fixpoint place (lines : list line) (deep : nat) (open : list name) (one : name) (placed : list name) : walk :=
  if among one placed then Placed placed
  else if among one open then Round (rev (back_to one open))
  else
    match deep with
    | 0 => Round []
    | S deep =>
      match line_of one lines with
      | None => Placed (one :: placed)
      | Some it =>
        match each (place lines deep (one :: open)) (needs it) placed with
        | Placed after => Placed (one :: after)
        | Round names => Round names
        end
      end
    end.

Definition order (lines : list line) : ordering :=
  match twice [] lines with
  | Some one => Twice one
  | None =>
    match missing (keys lines) lines with
    | Some (who, what) => Missing who what
    | None =>
      match each (place lines (length lines) []) (keys lines) [] with
      | Placed names => Ordered (rev names)
      | Round names => Circle names
      end
    end
  end.

(** The value of [one] is made of [other]. *)
Definition made_of (lines : list line) (one other : name) : Prop :=
  exists it, In it lines /\ key it = one /\ In other (needs it).

(** Whoever goes from a name to one that it is made of, once or more often, comes from
    [one] to [other]. *)
Inductive leads_to (lines : list line) : name -> name -> Prop :=
  | at_once : forall one other, made_of lines one other -> leads_to lines one other
  | by_way_of :
      forall one via other, made_of lines one via -> leads_to lines via other -> leads_to lines one other.

(** Each of these is made of the next one. *)
Fixpoint way (lines : list line) (names : list name) : Prop :=
  match names with
  | [] => True
  | one :: rest => match rest with [] => True | next :: _ => made_of lines one next end /\ way lines rest
  end.

(** Each is made of the next one, the last of the first, and none is there twice. *)
Definition circle (lines : list line) (names : list name) : Prop :=
  NoDup names /\ exists first others, names = first :: others /\ way lines (names ++ [first]).

(** Every line has one place, after all that it needs. *)
Definition works (lines : list line) (names : list name) : Prop :=
  NoDup names /\ Permutation (keys lines) names
  /\ forall it before after, In it lines -> names = before ++ key it :: after -> incl (needs it) before.

(** ---- Circles ---- *)

Lemma the_rest_of_a_way : forall lines before names, way lines (before ++ names) -> way lines names.
Proof.
  intros lines before names. induction before as [|one before IH]; cbn [app way]; [intros W; exact W|].
  intros [_ W]. exact (IH W).
Qed.

Lemma a_way_goes_on :
  forall lines names one next,
    way lines (names ++ [one]) -> made_of lines one next -> way lines ((names ++ [one]) ++ [next]).
Proof.
  intros lines names one next W M. induction names as [|first names IH].
  - cbn. split; [exact M | split; exact I].
  - cbn [app way] in *. destruct W as [Next W]. split; [|exact (IH W)].
    destruct names as [|second names]; exact Next.
Qed.

Lemma a_way_leads :
  forall lines between one last, way lines (one :: between ++ [last]) -> leads_to lines one last.
Proof.
  intros lines between. induction between as [|next between IH]; intros one last W; cbn [app way] in W.
  - destruct W as [M _]. apply at_once. exact M.
  - destruct W as [M W]. apply (by_way_of _ _ next); [exact M | exact (IH _ _ W)].
Qed.

Lemma a_circle_leads_back :
  forall lines names, circle lines names -> exists one, In one names /\ leads_to lines one one.
Proof.
  intros lines names (_ & first & others & -> & W). exists first. split; [left; reflexivity|].
  exact (a_way_leads _ _ _ _ W).
Qed.

Lemma it_has_a_line : forall lines one other, leads_to lines one other -> In one (keys lines).
Proof.
  intros lines one other L.
  destruct L as [one other (it & I & <- & _)|one via other (it & I & <- & _) _]; apply has_a_key; exact I.
Qed.

Lemma what_it_leads_to_comes_before :
  forall lines names one other,
    works lines names -> leads_to lines one other ->
    forall before after, names = before ++ one :: after -> In other before.
Proof.
  intros lines names one other (_ & _ & After) L.
  induction L as [one other (it & I & <- & N)|one via other (it & I & <- & N) _ IH]; intros before after E.
  - exact (After it before after I E other N).
  - pose proof (After it before after I E via N) as V. apply in_split in V. destruct V as (start & rest & ->).
    rewrite <- app_assoc in E. cbn [app] in E. apply in_or_app. left. exact (IH _ _ E).
Qed.

Lemma what_works_has_no_circle : forall lines names round, works lines names -> ~ circle lines round.
Proof.
  intros lines names round W C. destruct (a_circle_leads_back _ _ C) as (one & _ & L).
  pose proof W as (Once & All & _). pose proof (it_has_a_line _ _ _ L) as K.
  apply (Permutation_in _ All) in K. apply in_split in K. destruct K as (before & after & ->).
  pose proof (what_it_leads_to_comes_before _ _ _ _ W L _ _ eq_refl) as B.
  apply (NoDup_remove_2 _ _ _ Once). apply in_or_app. left. exact B.
Qed.

(** ---- The first flaw ---- *)

Lemma twice_says :
  forall lines above,
    match twice above lines with
    | Some one =>
      exists before it after,
        lines = before ++ it :: after /\ key it = one /\ (In one above \/ In one (keys before))
        /\ distinct before /\ forall other, In other above -> ~ In other (keys before)
    | None => distinct lines /\ forall other, In other above -> ~ In other (keys lines)
    end.
Proof.
  intros lines. induction lines as [|it below IH]; intros above; cbn [twice].
  - split; [constructor | intros other _ []].
  - destruct (among (key it) above) eqn:A.
    + apply among_says in A. exists [], it, below. split; [reflexivity|]. split; [reflexivity|].
      split; [left; exact A|]. split; [constructor | intros other _ []].
    + apply not_among in A.
      assert (Apart : forall some, (forall other, In other (key it :: above) -> ~ In other (keys some)) ->
                ~ In (key it) (keys some) /\ forall other, In other above -> ~ In other (keys (it :: some))).
      { intros some Out. split; [apply Out; left; reflexivity|].
        intros other I [<-|J]; [exact (A I) | exact (Out other (or_intror I) J)]. }
      specialize (IH (key it :: above)). destruct (twice (key it :: above) below) as [one|].
      * destruct IH as (before & other & after & -> & E & T & D & Out). apply Apart in Out. destruct Out as [New Out].
        exists (it :: before), other, after. split; [reflexivity|]. split; [exact E|].
        split; [|split; [constructor; assumption | exact Out]].
        destruct T as [[<-|T]|T]; [right; left; reflexivity | left; exact T | right; right; exact T].
      * destruct IH as [D Out]. apply Apart in Out. destruct Out as [New Out].
        split; [constructor; assumption | exact Out].
Qed.

Lemma found_first :
  forall (A : Type) (wanted : A -> bool) all,
    match find wanted all with
    | Some one => exists before after, all = before ++ one :: after /\ wanted one = true
                    /\ forall other, In other before -> wanted other = false
    | None => forall other, In other all -> wanted other = false
    end.
Proof.
  intros A wanted all. induction all as [|first rest IH]; cbn [find].
  - intros other [].
  - destruct (wanted first) eqn:W.
    + exists [], rest. split; [reflexivity|]. split; [exact W | intros other []].
    + destruct (find wanted rest) as [one|].
      * destruct IH as (before & after & -> & Y & N). exists (first :: before), after.
        split; [reflexivity|]. split; [exact Y|]. intros other [<-|I]; [exact W | exact (N other I)].
      * intros other [<-|I]; [exact W | exact (IH other I)].
Qed.

Lemma missing_says :
  forall known lines,
    match missing known lines with
    | Some (who, what) =>
      exists before it after earlier later,
        lines = before ++ it :: after /\ key it = who /\ needs it = earlier ++ what :: later
        /\ ~ In what known /\ incl earlier known /\ forall other, In other before -> incl (needs other) known
    | None => forall it, In it lines -> incl (needs it) known
    end.
Proof.
  intros known lines. induction lines as [|first rest IH]; cbn [missing].
  - intros it [].
  - pose proof (found_first name (fun what => negb (among what known)) (needs first)) as F.
    destruct (find _ (needs first)) as [what|].
    + destruct F as (earlier & later & E & N & K). apply negb_true_iff in N. apply not_among in N.
      exists [], first, rest, earlier, later. split; [reflexivity|]. split; [reflexivity|]. split; [exact E|].
      split; [exact N|]. split; [|intros other []].
      intros other I. apply among_says. apply negb_false_iff. exact (K other I).
    + assert (Known : incl (needs first) known).
      { intros other I. apply among_says. apply negb_false_iff. exact (F other I). }
      destruct (missing known rest) as [[who what]|].
      * destruct IH as (before & it & after & earlier & later & -> & W & E & N & K & B).
        exists (first :: before), it, after, earlier, later. split; [reflexivity|].
        repeat (split; [assumption|]). intros other [<-|I]; [exact Known | exact (B other I)].
      * intros it [<-|I]; [exact Known | exact (IH it I)].
Qed.

(** ---- The walk ---- *)

(** The last name comes first: all that a name needs has its place behind it. *)
Fixpoint settled (lines : list line) (placed : list name) : Prop :=
  match placed with
  | [] => True
  | one :: before =>
    ~ In one before /\ (forall it, In it lines -> key it = one -> incl (needs it) before) /\ settled lines before
  end.

(** What the walk owes that sets out to place [wanted]: a circle, or a place for each of
    them and for nothing that they do not lead to. *)
Definition owed (lines : list line) (open wanted placed : list name) (answer : walk) : Prop :=
  match answer with
  | Placed after =>
    settled lines after /\ incl wanted after
    /\ exists new, after = new ++ placed
         /\ forall one, In one new ->
              ~ In one open /\ exists origin, In origin wanted /\ (origin = one \/ leads_to lines origin one)
  | Round names => circle lines names
  end.

Lemma each_keeps_what_one_keeps :
  forall lines open put all,
    (forall one placed, In one all -> settled lines placed -> (forall other, In other open -> ~ In other placed) ->
       owed lines open [one] placed (put one placed)) ->
    forall wanted placed, incl wanted all -> settled lines placed ->
      (forall other, In other open -> ~ In other placed) ->
      owed lines open wanted placed (each put wanted placed).
Proof.
  intros lines open put all Put wanted. induction wanted as [|one more IH]; intros placed Within S Out; cbn [each].
  - split; [exact S|]. split; [intros other []|]. exists []. split; [reflexivity | intros other []].
  - pose proof (Put one placed (Within one (or_introl eq_refl)) S Out) as First.
    destruct (put one placed) as [after|names]; [|exact First].
    destruct First as (S1 & Has1 & new1 & -> & New1).
    assert (Out1 : forall other, In other open -> ~ In other (new1 ++ placed)).
    { intros other I J. apply in_app_or in J. destruct J as [J|J]; [exact (proj1 (New1 other J) I) | exact (Out other I J)]. }
    specialize (IH _ (fun other I => Within other (or_intror I)) S1 Out1).
    destruct (each put more (new1 ++ placed)) as [after|names]; [|exact IH].
    destruct IH as (S2 & Has2 & new2 & -> & New2). split; [exact S2|]. split.
    + intros other [<-|I]; [apply in_or_app; right; exact (Has1 one (or_introl eq_refl)) | exact (Has2 other I)].
    + exists (new2 ++ new1). split; [apply app_assoc|]. intros other I. apply in_app_or in I. destruct I as [I|I].
      * destruct (New2 other I) as (Closed & origin & W & L). split; [exact Closed|].
        exists origin. split; [right; exact W | exact L].
      * destruct (New1 other I) as (Closed & origin & [<-|[]] & L). split; [exact Closed|].
        exists one. split; [left; reflexivity | exact L].
Qed.

Lemma back_to_says :
  forall one before after, ~ In one before -> back_to one (before ++ one :: after) = before ++ [one].
Proof.
  intros one before after N. induction before as [|last before IH]; cbn [app back_to].
  - rewrite same_as_itself. reflexivity.
  - destruct (same last one) eqn:E.
    + apply same_is_equal in E. destruct N. left. exact E.
    + rewrite IH; [reflexivity|]. intros I. apply N. right. exact I.
Qed.

Lemma an_open_name_closes_a_circle :
  forall lines open one,
    NoDup open -> In one open -> way lines (rev open ++ [one]) -> circle lines (rev (back_to one open)).
Proof.
  intros lines open one D I W. apply in_split in I. destruct I as (before & after & ->).
  assert (N : ~ In one before).
  { intros I. apply (NoDup_remove_2 _ _ _ D). apply in_or_app. left. exact I. }
  rewrite (back_to_says _ _ _ N), rev_unit. split.
  - rewrite <- rev_unit. apply NoDup_rev.
    replace (before ++ one :: after) with ((before ++ [one]) ++ after) in D by (rewrite <- app_assoc; reflexivity).
    exact (NoDup_app_remove_r _ _ D).
  - exists one, (rev before). split; [reflexivity|].
    rewrite rev_app_distr in W. cbn [rev] in W. rewrite <- !app_assoc in W.
    exact (the_rest_of_a_way _ _ _ W).
Qed.

Lemma place_does_what_it_owes :
  forall lines, distinct lines -> complete lines ->
    forall deep open one placed,
      NoDup open -> incl open (keys lines) -> (forall other, In other open -> ~ In other placed) ->
      settled lines placed -> In one (keys lines) -> way lines (rev open ++ [one]) ->
      length lines <= deep + length open ->
      owed lines open [one] placed (place lines deep open one placed).
Proof.
  intros lines D C deep. induction deep as [|deep IH]; intros open one placed Once Known Out S K W Enough.
  all: cbn [place]; destruct (among one placed) eqn:P;
    [apply among_says in P; split; [exact S|]; split; [intros other [<-|[]]; exact P|];
     exists []; split; [reflexivity | intros other []]|apply not_among in P].
  all: destruct (among one open) eqn:O;
    [apply among_says in O; exact (an_open_name_closes_a_circle _ _ _ Once O W)|apply not_among in O].
  - exfalso. assert (Longer : NoDup (one :: open)) by (constructor; assumption).
    assert (Within : incl (one :: open) (keys lines)) by (intros other [<-|I]; [exact K | exact (Known other I)]).
    pose proof (NoDup_incl_length Longer Within) as Length. unfold keys in Length. rewrite length_map in Length.
    cbn [length] in Length. lia.
  - pose proof (line_of_says one lines) as L. destruct (line_of one lines) as [it|]; [|destruct (L K)].
    destruct L as [I E].
    assert (Inner : owed lines (one :: open) (needs it) placed (each (place lines deep (one :: open)) (needs it) placed)).
    { apply (each_keeps_what_one_keeps _ _ _ (needs it)).
      - intros other placed' N S' Out'. apply IH.
        + constructor; assumption.
        + intros third [<-|J]; [exact K | exact (Known third J)].
        + exact Out'.
        + exact S'.
        + exact (C it I other N).
        + cbn [rev]. apply a_way_goes_on; [exact W|]. exists it. split; [exact I | split; [exact E | exact N]].
        + cbn [length]. lia.
      - intros other J. exact J.
      - exact S.
      - intros other [<-|J]; [exact P | exact (Out other J)]. }
    destruct (each (place lines deep (one :: open)) (needs it) placed) as [after|names]; [|exact Inner].
    destruct Inner as (S1 & Has & new & -> & New). split; [|split].
    + cbn [settled]. split; [|split; [|exact S1]].
      * intros J. apply in_app_or in J. destruct J as [J|J]; [|exact (P J)].
        apply (proj1 (New one J)). left. reflexivity.
      * intros other J F. rewrite <- E in F. rewrite (one_line_a_name _ _ _ D J I F). exact Has.
    + intros other [<-|[]]. left. reflexivity.
    + exists (one :: new). split; [reflexivity|]. intros other [<-|J].
      * split; [exact O|]. exists one. split; [left; reflexivity | left; reflexivity].
      * destruct (New other J) as (Closed & origin & N & L). split; [intros M; apply Closed; right; exact M|].
        exists one. split; [left; reflexivity|]. right.
        assert (M : made_of lines one origin) by (exists it; split; [exact I | split; [exact E | exact N]]).
        destruct L as [<-|L]; [apply at_once; exact M | exact (by_way_of _ _ _ _ M L)].
Qed.

Lemma the_walk_from_the_top :
  forall lines, distinct lines -> complete lines ->
    forall wanted placed, incl wanted (keys lines) -> settled lines placed ->
      owed lines [] wanted placed (each (place lines (length lines) []) wanted placed).
Proof.
  intros lines D C wanted placed Within S. apply (each_keeps_what_one_keeps _ _ _ (keys lines)); [|exact Within|exact S|intros other []].
  intros one placed' I S' Out. apply place_does_what_it_owes; try assumption.
  - constructor.
  - intros other [].
  - cbn. split; exact Logic.I.
  - cbn [length]. lia.
Qed.

(** ---- What [order] says ---- *)

Lemma settled_names_are_there_once : forall lines placed, settled lines placed -> NoDup placed.
Proof.
  intros lines placed. induction placed as [|one before IH]; intros S; [constructor|].
  destruct S as (New & _ & S). constructor; [exact New | exact (IH S)].
Qed.

Lemma what_is_needed_has_its_place_behind :
  forall lines after before it, settled lines (after ++ key it :: before) -> In it lines -> incl (needs it) before.
Proof.
  intros lines after before it S I. induction after as [|one after IH]; cbn [app settled] in S.
  - destruct S as (_ & Needs & _). exact (Needs it I eq_refl).
  - destruct S as (_ & _ & S). exact (IH S).
Qed.

Lemma what_it_leads_to_has_a_line :
  forall lines one other, complete lines -> leads_to lines one other -> In other (keys lines).
Proof.
  intros lines one other C L. induction L as [one other (it & I & _ & N)|one via other _ _ IH]; [|exact IH].
  exact (C it I other N).
Qed.

Lemma settled_names_work :
  forall lines placed,
    distinct lines -> settled lines placed -> incl (keys lines) placed -> incl placed (keys lines) ->
    works lines (rev placed).
Proof.
  intros lines placed D S All Only. pose proof (settled_names_are_there_once _ _ S) as Once.
  split; [apply NoDup_rev; exact Once|]. split.
  - apply Permutation_trans with placed; [|apply Permutation_rev].
    apply NoDup_Permutation; [exact D | exact Once|]. intros one. split; [apply All | apply Only].
  - intros it before after I E. apply (f_equal (@rev name)) in E.
    rewrite rev_involutive, rev_app_distr in E. cbn [rev] in E. rewrite <- app_assoc in E. cbn [app] in E. subst placed.
    intros other N. apply in_rev. exact (what_is_needed_has_its_place_behind _ _ _ _ S I other N).
Qed.

(** What each answer says of the lines, taken together. *)
Lemma order_says :
  forall lines,
    match order lines with
    | Twice one =>
      exists above first between second below,
        lines = above ++ first :: between ++ second :: below /\ key first = one /\ key second = one
        /\ distinct (above ++ first :: between)
    | Missing who what =>
      distinct lines
      /\ exists above it below earlier later,
           lines = above ++ it :: below /\ key it = who /\ needs it = earlier ++ what :: later
           /\ ~ In what (keys lines)
           /\ incl earlier (keys lines) /\ forall other, In other above -> incl (needs other) (keys lines)
    | Circle names => distinct lines /\ complete lines /\ circle lines names
    | Ordered names => distinct lines /\ complete lines /\ works lines names
    end.
Proof.
  intros lines. unfold order. pose proof (twice_says lines []) as T. destruct (twice [] lines) as [one|].
  - destruct T as (before & it & below & -> & E & [[]|T] & D & _). apply of_a_key in T. destruct T as (first & I & F).
    apply in_split in I. destruct I as (above & between & ->). exists above, first, between, it, below.
    split; [rewrite <- app_assoc; reflexivity|]. split; [exact F|]. split; [exact E | exact D].
  - destruct T as [D _]. pose proof (missing_says (keys lines) lines) as M.
    destruct (missing (keys lines) lines) as [[who what]|]; [split; [exact D | exact M]|].
    pose proof (the_walk_from_the_top lines D M (keys lines) [] (incl_refl _) Logic.I) as W.
    destruct (each _ (keys lines) []) as [placed|names]; (split; [exact D|]; split; [exact M|]); [|exact W].
    destruct W as (S & All & new & -> & New). rewrite app_nil_r in *.
    apply settled_names_work; [exact D | exact S | exact All|].
    intros one I. destruct (New one I) as (_ & origin & K & [<-|L]); [exact K|].
    exact (what_it_leads_to_has_a_line _ _ _ M L).
Qed.

Theorem ordered_lists_every_name_once_after_what_it_needs :
  forall lines names, order lines = Ordered names ->
    NoDup names /\ Permutation (keys lines) names
    /\ forall it before after, In it lines -> names = before ++ key it :: after -> incl (needs it) before.
Proof. intros lines names E. pose proof (order_says lines) as S. rewrite E in S. exact (proj2 (proj2 S)). Qed.

(** The second line is the first one whose name stands above it. *)
Theorem twice_names_two_lines :
  forall lines one, order lines = Twice one ->
    exists above first between second below,
      lines = above ++ first :: between ++ second :: below /\ key first = one /\ key second = one
      /\ distinct (above ++ first :: between).
Proof. intros lines one E. pose proof (order_says lines) as S. rewrite E in S. exact S. Qed.

(** The line is the first one that needs a name which is nowhere, and the name the first
    such name that it needs. *)
Theorem missing_names_a_line_and_what_it_lacks :
  forall lines who what, order lines = Missing who what ->
    exists above it below earlier later,
      lines = above ++ it :: below /\ key it = who /\ needs it = earlier ++ what :: later
      /\ ~ In what (keys lines)
      /\ incl earlier (keys lines) /\ forall other, In other above -> incl (needs other) (keys lines).
Proof. intros lines who what E. pose proof (order_says lines) as S. rewrite E in S. exact (proj2 S). Qed.

Theorem circle_names_a_way_that_comes_back :
  forall lines names, order lines = Circle names ->
    NoDup names /\ exists first others, names = first :: others /\ way lines (names ++ [first]).
Proof. intros lines names E. pose proof (order_says lines) as S. rewrite E in S. exact (proj2 (proj2 S)). Qed.

Lemma what_works_is_whole : forall lines names, works lines names -> distinct lines /\ complete lines.
Proof.
  intros lines names (Once & All & After). split.
  - exact (Permutation_NoDup (Permutation_sym All) Once).
  - intros it I other N. pose proof (Permutation_in _ All (has_a_key _ _ I)) as K.
    apply in_split in K. destruct K as (before & after & E). apply (Permutation_in _ (Permutation_sym All)).
    rewrite E. apply in_or_app. left. exact (After it before after I E other N).
Qed.

Lemma two_lines_with_one_name :
  forall above first between second below,
    key first = key second -> ~ distinct (above ++ first :: between ++ second :: below).
Proof.
  intros above first between second below E D. unfold distinct in D. rewrite keys_app in D.
  cbn [keys map] in D. apply NoDup_app_remove_l in D. inversion D as [|? ? New _]; subst. apply New.
  fold (keys (between ++ second :: below)). rewrite keys_app. apply in_or_app. right. left. symmetry. exact E.
Qed.

(** Exactly one of the four is said, and this is which: a name on two lines comes before
    a name that is nowhere, and that comes before a circle. *)
Theorem the_first_flaw_is_told :
  forall lines,
    ((exists one, order lines = Twice one) <-> ~ distinct lines)
    /\ ((exists who what, order lines = Missing who what) <-> distinct lines /\ ~ complete lines)
    /\ ((exists names, order lines = Circle names)
          <-> distinct lines /\ complete lines /\ exists names, circle lines names)
    /\ ((exists names, order lines = Ordered names) <-> exists names, works lines names).
Proof.
  intros lines. pose proof (order_says lines) as S.
  assert (Whole : (exists names, works lines names) -> distinct lines /\ complete lines).
  { intros (names & W). exact (what_works_is_whole _ _ W). }
  assert (No_circle : (exists names, works lines names) -> forall names, ~ circle lines names).
  { intros (names & W) round. exact (what_works_has_no_circle _ _ _ W). }
  destruct (order lines) as [names|one|who what|names].
  - destruct S as (D & C & W). split; [|split; [|split]]; split.
    + intros (one & E). discriminate E.
    + intros N. destruct (N D).
    + intros (who & what & E). discriminate E.
    + intros (_ & N). destruct (N C).
    + intros (round & E). discriminate E.
    + intros (_ & _ & round & R). destruct (No_circle (ex_intro _ names W) round R).
    + intros _. exists names. exact W.
    + intros _. exists names. reflexivity.
  - destruct S as (above & first & between & second & below & -> & E & F & _).
    assert (N : ~ distinct (above ++ first :: between ++ second :: below)).
    { apply two_lines_with_one_name. rewrite E, F. reflexivity. }
    split; [|split; [|split]]; split.
    + intros _. exact N.
    + intros _. exists one. reflexivity.
    + intros (who & what & X). discriminate X.
    + intros (D & _). destruct (N D).
    + intros (round & X). discriminate X.
    + intros (D & _). destruct (N D).
    + intros (names & X). discriminate X.
    + intros W. destruct (N (proj1 (Whole W))).
  - destruct S as (D & above & it & below & earlier & later & -> & E & Ne & N & _).
    assert (NC : ~ complete (above ++ it :: below)).
    { intros C. apply N. apply (C it); [apply in_elt|]. rewrite Ne. apply in_elt. }
    split; [|split; [|split]]; split.
    + intros (one & X). discriminate X.
    + intros X. destruct (X D).
    + intros _. split; [exact D | exact NC].
    + intros _. exists who, what. reflexivity.
    + intros (round & X). discriminate X.
    + intros (_ & C & _). destruct (NC C).
    + intros (names & X). discriminate X.
    + intros W. destruct (NC (proj2 (Whole W))).
  - destruct S as (D & C & R). split; [|split; [|split]]; split.
    + intros (one & X). discriminate X.
    + intros X. destruct (X D).
    + intros (who & what & X). discriminate X.
    + intros (_ & X). destruct (X C).
    + intros _. split; [exact D|]. split; [exact C|]. exists names. exact R.
    + intros _. exists names. reflexivity.
    + intros (others & X). discriminate X.
    + intros W. destruct (No_circle W names R).
Qed.

(** ---- The order as it is written ---- *)

Lemma each_after_the_other :
  forall put first second placed,
    each put (first ++ second) placed
    = match each put first placed with Placed after => each put second after | Round names => Round names end.
Proof.
  intros put first second. induction first as [|one first IH]; intros placed; cbn [app each]; [reflexivity|].
  destruct (put one placed) as [after|names]; [apply IH | reflexivity].
Qed.

Lemma one_place :
  forall before after before' after' (one : name),
    NoDup (before ++ one :: after) -> before ++ one :: after = before' ++ one :: after' -> before = before'.
Proof.
  intros before. induction before as [|first before IH]; intros after before' after' one Once E.
  - destruct before' as [|first' before']; [reflexivity|]. cbn [app] in E. injection E as <- E. subst after.
    inversion Once as [|? ? New _]; subst. destruct New. apply in_elt.
  - destruct before' as [|first' before']; cbn [app] in E.
    + injection E as -> _. inversion Once as [|? ? New _]; subst. destruct New. apply in_elt.
    + injection E as <- E. inversion Once as [|? ? _ Rest]; subst. f_equal. exact (IH _ _ _ _ Rest E).
Qed.

Lemma what_a_settled_name_leads_to_is_settled :
  forall lines placed one other,
    settled lines placed -> leads_to lines one other -> In one placed -> In other placed.
Proof.
  intros lines placed one other S L.
  assert (Step : forall one via, made_of lines one via -> In one placed -> In via placed).
  { clear one other L. intros one via (it & I & <- & N) P. apply in_split in P. destruct P as (after & before & ->).
    apply in_or_app. right. right. exact (what_is_needed_has_its_place_behind _ _ _ _ S I via N). }
  induction L as [one other M|one via other M _ IH]; intros P; [exact (Step _ _ M P) | exact (IH (Step _ _ M P))].
Qed.

(** The names of the lines above any line come first, with all that they lead to and
    nothing else. *)
Lemma the_lines_above_come_first :
  forall lines names above below, order lines = Ordered names -> lines = above ++ below ->
    exists start rest, names = start ++ rest
      /\ forall one, In one start <-> In one (keys above) \/ exists it, In it above /\ leads_to lines (key it) one.
Proof.
  intros lines names above below E Two. pose proof (order_says lines) as All. rewrite E in All.
  destruct All as (D & C & _). unfold order in E. destruct (twice [] lines); [discriminate E|].
  destruct (missing (keys lines) lines) as [[who what]|]; [discriminate E|].
  set (put := place lines (length lines) []) in *.
  assert (Cut : each put (keys lines) [] = each put (keys above ++ keys below) []) by (rewrite Two, keys_app; reflexivity).
  rewrite Cut, each_after_the_other in E.
  assert (Within : incl (keys above) (keys lines) /\ incl (keys below) (keys lines)).
  { rewrite Two, keys_app. split; [apply incl_appl, incl_refl | apply incl_appr, incl_refl]. }
  pose proof (the_walk_from_the_top lines D C (keys above) [] (proj1 Within) Logic.I) as W. fold put in W.
  destruct (each put (keys above) []) as [first|]; [|discriminate E].
  destruct W as (S & Has & new & F & New). rewrite app_nil_r in F. subst new.
  pose proof (the_walk_from_the_top lines D C (keys below) first (proj2 Within) S) as W. fold put in W.
  destruct (each put (keys below) first) as [placed|]; [|discriminate E]. injection E as <-.
  destruct W as (_ & _ & more & -> & _). exists (rev first), (rev more). split; [apply rev_app_distr|].
  intros one. rewrite <- in_rev. split.
  - intros I. destruct (New one I) as (_ & origin & O & [<-|L]); [left; exact O|]. right.
    apply of_a_key in O. destruct O as (it & J & <-). exists it. split; [exact J | exact L].
  - intros [I|(it & J & L)]; [exact (Has one I)|].
    exact (what_a_settled_name_leads_to_is_settled _ _ _ _ S L (Has _ (has_a_key _ _ J))).
Qed.

(** A line that is written below another one comes before it only when that one, or a line
    above it, is made of it. *)
Theorem a_line_moves_up_only_when_it_is_needed :
  forall lines names above upper below lower before after,
    order lines = Ordered names -> lines = above ++ upper :: below -> In lower below ->
    names = before ++ key upper :: after -> In (key lower) before ->
    exists it, In it (above ++ [upper]) /\ leads_to lines (key it) (key lower).
Proof.
  intros lines names above upper below lower before after E Two I Place B.
  pose proof (order_says lines) as All. rewrite E in All. destruct All as (D & _ & Once & _).
  assert (Three : lines = (above ++ [upper]) ++ below) by (rewrite <- app_assoc; exact Two).
  destruct (the_lines_above_come_first _ _ _ _ E Three) as (start & rest & S & First).
  assert (U : In (key upper) start).
  { apply First. left. rewrite keys_app. apply in_or_app. right. left. reflexivity. }
  apply in_split in U. destruct U as (start1 & start2 & U). rewrite U, <- app_assoc in S. cbn [app] in S.
  assert (Same : before = start1) by (apply (one_place before after start1 (start2 ++ rest) (key upper)); congruence).
  assert (L : In (key lower) start) by (rewrite U, <- Same; apply in_or_app; left; exact B).
  apply First in L. destruct L as [L|L]; [exfalso|exact L].
  unfold distinct in D. rewrite Three, keys_app in D. apply in_split in L. destruct L as (l1 & l2 & L).
  rewrite L, <- app_assoc in D. cbn [app] in D. apply NoDup_remove_2 in D. apply D.
  apply in_or_app. right. apply in_or_app. right. apply has_a_key. exact I.
Qed.

Lemma what_has_a_place_keeps_it :
  forall lines deep open wanted placed, incl wanted placed -> each (place lines deep open) wanted placed = Placed placed.
Proof.
  intros lines deep open wanted placed. induction wanted as [|one more IH]; intros Has; cbn [each]; [reflexivity|].
  assert (P : place lines deep open one placed = Placed placed).
  { destruct deep; cbn [place]; rewrite (proj2 (among_says one placed) (Has one (or_introl eq_refl))); reflexivity. }
  rewrite P. apply IH. intros other I. exact (Has other (or_intror I)).
Qed.

(** An order that works as it is written is not touched. *)
Theorem an_order_that_works_is_kept :
  forall lines, works lines (keys lines) -> order lines = Ordered (keys lines).
Proof.
  intros lines W. pose proof (what_works_is_whole _ _ W) as [D C]. destruct W as (_ & _ & After).
  assert (Walk : forall below above, lines = above ++ below ->
            each (place lines (length lines) []) (keys below) (rev (keys above)) = Placed (rev (keys lines))).
  { intros below. induction below as [|it below IH]; intros above E.
    - rewrite app_nil_r in E. subst above. reflexivity.
    - assert (I : In it lines) by (rewrite E; apply in_elt).
      assert (New : ~ In (key it) (keys above)).
      { unfold distinct in D. rewrite E, keys_app in D. cbn [keys map] in D. apply NoDup_remove_2 in D.
        intros J. apply D. apply in_or_app. left. exact J. }
      specialize (IH (above ++ [it])). rewrite <- app_assoc in IH. specialize (IH E).
      rewrite keys_app, rev_app_distr in IH. cbn [keys map rev app each] in IH |- *.
      assert (P : place lines (length lines) [] (key it) (rev (keys above)) = Placed (key it :: rev (keys above))).
      { destruct (length lines) as [|deep] eqn:Many; [rewrite E, length_app in Many; cbn [length] in Many; lia|].
        cbn [place]. rewrite (proj2 (not_among _ _)) by (rewrite <- in_rev; exact New). cbn [among existsb].
        rewrite (the_line_of _ _ D I), what_has_a_place_keeps_it; [reflexivity|].
        intros other N. apply in_rev. rewrite rev_involutive. apply (After it (keys above) (keys below) I); [|exact N].
        rewrite E, keys_app. reflexivity. }
      rewrite P. exact IH. }
  specialize (Walk lines [] eq_refl). cbn [keys map rev] in Walk. unfold order.
  pose proof (twice_says lines []) as T. destruct (twice [] lines) as [one|].
  - exfalso. destruct T as (before & it & below & E & K & [[]|T] & _). unfold distinct in D. rewrite E, keys_app in D.
    cbn [keys map] in D. apply NoDup_remove_2 in D. apply D. apply in_or_app. left. rewrite K. exact T.
  - pose proof (missing_says (keys lines) lines) as M. destruct (missing (keys lines) lines) as [[who what]|].
    + exfalso. destruct M as (before & it & after & earlier & later & E & _ & N & Not & _). apply Not.
      apply (C it); [rewrite E; apply in_elt | rewrite N; apply in_elt].
    + rewrite Walk, rev_involutive. reflexivity.
Qed.

(** ---- Changing lines ---- *)

Inductive change :=
  (** The line takes the place of the one with its name, or comes at the end. *)
  | Put (new : line)
  | Drop (one : name).

Inductive amended :=
  | Amended (lines : list line)
  (** This name was to be dropped and no line had it then. No line is changed. *)
  | Not_there (one : name).

Definition without (one : name) (lines : list line) : list line :=
  filter (fun it => negb (same (key it) one)) lines.

(** When more than one line had the name, only [new] has it afterwards. *)
Fixpoint put (new : line) (lines : list line) : list line :=
  match lines with
  | [] => [new]
  | it :: below => if same (key it) (key new) then new :: without (key new) below else it :: put new below
  end.

Fixpoint amend (changes : list change) (lines : list line) : amended :=
  match changes with
  | [] => Amended lines
  | Put new :: later => amend later (put new lines)
  | Drop one :: later => if among one (keys lines) then amend later (without one lines) else Not_there one
  end.

Lemma without_what_is_not_there : forall one lines, ~ In one (keys lines) -> without one lines = lines.
Proof.
  intros one lines N. apply forallb_filter_id. apply forallb_forall. intros it I.
  apply negb_true_iff. apply differ. intros E. apply N. rewrite <- E. apply has_a_key. exact I.
Qed.

Lemma put_in_its_place :
  forall new above old below,
    key old = key new -> ~ In (key new) (keys above) ->
    put new (above ++ old :: below) = above ++ new :: without (key new) below.
Proof.
  intros new above old below E N. induction above as [|it above IH]; cbn [app put].
  - rewrite E, same_as_itself. reflexivity.
  - rewrite (proj2 (differ (key it) (key new))) by (intros F; apply N; left; exact F).
    f_equal. apply IH. intros I. apply N. right. exact I.
Qed.

Lemma put_at_the_end : forall new lines, ~ In (key new) (keys lines) -> put new lines = lines ++ [new].
Proof.
  intros new lines N. induction lines as [|it below IH]; cbn [app put]; [reflexivity|].
  rewrite (proj2 (differ (key it) (key new))) by (intros F; apply N; left; exact F).
  f_equal. apply IH. intros I. apply N. right. exact I.
Qed.

Lemma keys_without :
  forall one lines, keys (without one lines) = filter (fun other => negb (same other one)) (keys lines).
Proof. intros one lines. unfold keys, without. rewrite filter_map_swap. reflexivity. Qed.

Lemma keys_put_known : forall new lines, distinct lines -> In (key new) (keys lines) -> keys (put new lines) = keys lines.
Proof.
  intros new lines D I. apply of_a_key in I. destruct I as (old & I & E). apply in_split in I.
  destruct I as (above & below & ->). unfold distinct in D. rewrite keys_app in D. cbn [keys map] in D.
  apply NoDup_remove_2 in D. rewrite E in D. fold (keys below) in D.
  rewrite put_in_its_place, without_what_is_not_there; [|intros J|exact E|intros J]; try (apply D; apply in_or_app).
  - rewrite !keys_app. cbn [keys map]. rewrite E. reflexivity.
  - right. exact J.
  - left. exact J.
Qed.

Lemma put_keeps_names_distinct : forall new lines, distinct lines -> distinct (put new lines).
Proof.
  intros new lines D. unfold distinct. destruct (among (key new) (keys lines)) eqn:A.
  - apply among_says in A. rewrite keys_put_known; assumption.
  - apply not_among in A. rewrite put_at_the_end by exact A. rewrite keys_app. apply NoDup_app; [exact D| |].
    + constructor; [intros [] | constructor].
    + intros one I [<-|[]]. exact (A I).
Qed.

Lemma without_keeps_names_distinct : forall one lines, distinct lines -> distinct (without one lines).
Proof. intros one lines D. unfold distinct. rewrite keys_without. apply NoDup_filter. exact D. Qed.

(** ---- What [amend] does ---- *)

(** Many changes do what they do one after the other. *)
Theorem changes_are_made_one_after_the_other :
  forall first second lines,
    amend (first ++ second) lines
    = match amend first lines with Amended now => amend second now | Not_there one => Not_there one end.
Proof.
  intros first second. induction first as [|[new|one] first IH]; intros lines; cbn [app amend]; [reflexivity|apply IH|].
  destruct (among one (keys lines)); [apply IH | reflexivity].
Qed.

Theorem a_known_name_is_set_in_its_place :
  forall new above old below,
    distinct (above ++ old :: below) -> key old = key new ->
    amend [Put new] (above ++ old :: below) = Amended (above ++ new :: below).
Proof.
  intros new above old below D E. unfold distinct in D. rewrite keys_app in D. cbn [keys map] in D.
  apply NoDup_remove_2 in D. rewrite E in D. fold (keys below) in D. cbn [amend]. f_equal.
  rewrite put_in_its_place; [|exact E|intros I; apply D; apply in_or_app; left; exact I].
  rewrite without_what_is_not_there; [reflexivity|]. intros I. apply D. apply in_or_app. right. exact I.
Qed.

Theorem a_new_name_comes_at_the_end :
  forall new lines, ~ In (key new) (keys lines) -> amend [Put new] lines = Amended (lines ++ [new]).
Proof. intros new lines N. cbn [amend]. f_equal. apply put_at_the_end. exact N. Qed.

Theorem a_dropped_line_is_taken_out :
  forall above old below,
    distinct (above ++ old :: below) -> amend [Drop (key old)] (above ++ old :: below) = Amended (above ++ below).
Proof.
  intros above old below D. unfold distinct in D. rewrite keys_app in D. cbn [keys map] in D.
  apply NoDup_remove_2 in D. fold (keys below) in D. cbn [amend].
  rewrite (proj2 (among_says _ _)) by (rewrite keys_app; apply in_elt). f_equal.
  unfold without. rewrite filter_app. cbn [filter]. rewrite same_as_itself. cbn [negb]. f_equal.
  - apply without_what_is_not_there. intros I. apply D. apply in_or_app. left. exact I.
  - apply without_what_is_not_there. intros I. apply D. apply in_or_app. right. exact I.
Qed.

(** And as the answer holds no lines, nothing is changed then. *)
Theorem not_there_names_the_first_drop_of_what_is_not_there :
  forall changes lines one,
    amend changes lines = Not_there one <->
    exists before later now,
      changes = before ++ Drop one :: later /\ amend before lines = Amended now /\ ~ In one (keys now).
Proof.
  intros changes lines one. split.
  - revert lines. induction changes as [|[new|other] changes IH]; intros lines E; cbn [amend] in E; [discriminate E| |].
    + destruct (IH _ E) as (before & later & now & -> & A & N). exists (Put new :: before), later, now.
      split; [reflexivity | split; [exact A | exact N]].
    + destruct (among other (keys lines)) eqn:K.
      * destruct (IH _ E) as (before & later & now & -> & A & N). exists (Drop other :: before), later, now.
        split; [reflexivity|]. split; [cbn [amend]; rewrite K; exact A | exact N].
      * injection E as <-. exists [], changes, lines. split; [reflexivity|]. split; [reflexivity|].
        apply not_among. exact K.
  - intros (before & later & now & -> & A & N). rewrite changes_are_made_one_after_the_other, A. cbn [amend].
    rewrite (proj2 (not_among _ _) N). reflexivity.
Qed.

Theorem distinct_names_stay_distinct :
  forall changes lines after, amend changes lines = Amended after -> distinct lines -> distinct after.
Proof.
  intros changes. induction changes as [|[new|one] changes IH]; intros lines after E D; cbn [amend] in E.
  - injection E as <-. exact D.
  - exact (IH _ _ E (put_keeps_names_distinct _ _ D)).
  - destruct (among one (keys lines)); [|discriminate E]. exact (IH _ _ E (without_keeps_names_distinct _ _ D)).
Qed.

Definition is_about (one : name) (it : change) : bool :=
  match it with Put new => same (key new) one | Drop other => same other one end.

Definition drops (one : name) (it : change) : bool :=
  match it with Put _ => false | Drop other => same other one end.

Definition lines_of (one : name) (lines : list line) : list line := filter (fun it => same (key it) one) lines.

Lemma sifted_twice :
  forall (A : Type) (first second : A -> bool) all,
    filter second (filter first all) = filter (fun one => first one && second one) all.
Proof.
  intros A first second all. induction all as [|one rest IH]; [reflexivity|]. cbn [filter].
  destruct (first one); cbn [filter andb]; [|exact IH]. destruct (second one); rewrite IH; reflexivity.
Qed.

Lemma without_leaves_the_others :
  forall which one lines, (forall it, key it = one -> which it = false) -> filter which (without one lines) = filter which lines.
Proof.
  intros which one lines Not. unfold without. rewrite sifted_twice. apply filter_ext. intros it.
  destruct (same (key it) one) eqn:E; [|reflexivity]. apply same_is_equal in E. rewrite (Not it E). reflexivity.
Qed.

Lemma put_leaves_the_others :
  forall which new lines, (forall it, key it = key new -> which it = false) -> filter which (put new lines) = filter which lines.
Proof.
  intros which new lines Not. induction lines as [|it below IH]; cbn [put].
  - cbn [filter]. rewrite (Not new eq_refl). reflexivity.
  - destruct (same (key it) (key new)) eqn:E.
    + apply same_is_equal in E. cbn [filter]. rewrite (Not new eq_refl), (Not it E). apply without_leaves_the_others. exact Not.
    + cbn [filter]. rewrite IH. reflexivity.
Qed.

(** The lines that no change is about are the same ones, one after the other as before. *)
Theorem a_line_that_no_change_names_is_untouched :
  forall changes lines after, amend changes lines = Amended after ->
    let untouched := fun it => negb (existsb (is_about (key it)) changes) in
    filter untouched after = filter untouched lines.
Proof.
  intros changes lines after E untouched.
  assert (Out : forall it, In it changes -> forall other, is_about (key other) it = true -> untouched other = false).
  { intros it I other A. unfold untouched. apply negb_false_iff. apply existsb_exists. exists it. split; [exact I | exact A]. }
  clearbody untouched. revert lines E. induction changes as [|it changes IH]; intros lines E; cbn [amend] in E.
  - injection E as <-. reflexivity.
  - specialize (IH (fun other I => Out other (or_intror I))). specialize (Out it (or_introl eq_refl)).
    destruct it as [new|one].
    + rewrite (IH _ E). apply put_leaves_the_others. intros other K. apply Out. cbn [is_about]. apply same_is_equal.
      symmetry. exact K.
    + destruct (among one (keys lines)); [|discriminate E]. rewrite (IH _ E). apply without_leaves_the_others.
      intros other K. apply Out. cbn [is_about]. apply same_is_equal. symmetry. exact K.
Qed.

Lemma lines_of_a_name_that_is_put :
  forall one new lines, lines_of one (put new lines) = if same (key new) one then [new] else lines_of one lines.
Proof.
  intros one new lines. destruct (same (key new) one) eqn:E.
  - apply same_is_equal in E. subst one. induction lines as [|it below IH]; cbn [put].
    + unfold lines_of. cbn [filter]. rewrite same_as_itself. reflexivity.
    + destruct (same (key it) (key new)) eqn:K; unfold lines_of in *; cbn [filter].
      * rewrite same_as_itself. f_equal. unfold without. rewrite sifted_twice.
        rewrite (filter_ext _ (fun _ => false)); [apply filter_false|].
        intros other. destruct (same (key other) (key new)); reflexivity.
      * rewrite K. exact IH.
  - apply differ in E. apply put_leaves_the_others. intros it K. apply differ. rewrite K. exact E.
Qed.

Lemma lines_of_a_name_that_is_dropped :
  forall one other lines, lines_of one (without other lines) = if same other one then [] else lines_of one lines.
Proof.
  intros one other lines. destruct (same other one) eqn:E.
  - apply same_is_equal in E. subst other. unfold lines_of, without. rewrite sifted_twice.
    rewrite (filter_ext _ (fun _ => false)); [apply filter_false|].
    intros it. destruct (same (key it) one); reflexivity.
  - apply differ in E. apply without_leaves_the_others. intros it K. apply differ. rewrite K. exact E.
Qed.

Lemma found_in_two :
  forall (A : Type) (wanted : A -> bool) first second,
    find wanted (first ++ second) = match find wanted first with Some one => Some one | None => find wanted second end.
Proof.
  intros A wanted first second. induction first as [|one first IH]; [reflexivity|]. cbn [app find].
  destruct (wanted one); [reflexivity | exact IH].
Qed.

(** Which line a name has afterwards. *)
Theorem the_last_change_of_a_name_decides :
  forall changes lines after, amend changes lines = Amended after ->
    forall one,
      lines_of one after
      = match find (is_about one) (rev changes) with
        | Some (Put new) => [new]
        | Some (Drop _) => []
        | None => lines_of one lines
        end.
Proof.
  intros changes. induction changes as [|it changes IH]; intros lines after E one; cbn [amend] in E.
  - injection E as <-. reflexivity.
  - cbn [rev]. rewrite found_in_two. destruct it as [new|other].
    + rewrite (IH _ _ E one). destruct (find (is_about one) (rev changes)) as [last|]; [reflexivity|].
      rewrite lines_of_a_name_that_is_put. cbn [find is_about]. destruct (same (key new) one); reflexivity.
    + destruct (among other (keys lines)); [|discriminate E].
      rewrite (IH _ _ E one). destruct (find (is_about one) (rev changes)) as [last|]; [reflexivity|].
      rewrite lines_of_a_name_that_is_dropped. cbn [find is_about]. destruct (same other one); reflexivity.
Qed.

(** Names that no change drops stand one after the other as before, and new ones after
    them. *)
Theorem a_name_keeps_its_place_unless_it_is_dropped :
  forall changes lines after, distinct lines -> amend changes lines = Amended after ->
    let kept := fun one => negb (existsb (drops one) changes) in
    exists new, filter kept (keys after) = filter kept (keys lines) ++ new /\ forall one, In one new -> ~ In one (keys lines).
Proof.
  intros changes. induction changes as [|[new|other] changes IH]; intros lines after D E kept; cbn [amend] in E.
  - injection E as <-. exists []. split; [symmetry; apply app_nil_r | intros one []].
  - destruct (IH _ _ (put_keeps_names_distinct _ _ D) E) as (more & Eq & New).
    change (filter kept (keys after) = filter kept (keys (put new lines)) ++ more) in Eq. rewrite Eq. clear Eq.
    destruct (among (key new) (keys lines)) eqn:K.
    + apply among_says in K. rewrite keys_put_known in * by assumption. exists more. split; [reflexivity | exact New].
    + apply not_among in K. rewrite put_at_the_end in * by exact K. rewrite keys_app in *. rewrite filter_app, <- app_assoc.
      exists (filter kept (keys [new]) ++ more). split; [reflexivity|]. intros one I J.
      apply in_app_or in I. destruct I as [I|I]; [|apply (New one I); apply in_or_app; left; exact J].
      apply filter_In in I. destruct I as [[<-|[]] _]. exact (K J).
  - destruct (among other (keys lines)); [|discriminate E].
    destruct (IH _ _ (without_keeps_names_distinct _ _ D) E) as (more & Eq & New). cbv zeta in Eq.
    set (later := fun one => negb (existsb (drops one) changes)) in Eq.
    assert (Kept : forall names, filter kept names = filter (fun one => negb (same other one)) (filter later names)).
    { intros names. rewrite sifted_twice. apply filter_ext. intros one. unfold kept, later. cbn [existsb drops].
      rewrite negb_orb. apply andb_comm. }
    exists (filter (fun one => negb (same other one)) more). rewrite !Kept, Eq, filter_app. split.
    + f_equal. rewrite keys_without, !sifted_twice. apply filter_ext. intros one. destruct (same one other) eqn:T; [|reflexivity].
      apply same_is_equal in T. subst one. rewrite same_as_itself. symmetry. apply andb_false_r.
    + intros one I J. apply filter_In in I. destruct I as [I N]. apply negb_true_iff in N. apply differ in N.
      apply (New one I). rewrite keys_without. apply filter_In. split; [exact J|].
      apply negb_true_iff. apply differ. intros F. apply N. symmetry. exact F.
Qed.

(** ---- Taking the lines under some headings ---- *)

(** Adds to [here] each name that is [wanted] and that [from] has, and then wants what the
    line of that name needs. One step looks at one name. *)
Fixpoint along (from : list line) (steps : nat) (wanted here : list name) : list name :=
  match steps with
  | 0 => here
  | S steps =>
    match wanted with
    | [] => here
    | one :: more =>
      if among one here then along from steps more here
      else
        match line_of one from with
        | None => along from steps more here
        | Some it => along from steps (needs it ++ more) (one :: here)
        end
    end
  end.

Definition under (taken : heading -> bool) (lines : list line) : list line := filter (fun it => taken (sort it)) lines.

(** The names that are there once the taken lines have come, with all that comes along. *)
Definition arrived (taken : heading -> bool) (onto from : list line) : list name :=
  let wanted := flat_map needs (under taken from) in
  along from (length wanted + length (flat_map needs from)) wanted (keys (under taken from) ++ keys onto).

Definition in_place_of (lines : list line) (old : line) : line :=
  match line_of (key old) lines with Some it => it | None => old end.

(** Adds to [names] the name of each line that needs one of them, and then of each that
    needs a name that was added. One step looks at one name. *)
Fixpoint pushed (steps : nat) (names : list name) (lines : list line) : list name :=
  match steps with
  | 0 => names
  | S steps =>
    match names with
    | [] => []
    | one :: more =>
      let (moved, others) := partition (fun it => among one (needs it)) lines in
      one :: pushed steps (keys moved ++ more) others
    end
  end.

Definition hangs_on (names : list name) (it : line) : bool := existsb (fun one => among one names) (needs it).

(** The lines that need none of [names], neither themselves nor through other lines. *)
Definition unmoved (names : list name) (lines : list line) : list line :=
  let reached := pushed (length names + length lines) names lines in
  filter (fun it => negb (hangs_on reached it)) lines.

(** The lines of [from] under the taken headings go into [onto], each in the place of the
    line with its name. What is new comes at the end, in the order that [from] has it. Then
    the names under those headings that the other design left as they were: neither their own
    line nor any line that they are made of was taken. *)
Definition take (taken : heading -> bool) (onto from : list line) : list line * list name :=
  let there := arrived taken onto from in
  let came := under taken from in
  let own := filter (fun it => negb (among (key it) (keys came))) onto in
  (map (in_place_of came) onto
     ++ filter (fun it => among (key it) there && negb (among (key it) (keys onto))) from,
   keys (under taken (unmoved (keys came) own))).

Lemma fewer_needs :
  forall (more fewer : line -> bool) lines, (forall it, fewer it = true -> more it = true) ->
    length (flat_map needs (filter fewer lines)) <= length (flat_map needs (filter more lines))
    /\ forall it, In it lines -> more it = true -> fewer it = false ->
         length (needs it) + length (flat_map needs (filter fewer lines)) <= length (flat_map needs (filter more lines)).
Proof.
  intros more fewer lines Less. induction lines as [|first rest [IH Strict]]; [split; [cbn; lia | intros it []]|].
  cbn [filter]. split.
  - destruct (fewer first) eqn:F; [rewrite (Less first F)|destruct (more first)]; cbn [flat_map]; rewrite ?length_app; lia.
  - intros it [->|I] M N.
    + rewrite M, N. cbn [flat_map]. rewrite length_app. lia.
    + specialize (Strict it I M N).
      destruct (fewer first) eqn:F; [rewrite (Less first F)|destruct (more first)]; cbn [flat_map]; rewrite ?length_app; lia.
Qed.

Lemma one_name_less_to_look_for :
  forall lines here it, In it lines -> ~ In (key it) here ->
    length (needs it) + length (flat_map needs (filter (fun other => negb (among (key other) (key it :: here))) lines))
    <= length (flat_map needs (filter (fun other => negb (among (key other) here)) lines)).
Proof.
  intros lines here it I N.
  refine (proj2 (fewer_needs (fun other => negb (among (key other) here)) _ lines _) it I _ _); cbv beta.
  - intros other M. apply negb_true_iff in M. apply not_among in M. apply negb_true_iff. apply not_among.
    intros J. apply M. right. exact J.
  - apply negb_true_iff. apply not_among. exact N.
  - apply negb_false_iff. apply among_says. left. reflexivity.
Qed.

Lemma along_says :
  forall from, distinct from -> forall steps wanted here,
    length wanted + length (flat_map needs (filter (fun it => negb (among (key it) here)) from)) <= steps ->
    let there := along from steps wanted here in
    incl here there
    /\ (forall one, In one there -> In one here
          \/ In one (keys from) /\ exists origin, In origin wanted /\ (origin = one \/ leads_to from origin one))
    /\ (forall one, In one wanted -> In one (keys from) -> In one there)
    /\ (forall one other, In one there -> ~ In one here -> made_of from one other -> In other (keys from) -> In other there).
Proof.
  intros from D steps. induction steps as [|steps IH]; intros wanted here Enough; cbn [along].
  - destruct wanted as [|one more]; [|cbn [length] in Enough; lia]. split; [apply incl_refl|].
    split; [intros one I; left; exact I|]. split; [intros one []|]. intros one other I N. destruct (N I).
  - destruct wanted as [|one more].
    + split; [apply incl_refl|]. split; [intros one I; left; exact I|]. split; [intros one []|].
      intros one other I N. destruct (N I).
    + cbn [length] in Enough. destruct (among one here) eqn:H; [apply among_says in H|apply not_among in H].
      * destruct (IH more here) as (Has & Only & Want & Need); [lia|]. split; [exact Has|]. split; [|split; [|exact Need]].
        -- intros other I. destruct (Only other I) as [J|(K & origin & W & L)]; [left; exact J|]. right.
           split; [exact K|]. exists origin. split; [right; exact W | exact L].
        -- intros other [<-|I] K; [exact (Has one H) | exact (Want other I K)].
      * pose proof (line_of_says one from) as F. destruct (line_of one from) as [it|].
        -- destruct F as [I <-]. pose proof (one_name_less_to_look_for from here it I H) as Fewer.
           destruct (IH (needs it ++ more) (key it :: here)) as (Has & Only & Want & Need); [rewrite length_app; lia|].
           split; [intros other J; apply Has; right; exact J|]. split; [|split].
           ++ intros other J. destruct (Only other J) as [[<-|K]|(K & origin & W & L)].
              ** right. split; [apply has_a_key; exact I|]. exists (key it). split; [left; reflexivity | left; reflexivity].
              ** left. exact K.
              ** right. split; [exact K|]. apply in_app_or in W. destruct W as [W|W].
                 --- exists (key it). split; [left; reflexivity|]. right.
                     assert (M : made_of from (key it) origin) by (exists it; split; [exact I | split; [reflexivity | exact W]]).
                     destruct L as [<-|L]; [apply at_once; exact M | exact (by_way_of _ _ _ _ M L)].
                 --- exists origin. split; [right; exact W | exact L].
           ++ intros other [<-|J] K; [apply Has; left; reflexivity|].
              apply Want; [apply in_or_app; right; exact J | exact K].
           ++ intros first other J N (its & I' & E & M) K. destruct (same first (key it)) eqn:S.
              ** apply same_is_equal in S. subst first. rewrite (one_line_a_name _ _ _ D I' I S) in M.
                 apply Want; [apply in_or_app; left; exact M | exact K].
              ** apply differ in S. apply (Need first other J); [|exists its; split; [exact I' | split; [exact E | exact M]]|exact K].
                 intros [T|T]; [apply S; symmetry; exact T | exact (N T)].
        -- destruct (IH more here) as (Has & Only & Want & Need); [lia|]. split; [exact Has|]. split; [|split; [|exact Need]].
           ++ intros other I. destruct (Only other I) as [J|(K & origin & W & L)]; [left; exact J|]. right.
              split; [exact K|]. exists origin. split; [right; exact W | exact L].
           ++ intros other [<-|I] K; [destruct (F K) | exact (Want other I K)].
Qed.

Lemma nothing_comes_along :
  forall from steps wanted here,
    (forall one, In one wanted -> In one (keys from) -> In one here) -> along from steps wanted here = here.
Proof.
  intros from steps. induction steps as [|steps IH]; intros wanted here Has; cbn [along]; [reflexivity|].
  destruct wanted as [|one more]; [reflexivity|]. pose proof (Has one (or_introl eq_refl)) as First.
  specialize (IH more here (fun other I => Has other (or_intror I))).
  destruct (among one here) eqn:H; [exact IH|]. apply not_among in H.
  pose proof (line_of_says one from) as F. destruct (line_of one from) as [it|]; [|exact IH].
  destruct F as [I <-]. destruct (H (First (has_a_key _ _ I))).
Qed.

Lemma some_lines_are_distinct : forall which lines, distinct lines -> distinct (filter which lines).
Proof.
  intros which lines D. unfold distinct in *. induction lines as [|first rest IH]; [exact D|]. cbn [filter].
  cbn [keys map] in D. inversion D as [|? ? New Rest]; subst. destruct (which first); [|exact (IH Rest)].
  cbn [keys map]. constructor; [|exact (IH Rest)]. intros I. apply New. apply of_a_key in I.
  destruct I as (it & I & <-). apply filter_In in I. apply has_a_key. exact (proj1 I).
Qed.

Lemma some_names : forall which lines, incl (keys (filter which lines)) (keys lines).
Proof.
  intros which lines one I. apply of_a_key in I. destruct I as (it & I & <-). apply has_a_key.
  exact (proj1 (proj1 (filter_In _ _ _) I)).
Qed.

Lemma what_stands_in_its_place :
  forall lines old,
    In (in_place_of lines old) lines /\ key (in_place_of lines old) = key old
    \/ in_place_of lines old = old /\ ~ In (key old) (keys lines).
Proof.
  intros lines old. unfold in_place_of. pose proof (line_of_says (key old) lines) as L.
  destruct (line_of (key old) lines) as [it|]; [left; exact L | right; split; [reflexivity | exact L]].
Qed.

Lemma names_keep_their_places : forall lines olds, keys (map (in_place_of lines) olds) = keys olds.
Proof.
  intros lines olds. unfold keys. rewrite map_map. apply map_ext. intros old.
  destruct (what_stands_in_its_place lines old) as [[_ K]|[-> _]]; [exact K | reflexivity].
Qed.

(** The names that are there, seen from both sides. *)
Lemma arrived_says :
  forall taken onto from, distinct from ->
    let there := arrived taken onto from in
    incl (keys (under taken from)) there
    /\ (forall one, In one there <-> In one (keys (fst (take taken onto from))))
    /\ (forall one, In one there -> In one (keys onto)
          \/ In one (keys (under taken from))
          \/ exists it, In it (under taken from) /\ leads_to from (key it) one)
    /\ (forall one other, In one there -> In one (keys (under taken from)) \/ ~ In one (keys onto) ->
          made_of from one other -> In other (keys from) -> In other there).
Proof.
  intros taken onto from D there.
  destruct (along_says from D (length (flat_map needs (under taken from)) + length (flat_map needs from))
              (flat_map needs (under taken from)) (keys (under taken from) ++ keys onto)) as (Has & Only & Want & Need).
  { apply Nat.add_le_mono_l.
    pose proof (proj1 (fewer_needs (fun _ => true)
      (fun it => negb (among (key it) (keys (under taken from) ++ keys onto))) from (fun _ _ => eq_refl))) as Fewer.
    rewrite filter_true in Fewer. exact Fewer. }
  fold (arrived taken onto from) in Has, Only, Want, Need. fold there in Has, Only, Want, Need.
  assert (From : incl (keys (under taken from)) (keys from)) by apply some_names.
  split; [intros one I; apply Has; apply in_or_app; left; exact I|]. split; [|split].
  - intros one. cbn [take fst]. fold there. rewrite keys_app, names_keep_their_places. split.
    + intros I. destruct (among one (keys onto)) eqn:O; apply in_or_app; [left; apply among_says; exact O|right].
      assert (K : In one (keys from)).
      { apply not_among in O. destruct (Only one I) as [J|[K _]]; [|exact K].
        apply in_app_or in J. destruct J as [J|J]; [exact (From one J) | destruct (O J)]. }
      apply of_a_key in K. destruct K as (it & K & <-). apply has_a_key. apply filter_In. split; [exact K|].
      rewrite O, (proj2 (among_says _ _) I). reflexivity.
    + intros I. apply in_app_or in I. destruct I as [I|I]; [apply Has; apply in_or_app; right; exact I|].
      apply of_a_key in I. destruct I as (it & I & <-). apply filter_In in I. destruct I as [_ I].
      apply andb_true_iff in I. apply among_says. exact (proj1 I).
  - intros one I. destruct (Only one I) as [J|(_ & origin & W & L)].
    + apply in_app_or in J. destruct J as [J|J]; [right; left; exact J | left; exact J].
    + right. right. apply in_flat_map in W. destruct W as (it & J & N). exists it. split; [exact J|].
      assert (M : made_of from (key it) origin).
      { exists it. apply filter_In in J. split; [exact (proj1 J) | split; [reflexivity | exact N]]. }
      destruct L as [<-|L]; [apply at_once; exact M | exact (by_way_of _ _ _ _ M L)].
  - intros one other I New M K. destruct (among one (keys (under taken from))) eqn:T.
    + apply among_says in T. apply of_a_key in T. destruct T as (it & T & <-). apply Want; [|exact K].
      apply in_flat_map. exists it. split; [exact T|]. destruct M as (same_one & J & E & N).
      apply filter_In in T. rewrite <- (one_line_a_name _ _ _ D J (proj1 T) E). exact N.
    + apply not_among in T. destruct New as [New|New]; [destruct (T New)|]. apply (Need one other I); [|exact M|exact K].
      intros J. apply in_app_or in J. destruct J as [J|J]; [exact (T J) | exact (New J)].
Qed.

(** ---- What [take] does ---- *)

Theorem no_name_is_lost : forall taken onto from, incl (keys onto) (keys (fst (take taken onto from))).
Proof.
  intros taken onto from. cbn [take fst]. rewrite keys_app, names_keep_their_places. apply incl_appl, incl_refl.
Qed.

(** Every place has the line that it had, or the taken line with that name if there is one.
    New lines come after them. *)
Theorem every_place_has_its_old_line_or_a_taken_one :
  forall taken onto from, exists places new,
    fst (take taken onto from) = places ++ new
    /\ Forall2 (fun old now =>
         now = old /\ (forall it, In it from -> taken (sort it) = true -> key it <> key old)
         \/ In now from /\ taken (sort now) = true /\ key now = key old) onto places
    /\ forall it, In it new -> In it from /\ ~ In (key it) (keys onto).
Proof.
  intros taken onto from. do 2 eexists. split; [reflexivity|]. split.
  - induction onto as [|old onto IH]; cbn [map]; [constructor|]. constructor; [|exact IH].
    destruct (what_stands_in_its_place (under taken from) old) as [[I K]|[-> N]].
    + right. apply filter_In in I. split; [exact (proj1 I) | split; [exact (proj2 I) | exact K]].
    + left. split; [reflexivity|]. intros it I T E. apply N. rewrite <- E. apply has_a_key. apply filter_In.
      split; [exact I | exact T].
  - intros it I. apply filter_In in I. destruct I as [I N]. split; [exact I|].
    apply andb_true_iff in N. apply not_among. apply negb_true_iff. exact (proj2 N).
Qed.

(** Every line is a whole line of one of the two. One that is not of [onto] stands under a
    taken heading, or [onto] had no line with its name and a taken line leads to it. *)
Theorem nothing_else_comes :
  forall taken onto from it, distinct from -> In it (fst (take taken onto from)) ->
    In it onto
    \/ In it from /\ (taken (sort it) = true
         \/ ~ In (key it) (keys onto) /\ exists first, In first from /\ taken (sort first) = true /\ leads_to from (key first) (key it)).
Proof.
  intros taken onto from it D I. destruct (arrived_says taken onto from D) as (_ & There & Only & _).
  pose proof (has_a_key _ _ I) as K. apply There in K.
  cbn [take fst] in I. apply in_app_or in I. destruct I as [I|I].
  - apply in_map_iff in I. destruct I as (old & <- & I).
    destruct (what_stands_in_its_place (under taken from) old) as [[J _]|[-> _]]; [|left; exact I].
    apply filter_In in J. right. split; [exact (proj1 J) | left; exact (proj2 J)].
  - right. apply filter_In in I. destruct I as [F N]. split; [exact F|].
    apply andb_true_iff in N. destruct N as [_ N]. apply negb_true_iff in N. apply not_among in N.
    destruct (Only _ K) as [J|[J|(first & J & L)]].
    + destruct (N J).
    + left. apply of_a_key in J. destruct J as (other & J & S). apply filter_In in J.
      rewrite <- (one_line_a_name _ _ _ D (proj1 J) F S). exact (proj2 J).
    + right. split; [exact N|]. apply filter_In in J. exists first. split; [exact (proj1 J) | split; [exact (proj2 J) | exact L]].
Qed.

Lemma distinct_after_taking :
  forall taken onto from, distinct onto -> distinct from -> distinct (fst (take taken onto from)).
Proof.
  intros taken onto from O F. unfold distinct. cbn [take fst]. rewrite keys_app, names_keep_their_places.
  apply NoDup_app; [exact O | apply some_lines_are_distinct; exact F|].
  intros one I J. apply of_a_key in J. destruct J as (it & J & <-). apply filter_In in J. destruct J as [_ J].
  apply andb_true_iff in J. destruct J as [_ J]. apply negb_true_iff in J. apply not_among in J. exact (J I).
Qed.

Theorem every_taken_line_comes :
  forall taken onto from it, distinct onto -> distinct from ->
    In it from -> taken (sort it) = true -> In it (fst (take taken onto from)).
Proof.
  intros taken onto from it O F I T.
  assert (U : In it (under taken from)) by (apply filter_In; split; [exact I | exact T]).
  assert (K : In (key it) (keys (fst (take taken onto from)))).
  { destruct (arrived_says taken onto from F) as (Has & There & _). apply There. apply Has. apply has_a_key. exact U. }
  cbn [take fst] in *. rewrite keys_app, names_keep_their_places in K. apply in_app_or in K. apply in_or_app.
  destruct K as [K|K].
  - left. apply of_a_key in K. destruct K as (old & K & E). apply in_map_iff. exists old. split; [|exact K].
    unfold in_place_of. rewrite E, (the_line_of (under taken from) it (some_lines_are_distinct _ _ F) U). reflexivity.
  - right. apply of_a_key in K. destruct K as (other & K & E). pose proof (proj1 (proj1 (filter_In _ _ _) K)) as J.
    rewrite <- (one_line_a_name _ _ _ F J I E). exact K.
Qed.

(** What [onto] lacks and a brought line needs has come too, if [from] has it. *)
Theorem what_a_brought_line_needs_comes_along :
  forall taken onto from it one, distinct from ->
    In it (fst (take taken onto from)) -> In it from -> taken (sort it) = true \/ ~ In (key it) (keys onto) ->
    In one (needs it) -> In one (keys from) -> In one (keys (fst (take taken onto from))).
Proof.
  intros taken onto from it one D I F New N K. destruct (arrived_says taken onto from D) as (_ & There & _ & Need).
  apply There. apply (Need (key it)).
  - apply There. apply has_a_key. exact I.
  - destruct New as [T|O]; [left; apply has_a_key; apply filter_In; split; [exact F | exact T] | right; exact O].
  - exists it. split; [exact F | split; [reflexivity | exact N]].
  - exact K.
Qed.

Theorem nothing_is_lacking_when_neither_lacked_it :
  forall taken onto from, distinct from -> complete onto -> complete from -> complete (fst (take taken onto from)).
Proof.
  intros taken onto from D O F it I one N. destruct (nothing_else_comes _ _ _ _ D I) as [J|[J New]].
  - exact (no_name_is_lost _ _ _ _ (O it J one N)).
  - refine (what_a_brought_line_needs_comes_along _ _ _ it one D I J _ N (F it J one N)).
    destruct New as [T|[New _]]; [left; exact T | right; exact New].
Qed.

Lemma none_is_left :
  forall (A : Type) (which : A -> bool) all, (forall one, In one all -> which one = false) -> filter which all = [].
Proof.
  intros A which all None. rewrite <- (filter_false all). apply filter_ext_in. exact None.
Qed.

(** ---- What stays as it was ---- *)

(** What needs one of the names, and what needs a line of that kind. *)
Inductive moves (names : list name) (lines : list line) : line -> Prop :=
  | with_a_name : forall it one, In it lines -> In one (needs it) -> In one names -> moves names lines it
  | with_a_line :
      forall it other, In it lines -> moves names lines other -> In (key other) (needs it) -> moves names lines it.

Lemma nothing_moves_without_a_name : forall lines it, ~ moves [] lines it.
Proof. intros lines it M. induction M as [it one _ _ []|it other _ _ IH _]. exact IH. Qed.

Lemma what_moves_is_there : forall names lines it, moves names lines it -> In it lines.
Proof. intros names lines it [some one I _ _|some other I _ _]; exact I. Qed.

(** One name can be looked at first, and what it moves stands for it from then on. *)
Lemma one_name_at_a_time :
  forall one more lines moved others, partition (fun it => among one (needs it)) lines = (moved, others) ->
    forall it, moves (one :: more) lines it <-> In it moved \/ moves (keys moved ++ more) others it.
Proof.
  intros one more lines moved others P. rewrite partition_as_filter in P. injection P as M O.
  assert (Moved : forall some, In some moved <-> In some lines /\ In one (needs some)).
  { intros some. rewrite <- M, filter_In, among_says. reflexivity. }
  assert (Others : forall some, In some others <-> In some lines /\ ~ In one (needs some)).
  { intros some. rewrite <- O, filter_In, negb_true_iff, not_among. reflexivity. }
  clear M O. intros it. split.
  - intros M. induction M as [it first I Needs [<-|Named]|it other I _ IHm Needs].
    + left. apply Moved. split; [exact I | exact Needs].
    + destruct (among one (needs it)) eqn:A; [left; apply Moved; split; [exact I | apply among_says; exact A]|right].
      apply (with_a_name _ _ it first); [apply Others; split; [exact I | apply not_among; exact A] | exact Needs|].
      apply in_or_app. right. exact Named.
    + destruct (among one (needs it)) eqn:A; [left; apply Moved; split; [exact I | apply among_says; exact A]|right].
      assert (I' : In it others) by (apply Others; split; [exact I | apply not_among; exact A]).
      destruct IHm as [L|L].
      * apply (with_a_name _ _ it (key other)); [exact I' | exact Needs|]. apply in_or_app. left. apply has_a_key. exact L.
      * exact (with_a_line _ _ it other I' L Needs).
  - intros [I|M].
    + apply Moved in I. destruct I as [I Needs]. apply (with_a_name _ _ it one I Needs). left. reflexivity.
    + induction M as [it first I Needs Named|it other I _ IHm Needs].
      * apply Others in I. destruct I as [I _]. apply in_app_or in Named. destruct Named as [Named|Named].
        -- apply of_a_key in Named. destruct Named as (other & L & <-). apply Moved in L. destruct L as [L K].
           apply (with_a_line _ _ it other I); [|exact Needs]. apply (with_a_name _ _ other one L K). left. reflexivity.
        -- apply (with_a_name _ _ it first I Needs). right. exact Named.
      * apply Others in I. exact (with_a_line _ _ it other (proj1 I) IHm Needs).
Qed.

Lemma pushed_says :
  forall steps names lines, length names + length lines <= steps ->
    forall one, In one (pushed steps names lines) <-> In one names \/ exists it, moves names lines it /\ key it = one.
Proof.
  intros steps. induction steps as [|steps IH]; intros names lines Enough one; cbn [pushed].
  - destruct names as [|first more]; [|cbn [length] in Enough; lia]. split; [intros []|].
    intros [[]|(it & M & _)]. exact (nothing_moves_without_a_name _ _ M).
  - destruct names as [|first more].
    + split; [intros []|]. intros [[]|(it & M & _)]. exact (nothing_moves_without_a_name _ _ M).
    + destruct (partition (fun it => among first (needs it)) lines) as [moved others] eqn:P.
      pose proof (partition_length _ _ P) as Length. pose proof (one_name_at_a_time first more lines moved others P) as Step.
      cbn [In]. rewrite IH by (rewrite length_app; unfold keys; rewrite length_map; cbn [length] in Enough; lia).
      rewrite in_app_iff. split.
      * intros [<-|[[I|I]|(it & M & E)]].
        -- left. left. reflexivity.
        -- right. apply of_a_key in I. destruct I as (it & I & E). exists it. split; [apply Step; left; exact I | exact E].
        -- left. right. exact I.
        -- right. exists it. split; [apply Step; right; exact M | exact E].
      * intros [[<-|I]|(it & M & <-)]; [left; reflexivity | right; left; right; exact I|]. right.
        apply Step in M. destruct M as [I|M]; [left; left; apply has_a_key; exact I | right; exists it; split; [exact M | reflexivity]].
Qed.

Lemma hangs_on_says :
  forall names lines it, In it lines ->
    (hangs_on (pushed (length names + length lines) names lines) it = true <-> moves names lines it).
Proof.
  intros names lines it I. unfold hangs_on. rewrite existsb_exists. split.
  - intros (one & Needs & A). apply among_says in A. apply (pushed_says _ _ _ (le_n _)) in A.
    destruct A as [Named|(other & M & <-)]; [exact (with_a_name _ _ it one I Needs Named) | exact (with_a_line _ _ it other I M Needs)].
  - intros [some one _ Needs Named|some other _ M Needs].
    + exists one. split; [exact Needs|]. apply among_says. apply (pushed_says _ _ _ (le_n _)). left. exact Named.
    + exists (key other). split; [exact Needs|]. apply among_says. apply (pushed_says _ _ _ (le_n _)). right.
      exists other. split; [exact M | reflexivity].
Qed.

Lemma unmoved_says :
  forall names lines it, In it (unmoved names lines) <-> In it lines /\ ~ moves names lines it.
Proof.
  intros names lines it. unfold unmoved. cbv zeta. rewrite filter_In, negb_true_iff. split.
  - intros [I H]. split; [exact I|]. intros M. apply (hangs_on_says _ _ _ I) in M. rewrite M in H. discriminate H.
  - intros [I N]. split; [exact I|]. apply not_true_is_false. intros H. apply N. exact (proj1 (hangs_on_says _ _ _ I) H).
Qed.

(** The second part of the answer: names under the taken headings whose line was not taken,
    and that are made, through whatever they are made of, of no name whose line was. *)
Theorem what_stays_is_made_of_nothing_that_was_taken :
  forall taken onto from one, distinct onto ->
    In one (snd (take taken onto from)) <->
    exists it, In it onto /\ key it = one /\ taken (sort it) = true /\ ~ In one (keys (under taken from))
      /\ forall other, leads_to onto one other -> ~ In other (keys (under taken from)).
Proof.
  intros taken onto from one D. cbn [take snd]. generalize (keys (under taken from)) as came. intros came.
  set (own := filter (fun it => negb (among (key it) (came))) onto).
  assert (Own : forall it, In it own <-> In it onto /\ ~ In (key it) (came)).
  { intros it. unfold own. rewrite filter_In, negb_true_iff, not_among. reflexivity. }
  assert (Reach : forall it, In it own -> (moves (came) own it <-> exists other, leads_to onto (key it) other /\ In other (came))).
  { intros it I. split.
    - intros M. clear I. induction M as [it first I Needs Named|it other I _ (last & L & K) Needs].
      + exists first. split; [|exact Named]. apply at_once. exists it. apply Own in I.
        split; [exact (proj1 I) | split; [reflexivity | exact Needs]].
      + exists last. split; [|exact K]. apply (by_way_of _ _ (key other)); [|exact L]. exists it. apply Own in I.
        split; [exact (proj1 I) | split; [reflexivity | exact Needs]].
    - intros (other & L & K). remember (key it) as first eqn:E. revert it E I.
      induction L as [first other (same_one & J & S & Needs)|first via other (same_one & J & S & Needs) L IH]; intros it E I.
      + pose proof (proj1 (proj1 (Own it) I)) as O. rewrite E in S. rewrite (one_line_a_name _ _ _ D J O S) in Needs.
        exact (with_a_name _ _ it other I Needs K).
      + pose proof (proj1 (proj1 (Own it) I)) as O. rewrite E in S. rewrite (one_line_a_name _ _ _ D J O S) in Needs.
        destruct (among via (came)) eqn:A; [apply among_says in A; exact (with_a_name _ _ it via I Needs A)|].
        apply not_among in A. pose proof (it_has_a_line _ _ _ L) as V. apply of_a_key in V. destruct V as (next & V & <-).
        apply (with_a_line _ _ it next I); [|exact Needs]. apply (IH K next eq_refl). apply Own. split; [exact V | exact A]. }
  split.
  - intros I. apply of_a_key in I. destruct I as (it & I & <-). apply filter_In in I. destruct I as [I T].
    apply unmoved_says in I. destruct I as [I N]. pose proof (proj1 (Own it) I) as [O K].
    exists it. split; [exact O|]. split; [reflexivity|]. split; [exact T|]. split; [exact K|].
    intros other L J. apply N. apply (Reach it I). exists other. split; [exact L | exact J].
  - intros (it & O & <- & T & K & Free). apply has_a_key. apply filter_In. split; [|exact T].
    assert (I : In it own) by (apply Own; split; [exact O | exact K]).
    apply unmoved_says. split; [exact I|]. intros M. apply (Reach it I) in M.
    destruct M as (other & L & J). exact (Free other L J).
Qed.

(** So it keeps its value: its own line and every line that it is made of stand in the result
    as they were. *)
Theorem what_stays_keeps_its_value :
  forall taken onto from one it, distinct onto -> In one (snd (take taken onto from)) ->
    In it onto -> key it = one \/ leads_to onto one (key it) -> In it (fst (take taken onto from)).
Proof.
  intros taken onto from one it D S I L. apply (what_stays_is_made_of_nothing_that_was_taken _ _ _ _ D) in S.
  destruct S as (_ & _ & _ & _ & N & Free).
  assert (K : ~ In (key it) (keys (under taken from))) by (destruct L as [->|L]; [exact N | exact (Free _ L)]).
  cbn [take fst]. apply in_or_app. left. apply in_map_iff. exists it. split; [|exact I].
  destruct (what_stands_in_its_place (under taken from) it) as [[J E]|[E _]]; [|exact E].
  destruct K. rewrite <- E. apply has_a_key. exact J.
Qed.

(** And no other name under those headings does: the line of the other design is there now,
    or the line of something that the name is made of. *)
Theorem what_is_not_named_follows_the_other_design :
  forall taken onto from it, distinct onto -> distinct from -> In it onto -> taken (sort it) = true ->
    In (key it) (snd (take taken onto from))
    \/ exists line, In line from /\ taken (sort line) = true /\ In line (fst (take taken onto from))
         /\ (key line = key it \/ leads_to onto (key it) (key line)).
Proof.
  intros taken onto from it O F I T.
  assert (Comes : forall one, In one (keys (under taken from)) -> one = key it \/ leads_to onto (key it) one ->
            exists line, In line from /\ taken (sort line) = true /\ In line (fst (take taken onto from))
              /\ (key line = key it \/ leads_to onto (key it) (key line))).
  { intros one K L. apply of_a_key in K. destruct K as (line & K & <-). apply filter_In in K. destruct K as [K U].
    exists line. split; [exact K|]. split; [exact U|]. split; [exact (every_taken_line_comes _ _ _ _ O F K U) | exact L]. }
  destruct (among (key it) (keys (under taken from))) eqn:A; [right; apply (Comes (key it)); [apply among_says; exact A | left; reflexivity]|].
  apply not_among in A.
  set (came := keys (under taken from)) in *. set (own := filter (fun it => negb (among (key it) came)) onto).
  assert (J : In it own) by (apply filter_In; split; [exact I | apply negb_true_iff; apply not_among; exact A]).
  destruct (hangs_on (pushed (length came + length own) came own) it) eqn:H.
  - right. apply (hangs_on_says _ _ _ J) in H.
    assert (L : exists one, In one came /\ leads_to onto (key it) one).
    { clear Comes I T A J. induction H as [it one K Needs Named|it other K _ (one & Named & L) Needs];
        apply filter_In in K; destruct K as [K _].
      - exists one. split; [exact Named|]. apply at_once. exists it. split; [exact K | split; [reflexivity | exact Needs]].
      - exists one. split; [exact Named|]. apply (by_way_of _ _ (key other)); [|exact L].
        exists it. split; [exact K | split; [reflexivity | exact Needs]]. }
    destruct L as (one & Named & L). apply (Comes one Named). right. exact L.
  - left. cbn [take snd]. fold came. fold own. apply has_a_key. apply filter_In. split; [|exact T].
    unfold unmoved. cbv zeta. apply filter_In. split; [exact J | rewrite H; reflexivity].
Qed.

(** Lines that none of the others needs move nothing. *)
Lemma lines_that_nobody_needs :
  forall names lines more it, (forall one other, In one lines -> In other more -> ~ In (key other) (needs one)) ->
    In it lines -> (moves names (lines ++ more) it <-> moves names lines it).
Proof.
  intros names lines more it None I. split; intros M.
  - induction M as [it one _ Needs Named|it other _ M IH Needs]; [exact (with_a_name _ _ it one I Needs Named)|].
    pose proof (what_moves_is_there _ _ _ M) as J. apply in_app_or in J.
    destruct J as [J|J]; [exact (with_a_line _ _ it other I (IH J) Needs) | destruct (None it other I J Needs)].
  - clear I. induction M as [it one I Needs Named|it other I _ IH Needs].
    + exact (with_a_name _ _ it one (in_or_app _ _ _ (or_introl I)) Needs Named).
    + exact (with_a_line _ _ it other (in_or_app _ _ _ (or_introl I)) IH Needs).
Qed.

(** Taking the same again changes nothing. *)
Theorem taking_again_changes_nothing :
  forall taken onto from, distinct onto -> distinct from -> complete onto ->
    take taken (fst (take taken onto from)) from = take taken onto from.
Proof.
  intros taken onto from O F Whole. pose proof (distinct_after_taking taken onto from O F) as After.
  assert (Comes : incl (under taken from) (fst (take taken onto from))).
  { intros it I. apply filter_In in I. exact (every_taken_line_comes _ _ _ _ O F (proj1 I) (proj2 I)). }
  assert (Along : arrived taken (fst (take taken onto from)) from
                  = keys (under taken from) ++ keys (fst (take taken onto from))).
  { apply nothing_comes_along. intros one I K. apply in_flat_map in I. destruct I as (it & I & N).
    apply in_or_app. right. pose proof (proj1 (filter_In _ _ _) I) as [J T].
    exact (what_a_brought_line_needs_comes_along _ _ _ _ _ F (Comes it I) J (or_introl T) N K). }
  assert (Stay : snd (take taken (fst (take taken onto from)) from) = snd (take taken onto from)).
  { cbn [take fst snd]. set (came := under taken from). rewrite filter_app.
    replace (filter (fun it => negb (among (key it) (keys came))) (map (in_place_of came) onto))
      with (filter (fun it => negb (among (key it) (keys came))) onto).
    2: { clear O Whole After Comes Along. induction onto as [|old onto IH]; [reflexivity|]. cbn [map filter].
         destruct (what_stands_in_its_place came old) as [[I K]|[-> _]]; [|rewrite IH; reflexivity].
         rewrite K, (proj2 (among_says (key old) (keys came))); [exact IH|]. rewrite <- K. apply has_a_key. exact I. }
    set (own := filter (fun it => negb (among (key it) (keys came))) onto).
    set (more := filter (fun it => negb (among (key it) (keys came)))
                   (filter (fun it => among (key it) (arrived taken onto from) && negb (among (key it) (keys onto))) from)).
    assert (None : forall one other, In one own -> In other more -> ~ In (key other) (needs one)).
    { intros one other I J N. apply filter_In in I. apply filter_In in J. destruct J as [J _]. apply filter_In in J.
      destruct J as [_ J]. apply andb_true_iff in J. destruct J as [_ J]. apply negb_true_iff in J. apply not_among in J.
      exact (J (Whole one (proj1 I) _ N)). }
    unfold unmoved. cbv zeta. rewrite filter_app. unfold under at 1. rewrite filter_app.
    rewrite (none_is_left _ _ (filter _ more)), app_nil_r.
    - f_equal. unfold under. f_equal. apply filter_ext_in. intros it I. f_equal. apply eq_true_iff_eq.
      rewrite (hangs_on_says _ own it I), (hangs_on_says _ (own ++ more) it (in_or_app _ _ _ (or_introl I))).
      exact (lines_that_nobody_needs _ _ _ _ None I).
    - intros it I. apply filter_In in I. destruct I as [I _]. apply filter_In in I. destruct I as [I N].
      apply filter_In in I. destruct (taken (sort it)) eqn:T; [|reflexivity]. apply negb_true_iff in N. apply not_among in N.
      destruct N. apply has_a_key. apply filter_In. split; [exact (proj1 I) | exact T]. }
  rewrite (surjective_pairing (take taken (fst (take taken onto from)) from)), Stay, (surjective_pairing (take taken onto from)).
  cbn [fst snd]. f_equal. clear Stay Whole.
  remember (fst (take taken onto from)) as after eqn:E. cbn [take fst]. rewrite Along, (none_is_left _ _ from), app_nil_r.
  - rewrite <- (map_id after) at 2. apply map_ext_in. intros it I.
    destruct (what_stands_in_its_place (under taken from) it) as [[J K]|[-> _]]; [|reflexivity].
    exact (one_line_a_name _ _ _ After (Comes _ J) I K).
  - intros it I. destruct (among (key it) (keys after)) eqn:K; [apply andb_false_r|].
    apply andb_false_iff. left. apply not_among in K. apply not_among. intros J. apply K.
    apply in_app_or in J. destruct J as [J|J]; [|exact J].
    apply of_a_key in J. destruct J as (other & J & <-). apply has_a_key. exact (Comes _ J).
Qed.

(** ---- What can go wrong after taking ---- *)

(** When both could be ordered, only a circle can be wrong with the result: [order] says
    whether there is one. *)
Theorem after_taking_only_a_circle_can_be_wrong :
  forall taken onto from onto_names from_names,
    order onto = Ordered onto_names -> order from = Ordered from_names ->
    (exists names, order (fst (take taken onto from)) = Ordered names)
    \/ (exists names, order (fst (take taken onto from)) = Circle names).
Proof.
  intros taken onto from onto_names from_names O F.
  pose proof (order_says onto) as OS. rewrite O in OS. destruct OS as (DO & CO & _).
  pose proof (order_says from) as FS. rewrite F in FS. destruct FS as (DF & CF & _).
  pose proof (distinct_after_taking taken onto from DO DF) as D.
  pose proof (nothing_is_lacking_when_neither_lacked_it taken onto from DF CO CF) as C.
  destruct (the_first_flaw_is_told (fst (take taken onto from))) as (T & M & _).
  destruct (order (fst (take taken onto from))) as [names|one|who what|names].
  - left. exists names. reflexivity.
  - destruct (proj1 T (ex_intro _ one eq_refl) D).
  - destruct (proj1 M (ex_intro _ who (ex_intro _ what eq_refl))) as [_ N]. destruct (N C).
  - right. exists names. reflexivity.
Qed.

Lemma a_way_in_another :
  forall lines others names,
    (forall one next, In one names -> made_of lines one next -> made_of others one next) ->
    way lines names -> way others names.
Proof.
  intros lines others names Same. induction names as [|one rest IH]; intros W; [exact W|]. cbn [way] in *.
  destruct W as [M W]. split; [|exact (IH (fun first next I => Same first next (or_intror I)) W)].
  destruct rest as [|next rest]; [exact M | exact (Same one next (or_introl eq_refl) M)].
Qed.

(** Whoever goes on from a name that [came] either comes to one that did not, or never does. *)
Lemma a_way_turns_or_not :
  forall lines (came : name -> bool) names first, way lines (first :: names) -> came first = true ->
    (exists one next, In one (first :: names) /\ In next (first :: names) /\ made_of lines one next
       /\ came one = true /\ came next = false)
    \/ forall one, In one (first :: names) -> came one = true.
Proof.
  intros lines came names. induction names as [|second names IH]; intros first W F.
  - right. intros one [<-|[]]. exact F.
  - destruct W as [M W]. destruct (came second) eqn:S.
    + destruct (IH second W S) as [(one & next & I & J & Rest)|All].
      * left. exists one, next. split; [right; exact I|]. split; [right; exact J | exact Rest].
      * right. intros one [<-|I]; [exact F | exact (All one I)].
    + left. exists first, second. split; [left; reflexivity|]. split; [right; left; reflexivity|].
      split; [exact M | split; [exact F | exact S]].
Qed.

(** Taking can make a circle. When neither of the two had one, it goes through both: a line
    that came needs one that stayed. *)
Theorem a_circle_goes_through_both :
  forall taken onto from names,
    (forall round, ~ circle onto round) -> (forall round, ~ circle from round) ->
    circle (fst (take taken onto from)) names ->
    exists came stayed,
      In came from /\ (taken (sort came) = true \/ ~ In (key came) (keys onto))
      /\ In stayed onto /\ (forall it, In it from -> taken (sort it) = true -> key it <> key stayed)
      /\ In (key came) names /\ In (key stayed) names /\ In (key stayed) (needs came).
Proof.
  intros taken onto from names NO NF C.
  set (came := fun one => among one (keys (under taken from)) || negb (among one (keys onto))).
  assert (Came : forall it, In it (fst (take taken onto from)) ->
            if came (key it) then In it from /\ (taken (sort it) = true \/ ~ In (key it) (keys onto)) else In it onto).
  { intros it I. unfold came. cbn [take fst] in I. apply in_app_or in I. destruct I as [I|I].
    - apply in_map_iff in I. destruct I as (old & <- & I).
      destruct (what_stands_in_its_place (under taken from) old) as [[J K]|[-> N]].
      + rewrite (proj2 (among_says _ _) (has_a_key _ _ J)). apply filter_In in J.
        split; [exact (proj1 J) | left; exact (proj2 J)].
      + rewrite (proj2 (not_among _ _) N), (proj2 (among_says _ _) (has_a_key _ _ I)). exact I.
    - apply filter_In in I. destruct I as [I N]. apply andb_true_iff in N. destruct N as [_ N].
      rewrite N, orb_true_r. split; [exact I | right; apply not_among; apply negb_true_iff; exact N]. }
  assert (Round : forall others, (forall one next, In one names -> made_of (fst (take taken onto from)) one next ->
                    made_of others one next) -> circle others names).
  { intros others Same. destruct C as (Once & first & rest & -> & W). split; [exact Once|]. exists first, rest.
    split; [reflexivity|]. apply (a_way_in_another (fst (take taken onto from))); [|exact W].
    intros one next I. apply Same. apply in_app_or in I. destruct I as [I|[<-|[]]]; [exact I | left; reflexivity]. }
  assert (Turn : (exists one next, In one names /\ In next names /\ made_of (fst (take taken onto from)) one next
                    /\ came one = true /\ came next = false)
                 \/ (forall one, In one names -> came one = true) \/ forall one, In one names -> came one = false).
  { destruct C as (_ & first & rest & E & W).
    assert (Within : incl (names ++ [first]) names).
    { intros one I. apply in_app_or in I. destruct I as [I|[<-|[]]]; [exact I | rewrite E; left; reflexivity]. }
    assert (Go : forall before one after, names ++ [first] = before ++ one :: after -> came one = true ->
              (exists one next, In one names /\ In next names /\ made_of (fst (take taken onto from)) one next
                 /\ came one = true /\ came next = false)
              \/ forall other, In other (one :: after) -> came other = true).
    { intros before one after S T. rewrite S in W, Within. apply the_rest_of_a_way in W.
      destruct (a_way_turns_or_not _ came _ _ W T) as [(a & b & A & B & Rest)|All]; [left|right; exact All].
      exists a, b. split; [apply Within; apply in_or_app; right; exact A|].
      split; [apply Within; apply in_or_app; right; exact B | exact Rest]. }
    destruct (existsb came names) eqn:Some_came.
    - apply existsb_exists in Some_came. destruct Some_came as (one & I & T). apply in_split in I.
      destruct I as (before & after & S).
      destruct (Go before one (after ++ [first])) as [Found|All]; [rewrite S, <- app_assoc; reflexivity | exact T | left; exact Found|].
      destruct (Go [] first (rest ++ [first])) as [Found|All']; [rewrite E; reflexivity| |left; exact Found|].
      + apply All. right. apply in_or_app. right. left. reflexivity.
      + right. left. intros other I. apply All'. rewrite E in I. destruct I as [<-|I]; [left; reflexivity|].
        right. apply in_or_app. left. exact I.
    - right. right. intros one I. destruct (came one) eqn:T; [|reflexivity].
      rewrite (proj2 (existsb_exists came names)) in Some_came; [discriminate Some_came|].
      exists one. split; [exact I | exact T]. }
  destruct Turn as [(one & next & I & J & (it & L & <- & N) & T & S)|[All|None]].
  - specialize (Came it L). rewrite T in Came. destruct Came as [F New]. unfold came in S. apply orb_false_iff in S.
    destruct S as [S O]. apply not_among in S. apply negb_false_iff in O. apply among_says in O. apply of_a_key in O.
    destruct O as (stayed & O & <-). exists it, stayed. split; [exact F|]. split; [exact New|]. split; [exact O|]. split.
    + intros other K U E. apply S. rewrite <- E. apply has_a_key. apply filter_In. split; [exact K | exact U].
    + split; [exact I | split; [exact J | exact N]].
  - destruct (NF names). apply Round. intros one next I (it & L & <- & N). specialize (Came it L).
    rewrite (All _ I) in Came. exists it. split; [exact (proj1 Came) | split; [reflexivity | exact N]].
  - destruct (NO names). apply Round. intros one next I (it & L & <- & N). specialize (Came it L).
    rewrite (None _ I) in Came. exists it. split; [exact Came | split; [reflexivity | exact N]].
Qed.

(** ---- What came of an edit ---- *)

(** A line is something here that came out otherwise in a drawing: where an element stands,
    or which colour it has. It needs the names that it wears and the change that pushed it.
    Of one thing there may be several lines. A name whose value came out otherwise is such a
    line too, and needs the names that it is made of: only the lines that are given lead from
    an element back to the edit, so where one is left out, what hangs on it is unasked. *)
Record telling := A_telling {
  (** What the author edited. *)
  asked : list line;
  (** What hangs on it, through whatever else came out otherwise. *)
  followed : list line;
  (** What nobody asked for. *)
  unasked : list line
}.

Definition told (edited : list name) (changed : list line) : telling :=
  let others := filter (fun it => negb (among (key it) edited)) changed in
  let reached := pushed (length edited + length others) edited others in
  A_telling (filter (fun it => among (key it) edited) changed)
    (filter (hangs_on reached) others) (filter (fun it => negb (hangs_on reached it)) others).

Lemma sorted_in_two :
  forall (picks : line -> bool) lines, Permutation lines (filter picks lines ++ filter (fun it => negb (picks it)) lines).
Proof.
  intros picks lines. induction lines as [|it lines IH]; cbn [filter]; [apply Permutation_refl|].
  destruct (picks it); cbn [negb app]; [apply perm_skip; exact IH|].
  apply (Permutation_trans (perm_skip it IH)). apply Permutation_middle.
Qed.

(** Nothing that came out otherwise is kept back, and nothing is told twice. *)
Theorem every_change_is_told_once :
  forall edited changed,
    Permutation changed (asked (told edited changed) ++ followed (told edited changed) ++ unasked (told edited changed)).
Proof.
  intros edited changed. cbn [told asked followed unasked].
  apply (Permutation_trans (sorted_in_two (fun it => among (key it) edited) changed)).
  apply Permutation_app_head. apply sorted_in_two.
Qed.

(** What was edited moves the same lines, whether or not it is on a line itself. *)
Lemma an_edited_line_adds_nothing :
  forall edited changed it,
    moves edited (filter (fun it => negb (among (key it) edited)) changed) it
    <-> moves edited changed it /\ ~ In (key it) edited.
Proof.
  intros edited changed it.
  assert (Others : forall some, In some (filter (fun it => negb (among (key it) edited)) changed)
                                <-> In some changed /\ ~ In (key some) edited).
  { intros some. rewrite filter_In, negb_true_iff, not_among. reflexivity. }
  split.
  - intros M. induction M as [it one I Needs Named|it other I _ [IH _] Needs]; apply Others in I; destruct I as [I N].
    + split; [exact (with_a_name _ _ it one I Needs Named) | exact N].
    + split; [exact (with_a_line _ _ it other I IH Needs) | exact N].
  - intros [M N]. induction M as [it one I Needs Named|it other I _ IH Needs].
    + apply (with_a_name _ _ it one); [apply Others; split; [exact I | exact N] | exact Needs | exact Named].
    + destruct (among (key other) edited) eqn:A.
      * apply among_says in A. apply (with_a_name _ _ it (key other)); [apply Others; split; [exact I | exact N] | exact Needs | exact A].
      * apply not_among in A. apply (with_a_line _ _ it other); [apply Others; split; [exact I | exact N] | exact (IH A) | exact Needs].
Qed.

(** A change is told as asked for only when it was edited or hangs on something that was. *)
Theorem what_hangs_on_no_edit_is_told_as_unasked :
  forall edited changed it,
    (In it (asked (told edited changed)) <-> In it changed /\ In (key it) edited)
    /\ (In it (followed (told edited changed)) <-> In it changed /\ ~ In (key it) edited /\ moves edited changed it)
    /\ (In it (unasked (told edited changed)) <-> In it changed /\ ~ In (key it) edited /\ ~ moves edited changed it).
Proof.
  intros edited changed it. cbn [told asked followed unasked].
  assert (Others : In it (filter (fun it => negb (among (key it) edited)) changed) <-> In it changed /\ ~ In (key it) edited).
  { rewrite filter_In, negb_true_iff, not_among. reflexivity. }
  split; [rewrite filter_In, among_says; reflexivity|]. split; rewrite filter_In.
  - split.
    + intros [I H]. apply (hangs_on_says _ _ _ I) in H. apply an_edited_line_adds_nothing in H.
      apply Others in I. split; [exact (proj1 I) | split; [exact (proj2 I) | exact (proj1 H)]].
    + intros (I & N & M). assert (J := proj2 Others (conj I N)). split; [exact J|].
      apply (hangs_on_says _ _ _ J). apply an_edited_line_adds_nothing. split; [exact M | exact N].
  - rewrite negb_true_iff. split.
    + intros [I H]. pose proof (proj1 Others I) as [J N]. split; [exact J|]. split; [exact N|]. intros M.
      rewrite (proj2 (hangs_on_says _ _ _ I)) in H; [discriminate H|].
      apply an_edited_line_adds_nothing. split; [exact M | exact N].
    + intros (I & N & M). assert (J := proj2 Others (conj I N)). split; [exact J|]. apply not_true_is_false.
      intros H. apply (hangs_on_says _ _ _ J) in H. apply an_edited_line_adds_nothing in H. exact (M (proj1 H)).
Qed.

End Foundation.

(** ---- Two designs, by hand ---- *)

(** In one design the words (2) are twice the space (1). In the other the space is half the
    words. The one takes the space of the other, and now each is made of the other. *)
Theorem taking_can_make_a_circle :
  exists (onto from : list (line nat bool unit)) taken,
    order _ _ _ Nat.eqb onto = Ordered _ [1; 2] /\ order _ _ _ Nat.eqb from = Ordered _ [2; 1]
    /\ order _ _ _ Nat.eqb (fst (take _ _ _ Nat.eqb taken onto from)) = Circle _ [1; 2].
Proof.
  exists [A_line _ _ _ 1 true [] tt; A_line _ _ _ 2 false [1] tt], [A_line _ _ _ 2 false [] tt; A_line _ _ _ 1 true [2] tt],
    (fun is_space => is_space).
  split; [reflexivity|]. split; reflexivity.
Qed.
