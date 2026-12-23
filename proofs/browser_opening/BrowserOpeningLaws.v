(** What the host does when a caller asks for a Space of the ego browser by name.

    A Space is served by one installation of the ego package. The operator
    started some of them. Others were opened by a caller, a Keeper, by asking
    for a name. When a name is asked for, the installation that serves it may
    run, may be on its way, may have ended, or may be one the caller cannot see.

    A Space with two controllers loses the work of one of them. An installation
    that is stopped by mistake takes away a page that somebody uses.

    An installation that is found lists what its worker remembers of the Space.
    The part after the choice says when that connection is given to the caller.

    A worker that lost its Space says so. The last part says which one is asked
    to take its Space back when the caller names no connection. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** ---- What is known of an installation ---- *)

Inductive standing (connection reason : Type) :=
  | Serving (through : connection)
  | Coming_up
  | Recovering (why : reason)
  | Ended (why : reason)
  | Leaving
  | Removed.
Arguments Serving {connection reason}. Arguments Coming_up {connection reason}.
Arguments Recovering {connection reason}. Arguments Ended {connection reason}.
Arguments Leaving {connection reason}. Arguments Removed {connection reason}.

(** [serves_nobody]: the host found that this installation lists no connection
    for its Space, and asks to have it replaced. [space]: the name and the
    Profile of its Space, when it was declared by name. *)
Record installation (id connection reason name profile : Type) := An_installation {
  itself : id;
  opened_by_a_caller : bool;
  can_be_read : bool;
  serves_nobody : bool;
  stands : standing connection reason;
  space : option (name * profile)
}.
Arguments itself {id connection reason name profile}.
Arguments opened_by_a_caller {id connection reason name profile}.
Arguments can_be_read {id connection reason name profile}.
Arguments serves_nobody {id connection reason name profile}.
Arguments stands {id connection reason name profile}.
Arguments space {id connection reason name profile}.

(** ---- What is decided ---- *)

Inductive refusal (id reason profile : Type) :=
  | Of_another_caller (which : id)
  | In_another_profile (which : id) (its : profile)
  | Operators_serves_nobody (which : id)
  | Operators_has_ended (which : id) (why : reason)
  | Operators_is_leaving (which : id)
  | One_has_failed (which : id) (why : reason)
  | No_package
  | No_profile_is_known
  | Several_profiles (declared : list profile).
Arguments Of_another_caller {id reason profile}. Arguments In_another_profile {id reason profile}.
Arguments Operators_serves_nobody {id reason profile}. Arguments Operators_has_ended {id reason profile}.
Arguments Operators_is_leaving {id reason profile}. Arguments One_has_failed {id reason profile}.
Arguments No_package {id reason profile}. Arguments No_profile_is_known {id reason profile}.
Arguments Several_profiles {id reason profile}.

(** [Stop_first]: that installation goes, and the name is asked for again.
    [was_live]: it served until now. [Start_with]: the package of that
    installation starts for the name. *)
Inductive decision (id reason profile : Type) :=
  | Wait_for (which : id)
  | Wait_until_gone (which : id)
  | Stop_first (which : id) (was_live : bool)
  | Start_with (package_of : id) (in_profile : profile)
  | Refuse (why : refusal id reason profile).
Arguments Wait_for {id reason profile}. Arguments Wait_until_gone {id reason profile}.
Arguments Stop_first {id reason profile}. Arguments Start_with {id reason profile}.
Arguments Refuse {id reason profile}.

Section Opening.
Context {id connection reason name profile : Type}.
Variable same_name : name -> name -> bool.
Variable same_profile : profile -> profile -> bool.

Abbreviation known := (installation id connection reason name profile).
Abbreviation decided := (decision id reason profile).

Definition is_here (one : known) : bool :=
  match stands one with
  | Serving _ | Coming_up | Recovering _ | Ended _ | Leaving => true
  | Removed => false
  end.

(** Serves now, or will without anybody's help. *)
Definition is_running (one : known) : bool :=
  match stands one with
  | Serving _ | Coming_up | Recovering _ => true
  | Ended _ | Leaving | Removed => false
  end.

Definition end_of (one : known) : option reason :=
  match stands one with
  | Ended why => Some why
  | Serving _ | Coming_up | Recovering _ | Leaving | Removed => None
  end.

Definition bears (wanted : name) (one : known) : bool :=
  match space one with
  | Some (its, _) => same_name its wanted
  | None => false
  end.

(** An ended installation that a caller opened holds back every command of the
    callers that read it. *)
Definition is_left_over (one : known) : bool :=
  opened_by_a_caller one && can_be_read one && match end_of one with Some _ => true | None => false end.

(** The operator's own, that this caller reads. *)
Definition is_the_operators (one : known) : bool := negb (opened_by_a_caller one) && can_be_read one.

(** The package of a new installation comes from one of these, never from one
    that a caller opened. *)
Definition may_lend (one : known) : bool := is_the_operators one && is_running one.

Fixpoint failed_one (these : list known) : option (id * reason) :=
  match these with
  | [] => None
  | one :: rest =>
    if is_the_operators one then
      match end_of one with
      | Some why => Some (itself one, why)
      | None => failed_one rest
      end
    else failed_one rest
  end.

(** Each Profile once. *)
Fixpoint profiles_of (these : list known) : list profile :=
  match these with
  | [] => []
  | one :: rest =>
    match space one with
    | Some (_, its) =>
      let others := profiles_of rest in
      if existsb (same_profile its) others then others else its :: others
    | None => profiles_of rest
    end
  end.

(** While an installation of the operator is failed, no command of the browser
    is served, so none is started. A caller that names no Profile gets the one
    that the operator's own Spaces are in, when there is one. *)
Definition start (asked : option profile) (these : list known) : decided :=
  match failed_one these with
  | Some (which, why) => Refuse (One_has_failed which why)
  | None =>
    let lenders := filter may_lend these in
    match lenders with
    | [] => Refuse No_package
    | source :: _ =>
      match asked with
      | Some its => Start_with (itself source) its
      | None =>
        let declared := profiles_of lenders in
        match declared with
        | [] => Refuse No_profile_is_known
        | [its] => Start_with (itself source) its
        | _ :: _ :: _ => Refuse (Several_profiles declared)
        end
      end
    end
  end.

(** The Profile a Space is in, when another one was asked for. *)
Definition another_profile (asked : option profile) (one : known) : option profile :=
  match asked, space one with
  | Some wanted, Some (_, its) => if same_profile its wanted then None else Some its
  | Some _, None | None, (Some _ | None) => None
  end.

Definition decide (wanted : name) (asked : option profile) (all : list known) : decided :=
  let here := filter is_here all in
  match find is_left_over here with
  | Some old => Stop_first (itself old) false
  | None =>
    match find (bears wanted) here with
    | None => start asked here
    | Some one =>
      if can_be_read one then
        match another_profile asked one with
        | Some its => Refuse (In_another_profile (itself one) its)
        | None =>
          match stands one with
          | Serving _ =>
            if serves_nobody one then
              if opened_by_a_caller one then Stop_first (itself one) true
              else Refuse (Operators_serves_nobody (itself one))
            else Wait_for (itself one)
          | Coming_up | Recovering _ => Wait_for (itself one)
          | Ended why =>
            if opened_by_a_caller one then Stop_first (itself one) false
            else Refuse (Operators_has_ended (itself one) why)
          | Leaving =>
            if opened_by_a_caller one then Wait_until_gone (itself one)
            else Refuse (Operators_is_leaving (itself one))
          | Removed => start asked here
          end
        end
      else Refuse (Of_another_caller (itself one))
    end
  end.

(** ---- What the operator and the callers can count on ---- *)

Hypothesis profile_is_equal : forall a b, same_profile a b = true <-> a = b.

Lemma start_decides :
  forall asked these,
    match start asked these with
    | Start_with _ _ | Refuse _ => True
    | Wait_for _ | Wait_until_gone _ | Stop_first _ _ => False
    end.
Proof.
  intros asked these. unfold start. destruct (failed_one these) as [(which, why)|]; [exact I|].
  destruct (filter may_lend these) as [|source more]; [exact I|]. destruct asked as [its|]; [exact I|].
  destruct (profiles_of (source :: more)) as [|its [|other others]]; exact I.
Qed.

(** An installation that the operator started is never stopped for a caller.
    One that a caller opened is stopped when it ended, or when the host found
    that it serves nobody. *)
Theorem only_what_a_caller_opened_is_stopped :
  forall wanted asked all which was_live,
    decide wanted asked all = Stop_first which was_live ->
    exists one, In one all /\ itself one = which /\ opened_by_a_caller one = true /\ can_be_read one = true
      /\ (if was_live then serves_nobody one = true /\ is_running one = true else exists why, stands one = Ended why).
Proof.
  intros wanted asked all which was_live H. unfold decide in H.
  destruct (find is_left_over (filter is_here all)) as [old|] eqn:L.
  - injection H as <- <-. apply find_some in L. destruct L as (I & T). apply filter_In in I. destruct I as (I & _).
    unfold is_left_over in T. apply andb_true_iff in T. destruct T as (T & D). apply andb_true_iff in T.
    destruct T as (O & R). exists old. split; [exact I|]. split; [reflexivity|]. split; [exact O|]. split; [exact R|].
    unfold end_of in D. destruct (stands old) as [through| |why|why| |] eqn:St; try discriminate D.
    exists why. reflexivity.
  - destruct (find (bears wanted) (filter is_here all)) as [one|] eqn:N.
    + apply find_some in N. destruct N as (I & _). apply filter_In in I. destruct I as (I & _).
      destruct (can_be_read one) eqn:R; [|discriminate H].
      destruct (another_profile asked one) as [its|]; [discriminate H|].
      destruct (stands one) as [through| |why|why| |] eqn:St.
      * destruct (serves_nobody one) eqn:Z; [|discriminate H].
        destruct (opened_by_a_caller one) eqn:O; [|discriminate H]. injection H as <- <-.
        exists one. split; [exact I|]. split; [reflexivity|]. split; [exact O|]. split; [exact R|].
        split; [exact Z|]. unfold is_running. rewrite St. reflexivity.
      * discriminate H.
      * discriminate H.
      * destruct (opened_by_a_caller one) eqn:O; [|discriminate H]. injection H as <- <-.
        exists one. split; [exact I|]. split; [reflexivity|]. split; [exact O|]. split; [exact R|].
        exists why. exact St.
      * destruct (opened_by_a_caller one); discriminate H.
      * pose proof (start_decides asked (filter is_here all)) as D. rewrite H in D. destruct D.
    + pose proof (start_decides asked (filter is_here all)) as D. rewrite H in D. destruct D.
Qed.

Lemma only_then_it_starts :
  forall wanted asked all source its,
    decide wanted asked all = Start_with source its ->
    find is_left_over (filter is_here all) = None
    /\ find (bears wanted) (filter is_here all) = None
    /\ start asked (filter is_here all) = Start_with source its.
Proof.
  intros wanted asked all source its H. unfold decide in H.
  destruct (find is_left_over (filter is_here all)) as [old|]; [discriminate H|]. split; [reflexivity|].
  destruct (find (bears wanted) (filter is_here all)) as [one|] eqn:N; [|split; [reflexivity | exact H]].
  exfalso. apply find_some in N. destruct N as (I & _). apply filter_In in I. destruct I as (_ & Here).
  unfold is_here in Here.
  destruct (can_be_read one); [|discriminate H]. destruct (another_profile asked one); [discriminate H|].
  destruct (stands one); try discriminate Here; try discriminate H.
  - destruct (serves_nobody one); [|discriminate H]. destruct (opened_by_a_caller one); discriminate H.
  - destruct (opened_by_a_caller one); discriminate H.
  - destruct (opened_by_a_caller one); discriminate H.
Qed.

(** Nothing new starts for a name as long as any installation bears it, also
    one that the caller cannot see. A Space never gets a second controller. *)
Theorem a_name_has_one_controller :
  forall wanted asked all source its,
    decide wanted asked all = Start_with source its ->
    forall one, In one all -> bears wanted one = true -> stands one = Removed.
Proof.
  intros wanted asked all source its H one I B. apply only_then_it_starts in H. destruct H as (_ & N & _).
  destruct (is_here one) eqn:Here.
  - pose proof (find_none _ _ N one) as Z. rewrite Z in B; [discriminate B|].
    apply filter_In. split; assumption.
  - unfold is_here in Here. destruct (stands one); try discriminate Here. reflexivity.
Qed.

(** A caller is given an installation that runs, that it may read, that bears
    the name, and that is in the Profile it asked for. *)
Theorem what_is_shared_is_what_was_asked_for :
  forall wanted asked all which,
    decide wanted asked all = Wait_for which ->
    exists one, In one all /\ itself one = which /\ can_be_read one = true /\ bears wanted one = true
      /\ is_running one = true
      /\ (forall this its_name its, asked = Some this -> space one = Some (its_name, its) -> its = this).
Proof.
  intros wanted asked all which H. unfold decide in H.
  destruct (find is_left_over (filter is_here all)) as [old|]; [discriminate H|].
  destruct (find (bears wanted) (filter is_here all)) as [one|] eqn:N.
  - apply find_some in N. destruct N as (I & B). apply filter_In in I. destruct I as (I & _).
    destruct (can_be_read one) eqn:R; [|discriminate H].
    destruct (another_profile asked one) as [its|] eqn:P; [discriminate H|].
    assert (Same : forall this its_name its, asked = Some this -> space one = Some (its_name, its) -> its = this).
    { intros this its_name its A S. unfold another_profile in P. rewrite A, S in P.
      destruct (same_profile its this) eqn:E; [|discriminate P]. apply profile_is_equal. exact E. }
    assert (Found : itself one = which /\ is_running one = true).
    { unfold is_running. destruct (stands one) as [through| |why|why| |].
      - destruct (serves_nobody one); [destruct (opened_by_a_caller one); discriminate H|].
        injection H as <-. split; reflexivity.
      - injection H as <-. split; reflexivity.
      - injection H as <-. split; reflexivity.
      - destruct (opened_by_a_caller one); discriminate H.
      - destruct (opened_by_a_caller one); discriminate H.
      - pose proof (start_decides asked (filter is_here all)) as D. rewrite H in D. destruct D. }
    destruct Found as (E & Runs). exists one. repeat split; assumption.
  - pose proof (start_decides asked (filter is_here all)) as D. rewrite H in D. destruct D.
Qed.

Lemma no_failure :
  forall these, failed_one these = None ->
    forall one, In one these -> is_the_operators one = true -> end_of one = None.
Proof.
  intros these. induction these as [|first rest IH]; intros F one I O; [destruct I|].
  cbn [failed_one] in F. destruct I as [<- | I].
  - rewrite O in F. destruct (end_of first); [discriminate F | reflexivity].
  - destruct (is_the_operators first); [destruct (end_of first); [discriminate F|]|]; exact (IH F one I O).
Qed.

(** Nothing starts beside a failed installation that this caller reads: no
    command would be served until it is gone. *)
Theorem nothing_starts_beside_a_failure :
  forall wanted asked all source its,
    decide wanted asked all = Start_with source its ->
    forall one why, In one all -> can_be_read one = true -> stands one <> Ended why.
Proof.
  intros wanted asked all source its H one why I R St. apply only_then_it_starts in H. destruct H as (L & _ & S).
  assert (Here : In one (filter is_here all))
    by (apply filter_In; split; [exact I | unfold is_here; rewrite St; reflexivity]).
  destruct (opened_by_a_caller one) eqn:O.
  - pose proof (find_none _ _ L one Here) as Z. unfold is_left_over, end_of in Z. rewrite O, R, St in Z.
    discriminate Z.
  - unfold start in S. destruct (failed_one (filter is_here all)) as [(which, because)|] eqn:F; [discriminate S|].
    assert (Mine : is_the_operators one = true) by (unfold is_the_operators; rewrite O, R; reflexivity).
    pose proof (no_failure _ F one Here Mine) as Z. unfold end_of in Z. rewrite St in Z. discriminate Z.
Qed.

Lemma profiles_are_declared :
  forall these its,
    In its (profiles_of these) <-> exists one its_name, In one these /\ space one = Some (its_name, its).
Proof.
  intros these its. induction these as [|first rest IH]; cbn [profiles_of].
  - split; [intros [] | intros (one & its_name & [] & _)].
  - assert (Rest : (exists one its_name, In one rest /\ space one = Some (its_name, its)) ->
        exists one its_name, In one (first :: rest) /\ space one = Some (its_name, its)).
    { intros (one & its_name & I & S). exists one, its_name. split; [right; exact I | exact S]. }
    destruct (space first) as [(its_name, this)|] eqn:S.
    + destruct (existsb (same_profile this) (profiles_of rest)) eqn:E.
      * rewrite IH. split; [exact Rest|]. intros (one & other & [<- | I] & D).
        -- rewrite S in D. injection D as _ <-. apply IH. apply existsb_exists in E.
           destruct E as (same & M & T). apply profile_is_equal in T. subst same. exact M.
        -- exists one, other. split; assumption.
      * split.
        -- intros [<- | I]; [exists first, its_name; split; [left; reflexivity | exact S] | apply Rest; apply IH; exact I].
        -- intros (one & other & [<- | I] & D).
           ++ rewrite S in D. injection D as _ <-. left. reflexivity.
           ++ right. apply IH. exists one, other. split; assumption.
    + rewrite IH. split; [exact Rest|]. intros (one & other & [<- | I] & D); [rewrite S in D; discriminate D|].
      exists one, other. split; assumption.
Qed.

(** A new installation runs the package of one that the operator started, that
    runs and that this caller may read. Its Profile is the one asked for, or the
    only one that such installations are in. It is never a guess. *)
Theorem a_new_space_uses_what_the_operator_started :
  forall wanted asked all source its,
    decide wanted asked all = Start_with source its ->
    (exists one, In one all /\ itself one = source /\ may_lend one = true)
    /\ (asked = Some its
        \/ (asked = None /\ forall one its_name other,
             In one all -> may_lend one = true -> space one = Some (its_name, other) -> other = its)).
Proof.
  intros wanted asked all source its H. apply only_then_it_starts in H. destruct H as (_ & _ & S). unfold start in S.
  destruct (failed_one (filter is_here all)) as [(which, why)|]; [discriminate S|].
  destruct (filter may_lend (filter is_here all)) as [|lender more] eqn:F; [discriminate S|].
  assert (Lends : In lender all /\ may_lend lender = true).
  { assert (M : In lender (filter may_lend (filter is_here all))) by (rewrite F; left; reflexivity).
    apply filter_In in M. destruct M as (M & L). apply filter_In in M. split; [exact (proj1 M) | exact L]. }
  assert (Every : forall one, In one all -> may_lend one = true -> In one (lender :: more)).
  { intros one I L. rewrite <- F. apply filter_In. split; [|exact L]. apply filter_In. split; [exact I|].
    unfold may_lend, is_running in L. apply andb_true_iff in L. destruct L as (_ & L).
    unfold is_here. destruct (stands one); try discriminate L; reflexivity. }
  destruct asked as [this|].
  - injection S as <- <-. split; [exists lender; split; [exact (proj1 Lends) | split; [reflexivity | exact (proj2 Lends)]]|].
    left. reflexivity.
  - destruct (profiles_of (lender :: more)) as [|only [|other others]] eqn:P; try discriminate S. injection S as <- <-.
    split; [exists lender; split; [exact (proj1 Lends) | split; [reflexivity | exact (proj2 Lends)]]|].
    right. split; [reflexivity|]. intros one its_name other I L D.
    assert (M : In other (profiles_of (lender :: more)))
      by (apply profiles_are_declared; exists one, its_name; split; [exact (Every one I L) | exact D]).
    rewrite P in M. destruct M as [E | []]. symmetry. exact E.
Qed.

(** A Space that is open already is found again, by the caller that opened it
    and by others. *)
Theorem an_open_space_is_found_again :
  forall wanted asked all one,
    In one all -> bears wanted one = true -> is_running one = true -> can_be_read one = true ->
    serves_nobody one = false -> another_profile asked one = None ->
    (forall other, In other all -> bears wanted other = true -> is_here other = true -> other = one) ->
    (forall other why, In other all -> opened_by_a_caller other = true -> stands other <> Ended why) ->
    decide wanted asked all = Wait_for (itself one).
Proof.
  intros wanted asked all one I B Runs R Z P Only None_ended. unfold decide.
  destruct (find is_left_over (filter is_here all)) as [old|] eqn:L.
  - exfalso. apply find_some in L. destruct L as (M & T). apply filter_In in M. destruct M as (M & _).
    unfold is_left_over in T. apply andb_true_iff in T. destruct T as (T & D). apply andb_true_iff in T.
    destruct T as (O & _). unfold end_of in D. destruct (stands old) as [through| |why|why| |] eqn:St; try discriminate D.
    exact (None_ended old why M O St).
  - assert (Here : is_here one = true)
      by (unfold is_running in Runs; unfold is_here; destruct (stands one); try discriminate Runs; reflexivity).
    destruct (find (bears wanted) (filter is_here all)) as [found|] eqn:N.
    + apply find_some in N. destruct N as (M & T). apply filter_In in M. destruct M as (M & Too).
      assert (E : found = one) by (apply Only; assumption). subst found. rewrite R, P, Z.
      unfold is_running in Runs. destruct (stands one); try discriminate Runs; reflexivity.
    + exfalso. pose proof (find_none _ _ N one) as Q.
      rewrite Q in B; [discriminate B | apply filter_In; split; assumption].
Qed.

End Opening.

(** ---- Before the connection of an installation is given ---- *)

(** What the installation lists for its Space when the host reads it. *)
Inductive listing (connection : Type) :=
  | One_connection (its : connection)
  | No_connection
  | Several_connections
  | List_not_read.  (** Nothing is listed, and some worker did not answer. *)
Arguments One_connection {connection} its. Arguments No_connection {connection}.
Arguments Several_connections {connection}. Arguments List_not_read {connection}.

(** What this call did with the installation so far. *)
Inductive so_far :=
  | Started_it  (** Its worker has just opened the Space. *)
  | Found_it
  | Asked_its_worker.  (** It was found, and its worker was asked about the Space. *)

Inductive reply (connection : Type) :=
  | Give (its : connection)
  | Ask_its_worker (its : connection)  (** Then the list is read again. *)
  | Have_it_replaced
  | Nothing_to_give
  | Several_to_choose_from.
Arguments Give {connection} its. Arguments Ask_its_worker {connection} its.
Arguments Have_it_replaced {connection}. Arguments Nothing_to_give {connection}.
Arguments Several_to_choose_from {connection}.

(** The Space of a connection that nobody used for a while is often gone from
    ego, and a person can end its task. The worker learns of either only when it
    asks ego, so it is asked before the connection of an installation that was
    found is given. [replaced]: this call had an installation replaced already. *)
Definition to_answer {connection : Type} (before : so_far) (replaced : bool)
    (its : listing connection) : reply connection :=
  match its with
  | One_connection one =>
      match before with
      | Found_it => Ask_its_worker one
      | Started_it | Asked_its_worker => Give one
      end
  | No_connection =>
      match before with
      | Started_it => Nothing_to_give
      | Found_it | Asked_its_worker => if replaced then Nothing_to_give else Have_it_replaced
      end
  | Several_connections => Several_to_choose_from
  | List_not_read => Nothing_to_give
  end.

(** What a call can still do before it has to answer. *)
Definition left_to_do (before : so_far) (replaced : bool) : nat :=
  match before with
  | Started_it => 0
  | Found_it => if replaced then 1 else 3
  | Asked_its_worker => if replaced then 0 else 2
  end.

(** A call does not go round. Less is left to do after it asked a worker, and
    after it had an installation replaced, whatever it finds then. *)
Theorem one_call_comes_to_an_end :
  forall {connection : Type} before replaced (its : listing connection),
    match to_answer before replaced its with
    | Ask_its_worker _ => left_to_do Asked_its_worker replaced < left_to_do before replaced
    | Have_it_replaced => forall later, left_to_do later true < left_to_do before replaced
    | Give _ | Nothing_to_give | Several_to_choose_from => True
    end.
Proof.
  intros connection before replaced its. destruct its as [one| | |], before, replaced; cbn; try exact I;
    try (intros [| |]; cbn); repeat constructor.
Qed.

(** ---- A Space that its worker is asked to take back ---- *)

(** Every Space of a caller that ended leaves its worker reporting until the name
    is asked for again, and the name is its way back. A Space of the operator has
    no other way back than this one. So only the operator's workers are asked. *)
Inductive asked_back (worker : Type) :=
  | Ask (which : worker)
  | Nobody_reports  (** No worker of the operator does. *)
  | Several_report.
Arguments Ask {worker} which. Arguments Nobody_reports {worker}. Arguments Several_report {worker}.

Definition to_ask_back {worker : Type} (a_callers : worker -> bool) (reporting : list worker)
    : asked_back worker :=
  match filter (fun one => negb (a_callers one)) reporting with
  | [] => Nobody_reports
  | [only] => Ask only
  | _ :: _ :: _ => Several_report
  end.

Lemma the_only_one_left :
  forall {worker : Type} (these : list worker) one,
    NoDup these -> In one these -> (forall other, In other these -> other = one) -> these = [one].
Proof.
  intros worker these one Once I Only. destruct these as [|first [|second rest]]; [destruct I | |].
  - rewrite (Only first (or_introl eq_refl)). reflexivity.
  - exfalso. inversion Once as [|? ? Fresh _]. subst. apply Fresh. left.
    rewrite (Only first (or_introl eq_refl)), (Only second (or_intror (or_introl eq_refl))). reflexivity.
Qed.

(** The one worker of the operator that reports is asked, however many Spaces of
    callers have ended beside it. *)
Theorem a_callers_ended_space_hides_nobody :
  forall {worker : Type} (a_callers : worker -> bool) reporting one,
    NoDup reporting -> In one reporting -> a_callers one = false ->
    (forall other, In other reporting -> a_callers other = false -> other = one) ->
    to_ask_back a_callers reporting = Ask one.
Proof.
  intros worker a_callers reporting one Once I Its Only. unfold to_ask_back.
  rewrite (the_only_one_left (filter (fun other => negb (a_callers other)) reporting) one); [reflexivity | | |].
  - apply NoDup_filter. exact Once.
  - apply filter_In. split; [exact I | rewrite Its; reflexivity].
  - intros other M. apply filter_In in M. destruct M as (M & T). apply Only; [exact M|].
    destruct (a_callers other); [discriminate T | reflexivity].
Qed.

(** Whoever is asked serves the operator, and no other worker of the operator
    reports. A call that names no connection never reaches the Space that some
    caller finished. *)
Theorem no_worker_is_asked_by_guess :
  forall {worker : Type} (a_callers : worker -> bool) reporting one,
    to_ask_back a_callers reporting = Ask one ->
    In one reporting /\ a_callers one = false
    /\ forall other, In other reporting -> a_callers other = false -> other = one.
Proof.
  intros worker a_callers reporting one. unfold to_ask_back.
  destruct (filter (fun other => negb (a_callers other)) reporting) as [|only [|second rest]] eqn:F;
    intros H; try discriminate H. injection H as ->.
  assert (M : In one (filter (fun other => negb (a_callers other)) reporting)) by (rewrite F; left; reflexivity).
  apply filter_In in M. destruct M as (I & T).
  split; [exact I | split; [destruct (a_callers one); [discriminate T | reflexivity]|]].
  intros other O C. assert (N : In other (filter (fun this => negb (a_callers this)) reporting))
    by (apply filter_In; split; [exact O | rewrite C; reflexivity]).
  rewrite F in N. destruct N as [-> | []]. reflexivity.
Qed.
