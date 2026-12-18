module Provider = Keeper_oauth_provider

type request =
  | List_services
  | One_service of string

let request = function
  | `Assoc [] -> Ok List_services
  | `Assoc [ ("provider", `String provider_id) ] -> Ok (One_service provider_id)
  | _ -> Error "keeper_identity_link takes no argument, or one string provider"

(* ocaml-uri has no path-segment component: [`Path] leaves "/" alone, so
   it is added to the unsafe characters to keep a name one segment. *)
let path_segment = `Custom (`Path, "", "/")

(* The same route the dashboard's keeperToolsPath builds: the Keeper's
   config tab, its OAuth section, this provider in focus. *)
let dashboard_path ~keeper_name ~provider_id =
  "/keepers/"
  ^ Uri.pct_encode ~component:path_segment keeper_name
  ^ "/config?"
  ^ Uri.encoded_of_query [ ("section", [ "oauth" ]); ("provider", [ provider_id ]) ]

let failure ~class_ message =
  Keeper_tool_execution.failure ~class_ ~effect_disposition:Tool_result.Proven_pre_effect
    message

(* Attached as the dashboard counts it: a catalog under any account. *)
let attached ~base_path ~keeper_name (provider : Provider.t) =
  Keeper_identity_tools.attached_accounts ~base_path ~keeper_name
    ~provider_id:provider.Provider.id
  |> Result.map (fun accounts -> accounts <> [])

type sign_in =
  | Browser_login
  | No_sign_in
  | Operator_token of string
  | Gh_login of string

let sign_in_of (provider : Provider.t) =
  match provider.Provider.credential_source with
  | Provider.Oauth_exchange -> Browser_login
  | Provider.No_credential -> No_sign_in
  | Provider.Operator_bearer -> Operator_token provider.Provider.access_token_env
  | Provider.Github_cli { hostname } -> Gh_login hostname

let sign_in_fields = function
  | Browser_login -> [ ("sign_in", `String "browser_login") ]
  | No_sign_in -> [ ("sign_in", `String "none") ]
  | Operator_token env ->
    [ ("sign_in", `String "operator_token"); ("token_env", `String env) ]
  | Gh_login hostname ->
    [ ("sign_in", `String "gh_login"); ("gh_hostname", `String hostname) ]

let how_to_attach ~keeper_name = function
  | Browser_login ->
    Printf.sprintf
      "A person signed in to the dashboard opens the link and chooses connect; the account their browser login finishes with attaches to %s."
      keeper_name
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
  match attached ~base_path ~keeper_name provider with
  | Error problem ->
    failure ~class_:Tool_result.Runtime_failure
      (Printf.sprintf "cannot tell whether %s holds %s: %s" keeper_name id problem)
  | Ok is_attached ->
    let turned_off = Keeper_identity_switch.is_off off_rows ~keeper_name ~provider_id:id in
    let path = dashboard_path ~keeper_name ~provider_id:id in
    let url = dashboard_url path in
    let sign_in = sign_in_of provider in
    let sentences =
      (if is_attached then
         [ Printf.sprintf "%s is attached; the same page reconnects or detaches it." label ]
       else [])
      @ (if turned_off then
           [ Printf.sprintf
               "An operator turned %s off for %s, so its tools stay hidden until it is turned on again on the same page."
               label keeper_name ]
         else [])
      @ [ how_to_attach ~keeper_name sign_in ]
      @
      match url with
      | Some _ -> []
      | None ->
        [ "This server has no public base URL, so give the path to open on the person's dashboard." ]
    in
    Keeper_tool_execution.success_data
      (`Assoc
         ([ ("keeper", `String keeper_name)
          ; ("provider", `String id)
          ; ("label", `String label)
          ; ("attached", `Bool is_attached)
          ; ("turned_off", `Bool turned_off)
          ]
          @ sign_in_fields sign_in
          @ [ ("dashboard_path", `String path) ]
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
