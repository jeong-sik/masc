
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val option_map : ('a1 -> 'a2) -> 'a1 option -> 'a2 option **)

let option_map f = function
| Some a -> Some (f a)
| None -> None

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



(** val fold_right : ('a2 -> 'a1 -> 'a1) -> 'a1 -> 'a2 list -> 'a1 **)

let fold_right f a0 =
  let rec fold_right0 = function
  | [] -> a0
  | b :: l0 -> f b (fold_right0 l0)
  in fold_right0

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type attempt_failure =
| Server_error
| Provider_capacity
| Network_transient
| Provider_timeout

(** val all_attempt_failures : attempt_failure list **)

let all_attempt_failures =
  Server_error :: (Provider_capacity :: (Network_transient :: (Provider_timeout :: [])))

type cause =
| Cause_rate
| Cause_window
| Cause_payment
| Cause_credential
| Cause_provider
| Cause_connection
| Cause_request
| Cause_key_missing
| Cause_program_missing

(** val all_causes : cause list **)

let all_causes =
  Cause_rate :: (Cause_window :: (Cause_payment :: (Cause_credential :: (Cause_provider :: (Cause_connection :: (Cause_request :: (Cause_key_missing :: (Cause_program_missing :: []))))))))

type state =
| Blocked_account
| Deferred
| Blocked
| Verified
| Unverified

(** val all_states : state list **)

let all_states =
  Blocked_account :: (Deferred :: (Blocked :: (Verified :: (Unverified :: []))))

type demotion =
| Not_demoted
| Failed_without_rest
| Told_to_rest

(** val all_demotions : demotion list **)

let all_demotions =
  Not_demoted :: (Failed_without_rest :: (Told_to_rest :: []))

module CandidateOrder =
 struct
  (** val finish : 'a1 list -> 'a1 list -> 'a1 list -> 'a1 list **)

  let finish ready failed resting =
    let bucket = fun d ->
      match d with
      | Not_demoted -> ready
      | Failed_without_rest -> failed
      | Told_to_rest -> resting
    in
    fold_right (fun d tail -> Stdlib.List.rev_append (bucket d) tail) []
      all_demotions

  (** val collect :
      ('a1 -> demotion) -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1 list ->
      'a1 list **)

  let collect classify =
    let rec collect0 xs ready failed resting =
      match xs with
      | [] -> finish ready failed resting
      | x :: tail ->
        (match classify x with
         | Not_demoted -> collect0 tail (x :: ready) failed resting
         | Failed_without_rest -> collect0 tail ready (x :: failed) resting
         | Told_to_rest -> collect0 tail ready failed (x :: resting))
    in collect0

  (** val order : ('a1 -> demotion) -> 'a1 list -> 'a1 list **)

  let order classify xs =
    collect classify xs [] [] []
 end

type until_by =
| By_provider
| By_masc

(** val all_until_bys : until_by list **)

let all_until_bys =
  By_provider :: (By_masc :: [])

type scope_rest_cause =
| Scope_window
| Scope_payment

(** val attempt_failure_cause : attempt_failure -> cause **)

let attempt_failure_cause = function
| Server_error -> Cause_provider
| Provider_capacity -> Cause_provider
| Network_transient -> Cause_connection
| Provider_timeout -> Cause_provider

(** val scope_rest_cause_cause : scope_rest_cause -> cause **)

let scope_rest_cause_cause = function
| Scope_window -> Cause_window
| Scope_payment -> Cause_payment

type account_facts = { af_program_missing : bool; af_key_missing : bool;
                       af_credential_refused : bool;
                       af_payment_refused_undated : bool;
                       af_quota_refused_undated : bool;
                       af_every_request_refused : bool }

(** val no_account_facts : account_facts **)

let no_account_facts =
  { af_program_missing = false; af_key_missing = false;
    af_credential_refused = false; af_payment_refused_undated = false;
    af_quota_refused_undated = false; af_every_request_refused = false }

(** val account_cause : account_facts -> cause option **)

let account_cause a =
  if a.af_program_missing
  then Some Cause_program_missing
  else if a.af_key_missing
       then Some Cause_key_missing
       else if a.af_credential_refused
            then Some Cause_credential
            else if a.af_payment_refused_undated
                 then Some Cause_payment
                 else if a.af_quota_refused_undated
                      then Some Cause_window
                      else if a.af_every_request_refused
                           then Some Cause_request
                           else None

type 'time rate_limit = { rl_noted_at : 'time; rl_retry_ends : 'time option }

type ('time, 'recorder) failed_attempt = { fa_noted_at : 'time;
                                           fa_failure : attempt_failure;
                                           fa_recorded_by : 'recorder }

type 'time answered = { an_started_at : 'time option; an_at : 'time }

type ('time, 'recorder) cell = { c_rate : 'time rate_limit option;
                                 c_failed : ('time, 'recorder) failed_attempt
                                            option;
                                 c_success : 'time answered option }

type 'time scope_rest = { sr_until : 'time; sr_by : until_by;
                          sr_cause : scope_rest_cause }

type 'time standing = { st_state : state; st_cause : cause option;
                        st_until : ('time * until_by) option }

type 'recorder walk_start =
| Fresh_walk_by of 'recorder
| Every_mark_demotes

(** val empty_cell : ('a1, 'a2) cell **)

let empty_cell =
  { c_rate = None; c_failed = None; c_success = None }

(** val note_rate_limit :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> ('a1, 'a2) cell -> ('a1,
    'a2) cell **)

let note_rate_limit time_lt noted_at retry_ends c =
  let noted = { rl_noted_at = noted_at; rl_retry_ends = retry_ends } in
  (match c.c_rate with
   | Some held ->
     if time_lt noted_at held.rl_noted_at
     then c
     else { c_rate = (Some noted); c_failed = c.c_failed; c_success =
            c.c_success }
   | None ->
     { c_rate = (Some noted); c_failed = c.c_failed; c_success = c.c_success })

(** val note_failed_attempt :
    ('a1 -> 'a1 -> bool) -> 'a1 -> attempt_failure -> 'a2 -> ('a1, 'a2) cell
    -> ('a1, 'a2) cell **)

let note_failed_attempt time_lt noted_at failure recorded_by c =
  let noted = { fa_noted_at = noted_at; fa_failure = failure;
    fa_recorded_by = recorded_by }
  in
  (match c.c_failed with
   | Some held ->
     if time_lt noted_at held.fa_noted_at
     then c
     else { c_rate = c.c_rate; c_failed = (Some noted); c_success =
            c.c_success }
   | None ->
     { c_rate = c.c_rate; c_failed = (Some noted); c_success = c.c_success })

(** val clear_before_answered_attempt :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cell -> ('a1, 'a2) cell **)

let clear_before_answered_attempt time_lt started_at c =
  { c_rate =
    (match c.c_rate with
     | Some r -> if time_lt r.rl_noted_at started_at then None else Some r
     | None -> None);
    c_failed =
    (match c.c_failed with
     | Some f -> if time_lt f.fa_noted_at started_at then None else Some f
     | None -> None);
    c_success = c.c_success }

(** val note_success :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> ('a1, 'a2) cell -> ('a1,
    'a2) cell **)

let note_success time_lt started_at answered_at c =
  let noted = { an_started_at = started_at; an_at = answered_at } in
  { c_rate = c.c_rate; c_failed = c.c_failed; c_success =
  (match c.c_success with
   | Some held ->
     if time_lt answered_at held.an_at then Some held else Some noted
   | None -> Some noted) }

(** val note_answered :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> ('a1, 'a2) cell -> ('a1,
    'a2) cell **)

let note_answered time_lt started_at answered_at c =
  note_success time_lt started_at answered_at
    (match started_at with
     | Some s -> clear_before_answered_attempt time_lt s c
     | None -> c)

(** val observe :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cell -> ('a1, 'a2) cell **)

let observe time_lt now c =
  { c_rate =
    (match c.c_rate with
     | Some r ->
       (match r.rl_retry_ends with
        | Some ends -> if time_lt now ends then Some r else None
        | None -> Some r)
     | None -> None);
    c_failed = c.c_failed; c_success = c.c_success }

(** val rate_rest :
    ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 rate_limit ->
    'a1 * until_by **)

let rate_rest time_lt rate_rest_end r =
  match r.rl_retry_ends with
  | Some ends ->
    if time_lt (rate_rest_end r) ends
    then ((rate_rest_end r), By_masc)
    else (ends, By_provider)
  | None -> ((rate_rest_end r), By_masc)

(** val rate_rest_at :
    ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> ('a1, 'a2) cell
    -> ('a1 * until_by) option **)

let rate_rest_at time_lt rate_rest_end now c =
  match c.c_rate with
  | Some r ->
    let w = rate_rest time_lt rate_rest_end r in
    if time_lt now (fst w) then Some w else None
  | None -> None

(** val scope_rest_at :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 scope_rest option -> 'a1 scope_rest
    option **)

let scope_rest_at time_lt now = function
| Some r -> if time_lt now r.sr_until then Some r else None
| None -> None

(** val pick_rest :
    ('a1 -> 'a1 -> bool) -> ('a1 scope_rest -> 'a2) -> (('a1 * until_by) ->
    'a2) -> 'a1 scope_rest option -> ('a1 * until_by) option -> 'a2 option **)

let pick_rest time_lt quota rate s w =
  match s with
  | Some r ->
    (match w with
     | Some limit ->
       if time_lt r.sr_until (fst limit)
       then Some (rate limit)
       else Some (quota r)
     | None -> Some (quota r))
  | None -> (match w with
             | Some limit -> Some (rate limit)
             | None -> None)

(** val scope_deadline : 'a1 scope_rest -> 'a1 * until_by **)

let scope_deadline r =
  (r.sr_until, r.sr_by)

(** val deferral :
    ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> 'a1 scope_rest
    option -> ('a1, 'a2) cell -> (cause * ('a1 * until_by)) option **)

let deferral time_lt rate_rest_end now s c =
  pick_rest time_lt (fun r -> ((scope_rest_cause_cause r.sr_cause),
    (scope_deadline r))) (fun w -> (Cause_rate, w))
    (scope_rest_at time_lt now s) (rate_rest_at time_lt rate_rest_end now c)

(** val path_release :
    ('a1 -> 'a1 -> bool) -> 'a1 scope_rest option -> ('a1 * until_by) option
    -> ('a1 * until_by) option **)

let path_release time_lt s w =
  pick_rest time_lt scope_deadline (fun wait -> wait) s w

(** val failed_attempt_demotion :
    ('a2 -> 'a2 -> bool) -> 'a2 walk_start -> ('a1, 'a2) failed_attempt
    option -> demotion **)

let failed_attempt_demotion same_recorder w = function
| Some fa ->
  (match w with
   | Fresh_walk_by walker ->
     if same_recorder walker fa.fa_recorded_by
     then Not_demoted
     else Failed_without_rest
   | Every_mark_demotes -> Failed_without_rest)
| None -> Not_demoted

(** val demotion_at :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 rate_limit -> 'a1)
    -> 'a1 -> 'a2 walk_start -> 'a1 scope_rest option -> ('a1, 'a2) cell ->
    demotion **)

let demotion_at time_lt same_recorder rate_rest_end now w s c =
  match deferral time_lt rate_rest_end now s c with
  | Some _ -> Told_to_rest
  | None -> failed_attempt_demotion same_recorder w c.c_failed

(** val runtime_standing :
    ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> account_facts
    -> 'a1 scope_rest option -> ('a1, 'a2) cell -> 'a1 standing **)

let runtime_standing time_lt rate_rest_end now facts s c =
  match account_cause facts with
  | Some k ->
    { st_state = Blocked_account; st_cause = (Some k); st_until =
      (option_map snd (deferral time_lt rate_rest_end now s c)) }
  | None ->
    (match deferral time_lt rate_rest_end now s c with
     | Some p ->
       let (k, w) = p in
       { st_state = Deferred; st_cause = (Some k); st_until = (Some w) }
     | None ->
       (match c.c_failed with
        | Some fa ->
          { st_state = Blocked; st_cause = (Some
            (attempt_failure_cause fa.fa_failure)); st_until = None }
        | None ->
          (match c.c_success with
           | Some _ ->
             { st_state = Verified; st_cause = None; st_until = None }
           | None ->
             { st_state = Unverified; st_cause = None; st_until = None })))

(** val is_state : state -> 'a1 standing -> bool **)

let is_state wanted st =
  match wanted with
  | Blocked_account ->
    (match st.st_state with
     | Blocked_account -> true
     | Deferred -> false
     | Blocked -> false
     | Verified -> false
     | Unverified -> false)
  | Deferred ->
    (match st.st_state with
     | Blocked_account -> false
     | Deferred -> true
     | Blocked -> false
     | Verified -> false
     | Unverified -> false)
  | Blocked ->
    (match st.st_state with
     | Blocked_account -> false
     | Deferred -> false
     | Blocked -> true
     | Verified -> false
     | Unverified -> false)
  | Verified ->
    (match st.st_state with
     | Blocked_account -> false
     | Deferred -> false
     | Blocked -> false
     | Verified -> true
     | Unverified -> false)
  | Unverified ->
    (match st.st_state with
     | Blocked_account -> false
     | Deferred -> false
     | Blocked -> false
     | Verified -> false
     | Unverified -> true)

(** val account_standing :
    ('a1 -> 'a1 -> bool) -> 'a1 -> account_facts -> 'a1 scope_rest option ->
    'a1 standing list -> 'a1 standing option **)

let account_standing time_lt now facts s runtimes = match runtimes with
| [] -> None
| _ :: _ ->
  (match account_cause facts with
   | Some k ->
     Some { st_state = Blocked_account; st_cause = (Some k); st_until =
       (option_map (fun r -> (r.sr_until, r.sr_by))
         (scope_rest_at time_lt now s)) }
   | None ->
     if existsb (is_state Verified) runtimes
     then Some { st_state = Verified; st_cause = None; st_until = None }
     else (match find (is_state Blocked) runtimes with
           | Some b -> Some b
           | None ->
             (match find (is_state Deferred) runtimes with
              | Some d -> Some d
              | None ->
                Some { st_state = Unverified; st_cause = None; st_until =
                  None })))

(** val earlier :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 option **)

let earlier time_lt a b =
  match a with
  | Some x ->
    (match b with
     | Some y -> if time_lt y x then Some y else Some x
     | None -> Some x)
  | None -> b

(** val next_change :
    ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> 'a1 scope_rest
    option -> ('a1, 'a2) cell -> 'a1 option **)

let next_change time_lt rate_rest_end now s c =
  earlier time_lt
    (option_map (fun s0 -> s0.sr_until) (scope_rest_at time_lt now s))
    (option_map fst (rate_rest_at time_lt rate_rest_end now c))

module Publication =
 struct
  (** val eligible : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool **)

  let eligible lt cleared noted =
    match cleared with
    | Some start -> negb (lt noted start)
    | None -> true

  (** val extend :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 option **)

  let extend lt cleared started =
    match cleared with
    | Some held ->
      (match started with
       | Some current -> if lt current held then cleared else started
       | None -> cleared)
    | None -> started

  (** val latest :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a2 -> 'a2 option -> 'a2 option **)

  let latest lt at_time new0 held = match held with
  | Some old -> if lt (at_time new0) (at_time old) then held else Some new0
  | None -> Some new0

  (** val quota_deadline :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option -> 'a1 option **)

  let quota_deadline lt observed stated0 relative =
    match stated0 with
    | Some reset -> if lt observed reset then stated0 else relative
    | None -> relative

  (** val release :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option -> 'a1 option -> 'a1 **)

  let release lt now fallback captured path =
    let base = match captured with
               | Some t -> t
               | None -> fallback in
    let deadline =
      match path with
      | Some t -> if lt base t then t else base
      | None -> base
    in
    if lt now deadline then deadline else now

  (** val floor_released :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> 'a1 option -> bool **)

  let floor_released lt now floor noted cleared =
    negb ((&&) (lt now floor) (eligible lt cleared noted))
 end

module Waits =
 struct
  (** val add :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a1) -> 'a2 -> 'a2 list
      -> 'a2 list **)

  let add lt stamp deadline =
    let rec add0 incoming held = match held with
    | [] -> incoming :: []
    | first :: rest ->
      if lt (stamp incoming) (stamp first)
      then if lt (deadline first) (deadline incoming)
           then incoming :: held
           else held
      else if lt (deadline incoming) (deadline first)
           then if lt (stamp first) (stamp incoming)
                then first :: (add0 incoming rest)
                else held
           else add0 incoming rest
    in add0

  (** val active :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list **)

  let active lt deadline now held = match held with
  | [] -> []
  | first :: _ -> if lt now (deadline first) then held else []

  (** val clear :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list **)

  let clear lt stamp =
    let rec clear0 started held = match held with
    | [] -> []
    | first :: rest ->
      if lt (stamp first) started then clear0 started rest else held
    in clear0

  (** val project : ('a1 -> 'a2) -> 'a1 list -> 'a2 option -> 'a2 option **)

  let project convert held fallback =
    match held with
    | [] -> fallback
    | first :: _ -> Some (convert first)

  (** val display :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a3) -> ('a3 -> 'a1
      option) -> 'a2 list -> 'a3 option -> 'a3 option **)

  let display lt deadline convert floor_end held fallback =
    match held with
    | [] -> project convert held fallback
    | first :: _ ->
      (match fallback with
       | Some recent ->
         (match floor_end recent with
          | Some until ->
            if lt (deadline first) until
            then Some recent
            else Some (convert first)
          | None -> Some (convert first))
       | None -> project convert held fallback)
 end

module Exact =
 struct
  (** val scope_hold :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 scope_rest option -> 'a1 option **)

  let scope_hold lt now scope =
    match scope_rest_at lt now scope with
    | Some s ->
      (match s.sr_by with
       | By_provider -> Some s.sr_until
       | By_masc -> None)
    | None -> None

  (** val rate_hold :
      ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cell -> 'a1 option **)

  let rate_hold lt now c =
    match (observe lt now c).c_rate with
    | Some r -> r.rl_retry_ends
    | None -> None

  (** val stated :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 scope_rest option -> ('a1, 'a2) cell
      -> 'a1 option **)

  let stated lt now scope c =
    Publication.extend lt (scope_hold lt now scope) (rate_hold lt now c)

  type 't placement =
  | Ready
  | Resting
  | Held of 't

  (** val place :
      ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> 'a1
      scope_rest option -> ('a1, 'a2) cell -> 'a1 placement **)

  let place lt rest now scope c =
    match stated lt now scope c with
    | Some t -> Held t
    | None ->
      (match deferral lt rest now scope c with
       | Some _ -> Resting
       | None -> Ready)

  (** val all_resting : ('a1 -> bool) -> 'a1 list -> bool **)

  let all_resting rests passed = match passed with
  | [] -> false
  | _ :: _ -> forallb rests passed
 end

module Walk =
 struct
  (** val offer : 'a1 list -> 'a1 list -> 'a1 list **)

  let offer ready resting =
    match ready with
    | [] -> resting
    | _ :: _ -> ready

  type ('value, 'failure, 'reason) visit_end =
  | Answer of 'value
  | Advance of 'failure
  | Stop of 'reason

  type ('slot, 'value, 'failure, 'reason) after =
  | Answered of 'value * 'slot list
  | Stopped of 'reason * 'slot list
  | Goes_on of 'failure * 'slot list

  (** val spent :
      ('a1 -> 'a1 -> bool) -> ('a1 * 'a2) list -> 'a1 -> 'a1 -> bool **)

  let spent same held called s =
    (||) (same s called) (existsb (fun h -> same s (fst h)) held)

  (** val after_visit :
      ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) list -> 'a1 -> 'a1 list
      -> ('a3, 'a4, 'a5) visit_end -> ('a1, 'a3, 'a4, 'a5) after **)

  let after_visit same remaining held called busy = function
  | Answer value -> Answered (value, busy)
  | Advance failure ->
    Goes_on (failure,
      (filter (fun s -> negb (spent same held called s)) remaining))
  | Stop reason -> Stopped (reason, busy)

  (** val stays_open : ('a1 -> bool) -> 'a1 list -> bool **)

  let stays_open later left_behind = match left_behind with
  | [] -> true
  | _ :: _ -> existsb later left_behind
 end

module ModelPool =
 struct
  type purpose =
  | Display
  | Admission

  (** val active : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option **)

  let active lt now reset = match reset with
  | Some t -> if lt now t then reset else None
  | None -> None

  (** val project :
      ('a1 -> 'a1 -> bool) -> purpose -> 'a1 -> 'a1 scope_rest option -> 'a1
      option -> 'a1 scope_rest option **)

  let project lt use now account reset =
    match active lt now reset with
    | Some t ->
      let keep =
        match scope_rest_at lt now account with
        | Some r ->
          (match use with
           | Display -> lt t r.sr_until
           | Admission ->
             (match r.sr_by with
              | By_provider -> lt t r.sr_until
              | By_masc -> false))
        | None -> false
      in
      if keep
      then account
      else Some { sr_until = t; sr_by = By_provider; sr_cause = Scope_window }
    | None -> account

  (** val next :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option -> 'a1 option **)

  let next lt now previous reset =
    earlier lt previous (active lt now reset)
 end
