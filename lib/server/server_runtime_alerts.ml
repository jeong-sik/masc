type account_cause =
  | Credential_rejected
  | Every_request_refused
  | Key_unreadable

type alert =
  | Account_needs_person of
      { scope_id : string
      ; runtime_ids : string list
      ; cause : account_cause
      }
  | No_callable_candidate of
      { assignment_id : string
      ; release_at : float
      ; release_runtime_id : string
      ; keepers : string list
      }

let account_cause (account : Runtime_accounts_view.account) =
  match account.runtime_ids with
  | [] -> None
  | _ :: _ ->
    if Runtime_credential_state.key_missing account.credential_state
    then Some Key_unreadable
    else (
      match Runtime_credential_refusal.held_for_person ~scope:account.scope with
      | Some Runtime_credential_refusal.Rejected_credential -> Some Credential_rejected
      | Some Runtime_credential_refusal.Refused_smallest_request -> Some Every_request_refused
      | None -> None)
;;

(* By scope id, and each account's runtimes by id: the accounts view starts
   with the default runtime's account and, within an account, with the default
   runtime, so a list that moved with the default would read as changed. *)
let account_alerts ~now =
  (Runtime_accounts_view.load ~now).accounts
  |> List.filter_map (fun (account : Runtime_accounts_view.account) ->
    Option.map (fun cause -> account, cause) (account_cause account))
  |> List.sort
       (fun ((left : Runtime_accounts_view.account), (_ : account_cause))
            ((right : Runtime_accounts_view.account), (_ : account_cause)) ->
          String.compare left.scope_id right.scope_id)
  |> List.map (fun ((account : Runtime_accounts_view.account), cause) ->
    Account_needs_person
      { scope_id = account.scope_id
      ; runtime_ids = List.sort String.compare account.runtime_ids
      ; cause
      })
;;

(* The projections the turn's walk reads a candidate's stated rest through
   ([Keeper_turn_driver], [split_by_stated_wait]). *)
let stated_rest ~now runtime_id =
  Runtime_candidate_standing.stated_until
    ~now
    ~quota_scope_of:Runtime.quota_scope_of_runtime_id
    ~candidate_backpressure_of:(fun runtime_id ->
      Option.map
        (fun (runtime : Runtime_instance.t) -> runtime.candidate_backpressure)
        (Runtime.get_runtime_by_id runtime_id))
    runtime_id
;;

(* The earliest stated release and its candidate, when every candidate rests
   until a stated time; [None] as soon as one can be called. *)
let every_candidate_resting ~now runtime_ids =
  let rec read earliest = function
    | [] -> earliest
    | runtime_id :: rest ->
      (match stated_rest ~now runtime_id with
       | None -> None
       | Some until ->
         let earliest =
           match earliest with
           | Some ((_ : string), at) when Float.compare at until <= 0 -> earliest
           | Some _ | None -> Some (runtime_id, until)
         in
         read earliest rest)
  in
  read None runtime_ids
;;

let compare_route_keeper (route_a, keeper_a) (route_b, keeper_b) =
  match String.compare route_a route_b with
  | 0 -> String.compare keeper_a keeper_b
  | order -> order
;;

type unread = Authorization_unreadable

(* A running Keeper whose walk spills: the admission {!Runtime.spill_of_keeper}
   reads, with the zone that cannot say kept apart from a Keeper that is not
   the operator's. *)
let operator_keeper_route keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper ->
    Ok
      (Option.map
         (fun route -> route, keeper_name)
         (Keeper_meta_contract.runtime_route_of_keeper_name keeper_name))
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper -> Ok None
  | Runtime_account_access.Authz_uncertain -> Error Authorization_unreadable
;;

(* The running operator Keepers, grouped by the assignment their turns enter
   on, in assignment order. *)
let operator_keepers_by_assignment ~(config : Workspace.config) =
  let open Result.Syntax in
  let base_path = config.base_path in
  let+ routed =
    Keeper_registry.all ~base_path ()
    |> List.fold_left
         (fun routed (entry : Keeper_registry.registry_entry) ->
            let* routed = routed in
            let keeper_name = entry.name in
            if not (Keeper_registry.is_running ~base_path keeper_name)
            then Ok routed
            else
              let+ route = operator_keeper_route keeper_name in
              Option.fold ~none:routed ~some:(fun pair -> pair :: routed) route)
         (Ok [])
  in
  routed
  |> List.sort_uniq compare_route_keeper
  |> List.fold_left
       (fun groups (route, keeper_name) ->
          match groups with
          | (seen, keepers) :: rest when String.equal seen route ->
            (seen, keeper_name :: keepers) :: rest
          | [] | (_ :: _) -> (route, [ keeper_name ]) :: groups)
       []
  |> List.rev_map (fun (route, keepers) -> route, List.rev keepers)
;;

let assignment_alerts ~config ~now =
  let open Result.Syntax in
  let+ by_assignment = operator_keepers_by_assignment ~config in
  by_assignment
  |> List.filter_map (fun (assignment_id, keepers) ->
    match Runtime.resolve_assignment assignment_id with
    | `Unavailable _ | `Missing -> None
    | `Lane lane ->
      let walk = Runtime.lane_walk ~spill:Runtime.Operator_keeper_spill lane in
      (match Runtime_lane.walk_ids walk with
       | [] -> None
       | runtime_ids ->
         Option.map
           (fun (release_runtime_id, release_at) ->
              No_callable_candidate { assignment_id; release_at; release_runtime_id; keepers })
           (every_candidate_resting ~now runtime_ids)))
;;

let current ~config ~now =
  let open Result.Syntax in
  let+ assignments = assignment_alerts ~config ~now in
  account_alerts ~now @ assignments

let equal_account_cause a b =
  match a, b with
  | Credential_rejected, Credential_rejected
  | Every_request_refused, Every_request_refused
  | Key_unreadable, Key_unreadable -> true
  | Credential_rejected, (Every_request_refused | Key_unreadable)
  | Every_request_refused, (Credential_rejected | Key_unreadable)
  | Key_unreadable, (Credential_rejected | Every_request_refused) -> false
;;

let equal a b =
  match a, b with
  | Account_needs_person a, Account_needs_person b ->
    String.equal a.scope_id b.scope_id
    && List.equal String.equal a.runtime_ids b.runtime_ids
    && equal_account_cause a.cause b.cause
  | No_callable_candidate a, No_callable_candidate b ->
    String.equal a.assignment_id b.assignment_id
    && Float.equal a.release_at b.release_at
    && String.equal a.release_runtime_id b.release_runtime_id
    && List.equal String.equal a.keepers b.keepers
  | Account_needs_person _, No_callable_candidate _
  | No_callable_candidate _, Account_needs_person _ -> false
;;

let account_cause_to_wire = function
  | Credential_rejected -> "credential_rejected"
  | Every_request_refused -> "every_request_refused"
  | Key_unreadable -> "key_unreadable"
;;

let alert_json = function
  | Account_needs_person { scope_id; runtime_ids; cause } ->
    `Assoc
      [ "kind", `String "account_needs_person"
      ; "scope_id", `String scope_id
      ; "runtime_ids", `List (List.map (fun runtime_id -> `String runtime_id) runtime_ids)
      ; "cause", `String (account_cause_to_wire cause)
      ]
  | No_callable_candidate { assignment_id; release_at; release_runtime_id; keepers } ->
    `Assoc
      [ "kind", `String "no_callable_candidate"
      ; "assignment_id", `String assignment_id
      ; "release_at", `Float release_at
      ; "release_runtime_id", `String release_runtime_id
      ; "keepers", `List (List.map (fun keeper -> `String keeper) keepers)
      ]
;;

let to_json ~instance_id alerts =
  `Assoc [ "instance_id", `String instance_id; "alerts", `List (List.map alert_json alerts) ]
;;

type change =
  | Open_at_start of alert list
  | Raised of alert
  | Cleared of alert

(* What an alert is about. An alert whose cause, release time or Keepers moved
   is still the alert it was. *)
type subject =
  | Account of string
  | Assignment of string

let subject = function
  | Account_needs_person
      { scope_id; runtime_ids = (_ : string list); cause = (_ : account_cause) } ->
    Account scope_id
  | No_callable_candidate
      { assignment_id
      ; release_at = (_ : float)
      ; release_runtime_id = (_ : string)
      ; keepers = (_ : string list)
      } -> Assignment assignment_id
;;

let same_subject left right =
  match subject left, subject right with
  | Account left, Account right | Assignment left, Assignment right -> String.equal left right
  | Account _, Assignment _ | Assignment _, Account _ -> false
;;

let changes ~before ~after =
  let lacks alerts alert = not (List.exists (same_subject alert) alerts) in
  List.filter_map (fun alert -> if lacks before alert then Some (Raised alert) else None) after
  @ List.filter_map (fun alert -> if lacks after alert then Some (Cleared alert) else None) before
;;

let headline alert =
  match subject alert with
  | Account (_ : string) -> "An account needs a person"
  | Assignment (_ : string) -> "No candidate can be called"
;;

let cause_text = function
  | Credential_rejected -> "the provider refused its credential"
  | Every_request_refused -> "the provider refused even the smallest request"
  | Key_unreadable -> "its key cannot be read"
;;

(* The server's local time: the notice is posted on the server's host. *)
let clock_text at =
  let tm = Unix.localtime at in
  Printf.sprintf "%02d-%02d %02d:%02d" (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour
    tm.Unix.tm_min
;;

let name_list = String.concat ", "

(* The subject as the operator reads it: the runtimes that use the account,
   since its scope id is opaque, or the assignment. *)
let subject_text = function
  | Account_needs_person { scope_id = (_ : string); runtime_ids; cause = (_ : account_cause) } ->
    name_list runtime_ids
  | No_callable_candidate
      { assignment_id
      ; release_at = (_ : float)
      ; release_runtime_id = (_ : string)
      ; keepers = (_ : string list)
      } -> assignment_id
;;

let describe = function
  | Account_needs_person { scope_id = (_ : string); runtime_ids; cause } ->
    Printf.sprintf "%s: %s" (name_list runtime_ids) (cause_text cause)
  | No_callable_candidate { assignment_id; release_at; release_runtime_id; keepers } ->
    Printf.sprintf "%s (%s): every candidate rests; %s is back at %s" assignment_id
      (name_list keepers) release_runtime_id (clock_text release_at)
;;

(* One notice slot per subject, so the notice that an alert cleared takes the
   place of the notice that raised it. *)
let group alert =
  let tag =
    match subject alert with
    | Account scope_id -> "account\000" ^ scope_id
    | Assignment assignment_id -> "assignment\000" ^ assignment_id
  in
  "masc-runtime-" ^ Digest.to_hex (Digest.string tag)
;;

(* The dashboard screen that shows the subject: the one its browser notification
   opens (dashboard/src/shell/notifications/diff.ts). *)
let dashboard_path alert =
  match subject alert with
  | Account (_ : string) -> "/observability/quotas"
  | Assignment (_ : string) -> "/observability/model-lanes"
;;

let tell_operator = function
  | Open_at_start alerts ->
    (* Each in its subject's slot, so the notice that one cleared takes its
       place. They arrive together: the first one sounds. *)
    List.iteri
      (fun index alert ->
         Notify.notify_operator ~group:(group alert) ~dashboard_path:(dashboard_path alert)
           ~subtitle:("Open at server start: " ^ headline alert)
           ~message:(describe alert) ~sound:(index = 0))
      alerts
  | Raised alert ->
    Notify.notify_operator ~group:(group alert) ~dashboard_path:(dashboard_path alert)
      ~subtitle:(headline alert) ~message:(describe alert) ~sound:true
  | Cleared alert ->
    (* Only the subject: the read does not say what cleared it, a candidate
       that came back or Keepers that moved or stopped. *)
    Notify.notify_operator ~group:(group alert) ~dashboard_path:(dashboard_path alert)
      ~subtitle:("Cleared: " ^ headline alert) ~message:(subject_text alert) ~sound:false
;;
