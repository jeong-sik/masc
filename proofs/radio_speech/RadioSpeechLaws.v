(** A presenter explicitly chooses who takes the next turn. Neither
    recognition of a question nor a suggested reply depends on prose. *)
From Stdlib Require Import Bool.

Inductive turn :=
| Statement
| First_question
| Follow_up
| Sign_off
| Comment
| Invalid_turn.

Definition intention (required thread invite closing prompt : bool) : turn :=
  if invite then
    if closing then Invalid_turn else if thread then Follow_up else First_question
  else if prompt then Invalid_turn
  else if closing then if thread then Sign_off else Invalid_turn
  else if thread then if required then Invalid_turn else Comment
  else Statement.

Definition suggestion (author version song scripted : bool) (choice : turn) :=
  author && version &&
    match choice with
    | Follow_up => negb song
    | Sign_off => song || scripted
    | _ => false
    end.

Definition substitution (scripted song requested : bool) :=
  scripted && song && negb requested.

Definition unintroduced (presenter needs_intro planned : bool) :=
  negb (presenter && (needs_intro || planned)).

Definition previous (song heard waiting : bool) :=
  song && heard && negb waiting.

Theorem continuing_requires_a_choice :
    intention true true false false false = Invalid_turn.
Proof. reflexivity. Qed.

Theorem a_prompt_needs_a_guest : forall required thread closing,
    intention required thread false closing true = Invalid_turn.
Proof. intros [] [] []; reflexivity. Qed.

Theorem a_solo_line_cannot_invite : forall required thread prompt,
    intention required thread true true prompt = Invalid_turn.
Proof. intros [] [] []; reflexivity. Qed.

Theorem a_new_question_names_a_guest : forall required thread invite closing prompt,
    intention required thread invite closing prompt = First_question ->
    thread = false /\ invite = true /\ closing = false.
Proof. intros [] [] [] [] []; simpl; intuition congruence. Qed.

Theorem the_choice_needs_a_versioned_presenter : forall author version song scripted choice,
    suggestion author version song scripted choice = true ->
    author = true /\ version = true.
Proof. intros [] [] [] [] []; simpl; intuition congruence. Qed.

(** A suggested solo response without a song goes through script review.
    An invitation leaves the song undecided. *)
Theorem a_versioned_response_or_invitation : forall song scripted choice,
    suggestion true true song scripted choice = true <->
    (choice = Follow_up /\ song = false) \/
    (choice = Sign_off /\ (song || scripted) = true).
Proof.
  intros song scripted choice. split.
  - destruct choice; simpl; intro accepted; try discriminate accepted.
    + left. split; [reflexivity | destruct song; [discriminate accepted | reflexivity]].
    + right. split; [reflexivity | exact accepted].
  - intros [[-> ->] | [-> allowed]]; simpl; [reflexivity | exact allowed].
Qed.

Theorem a_listener_keeps_the_chosen_recording : forall scripted song,
    substitution scripted song true = false.
Proof. intros [] []; reflexivity. Qed.

Theorem reviewed_music_requires_an_introduction : forall needs_intro,
    unintroduced true needs_intro true = false.
Proof. intros []; reflexivity. Qed.

Theorem the_previous_track_must_be_adjacent : forall song heard waiting,
    previous song heard waiting = true <->
    song = true /\ heard = true /\ waiting = false.
Proof.
  intros song heard waiting. split.
  - destruct song, heard, waiting; simpl; intro adjacent; try discriminate adjacent.
    split; [ reflexivity | split; reflexivity ].
  - intros [-> [-> ->]]. reflexivity.
Qed.
