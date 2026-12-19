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
  token_post : Keeper_oauth_flow.post;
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
      Keeper_oauth_flow.http_post ~user_agent:oauth_user_agent ~clock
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

let identity_dirname = "identity"

let identity_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) identity_dirname
;;

let provider_file_suffix = ".json"

let keeper_dir ~base_path ~keeper_name ~under =
  Filename.concat
    (Filename.concat (identity_dir ~base_path) under)
    (Workspace_utils.safe_filename keeper_name)
;;

let keeper_file ~base_path ~keeper_name ~provider_id ~account ~under =
  Filename.concat
    (Keeper_oauth_account.within account ~dir:(keeper_dir ~base_path ~keeper_name ~under))
    (provider_id ^ provider_file_suffix)
;;

let catalogs_dirname = "catalogs"
let clients_dirname = "clients"

let catalogs_dir ~base_path ~keeper_name =
  keeper_dir ~base_path ~keeper_name ~under:catalogs_dirname
;;

let clients_dir ~base_path ~keeper_name =
  keeper_dir ~base_path ~keeper_name ~under:clients_dirname
;;

let catalog_path ~base_path ~keeper_name ~provider_id ~account =
  keeper_file ~base_path ~keeper_name ~provider_id ~account ~under:catalogs_dirname
;;

let client_binding_path ~base_path ~keeper_name ~provider_id ~account =
  keeper_file ~base_path ~keeper_name ~provider_id ~account ~under:clients_dirname
;;

(* Whether anything is at [path]. [Sys.file_exists] answers false for a
   file behind a directory that denies the search, which would read as "never
   attached"; only a missing entry is [Ok false] here. *)
let presence path =
  match Unix.lstat path with
  | _ -> Ok true
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok false
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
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
let attached_provider_ids ~base_path ~keeper_name =
  let dir = keeper_dir ~base_path ~keeper_name ~under:catalogs_dirname in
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

(* Which Keepers have a catalog for this provider.

   Read off the catalogs directory rather than the roster, because a catalog
   is what "attached" means here: a Keeper with a name and no catalog has
   nothing to report, and one whose name left the roster still has whatever
   it was given. The names are the directories masc wrote, which is the
   keeper name put through [Workspace_utils.safe_filename]. *)
let keepers_with ~base_path ~provider_id ~excluding =
  let root = Filename.concat (identity_dir ~base_path) catalogs_dirname in
  match Sys.readdir root with
  | exception Sys_error _ -> []
  | entries ->
    Array.to_list entries
    |> List.filter (fun keeper ->
         (not (String.equal keeper (Workspace_utils.safe_filename excluding)))
         (* A Keeper whose directory cannot be read is not counted: this
            answers "who else holds it", and the Keeper's own screen is
            where its unreadable store is reported. *)
         && (match accounts_in ~dir:(Filename.concat root keeper) ~provider_id with
             | Ok (_ :: _) -> true
             | Ok [] | Error _ -> false))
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
    Option.map (fun output -> { Mcp_client.name; description; input_schema; output; read_only })
      (Mcp_output_contract.of_tool json)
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
     | json -> Result.map Option.some (catalog_of_json json)
     | exception Yojson.Json_error detail -> Error detail)
  | exception Sys_error message ->
    (match presence path with
     | Ok false -> Ok None
     | Ok true -> Error message
     | Error problem -> Error problem)
;;

let forget_catalog_file ~base_path ~keeper_name ~provider_id ~account =
  let path = catalog_path ~base_path ~keeper_name ~provider_id ~account in
  if not (Sys.file_exists path)
  then Ok false
  else
    try
      Sys.remove path;
      Ok true
    with
    | Sys_error message -> Error message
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
}

let detach_local ~base_path ~keeper_name ~(provider : Provider.t) ~account =
  let places = Provider.places provider ~account in
  Keeper_oauth_pending.retire_scope (Keeper_oauth_pending.for_base_path base_path)
    ~keeper:keeper_name ~provider_id:provider.id ~account ~local_delete:(fun () ->
      let scope = Keeper_secret_projection.Keeper_secret in
      let* refresh_token =
        Keeper_secret_projection.read_file_entry ~base_path ~keeper_name ~scope
          ~container_path:places.Provider.refresh_file
      in
      let* () =
        Keeper_secret_projection.delete_file_entry ~base_path ~keeper_name ~scope
          ~container_path:places.Provider.refresh_file
      in
      let* () =
        match provider.Provider.credential_source with
        (* The operator filed this bearer and owns it. Detaching takes the
           Keeper's tools away, not the operator's secret. *)
        | Provider.Operator_bearer -> Ok ()
        | Provider.Oauth_exchange | Provider.Github_cli _ | Provider.No_credential ->
          Keeper_secret_projection.delete_env_entry ~base_path ~keeper_name ~scope
            ~name:places.Provider.token_env
      in
      let* () =
        Keeper_secret_projection.delete_env_entry ~base_path ~keeper_name ~scope
          ~name:places.Provider.expiry_env
      in
      let binding_path =
        client_binding_path ~base_path ~keeper_name ~provider_id:provider.id ~account
      in
      let client, client_issuer =
        match Keeper_oauth_client_store.load_binding_record ~path:binding_path with
        | Ok (Some stored) ->
          Ok (Some stored.Keeper_oauth_client_store.binding),
          stored.Keeper_oauth_client_store.issuer
        | Ok None -> Ok None, None
        | Error problem -> Error problem, None
      in
      let* () = Keeper_oauth_client_store.delete_binding ~path:binding_path in
      let* tools_removed =
        forget_catalog_file ~base_path ~keeper_name ~provider_id:provider.id ~account
      in
      Ok { refresh_token; client; client_issuer; tools_removed })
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

(* The Keeper's own projection, which is the same array its runtime would be
   handed. A variable of this name in masc's own environment cannot reach it:
   [Env_keeper_scrub] inherits an exact closed set of process keys and a
   provider credential is not in it. That is where the guarantee lives, not
   here -- an earlier version of this passed an empty host env and claimed
   the credit, and removing that changed nothing. *)
let projected_env_value ~base_path ~keeper_name ~name =
  let* env =
    Keeper_secret_projection.local_env_for_keeper ~base_path
      ~keeper_name ()
  in
  match env with
  | None -> Error "this keeper has no secret projection"
  | Some entries ->
    let prefix = name ^ "=" in
    let found =
      Array.to_list entries
      |> List.find_map (fun entry ->
           if String.length entry >= String.length prefix
              && String.equal (String.sub entry 0 (String.length prefix)) prefix
           then
             Some
               (String.sub entry (String.length prefix)
                  (String.length entry - String.length prefix))
           else None)
    in
    (match found with
     | Some value when String.trim value <> "" -> Ok value
     | Some _ | None ->
       Error
         (Printf.sprintf "this keeper has no %s; attach it to the provider first"
            name))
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
let presented_for ~(config : Workspace.config) ~keeper_name ~(provider : Provider.t) ~account =
  match provider.Provider.credential_source with
  | Provider.Oauth_exchange ->
    projected_env_value ~base_path:config.Workspace.base_path ~keeper_name
      ~name:(Provider.places provider ~account).Provider.token_env
    |> Result.map (fun token -> Bearer token)
  | Provider.Github_cli { hostname } ->
    (match Keeper_github_login_lane.credential ~config ~keeper_name ~hostname with
     | Ok (Keeper_github_login_lane.Host_token token) -> Ok (Bearer token)
     | Ok (Keeper_github_login_lane.Endpoint_login endpoint) -> Ok (Endpoint endpoint)
     | Error error -> Error (Keeper_github_login_lane.credential_error_to_string error))
  | Provider.No_credential -> Ok Anonymous
  | Provider.Operator_bearer ->
    let name = (Provider.places provider ~account).Provider.token_env in
    projected_env_value ~base_path:config.Workspace.base_path ~keeper_name ~name
    |> Result.map (fun token -> Bearer token)
    |> Result.map_error (fun problem ->
         Printf.sprintf
           "%s takes a token the operator files: put it in this Keeper's secrets as env %s (%s)"
           provider.Provider.label name problem)
;;

(* Recheck both the publication token and the credential itself. A host
   GitHub login can change outside the OAuth publication registry. *)
let bearer_fingerprint value = Agent_core_sha256.(to_hex (digest_string value))
let current_host_bearer ~config ~keeper_name ~provider ~attachment ~token =
  let expected = bearer_fingerprint token in
  fun () ->
    Keeper_oauth_pending.attachment_current attachment
    && (match presented_for ~config ~keeper_name ~provider ~account:(account_of attachment) with
        | Ok (Bearer token) -> Eqaf.equal expected (bearer_fingerprint token)
        | Ok (Endpoint _ | Anonymous) | Error _ -> false)
    && Keeper_oauth_pending.attachment_current attachment

let stored_expires_at ~base_path ~keeper_name ~(provider : Provider.t) ~account =
  match
    projected_env_value ~base_path ~keeper_name
      ~name:(Provider.places provider ~account).Provider.expiry_env
  with
  | Error _ -> None
  | Ok value -> float_of_string_opt (String.trim value)
;;

(* A read-only observation has no authority to rotate a token. *)
let observation_expiry ~base_path ~keeper_name ~(provider : Provider.t) ~account ~now =
  let expires_at = match provider.credential_source with
    | Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer -> None
    | Provider.Oauth_exchange -> stored_expires_at ~base_path ~keeper_name ~provider ~account in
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
  let+ tools = Mcp_client.list_tools ~post client in
  Mcp_client.negotiated_protocol_version client, tools
;;

let anonymous_catalog ~transports ~provider = remote_catalog ~transports ~provider Anonymous

let refresh ~attachment ~transports ~(config : Workspace.config) ~keeper_name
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
  let* presented = presented_for ~config ~keeper_name ~provider ~account:(account_of attachment) in
  let* _, tools =
    Result.map_error Mcp_client.error_to_string (remote_catalog ~transports ~provider presented)
  in
  let catalog =
    { provider_id = provider.Provider.id
    ; provider_label = provider.Provider.label
    ; discovered_at = now
    ; tools
    }
  in
  match save ~publication catalog with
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
    presented_for ~config ~keeper_name ~provider ~account |> Result.map_error (fun _ -> Check_credential) in
  let unexpired = observation_expiry ~base_path ~keeper_name ~provider ~account ~now in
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
  let guard (post : Mcp_client.post) =
    { post with send = (fun ~deadline ~url ~headers ~body ->
        match current () with
        | Error issue ->
            interrupted := Some issue;
            Error (Mcp_client.Unsent superseded_operation)
        | Ok () -> post.send ~deadline ~url ~headers ~body) } in
  let bounded = { transports with mcp_post = guard transports.mcp_post;
    endpoint_post = (fun endpoint -> guard (transports.endpoint_post endpoint)) } in
  let answer = remote_catalog ~transports:bounded ~provider presented in
  let* protocol, tools = match !interrupted, answer with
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
     | Some (Mcp_error_code.Header_mismatch) | Some (Mcp_error_code.Unsupported_protocol_version)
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
      | (Tool_absent_before_send | Schema_refused_before_send), Some tools -> Ok tools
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
     | Ok tools ->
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

let choice_accounts = function
  | Only account -> [ account ]
  | Named_by_call (first, rest) -> first :: rest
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
  ; model_artifact : Tool_output.artifact_ref option
  ; shared_view : Keeper_mcp_view.t option
  ; shared_images : Keeper_mcp_content.shared_image list
  }

let external_blob_mime declared =
  let mime = Tool_blob_media_store.blob_mime declared in
  if String.equal mime Tool_output.artifact_manifest_mime
     || String.equal mime Keeper_mcp_content.private_result_mime
     || String.equal mime Keeper_mcp_view.mime
  then "application/octet-stream"
  else mime
;;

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

(* Raw received data belongs to the execution trace, never the model view.
   Register each durable root immediately, including when later projection fails. *)
let tool_result_of_call ~base_path ~inline_ceiling_bytes ~accepts_image_input ~retain_artifacts answer =
  let roots = ref [] in
  let model_artifact = ref None in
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
  let store_model ~mime ~preview bytes =
    Result.map (fun reference ->
      let reference = Tool_output.with_preview reference preview in
      model_artifact := Some reference;
      Tool_output.encode_for_agent_core (Tool_output.Stored reference))
      (store ~mime bytes)
  in
  let fit ~compose remote =
    let whole = compose remote in
    if String.length whole <= inline_ceiling_bytes then Ok whole
    else store_model ~mime:"text/plain" ~preview:(String.trim (compose "")) whole
  in
  let failed_with ~recoverable ~error_class ~compose remote =
    match fit ~compose remote with
    | Ok message -> failed ~recoverable ~error_class message
    | Error detail ->
      failed ~recoverable ~error_class
        (compose (Printf.sprintf "[the service's %d-byte reply could not be stored: %s]"
          (String.length remote) detail))
  in
  let received_failure detail =
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
      ("the service returned an answer, but its model projection could not be retained: "
       ^ detail ^ "; the effect is unknown, so check its state before retrying")
  in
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
       match Keeper_mcp_content.project result with
       | Error detail -> received_failure detail
       | Ok projection ->
           let artifact_bytes ~description ~mime bytes =
             Result.map (fun reference ->
               let text = description ^ "\n"
                 ^ Tool_output.encode_for_agent_core (Tool_output.Stored reference) in
               Llm_provider.Types.Text text, Some (text, reference))
               (store ~mime:(external_blob_mime mime) bytes)
           in
           let artifact_block ~media_type source =
             let bytes = match source with
               | Llm_provider.Types.Base64 data ->
                 Result.map_error (fun (`Msg _) -> "MCP media bytes are invalid base64") (Base64.decode data)
               | Llm_provider.Types.Url _ | Llm_provider.Types.File_id _ ->
                 Error "MCP media result has no inline bytes to retain" in
             Result.bind bytes (fun bytes ->
               artifact_bytes ~description:(Printf.sprintf "MCP media (%s):" media_type)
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
                     Printf.sprintf "MCP resource %s (%s):" uri mime_type
                 | None -> "application/octet-stream",
                     Printf.sprintf "MCP resource %s (MIME unspecified):" uri in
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
                  let manifest = Tool_output.artifact_manifest_to_json
                    ~content:(compose full_content)
                    ~structured_content:(`Assoc ["media", `List
                      (List.map (fun (_, reference) ->
                        Tool_output.normalized_artifact_ref_to_json reference) references)]) in
                  store_model ~mime:Tool_output.artifact_manifest_mime
                    ~preview:(if result.is_error then Keeper_mcp_view.failure_warning else "")
                    (Yojson.Safe.to_string manifest)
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
  | Error (Input_stopped reason) ->
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown) (stopped_message reason)
  | Error (Precondition message) ->
    failed_with ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:Fun.id message
  | Error (Transient_precondition message) ->
    failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Transient)
      ~compose:Fun.id message
  | Error (Session_record_unwritten message) ->
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic) message
  | Error (Mcp { phase = Tool_call; error = Mcp_client.Unauthorized _; _ }) ->
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
      "the service returned an authorization error after the request was sent; the effect may have occurred, so check its state before retrying"
  | Error (Mcp { phase = Session_open; error = Mcp_client.Unauthorized _; credential })
  | Error
      (Mcp
         { phase = (Session_open | Tool_call)
         ; error = Mcp_client.Before_tool_call (Mcp_client.Unauthorized _)
         ; credential
         }) ->
    (* Not something the model can fix by trying again. Whoever attached
       this Keeper has to attach it again, or log in again where the login
       lives. *)
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (match credential with
       | This_host ->
         "this keeper's credential for that service is no longer accepted; attach \
          it again"
       | Keeper_endpoint ->
         "the service no longer accepts the GitHub login on this keeper's \
          Remote_ssh endpoint; log in again on that endpoint")
  | Error (Mcp { error = Mcp_client.Http _ as error; credential; _ } as call_error) ->
    (match Mcp_client.insufficient_scope_challenge error with
     | Some challenge ->
       let post_send =
         match call_proof_of_call_error call_error with
         | Effect_never_began -> false
         | Outcome_unknown -> true
       in
       scope_failure ~post_send ~credential challenge
     | None ->
       let detail = Mcp_client.error_to_string error in
       (match call_proof_of_call_error call_error with
        | Effect_never_began ->
          failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Deterministic)
            ~compose:Fun.id detail
        | Outcome_unknown ->
          failed_with
            ~recoverable:false
            ~error_class:(Some Agent_core.Types.Unknown)
            ~compose:(fun detail ->
              Printf.sprintf
                "%s; the request may have reached the service, so whether it applied \
                 is unknown: read the service's state before sending it again"
                detail)
            detail))
  | Error
      (Mcp
         { phase = (Session_open | Tool_call)
         ; error = Mcp_client.Before_tool_call (Mcp_client.Http _ as inner)
         ; credential
         }) ->
    (match Mcp_client.insufficient_scope_challenge inner with
     | Some challenge -> scope_failure ~post_send:false ~credential challenge
     | None ->
       failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Deterministic)
         ~compose:(fun detail -> "the tool request was not sent: " ^ detail)
         (Mcp_client.error_to_string inner))
  | Error (Mcp { error = Mcp_client.Input_required _; _ }) ->
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
      "the service requires additional input; this operation has not completed and may already have applied effects, so check its state before starting it again"
  | Error (Mcp { error = Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed as error; _ }) ->
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (Mcp_client.error_to_string error
       ^ ". Refresh the service catalog and authorize a new request.")
  | Error (Mcp { error = Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog as error; _ }) ->
    failed ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      (Mcp_client.error_to_string error
       ^ ". Refresh the service catalog and choose an available tool.")
  (* Neither left, so the effect never began. Only an [Unsent] one can work
     without someone fixing the endpoint first. Matched before the generic
     arm below, which would call both worth retrying. *)
  | Error
      (Mcp
         { error =
             (Mcp_client.Unsendable _ | Mcp_client.Before_tool_call (Mcp_client.Unsendable _))
             as error
         ; _
         }) ->
    failed_with ~recoverable:false ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:Fun.id (Mcp_client.error_to_string error)
  | Error
      (Mcp
         { error = (Mcp_client.Unsent _ | Mcp_client.Before_tool_call (Mcp_client.Unsent _)) as error
         ; _
         }) ->
    failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Transient)
      ~compose:Fun.id (Mcp_client.error_to_string error)
  | Error (Mcp { error = Mcp_client.Before_tool_call error; _ }) ->
    failed_with ~recoverable:true ~error_class:(Some Agent_core.Types.Deterministic)
      ~compose:(fun detail -> "the tool request was not sent: " ^ detail)
      (Mcp_client.error_to_string error)
  | Error
      (Mcp
         { error =
             ( Mcp_client.Transport _ | Mcp_client.Rpc _
             | Mcp_client.Malformed _ | Mcp_client.Tool_schema_changed
             | Mcp_client.Tool_not_in_catalog ) as error
         ; _
         } as call_error) ->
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
       failed_with ~recoverable:true ~error_class:(Some error_class)
         ~compose:Fun.id detail
     | Outcome_unknown ->
       failed_with
         ~recoverable:false
         ~error_class:(Some Agent_core.Types.Unknown)
         ~compose:(fun detail ->
           Printf.sprintf
             "%s; the request may have reached the service, so whether it applied \
              is unknown: read the service's state before sending it again"
             detail)
         detail)
  in
  { tool_result; model_artifact = !model_artifact; shared_view = !shared_view; shared_images = !shared_images }
;;

let store_tokens ~base_path ~keeper_name ~(provider : Provider.t) ~account
      (tokens : Keeper_oauth_flow.tokens) =
  let places = Provider.places provider ~account in
  let set_env ~name ~value =
    Keeper_secret_projection.set_env_entry ~base_path ~keeper_name
      ~scope:Keeper_secret_projection.Keeper_secret ~name ~value
  in
  (* The refresh token first, and only when the provider rotated it. A
     provider that returns none kept the one already on disk, and writing
     nothing is what keeps it. *)
  let* () =
    match tokens.Keeper_oauth_flow.refresh_token with
    | None -> Ok ()
    | Some refresh_token ->
      Keeper_secret_projection.set_file_entry ~base_path ~keeper_name
        ~scope:Keeper_secret_projection.Keeper_secret
        ~container_path:places.Provider.refresh_file ~value:refresh_token
  in
  let* () =
    set_env ~name:places.Provider.token_env
      ~value:tokens.Keeper_oauth_flow.access_token
  in
  (* A renewal that names no new expiry has not told us this credential is
     younger than the one it replaced. Keeping the old moment would put the
     renewal check against a clock that already ran out and send it back
     every turn; empty says the moment is unknown, which is what stops it. *)
  set_env ~name:places.Provider.expiry_env
    ~value:
      (match tokens.Keeper_oauth_flow.expires_at with
       | None -> ""
       | Some expires_at -> Printf.sprintf "%.0f" expires_at)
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

(* Spend the refresh token now, whatever the stored expiry says. Two callers:
   [renew_if_needed] when the declared window has opened, and the reactive path
   in [run_call] when the endpoint answered 401 -- the only renewal a provider
   that issued no expiry ever gets. *)
let force_refresh_once ~attachment ~token_post ~discover ~base_path ~keeper_name
      ~(provider : Provider.t) ~now () =
  let current () =
    attachment_matches attachment ~base_path ~keeper_name ~provider
    && Keeper_oauth_pending.attachment_current attachment
  in
  let* () = if current () then Ok () else Error (Renew_permanent superseded_operation) in
  let* refresh_token =
    match
      Keeper_secret_projection.read_file_entry ~base_path ~keeper_name
        ~scope:Keeper_secret_projection.Keeper_secret
        ~container_path:(Provider.places provider ~account:(account_of attachment)).Provider.refresh_file
    with
    | Error message -> Error (Renew_permanent message)
    | Ok None ->
      Error
        (Renew_permanent
           "this keeper has no refresh token; attach it to the provider again")
    | Ok (Some value) when String.trim value <> "" -> Ok (String.trim value)
    | Ok (Some _) -> Error (Renew_permanent "this keeper's refresh token file is empty")
  in
  let* discovered =
    match discover ~mcp_url:provider.Provider.mcp_url with
    | Ok discovered -> Ok discovered
    (* Could not reach the discovery hop -- the auth server may answer a moment
       later. *)
    | Error (Keeper_oauth_discovery.Transport _ as err) ->
      Error (Renew_transient (Keeper_oauth_discovery.error_to_string err))
    | Error
        (( Keeper_oauth_discovery.Bad_mcp_url _
         | Keeper_oauth_discovery.Not_published _
         | Keeper_oauth_discovery.Rejected _
         | Keeper_oauth_discovery.Malformed _
         | Keeper_oauth_discovery.Issuer_mismatch _
         | Keeper_oauth_discovery.No_authorization_server _ ) as err) ->
      Error (Renew_permanent (Keeper_oauth_discovery.error_to_string err))
  in
  (* The client this Keeper's login used. The refresh token was issued to that
     client and authorization server and no other; presenting it to a different
     issuer or client is refused (SEP-2352). *)
  let* client_id, client_secret =
    let redeem_error error =
      Renew_permanent (Keeper_oauth_client_store.redeem_error_to_string error)
    in
    match
      Keeper_oauth_client_store.load_binding_record
        ~path:(client_binding_path ~base_path ~keeper_name ~provider_id:provider.id
                 ~account:(account_of attachment))
    with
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
  let* () = if current () then Ok () else Error (Renew_permanent superseded_operation) in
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
      when status = 429 || status >= 500 ->
      Error (Renew_transient (Keeper_oauth_flow.exchange_error_to_string err))
    | Error
        (( Keeper_oauth_flow.Provider_rejected _
         | Keeper_oauth_flow.Malformed_response _
         | Keeper_oauth_flow.State_mismatch
         | Keeper_oauth_flow.Issuer_mismatch _
         | Keeper_oauth_flow.Missing_issuer _ ) as err) ->
      Error (Renew_permanent (Keeper_oauth_flow.exchange_error_to_string err))
  in
  match Keeper_oauth_pending.publish_renewal attachment ~write:(fun () ->
    store_tokens ~base_path ~keeper_name ~provider ~account:(account_of attachment) tokens) with
  | Keeper_oauth_pending.Published attachment ->
      Ok {access_token=tokens.Keeper_oauth_flow.access_token; attachment}
  | Keeper_oauth_pending.Publication_superseded -> Error (Renew_permanent superseded_operation)
  | Keeper_oauth_pending.Publication_failed message -> Error (Renew_permanent message)
;;

type inflight_renewal =
  { attachment : Keeper_oauth_pending.attachment
  ; promise : (credential, renewal_error) result option Eio.Promise.t
  }

let inflight_renewals : inflight_renewal list ref = ref []
let inflight_renewals_mu = Eio.Mutex.create ()

(* Coalesce concurrent Eio fibers refreshing the exact same captured attachment
   revision so a rotating single-use refresh_token is never redeemed twice. *)
let rec force_refresh ~attachment ~token_post ~discover ~base_path ~keeper_name
      ~(provider : Provider.t) ~now () =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio ->
    force_refresh_once ~attachment ~token_post ~discover ~base_path ~keeper_name ~provider ~now ()
  | Eio_guard.Eio_fiber ->
    let action =
      Eio.Mutex.use_ro inflight_renewals_mu (fun () ->
        match
          List.find_opt
            (fun entry -> Keeper_oauth_pending.same_attachment entry.attachment attachment)
            !inflight_renewals
        with
        | Some existing -> `Join existing.promise
        | None ->
          let promise, resolver = Eio.Promise.create () in
          let entry = { attachment; promise } in
          inflight_renewals := entry :: !inflight_renewals;
          `Lead (entry, resolver))
    in
    (match action with
     | `Join promise ->
       (match Eio.Promise.await promise with
        | Some result -> result
        | None ->
          (* Leader fiber was cancelled before settling; retry on this live fiber. *)
          force_refresh ~attachment ~token_post ~discover ~base_path ~keeper_name ~provider ~now ())
     | `Lead (entry, resolver) ->
       let settled = ref false in
       Fun.protect
         ~finally:(fun () ->
           Eio.Cancel.protect (fun () ->
             Eio.Mutex.use_ro inflight_renewals_mu (fun () ->
               inflight_renewals :=
                 List.filter (fun candidate -> candidate != entry) !inflight_renewals);
             if not !settled then Eio.Promise.resolve resolver None))
         (fun () ->
           let result =
             force_refresh_once ~attachment ~token_post ~discover ~base_path
               ~keeper_name ~provider ~now ()
           in
           settled := true;
           Eio.Promise.resolve resolver (Some result);
           result))
;;

let renew_if_needed ~attachment ~token_post ~discover ~base_path ~keeper_name
      ~(provider : Provider.t) ~now ~access_token () =
  let* () =
    if attachment_matches attachment ~base_path ~keeper_name ~provider
       && Keeper_oauth_pending.attachment_current attachment then Ok ()
    else Error (Renew_permanent superseded_operation)
  in
  match provider.Provider.credential_source with
  (* gh owns this credential: it minted the token, it rewrites the file it
     lives in, and masc holds no refresh token to spend. Renewing here would
     mean going to an authorization server about a grant masc never made. *)
  | Provider.Github_cli _ -> Ok {access_token; attachment}
  (* Only a Bearer reaches here, and a no-credential provider never presents
     one; there is nothing of masc's to renew either way. *)
  | Provider.No_credential -> Ok {access_token; attachment}
  (* The operator's bearer carries no expiry masc can read and no refresh
     token; when it is refused, the operator replaces it. *)
  | Provider.Operator_bearer -> Ok {access_token; attachment}
  | Provider.Oauth_exchange ->
  match stored_expires_at ~base_path ~keeper_name ~provider ~account:(account_of attachment) with
  (* No stored expiry means nothing said this token is old. Renewing on a
     guess would spend a refresh token to replace a working credential; the
     reactive path in [run_call] covers a token that turns out to be stale. *)
  | None -> Ok {access_token; attachment}
  | Some expires_at ->
    if not (Keeper_oauth_flow.needs_renewal ~provider ~expires_at ~now)
    then Ok {access_token; attachment}
    else force_refresh ~attachment ~token_post ~discover ~base_path ~keeper_name ~provider ~now ()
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
    interactive host ~current:(current_host_bearer ~config ~keeper_name ~provider ~attachment ~token)
  (* No credential to recheck: the answer stays bound to this attachment only. *)
  | Some host, Anonymous ->
    interactive host ~current:(fun () -> Keeper_oauth_pending.attachment_current attachment)
  | (None, (Bearer _ | Anonymous)) | ((None | Some _), Endpoint _) ->
    Mcp_client.call_tool ~post ~catalog_authority client ~name ~arguments
    |> Result.map_error (fun error -> Mcp_client.Initial_failure error)
;;

let run_call_once ~input ~attachment ~transports ~(config : Workspace.config) ~keeper_name
      ~(provider : Provider.t) ~remote_name ~arguments ~catalog_authority () =
  let base_path = config.Workspace.base_path in
  let { token_post; discover; _ } = transports in
  let ready =
    let* presented =
      Result.map_error (fun message -> Precondition message)
        (presented_for ~config ~keeper_name ~provider ~account:(account_of attachment))
    in
    match presented with
    (* gh on the endpoint owns that login, and a no-credential server has
       none; either way this host holds nothing to renew. *)
    | Endpoint _ | Anonymous -> Ok (presented, attachment)
    | Bearer stored_token ->
      Result.map
        (fun (credential : credential) -> Bearer credential.access_token, credential.attachment)
        (Result.map_error (function
           | Renew_permanent message -> Precondition message
           | Renew_transient message -> Transient_precondition message)
           (renew_if_needed ~attachment ~token_post ~discover ~base_path ~keeper_name ~provider
             (* [Time_compat.now] rather than the raw clock: masc reads time
                through one module so a deterministic boundary has one place to
                look, and the determinism gate flags anything that goes around
                it. *)
             ~now:(Time_compat.now ()) ~access_token:stored_token ()))
  in
  match ready with
  | Error error -> Error error, attachment
  | Ok (presented, attachment) ->
    let credential = credential_place_of presented in
    let result =
      match connect_presented ~transports ~provider presented with
      (* A session that never came up carries proof the call was not sent;
         an error after [call_tool] does not, and the two must stay apart
         because replay reads the phase as the effect's disposition. *)
      | Error error -> Error (Mcp { phase = Session_open; error; credential })
      | Ok (client, post) -> (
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
          Error (Mcp { phase = Tool_call; error; credential }))
    in
    result, attachment
;;

(* A 401 before the tool was sent can refresh and retry. A 401 from the tool
   request itself has an unknown outcome and cannot authorize a replay. *)
let run_call ~transports ~(config : Workspace.config) ~keeper_name
      ~(provider : Provider.t) ~account ~remote_name ~arguments
      ?(catalog_authority = Mcp_client.Unbound) ?input_clock () =
  match Provider.accepts_account provider account with
  (* gh's one login would answer for any name: refused, not sent as it. *)
  | Error reason -> Error (Precondition reason)
  | Ok () ->
  let base_path = config.Workspace.base_path in
  let attachment =
    Keeper_oauth_pending.capture_attachment (Keeper_oauth_pending.for_base_path base_path)
      ~keeper:keeper_name ~provider_id:provider.id ~account
  in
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
  let result, attachment =
    run_call_once ~input ~attachment ~transports ~config ~keeper_name ~provider
      ~remote_name ~arguments ~catalog_authority ()
  in
  match result with
  | (Error (Mcp { phase = Session_open; error = Mcp_client.Unauthorized _; _ })
    | Error (Mcp { error = Mcp_client.Before_tool_call (Mcp_client.Unauthorized _); _ })) as unauthorized -> (
    match provider.Provider.credential_source with
    (* gh owns this credential and rewrites its own file; masc holds no refresh
       token to spend, so a 401 here is genuinely re-attach. A no-credential
       server that answers 401 wants a credential its declaration does not
       name, which no refresh can supply either. An operator's bearer is
       replaced by the operator, not by masc. *)
    | Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer -> unauthorized
    | Provider.Oauth_exchange -> (
      match
        force_refresh ~attachment ~token_post:transports.token_post ~discover:transports.discover
          ~base_path ~keeper_name ~provider ~now:(Time_compat.now ()) ()
      with
      | Error _ -> unauthorized
      | Ok credential ->
        fst (run_call_once ~input ~attachment:credential.attachment ~transports ~config ~keeper_name ~provider
          ~remote_name ~arguments ~catalog_authority ())))
  | (Ok _ | Error (Precondition _ | Transient_precondition _ | Session_record_unwritten _
                  | Input_stopped _)
    | Error (Mcp { phase = Tool_call; error = Mcp_client.Unauthorized _; _ })
    | Error (Mcp { phase = (Session_open | Tool_call)
                 ; error = (Mcp_client.Transport _ | Mcp_client.Unsent _ | Mcp_client.Unsendable _
                           | Mcp_client.Http _ | Mcp_client.Rpc _
                           | Mcp_client.Malformed _ | Mcp_client.Input_required _
                           | Mcp_client.Tool_schema_changed | Mcp_client.Tool_not_in_catalog
                           | Mcp_client.Before_tool_call _)
                 ; _ })) as other -> other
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
  let* presented = presented_for ~config ~keeper_name ~provider ~account in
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
      if Keeper_oauth_pending.attachment_current active_attachment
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
  let* stored_token = match presented_for ~config ~keeper_name ~provider ~account with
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
  let unexpired = observation_expiry ~base_path ~keeper_name ~provider ~account ~now in
  let* () = if unexpired () then Ok () else Error Watch_login_required in
  let current () =
    if not (enabled ()) then false
    else if not (same_bearer ()) then (Keeper_oauth_pending.forget_selection attachment; false)
    else authorized () && unexpired () in
  if current () then Ok (attachment, catalog, stored_token, current) else Error Watch_changed

let catalog_watch_selection ~config ~keeper_name ~provider ~account ~authorized ~now =
  let* attachment, catalog, token, current =
    inspect_catalog_watch ~config ~keeper_name ~provider ~account ~authorized ~now in
  let fingerprint = bearer_fingerprint token in
  let* revision =
    Option.to_result ~none:Watch_changed (Keeper_oauth_pending.select_attachment attachment ~fingerprint) in
  if current () && Keeper_oauth_pending.matches_selection attachment ~revision ~fingerprint
  then Ok (catalog, revision) else Error Watch_changed

let prepare_catalog_watch ~(post : Mcp_client.post) ~config ~keeper_name
    ~provider ~account ~discovered_at ~revision ~authorized ~now =
  let* attachment, catalog, stored_token, active =
    inspect_catalog_watch ~config ~keeper_name ~provider ~account ~authorized ~now in
  let fingerprint = bearer_fingerprint stored_token in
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

let account_parameter = "account"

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
    Ok
      { schema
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
  let account_of (account, _, _) = account in
  let groups =
    List.fold_left
      (fun groups (account, catalog) ->
        List.fold_left
          (fun groups (tool : Mcp_client.tool) ->
            let name = tool.Mcp_client.name in
            let holder = account, catalog.discovered_at, tool in
            match List.assoc_opt name groups with
            | None -> groups @ [ name, (holder, []) ]
            | Some (first, rest) ->
              (* A catalog that lists a name twice: its first entry counts,
                 as a lookup by name would find. *)
              if List.exists
                   (fun held -> Keeper_oauth_account.equal (account_of held) account)
                   (first :: rest)
              then groups
              else
                List.map
                  (fun ((other, _) as group) ->
                    if String.equal other name then name, (first, rest @ [ holder ])
                    else group)
                  groups)
          groups catalog.tools)
      [] catalogs
  in
  List.map
    (fun (_, (first, rest)) ->
      let _, _, tool =
        List.fold_left
          (fun ((_, newest_at, _) as newest) ((_, at, _) as holder) ->
            if Float.compare at newest_at > 0 then holder else newest)
          first rest
      in
      offer ~provider
        ~account_choice:(Named_by_call (account_of first, List.map account_of rest))
        ~tool)
    groups
  |> offering_of
;;

let for_turn ~base_path ~keeper_name =
  (* Read once for the turn, not once per provider. An unreadable switch
     store marks every declared provider unusable rather than offering
     tools an operator may have turned off — the same reading the store
     itself gives an unreadable file. *)
  let switched_off =
    Keeper_identity_switch.disabled_providers_for_keeper ~base_path ~keeper_name
  in
  List.fold_left
    (fun acc declaration ->
      match declaration with
      (* A declaration nobody can read is not this Keeper's problem to
         solve, but a turn that silently offered fewer tools because of it
         would leave nobody able to tell. *)
      | Keeper_oauth_declarations.Unreadable { id; problem } ->
        { acc with unusable = (id, problem) :: acc.unusable }
      | Keeper_oauth_declarations.Declared provider ->
        (match switched_off with
         | Error problem ->
           { acc with unusable = (provider.Provider.id, problem) :: acc.unusable }
         | Ok off when List.mem provider.Provider.id off ->
           (* Switched off by an operator. Not [unusable]: nothing is
              broken, and the identity screen says off while the audit log
              says who and when. Reporting it every turn would be noise
              about a choice. *)
           acc
         | Ok _ ->
           let unusable_as account problem =
             let name =
               if Keeper_oauth_account.is_default account then provider.Provider.id
               else
                 Printf.sprintf "%s as %s" provider.Provider.id
                   (Keeper_oauth_account.to_string account)
             in
             name, problem
           in
           (match
              attached_accounts ~base_path ~keeper_name ~provider_id:provider.Provider.id
            with
            | Error problem ->
              { acc with unusable = (provider.Provider.id, problem) :: acc.unusable }
            | Ok accounts ->
              (* Each account's catalog, read once. One that does not read is
                 reported and left out; the others are still offered. *)
              let catalogs, problems =
                List.fold_left
                  (fun (catalogs, problems) account ->
                    match
                      load ~base_path ~keeper_name ~provider_id:provider.Provider.id ~account
                    with
                    | Ok (Some catalog) -> catalogs @ [ account, catalog ], problems
                    (* Detached between the listing and this read. *)
                    | Ok None -> catalogs, problems
                    | Error problem -> catalogs, unusable_as account problem :: problems)
                  ([], []) accounts
              in
              (* One account or several is the listing's count, not how many
                 catalogs read: with one of two unreadable, a call meant for
                 it must still name an account rather than go to the other. *)
              let offering =
                match accounts, catalogs with
                (* Never attached, or nothing read. *)
                | _, [] -> { offered = []; unusable = [] }
                | [ _ ], [ (account, catalog) ] -> agent_tools ~provider ~account catalog
                | _, _ :: _ -> agent_tools_of_accounts ~provider catalogs
              in
              { offered = acc.offered @ offering.offered
              ; unusable =
                  List.rev_append offering.unusable (List.rev_append (List.rev problems) acc.unusable)
              })))
    { offered = []; unusable = [] }
    (Keeper_oauth_declarations.all ())
  |> fun acc -> { acc with unusable = List.rev acc.unusable }
;;
