(** Who opens this computer's camera, what the worker says about it, and whose
    requests its page answers.

    The rack, a cable and a result row can only ask. A click on the page that
    this worker serves opens the camera, and only the page that opened it is
    believed about it. A page that stops answering proves nothing, so the
    worker then calls the camera unconfirmed, never stopped. Another site can
    lead the operator to the page, and nothing more.

    Times are milliseconds of one clock that never goes back. The caller reads
    the clock and makes the random names.

    Design: docs/rfc/RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs.md
    §2.2, layer 10. *)

From Stdlib Require Import Arith Bool Lia List String.
Import ListNotations.

(** No page holds the camera. The name says what happened last. *)
Inductive rest :=
  | Idle  (** A new worker; no request yet. *)
  | Stopped  (** The page that held the device released it. *)
  | Declined  (** The operator declined the request on the page. *)
  | Denied  (** The browser or the system refused the camera. *)
  | Cancelled  (** A disconnect withdrew a request that was still waiting. *)
  | Expired  (** Nobody answered the request in time. *)
  | Unavailable  (** The device could not be opened. *)
  | Lost  (** The video track ended. *)
  | Unconfirmed.  (** The page that held the camera stopped answering. *)

Inductive holding :=
  | Opening  (** The operator allowed it; the browser asks for the device. *)
  | Live  (** The page reported that the video plays. *)
  | Stopping.  (** A disconnect waits for the page to release the device. *)

(** What anyone may see. It names neither the lease nor a time. *)
Inductive state :=
  | Free (last : rest)
  | Requested  (** A request waits for the operator. *)
  | Held (how : holding).

(** What the worker keeps. The lease is the name that the page got when it
    opened the camera. [until] is when the state ends by itself. *)
Inductive stage :=
  | Nobody (last : rest)
  | Waiting (until : nat)
  | Page (how : holding) (lease : string) (until : nat).

(** The revision counts the changes that anyone can see. *)
Record preview := { revision : nat; at_stage : stage }.

Definition fresh : preview := {| revision := 0; at_stage := Nobody Idle |}.

Definition shown (p : preview) : state :=
  match at_stage p with
  | Nobody last => Free last
  | Waiting _ => Requested
  | Page how _ _ => Held how
  end.

Definition move (p : preview) (s : stage) : preview :=
  {| revision := S (revision p); at_stage := s |}.

(** What the clock alone does. *)
Definition settle (now : nat) (p : preview) : preview :=
  match at_stage p with
  | Nobody _ => p
  | Waiting until => if until <=? now then move p (Nobody Expired) else p
  | Page _ _ until => if until <=? now then move p (Nobody Unconfirmed) else p
  end.

(** How long the state stands if nobody says anything. *)
Definition remaining (now : nat) (p : preview) : option nat :=
  match at_stage p with
  | Nobody _ => None
  | Waiting until => Some (until - now)
  | Page _ _ until => Some (until - now)
  end.

(** ---- What the rack, a cable or a row may ask ---- *)

Inductive request := Request_preview | Disconnect.

Inductive asked :=
  | Stale_row  (** The row that asked is older than the state. *)
  | Asked (s : state).

(** [seen] is the revision on the row that asks. A cable saw none, and it may
    ask at any time. *)
Definition up_to_date (seen : option nat) (p : preview) : bool :=
  match seen with
  | Some r => r =? revision p
  | None => true
  end.

Definition grant (now wait : nat) (w : request) (p : preview) : preview :=
  match w with
  | Request_preview =>
      match at_stage p with
      | Nobody _ => move p (Waiting (now + wait))
      | Waiting _ => p
      | Page _ _ _ => p
      end
  | Disconnect =>
      match at_stage p with
      | Nobody _ => p
      | Waiting _ => move p (Nobody Cancelled)
      | Page how lease until =>
          match how with
          | Opening => move p (Page Stopping lease until)
          | Live => move p (Page Stopping lease until)
          | Stopping => p
          end
      end
  end.

Definition ask (now wait : nat) (w : request) (seen : option nat) (p : preview) :
  preview * asked :=
  let p := settle now p in
  if up_to_date seen p then
    let p := grant now wait w p in (p, Asked (shown p))
  else (p, Stale_row).

(** ---- What the page on this computer may do ---- *)

Inductive report :=
  | Denied_report
  | Unavailable_report
  | Lost_report
  | Stopped_report
  | Playing
  | Keep.

(** A start or a decline names the worker's epoch and the revision that the page
    showed when the operator clicked. The caller adds a new lease to a start. A
    report names the lease that the start returned. *)
Inductive event :=
  | Start (epoch : string) (seen : nat) (lease : string)
  | Decline (epoch : string) (seen : nat)
  | Tell (lease : string) (r : report).

Inductive answer :=
  | Refused
  | Heard
  | Leased (lease : string).

Definition same_page (own epoch : string) (seen : nat) (p : preview) : bool :=
  String.eqb epoch own && (seen =? revision p).

(** The camera is free, for this reason, when the page says this. *)
Definition ending (r : report) : option rest :=
  match r with
  | Denied_report => Some Denied
  | Unavailable_report => Some Unavailable
  | Lost_report => Some Lost
  | Stopped_report => Some Stopped
  | Playing => None
  | Keep => None
  end.

Definition plays (r : report) : bool :=
  match r with
  | Playing => true
  | Denied_report => false
  | Unavailable_report => false
  | Lost_report => false
  | Stopped_report => false
  | Keep => false
  end.

(** The word of the page that holds the camera. A page that was told to stop
    gets no more time. *)
Definition told (now patience : nat) (how : holding) (lease : string) (r : report)
  (p : preview) : preview :=
  let stay how := {| revision := revision p; at_stage := Page how lease (now + patience) |} in
  match ending r with
  | Some last =>
      match how with
      | Opening => move p (Nobody last)
      | Live => move p (Nobody last)
      | Stopping => move p (Nobody Stopped)
      end
  | None =>
      match how with
      | Opening => if plays r then move p (Page Live lease (now + patience)) else stay Opening
      | Live => stay Live
      | Stopping => p
      end
  end.

Definition hear (own : string) (now patience : nat) (e : event) (p : preview) :
  preview * answer :=
  let p := settle now p in
  match e with
  | Start epoch seen lease =>
      match at_stage p with
      | Page _ _ _ => (p, Refused)
      | Nobody _ =>
          if same_page own epoch seen p
          then (move p (Page Opening lease (now + patience)), Leased lease) else (p, Refused)
      | Waiting _ =>
          if same_page own epoch seen p
          then (move p (Page Opening lease (now + patience)), Leased lease) else (p, Refused)
      end
  | Decline epoch seen =>
      match at_stage p with
      | Nobody _ => (p, Refused)
      | Page _ _ _ => (p, Refused)
      | Waiting _ => if same_page own epoch seen p then (move p (Nobody Declined), Heard) else (p, Refused)
      end
  | Tell lease r =>
      match at_stage p with
      | Nobody _ => (p, Refused)
      | Waiting _ => (p, Refused)
      | Page how holder _ =>
          if String.eqb lease holder then (told now patience how holder r p, Heard) else (p, Refused)
      end
  end.

(** ---- Whose request the page's server answers ---- *)

Inductive purpose :=
  | Look  (** Reads the page or the state. *)
  | Act.  (** Reports an event. *)

(** What a request says about itself: its path, and all the values that it
    gives for each header. *)
Record caller := {
  path : string;
  host : list string;
  origin : list string;
  site : list string;  (** Sec-Fetch-Site *)
  mode : list string;  (** Sec-Fetch-Mode *)
  destination : list string;  (** Sec-Fetch-Dest *)
  user : list string }.  (** Sec-Fetch-User *)

(** The header is given once, with this value. *)
Definition only (value : string) (given : list string) : bool :=
  match given with
  | [] => false
  | one :: rest => match rest with [] => String.eqb one value | _ :: _ => false end
  end.

(** The operator followed a link to the page. *)
Definition followed_link (why : purpose) (c : caller) : bool :=
  match why with
  | Look =>
      String.eqb (path c) "/" && only "navigate" (mode c) && only "document" (destination c)
      && only "?1" (user c)
  | Act => false
  end.

(** The page itself asks, or the operator typed the address. An old browser
    names no site, and a read names no origin. *)
Definition own_page (server : string) (why : purpose) (c : caller) : bool :=
  match origin c with
  | [] => match why with Look => true | Act => false end
  | _ :: _ => only ("http://" ++ server) (origin c)
  end
  && match site c with
     | [] => true
     | _ :: _ => only "none" (site c) || only "same-origin" (site c)
     end.

(** [server] is the address that this worker listens on, with the port. *)
Definition answered (server : string) (why : purpose) (c : caller) : bool :=
  only server (host c) && (followed_link why c || own_page server why c).

(** ---- What holds ---- *)

Definition held (p : preview) : bool :=
  match at_stage p with
  | Page _ _ _ => true
  | Nobody _ => false
  | Waiting _ => false
  end.

(** Everything that can happen to a preview. *)
Inductive happening :=
  | Time_passes
  | Asks (w : request) (seen : option nat)
  | Says (e : event).

Definition after (own : string) (now wait patience : nat) (h : happening) (p : preview) : preview :=
  match h with
  | Time_passes => settle now p
  | Asks w seen => fst (ask now wait w seen p)
  | Says e => fst (hear own now patience e p)
  end.

(** Only a click opens the camera, on a page of this worker that showed the
    present state. *)
Theorem only_a_click_opens_the_camera :
  forall own now wait patience h p,
    held p = false -> held (after own now wait patience h p) = true ->
    exists lease, h = Says (Start own (revision (settle now p)) lease).
Proof.
  intros own now wait patience h p Hfree Hopen.
  assert (Hs : held (settle now p) = false).
  { destruct p as [r [last | until | how lease until]]; cbn in *; try reflexivity.
    - destruct (until <=? now); reflexivity.
    - discriminate Hfree. }
  destruct h as [| w seen | e]; cbn [after] in Hopen.
  - rewrite Hs in Hopen. discriminate Hopen.
  - unfold ask in Hopen. cbv zeta in Hopen.
    destruct (settle now p) as [r s].
    destruct (up_to_date seen _); cbn [fst] in Hopen; [|rewrite Hs in Hopen; discriminate Hopen].
    destruct w, s as [last | until | how lease until]; cbn in *; discriminate.
  - unfold hear in Hopen. cbv zeta in Hopen.
    destruct (settle now p) as [r s].
    destruct s as [last | until | how holder until]; [| |discriminate Hs];
      destruct e as [epoch seen lease | epoch seen | lease rep]; cbn in Hopen; try discriminate Hopen;
      destruct (same_page own epoch seen _) eqn:Hsame; cbn in Hopen; try discriminate Hopen;
      unfold same_page in Hsame; apply andb_true_iff in Hsame; destruct Hsame as [He Hr];
      apply String.eqb_eq in He; apply Nat.eqb_eq in Hr; cbn in Hr; subst;
      exists lease; reflexivity.
Qed.

(** Any number of requests, in any order, leaves the camera closed. *)
Theorem requests_alone_never_open_the_camera :
  forall asks p,
    held p = false ->
    held (fold_left (fun p '(now, wait, w, seen) => fst (ask now wait w seen p)) asks p) = false.
Proof.
  induction asks as [|[[[now wait] w] seen] asks IH]; intros p H; [exact H|].
  cbn [fold_left]. apply IH.
  destruct (held (fst (ask now wait w seen p))) eqn:Hopen; [|reflexivity].
  destruct (only_a_click_opens_the_camera EmptyString now wait 0 (Asks w seen) p H Hopen) as [lease E].
  discriminate E.
Qed.

(** One click opens the camera once. The page of that click is then out of
    date. *)
Theorem one_click_opens_it_once :
  forall own now later patience epoch seen lease again p p',
    hear own now patience (Start epoch seen lease) p = (p', Leased lease) ->
    snd (hear own later patience (Start epoch seen again) p') = Refused.
Proof.
  intros own now later patience epoch seen lease again p p' H.
  unfold hear in H. cbv zeta in H. destruct (settle now p) as [r s].
  destruct s as [last | until | how holder until]; cbn [at_stage] in H; [| |discriminate H];
    destruct (same_page own epoch seen _) eqn:Hsame; [|discriminate H| |discriminate H];
    inversion H; subst p'; clear H;
    unfold same_page in Hsame; apply andb_true_iff in Hsame; destruct Hsame as [_ Hr];
    apply Nat.eqb_eq in Hr; cbn [revision] in Hr; subst seen;
    unfold hear, move; cbn [settle at_stage revision];
    (destruct (now + patience <=? later); [|reflexivity]);
    unfold move, same_page; cbn [at_stage revision];
    (replace (r =? S (S r)) with false by (symmetry; apply Nat.eqb_neq; lia));
    rewrite andb_false_r; reflexivity.
Qed.

(** "Stopped" is always the word of the page that held the camera. *)
Theorem stopped_is_the_holders_word :
  forall own now wait patience h p,
    at_stage p <> Nobody Stopped ->
    at_stage (after own now wait patience h p) = Nobody Stopped ->
    exists how lease until r, at_stage p = Page how lease until /\ h = Says (Tell lease r).
Proof.
  intros own now wait patience h [r s] Hbefore Hafter. cbn [at_stage] in Hbefore |- *.
  destruct s as [last | until | how holder until].
  - destruct h as [| w seen | e]; cbn in Hafter.
    + contradiction.
    + unfold ask in Hafter. cbn in Hafter.
      destruct (up_to_date seen _); cbn in Hafter; [|contradiction].
      destruct w; cbn in Hafter; [discriminate Hafter | contradiction].
    + unfold hear in Hafter. cbn in Hafter.
      destruct e as [epoch seen lease | epoch seen | lease rep]; cbn in Hafter;
        [destruct (same_page own epoch seen _); cbn in Hafter; [discriminate Hafter|] | |];
        contradiction.
  - exfalso.
    destruct h as [| w seen | e]; cbn in Hafter.
    + destruct (until <=? now); discriminate Hafter.
    + unfold ask in Hafter. cbn in Hafter.
      destruct (until <=? now); destruct (up_to_date seen _); cbn in Hafter;
        try destruct w; cbn in Hafter; discriminate Hafter.
    + unfold hear in Hafter. cbn in Hafter.
      destruct (until <=? now); destruct e as [epoch seen lease | epoch seen | lease rep]; cbn in Hafter;
        try (destruct (same_page own epoch seen _); cbn in Hafter); discriminate Hafter.
  - destruct h as [| w seen | e]; cbn in Hafter.
    + destruct (until <=? now); discriminate Hafter.
    + exfalso. unfold ask in Hafter. cbn in Hafter.
      destruct (until <=? now); destruct (up_to_date seen _); cbn in Hafter;
        try destruct w; try destruct how; cbn in Hafter; discriminate Hafter.
    + unfold hear in Hafter. cbn in Hafter.
      destruct (until <=? now); destruct e as [epoch seen lease | epoch seen | lease rep]; cbn in Hafter;
        try (destruct (same_page own epoch seen _); cbn in Hafter); try discriminate Hafter.
      destruct (String.eqb lease holder) eqn:Hl; [|discriminate Hafter].
      apply String.eqb_eq in Hl. subst lease.
      exists how, holder, until, rep. split; reflexivity.
Qed.

(** A page that stops answering leaves the camera unconfirmed. *)
Theorem a_silent_camera_is_unconfirmed :
  forall now p, held p = true -> held (settle now p) = false -> shown (settle now p) = Free Unconfirmed.
Proof.
  intros now [r [last | until | how lease until]] H Hs; try discriminate H.
  unfold settle in *. cbn [at_stage] in *.
  destruct (until <=? now); [reflexivity | discriminate Hs].
Qed.

(** While the page answers, no request makes the worker say that the camera is
    free. *)
Theorem a_disconnect_waits_for_the_page :
  forall now wait w seen p, held (settle now p) = true -> held (fst (ask now wait w seen p)) = true.
Proof.
  intros now wait w seen p H. unfold ask. cbv zeta. destruct (settle now p) as [r s].
  destruct (up_to_date seen _); cbn [fst]; [|exact H].
  destruct s as [last | until | how lease until]; try discriminate H.
  destruct w, how; reflexivity.
Qed.

(** The device may answer after a disconnect. The camera stays on its way to a
    stop, and the page gets no more time. *)
Theorem a_late_answer_stays_stopping :
  forall own now patience lease until r p,
    at_stage (settle now p) = Page Stopping lease until -> ending r = None ->
    hear own now patience (Tell lease r) p = (settle now p, Heard).
Proof.
  intros own now patience lease until r p H Hr. unfold hear. cbv zeta. rewrite H.
  rewrite String.eqb_refl. unfold told. rewrite Hr. reflexivity.
Qed.

(** Another page's word changes nothing. *)
Theorem a_stranger_is_not_believed :
  forall own now patience lease r p,
    (forall how holder until, at_stage (settle now p) = Page how holder until -> lease <> holder) ->
    hear own now patience (Tell lease r) p = (settle now p, Refused).
Proof.
  intros own now patience lease r p H. unfold hear. cbv zeta.
  destruct (at_stage (settle now p)) as [last | until | how holder until] eqn:E; try reflexivity.
  destruct (String.eqb lease holder) eqn:Hl; [|reflexivity].
  apply String.eqb_eq in Hl. exfalso. exact (H how holder until eq_refl Hl).
Qed.

(** A heartbeat changes nothing that anyone sees, so it wakes nobody. *)
Theorem a_heartbeat_is_not_a_change :
  forall own now patience lease p,
    revision (fst (hear own now patience (Tell lease Keep) p)) = revision (settle now p) /\
    shown (fst (hear own now patience (Tell lease Keep) p)) = shown (settle now p).
Proof.
  intros own now patience lease p. unfold hear. cbv zeta. destruct (settle now p) as [r s].
  destruct s as [last | until | how holder until]; cbn; try (split; reflexivity).
  destruct (String.eqb lease holder); destruct how; split; reflexivity.
Qed.

(** A second request does not give the first one more time. *)
Theorem asking_again_buys_no_time :
  forall now wait seen until p,
    at_stage (settle now p) = Waiting until ->
    fst (ask now wait Request_preview seen p) = settle now p.
Proof.
  intros now wait seen until p H. unfold ask. cbv zeta.
  destruct (up_to_date seen (settle now p)); [|reflexivity].
  cbn [fst]. unfold grant. rewrite H. reflexivity.
Qed.

(** Whoever waits for [remaining] wakes when the state changes by itself, and
    not before. *)
Theorem a_wait_ends_at_the_change :
  forall now later p,
    now <= later ->
    match remaining now p with
    | Some span => (later < now + span -> settle later p = p) /\ (now + span <= later -> settle later p <> p)
    | None => settle later p = p
    end.
Proof.
  intros now later [r s] Hle.
  assert (Hmove : forall s', move {| revision := r; at_stage := s |} s' <> {| revision := r; at_stage := s |}).
  { intros s' E. apply (f_equal revision) in E. cbn in E. lia. }
  destruct s as [last | until | how lease until]; unfold remaining, settle; cbn [at_stage]; [reflexivity| |];
    (split; intro H; [destruct (Nat.leb_spec until later); [lia|reflexivity]
                     |destruct (Nat.leb_spec until later); [apply Hmove|lia]]).
Qed.

Lemma only_that : forall value given, only value given = true -> given = [value].
Proof.
  intros value [|one [|two rest]] H; try discriminate H.
  apply String.eqb_eq in H. subst. reflexivity.
Qed.

(** A name that leads to this computer from outside is not this worker's
    address. *)
Theorem another_name_gets_no_answer :
  forall server why c, answered server why c = true -> host c = [server].
Proof.
  intros server why c H. unfold answered in H. apply andb_true_iff in H.
  apply only_that. exact (proj1 H).
Qed.

(** A request that names another origin, or no origin, reports nothing. *)
Theorem only_the_page_itself_acts :
  forall server c, answered server Act c = true -> origin c = [("http://" ++ server)%string].
Proof.
  intros server c H. unfold answered in H. apply andb_true_iff in H. destruct H as [_ H].
  cbn [followed_link orb] in H. unfold own_page in H. apply andb_true_iff in H. destruct H as [H _].
  destruct (origin c) as [|one rest]; [discriminate H|]. apply only_that. exact H.
Qed.

(** Another site can lead the operator to the page. It reads nothing else. *)
Theorem another_site_only_leads_to_the_page :
  forall server why c,
    answered server why c = true ->
    (site c <> [] /\ site c <> ["none"%string] /\ site c <> ["same-origin"%string]) \/
    (origin c <> [] /\ origin c <> [("http://" ++ server)%string]) ->
    why = Look /\ path c = "/"%string /\ mode c = ["navigate"%string] /\ user c = ["?1"%string].
Proof.
  intros server why c H Hother. unfold answered in H. apply andb_true_iff in H. destruct H as [_ H].
  apply orb_true_iff in H. destruct H as [H | H].
  - destruct why; [|discriminate H]. unfold followed_link in H.
    apply andb_true_iff in H. destruct H as [H Huser]. apply andb_true_iff in H. destruct H as [H _].
    apply andb_true_iff in H. destruct H as [Hpath Hmode].
    apply String.eqb_eq in Hpath. apply only_that in Hmode, Huser. repeat split; assumption.
  - exfalso. unfold own_page in H. apply andb_true_iff in H. destruct H as [Horigin Hsite].
    destruct Hother as [[Hs [Hnone Hsame]] | [Ho Hown]].
    + destruct (site c) as [|one rest]; [exact (Hs eq_refl)|].
      apply orb_true_iff in Hsite. destruct Hsite as [E | E]; apply only_that in E; [exact (Hnone E) | exact (Hsame E)].
    + destruct (origin c) as [|one rest]; [exact (Ho eq_refl)|]. apply only_that in Horigin. exact (Hown Horigin).
Qed.
