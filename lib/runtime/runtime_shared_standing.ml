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
  Runtime_candidate_backpressure.observe_notes (fun candidate noted ->
    (* A candidate no catalog names any more is nobody's evidence. *)
    List.iter
      (fun runtime_id -> tell (Candidate { runtime_id; noted }))
      (runtime_ids candidate))
;;

let apply = function
  | Quota (scope, noted) -> Runtime_quota_window.apply ~scope noted
  | Credential (scope, noted) -> Runtime_credential_refusal.apply ~scope noted
  | Candidate { runtime_id; noted } ->
    (match Runtime.get_runtime_by_id runtime_id with
     | Some runtime ->
       Runtime_candidate_backpressure.apply ~candidate:runtime.candidate_backpressure noted
     | None -> ())
;;

let all () =
  let runtimes = Runtime.get_runtimes () in
  let of_runtimes = Runtime_instance.distinct_quota_scopes runtimes in
  let scopes =
    List.filter
      (fun scope -> not (List.exists (Runtime_quota_window.scope_equal scope) of_runtimes))
      (Runtime_quota_window.standing_scopes ())
    @ of_runtimes
  in
  List.concat_map
    (fun scope ->
       List.map (fun noted -> Quota (scope, noted)) (Runtime_quota_window.notes_of ~scope)
       @ List.map (fun noted -> Credential (scope, noted))
           (Runtime_credential_refusal.notes_of ~scope))
    scopes
  @ List.concat_map
      (fun (runtime : Runtime_instance.t) ->
         List.map
           (fun noted -> Candidate { runtime_id = runtime.id; noted })
           (Runtime_candidate_backpressure.notes_of runtime.candidate_backpressure))
      runtimes
;;
