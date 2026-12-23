(** Who may move the shared DOS machine.

    One machine has one pad. Whoever moves a machine that nobody holds takes the
    pad, and everyone else can only watch until the holder hands it on or can
    play no more. The host reads who is there and gives the worker its word. The
    worker keeps the pad and checks that word again before the machine moves.

    The caller reads the facts and carries out the answer.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 11. *)

From Stdlib Require Import Bool List String.
Import ListNotations.

(** The name that holds the pad, if anyone does. *)
Definition pad := option string.

Definition holds (now : pad) (name : string) : bool :=
  match now with
  | Some holder => String.eqb holder name
  | None => false
  end.

Definition held_by_another (now : pad) (who : string) : option string :=
  match now with
  | Some holder => if String.eqb holder who then None else Some holder
  | None => None
  end.

(** ---- What the host can read about a name ---- *)

Inductive phase := Offline | Running | Draining | Paused | Stopped | Crashed | Restarting.

Inductive keeper :=
  | Keeper_on_file
  | No_such_keeper
  | Keepers_unreadable.

Inductive account :=
  | No_accounts  (** The workspace keeps no accounts. *)
  | No_such_account
  | Browser_account  (** It can open the play page. *)
  | Other_account
  | Expired_account
  | Accounts_unreadable (why : string).

(** What the play page last recorded for a name. *)
Inductive seat :=
  | Connected
  | Departed
  | Seat_unreadable (why : string).

(** Everyone who can take the pad now. *)
Inductive people :=
  | People (names : list string)
  | People_unreadable (why : string).

(** Each fact is read when a rule asks for it. [phase_of] answers for a Keeper
    that the registry knows. *)
Record eyes := {
  phase_of : string -> option phase;
  keeper_of : string -> keeper;
  account_of : string -> account;
  seat_of : string -> seat;
  people_here : unit -> people }.

(** ---- A holder that can play no more ---- *)

Inductive departure :=
  | Keeper_stopped
  | Credential_expired
  | No_credential
  | Participant_departed.

Definition halted (p : phase) : bool :=
  match p with
  | Paused => true
  | Stopped => true
  | Offline => false
  | Running => false
  | Draining => false
  | Crashed => false
  | Restarting => false
  end.

(** Why this holder can play no more. A Keeper on file that the registry does
    not know has stopped. A name that is neither a Keeper nor an account can
    never come back. *)
Definition gone (e : eyes) (name : string) : option departure :=
  match phase_of e name with
  | Some p => if halted p then Some Keeper_stopped else None
  | None =>
      match keeper_of e name with
      | Keeper_on_file => Some Keeper_stopped
      | Keepers_unreadable => None
      | No_such_keeper =>
          match account_of e name with
          | No_accounts => Some No_credential
          | No_such_account => Some No_credential
          | Expired_account => Some Credential_expired
          | Browser_account =>
              match seat_of e name with
              | Departed => Some Participant_departed
              | Connected => None
              | Seat_unreadable _ => None
              end
          | Other_account => None
          | Accounts_unreadable _ => None
          end
      end
  end.

(** ---- What the host answers a call ---- *)

Inductive ask :=
  | Play  (** Moves the machine: a key, a load, a restore, an eject. *)
  | Free_the_pad  (** A pass that names nobody. *)
  | Hand_to (name : string)
  | Hand_misnamed (why : string).  (** A pass whose recipient cannot be read. *)

Inductive refusal :=
  | Unnamed  (** No verified name came with the call. *)
  | Caller_left  (** The caller left the play page and has not come back. *)
  | Recipient_misnamed (why : string)
  | Recipient_absent (name : string)
  | Not_known (why : string).  (** A fact could not be read. *)

(** The play page has already checked the account of its caller. *)
Inductive standing := Checked_seat | Named_only.

Definition seat_refusal (e : eyes) (who : string) : option refusal :=
  match seat_of e who with
  | Connected => None
  | Departed => Some Caller_left
  | Seat_unreadable why => Some (Not_known why)
  end.

Definition caller_refusal (e : eyes) (s : standing) (who : string) : option refusal :=
  match s with
  | Checked_seat => seat_refusal e who
  | Named_only =>
      match account_of e who with
      | Browser_account => seat_refusal e who
      | Accounts_unreadable why => Some (Not_known why)
      | No_accounts => None
      | No_such_account => None
      | Other_account => None
      | Expired_account => None
      end
  end.

Definition recipient_refusal (e : eyes) (a : ask) : option refusal :=
  match a with
  | Play => None
  | Free_the_pad => None
  | Hand_misnamed why => Some (Recipient_misnamed why)
  | Hand_to name =>
      match people_here e tt with
      | People_unreadable why => Some (Not_known why)
      | People names =>
          if existsb (String.eqb name) names then None else Some (Recipient_absent name)
      end
  end.

(** What a look at the pad gave. *)
Inductive look :=
  | Seen (now : pad)
  | Unseen (why : string).

(** The host's word about the pad, sent with the call. *)
Record admission := {
  observed_holder : option string;
  release : option departure;
  handoff_target : option string }.

Definition target (a : ask) : option string :=
  match a with
  | Hand_to name => Some name
  | Play => None
  | Free_the_pad => None
  | Hand_misnamed _ => None
  end.

Inductive host_answer :=
  | Refuse (why : refusal)
  | Send (word : admission).

(** The host looks at the pad last, when nothing else refuses the call. *)
Definition check (e : eyes) (s : standing) (caller : option string) (a : ask)
  (look_at_the_pad : unit -> look) : host_answer :=
  match caller with
  | None => Refuse Unnamed
  | Some who =>
      match caller_refusal e s who with
      | Some why => Refuse why
      | None =>
          match recipient_refusal e a with
          | Some why => Refuse why
          | None =>
              match look_at_the_pad tt with
              | Unseen why => Refuse (Not_known why)
              | Seen now =>
                  Send {| observed_holder := now;
                          release := match held_by_another now who with
                                     | Some holder => gone e holder
                                     | None => None
                                     end;
                          handoff_target := target a |}
              end
          end
      end
  end.

(** ---- What the worker answers that word ---- *)

Inductive objection :=
  | Nobody_named
  | No_word  (** The host said nothing about the pad. *)
  | Pad_unread (why : string)
  | Pad_moved  (** It changed after the host looked. *)
  | Recipient_unread (why : string)
  | Recipient_differs
  | Word_contradicts_itself.

Inductive worker_answer :=
  | Stop (why : objection)
  | Go
  | Free_first (holder : string).  (** The holder has gone. Its pad is freed, and the call goes on. *)

Definition same (a b : option string) : bool :=
  match a with
  | Some x => holds b x
  | None => match b with Some _ => false | None => true end
  end.

Definition recheck (caller : option string) (a : ask) (word : option admission)
  (look_at_the_pad : unit -> look) : worker_answer :=
  match caller with
  | None => Stop Nobody_named
  | Some who =>
      match word with
      | None => Stop No_word
      | Some w =>
          match look_at_the_pad tt with
          | Unseen why => Stop (Pad_unread why)
          | Seen now =>
              if same now (observed_holder w) then
                let released :=
                  match release w with
                  | None => Go
                  | Some _ =>
                      match held_by_another now who with
                      | Some holder => Free_first holder
                      | None => Stop Word_contradicts_itself
                      end
                  end in
                match a with
                | Play => released
                | Free_the_pad => if same None (handoff_target w) then released else Stop Recipient_differs
                | Hand_to name =>
                    if same (Some name) (handoff_target w) then released else Stop Recipient_differs
                | Hand_misnamed why => Stop (Recipient_unread why)
                end
              else Stop Pad_moved
          end
      end
  end.

(** ---- Who holds the pad afterwards ---- *)

Inductive ending :=
  | Ran  (** The machine moved, or may have. *)
  | Nothing_happened.  (** This is what the caller is told. *)

Definition after_call (before : pad) (who : string) (a : ask) (how : ending) : pad :=
  match how with
  | Nothing_happened => before
  | Ran =>
      match a with
      | Play => Some who
      | Free_the_pad => None
      | Hand_to name => Some name
      | Hand_misnamed _ => before
      end
  end.

(** ---- What holds ---- *)

(** One call from its start to its end. The host saw the pad when it was
    [seen], and other calls may have come in between. An eject takes the
    machine away, and the pad with it. *)
Record turn := {
  sees : eyes;
  stands : standing;
  caller : option string;
  asks : ask;
  seen : pad;
  ends : ending;
  ejects : bool }.

(** The part of the machine's own lane: it refuses anyone but the holder. *)
Definition lane (now : pad) (who : string) (t : turn) : pad :=
  match held_by_another now who with
  | Some _ => now
  | None =>
      match ends t with
      | Ran => if ejects t then None else after_call now who (asks t) Ran
      | Nothing_happened => after_call now who (asks t) Nothing_happened
      end
  end.

Definition free (now : pad) (holder : string) : pad := if holds now holder then None else now.

Definition play (now : pad) (t : turn) : pad :=
  match check (sees t) (stands t) (caller t) (asks t) (fun _ => Seen (seen t)) with
  | Refuse _ => now
  | Send word =>
      match recheck (caller t) (asks t) (Some word) (fun _ => Seen now) with
      | Stop _ => now
      | Go => match caller t with Some who => lane now who t | None => now end
      | Free_first holder =>
          match caller t with Some who => lane (free now holder) who t | None => now end
      end
  end.

(** Everything that can happen to the pad. The host can withdraw a name, which
    frees the pad that this name holds. A worker that starts again brings its
    game back, and nobody holds it. *)
Inductive happening :=
  | Turn (t : turn)
  | Withdrawn (name : string)
  | Worker_restarted.

Definition after (now : pad) (h : happening) : pad :=
  match h with
  | Turn t => play now t
  | Withdrawn name => free now name
  | Worker_restarted => None
  end.

Lemma another_holds :
  forall holder who, who <> holder -> held_by_another (Some holder) who = Some holder.
Proof.
  intros holder who H. unfold held_by_another.
  destruct (String.eqb holder who) eqn:E; [|reflexivity].
  apply String.eqb_eq in E. subst. contradiction.
Qed.

Lemma own_pad : forall who, held_by_another (Some who) who = None.
Proof. intros who. unfold held_by_another. rewrite String.eqb_refl. reflexivity. Qed.

Lemma same_is_equal : forall a b, same a b = true -> a = b.
Proof.
  intros [x|] [y|] H; cbn in H; try discriminate H; [|reflexivity].
  apply String.eqb_eq in H. subst. reflexivity.
Qed.

Lemma same_refl : forall a, same a a = true.
Proof. intros [x|]; cbn; [apply String.eqb_refl | reflexivity]. Qed.

(** What the host sent, when it sent anything. *)
Lemma sent :
  forall e s c a seen word,
    check e s c a (fun _ => Seen seen) = Send word ->
    exists who, c = Some who /\ caller_refusal e s who = None /\ recipient_refusal e a = None
      /\ word = {| observed_holder := seen;
                   release := match held_by_another seen who with
                              | Some holder => gone e holder
                              | None => None
                              end;
                   handoff_target := target a |}.
Proof.
  intros e s [who|] a seen0 word H; unfold check in H; [|discriminate H].
  destruct (caller_refusal e s who) eqn:Hc; [discriminate H|].
  destruct (recipient_refusal e a) eqn:Hr; [discriminate H|].
  injection H as H. subst word. exists who. repeat split; assumption.
Qed.

(** A call that the host lets through reaches the lane only while the pad is as
    the host saw it. The pad of a holder that has gone is freed first. *)
Lemma played :
  forall now t,
    play now t = now
    \/ exists who, caller t = Some who /\ seen t = now
         /\ caller_refusal (sees t) (stands t) who = None
         /\ recipient_refusal (sees t) (asks t) = None
         /\ (play now t = lane now who t
             \/ exists holder why, held_by_another now who = Some holder
                  /\ gone (sees t) holder = Some why /\ play now t = lane None who t).
Proof.
  intros now t. unfold play.
  destruct (check (sees t) (stands t) (caller t) (asks t) (fun _ => Seen (seen t)))
    as [why|word] eqn:Ha; [left; reflexivity|].
  apply sent in Ha. destruct Ha as (who & Hwho & Hc & Hr & Hw).
  rewrite Hwho. unfold recheck. subst word. cbn [observed_holder release handoff_target].
  destruct (same now (seen t)) eqn:Hs; [|left; reflexivity].
  apply same_is_equal in Hs.
  assert (Ht : forall x : worker_answer,
    match asks t with
    | Play => x
    | Free_the_pad => if same None (target (asks t)) then x else Stop Recipient_differs
    | Hand_to name => if same (Some name) (target (asks t)) then x else Stop Recipient_differs
    | Hand_misnamed why => Stop (Recipient_unread why)
    end = x \/ exists why, asks t = Hand_misnamed why).
  { intros x. destruct (asks t) as [| | name | why]; cbn [target].
    - left. reflexivity.
    - left. reflexivity.
    - left. rewrite same_refl. reflexivity.
    - right. exists why. reflexivity. }
  rewrite <- Hs in *.
  destruct (held_by_another now who) as [holder|] eqn:Hh.
  - destruct (gone (sees t) holder) as [why|] eqn:Hg.
    + destruct (Ht (Free_first holder)) as [E|[w E]].
      * rewrite E. right. exists who. repeat split; try assumption.
        right. exists holder, why. repeat split; try assumption.
        assert (Hf : free now holder = None).
        { unfold held_by_another in Hh. destruct now as [h|]; [|discriminate Hh].
          destruct (String.eqb h who); [discriminate Hh|]. injection Hh as Hh. subst h.
          unfold free, holds. rewrite String.eqb_refl. reflexivity. }
        rewrite Hf. reflexivity.
      * rewrite E. left. reflexivity.
    + destruct (Ht Go) as [E|[w E]].
      * rewrite E. right. exists who. repeat split; try assumption. left. reflexivity.
      * rewrite E. left. reflexivity.
  - destruct (Ht Go) as [E|[w E]].
    + rewrite E. right. exists who. repeat split; try assumption. left. reflexivity.
    + rewrite E. left. reflexivity.
Qed.

(** Nobody else's call takes the pad from a player who can still play. *)
Theorem a_player_who_is_here_keeps_the_pad :
  forall holder t,
    caller t <> Some holder -> gone (sees t) holder = None -> play (Some holder) t = Some holder.
Proof.
  intros holder t Hcaller Hgone.
  destruct (played (Some holder) t) as [E|(who & Hwho & _ & _ & _ & [E|(other & why & Hh & Hg & _)])].
  - exact E.
  - rewrite E. unfold lane. rewrite another_holds; [reflexivity|].
    intros ->. exact (Hcaller Hwho).
  - rewrite another_holds in Hh; [|intros ->; exact (Hcaller Hwho)].
    injection Hh as Hh. subst other. rewrite Hgone in Hg. discriminate Hg.
Qed.

(** Over any history, a player loses the pad only by its own call, by leaving,
    because the host withdrew its name, or because the worker started again. *)
Theorem only_its_player_or_an_absence_gives_the_pad_away :
  forall hs holder,
    fold_left after hs (Some holder) <> Some holder ->
    exists h, In h hs /\
      match h with
      | Turn t => caller t = Some holder \/ gone (sees t) holder <> None
      | Withdrawn name => name = holder
      | Worker_restarted => True
      end.
Proof.
  induction hs as [|h hs IH]; intros holder H; [contradiction|].
  cbn [fold_left] in H.
  assert (D : after (Some holder) h = Some holder \/
    match h with
    | Turn t => caller t = Some holder \/ gone (sees t) holder <> None
    | Withdrawn name => name = holder
    | Worker_restarted => True
    end).
  { destruct h as [t|name|]; cbn [after].
    - destruct (gone (sees t) holder) as [why|] eqn:Hg;
        [right; right; intros X; discriminate X|].
      destruct (caller t) as [who|] eqn:Hc.
      + destruct (String.eqb who holder) eqn:E.
        * apply String.eqb_eq in E. subst who. right. left. reflexivity.
        * left. apply a_player_who_is_here_keeps_the_pad; [|exact Hg].
          rewrite Hc. intros X. injection X as X. subst who.
          rewrite String.eqb_refl in E. discriminate E.
      + left. apply a_player_who_is_here_keeps_the_pad; [|exact Hg].
        rewrite Hc. intros X. discriminate X.
    - unfold free, holds. destruct (String.eqb holder name) eqn:E; [|left; reflexivity].
      apply String.eqb_eq in E. right. symmetry. exact E.
    - right. exact I. }
  destruct D as [D|D].
  - rewrite D in H. destruct (IH holder H) as (h' & Hin & Hh').
    exists h'. split; [right; exact Hin | exact Hh'].
  - exists h. split; [left; reflexivity | exact D].
Qed.

(** What the host cannot read never frees a pad. *)
Theorem not_knowing_frees_nobody :
  forall e name,
    phase_of e name = None ->
    (keeper_of e name = Keepers_unreadable
     \/ keeper_of e name = No_such_keeper
        /\ ((exists why, account_of e name = Accounts_unreadable why)
            \/ account_of e name = Browser_account
               /\ exists why, seat_of e name = Seat_unreadable why)) ->
    gone e name = None.
Proof.
  intros e name Hp [Hk|[Hk [[why Ha]|[Ha [why Hs]]]]]; unfold gone; rewrite Hp, Hk;
    try rewrite Ha; try rewrite Hs; reflexivity.
Qed.

(** A Keeper that crashed or is starting again keeps its pad. Only a pause or a
    stop gives it up. *)
Theorem a_keeper_that_crashed_keeps_the_pad :
  forall e name p,
    phase_of e name = Some p -> p <> Paused -> p <> Stopped -> gone e name = None.
Proof.
  intros e name p H Hpaused Hstopped. unfold gone. rewrite H.
  destruct p; try reflexivity; contradiction.
Qed.

(** The next player to move takes up the pad of a holder that has gone. *)
Theorem a_pad_left_behind_is_taken_up :
  forall t who holder why,
    caller t = Some who -> who <> holder -> seen t = Some holder ->
    gone (sees t) holder = Some why -> caller_refusal (sees t) (stands t) who = None ->
    asks t = Play -> ends t = Ran -> ejects t = false ->
    play (Some holder) t = Some who.
Proof.
  intros t who holder why Hwho Hne Hseen Hgone Hc Ha He Hj.
  unfold play, check, recheck. rewrite Hwho, Hc, Ha, Hseen. cbn [recipient_refusal].
  cbn [observed_holder release handoff_target].
  rewrite same_refl, (another_holds holder who Hne), Hgone.
  unfold free, holds. rewrite String.eqb_refl.
  unfold lane, held_by_another. rewrite He, Hj, Ha. reflexivity.
Qed.

(** Whoever moves a machine that nobody holds takes the pad. *)
Theorem a_free_pad_goes_to_whoever_moves_first :
  forall t who,
    caller t = Some who -> seen t = None -> caller_refusal (sees t) (stands t) who = None ->
    asks t = Play -> ends t = Ran -> ejects t = false ->
    play None t = Some who.
Proof.
  intros t who Hwho Hseen Hc Ha He Hj.
  unfold play, check, recheck. rewrite Hwho, Hc, Ha, Hseen. cbn.
  unfold lane, held_by_another. rewrite He, Hj, Ha. reflexivity.
Qed.

(** A call that did nothing gives its caller nothing. *)
Theorem a_call_that_did_nothing_takes_no_pad :
  forall now t who,
    ends t = Nothing_happened -> caller t = Some who -> play now t = Some who -> now = Some who.
Proof.
  intros now t who He Hwho H.
  destruct (played now t) as [E|(w & Hw & _ & _ & _ & [E|(holder & why & _ & _ & E)])].
  - rewrite E in H. exact H.
  - rewrite E in H. unfold lane in H. rewrite He in H. cbn [after_call] in H.
    destruct (held_by_another now w); exact H.
  - rewrite E in H. unfold lane, held_by_another in H. rewrite He in H. discriminate H.
Qed.

(** A pass reaches somebody who is at the machine. *)
Theorem a_pass_reaches_somebody_at_the_machine :
  forall now t name,
    asks t = Hand_to name -> play now t = Some name -> now <> Some name ->
    exists names, people_here (sees t) tt = People names /\ In name names.
Proof.
  intros now t name Ha H Hnow.
  destruct (played now t) as [E|(w & _ & _ & _ & Hr & _)].
  - rewrite E in H. contradiction.
  - rewrite Ha in Hr. cbn [recipient_refusal] in Hr.
    destruct (people_here (sees t) tt) as [names|why]; [|discriminate Hr].
    destruct (existsb (String.eqb name) names) eqn:X; [|discriminate Hr].
    apply existsb_exists in X. destruct X as (y & Hin & Hy).
    apply String.eqb_eq in Hy. subst y. exists names. split; [reflexivity | exact Hin].
Qed.

(** The holder's own call frees the pad only if it says so or ejects the machine.
    A name that cannot be read is an error, never a pass to nobody. *)
Theorem a_misspelt_pass_frees_no_pad :
  forall t who,
    caller t = Some who -> play (Some who) t = None ->
    asks t = Free_the_pad \/ ejects t = true.
Proof.
  intros t who Hwho H.
  destruct (played (Some who) t) as [E|(w & Hw & _ & _ & _ & [E|(holder & why & Hh & _ & _)])].
  - rewrite E in H. discriminate H.
  - rewrite Hwho in Hw. injection Hw as Hw. subst w.
    rewrite E in H. unfold lane in H. rewrite own_pad in H.
    destruct (ends t); [|discriminate H].
    destruct (ejects t); [right; reflexivity|].
    left. destruct (asks t); cbn [after_call] in H; try discriminate H. reflexivity.
  - rewrite Hwho in Hw. injection Hw as Hw. subst w. rewrite own_pad in Hh. discriminate Hh.
Qed.

(** A player who left the play page moves nothing until it comes back. *)
Theorem a_player_who_left_moves_nothing :
  forall now t who,
    caller t = Some who -> seat_of (sees t) who = Departed ->
    stands t = Checked_seat \/ account_of (sees t) who = Browser_account ->
    play now t = now.
Proof.
  intros now t who Hwho Hs H.
  destruct (played now t) as [E|(w & Hw & _ & Hc & _)]; [exact E|].
  rewrite Hwho in Hw. injection Hw as Hw. subst w.
  exfalso. unfold caller_refusal, seat_refusal in Hc. rewrite Hs in Hc.
  destruct H as [H|H].
  - rewrite H in Hc. discriminate Hc.
  - rewrite H in Hc. destruct (stands t); discriminate Hc.
Qed.

(** A call that the host let in while the pad was somebody else's, or nobody's,
    does nothing once the pad has moved. *)
Theorem a_late_word_moves_nothing :
  forall now t, seen t <> now -> play now t = now.
Proof.
  intros now t H.
  destruct (played now t) as [E|(w & _ & Hs & _)]; [exact E | contradiction].
Qed.

(** A call without a verified name moves nothing. *)
Theorem nobody_plays_without_a_name :
  forall now t, caller t = None -> play now t = now.
Proof.
  intros now t H.
  destruct (played now t) as [E|(w & Hw & _)]; [exact E|].
  rewrite H in Hw. discriminate Hw.
Qed.
