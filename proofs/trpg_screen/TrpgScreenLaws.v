(** What a page that shows a TRPG table is told while somebody watches it.

    The page draws frames, one after each line of a campaign's log. The worker
    counts them from 1, and names the log that they are read from: another
    campaign, or a log that was replaced, has another name. The page keeps the
    frames of one log. When it hears another name it drops them and reads the
    new ones by itself. A page that comes back after a lost connection says
    which frame it had last.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 4. *)

From Stdlib Require Import Arith Bool List Lia.
Import ListNotations.

Section Watching.
Context {name reason : Type}.
Variable same_name : name -> name -> bool.
Variable same_reason : reason -> reason -> bool.

(** What the worker can read now. [listed] counts how often the list of
    campaigns changed. *)
Inductive served :=
  | Readable (log : name) (frames listed : nat)
  | Unreadable (why : reason).

Inductive message :=
  | Problem (why : reason)
  | Table (log : name) (frames listed : nat)  (** What follows is of this log. *)
  | List_changed (listed : nat)
  | Frames (first last : nat).

(** What a page was told so far. *)
Record page := Page {
  told : option name;
  told_list : nat;
  problem : option reason;  (** That it shows. *)
  shown : nat;  (** The last frame that it has. *)
  just_opened : bool }.

(** A page that says it has the frames up to [last]. *)
Definition opened (last : nat) : page := Page None 0 None last true.

(** A log that was read again is named again: the page showed a problem until
    then. *)
Definition is_named (p : page) (log : name) : bool :=
  match told p with
  | Some old => if same_name old log then match problem p with Some _ => true | None => false end else true
  | None => true
  end.

Definition head (p : page) (log : name) (frames listed : nat) : list message :=
  if is_named p log then [Table log frames listed]
  else if told_list p =? listed then [] else [List_changed listed].

(** How many frames of this log the page has, or reads by itself. *)
Definition had (p : page) (log : name) (frames : nat) : nat :=
  let least := if shown p <? frames then shown p else frames in
  match told p with
  | Some old => if same_name old log then least else frames
  | None => least
  end.

(** A page that is just opened gets the newest frame. One that follows gets
    each frame, [most] at once. *)
Definition tail (most : nat) (p : page) (has frames : nat) : list message :=
  if has <? frames then
    [Frames (if frames <=? has + (if just_opened p then 1 else most) then S has else frames) frames]
  else [].

Definition is_shown (p : page) (why : reason) : bool :=
  match problem p with Some old => same_reason old why | None => false end.

Definition follow (most : nat) (p : page) (now : served) : page * list message :=
  match now with
  | Unreadable why =>
    (Page (told p) (told_list p) (Some why) (shown p) false, if is_shown p why then [] else [Problem why])
  | Readable log frames listed =>
    (Page (Some log) listed None frames false, head p log frames listed ++ tail most p (had p log frames) frames)
  end.

(** ---- What holds ---- *)

Hypothesis same_name_is_equal : forall one other, same_name one other = true <-> one = other.
Hypothesis same_reason_is_equal : forall one other, same_reason one other = true <-> one = other.

(** Everything that a page is told while it stays open. *)
Fixpoint watched (most : nat) (p : page) (seen : list served) : page * list message :=
  match seen with
  | [] => (p, [])
  | now :: rest =>
    let (q, first) := follow most p now in
    let (r, more) := watched most q rest in
    (r, first ++ more)
  end.

Definition hears (known : option name) (one : message) : option name :=
  match one with
  | Table log _ _ => Some log
  | Problem _ => known
  | List_changed _ => known
  | Frames _ _ => known
  end.

Lemma one_step : forall most p now,
  fold_left hears (snd (follow most p now)) (told p) = told (fst (follow most p now)) /\
  (forall before first last after, snd (follow most p now) = before ++ Frames first last :: after ->
     exists log listed, now = Readable log last listed /\ fold_left hears before (told p) = Some log).
Proof.
  intros most [known list trouble newest fresh] now. set (p := Page known list trouble newest fresh).
  destruct now as [log frames listed | why]; cbn [follow fst snd told].
  - assert (Tail : exists t, tail most p (had p log frames) frames = t /\
        (t = [] \/ exists first, t = [Frames first frames])).
    { eexists. split; [reflexivity |]. unfold tail. destruct (had p log frames <? frames).
      - right. eexists. reflexivity.
      - left. reflexivity. }
    destruct Tail as [t [T Shape]]. rewrite T. clear T.
    assert (Head : (head p log frames listed = [Table log frames listed]) \/
        (known = Some log /\
         (head p log frames listed = [] \/ head p log frames listed = [List_changed listed]))).
    { unfold head. destruct (is_named p log) eqn:N; [left; reflexivity |]. right. unfold is_named, p in N.
      cbn [told problem] in N. split.
      - destruct known as [old |]; [| discriminate N]. destruct (same_name old log) eqn:S; [| discriminate N].
        apply same_name_is_equal in S. subst old. reflexivity.
      - destruct (told_list p =? listed); [left | right]; reflexivity. }
    destruct Head as [H | [K [H | H]]]; rewrite H; destruct Shape as [Z | [from Z]]; subst t; cbn [app fold_left hears].
    all: split; [try reflexivity; try exact K |].
    all: intros before first last after E.
    all: destruct before as [| b0 [| b1 [| b2 before]]]; cbn [app] in E; try discriminate E.
    all: injection E; intros; subst; exists log, listed; split; try reflexivity; try exact K.
  - split.
    + destruct (is_shown p why); reflexivity.
    + intros before first last after E. exfalso. destruct (is_shown p why).
      * destruct before; discriminate E.
      * destruct before as [| b0 [| b1 before]]; discriminate E.
Qed.

(** Two logs are never mixed on a screen: a frame is of the log that the page
    heard the name of last. *)
Theorem a_frame_is_of_the_log_named_last : forall most last seen before first upto after,
  snd (watched most (opened last) seen) = before ++ Frames first upto :: after ->
  exists log listed, In (Readable log upto listed) seen /\ fold_left hears before None = Some log.
Proof.
  intros most last seen.
  assert (General : forall seen p before first upto after,
    snd (watched most p seen) = before ++ Frames first upto :: after ->
    exists log listed, In (Readable log upto listed) seen /\ fold_left hears before (told p) = Some log).
  { clear last seen. induction seen as [| now rest IH]; intros p before first upto after E.
    - destruct before; discriminate E.
    - cbn [watched] in E. destruct (one_step most p now) as [Known Sent]. revert E Known Sent.
      destruct (follow most p now) as [q said]. cbn [fst snd].
      destruct (watched most q rest) as [r more] eqn:W. cbn [snd]. intros E Known Sent.
      assert (More : snd (watched most q rest) = more) by (rewrite W; reflexivity).
      destruct (Nat.lt_ge_cases (length before) (length said)) as [Short | Long].
      + assert (Said : said = before ++ Frames first upto :: skipn (S (length before)) said).
        { assert (Prefix : firstn (length said) (said ++ more) = said).
          { rewrite firstn_app, firstn_all, Nat.sub_diag. cbn [firstn]. apply app_nil_r. }
          rewrite E in Prefix. rewrite firstn_app in Prefix.
          rewrite (firstn_all2 before) in Prefix by lia.
          destruct (length said - length before) as [| n] eqn:D; [lia |]. cbn [firstn] in Prefix.
          rewrite <- Prefix at 2. rewrite skipn_app, (skipn_all2 before) by lia.
          replace (S (length before) - length before) with 1 by lia. cbn [skipn app]. symmetry. exact Prefix. }
        destruct (Sent _ _ _ _ Said) as [log [listed [N K]]]. exists log, listed.
        split; [left; exact N | exact K].
      + assert (Later : exists middle, before = said ++ middle /\ more = middle ++ Frames first upto :: after).
        { exists (skipn (length said) before). split.
          - assert (Prefix : firstn (length said) (said ++ more) = said).
            { rewrite firstn_app, firstn_all, Nat.sub_diag. cbn [firstn]. apply app_nil_r. }
            rewrite E, firstn_app in Prefix. replace (length said - length before) with 0 in Prefix by lia.
            cbn [firstn] in Prefix. rewrite app_nil_r in Prefix. rewrite <- Prefix at 1. symmetry. apply firstn_skipn.
          - assert (Suffix : skipn (length said) (said ++ more) = more).
            { rewrite skipn_app, skipn_all, Nat.sub_diag. reflexivity. }
            rewrite E, skipn_app in Suffix. replace (length said - length before) with 0 in Suffix by lia.
            symmetry. exact Suffix. }
        destruct Later as [middle [B M]]. rewrite M in More. destruct (IH q middle first upto after More) as [log [listed [I K]]].
        exists log, listed. split; [right; exact I |]. rewrite B, fold_left_app, Known. exact K. }
  intros before first upto after E. exact (General seen (opened last) before first upto after E).
Qed.

(** Whoever watches a log sees every line of it, one after the other, as long
    as no more than [most] come at once. When more come, and when the page
    connects again, it is sent the newest and reads the rest by itself. *)
Theorem nothing_is_skipped_while_it_follows : forall most p log frames listed,
  told p = Some log -> just_opened p = false -> shown p < frames <= shown p + most ->
  snd (follow most p (Readable log frames listed)) = head p log frames listed ++ [Frames (S (shown p)) frames].
Proof.
  intros most p log frames listed T J [L M]. cbn [follow snd]. f_equal.
  apply Nat.ltb_lt in L. apply Nat.leb_le in M.
  assert (H : had p log frames = shown p).
  { unfold had. rewrite T, L. replace (same_name log log) with true; [reflexivity |].
    symmetry. apply same_name_is_equal. reflexivity. }
  unfold tail. rewrite H, J. cbn iota. rewrite L, M. reflexivity.
Qed.

(** After each message the page has the newest frame of this log, or was told
    its name and reads the log by itself. *)
Theorem the_newest_frame_always_comes : forall most p log frames listed,
  shown (fst (follow most p (Readable log frames listed))) = frames /\
  ((told p = Some log /\ frames <= shown p) \/
   (exists first, In (Frames first frames) (snd (follow most p (Readable log frames listed)))) \/
   In (Table log frames listed) (snd (follow most p (Readable log frames listed)))).
Proof.
  intros most [known list trouble newest fresh] log frames listed. set (p := Page known list trouble newest fresh).
  cbn [follow fst snd shown]. split; [reflexivity |].
  destruct (is_named p log) eqn:N.
  - right. right. apply in_or_app. left. unfold head. rewrite N. left. reflexivity.
  - assert (K : known = Some log).
    { unfold is_named, p in N. cbn [told problem] in N. destruct known as [old |]; [| discriminate N].
      destruct (same_name old log) eqn:S; [| discriminate N]. apply same_name_is_equal in S. subst old.
      reflexivity. }
    destruct (Nat.le_gt_cases frames (shown p)) as [G | L]; [left; split; [exact K | exact G] |].
    right. left. eexists. apply in_or_app. right. apply Nat.ltb_lt in L. change (shown p) with newest in L.
    assert (H : had p log frames = newest).
    { unfold had, p. cbn [told shown]. rewrite L, K. replace (same_name log log) with true; [reflexivity |].
      symmetry. apply same_name_is_equal. reflexivity. }
    unfold tail. rewrite H, L. left. reflexivity.
Qed.

(** A problem is said once, and taken back as soon as the log can be read. *)
Theorem a_problem_is_said_once_and_taken_back : forall most p why,
  let q := fst (follow most p (Unreadable why)) in
  (problem p <> Some why -> snd (follow most p (Unreadable why)) = [Problem why]) /\
  snd (follow most q (Unreadable why)) = [] /\
  (forall log frames listed, exists more, snd (follow most q (Readable log frames listed)) = Table log frames listed :: more).
Proof.
  intros most [known list trouble newest fresh] why. cbn [follow fst snd]. split; [| split].
  - intros N. unfold is_shown. cbn [problem] in *. destruct trouble as [old |]; [| reflexivity].
    destruct (same_reason old why) eqn:S; [| reflexivity]. apply same_reason_is_equal in S. subst old.
    exfalso. apply N. reflexivity.
  - unfold is_shown. cbn [problem]. replace (same_reason why why) with true; [reflexivity |].
    symmetry. apply same_reason_is_equal. reflexivity.
  - intros log frames listed. unfold head, is_named. cbn [told problem].
    destruct known as [old |]; [destruct (same_name old log) |]; eexists; reflexivity.
Qed.

(** The list of campaigns on the page is the present one: the page hears of
    every change. *)
Theorem a_changed_list_is_read_again : forall most p log frames listed,
  told_list (fst (follow most p (Readable log frames listed))) = listed /\
  (told_list p <> listed ->
   In (List_changed listed) (snd (follow most p (Readable log frames listed))) \/
   In (Table log frames listed) (snd (follow most p (Readable log frames listed)))).
Proof.
  intros most p log frames listed. cbn [follow fst snd told_list]. split; [reflexivity |]. intros N.
  unfold head. destruct (is_named p log).
  - right. left. reflexivity.
  - left. apply Nat.eqb_neq in N. rewrite N. left. reflexivity.
Qed.

End Watching.
