module Provider = Keeper_oauth_provider
module Tools = Keeper_identity_tools

type request =
  | List_services
  | One_service of string

let request = function
  | `Assoc [] -> Ok List_services
  | `Assoc [ ("provider", `String provider_id) ] -> Ok (One_service provider_id)
  | _ -> Error "keeper_identity_link takes no argument, or one string provider"

let failure ~class_ message =
  Keeper_tool_execution.failure ~class_ ~effect_disposition:Tool_result.Proven_pre_effect
    message

(* A catalog file can be empty, damaged or filtered out completely.
   Report only names that came from the operator's read declaration and
   survived the same account and profile selection as an actual offer.
   Never return vendor descriptions, account aliases or failure bodies. *)
type catalog =
  | Not_attached
  | Disabled
  | Catalog_unavailable
  | Profile_unavailable
  | No_tools
  | Filtered
  | Offered of { reads : string list; partial : bool; count : int }

let catalog ~base_path ~keeper_name ~provider ~turned_off accounts =
  match accounts with
  | _ when turned_off -> Disabled
  | [] -> Not_attached
  | first :: rest ->
    let service = Tools.load_attached ~base_path ~keeper_name ~provider ~first ~rest in
    let { Tools.offered; unusable } = Tools.offering_of_service service in
    match offered with
    | [] when unusable <> [] || service.catalogs = [] -> Catalog_unavailable
    | [] -> No_tools
    | _ :: _ ->
      match Keeper_identity_tool_allow.kept_by_profile ~base_path ~keeper_name offered with
      | Error _ -> Profile_unavailable
      | Ok [] -> Filtered
      | Ok kept ->
        let read (tool : Tools.offered_tool) =
          match Keeper_identity_tool_index.declared_use provider ~remote_name:tool.remote_name with
          | Declared_read -> Some tool.schema.name
          | Undeclared -> None
        in
        Offered { reads = List.filter_map read kept; partial = unusable <> []; count = List.length kept }
;;

let catalog_json state =
  let status name fields = `Assoc (("status", `String name) :: fields) in
  match state with
  | Not_attached -> status "not_attached" []
  | Disabled -> status "disabled" []
  | Catalog_unavailable -> status "catalog_unavailable" []
  | Profile_unavailable -> status "profile_unavailable" []
  | No_tools -> status "empty" []
  | Filtered -> status "filtered" []
  | Offered { reads; partial; count } ->
    status "offered"
      [ "read_tools", `List (List.map (fun name -> `String name) reads)
      ; "tool_count", `Int count
      ; "partial", `Bool partial ]
;;

type sign_in =
  | Browser_login of Provider.app_requirement
  | No_sign_in
  | Operator_token of string
  | Gh_login of string

let sign_in_of (provider : Provider.t) =
  match provider.Provider.credential_source with
  | Provider.Oauth_exchange -> Browser_login provider.oauth.app_requirement
  | Provider.No_credential -> No_sign_in
  | Provider.Operator_bearer -> Operator_token provider.Provider.access_token_env
  | Provider.Github_cli { hostname } -> Gh_login hostname

let sign_in_fields = function
  | Browser_login requirement ->
    let fields = match requirement with
      | Provider.Optional_app -> []
      | App_id -> ["app_required", `Bool true]
      | App_id_and_secret -> ["app_required", `Bool true; "client_secret_required", `Bool true]
    in
    ("sign_in", `String "browser_login") :: fields
  | No_sign_in -> [ ("sign_in", `String "none") ]
  | Operator_token env ->
    [ ("sign_in", `String "operator_token"); ("token_env", `String env) ]
  | Gh_login hostname ->
    [ ("sign_in", `String "gh_login"); ("gh_hostname", `String hostname) ]

let how_to_attach ~keeper_name = function
  | Browser_login requirement ->
    let setup = match requirement with
      | Provider.Optional_app -> ""
      | App_id -> "An operator first saves the registered Client ID in App settings. "
      | App_id_and_secret ->
        "An operator first saves the registered Client ID, Client Secret and selected scopes in App settings. Never ask for credentials in chat. "
    in
    Printf.sprintf
      "%sA person signed in to the dashboard chooses Connect and authorizes the account to attach to %s."
      setup keeper_name
  | No_sign_in ->
    "A person signed in to the dashboard opens the link and chooses connect; the server asks for no sign-in."
  | Operator_token env ->
    Printf.sprintf
      "An operator files the service's key in %s's secrets as env %s on that page, then chooses connect."
      keeper_name env
  | Gh_login hostname ->
    Printf.sprintf
      "A person signed in to the dashboard opens the link and chooses connect; it uses %s's gh login for %s."
      keeper_name hostname

let one_service ~base_path ~keeper_name ~dashboard_url ~off_rows (provider : Provider.t) =
  let id = provider.Provider.id and label = provider.Provider.label in
  match Tools.attached_accounts ~base_path ~keeper_name ~provider_id:id with
  | Error problem ->
    failure ~class_:Tool_result.Runtime_failure
      (Printf.sprintf "cannot tell whether %s holds %s: %s" keeper_name id problem)
  | Ok accounts ->
    let is_attached = accounts <> [] in
    let turned_off = Keeper_identity_switch.is_off off_rows ~keeper_name ~provider_id:id in
    let screen = Dashboard_link.Keeper_service { keeper = keeper_name; provider_id = id } in
    let url = dashboard_url screen in
    let sign_in = sign_in_of provider in
    let state = catalog ~base_path ~keeper_name ~provider ~turned_off accounts in
    let next =
      match state with
      | Not_attached -> how_to_attach ~keeper_name sign_in
      | Disabled -> "The operator disabled this service. The dashboard controls that switch."
      | No_tools -> "The saved catalog is empty. Check the app permissions and refresh its tools."
      | Filtered -> "The Keeper's tools.attached_allow selection excludes all of this service's tools."
      | Profile_unavailable -> "The Keeper's profile could not be read. Check its configuration."
      | Catalog_unavailable -> "The saved catalog cannot offer tools. Check it on the dashboard."
      | Offered _ ->
        "Use the exact names offered in this turn. Load deferred names with keeper_tool_search. A changed connection takes effect next turn. The saved catalog does not prove a live call succeeded."
    in
    let sentences =
      [next]
      @ (if is_attached then
           ["Someone who manages this Keeper can refresh tools, disconnect an account or connect it again on the dashboard."]
         else [])
      @ (match url with
         | Some _ -> []
         | None ->
           ["This server has no public base URL, so give the path to open on the person's dashboard."])
    in
    Keeper_tool_execution.success_data
      (`Assoc
         ([ ("keeper", `String keeper_name)
          ; ("provider", `String id)
          ; ("label", `String label)
          ; ("attached", `Bool is_attached)
          ; ("turned_off", `Bool turned_off)
          ; ("catalog", catalog_json state)
          ]
          @ sign_in_fields sign_in
          @ [ ("dashboard_path", `String (Dashboard_link.route screen)) ]
          @ (match url with
             | Some url -> [ ("dashboard_url", `String url) ]
             | None -> [])
          @ [ ("message", `String (String.concat " " sentences)) ]))

type listing = {
  attached : Yojson.Safe.t list;
  not_attached : Yojson.Safe.t list;
  turned_off : Yojson.Safe.t list;
  unreadable : Yojson.Safe.t list;
}

(* One read of the Keeper's catalog directory for every provider, as the
   fleet screen does, rather than one per declared provider. *)
let list_services ~base_path ~keeper_name ~off_rows =
  match Keeper_identity_tools.attached_provider_ids ~base_path ~keeper_name with
  | Error problem ->
    failure ~class_:Tool_result.Runtime_failure
      (Printf.sprintf "cannot list what %s has attached: %s" keeper_name problem)
  | Ok attached_ids ->
  let service (provider : Provider.t) =
    [ ("provider", `String provider.Provider.id); ("label", `String provider.Provider.label) ]
  in
  let unreadable_entry id problem =
    `Assoc [ ("provider", `String id); ("problem", `String problem) ]
  in
  let add listing = function
    | Keeper_oauth_declarations.Unreadable { id; problem } ->
      { listing with unreadable = unreadable_entry id problem :: listing.unreadable }
    | Keeper_oauth_declarations.Declared provider ->
      let id = provider.Provider.id in
      let is_attached = List.mem id attached_ids in
      if Keeper_identity_switch.is_off off_rows ~keeper_name ~provider_id:id then
        { listing with
          turned_off =
            `Assoc (service provider @ [ ("attached", `Bool is_attached) ])
            :: listing.turned_off
        }
      else if is_attached then
        { listing with attached = `Assoc (service provider) :: listing.attached }
      else { listing with not_attached = `Assoc (service provider) :: listing.not_attached }
  in
  let listing =
    List.fold_left add
      { attached = []; not_attached = []; turned_off = []; unreadable = [] }
      (Keeper_oauth_declarations.all ())
  in
  Keeper_tool_execution.success_data
    (`Assoc
       [ ("keeper", `String keeper_name)
       ; ("attached", `List (List.rev listing.attached))
       ; ("not_attached", `List (List.rev listing.not_attached))
       ; ("turned_off", `List (List.rev listing.turned_off))
       ; ("unreadable", `List (List.rev listing.unreadable))
       ; ( "message"
         , `String
             "Pass provider to get the dashboard link where a person signed in to the dashboard attaches it." )
       ])

let handle ~(config : Workspace.config) ~keeper_name ~dashboard_url ~args =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let base_path = config.Workspace.base_path in
  match request args with
  | Error message -> failure ~class_:Tool_result.Policy_rejection message
  | Ok request -> (
    match Keeper_identity_switch.disabled_rows ~base_path with
    | Error problem ->
      failure ~class_:Tool_result.Runtime_failure
        ("cannot read which services are turned off: " ^ problem)
    | Ok off_rows -> (
      match request with
      | List_services -> list_services ~base_path ~keeper_name ~off_rows
      | One_service provider_id -> (
        match Keeper_oauth_declarations.find provider_id with
        | None ->
          failure ~class_:Tool_result.Policy_rejection
            (Printf.sprintf
               "no service is declared as %S; call keeper_identity_link without provider to list them"
               provider_id)
        | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
          failure ~class_:Tool_result.Runtime_failure
            (Printf.sprintf "the declaration of %s cannot be read: %s" provider_id problem)
        | Some (Keeper_oauth_declarations.Declared provider) ->
          one_service ~base_path ~keeper_name ~dashboard_url ~off_rows provider)))
