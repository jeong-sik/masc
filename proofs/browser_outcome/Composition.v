(** From one browser task of a caller to the next one.

    The worker of an installation lists its connection while the task goes on.
    The host reads that list, and asks the worker about its Space before it gives
    a connection that was there already. An installation whose worker lists
    nobody makes room for a new one, and the new worker opens the Space by the
    same name. *)

From Stdlib Require Import Bool List String.
From MascBrowserOpening Require BrowserOpeningLaws.
From MascBrowserSpace Require BrowserSpaceLaws.
From MascBrowserOutcome Require Import BrowserOutcomeLaws.
Import ListNotations.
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
