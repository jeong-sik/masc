(** See keeper_identity_tools.mli. *)

module Provider = Keeper_oauth_provider

type catalog = {
  provider_id : string;
  provider_label : string;
  discovered_at : float;
  tools : Mcp_client.tool list;
}

open Result.Syntax

type transports = {
  mcp_post : Mcp_client.post;
  endpoint_post : Keeper_github_login_lane.endpoint -> Mcp_client.post;
  token_post : Keeper_oauth_post.t;
  discover : mcp_url:string -> (Keeper_oauth_discovery.t, Keeper_oauth_discovery.error) result;
}

(* The production transports, every request bounded on [clock]. Each
   request of the MCP session runs under the keeper's no-progress threshold
   ([Keeper_runtime_resolved.provider_call_deadline_sec]): a tools/call is
   work the model is waiting on, and the attempt watchdog does not watch a
   tool in flight, so this deadline is the only liveness the call has. The
   catalog enumeration and tool request share one monotonic deadline. A
   server cannot renew the window by returning another catalog page, and
   an explicit continuation retains the initial operation's deadline. The
   OAuth hops a renewal makes -- discovery and the token endpoint -- are
   short JSON round trips bounded by [keeper_oauth.request_timeout_sec]
   and identified by [keeper_oauth.user_agent_product] from runtime.toml. *)
let http_transports ~clock =
  let rest_timeout_sec = Env_config_runtime.Keeper_oauth.request_timeout_sec.read () in
  let oauth_user_agent =
    Env_config_runtime.Keeper_oauth.user_agent_product.read () ^ "/" ^ Build_version.current
  in
  let deadline_s = Keeper_runtime_resolved.provider_call_deadline_sec () in
  { mcp_post = Mcp_client.http_post ~clock ~deadline_s;
    endpoint_post =
      (fun endpoint -> Keeper_github_login_lane.endpoint_post endpoint ~deadline_s);
    token_post =
      Keeper_oauth_post.over_http ~user_agent:oauth_user_agent ~clock
        ~timeout_sec:rest_timeout_sec ();
    discover =
      (fun ~mcp_url ->
        Keeper_oauth_discovery.discover
          ~get:
            (Keeper_oauth_discovery.http_get ~user_agent:oauth_user_agent ~clock
               ~timeout_sec:rest_timeout_sec ())
          ~ask:
            (Keeper_oauth_discovery.http_ask ~user_agent:oauth_user_agent ~clock
               ~timeout_sec:rest_timeout_sec ())
          ~mcp_url ());
  }

let identity_dirname = Keeper_shared_login.identity_dirname
let identity_dir = Keeper_shared_login.identity_dir

let provider_file_suffix = Keeper_login_files.provider_file_suffix
let keeper_dir = Keeper_login_files.keeper_dir
let keeper_file = Keeper_login_files.keeper_file
let clients_dir = Keeper_login_files.clients_dir
let client_binding_path = Keeper_login_files.client_binding_path
let catalogs_dirname = "catalogs"

let catalogs_dir ~base_path ~keeper_name =
  keeper_dir ~base_path ~keeper_name ~under:catalogs_dirname
;;

let catalog_path ~base_path ~keeper_name ~provider_id ~account =
  keeper_file ~base_path ~keeper_name ~provider_id ~account ~under:catalogs_dirname
;;

(* The default account's catalog sits in the Keeper's directory and every
   other account's in a subdirectory named for it. *)
let accounts_in ~dir ~provider_id =
  Keeper_oauth_account.filed ~dir ~file:(provider_id ^ provider_file_suffix)
;;

let attached_accounts ~base_path ~keeper_name ~provider_id =
  accounts_in ~dir:(keeper_dir ~base_path ~keeper_name ~under:catalogs_dirname) ~provider_id
;;

(* One directory read per Keeper, and one per account folder in it. A fleet
   screen asks this of every Keeper it lists, and asking [load] of every
   declared provider instead would be a failed open per (Keeper, provider)
   pair. An entry named like an account that is not a folder is not one masc
   wrote, as in [accounts_in]. *)
let provider_ids_in dir =
  let provider_ids entries =
    List.filter_map
      (fun entry ->
        if Filename.check_suffix entry provider_file_suffix
        then Some (Filename.chop_suffix entry provider_file_suffix)
        else None)
      entries
  in
  let* entries = Keeper_oauth_account.entries dir in
  let* in_account_folders =
    List.fold_left
      (fun found entry ->
        let* found = found in
        match Keeper_oauth_account.of_string entry with
        | Error _ -> Ok found
        | Ok account when Keeper_oauth_account.is_default account -> Ok found
        | Ok _ ->
          let folder = Filename.concat dir entry in
          (match Unix.stat folder with
           | { Unix.st_kind = Unix.S_DIR; _ } ->
             Result.map (fun inner -> provider_ids inner @ found) (Keeper_oauth_account.entries folder)
           | { Unix.st_kind =
                 ( Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
                 | Unix.S_SOCK )
             ; _
             } -> Ok found
           (* Removed between the listing and this look. *)
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok found
           | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)))
      (Ok []) entries
  in
  Ok (List.sort_uniq String.compare (provider_ids entries @ in_account_folders))
;;

let attached_provider_ids ~base_path ~keeper_name =
  provider_ids_in (catalogs_dir ~base_path ~keeper_name)
;;

module Holders = Map.Make (String)

(* Which Keepers have a catalog for this provider.

   Read off the catalogs directory rather than the roster, because a catalog
   is what "attached" means here: a Keeper with a name and no catalog has
   nothing to report, and one whose name left the roster still has whatever
   it was given. The names are the directories masc wrote, which is the
   keeper name put through [Workspace_utils.safe_filename]. *)
let keepers_with ~base_path ~excluding =
  let root = Filename.concat (identity_dir ~base_path) catalogs_dirname in
  let excluded = Workspace_utils.safe_filename excluding in
  let add ((holders, incomplete) as acc) keeper =
    if String.equal keeper excluded then acc
    else
      let dir = Filename.concat root keeper in
      match provider_ids_in dir with
      | Ok ids ->
        let record by_id id =
          Holders.update id (function None -> Some [keeper] | Some names -> Some (keeper :: names)) by_id
        in
        List.fold_left record holders ids, incomplete
      | Error _ -> holders, (keeper, dir) :: incomplete
  in
  let holders, incomplete =
    match Sys.readdir root with
    | exception Sys_error _ -> Holders.empty, []
    | entries -> Array.fold_left add (Holders.empty, []) entries
  in
  fun ~provider_id ->
    let known = Option.value (Holders.find_opt provider_id holders) ~default:[] in
    (* An unlistable account folder need not hide a different account.
       Keep the individual presence check for these directories only. *)
    List.fold_left
      (fun names (keeper, dir) ->
        match accounts_in ~dir ~provider_id with
        | Ok (_ :: _) -> keeper :: names
        | Ok [] | Error _ -> names)
      known incomplete
    |> List.sort String.compare
;;

let tool_to_json (tool : Mcp_client.tool) =
  `Assoc
    ([ "name", `String tool.Mcp_client.name
     ; "description", `String tool.Mcp_client.description
     ; "input_schema", tool.Mcp_client.input_schema
     ]
     @ Mcp_output_contract.fields tool.output
     @
     (* Written only when the server said something. An absent key and a
        [false] are different facts and the approval policy treats them the
        same way for now, but flattening them here would lose the
        difference for good. *)
     match tool.Mcp_client.read_only with
     | Some value -> [ "read_only", `Bool value ]
     | None -> [])
;;

let tool_of_json json =
  let member key =
    match json with
    | `Assoc pairs -> List.assoc_opt key pairs
    | _ -> None
  in
  match member "name", member "description", member "input_schema" with
  | Some (`String name), Some (`String description), Some input_schema ->
    let read_only =
      match member "read_only" with
      | Some (`Bool value) -> Some value
      | Some _ | None -> None
    in
    Mcp_output_contract.of_tool json
    |> Result.to_option
    |> Option.map (fun output -> { Mcp_client.name; description; input_schema; output; read_only })
  | _ -> None
;;

let catalog_to_json catalog =
  `Assoc
    [ "provider_id", `String catalog.provider_id
    ; "provider_label", `String catalog.provider_label
    ; "discovered_at", `Float catalog.discovered_at
    ; "tools", `List (List.map tool_to_json catalog.tools)
    ]
;;

let catalog_of_json json =
  let member key =
    match json with
    | `Assoc pairs -> List.assoc_opt key pairs
    | _ -> None
  in
  match member "provider_id", member "provider_label", member "tools" with
  | Some (`String provider_id), Some (`String provider_label), Some (`List rows) ->
    let discovered_at =
      match member "discovered_at" with
      | Some (`Float value) -> value
      | Some (`Int value) -> float_of_int value
      | Some _ | None -> 0.0
    in
    (* A row this build cannot read is a written catalog disagreeing with the
       code that reads it, which is worth saying rather than quietly
       offering a shorter list. *)
    let tools = List.map tool_of_json rows in
    if List.exists Option.is_none tools
    then Error "the written catalog carries a tool this build cannot read"
    else
      let tools = List.filter_map Fun.id tools in
      let names = List.map (fun (tool : Mcp_client.tool) -> tool.name) tools in
      if List.length names <> List.length (List.sort_uniq String.compare names)
      then Error "the written catalog contains ambiguous tool names"
      else Ok { provider_id; provider_label; discovered_at; tools }
  | _ -> Error "the written catalog is missing provider_id, provider_label or tools"
;;

let load ~base_path ~keeper_name ~provider_id ~account =
  let path = catalog_path ~base_path ~keeper_name ~provider_id ~account in
  match In_channel.with_open_bin path In_channel.input_all with
  | contents ->
    (match Yojson.Safe.from_string contents with
     | json ->
       let* catalog = catalog_of_json json in
       if String.equal catalog.provider_id provider_id then Ok (Some catalog)
       else Error "the written catalog belongs to a different service"
     | exception Yojson.Json_error detail -> Error detail)
  | exception Sys_error message ->
    (match Keeper_oauth_account.presence path with
     | Ok false -> Ok None
     | Ok true -> Error message
     | Error problem -> Error problem)
;;

let forget_catalog_file ~base_path ~keeper_name ~provider_id ~account =
  let path = catalog_path ~base_path ~keeper_name ~provider_id ~account in
  match Unix.unlink path with
  | () -> Ok true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (reason, _, _) -> Error (Unix.error_message reason)
;;

let write_json_snapshot ~(path : string) (json : Yojson.Safe.t) :
  (unit, string) result =
  Keeper_oauth_client_store.write_whole path (Yojson.Safe.to_string json)
;;

let save_catalog_file ~base_path ~keeper_name ~account catalog =
  let path =
    catalog_path ~base_path ~keeper_name ~provider_id:catalog.provider_id ~account
  in
  write_json_snapshot ~path (catalog_to_json catalog)
;;

let save ~publication catalog =
  let scope = Keeper_oauth_pending.catalog_scope publication in
  if not (String.equal scope.provider_id catalog.provider_id) then
    Keeper_oauth_pending.Publication_failed "catalog provider does not match its publication scope"
  else
    Keeper_oauth_pending.publish_catalog publication ~write:(fun () ->
      save_catalog_file ~base_path:scope.base_path ~keeper_name:scope.keeper
        ~account:scope.account catalog)
;;

type local_detachment = {
  refresh_token : string option;
  client : (Keeper_oauth_client_store.binding option, string) result;
  client_issuer : string option;
  tools_removed : bool;
  left_a_shared_login : bool;
}

type detachment_error =
  | Detach_refused of string
  | Detach_unconfirmed of string

let detach_local ~base_path ~keeper_name ~(provider : Provider.t) ~account ~revoke =
  let provider_id = provider.id in
  let take_off ~left_a_shared_login () =
    let* refresh_token =
      Keeper_secret_projection.read_file_entry ~base_path ~keeper_name
        ~scope:Keeper_secret_projection.Keeper_secret
        ~container_path:(Provider.places provider ~account).Provider.refresh_file
    in
    let client, client_issuer =
      match
        Keeper_oauth_client_store.load_binding_record
          ~path:(client_binding_path ~base_path ~keeper_name ~provider_id ~account)
      with
      | Ok (Some stored) ->
        Ok (Some stored.Keeper_oauth_client_store.binding),
        stored.Keeper_oauth_client_store.issuer
      | Ok None -> Ok None, None
      | Error problem -> Error problem, None
    in
    let* () =
      if left_a_shared_login
      then Keeper_shared_login.end_move ~base_path ~provider_id ~account
      else Ok ()
    in
    let* () =
      List.fold_left
        (fun done_so_far step ->
          let* () = done_so_far in
          Keeper_login_files.perform ~base_path ~provider ~account
            ~write_login:(fun () -> Error "leaving a login writes none") step)
        (Ok ())
        (Login_sharing_laws.leave_steps keeper_name)
    in
    let+ tools_removed = forget_catalog_file ~base_path ~keeper_name ~provider_id ~account in
    { refresh_token; client; client_issuer; tools_removed; left_a_shared_login }
  in
  Keeper_oauth_pending.change (Keeper_oauth_pending.for_base_path base_path) ~provider_id ~account
    ~decide:(fun ~renewing:_ ->
      let* shared =
        Keeper_shared_login.used_by ~base_path ~keeper:keeper_name ~provider_id ~account
      in
      match Login_sharing_laws.to_take_off revoke shared with
      | Login_sharing_laws.Others_use_it ->
        Error
          "this is a shared login, and taking one keeper off it does not revoke it; delete the \
           shared login to revoke it"
      | Login_sharing_laws.Only_here | Login_sharing_laws.Ask_the_service ->
        Ok
          { Keeper_oauth_pending.taken_off = [ keeper_name ]
          ; joining = []
          ; write = take_off ~left_a_shared_login:shared
          ; shared_login = Keeper_oauth_pending.Left_alone
          })
  |> Result.map_error (fun message -> Detach_refused message)
  |> Result.map (Result.map_error (fun message -> Detach_unconfirmed message))
  |> Result.join
;;

let account_of attachment = (Keeper_oauth_pending.attachment_scope attachment).account

let attachment_matches attachment ~base_path ~keeper_name ~(provider : Provider.t) =
  let scope = Keeper_oauth_pending.attachment_scope attachment in
  String.equal scope.base_path base_path && String.equal scope.keeper keeper_name
  && String.equal scope.provider_id provider.id
;;

let superseded_operation =
  "this identity operation was superseded by disconnect or a newer publication"
;;

(* Where the credential a session presented lives. A refused one is renewed
   on that machine, so a refusal names it. *)
type credential_place =
  | This_host
  | Keeper_endpoint

(* What a session presents to the provider: a bearer this host sends, the
   GitHub login on a Remote_ssh Keeper's endpoint, which only a request sent
   from that endpoint can carry, or nothing, for a server that asks for no
   credential. *)
type presented =
  | Bearer of string
  | Endpoint of Keeper_github_login_lane.endpoint
  | Anonymous

(* One place decides where a provider's credential comes from. The two call
   paths below -- cataloguing tools and running one -- would otherwise each
   carry the decision, and the day a third source appears they drift. *)
let presented_for ~(config : Workspace.config) ~keeper_name ~(provider : Provider.t) ~attachment =
  match provider.Provider.credential_source with
  | Provider.Oauth_exchange ->
    Keeper_login_files.access_token ~provider attachment
    |> Result.map (fun token -> Bearer token)
  | Provider.Github_cli { hostname } ->
    (match Keeper_github_login_lane.credential ~config ~keeper_name ~hostname with
     | Ok (Keeper_github_login_lane.Host_token token) -> Ok (Bearer token)
     | Ok (Keeper_github_login_lane.Endpoint_login endpoint) -> Ok (Endpoint endpoint)
     | Error error -> Error (Keeper_github_login_lane.credential_error_to_string error))
  | Provider.No_credential -> Ok Anonymous
  | Provider.Operator_bearer ->
    let name = (Provider.places provider ~account:(account_of attachment)).Provider.token_env in
    Keeper_login_files.own_env_value ~base_path:config.Workspace.base_path ~keeper_name ~name
    |> Result.map (fun token -> Bearer token)
    |> Result.map_error (fun problem ->
         Printf.sprintf
           "%s takes a token the operator files: put it in this Keeper's secrets as env %s (%s)"
           provider.Provider.label name problem)
;;

(* Recheck both the publication token and the credential itself. A host
   GitHub login can change outside the OAuth publication registry. *)
let current_host_bearer ~config ~keeper_name ~provider ~attachment ~token =
  let expected = Agent_core_sha256.hex token in
  fun () ->
    Keeper_oauth_pending.attachment_current attachment
    && (match presented_for ~config ~keeper_name ~provider ~attachment with
        | Ok (Bearer token) -> Eqaf.equal expected (Agent_core_sha256.hex token)
        | Ok (Endpoint _ | Anonymous) | Error _ -> false)
    && Keeper_oauth_pending.attachment_current attachment

(* A question to the operator can outlast a renewal, by this Keeper or by
   another one that shares the login. The session goes on with the token it
   has. What must not change under it is the login: that may be another user. *)
let same_host_login ~config ~keeper_name ~provider ~attachment ~token =
  let same_bearer = current_host_bearer ~config ~keeper_name ~provider ~attachment ~token in
  fun () -> same_bearer () || Option.is_some (Keeper_oauth_pending.renewed_since attachment)

let stored_expires_at ~(provider : Provider.t) ~attachment =
  match provider.credential_source with
  | Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer -> None
  | Provider.Oauth_exchange -> Keeper_login_files.expires_at ~provider attachment
;;

(* A read-only observation has no authority to rotate a token. *)
let observation_expiry ~provider ~attachment ~now =
  let expires_at = stored_expires_at ~provider ~attachment in
  fun () -> Option.fold ~none:true ~some:(fun expiry -> now () < expiry) expires_at
;;

let credential_place_of = function
  | Bearer _ | Anonymous -> This_host
  | Endpoint _ -> Keeper_endpoint
;;

(* The session and the post every later request of it goes through: a
   session the endpoint opened has to keep sending from the endpoint. *)
let mcp_client_identity () =
  let module Cfg = Env_config_runtime.Mcp_client_config in
  ( Cfg.client_name.read ()
  , Cfg.client_title.read ()
  , Cfg.user_agent_product.read () ^ "/" ^ Build_version.current )
;;

let connect_presented ~transports ~(provider : Provider.t) presented =
  let url = provider.Provider.mcp_url in
  let client_name, client_title, user_agent = mcp_client_identity () in
  match presented with
  | Bearer access_token ->
    let post = transports.mcp_post in
    Mcp_client.connect ~client_name ~client_title ~user_agent ~post ~url ~access_token ()
    |> Result.map (fun client -> client, post)
  | Endpoint endpoint ->
    let post = transports.endpoint_post endpoint in
    Mcp_client.connect_authorized_by_transport ~client_name ~client_title ~user_agent ~post ~url ()
    |> Result.map (fun client -> client, post)
  | Anonymous ->
    let post = transports.mcp_post in
    Mcp_client.connect_anonymous ~client_name ~client_title ~user_agent ~post ~url ()
    |> Result.map (fun client -> client, post)
;;

let remote_catalog ~transports ~provider presented =
  let* client, post = connect_presented ~transports ~provider presented in
  let+ listing = Mcp_client.list_tools ~post client in
  Mcp_client.negotiated_protocol_version client, listing
;;

let anonymous_catalog ~transports ~provider = remote_catalog ~transports ~provider Anonymous

(* Said when a list is received. The saved list, which every turn reads, holds
   only the tools masc can use. *)
let log_refused ~keeper_name ~(provider : Provider.t) = function
  | [] -> ()
  | _ :: _ as refused ->
    let said (name, reason) =
      match name with
      | Some name -> Printf.sprintf "%s: %s" name reason
      | None -> reason
    in
    Log.Keeper.emit Log.Warn ~keeper_name ~category:Log.Tool
      ~details:
        (`Assoc
           [ "error_kind", `String "keeper_identity_tools_refused"
           ; "provider", `String provider.id
           ; ( "refused"
             , `List
                 (List.map
                    (fun (name, reason) ->
                       `Assoc
                         [ "tool", Json_encode.string_opt name; "reason", `String reason ])
                    refused) )
           ])
      (Printf.sprintf "%s lists tools masc cannot use: %s" provider.label
         (String.concat "; " (List.map said refused)))
;;

let guard_transports (transports : transports) ~permit =
  let guard (post : Mcp_client.post) =
    { post with send = (fun ~deadline ~url ~headers ~body ->
        if permit () then post.send ~deadline ~url ~headers ~body
        else Error (Mcp_client.Unsent superseded_operation)) }
  in
  { transports with mcp_post = guard transports.mcp_post;
    endpoint_post = (fun endpoint -> guard (transports.endpoint_post endpoint)) }
;;

(* An observation in a browser is not a credential. Bind the account to
   the bearer used for this listing, or name it to gh on the endpoint.
   The request never selects a GitHub host or supplies a token. *)
let bind_github_account ~config ~keeper_name ~(provider : Provider.t) ~attachment
    ~(expected : Keeper_github_login_lane.account) presented =
  let changed = Error "The checked GitHub account changed or could not be verified." in
  match provider.credential_source with
  | Provider.Github_cli { hostname } when String.equal hostname expected.host ->
    (match presented with
     | Anonymous -> changed
     | Bearer token ->
       let current = current_host_bearer ~config ~keeper_name ~provider ~attachment ~token in
       if current () && Keeper_github_identity.confirms_host_token
            ~config ~keeper_name ~hostname ~login:expected.login ~token && current ()
       then Ok (presented, current)
       else changed
     | Endpoint endpoint ->
       match Keeper_github_login_lane.bind_endpoint_login ~config ~expected endpoint with
       | None -> changed
       | Some (bound, same_login) ->
         let current () =
           Keeper_oauth_pending.attachment_current attachment && same_login ()
           && Keeper_oauth_pending.attachment_current attachment
         in
         Ok (Endpoint bound, current))
  | Provider.Github_cli _ | Oauth_exchange | Operator_bearer | No_credential -> changed
;;

let refresh ?github_account ~attachment ~transports ~(config : Workspace.config) ~keeper_name
      ~(provider : Provider.t) ~now () =
  let base_path = config.Workspace.base_path in
  let* publication =
    if not (attachment_matches attachment ~base_path ~keeper_name ~provider) then
      Error "attachment does not match this workspace, Keeper and provider"
    else
      match Keeper_oauth_pending.begin_catalog attachment with
      | None -> Error superseded_operation
      | Some publication -> Ok publication
  in
  let* presented = presented_for ~config ~keeper_name ~provider ~attachment in
  let* presented, transports, current =
    match github_account with
    | None -> Ok (presented, transports, fun () -> true)
    | Some expected ->
      let+ bound, current =
        bind_github_account ~config ~keeper_name ~provider ~attachment ~expected presented
      in
      bound, guard_transports transports ~permit:current, current
  in
  let* _, { Mcp_client.usable = tools; refused } =
    Result.map_error Mcp_client.error_to_string (remote_catalog ~transports ~provider presented)
  in
  log_refused ~keeper_name ~provider refused;
  let catalog =
    { provider_id = provider.Provider.id
    ; provider_label = provider.Provider.label
    ; discovered_at = now
    ; tools
    }
  in
  if not (current ()) then Error superseded_operation
  else match save ~publication catalog with
  | Keeper_oauth_pending.Published () -> Ok catalog
  | Keeper_oauth_pending.Publication_superseded -> Error superseded_operation
  | Keeper_oauth_pending.Publication_failed detail -> Error detail
;;

type catalog_check_error =
  | Check_changed
  | Check_disabled
  | Check_unattached
  | Check_storage
  | Check_credential
  | Check_expired
  | Check_protocol of Mcp_client.error

type catalog_check = {
  protocol : string;
  stored : int;
  live : int;
  added : int;
  removed : int;
}

module Tool_names = Set.Make (String)

let check_catalog ~attachment ~transports ~(config : Workspace.config) ~(provider : Provider.t)
    ~admitted ~now () =
  let base_path = config.base_path in
  let scope = Keeper_oauth_pending.attachment_scope attachment in
  let keeper_name = scope.keeper and account = scope.account and provider_id = provider.id in
  let enabled () =
    if not (Keeper_oauth_pending.attachment_current attachment && admitted ()) then Error Check_changed
    else match Keeper_identity_switch.is_disabled ~base_path ~keeper_name ~provider_id with
      | Ok false -> Ok ()
      | Ok true -> Error Check_disabled
      | Error _ -> Error Check_storage in
  let* () =
    if attachment_matches attachment ~base_path ~keeper_name ~provider
       && Result.is_ok (Provider.accepts_account provider account)
    then enabled () else Error Check_changed in
  let* saved =
    match load ~base_path ~keeper_name ~provider_id ~account with
    | Ok (Some catalog) when String.equal catalog.provider_id provider_id
        && Float.is_finite catalog.discovered_at && catalog.discovered_at > 0. -> Ok catalog
    | Ok None -> Error Check_unattached
    | Ok (Some _) | Error _ -> Error Check_storage in
  (* Use the credential already held. Never begin a publication, renew a
     credential, replace the saved catalog, or invoke a tool. Recheck the
     grant before each handshake request and each page of tools/list. *)
  let* presented =
    presented_for ~config ~keeper_name ~provider ~attachment |> Result.map_error (fun _ -> Check_credential) in
  let unexpired = observation_expiry ~provider ~attachment ~now in
  let* still_presented =
    match presented with
    | Bearer token -> Ok (current_host_bearer ~config ~keeper_name ~provider ~attachment ~token)
    (* Nothing was presented, so nothing can have changed under the check;
       [enabled] already rechecks the attachment itself. *)
    | Anonymous -> Ok (fun () -> true)
    | Endpoint endpoint ->
        let* () = enabled () in
        match Keeper_github_login_lane.watch_endpoint_login ~config endpoint with
        | None -> Error Check_credential
        | Some same_login -> Ok same_login in
  let current () =
    let* () = enabled () in
    let* () = if still_presented () then enabled () else Error Check_changed in
    if unexpired () then Ok () else Error Check_expired in
  let interrupted = ref None in
  let bounded = guard_transports transports ~permit:(fun () ->
    match current () with
    | Error issue -> interrupted := Some issue; false
    | Ok () -> true) in
  let answer = remote_catalog ~transports:bounded ~provider presented in
  let* protocol, { Mcp_client.usable = tools; refused = _ } = match !interrupted, answer with
    | Some problem, _ -> Error problem
    | None, Error e -> let* () = current () in Error (Check_protocol e)
    | None, Ok result -> Ok result in
  let names items = List.map (fun (tool : Mcp_client.tool) -> tool.name) items |> Tool_names.of_list in
  let local = names saved.tools and remote = names tools in
  let count = Tool_names.cardinal in
  let* () = current () in
  let* () = match load ~base_path ~keeper_name ~provider_id ~account with
    | Ok (Some latest) when String.equal latest.provider_id provider_id
        && latest.discovered_at = saved.discovered_at && Tool_names.equal (names latest.tools) local -> Ok ()
    | Ok (Some _ | None) | Error _ -> Error Check_changed in
  Ok { protocol; stored = count local; live = count remote;
       added = count (Tool_names.diff remote local); removed = count (Tool_names.diff local remote) }
;;

(* The three refusals that say the written catalog may be behind the service.
   A turn offers tools from that catalog, so a catalog left behind repeats
   the refusal on every turn until someone attaches the Keeper again: from
   2026-10-28 one attached read tool was refused this way 27 times and did
   not succeed once.

   [Name_refused_after_send] is -32601 read through the typed sum rather
   than the bare integer. It proves only that the server rejected a
   method/name, not that the tool disappeared; a fresh catalog supplies
   that second fact. [Tool_absent_before_send] proves the live catalog
   checked before send no longer lists the requested name (e.g. a server
   major upgrade that renamed tools). [Schema_refused_before_send] proves the
   service lists the tool with an input schema or read-only hint other than
   the approved one. *)
type stale_catalog_sign =
  | Name_refused_after_send
  | Tool_absent_before_send
  | Schema_refused_before_send

let stale_catalog_sign = function
  | Mcp_client.Rpc { code; _ } ->
    (match Mcp_error_code.of_wire_code code with
     | Some Mcp_error_code.Method_not_found -> Some Name_refused_after_send
     | Some (Mcp_error_code.Parse_error) | None | Some (Mcp_error_code.Invalid_request)
     | Some (Mcp_error_code.Invalid_params) | Some (Mcp_error_code.Internal_error)
     | Some (Mcp_error_code.Auth_error) | Some (Mcp_error_code.Not_ready)
     | Some (Mcp_error_code.Provider_timeout) | Some (Mcp_error_code.Tool_dispatch_failure)
     | Some (Mcp_error_code.Backpressure_shed) | Some (Mcp_error_code.Session_evicted)
     | Some (Mcp_error_code.Insufficient_scope)
     | Some (Mcp_error_code.Header_mismatch)
     | Some (Mcp_error_code.Missing_required_client_capability)
     | Some (Mcp_error_code.Unsupported_protocol_version)
     | Some (Mcp_error_code.Quiet _) -> None)
  | Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed -> Some Schema_refused_before_send
  | Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog -> Some Tool_absent_before_send
  | Mcp_client.Before_tool_call
      ( Mcp_client.Transport _ | Mcp_client.Unsent _ | Mcp_client.Unsendable _
      | Mcp_client.Unauthorized _ | Mcp_client.Http _
      | Mcp_client.Rpc _ | Mcp_client.Malformed _ | Mcp_client.Input_required _
      | Mcp_client.Before_tool_call _ )
  | Mcp_client.Transport _ | Mcp_client.Unsent _ | Mcp_client.Unsendable _
  | Mcp_client.Unauthorized _ | Mcp_client.Http _
  | Mcp_client.Malformed _ | Mcp_client.Input_required _
  | Mcp_client.Tool_schema_changed | Mcp_client.Tool_not_in_catalog -> None
;;

let stale_catalog_sign_to_string = function
  | Name_refused_after_send -> "a method-not-found"
  | Tool_absent_before_send -> "a missing-tool refusal before send"
  | Schema_refused_before_send -> "a schema refusal before send"
;;

(* What changed between the catalog a turn was assembled from and what the
   service just listed. By name: a description edit is not drift. *)
let drift_of ~previous ~fresh =
  let names tools =
    List.map (fun (tool : Mcp_client.tool) -> tool.Mcp_client.name) tools
  in
  let previous_names = names previous and fresh_names = names fresh in
  let lost =
    List.filter (fun name -> not (List.mem name fresh_names)) previous_names
  in
  let gained =
    List.filter (fun name -> not (List.mem name previous_names)) fresh_names
  in
  (lost, gained)
;;

let catalog_contains tools name =
  List.exists
    (fun (tool : Mcp_client.tool) -> String.equal tool.Mcp_client.name name)
    tools
;;

(* A -32601 or pre-send missing-tool refusal for a name the written catalog
   never carried is the model guessing, not drift, and a listing would learn
   nothing. A schema refusal proves the service lists the tool, so any
   written catalog may be behind: one that lacks the tool is behind too. *)
let rediscovery_due sign ~previous ~remote_name =
  match sign with
  | Name_refused_after_send | Tool_absent_before_send ->
    catalog_contains previous remote_name
  | Schema_refused_before_send -> true
;;

(* List the service's tools on the same session and write them as this
   Keeper's catalog, so the next turn offers what the service offers now.
   The refused request is never sent again here. After a -32601 it was
   already sent and its effect is unknown. After a schema refusal it was
   never sent, and its arguments and approval were made against the schema
   the service no longer lists: the next turn's call is a new request that
   goes through the Gate with the current schema in its input. *)
let rediscover_catalog ~attachment ~observation ~mcp_post ~keeper_name ~(provider : Provider.t)
      ~remote_name ~sign ~(previous : catalog) client =
  let cause = stale_catalog_sign_to_string sign in
  let publication =
    match sign with
    | Tool_absent_before_send | Schema_refused_before_send ->
      Keeper_oauth_pending.begin_catalog_if_unchanged observation
    | Name_refused_after_send -> Keeper_oauth_pending.begin_catalog attachment
  in
  match publication with
  | None -> ()
  | Some publication ->
    (* Pre-send catalog refusals ([Tool_absent_before_send],
       [Schema_refused_before_send]) follow a complete [tools/list] already
       read on this session; reuse it so reconciliation neither doubles wire
       traffic nor drops the update if a second listing fails transiently.
       Post-send [-32601] always re-lists. *)
    let listed =
      match sign, Mcp_client.cached_tools client with
      | (Tool_absent_before_send | Schema_refused_before_send), Some listing -> Ok listing
      | Name_refused_after_send, (Some _ | None)
      | (Tool_absent_before_send | Schema_refused_before_send), None ->
        Mcp_client.list_tools ~post:mcp_post client
    in
    (match listed with
     | Error rediscovery_error ->
       Log.Keeper.emit Log.Warn ~keeper_name
         (Printf.sprintf
            "keeper_identity_tools: %s catalog rediscovery after %s for %s \
             failed: %s"
            provider.Provider.id cause remote_name
            (Mcp_client.error_to_string rediscovery_error))
     | Ok { Mcp_client.usable = tools; refused } ->
       log_refused ~keeper_name ~provider refused;
       let fresh =
         { provider_id = provider.Provider.id
         ; provider_label = provider.Provider.label
         ; discovered_at = Time_compat.now ()
         ; tools
         }
       in
       let lost, gained = drift_of ~previous:previous.tools ~fresh:tools in
       (* emit, not info: a computed string goes through
          [LOGGER.emit]; the format-taking [info] is for literals. *)
       Log.Keeper.emit Log.Info ~keeper_name
         (Printf.sprintf
            "keeper_identity_tools: %s catalog rediscovered after %s for %s \
             — %d tools before, %d after (lost %d, gained %d), catalog time \
             %.0f"
            provider.Provider.id cause remote_name
            (List.length previous.tools) (List.length tools)
            (List.length lost) (List.length gained) fresh.discovered_at);
       (match save ~publication fresh with
        | Keeper_oauth_pending.Published ()
        | Keeper_oauth_pending.Publication_superseded -> ()
        | Keeper_oauth_pending.Publication_failed problem ->
          Log.Keeper.emit Log.Warn ~keeper_name
            (Printf.sprintf
               "keeper_identity_tools: rediscovered %s catalog could not be \
                saved: %s"
               provider.Provider.id problem)))
;;

type account_choice =
  | Only of Keeper_oauth_account.t
  | Named_by_call of Keeper_oauth_account.t * Keeper_oauth_account.t list

(* The argument a {!Named_by_call} call takes and masc removes before the
   call is approved or sent. *)
let account_parameter = "account"

let choice_accounts = function
  | Only account -> [ account ]
  | Named_by_call (first, rest) -> first :: rest
;;

(* Which account a call names in its [account] argument. A call offered with
   several accounts takes the one it names, and names it even when one of
   them is left. A call with one account takes no such argument, but a model
   that saw several in an earlier turn may still send one: naming the one
   account is accepted, and naming another is refused rather than sent as
   this one. *)
let account_named_by (choice : account_choice) name =
  let accounts = choice_accounts choice in
  let names = String.concat ", " (List.map Keeper_oauth_account.to_string accounts) in
  let named name =
    match
      List.find_opt
        (fun account -> String.equal (Keeper_oauth_account.to_string account) name)
        accounts
    with
    | Some account -> Ok account
    | None ->
      Error
        (Printf.sprintf "%s %S is not one this tool can use; name one of: %s" account_parameter name
           names)
  in
  match choice, name with
  | Only account, None -> Ok account
  | Only _, Some name | Named_by_call _, Some name -> named name
  | Named_by_call _, None ->
    Error (Printf.sprintf "%s is required; name one of: %s" account_parameter names)
;;

type offered_tool = {
  schema : Agent_core.Types.tool_schema;
  remote_input_schema : Yojson.Safe.t;
  read_only : bool option;
  provider : Provider.t;
  remote_name : string;
  account_choice : account_choice;
}

type offering = {
  offered : offered_tool list;
  unusable : (string * string) list;
}

let model_tool_name ~(provider : Provider.t) ~remote_name =
  Printf.sprintf "%s_%s" provider.Provider.id remote_name
;;

type call_phase =
  | Session_open
  | Tool_call

(* The declaration snapshot is ordered and versioned. Only its fingerprint
   is persisted, so neither URLs with private query values nor OAuth parameters
   are copied into approval records. Credential contents are intentionally not
   included: their account identity requires a separate provider capability. *)
let provider_authority_sha256 (provider : Provider.t) =
  let credential_source =
    match provider.Provider.credential_source with
    | Provider.Oauth_exchange -> `Assoc [ "type", `String "oauth_exchange" ]
    | Provider.Github_cli { hostname } ->
      `Assoc [ "type", `String "github_cli"; "hostname", `String hostname ]
    | Provider.No_credential -> `Assoc [ "type", `String "no_credential" ]
    | Provider.Operator_bearer -> `Assoc [ "type", `String "operator_bearer" ]
  in
  let authority = `Assoc
    [ "version", `Int 1
    ; "id", `String provider.id
    ; "mcp_url", `String provider.mcp_url
    ; "client_group", `String provider.client_group
    ; "credential_source", credential_source
    ; "access_token_env", `String provider.access_token_env
    ; "expires_at_env", `String provider.expires_at_env
    ; "refresh_token_file", `String provider.refresh_token_file
    ; "renew_before_sec", `Int provider.renew_before_sec
    ; "authorize_params", `List
        (provider.authorize_params
         |> List.sort (fun (kl, vl) (kr, vr) ->
           let c = String.compare kl kr in
           if c <> 0 then c else String.compare vl vr)
         |> List.map (fun (key, value) -> `List [ `String key; `String value ]))
    ] in
  Agent_core_sha256.(authority |> Yojson.Safe.to_string |> digest_string |> to_hex)
;;

type call_error =
  | Input_stopped of Mcp_client_input.stop
  | Precondition of string
  | Transient_precondition of string
      (* A precondition that failed for a reason a later attempt may clear --
         a network blip while renewing, a 5xx/429 from the token endpoint. Kept
         apart from [Precondition] so the model is told it can retry rather than
         that the call is permanently impossible. *)
  | Session_record_unwritten of string
  | Mcp of {
      phase : call_phase;
      error : Mcp_client.error;
      credential : credential_place;
    }

let failed ~recoverable ~error_class message =
  Error { Agent_core.Types.message; recoverable; error_class }
;;

type call_proof =
  | Effect_never_began
  | Outcome_unknown

let call_proof_of_call_error : call_error -> call_proof = function
  | Input_stopped _ -> Outcome_unknown
  | Precondition _ | Transient_precondition _ | Session_record_unwritten _ -> Effect_never_began
  (* A session that never came up carries proof the call was not sent. *)
  | Mcp { phase = Session_open; _ } -> Effect_never_began
  | Mcp { phase = Tool_call; error = Mcp_client.Before_tool_call _; _ } -> Effect_never_began
  (* The post itself says the request did not leave. *)
  | Mcp { phase = Tool_call; error = Mcp_client.Unsent _ | Mcp_client.Unsendable _; _ } ->
    Effect_never_began
  (* After send, neither a remote error code nor an HTTP status proves that
     an untrusted provider performed no effect. *)
  | Mcp
      { phase = Tool_call
      ; error =
          Mcp_client.Unauthorized _ | Mcp_client.Rpc _ | Mcp_client.Http _ | Mcp_client.Malformed _
          | Mcp_client.Transport _ | Mcp_client.Input_required _
          | Mcp_client.Tool_schema_changed | Mcp_client.Tool_not_in_catalog
      ; _
      } -> Outcome_unknown
;;

let effect_disposition_of_call_error call_error =
  match call_proof_of_call_error call_error with
  | Effect_never_began -> Tool_result.Proven_pre_effect
  | Outcome_unknown -> Tool_result.Effect_outcome_unknown
;;

let stopped_message reason =
  let detail = match reason with
    | Mcp_client_input.Expired -> "the original deadline expired while waiting for operator input"
    | Unanswered -> "the operator input request was stopped"
    | Unsupported -> "the requested input cannot be presented safely by this client"
    | Superseded -> "the original connection changed during input"
    | Schema_changed -> "the tool schema or read-only status changed while waiting for input"
    | Tool_removed -> "the tool disappeared while waiting for input"
    | Continuation_failed -> "the service did not finish the continuation" in
  detail ^ ". Do not start the operation again. Check the service's state first because it may have applied effects."
;;

let call_error_to_string = function
  | Input_stopped reason -> stopped_message reason
  | Precondition message | Transient_precondition message | Session_record_unwritten message ->
    message
  | Mcp { error; _ } -> Mcp_client.error_to_string error
;;

type call_projection =
  { tool_result : Agent_core.Types.tool_result
  ; whole_text : string
  ; model_artifact : Tool_output.artifact_ref option
  ; shared_view : Keeper_mcp_view.t option
  ; shared_images : Keeper_mcp_content.shared_image list
  }

(* The beginning of a reply that is stored instead of inlined. It reaches the
   model as a text block of its own, ahead of the marker. Every runtime sends
   content_blocks to the model, and what a person reads is `content`, which
   stays the bare marker (RFC
   docs/rfc/RFC-a-stored-service-reply-gives-its-beginning-to-the-model-as-a-block.md).
   A reader that cannot see where a 100 KB reply begins reads it page by page,
   or walks the service's tree one node at a time: on 2026-12-18 a Keeper asked
   for screenshots of a Figma page and made 83 metadata calls in one turn.
   The value equals Tool_blob_store.preview_max but is a constant of its own:
   that one is the budget of a head-and-tail preview. *)
let stored_reply_head_bytes = 4096

(* Injected transports are a test's. Production builds bounded ones from a
   clock: the one given, else the process's. [None] when the process has no
   clock: such a process cannot bound a request and makes none. *)
let clocked_transports ?transports ?clock () =
  match transports with
  | Some transports -> Some (transports, None)
  | None ->
    (match
       (match clock with
        | Some clock -> Some clock
        | None -> Eio_context.get_clock_opt ())
     with
     | Some clock -> Some (http_transports ~clock, Some clock)
     | None -> None)
;;

(* A call or a read with no clock to bound it is a precondition failure like
   a missing credential, and the model is told it is deterministic. The clock
   is returned for the operator input a call may need. *)
let resolve_transports ?transports ?clock () =
  match clocked_transports ?transports ?clock () with
  | Some (transports, clock) -> Ok (transports, clock)
  | None -> Error (Precondition "this process has no clock to bound the call with; nothing was sent")
;;

let read_transports ?transports ?clock () =
  match clocked_transports ?transports ?clock () with
  | Some (transports, _) -> Ok transports
  | None -> Error "this process has no clock to bound the read with; nothing was sent"
;;

(* Raw received data belongs to the execution trace, never the model view.
   Register each durable root immediately, including when later projection fails. *)
(* What a producer uses to describe a failure of its own kind. The stores are
   the ones the success path writes through, so a failure's words are held to
   the same inline ceiling as an answer. *)
type failure_tools =
  { failed_with :
      recoverable:bool ->
      error_class:Agent_core.Types.tool_error_class option ->
      compose:(string -> string) -> string -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result
  ; scope_failure :
      post_send:bool -> credential:credential_place -> Mcp_client.scope_challenge ->
      (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result
  ; failed :
      recoverable:bool ->
      error_class:Agent_core.Types.tool_error_class option ->
      string -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result
  }

(* The model's view of one received answer and its projection, whatever
   producer asked for it. The received bytes are stored durably before
   anything is projected; the inline ceiling, the stored artifact, the head
   block and the audience filtering are one code path for a tool call and
   for a read of a document. How a failure is described is the producer's:
   a tool call has an effect whose outcome may be unknown, a read has
   none. {!call_failure} and {!read_failure} are the two.

   [resource_source] names where a resource block of the answer comes from,
   in the words the model reads beside it. It is an attached service's
   unless a producer that carries bytes under the same shape names itself. *)
let project (type e) ?(resource_source = Keeper_mcp_content.mcp_source) ~base_path ~inline_ceiling_bytes
      ~accepts_image_input ~retain_artifacts
      ~(describe_failure : failure_tools -> e -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result)
      ~(describe_retained_failure : failure_tools -> string -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result)
      (answer : (Mcp_client.tool_result, e) result) =
  let roots = ref [] in
  let model_artifact = ref None in
  let stored_text = ref None in
  let shared_images = ref [] in
  let shared_view = ref None in
  let store ~mime bytes =
    Cancel_safe.protect
      ~on_exn:(fun exn -> Error (Printexc.to_string exn))
      (fun () ->
        let reference = Tool_blob_store.put_durable
          (Tool_blob_store.create ~base_path) ~bytes ~mime in
        let reference = Tool_output.with_preview reference "" in
        roots := reference :: !roots;
        retain_artifacts (List.rev !roots);
        Ok reference)
  in
  let store_model ~mime ~preview ~text bytes =
    Result.map (fun reference ->
      let reference = Tool_output.with_preview reference preview in
      model_artifact := Some reference;
      stored_text := Some text;
      Tool_output.encode_for_agent_core (Tool_output.Stored reference))
      (store ~mime bytes)
  in
  let fit ~compose remote =
    let whole = compose remote in
    if String.length whole <= inline_ceiling_bytes then Ok whole
    else store_model ~mime:"text/plain" ~preview:(String.trim (compose "")) ~text:whole whole
  in
  let failed_with ~recoverable ~error_class ~compose remote =
    match fit ~compose remote with
    | Ok message -> failed ~recoverable ~error_class message
    | Error detail ->
      failed ~recoverable ~error_class
        (compose (Printf.sprintf "[the service's %d-byte reply could not be stored: %s]"
          (String.length remote) detail))
  in
  (* An answer that came back and could not be kept or projected. What that
     means is the producer's: a call may have had an effect, a read has none. *)
  let scope_failure ~post_send ~credential (challenge : Mcp_client.scope_challenge) =
    let guidance =
      match credential with
      | This_host ->
        "this keeper's credential for that service lacks the required scope; attach \
         it again"
      | Keeper_endpoint ->
        "the GitHub login on this keeper's Remote_ssh endpoint lacks the required \
         scope; log in again on that endpoint"
    in
    let base =
      if post_send then
        guidance
        ^ "; the request may have reached the service, so whether it applied is \
           unknown: read the service's state before sending it again"
      else guidance
    in
    let error_class : Agent_core.Types.tool_error_class option =
      Some (if post_send then Agent_core.Types.Unknown else Agent_core.Types.Deterministic)
    in
    match challenge.Mcp_client.required_scope with
    | Some raw ->
      let scope = String.trim raw in
      if String.equal scope "" then
        failed ~recoverable:false ~error_class base
      else
        failed_with ~recoverable:false ~error_class
          ~compose:(fun detail ->
            if String.equal detail "" then base
            else Printf.sprintf "%s (required scope: %s)" base detail)
          scope
    | None ->
      failed ~recoverable:false ~error_class base
  in
  let tools = { failed_with; scope_failure; failed } in
  let received_failure detail = describe_retained_failure tools detail in
  let tool_result = match answer with
  | Ok (result : Mcp_client.tool_result) ->
    let raw = `Assoc
      ([ "content", result.content; "isError", `Bool result.is_error ]
       @ match result.structured_content with
         | None -> [] | Some value -> ["structuredContent", value]) in
    let kept_raw = store ~mime:Keeper_mcp_content.private_result_mime
      (Yojson.Safe.to_string raw) in
    (match kept_raw with
     | Error detail -> received_failure detail
     | Ok _ ->
       match Keeper_mcp_content.project ~source:resource_source result with
       | Error detail -> received_failure detail
       | Ok projection ->
           let artifact_bytes ~description ~mime bytes =
             Result.map (fun reference ->
               let text = description ^ "\n"
                 ^ Tool_output.encode_for_agent_core (Tool_output.Stored reference) in
               Llm_provider.Types.Text text, Some (text, reference))
               (store ~mime:(Keeper_mcp_content.external_blob_mime mime) bytes)
           in
           let artifact_block ~media_type source =
             let bytes = match source with
               | Llm_provider.Types.Base64 data ->
                 Result.map_error (fun (`Msg _) -> "MCP media bytes are invalid base64") (Base64.decode data)
               | Llm_provider.Types.Url _ | Llm_provider.Types.File_id _ ->
                 Error "MCP media result has no inline bytes to retain" in
             Result.bind bytes (fun bytes ->
               artifact_bytes ~description:(Printf.sprintf "%s media (%s):" resource_source media_type)
                 ~mime:media_type bytes)
           in
           let project_native block = match block with
             | Llm_provider.Types.Image {media_type; source} ->
               if accepts_image_input && not result.is_error
                  && List.mem media_type Runtime_official_client_tool.official_client_image_media_types
               then Ok (block, None)
               else artifact_block ~media_type source
             | Llm_provider.Types.Audio {media_type; source}
             | Llm_provider.Types.Document {media_type; source} -> artifact_block ~media_type source
             | Llm_provider.Types.Text _ | Llm_provider.Types.Thinking _
             | Llm_provider.Types.ReasoningDetails _ | Llm_provider.Types.RedactedThinking _
             | Llm_provider.Types.ToolUse _ | Llm_provider.Types.ToolReference _ | Llm_provider.Types.ToolResult _ -> Ok (block, None)
           in
           let project_block = function
             | Keeper_mcp_content.Native_block block -> project_native block
             | Keeper_mcp_content.Binary_resource {uri; mime_type; bytes} ->
               let mime, description = match mime_type with
                 | Some mime_type -> mime_type,
                     Printf.sprintf "%s resource %s (%s):" resource_source uri mime_type
                 | None -> "application/octet-stream",
                     Printf.sprintf "%s resource %s (MIME unspecified):" resource_source uri in
               artifact_bytes ~description ~mime bytes
           in
           let rec project_blocks kept references = function
             | [] -> Ok (List.rev kept, List.rev references)
             | block :: rest -> Result.bind (project_block block) (fun (block, reference) ->
                 project_blocks (block :: kept)
                   (match reference with None -> references | Some text -> text :: references) rest)
           in
           let blocks = Option.value projection.content_blocks ~default:[] in
           (match project_blocks [] [] blocks with
            | Error detail -> received_failure detail
            | Ok (blocks, references) ->
              let full_content = String.concat "\n" (projection.content :: List.map fst references) in
              let compose = if result.is_error then Keeper_mcp_view.warn else Fun.id in
              let rendered = match references with
                | [] -> fit ~compose full_content
                | _ :: _ ->
                  let text = compose full_content in
                  let manifest = Tool_output.artifact_manifest_to_json
                    ~content:text
                    ~structured_content:(`Assoc ["media", `List
                      (List.map (fun (_, reference) ->
                        Tool_output.normalized_artifact_ref_to_json reference) references)]) in
                  store_model ~mime:Tool_output.artifact_manifest_mime
                    ~preview:(if result.is_error then Keeper_mcp_view.failure_warning else "")
                    ~text (Yojson.Safe.to_string manifest)
              in
              (match rendered with
               | Error detail -> received_failure detail
               | Ok content ->
                 if result.is_error then (
                   (* Markers already carry a safe warning, not inline bytes.
                      The mask for an inline failure never authorizes a card. *)
                   if Option.is_none !model_artifact then
                     shared_view := Some (Keeper_mcp_view.failure_mask
                         ~content:projection.content projection.shared_view);
                   failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown) content)
                 else
                   let content_blocks =
                     match !model_artifact with
                     | None -> (match blocks with [] -> None | _ -> Some blocks)
                     | Some _ ->
                       let native = List.filter (function
                           | Llm_provider.Types.Text _ -> false
                           | Llm_provider.Types.Thinking _ | Llm_provider.Types.ReasoningDetails _
                           | Llm_provider.Types.RedactedThinking _ | Llm_provider.Types.ToolUse _
                           | Llm_provider.Types.ToolResult _ | Llm_provider.Types.ToolReference _ | Llm_provider.Types.Image _
                           | Llm_provider.Types.Audio _ | Llm_provider.Types.Document _ -> true) blocks in
                       if String.length full_content > inline_ceiling_bytes
                       then
                         Some
                           ( Llm_provider.Types.Text
                               (String_util.utf8_prefix ~max_bytes:stored_reply_head_bytes full_content)
                           :: Llm_provider.Types.Text content
                           :: native )
                       else Some (blocks @ [Llm_provider.Types.Text content])
                   in
                   shared_view := Some (match !model_artifact with
                     | None -> projection.shared_view
                     | Some _ -> Keeper_mcp_view.stored ~marker:content projection.shared_view);
                   shared_images := projection.shared_images;
                   Ok { Agent_core.Types.content; content_blocks; _meta = None })))
  | Error error -> describe_failure tools error
  in
  let whole_text =
    match !stored_text, tool_result with
    | Some text, (Ok _ | Error _) -> text
    | None, Ok output -> output.Agent_core.Types.content
    | None, Error error -> error.Agent_core.Types.message
  in
  { tool_result; whole_text; model_artifact = !model_artifact; shared_view = !shared_view; shared_images = !shared_images }
;;

(* How a failed tool call reaches the model. The proof
   {!call_proof_of_call_error} reads from the error decides whether an effect
   may have begun, so the words differ where it may have and where it did
   not. *)
let call_failure (tools : failure_tools) (call_error : call_error) = match call_error with
  | Input_stopped reason ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown) (stopped_message reason)
  | Precondition message ->
    tools.failed_with ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:Fun.id message
  | Transient_precondition message ->
    tools.failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Transient)
      ~compose:Fun.id message
  | Session_record_unwritten message ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic) message
  | Mcp { phase = Tool_call; error = Mcp_client.Unauthorized _; _ } ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
      "the service returned an authorization error after the request was sent; the effect may have occurred, so check its state before retrying"
  | Mcp { phase = Session_open; error = Mcp_client.Unauthorized _; credential }
  | Mcp
      { phase = (Session_open | Tool_call)
      ; error = Mcp_client.Before_tool_call (Mcp_client.Unauthorized _)
      ; credential
      } ->
    (* Not something the model can fix by trying again. Whoever attached
       this Keeper has to attach it again, or log in again where the login
       lives. *)
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (match credential with
       | This_host ->
         "this keeper's credential for that service is no longer accepted; attach \
          it again"
       | Keeper_endpoint ->
         "the service no longer accepts the GitHub login on this keeper's \
          Remote_ssh endpoint; log in again on that endpoint")
  | Mcp { error = Mcp_client.Http _ as error; credential; _ } as call_error ->
    (match Mcp_client.insufficient_scope_challenge error with
     | Some challenge ->
       let post_send =
         match call_proof_of_call_error call_error with
         | Effect_never_began -> false
         | Outcome_unknown -> true
       in
       tools.scope_failure ~post_send ~credential challenge
     | None ->
       let detail = Mcp_client.error_to_string error in
       (match call_proof_of_call_error call_error with
        | Effect_never_began ->
          tools.failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Deterministic)
            ~compose:Fun.id detail
        | Outcome_unknown ->
          tools.failed_with
            ~recoverable:false
            ~error_class:(Some Agent_core.Types.Unknown)
            ~compose:(fun detail ->
              Printf.sprintf
                "%s; the request may have reached the service, so whether it applied \
                 is unknown: read the service's state before sending it again"
                detail)
            detail))
  | Mcp
         { phase = (Session_open | Tool_call)
         ; error = Mcp_client.Before_tool_call (Mcp_client.Http _ as inner)
         ; credential
         } ->
    (match Mcp_client.insufficient_scope_challenge inner with
     | Some challenge -> tools.scope_failure ~post_send:false ~credential challenge
     | None ->
       tools.failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Deterministic)
         ~compose:(fun detail -> "the tool request was not sent: " ^ detail)
         (Mcp_client.error_to_string inner))
  | Mcp { error = Mcp_client.Input_required _; _ } ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
      "the service requires additional input; this operation has not completed and may already have applied effects, so check its state before starting it again"
  | Mcp { error = Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed as error; _ } ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (Mcp_client.error_to_string error
       ^ ". Refresh the service catalog and authorize a new request.")
  | Mcp { error = Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog as error; _ } ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (Mcp_client.error_to_string error
       ^ ". Refresh the service catalog and choose an available tool.")
  (* Neither left, so the effect never began. Only an [Unsent] one can work
     without someone fixing the endpoint first. Matched before the generic
     arm below, which would call both worth retrying. *)
  | Mcp
         { error =
             (Mcp_client.Unsendable _ | Mcp_client.Before_tool_call (Mcp_client.Unsendable _))
             as error
         ; _
         } ->
    tools.failed_with ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:Fun.id (Mcp_client.error_to_string error)
  | Mcp
         { error = (Mcp_client.Unsent _ | Mcp_client.Before_tool_call (Mcp_client.Unsent _)) as error
         ; _
         } ->
    tools.failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Transient)
      ~compose:Fun.id (Mcp_client.error_to_string error)
  | Mcp { error = Mcp_client.Before_tool_call error; _ } ->
    tools.failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:(fun detail -> "the tool request was not sent: " ^ detail)
      (Mcp_client.error_to_string error)
  | Mcp
         { error =
             ( Mcp_client.Transport _ | Mcp_client.Rpc _
             | Mcp_client.Malformed _ | Mcp_client.Tool_schema_changed
             | Mcp_client.Tool_not_in_catalog ) as error
         ; _
         } as call_error ->
    let detail = Mcp_client.error_to_string error in
    let error_class =
      match error with
      | Mcp_client.Transport _ | Mcp_client.Unsent _ -> Agent_core.Types.Transient
      | Mcp_client.Unsendable _ | Mcp_client.Rpc _ | Mcp_client.Http _ | Mcp_client.Malformed _
      | Mcp_client.Unauthorized _ | Mcp_client.Input_required _ | Mcp_client.Tool_schema_changed
      | Mcp_client.Tool_not_in_catalog | Mcp_client.Before_tool_call _ ->
        Agent_core.Types.Deterministic
    in
    (* A remote annotation cannot prove an uncertain effect did not happen.
       Use the same transport evidence that replay uses. *)
    (match call_proof_of_call_error call_error with
     | Effect_never_began ->
       tools.failed_with ~recoverable:true ~error_class:(Some error_class)
         ~compose:Fun.id detail
     | Outcome_unknown ->
       tools.failed_with
         ~recoverable:false
         ~error_class:(Some Agent_core.Types.Unknown)
         ~compose:(fun detail ->
           Printf.sprintf
             "%s; the request may have reached the service, so whether it applied \
              is unknown: read the service's state before sending it again"
             detail)
         detail)

(* The model's view of one call. A transport or server failure is
   recoverable only when the failure proves the effect never began
   ({!effect_disposition_of_call_error}). An unknown outcome is not
   recoverable merely because the remote tool claims to be read-only.

   Received content, structured content and error flag are stored durably
   before projection. [retain_artifacts] registers every stored root with
   the exact execution owner; raw result references never enter model text
   or metadata. Audience filtering and native media projection are shared
   with replay. Native images require [accepts_image_input] and a supported
   MIME type. Other media become individually readable durable byte artifacts,
   owned by a public manifest containing only references this producer created.
   External declarations of either internal manifest or private receipt MIME
   are stored as ordinary binary bytes; their original MIME stays in the
   description and raw receipt and grants no retention authority.
   An exact manifest marker remains in both the fallback and authoritative
   blocks, so history alone retains those children after execution logs retire.
   A tool-reported error uses byte references for all visible media because
   its error carrier has no native blocks. Original MIME values stay in the
   model-facing descriptions. Text exceeding [inline_ceiling_bytes] becomes a reference to
   only model-visible text, present in both the summary and authoritative
   blocks beside native media. Storage or projection failure after receipt
   is nonrecoverable with unknown effect, never proof that the call had no
   effect. Transport error retry safety keeps its phase-based contract. *)
let call_retained_failure (tools : failure_tools) detail =
  tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
    ("the service returned an answer, but its model projection could not be retained: "
     ^ detail ^ "; the effect is unknown, so check its state before retrying")
;;

let tool_result_of_call ~base_path ~inline_ceiling_bytes ~accepts_image_input ~retain_artifacts answer =
  project ~base_path ~inline_ceiling_bytes ~accepts_image_input ~retain_artifacts
    ~describe_failure:call_failure ~describe_retained_failure:call_retained_failure answer
;;

(* Why a read of an attached provider's documents did not answer. A read
   changes nothing on the service, so none of these carries an effect or an
   outcome to keep. *)
type read_error =
  | Read_refused of string
      (** No read was sent, and the same call will not answer until something
          outside it changes: this process has no clock to bound the request
          with, this Keeper holds no credential the service takes, or the
          service publishes no resources. Learning the last one opens a
          session, which is a request of its own. *)
  | Read_unavailable of string
      (** No read was sent, for a reason a later attempt may clear: a network
          blip, or a 5xx or 429 from the token endpoint while renewing. *)
  | Read_failed of { error : Mcp_client.error; credential : credential_place }
      (** The session did not open, the service answered and said no, or its
          answer could not be read. Which request failed is not kept: a read
          has no outcome to preserve, so one failure means the same before
          and after the request. *)

(* Whether a status says the same request may answer later. A rate limit and
   a server error do. Every other status is an answer. *)
let status_may_answer_later status = status = 429 || status >= 500

(* How a failed read reaches the model. No failure speaks of an effect or of
   a state to check: a read changes nothing on the service, so sending it
   again is always safe. [recoverable] says whether the same call can answer
   later. *)
let read_failure (tools : failure_tools) (read_error : read_error) =
  match read_error with
  | Read_refused message ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic) message
  | Read_unavailable message ->
    tools.failed ~recoverable:true ~error_class:(Some Agent_core.Types.Transient) message
  (* Not something the model can fix by trying again. Whoever attached this
     Keeper has to attach it again, or log in again where the login lives.
     The one renewal a refused credential allows was already tried. *)
  | Read_failed { error = Mcp_client.Unauthorized _; credential } ->
    tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (match credential with
       | This_host ->
         "this keeper's credential for that service is no longer accepted; attach \
          it again"
       | Keeper_endpoint ->
         "the service no longer accepts the GitHub login on this keeper's \
          Remote_ssh endpoint; log in again on that endpoint")
  | Read_failed { error = Mcp_client.Http { status; _ } as error; credential } ->
    (match Mcp_client.insufficient_scope_challenge error with
     | Some challenge -> tools.scope_failure ~post_send:false ~credential challenge
     | None ->
        (* A rate limit or a server error may answer later. A missing document
           or a refused request answers the same way again, so the model is
           not told to send it again. *)
        tools.failed_with ~recoverable:(status_may_answer_later status)
          ~error_class:
            (Some
               (if status_may_answer_later status
                then Agent_core.Types.Transient
                else Agent_core.Types.Deterministic))
          ~compose:Fun.id (Mcp_client.error_to_string error))
  | Read_failed { error = Mcp_client.Transport _ | Mcp_client.Unsent _ as error } ->
    tools.failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Transient)
      ~compose:Fun.id (Mcp_client.error_to_string error)
  | Read_failed
      { error =
          ( Mcp_client.Unsendable _ | Mcp_client.Rpc _ | Mcp_client.Input_required _
          | Mcp_client.Tool_schema_changed | Mcp_client.Tool_not_in_catalog
          | Mcp_client.Malformed _ | Mcp_client.Before_tool_call _ ) as error
      ; _
      } ->
    tools.failed_with ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:Fun.id (Mcp_client.error_to_string error)

(* The same moment for a read: the document came back and could not be kept
   or read. Nothing was changed on the service, so the words speak of no
   effect and of no state to check. *)
and read_retained_failure (tools : failure_tools) detail =
  tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
    ("the service returned a document, but it could not be kept or read: " ^ detail
     ^ "; nothing was changed on the service")
;;

(* A [resources/read] answer in the shape {!project} reads. Every item
   becomes the embedded resource block MCP defines for it, with its address,
   media type and annotations: the document is named to the model, the
   service's audience mark on it is kept ({!Keeper_mcp_content} reads it as
   it reads one on a tool answer), and a blob no runtime shows natively is
   kept as a byte artifact under its own address. The answer is not an error
   and carries no structured content. [text] is empty and the output contract
   the empty one: nothing on this path reads either. *)
let read_answer_of_contents (contents : Mcp_client_offer.contents list) : Mcp_client.tool_result =
  let mime_type = function
    | None -> []
    | Some mime_type -> [ "mimeType", `String mime_type ]
  in
  let annotations = function
    | None -> []
    | Some annotations -> [ "annotations", annotations ]
  in
  let embedded = function
    | Mcp_client_offer.Text { uri; mime_type = mime; text; annotations = marks } ->
      `Assoc ([ "uri", `String uri; "text", `String text ] @ mime_type mime @ annotations marks)
    | Mcp_client_offer.Blob { uri; mime_type = mime; base64; annotations = marks } ->
      `Assoc ([ "uri", `String uri; "blob", `String base64 ] @ mime_type mime @ annotations marks)
  in
  { Mcp_client.is_error = false
  ; text = ""
  ; contract = Mcp_output_contract.empty
  ; content = `List (List.map (fun resource -> `Assoc [ "type", `String "resource"; "resource", embedded resource ]) contents)
  ; structured_content = None
  }
;;

(* A [resources/list] answer in the same shape: one text block holding every
   address as JSON, so an address is copied exactly. *)
let read_answer_of_listing (resources : Mcp_client_offer.resource list) : Mcp_client.tool_result =
  let optional key = function None -> [] | Some value -> [ key, `String value ] in
  let row (resource : Mcp_client_offer.resource) =
    `Assoc
      ([ "uri", `String resource.uri; "name", `String resource.name ]
       @ optional "title" resource.title
       @ optional "description" resource.description
       @ optional "mimeType" resource.mime_type)
  in
  { Mcp_client.is_error = false
  ; text = ""
  ; contract = Mcp_output_contract.empty
  ; content =
      `List
        [ `Assoc
            [ "type", `String "text"
            ; "text", `String (Yojson.Safe.to_string (`List (List.map row resources)))
            ]
        ]
  ; structured_content = None
  }
;;

(* What a read asks of an attached provider. *)
type read =
  | List_documents
      (** every document address the provider publishes *)
  | Read_document of { uri : string }
      (** the document at one address, named by the provider or by one of its tools *)

(* The model's view of one read. The received answer and the document are
   kept and shown the way a tool answer is ({!tool_result_of_call}): held to
   [inline_ceiling_bytes], stored with its beginning as a block of its own
   when it is longer, filtered by audience. Only the failure differs. A read
   sends no media natively to the model: this path does not know which
   runtime the lane froze, so a document that is an image is a byte artifact
   the model reads by its address. *)
let tool_result_of_read ~base_path ~inline_ceiling_bytes ~retain_artifacts answer =
  project ~base_path ~inline_ceiling_bytes ~accepts_image_input:false ~retain_artifacts
    ~describe_retained_failure:read_retained_failure
    ~describe_failure:read_failure answer
;;

(* Exchange the refresh token for a new access token when the stored one is
   inside its declared window. Done where the token is read rather than on a
   timer: the only moment it matters is the moment before it is used, and a
   Keeper nobody is running does not need a fresh credential. *)
(* [token_post] is the OAuth token endpoint's contract, which is not the MCP
   one: a status and a body rather than a response with headers. Two wire
   contracts, two injection points, so a test can pin either without
   pretending they are the same. *)
(* A renewal that fails does not always fail the same way. A network blip or a
   5xx/429 from the token endpoint is worth retrying; a revoked refresh token or
   a missing client is not. Kept apart so the caller can tell the model which
   it is instead of reporting every renewal failure as permanent. *)
type renewal_error =
  | Renew_transient of string
  | Renew_permanent of string

type credential = {
  access_token : string;
  attachment : Keeper_oauth_pending.attachment;
}

let renewal_error_message = function
  | Renew_transient message | Renew_permanent message -> message
;;

(* The token an attachment stands for, read after the attachment was
   captured. A renewal in between replaces both, by this Keeper or by another
   one that shares the login, so the pair is checked after the read. *)
let rec stored_credential ~provider attachment =
  let* access_token =
    Result.map_error (fun message -> Renew_permanent message)
      (Keeper_login_files.access_token ~provider attachment)
  in
  if Keeper_oauth_pending.attachment_current attachment
  then Ok { access_token; attachment }
  else
    match Keeper_oauth_pending.renewed_since attachment with
    | Some renewed -> stored_credential ~provider renewed
    | None -> Error (Renew_permanent superseded_operation)
;;

(* From the moment the request is sent, the answer has to be stored: the
   service may have replaced the refresh token already, and the caller's turn
   can be cancelled at any moment. The request itself has a deadline. *)
let to_its_end f =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
  | Eio_guard.Non_eio -> f ()
;;

let send_renewal ~attachment ~token_post ~discover ~base_path ~(provider : Provider.t) ~now () =
  let login_ended message =
    Keeper_oauth_pending.note_login_ended attachment ~at:now;
    Renew_permanent
      (match Keeper_login_files.one_login_for_all ~provider attachment with
       | None -> message
       | Some shared -> message ^ ". " ^ shared)
  in
  let* refresh_token =
    match Keeper_login_files.refresh_token ~provider attachment with
    | Error message -> Error (Renew_permanent message)
    | Ok None ->
      Error (login_ended "this login has no refresh token; attach it to the provider again")
    | Ok (Some refresh_token) -> Ok refresh_token
  in
  let* discovered =
    match discover ~mcp_url:provider.Provider.mcp_url with
    | Ok discovered -> Ok discovered
    (* Could not reach the discovery hop -- the auth server may answer a moment
       later. *)
    | Error (Keeper_oauth_discovery.Transport _ as err) ->
      Error (Renew_transient (Keeper_oauth_discovery.error_to_string err))
    | Error
        (( Keeper_oauth_discovery.Bad_mcp_url
         | Keeper_oauth_discovery.Bad_authorization_server _
         | Keeper_oauth_discovery.Not_published _
         | Keeper_oauth_discovery.Rejected _
         | Keeper_oauth_discovery.Malformed _
         | Keeper_oauth_discovery.Issuer_mismatch _
         | Keeper_oauth_discovery.No_authorization_server _ ) as err) ->
      Error (Renew_permanent (Keeper_oauth_discovery.error_to_string err))
  in
  (* The client this login used. The refresh token was issued to that client
     and authorization server and no other; presenting it to a different
     issuer or client is refused (SEP-2352). *)
  let* client_id, client_secret =
    let redeem_error error =
      let message = Keeper_oauth_client_store.redeem_error_to_string error in
      if Keeper_oauth_client_store.needs_a_new_login error then login_ended message
      else Renew_permanent message
    in
    match Keeper_login_files.client ~provider attachment with
    | Error problem ->
      Error (redeem_error (Keeper_oauth_client_store.Binding_unreadable problem))
    | Ok None -> Error (redeem_error Keeper_oauth_client_store.Not_bound)
    | Ok (Some stored) ->
      Result.map_error redeem_error
        (Keeper_oauth_client_store.redeeming_client_for_issuer
           ~identity_dir:(identity_dir ~base_path)
           ~provider ~stored
           ~expected_issuer:discovered.Keeper_oauth_discovery.issuer
           ~now)
  in
  let* () =
    if Keeper_oauth_pending.attachment_current attachment then Ok ()
    else Error (Renew_permanent superseded_operation)
  in
  to_its_end @@ fun () ->
  let* tokens =
    match
      Keeper_oauth_flow.refresh ~post:token_post ~discovered ~client_id
        ?client_secret
        ~auth_method:provider.Provider.oauth.token_endpoint_auth_method
        ~refresh_token ~now ()
    with
    | Ok tokens -> Ok tokens
    | Error (Keeper_oauth_flow.Transport _ as err) ->
      Error (Renew_transient (Keeper_oauth_flow.exchange_error_to_string err))
    (* The token endpoint was reachable but answered a server-side or
       rate-limit status; the refresh itself is not refused. *)
    | Error (Keeper_oauth_flow.Provider_rejected { status; _ } as err)
      when status_may_answer_later status ->
      Error (Renew_transient (Keeper_oauth_flow.exchange_error_to_string err))
    | Error err when Keeper_oauth_flow.is_invalid_grant err ->
      Error (login_ended (Keeper_oauth_flow.exchange_error_to_string err))
    | Error
        (( Keeper_oauth_flow.Provider_rejected _
         | Keeper_oauth_flow.Malformed_response _
         | Keeper_oauth_flow.State_mismatch
         | Keeper_oauth_flow.Issuer_mismatch _
         | Keeper_oauth_flow.Missing_issuer _ ) as err) ->
      Error (Renew_permanent (Keeper_oauth_flow.exchange_error_to_string err))
  in
  match
    Keeper_oauth_pending.publish_renewal attachment ~write:(fun () ->
      Keeper_login_files.store_renewed ~provider attachment tokens)
  with
  | Keeper_oauth_pending.Published renewed when Keeper_oauth_pending.attachment_current renewed ->
    Ok { access_token = tokens.Keeper_oauth_flow.access_token; attachment = renewed }
  (* Published for the Keepers that still use the login: this one was taken
     off while the service was answering, and its call goes no further. *)
  | Keeper_oauth_pending.Published _
  | Keeper_oauth_pending.Publication_superseded -> Error (Renew_permanent superseded_operation)
  | Keeper_oauth_pending.Publication_failed message -> Error (Renew_permanent message)
;;

(* Renew now, whatever the stored expiry says. Two callers: [renew_if_needed]
   when the declared window has opened, or when the token of a login without a
   refresh token has ended, and the reactive path in [run_call] when the
   endpoint answered 401 -- the only renewal a provider that issued no expiry
   ever gets.

   One request for a login at a time, whichever Keeper asks: a rotating
   refresh token works once. The others wait for that answer, and each takes
   the new token up as its own connection. *)
let rec force_refresh ~attachment ~token_post ~discover ~base_path ~keeper_name
      ~(provider : Provider.t) ~now () =
  let* () =
    if attachment_matches attachment ~base_path ~keeper_name ~provider then Ok ()
    else Error (Renew_permanent superseded_operation)
  in
  let again () =
    force_refresh ~attachment ~token_post ~discover ~base_path ~keeper_name ~provider ~now ()
  in
  match Keeper_oauth_pending.begin_renewal attachment with
  | Keeper_oauth_pending.Not_this_login -> Error (Renew_permanent superseded_operation)
  | Keeper_oauth_pending.Already_renewed renewed -> stored_credential ~provider renewed
  | Keeper_oauth_pending.Another_is_asking answered ->
    (match Eio_guard.execution_context () with
     | Eio_guard.Non_eio ->
       Error (Renew_transient "another renewal of this login has not been answered yet")
     | Eio_guard.Eio_fiber ->
       (match Eio.Promise.await answered with
        | Keeper_oauth_pending.Renewal_stored | Keeper_oauth_pending.Renewal_abandoned -> again ()
        | Keeper_oauth_pending.Renewal_failed { may_pass = true; reason } ->
          Error (Renew_transient reason)
        | Keeper_oauth_pending.Renewal_failed { may_pass = false; reason } ->
          Error (Renew_permanent reason)))
  | Keeper_oauth_pending.Ask_the_service renewal ->
    let ended = ref Keeper_oauth_pending.Renewal_abandoned in
    Fun.protect
      ~finally:(fun () -> Keeper_oauth_pending.end_renewal renewal !ended)
      (fun () ->
        let answer = send_renewal ~attachment ~token_post ~discover ~base_path ~provider ~now () in
        let failed ~may_pass reason =
          (* A Keeper taken off while it was asking failed for itself only. The
             ones that wait are still connected and ask again. *)
          if Keeper_oauth_pending.attachment_current attachment
          then Keeper_oauth_pending.Renewal_failed { may_pass; reason }
          else Keeper_oauth_pending.Renewal_abandoned
        in
        ended :=
          (match answer with
           | Ok _ -> Keeper_oauth_pending.Renewal_stored
           | Error (Renew_transient reason) -> failed ~may_pass:true reason
           | Error (Renew_permanent reason) -> failed ~may_pass:false reason);
        answer)
;;

let renew_if_needed ~attachment ~token_post ~discover ~base_path ~keeper_name
      ~(provider : Provider.t) ~now ~access_token () =
  let superseded = Error (Renew_permanent superseded_operation) in
  let* () =
    if attachment_matches attachment ~base_path ~keeper_name ~provider then Ok () else superseded
  in
  let unchanged = { access_token; attachment } in
  let current = Keeper_oauth_pending.attachment_current attachment in
  match provider.Provider.credential_source with
  (* gh owns this credential: it minted the token, it rewrites the file it
     lives in, and masc holds no refresh token to spend. Renewing here would
     mean going to an authorization server about a grant masc never made. *)
  | Provider.Github_cli _
  (* Only a Bearer reaches here, and a no-credential provider never presents
     one; there is nothing of masc's to renew either way. *)
  | Provider.No_credential
  (* The operator's bearer carries no expiry masc can read and no refresh
     token; when it is refused, the operator replaces it. *)
  | Provider.Operator_bearer -> if current then Ok unchanged else superseded
  | Provider.Oauth_exchange ->
    let* held =
      if current then Ok unchanged
      else
        match Keeper_oauth_pending.renewed_since attachment with
        | Some renewed -> stored_credential ~provider renewed
        | None -> superseded
    in
    (match stored_expires_at ~provider ~attachment:held.attachment with
     (* No stored expiry means nothing said this token is old. Renewing on a
        guess would spend a refresh token to replace a working credential; the
        reactive path in [run_call] covers a token that turns out to be stale. *)
     | None -> Ok held
     | Some expires_at ->
       if not (Keeper_oauth_flow.needs_renewal ~provider ~expires_at ~now)
       then Ok held
       else
         (match Keeper_login_files.refresh_token ~provider held.attachment with
          (* The window is there to renew in. A login with nothing to renew it
             lasts until its token ends, and is ended by the call after that. *)
          | Ok None when now < expires_at -> Ok held
          | Ok (None | Some _) | Error _ ->
            force_refresh ~attachment:held.attachment ~token_post ~discover ~base_path ~keeper_name
              ~provider ~now ()))
;;

(* The operator can answer only for an attachment this host can still
   identify. Rebind after renewal, never by re-capturing the current
   account under its old name. An SSH endpoint can switch its own login
   without this host observing it, so it stays on the single-call path. *)
let invoke ~observation ~input ~attachment ~presented ~config ~keeper_name ~provider
    ~post ~catalog_authority client ~name ~arguments =
  let interactive host ~current =
    let handler = Keeper_mcp_pending.bind host ~current in
    let ask ~deadline prompt =
      let+ reply = handler.ask ~deadline prompt in
      (* The next list starts after the input wait. An older refresh while
         the operator was answering must not block this newer observation. *)
      observation := Keeper_oauth_pending.observe_catalog attachment;
      reply in
    Mcp_client.call_tool_interactive ~post ~catalog_authority ~handler:{handler with ask}
      client ~name ~arguments
  in
  match input, presented with
  | Some host, Bearer token ->
    interactive host ~current:(same_host_login ~config ~keeper_name ~provider ~attachment ~token)
  (* No credential to recheck: the answer stays bound to this attachment only. *)
  | Some host, Anonymous ->
    interactive host ~current:(fun () -> Keeper_oauth_pending.attachment_current attachment)
  | (None, (Bearer _ | Anonymous)) | ((None | Some _), Endpoint _) ->
    Mcp_client.call_tool ~post ~catalog_authority client ~name ~arguments
    |> Result.map_error (fun error -> Mcp_client.Initial_failure error)
;;

(* How the session path reports its own failures in a producer's error type.
   A tool call keeps the phase apart, because replay reads it as the effect's
   disposition. A read has no effect to keep. [refused_credential] says that
   an error is a 401 which one renewal may clear. *)
type 'e session_errors =
  { precondition : string -> 'e
  ; transient_precondition : string -> 'e
  ; session_open : Mcp_client.error -> credential_place -> 'e
  ; refused_credential : 'e -> bool
  }

(* One session as this Keeper's account at a provider, with [request] run on
   it once. The credential is renewed first when its stored expiry is inside
   the declaration's window. The session is then opened with whatever is
   presented after that, and [request] receives it with the attachment that
   stayed current. That ending attachment is returned beside the outcome: a
   proactive renewal publishes a new credential revision, so a forced renewal
   that follows has to start from the ending attachment. The one captured
   before is no longer current then, and a refresh asked through it is
   refused as superseded. *)
let session_once (type e) ~(errors : e session_errors) ~attachment ~transports
      ~(config : Workspace.config) ~keeper_name ~(provider : Provider.t) ~request () =
  let base_path = config.Workspace.base_path in
  let { token_post; discover; _ } = transports in
  let ready =
    let* presented =
      Result.map_error errors.precondition
        (presented_for ~config ~keeper_name ~provider ~attachment) in
    match presented with
    (* gh on the endpoint owns that login, and a no-credential server has
       none; either way this host holds nothing to renew. *)
    | Endpoint _ | Anonymous -> Ok (presented, attachment)
    | Bearer stored_token ->
      Result.map
        (fun (credential : credential) -> Bearer credential.access_token, credential.attachment)
        (Result.map_error
           (function
             | Renew_permanent message -> errors.precondition message
             | Renew_transient message -> errors.transient_precondition message)
           (renew_if_needed ~attachment ~token_post ~discover ~base_path ~keeper_name ~provider
             (* [Time_compat.now] rather than the raw clock: masc reads time
                through one module so a deterministic boundary has one place to
                look, and the determinism gate flags anything that goes around
                it. *)
             ~now:(Time_compat.now ()) ~access_token:stored_token ()))
  in
  match ready with
  | Error error -> (Error error, attachment)
  | Ok (presented, attachment) ->
    (match connect_presented ~transports ~provider presented with
     (* A session that never came up carries proof the request was not sent.
        An error after the request was handed to the transport does not, and
        a tool call keeps the two apart because replay reads the phase as the
        effect's disposition. *)
     | Error error -> (Error (errors.session_open error (credential_place_of presented)), attachment)
     | Ok (client, post) -> (request ~attachment ~presented ~client ~post, attachment))
;;

(* [session_once], and once more after a forced renewal when the service
   refused the credential where one renewal may clear it. A tool call is sent
   again only when the refusal proves it was not sent: a 401 from the tool
   request itself has an unknown outcome and cannot authorize a replay. A read
   is sent again whatever came back with the 401, because it has no outcome
   to keep. gh owns its login and rewrites its own file, a no-credential
   server that answers 401 wants a credential its declaration does not name,
   and an operator's bearer is replaced by the operator, not by masc: none of
   them is renewed. *)
let with_session (type e) ~(errors : e session_errors) ~transports ~(config : Workspace.config)
      ~keeper_name ~(provider : Provider.t) ~account
      ~(request :
          attachment:Keeper_oauth_pending.attachment ->
          presented:presented -> client:Mcp_client.t -> post:Mcp_client.post -> (_, e) result)
      () =
  let base_path = config.Workspace.base_path in
  let once attachment =
    session_once ~errors ~attachment ~transports ~config ~keeper_name ~provider ~request () in
  match Provider.accepts_account provider account with
  (* gh's one login would answer for any name: refused, not sent as it. *)
  | Error reason -> Error (errors.precondition reason)
  | Ok () ->
    let attachment =
      Keeper_oauth_pending.capture_attachment (Keeper_oauth_pending.for_base_path base_path)
        ~keeper:keeper_name ~provider_id:provider.id ~account in
    match once attachment with
    | (Ok answer, _) -> Ok answer
    | (Error error, attachment) ->
        (* The attachment the first attempt ended with, not the one it
           captured: when its first step renewed the credential, only that
           one is still current. *)
        if not (errors.refused_credential error) then Error error
        else
          match provider.Provider.credential_source with
          | Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer -> Error error
          | Provider.Oauth_exchange ->
            (match
               force_refresh ~attachment ~token_post:transports.token_post
                 ~discover:transports.discover ~base_path ~keeper_name ~provider
                 ~now:(Time_compat.now ()) ()
             with
             (* Calls to one service overlap. When another one, of this Keeper
                or of one that shares the login, has finished the renewal
                already, this is its credential. *)
             | Ok credential -> fst (once credential.attachment)
             | Error _ -> Error error)
;;

(* A tool call's failures on the session path. [refused_credential] splits a
   call's outcomes as [run_call] always did: a 401 before the tool was sent
   can refresh and retry, and every other outcome is returned as it is. *)
let call_session_errors : call_error session_errors =
  { precondition = (fun message -> Precondition message)
  ; transient_precondition = (fun message -> Transient_precondition message)
  ; session_open = (fun error credential -> Mcp { phase = Session_open; error; credential })
  ; refused_credential =
      (function
        | Mcp { phase = Session_open; error = Mcp_client.Unauthorized _; _ }
        | Mcp { error = Mcp_client.Before_tool_call (Mcp_client.Unauthorized _); _ } -> true
        | Input_stopped _ | Precondition _ | Transient_precondition _ | Session_record_unwritten _ ->
          false
        | Mcp { phase = Tool_call; error = Mcp_client.Unauthorized _; _ } -> false
        | Mcp
            { phase = (Session_open | Tool_call)
            ; error =
                ( Mcp_client.Transport _ | Mcp_client.Unsent _ | Mcp_client.Unsendable _
                | Mcp_client.Http _ | Mcp_client.Rpc _ | Mcp_client.Malformed _
                | Mcp_client.Input_required _ | Mcp_client.Tool_schema_changed
                | Mcp_client.Tool_not_in_catalog | Mcp_client.Before_tool_call _ )
            } -> false)
  }
;;

(* A call reads the token and connects independently rather than holding a
   connection for the turn. Bound calls read the current catalog and check
   its schema and hint against the approval before sending a tool request. *)
let run_call ~transports ~(config : Workspace.config) ~keeper_name ~(provider : Provider.t) ~account ~remote_name ~arguments
      ?(catalog_authority = Mcp_client.Unbound) ?input_clock () =
  let base_path = config.Workspace.base_path in
  match Provider.accepts_account provider account with
  (* Asked here too, before the operator who may answer the service's
     question is looked for: an account this provider refuses is refused
     first, as it was before the session path was shared. *)
  | Error reason -> Error (Precondition reason)
  | Ok () ->
    let* input =
      match input_clock, catalog_authority with
      | Some clock, Mcp_client.Bound (Some _) ->
        let fingerprint = provider_authority_sha256 provider in
        let declared () =
          match Keeper_oauth_declarations.find provider.id with
          | Some (Declared current) -> String.equal fingerprint (provider_authority_sha256 current)
          | Some (Unreadable _) | None -> false in
        (match Keeper_mcp_pending.host ~clock ~base_path ~keeper:keeper_name ~provider ~account
                 ~tool:remote_name ~arguments ~declared with
         | Some host -> Ok (Some host)
         | None -> Error (Precondition "the Keeper owner or service origin is no longer available"))
      | None, _ | Some _, (Unbound | Bound None) -> Ok None
    in
    with_session ~errors:call_session_errors ~transports ~config ~keeper_name ~provider ~account
      ~request:(fun ~attachment ~presented ~client ~post ->
        (* The call may read tools/list. A later refresh owns any newer result,
           even if this call returns from that read last. *)
        let observation = ref (Keeper_oauth_pending.observe_catalog attachment) in
        let reconcile sign =
          (match load ~base_path ~keeper_name ~provider_id:provider.Provider.id
                   ~account:(account_of attachment) with
           | Ok (Some previous)
             when rediscovery_due sign ~previous:previous.tools ~remote_name ->
             rediscover_catalog ~attachment ~observation:!observation ~mcp_post:post ~keeper_name ~provider
               ~remote_name ~sign ~previous client
           | Error problem ->
             Log.Keeper.emit Log.Warn ~keeper_name
               (Printf.sprintf
                  "keeper_identity_tools: %s catalog could not be read \
                   while investigating %s for %s: %s"
                  provider.Provider.id (stale_catalog_sign_to_string sign)
                  remote_name problem)
           | Ok None | Ok (Some _) -> ())
        in
        match invoke ~observation ~input ~attachment ~presented ~config ~keeper_name ~provider
                ~post ~catalog_authority client ~name:remote_name ~arguments with
        | Ok result -> Ok result
        | Error (Mcp_client.Interrupted reason) ->
          (* A rejected continuation has already read a complete catalog.
             Reconcile from that snapshot only if this observation is still
             current. The original invocation's outcome remains unknown. *)
          (match reason with
           | Schema_changed -> reconcile Schema_refused_before_send
           | Tool_removed -> reconcile Tool_absent_before_send
           | Unanswered | Superseded | Unsupported | Expired | Continuation_failed -> ());
          Error (Input_stopped reason)
        | Error (Mcp_client.Initial_failure error) ->
          Option.iter reconcile (stale_catalog_sign error);
          Error (Mcp { phase = Tool_call; error; credential = credential_place_of presented }))
      ()
;;

(* A read's failures on the session path. A refused credential is renewed and
   the read sent again wherever the 401 came from: nothing was changed, so
   there is no outcome to keep. *)
let read_session_errors : read_error session_errors =
  { precondition = (fun message -> Read_refused message)
  ; transient_precondition = (fun message -> Read_unavailable message)
  ; session_open = (fun error credential -> Read_failed { error; credential })
  ; refused_credential =
      (function
        | Read_failed { error = Mcp_client.Unauthorized _; _ } -> true
        | Read_refused _ | Read_unavailable _ -> false
        | Read_failed
            { error =
                ( Mcp_client.Transport _ | Mcp_client.Unsent _ | Mcp_client.Unsendable _
                | Mcp_client.Http _ | Mcp_client.Rpc _ | Mcp_client.Input_required _
                | Mcp_client.Tool_schema_changed | Mcp_client.Tool_not_in_catalog
                | Mcp_client.Malformed _ | Mcp_client.Before_tool_call _ )
            } -> false)
  }
;;

(* One read of an attached provider's documents, as this Keeper's account
   there. The session is the one a tool call opens, with the same renewal. A
   server that did not declare [resources] is asked nothing but the session:
   opening it is how masc learns that, and the read itself is not sent. *)
let run_read ~transports ~(config : Workspace.config) ~keeper_name ~(provider : Provider.t) ~account
      (read : read) () =
  with_session ~errors:read_session_errors ~transports ~config ~keeper_name ~provider ~account
    ~request:(fun ~attachment:_ ~presented ~client ~post ->
      (match Mcp_client.offers client with
       | { Mcp_client_offer.resources = false } ->
         Error (Read_refused "that service publishes no resources")
       | { Mcp_client_offer.resources = true } ->
         (match read with
          | Read_document { uri } ->
            Mcp_client.read_resource ~post client ~uri |> Result.map read_answer_of_contents
          | List_documents ->
            Mcp_client.list_resources ~post client |> Result.map read_answer_of_listing)
         |> Result.map_error (fun error ->
             Read_failed { error; credential = credential_place_of presented })))
    ()
;;
let with_fresh_bearer_token ~transports ~(config : Workspace.config) ~keeper_name
      ~(provider : Provider.t) ~account ~now f =
  let* () = Provider.accepts_account provider account in
  let base_path = config.Workspace.base_path in
  let { token_post; discover; _ } = transports in
  let attachment =
    Keeper_oauth_pending.capture_attachment (Keeper_oauth_pending.for_base_path base_path)
      ~keeper:keeper_name ~provider_id:provider.Provider.id ~account
  in
  let* presented = presented_for ~config ~keeper_name ~provider ~attachment in
  match presented with
  | Endpoint _ ->
    Error "this provider authenticates on the keeper endpoint rather than this host"
  | Anonymous -> Error "this provider takes no credential, so there is no bearer token to use"
  | Bearer stored_token ->
    let* credential =
      Result.map_error renewal_error_message
        (renew_if_needed ~attachment ~token_post ~discover ~base_path ~keeper_name
           ~provider ~now ~access_token:stored_token ())
    in
    let finish_if_current active_attachment value =
      if Keeper_oauth_pending.login_goes_on active_attachment
      then Ok (value, active_attachment)
      else Error superseded_operation
    in
    (match f ~access_token:credential.access_token with
     | `Ok value -> finish_if_current credential.attachment value
     | `Error reason -> Error reason
     | `Unauthorized ->
       (match provider.Provider.credential_source with
        | Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer ->
          Error "provider rejected the access token (401)"
        | Provider.Oauth_exchange ->
          let* refreshed =
            Result.map_error renewal_error_message
              (force_refresh ~attachment:credential.attachment ~token_post ~discover
                 ~base_path ~keeper_name ~provider ~now ())
          in
          (match f ~access_token:refreshed.access_token with
           | `Ok value -> finish_if_current refreshed.attachment value
           | `Error reason -> Error reason
           | `Unauthorized ->
             Error "provider rejected the refreshed access token (401)")))
;;

type catalog_watch_error =
  | Watch_unavailable
  | Watch_changed
  | Watch_login_required
  | Watch_delegated
  | Watch_refused
  | Watch_discovery_failed

type catalog_watch = {
  current : unit -> bool;
  listen :
    transport:Mcp_client_listen.transport ->
    max_frame_bytes:int ->
    resources:string list ->
    on_closing:(unit -> unit) ->
    on_event:(Mcp_client_listen.event -> bool) ->
    Mcp_client_listen.ending;
}

let inspect_catalog_watch ~(config : Workspace.config) ~keeper_name
    ~(provider : Provider.t) ~account ~authorized ~now =
  let base_path = config.base_path and provider_id = provider.id in
  let enabled () =
    authorized () &&
    Keeper_identity_switch.is_disabled ~base_path ~keeper_name ~provider_id = Ok false in
  let* () = Result.map_error (fun _ -> Watch_unavailable) (Provider.accepts_account provider account) in
  let* () = if enabled () then Ok () else Error Watch_unavailable in
  let attachment =
    Keeper_oauth_pending.capture_attachment (Keeper_oauth_pending.for_base_path base_path)
      ~keeper:keeper_name ~provider_id ~account in
  let* catalog = match load ~base_path ~keeper_name ~provider_id ~account with
    | Ok (Some catalog) when String.equal catalog.provider_id provider_id
        && Float.is_finite catalog.discovered_at && catalog.discovered_at > 0. -> Ok catalog
    | Ok (Some _) | Ok None -> Error Watch_changed
    | Error _ -> Error Watch_unavailable in
  let* stored_token = match presented_for ~config ~keeper_name ~provider ~attachment with
    | Ok (Bearer token) -> Ok token
    | Ok (Endpoint _) -> Keeper_oauth_pending.forget_selection attachment; Error Watch_delegated
    (* A watch is keyed by the bearer's fingerprint, and a no-credential
       server presents none, so its change feed is not watched: its catalog
       is re-read on attach and on refresh instead. Watching it is a later
       layer of RFC a-keeper-uses-any-mcp-server-through-masc. *)
    | Ok Anonymous -> Keeper_oauth_pending.forget_selection attachment; Error Watch_unavailable
    | Error _ -> Keeper_oauth_pending.forget_selection attachment; Error Watch_login_required in
  let* () = if enabled () then Ok () else Error Watch_changed in
  (* A viewer can leave during any network hop. A watch must never
     become the owner of a rotating credential exchange. *)
  let same_bearer = current_host_bearer ~config ~keeper_name ~provider
      ~attachment ~token:stored_token in
  let unexpired = observation_expiry ~provider ~attachment ~now in
  let* () = if unexpired () then Ok () else Error Watch_login_required in
  let current () =
    if not (enabled ()) then false
    else if not (same_bearer ()) then (Keeper_oauth_pending.forget_selection attachment; false)
    else authorized () && unexpired () in
  if current () then Ok (attachment, catalog, stored_token, current) else Error Watch_changed

let catalog_watch_selection ~config ~keeper_name ~provider ~account ~authorized ~now =
  let* attachment, catalog, token, current =
    inspect_catalog_watch ~config ~keeper_name ~provider ~account ~authorized ~now in
  let fingerprint = Agent_core_sha256.hex token in
  let* revision =
    Option.to_result ~none:Watch_changed (Keeper_oauth_pending.select_attachment attachment ~fingerprint) in
  if current () && Keeper_oauth_pending.matches_selection attachment ~revision ~fingerprint
  then Ok (catalog, revision) else Error Watch_changed

let prepare_catalog_watch ~(post : Mcp_client.post) ~config ~keeper_name
    ~provider ~account ~discovered_at ~revision ~authorized ~now =
  let* attachment, catalog, stored_token, active =
    inspect_catalog_watch ~config ~keeper_name ~provider ~account ~authorized ~now in
  let fingerprint = Agent_core_sha256.hex stored_token in
  let current () =
    active () && Keeper_oauth_pending.matches_selection attachment ~revision ~fingerprint in
  let* () =
    if Float.equal discovered_at catalog.discovered_at && current ()
    then Ok () else Error Watch_changed in
  let send ~deadline ~url ~headers ~body =
    if current () then post.send ~deadline ~url ~headers ~body
    else Error (Mcp_client.Unsent superseded_operation : Mcp_client.send_error) in
  let client_name, client_title, user_agent = mcp_client_identity () in
  let* peer = match Mcp_client.discover_changes ~client_name ~client_title ~user_agent
      ~post:{post with send} ~url:provider.mcp_url ~access_token:stored_token () with
    | _ when not (current ()) -> Error Watch_changed
    | Error (Mcp_client.Unauthorized _) -> Error Watch_login_required
    | Error (Mcp_client.Http {status = 403; _}) -> Error Watch_refused
    | Error (Mcp_client.Rpc {code = -32601; _}) -> Ok None
    | Error (Mcp_client.Rpc _ | Transport _ | Unsent _ | Unsendable _ | Http _ | Input_required _
             | Tool_schema_changed | Tool_not_in_catalog | Before_tool_call _ | Malformed _) ->
        Error Watch_discovery_failed
    | Ok peer -> Ok peer in
  let listen ~transport ~max_frame_bytes ~resources ~on_closing ~on_event =
    match peer with
    | None -> Mcp_client_listen.Unsupported
    | Some client ->
      if not (current ()) then Mcp_client_listen.Stopped else
      Mcp_client.listen ~transport ~max_frame_bytes ~resources ~on_closing client
        ~on_event:(fun event -> current () && on_event event)
  in
  Ok { current; listen }

let schema_takes_account = function
  | `Assoc fields ->
    (match List.assoc_opt "properties" fields with
     | Some (`Assoc properties) -> List.mem_assoc account_parameter properties
     | Some _ | None -> false)
    || (match List.assoc_opt "required" fields with
        | Some (`List required) -> List.mem (`String account_parameter) required
        | Some _ | None -> false)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

(* The model names the account in one more argument. It is the remote
   schema plus that one property, required, listing the accounts that hold
   this tool. A remote tool that already takes an argument by that name
   cannot have it added without changing what its own argument means, so it
   is not offered rather than renamed behind the model's back. *)
let with_account_parameter ~accounts input_schema =
  let names = List.map Keeper_oauth_account.to_string accounts in
  let set key value fields =
    if List.mem_assoc key fields
    then List.map (fun (name, old) -> if String.equal name key then name, value else name, old) fields
    else fields @ [ key, value ]
  in
  match input_schema with
  | `Assoc fields ->
    let* properties =
      match List.assoc_opt "properties" fields with
      | None -> Ok []
      | Some (`Assoc properties) -> Ok properties
      | Some _ -> Error "its input schema's properties is not an object"
    in
    let* required =
      match List.assoc_opt "required" fields with
      | None -> Ok []
      | Some (`List required) -> Ok required
      | Some _ -> Error "its input schema's required is not a list"
    in
    if schema_takes_account input_schema
    then
      Error
        (Printf.sprintf
           "it already takes an argument named %s, which masc uses to choose \
            between this Keeper's accounts"
           account_parameter)
    else
      let account =
        `Assoc
          [ "type", `String "string"
          ; "enum", `List (List.map (fun name -> `String name) names)
          ; ( "description"
            , `String
                (Printf.sprintf "Which connected account to call as: %s."
                   (String.concat ", " names)) )
          ]
      in
      Ok
        (`Assoc
          (fields
           |> set "properties" (`Assoc (properties @ [ account_parameter, account ]))
           |> set "required" (`List (required @ [ `String account_parameter ]))))
  | _ -> Error "its input schema is not an object"
;;

let offer ~(provider : Provider.t) ~account_choice ~(tool : Mcp_client.tool) =
  let name = model_tool_name ~provider ~remote_name:tool.Mcp_client.name in
  let model_schema =
    match account_choice with
    | Only _ -> Ok tool.Mcp_client.input_schema
    | Named_by_call (first, rest) ->
      with_account_parameter ~accounts:(first :: rest) tool.Mcp_client.input_schema
  in
  match
    Result.bind model_schema (fun input_schema ->
      Agent_core.Types.tool_schema_of_input_schema ~name
        ~description:tool.Mcp_client.description ~input_schema ())
  with
  | Error detail -> Error (name, detail)
  | Ok schema ->
    (* The catalog is read again every turn, and Keepers attached to one
       service hold copies of it. *)
    Ok
      { schema = Agent_core.Tool.shared_schema schema
      ; remote_input_schema = tool.Mcp_client.input_schema
      ; read_only = tool.Mcp_client.read_only
      ; provider
      ; remote_name = tool.Mcp_client.name
      ; account_choice
      }
;;

let offering_of results =
  List.fold_left
    (fun acc -> function
      | Ok offered -> { acc with offered = offered :: acc.offered }
      | Error unusable -> { acc with unusable = unusable :: acc.unusable })
    { offered = []; unusable = [] }
    results
  |> fun acc -> { offered = List.rev acc.offered; unusable = List.rev acc.unusable }
;;

(* One account: the tools as the service lists them, every call going to
   that account. Its name is fixed now, at the turn's start, so an account
   that is replaced mid-turn is not reached under another one's name. *)
let agent_tools ~(provider : Provider.t) ~account catalog =
  List.map (fun tool -> offer ~provider ~account_choice:(Only account) ~tool) catalog.tools
  |> offering_of
;;

(* Several accounts: one tool per name across their catalogs, offered with
   the accounts that list it. Where their schemas differ, the most recently
   listed one is offered. A service that changed a tool is listed anew by
   the account whose call met the change, and another account's older list
   catches up the same way: its call is checked against what the service
   lists now, refused before sending, and listed anew. Declaring the tool
   unusable instead would leave it gone until an operator refreshed every
   account by hand, since no call would reach the stale ones. *)
let agent_tools_of_accounts ~(provider : Provider.t) catalogs =
  (* Preserve first appearance and account order independently of the
     hash table's iteration order. Each loaded catalog has unique tool
     names. Equal timestamps keep the first schema. *)
  let groups = Hashtbl.create 16 in
  let add_account order (account, catalog) =
    List.fold_left
      (fun order (tool : Mcp_client.tool) ->
        let name = tool.name in
        let current = catalog.discovered_at, tool in
        match Hashtbl.find_opt groups name with
        | None ->
          Hashtbl.add groups name (account, [], current);
          name :: order
        | Some (first, rest, ((at, _) as newest)) ->
          let latest = if Float.compare catalog.discovered_at at > 0 then current else newest in
          Hashtbl.replace groups name (first, account :: rest, latest);
          order)
      order catalog.tools
  in
  List.fold_left add_account [] catalogs
  |> List.rev_map (fun name ->
    let first, rest, (_, tool) = Hashtbl.find groups name in
    offer ~provider ~account_choice:(Named_by_call (first, List.rev rest)) ~tool)
  |> offering_of
;;

(* A declared service this Keeper is attached to, as a turn found it. *)
type attached_service = {
  provider : Provider.t;
  choice : account_choice;
      (** The accounts this Keeper holds at the service, read whether their
          catalogs read or not. One account or several is this listing's
          count, not the count of catalogs that read: with one of two
          unreadable, a call meant for it must still name an account rather
          than go to the other. *)
  catalogs : (Keeper_oauth_account.t * catalog) list;
      (** The accounts whose catalog reads, in account order. *)
  unreadable : (Keeper_oauth_account.t * string) list;
      (** The accounts whose catalog does not read, each with why. *)
}

(* What a turn found when it looked for one declared service. Only
   [Attached] with a catalog that reads offers tools. A document read
   reaches a service on the same terms ({!read_admission}). *)
type service_state =
  | Unreadable_declaration of { id : string; problem : string }
      (** A declaration nobody can read is not this Keeper's problem to
          solve, but a turn that silently offered fewer tools because of it
          would leave nobody able to tell. *)
  | Unusable of { provider : Provider.t; problem : string }
      (** Which services are switched off could not be read, or this
          Keeper's accounts at the service could not be listed. An unreadable
          switch store makes every declared service unusable, the same
          reading the store itself gives an unreadable file, rather than
          offering tools an operator may have turned off. *)
  | Switched_off of Provider.t
      (** By an operator. Nothing is broken: the identity screen says off
          while the audit log says who and when. *)
  | Not_attached of Provider.t
  | Attached of attached_service
;;

let load_attached ~base_path ~keeper_name ~provider ~first ~rest =
  let choice = match rest with [] -> Only first | _ :: _ -> Named_by_call (first, rest) in
  let catalogs, unreadable =
    List.fold_left
      (fun (catalogs, unreadable) account ->
         match load ~base_path ~keeper_name ~provider_id:provider.Provider.id ~account with
         | Ok (Some catalog) -> (account, catalog) :: catalogs, unreadable
         (* Detached between the listing and this read. *)
         | Ok None -> catalogs, unreadable
         | Error problem -> catalogs, (account, problem) :: unreadable)
      ([], []) (first :: rest)
  in
  { provider; choice; catalogs = List.rev catalogs; unreadable = List.rev unreadable }
;;

(* Every declared service as this Keeper's turn finds it, in declaration
   order. A disk read of what was written down when each account attached,
   not a call to a provider. Read once for the turn, not once per
   provider. *)
let service_states ~base_path ~keeper_name =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let switched_off = Keeper_identity_switch.disabled_providers_for_keeper ~base_path ~keeper_name in
  List.map
    (fun declaration ->
       match declaration with
       | Keeper_oauth_declarations.Unreadable { id; problem } ->
         Unreadable_declaration { id; problem }
       | Keeper_oauth_declarations.Declared provider ->
         (match switched_off with
          | Error problem -> Unusable { provider; problem }
          | Ok off when List.mem provider.Provider.id off -> Switched_off provider
          | Ok _ ->
            (match attached_accounts ~base_path ~keeper_name ~provider_id:provider.Provider.id with
             | Error problem -> Unusable { provider; problem }
             | Ok [] -> Not_attached provider
             | Ok (first :: rest) ->
               Attached (load_attached ~base_path ~keeper_name ~provider ~first ~rest))))
    (Keeper_oauth_declarations.all ())
;;

(* The tools a turn offers from one attached service, and what it could not
   offer from it. An account whose catalog does not read is reported under
   its own name, so a problem with one of several accounts is told apart
   from the service. *)
let offering_of_service (service : attached_service) =
  let { provider; choice; catalogs; unreadable } = service in
  let accounts = choice_accounts choice in
  let unusable_as account problem =
    let name =
      if Keeper_oauth_account.is_default account then provider.Provider.id
      else
        Printf.sprintf "%s as %s" provider.Provider.id (Keeper_oauth_account.to_string account)
    in
    name, problem
  in
  let offering =
    match accounts, catalogs with
    (* Nothing reads. *)
    | _, [] -> { offered = []; unusable = [] }
    | [ _ ], [ (account, catalog) ] -> agent_tools ~provider ~account catalog
    | _, _ :: _ -> agent_tools_of_accounts ~provider catalogs
  in
  (* An account whose catalog does not read comes first, in account order,
     and what the offering itself could not use comes after: the order
     [for_turn] has always reported. *)
  { offered = offering.offered
  ; unusable =
      List.map (fun (account, problem) -> unusable_as account problem) unreadable @ offering.unusable
  }
;;

let for_turn ~base_path ~keeper_name =
  let states = service_states ~base_path ~keeper_name in
  (* Every attached tool's schema is read into its typed form here. *)
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  List.fold_left
    (fun acc state ->
       match state with
       (* A declaration nobody can read is not this Keeper's problem to
          solve, but a turn that silently offered fewer tools because of it
          would leave nobody able to tell. *)
       | Unreadable_declaration { id; problem } ->
         { acc with unusable = (id, problem) :: acc.unusable }
       | Unusable { provider; problem } ->
         { acc with unusable = (provider.Provider.id, problem) :: acc.unusable }
       (* Switched off by an operator. Not [unusable]: nothing is broken,
          and the identity screen says off while the audit log says who
          and when. Reporting it every turn would be noise about a
          choice. A service this Keeper never attached to contributes
          nothing either. *)
       | Switched_off _ | Not_attached _ -> acc
       | Attached service ->
         let offering = offering_of_service service in
         { offered = List.rev_append offering.offered acc.offered
         ; unusable = List.rev_append offering.unusable acc.unusable })
    { offered = []; unusable = [] }
    states
  |> fun rev -> { offered = List.rev rev.offered; unusable = List.rev rev.unusable }
;;

(* Whether a read can reach the service a call names, right now, and through
   which of this Keeper's accounts.

   A tool call is admitted by being offered: a switched-off service and a
   detached account leave no tool to call. This tool takes the service's
   name from the model, so it is admitted when it is called. A read reaches
   a service on the same terms as its tools in the turn: attached with a
   catalog that reads, not switched off, and with at least one tool the
   Keeper's profile keeps in the offering. The accounts it may name are the
   ones whose catalog reads, as they are for a tool call: a read meant for an
   account whose catalog does not read is refused, not sent as another. The
   error says why the service cannot be read and which services can, so the
   model can choose.

   [kept] narrows an attached service's offered tools to the ones the
   Keeper's profile keeps, and is asked only when something depends on it:
   a service that offers no tool does not, and a Keeper attached to nothing
   is told so without its profile being read. *)
let read_admission ~base_path ~keeper_name ~kept ~provider_id =
  let states = service_states ~base_path ~keeper_name in
  let id_of_state = function
    | Unreadable_declaration { id; _ } -> id
    | Unusable { provider; _ } | Switched_off provider | Not_attached provider
    | Attached { provider; _ } -> provider.Provider.id
  in
  (* The accounts a read may name, from the catalogs that read. [None] when
     nothing reads. One account takes no name; several take the one named. *)
  let readable_choice (service : attached_service) =
    match List.map fst service.catalogs with
    | [] -> None
    | [ account ] -> Some (Only account)
    | first :: rest -> Some (Named_by_call (first, rest))
  in
  (* Why an attached service cannot be read. [Ok None] when it can. *)
  let unreadable_reason (service : attached_service) =
    match service with
    | { catalogs = []; unreadable; _ } ->
      Ok
        (Some
           (match unreadable with
            | [] -> "this Keeper holds no catalog for it"
            | _ ->
              Printf.sprintf "the catalog it wrote for this Keeper does not read: %s"
                (String.concat "; " (List.map snd unreadable))))
    | { catalogs = _ :: _; _ } ->
      let offered = (offering_of_service service).offered in
      (match offered with
       | [] -> Ok (Some "none of its tools can be offered to this Keeper")
       | _ :: _ ->
         let+ kept = kept offered in
         (match kept with
          | [] -> Some "the Keeper's profile keeps none of its tools"
          | _ :: _ -> None))
  in
  (* A service whose profile cannot be read counts as unreadable here. The
     service the call named is told the reason itself below. *)
  let readable (state : service_state) =
    match state with
    | Attached service ->
      (match unreadable_reason service with
       | Ok None -> Some service.provider.Provider.id
       | Ok (Some _) | Error _ -> None)
    | Unreadable_declaration _ | Unusable _ | Switched_off _ | Not_attached _ -> None
  in
  let refuse detail =
    (* Only a refusal needs to project the other services' schemas. *)
    let readable_sentence =
      match List.filter_map readable states with
      | [] -> "This Keeper can read no attached service right now."
      | ids -> Printf.sprintf "Services this Keeper can read: %s." (String.concat ", " ids)
    in
    Error (detail ^ " " ^ readable_sentence)
  in
  match List.find_opt (fun state -> String.equal (id_of_state state) provider_id) states with
  | Some (Attached ({ provider; _ } as service)) ->
    (match (unreadable_reason service, readable_choice service) with
     | Ok None, Some choice -> Ok (choice, provider)
     | Ok (Some reason), _ -> refuse (Printf.sprintf "%s is attached, but %s" provider_id reason)
     | Error problem, _ -> refuse problem
     | Ok None, None -> refuse (Printf.sprintf "%s is attached, but this Keeper holds no catalog for it" provider_id))
  | Some (Unreadable_declaration { problem; _ }) ->
    refuse (Printf.sprintf "The declaration of %s cannot be read: %s" provider_id problem)
  | Some (Unusable { problem; _ }) ->
    refuse (Printf.sprintf "%s cannot be reached now: %s" provider_id problem)
  | Some (Switched_off _) ->
    refuse (Printf.sprintf "An operator switched %s off for this Keeper" provider_id)
  | Some (Not_attached _) ->
    refuse
      (Printf.sprintf
         "This Keeper is not attached to %s; a person attaches it from this Keeper's config page"
         provider_id)
  | None -> refuse (Printf.sprintf "No service is declared as %S" provider_id)
;;
