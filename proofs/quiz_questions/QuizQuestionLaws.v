(** Which questions of the author the operator quiz asks.

    A model writes the questions. A question that nobody can answer, or that
    quotes a record that this session never read, is dropped before the operator
    sees it. The author's other questions stay. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** [In_words]: the operator writes the answer. The points it must state take
    the place of a key. *)
Inductive way := One_choice | Some_choices | In_words.

(** [words]: everything that the operator reads, with the ids of the choices. *)
Record draft (text id cite item : Type) := {
  words : list text;
  way_to_answer : way;
  choices : list id;
  key : list id;
  points : list text;
  quotes : list cite;
  asks_again : option item
}.
Arguments words {text id cite item}. Arguments way_to_answer {text id cite item}.
Arguments choices {text id cite item}. Arguments key {text id cite item}. Arguments points {text id cite item}.
Arguments quotes {text id cite item}. Arguments asks_again {text id cite item}.

Inductive fault (cite item : Type) :=
  | Choices_share_an_id
  | Something_is_blank
  | Words_with_choices
  | Words_without_points
  | Fewer_than_two_choices
  | Choices_with_points
  | No_key
  | Key_is_not_a_choice
  | Key_names_one_twice
  | One_choice_with_more_keys
  | Asks_again_what_is_not_there (which : item)
  | Blank_quote (which : cite)
  | Not_in_the_record (which : cite)
  | Never_read (which : cite).
Arguments Choices_share_an_id {cite item}. Arguments Something_is_blank {cite item}.
Arguments Words_with_choices {cite item}. Arguments Words_without_points {cite item}.
Arguments Fewer_than_two_choices {cite item}. Arguments Choices_with_points {cite item}.
Arguments No_key {cite item}. Arguments Key_is_not_a_choice {cite item}. Arguments Key_names_one_twice {cite item}.
Arguments One_choice_with_more_keys {cite item}. Arguments Asks_again_what_is_not_there {cite item}.
Arguments Blank_quote {cite item}. Arguments Not_in_the_record {cite item}. Arguments Never_read {cite item}.

Inductive checked (source cite item : Type) :=
  | Fit (sources : list source)
  | Unfit (why : fault cite item).
Arguments Fit {source cite item}. Arguments Unfit {source cite item}.

Section Questions.
Context {text id cite item record source : Type}.
Variable same_id : id -> id -> bool.
Variable is_blank : text -> bool.
(** The quote is only whitespace. *)
Variable quotes_nothing : cite -> bool.
(** The record that the cite names, when this session read it. *)
Variable record_of : cite -> option record.
Variable holds : record -> cite -> bool.
Variable taken_from : record -> cite -> source.
Variable is_the_same : cite -> source -> bool.
(** What the item was asked with before, when the operator answered it. *)
Variable sources_of : item -> option (list source).

Definition names (one : id) (these : list id) : bool := existsb (same_id one) these.

Fixpoint names_twice (these : list id) : bool :=
  match these with
  | [] => false
  | one :: rest => names one rest || names_twice rest
  end.

Definition fault_of_the_way (one : draft text id cite item) : option (fault cite item) :=
  let has_key :=
    match choices one with
    | [] | [_] => Some Fewer_than_two_choices
    | _ :: _ :: _ =>
      match points one with
      | _ :: _ => Some Choices_with_points
      | [] =>
        match key one with
        | [] => Some No_key
        | _ :: _ =>
          if forallb (fun which => names which (choices one)) (key one) then
            if names_twice (key one) then Some Key_names_one_twice else None
          else Some Key_is_not_a_choice
        end
      end
    end in
  match way_to_answer one with
  | In_words =>
    match choices one, key one with
    | [], [] =>
      match points one with
      | [] => Some Words_without_points
      | _ :: _ => if existsb is_blank (points one) then Some Words_without_points else None
      end
    | _ :: _, _ | [], _ :: _ => Some Words_with_choices
    end
  | Some_choices => has_key
  | One_choice =>
    match has_key with
    | Some why => Some why
    | None => match key one with [_] => None | [] | _ :: _ :: _ => Some One_choice_with_more_keys end
    end
  end.

(** A quote is looked for in the records of this session. A question that asks
    an item again may also use what the item was asked with before. *)
Fixpoint sources_for (before : list source) (these : list cite) : list source + fault cite item :=
  match these with
  | [] => inl []
  | one :: rest =>
    let found :=
      if quotes_nothing one then inr (Blank_quote one)
      else match record_of one with
           | Some from => if holds from one then inl (taken_from from one) else inr (Not_in_the_record one)
           | None => match find (is_the_same one) before with
                     | Some again => inl again
                     | None => inr (Never_read one)
                     end
           end in
    match found with
    | inr why => inr why
    | inl first => match sources_for before rest with inl others => inl (first :: others) | inr why => inr why end
    end
  end.

Definition check (one : draft text id cite item) : checked source cite item :=
  if names_twice (choices one) then Unfit Choices_share_an_id
  else if existsb is_blank (words one) then Unfit Something_is_blank
  else match fault_of_the_way one with
       | Some why => Unfit why
       | None =>
         let before :=
           match asks_again one with
           | None => inl []
           | Some which => match sources_of which with Some them => inl them | None => inr (Asks_again_what_is_not_there which) end
           end in
         match before with
         | inr why => Unfit why
         | inl before => match sources_for before (quotes one) with inl them => Fit them | inr why => Unfit why end
         end
       end.

(** ---- What the operator can count on ---- *)

Hypothesis same_is_equal : forall a b, same_id a b = true <-> a = b.

Lemma names_it : forall one these, names one these = true <-> In one these.
Proof.
  intros one these. unfold names. rewrite existsb_exists. split.
  - intros (other & I & S). apply same_is_equal in S. subst other. exact I.
  - intros I. exists one. split; [exact I | apply same_is_equal; reflexivity].
Qed.

Lemma each_named_once : forall these, names_twice these = false -> NoDup these.
Proof.
  intros these. induction these as [|one rest IH]; intros H; [constructor|]. cbn [names_twice] in H.
  apply orb_false_iff in H. destruct H as (N & R). constructor; [|exact (IH R)]. intros I. apply names_it in I.
  rewrite I in N. discriminate N.
Qed.

Lemma what_fits :
  forall one them, check one = Fit them ->
    names_twice (choices one) = false /\ existsb is_blank (words one) = false /\ fault_of_the_way one = None
    /\ exists before, sources_for before (quotes one) = inl them
       /\ match asks_again one with None => before = [] | Some which => sources_of which = Some before end.
Proof.
  intros one them H. unfold check in H.
  destruct (names_twice (choices one)); [discriminate H|]. destruct (existsb is_blank (words one)); [discriminate H|].
  destruct (fault_of_the_way one); [discriminate H|]. split; [reflexivity|]. split; [reflexivity|]. split; [reflexivity|].
  destruct (asks_again one) as [which|].
  - destruct (sources_of which) as [before|] eqn:B; [|discriminate H]. exists before. split; [|reflexivity].
    destruct (sources_for before (quotes one)); [injection H as <-; reflexivity | discriminate H].
  - exists []. split; [|reflexivity]. destruct (sources_for [] (quotes one)); [injection H as <-; reflexivity | discriminate H].
Qed.

(** A question with choices can be answered right and can be answered wrong. Its
    key is among the choices, each of them has its own id, and there are two or
    more. A question for one choice has one right choice, so some choice is
    wrong. *)
Theorem a_question_with_choices_can_be_answered :
  forall one them, check one = Fit them -> way_to_answer one <> In_words ->
    2 <= length (choices one) /\ NoDup (choices one)
    /\ key one <> [] /\ NoDup (key one) /\ (forall which, In which (key one) -> In which (choices one))
    /\ (way_to_answer one = One_choice ->
          exists right wrong, key one = [right] /\ In wrong (choices one) /\ wrong <> right).
Proof.
  intros one them H W. destruct (what_fits one them H) as (C & _ & F & _). apply each_named_once in C.
  unfold fault_of_the_way in F.
  assert (Common : choices one <> [] /\ 2 <= length (choices one) /\ key one <> [] /\ names_twice (key one) = false
            /\ forallb (fun which => names which (choices one)) (key one) = true
            /\ (way_to_answer one = One_choice -> exists right, key one = [right])).
  { destruct (choices one) as [|c1 [|c2 more]] eqn:Cs.
    - destruct (way_to_answer one); try discriminate F; exfalso; apply W; reflexivity.
    - destruct (way_to_answer one); try discriminate F; exfalso; apply W; reflexivity.
    - destruct (points one) as [|p ps] eqn:Ps.
      + destruct (key one) as [|k ks] eqn:K.
        * destruct (way_to_answer one); try discriminate F; exfalso; apply W; reflexivity.
        * destruct (forallb (fun which => names which (c1 :: c2 :: more)) (k :: ks)) eqn:A.
          -- destruct (names_twice (k :: ks)) eqn:T.
             ++ destruct (way_to_answer one); try discriminate F; exfalso; apply W; reflexivity.
             ++ split; [discriminate|]. split; [cbn [length]; lia|]. split; [discriminate|]. split; [reflexivity|].
                split; [reflexivity|]. intros O. rewrite O in F. destruct ks; [exists k; reflexivity | discriminate F].
          -- destruct (way_to_answer one); try discriminate F; exfalso; apply W; reflexivity.
      + destruct (way_to_answer one); try discriminate F; exfalso; apply W; reflexivity. }
  destruct Common as (_ & Two & K & T & A & O). split; [exact Two|]. split; [exact C|]. split; [exact K|].
  split; [apply each_named_once; exact T|]. rewrite forallb_forall in A. split.
  - intros which I. apply names_it. exact (A which I).
  - intros Way. destruct (O Way) as (right & R). exists right.
    destruct (choices one) as [|c1 [|c2 more]]; [cbn in Two; lia | cbn in Two; lia|].
    destruct (same_id c1 right) eqn:S.
    + apply same_is_equal in S. subst c1. exists c2. split; [exact R|]. split; [right; left; reflexivity|].
      intros E. subst c2. inversion C as [|x l N _]. apply N. left. reflexivity.
    + exists c1. split; [exact R|]. split; [left; reflexivity|]. intros E. subst c1.
      rewrite (proj2 (same_is_equal right right) eq_refl) in S. discriminate S.
Qed.

(** A question that is answered in words says what the answer must state, and
    offers no choices. *)
Theorem a_question_in_words_says_what_counts :
  forall one them, check one = Fit them -> way_to_answer one = In_words ->
    points one <> [] /\ (forall point, In point (points one) -> is_blank point = false)
    /\ choices one = [] /\ key one = [].
Proof.
  intros one them H W. destruct (what_fits one them H) as (_ & _ & F & _). unfold fault_of_the_way in F. rewrite W in F.
  destruct (choices one); [|discriminate F]. destruct (key one); [|discriminate F].
  destruct (points one) as [|p ps] eqn:P; [discriminate F|]. rewrite <- P in *.
  destruct (existsb is_blank (points one)) eqn:B; [discriminate F|]. split; [rewrite P; discriminate|].
  split; [|split; reflexivity]. intros point I. destruct (is_blank point) eqn:E; [|reflexivity].
  assert (T : existsb is_blank (points one) = true) by (apply existsb_exists; exists point; split; assumption).
  rewrite T in B. discriminate B.
Qed.

(** Nothing that the operator reads is blank. *)
Theorem nothing_shown_is_blank :
  forall one them, check one = Fit them -> forall word, In word (words one) -> is_blank word = false.
Proof.
  intros one them H word I. destruct (what_fits one them H) as (_ & B & _). destruct (is_blank word) eqn:E; [|reflexivity].
  assert (T : existsb is_blank (words one) = true) by (apply existsb_exists; exists word; split; assumption).
  rewrite T in B. discriminate B.
Qed.

(** Every quote stands in a record that this session read. Only a question that
    asks an item again may also use a source that the operator saw with that
    item. No quote is left out. *)
Theorem every_quote_was_read :
  forall one them, check one = Fit them ->
    Forall2 (fun quote from =>
        quotes_nothing quote = false
        /\ ((exists found, record_of quote = Some found /\ holds found quote = true /\ from = taken_from found quote)
            \/ exists which before, asks_again one = Some which /\ sources_of which = Some before
                 /\ In from before /\ is_the_same quote from = true))
      (quotes one) them.
Proof.
  intros one them H. destruct (what_fits one them H) as (_ & _ & _ & before & S & B). clear H.
  revert them S. induction (quotes one) as [|quote rest IH]; intros them S; cbn [sources_for] in S.
  - injection S as <-. constructor.
  - destruct (quotes_nothing quote) eqn:Q; [discriminate S|]. destruct (record_of quote) as [found|] eqn:R.
    + destruct (holds found quote) eqn:Ho; [|discriminate S].
      destruct (sources_for before rest) as [others|]; [|discriminate S]. injection S as <-.
      constructor; [|exact (IH others eq_refl)]. split; [exact Q|]. left. exists found. repeat split; assumption.
    + destruct (find (is_the_same quote) before) as [again|] eqn:F; [|discriminate S].
      destruct (sources_for before rest) as [others|]; [|discriminate S]. injection S as <-.
      constructor; [|exact (IH others eq_refl)]. split; [exact Q|]. right. apply find_some in F. destruct F as (I & Same).
      destruct (asks_again one) as [which|]; [|rewrite B in I; destruct I].
      exists which, before. repeat split; assumption.
Qed.

End Questions.
