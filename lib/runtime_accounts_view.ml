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
  ; providers : provider_ref list
  ; usage : Usage.scope_state
  ; standing : Runtime_standing.standing option
  }

type t =
  { since : float
  ; accounts : account list
  }

(* Configured runtimes grouped by quota scope, in first-appearance order: rows
   sharing a credential share one account and so one set of windows. Each
   provider keeps its display name beside its id: the id is the table key a
   join needs, the name is what the operator wrote to read. *)
type group =
  { scope : Runtime_quota_window.scope
  ; source : Runtime_quota_window.source
  ; named : provider_ref list
  ; states : Runtime_credential_state.t list
  ; members : string list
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

(* The default runtime is grouped too; a provider and a runtime id join a
   group once, so neither is counted twice. *)
let groups_of (runtimes : Runtime_instance.t list) : group list =
  let add groups (rt : Runtime_instance.t) =
    let scope = Runtime_instance.quota_scope_of_runtime rt in
    match operator_source scope with
    | None -> groups
    | Some source ->
      let provider : Runtime_schema.provider = rt.provider in
      let state = Runtime_credential_state.of_runtime rt in
      let entry =
        { id = provider.Runtime_schema.id
        ; display_name = provider.Runtime_schema.display_name
        }
      in
      (match
         List.find_opt (fun known -> Runtime_quota_window.scope_equal known.scope scope) groups
       with
       | Some _ ->
         List.map
           (fun known ->
              if Runtime_quota_window.scope_equal known.scope scope
              then
                { known with
                  named =
                    (if List.exists (fun (p : provider_ref) -> String.equal p.id entry.id) known.named
                     then known.named
                     else known.named @ [ entry ])
                ; states = state :: known.states
                ; members =
                    (if List.mem rt.id known.members then known.members
                     else known.members @ [ rt.id ])
                }
              else known)
           groups
       | None ->
         groups @ [ { scope; source; named = [ entry ]; states = [ state ]; members = [ rt.id ] } ])
  in
  let configured = List.fold_left add [] runtimes in
  let unconfigured =
    List.filter
      (fun scope ->
         not (List.exists (fun known -> Runtime_quota_window.scope_equal known.scope scope) configured))
      (Usage.recorded_scopes ())
    |> List.sort (fun a b ->
      String.compare (Runtime_quota_window.scope_to_string a) (Runtime_quota_window.scope_to_string b))
  in
  configured
  @ List.filter_map
      (fun scope ->
         Option.map
           (fun source -> { scope; source; named = []; states = []; members = [] })
           (operator_source scope))
      unconfigured
;;

(* The account's standing from its runtimes' standings in this read, all read
   against the same account facts and rest. A scope with no runtime left (only
   recorded windows) has none. *)
let standing_of ~now ~(runtimes : Runtime_instance.t list) (group : group)
  : Runtime_standing.standing option
  =
  let reading =
    Runtime_standing.read_scope ~now
      ~key_missing:(Runtime_credential_state.key_missing (Runtime_credential_state.best group.states))
      ~scope:group.scope
  in
  let standings =
    List.filter_map
      (fun id ->
         Option.map
           (fun (rt : Runtime_instance.t) ->
              fst
                (Runtime_standing.runtime ~now
                   ~rest_sec:Keeper_turn_driver.rate_limit_rest_sec reading
                   rt.candidate_backpressure))
           (List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes))
      group.members
  in
  Runtime_standing.account ~now reading standings
;;

(* The standing is read before the usage, as the JSON read has always done:
   both read process state, and a record literal fixes no order. *)
let account_of ~now ~runtimes index (group : group) : account =
  let standing = standing_of ~now ~runtimes group in
  let usage = Usage.state ~scope:group.scope in
  { label = Printf.sprintf "account:%d" (index + 1)
  ; scope_id = Runtime_quota_window.scope_id group.scope
  ; scope = group.scope
  ; credential_source = group.source
  ; runtime_ids = group.members
  ; credential_state = Runtime_credential_state.best group.states
  ; providers = group.named
  ; usage
  ; standing
  }
;;

let load ~now : t =
  let snapshot = Runtime.dashboard_runtime_resolved_snapshot () in
  let runtimes = Option.to_list snapshot.rs_default_runtime @ snapshot.rs_runtimes in
  { since = Usage.recording_since
  ; accounts = List.mapi (account_of ~now ~runtimes) (groups_of runtimes)
  }
;;
