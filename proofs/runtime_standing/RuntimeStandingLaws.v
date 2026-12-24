(** Runtime standing laws: the one state the Quotas now tab shows for a
    runtime, defined from the class the dispatcher's Keeper walk gives that
    runtime's candidate, with mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable core to
    [lib/runtime_standing_laws/runtime_standing_laws.{ml,mli}].

    The model follows RFC quotas-says-who-works-what-is-usable-and-when-
    limits-free, D4 "판정의 증명":
    - the observation cell of one runtime candidate and the functions that
      add an observation to it (today
      [lib/runtime/runtime_candidate_backpressure_state.ml])
    - the dispatcher's class and stable order for Keeper candidates
      ([demotion_at] and [CandidateOrder.order] in
      [lib/runtime/runtime_candidate_standing.ml])
    - the runtime state, the account state, and the next time a state can
      change.

    Time and the recording Keeper are type parameters. The caller passes the
    strict order on time ([time_lt], built from [Float.compare] in OCaml) and
    recorder identity ([same_recorder]). The theorems assume [time_lt] is a
    strict weak order; the [Hypothesis] lines below state it.

    Outside the Rocq proof boundary (in OCaml):
    - mapping [Keeper_runtime_failure_route.route] to a [cause];
    - the end of a rate limit's rest ([rate_rest_end]: the noted time plus
      the usable Retry-After, at least one second, or the floor), and the end
      of a scope's rest ([Runtime_quota_window.rest]);
    - clock reads, frame reads, and finding a runtime's quota scope. *)

From Stdlib Require Import List Bool Sorted Sorting.Permutation.
Import ListNotations.

(** The failures a Keeper walk marks on a candidate: it did not answer, and
    the cause is neither its rate limit nor MASC's own capacity. *)
Inductive attempt_failure :=
| Server_error
| Provider_capacity
| Network_transient
| Provider_timeout.

Definition all_attempt_failures : list attempt_failure :=
  [ Server_error; Provider_capacity; Network_transient; Provider_timeout ].

(** Why a runtime is blocked or deferred, and why its last call failed. *)
Inductive cause :=
| Cause_rate
| Cause_window
| Cause_payment
| Cause_credential
| Cause_provider
| Cause_connection
| Cause_request
| Cause_key_missing
| Cause_program_missing.

Definition all_causes : list cause :=
  [ Cause_rate; Cause_window; Cause_payment; Cause_credential
  ; Cause_provider; Cause_connection; Cause_request; Cause_key_missing
  ; Cause_program_missing ].

(** The five states, in the order the first that holds is chosen. *)
Inductive state :=
| Blocked_account
| Deferred
| Blocked
| Verified
| Unverified.

Definition all_states : list state :=
  [ Blocked_account; Deferred; Blocked; Verified; Unverified ].

(** The dispatcher's three classes. A Keeper walk places candidates in this
    order, keeping the declared order inside each class. *)
Inductive demotion :=
| Not_demoted
| Failed_without_rest
| Told_to_rest.

Definition all_demotions : list demotion :=
  [ Not_demoted; Failed_without_rest; Told_to_rest ].

(** Classify each occurrence once, in source order. The accumulator of
    each class is reversed. The sole order of the classes is [all_demotions].
    The filter specification below is declarative and is not extracted. *)
Module CandidateOrder.
Section Candidates.
Context {A : Type}.
Variable classify : A -> demotion.

Definition finish (ready failed resting : list A) : list A :=
  let bucket d := match d with
    | Not_demoted => ready
    | Failed_without_rest => failed
    | Told_to_rest => resting
    end in
  fold_right (fun d tail => rev_append (bucket d) tail) [] all_demotions.

Fixpoint collect (xs ready failed resting : list A) : list A :=
  match xs with
  | [] => finish ready failed resting
  | x :: tail =>
    match classify x with
    | Not_demoted => collect tail (x :: ready) failed resting
    | Failed_without_rest => collect tail ready (x :: failed) resting
    | Told_to_rest => collect tail ready failed (x :: resting)
    end
  end.

Definition order xs := collect xs [] [] [].

Definition selected (wanted : demotion) (x : A) :=
  match wanted, classify x with
  | Not_demoted, Not_demoted
  | Failed_without_rest, Failed_without_rest
  | Told_to_rest, Told_to_rest => true
  | _, _ => false
  end.

Lemma collect_spec xs : forall ready failed resting,
  collect xs ready failed resting =
    rev ready ++ filter (selected Not_demoted) xs ++
    rev failed ++ filter (selected Failed_without_rest) xs ++
    rev resting ++ filter (selected Told_to_rest) xs.
Proof.
  induction xs as [|x xs IH]; intros ready failed resting.
  - cbn [collect finish all_demotions fold_right filter]. now rewrite !rev_append_rev.
  - cbn [collect filter]. unfold selected in *.
    destruct (classify x); rewrite IH; cbn [rev]; now rewrite <- !app_assoc.
Qed.

Theorem stable_classes xs :
  order xs =
    filter (selected Not_demoted) xs ++
    filter (selected Failed_without_rest) xs ++
    filter (selected Told_to_rest) xs.
Proof. unfold order. rewrite collect_spec. reflexivity. Qed.

Theorem keeps_every_occurrence xs : Permutation xs (order xs).
Proof.
  rewrite stable_classes. induction xs as [|x xs IH]; [constructor|].
  cbn [filter]. unfold selected in *. destruct (classify x).
  - now apply perm_skip.
  - eapply Permutation_trans; [apply perm_skip; exact IH|].
    apply Permutation_middle.
  - eapply Permutation_trans; [apply perm_skip; exact IH|].
    rewrite !app_assoc. apply Permutation_middle.
Qed.

End Candidates.
End CandidateOrder.

(** Who set the end of a rest: the provider stated it (Retry-After, a stated
    reset), or MASC chose it (the floor after a 429 without Retry-After, the
    cap after an undated refusal). *)
Inductive until_by :=
| By_provider
| By_masc.

Definition all_until_bys : list until_by := [ By_provider; By_masc ].

(** What a scope rests for: a spent usage window or a refused payment. *)
Inductive scope_rest_cause :=
| Scope_window
| Scope_payment.

Definition attempt_failure_cause (f : attempt_failure) : cause :=
  match f with
  | Network_transient => Cause_connection
  | Server_error | Provider_capacity | Provider_timeout => Cause_provider
  end.

Definition scope_rest_cause_cause (c : scope_rest_cause) : cause :=
  match c with
  | Scope_window => Cause_window
  | Scope_payment => Cause_payment
  end.

(** The facts about an account that block every runtime on it. The caller
    reads them from the credential state and the scope refusal table.
    [af_program_missing]: the account answers through an official client, and
    the program of that client is not on this computer.
    [af_every_request_refused]: the smallest request MASC composes was
    refused with no reason, as the request before it was. The provider named
    no cause, so it is shown as a refused request, not as a credential or a
    payment. *)
Record account_facts := {
  af_program_missing : bool;
  af_key_missing : bool;
  af_credential_refused : bool;
  af_payment_refused_undated : bool;
  af_quota_refused_undated : bool;
  af_every_request_refused : bool
}.

Definition no_account_facts : account_facts :=
  {| af_program_missing := false
   ; af_key_missing := false
   ; af_credential_refused := false
   ; af_payment_refused_undated := false
   ; af_quota_refused_undated := false
   ; af_every_request_refused := false |}.

(** When several facts hold, one is shown: program missing, then key missing,
    then credential, then payment, then usage window, then every request
    refused. Without the program neither a key nor a login helps. A cause the
    provider stated comes before the one MASC infers. *)
Definition account_cause (a : account_facts) : option cause :=
  if af_program_missing a then Some Cause_program_missing
  else if af_key_missing a then Some Cause_key_missing
  else if af_credential_refused a then Some Cause_credential
  else if af_payment_refused_undated a then Some Cause_payment
  else if af_quota_refused_undated a then Some Cause_window
  else if af_every_request_refused a then Some Cause_request
  else None.

Section Standing.

Variable time : Type.

(** [time_lt a b]: [a] is strictly before [b]. *)
Variable time_lt : time -> time -> bool.

Variable recorder : Type.

(** Whether two recorders name the same Keeper. *)
Variable same_recorder : recorder -> recorder -> bool.

(** A 429 the candidate answered with. [rl_retry_ends] is the noted time
    plus the provider's usable Retry-After, when it sent one. *)
Record rate_limit := {
  rl_noted_at : time;
  rl_retry_ends : option time
}.

(** A failed attempt a Keeper walk marked, and the Keeper whose walk did. *)
Record failed_attempt := {
  fa_noted_at : time;
  fa_failure : attempt_failure;
  fa_recorded_by : recorder
}.

(** The last answer the candidate gave in this server process. The start
    is unknown for some exact-lane answers. *)
Record answered := {
  an_started_at : option time;
  an_at : time
}.

(** One candidate's observation cell. *)
Record cell := {
  c_rate : option rate_limit;
  c_failed : option failed_attempt;
  c_success : option answered
}.

(** The rest a scope is in: its end, who set the end, and why. *)
Record scope_rest := {
  sr_until : time;
  sr_by : until_by;
  sr_cause : scope_rest_cause
}.

Record standing := {
  st_state : state;
  st_cause : option cause;
  st_until : option (time * until_by)
}.

Inductive walk_start :=
| Fresh_walk_by (walker : recorder)
| Every_mark_demotes.

(** The end of the rest a rate limit holds its candidate back for, as the
    Keeper walk computes it: the noted time plus the usable Retry-After (at
    least one second), or plus the floor. *)
Variable rate_rest_end : rate_limit -> time.

Definition empty_cell : cell :=
  {| c_rate := None; c_failed := None; c_success := None |}.

(** Record a rate limit unless a newer one is already held. Of two at the
    same time, the one that came later stays. *)
Definition note_rate_limit (noted_at : time) (retry_ends : option time)
    (c : cell) : cell :=
  let noted := {| rl_noted_at := noted_at; rl_retry_ends := retry_ends |} in
  match c_rate c with
  | Some held =>
      if time_lt noted_at (rl_noted_at held) then c
      else {| c_rate := Some noted; c_failed := c_failed c
            ; c_success := c_success c |}
  | None =>
      {| c_rate := Some noted; c_failed := c_failed c
       ; c_success := c_success c |}
  end.

(** Record a failed attempt unless a newer one is already held. *)
Definition note_failed_attempt (noted_at : time) (failure : attempt_failure)
    (recorded_by : recorder) (c : cell) : cell :=
  let noted := {| fa_noted_at := noted_at; fa_failure := failure
                ; fa_recorded_by := recorded_by |} in
  match c_failed c with
  | Some held =>
      if time_lt noted_at (fa_noted_at held) then c
      else {| c_rate := c_rate c; c_failed := Some noted
            ; c_success := c_success c |}
  | None =>
      {| c_rate := c_rate c; c_failed := Some noted
       ; c_success := c_success c |}
  end.

(** An attempt that started at [started_at] answered: the rate limit and
    the failed attempt noted before that start no longer hold. *)
Definition clear_before_answered_attempt (started_at : time) (c : cell)
    : cell :=
  {| c_rate :=
       match c_rate c with
       | Some r => if time_lt (rl_noted_at r) started_at then None else Some r
       | None => None
       end
   ; c_failed :=
       match c_failed c with
       | Some f => if time_lt (fa_noted_at f) started_at then None else Some f
       | None => None
       end
   ; c_success := c_success c |}.

(** Keep the latest answer. *)
Definition note_success (started_at : option time) (answered_at : time)
    (c : cell) : cell :=
  let noted := {| an_started_at := started_at; an_at := answered_at |} in
  {| c_rate := c_rate c
   ; c_failed := c_failed c
   ; c_success :=
       match c_success c with
       | Some held =>
           if time_lt answered_at (an_at held) then Some held else Some noted
       | None => Some noted
       end |}.

(** An answer clears what was noted before its start, when the start is
    known, and becomes the last answer. *)
Definition note_answered (started_at : option time) (answered_at : time)
    (c : cell) : cell :=
  note_success started_at answered_at
    (match started_at with
     | Some s => clear_before_answered_attempt s c
     | None => c
     end).

(** Reading the cell at [now] drops a rate limit whose Retry-After has
    passed. *)
Definition observe (now : time) (c : cell) : cell :=
  {| c_rate :=
       match c_rate c with
       | Some r =>
           match rl_retry_ends r with
           | Some ends => if time_lt now ends then Some r else None
           | None => Some r
           end
       | None => None
       end
   ; c_failed := c_failed c
   ; c_success := c_success c |}.

(** The end of a rate limit's rest and who set it. With a Retry-After the
    rest ends at the earlier of the provider's time and the path rest, and
    the provider set it unless the path rest ends strictly first; without
    one it ends at the floor MASC chose. *)
Definition rate_rest (r : rate_limit) : time * until_by :=
  match rl_retry_ends r with
  | Some ends =>
      if time_lt (rate_rest_end r) ends then (rate_rest_end r, By_masc)
      else (ends, By_provider)
  | None => (rate_rest_end r, By_masc)
  end.

Definition rate_rest_at (now : time) (c : cell) : option (time * until_by) :=
  match c_rate c with
  | Some r =>
      let w := rate_rest r in
      if time_lt now (fst w) then Some w else None
  | None => None
  end.

Definition scope_rest_at (now : time) (s : option scope_rest)
    : option scope_rest :=
  match s with
  | Some r => if time_lt now (sr_until r) then Some r else None
  | None => None
  end.

(** Select the last active rest, giving the quota scope precedence on
    a tie. Walks only need the deadline and its owner. The account view
    also needs the cause. Only build the requested result for the winner. *)
Definition pick_rest {A : Type}
    (quota : scope_rest -> A) (rate : time * until_by -> A)
    (s : option scope_rest) (w : option (time * until_by)) : option A :=
  match s, w with
  | Some r, Some limit =>
      if time_lt (sr_until r) (fst limit) then Some (rate limit)
      else Some (quota r)
  | Some r, None => Some (quota r)
  | None, Some limit => Some (rate limit)
  | None, None => None
  end.

Definition scope_deadline (r : scope_rest) := (sr_until r, sr_by r).

Definition deferral (now : time) (s : option scope_rest) (c : cell)
    : option (cause * (time * until_by)) :=
  pick_rest (fun r => (scope_rest_cause_cause (sr_cause r), scope_deadline r))
            (fun w => (Cause_rate, w)) (scope_rest_at now s) (rate_rest_at now c).

Definition path_release (s : option scope_rest) (w : option (time * until_by))
    : option (time * until_by) :=
  pick_rest scope_deadline (fun wait => wait) s w.

Theorem path_release_is_deferral_deadline now s c :
  path_release (scope_rest_at now s) (rate_rest_at now c)
  = option_map snd (deferral now s c).
Proof.
  unfold path_release, deferral, pick_rest.
  destruct (scope_rest_at now s) as [r|], (rate_rest_at now c) as [w|];
    try reflexivity.
  destruct (time_lt (sr_until r) (fst w)); reflexivity.
Qed.

(** A failed attempt demotes the candidate, except in a fresh walk by the
    Keeper that recorded it (#38174). *)
Definition failed_attempt_demotion (w : walk_start) (f : option failed_attempt)
    : demotion :=
  match f with
  | None => Not_demoted
  | Some fa =>
      match w with
      | Fresh_walk_by walker =>
          if same_recorder walker (fa_recorded_by fa) then Not_demoted
          else Failed_without_rest
      | Every_mark_demotes => Failed_without_rest
      end
  end.

(** The dispatcher's class for a candidate at [now]. *)
Definition demotion_at (now : time) (w : walk_start) (s : option scope_rest)
    (c : cell) : demotion :=
  match deferral now s c with
  | Some _ => Told_to_rest
  | None => failed_attempt_demotion w (c_failed c)
  end.

(** The state of one runtime at [now]: an account fact first, then the
    class a walk that did not record the failed attempt gives it, then
    whether it answered in this process. *)
Definition runtime_standing (now : time) (facts : account_facts)
    (s : option scope_rest) (c : cell) : standing :=
  match account_cause facts with
  | Some k =>
      {| st_state := Blocked_account; st_cause := Some k
       ; st_until := option_map snd (deferral now s c) |}
  | None =>
      match deferral now s c with
      | Some (k, w) =>
          {| st_state := Deferred; st_cause := Some k; st_until := Some w |}
      | None =>
          match c_failed c with
          | Some fa =>
              {| st_state := Blocked
               ; st_cause := Some (attempt_failure_cause (fa_failure fa))
               ; st_until := None |}
          | None =>
              match c_success c with
              | Some _ =>
                  {| st_state := Verified; st_cause := None; st_until := None |}
              | None =>
                  {| st_state := Unverified; st_cause := None
                   ; st_until := None |}
              end
          end
      end
  end.

Definition is_state (wanted : state) (st : standing) : bool :=
  match wanted, st_state st with
  | Blocked_account, Blocked_account | Deferred, Deferred | Blocked, Blocked
  | Verified, Verified | Unverified, Unverified => true
  | Blocked_account, (Deferred | Blocked | Verified | Unverified)
  | Deferred, (Blocked_account | Blocked | Verified | Unverified)
  | Blocked, (Blocked_account | Deferred | Verified | Unverified)
  | Verified, (Blocked_account | Deferred | Blocked | Unverified)
  | Unverified, (Blocked_account | Deferred | Blocked | Verified) => false
  end.

(** The state of an account from the states of its runtimes, read in the
    same pass. An account without runtimes has none. *)
Definition account_standing (now : time) (facts : account_facts)
    (s : option scope_rest) (runtimes : list standing) : option standing :=
  match runtimes with
  | [] => None
  | _ :: _ =>
      match account_cause facts with
      | Some k =>
          Some {| st_state := Blocked_account; st_cause := Some k
                ; st_until :=
                    option_map (fun r => (sr_until r, sr_by r))
                      (scope_rest_at now s) |}
      | None =>
          if existsb (is_state Verified) runtimes then
            Some {| st_state := Verified; st_cause := None; st_until := None |}
          else
            match find (is_state Blocked) runtimes with
            | Some b => Some b
            | None =>
                match find (is_state Deferred) runtimes with
                | Some d => Some d
                | None =>
                    Some {| st_state := Unverified; st_cause := None
                          ; st_until := None |}
                end
            end
      end
  end.

Definition earlier (a b : option time) : option time :=
  match a, b with
  | Some x, Some y => if time_lt y x then Some y else Some x
  | Some x, None => Some x
  | None, y => y
  end.

(** The next time the runtime's standing can change without a new
    observation: the earliest end among the rests that hold at [now]. *)
Definition next_change (now : time) (s : option scope_rest) (c : cell)
    : option time :=
  earlier (option_map sr_until (scope_rest_at now s))
    (option_map fst (rate_rest_at now c)).

(** * Observations, for the cell law *)

Inductive observation :=
| Obs_answered (started_at : option time) (answered_at : time)
| Obs_rate_limited (noted_at : time) (retry_ends : option time)
| Obs_failed (noted_at : time) (failure : attempt_failure)
    (recorded_by : recorder)
| Obs_read (read_at : time).

Definition obs_time (o : observation) : time :=
  match o with
  | Obs_answered _ a => a
  | Obs_rate_limited n _ => n
  | Obs_failed n _ _ => n
  | Obs_read t => t
  end.

Definition apply_observation (c : cell) (o : observation) : cell :=
  match o with
  | Obs_answered s a => note_answered s a c
  | Obs_rate_limited n e => note_rate_limit n e c
  | Obs_failed n f k => note_failed_attempt n f k c
  | Obs_read t => observe t c
  end.

Definition cell_of (os : list observation) : cell :=
  fold_left apply_observation os empty_cell.

(** An answer starts no later than it answers; a Retry-After ends after
    the 429 that carried it. *)
Definition well_formed (o : observation) : Prop :=
  match o with
  | Obs_answered (Some s) a => time_lt a s = false
  | Obs_answered None _ => True
  | Obs_rate_limited n (Some e) => time_lt n e = true
  | Obs_rate_limited _ None => True
  | Obs_failed _ _ _ => True
  | Obs_read _ => True
  end.

(** [a] comes no later than [b]. *)
Definition obs_le (a b : observation) : Prop :=
  time_lt (obs_time b) (obs_time a) = false.

Fixpoint last_rate (os : list observation) : option rate_limit :=
  match os with
  | [] => None
  | o :: rest =>
      match last_rate rest with
      | Some r => Some r
      | None =>
          match o with
          | Obs_rate_limited n e =>
              Some {| rl_noted_at := n; rl_retry_ends := e |}
          | _ => None
          end
      end
  end.

Fixpoint last_failed (os : list observation) : option failed_attempt :=
  match os with
  | [] => None
  | o :: rest =>
      match last_failed rest with
      | Some f => Some f
      | None =>
          match o with
          | Obs_failed n f k =>
              Some {| fa_noted_at := n; fa_failure := f; fa_recorded_by := k |}
          | _ => None
          end
      end
  end.

Fixpoint last_answered (os : list observation) : option answered :=
  match os with
  | [] => None
  | o :: rest =>
      match last_answered rest with
      | Some a => Some a
      | None =>
          match o with
          | Obs_answered s a => Some {| an_started_at := s; an_at := a |}
          | _ => None
          end
      end
  end.

(** Some attempt that started after [t] answered. *)
Definition answered_after (os : list observation) (t : time) : bool :=
  existsb (fun o =>
    match o with
    | Obs_answered (Some s) _ => time_lt t s
    | _ => false
    end) os.

(** Some read came at or after [e]. *)
Definition read_past (os : list observation) (e : time) : bool :=
  existsb (fun o =>
    match o with
    | Obs_read t => negb (time_lt t e)
    | _ => false
    end) os.

(** What the cell holds after [os], said without folding: the latest
    failed attempt, unless an attempt that started after it answered; the
    latest rate limit, unless such an answer came or a read came at or
    after its Retry-After; and the latest answer. *)
Definition failed_def (os : list observation) : option failed_attempt :=
  match last_failed os with
  | Some f => if answered_after os (fa_noted_at f) then None else Some f
  | None => None
  end.

Definition rate_def (os : list observation) : option rate_limit :=
  match last_rate os with
  | Some r =>
      if answered_after os (rl_noted_at r) then None
      else
        match rl_retry_ends r with
        | Some e => if read_past os e then None else Some r
        | None => Some r
        end
  | None => None
  end.

Definition cell_def (os : list observation) : cell :=
  {| c_rate := rate_def os; c_failed := failed_def os
   ; c_success := last_answered os |}.

(** * Order on time *)

Hypothesis time_lt_irrefl : forall t, time_lt t t = false.
Hypothesis time_lt_trans :
  forall a b c, time_lt a b = true -> time_lt b c = true -> time_lt a c = true.
Hypothesis time_lt_cotrans :
  forall a b c, time_lt a c = true -> time_lt a b = true \/ time_lt b c = true.

Lemma le_trans : forall a b c,
  time_lt b a = false -> time_lt c b = false -> time_lt c a = false.
Proof.
  intros a b c Hba Hcb.
  destruct (time_lt c a) eqn:Hca; [| reflexivity].
  destruct (time_lt_cotrans c b a Hca) as [H | H]; congruence.
Qed.

Lemma le_lt : forall a b c,
  time_lt b a = false -> time_lt b c = true -> time_lt a c = true.
Proof.
  intros a b c Hba Hbc.
  destruct (time_lt_cotrans b a c Hbc) as [H | H]; congruence.
Qed.

Lemma lt_le : forall a b c,
  time_lt a b = true -> time_lt c b = false -> time_lt a c = true.
Proof.
  intros a b c Hab Hcb.
  destruct (time_lt_cotrans a c b Hab) as [H | H]; congruence.
Qed.

(** * L1 — the screen says what the dispatcher does *)

(** Without an account fact, a runtime is deferred exactly when the
    dispatcher tells its candidate to rest, blocked exactly when the
    candidate failed without rest, and verified or unverified exactly when
    it is not demoted. The reference walk is [Every_mark_demotes]; a fresh
    walk by a Keeper that did not record the failed attempt gives the same
    class ([a_peer_walk_reads_marks_like_every_mark_demotes]). *)
Theorem screen_state_is_the_dispatchers_class :
  forall now facts s c,
    account_cause facts = None ->
    let st := st_state (runtime_standing now facts s c) in
    let d := demotion_at now Every_mark_demotes s c in
    (st = Deferred <-> d = Told_to_rest) /\
    (st = Blocked <-> d = Failed_without_rest) /\
    ((st = Verified \/ st = Unverified) <-> d = Not_demoted).
Proof.
  intros now facts s c Hfacts st d.
  subst st d; unfold runtime_standing, demotion_at, failed_attempt_demotion.
  rewrite Hfacts.
  destruct (deferral now s c) as [[k w] |];
    [| destruct (c_failed c); [| destruct (c_success c)]];
    simpl; intuition discriminate.
Qed.

(** The Keeper that recorded a failed attempt walks the candidate in its
    declared place on its next fresh walk, while the screen shows the
    runtime blocked and every other walk demotes it. *)
Theorem recorder_walks_its_own_mark_in_place :
  forall now s c fa walker,
    deferral now s c = None ->
    c_failed c = Some fa ->
    same_recorder walker (fa_recorded_by fa) = true ->
    demotion_at now (Fresh_walk_by walker) s c = Not_demoted /\
    demotion_at now Every_mark_demotes s c = Failed_without_rest /\
    st_state (runtime_standing now no_account_facts s c) = Blocked.
Proof.
  intros now s c fa walker Hdef Hfailed Hsame.
  unfold demotion_at, runtime_standing, failed_attempt_demotion.
  rewrite Hdef, Hfailed, Hsame; simpl.
  repeat split; reflexivity.
Qed.

(** A fresh walk by a Keeper that did not record the failed attempt gives
    the candidate the class [Every_mark_demotes] gives. *)
Theorem a_peer_walk_reads_marks_like_every_mark_demotes :
  forall now s c walker,
    (forall fa, c_failed c = Some fa ->
       same_recorder walker (fa_recorded_by fa) = false) ->
    demotion_at now (Fresh_walk_by walker) s c =
    demotion_at now Every_mark_demotes s c.
Proof.
  intros now s c walker Hpeer.
  unfold demotion_at, failed_attempt_demotion.
  destruct (deferral now s c); [reflexivity |].
  destruct (c_failed c) as [fa |] eqn:Hf; [| reflexivity].
  rewrite (Hpeer fa eq_refl); reflexivity.
Qed.

(** The rest window is what the dispatcher reads in two steps today: the
    read drops a rate limit whose Retry-After passed, then the walk keeps
    the candidate back until the path rest ends. *)
Theorem rate_rest_is_the_read_then_the_path_rest :
  forall now c,
    (exists w, rate_rest_at now c = Some w) <->
    (exists r, c_rate (observe now c) = Some r /\
               time_lt now (rate_rest_end r) = true).
Proof.
  intros now c; unfold rate_rest_at, observe, rate_rest; simpl.
  destruct (c_rate c) as [r |];
    [| split; [intros [w Hw]; discriminate | intros [r [Hr _]]; discriminate]].
  destruct (rl_retry_ends r) as [e |] eqn:He.
  - destruct (time_lt (rate_rest_end r) e) eqn:Hend; simpl.
    + (* the path rest ends first *)
      split.
      * intros [w Hw]. destruct (time_lt now (rate_rest_end r)) eqn:Hnr;
          [| discriminate].
        exists r. rewrite (time_lt_trans _ _ _ Hnr Hend).
        split; [reflexivity | assumption].
      * intros [r' [Hr Hlt]]. destruct (time_lt now e) eqn:Hne; [| discriminate].
        injection Hr as <-. rewrite Hlt. eexists; reflexivity.
    + (* the provider's time ends first, or both end together *)
      split.
      * intros [w Hw]. destruct (time_lt now e) eqn:Hne; [| discriminate].
        exists r; split; [reflexivity |].
        exact (lt_le now e (rate_rest_end r) Hne Hend).
      * intros [r' [Hr Hlt]]. destruct (time_lt now e) eqn:Hne; [| discriminate].
        eexists; reflexivity.
  - simpl. split.
    + intros [w Hw]. destruct (time_lt now (rate_rest_end r)) eqn:Hnr;
        [| discriminate].
      exists r; split; [reflexivity | assumption].
    + intros [r' [Hr Hlt]]. injection Hr as <-. rewrite Hlt.
      eexists; reflexivity.
Qed.

(** * L2 — the cell means what the table says *)

Lemma last_rate_snoc : forall os o,
  last_rate (os ++ [o]) =
  match o with
  | Obs_rate_limited n e => Some {| rl_noted_at := n; rl_retry_ends := e |}
  | _ => last_rate os
  end.
Proof.
  induction os as [| x os IH]; intros o.
  - destruct o; reflexivity.
  - simpl. rewrite IH. destruct o; simpl; try reflexivity.
Qed.

Lemma last_failed_snoc : forall os o,
  last_failed (os ++ [o]) =
  match o with
  | Obs_failed n f k =>
      Some {| fa_noted_at := n; fa_failure := f; fa_recorded_by := k |}
  | _ => last_failed os
  end.
Proof.
  induction os as [| x os IH]; intros o.
  - destruct o; reflexivity.
  - simpl. rewrite IH. destruct o; simpl; try reflexivity.
Qed.

Lemma last_answered_snoc : forall os o,
  last_answered (os ++ [o]) =
  match o with
  | Obs_answered s a => Some {| an_started_at := s; an_at := a |}
  | _ => last_answered os
  end.
Proof.
  induction os as [| x os IH]; intros o.
  - destruct o; reflexivity.
  - simpl. rewrite IH. destruct o; simpl; try reflexivity.
Qed.

Lemma last_rate_in : forall os r,
  last_rate os = Some r ->
  In (Obs_rate_limited (rl_noted_at r) (rl_retry_ends r)) os.
Proof.
  induction os as [| o os IH]; intros r H; simpl in H; [discriminate |].
  destruct (last_rate os) eqn:Hl.
  - injection H as <-. right; apply IH; reflexivity.
  - destruct o; try discriminate. injection H as <-. left; reflexivity.
Qed.

Lemma last_failed_in : forall os f,
  last_failed os = Some f ->
  In (Obs_failed (fa_noted_at f) (fa_failure f) (fa_recorded_by f)) os.
Proof.
  induction os as [| o os IH]; intros f H; simpl in H; [discriminate |].
  destruct (last_failed os) eqn:Hl.
  - injection H as <-. right; apply IH; reflexivity.
  - destruct o; try discriminate. injection H as <-. left; reflexivity.
Qed.

Lemma last_answered_in : forall os a,
  last_answered os = Some a ->
  In (Obs_answered (an_started_at a) (an_at a)) os.
Proof.
  induction os as [| o os IH]; intros a H; simpl in H; [discriminate |].
  destruct (last_answered os) eqn:Hl.
  - injection H as <-. right; apply IH; reflexivity.
  - destruct o; try discriminate. injection H as <-. left; reflexivity.
Qed.

Lemma answered_after_app : forall os o t,
  answered_after (os ++ [o]) t =
  answered_after os t ||
  match o with
  | Obs_answered (Some s) _ => time_lt t s
  | _ => false
  end.
Proof.
  intros os o t; unfold answered_after; rewrite existsb_app; simpl.
  rewrite orb_false_r; reflexivity.
Qed.

Lemma read_past_app : forall os o e,
  read_past (os ++ [o]) e =
  read_past os e ||
  match o with
  | Obs_read t => negb (time_lt t e)
  | _ => false
  end.
Proof.
  intros os o e; unfold read_past; rewrite existsb_app; simpl.
  rewrite orb_false_r; reflexivity.
Qed.

(** No attempt in [os], all no later than [t], started after [t]. *)
Lemma no_answer_started_after : forall os t,
  Forall (fun x => time_lt t (obs_time x) = false) os ->
  Forall well_formed os ->
  answered_after os t = false.
Proof.
  induction os as [| x os IH]; intros t Hle Hwf; [reflexivity |].
  inversion Hle as [| ? ? Hx Hrest]; inversion Hwf as [| ? ? Hwx Hwrest];
    subst.
  unfold answered_after in *; simpl. rewrite IH by assumption.
  rewrite orb_false_r.
  destruct x as [[s |] a | n e | n f k | r]; simpl in *; try reflexivity.
  apply (le_trans s a t); assumption.
Qed.

(** No read in [os], all no later than [n], came at or after [e > n]. *)
Lemma no_read_past : forall os n e,
  Forall (fun x => time_lt n (obs_time x) = false) os ->
  time_lt n e = true ->
  read_past os e = false.
Proof.
  induction os as [| x os IH]; intros n e Hle Hne; [reflexivity |].
  inversion Hle as [| ? ? Hx Hrest]; subst.
  unfold read_past in *; simpl. rewrite (IH n e) by assumption.
  rewrite orb_false_r.
  destruct x as [s a | m e' | m f k | r]; simpl in *; try reflexivity.
  rewrite (le_lt r n e Hx Hne); reflexivity.
Qed.

Lemma strongly_sorted_snoc : forall (R : observation -> observation -> Prop) os o,
  StronglySorted R (os ++ [o]) ->
  StronglySorted R os /\ Forall (fun x => R x o) os.
Proof.
  intros R; induction os as [| x os IH]; intros o H.
  - split; constructor.
  - simpl in H. inversion H as [| ? ? Hs Hf]; subst.
    destruct (IH o Hs) as [Hs' Hf'].
    apply Forall_app in Hf as [Hfx Hfo].
    inversion Hfo; subst.
    split; [constructor; assumption | constructor; assumption].
Qed.

Lemma forall_snoc : forall (P : observation -> Prop) os o,
  Forall P (os ++ [o]) -> Forall P os /\ P o.
Proof.
  intros P os o H. apply Forall_app in H as [H1 H2].
  inversion H2; subst; split; assumption.
Qed.

Lemma before_o : forall os o,
  Forall (fun x => obs_le x o) os ->
  Forall (fun x => time_lt (obs_time o) (obs_time x) = false) os.
Proof. intros os o H; exact H. Qed.

(** Split every remaining boolean and option the two sides branch on. A
    split is kept as a hypothesis, so the same test that a reduction exposes
    later takes the same branch. *)
Ltac decide_atoms :=
  repeat (
    first
      [ match goal with
        | H : ?b = true |- context [?b] => rewrite H
        | H : ?b = false |- context [?b] => rewrite H
        | H : rl_retry_ends ?r = _ |- context [rl_retry_ends ?r] => rewrite H
        end
      | match goal with
        | |- context [answered_after ?l ?t] =>
            destruct (answered_after l t) eqn:?
        | |- context [read_past ?l ?e] => destruct (read_past l e) eqn:?
        | |- context [time_lt ?x ?y] => destruct (time_lt x y) eqn:?
        | |- context [rl_retry_ends ?r] => destruct (rl_retry_ends r) eqn:?
        end ];
    cbn; rewrite ?answered_after_app, ?read_past_app; cbn;
    rewrite ?orb_false_r);
  reflexivity.

(** Folding observations that arrive in time order gives the cell the
    definition describes. *)
Theorem cell_is_its_definition :
  forall os,
    StronglySorted obs_le os ->
    Forall well_formed os ->
    cell_of os = cell_def os.
Proof.
  induction os as [| o os IH] using rev_ind; intros Hsorted Hwf.
  - reflexivity.
  - destruct (strongly_sorted_snoc obs_le os o Hsorted) as [Hs Hbefore].
    destruct (forall_snoc well_formed os o Hwf) as [Hwfs Hwo].
    unfold cell_of in *. rewrite fold_left_app. cbn [fold_left].
    rewrite (IH Hs Hwfs). clear IH.
    pose proof (before_o os o Hbefore) as Hle.
    unfold cell_def, rate_def, failed_def.
    rewrite last_rate_snoc, last_failed_snoc, last_answered_snoc.
    destruct o as [started a | n e | n f k | t]; cbn [obs_time] in Hle.
    + (* an answer: it clears what was noted before its start *)
      assert (Hsucc : forall x, last_answered os = Some x ->
                time_lt a (an_at x) = false).
      { intros x Hx. apply last_answered_in in Hx.
        rewrite Forall_forall in Hle. apply (Hle _ Hx). }
      destruct (last_answered os) as [x |] eqn:Hx;
        [pose proof (Hsucc x eq_refl) as Hax |];
        destruct (last_rate os) as [r |]; destruct (last_failed os) as [g |];
        destruct started as [s |];
        unfold apply_observation, note_answered, note_success,
          clear_before_answered_attempt;
        cbn; rewrite ?answered_after_app, ?read_past_app; cbn; rewrite ?orb_false_r; try rewrite Hax; decide_atoms.
    + (* a rate limit: it is the latest, and nothing before it clears it *)
      pose proof (no_answer_started_after os n Hle Hwfs) as Hna.
      destruct e as [e' |].
      * pose proof (no_read_past os n e' Hle Hwo) as Hrp.
        destruct (last_rate os) as [r |] eqn:Hr;
          [assert (Hrn : time_lt n (rl_noted_at r) = false)
             by (apply last_rate_in in Hr; rewrite Forall_forall in Hle;
                 apply (Hle _ Hr)) |];
          destruct (last_failed os) as [g |]; destruct (last_answered os) as [x |];
          unfold apply_observation, note_rate_limit; cbn;
          rewrite ?answered_after_app, ?read_past_app; cbn;
          rewrite ?orb_false_r, ?Hna, ?Hrp; try rewrite Hrn; decide_atoms.
      * destruct (last_rate os) as [r |] eqn:Hr;
          [assert (Hrn : time_lt n (rl_noted_at r) = false)
             by (apply last_rate_in in Hr; rewrite Forall_forall in Hle;
                 apply (Hle _ Hr)) |];
          destruct (last_failed os) as [g |]; destruct (last_answered os) as [x |];
          unfold apply_observation, note_rate_limit; cbn;
          rewrite ?answered_after_app, ?read_past_app; cbn;
          rewrite ?orb_false_r, ?Hna; try rewrite Hrn; decide_atoms.
    + (* a failed attempt: it is the latest, and nothing before it clears it *)
      pose proof (no_answer_started_after os n Hle Hwfs) as Hna.
      destruct (last_failed os) as [g |] eqn:Hg;
        [assert (Hgn : time_lt n (fa_noted_at g) = false)
           by (apply last_failed_in in Hg; rewrite Forall_forall in Hle;
               apply (Hle _ Hg)) |];
        destruct (last_rate os) as [r |]; destruct (last_answered os) as [x |];
        unfold apply_observation, note_failed_attempt; cbn;
        rewrite ?answered_after_app, ?read_past_app; cbn;
        rewrite ?orb_false_r, ?Hna; try rewrite Hgn; decide_atoms.
    + (* a read: it drops a rate limit whose Retry-After passed *)
      destruct (last_rate os) as [r |]; destruct (last_failed os) as [g |];
        destruct (last_answered os) as [x |];
        unfold apply_observation, observe; cbn; rewrite ?answered_after_app, ?read_past_app; cbn; rewrite ?orb_false_r;
        decide_atoms.
Qed.

(** * L3 — nothing changes before the next change *)

Lemma earlier_bounds : forall t a b,
  match earlier a b with Some n => time_lt t n = true | None => True end ->
  (forall x, a = Some x -> time_lt t x = true) /\
  (forall y, b = Some y -> time_lt t y = true).
Proof.
  intros t a b H.
  destruct a as [x |], b as [y |]; simpl in H.
  - destruct (time_lt y x) eqn:Hyx.
    + split; intros z Hz; injection Hz as <-;
        [eapply time_lt_trans; eassumption | assumption].
    + split; intros z Hz; injection Hz as <-;
        [assumption | eapply lt_le; eassumption].
  - split; intros z Hz; [injection Hz as <-; assumption | discriminate].
  - split; intros z Hz; [discriminate | injection Hz as <-; assumption].
  - split; intros z Hz; discriminate.
Qed.

Lemma scope_rest_stable : forall now t s,
  time_lt t now = false ->
  (forall x, option_map sr_until (scope_rest_at now s) = Some x ->
     time_lt t x = true) ->
  scope_rest_at t s = scope_rest_at now s.
Proof.
  intros now t s Hle Hbound.
  destruct s as [r |]; [| reflexivity]. unfold scope_rest_at in *.
  destruct (time_lt now (sr_until r)) eqn:Hn.
  - rewrite (Hbound (sr_until r) eq_refl); reflexivity.
  - destruct (time_lt t (sr_until r)) eqn:Ht; [| reflexivity].
    destruct (time_lt_cotrans t now (sr_until r) Ht); congruence.
Qed.

Lemma rate_rest_stable : forall now t c,
  time_lt t now = false ->
  (forall y, option_map fst (rate_rest_at now c) = Some y ->
     time_lt t y = true) ->
  rate_rest_at t c = rate_rest_at now c.
Proof.
  intros now t c Hle Hbound.
  unfold rate_rest_at in *. destruct (c_rate c) as [r |]; [| reflexivity].
  destruct (time_lt now (fst (rate_rest r))) eqn:Hn.
  - rewrite (Hbound (fst (rate_rest r)) eq_refl); reflexivity.
  - destruct (time_lt t (fst (rate_rest r))) eqn:Ht; [| reflexivity].
    destruct (time_lt_cotrans t now (fst (rate_rest r)) Ht); congruence.
Qed.

(** The next change is strictly after [now]: it is the end of a rest that
    still holds. *)
Theorem the_next_change_is_ahead :
  forall now s c n, next_change now s c = Some n -> time_lt now n = true.
Proof.
  intros now s c n H. unfold next_change in H.
  assert (Hs : forall x, option_map sr_until (scope_rest_at now s) = Some x ->
             time_lt now x = true).
  { intros x Hx. destruct s as [r |]; simpl in Hx; [| discriminate].
    destruct (time_lt now (sr_until r)) eqn:E; simpl in Hx;
      [injection Hx as <-; exact E | discriminate]. }
  assert (Hr : forall y, option_map fst (rate_rest_at now c) = Some y ->
             time_lt now y = true).
  { intros y Hy. unfold rate_rest_at in Hy.
    destruct (c_rate c) as [r |]; simpl in Hy; [| discriminate].
    destruct (time_lt now (fst (rate_rest r))) eqn:E; simpl in Hy;
      [injection Hy as <-; exact E | discriminate]. }
  destruct (option_map sr_until (scope_rest_at now s)) as [x |] eqn:Ex;
    destruct (option_map fst (rate_rest_at now c)) as [y |] eqn:Ey;
    simpl in H; try discriminate.
  - destruct (time_lt y x); injection H as <-; auto.
  - injection H as <-; auto.
  - injection H as <-; auto.
Qed.

(** From [now] until the next change, the standing stays the same; with no
    next change, it stays until a new observation comes. *)
Theorem standing_holds_until_the_next_change :
  forall now t facts s c,
    time_lt t now = false ->
    match next_change now s c with
    | Some n => time_lt t n = true
    | None => True
    end ->
    runtime_standing t facts s c = runtime_standing now facts s c.
Proof.
  intros now t facts s c Hle Hnext.
  destruct (earlier_bounds t _ _ Hnext) as [Hs Hr].
  assert (Hdef : deferral t s c = deferral now s c).
  { unfold deferral.
    rewrite (scope_rest_stable now t s Hle Hs).
    rewrite (rate_rest_stable now t c Hle Hr).
    reflexivity. }
  unfold runtime_standing. rewrite Hdef. reflexivity.
Qed.

(** * L4 — what comes first, and where a runtime starts *)

Theorem an_account_fact_blocks_every_runtime :
  forall now facts s c,
    account_cause facts <> None ->
    st_state (runtime_standing now facts s c) = Blocked_account.
Proof.
  intros now facts s c H; unfold runtime_standing.
  destruct (account_cause facts); [reflexivity | congruence].
Qed.

(** Whatever else holds of the account, the missing program is what a person
    has to see to first. *)
Theorem a_missing_program_is_named_first :
  forall now facts s c,
    af_program_missing facts = true ->
    st_state (runtime_standing now facts s c) = Blocked_account /\
    st_cause (runtime_standing now facts s c) = Some Cause_program_missing.
Proof.
  intros now facts s c H; unfold runtime_standing, account_cause.
  rewrite H; split; reflexivity.
Qed.

Theorem an_unseen_runtime_is_unverified :
  forall now s,
    scope_rest_at now s = None ->
    runtime_standing now no_account_facts s empty_cell =
    {| st_state := Unverified; st_cause := None; st_until := None |}.
Proof.
  intros now s H; unfold runtime_standing, deferral; simpl.
  rewrite H; reflexivity.
Qed.

(** A scope's rest defers a runtime whose own cell is empty: another
    runtime on the same scope was refused with a date, or a usage read
    found the window spent. *)
Theorem a_scope_rest_defers_an_unseen_runtime :
  forall now s r,
    scope_rest_at now s = Some r ->
    runtime_standing now no_account_facts s empty_cell =
    {| st_state := Deferred
     ; st_cause := Some (scope_rest_cause_cause (sr_cause r))
     ; st_until := Some (sr_until r, sr_by r) |}.
Proof.
  intros now s r H; unfold runtime_standing, deferral; simpl.
  rewrite H; reflexivity.
Qed.

(** * L5 — the account line *)

Theorem an_account_without_runtimes_has_no_standing :
  forall now facts s, account_standing now facts s [] = None.
Proof. reflexivity. Qed.

Lemma find_is_state : forall wanted l,
  match find (is_state wanted) l with
  | Some x => existsb (is_state wanted) l = true /\ st_state x = wanted
  | None => existsb (is_state wanted) l = false
  end.
Proof.
  intros wanted l. induction l as [| y ys IHy]; simpl; [reflexivity |].
  destruct (is_state wanted y) eqn:Hy.
  - split; [reflexivity |].
    unfold is_state in Hy.
    destruct (st_state y) eqn:E; destruct wanted;
      cbn in Hy; first [reflexivity | discriminate].
  - destruct (find (is_state wanted) ys); exact IHy.
Qed.

Lemma account_standing_of_states :
  forall now facts s runtimes,
    account_cause facts = None ->
    runtimes <> [] ->
    option_map st_state (account_standing now facts s runtimes) =
    Some (if existsb (is_state Verified) runtimes then Verified
          else if existsb (is_state Blocked) runtimes then Blocked
          else if existsb (is_state Deferred) runtimes then Deferred
          else Unverified).
Proof.
  intros now facts s runtimes Hfacts Hne.
  destruct runtimes as [| r0 rest]; [congruence |].
  unfold account_standing; rewrite Hfacts.
  destruct (existsb (is_state Verified) (r0 :: rest)); [reflexivity |].
  pose proof (find_is_state Blocked (r0 :: rest)) as Hb.
  pose proof (find_is_state Deferred (r0 :: rest)) as Hd.
  destruct (find (is_state Blocked) (r0 :: rest)) as [b |].
  - destruct Hb as [-> Hst]; simpl; rewrite Hst; reflexivity.
  - rewrite Hb.
    destruct (find (is_state Deferred) (r0 :: rest)) as [d |].
    + destruct Hd as [-> Hst]; simpl; rewrite Hst; reflexivity.
    + rewrite Hd; reflexivity.
Qed.

(** Without an account fact, an account is verified exactly when one of the
    runtimes it read in the same read is; otherwise it takes the first state
    of blocked, deferred, unverified that one of them is in. *)
Theorem account_state_aggregates_its_runtimes :
  forall now facts s cells,
    account_cause facts = None ->
    cells <> [] ->
    option_map st_state
      (account_standing now facts s (map (runtime_standing now facts s) cells)) =
    Some (if existsb (is_state Verified) (map (runtime_standing now facts s) cells)
            then Verified
          else if existsb (is_state Blocked) (map (runtime_standing now facts s) cells)
            then Blocked
          else if existsb (is_state Deferred) (map (runtime_standing now facts s) cells)
            then Deferred
          else Unverified).
Proof.
  intros now facts s cells Hfacts Hne.
  apply account_standing_of_states; [exact Hfacts |].
  destruct cells as [| c0 cs]; [congruence | discriminate].
Qed.

End Standing.

Theorem standing_enumerations_complete_and_nodup :
  (forall f, In f all_attempt_failures) /\
  (forall k, In k all_causes) /\
  (forall s, In s all_states) /\
  (forall d, In d all_demotions) /\
  (forall b, In b all_until_bys) /\
  NoDup all_attempt_failures /\
  NoDup all_causes /\
  NoDup all_states /\
  NoDup all_demotions /\
  NoDup all_until_bys.
Proof.
  repeat split.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.

(** Event time and publication order can differ. A compare-and-set
    retry checks the boundary in the version it intends to replace.
    Starts are supplied only when known and finite. *)
Module Publication.
Section Clock.
Context {T : Type} (lt : T -> T -> bool).

Definition eligible (cleared : option T) (noted : T) :=
  match cleared with
  | Some start => negb (lt noted start)
  | None => true
  end.

Definition extend (cleared started : option T) :=
  match cleared, started with
  | None, value | value, None => value
  | Some held, Some current => if lt current held then cleared else started
  end.

Definition latest {A : Type} (at_time : A -> T) (new : A) (held : option A) :=
  match held with
  | Some old => if lt (at_time new) (at_time old) then held else Some new
  | None => Some new
  end.

(** A known absolute quota reset is a different input from the bounded
    delay used to derive a fallback. An elapsed reset cannot override it. *)
Definition quota_deadline (observed : T) (stated relative : option T) :=
  match stated with
  | Some reset => if lt observed reset then stated else relative
  | None => relative
  end.

Theorem future_reset observed reset relative :
  lt observed reset = true ->
  quota_deadline observed (Some reset) relative = Some reset.
Proof. intro H. unfold quota_deadline. now rewrite H. Qed.

Theorem only_future_reset observed stated relative :
  quota_deadline observed stated relative <> relative ->
  exists reset, stated = Some reset /\ lt observed reset = true.
Proof.
  destruct stated as [reset|]; simpl; [|congruence].
  destruct (lt observed reset) eqn:E; [eauto|congruence].
Qed.

(** Single or unresolved path, with no deferred suffix. The original
    response end replaces a reconstructed duration. A live path can
    extend it. A wait that elapsed during finalization costs no time. *)
Definition release (now fallback : T) (captured path : option T) :=
  let base := match captured with Some t => t | None => fallback end in
  let deadline := match path with
                  | Some t => if lt base t then t else base
                  | None => base
                  end in
  if lt now deadline then deadline else now.

(** For a subsecond provider wait only, the raw observation can
    expire before the retry floor. A newer started success can retire
    both. A natural expiry or an answer of unknown start cannot. *)
Definition floor_released (now floor noted : T) (cleared : option T) :=
  negb (lt now floor && eligible cleared noted).

Theorem floor_pending now floor noted start :
  lt now floor = true -> eligible start noted = true ->
  floor_released now floor noted start = false.
Proof. intros Before Held. unfold floor_released. rewrite Before, Held. reflexivity. Qed.

Theorem floor_ended now floor noted start :
  lt now floor = false -> floor_released now floor noted start = true.
Proof. intros Ended. unfold floor_released. rewrite Ended. reflexivity. Qed.

Theorem release_keeps_clock now fallback later original path :
  release now fallback (Some original) path = release now later (Some original) path.
Proof. reflexivity. Qed.

Theorem release_elapsed now fallback original path :
  lt now original = false ->
  (forall t, path = Some t -> lt now t = false) ->
  release now fallback (Some original) path = now.
Proof.
  intros Old Passed. destruct path as [t|]; unfold release;
    try rewrite (Passed t eq_refl); try rewrite Old; try reflexivity.
  destruct (lt original t); [rewrite (Passed t eq_refl)|rewrite Old]; reflexivity.
Qed.

Theorem release_extends now fallback original t :
  lt original t = true -> lt now t = true ->
  release now fallback (Some original) (Some t) = t.
Proof. intros Later Future. unfold release. rewrite Later, Future. reflexivity. Qed.

Theorem success_projection {R : Type} started ended (c : cell T R) :
  c_success T R (note_answered T lt R started ended c) =
  latest (@an_at T) {| an_started_at := started; an_at := ended |} (c_success T R c).
Proof. destruct started, c as [r f [a|]]; reflexivity. Qed.

Hypothesis irrefl : forall a, lt a a = false.
Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

Theorem extend_eligible previous current noted :
  eligible (extend previous current) noted =
  (eligible previous noted && eligible current noted).
Proof.
  destruct previous as [old|], current as [new|]; simpl;
    try rewrite Bool.andb_true_r; try reflexivity.
  destruct (lt new old) eqn:E; simpl.
  - destruct (lt noted new) eqn:N; simpl.
    + rewrite (trans _ _ _ N E). reflexivity.
    + rewrite Bool.andb_true_r. reflexivity.
  - destruct (lt noted old) eqn:O; simpl.
    + destruct (cotrans noted new old O) as [N|N]; [rewrite N; reflexivity|congruence].
    + reflexivity.
Qed.

Theorem all_starts previous starts noted :
  eligible (fold_left extend starts previous) noted = true <->
  eligible previous noted = true /\
  Forall (fun start => eligible start noted = true) starts.
Proof.
  revert previous. induction starts as [|x xs IH]; intro previous; simpl.
  - split; intuition; constructor.
  - rewrite IH, extend_eligible, Bool.andb_true_iff, Forall_cons_iff. tauto.
Qed.

Theorem retain_same_time previous current :
  eligible (extend previous (Some current)) current = eligible previous current.
Proof. rewrite extend_eligible. simpl. rewrite irrefl. apply Bool.andb_true_r. Qed.

Theorem older_stays_cleared before after previous start noted :
  lt noted start = true ->
  eligible (fold_left extend (before ++ Some start :: after) previous) noted = false.
Proof.
  intros Old. rewrite fold_left_app. simpl.
  destruct (eligible _ _) eqn:E; try reflexivity.
  apply all_starts in E. destruct E as [E _].
  rewrite extend_eligible, Bool.andb_true_iff in E.
  destruct E as [_ E]. simpl in E. rewrite Old in E. discriminate.
Qed.
End Clock.
End Publication.

(** One refusal is insufficient when calls overlap. Keep the observations
    with increasing stamps and decreasing provider deadlines. A newer
    stamp with at least the same deadline survives every cutoff the older
    one survives. The implementation supplies the original seconds and
    computes the deadline once per comparison in host arithmetic. *)
Module Waits.
Section Frontier.
Context {T A : Type} (lt : T -> T -> bool) (stamp deadline : A -> T).

Fixpoint add incoming (held : list A) :=
  match held with
  | [] => [incoming]
  | first :: rest =>
    if lt (stamp incoming) (stamp first) then
      if lt (deadline first) (deadline incoming) then incoming :: held else held
    else if lt (deadline incoming) (deadline first) then
      if lt (stamp first) (stamp incoming) then first :: add incoming rest else held
    else add incoming rest
  end.

Definition active now (held : list A) :=
  match held with
  | [] => []
  | first :: _ => if lt now (deadline first) then held else []
  end.

Fixpoint clear started (held : list A) :=
  match held with
  | [] => []
  | first :: rest => if lt (stamp first) started then clear started rest else held
  end.

Definition project {B : Type} (convert : A -> B) (held : list A) (fallback : option B) :=
  match held with
  | [] => fallback
  | first :: _ => Some (convert first)
  end.

(** The walk must still respect a provider deadline when the local
    floor lasts longer. Only the reporting projection chooses the later
    of the two. A tie keeps the provider's attribution. *)
Definition display {B : Type} (convert : A -> B) (floor_end : B -> option T)
    (held : list A) (fallback : option B) :=
  match held, fallback with
  | first :: _, Some recent =>
      match floor_end recent with
      | Some until =>
          if lt (deadline first) until then Some recent else Some (convert first)
      | None => Some (convert first)
      end
  | _, _ => project convert held fallback
  end.

Theorem mixed_wait {B : Type} (convert : A -> B) floor_end first others recent until :
  floor_end recent = Some until ->
  project convert (first :: others) (Some recent) = Some (convert first) /\
  display convert floor_end (first :: others) (Some recent) =
    (if lt (deadline first) until then Some recent else Some (convert first)).
Proof. intros Floor. unfold display. rewrite Floor. split; reflexivity. Qed.

Definition ahead a b :=
  lt (stamp a) (stamp b) = true /\ lt (deadline b) (deadline a) = true.
Definition ordered := StronglySorted ahead.

Theorem add_subset incoming held w :
  In w (add incoming held) -> In w (incoming :: held).
Proof.
  induction held as [|x xs IH]; simpl in *; [auto|].
  destruct (lt (stamp incoming) (stamp x)).
  - destruct (lt (deadline x) (deadline incoming)); simpl; tauto.
  - destruct (lt (deadline incoming) (deadline x)).
    + destruct (lt (stamp x) (stamp incoming)); simpl; tauto.
    + tauto.
Qed.

Hypothesis irrefl : forall a, lt a a = false.
Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

Theorem add_ordered incoming held :
  ordered held -> ordered (add incoming held).
Proof.
  intro H. induction H as [|x xs Sorted IH All].
  - simpl. repeat constructor.
  - simpl. assert (S : ordered (x :: xs)) by (constructor; assumption).
    destruct (lt (stamp incoming) (stamp x)) eqn:Early.
    + destruct (lt (deadline x) (deadline incoming)) eqn:Long; [|assumption].
      constructor; [assumption|]. constructor; [split; assumption|].
      rewrite Forall_forall in All |- *. intros w I.
      destruct (All w I) as [X Y]. split; eauto.
    + destruct (lt (deadline incoming) (deadline x)) eqn:Short; [|assumption].
      destruct (lt (stamp x) (stamp incoming)) eqn:Late; [|assumption].
      constructor; [assumption|]. rewrite Forall_forall in All |- *.
      intros w I. apply add_subset in I. destruct I as [<-|I]; [split; assumption|auto].
Qed.

Theorem active_ordered now held :
  ordered held -> ordered (active now held).
Proof.
  intros H. destruct held as [|x xs]; [assumption|].
  simpl. destruct (lt now (deadline x)); [assumption|constructor].
Qed.

Theorem clear_ordered started held :
  ordered held -> ordered (clear started held).
Proof.
  intro H. induction H as [|x xs Sorted IH All]; simpl; [constructor|].
  destruct (lt (stamp x) started); [assumption|constructor; assumption].
Qed.

(** No discarded member can be the last evidence of a provider wait,
    even after any later success clears an earlier prefix. *)
Definition binding started now w :=
  lt (stamp w) started = false /\ lt now (deadline w) = true.

Lemma covers a b started now :
  lt (stamp b) (stamp a) = false ->
  lt (deadline b) (deadline a) = false ->
  binding started now a -> binding started now b.
Proof.
  intros S D [Held Alive]. split.
  - destruct (lt (stamp b) started) eqn:C; auto.
    destruct (cotrans _ (stamp a) _ C); congruence.
  - destruct (cotrans _ (deadline b) _ Alive); congruence.
Qed.

Theorem add_exact incoming held started now :
  Exists (binding started now) (add incoming held) <->
  binding started now incoming \/ Exists (binding started now) held.
Proof.
  induction held as [|x xs IH]; cbn [add]; [apply Exists_cons|].
  destruct (lt (stamp incoming) (stamp x)) eqn:Early.
  - destruct (lt (deadline x) (deadline incoming)) eqn:Long; [apply Exists_cons|].
    rewrite Exists_cons. split; [tauto|]. intros [H|H]; [left|assumption].
    apply (covers incoming x); auto. destruct (lt (stamp x) (stamp incoming)) eqn:E; auto.
    pose proof (trans _ _ _ E Early) as C. rewrite irrefl in C. discriminate.
  - destruct (lt (deadline incoming) (deadline x)) eqn:Short.
    + destruct (lt (stamp x) (stamp incoming)) eqn:Late.
      * rewrite !Exists_cons, IH. tauto.
      * rewrite Exists_cons. split; [tauto|]. intros [H|H]; [left|assumption].
        apply (covers incoming x); auto. destruct (lt (deadline x) (deadline incoming)) eqn:E; auto.
        pose proof (trans _ _ _ E Short) as C. rewrite irrefl in C. discriminate.
    + rewrite IH, Exists_cons. split; [tauto|].
      intros [H|[H|H]]; [tauto|left|tauto]. apply (covers x incoming); auto.
Qed.
Theorem clear_exact started held w :
  ordered held ->
  (In w (clear started held) <-> In w held /\ lt (stamp w) started = false).
Proof.
  intro Sorted. induction Sorted as [|x xs Ord IH All]; simpl; [tauto|].
  destruct (lt (stamp x) started) eqn:E.
  - rewrite IH. split; [tauto|]. intros [[<-|I] Keep]; [congruence|auto].
  - simpl. split; [|tauto]. intros I. split; [assumption|].
    destruct I as [<-|I]; [exact E|].
    rewrite Forall_forall in All. destruct (All w I) as [Before _].
    destruct (lt (stamp w) started) eqn:D; auto.
    pose proof (trans _ _ _ Before D). congruence.
Qed.

Theorem active_iff held now :
  ordered held ->
  (active now held <> [] <-> Exists (fun w => lt now (deadline w) = true) held).
Proof.
  intro H. destruct held as [|x xs].
  - split; [intuition|inversion 1].
  - inversion H as [|? ? Ord All]; subst. simpl.
    rewrite Exists_cons. destruct (lt now (deadline x)) eqn:Now.
    + split; intuition discriminate.
    + split; [congruence|]. intros [E|E]; [congruence|].
      apply Exists_exists in E. destruct E as [w [I D]].
      rewrite Forall_forall in All. destruct (All w I) as [_ Before].
      pose proof (trans _ _ _ D Before). congruence.
Qed.

Theorem heard_after_clear incoming held started now :
  ordered held ->
  (active now (clear started (add incoming held)) <> [] <->
    binding started now incoming \/ Exists (binding started now) held).
Proof.
  intro H. rewrite active_iff by (apply clear_ordered, add_ordered; assumption).
  rewrite <- add_exact. rewrite !Exists_exists.
  split.
  - intros [w [I D]]. rewrite clear_exact in I by (apply add_ordered; assumption).
    exists w. unfold binding. tauto.
  - intros [w [I [S D]]]. exists w. split; [|assumption].
    rewrite clear_exact by (apply add_ordered; assumption). auto.
Qed.

Theorem head_latest now held w xs :
  ordered held -> active now held = w :: xs ->
  lt now (deadline w) = true /\
  Forall (fun other => lt (deadline other) (deadline w) = true) xs.
Proof.
  destruct held as [|x rest]; simpl; [discriminate 2|].
  destruct (lt now (deadline x)) eqn:D; [|discriminate 2].
  intros H E. inversion E; subst. split; [exact D|].
  inversion H as [|? ? Ord All]; subst.
  rewrite Forall_forall in All |- *. intros old I. exact (proj2 (All old I)).
Qed.

End Frontier.
End Waits.

(** Exact-output admission. One observation decides both the hard
    provider hold and the position among callable slots. *)
Module Exact.
Section Decisions.
Context {T R : Type} (lt : T -> T -> bool) (rest : rate_limit T -> T).

Definition scope_hold now (scope : option (scope_rest T)) :=
  match scope_rest_at T lt now scope with
  | Some s => match sr_by T s with
              | By_provider => Some (sr_until T s)
              | By_masc => None
              end
  | None => None
  end.

Definition rate_hold now (c : cell T R) :=
  match c_rate T R (observe T lt R now c) with
  | Some r => rl_retry_ends T r
  | None => None
  end.

Definition stated now scope c :=
  Publication.extend lt (scope_hold now scope) (rate_hold now c).

Inductive placement := Ready | Resting | Held (until : T).

Definition place now scope c :=
  match stated now scope c with
  | Some t => Held t
  | None => match deferral T lt R rest now scope c with
            | Some _ => Resting
            | None => Ready
            end
  end.

Theorem hold_iff now scope c t :
  place now scope c = Held t <-> stated now scope c = Some t.
Proof.
  unfold place. destruct (stated now scope c), (deferral T lt R rest now scope c);
    split; intro H; inversion H; reflexivity.
Qed.

Theorem later_hold now scope c u v :
  scope_hold now scope = Some u ->
  rate_hold now c = Some v ->
  place now scope c = Held (if lt v u then u else v).
Proof.
  intros Quota Retry. apply hold_iff. unfold stated. rewrite Quota, Retry.
  simpl. destruct (lt v u); reflexivity.
Qed.

Theorem callable_iff now scope c :
  (place now scope c = Ready \/ place now scope c = Resting) <->
  scope_hold now scope = None /\ rate_hold now c = None.
Proof.
  unfold place, stated. destruct (scope_hold now scope), (rate_hold now c);
    simpl; repeat match goal with
    | |- context [if ?b then _ else _] => destruct b
    | |- context [deferral _ _ _ _ _ _ _] => destruct (deferral T lt R rest now scope c)
    end; intuition discriminate.
Qed.

Theorem only_soft_rest now scope c :
  place now scope c = Resting <->
    stated now scope c = None /\ deferral T lt R rest now scope c <> None.
Proof.
  unfold place. destruct (stated now scope c), (deferral T lt R rest now scope c);
    intuition discriminate.
Qed.

End Decisions.

(** The walk reports in reverse visit order. A slot held by its provider
    counts as resting, and so does a busy one, which was asked nothing. An
    actual failure counts only when the caller classifies it as a standing
    refusal. [Walk.exhausted_walk_left_no_slot_busy] shows that an exhausted
    walk passes no busy slot. *)
Definition all_resting {P : Type} (rests : P -> bool) (passed : list P) :=
  match passed with
  | [] => false
  | _ :: _ => forallb rests passed
  end.

Theorem all_resting_iff {P : Type} (rests : P -> bool) passed :
  all_resting rests passed = true <->
  passed <> [] /\ forall p, In p passed -> rests p = true.
Proof.
  destruct passed as [|p rest]; [simpl; intuition discriminate|].
  unfold all_resting. rewrite forallb_forall. intuition discriminate.
Qed.

Theorem all_resting_rev {P : Type} (rests : P -> bool) passed :
  all_resting rests (rev passed) = all_resting rests passed.
Proof.
  apply eq_true_iff_eq. rewrite !all_resting_iff.
  assert (E : rev passed = [] <-> passed = []).
  { split; [intro H; rewrite <- (rev_involutive passed), H | intros ->]; reflexivity. }
  setoid_rewrite <- in_rev. tauto.
Qed.

End Exact.

(** One walk over an exact lane. A step reads the slots that remain, takes
    a seat from one it may call and visits that slot. [offer] names the
    slots a step may call and [after_visit] says what its visit leaves. The
    host reads the rests, waits for the seat and makes the visit. *)
Module Walk.
Section Steps.
Context {Slot T Value Failure Reason : Type}.
Variable same : Slot -> Slot -> bool.

(** A slot resting on a rest MASC chose is offered only once no slot that
    nothing rests remains. An empty offer ends the walk. *)
Definition offer (ready resting : list Slot) :=
  match ready with
  | [] => resting
  | _ :: _ => ready
  end.

Inductive visit_end :=
| Answer (value : Value)
| Advance (failure : Failure)
| Stop (reason : Reason).

(** [busy] are the slots ahead of the called one whose seats were all
    taken. They were asked nothing, so a failure leaves them in the walk.
    Only a walk that ends on the called slot gives them up. *)
Inductive after :=
| Answered (value : Value) (busy : list Slot)
| Stopped (reason : Reason) (busy : list Slot)
| Goes_on (failure : Failure) (remaining : list Slot).

Definition spent (held : list (Slot * T)) called s :=
  same s called || existsb (fun h => same s (fst h)) held.

Definition after_visit remaining held called busy v :=
  match v with
  | Answer value => Answered value busy
  | Stop reason => Stopped reason busy
  | Advance failure =>
    Goes_on failure (filter (fun s => negb (spent held called s)) remaining)
  end.

(** What a walk passed, in order, and how it ended. *)
Inductive entry :=
| Held (s : Slot) (until : T)
| Seats_full (s : Slot)
| Failed (s : Slot) (failure : Failure).

Definition slot_of e :=
  match e with
  | Held s _ | Seats_full s | Failed s _ => s
  end.

Inductive result :=
| Answered_by (s : Slot) (value : Value) (passed : list entry)
| Stopped_at (s : Slot) (reason : Reason) (passed : list entry)
| Exhausted (passed : list entry).

Definition passed_by r :=
  match r with
  | Answered_by _ _ passed | Stopped_at _ _ passed | Exhausted passed => passed
  end.

Definition ended_on r :=
  match r with
  | Answered_by s _ _ | Stopped_at s _ _ => Some s
  | Exhausted _ => None
  end.

(** The host's three facts about a step. Its reading of the rests puts each
    remaining slot in one group. The seat comes from an offered slot, and
    the busy ones are those ahead of it. A slot refused before it had a seat
    is called past busy ones too, with none counted as busy. When the lane
    stops a walk that waits for a seat, the walk stops at the first offered
    slot, which it did not call, with none counted as busy. *)
Definition split remaining ready resting (held : list (Slot * T)) :=
  Permutation remaining (ready ++ resting ++ map fst held).

Definition seated (offered : list Slot) called busy :=
  exists ahead behind,
    offered = ahead ++ called :: behind /\ (busy = ahead \/ busy = []).

Definition told_apart slots :=
  NoDup slots /\
  forall a b, In a slots -> In b slots -> (same a b = true <-> a = b).

Definition holds := map (fun h : Slot * T => Held (fst h) (snd h)).

Inductive walk : list Slot -> list entry -> result -> Prop :=
| walk_exhausted remaining passed ready resting held :
    split remaining ready resting held ->
    offer ready resting = [] ->
    walk remaining passed (Exhausted (passed ++ holds held))
| walk_answered remaining passed ready resting held called busy v value unasked :
    split remaining ready resting held ->
    seated (offer ready resting) called busy ->
    after_visit remaining held called busy v = Answered value unasked ->
    walk remaining passed
      (Answered_by called value (passed ++ holds held ++ map Seats_full unasked))
| walk_stopped remaining passed ready resting held called busy v reason unasked :
    split remaining ready resting held ->
    seated (offer ready resting) called busy ->
    after_visit remaining held called busy v = Stopped reason unasked ->
    walk remaining passed
      (Stopped_at called reason (passed ++ holds held ++ map Seats_full unasked))
| walk_goes_on remaining passed ready resting held called busy v failure left r :
    split remaining ready resting held ->
    seated (offer ready resting) called busy ->
    after_visit remaining held called busy v = Goes_on failure left ->
    walk left (passed ++ holds held ++ [Failed called failure]) r ->
    walk remaining passed r.

Lemma offered_slot remaining ready resting held called busy :
  NoDup remaining ->
  split remaining ready resting held ->
  seated (offer ready resting) called busy ->
  In called remaining /\ ~ In called (map fst held) /\ ~ In called busy /\
  forall s, In s busy -> In s remaining /\ ~ In s (map fst held).
Proof.
  intros Distinct Split [ahead [behind [Offer Busy]]].
  assert (Part : exists rest,
    ready ++ resting ++ map fst held = ahead ++ called :: behind ++ rest ++ map fst held).
  { destruct ready as [|r more]; simpl in Offer |- *.
    - exists []. rewrite Offer. now rewrite <- app_assoc.
    - exists resting. change (r :: more ++ resting ++ map fst held)
        with ((r :: more) ++ resting ++ map fst held).
      rewrite Offer. now rewrite <- app_assoc. }
  destruct Part as [rest Part]. unfold split in Split. rewrite Part in Split.
  pose proof (Permutation_NoDup Split Distinct) as Parts.
  assert (Within : forall s, In s (ahead ++ called :: behind ++ rest ++ map fst held) ->
    In s remaining) by (intros s; apply Permutation_in, Permutation_sym, Split).
  assert (Called : ~ In called (ahead ++ behind ++ rest ++ map fst held))
    by now apply NoDup_remove_2.
  rewrite !in_app_iff in Called.
  split; [apply Within, in_elt|]. split; [tauto|].
  split; [destruct Busy as [-> | ->]; simpl; tauto|].
  intros s I. destruct Busy as [-> | ->]; [|destruct I].
  split; [apply Within, in_app_iff; now left|].
  intro H. apply in_split in I as [before [more ->]].
  rewrite <- app_assoc in Parts. simpl in Parts. apply NoDup_remove_2 in Parts.
  apply Parts. rewrite !in_app_iff. simpl. rewrite !in_app_iff. tauto.
Qed.

(** A failure spends the called slot and the held ones, each once. Every
    other slot stays in the walk. *)
Theorem failure_spends_only_called_and_held
    remaining ready resting held called busy v failure left :
  told_apart remaining ->
  split remaining ready resting held ->
  seated (offer ready resting) called busy ->
  after_visit remaining held called busy v = Goes_on failure left ->
  told_apart left /\ Permutation remaining (map fst held ++ called :: left).
Proof.
  intros [Distinct Same] Split Seat After.
  destruct v as [value|failed|reason]; simpl in After; inversion After; subst; clear After.
  destruct (offered_slot _ _ _ _ _ _ Distinct Split Seat) as [Called [Free _]].
  assert (Holds : forall h, In h held -> In (fst h) remaining).
  { intros h H. apply (Permutation_in _ (Permutation_sym Split)).
    rewrite !in_app_iff. right. right. now apply in_map. }
  assert (Spent : forall s, In s remaining ->
    (spent held called s = true <-> s = called \/ In s (map fst held))).
  { intros s I. unfold spent. rewrite orb_true_iff, existsb_exists, in_map_iff.
    rewrite (Same s called I Called). split; (intros [E|[h [A B]]]; [now left|right; exists h]).
    - split; [symmetry; apply Same; auto|exact A].
    - split; [exact B|]. apply Same; auto. }
  assert (Left : forall s, In s (filter (fun s => negb (spent held called s)) remaining) <->
    In s remaining /\ ~ (s = called \/ In s (map fst held))).
  { intro s. rewrite filter_In, negb_true_iff, <- not_true_iff_false.
    split; intros [I N]; (split; [exact I|]); now rewrite (Spent s I) in *. }
  split.
  - split; [now apply NoDup_filter|]. intros a b A B.
    apply Left in A as [A _]. apply Left in B as [B _]. now apply Same.
  - apply NoDup_Permutation; [exact Distinct| |].
    + apply NoDup_app.
      * apply (Permutation_NoDup Split) in Distinct.
        now apply NoDup_app_remove_l, NoDup_app_remove_l in Distinct.
      * constructor; [rewrite Left; tauto|now apply NoDup_filter].
      * intros s H [<-|L]; [contradiction|]. apply Left in L. tauto.
    + intro s. rewrite in_app_iff. simpl. rewrite Left. split.
      * intro I. destruct (spent held called s) eqn:E.
        -- apply Spent in E as [->|E]; auto.
        -- right. right. split; [exact I|]. rewrite <- (Spent s I). congruence.
      * intros [H|[<-|[I _]]]; [|exact Called|exact I].
        apply in_map_iff in H as [h [<- H]]. auto.
Qed.

(** The slots a failure passed because they were busy are still there to
    be called, so the next step takes their seat or waits for it. *)
Theorem busy_slot_stays_in_the_walk
    remaining ready resting held called busy v failure left s :
  told_apart remaining ->
  split remaining ready resting held ->
  seated (offer ready resting) called busy ->
  after_visit remaining held called busy v = Goes_on failure left ->
  In s busy -> In s left.
Proof.
  intros Apart Split Seat After Busy.
  destruct (offered_slot _ _ _ _ _ _ (proj1 Apart) Split Seat) as [_ [_ [Other Asked]]].
  destruct (Asked s Busy) as [I Free].
  destruct (failure_spends_only_called_and_held _ _ _ _ _ _ _ _ _ Apart Split Seat After)
    as [_ Whole].
  apply (Permutation_in _ Whole), in_app_iff in I as [I|[E|I]];
    [contradiction|subst; contradiction|exact I].
Qed.

(** Every step that goes on leaves fewer slots, so a walk makes no more
    visits than it has slots. How long one step waits for a seat is not said
    here. *)
Theorem failure_leaves_fewer_slots
    remaining ready resting held called busy v failure left :
  told_apart remaining ->
  split remaining ready resting held ->
  seated (offer ready resting) called busy ->
  after_visit remaining held called busy v = Goes_on failure left ->
  length left < length remaining.
Proof.
  intros Apart Split Seat After.
  destruct (failure_spends_only_called_and_held _ _ _ _ _ _ _ _ _ Apart Split Seat After)
    as [_ Whole].
  rewrite (Permutation_length Whole), length_app. simpl. rewrite <- plus_n_Sm.
  apply le_n_S, PeanoNat.Nat.le_add_l.
Qed.

Lemma ended_walk remaining passed r :
  walk remaining passed r ->
  told_apart remaining -> (forall s, ~ In (Seats_full s) passed) ->
  match r with
  | Exhausted all =>
    Permutation (map slot_of all) (map slot_of passed ++ remaining) /\
    forall s, ~ In (Seats_full s) all
  | Answered_by called _ all | Stopped_at called _ all =>
    forall s, In (Seats_full s) all -> s <> called
  end.
Proof.
  assert (Holds : forall held s, ~ In (Seats_full s) (holds held)).
  { intros held s I. apply in_map_iff in I as [h [E _]]. discriminate. }
  assert (Slots : forall held, map slot_of (holds held) = map fst held).
  { intro held. unfold holds. rewrite map_map. reflexivity. }
  assert (Ends : forall remaining passed ready resting held called busy,
    split remaining ready resting held -> seated (offer ready resting) called busy ->
    NoDup remaining -> (forall s, ~ In (Seats_full s) passed) ->
    forall s, In (Seats_full s) (passed ++ holds held ++ map Seats_full busy) -> s <> called).
  { intros left before ready resting held called busy Split Seat Distinct Clean s I ->.
    rewrite !in_app_iff in I. destruct I as [I|[I|I]];
      [exact (Clean _ I)|exact (Holds _ _ I)|].
    apply in_map_iff in I as [s [E I]]. injection E as ->.
    now apply (offered_slot _ _ _ _ _ _ Distinct Split Seat). }
  induction 1 as [remaining passed ready resting held Split Over
    |remaining passed ready resting held called busy v value unasked Split Seat After
    |remaining passed ready resting held called busy v reason unasked Split Seat After
    |remaining passed ready resting held called busy v failure left r Split Seat After _ IH];
    intros Apart Clean.
  - split.
    + destruct ready; [simpl in Over; subst resting|discriminate].
      rewrite map_app, Slots. apply Permutation_app_head, Permutation_sym. exact Split.
    + intros s I. apply in_app_iff in I as [I|I]; [exact (Clean s I)|exact (Holds held s I)].
  - destruct v; inversion After; subst.
    exact (Ends _ _ _ _ _ _ _ Split Seat (proj1 Apart) Clean).
  - destruct v; inversion After; subst.
    exact (Ends _ _ _ _ _ _ _ Split Seat (proj1 Apart) Clean).
  - destruct (failure_spends_only_called_and_held _ _ _ _ _ _ _ _ _ Apart Split Seat After)
      as [Next Whole].
    specialize (IH Next).
    assert (Still : forall s, ~ In (Seats_full s) (passed ++ holds held ++ [Failed called failure])).
    { intros s I. rewrite !in_app_iff in I. destruct I as [I|[I|[I|[]]]];
        [exact (Clean s I)|exact (Holds held s I)|discriminate]. }
    specialize (IH Still). destruct r as [| |all]; [exact IH|exact IH|].
    destruct IH as [Cover Full]. split; [|exact Full].
    rewrite Cover, !map_app, Slots. simpl. rewrite <- !app_assoc. simpl.
    now apply Permutation_app_head, Permutation_sym.
Qed.

(** An exhausted walk accounts for every slot of the lane once. Its
    provider held the slot, or the slot was called and failed. None is
    written off for a taken seat. *)
Theorem exhausted_walk_left_no_slot_busy slots passed :
  told_apart slots -> walk slots [] (Exhausted passed) ->
  Permutation (map slot_of passed) slots /\ forall s, ~ In (Seats_full s) passed.
Proof.
  intros Apart Walked. exact (ended_walk _ _ _ Walked Apart (fun s I => I)).
Qed.

(** A slot is written down as busy only beside another slot the walk ended
    on. *)
Theorem busy_slot_only_beside_an_end slots r s :
  told_apart slots -> walk slots [] r -> In (Seats_full s) (passed_by r) ->
  exists called, ended_on r = Some called /\ s <> called.
Proof.
  intros Apart Walked Busy. pose proof (ended_walk _ _ _ Walked Apart (fun s I => I)) as End.
  destruct r as [called value passed|called reason passed|passed]; simpl in *;
    [exists called; auto|exists called; auto|]. now apply End in Busy.
Qed.

(** How [Exact.all_resting] reads an entry. [refused] are the failures that
    say only that the account rests. *)
Definition at_rest (refused : Failure -> bool) e :=
  match e with
  | Held _ _ | Seats_full _ => true
  | Failed _ failure => refused failure
  end.

(** When an exhausted walk reads as resting, every slot of the lane
    was held or refused for its account. No busy slot is among them. *)
Theorem resting_walk_rests_at_every_slot refused slots passed s :
  told_apart slots -> walk slots [] (Exhausted passed) ->
  Exact.all_resting (at_rest refused) passed = true -> In s slots ->
  (exists until, In (Held s until) passed) \/
  (exists failure, In (Failed s failure) passed /\ refused failure = true).
Proof.
  intros Apart Walked Rests I.
  destruct (exhausted_walk_left_no_slot_busy _ _ Apart Walked) as [Cover Full].
  apply Exact.all_resting_iff in Rests as [_ Each].
  apply (Permutation_in _ (Permutation_sym Cover)), in_map_iff in I as [e [<- I]].
  specialize (Each e I). destruct e as [s until|s|s failure]; simpl in Each |- *;
    [left; eauto|now apply Full in I|right; eauto].
Qed.

(** Whether a request that no slot answered stays open. [later] tells of what
    a passed slot left behind whether the same request may still be taken
    there. A walk that reached no slot learned nothing about the request, so
    that one stays open too. *)
Definition stays_open {P : Type} (later : P -> bool) (left_behind : list P) :=
  match left_behind with
  | [] => true
  | _ :: _ => existsb later left_behind
  end.

(** What an entry leaves behind for the request. A slot that was not called
    leaves [uncalled]. A failure leaves nothing when its slot can never take
    such a request. *)
Definition leaves {P : Type} (uncalled : P) (said : Failure -> list P) e :=
  match e with
  | Held _ _ | Seats_full _ => [uncalled]
  | Failed _ failure => said failure
  end.

(** An exhausted walk that ends its request leaves no slot to wait for. It came
    to every slot of the lane, and nothing that a slot left behind may still
    pass. *)
Theorem ended_request_leaves_no_slot_to_wait_for
    {P : Type} (uncalled : P) said later slots passed s :
  told_apart slots -> walk slots [] (Exhausted passed) ->
  later uncalled = true ->
  stays_open later (flat_map (leaves uncalled said) passed) = false -> In s slots ->
  exists failure, In (Failed s failure) passed /\
    forall p, In p (said failure) -> later p = false.
Proof.
  intros Apart Walked Waits Ends I.
  destruct (exhausted_walk_left_no_slot_busy _ _ Apart Walked) as [Cover _].
  assert (Over : existsb later (flat_map (leaves uncalled said) passed) = false).
  { unfold stays_open in Ends.
    destruct (flat_map (leaves uncalled said) passed); [discriminate|exact Ends]. }
  apply (Permutation_in _ (Permutation_sym Cover)), in_map_iff in I as [e [<- I]].
  assert (Each : forall p, In p (leaves uncalled said e) -> later p = false).
  { intros p H. apply not_true_iff_false. intro Open.
    rewrite <- not_true_iff_false, existsb_exists in Over. apply Over.
    exists p. split; [apply in_flat_map; eauto|exact Open]. }
  destruct e as [s until|s|s failure]; simpl in Each |- *;
    [now rewrite (Each uncalled (or_introl eq_refl)) in Waits
    |now rewrite (Each uncalled (or_introl eq_refl)) in Waits
    |eauto].
Qed.
End Steps.

(** Slot 0 has no free seat, and the accounts of 1 and 2 refuse at once.
    The walk comes back to slot 0 and gets its answer. *)
Theorem busy_slot_answers_witness :
  let accounts := [0; 1; 2] in
  told_apart Nat.eqb accounts /\
  @walk nat unit unit unit unit Nat.eqb accounts []
    (Answered_by 0 tt [Failed 1 tt; Failed 2 tt]).
Proof.
  split.
  - split; [repeat constructor; simpl; intuition discriminate|].
    intros a b _ _. apply PeanoNat.Nat.eqb_eq.
  - eapply (walk_goes_on Nat.eqb _ _ [0; 1; 2] [] [] 1 [0] (Advance tt));
      [apply Permutation_refl|exists [0], [2]; auto|reflexivity|].
    eapply (walk_goes_on Nat.eqb _ _ [0; 2] [] [] 2 [0] (Advance tt));
      [apply Permutation_refl|exists [0], []; auto|reflexivity|].
    refine (walk_answered Nat.eqb [0] [Failed 1 tt; Failed 2 tt] [0] [] [] 0 []
      (Answer tt) tt [] _ _ _);
      [apply Permutation_refl|exists [], []; auto|reflexivity].
Qed.

(** Dropping the busy slot together with the failed one ends the same walk
    after 1 and 2, with slot 0 never asked. *)
Theorem dropped_busy_slot_mutant :
  let drop remaining called busy :=
    filter (fun s => negb (existsb (Nat.eqb s) (called :: busy))) remaining in
  drop [0; 1; 2] 1 [0] = [2] /\ drop [2] 2 [] = [].
Proof. split; reflexivity. Qed.
End Walk.

(** A dated limit on one model restricts that candidate. Its account
    and every sibling keep the original account observation. The path
    waits for the last rest. A dispatch barrier must also retain an
    earlier provider deadline when a local rest would hide it. *)
Module ModelPool.
Inductive purpose := Display | Admission.

Section Projection.
Context {T : Type} (lt : T -> T -> bool).

Definition active (now : T) (reset : option T) :=
  match reset with
  | Some t => if lt now t then reset else None
  | None => None
  end.

Definition project (use : purpose) (now : T) (account : option (scope_rest T))
    (reset : option T) :=
  match active now reset with
  | None => account
  | Some t =>
      let keep :=
        match scope_rest_at T lt now account with
        | Some r =>
            match use, sr_by T r with
            | Admission, By_masc => false
            | _, _ => lt t (sr_until T r)
            end
        | None => false
        end in
      if keep then account else Some (Build_scope_rest T t By_provider Scope_window)
  end.

Theorem elapsed use now account t :
  lt now t = false -> project use now account (Some t) = account.
Proof. intros E. unfold project, active. now rewrite E. Qed.

Theorem visible now account reset :
  option_map (sr_until T) (scope_rest_at T lt now (project Display now account reset))
  = Publication.extend lt
      (option_map (sr_until T) (scope_rest_at T lt now account))
      (active now reset).
Proof.
  destruct reset as [t|], account as [[u owner why]|];
    unfold project, active, scope_rest_at, Publication.extend; simpl;
    repeat match goal with
    | |- context [if ?b then _ else _] => destruct b eqn:?; simpl
    end; simpl in *; congruence.
Qed.

Theorem provider_hold now account reset :
  Exact.scope_hold lt now (project Admission now account reset)
  = Publication.extend lt (Exact.scope_hold lt now account) (active now reset).
Proof.
  destruct reset as [t|], account as [[u [|] why]|];
    unfold project, active, Exact.scope_hold, scope_rest_at, Publication.extend; simpl;
    repeat match goal with
    | |- context [if ?b then _ else _] => destruct b eqn:?; simpl
    end; simpl in *; congruence.
Qed.

Theorem callable {R : Type} (rest : rate_limit T -> T) now account reset (c : cell T R) :
  let placement := Exact.place lt rest now (project Admission now account reset) c in
  (placement = Exact.Ready \/ placement = Exact.Resting) <->
  Exact.scope_hold lt now account = None /\ active now reset = None /\
  Exact.rate_hold lt now c = None.
Proof.
  cbn zeta. rewrite Exact.callable_iff, provider_hold. unfold Publication.extend.
  destruct (Exact.scope_hold lt now account), (active now reset); simpl;
    try destruct (lt t0 t); intuition discriminate.
Qed.

Definition next (now : T) (previous reset : option T) :=
  earlier T lt previous (active now reset).

Hypothesis trans : forall a b c, lt a b = true -> lt b c = true -> lt a c = true.
Hypothesis cotrans : forall a b c, lt a c = true -> lt a b = true \/ lt b c = true.

Theorem before_next now previous reset t :
  (match next now previous reset with Some n => lt t n = true | None => True end) ->
  (forall x, previous = Some x -> lt t x = true) /\
  (forall y, active now reset = Some y -> lt t y = true).
Proof.
  unfold next. apply earlier_bounds; assumption.
Qed.

End Projection.
End ModelPool.
