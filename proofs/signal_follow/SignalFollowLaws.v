(** Where the signal bridge takes a token and from whom it asks for one (add-on
    OCaml RFC #60623, layer 6).

    [follow]: the operator writes one address and may give a token for it. The
    server that answers there chooses the next one. [enter]: a caller comes to
    a door of the bridge.

    [chain] is every request of one attempt, for the proofs. *)

From Stdlib Require Import Arith Bool Lia List.
Import ListNotations.

Section Follow.

(** Host names, and the comparison that the caller gives. *)
Variable name : Type.
Variable same_name : name -> name -> bool.
Hypothesis same_name_iff : forall one other, same_name one other = true <-> one = other.

(** [secure] is https. *)
Record origin := Origin { secure : bool; host : name; port : nat }.

(** Who reaches an address: programs of this computer alone, the operator's
    network too, or the internet. *)
Inductive reach := This_computer | Inside | Everyone.

(** [reached_by] is the nearest one of the addresses that the bridge may connect
    to for this host. *)
Record place := Place { origin_of : origin; reached_by : reach }.

(** [carries]: the request has the operator's token. [hops]: how many more
    answers may send it on. *)
Record request := Request { at_place : place; carries : bool; hops : nat }.

Inductive refusal := Too_many_hops | Leaves_https | Comes_nearer.
Inductive step := Follow (later : request) | Refuse (why : refusal).

Definition same_origin (one other : origin) : bool :=
  Bool.eqb (secure one) (secure other) && same_name (host one) (host other) && (port one =? port other).

(** Fewer can reach [one] than [other]. *)
Definition nearer (one other : reach) : bool :=
  match one with
  | This_computer => match other with This_computer => false | Inside => true | Everyone => true end
  | Inside => match other with This_computer => false | Inside => false | Everyone => true end
  | Everyone => false
  end.

(** The bridge connected to one of the addresses. From here on the request counts
    as being where that one is. *)
Definition arrive (now : request) (reached : reach) : request :=
  Request (Place (origin_of (at_place now)) reached) (carries now) (hops now).

(** A token that was left behind is not taken up again, so another server
    cannot send the bridge back with it to a path of its choice. *)
Definition follow (now : request) (next : place) : step :=
  match hops now with
  | 0 => Refuse Too_many_hops
  | S rest =>
    if secure (origin_of (at_place now)) && negb (secure (origin_of next)) then Refuse Leaves_https
    else if nearer (reached_by next) (reached_by (at_place now)) then Refuse Comes_nearer
    else Follow (Request next (carries now && same_origin (origin_of (at_place now)) (origin_of next)) rest)
  end.

(** Each step names the address that was reached and the place that its server
    sends the request to. The bridge reaches one of the addresses it may connect
    to, so never a nearer one than the nearest of them. *)
Fixpoint chain (now : request) (nexts : list (reach * place)) : list request :=
  now ::
  match nexts with
  | [] => []
  | (reached, next) :: rest =>
    if nearer reached (reached_by (at_place now)) then []
    else
      match follow (arrive now reached) next with
      | Refuse _ => []
      | Follow later => chain later rest
      end
  end.

Lemma same_origin_iff one other : same_origin one other = true <-> one = other.
Proof.
  destruct one as [s h p], other as [s' h' p']. unfold same_origin. cbn [secure host port].
  rewrite !andb_true_iff, same_name_iff, Nat.eqb_eq, Bool.eqb_true_iff. split.
  - intros [[S H] P]. subst s' h' p'. reflexivity.
  - intros E. injection E as S H P. subst s' h' p'. split; [split|]; reflexivity.
Qed.

Lemma nearer_goes_on one other third :
  nearer other third = false -> nearer one other = false -> nearer one third = false.
Proof. destruct one, other, third; cbn; intros; congruence. Qed.

Lemma follow_spec now next later : follow now next = Follow later ->
  hops now = S (hops later) /\ at_place later = next /\
  (secure (origin_of (at_place now)) = true -> secure (origin_of next) = true) /\
  nearer (reached_by next) (reached_by (at_place now)) = false /\
  (carries later = true -> carries now = true /\ origin_of (at_place now) = origin_of next).
Proof.
  unfold follow. destruct (hops now) as [|rest]; [discriminate|].
  destruct (secure (origin_of (at_place now)) && negb (secure (origin_of next))) eqn:H; [discriminate|].
  destruct (nearer (reached_by next) (reached_by (at_place now))) eqn:I; [discriminate|].
  intros E. injection E as E. subst later. cbn [hops at_place carries].
  split; [reflexivity|]. split; [reflexivity|]. split; [|split; [first [exact I | reflexivity]|]].
  - intros T. rewrite T in H. destruct (secure (origin_of next)); [reflexivity|discriminate H].
  - intros C. apply andb_true_iff in C. destruct C as [C O].
    split; [exact C|]. apply same_origin_iff. exact O.
Qed.

Lemma chain_keeps (P : request -> Prop) :
  (forall now reached next later, P now -> nearer reached (reached_by (at_place now)) = false ->
    follow (arrive now reached) next = Follow later -> P later) ->
  forall nexts now, P now -> forall one, In one (chain now nexts) -> P one.
Proof.
  intros K. induction nexts as [|[reached next] rest IH]; intros now H one I.
  - cbn in I. destruct I as [E|[]]. subst one. exact H.
  - cbn [chain In] in I. destruct I as [E|I]; [subst one; exact H|].
    destruct (nearer reached (reached_by (at_place now))) eqn:N; [destruct I|].
    destruct (follow (arrive now reached) next) as [later|why] eqn:F; [|destruct I].
    exact (IH later (K now reached next later H N F) one I).
Qed.

(** The token goes to the origin that the operator wrote and to no other. *)
Theorem the_token_stays_with_its_origin first nexts one :
  In one (chain first nexts) -> carries one = true ->
  origin_of (at_place one) = origin_of (at_place first).
Proof.
  intros I C. refine (chain_keeps (fun one => carries one = true ->
    origin_of (at_place one) = origin_of (at_place first)) _ nexts first _ one I C); cbn beta.
  - intros now reached next later H _ F Taken. destruct (follow_spec _ _ _ F) as [_ [A [_ [_ T]]]].
    destruct (T Taken) as [Had O]. rewrite A, <- O. exact (H Had).
  - intros _. reflexivity.
Qed.

(** From https the bridge never goes on over http. *)
Theorem an_https_chain_stays_https first nexts one :
  secure (origin_of (at_place first)) = true -> In one (chain first nexts) ->
  secure (origin_of (at_place one)) = true.
Proof.
  intros H I. refine (chain_keeps (fun one => secure (origin_of (at_place one)) = true) _ nexts first H one I).
  cbn beta. intros now reached next later Held _ F. destruct (follow_spec _ _ _ F) as [_ [A [T _]]].
  rewrite A. exact (T Held).
Qed.

(** A server on the internet cannot send the bridge into the operator's network,
    and neither it nor a server of that network can send it to a program of this
    computer. *)
Theorem nobody_sends_the_bridge_nearer first nexts one :
  In one (chain first nexts) -> nearer (reached_by (at_place one)) (reached_by (at_place first)) = false.
Proof.
  intros I. refine (chain_keeps (fun one =>
    nearer (reached_by (at_place one)) (reached_by (at_place first)) = false) _ nexts first _ one I); cbn beta.
  - intros now reached next later Held N F. destruct (follow_spec _ _ _ F) as [_ [A [_ [M _]]]].
    rewrite A. exact (nearer_goes_on _ reached _ (nearer_goes_on _ _ _ Held N) M).
  - destruct (reached_by (at_place first)); reflexivity.
Qed.

(** What counts is the address that the bridge reached a server at. Whatever else
    the name of the server stands for, it cannot send the bridge nearer than
    that, and neither can anyone it sends the bridge to. *)
Theorem a_server_sends_no_nearer_than_where_it_was_reached now reached next later nexts one :
  follow (arrive now reached) next = Follow later -> In one (chain later nexts) ->
  nearer (reached_by (at_place one)) reached = false.
Proof.
  intros F I. destruct (follow_spec _ _ _ F) as [_ [A [_ [M _]]]].
  pose proof (nobody_sends_the_bridge_nearer later nexts one I) as K. rewrite A in K.
  exact (nearer_goes_on _ (reached_by next) _ M K).
Qed.

Theorem a_chain_ends first nexts : length (chain first nexts) <= S (hops first).
Proof.
  revert first. induction nexts as [|[reached next] rest IH]; intros first; cbn [chain length]; [lia|].
  destruct (nearer reached (reached_by (at_place first))); cbn [length]; [lia|].
  destruct (follow (arrive first reached) next) as [later|why] eqn:F; cbn [length]; [|lia].
  destruct (follow_spec _ _ _ F) as [H _]. change (hops first = S (hops later)) in H.
  specialize (IH later). lia.
Qed.

(** A server may move the bridge within its own origin, token and all. *)
Theorem a_move_within_the_origin_keeps_the_token now next rest :
  hops now = S rest -> origin_of next = origin_of (at_place now) ->
  reached_by next = reached_by (at_place now) ->
  follow now next = Follow (Request next (carries now) rest).
Proof.
  intros H O P. unfold follow. rewrite H, O, P.
  cbn beta iota. assert (Same : same_origin (origin_of (at_place now)) (origin_of (at_place now)) = true)
    by (apply same_origin_iff; reflexivity).
  assert (Stays : nearer (reached_by (at_place now)) (reached_by (at_place now)) = false)
    by (destruct (reached_by (at_place now)); reflexivity).
  rewrite Same, Stays, andb_true_r, andb_negb_r. reflexivity.
Qed.

End Follow.

Section Enter.

(** The comparison that the caller gives may take the same time for every
    token. *)
Variable text : Type.
Variable same_text : text -> text -> bool.
Hypothesis same_text_iff : forall one other, same_text one other = true <-> one = other.

(** [asks_rightly]: with the method of the door. [from_a_page]: a browser calls
    for a web page. [said]: every token in the call. *)
Record call := Call { asks_rightly : bool; from_a_page : bool; said : list text }.

Inductive entry := Comes_in | Other_method | Web_page | Unknown_caller.

(** [token] is [None] for a door that the operator left open to this computer. *)
Definition enter (token : option text) (one : call) : entry :=
  if negb (asks_rightly one) then Other_method
  else if from_a_page one then Web_page
  else
    match token with
    | None => Comes_in
    | Some token =>
      match said one with
      | [] => Unknown_caller
      | first :: rest => if forallb (same_text token) (first :: rest) then Comes_in else Unknown_caller
      end
    end.

(** Who comes in: a caller that asks rightly, not for a web page, and that says
    the token, if the door has one, and nothing else in its place. *)
Theorem who_comes_in token one :
  enter token one = Comes_in <->
  asks_rightly one = true /\ from_a_page one = false /\
  match token with
  | None => True
  | Some token => said one <> [] /\ Forall (fun word => word = token) (said one)
  end.
Proof.
  unfold enter. destruct (asks_rightly one); cbn [negb];
    [|split; [discriminate|intros [H _]; discriminate H]].
  destruct (from_a_page one); [split; [discriminate|intros [_ [H _]]; discriminate H]|].
  destruct token as [token|]; [|split; intros _; [repeat split|reflexivity]].
  destruct (said one) as [|first rest].
  - split; [discriminate|]. intros [_ [_ [H _]]]. exfalso. apply H. reflexivity.
  - assert (E : forallb (same_text token) (first :: rest) = true <->
                Forall (fun word => word = token) (first :: rest)).
    { split; intros A.
      - apply Forall_forall. intros word M. symmetry. apply same_text_iff.
        exact (proj1 (forallb_forall _ _) A word M).
      - apply forallb_forall. intros word M. apply same_text_iff. symmetry.
        exact (proj1 (Forall_forall _ _) A word M). }
    destruct (forallb (same_text token) (first :: rest)) eqn:F.
    + split; [intros _|intros _; reflexivity].
      split; [reflexivity|]. split; [reflexivity|]. split; [discriminate|].
      apply (proj1 E). congruence.
    + split; [discriminate|]. intros [_ [_ [_ H]]]. pose proof (proj2 E H) as G. congruence.
Qed.

End Enter.
