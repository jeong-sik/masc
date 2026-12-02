(** MASC Authentication & Authorization Module *)

open Masc_domain

(* Crypto utilities, file I/O, config, credential CRUD, token
   verification. *)

include Auth_credential_base
include Auth_credential_token

module Credential_batch = Auth_credential_batch_projection

let keeper_credential_write_authority config ~credentials ~agent_name stored
    (credential : agent_credential) =
  let open Result.Syntax in
  let refused detail = Error (System (System_error.ValidationError
      (Printf.sprintf "Keeper credential storage authority for %s: %s" agent_name detail))) in
  if not (String.equal credential.agent_name agent_name) then
    refused "requested name is not the credential's canonical owner"
  else
    (* A noncanonical UUID on an unselected owner can still alias this write
       target on a case-insensitive store, including before either file exists. *)
    let* () = List.fold_left (fun checked (owner_stored, owner) ->
      let* () = checked in
      let* _target = credential_owned_uuid_target ~leaf_policy:Follow_regular_symlink config owner.agent_name owner_stored owner in
      Ok ()) (Ok ()) credentials in
    let* _target = credential_owned_uuid_target ~leaf_policy:Follow_regular_symlink config agent_name stored credential in
    match credential.id with
    | None -> Ok ()
    | Some id ->
        if String.equal (credential_uuid_file config id) (credential_file config agent_name) then
          refused "UUID payload and named credential share a path"
        else if List.exists (fun (_, (owner : agent_credential)) ->
          not (String.equal owner.agent_name agent_name)
          && Option.equal Credential_id.equal owner.id credential.id) credentials then
          refused "another current owner has the same UUID"
        else Ok ()
;;

let ensure_keeper_credential_in_transaction
    ?(export_env = true)
    ((Credential_transaction config) as transaction) ~credentials ~find_token ~agent_name =
  let create_fresh_keeper_token transaction existing =
    let raw_token = generate_token () in
    let id, agent_id =
      match existing with
      | Some cred ->
        ( (match cred.id with
           | Some id -> id
           | None -> Credential_id.generate ())
        , cred.agent_id )
      | None -> Credential_id.generate (), None
    in
    let cred =
      { id = Some id
      ; agent_id
      ; agent_name
      ; token = sha256_hash raw_token
      ; role = Worker
      ; created_at = now_iso ()
      ; expires_at = None
      }
    in
    let open Result.Syntax in
    let* () = keeper_credential_write_authority config ~credentials ~agent_name
        (Stored_credential cred) cred in
    publish_file_backed_credential_in_transaction transaction cred ~raw_token
    |> Result.map_error file_backed_publication_error
    |> Result.map (fun () -> raw_token, cred)
  in
    let open Result.Syntax in
    let* present = credential_path_exists (credential_file config agent_name) in
    let* () = if not present then Ok () else
      let* stored = read_stored_credential ~leaf_policy:Follow_regular_symlink config agent_name (credential_file config agent_name) in
      let* resolved = resolve_stored_credential ~leaf_policy:Follow_regular_symlink config agent_name stored in
      match resolved with
      | None -> Error (System (System_error.ValidationError
          (Printf.sprintf "Keeper credential storage authority for %s cannot be resolved" agent_name)))
      | Some credential -> keeper_credential_write_authority config ~credentials ~agent_name stored credential in
    let* current = current_credential_in_transaction transaction agent_name in
    let* raw = raw_token_in_transaction transaction agent_name in
    let* () = match current, raw with
      | Some credential, Some raw_token
        when constant_time_string_equal credential.token (sha256_hash raw_token) ->
          validate_file_backed_bearer raw_token
      | Some _, Some _ | Some _, None | None, Some _ | None, None -> Ok () in
    let* _internal = credential_read_result (fun () -> ensure_internal_keeper_token ~export_env config) in
    match current, raw with
    | Some credential, Some raw_token
      when constant_time_string_equal credential.token (sha256_hash raw_token) ->
      (match find_token ~token:raw_token with
       | Ok credential when String.equal credential.agent_name agent_name -> Ok (raw_token, credential)
       | Ok _ | Error (Auth _) -> create_fresh_keeper_token transaction current
       | (Error (Task _) as error) | (Error (Agent _) as error) | (Error (System _) as error) -> error)
    | Some _, Some _ | Some _, None | None, Some _ | None, None ->
      create_fresh_keeper_token transaction current
;;

let ensure_keeper_credential ?(export_env = true) config ~agent_name =
  with_credential_transaction config (fun transaction ->
    let open Result.Syntax in
    let* snapshot = credential_store_snapshot_in_transaction ~leaf_policy:Follow_regular_symlink transaction in
    ensure_keeper_credential_in_transaction ~export_env transaction ~agent_name
      ~credentials:snapshot.current_credentials
      ~find_token:(find_static_credential_in_transaction ~leaf_policy:Follow_regular_symlink transaction))
  |> Result.join
;;

let ensure_keeper_credentials ?(export_env = true) config ~agent_names =
  with_credential_transaction config (fun transaction ->
    let open Result.Syntax in
    let* snapshot = credential_store_snapshot_in_transaction ~leaf_policy:Follow_regular_symlink transaction in
    let admitted_shared, current = Credential_batch.admit snapshot.current_credentials in
    let rec sync current = function
      | [] -> []
      | agent_name :: rest ->
        let find_token ~token =
          if Credential_batch.was_shared admitted_shared (sha256_hash token) then
            Error (Auth (Auth_error.InvalidToken "Credential bearer was shared at batch admission"))
          else find_static_credential_with_lookup
              ~lookup:(Credential_batch.owners_for_hash current) ~token in
        let result = ensure_keeper_credential_in_transaction ~export_env transaction ~agent_name
            ~credentials:(Credential_batch.ownership current)
            ~find_token in
        (agent_name, result) ::
        (match result with
         | Ok (_, credential) ->
             let stored = match credential.id with
               | None -> Stored_credential credential
               | Some id -> Stored_redirect (credential_uuid_file config id) in
             sync (Credential_batch.published current ~stored credential) rest
         | Error _ ->
             (* Preflight failures leave other Keepers independent. After any
                failure, re-read admitted authority before deciding whether
                the remaining names can safely use a rebuilt index. *)
             (match credential_store_snapshot_in_transaction ~leaf_policy:Follow_regular_symlink transaction with
              | Error error -> List.map (fun name -> name, Error error) rest
              | Ok snapshot ->
                  sync (Credential_batch.refreshed snapshot.current_credentials) rest)) in
    Ok (sync current agent_names))
  |> Result.join
;;

(* ============================================ *)
(* Authorization                                *)
(* ============================================ *)

(** Check if agent has permission for an action *)
let verify_optional_token config ~agent_name ~token
  : (agent_credential option, masc_error) result
  =
  match token with
  | None -> Ok None
  | Some raw ->
    (match verify_token config ~agent_name ~token:raw with
     | Ok cred -> Ok (Some cred)
     | Error e -> Error e)
;;

(** Verify a caller-presented secret against the workspace root secret
    minted once by [init_workspace_secret] (and shown to the operator at
    that time). This is the only proof-of-possession the bootstrap/recovery
    grace below accepts.

    Compares against [cached_hash] (the [auth_config.workspace_secret_hash]
    the caller already loaded via [load_auth_config]/[resolve_role_with_
    auth_config]) instead of re-reading [workspace_secret_file] on every
    call - this sits on the hot path for every authenticated request, and a
    per-call blocking read can raise on a permission error or a partial
    write, turning an auth check into a request failure. Falls back to a
    guarded on-disk read only when the config predates the cache (or a
    concurrent write raced this read); that read fails closed (verification
    fails) rather than raising. *)
let verify_workspace_secret config ~cached_hash secret : bool =
  let hash = sha256_hash secret in
  match cached_hash with
  | Some stored_hash -> constant_time_string_equal hash stored_hash
  | None ->
    (match read_regular_auth_file (workspace_secret_file config) with
     | Error _ -> false
     | Ok content -> constant_time_string_equal hash (String.trim content))
;;

(** Resolve the effective role for an agent from auth context.
    Returns Error for invalid tokens (no silent downgrade). *)
let resolve_role_with_auth_config config ~auth_cfg ~agent_name ~token
  : (agent_role, masc_error) result
  =
  if not auth_cfg.enabled
  then Ok Admin (* Auth disabled = full access *)
  else if
    match token with
    | Some raw ->
      verify_workspace_secret config ~cached_hash:auth_cfg.workspace_secret_hash raw
    | None -> false
  then
    (* Recovery grace: presenting the workspace secret proves possession of
       the root credential minted at [enable_auth] time, so the caller can
       always regain admin access when the bootstrap admin's own token has
       expired or been lost (BUG-025's circular permission deadlock). *)
    Ok Admin
  else if
    match token with
    | Some raw -> verify_internal_keeper_token config ~token:raw
    | None -> false
  then Ok Worker
  else (
    match verify_optional_token config ~agent_name ~token with
    | Error e -> Error e
    | Ok (Some cred) -> Ok cred.role
    | Ok None ->
      if auth_cfg.require_token
      then Error (Auth (Auth_error.Unauthorized
        { reason = Missing_token; message = "Token required" }))
      else
        (* Optional-token mode: anonymous callers are non-admin workers. *)
        Ok Worker)
;;

let resolve_role config ~agent_name ~token : (agent_role, masc_error) result =
  let auth_cfg = load_auth_config config in
  resolve_role_with_auth_config config ~auth_cfg ~agent_name ~token
;;

type resolved_bearer =
  | Internal_keeper_bearer
  | Token_credential of token_credential

let internal_keeper_bearer config ~token =
  if verify_internal_keeper_token config ~token then Some Internal_keeper_bearer else None
;;

let token_credential_bearer credential = Token_credential credential

(* The role [resolve_role_with_auth_config] gives a
   bearer that was already resolved, without resolving it again.

   The caller has read the auth store once to learn whether [token] is the
   internal Keeper token, and if not, which credential holds it.
   [resolve_role_with_auth_config] read the same files again for the same
   answers. Each read is a round trip through a system thread and the owner
   domain; on 2026-11-16, with the host's load average near 500, one MCP
   [initialize] spent 31.5 s authenticating its bearer and Claude Code gave
   up after 10 s.

   The checks run in the same order. Auth off and the workspace secret are
   asked here, as before. The internal-token answer stands in for the second
   hash read. A static bearer's credential was matched against its owner's
   current file field by field, role and expiry included, which is the file
   [verify_token] would read again. An OAuth access record goes through
   [verify_token] as before: its owner's static file can refuse it. As with
   the reads before, nothing locks the files between this answer and its
   use. A credential that is replaced, edited, or reaches its expiry after
   the lookup read it is judged by the next request: the second read used
   to catch a change that landed between the two reads, a window as long as
   the reads themselves. *)
let resolve_role_of_resolved_bearer config ~auth_cfg ~token resolved
  : (agent_role, masc_error) result
  =
  if not auth_cfg.enabled
  then Ok Admin
  else if verify_workspace_secret config ~cached_hash:auth_cfg.workspace_secret_hash token
  then Ok Admin
  else (
    match resolved with
    | Internal_keeper_bearer -> Ok Worker
    | Token_credential (Static_bearer credential) -> Ok credential.role
    | Token_credential (Oauth_access credential) ->
      Result.map
        (fun (verified : agent_credential) -> verified.role)
        (verify_token config ~agent_name:credential.agent_name ~token))
;;

let authorize_permission_for_role ~agent_name ~role ~permission
  : (unit, masc_error) result
  =
  if has_permission role permission
  then Ok ()
  else
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = permission_to_string permission }))
;;

let check_permission config ~agent_name ~token ~permission : (unit, masc_error) result =
  match resolve_role config ~agent_name ~token with
  | Error e -> Error e
  | Ok role -> authorize_permission_for_role ~agent_name ~role ~permission
;;

(* Who a request is, decided once at the door.

   [admit_request] reads a bearer the way the HTTP door has: the internal
   Keeper token with the Keeper name its header gives, or else the
   credential that holds the token, and then the role
   [resolve_role_of_resolved_bearer] gives it. The answer is a value, so a
   later layer can take it instead of reading the token again
   (RFC-a-request-reads-its-bearer-once-at-the-door).

   #51752 cut the door's old ['a option] answer to [unit] because it
   promised a [Some] that never came, and asked for a closed variant once a
   caller needed to tell "a credential was checked" from "none was needed".
   [request_principal] is that variant. It is private, so a value always
   stands for an admission that ran. *)
type request_principal =
  | Auth_off
  | Anonymous
  | Bearer of
      { agent_name : string
      ; role : agent_role
      ; pat_binding : Authz_types.Pat_binding.t
      ; resolved : resolved_bearer
      ; token : string
      }

type admission_refusal =
  | Token_required
  | Bearer_refused of masc_error

let request_principal_of_auth_gate
    ~agent_name
    ~role
    ~pat_binding
    ~binding_id =
  let credential =
    { id = None
    ; agent_id = None
    ; agent_name
    ; token = binding_id
    ; role
    ; created_at = ""
    ; expires_at = None
    }
  in
  Bearer
    { agent_name
    ; role
    ; pat_binding
    ; resolved = Token_credential (Auth_credential_token.static_bearer_of_verified credential)
    ; token = ""
    }
;;

let identify_bearer config ~token ~internal_keeper_agent
  : (string * resolved_bearer, masc_error) result
  =
  match internal_keeper_bearer config ~token with
  | Some internal ->
    (match internal_keeper_agent with
     | Some agent_name -> Ok (agent_name, internal)
     | None ->
       Error
         (Auth
            (Auth_error.Unauthorized
               { reason = Missing_token
               ; message = "Internal keeper auth requires x-masc-keeper-name header."
               })))
  | None ->
    Result.map
      (fun credential ->
        ( (token_credential_agent_credential credential).agent_name
        , token_credential_bearer credential ))
      (find_token_credential config ~token)
;;

let admit_request config ~auth_cfg ~token ~internal_keeper_agent
  : (request_principal, admission_refusal) result
  =
  if not auth_cfg.enabled
  then Ok Auth_off
  else (
    match token with
    | None -> if auth_cfg.require_token then Error Token_required else Ok Anonymous
    | Some token ->
      (match identify_bearer config ~token ~internal_keeper_agent with
       | Error error -> Error (Bearer_refused error)
       | Ok (agent_name, resolved) ->
         (match resolve_role_of_resolved_bearer config ~auth_cfg ~token resolved with
          | Error error -> Error (Bearer_refused error)
          | Ok role ->
            Ok
              (Bearer
                 { agent_name
                 ; role
                 ; pat_binding = Authz_types.Pat_binding.Not_pat
                 ; resolved
                 ; token
                 }))))
;;

let pat_effect_of_permission : permission -> Authz_types.Effect.t option = function
  | CanReadState -> Some Authz_types.Effect.Read_state
  | CanAddTask
  | CanClaimTask
  | CanCompleteTask
  | CanBroadcast
  | CanVote
  | CanPlayMachine -> Some Authz_types.Effect.Use_tool
  | CanInit
  | CanReset
  | CanAdmin
  | CanReadShared -> None
;;

let authorize_permission_for_pat_binding ~agent_name ~pat_binding ~permission
  : (unit, masc_error) result
  =
  match pat_binding with
  | Authz_types.Pat_binding.Not_pat -> Ok ()
  | Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    (match pat_effect_of_permission permission with
     | None ->
       Error
         (Auth
            (Auth_error.Forbidden
               { agent = agent_name; action = permission_to_string permission }))
     | Some effect_ ->
       if
         Authz_types.Effect_scope.mem
           effect_
           scope.Authz_types.Authorization_scope.allowed_effects
       then Ok ()
       else
         Error
           (Auth
              (Auth_error.Forbidden
                 { agent = agent_name
                 ; action =
                     Printf.sprintf
                       "%s (PAT scope lacks %s)"
                       (permission_to_string permission)
                       (Authz_types.Effect.to_string effect_)
                 })))
;;

let unknown_tool_class tool_name =
  if String.trim tool_name = "" then "empty" else "external"
;;

let record_strict_unknown_tool_denial ~agent_name ~tool_name =
  Auth_metric_store.inc_counter
    Auth_metric_store.metric_auth_strict_unknown_tool_denials
    ~labels:[ "agent_name", agent_name; "tool_class", unknown_tool_class tool_name ]
    ()
;;

(** Each registered tool requires its catalog-owned typed permission; every
    unregistered name is forbidden, whatever its prefix. *)
let authorize_tool_for_role ~agent_name ~role ~tool_name : (unit, masc_error) result =
  match Tool_catalog.registered_metadata tool_name with
  | Some metadata ->
    if has_permission role metadata.required_permission
    then Ok ()
    else Error (Auth (Auth_error.Forbidden { agent = agent_name; action = tool_name }))
  | None ->
    let () = record_strict_unknown_tool_denial ~agent_name ~tool_name in
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = "use unregistered tool: " ^ tool_name }))
;;

let authorize_tool_for_principal ~agent_name ~role ~pat_binding ~tool_name
  : (unit, masc_error) result
  =
  match Tool_catalog.registered_metadata tool_name with
  | Some metadata ->
    if not (has_permission role metadata.required_permission)
    then Error (Auth (Auth_error.Forbidden { agent = agent_name; action = tool_name }))
    else
      authorize_permission_for_pat_binding
        ~agent_name
        ~pat_binding
        ~permission:metadata.required_permission
  | None ->
    let () = record_strict_unknown_tool_denial ~agent_name ~tool_name in
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = "use unregistered tool: " ^ tool_name }))
;;

(** Resolves the caller role, then checks it against the tool's catalog
    permission. Invalid/expired tokens are rejected (not silently
    downgraded). *)
let authorize_tool config ~agent_name ~token ~tool_name : (unit, masc_error) result =
  match resolve_role config ~agent_name ~token with
  | Error e -> Error e
  | Ok role -> authorize_tool_for_role ~agent_name ~role ~tool_name
;;

(* ============================================ *)
(* High-level auth operations                   *)
(* ============================================ *)

(** Enable authentication for a workspace.
    Creates a bootstrap admin token for the enabling agent to prevent
    circular permission deadlock (BUG-025). *)
let enable_auth config ~require_token ~agent_name : string * string option =
  let secret = init_workspace_secret config in
  let cfg = load_auth_config_uncached config in
  save_auth_config config { cfg with enabled = true; require_token };
  let bootstrap_token =
    if agent_name <> ""
    then (
      write_initial_admin config agent_name;
      match create_token config ~agent_name ~role:Admin with
      | Ok (token, _cred) -> Some token
      | Error e ->
        Log.Auth.warn
          "[enable_auth] bootstrap token creation failed for %s: %s"
          agent_name
          (Masc_domain.show_masc_error e);
        None)
    else None
  in
  secret, bootstrap_token
;;

(** Disable authentication *)
let disable_auth config =
  let cfg = load_auth_config_uncached config in
  save_auth_config config { cfg with enabled = false };
  let file = initial_admin_file config in
  if Sys.file_exists file then Sys.remove file
;;

(** Check if auth is enabled *)
let is_auth_enabled config : bool =
  let cfg = load_auth_config config in
  cfg.enabled
;;
