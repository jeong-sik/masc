(** Which Space of the ego browser a worker opens.

    A Space is a set of tabs in one browser Profile. The operator has Spaces of
    their own, with their tabs in them. An installation declares the one Space
    its worker serves: an agent Space by number, a Space the operator made by
    number, or a Space by name in a Profile.

    The host reads what ego lists and says what it read. The rules say what may
    be opened, made or claimed, and what ego has to answer before the worker
    serves it. *)

From Stdlib Require Import Bool List PeanoNat String.
Import ListNotations.

(** ---- What an installation declares ---- *)

Record profiled := { name : string; profile_id : string }.

Inductive admission :=
  | Agent_space (id : nat)  (** An agent Space, by its number. *)
  | Claim_operator_space (id : nat)
      (** A Space the operator made. Naming its number lets the Keeper claim it. *)
  | Profiled_space (which : profiled).
      (** The Space of that name in that Profile, made there when there is none. *)

(** ---- Whose Space it is ---- *)

Inductive space_owner := Agent_owner | Handed_to_operator | Operator_owner.

(** A Space the agent handed over is still the agent's. *)
Definition an_agents (whose : space_owner) : bool :=
  match whose with
  | Agent_owner | Handed_to_operator => true
  | Operator_owner => false
  end.

(** ---- The first look, before anything is opened ---- *)

(** One Space that ego lists under the declared name or number. *)
Inductive seen :=
  | Operators_own (id : nat)
  | An_agents_own
  | Not_readable.  (** Its number or its owner cannot be read. *)

Inductive look (why : Type) :=
  | None_listed
  | Only_an_agents  (** Every one that ego lists is the agent's. *)
  | User_owned_matches (ids : list nat)
  | Listing_unavailable (reason : why).
Arguments None_listed {why}.
Arguments Only_an_agents {why}.
Arguments User_owned_matches {why} ids.
Arguments Listing_unavailable {why} reason.

Fixpoint operators_among (rows : list seen) : list nat :=
  match rows with
  | [] => []
  | Operators_own id :: rest => id :: operators_among rest
  | An_agents_own :: rest => operators_among rest
  | Not_readable :: rest => operators_among rest
  end.

Fixpoint any_not_readable (rows : list seen) : bool :=
  match rows with
  | [] => false
  | Not_readable :: _ => true
  | Operators_own _ :: rest => any_not_readable rest
  | An_agents_own :: rest => any_not_readable rest
  end.

Definition looked {why : Type} (not_readable : why) (rows : list seen) : look why :=
  match operators_among rows with
  | first :: rest => User_owned_matches (first :: rest)
  | [] =>
      if any_not_readable rows then Listing_unavailable not_readable
      else match rows with [] => None_listed | _ :: _ => Only_an_agents end
  end.

Inductive beginning (why : Type) :=
  | Go_on
  | Wait_for_a_claim (ids : list nat)
      (** The operator holds the declared Space. The Keeper may claim it. *)
  | The_operators  (** It is the operator's, and the declaration does not name it as such. *)
  | Owner_not_known (reason : why).
Arguments Go_on {why}.
Arguments Wait_for_a_claim {why} ids.
Arguments The_operators {why}.
Arguments Owner_not_known {why} reason.

(** Opening a Space of the operator by its number ends the ego process, so by
    number nothing goes on without a readable list. By name the list is read
    once more, by [by_name]. *)
Definition before_opening {why : Type} (declared : admission) (found : look why) : beginning why :=
  match found with
  | None_listed => Go_on
  | Only_an_agents => Go_on
  | User_owned_matches ids =>
      match declared with
      | Claim_operator_space _ => Wait_for_a_claim ids
      | Agent_space _ => The_operators
      | Profiled_space _ => The_operators
      end
  | Listing_unavailable reason =>
      match declared with
      | Profiled_space _ => Go_on
      | Agent_space _ => Owner_not_known reason
      | Claim_operator_space _ => Owner_not_known reason
      end
  end.

(** ---- What is asked of ego ---- *)

Inductive opening :=
  | Open_number (id : nat)
  | Make (which : profiled).  (** Ego makes the Space of this name in this Profile. *)

Inductive first_move :=
  | Read_the_name (which : profiled)  (** What ego lists under this name decides. *)
  | Open_at_once (what : opening).

Definition to_open (declared : admission) : first_move :=
  match declared with
  | Agent_space id => Open_at_once (Open_number id)
  | Claim_operator_space id => Open_at_once (Open_number id)
  | Profiled_space which => Read_the_name which
  end.

(** A Space that ego lists under the declared name. *)
Record listed := { listed_id : nat; listed_profile : string; listed_owner : space_owner }.

Inductive by_the_name :=
  | Open_it (what : opening)
  | Belongs_to_the_operator
  | Lives_in_profile (actual : string)
  | More_than_one.

Definition by_name (which : profiled) (rows : list listed) : by_the_name :=
  match rows with
  | [] => Open_it (Make which)
  | [only] =>
      if an_agents (listed_owner only) then
        if String.eqb (listed_profile only) (profile_id which)
        then Open_it (Open_number (listed_id only))
        else Lives_in_profile (listed_profile only)
      else Belongs_to_the_operator
  | _ :: _ :: _ => More_than_one
  end.

(** ---- What ego answered ---- *)

Inductive mismatch := Another_number | Another_name.

Definition other_than_asked (declared : admission) (asked : opening) (id : nat) (called : string)
    : option mismatch :=
  let number := match asked with
    | Open_number wanted => Nat.eqb wanted id
    | Make _ => true
    end in
  if number then
    match declared with
    | Profiled_space which => if String.eqb (name which) called then None else Some Another_name
    | Agent_space _ => None
    | Claim_operator_space _ => None
    end
  else Some Another_number.

(** The Profiles ego lists for the number it answered, once it is open. *)
Inductive home := At_home | In_profile (actual : string) | Not_listed | Listed_more_than_once.

Definition where_it_lives (which : profiled) (profiles : list string) : home :=
  match profiles with
  | [actual] => if String.eqb actual (profile_id which) then At_home else In_profile actual
  | [] => Not_listed
  | _ :: _ :: _ => Listed_more_than_once
  end.

(** ---- A Space that its worker is asked to take back ---- *)

(** Whether a Space that the operator holds may be claimed. *)
Inductive claiming :=
  | Claim (id : nat)
  | Not_declared  (** The declaration does not name this Space as the operator's. *)
  | No_number
  | Several.

Definition to_claim (declared : admission) (ids : list nat) : claiming :=
  match ids with
  | [] => No_number
  | [id] =>
      match declared with
      | Claim_operator_space named => if Nat.eqb named id then Claim id else Not_declared
      | Agent_space _ => Not_declared
      | Profiled_space _ => Not_declared
      end
  | _ :: _ :: _ => Several
  end.

(** What ego answered to a claim: the same number, held by an agent now. *)
Definition is_claimed (wanted id : nat) (whose : option space_owner) : bool :=
  Nat.eqb wanted id
  && match whose with
     | Some Agent_owner => true
     | Some Handed_to_operator => false
     | Some Operator_owner => false
     | None => false
     end.

(** The reason that a worker gave when its connection ended is about that moment.
    Since then the operator may have closed the Space, taken it or given it back.
    So the worker looks once more, and what it finds then decides. *)
Inductive taking_back (why : Type) :=
  | The_operator_has_it (can : claiming)
  | Open_it_again
  | Its_number_is_gone (id : nat)
  | Not_looked_up (reason : why).
Arguments The_operator_has_it {why} can.
Arguments Open_it_again {why}.
Arguments Its_number_is_gone {why} id.
Arguments Not_looked_up {why} reason.

Definition to_take_back {why : Type} (declared : admission) (found : look why) : taking_back why :=
  match found with
  | None_listed =>
      match declared with
      | Profiled_space _ => Open_it_again
      | Agent_space id => Its_number_is_gone id
      | Claim_operator_space id => Its_number_is_gone id
      end
  | Only_an_agents => Open_it_again
  | User_owned_matches ids => The_operator_has_it (to_claim declared ids)
  | Listing_unavailable reason => Not_looked_up reason
  end.

(** ---- One start of a worker, whatever ego answers ---- *)

(** Everything ego can answer while a worker starts. Between two answers the
    operator may have moved, closed or taken anything, so no answer is assumed
    to agree with another. *)
Record answers := {
  first_list : look unit;
  under_the_name : option (list listed);  (** [None]: the list could not be read. *)
  its_id : nat;
  its_name : string;
  its_owner : option space_owner;  (** [None]: a word that names no owner. *)
  its_profiles : option (list string) }.

Definition asked_for (declared : admission) (ego : answers) : option opening :=
  match before_opening declared (first_list ego) with
  | Go_on =>
      match to_open declared with
      | Open_at_once what => Some what
      | Read_the_name which =>
          match under_the_name ego with
          | None => None
          | Some rows => match by_name which rows with Open_it what => Some what | _ => None end
          end
      end
  | _ => None
  end.

Definition serves (declared : admission) (ego : answers) : bool :=
  match asked_for declared ego with
  | None => false
  | Some what =>
      match other_than_asked declared what (its_id ego) (its_name ego) with
      | Some _ => false
      | None =>
          match declared with
          | Profiled_space which =>
              match its_profiles ego with
              | Some profiles =>
                  match where_it_lives which profiles with At_home => true | _ => false end
              | None => false
              end
          | _ => true
          end
          && match its_owner ego with Some whose => an_agents whose | None => false end
      end
  end.

(** ---- What the operator can count on ---- *)

(** A Space changes from the operator to the agent only when the installation
    named that very Space as the operator's. *)
Theorem only_a_named_space_is_claimed :
  forall (why : Type) declared (found : look why) id,
    to_take_back declared found = The_operator_has_it (Claim id) ->
    declared = Claim_operator_space id /\ found = User_owned_matches [id].
Proof.
  intros why declared found id H. destruct found as [| |ids|reason]; cbn in H; try discriminate H;
    [destruct declared; discriminate H|]. injection H as H. unfold to_claim in H.
  destruct ids as [|one [|two rest]]; try discriminate H.
  destruct declared as [n|n|which]; try discriminate H.
  destruct (Nat.eqb n one) eqn:E; [|discriminate H].
  apply Nat.eqb_eq in E. subst n. injection H as ->. split; reflexivity.
Qed.

Lemma operators_among_all : forall rows id, In (Operators_own id) rows -> In id (operators_among rows).
Proof.
  induction rows as [|row rest IH]; intros id H; [destruct H|].
  destruct H as [->|H]; [left; reflexivity|].
  destruct row; cbn; [right|..]; apply IH; exact H.
Qed.

(** When ego lists the declared Space as the operator's, the worker opens
    nothing and makes nothing. *)
Theorem an_operators_space_is_never_opened :
  forall declared ego rows id,
    first_list ego = looked tt rows -> In (Operators_own id) rows -> asked_for declared ego = None.
Proof.
  intros declared ego rows id Hlist Hin.
  pose proof (operators_among_all rows id Hin) as H.
  unfold asked_for. rewrite Hlist. unfold looked.
  destruct (operators_among rows) as [|first rest]; [destruct H|].
  destruct declared; reflexivity.
Qed.

Lemma operators_among_only : forall rows id, In id (operators_among rows) -> In (Operators_own id) rows.
Proof.
  induction rows as [|row rest IH]; intros id H; [destruct H|].
  destruct row; cbn in H; [destruct H as [->|H]; [left; reflexivity|]| |]; right; apply IH; exact H.
Qed.

(** The Keeper is told of every Space of the operator that ego lists under the
    declaration, and of no other. *)
Theorem every_operators_space_is_told :
  forall (why : Type) (not_readable : why) rows id,
    In (Operators_own id) rows <->
    exists ids, looked not_readable rows = User_owned_matches ids /\ In id ids.
Proof.
  intros why not_readable rows id. unfold looked. split.
  - intros H. pose proof (operators_among_all rows id H) as A.
    destruct (operators_among rows) as [|first rest]; [destruct A|].
    exists (first :: rest). split; [reflexivity | exact A].
  - intros (ids & E & H). apply operators_among_only.
    destruct (operators_among rows) as [|first rest].
    + destruct (any_not_readable rows); [discriminate E | destruct rows; discriminate E].
    + injection E as <-. exact H.
Qed.

(** A Space that the installation named as the operator's, and that ego lists as
    such, waits for the Keeper, and the Keeper can claim it. *)
Theorem a_named_space_can_be_claimed :
  forall (why : Type) (not_readable : why) id,
    let found := looked not_readable [Operators_own id] in
    before_opening (Claim_operator_space id) found = Wait_for_a_claim [id]
    /\ to_take_back (Claim_operator_space id) found = The_operator_has_it (Claim id).
Proof.
  intros why not_readable id. split; [reflexivity|]. cbn. rewrite Nat.eqb_refl. reflexivity.
Qed.

(** A Space that is declared by its name comes back as soon as the operator holds
    none of that name, whatever the worker said when its connection ended. *)
Theorem a_name_comes_back_once_the_operator_lets_it_go :
  forall (why : Type) (not_readable : why) which rows,
    any_not_readable rows = false ->
    to_take_back (Profiled_space which) (looked not_readable rows) = Open_it_again
    <-> forall id, ~ In (Operators_own id) rows.
Proof.
  intros why not_readable which rows Readable. unfold looked. rewrite Readable.
  destruct (operators_among rows) as [|first rest] eqn:F; split.
  - intros _ id I. pose proof (operators_among_all rows id I) as A. rewrite F in A. destruct A.
  - intros _. destruct rows; reflexivity.
  - intros H. discriminate H.
  - intros None_held. exfalso. apply (None_held first). apply operators_among_only. rewrite F. left. reflexivity.
Qed.

(** The operator may take the name between the two looks. The second one
    refuses it too. *)
Theorem a_name_the_operator_took_is_not_opened :
  forall which ego rows one,
    under_the_name ego = Some rows -> In one rows -> listed_owner one = Operator_owner ->
    asked_for (Profiled_space which) ego = None.
Proof.
  intros which ego rows one Hrows Hin Hown. unfold asked_for.
  destruct (before_opening (Profiled_space which) (first_list ego)); try reflexivity.
  cbn [to_open]. rewrite Hrows.
  destruct rows as [|only [|two rest]]; [destruct Hin| |reflexivity].
  destruct Hin as [->|[]]. unfold by_name. rewrite Hown. reflexivity.
Qed.

(** A list that cannot be read opens nothing. *)
Theorem nothing_is_opened_blindly :
  forall declared ego reason,
    first_list ego = Listing_unavailable reason -> under_the_name ego = None ->
    asked_for declared ego = None.
Proof.
  intros declared ego reason Hfirst Hname. unfold asked_for. rewrite Hfirst.
  destruct declared; cbn; [reflexivity | reflexivity | rewrite Hname; reflexivity].
Qed.

(** A Space is made only under the declared name, in the declared Profile, and
    only when ego lists none of that name. *)
Theorem a_space_is_made_only_where_there_is_none :
  forall declared ego which,
    asked_for declared ego = Some (Make which) ->
    declared = Profiled_space which /\ under_the_name ego = Some [].
Proof.
  intros declared ego which. unfold asked_for.
  destruct (before_opening declared (first_list ego)); try discriminate.
  destruct declared as [n|n|p]; cbn [to_open]; try discriminate.
  destruct (under_the_name ego) as [rows|]; [|discriminate].
  destruct rows as [|only [|two rest]]; cbn [by_name].
  - intros H. injection H as ->. split; reflexivity.
  - destruct (an_agents (listed_owner only)); [|discriminate].
    destruct (String.eqb (listed_profile only) (profile_id p)); discriminate.
  - discriminate.
Qed.

(** What the installation asked for, in the words of the declaration. *)
Definition is_the_declared (declared : admission) (ego : answers) : Prop :=
  match declared with
  | Agent_space id => its_id ego = id
  | Claim_operator_space id => its_id ego = id
  | Profiled_space which => its_name ego = name which /\ its_profiles ego = Some [profile_id which]
  end.

(** A worker serves the declared Space and no other, and never one the operator
    holds. No answer of ego makes it take a replacement. *)
Theorem a_worker_serves_only_the_declared_space :
  forall declared ego,
    serves declared ego = true ->
    is_the_declared declared ego
    /\ exists whose, its_owner ego = Some whose /\ whose <> Operator_owner.
Proof.
  intros declared ego. unfold serves.
  destruct (asked_for declared ego) as [what|] eqn:A; [|discriminate].
  destruct (other_than_asked declared what (its_id ego) (its_name ego)) eqn:M; [discriminate|].
  intros H. apply andb_true_iff in H. destruct H as [Hhome Hown]. split.
  - unfold other_than_asked in M.
    destruct declared as [n|n|which]; cbn [is_the_declared].
    + unfold asked_for in A. destruct (before_opening (Agent_space n) (first_list ego)); try discriminate A.
      cbn in A. injection A as <-. destruct (Nat.eqb n (its_id ego)) eqn:E; [|discriminate M].
      symmetry. apply Nat.eqb_eq. exact E.
    + unfold asked_for in A.
      destruct (before_opening (Claim_operator_space n) (first_list ego)); try discriminate A.
      cbn in A. injection A as <-. destruct (Nat.eqb n (its_id ego)) eqn:E; [|discriminate M].
      symmetry. apply Nat.eqb_eq. exact E.
    + split.
      * destruct (match what with Open_number wanted => Nat.eqb wanted (its_id ego) | Make _ => true end);
          [|discriminate M].
        destruct (String.eqb (name which) (its_name ego)) eqn:E; [|discriminate M].
        symmetry. apply String.eqb_eq. exact E.
      * destruct (its_profiles ego) as [profiles|]; [|discriminate Hhome].
        unfold where_it_lives in Hhome. destruct profiles as [|actual [|two rest]]; try discriminate Hhome.
        destruct (String.eqb actual (profile_id which)) eqn:E; [|discriminate Hhome].
        apply String.eqb_eq in E. subst actual. reflexivity.
  - destruct (its_owner ego) as [whose|]; [|discriminate Hown].
    exists whose. split; [reflexivity|]. intros ->. discriminate Hown.
Qed.

(** What is opened again, a worker that starts would open too. A number that ego
    does not list is not looked for under another number or a name. *)
Theorem only_what_may_be_opened_is_opened_again :
  forall (why : Type) declared (found : look why),
    to_take_back declared found = Open_it_again ->
    before_opening declared found = Go_on
    /\ (found = None_listed -> exists which, declared = Profiled_space which).
Proof.
  intros why declared found H. destruct found as [| |ids|reason]; cbn in H; try discriminate H.
  - destruct declared as [n|n|which]; try discriminate H. split; [reflexivity|]. intros _. exists which. reflexivity.
  - split; [reflexivity|]. intros E. discriminate E.
Qed.

(** The rules are not so strict that nothing opens: a declared Space that is
    there, in its Profile and with the agent, is served. *)
Theorem a_space_that_is_there_is_served :
  forall which id whose,
    an_agents whose = true ->
    serves (Profiled_space which)
      {| first_list := Only_an_agents;
         under_the_name :=
           Some [{| listed_id := id; listed_profile := profile_id which; listed_owner := whose |}];
         its_id := id; its_name := name which; its_owner := Some whose;
         its_profiles := Some [profile_id which] |} = true.
Proof.
  intros which id whose H. unfold serves, asked_for. cbn. rewrite H.
  rewrite String.eqb_refl. cbn. unfold other_than_asked.
  rewrite Nat.eqb_refl, String.eqb_refl. reflexivity.
Qed.
