(** What a sweep may delete from a store whose files are named by their digest.

    A record names the files that belong to it, and a stored file can name others:
    a frozen bundle names its pictures, a part of a sequence names the part before
    it. The sweep reads what the records name and deletes the files that no record
    leads to. A file that goes too early leaves a record whose evidence nobody can
    open. A file that never goes fills the disk.

    The laws speak of the records that the host reads. In which folders it looks for
    them is the host's choice and is not proved here: a name that stands anywhere else
    keeps nothing. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** [Named]: a record leads to the file. [Just_written]: no record does, but the file
    is so new that its record can still be on the way. [Forgotten]: the file goes. *)
Inductive verdict := Named | Just_written | Forgotten.

(** What one record names, and whether it is still in the store. Of a deleted record
    nothing can be read. *)
Record record (digest : Type) := One_record { stored : bool; named : list digest }.
Arguments One_record {digest}. Arguments stored {digest}. Arguments named {digest}.

(** What the host reads from the records. *)
Definition roots_of {digest : Type} (records : list (record digest)) : list digest :=
  flat_map named (filter stored records).

Section Sweep.
Context {digest marked file : Type}.
(** A set of digests. *)
Variable none : marked.
Variable has : digest -> marked -> bool.
Variable add : digest -> marked -> marked.
Variable digest_of : file -> digest.
(** The file was written long enough ago. *)
Variable quiet : file -> bool.
(** What the stored files of a digest name. *)
Variable names : digest -> list digest.

(** Marks what is in [todo], and gathers what the newly marked ones name. *)
Fixpoint mark (todo found : list digest) (known : marked) : list digest * marked :=
  match todo with
  | [] => (found, known)
  | one :: rest =>
    if has one known then mark rest found known
    else mark rest (rev_append (names one) found) (add one known)
  end.

Fixpoint follow (rounds : nat) (todo : list digest) (known : marked) : marked :=
  match rounds with
  | 0 => known
  | S fewer =>
    match todo with
    | [] => known
    | _ :: _ => let (found, after) := mark todo [] known in follow fewer found after
    end
  end.

(** A round that finds something marked a file of the store that was not marked before,
    so one round more than there are files is enough. *)
Definition reached (store : list file) (roots : list digest) : marked :=
  follow (S (length store)) roots none.

Definition judge (known : marked) (one : file) : verdict :=
  if has (digest_of one) known then Named else if quiet one then Forgotten else Just_written.

Definition verdicts (store : list file) (roots : list digest) : list (file * verdict) :=
  let known := reached store roots in map (fun one => (one, judge known one)) store.

(** Whoever starts at the roots and opens every file that is named comes to these. *)
Inductive leads_to (roots : list digest) : digest -> Prop :=
  | a_record_names_it : forall one, In one roots -> leads_to roots one
  | a_file_on_the_way_names_it :
      forall via one, leads_to roots via -> In one (names via) -> leads_to roots one.

Variable store : list file.
Hypothesis nothing_is_marked_at_first : forall one, has one none = false.
Hypothesis a_mark_is_for_one_digest :
  forall one other known, has one (add other known) = true <-> one = other \/ has one known = true.
Hypothesis only_a_stored_file_names :
  forall one other, In other (names one) -> In one (map digest_of store).

Lemma mark_says :
  forall todo found known next after,
    mark todo found known = (next, after) ->
    (forall one, has one after = true <-> has one known = true \/ In one todo)
    /\ (forall other, In other next <->
          In other found \/ exists one, In one todo /\ has one known = false /\ In other (names one)).
Proof.
  intros todo. induction todo as [|first rest IH]; intros found known next after H; cbn [mark] in H.
  - injection H as <- <-. split.
    + intros one. split; [intros M; left; exact M | intros [M | []]; exact M].
    + intros other. split; [intros I; left; exact I | intros [I | (one & [] & _)]; exact I].
  - destruct (has first known) eqn:Seen; destruct (IH _ _ _ _ H) as (A & B); split.
    + intros one. rewrite A. cbn [In]. split.
      * intros [M | I]; [left; exact M | right; right; exact I].
      * intros [M | [<- | I]]; [left; exact M | left; exact Seen | right; exact I].
    + intros other. rewrite B. split.
      * intros [I | (one & I & New & N)]; [left; exact I|]. right. exists one.
        split; [right; exact I | split; [exact New | exact N]].
      * intros [I | (one & [<- | I] & New & N)]; [left; exact I | congruence|]. right. exists one.
        split; [exact I | split; [exact New | exact N]].
    + intros one. rewrite A, a_mark_is_for_one_digest. cbn [In]. split.
      * intros [[-> | M] | I]; [right; left; reflexivity | left; exact M | right; right; exact I].
      * intros [M | [<- | I]]; [left; right; exact M | left; left; reflexivity | right; exact I].
    + intros other. rewrite B, rev_append_rev, in_app_iff, <- in_rev. split.
      * intros [[N | I] | (one & I & New & N)].
        -- right. exists first. split; [left; reflexivity | split; [exact Seen | exact N]].
        -- left. exact I.
        -- right. exists one. split; [right; exact I|]. split; [|exact N].
           destruct (has one known) eqn:Old; [|reflexivity].
           rewrite (proj2 (a_mark_is_for_one_digest one first known) (or_intror Old)) in New.
           discriminate New.
      * intros [I | (one & [<- | I] & New & N)]; [left; right; exact I | left; left; exact N|].
        destruct (has one (add first known)) eqn:Now.
        -- apply a_mark_is_for_one_digest in Now. destruct Now as [-> | Old]; [left; left; exact N | congruence].
        -- right. exists one. split; [exact I | split; [exact Now | exact N]].
Qed.

Lemma fewer_left :
  forall (before after : file -> bool) files,
    (forall one, after one = true -> before one = true) ->
    length (filter after files) <= length (filter before files)
    /\ forall one, In one files -> before one = true -> after one = false ->
         length (filter after files) < length (filter before files).
Proof.
  intros before after files Less. induction files as [|first rest (Fewer & Strictly)]; cbn [filter].
  - split; [lia | intros one []].
  - split.
    + destruct (after first) eqn:A; [rewrite (Less first A); cbn [length]; lia|].
      destruct (before first); cbn [length]; lia.
    + intros one [<- | I] B A.
      * rewrite A, B. cbn [length]. lia.
      * pose proof (Strictly one I B A) as L.
        destruct (after first) eqn:F; [rewrite (Less first F); cbn [length]; lia|].
        destruct (before first); cbn [length]; lia.
Qed.

Definition unmarked (known : marked) : nat :=
  length (filter (fun one => negb (has (digest_of one) known)) store).

Lemma marks_only_what_is_led_to :
  forall roots rounds todo known,
    (forall one, has one known = true -> leads_to roots one) ->
    (forall one, In one todo -> leads_to roots one) ->
    forall one, has one (follow rounds todo known) = true -> leads_to roots one.
Proof.
  intros roots rounds. induction rounds as [|fewer IH]; intros todo known Known Todo one M; [exact (Known one M)|].
  cbn [follow] in M. destruct todo as [|first rest]; [exact (Known one M)|].
  destruct (mark (first :: rest) [] known) as (found, after) eqn:E.
  destruct (mark_says _ _ _ _ _ E) as (A & B). apply (IH found after); [| |exact M].
  - intros other O. apply A in O. destruct O as [O | O]; [exact (Known other O) | exact (Todo other O)].
  - intros other O. apply B in O. destruct O as [[] | (via & I & _ & N)].
    exact (a_file_on_the_way_names_it roots via other (Todo via I) N).
Qed.

Lemma misses_nothing :
  forall rounds todo known,
    (forall one other, has one known = true -> In other (names one) -> has other known = true \/ In other todo) ->
    unmarked known < rounds \/ todo = [] ->
    (forall one, has one known = true \/ In one todo -> has one (follow rounds todo known) = true)
    /\ (forall one other, has one (follow rounds todo known) = true -> In other (names one) ->
          has other (follow rounds todo known) = true).
Proof.
  assert (Done : forall known,
            (forall one other, has one known = true -> In other (names one) -> has other known = true \/ In other []) ->
            (forall one, has one known = true \/ In one [] -> has one known = true)
            /\ (forall one other, has one known = true -> In other (names one) -> has other known = true)).
  { intros known Closed. split; [intros one [M | []]; exact M|].
    intros one other M N. destruct (Closed one other M N) as [O | []]. exact O. }
  intros rounds. induction rounds as [|fewer IH]; intros todo known Closed Enough.
  - destruct Enough as [Enough | ->]; [lia | exact (Done known Closed)].
  - cbn [follow]. destruct todo as [|first rest]; [exact (Done known Closed)|].
    destruct (mark (first :: rest) [] known) as (found, after) eqn:E.
    destruct (mark_says _ _ _ _ _ E) as (A & B). destruct (IH found after) as (Grows & Closes).
    + intros one other M N. destruct (has one known) eqn:Old.
      * left. apply A. exact (Closed one other Old N).
      * right. apply B. right. exists one. apply A in M. destruct M as [M | M]; [congruence|].
        split; [exact M | split; [exact Old | exact N]].
    + destruct found as [|other more]; [right; reflexivity|]. left.
      destruct (proj1 (B other) (or_introl eq_refl)) as [[] | (via & I & New & N)].
      apply only_a_stored_file_names in N. apply in_map_iff in N. destruct N as (one & <- & S).
      destruct Enough as [Enough | Enough]; [|discriminate Enough].
      assert (Stay : forall any, negb (has (digest_of any) after) = true -> negb (has (digest_of any) known) = true).
      { intros any. destruct (has (digest_of any) known) eqn:Old; [|reflexivity].
        rewrite (proj2 (A (digest_of any)) (or_introl Old)). intros F. exact F. }
      assert (Less : unmarked after < unmarked known).
      { apply (proj2 (fewer_left _ _ store Stay) one S).
        - rewrite New. reflexivity.
        - rewrite (proj2 (A (digest_of one)) (or_intror I)). reflexivity. }
      lia.
    + split; [|exact Closes]. intros one M. apply Grows. left. apply A. exact M.
Qed.

Lemma reached_is_what_the_roots_lead_to :
  forall roots one, has one (reached store roots) = true <-> leads_to roots one.
Proof.
  intros roots one. unfold reached. split.
  - apply marks_only_what_is_led_to.
    + intros other M. rewrite nothing_is_marked_at_first in M. discriminate M.
    + intros other I. exact (a_record_names_it roots other I).
  - destruct (misses_nothing (S (length store)) roots none) as (Marks & Closes).
    + intros a b M. rewrite nothing_is_marked_at_first in M. discriminate M.
    + left. unfold unmarked. pose proof (filter_length_le (fun one => negb (has (digest_of one) none)) store). lia.
    + intros L. induction L as [one I | via one _ IH N]; [apply Marks; right; exact I | exact (Closes via one IH N)].
Qed.

Lemma what_goes :
  forall roots one,
    In (one, Forgotten) (verdicts store roots)
    <-> In one store /\ quiet one = true /\ ~ leads_to roots (digest_of one).
Proof.
  intros roots one. unfold verdicts. rewrite in_map_iff. unfold judge. split.
  - intros (other & E & I). injection E as -> J.
    destruct (has (digest_of one) (reached store roots)) eqn:H; [discriminate J|].
    destruct (quiet one); [|discriminate J]. split; [exact I | split; [reflexivity|]].
    intros L. apply reached_is_what_the_roots_lead_to in L. congruence.
  - intros (I & Q & N). exists one. split; [|exact I].
    destruct (has (digest_of one) (reached store roots)) eqn:H; [|rewrite Q; reflexivity].
    destruct N. apply reached_is_what_the_roots_lead_to. exact H.
Qed.

(** Evidence that a stored record leads to is never deleted, also when only another
    file on the way names it. *)
Theorem what_a_stored_record_leads_to_stays :
  forall records by_it one,
    In by_it records -> stored by_it = true -> leads_to (named by_it) (digest_of one) ->
    ~ In (one, Forgotten) (verdicts store (roots_of records)).
Proof.
  intros records by_it one I K L G. apply what_goes in G. destruct G as (_ & _ & N). apply N. clear N.
  induction L as [d D | via d _ IH N]; [|exact (a_file_on_the_way_names_it _ via d IH N)].
  apply a_record_names_it. unfold roots_of. apply in_flat_map. exists by_it.
  split; [apply filter_In; split; [exact I | exact K] | exact D].
Qed.

(** Evidence that is old enough goes once every record that led to it is deleted. *)
Theorem what_only_deleted_records_led_to_goes :
  forall records one,
    In one store -> quiet one = true ->
    (forall by_it, In by_it records -> leads_to (named by_it) (digest_of one) -> stored by_it = false) ->
    In (one, Forgotten) (verdicts store (roots_of records)).
Proof.
  intros records one I Q Deleted. apply what_goes. split; [exact I | split; [exact Q|]]. intros L.
  assert (Stored : exists by_it, In by_it records /\ stored by_it = true /\ leads_to (named by_it) (digest_of one)).
  { clear Deleted. induction L as [d D | via d _ (by_it & J & K & M) N].
    - unfold roots_of in D. apply in_flat_map in D. destruct D as (by_it & F & D). apply filter_In in F.
      exists by_it. split; [exact (proj1 F) | split; [exact (proj2 F) | exact (a_record_names_it _ d D)]].
    - exists by_it. split; [exact J | split; [exact K | exact (a_file_on_the_way_names_it _ via d M N)]]. }
  destruct Stored as (by_it & J & K & M). rewrite (Deleted by_it J M) in K. discriminate K.
Qed.

End Sweep.

(** ---- One store, by hand ---- *)

(** Digests are numbers here, a set of them is a list, and a file is its digest and
    whether it is old enough. *)
Definition held (one : nat) (known : list nat) : bool := existsb (Nat.eqb one) known.

Definition small_store : list (nat * bool) := [(1, true); (2, true); (3, true); (4, true); (5, false)].

(** The bundle 1 names the picture 2. *)
Definition small_names (one : nat) : list nat := match one with 1 => [2] | _ => [] end.

(** A stored record names the bundle 1. A deleted one named the sound 3. *)
Definition small_records : list (record nat) := [One_record true [1]; One_record false [3]].

Definition small_verdicts : list (nat * bool * verdict) :=
  verdicts [] held cons fst snd small_names small_store (roots_of small_records).

Example the_picture_of_a_bundle_stays_and_the_sound_goes :
  small_verdicts
  = [((1, true), Named); ((2, true), Named); ((3, true), Forgotten); ((4, true), Forgotten); ((5, false), Just_written)].
Proof. reflexivity. Qed.

(** Looking only at what the records name themselves deletes the picture 2, and the
    bundle that is still needed has a hole. *)
Example the_records_alone_do_not_say_what_is_needed :
  judge held fst snd (roots_of small_records) (2, true) = Forgotten.
Proof. reflexivity. Qed.

Example this_store_meets_what_the_laws_ask_for :
  ~ In ((2, true), Forgotten) small_verdicts /\ In ((3, true), Forgotten) small_verdicts.
Proof.
  assert (First : forall one, held one [] = false) by reflexivity.
  assert (One : forall one other known, held one (other :: known) = true <-> one = other \/ held one known = true).
  { intros one other known. unfold held. cbn [existsb]. rewrite orb_true_iff, Nat.eqb_eq. reflexivity. }
  assert (Stored : forall one other, In other (small_names one) -> In one (map fst small_store)).
  { intros [|[|one]] other I; [destruct I | left; reflexivity | destruct I]. }
  split.
  - apply (what_a_stored_record_leads_to_stays [] held cons fst snd small_names small_store First One Stored
             small_records (One_record true [1]) (2, true)); [left; reflexivity | reflexivity|].
    apply (a_file_on_the_way_names_it small_names [1] 1 2); [apply a_record_names_it|]; left; reflexivity.
  - apply (what_only_deleted_records_led_to_goes [] held cons fst snd small_names small_store First One Stored).
    + right. right. left. reflexivity.
    + reflexivity.
    + assert (Two : forall one, leads_to small_names [1] one -> one = 1 \/ one = 2).
      { intros one L. induction L as [one [<- | []] | via one _ [-> | ->] N].
        - left. reflexivity.
        - destruct N as [<- | []]. right. reflexivity.
        - destruct N. }
      intros by_it [<- | [<- | []]] L; [|reflexivity]. destruct (Two 3 L) as [E | E]; discriminate E.
Qed.
