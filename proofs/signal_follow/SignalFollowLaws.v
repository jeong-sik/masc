(** Where the signal bridge follows an answer that sends it to another
    address (add-on OCaml RFC #60623, layer 6). The operator writes one address
    and may give a token for it. The server that answers there chooses the
    next one.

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

(** [public]: the internet reaches every address that the host stands for. The
    bridge connects to one of the addresses that were looked at. *)
Record place := Place { origin_of : origin; public : bool }.

(** [carries]: the request has the operator's token. [hops]: how many more
    answers may send it on. *)
Record request := Request { at_place : place; carries : bool; hops : nat }.

Inductive refusal := Too_many_hops | Leaves_https | Reaches_inside.
Inductive step := Follow (later : request) | Refuse (why : refusal).

Definition same_origin (one other : origin) : bool :=
  Bool.eqb (secure one) (secure other) && same_name (host one) (host other) && (port one =? port other).

(** A token that was left behind is not taken up again, so another server
    cannot send the bridge back with it to a path of its choice. *)
Definition follow (now : request) (next : place) : step :=
  match hops now with
  | 0 => Refuse Too_many_hops
  | S rest =>
    if secure (origin_of (at_place now)) && negb (secure (origin_of next)) then Refuse Leaves_https
    else if public (at_place now) && negb (public next) then Refuse Reaches_inside
    else Follow (Request next (carries now && same_origin (origin_of (at_place now)) (origin_of next)) rest)
  end.

Fixpoint chain (now : request) (nexts : list place) : list request :=
  now ::
  match nexts with
  | [] => []
  | next :: rest =>
    match follow now next with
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

Lemma follow_spec now next later : follow now next = Follow later ->
  hops now = S (hops later) /\ at_place later = next /\
  (secure (origin_of (at_place now)) = true -> secure (origin_of next) = true) /\
  (public (at_place now) = true -> public next = true) /\
  (carries later = true -> carries now = true /\ origin_of (at_place now) = origin_of next).
Proof.
  unfold follow. destruct (hops now) as [|rest]; [discriminate|].
  destruct (secure (origin_of (at_place now)) && negb (secure (origin_of next))) eqn:H; [discriminate|].
  destruct (public (at_place now) && negb (public next)) eqn:I; [discriminate|].
  intros E. injection E as E. subst later. cbn [hops at_place carries].
  split; [reflexivity|]. split; [reflexivity|]. split; [|split].
  - intros T. rewrite T in H. destruct (secure (origin_of next)); [reflexivity|discriminate H].
  - intros T. rewrite T in I. destruct (public next); [reflexivity|discriminate I].
  - intros C. apply andb_true_iff in C. destruct C as [C O].
    split; [exact C|]. apply same_origin_iff. exact O.
Qed.

Lemma chain_keeps (P : request -> Prop) :
  (forall now next later, P now -> follow now next = Follow later -> P later) ->
  forall nexts now, P now -> forall one, In one (chain now nexts) -> P one.
Proof.
  intros K. induction nexts as [|next rest IH]; intros now H one I.
  - cbn in I. destruct I as [E|[]]. subst one. exact H.
  - cbn [chain In] in I. destruct I as [E|I]; [subst one; exact H|].
    destruct (follow now next) as [later|why] eqn:F; [|destruct I].
    exact (IH later (K now next later H F) one I).
Qed.

(** The token goes to the origin that the operator wrote and to no other. *)
Theorem the_token_stays_with_its_origin first nexts one :
  In one (chain first nexts) -> carries one = true ->
  origin_of (at_place one) = origin_of (at_place first).
Proof.
  intros I C. refine (chain_keeps (fun one => carries one = true ->
    origin_of (at_place one) = origin_of (at_place first)) _ nexts first _ one I C); cbn beta.
  - intros now next later H F Taken. destruct (follow_spec now next later F) as [_ [A [_ [_ T]]]].
    destruct (T Taken) as [Had O]. rewrite A, <- O. exact (H Had).
  - intros _. reflexivity.
Qed.

(** From https the bridge never goes on over http. *)
Theorem an_https_chain_stays_https first nexts one :
  secure (origin_of (at_place first)) = true -> In one (chain first nexts) ->
  secure (origin_of (at_place one)) = true.
Proof.
  intros H I. refine (chain_keeps (fun one => secure (origin_of (at_place one)) = true) _ nexts first H one I).
  cbn beta. intros now next later Held F. destruct (follow_spec now next later F) as [_ [A [T _]]].
  rewrite A. exact (T Held).
Qed.

(** A server on the internet cannot send the bridge to an address inside the
    operator's network. *)
Theorem nobody_outside_reaches_inside first nexts one :
  public (at_place first) = true -> In one (chain first nexts) -> public (at_place one) = true.
Proof.
  intros H I. refine (chain_keeps (fun one => public (at_place one) = true) _ nexts first H one I).
  cbn beta. intros now next later Held F. destruct (follow_spec now next later F) as [_ [A [_ [T _]]]].
  rewrite A. exact (T Held).
Qed.

Theorem a_chain_ends first nexts : length (chain first nexts) <= S (hops first).
Proof.
  revert first. induction nexts as [|next rest IH]; intros first; cbn [chain length]; [lia|].
  destruct (follow first next) as [later|why] eqn:F; cbn [length]; [|lia].
  destruct (follow_spec first next later F) as [H _]. specialize (IH later). lia.
Qed.

(** A server may move the bridge within its own origin, token and all. *)
Theorem a_move_within_the_origin_keeps_the_token now next rest :
  hops now = S rest -> origin_of next = origin_of (at_place now) ->
  public next = public (at_place now) ->
  follow now next = Follow (Request next (carries now) rest).
Proof.
  intros H O P. unfold follow. rewrite H, O, P.
  cbn beta iota. assert (Same : same_origin (origin_of (at_place now)) (origin_of (at_place now)) = true)
    by (apply same_origin_iff; reflexivity).
  rewrite Same, andb_true_r, !andb_negb_r. reflexivity.
Qed.

End Follow.
