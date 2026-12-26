type noted =
  | Quota of Runtime_quota_window.scope * Runtime_quota_window.noted
  | Credential of Runtime_quota_window.scope * Runtime_credential_refusal.noted
  | Candidate of
      { runtime_id : string
      ; noted : Runtime_candidate_backpressure.noted
      }

let runtime_ids candidate =
  List.filter_map
    (fun (runtime : Runtime_instance.t) ->
       if
         Runtime_candidate_backpressure.same_published_candidate runtime.candidate_backpressure
           candidate
       then Some runtime.id
       else None)
    (Runtime.get_runtimes ())
;;

let observe tell =
  Runtime_quota_window.observe_notes (fun scope noted -> tell (Quota (scope, noted)));
  Runtime_credential_refusal.observe_notes (fun scope noted -> tell (Credential (scope, noted)));
  Runtime_candidate_backpressure.observe_notes (fun candidate noted ~changed ->
    (* A candidate no catalog names any more is nobody's evidence. *)
    List.iter
      (fun runtime_id -> tell (Candidate { runtime_id; noted }) ~changed)
      (runtime_ids candidate))
;;

let candidate_of runtime_id =
  Option.map
    (fun (runtime : Runtime_instance.t) -> runtime.candidate_backpressure)
    (Runtime.get_runtime_by_id runtime_id)
;;

let apply = function
  | Quota (scope, noted) -> Runtime_quota_window.apply ~scope noted
  | Credential (scope, noted) -> Runtime_credential_refusal.apply ~scope noted
  | Candidate { runtime_id; noted } ->
    (match candidate_of runtime_id with
     | Some candidate -> Runtime_candidate_backpressure.apply ~candidate noted
     | None -> false)
;;

let speaks_against = function
  | Quota (_, (Spent_until _ | Spent _))
  | Credential (_, (Refused _ | Probe_refused _))
  | Candidate { noted = Rate_limited _ | Attempt_failed _; runtime_id = _ } -> true
  | Quota (_, (Room_left _ | Succeeded _ | Payment_answered _ | Small_request_answered _))
  | Credential (_, (Answered _ | Probe_answered _))
  | Candidate { noted = Answered _; runtime_id = _ } -> false
;;

type subject =
  | Account of Runtime_quota_window.scope
  | Runtime of string

type standing =
  | Of_account of
      { scope : Runtime_quota_window.scope
      ; quota : Runtime_quota_window.held
      ; credential : Runtime_credential_refusal.held
      }
  | Of_runtime of
      { runtime_id : string
      ; candidate : Runtime_candidate_backpressure.observation
      }

let subject_of = function
  | Quota (scope, _) | Credential (scope, _) -> Account scope
  | Candidate { runtime_id; noted = _ } -> Runtime runtime_id
;;

let subject_of_standing = function
  | Of_account { scope; _ } -> Account scope
  | Of_runtime { runtime_id; _ } -> Runtime runtime_id
;;

let of_account scope =
  Of_account
    { scope
    ; quota = Runtime_quota_window.held_of ~scope
    ; credential = Runtime_credential_refusal.held_of ~scope
    }
;;

let of_runtime runtime_id candidate =
  Of_runtime { runtime_id; candidate = Runtime_candidate_backpressure.held_of candidate }
;;

let standing_of = function
  | Account scope -> Some (of_account scope)
  | Runtime runtime_id -> Option.map (of_runtime runtime_id) (candidate_of runtime_id)
;;

let says_something = function
  | Of_account { scope = _; quota; credential } ->
    quota <> Runtime_quota_window.nothing_held
    || credential <> Runtime_credential_refusal.nothing_held
  | Of_runtime { runtime_id = _; candidate } ->
    candidate <> Runtime_candidate_backpressure.nothing_observed
;;

let all () =
  let runtimes = Runtime.get_runtimes () in
  let of_runtimes = Runtime_instance.distinct_quota_scopes runtimes in
  let others =
    List.filter
      (fun scope -> not (List.exists (Runtime_quota_window.scope_equal scope) of_runtimes))
      (Runtime_quota_window.standing_scopes ())
  in
  List.map of_account (others @ of_runtimes)
  @ List.map
      (fun (runtime : Runtime_instance.t) -> of_runtime runtime.id runtime.candidate_backpressure)
      runtimes
  |> List.filter says_something
;;

let join = function
  | Of_account { scope; quota; credential } ->
    let quota_changed = Runtime_quota_window.join ~scope quota in
    Runtime_credential_refusal.join ~scope credential || quota_changed
  | Of_runtime { runtime_id; candidate = observation } ->
    (match candidate_of runtime_id with
     | Some candidate -> Runtime_candidate_backpressure.join ~candidate observation
     | None -> false)
;;

let adopt = function
  | Of_account { scope; quota; credential } ->
    Runtime_quota_window.adopt ~scope quota;
    Runtime_credential_refusal.adopt ~scope credential
  | Of_runtime { runtime_id; candidate = observation } ->
    Option.iter
      (fun candidate -> Runtime_candidate_backpressure.adopt ~candidate observation)
      (candidate_of runtime_id)
;;
