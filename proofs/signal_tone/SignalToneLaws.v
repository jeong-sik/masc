(** Which tone a moment of sound holds, and which of the tones are told
    (add-on OCaml RFC #60623, layer 6). Powers are whole numbers on one scale. *)

From Stdlib Require Import Arith Bool Lia List Sorted.
Import ListNotations.

(* -- One tone of a group. -- *)

(** The one that is more than [times] as strong as each of the others. *)
Fixpoint found (times : nat) (before : list nat) (place : nat) (powers : list nat) : option (nat * nat) :=
  match powers with
  | [] => None
  | power :: after =>
    if forallb (fun other => times * other <? power) (before ++ after) then Some (place, power)
    else found times (before ++ [power]) (S place) after
  end.

Definition stands_out (times : nat) (powers : list nat) : option (nat * nat) := found times [] 0 powers.

Definition above (times power : nat) (others : list nat) : Prop :=
  Forall (fun other => times * other < power) others.

Lemma above_iff times power others :
  forallb (fun other => times * other <? power) others = true <-> above times power others.
Proof.
  unfold above. rewrite forallb_forall, Forall_forall.
  split; intros H other I; apply Nat.ltb_lt; exact (H other I).
Qed.

Lemma found_iff times powers : 1 <= times -> forall before place at_place power,
  found times before place powers = Some (at_place, power) <->
  exists left right, powers = left ++ power :: right /\ at_place = place + length left /\
    above times power (before ++ left ++ right).
Proof.
  intros T. induction powers as [|one after IH]; intros before place at_place power; cbn [found].
  - split; [discriminate|]. intros [left [right [E _]]]. destruct left; discriminate E.
  - destruct (forallb (fun other => times * other <? one) (before ++ after)) eqn:F.
    + apply above_iff in F. split.
      * intros E. injection E as P O. subst at_place power. exists [], after.
        split; [reflexivity|]. split; [cbn [length]; lia|exact F].
      * intros [left [right [E [P A]]]]. destruct left as [|first left].
        -- cbn [app] in E. injection E as O _. subst power. cbn [length] in P. subst at_place.
           rewrite Nat.add_0_r. reflexivity.
        -- exfalso. cbn [app] in E. injection E as O R. subst first after.
           unfold above in F, A. rewrite Forall_forall in F, A.
           assert (X : times * power < one).
           { apply F. apply in_or_app. right. apply in_or_app. right. left. reflexivity. }
           assert (Y : times * one < power).
           { apply A. apply in_or_app. right. left. reflexivity. }
           nia.
    + rewrite IH. split.
      * intros [left [right [E [P A]]]]. exists (one :: left), right.
        split; [rewrite E; reflexivity|]. split; [cbn [length]; lia|].
        rewrite <- app_assoc in A. exact A.
      * intros [left [right [E [P A]]]]. destruct left as [|first left].
        -- exfalso. cbn [app] in E, A. injection E as O R. subst power right.
           apply above_iff in A. rewrite A in F. discriminate F.
        -- cbn [app] in E. injection E as O R. subst first after. exists left, right.
           split; [reflexivity|]. split; [cbn [length] in P; lia|].
           rewrite <- app_assoc. exact A.
Qed.

Theorem one_tone_stands_out times powers place power : 1 <= times ->
  (stands_out times powers = Some (place, power) <->
   exists left right, powers = left ++ power :: right /\ place = length left /\
     above times power (left ++ right)).
Proof. intros T. unfold stands_out. rewrite (found_iff times powers T). reflexivity. Qed.

(* -- A moment of sound. -- *)

Inductive tone :=
| Key (row column : nat)
| Wanted
| Loud.

(** [share] times a tone's power is the whole sound when the tone is just clear
    enough. No tone is looked for in a sound below [quiet]. [wanted] is the
    power at the operator's own frequency and [loud] the sound that counts
    without any tone. *)
Definition key_in (times share : nat) (rows columns : list nat) (whole : nat) : option tone :=
  match stands_out times rows, stands_out times columns with
  | Some (row, one), Some (column, other) =>
    if whole <=? share * (one + other) then Some (Key row column) else None
  | _, None | None, _ => None
  end.

Definition hear (times share quiet : nat) (rows columns : list nat) (wanted loud : option nat)
    (whole : nat) : option tone :=
  let clear :=
    if whole <? quiet then None
    else
      match key_in times share rows columns whole with
      | Some key => Some key
      | None =>
        match wanted with
        | Some power => if whole <=? share * power then Some Wanted else None
        | None => None
        end
      end in
  match clear with
  | Some heard => Some heard
  | None =>
    match loud with
    | Some least => if least <=? whole then Some Loud else None
    | None => None
    end
  end.

(** A key is told exactly when one row tone and one column tone stand out and
    the two make up enough of a sound that is not quiet. *)
Theorem a_key_is_its_two_tones times share quiet rows columns wanted loud whole row column :
  hear times share quiet rows columns wanted loud whole = Some (Key row column) <->
  quiet <= whole /\ exists one other,
    stands_out times rows = Some (row, one) /\ stands_out times columns = Some (column, other) /\
    whole <= share * (one + other).
Proof.
  unfold hear, key_in. destruct (whole <? quiet) eqn:Q.
  - apply Nat.ltb_lt in Q. split; [|intros [L _]; lia].
    destruct loud as [least|]; [destruct (least <=? whole)|]; discriminate.
  - apply Nat.ltb_ge in Q. split.
    + destruct (stands_out times rows) as [[r one]|] eqn:R;
        [destruct (stands_out times columns) as [[c other]|] eqn:C|].
      * destruct (whole <=? share * (one + other)) eqn:W.
        -- intros E. injection E as Er Ec. subst r c. apply Nat.leb_le in W.
           split; [exact Q|]. exists one, other. split; [reflexivity|]. split; [reflexivity|exact W].
        -- destruct wanted as [power|]; [destruct (whole <=? share * power)|];
             destruct loud as [least|]; try destruct (least <=? whole); discriminate.
      * destruct wanted as [power|]; [destruct (whole <=? share * power)|];
          destruct loud as [least|]; try destruct (least <=? whole); discriminate.
      * destruct (stands_out times columns);
          (destruct wanted as [power|]; [destruct (whole <=? share * power)|];
           destruct loud as [least|]; try destruct (least <=? whole); discriminate).
    + intros [_ [one [other [R [C W]]]]]. rewrite R, C. apply Nat.leb_le in W. rewrite W. reflexivity.
Qed.

(** A sound below both levels tells nothing. *)
Theorem silence_tells_nothing times share quiet rows columns wanted loud whole :
  whole < quiet -> (forall least, loud = Some least -> whole < least) ->
  hear times share quiet rows columns wanted loud whole = None.
Proof.
  intros Q L. unfold hear. apply Nat.ltb_lt in Q. rewrite Q.
  destruct loud as [least|]; [|reflexivity]. specialize (L least eq_refl).
  apply Nat.leb_gt in L. rewrite L. reflexivity.
Qed.

(* -- A tone that goes on is not told all the time. -- *)

Definition tell (rest : nat) (last : option nat) (now : nat) : bool * option nat :=
  match last with
  | Some before => if now - before <? rest then (false, last) else (true, Some now)
  | None => (true, Some now)
  end.

(** When the tones heard at these times are told. *)
Fixpoint told (rest : nat) (last : option nat) (times : list nat) : list nat :=
  match times with
  | [] => []
  | now :: later =>
    let (tells, last) := tell rest last now in
    if tells then now :: told rest last later else told rest last later
  end.

Fixpoint forward (from : nat) (times : list nat) : Prop :=
  match times with
  | [] => True
  | now :: later => from <= now /\ forward now later
  end.

Definition apart (rest one next : nat) : Prop := one + rest <= next.

Lemma told_after_last rest times : forall from before,
  before <= from -> forward from times ->
  Sorted (apart rest) (before :: told rest (Some before) times).
Proof.
  induction times as [|now later IH]; intros from before B F; cbn [told tell].
  - constructor; constructor.
  - destruct F as [L F]. destruct (now - before <? rest) eqn:N; cbn beta iota.
    + apply (IH now before); [lia|exact F].
    + apply Nat.ltb_ge in N. constructor; [exact (IH now now (Nat.le_refl now) F)|].
      constructor. unfold apart. lia.
Qed.

(** Two tones that are told are at least [rest] apart. *)
Theorem told_tones_are_apart rest from times :
  forward from times -> Sorted (apart rest) (told rest None times).
Proof.
  destruct times as [|now later]; intros F; cbn [told tell]; [constructor|].
  destruct F as [_ F]. exact (told_after_last rest later now now (Nat.le_refl now) F).
Qed.

(** A tone after a rest is told. *)
Theorem a_tone_after_a_rest_is_told rest before now :
  before + rest <= now -> tell rest (Some before) now = (true, Some now).
Proof.
  intros R. unfold tell. assert (N : (now - before <? rest) = false) by (apply Nat.ltb_ge; lia).
  rewrite N. reflexivity.
Qed.
