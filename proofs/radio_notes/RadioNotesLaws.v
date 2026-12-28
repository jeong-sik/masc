(** When a radio presenter can rely on a song card. Cache misses,
    explicit empty answers and unreadable records are different facts. *)

From Stdlib Require Import Bool Arith.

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
Proof. intros [] [] []; cbn; intuition discriminate. Qed.

(** A transient service failure has a retry time. An answer stays
    current only up to the earliest expiry of its dependencies. A
    malformed answer is not requested again while it stays on the list. *)
Inductive pause :=
| Retry (due_at : nat)
| Cached (expires : nat)
| Invalid.

Definition due (now : nat) (prior : option pause) :=
  match prior with
  | None => true
  | Some (Retry at_time) | Some (Cached at_time) => at_time <=? now
  | Some Invalid => false
  end.

Definition progress (listed : bool) (now : nat) (prior : option pause) :=
  if listed then
    if due now prior then Waiting else
    match prior with Some (Retry _) => Waiting | _ => Settled end
  else Unlisted.

Theorem a_failed_request_waits_until_its_retry :
  forall now retry, due now (Some (Retry retry)) = true <-> retry <= now.
Proof. intros. unfold due. apply Nat.leb_le. Qed.

Theorem an_expired_answer_can_be_requested_again :
  forall now expiry, expiry <= now ->
    due now (Some (Cached expiry)) = true /\
    progress true now (Some (Cached expiry)) = Waiting.
Proof. intros. unfold progress, due. apply Nat.leb_le in H. rewrite H. auto. Qed.

Theorem an_unlisted_song_never_promises_another_lookup :
  forall now prior, progress false now prior = Unlisted.
Proof. reflexivity. Qed.

Theorem a_delayed_retry_is_still_pending :
  forall now retry, progress true now (Some (Retry retry)) = Waiting.
Proof. intros. unfold progress. destruct (due now (Some (Retry retry))); reflexivity. Qed.

Theorem a_malformed_answer_does_not_spin :
  forall now, due now (Some Invalid) = false /\ progress true now (Some Invalid) = Settled.
Proof. intros. split; reflexivity. Qed.

(** [finished] is read after the service call. A reply that expired
    during that call is already stale and takes the retry path. *)
Definition settle (finished retry_at : nat) (expiry : option nat) :=
  match expiry with
  | Some deadline =>
    if deadline <=? finished then Retry retry_at else Cached deadline
  | None => Retry retry_at
  end.

Theorem a_stale_reply_waits_for_the_next_attempt :
  forall finished retry_at deadline, deadline <= finished ->
    settle finished retry_at (Some deadline) = Retry retry_at.
Proof.
  intros. unfold settle. apply Nat.leb_le in H. rewrite H. reflexivity.
Qed.

Theorem no_immediate_retry_after_a_slow_request :
  forall finished retry_at expiry, finished < retry_at ->
    due finished (Some (settle finished retry_at expiry)) = false.
Proof.
  intros finished retry_at [deadline|] Later; unfold settle, due.
  - destruct (deadline <=? finished) eqn:Expired.
    + apply Nat.leb_gt. exact Later.
    + exact Expired.
  - apply Nat.leb_gt. exact Later.
Qed.

(** A cover, the work and the performer are separate answers.
    Keep whichever answers arrived. One temporary failure must
    not disappear behind a malformed or already collected answer. *)
Inductive finding (A : Type) :=
| Collected
| Deferred (why : A)
| Malformed (why : A).
Arguments Collected {A}.
Arguments Deferred {A} _.
Arguments Malformed {A} _.

Definition together {A : Type} (first next : finding A) :=
  match first with
  | Collected => next
  | Deferred _ => first
  | Malformed why =>
    match next with
    | Collected => first
    | Deferred _ => next
    | Malformed _ => Malformed why
    end
  end.

Theorem all_sources_must_have_answered :
  forall A (a b : finding A),
    together a b = Collected <-> a = Collected /\ b = Collected.
Proof. intros A [] []; simpl; intuition discriminate. Qed.

Definition deferred {A : Type} (answer : finding A) :=
  match answer with Deferred _ => true | Collected | Malformed _ => false end.

Theorem a_service_outage_survives_other_replies :
  forall A (a b : finding A),
    deferred (together a b) = deferred a || deferred b.
Proof. intros A [] []; reflexivity. Qed.

Theorem grouping_lookups_does_not_change_the_result :
  forall A (a b c : finding A),
    together (together a b) c = together a (together b c).
Proof. intros A [] [] []; reflexivity. Qed.
