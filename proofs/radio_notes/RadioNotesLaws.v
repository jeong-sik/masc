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

Inductive evidence :=
| Unnumbered
| Broken
| Partial (work : activity)
| Complete (material : bool).

Definition state_of (seen : evidence) :=
  match seen with
  | Unnumbered => No_number
  | Broken => Unreadable
  | Partial Unlisted => Not_looked_up
  | Partial Waiting => Looking_up
  | Partial Settled => Unreadable
  | Complete material => if material then Ready else No_notes
  end.

Theorem ready_requires_a_complete_answer_with_material :
  forall seen, state_of seen = Ready <-> seen = Complete true.
Proof. intros [| | [] | []]; cbn; intuition discriminate. Qed.

Theorem no_notes_is_a_definitive_answer :
  forall seen, state_of seen = No_notes <-> seen = Complete false.
Proof. intros [| | [] | []]; cbn; intuition discriminate. Qed.

Theorem only_a_pending_search_can_promise_more :
  forall seen, state_of seen = Looking_up <-> seen = Partial Waiting.
Proof. intros [| | [] | []]; cbn; intuition discriminate. Qed.

Theorem no_number_does_not_claim_an_empty_search :
  forall seen, state_of seen = No_number <-> seen = Unnumbered.
Proof. intros [| | [] | []]; cbn; intuition discriminate. Qed.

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
