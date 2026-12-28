(** A recording number can name several catalogue entries. Give
    credit only when the stated identifiers agree. A release list
    is a single result even when it arrives on several pages. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

Definition agreed {A : Type} (same : A -> A -> bool) (stated : list A) :=
  match stated with
  | [] => None
  | one :: rest => if forallb (same one) rest then Some one else None
  end.

Definition recording {A : Type} (same : A -> A -> bool)
    (artists works : list A) : option (A * option A) :=
  match agreed same artists with
  | Some artist => Some (artist, agreed same works)
  | None => None
  end.

Theorem each_identifier_matches_the_attribution :
  forall A (same : A -> A -> bool),
    (forall a b, same a b = true -> a = b) ->
    forall ids chosen, agreed same ids = Some chosen ->
    In chosen ids /\ forall other, In other ids -> chosen = other.
Proof.
  intros A same sound [|one rest] chosen Given; [discriminate |].
  unfold agreed in Given. destruct (forallb (same one) rest) eqn:All; [|discriminate].
  injection Given as E. subst chosen. split; [now left|].
  intros other [E|H]; [exact E|].
  apply sound. rewrite forallb_forall in All. exact (All other H).
Qed.

Theorem two_different_performers_prevent_attribution :
  forall A (same : A -> A -> bool),
    (forall a b, same a b = true -> a = b) ->
    forall artists works a b, In a artists -> In b artists -> a <> b ->
    recording same artists works = None.
Proof.
  intros A same sound artists works a b Ha Hb H. unfold recording.
  destruct (agreed same artists) as [chosen|] eqn:Choice; [|reflexivity].
  destruct (each_identifier_matches_the_attribution A same sound artists chosen Choice) as [_ Match].
  exfalso. apply H. rewrite <- (Match a Ha). apply Match. exact Hb.
Qed.

Theorem a_named_work_requires_both_agreements :
  forall A (same : A -> A -> bool) artists works artist work,
    recording same artists works = Some (artist, Some work) ->
    agreed same artists = Some artist /\ agreed same works = Some work.
Proof.
  intros A same artists works artist work H. unfold recording in H.
  destruct (agreed same artists) as [who|] eqn:E; [|discriminate].
  inversion H. auto.
Qed.

(** Only one active entity link may supply an article. *)
Definition single {A : Type} (links : list A) :=
  match links with [one] => Some one | _ => None end.

Theorem multiple_links_supply_no_article :
  forall A (a b : A) rest, single (a :: b :: rest) = None.
Proof. reflexivity. Qed.

Inductive page := Continue | Publish | Omit.

Definition releases (consistent : bool) (count total size left : nat) :=
  if negb consistent || (total <? count) then Omit
  else if count =? total then Publish
  else if (0 <? size) && (0 <? left) then Continue
  else Omit.

Theorem only_a_complete_list_can_be_published :
  forall consistent count total size left,
    releases consistent count total size left = Publish <->
    consistent = true /\ count = total.
Proof.
  intros consistent count total size left. unfold releases.
  destruct (negb consistent || (total <? count)) eqn:Bad.
  - split; [discriminate|]. intros [Good Same]. subst consistent total.
    rewrite Nat.ltb_irrefl in Bad. discriminate.
  - apply orb_false_iff in Bad as [Good _]. apply negb_false_iff in Good.
    destruct (count =? total) eqn:Same.
    + apply Nat.eqb_eq in Same. tauto.
    + apply Nat.eqb_neq in Same. destruct ((0 <? size) && (0 <? left));
        split; [discriminate|tauto|discriminate|tauto].
Qed.

Theorem an_empty_or_last_page_never_restarts_the_search :
  forall ok count total size left,
    releases ok count total size left = Continue ->
    0 < size /\ 0 < left /\ count < total.
Proof.
  intros ok count total size left H. unfold releases in H.
  destruct (negb ok || (total <? count)) eqn:E; [discriminate|].
  destruct (count =? total) eqn:Same; [discriminate|].
  destruct ((0 <? size) && (0 <? left)) eqn:More; [|discriminate].
  apply orb_false_iff in E as [_ Enough]. apply Nat.ltb_ge in Enough.
  apply andb_true_iff in More as [S L]. apply Nat.ltb_lt in S, L.
  apply Nat.eqb_neq in Same. lia.
Qed.

Definition studio (album secondary dated : bool) :=
  album && negb secondary && dated.

Theorem a_secondary_release_is_not_a_studio_album :
  forall album dated, studio album true dated = false.
Proof. intros [] []; reflexivity. Qed.
