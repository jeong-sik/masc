(** When a radio presenter can rely on a song card. Cache misses,
    explicit empty answers and unreadable records are different facts. *)

From Stdlib Require Import Bool.

Inductive activity := Unlisted | Waiting | Settled.

Inductive state :=
| No_number
| Unreadable
| Not_looked_up
| Looking_up
| No_notes
| Ready.

Definition state_of (number readable missing material : bool) (work : activity) :=
  if negb number then No_number
  else if negb readable then Unreadable
  else if missing then
    match work with
    | Unlisted => Not_looked_up
    | Waiting => Looking_up
    | Settled => Unreadable
    end
  else if material then Ready else No_notes.

Theorem ready_requires_a_complete_answer_with_material :
  forall number readable missing material work,
    state_of number readable missing material work = Ready <->
    number = true /\ readable = true /\ missing = false /\ material = true.
Proof. intros [] [] [] [] []; cbn; intuition discriminate. Qed.

Theorem no_notes_is_a_definitive_answer :
  forall number readable missing material work,
    state_of number readable missing material work = No_notes <->
    number = true /\ readable = true /\ missing = false /\ material = false.
Proof. intros [] [] [] [] []; cbn; intuition discriminate. Qed.

Theorem only_a_pending_search_can_promise_more :
  forall number readable missing material work,
    state_of number readable missing material work = Looking_up <->
    number = true /\ readable = true /\ missing = true /\ work = Waiting.
Proof. intros [] [] [] [] []; cbn; intuition discriminate. Qed.

Theorem no_number_does_not_claim_an_empty_search :
  forall readable missing material work,
    state_of false readable missing material work = No_number.
Proof. reflexivity. Qed.

(** The desk gives the song itself priority. A person asking for
    the whole card can read both articles. *)
Definition include_artist (whole song_article : bool) :=
  whole || negb song_article.

Theorem a_short_card_cannot_crowd_out_the_song :
  forall whole article, include_artist whole article = false <->
    whole = false /\ article = true.
Proof. intros [] []; cbn; intuition discriminate. Qed.

(** A recording whose catalogue entry changed after the broadcast
    must not acquire another artist's notes in the live handover. *)
Definition may_quote (same_artist same_title material : bool) :=
  same_artist && same_title && material.

Theorem a_recent_song_has_its_own_credits :
  forall artist title material,
    may_quote artist title material = true <->
    artist = true /\ title = true /\ material = true.
Proof. intros. unfold may_quote. rewrite !andb_true_iff. tauto. Qed.
