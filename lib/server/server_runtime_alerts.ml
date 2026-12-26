type account_cause =
  | Credential_rejected
  | Payment_refused
  | Every_request_refused
  | Key_unreadable
  | Home_unusable

type alert =
  | Account_needs_person of
      { scope_id : string
      ; accounts : string list
      ; runtime_ids : string list
      ; cause : account_cause
      }
  | No_callable_candidate of
      { assignment_id : string
      ; release_at : float
      ; release_runtime_id : string
      ; keepers : string list
      }
  | Verifier_lane_blocked of
      { lane_id : string
      ; slot_ids : string list
      ; release_at : float option
      ; release_runtime_id : string option
      }
  | Outside_mac_login of { accounts : string list; runtime_ids : string list }

(* As a person reads them on the Models screen. *)
let account_names (account : Runtime_accounts_view.account) =
  List.map
    (fun (provider : Runtime_accounts_view.provider_ref) -> provider.display_name)
    account.providers
;;

let model_name runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | Some (runtime : Runtime_instance.t) ->
    Printf.sprintf "%s (%s)" runtime.model.api_name runtime.provider.display_name
  | None -> runtime_id
;;

(* Two efforts of one model are one name. *)
let model_names runtime_ids = List.sort_uniq String.compare (List.map model_name runtime_ids)

let payment_refused ~now scope =
  List.exists
    (fun ((cause : Runtime_quota_window.cause), (_ : float)) ->
       match cause with
       | Refused Payment_refused -> true
       | Refused Provider_quota_refused | Usage_read -> false)
    (Runtime_quota_window.read ~scope ~now).unanswered
;;

let account_cause ~now (account : Runtime_accounts_view.account) =
  match account.runtime_ids with
  | [] -> None
  | _ :: _ ->
    (* Not [declared_credential]: a program that is not here is no cause (the
       Models screen says it, with how to install it), and it stands there in
       place of a cause that still holds, whose alert would read as cleared. *)
    if Runtime_credential_state.key_missing account.credential_state
    then Some Key_unreadable
    else if account.home_unread
    then Some Home_unusable
    else (
      match
        ( Runtime_credential_refusal.held_for_person ~scope:account.scope
        , payment_refused ~now account.scope )
      with
      | Some Runtime_credential_refusal.Rejected_credential, (_ : bool) ->
        Some Credential_rejected
      | (Some Runtime_credential_refusal.Refused_smallest_request | None), true ->
        Some Payment_refused
      | Some Runtime_credential_refusal.Refused_smallest_request, false ->
        Some Every_request_refused
      | None, false -> None)
;;

(* By scope id, and each account's runtimes by id: the accounts view starts
   with the default runtime's account and, within an account, with the default
   runtime, so a list that moved with the default would read as changed. *)
let account_alerts ~accounts ~now =
  accounts
  |> List.filter_map (fun (account : Runtime_accounts_view.account) ->
    Option.map (fun cause -> account, cause) (account_cause ~now account))
  |> List.sort
       (fun ((left : Runtime_accounts_view.account), (_ : account_cause))
            ((right : Runtime_accounts_view.account), (_ : account_cause)) ->
          String.compare left.scope_id right.scope_id)
  |> List.map (fun ((account : Runtime_accounts_view.account), cause) ->
    Account_needs_person
      { scope_id = account.scope_id
      ; accounts = List.sort_uniq String.compare (account_names account)
      ; runtime_ids = List.sort String.compare account.runtime_ids
      ; cause
      })
;;

(* A client that keeps its sign-in in the keychain is refused outside the Mac's
   login even when the sign-in is there. A sign-in kept in a file (Codex) and an
   API key are read the same from any login, so their refusal is their own. *)
let sign_in_refused ~now (account : Runtime_accounts_view.account) =
  match account_cause ~now account with
  | Some Credential_rejected ->
    Runtime_quota_window.sign_in_in_mac_keychain account.scope
  | Some (Payment_refused | Every_request_refused | Key_unreadable | Home_unusable) | None ->
    false
;;

let accounts_needing_a_person ~mac_login ~accounts ~now =
  match List.partition (sign_in_refused ~now) accounts with
  | [], (_ : Runtime_accounts_view.account list) -> account_alerts ~accounts ~now
  | (_ :: _ as refused), others ->
    (match mac_login () with
     | Mac_login_session.Inside | Mac_login_session.Not_mac -> account_alerts ~accounts ~now
     | Mac_login_session.Outside ->
       let runtime_ids =
         refused
         |> List.concat_map (fun (account : Runtime_accounts_view.account) -> account.runtime_ids)
         |> List.sort_uniq String.compare
       in
       let accounts = List.sort_uniq String.compare (List.concat_map account_names refused) in
       Outside_mac_login { accounts; runtime_ids } :: account_alerts ~accounts:others ~now)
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

type unread =
  | Authorization_unreadable
  | Lane_registry_being_replaced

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
    | `Missing -> None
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

let earliest_release entries =
  List.fold_left
    (fun earliest candidate ->
       match earliest, candidate with
       | Some ((_ : string), at), Some ((_ : string), until)
         when Float.compare at until <= 0 -> earliest
       | (Some _ | None), Some pair -> Some pair
       | (Some _ | None), None -> earliest)
    None
    entries
;;

let slot_block_release ~accounts ~now runtime_id =
  match stated_rest ~now runtime_id with
  | Some until -> Some (Some (runtime_id, until))
  | None ->
    let scope_opt = Runtime.quota_scope_of_runtime_id runtime_id in
    let quota_block =
      match scope_opt with
      | None -> None
      | Some scope ->
        (match Runtime_quota_window.spent ~scope ~now with
         | Some { rest = Reset_stated until; _ } -> Some (Some (runtime_id, until))
         | Some { rest = Observed_until _; _ } -> Some None
         | None -> None)
    in
    (match quota_block with
     | Some _ as block -> block
     | None ->
       let scope_id_opt = Option.map Runtime_quota_window.scope_id scope_opt in
       let account_blocked =
         List.exists
           (fun (account : Runtime_accounts_view.account) ->
              let matches =
                List.mem runtime_id account.runtime_ids
                || (match scope_id_opt with
                    | Some sid -> String.equal sid account.scope_id
                    | None -> false)
              in
              matches && Option.is_some (account_cause ~now account))
           accounts
       in
       if account_blocked then Some None else None)
;;

let verifier_lane_alerts ~accounts ~now =
  let lane_id = Standalone_lane.to_id Standalone_lane.Verifier in
  match Runtime_verifier_lane.verifier_exact_lane_resolution () with
  | Error (Runtime_verifier_lane.Verifier_registry_unread Being_replaced) ->
    Error Lane_registry_being_replaced
  (* With no registry no internal job runs, not this one alone, and the boot or
     the save that could not publish one says why. *)
  | Error (Verifier_registry_unread Not_published)
  | Error (Verifier_lane_unresolved { error = Exact_lane_unconfigured _ | Exact_lane_off _; _ })
  | Ok { admitted_slots = []; slot_rejections = [] } -> Ok []
  | Error (Verifier_lane_unresolved { error = No_admitted_lane_slots _; declared_slot_ids }) ->
    let slot_ids = List.sort_uniq String.compare declared_slot_ids in
    Ok [ Verifier_lane_blocked { lane_id; slot_ids; release_at = None; release_runtime_id = None } ]
  | Ok { admitted_slots = []; slot_rejections = (_ :: _ as rejections) } ->
    let slot_ids =
      rejections
      |> List.map (fun (r : Runtime_verifier_lane.verifier_slot_rejection) -> r.slot_id)
      |> List.sort_uniq String.compare
    in
    Ok [ Verifier_lane_blocked { lane_id; slot_ids; release_at = None; release_runtime_id = None } ]
  | Ok { admitted_slots = (_ :: _ as admitted); slot_rejections = _ } ->
    let slot_ids =
      admitted |> List.map fst |> List.sort_uniq String.compare
    in
    let states = List.map (slot_block_release ~accounts ~now) slot_ids in
    let all_standing_blocked = List.for_all Option.is_some states in
    let observed_exhausted =
      Option.is_some (Completion_authority_agent.verifier_lane_blocked_slots ())
    in
    if all_standing_blocked || observed_exhausted
    then (
      let release =
        if all_standing_blocked
        then
          earliest_release (List.filter_map Fun.id states)
        else None
      in
      let release_runtime_id, release_at =
        match release with
        | Some (id, at) -> Some id, Some at
        | None -> None, None
      in
      Ok [ Verifier_lane_blocked { lane_id; slot_ids; release_at; release_runtime_id } ])
    else Ok []
;;

let current ~config ~now =
  let open Result.Syntax in
  let* assignments = assignment_alerts ~config ~now in
  let accounts = (Runtime_accounts_view.load ~now).accounts in
  let+ verifier_lane = verifier_lane_alerts ~accounts ~now in
  accounts_needing_a_person ~mac_login:Mac_login_session.standing ~accounts ~now
  @ assignments
  @ verifier_lane

let equal_account_cause a b =
  match a, b with
  | Credential_rejected, Credential_rejected
  | Payment_refused, Payment_refused
  | Every_request_refused, Every_request_refused
  | Key_unreadable, Key_unreadable
  | Home_unusable, Home_unusable -> true
  | Credential_rejected, (Payment_refused | Every_request_refused | Key_unreadable | Home_unusable)
  | Payment_refused, (Credential_rejected | Every_request_refused | Key_unreadable | Home_unusable)
  | Every_request_refused, (Credential_rejected | Payment_refused | Key_unreadable | Home_unusable)
  | Key_unreadable, (Credential_rejected | Payment_refused | Every_request_refused | Home_unusable)
  | Home_unusable, (Credential_rejected | Payment_refused | Every_request_refused | Key_unreadable)
    -> false
;;

let equal a b =
  match a, b with
  | Account_needs_person a, Account_needs_person b ->
    String.equal a.scope_id b.scope_id
    && List.equal String.equal a.accounts b.accounts
    && List.equal String.equal a.runtime_ids b.runtime_ids
    && equal_account_cause a.cause b.cause
  | No_callable_candidate a, No_callable_candidate b ->
    String.equal a.assignment_id b.assignment_id
    && Float.equal a.release_at b.release_at
    && String.equal a.release_runtime_id b.release_runtime_id
    && List.equal String.equal a.keepers b.keepers
  | Verifier_lane_blocked a, Verifier_lane_blocked b ->
    String.equal a.lane_id b.lane_id
    && List.equal String.equal a.slot_ids b.slot_ids
    && Option.equal Float.equal a.release_at b.release_at
    && Option.equal String.equal a.release_runtime_id b.release_runtime_id
  | Outside_mac_login a, Outside_mac_login b ->
    List.equal String.equal a.accounts b.accounts
    && List.equal String.equal a.runtime_ids b.runtime_ids
  | Account_needs_person _, (No_callable_candidate _ | Verifier_lane_blocked _ | Outside_mac_login _)
  | No_callable_candidate _, (Account_needs_person _ | Verifier_lane_blocked _ | Outside_mac_login _)
  | Verifier_lane_blocked _, (Account_needs_person _ | No_callable_candidate _ | Outside_mac_login _)
  | Outside_mac_login _, (Account_needs_person _ | No_callable_candidate _ | Verifier_lane_blocked _)
    -> false
;;

let account_cause_to_wire = function
  | Credential_rejected -> "credential_rejected"
  | Payment_refused -> "payment_refused"
  | Every_request_refused -> "every_request_refused"
  | Key_unreadable -> "key_unreadable"
  | Home_unusable -> "home_unusable"
;;

let names_json names = `List (List.map (fun name -> `String name) names)

let alert_json = function
  | Account_needs_person { scope_id; accounts; runtime_ids; cause } ->
    `Assoc
      [ "kind", `String "account_needs_person"
      ; "scope_id", `String scope_id
      ; "accounts", names_json accounts
      ; "runtime_ids", names_json runtime_ids
      ; "cause", `String (account_cause_to_wire cause)
      ]
  | No_callable_candidate { assignment_id; release_at; release_runtime_id; keepers } ->
    `Assoc
      [ "kind", `String "no_callable_candidate"
      ; "assignment_id", `String assignment_id
      ; "release_at", `Float release_at
      ; "release_runtime_id", `String release_runtime_id
      ; "release_model", `String (model_name release_runtime_id)
      ; "keepers", names_json keepers
      ]
  | Verifier_lane_blocked { lane_id; slot_ids; release_at; release_runtime_id } ->
    `Assoc
      [ "kind", `String "verifier_lane_blocked"
      ; "lane_id", `String lane_id
      ; "slot_ids", names_json slot_ids
      ; "models", names_json (model_names slot_ids)
      ; "release_at", Option.fold ~none:`Null ~some:(fun at -> `Float at) release_at
      ; ( "release_runtime_id"
        , Option.fold ~none:`Null ~some:(fun id -> `String id) release_runtime_id )
      ; ( "release_model"
        , Option.fold ~none:`Null ~some:(fun id -> `String (model_name id)) release_runtime_id )
      ]
  | Outside_mac_login { accounts; runtime_ids } ->
    `Assoc
      [ "kind", `String "outside_mac_login"
      ; "accounts", names_json accounts
      ; "runtime_ids", names_json runtime_ids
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
  | Verifier_lane of string
  | Mac_login

let subject = function
  | Account_needs_person
      { scope_id
      ; accounts = (_ : string list)
      ; runtime_ids = (_ : string list)
      ; cause = (_ : account_cause)
      } ->
    Account scope_id
  | No_callable_candidate
      { assignment_id
      ; release_at = (_ : float)
      ; release_runtime_id = (_ : string)
      ; keepers = (_ : string list)
      } -> Assignment assignment_id
  | Verifier_lane_blocked
      { lane_id
      ; slot_ids = (_ : string list)
      ; release_at = (_ : float option)
      ; release_runtime_id = (_ : string option)
      } -> Verifier_lane lane_id
  | Outside_mac_login { accounts = (_ : string list); runtime_ids = (_ : string list) } ->
    Mac_login
;;

let same_subject left right =
  match subject left, subject right with
  | Account left, Account right
  | Assignment left, Assignment right
  | Verifier_lane left, Verifier_lane right -> String.equal left right
  | Mac_login, Mac_login -> true
  | Account _, (Assignment _ | Verifier_lane _ | Mac_login)
  | Assignment _, (Account _ | Verifier_lane _ | Mac_login)
  | Verifier_lane _, (Account _ | Assignment _ | Mac_login)
  | Mac_login, (Account _ | Assignment _ | Verifier_lane _) -> false
;;

(* The refusal of an account that [Outside_mac_login] names still holds, so
   the account's own alert was replaced, not cleared. *)
let told_as_outside alerts = function
  | Account_needs_person { runtime_ids; _ } ->
    List.exists
      (function
        | Outside_mac_login { accounts = (_ : string list); runtime_ids = outside } ->
          List.exists (fun id -> List.exists (String.equal id) outside) runtime_ids
        | Account_needs_person _ | No_callable_candidate _ | Verifier_lane_blocked _ -> false)
      alerts
  | No_callable_candidate _ | Verifier_lane_blocked _ | Outside_mac_login _ -> false
;;

let changes ~before ~after =
  let lacks alerts alert = not (List.exists (same_subject alert) alerts) in
  List.filter_map (fun alert -> if lacks before alert then Some (Raised alert) else None) after
  @ List.filter_map
      (fun alert ->
         if lacks after alert && not (told_as_outside after alert) then Some (Cleared alert) else None)
      before
;;

let headline alert =
  match subject alert with
  | Account (_ : string) -> "An account needs a person"
  | Assignment (_ : string) -> "No account can answer"
  | Verifier_lane (_ : string) -> "Finished work cannot be checked"
  | Mac_login -> "MASC is outside this Mac's login"
;;

let cause_text = function
  | Credential_rejected -> "the provider refused its credential"
  | Payment_refused -> "the provider refused to serve it until it is paid for"
  | Every_request_refused -> "the provider refused even the smallest request"
  | Key_unreadable ->
    "there is no key for it: the settings declare none, or the one they declare cannot be read. \
     The server reads it again when it starts, and a key file also when the model settings are \
     saved"
  | Home_unusable ->
    "the config.toml of its Codex home cannot be used. The server reads it again when it starts \
     and when the model settings are saved"
;;

(* The server's local time: the notice is posted on the server's host. *)
let clock_text at =
  let tm = Unix.localtime at in
  Printf.sprintf "%02d-%02d %02d:%02d" (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour
    tm.Unix.tm_min
;;

let name_list = String.concat ", "

(* The subject as the operator reads it: the account, the order or the job by
   its name. *)
let subject_text = function
  | Account_needs_person
      { scope_id = (_ : string)
      ; accounts
      ; runtime_ids = (_ : string list)
      ; cause = (_ : account_cause)
      } -> name_list accounts
  | No_callable_candidate
      { assignment_id
      ; release_at = (_ : float)
      ; release_runtime_id = (_ : string)
      ; keepers = (_ : string list)
      } -> "Order " ^ assignment_id
  | Verifier_lane_blocked
      { lane_id
      ; slot_ids = (_ : string list)
      ; release_at = (_ : float option)
      ; release_runtime_id = (_ : string option)
      } -> "Job " ^ lane_id
  | Outside_mac_login { accounts; runtime_ids = (_ : string list) } -> name_list accounts
;;

let describe = function
  | Account_needs_person
      { scope_id = (_ : string); accounts; runtime_ids = (_ : string list); cause } ->
    Printf.sprintf "%s: %s" (name_list accounts) (cause_text cause)
  | No_callable_candidate { assignment_id; release_at; release_runtime_id; keepers } ->
    Printf.sprintf "Order %s (%s): every account it calls rests; %s is back at %s" assignment_id
      (name_list keepers) (model_name release_runtime_id) (clock_text release_at)
  | Verifier_lane_blocked
      { lane_id
      ; slot_ids = []
      ; release_at = (_ : float option)
      ; release_runtime_id = (_ : string option)
      } ->
    Printf.sprintf "Job %s: no account can do it; turn one on or connect one that can" lane_id
  | Verifier_lane_blocked
      { lane_id; slot_ids = (_ :: _ as slot_ids); release_at; release_runtime_id } ->
    (match release_at, release_runtime_id with
     | Some at, Some id ->
       Printf.sprintf "Job %s (%s): every account it calls is blocked; %s is back at %s" lane_id
         (name_list (model_names slot_ids)) (model_name id) (clock_text at)
     | (Some _ | None), None | None, Some _ ->
       Printf.sprintf
         "Job %s (%s): every account it calls is blocked; check that they are on, their logins \
          and limits, whether the model takes tools, and whether an official client needs an \
          update"
         lane_id
         (name_list (model_names slot_ids)))
  | Outside_mac_login { accounts; runtime_ids = (_ : string list) } ->
    Printf.sprintf
      "the server cannot read the sign-ins of %s. Restart MASC from a terminal opened on the Mac's \
       own screen after the current login, not over ssh. Sign in again only if they are still \
       refused"
      (name_list accounts)
;;

(* One notice slot per subject, so the notice that an alert cleared takes the
   place of the notice that raised it. *)
let group alert =
  let tag =
    match subject alert with
    | Account scope_id -> "account\000" ^ scope_id
    | Assignment assignment_id -> "assignment\000" ^ assignment_id
    | Verifier_lane lane_id -> "verifier_lane\000" ^ lane_id
    | Mac_login -> "mac_login"
  in
  "masc-runtime-" ^ Digest.to_hex (Digest.string tag)
;;

(* The dashboard screen that shows every subject, an account or what calls one:
   the one its browser notification opens
   (dashboard/src/shell/notifications/diff.ts). *)
let screen = Dashboard_link.Models

let tell_operator = function
  | Open_at_start alerts ->
    (* Each in its subject's slot, so the notice that one cleared takes its
       place. They arrive together: the first one sounds. *)
    List.iteri
      (fun index alert ->
         Notify.notify_operator ~group:(group alert) ~screen
           ~subtitle:("Open at server start: " ^ headline alert)
           ~message:(describe alert) ~sound:(index = 0))
      alerts
  | Raised alert ->
    Notify.notify_operator ~group:(group alert) ~screen
      ~subtitle:(headline alert) ~message:(describe alert) ~sound:true
  | Cleared alert ->
    (* Only the subject: the read does not say what cleared it, a candidate
       that came back or Keepers that moved or stopped. *)
    Notify.notify_operator ~group:(group alert) ~screen
      ~subtitle:("Cleared: " ^ headline alert) ~message:(subject_text alert) ~sound:false
;;
