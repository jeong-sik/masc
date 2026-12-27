(** The news desk of a radio station: when it asks the publishers, whom it
    tells about what is new, and which alert still goes when its turn comes.

    What an article is and which of its copies counts is in
    [proofs/radio_news]. Reading the settings and the records, and calling
    anybody, is the caller's. *)

From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

(** ---- When the publishers are asked ---- *)

(** [changed]: since the last round the channels take other feeds, the station
    started or stopped, or somebody else presents or edits. *)
Definition asks (changed : bool) (due now : nat) : bool :=
  changed || (due <=? now).

(** How long the desk rests between two looks. *)
Definition rest (shortest longest due now : nat) : nat :=
  Nat.max shortest (Nat.min longest (due - now)).

Theorem the_publishers_have_their_rest :
  forall interval asked now,
  now < asked + interval -> asks false (asked + interval) now = false.
Proof.
  intros interval asked now Hnow. unfold asks. cbn [orb].
  apply Nat.leb_gt. exact Hnow.
Qed.

Theorem a_change_is_seen_soon :
  forall shortest longest due now,
  shortest <= longest -> rest shortest longest due now <= longest.
Proof.
  intros shortest longest due now Hle. unfold rest. lia.
Qed.

Theorem no_round_is_missed :
  forall shortest longest due now,
  now + shortest <= due -> now + rest shortest longest due now <= due.
Proof.
  intros shortest longest due now Hle. unfold rest. lia.
Qed.

(** ---- Whom the desk tells ---- *)

Inductive call (item : Type) :=
| Present (items : list item)  (* whoever presents the channel *)
| Review (items : list item)   (* the news editor *)
| Silent.                      (* the news editor: a feed does not answer *)

Arguments Present {item} _.
Arguments Review {item} _.
Arguments Silent {item}.

Definition presenter_hears {item : Type} (fresh : list item)
  : list (call item) :=
  match fresh with
  | [] => []
  | _ :: _ => [Present fresh]
  end.

Definition desk_reviews {item : Type} (items : list item) : list (call item) :=
  match items with
  | [] => []
  | _ :: _ => [Review items]
  end.

(** [desk] says whether the editor is new here. There may be none. [waiting] is
    all that nobody has decided yet. [silent]: a feed did not answer. *)
Definition desk_hears {item : Type} (desk : option bool)
  (waiting fresh : list item) (silent : bool) : list (call item) :=
  match desk with
  | Some is_new =>
    desk_reviews (if is_new then waiting else fresh)
    ++ (if silent then [Silent] else [])
  | None => []
  end.

Definition tells {item : Type} (desk : option bool)
  (waiting fresh : list item) (silent : bool) : list (call item) :=
  presenter_hears fresh ++ desk_hears desk waiting fresh silent.

Lemma what_a_presenter_hears :
  forall (item : Type) (fresh : list item) c,
  In c (presenter_hears fresh) -> c = Present fresh /\ fresh <> [].
Proof.
  intros item fresh c Hin. unfold presenter_hears in Hin.
  destruct fresh as [| one others]; [destruct Hin |].
  destruct Hin as [He | []].
  split; [symmetry; exact He | discriminate].
Qed.

Lemma what_a_desk_reviews :
  forall (item : Type) (items : list item) c,
  In c (desk_reviews items) -> c = Review items /\ items <> [].
Proof.
  intros item items c Hin. unfold desk_reviews in Hin.
  destruct items as [| one others]; [destruct Hin |].
  destruct Hin as [He | []].
  split; [symmetry; exact He | discriminate].
Qed.

Lemma what_a_desk_hears :
  forall (item : Type) desk (waiting fresh : list item) silent c,
  In c (desk_hears desk waiting fresh silent) ->
  (c = Silent /\ silent = true) \/
  (exists is_new, desk = Some is_new /\
     (if is_new then waiting else fresh) <> [] /\
     c = Review (if is_new then waiting else fresh)).
Proof.
  intros item desk waiting fresh silent c Hin. unfold desk_hears in Hin.
  destruct desk as [is_new |]; [| destruct Hin].
  apply in_app_or in Hin. destruct Hin as [Hin | Hin].
  - right. exists is_new. apply what_a_desk_reviews in Hin.
    destruct Hin as [He Hne].
    split; [reflexivity |]. split; [exact Hne | exact He].
  - left. destruct silent; [| destruct Hin].
    destruct Hin as [He | []].
    split; [symmetry; exact He | reflexivity].
Qed.

Theorem nobody_is_called_for_nothing :
  forall (item : Type) desk (waiting fresh : list item) silent,
  ~ In (Present []) (tells desk waiting fresh silent) /\
  ~ In (Review []) (tells desk waiting fresh silent).
Proof.
  intros item desk waiting fresh silent. unfold tells.
  split; intros Hin; apply in_app_or in Hin; destruct Hin as [Hin | Hin].
  - apply what_a_presenter_hears in Hin. destruct Hin as [He Hne].
    injection He as Hsame. exact (Hne (eq_sym Hsame)).
  - apply what_a_desk_hears in Hin.
    destruct Hin as [[He _] | [is_new [_ [_ He]]]]; discriminate He.
  - apply what_a_presenter_hears in Hin. destruct Hin as [He _].
    discriminate He.
  - apply what_a_desk_hears in Hin.
    destruct Hin as [[He _] | [is_new [_ [Hne He]]]]; [discriminate He |].
    injection He as Hsame. exact (Hne (eq_sym Hsame)).
Qed.

(** An editor who takes over does not miss what came for somebody else. *)
Theorem a_new_editor_gets_everything_that_waits :
  forall (item : Type) (waiting fresh : list item) silent,
  waiting <> [] ->
  In (Review waiting) (tells (Some true) waiting fresh silent).
Proof.
  intros item waiting fresh silent Hne. unfold tells.
  apply in_or_app. right. unfold desk_hears.
  apply in_or_app. left. unfold desk_reviews.
  destruct waiting as [| one others].
  - exfalso. apply Hne. reflexivity.
  - left. reflexivity.
Qed.

Theorem the_same_editor_gets_only_what_is_new :
  forall (item : Type) (waiting fresh items : list item) silent,
  In (Review items) (tells (Some false) waiting fresh silent) ->
  items = fresh.
Proof.
  intros item waiting fresh items silent Hin. unfold tells in Hin.
  apply in_app_or in Hin. destruct Hin as [Hin | Hin].
  - apply what_a_presenter_hears in Hin. destruct Hin as [He _].
    discriminate He.
  - apply what_a_desk_hears in Hin.
    destruct Hin as [[He _] | [is_new [Hd [_ He]]]]; [discriminate He |].
    injection Hd as Hnew. subst is_new.
    injection He as Hsame. exact Hsame.
Qed.

(** ---- An alert whose turn has come ---- *)

Inductive standing :=
| Needs_owner
| Waits
| Goes
| Over
| Passes_on.  (* somebody else has the channel now, and is told instead *)

(** For whoever presents. [readable]: the settings of the feeds. [enabled]: the
    channel. [undecided]: some of its news is. [anybody] presents, and
    [theirs]: the presenter whom the alert was made for, in the same programme
    and with the same output. *)
Definition for_presenter (readable enabled undecided anybody theirs : bool)
  : standing :=
  if readable
  then if enabled && undecided
       then if anybody then if theirs then Goes else Passes_on else Waits
       else Over
  else Waits.

Inductive matter :=
| News (undecided : bool)
| Silence (today : bool) (checked : option bool).
    (* since the start, a feed did not answer in the last round *)

Definition still_so (m : matter) : bool :=
  match m with
  | News undecided => undecided
  | Silence today _ => today
  end.

(** A feed is called silent only by a round of this station since its start. *)
Definition as_it_is_now (m : matter) : standing :=
  match m with
  | News _ => Goes
  | Silence _ checked =>
    match checked with
    | Some silent => if silent then Goes else Over
    | None => Waits
    end
  end.

(** What nobody has decided yet is for whoever edits now. *)
Definition for_another (m : matter) : standing :=
  match m with
  | News _ => Passes_on
  | Silence _ _ => Over
  end.

(** For the news editor. [readable]: the settings of the feeds and of the
    station. [theirs]: the one it was made for still edits this channel, with
    the same output. [taken]: the channel takes feeds. *)
Definition for_editor (theirs readable taken : bool) (m : matter) : standing :=
  if still_so m
  then if theirs
       then if readable
            then if taken then as_it_is_now m else for_another m
            else Waits
       else for_another m
  else Over.

(** The same signal kind carries several desks' letters. Only the news
    desk's own letters have a channel and delivery decision here. *)
Inductive assignment :=
| Elsewhere
| Damaged
| Closed_channel
| Microphone (readable enabled undecided anybody theirs : bool)
| News_desk (theirs readable taken : bool) (m : matter).

Definition standing_of (playing : bool) (a : assignment) : standing :=
  match a with
  | Elsewhere => Needs_owner
  | Damaged => Waits
  | Closed_channel => Over
  | Microphone readable enabled undecided anybody theirs =>
      if playing then for_presenter readable enabled undecided anybody theirs else Over
  | News_desk theirs readable taken m =>
      if playing then for_editor theirs readable taken m else Over
  end.

Theorem another_desk_keeps_its_letters :
  forall playing, standing_of playing Elsewhere = Needs_owner.
Proof. reflexivity. Qed.

Theorem no_editorial_alert_for_a_closed_channel :
  forall playing, standing_of playing Closed_channel = Over.
Proof. reflexivity. Qed.

Theorem no_alert_is_sent_off_air :
  forall a, standing_of false a <> Goes.
Proof. intros a. destruct a; discriminate. Qed.

Theorem a_damaged_alert_waits :
  forall playing, standing_of playing Damaged = Waits.
Proof. reflexivity. Qed.

Theorem an_alert_goes_to_whoever_presents :
  forall readable enabled undecided anybody theirs,
  for_presenter readable enabled undecided anybody theirs = Goes ->
  readable = true /\ enabled = true /\ undecided = true /\
  anybody = true /\ theirs = true.
Proof.
  intros readable enabled undecided anybody theirs.
  destruct readable, enabled, undecided, anybody, theirs; cbn; intros Hgoes;
    try discriminate Hgoes; repeat split.
Qed.

Theorem open_news_is_not_dropped :
  forall readable anybody theirs taken,
  for_presenter readable true true anybody theirs <> Over /\
  for_editor theirs readable taken (News true) <> Over.
Proof.
  intros readable anybody theirs taken.
  destruct readable, anybody, theirs, taken; cbn; split; discriminate.
Qed.

Theorem what_an_editor_hears_still_holds :
  forall theirs readable taken m,
  for_editor theirs readable taken m = Goes ->
  theirs = true /\ readable = true /\ taken = true /\
  (m = News true \/ m = Silence true (Some true)).
Proof.
  intros theirs readable taken m.
  destruct m as [undecided | today checked].
  - destruct theirs, readable, taken, undecided; cbn; intros Hgoes;
      try discriminate Hgoes.
    split; [reflexivity |]. split; [reflexivity |]. split; [reflexivity |].
    left. reflexivity.
  - destruct checked as [silent |].
    + destruct theirs, readable, taken, today, silent; cbn; intros Hgoes;
        try discriminate Hgoes.
      split; [reflexivity |]. split; [reflexivity |].
      split; [reflexivity |]. right. reflexivity.
    + destruct theirs, readable, taken, today; cbn; intros Hgoes;
        discriminate Hgoes.
Qed.

(** A mistake in the settings, or a restart, does not end an alert. *)
Theorem nobody_is_forgotten_meanwhile :
  forall enabled undecided anybody theirs taken,
  for_presenter false enabled undecided anybody theirs = Waits /\
  for_editor true false taken (News true) = Waits /\
  for_editor true true true (Silence true None) = Waits.
Proof.
  intros enabled undecided anybody theirs taken.
  split; [reflexivity |]. split; reflexivity.
Qed.

(** ---- Reading the page of an article ---- *)

(** A page that somebody asked for. Everybody gets the same answer until
    [lk_until], also when there was none. *)
Record lookup (job : Type) := {
  lk_job : job;
  lk_until : nat;
  lk_over : bool
}.

Arguments lk_job {job} _.
Arguments lk_until {job} _.
Arguments lk_over {job} _.
Arguments Build_lookup {job} _ _ _.

Inductive look (job : Type) :=
| Has (one : lookup job)
| Starts
| Busy.  (* so many pages are being read that this one has to wait *)

Arguments Has {job} _.
Arguments Starts {job}.
Arguments Busy {job}.

(** A page is read again in the next round, and no longer than it is news. *)
Definition read_again (expires interval now : nat) : nat :=
  Nat.min expires (now + interval).

Definition kept {job : Type} (now : nat) (pages : list (lookup job))
  : list (lookup job) :=
  filter (fun page => now <? lk_until page) pages.

Definition running {job : Type} (pages : list (lookup job)) : nat :=
  length (filter (fun page => negb (lk_over page)) pages).

Definition looks {job : Type} (is_it : job -> bool) (most : nat)
  (pages : list (lookup job)) : look job :=
  match find (fun page => is_it (lk_job page)) pages with
  | Some page => Has page
  | None => if running pages <? most then Starts else Busy
  end.

Theorem an_answer_is_given_in_time :
  forall (job : Type) (is_it : job -> bool) most now pages page,
  looks is_it most (kept now pages) = Has page ->
  In page pages /\ now < lk_until page /\ is_it (lk_job page) = true.
Proof.
  intros job is_it most now pages page. unfold looks.
  destruct (find (fun p => is_it (lk_job p)) (kept now pages))
    as [found |] eqn:Ef.
  - intros Hhas. injection Hhas as Hsame. subst found.
    apply find_some in Ef. destruct Ef as [Hin Hit].
    unfold kept in Hin. apply filter_In in Hin. destruct Hin as [Hin Hl].
    cbv beta in Hl. apply Nat.ltb_lt in Hl.
    split; [exact Hin |]. split; [exact Hl | exact Hit].
  - destruct (running (kept now pages) <? most); intros Hhas;
      discriminate Hhas.
Qed.

Theorem a_page_is_read_once :
  forall (job : Type) (is_it : job -> bool) most now pages page,
  In page pages -> now < lk_until page -> is_it (lk_job page) = true ->
  exists same, looks is_it most (kept now pages) = Has same.
Proof.
  intros job is_it most now pages page Hin Hl Hit. unfold looks.
  destruct (find (fun p => is_it (lk_job p)) (kept now pages))
    as [found |] eqn:Ef.
  - exists found. reflexivity.
  - exfalso.
    assert (In page (kept now pages)) as Hkept.
    { unfold kept. apply filter_In. split; [exact Hin |].
      apply Nat.ltb_lt. exact Hl. }
    pose proof (find_none _ _ Ef page Hkept) as Hnot. cbv beta in Hnot.
    rewrite Hit in Hnot. discriminate Hnot.
Qed.

Theorem only_so_many_pages_are_read_at_once :
  forall (job : Type) (is_it : job -> bool) most (pages : list (lookup job)),
  looks is_it most pages = Starts -> running pages < most.
Proof.
  intros job is_it most pages. unfold looks.
  destruct (find (fun p => is_it (lk_job p)) pages) as [found |].
  - intros Hstarts. discriminate Hstarts.
  - destruct (running pages <? most) eqn:Er; intros Hstarts.
    + apply Nat.ltb_lt. exact Er.
    + discriminate Hstarts.
Qed.

Theorem a_page_is_read_again_in_time :
  forall expires interval now,
  now < expires -> 0 < interval ->
  now < read_again expires interval now /\
  read_again expires interval now <= expires /\
  read_again expires interval now <= now + interval.
Proof.
  intros expires interval now Hnews Hrest. unfold read_again. lia.
Qed.

(** The authenticated operator has no Keeper name. A participant may
    be both the current presenter and a member of the newsroom. Only
    the latter role sees the editor's line. *)
Inductive reader := Counts_only | Booth | Editorial.

Definition readership (operator current member presenting : bool) : reader :=
  if operator || (current && member) then Editorial
  else if current && presenting then Booth else Counts_only.

Definition may_check (who : reader) (current enabled readable : bool) : bool :=
  match who with
  | Counts_only => false
  | Booth | Editorial => current && enabled && readable
  end.

(** [recommended] in the news suite already checks the editor and
    recommendation window. The source is the live credit after resolving
    cross-posts. A script can reserve that edition before the next read. *)
Definition display_until (same free : bool) (stop expires : nat) : option nat :=
  if same && free then Some (Nat.min stop expires) else None.

Theorem only_the_desk_gets_the_editor :
  forall operator current member presenting,
    readership operator current member presenting = Editorial <->
    operator = true \/ (current = true /\ member = true).
Proof. destruct operator, current, member, presenting; cbn; intuition discriminate. Qed.

Theorem a_listener_does_not_get_sources :
  forall current, readership false current false false = Counts_only.
Proof. destruct current; reflexivity. Qed.

Theorem a_presenter_does_not_inherit_the_desk :
  readership false true false true = Booth.
Proof. reflexivity. Qed.

Theorem stale_membership_does_not_open_a_feed :
  forall member presenting,
    readership false false member presenting = Counts_only.
Proof. reflexivity. Qed.

Theorem checking_needs_both_permission_and_an_active_feed_selection :
  forall who current enabled readable,
    may_check who current enabled readable = true <->
    who <> Counts_only /\ current = true /\ enabled = true /\ readable = true.
Proof.
  destruct who, current, enabled, readable; cbn; intuition discriminate.
Qed.

Theorem a_changed_or_reserved_edition_has_no_recommendation :
  forall same free stop expires,
    display_until same free stop expires = None <->
    same = false \/ free = false.
Proof. destruct same, free; cbn; intuition discriminate. Qed.

Theorem a_recommendation_ends_with_the_first_deadline :
  forall stop expires cutoff,
    display_until true true stop expires = Some cutoff ->
    cutoff <= stop /\ cutoff <= expires /\ (cutoff = stop \/ cutoff = expires).
Proof.
  intros stop expires cutoff H.
  change (Some (Nat.min stop expires) = Some cutoff) in H.
  destruct (stop <=? expires) eqn:E.
  - apply Nat.leb_le in E. rewrite Nat.min_l in H by exact E. inversion H. lia.
  - apply Nat.leb_gt in E. rewrite Nat.min_r in H by lia. inversion H. lia.
Qed.
