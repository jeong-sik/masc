(** Which MQTT messages ring: those whose topic one of the operator's filters
    asks for (MQTT 3.1.1, 4.7; add-on OCaml RFC #60623, layer 6). *)

From Stdlib Require Import Bool List.
Import ListNotations.

Section Topics.

Variable word : Type.
Variable same_word : word -> word -> bool.
Hypothesis same_word_iff : forall one other, same_word one other = true <-> one = other.

(** One level of a filter: a word, or [+]. *)
Inductive level :=
| Word (one : word)
| Any.

(** [below] when the filter ends in [#]. *)
Record filter := Filter { levels : list level; below : bool }.

(** A topic name, and whether it starts with [$]: such topics are the broker's
    own. *)
Record topic := Topic { words : list word; brokers_own : bool }.

Definition fits (one : level) (named : word) : bool :=
  match one with
  | Word wanted => same_word wanted named
  | Any => true
  end.

Fixpoint covers (levels : list level) (below : bool) (words : list word) : bool :=
  match levels, words with
  | [], [] => true
  | [], _ :: _ => below
  | _ :: _, [] => false
  | one :: levels, named :: words => fits one named && covers levels below words
  end.

Definition starts_with_a_wildcard (one : filter) : bool :=
  match levels one with
  | [] => below one
  | Any :: _ => true
  | Word _ :: _ => false
  end.

Definition asks_for (one : filter) (named : topic) : bool :=
  negb (brokers_own named && starts_with_a_wildcard one) && covers (levels one) (below one) (words named).

Definition wanted (filters : list filter) (named : topic) : bool :=
  existsb (fun one => asks_for one named) filters.

Lemma fits_iff one named : fits one named = true <-> one = Any \/ one = Word named.
Proof.
  destruct one as [wanted|]; cbn [fits].
  - rewrite same_word_iff. split.
    + intros E. subst wanted. right. reflexivity.
    + intros [E|E]; [discriminate E|injection E as E; exact E].
  - split; [intros _; left; reflexivity|reflexivity].
Qed.

(** Level by level each word is the one asked for, or any was. Only after [#]
    may the topic go on. *)
Theorem a_filter_covers_its_topics levels below words :
  covers levels below words = true <->
  exists these rest, words = these ++ rest /\
    Forall2 (fun one named => one = Any \/ one = Word named) levels these /\
    (below = false -> rest = []).
Proof.
  revert words. induction levels as [|one levels IH]; intros words.
  - split.
    + intros C. exists [], words. split; [reflexivity|]. split; [constructor|].
      intros B. subst below. destruct words; [reflexivity|discriminate C].
    + intros [these [rest [E [F B]]]]. inversion F. subst these words. cbn [app covers].
      destruct rest as [|named rest]; [reflexivity|].
      destruct below; [reflexivity|]. specialize (B eq_refl). discriminate B.
  - destruct words as [|named words]; cbn [covers].
    + split; [discriminate|]. intros [these [rest [E [F _]]]]. inversion F. subst these. discriminate E.
    + rewrite andb_true_iff, fits_iff, IH. split.
      * intros [O [these [rest [E [F B]]]]]. exists (named :: these), rest.
        split; [rewrite E; reflexivity|]. split; [constructor; assumption|exact B].
      * intros [these [rest [E [F B]]]]. destruct these as [|first these]; [inversion F|].
        inversion F as [|a b c d H R P Q]. cbn [app] in E. injection E as E1 E2. subst first words.
        split; [exact H|]. exists these, rest. split; [reflexivity|]. split; [exact R|exact B].
Qed.

(** A filter that starts with a wildcard never asks for the broker's own
    topics. *)
Theorem a_wildcard_leaves_the_brokers_own one named :
  brokers_own named = true -> starts_with_a_wildcard one = true -> asks_for one named = false.
Proof. intros B W. unfold asks_for. rewrite B, W. reflexivity. Qed.

(** A message rings exactly when one of the filters asks for it. *)
Theorem only_wanted_messages_ring filters named :
  wanted filters named = true <-> exists one, In one filters /\ asks_for one named = true.
Proof. unfold wanted. apply existsb_exists. Qed.

End Topics.
