module Accounts = Models_account_view
module Client = Runtime_setup_login_client
module Discovery = Runtime_model_discovery
module Email = Runtime_account_email
module Homes = Runtime_unused_account_homes
module Install = Runtime_official_cli_install
module New_account = Runtime_new_account
module Services = Runtime_model_services

type source =
  | Own_login of string option
  | Kept_login of string
  | Environment of string
  | Local_server of
      { address : string
      ; models : Discovery.model list
      }

type found =
  { service : Services.t
  ; source : source
  ; account : string option
  ; login : Email.t option
  ; same_login_as : string list
  }

type by =
  | Login
  | Terminal of string
  | Key
  | Address
  | Nothing

type connectable =
  { service : Runtime_service.t option
  ; label : string
  ; billing : Accounts.billing
  ; by : by
  ; installed : bool option
  ; misdirected_accounts : string list
  ; signed_in : bool option
  ; page : string option
  ; connected : int
  ; takes_another : bool
  ; suggested : Services.first_step option
  ; offers : Runtime_model_offers.service
  }

type t =
  { found : found list
  ; services : connectable list
  }

(* --- What is here already --- *)

(* The account a way in would make, and the one of the file that has it. *)
let account_of config (service : Services.t) entry =
  match New_account.of_service config service ~label:None entry with
  | Error detail ->
    Log.Runtime.warn "no account of %s to offer: %s" service.label detail;
    None
  | Ok account ->
    let known = New_account.connected_already config account in
    Some
      ( New_account.provider account
      , Option.map (fun (known : Runtime_schema.provider) -> known.id) known )
;;

let signed_in logins service source account ({ email; login; plan = _ } : Email.account) =
  let is_another other = not (Option.equal String.equal account (Some other)) in
  ( login
  , { service
    ; source
    ; account
    ; login = Some email
    ; same_login_as =
        Option.fold login ~none:[] ~some:(Accounts.signed_in_as logins) |> List.filter is_another
    } )
;;

type own_login =
  | Signed_in of (Email.login option * found)
  | Signed_out
  | Unread
      (** The client is not installed, or keeps its login where or in a shape
          masc cannot read. *)

let own_login ~is_installed config logins (service : Services.t) =
  match Client.official_client service.service with
  | Some client when is_installed client ->
    account_of config service Unstated
    |> Option.fold ~none:Unread ~some:(fun ((new_account : Runtime_schema.provider), known) ->
      let nameless variable =
        Signed_in
          ( None
          , { service
            ; source = Own_login variable
            ; account = known
            ; login = None
            ; same_login_as = []
            } )
      in
      match Accounts.logins [ new_account ] with
      | [ (_, Ok login) ] -> Signed_in (signed_in logins service (Own_login None) known login)
      | [ (_, Error Environment_credential) ] ->
        nameless
          (Runtime_claude_account.environment_credential
             (Runtime_official_account.Current new_account.account_home))
      | [ (_, Error Invalid_email) ] -> nameless None
      | [ (_, Error Not_reported) ] ->
        (match service.service with
         (* Signed in with a key: a sign-out removes the file. *)
         | Codex -> nameless None
         (* The file of the settings, which a sign-out leaves without an
            account. *)
         | Claude_code | Acp _ | Http _ -> Signed_out)
      | [ (_, Error Source_unavailable) ] when Email.has_no_login_file new_account -> Signed_out
      | [ (_, Error (Source_unavailable | Source_unrecognized)) ] | [] | _ :: _ :: _ -> Unread)
  | Some _ | None -> Unread
;;

let service_of_home : Runtime_account_home_layout.client -> Runtime_service.t = function
  | Codex_home -> Codex
  | Claude_home -> Claude_code
;;

let kept_logins ~is_installed ~base_path config logins =
  match
    Homes.list
      ~runtime_root:(Common.masc_dir_from_base_path ~base_path)
      ~declared:(Homes.declared config)
  with
  | Error detail ->
    Log.Runtime.warn "the logins kept on this computer could not be read: %s" detail;
    []
  | Ok homes ->
    List.filter_map
      (fun ({ client; account_id; home; modified = _ } : Homes.entry) ->
         let name = service_of_home client in
         match
           Services.find name, Client.official_client name, Email.read_home client ~account_home:home
         with
         | Some service, Some installer, Ok login when is_installed installer ->
           Some (signed_in logins service (Kept_login account_id) None login)
         | (Some _ | None), (Some _ | None), (Ok _ | Error _) -> None)
      homes
;;

(* Two accounts of one login share its limit, so a login no account has is
   offered once: from the client itself, or else from the folder signed in to
   last. *)
let each_login_once rows =
  let add (offered, rows) (login, (row : found)) =
    match row.account, login with
    | None, Some login ->
      if List.exists (Email.same_login login) offered
      then offered, rows
      else login :: offered, row :: rows
    | None, None | Some _, (Some _ | None) -> offered, row :: rows
  in
  let _, rows = List.fold_left add ([], []) rows in
  List.rev rows
;;

(* The accounts of the clients that run on this variable already. *)
let running_on clients variable =
  List.filter_map
    (fun ({ source; account; _ } : found) ->
       match source with
       | Own_login (Some read) when String.equal read variable -> account
       | Own_login (Some _ | None) | Kept_login _ | Environment _ | Local_server _ -> None)
    clients
;;

(* A variable two services read says nothing of which one its key is for: the
   first of the list has it. *)
let keys ~clients config services =
  let first_of_its_variable variable (service : Services.t) =
    List.find_map
      (fun (other : Services.t) ->
         match other.way with
         | Key { variable = read; _ } when String.equal read variable -> Some other.service
         | Key _ | Login | Open -> None)
      services
    |> Option.fold ~none:false ~some:(Runtime_service.equal service.service)
  in
  List.filter_map
    (fun (service : Services.t) ->
       match service.way with
       | Key { variable; _ } when first_of_its_variable variable service ->
         (match Runtime_credential_selection.resolve_explicit (Env variable) with
          | Error (_ : string) -> None
          | Ok (_ : Llm_provider.Secret.t) ->
            account_of config service (Key_variable variable)
            |> Option.map (fun ((_ : Runtime_schema.provider), account) ->
              { service
              ; source = Environment variable
              ; account
              ; login = None
              ; same_login_as = running_on clients variable
              }))
       | Key _ | Login | Open -> None)
    services
;;

let server_of account =
  match Eio_context.get_net_opt (), Discovery.connection_of_provider account with
  | Some net, Ok connection ->
    Eio.Switch.run (fun sw -> Discovery.list_models ~sw ~net connection)
    |> Result.to_option
    |> Option.map (fun models -> Local_server { address = connection.endpoint; models })
  | Some _, Error _ | None, (Ok _ | Error _) -> None
;;

let local_server config (service : Services.t) =
  match service.way with
  | Login | Key _ -> None
  | Open ->
    Option.bind (account_of config service Unstated) (fun (new_account, account) ->
      server_of new_account
      |> Option.map (fun source ->
        { service; source; account; login = None; same_login_as = [] }))
;;

(* --- What can be connected --- *)

let accounts_of (config : Runtime_schema.config) answers_for =
  List.filter
    (fun account -> answers_for (Runtime_schema.service_of_provider account))
    config.providers
;;

(* A start goes by the command of the account, which is not always the name of
   the client. *)
let with_its_program (is_here : Install.client -> command:string -> bool) client accounts =
  List.filter_map
    (fun (account : Runtime_schema.provider) ->
       match account.transport with
       | Cli command -> Some (account, is_here client ~command)
       | Http _ -> None)
    accounts
;;

let connectable
      (is_here : Install.client -> command:string -> bool)
      (config : Runtime_schema.config)
      snapshot
      (row : Services.t)
      own_login
  =
  let client = Client.official_client row.service in
  let accounts = accounts_of config (Runtime_service.equal row.service) in
  let programs =
    Option.fold
      ~none:[]
      ~some:(fun client -> with_its_program is_here client accounts)
      client
  in
  let takes_another =
    match row.way, row.service with
    (* What connects without a question connects once: the one login of an ACP
       client, the server at its usual address. *)
    | Open, _ | Login, Acp _ ->
      (match account_of config row Unstated with
       | Some (_, None) -> true
       | Some (_, Some _) | None -> false)
    | Login, (Claude_code | Codex | Http _) | Key _, _ -> true
  in
  { service = Some row.service
  ; label = row.label
  ; billing =
      (match row.way with
       | Login | Key { billing = Subscription; _ } -> Subscription
       | Key { billing = Per_use; _ } -> Api_key
       | Open -> Local)
  ; by =
      (match row.way, client with
       | Login, Some client when Option.is_none (Client.of_service row.service) ->
         Terminal (Client.terminal_command client)
       | Login, (Some _ | None) -> Login
       | Key _, (Some _ | None) -> Key
       | Open, (Some _ | None) -> Nothing)
  ; installed =
      (* A new account is called by the name of its client. *)
      Option.map
        (fun client ->
           is_here client ~command:(Install.name client)
           || ((not takes_another) && List.exists snd programs))
        client
  ; misdirected_accounts =
      List.filter_map
        (fun ((account : Runtime_schema.provider), has_its_program) ->
           if account.enabled && not has_its_program then Some account.id else None)
        programs
  ; signed_in =
      (match own_login with
       | Signed_in _ -> Some true
       | Signed_out -> Some false
       | Unread -> None)
  ; page =
      (match row.way with
       | Login -> Option.map Install.source_url client
       | Key { page; _ } -> Some page
       | Open -> None)
  ; connected = List.length accounts
  ; takes_another
  ; suggested = row.first_step
  ; offers = Runtime_model_offers.of_service snapshot config row.service
  }
;;

let own_server config =
  { service = None
  ; label = "A server of your own"
  ; billing = Local
  ; by = Address
  ; installed = None
  ; misdirected_accounts = []
  ; signed_in = None
  ; page = None
  ; connected =
      List.length (accounts_of config (fun service -> not (Accounts.in_catalog service)))
  ; takes_another = true
  ; suggested = None
    (* It is called like OpenAI's API, which has a field for a level, and nobody
       lists what its models take. *)
  ; offers = { models = []; unknown_model_efforts = Unsaid }
  }
;;

let load ~base_path (config : Runtime_schema.config) =
  let { Services.services; own_server = _ } = Services.shipped () in
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  let here, listed =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let is_here = Install.finder () in
      let is_installed client = is_here client ~command:(Install.name client) in
      let logins = Accounts.logins config.providers in
      let own_logins = List.map (own_login ~is_installed config logins) services in
      let clients =
        List.filter_map
          (function
            | Signed_in client -> Some client
            | Signed_out | Unread -> None)
          own_logins
      in
      ( each_login_once (clients @ kept_logins ~is_installed ~base_path config logins)
        @ keys ~clients:(List.map snd clients) config services
      , List.map2 (connectable is_here config snapshot) services own_logins ))
  in
  { found = here @ List.filter_map (local_server config) services
  ; services = listed @ [ own_server config ]
  }
;;
