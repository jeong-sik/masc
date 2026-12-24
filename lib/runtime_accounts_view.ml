module Usage = Runtime_provider_usage_window

type provider_ref =
  { id : string
  ; display_name : string
  }

type account =
  { label : string
  ; scope_id : string
  ; scope : Runtime_quota_window.scope
  ; credential_source : Runtime_quota_window.source
  ; runtime_ids : string list
  ; credential_state : Runtime_credential_state.t
  ; home_unread : bool
  ; declared_credential : Runtime_standing.declared_credential
  ; providers : provider_ref list
  ; usage : Usage.scope_state
  ; standing : Runtime_standing.standing option
  ; account_fact_noted_at : float option
  }

type t =
  { since : float
  ; accounts : account list
  }

(* One account: the scope its runtimes spend, and those runtimes. None of them
   is configured for an account that only reported usage. *)
type group =
  { scope : Runtime_quota_window.scope
  ; source : Runtime_quota_window.source
  ; runtimes : Runtime_instance.t list
  ; credential_state : Runtime_credential_state.t
  }

(* The accounts read lists the operator's accounts, each with where its
   credential lives. A person's scope (a key in the person's account store,
   or a file or home under the person root) is not one of them, whether it
   came with a runtime or from the table. *)
let operator_source scope =
  if Usage.is_person_scope scope
  then None
  else
    match Runtime_quota_window.owner scope with
    | Credential_at source -> Some source
    | Person_api_key_of (_ : Authz_types.Provider_account_id.t) -> None
;;

(* Runtimes that share a scope share one account and so one set of windows.
   Scopes and runtimes both keep first-appearance order. The default runtime
   is listed twice, so a runtime id joins once. *)
let by_scope (runtimes : Runtime_instance.t list) =
  let join groups (rt : Runtime_instance.t) =
    let scope = Runtime_instance.quota_scope_of_runtime rt in
    let is_rt (known : Runtime_instance.t) = String.equal known.id rt.id in
    let rec into = function
      | [] -> [ scope, [ rt ] ]
      | (known, members) :: rest when Runtime_quota_window.scope_equal known scope ->
        (known, if List.exists is_rt members then members else members @ [ rt ]) :: rest
      | other :: rest -> other :: into rest
    in
    into groups
  in
  List.fold_left join [] runtimes
;;

(* Every configured scope, then any scope that reported and is no longer
   configured. {!operator_source} reads real paths, so it is asked once for an
   account and not once for each of its runtimes. It and the credential state
   may wait for a file; the standings do not, so one read of them after this
   gives every account its standing at one moment. *)
let groups_of (runtimes : Runtime_instance.t list) : group list =
  let configured = by_scope runtimes in
  let is_configured scope =
    List.exists (fun (known, _) -> Runtime_quota_window.scope_equal known scope) configured
  in
  let reported_only =
    Usage.recorded_scopes ()
    |> List.filter (fun scope -> not (is_configured scope))
    |> List.sort (fun a b ->
      String.compare (Runtime_quota_window.scope_to_string a) (Runtime_quota_window.scope_to_string b))
    |> List.map (fun scope -> scope, [])
  in
  List.filter_map
    (fun (scope, runtimes) ->
       Option.map
         (fun source ->
            { scope
            ; source
            ; runtimes
            ; credential_state =
                Runtime_credential_state.best
                  (List.map Runtime_credential_state.of_runtime runtimes)
            })
         (operator_source scope))
    (configured @ reported_only)
;;

(* Each provider keeps its display name beside its id: the id is the table key
   a join needs, the name is what the operator wrote to read. *)
let providers_of (runtimes : Runtime_instance.t list) : provider_ref list =
  List.fold_left
    (fun named (rt : Runtime_instance.t) ->
       let provider : Runtime_schema.provider = rt.provider in
       if List.exists (fun (known : provider_ref) -> String.equal known.id provider.id) named
       then named
       else named @ [ { id = provider.id; display_name = provider.display_name } ])
    [] runtimes
;;

(* The account's standing from its runtimes' standings in this read, all read
   against the same account facts and rest. A scope with no runtime left (only
   recorded windows) has none. *)
let standing_of ~now ~credential (group : group) =
  let reading = Runtime_standing.read_scope ~now ~credential ~scope:group.scope in
  let standings =
    List.map
      (fun (rt : Runtime_instance.t) ->
         fst
           (Runtime_standing.runtime ~now
              ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec reading
              rt.candidate_backpressure))
      group.runtimes
  in
  reading, Runtime_standing.account ~now reading standings
;;

(* A model's standing and the usage rows it is derived from belong to
   the same provider report, even when a fresh read arrives mid-response. *)
let account_of ~now ~finds_program index (group : group) : account =
  let declared_credential =
    Runtime_credential_state.for_standing ~finds_program group.credential_state group.runtimes
  in
  let reading, standing = standing_of ~now ~credential:declared_credential group in
  { label = Printf.sprintf "account:%d" (index + 1)
  ; scope_id = Runtime_quota_window.scope_id group.scope
  ; scope = group.scope
  ; credential_source = group.source
  ; runtime_ids = List.map (fun (rt : Runtime_instance.t) -> rt.id) group.runtimes
  ; credential_state = group.credential_state
  ; home_unread = List.exists Runtime_credential_state.home_unread group.runtimes
  ; declared_credential
  ; providers = providers_of group.runtimes
  ; usage = Runtime_standing.usage reading
  ; standing
  ; account_fact_noted_at = Runtime_standing.account_fact_noted_at reading
  }
;;

let load ~now : t =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let runtimes = Option.to_list snapshot.rs_default_runtime @ snapshot.rs_runtimes in
  let finds_program = Runtime_credential_state.look_for_programs () in
  { since = Usage.recording_since
  ; accounts = List.mapi (account_of ~now ~finds_program) (groups_of runtimes)
  }
;;
