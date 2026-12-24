(** From one browser task of a caller to the next one.

    The worker of an installation lists its connection while the task goes on.
    The host reads that list, and asks the worker about its Space before it gives
    a connection that was there already. An installation whose worker lists
    nobody makes room for a new one, and the new worker opens the Space by the
    same name.

    A Space that the operator holds comes back by a claim. The part after that
    follows the worker from one take_over to the next.

    An answer also says whether the last key, button or touch was let go. The last
    part holds that word against what is said of the command itself. *)

From Stdlib Require Import Bool List PeanoNat String.
From MascBrowserInput Require BrowserInputLaws.
From MascBrowserOpening Require BrowserOpeningLaws.
From MascBrowserSpace Require BrowserSpaceLaws.
From MascBrowserOutcome Require Import BrowserOutcomeLaws.
Import ListNotations.
Module I := BrowserInputLaws.
Module P := BrowserOpeningLaws.
Module S := BrowserSpaceLaws.

(** What the host reads of a worker for its Space. *)
Definition read_of {receipt : Type} (its : connection receipt) : P.listing (finishing receipt) :=
  match its with
  | Listed now => P.One_connection now
  | Over _ => P.No_connection
  end.

(** The host says that an installation serves nobody only after it read so and
    was told to have it replaced. [commands] is all that its worker did. Some of
    it may have come after the host read. *)
Definition was_read_empty {receipt : Type} (commands : list (command receipt)) : Prop :=
  exists earlier later so_far,
    commands = earlier ++ later /\ P.to_answer so_far false (read_of (life earlier)) = P.Have_it_replaced.

Lemma what_was_read_empty_is_over : forall (receipt : Type) (commands : list (command receipt)),
  was_read_empty commands -> exists why, life commands = Over why.
Proof.
  intros receipt commands (earlier & later & so_far & -> & H).
  destruct (life earlier) as [now|why] eqn:L; [destruct so_far; discriminate H|].
  exists why. unfold life, life_under in *. rewrite fold_left_app, L. apply over_is_over.
Qed.

Section Opening_again.
Context {id through reason receipt : Type}.
Abbreviation installed := (P.installation id through reason string string).
Abbreviation decide := (P.decide String.eqb String.eqb).
Abbreviation bears := (P.bears String.eqb).

(** No installation that this caller may read has ended. Beside one that has,
    no command is served and nothing starts. *)
Definition none_has_failed (all : list installed) : Prop :=
  forall other why, In other all -> P.can_be_read other = true -> P.stands other <> P.Ended why.

(** Nobody but [one] bears the name. *)
Definition bears_it_alone (called : string) (one : installed) (all : list installed) : Prop :=
  forall other, In other all -> bears called other = true -> P.is_here other = true -> other = one.

(** The Profile that a new installation gets: the one the caller named, or the
    only one that the operator's own Spaces are in. *)
Definition leads_to (asked : option string) (all : list installed) (home : string) : Prop :=
  match asked with
  | Some named => named = home
  | None =>
      (exists other its_name, In other all /\ P.may_lend other = true /\ P.space other = Some (its_name, home))
      /\ forall other its_name elsewhere,
           In other all -> P.may_lend other = true -> P.space other = Some (its_name, elsewhere) ->
           elsewhere = home
  end.

Lemma nothing_is_left_over : forall all,
  none_has_failed all -> find P.is_left_over (filter P.is_here all) = None.
Proof.
  intros all None_failed. destruct (find P.is_left_over (filter P.is_here all)) as [old|] eqn:L; [|reflexivity].
  exfalso. apply find_some in L. destruct L as (M & T). apply filter_In in M. destruct M as (M & _).
  unfold P.is_left_over in T. apply andb_true_iff in T. destruct T as (T & D).
  apply andb_true_iff in T. destruct T as (_ & R). unfold P.end_of in D.
  destruct (P.stands old) as [its| |why|why| |] eqn:St; try discriminate D. exact (None_failed old why M R St).
Qed.

Lemma no_failure_holds_it_back : forall these,
  none_has_failed these -> P.failed_one these = None.
Proof.
  intros these. induction these as [|first rest IH]; intros None_failed; [reflexivity|]. cbn [P.failed_one].
  assert (Rest : P.failed_one rest = None)
    by (apply IH; intros other why M; exact (None_failed other why (or_intror M))).
  destruct (P.is_the_operators first) eqn:O; [|exact Rest].
  unfold P.end_of. destruct (P.stands first) as [its| |why|why| |] eqn:St; try exact Rest.
  exfalso. unfold P.is_the_operators in O. apply andb_true_iff in O. destruct O as (_ & R).
  exact (None_failed first why (or_introl eq_refl) R St).
Qed.

Lemma the_name_finds_it : forall called (one : installed) all its,
  In one all -> P.stands one = P.Serving its -> bears called one = true -> bears_it_alone called one all ->
  find (bears called) (filter P.is_here all) = Some one.
Proof.
  intros called one all its M St B Alone.
  assert (Here : In one (filter P.is_here all))
    by (apply filter_In; split; [exact M | unfold P.is_here; rewrite St; reflexivity]).
  destruct (find (bears called) (filter P.is_here all)) as [found|] eqn:N.
  - apply find_some in N. destruct N as (F & T). apply filter_In in F. destruct F as (F & H).
    rewrite (Alone found F T H). reflexivity.
  - pose proof (find_none _ _ N one Here) as Z. rewrite Z in B. discriminate B.
Qed.

Lemma each_profile_once : forall these : list installed, NoDup (P.profiles_of String.eqb these).
Proof.
  intros these. induction these as [|first rest IH]; cbn [P.profiles_of]; [constructor|].
  destruct (P.space first) as [(its_name, its)|]; [|exact IH].
  destruct (existsb (String.eqb its) (P.profiles_of String.eqb rest)) eqn:E; [exact IH|].
  constructor; [|exact IH]. intros M.
  assert (T : existsb (String.eqb its) (P.profiles_of String.eqb rest) = true)
    by (apply existsb_exists; exists its; split; [exact M | apply String.eqb_refl]).
  rewrite T in E. discriminate E.
Qed.

(** ---- What a caller and the operator can count on ---- *)

(** The connection that a caller is given can be worked in: when the host read
    the list, its task had not been ended and a Page could be reached in it. *)
Theorem what_is_offered_can_be_worked_in :
  forall (commands : list (command receipt)) before replaced now,
    P.to_answer before replaced (read_of (life commands)) = P.Give now ->
    life commands = Listed now
    /\ still_admitted now The_page = true /\ may_send_the_end now = true.
Proof.
  intros commands before replaced now H. destruct (life commands) as [its|why] eqn:L; cbn in H.
  - destruct before; try discriminate H; injection H as ->;
      (split; [reflexivity | exact (a_listed_connection_can_be_worked_in _ _ _ L)]).
  - destruct before, replaced; discriminate H.
Qed.

(** An installation that serves is stopped for a caller only after a command
    showed that its connection is over. A Space that somebody uses stays. *)
Theorem a_space_in_use_is_never_replaced :
  forall (one : installed) all (commands : list (command receipt)) called asked,
    (forall other, In other all -> P.itself other = P.itself one -> other = one) ->
    (P.serves_nobody one = true -> was_read_empty commands) ->
    decide called asked all = P.Stop_first (P.itself one) true ->
    exists before last after why,
      commands = before ++ last :: after /\ Forall leaves_it_open before /\ shows why last.
Proof.
  intros one all commands called asked Only Read H.
  destruct (P.only_what_a_caller_opened_is_stopped _ _ _ _ _ _ _ H)
    as (found & M & E & _ & _ & (Zf & _)).
  rewrite (Only found M E) in Zf. destruct (what_was_read_empty_is_over _ _ (Read Zf)) as (why & L).
  destruct (a_connection_ends_for_the_reason_it_gives _ _ _ L) as (before & last & after & Split & Open & Shown).
  exists before, last, after, why. split; [exact Split | split; [exact Open | exact Shown]].
Qed.

(** A caller opened a Space, worked in it and ended it. When its name is asked
    for again, the host reads that its worker lists nobody, and the old
    installation goes first. Once it is gone a new one starts, and its worker
    makes the Space anew. When the end did not reach ego and the Space is still
    the agent's, that one is opened again. For either the operator must hold no
    Space of that name. After a task that was ended with Pages kept they do.

    [all]: the installations when the name is asked for. [later]: those that are
    there once the old one is gone. *)
Theorem a_space_that_ended_opens_again :
  forall called (one : installed) all (commands : list (command receipt)) its why asked,
    In one all -> P.stands one = P.Serving its ->
    P.opened_by_a_caller one = true -> P.can_be_read one = true ->
    bears called one = true -> P.another_profile String.eqb asked one = None ->
    bears_it_alone called one all -> none_has_failed all -> life commands = Over why ->
    P.to_answer P.Found_it false (read_of (life commands)) = P.Have_it_replaced
    /\ (P.serves_nobody one = true -> decide called asked all = P.Stop_first (P.itself one) true)
    /\ forall later source home,
         none_has_failed later ->
         (forall other, In other later -> bears called other = true -> P.stands other = P.Removed) ->
         In source later -> P.may_lend source = true -> leads_to asked later home ->
         exists lender,
           decide called asked later = P.Start_with lender home
           /\ let declared := {| S.name := called; S.profile_id := home |} in
              forall ego, S.before_opening (S.Profiled_space declared) (S.first_list ego) = S.Go_on ->
                (S.under_the_name ego = Some [] ->
                   S.asked_for (S.Profiled_space declared) ego = Some (S.Make declared))
                /\ (forall row, S.under_the_name ego = Some [row] ->
                      S.an_agents (S.listed_owner row) = true -> S.listed_profile row = home ->
                      S.asked_for (S.Profiled_space declared) ego = Some (S.Open_number (S.listed_id row))).
Proof.
  intros called one all commands its why asked M St Its R B Same Alone None_failed L.
  split; [rewrite L; reflexivity | split].
  - intros Z. unfold P.decide.
    rewrite (nothing_is_left_over all None_failed), (the_name_finds_it called one all its M St B Alone).
    rewrite R, Same, St, Z, Its. reflexivity.
  - intros later source home None_later Gone I Lends Leads.
    assert (Nobody : find (bears called) (filter P.is_here later) = None).
    { destruct (find (bears called) (filter P.is_here later)) as [found|] eqn:N; [|reflexivity].
      exfalso. apply find_some in N. destruct N as (F & T). apply filter_In in F. destruct F as (F & H).
      unfold P.is_here in H. rewrite (Gone found F T) in H. discriminate H. }
    assert (Here_too : forall other, In other later -> P.may_lend other = true ->
        In other (filter P.may_lend (filter P.is_here later))).
    { intros other O T. apply filter_In. split; [|exact T]. apply filter_In. split; [exact O|].
      unfold P.may_lend, P.is_running in T. apply andb_true_iff in T. destruct T as (_ & T).
      unfold P.is_here. destruct (P.stands other); try discriminate T; reflexivity. }
    assert (Failed : P.failed_one (filter P.is_here later) = None).
    { apply no_failure_holds_it_back. intros other because O. apply filter_In in O.
      exact (None_later other because (proj1 O)). }
    unfold P.decide. rewrite (nothing_is_left_over later None_later), Nobody. unfold P.start. rewrite Failed.
    destruct (filter P.may_lend (filter P.is_here later)) as [|lender more] eqn:F;
      [destruct (Here_too source I Lends)|].
    exists (P.itself lender). split.
    + destruct asked as [named|]; cbn [leads_to] in Leads; [rewrite Leads; reflexivity|].
      destruct Leads as ((other & its_name & O & T & D) & Others).
      assert (Every : P.profiles_of String.eqb (lender :: more) = [home]).
      { apply P.the_only_one_left; [apply each_profile_once | |].
        - apply (P.profiles_are_declared String.eqb String.eqb_eq). exists other, its_name.
          split; [exact (Here_too other O T) | exact D].
        - intros elsewhere E. apply (P.profiles_are_declared String.eqb String.eqb_eq) in E.
          destruct E as (which & name_there & W & D'). rewrite <- F in W.
          apply filter_In in W. destruct W as (W & T'). apply filter_In in W.
          exact (Others which name_there elsewhere (proj1 W) T' D'). }
      rewrite Every. reflexivity.
    + intros ego First. unfold S.asked_for. rewrite First. split.
      * intros Rows. cbn. rewrite Rows. reflexivity.
      * intros row Rows Own Home. cbn. rewrite Rows. cbn. rewrite Own, Home, String.eqb_refl. reflexivity.
Qed.

(** An installation of the operator is not replaced. The caller is sent to its
    worker, and that worker is reached beside every ended Space of a caller. It
    opens the name again exactly when ego lists no Space of the operator under
    it. [rows]: what ego lists of the name when the worker is asked. *)
Theorem the_operators_space_is_asked_back :
  forall called (one : installed) all (commands : list (command receipt)) its why asked reporting,
    In one all -> P.stands one = P.Serving its ->
    P.opened_by_a_caller one = false -> P.can_be_read one = true ->
    bears called one = true -> P.another_profile String.eqb asked one = None ->
    bears_it_alone called one all -> none_has_failed all -> life commands = Over why ->
    P.to_answer P.Found_it false (read_of (life commands)) = P.Have_it_replaced
    /\ (P.serves_nobody one = true ->
        decide called asked all = P.Refuse (P.Operators_serves_nobody (P.itself one)))
    /\ (NoDup reporting -> In one reporting ->
        (forall other, In other reporting -> P.opened_by_a_caller other = false -> other = one) ->
        P.to_ask_back P.opened_by_a_caller reporting = P.Ask one)
    /\ forall home rows,
         S.any_not_readable rows = false ->
         S.to_take_back (S.Profiled_space {| S.name := called; S.profile_id := home |}) (S.looked tt rows)
           = S.Open_it_again
         <-> forall id, ~ In (S.Operators_own id) rows.
Proof.
  intros called one all commands its why asked reporting M St Its R B Same Alone None_failed L.
  split; [rewrite L; reflexivity | split; [|split]].
  - intros Z. unfold P.decide.
    rewrite (nothing_is_left_over all None_failed), (the_name_finds_it called one all its M St B Alone).
    rewrite R, Same, St, Z, Its. reflexivity.
  - intros Once I Only. exact (P.a_callers_ended_space_hides_nobody P.opened_by_a_caller reporting one Once I Its Only).
  - intros home rows Readable. exact (S.a_name_comes_back_once_the_operator_lets_it_go unit tt _ rows Readable).
Qed.

End Opening_again.

(** A worker still lists its connection when ego dropped the Space, or when the
    operator ended its task, while nobody used it. The caller is not given that
    connection. [look]: the worker is asked about its Space first, and in the same
    call its installation is replaced. A Space that ego lists as the agent's, or
    whose list could not be read, is given as it is. *)
Theorem asking_the_worker_settles_a_space_that_was_found :
  forall (receipt : Type) (commands : list (command receipt)) now look replaced,
    life commands = Listed now -> asks_to_end look = None ->
    P.to_answer P.Found_it replaced (read_of (life commands)) = P.Ask_its_worker now
    /\ match seen look with
       | No_longer_listed | Listed_as_the_operators =>
           (exists why, life (commands ++ [look]) = Over why)
           /\ P.to_answer P.Asked_its_worker false (read_of (life (commands ++ [look]))) = P.Have_it_replaced
       | Listed_as_the_agents | Not_learned =>
           still_admitted now The_page = true
           /\ P.to_answer P.Asked_its_worker replaced (read_of (life (commands ++ [look]))) = P.Give now
       end.
Proof.
  intros receipt commands now look replaced L Asks.
  destruct (a_listed_connection_can_be_worked_in _ _ _ L) as (Reached & Open).
  assert (Next : life (commands ++ [look]) = serve_one after_a_command (Listed now) look)
    by (unfold life, life_under in *; rewrite fold_left_app, L; reflexivity).
  split; [rewrite L; reflexivity|]. rewrite Next. unfold serve_one, task_after. rewrite Asks.
  destruct now as [| |closed its]; try discriminate Open.
  destruct (seen look); cbn; (split; [first [exact Reached | eexists; reflexivity] | reflexivity]).
Qed.

(** ---- The same, in one case ---- *)

Definition the_operators : P.installation nat unit unit string string :=
  {| P.itself := 1; P.opened_by_a_caller := false; P.can_be_read := true; P.serves_nobody := false;
     P.stands := P.Serving tt; P.space := Some ("shared", "Work")%string |}.
Definition a_callers (found_empty : bool) : P.installation nat unit unit string string :=
  {| P.itself := 2; P.opened_by_a_caller := true; P.can_be_read := true; P.serves_nobody := found_empty;
     P.stands := P.Serving tt; P.space := Some ("notes", "Work")%string |}.
Definition the_task : list (command unit) :=
  [ {| asks_to_end := None; seen := Not_learned |};
    {| asks_to_end := Some (Confirmed true tt); seen := Not_learned |} ].
Definition ego_without_it : S.answers :=
  {| S.first_list := S.None_listed; S.under_the_name := Some []; S.its_id := 7;
     S.its_name := "notes"; S.its_owner := Some S.Agent_owner; S.its_profiles := Some ["Work"%string] |}.

Example a_finished_space_makes_room_and_opens_anew :
  let ask := P.decide String.eqb String.eqb "notes"%string None in
  let declared := S.Profiled_space {| S.name := "notes"; S.profile_id := "Work" |} in
  ask [the_operators; a_callers false] = P.Wait_for 2
  /\ P.to_answer P.Found_it false (read_of (life the_task)) = P.Have_it_replaced
  /\ ask [the_operators; a_callers true] = P.Stop_first 2 true
  /\ ask [the_operators] = P.Start_with 1 "Work"%string
  /\ S.serves declared ego_without_it = true.
Proof. repeat split. Qed.

(** ego dropped the Space while nobody used it, and the worker still lists it. *)
Example a_dropped_space_opens_anew_in_one_call :
  let look := {| asks_to_end := None; seen := No_longer_listed |} : command unit in
  let used := [ {| asks_to_end := None; seen := Not_learned |} ] in
  P.to_answer P.Found_it false (read_of (life used)) = P.Ask_its_worker Working
  /\ P.to_answer P.Asked_its_worker false (read_of (life (used ++ [look]))) = P.Have_it_replaced
  /\ P.to_answer P.Started_it true (read_of (life (receipt := unit) [])) = P.Give Working.
Proof. repeat split. Qed.

(** A worker that ends a connection only when ego dropped the Space keeps the
    one of a task that was ended with Pages kept. A caller is given it every
    time, and no Page is reached in it. *)
Example by_the_list_alone_a_finished_connection_is_given :
  let by_the_list := fun (_ : finishing unit) (seen : sighting) =>
    match seen with
    | No_longer_listed => Its_space_is_gone
    | Listed_as_the_agents | Listed_as_the_operators | Not_learned => Goes_on
    end in
  let kept := [ {| asks_to_end := Some (Confirmed false tt); seen := Not_learned |};
                {| asks_to_end := None; seen := Listed_as_the_operators |} ] in
  P.to_answer P.Asked_its_worker false (read_of (life_under by_the_list kept)) = P.Give (Ended false tt)
  /\ still_admitted (Ended false tt) The_page = false.
Proof. split; reflexivity. Qed.

(** ---- A Space of the operator that a take_over asks back ---- *)

(** What the run that claims a Space gave: a Space and its holder, as ego
    answered, or nothing that can be read. *)
Inductive claim_answer :=
  | Ego_named (id : nat) (whose : option S.space_owner)
  | Ego_gave_nothing (how : run_end).

(** The rules for Spaces say whether that is the Space that was asked for. *)
Definition run_of (wanted : nat) (given : claim_answer) : claim_run nat :=
  match given with
  | Ego_named id whose => Ego_answered (S.is_claimed wanted id whose) id
  | Ego_gave_nothing how => No_answer how
  end.

(** One take_over. [the_list]: what ego lists when it begins. [given]: what the
    claim gives, if one is sent. *)
Record take_over (why : Type) := { the_list : S.look why; given : claim_answer }.
Arguments the_list {why}. Arguments given {why}.

(** What a take_over did. *)
Inductive took :=
  | It_is_opened_again  (** The agent may open the Space, so no claim is sent. *)
  | It_was_claimed (went : claimed nat)
  | It_was_refused.  (** The declaration or the list does not allow a claim. *)

(** Where a worker stands while nobody serves its Space. *)
Inductive standing :=
  | Can_be_asked  (** It published why, and it serves the next take_over. *)
  | Starts_again.  (** It published nothing, so it refuses every take_over. *)

(** [A_start]: the worker went to read ego's list and to open the Space. Whatever
    came of it, it says again why nobody serves the Space: at once, or when the
    connection that it opened has ended. *)
Inductive happens (why : Type) :=
  | A_take_over (one : take_over why)
  | A_start.
Arguments A_take_over {why} one. Arguments A_start {why}.

Section Asked_back.
Context {why : Type}.
Variable declared : S.admission.
Variable starts_again_after : told -> bool.

Definition take (one : take_over why) : took :=
  match S.to_take_back declared (the_list one) with
  | S.Open_it_again => It_is_opened_again
  | S.The_operator_has_it (S.Claim wanted) => It_was_claimed (after_a_claim (run_of wanted (given one)))
  | S.The_operator_has_it (S.Not_declared | S.No_number | S.Several) => It_was_refused
  | S.Its_number_is_gone _ | S.Not_looked_up _ => It_was_refused
  end.

(** The number that a claim is sent for, if one is. *)
Definition sends (one : take_over why) : option nat :=
  match S.to_take_back declared (the_list one) with
  | S.The_operator_has_it (S.Claim wanted) => Some wanted
  | S.The_operator_has_it (S.Not_declared | S.No_number | S.Several) => None
  | S.Open_it_again | S.Its_number_is_gone _ | S.Not_looked_up _ => None
  end.

(** What the Keeper is told when the Space did not come back. *)
Definition is_told (one : take_over why) : option told :=
  match take one with
  | It_was_claimed (Not_confirmed what) => Some what
  | It_was_refused => Some Nothing_done
  | It_is_opened_again | It_was_claimed (Claimed _) => None
  end.

Definition next (at_ : standing) (one : happens why) : standing :=
  match at_, one with
  | Can_be_asked, A_take_over asked =>
      match is_told asked with
      | Some what => if starts_again_after what then Starts_again else Can_be_asked
      | None => Starts_again
      end
  | Can_be_asked, A_start => Can_be_asked
  | Starts_again, A_take_over _ => Starts_again
  | Starts_again, A_start => Can_be_asked
  end.
End Asked_back.

(** A Keeper is told that nothing was done only when no claim was sent, or when
    whatever its run did left everything as it was. *)
Theorem a_claim_that_may_have_landed_is_never_denied :
  forall (why : Type) declared (one : take_over why),
    is_told declared one = Some Nothing_done ->
    sends declared one = None
    \/ exists how, given one = Ego_gave_nothing how
         /\ forall what, seen_as what how -> was_touched what = false.
Proof.
  intros why declared one. unfold is_told, take, sends.
  destruct (S.to_take_back declared (the_list one)) as [[wanted| | |]| |gone|reason];
    try (intros _; left; reflexivity).
  destruct (given one) as [id whose|how]; cbn [run_of after_a_claim].
  - destruct (S.is_claimed wanted id whose); intros H; discriminate H.
  - intros H. right. exists how. split; [reflexivity|]. intros what Seen.
    apply (nothing_done_is_true what how Seen). injection H as H. exact H.
Qed.

(** A Space is said to be claimed back exactly when ego answered that the agent
    holds the one that was asked for. Nothing that happens afterwards, such as a
    folder that stays behind, is asked. *)
Theorem a_claim_that_worked_is_said_to_have_worked :
  forall (why : Type) declared (one : take_over why) id,
    take declared one = It_was_claimed (Claimed id)
    <-> sends declared one = Some id /\ given one = Ego_named id (Some S.Agent_owner).
Proof.
  intros why declared one id. unfold take, sends.
  destruct (S.to_take_back declared (the_list one)) as [[wanted| | |]| |gone|reason];
    try (split; [intros H; discriminate H | intros (H & _); discriminate H]).
  split.
  - destruct (given one) as [named whose|how]; cbn [run_of after_a_claim]; [|intros H; discriminate H].
    destruct (S.is_claimed wanted named whose) eqn:C; intros H; [|discriminate H].
    injection H as ->. unfold S.is_claimed in C. apply andb_true_iff in C. destruct C as (N & O).
    apply Nat.eqb_eq in N. subst wanted. destruct whose as [[| |]|]; try discriminate O. split; reflexivity.
  - intros (H & G). injection H as ->. rewrite G. cbn [run_of after_a_claim].
    unfold S.is_claimed. rewrite Nat.eqb_refl. reflexivity.
Qed.

Lemma only_a_start_lets_it_be_asked :
  forall (why : Type) declared rule (events : list (happens why)),
    fold_left (next declared rule) events Starts_again = Can_be_asked -> In A_start events.
Proof.
  intros why declared rule events. induction events as [|one rest IH]; cbn [fold_left]; intros H.
  - discriminate H.
  - destruct one as [one|]; cbn [next] in H; [right; exact (IH H) | left; reflexivity].
Qed.

(** Unless a take_over said that nothing was done, the worker starts again before
    it serves another one. That one reads ego's list for itself, and it sends a
    claim only when ego still lists the declared Space as the operator's. *)
Theorem a_second_claim_needs_a_new_look :
  forall (why : Type) declared (first second : take_over why) between id,
    is_told declared first <> Some Nothing_done ->
    fold_left (next declared is_looked_up_again) (A_take_over first :: between) Can_be_asked = Can_be_asked ->
    sends declared second = Some id ->
    In A_start between
    /\ declared = S.Claim_operator_space id /\ the_list second = S.User_owned_matches [id].
Proof.
  intros why declared first second between id Told Asked Sent. split.
  - apply (only_a_start_lets_it_be_asked why declared is_looked_up_again).
    cbn [fold_left next] in Asked. destruct (is_told declared first) as [[|]|];
      [destruct (Told eq_refl) | exact Asked | exact Asked].
  - unfold sends in Sent.
    destruct (S.to_take_back declared (the_list second)) as [[wanted| | |]| |gone|reason] eqn:E;
      try discriminate Sent.
    injection Sent as ->. exact (S.only_a_named_space_is_claimed _ _ _ _ E).
Qed.

(** ---- The same, in one case ---- *)

Definition the_operators_36 : S.look unit := S.looked tt [S.Operators_own 36].
Definition without_an_answer : take_over unit :=
  {| the_list := the_operators_36; given := Ego_gave_nothing Cut_off |}.
Definition after_it_landed : S.answers :=
  {| S.first_list := S.looked tt [S.An_agents_own]; S.under_the_name := None; S.its_id := 36;
     S.its_name := "shared"; S.its_owner := Some S.Agent_owner; S.its_profiles := None |}.

(** The claim landed and its answer was lost. The Keeper is told that the end is
    not known. The worker starts again and opens the Space, since ego lists it as
    the agent's. A take_over that finds it so sends no second claim. *)
Example a_claim_that_landed_without_an_answer :
  let declared := S.Claim_operator_space 36 in
  is_told declared without_an_answer = Some Not_known
  /\ next declared is_looked_up_again Can_be_asked (A_take_over without_an_answer) = Starts_again
  /\ S.serves declared after_it_landed = true
  /\ take declared {| the_list := S.first_list after_it_landed; given := Ego_gave_nothing Cut_off |}
       = It_is_opened_again.
Proof. repeat split. Qed.

(** The claim did not land. ego still lists the Space as the operator's when the
    worker starts again, and a claim is sent once more and works. *)
Example a_claim_that_did_not_land_is_sent_again :
  let declared := S.Claim_operator_space 36 in
  S.before_opening declared the_operators_36 = S.Wait_for_a_claim [36]
  /\ fold_left (next declared is_looked_up_again) [A_take_over without_an_answer; A_start] Can_be_asked
       = Can_be_asked
  /\ take declared {| the_list := the_operators_36; given := Ego_named 36 (Some S.Agent_owner) |}
       = It_was_claimed (Claimed 36).
Proof. repeat split. Qed.

(** A worker that goes on saying that the operator has the Space, whatever became
    of the claim, can be asked again at once. *)
Example a_reason_that_stands_lets_a_second_claim_out :
  let declared := S.Claim_operator_space 36 in
  fold_left (next declared (fun _ => false)) [A_take_over without_an_answer] Can_be_asked = Can_be_asked
  /\ sends declared without_an_answer = Some 36.
Proof. split; reflexivity. Qed.

(** ---- What a command pressed, and what is said of it ---- *)

Section Pressing.
Context {completion why : Type}.
Variable same_completion : completion -> completion -> bool.
Variable binding_of : completion -> I.binding.

(** What is really still down in the browser, by command and step. *)
Variable still_down : string -> nat -> Prop.

(** How the run of one command ended: with a result, which holds the SDK's own
    answers to the steps that press, or without one. *)
Inductive ran :=
  | Its_own_answers (given : list (nat * @I.step_answer completion why))
  | No_answer_came (how : run_end).

(** One command of a connection. [presses]: it presses a key, a button or a
    touch. [noted]: the worker says so before it sends the command. [happened]:
    how far its script got; the page counts as touched from the press on. *)
Record sent := {
  which : I.pending;
  presses : bool;
  noted : bool;
  happened : really;
  ended : ran }.

(** What the worker keeps of its last input when the command is over. *)
Definition after_one (here : nat) (now : I.state) (c : sent) : I.state :=
  if noted c then
    let begun := I.begin_holding now (which c) in
    let settled how := I.kept_or begun (I.settle binding_of here begun (I.generation (which c)) how) in
    match ended c with
    | Its_own_answers given =>
        match I.judge same_completion binding_of given with
        | I.Settled how => settled how
        | I.Unconfirmed _ => begun
        end
    | No_answer_came how => if nothing_ran how then settled I.No_hold else begun
    end
  else now.

(** What the worker and the SDK promise. The worker notes exactly the commands
    that press something. It sees a run without a result only as such a run can
    end. A result has an answer to each step that may have left something down,
    and what the SDK answers is true. *)
Definition kept (c : sent) : Prop :=
  noted c = presses c
  /\ match ended c with
     | Its_own_answers given =>
         Forall (I.true_of binding_of still_down (I.generation (which c))) given
         /\ forall step, still_down (I.generation (which c)) step -> In step (map fst given)
     | No_answer_came how => seen_as (happened c) how
     end.

(** Whether the command may have pressed something. Without an answer only what
    really happened tells. With one, every step does that the SDK did not refuse
    before its press. *)
Definition may_have_pressed (c : sent) : bool :=
  presses c
  && match ended c with
     | Its_own_answers given =>
         match I.judge same_completion binding_of given with
         | I.Settled I.No_hold => false
         | I.Settled (I.Released _) | I.Unconfirmed _ => true
         end
     | No_answer_came _ => was_touched (happened c)
     end.

Lemma what_came_before_says_the_same : forall now,
  I.says_settled (I.before now) = I.says_settled now.
Proof. intros [[|other]|other earlier]; reflexivity. Qed.

Lemma begun_is_not_settled : forall now c, I.says_settled (I.begin_holding now c) = false.
Proof. intros [earlier|other earlier] c; reflexivity. Qed.

(** In one answer the two words agree. When the caller is told that nothing was
    done, the readiness is as it was. When it is told that the end is not known,
    the release is not known either. A result decides by its own answers: a step
    that was refused leaves the readiness as it was, and only answers that show
    the release of everything settle it. *)
Theorem the_two_words_of_an_answer_agree :
  forall here now c,
    noted c = true ->
    I.says_settled (after_one here now c) =
    match ended c with
    | No_answer_came how =>
        match without_a_result how with
        | Nothing_done => I.says_settled now
        | Not_known => false
        end
    | Its_own_answers given =>
        match I.judge same_completion binding_of given with
        | I.Settled I.No_hold => I.says_settled now
        | I.Settled how => forallb (I.closes binding_of here (which c)) (I.windows_of how)
        | I.Unconfirmed _ => false
        end
    end.
Proof.
  intros here now c Noted. unfold after_one, without_a_result. rewrite Noted. cbv zeta.
  destruct (ended c) as [given|how].
  - destruct (I.judge same_completion binding_of given) as [[|by_]|reason].
    + rewrite I.settle_with_no_hold. exact (what_came_before_says_the_same now).
    + rewrite I.settle_with_proof.
      destruct (forallb (I.closes binding_of here (which c)) (I.windows_of (I.Released by_))); cbn [I.kept_or];
        [reflexivity | apply begun_is_not_settled].
    + apply begun_is_not_settled.
  - destruct (nothing_ran how).
    + rewrite I.settle_with_no_hold. exact (what_came_before_says_the_same now).
    + apply begun_is_not_settled.
Qed.

(** "Settled" is true of the last command that may have pressed something:
    nothing of it is still down. That a run without a result pressed nothing is
    not taken on trust here. The worker says so only for an end that no run has
    which touched the page. *)
Theorem settled_is_true_of_the_last_press :
  forall here commands c,
    Forall kept commands ->
    I.says_settled (fold_left (after_one here) commands I.at_first) = true ->
    find may_have_pressed (rev commands) = Some c ->
    forall step, ~ still_down (I.generation (which c)) step.
Proof.
  intros here commands. induction commands as [|last earlier IH] using rev_ind; intros c Kept Says Found;
    [discriminate Found|].
  apply Forall_app in Kept. destruct Kept as (Kept & Its). apply Forall_inv in Its.
  rewrite fold_left_app in Says. cbn [fold_left] in Says.
  rewrite rev_unit in Found. cbn [find] in Found. destruct Its as (Noted & Its).
  unfold may_have_pressed at 1 in Found.
  destruct (presses last); cbn [andb] in Found.
  - rewrite (the_two_words_of_an_answer_agree _ _ _ Noted) in Says.
    destruct (ended last) as [given|how].
    + destruct Its as (True_ & Answered).
      destruct (I.judge same_completion binding_of given) as [[|by_]|reason] eqn:Judged;
        [exact (IH c Kept Says Found) | | discriminate Says].
      injection Found as <-. intros step Down.
      destruct (proj1 (in_map_iff _ _ _) (Answered step Down)) as ((its & a) & <- & Given).
      exact (I.settled_lets_go _ _ _ _ _ _ _ Judged Says True_ its a Given Down).
    + destruct (without_a_result how) eqn:Told; [|discriminate Says].
      rewrite (nothing_done_is_true _ _ Its Told) in Found. exact (IH c Kept Says Found).
  - unfold after_one at 1 in Says. rewrite Noted in Says. exact (IH c Kept Says Found).
Qed.

End Pressing.

(** ---- The same, in one case ---- *)

Definition the_page : I.page :=
  {| I.space := 51; I.label := Some "p1"%string; I.target := "T1"; I.opened := I.By_agent |}.
Definition no_window (_ : unit) : I.binding :=
  {| I.of_command := ""; I.of_generation := ""; I.at_step := 0; I.source := the_page; I.current := the_page |}.
Definition named (id : string) : I.pending :=
  {| I.generation := id; I.command_id := id; I.page_label := "p1"; I.scope := I.Page_scope |}.
Definition press_that (id : string) (happened : really) (ended : @ran unit unit) : sent :=
  {| which := named id; presses := true; noted := true; happened := happened; ended := ended |}.
Definition the_words (commands : list (@sent unit unit)) : bool :=
  I.says_settled (fold_left (after_one (fun _ _ => true) no_window 51) commands I.at_first).

(** A swipe is cut off and its touch stays down. The next click is refused before
    it presses, and the word still speaks of the swipe. A tap that ends as it
    should settles it again. *)
Example the_word_follows_the_last_press :
  let clean := [(0, I.answer_of_said (I.A_receipt true I.No_dialog))] in
  let refused := [(0, I.answer_of_error (Some I.Click) (I.Target_not_resolved I.Permanent))] in
  let click := press_that "click" (Body_ran true) (Its_own_answers clean) in
  let swipe := press_that "swipe" (Body_ran true) (No_answer_came Cut_off) in
  let missed := press_that "missed" (Body_ran false) (Its_own_answers refused) in
  let tap := press_that "tap" (Body_ran true) (Its_own_answers clean) in
  let down := fun whose (_ : nat) => whose = "swipe"%string in
  Forall (kept no_window down) [click; swipe; missed; tap]
  /\ the_words [click] = true
  /\ the_words [click; swipe] = false
  /\ the_words [click; swipe; missed] = false
  /\ the_words [click; swipe; missed; tap] = true.
Proof.
  cbv zeta. split; [|repeat split].
  repeat constructor; cbn; try (intros Down; discriminate Down); try (intros step Down; discriminate Down);
    discriminate.
Qed.

(** Why every press has to be noted. A swipe fails, the touch that should cancel
    it fails too, and the touch stays down. The word is uncertain when the worker
    noted the swipe, and "settled" when it did not. *)
Example a_swipe_that_is_not_noted_is_called_settled :
  let failed := Its_own_answers [(0, I.answer_of_said I.Null)] in
  let swipe := press_that "swipe" (Body_ran true) failed in
  let unnoted := {| which := named "swipe"; presses := true; noted := false;
                    happened := Body_ran true; ended := failed |} in
  let down := fun whose step => whose = "swipe"%string /\ step = 0 in
  kept no_window down swipe /\ the_words [swipe] = false
  /\ the_words [unnoted] = true
  /\ find (may_have_pressed (fun _ _ => true) no_window) [unnoted] = Some unnoted
  /\ down (I.generation (which unnoted)) 0.
Proof.
  cbv zeta. repeat split.
  - repeat constructor.
  - intros step (_ & ->). left. reflexivity.
Qed.
