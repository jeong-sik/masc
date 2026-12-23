(** Which record an add-on reads next.

    An add-on may read the sources that the operator granted: posts of the
    board, pages of the wiki, pull requests, commits with their files. It reads
    a source page by page and stops where the source ended. The next session
    starts from there. A result can come in pieces, and the host can refuse a
    place it no longer knows.

    A record that is skipped is never asked about, and a record that is read
    again and again keeps the session from ending. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** ---- What was read ---- *)

(** What a read asked for. [from]: the place a page begins after. *)
Inductive asked_for (source place file : Type) :=
  | A_page_of (whose : source) (from : place)
  | A_file_of (whose : source) (which : file)
  | A_piece.
Arguments A_page_of {source place file}. Arguments A_file_of {source place file}. Arguments A_piece {source place file}.

(** What came of it. A page says where it stopped, whether the source ended
    there, and which files its commits name. [rest]: the request for the next
    piece. *)
Inductive came (place file rest : Type) :=
  | A_whole_page (stopped : place) (ended : bool) (names : list file)
  | A_whole_file
  | A_refusal
  | Only_pieces (next : rest).
Arguments A_whole_page {place file rest}. Arguments A_whole_file {place file rest}.
Arguments A_refusal {place file rest}. Arguments Only_pieces {place file rest}.

(** A page that was read: where it stopped, whether the source ended, and the
    files it names. *)
Definition page (place file : Type) : Type := (place * bool * list file)%type.

Inductive next (grant place file rest : Type) :=
  | The_rest (which : rest)
  | The_first_page (of_ : grant)
  | The_page_after (of_ : grant) (from : place)
  | The_file (of_ : grant) (which : file).
Arguments The_rest {grant place file rest}. Arguments The_first_page {grant place file rest}.
Arguments The_page_after {grant place file rest}. Arguments The_file {grant place file rest}.

Inductive looked_back (place : Type) :=
  | Start_after (from : place)
  | Look_further (refused : list place).
Arguments Start_after {place}. Arguments Look_further {place}.

Fixpoint last_of {one : Type} (these : list one) : option one :=
  match these with
  | [] => None
  | first :: rest => match last_of rest with Some later => Some later | None => Some first end
  end.

Section Reading.
Context {source place file rest : Type}.
Variable same_source : source -> source -> bool.
Variable same_place : place -> place -> bool.
Variable same_file : file -> file -> bool.

Abbreviation read := (asked_for source place file * came place file rest)%type.

(** The pages read of a source, in the order read. *)
Fixpoint pages_of (whose : source) (reads : list read) : list (page place file) :=
  match reads with
  | [] => []
  | (A_page_of its _, A_whole_page stopped ended names) :: later =>
    if same_source its whose then (stopped, ended, names) :: pages_of whose later else pages_of whose later
  | (A_page_of _ _, (A_whole_file | A_refusal | Only_pieces _)) :: later => pages_of whose later
  | ((A_file_of _ _ | A_piece), (A_whole_page _ _ _ | A_whole_file | A_refusal | Only_pieces _)) :: later =>
    pages_of whose later
  end.

(** The places of a source that the host refused. *)
Fixpoint refused_of (whose : source) (reads : list read) : list place :=
  match reads with
  | [] => []
  | (A_page_of its from, A_refusal) :: later =>
    if same_source its whose then from :: refused_of whose later else refused_of whose later
  | (A_page_of _ _, (A_whole_page _ _ _ | A_whole_file | Only_pieces _)) :: later => refused_of whose later
  | ((A_file_of _ _ | A_piece), (A_whole_page _ _ _ | A_whole_file | A_refusal | Only_pieces _)) :: later =>
    refused_of whose later
  end.

(** ---- The next read ---- *)

Fixpoint unfinished (reads : list read) : option rest :=
  match reads with
  | [] => None
  | (_, Only_pieces which) :: _ => Some which
  | (_, (A_whole_page _ _ _ | A_whole_file | A_refusal)) :: later => unfinished later
  end.

Definition is_that_file (whose : source) (which : file) (one : read) : bool :=
  match fst one with
  | A_file_of its this => same_source its whose && same_file this which
  | A_page_of _ _ | A_piece => false
  end.

(** A file that the host refused was asked for too, and is not asked for again. *)
Definition was_asked_for (whose : source) (reads : list read) (which : file) : bool :=
  existsb (is_that_file whose which) reads.

Definition named_by (one : page place file) : list file := snd one.

(** [name_of]: the source that a grant opens. *)
Definition next_of {grant : Type} (name_of : grant -> source) (reads : list read) (one : grant)
    : option (next grant place file rest) :=
  match last_of (pages_of (name_of one) reads) with
  | None => Some (The_first_page one)
  | Some (stopped, ended, _) =>
    if ended then
      match find (fun which => negb (was_asked_for (name_of one) reads which))
              (flat_map named_by (pages_of (name_of one) reads)) with
      | Some which => Some (The_file one which)
      | None => None
      end
    else Some (The_page_after one stopped)
  end.

Fixpoint next_among {grant : Type} (name_of : grant -> source) (reads : list read) (granted : list grant)
    : option (next grant place file rest) :=
  match granted with
  | [] => None
  | one :: others =>
    match next_of name_of reads one with
    | Some found => Some found
    | None => next_among name_of reads others
    end
  end.

(** Pieces first, then the granted sources one after another. *)
Definition next_read {grant : Type} (name_of : grant -> source) (granted : list grant) (reads : list read)
    : option (next grant place file rest) :=
  match unfinished reads with
  | Some which => Some (The_rest which)
  | None => next_among name_of reads granted
  end.

(** ---- Where a new session starts ---- *)

(** Looks at one earlier session, the latest first. [refused]: the places that
    the sessions after it were refused. [counts]: whether that session asked its
    questions; the records of one that did not are read again. *)
Definition look_back (whose : source) (refused : list place) (counts : bool) (reads : list read) : looked_back place :=
  match (if counts then last_of (pages_of whose reads) else None) with
  | Some (stopped, _, _) =>
    if existsb (same_place stopped) refused then Look_further (refused_of whose reads ++ refused)
    else Start_after stopped
  | None => Look_further (refused_of whose reads ++ refused)
  end.

(** Over the earlier sessions, the latest first; none: from the beginning. *)
Fixpoint start_of (whose : source) (refused : list place) (earlier : list (bool * list read)) : option place :=
  match earlier with
  | [] => None
  | (counts, reads) :: older =>
    match look_back whose refused counts reads with
    | Start_after from => Some from
    | Look_further more => start_of whose more older
    end
  end.

End Reading.

(** ---- What the operator can count on ---- *)

Lemma pieces_are_read :
  forall (source place file rest : Type) (reads : list (asked_for source place file * came place file rest)) which,
    unfinished reads = Some which -> exists wanted, In (wanted, Only_pieces which) reads.
Proof.
  intros source place file rest reads which.
  induction reads as [|(wanted, what) later IH]; intros H; [discriminate H|]. cbn [unfinished] in H.
  destruct what as [stopped ended names| | |this].
  - destruct (IH H) as (other & I). exists other. right. exact I.
  - destruct (IH H) as (other & I). exists other. right. exact I.
  - destruct (IH H) as (other & I). exists other. right. exact I.
  - injection H as <-. exists wanted. left. reflexivity.
Qed.

Section What_holds.
Context {source place file rest grant : Type}.
Variable same_source : source -> source -> bool.
Variable same_place : place -> place -> bool.
Variable same_file : file -> file -> bool.
Variable name_of : grant -> source.
Hypothesis source_is_equal : forall a b, same_source a b = true <-> a = b.
Hypothesis place_is_equal : forall a b, same_place a b = true <-> a = b.
Hypothesis file_is_equal : forall a b, same_file a b = true <-> a = b.

Abbreviation read := (asked_for source place file * came place file rest)%type.
Abbreviation pages := (@pages_of source place file rest same_source).
Abbreviation refusals := (@refused_of source place file rest same_source).
Abbreviation asked := (@was_asked_for source place file rest same_source same_file).
Abbreviation next_one := (@next_of source place file rest same_source same_file grant name_of).
Abbreviation choose_next := (@next_read source place file rest same_source same_file grant name_of).
Abbreviation start := (@start_of source place file rest same_source same_place).

(** Everything of this source was read: the last page says that the source
    ended there, and each file that a page names was asked for. *)
Definition all_read (reads : list read) (whose : source) : Prop :=
  (exists stopped names, last_of (pages whose reads) = Some (stopped, true, names))
  /\ (forall one which, In one (pages whose reads) -> In which (named_by one) ->
      exists what, In (A_file_of whose which, what) reads).

Lemma asked_means :
  forall whose (reads : list read) which,
    asked whose reads which = true <-> exists what, In (A_file_of whose which, what) reads.
Proof.
  intros whose reads which. unfold was_asked_for. rewrite existsb_exists. split.
  - intros ((wanted, what) & I & T). unfold is_that_file in T. cbn [fst] in T.
    destruct wanted as [its from|its this|]; try discriminate T.
    apply andb_true_iff in T. destruct T as (S & F). apply source_is_equal in S. apply file_is_equal in F.
    subst its this. exists what. exact I.
  - intros (what & I). exists (A_file_of whose which, what). split; [exact I|].
    unfold is_that_file. cbn [fst]. apply andb_true_iff.
    split; [apply source_is_equal | apply file_is_equal]; reflexivity.
Qed.

Lemma nothing_next :
  forall (reads : list read) one, next_one reads one = None <-> all_read reads (name_of one).
Proof.
  intros reads one. unfold next_of, all_read. generalize (name_of one) as whose. intros whose. split.
  - intros H. destruct (last_of (pages whose reads)) as [[[stopped ended] names]|] eqn:L; [|discriminate H].
    destruct ended; [|discriminate H].
    destruct (find (fun which => negb (asked whose reads which)) (flat_map named_by (pages whose reads)))
      as [which|] eqn:F; [discriminate H|].
    split; [exists stopped, names; reflexivity|].
    intros it which I N. apply asked_means.
    assert (M : In which (flat_map named_by (pages whose reads)))
      by (apply in_flat_map; exists it; split; [exact I | exact N]).
    pose proof (find_none _ _ F which M) as Z. cbv beta in Z. apply negb_false_iff in Z. exact Z.
  - intros ((stopped & names & L) & A). rewrite L.
    destruct (find (fun which => negb (asked whose reads which)) (flat_map named_by (pages whose reads)))
      as [which|] eqn:F; [|reflexivity].
    apply find_some in F. destruct F as (M & T). cbv beta in T. apply in_flat_map in M. destruct M as (it & I & N).
    apply negb_true_iff in T.
    assert (Y : asked whose reads which = true) by (apply asked_means; exact (A it which I N)).
    rewrite Y in T. discriminate T.
Qed.

(** Reading ends only when every granted source was read to its end, with every
    file that its commits name, and no result is still coming in pieces. Then
    it does end. *)
Theorem reading_ends_when_everything_was_read :
  forall granted (reads : list read),
    choose_next granted reads = None <->
    unfinished reads = None /\ forall one, In one granted -> all_read reads (name_of one).
Proof.
  intros granted reads. unfold next_read. destruct (unfinished reads) as [which|].
  { split; [intros H; discriminate H | intros (H & _); discriminate H]. }
  induction granted as [|first others IH]; cbn [next_among].
  - split; [intros _; split; [reflexivity | intros one []] | reflexivity].
  - destruct (next_one reads first) as [found|] eqn:N.
    + split; [intros H; discriminate H|]. intros (_ & A).
      assert (Z : next_one reads first = None) by (apply nothing_next; apply A; left; reflexivity).
      rewrite Z in N. discriminate N.
    + rewrite IH. split; intros (U & A); (split; [exact U|]).
      * intros one [<- | I]; [apply nothing_next; exact N | exact (A one I)].
      * intros one I. apply A. right. exact I.
Qed.

(** What the next read is about. *)
Definition is_right (granted : list grant) (reads : list read) (found : next grant place file rest) : Prop :=
  match found with
  | The_rest which => exists wanted, In (wanted, Only_pieces which) reads
  | The_first_page one => In one granted /\ pages (name_of one) reads = []
  | The_page_after one from =>
    In one granted /\ exists names, last_of (pages (name_of one) reads) = Some (from, false, names)
  | The_file one which =>
    In one granted
    /\ (exists it, In it (pages (name_of one) reads) /\ In which (named_by it))
    /\ (forall what, ~ In (A_file_of (name_of one) which, what) reads)
  end.

Lemma next_of_one_is_right :
  forall (reads : list read) one others found,
    next_one reads one = Some found -> is_right (one :: others) reads found.
Proof.
  intros reads one others found N. unfold next_of in N.
  destruct (last_of (pages (name_of one) reads)) as [[[stopped ended] names]|] eqn:L.
  - destruct ended.
    + destruct (find (fun which => negb (asked (name_of one) reads which))
                  (flat_map named_by (pages (name_of one) reads))) as [which|] eqn:F; [|discriminate N].
      injection N as <-. apply find_some in F. destruct F as (M & T). cbv beta in T. apply in_flat_map in M.
      cbn [is_right]. split; [left; reflexivity|]. split; [exact M|].
      intros what I. apply negb_true_iff in T.
      assert (Y : asked (name_of one) reads which = true) by (apply asked_means; exists what; exact I).
      rewrite Y in T. discriminate T.
    + injection N as <-. cbn [is_right]. split; [left; reflexivity|]. exists names. exact L.
  - injection N as <-. cbn [is_right]. split; [left; reflexivity|].
    destruct (pages (name_of one) reads) as [|it more]; [reflexivity|].
    cbn [last_of] in L. destruct (last_of more); discriminate L.
Qed.

(** Only granted sources are read. A page begins where the last one stopped. A
    file is read because a commit names it, and it is asked for once. *)
Theorem each_read_is_granted_and_new :
  forall granted (reads : list read) found,
    choose_next granted reads = Some found -> is_right granted reads found.
Proof.
  intros granted reads found. unfold next_read. destruct (unfinished reads) as [which|] eqn:U.
  { intros H. injection H as <-. cbn [is_right]. exact (pieces_are_read _ _ _ _ reads which U). }
  induction granted as [|first others IH]; cbn [next_among]; intros H; [discriminate H|].
  destruct (next_one reads first) as [it|] eqn:N.
  - injection H as <-. exact (next_of_one_is_right reads first others it N).
  - specialize (IH H). destruct found as [which|one|one from|one which]; cbn [is_right] in *.
    + exact IH.
    + destruct IH as (G & P). split; [right; exact G | exact P].
    + destruct IH as (G & P). split; [right; exact G | exact P].
    + destruct IH as (G & P). split; [right; exact G | exact P].
Qed.

(** An earlier session, with whether it asked its questions, left this source at
    a place: it asked, and its last page stopped there. *)
Definition left_at (whose : source) (session : bool * list read) (where_ : place) : Prop :=
  fst session = true /\ exists ended names, last_of (pages whose (snd session)) = Some (where_, ended, names).

Definition refused_in (whose : source) (sessions : list (bool * list read)) : list place :=
  flat_map (fun session => refusals whose (snd session)) sessions.

Lemma going_further :
  forall whose refused counts (reads : list read) more,
    look_back same_source same_place whose refused counts reads = Look_further more ->
    more = refusals whose reads ++ refused
    /\ (forall where_, left_at whose (counts, reads) where_ -> In where_ refused).
Proof.
  intros whose refused counts reads more B. unfold look_back in B. destruct counts.
  - destruct (last_of (pages whose reads)) as [[[it ended] names]|] eqn:L.
    + destruct (existsb (same_place it) refused) eqn:E; [|discriminate B]. injection B as <-.
      split; [reflexivity|]. intros where_ (_ & other & these & A). cbn [snd] in A. rewrite L in A.
      injection A as A1 A2 A3. subst where_.
      apply existsb_exists in E. destruct E as (same & I & S). apply place_is_equal in S. subst same. exact I.
    + injection B as <-. split; [reflexivity|].
      intros where_ (_ & other & these & A). cbn [snd] in A. rewrite L in A. discriminate A.
  - injection B as <-. split; [reflexivity|]. intros where_ (F & _). discriminate F.
Qed.

Lemma refused_one_more :
  forall whose counts (reads : list read) later refused where_,
    In where_ (refused_in whose ((counts, reads) :: later) ++ refused) <->
    In where_ (refused_in whose later ++ refusals whose reads ++ refused).
Proof.
  intros whose counts reads later refused where_. unfold refused_in. cbn [flat_map snd].
  rewrite !in_app_iff. tauto.
Qed.

Lemma start_is_found :
  forall whose (earlier : list (bool * list read)) refused from,
    start whose refused earlier = Some from ->
    exists later session older, earlier = later ++ session :: older
      /\ left_at whose session from
      /\ ~ In from (refused_in whose later ++ refused)
      /\ (forall other where_, In other later -> left_at whose other where_ ->
          In where_ (refused_in whose later ++ refused)).
Proof.
  intros whose earlier. induction earlier as [|(counts, reads) older IH]; intros refused from H; [discriminate H|].
  cbn [start_of] in H.
  destruct (look_back same_source same_place whose refused counts reads) as [stopped|more] eqn:B.
  - injection H as <-. exists [], (counts, reads), older. split; [reflexivity|].
    unfold look_back in B. destruct counts; [|discriminate B].
    destruct (last_of (pages whose reads)) as [[[it ended] names]|] eqn:L; [|discriminate B].
    destruct (existsb (same_place it) refused) eqn:E; [discriminate B|]. injection B as <-.
    split; [split; [reflexivity | exists ended, names; exact L]|]. split; [|intros other where_ []].
    cbn [refused_in flat_map app]. intros I.
    assert (Y : existsb (same_place it) refused = true)
      by (apply existsb_exists; exists it; split; [exact I | apply place_is_equal; reflexivity]).
    rewrite Y in E. discriminate E.
  - apply going_further in B. destruct B as (M & C). subst more.
    destruct (IH _ _ H) as (later & session & rest_of & E & A & N & F).
    exists ((counts, reads) :: later), session, rest_of. split; [rewrite E; reflexivity|]. split; [exact A|].
    split.
    + intros I. apply N. apply refused_one_more in I. exact I.
    + intros other where_ [<- | I] L; apply refused_one_more.
      * apply in_app_iff. right. apply in_app_iff. right. apply C. exact L.
      * exact (F other where_ I L).
Qed.

(** A new session starts where the latest session that asked its questions
    stopped. It passes over a session only when the host refused the place where
    that one stopped. [earlier] has the latest session first. *)
Theorem a_session_starts_where_the_last_one_stopped :
  forall whose (earlier : list (bool * list read)) from,
    start whose [] earlier = Some from ->
    exists later session older, earlier = later ++ session :: older
      /\ left_at whose session from
      /\ ~ In from (refused_in whose later)
      /\ (forall other where_, In other later -> left_at whose other where_ -> In where_ (refused_in whose later)).
Proof.
  intros whose earlier from H. destruct (start_is_found whose earlier [] from H) as (later & session & older & E & A & N & F).
  rewrite app_nil_r in N. exists later, session, older. split; [exact E|]. split; [exact A|]. split; [exact N|].
  intros other where_ I L. specialize (F other where_ I L). rewrite app_nil_r in F. exact F.
Qed.

(** It starts from the beginning only when no earlier session left a place that
    the host still knows. *)
Theorem a_session_starts_over_only_without_a_place :
  forall whose (earlier : list (bool * list read)),
    start whose [] earlier = None ->
    forall other where_, In other earlier -> left_at whose other where_ -> In where_ (refused_in whose earlier).
Proof.
  intros whose earlier H.
  assert (All_refused : forall (sessions : list (bool * list read)) refused, start whose refused sessions = None ->
      forall other where_, In other sessions -> left_at whose other where_ ->
      In where_ (refused_in whose sessions ++ refused)).
  { intros sessions. induction sessions as [|(counts, reads) older IH]; intros refused N other where_ I L; [destruct I|].
    cbn [start_of] in N.
    destruct (look_back same_source same_place whose refused counts reads) as [stopped|more] eqn:B; [discriminate N|].
    apply going_further in B. destruct B as (M & C). subst more. apply refused_one_more. destruct I as [<- | I].
    - apply in_app_iff. right. apply in_app_iff. right. apply C. exact L.
    - exact (IH _ N other where_ I L). }
  intros other where_ I L. specialize (All_refused earlier [] H other where_ I L).
  rewrite app_nil_r in All_refused. exact All_refused.
Qed.

End What_holds.
