module Usage = Runtime_provider_usage_window
module Email = Runtime_account_email
module Known = Runtime_model_services

type billing =
  | Subscription
  | Api_key
  | Local
[@@deriving enumerate]

type amount =
  | Used of float
  | Remaining of
      { balance : float
      ; currency : string
      }

type window =
  | Five_hours
  | Seven_days
  | Minutes of int
  | Own of Usage.own_limit
  | Unknown

type usage =
  { window : window
  ; label : string option
  ; amount : amount
  ; resets_at : int option
  ; observed_at : float
  }

type account =
  { name : string
  ; label : string
  ; place : int option
  ; enabled : bool
  ; billing : billing
  ; login : string option
  ; login_command : string option
  ; same_login_as : string list
  ; scope_id : string option
  ; route_revision : string
  ; standing : Runtime_standing.standing option
  ; account_fact_noted_at : float option
  ; usage : usage list
  ; max_concurrent : int option
  ; lists_models : bool
  }

type t =
  { service : Runtime_service.t
  ; label : string
  ; start : Runtime_lane.order
  ; accounts : account list
  ; undecided : bool
  ; offers : Runtime_model_offers.service
  }

let is_paid_by_plan (known : Known.t option) =
  match known with
  | Some { way = Login | Key { billing = Subscription; _ }; _ } -> true
  | Some { way = Key { billing = Per_use; _ } | Open; _ } | None -> false
;;

(* A client given a key of its own spends that key, not the login of its
   home. *)
let billing_of known (provider : Runtime_schema.provider) login =
  match provider.transport, provider.credentials, login with
  | Http _, _, _ when Runtime_instance.is_local_provider provider -> Local
  | Http _, (Some _ | None), _ -> if is_paid_by_plan known then Subscription else Api_key
  | Cli _, _, Some (Error Email.Environment_credential) -> Api_key
  | Cli _, Some (Env _ | Inline _), _ -> Api_key
  | ( Cli _
    , (Some (File _) | None)
    , ( Some
          ( Ok _
          | Error
              (Email.Source_unavailable | Source_unrecognized | Not_reported | Invalid_email) )
      | None ) ) -> Subscription
;;

(* Signing in changes nothing for an account that spends a key. *)
let login_command billing provider =
  match billing with
  | Subscription -> Runtime_setup_login_client.terminal_sign_in provider
  | Api_key | Local -> None
;;

let amount_of (window : Usage.window) =
  match window.utilization with
  | Fraction used -> Some (Used used)
  | Percent used -> Some (Used (Float.of_int used /. 100.))
  | Usd { used; limit = Some limit } when limit > 0. -> Some (Used (used /. limit))
  | Credit_balance { currency; remaining; total = _ } ->
    Some (Remaining { balance = remaining; currency })
  | Usd { used = _; limit = Some _ | None }
  | Credit_unlimited | Credit_overage _ | Credit_retracted -> None
;;

(* A limit on something other than model calls says nothing about whether the
   account answers, except the money it has left. Display-only booster credit
   balances sit beside gating limits without keeping calls open when those
   limits are spent. *)
let bears_on_calls (role : Usage.window_role) amount =
  match role, amount with
  | (Gates_model_calls | Unclassified_limit), (Used _ | Remaining _) | Counts_other_use, Remaining _
    -> true
  | Counts_other_use, Used _ | Display_only_credit, (Used _ | Remaining _) -> false
;;

(* The window, and the provider's word for one that masc has no words for. *)
let window_of (window : Usage.window) : window * string option =
  match window.kind with
  | Five_hour -> Five_hours, None
  | Seven_day -> Seven_days, None
  | Duration_minutes minutes -> Minutes (Usage.Positive_minutes.to_int minutes), None
  | Provider_label label ->
    (match Usage.own_limit ~limit_id:window.limit_id window.kind with
     | Some own -> Own own, None
     | None -> Unknown, Some label)
;;

(* A window that has ended since it was reported says what was used before. *)
let usage_of ~now (state : Usage.scope_state) =
  let reported =
    match state with
    | Not_reported_since_start | Reported_no_windows _ -> []
    | Reported (first, rest) -> first :: rest
  in
  let bearing =
    List.filter_map
      (fun ({ window; observed_at; source = _ } : Usage.recorded) ->
         Option.bind (amount_of window) (fun amount ->
           if bears_on_calls window.role amount then Some (window, observed_at, amount) else None))
      reported
  in
  (* A limit is named to tell it from another one that bears on calls. One whose
     window has ended still counts: the other is no limit on every call. *)
  let limits =
    List.sort_uniq
      (Option.compare String.compare)
      (List.map (fun ((window : Usage.window), _, _) -> window.limit_id) bearing)
  in
  let label (window : Usage.window) ~unknown =
    match unknown, limits with
    | Some label, _ -> Some label
    | None, ([] | [ _ ]) -> None
    | None, _ :: _ :: _ -> window.limit_id
  in
  List.filter_map
    (fun ((window : Usage.window), observed_at, amount) ->
       let ended =
         Option.fold window.resets_at ~none:false ~some:(fun at -> Float.of_int at <= now)
       in
       if ended
       then None
       else (
         let kind, unknown = window_of window in
         Some
           { window = kind
           ; label = label window ~unknown
           ; amount
           ; resets_at = window.resets_at
           ; observed_at
           }))
    bearing
;;

let in_order : Runtime_schema.service_accounts -> string list = function
  | In_order names -> names
  | Only name -> [ name ]
  | Nobody | Undecided _ -> []
;;

let is_undecided : Runtime_schema.service_accounts -> bool = function
  | Undecided _ -> true
  | In_order _ | Only _ | Nobody -> false
;;

let place_of names name = List.find_index (String.equal name) names

let in_catalog (service : Runtime_service.t) =
  match service with
  | Claude_code | Codex | Acp _ -> true
  | Http name -> Option.is_some (Llm_provider.Catalog_snapshot.(find (current ()) name))
;;

(* A server connected by its address is neither in the services file nor in the
   catalog, and is called what its account is called. *)
let label_of known service accounts =
  match accounts with
  | (account : account) :: _ when Option.is_none known && not (in_catalog service) ->
    account.label
  | [] | _ :: _ -> Known.label service
;;

type logins = (string * (Email.account, Email.missing) result) list

let logins providers =
  Email.observe_providers ~read:Email.read_account providers
  |> List.map (fun ({ integration_id; email } : Email.account Email.observation) ->
    integration_id, email)
;;

let signed_in_as (logins : logins) login =
  List.filter_map
    (fun (account, read) ->
       match read with
       | Ok { Email.login = Some theirs; _ } when Email.same_login login theirs -> Some account
       | Ok _ | Error _ -> None)
    logins
;;

(* A catalogue entry can keep its name when the endpoint behind it moves.
   Project only configured routing fields, without credentials, headers,
   login state or usage. Keep addresses and commands off the wire. *)
let route_revision (provider : Runtime_schema.provider) =
  let text s = `String s in
  let optional = function None -> `Null | Some value -> text value in
  (* Keep the actual argument boundaries. Two commands with the same printed
     words need not start the same ACP client. *)
  let acp =
    match provider.acp with
    | None -> `Null
    | Some { driver; args; strip_env; skills_dirs; mode; contributor_mode } ->
      let items values = `List (List.map text values) in
      `List
        [ text (Runtime_acp_driver.driver_to_string driver)
        ; items args
        ; items (List.sort_uniq String.compare strip_env)
        ; items skills_dirs
        ; optional mode
        ; text (Runtime_acp_driver.contributor_mode_to_string contributor_mode)
        ]
  in
  let transport =
    match provider.transport with
    | Http endpoint -> `List [ text "http"; text endpoint ]
    | Cli command -> `List [ text "cli"; text command ]
  in
  `List
    [ text provider.id
    ; text provider.protocol
    ; text (Runtime_schema.show_api_format provider.api_format)
    ; optional (Option.map Runtime_schema.show_provider_wire_kind provider.wire_kind)
    ; optional provider.catalog_provider
    ; transport
    ; optional provider.request_path
    ; optional provider.account_home
    ; acp
    ]
  |> Yojson.Safe.to_string
  |> Agent_core_sha256.hex
;;

let load ~now (config : Runtime_schema.config) =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let logins = logins config.providers in
  let known = (Runtime_accounts_view.load ~now).accounts in
  let read_of name =
    List.find_opt
      (fun (account : Runtime_accounts_view.account) ->
         List.exists
           (fun ({ id; display_name = _ } : Runtime_accounts_view.provider_ref) ->
              String.equal id name)
           account.providers)
      known
  in
  let same_login_as name =
    match List.assoc_opt name logins with
    | Some (Ok { Email.login = Some login; _ }) ->
      List.filter (fun other -> not (String.equal other name)) (signed_in_as logins login)
    | Some (Ok { Email.login = None; _ } | Error _) | None -> []
  in
  let account_of known places (provider : Runtime_schema.provider) =
    let login = List.assoc_opt provider.id logins in
    let billing = billing_of known provider login in
    let read = read_of provider.id in
    { name = provider.id
    ; label = provider.display_name
    ; place = place_of places provider.id
    ; enabled = provider.enabled
    ; billing
    ; login =
        (match login with
         | Some (Ok { Email.email; _ }) -> Some (Email.to_string email)
         | Some (Error _) | None -> None)
    ; login_command = login_command billing provider
    ; same_login_as = same_login_as provider.id
    ; scope_id =
        (* As [Server_setup_account_login] works it out from the file. *)
        Option.map
          Runtime_quota_window.scope_id
          (Runtime_credential_selection.account_scope provider)
    ; route_revision = route_revision provider
    ; standing =
        Option.bind read (fun (account : Runtime_accounts_view.account) -> account.standing)
    ; account_fact_noted_at =
        Option.bind read (fun (account : Runtime_accounts_view.account) ->
          account.account_fact_noted_at)
    ; usage =
        Option.fold read ~none:[] ~some:(fun (account : Runtime_accounts_view.account) ->
          usage_of ~now account.usage)
    ; max_concurrent = provider.max_concurrent
    ; lists_models = Result.is_ok (Runtime_model_discovery.connection_of_provider provider)
    }
  in
  List.map
    (fun (service : Runtime_schema.service) ->
       let known = Known.find service.name in
       let places = in_order service.accounts in
       let placed, apart =
         List.filter
           (fun provider ->
              Runtime_service.equal (Runtime_schema.service_of_provider provider) service.name)
           config.providers
         |> List.map (account_of known places)
         |> List.partition (fun account -> Option.is_some account.place)
       in
       let accounts =
         List.sort (fun left right -> Option.compare Int.compare left.place right.place) placed
         @ apart
       in
       { service = service.name
       ; label = label_of known service.name accounts
       ; start = service.start
       ; accounts
       ; undecided = is_undecided service.accounts
       ; offers = Runtime_model_offers.of_service snapshot config service.name
       })
    config.orders.services
;;
