type owner_keeper_identity = string * string option

type direct_call_authority =
  | Catalog_policy
  | Restricted_profile

type t = {
  agent_name : string;
  agent_name_is_ephemeral : bool;
      (** Ephemerality of [agent_name] decided from the carried origin
          (the re-tagged [minted_name] after the auth-token fallback),
          for the resolved-name cache to store without a substring
          re-probe. Computed before [resolve_explicit_bound_alias],
          which only rewrites [Stable] (explicit) names — those carry
          [false], and a [false] bit re-derives correctly on read-back,
          so the pre-alias computation stays behavior-exact. *)
  bearer : Auth.request_principal;
      (** The caller [Auth_gate] admitted
          (RFC a-request-reads-its-bearer-once-at-the-door, D5). The
          executor takes its credential and role instead of reading a
          token again. *)
  has_explicit_agent_name : bool;
  owner_keeper_identity : owner_keeper_identity option;
  mode_gate_error : string option;
}

let caller_agent_name_from_arguments arguments =
  let nonempty_nonunknown key =
    match Safe_ops.json_string_opt key arguments with
    | Some value ->
        let value = String.trim value in
        if value <> "" && value <> "unknown" then
          Some value
        else
          None
    | None -> None
  in
  (* HTTP and stdio write the admitted credential's name under this key
     into every [tools/call] (Mcp_actor_injection). *)
  match nonempty_nonunknown Mcp_actor_injection.caller_key with
  | Some _ as value -> value
  | None -> None

let without_caller_marker = function
  | `Assoc fields ->
      `Assoc
        (List.filter
           (fun (key, _) -> not (String.equal key Mcp_actor_injection.caller_key))
           fields)
  | arguments -> arguments

let direct_call_block_message name =
  Printf.sprintf
    "Tool '%s' is hidden from the default tool surface and not callable directly."
    name

(* Who a credential acts for when a Goal row names the caller. A Worker
   credential is a Keeper's when a Keeper meta file names its owner, the rule
   [lane_access_for_caller] keeps. Unlike [resolve_owner_keeper_identity], a
   registry that cannot be read is an error here, and a meta file this binary
   does not decode still names its Keeper: either way the row would otherwise
   name a Keeper's action as a person's. *)
let credential_caller ~(config : Workspace_utils_backend_setup.config) ~role ~principal
    ~credential_owner ~agent_name =
  let principal_caller () =
    match principal with
    | Authz_types.Principal.Human _ -> Goal_event_row.Person agent_name
    | Authz_types.Principal.Service _ -> Goal_event_row.Service agent_name
  in
  match role with
  | Masc_domain.Admin | Masc_domain.Player -> Ok (principal_caller ())
  | Masc_domain.Worker ->
    (match Keeper_meta_store.read_meta_presence config credential_owner with
     | Ok (Keeper_meta_store.Meta_present _ | Keeper_meta_store.Meta_not_current _) ->
       Ok (Goal_event_row.Keeper (String.trim credential_owner))
     | Ok Keeper_meta_store.Meta_absent -> Ok (principal_caller ())
     | Error detail -> Error detail)

let resolve_owner_keeper_identity config owner_name =
  match String.trim owner_name with
  | "" -> None
  | owner_name -> (
      match Keeper_meta_store.read_meta_resolved config owner_name with
      | Ok (Some (resolved_name, meta)) ->
          Some (resolved_name, Option.map Keeper_id.Uid.to_string meta.keeper_id)
      | Ok None | Error _ -> None)

(** A resolved caller name tagged with the origin decided at mint time.

    Replaces [Client_name_kind], a standalone string classifier whose
    [is_transient name = String.starts_with name ~prefix:"agent-" ||
    Nickname.is_dictionary_generated_nickname name] re-derived a name's
    origin at auth-fallback read time. The cache and
    [Client_identity.from_mcp_params] launder a known-system-ephemeral
    ["agent-…"] origin into a bare [string], so by read time the origin
    is gone and only a substring probe could recover it. Carrying the
    origin from where the name is minted lets the gate match a typed
    value instead.

    - [Stable] — caller supplied [_agent_name]; a stable identity.
    - [Ephemeral] — system-minted (own generated ["agent-…"] fallback,
      a [`System_fallback] identity, or a cached ephemeral name).
    - [Resolved_external] — a name that did not originate in this
      process as a fallback: a cached non-ephemeral name, or a
      [`Supplied] session identity that the current call's marker did not
      name. The marker names no one when it is absent, or when it is the
      literal "unknown", which [caller_agent_name_from_arguments] reads as
      absent while [Client_identity.from_mcp_params] keeps it. It must not
      be reclassified by
      string shape, because that rewrites explicit generated aliases to
      the bearer-token owner. *)
type minted_name =
  | Stable of string
  | Ephemeral of string
  | Resolved_external of string

let minted_name_to_string = function
  | Stable s | Ephemeral s | Resolved_external s -> s

let resolve_initial_agent_name ~identity ~cached_resolved_agent ~explicit_agent_name =
  let identity_session_prefix =
    let len = min 8 (String.length identity.Client_identity.session_key) in
    if len = 0 then
      "anon"
    else
      String.sub identity.session_key 0 len
  in
  let generated_fallback_agent_name =
    Printf.sprintf "agent-%s" identity_session_prefix
  in
  match explicit_agent_name with
  | Some agent_name -> Stable agent_name
  | None -> (
      match cached_resolved_agent with
      | Some (cached, true) -> Ephemeral cached
      | Some (cached, false) -> Resolved_external cached
      | None ->
          if identity.Client_identity.agent_name <> "" then (
            match identity.Client_identity.agent_name_origin with
            | `System_fallback -> Ephemeral identity.Client_identity.agent_name
            | `Supplied -> Resolved_external identity.Client_identity.agent_name)
          else
            (* Own generated ["agent-%s"] fallback: system-minted. *)
            Ephemeral generated_fallback_agent_name)

(** Gate for the silent auth-token fallback: should a token resolve
    replace this minted name?

    Total match over [minted_name] — no [_ ->] wildcard, no standalone
    string classifier. Reproduces the old
    [(not has_explicit_agent_name)
     && (String.starts_with agent_name ~prefix:"agent-"
         || Nickname.is_dictionary_generated_nickname agent_name)]:

    - [Stable _] — caller supplied [_agent_name] ([has_explicit] was
      true), so the old [(not has_explicit)] guard was already [false].
      → [false].
    - [Ephemeral _] — system-minted (own ["agent-…"] fallback /
      [`System_fallback] identity / cached ephemeral). The old code
      reached these with [has_explicit = false] and they always matched
      [starts_with "agent-"] (the generated fallback) or were the
      laundered ephemeral origin. → [true].
    - [Resolved_external _] — a [`Supplied] session identity or a
      cached non-ephemeral name. Do not re-run the old string
      classifier here; explicit generated aliases are still explicit
      external identities and must not be silently rewritten by a bearer
      token. *)
let minted_name_is_transient = function
| Stable _ -> false
| Ephemeral _ -> true
| Resolved_external _ -> false

(** Apply the auth fallback, returning a re-tagged [minted_name].

    [owner] is who holds the bearer: the owner of the credential the gate's
    verdict names. {!resolve} reads it once for this fallback, the
    keeper-owner projection and the alias guard, so the three cannot
    disagree.

    A transient name re-tags to [Resolved_external owner], NOT the stale
    [Ephemeral]. This is load-bearing for the cache bit: the ephemerality
    cached at the write site is [minted_name_is_transient] of THIS result,
    so a system placeholder the owner replaces caches the owner's
    transience, not the placeholder's. Any other name returns unchanged. *)
let resolve_auth_fallback_agent_name ~owner (minted : minted_name) : minted_name =
  if minted_name_is_transient minted then Resolved_external owner else minted

(** May the workspace display alias rewrite this caller name?

    [Workspace.resolve_agent_name] answers "which agent record should this
    name display as" by scanning [agents_dir] for the first file whose name
    starts with [agent_name ^ "-"]. That is a display-layer lookup over a
    directory listing, and it happily maps one identity onto an unrelated
    record that merely shares the prefix — with no [dashboard.json] record
    present, ["dashboard"] resolves to ["dashboard-admin-deft-cobra"].

    The resolved name is then the agent the call acts as. When it fed a
    token check, a caller holding the dashboard's own valid credential was
    authorized as a different agent and rejected with
    [InvalidToken "Token mismatch"].

    The admitted credential is the authority on who the caller is. The
    display alias may only rewrite a name that credential does not already
    own. *)
let alias_may_rewrite_identity ~credential_owner ~agent_name =
  not (String.equal credential_owner agent_name)

(** The authorization subject for this call: [agent_name], put through the
    display alias only where {!alias_may_rewrite_identity} allows it.
    [resolve_alias] is the workspace lookup, injected so the ordering between
    the guard and the lookup is testable without a live workspace. *)
let resolve_identity_alias ~credential_owner ~resolve_alias agent_name =
  if alias_may_rewrite_identity ~credential_owner ~agent_name then
    resolve_alias agent_name
  else
    agent_name

let resolve_explicit_bound_alias ~config ~workspace_initialized ~log_mcp_exn
    ~has_explicit_agent_name agent_name =
  if has_explicit_agent_name && not (Nickname.is_generated_nickname agent_name)
  then (
    let resolved = Workspace.resolve_agent_name config agent_name in
    if resolved <> agent_name then (
      try
        if workspace_initialized () then (
          try
            if Workspace.is_agent_session_bound config ~agent_name:resolved then
              resolved
            else
              agent_name
          with
          | Eio.Cancel.Cancelled _ as e -> raise e
          | exn ->
              log_mcp_exn ~label:"is_agent_session_bound" exn;
              agent_name)
        else
          agent_name
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn ->
          log_mcp_exn ~label:"resolve_explicit_bound_alias" exn;
          agent_name)
    else
      agent_name)
  else
    agent_name

let resolve ~(config : Workspace_utils_backend_setup.config) ~tool_name ~arguments ~identity
    ~cached_resolved_agent ~bearer ~direct_call_authority ~workspace_initialized
    ~log_mcp_exn =
  let explicit_agent_name = caller_agent_name_from_arguments arguments in
  let has_explicit_agent_name = Option.is_some explicit_agent_name in
  let minted_name =
    resolve_initial_agent_name ~identity ~cached_resolved_agent ~explicit_agent_name
  in
  (* Who holds the bearer: the owner of the credential the gate's verdict
     names. It answers the keeper-owner projection, the alias guard and the
     auth fallback below. *)
  let credential_owner = bearer.Auth.credential.Masc_domain.agent_name in
  let owner_keeper_identity =
    resolve_owner_keeper_identity config credential_owner
  in
  let mode_gate_error =
    if
      match direct_call_authority with
      | Restricted_profile -> false
      | Catalog_policy -> not (Tool_catalog.allow_direct_call tool_name)
    then
      Some (direct_call_block_message tool_name)
    else
      None
  in
  let resolved_minted =
    resolve_auth_fallback_agent_name ~owner:credential_owner minted_name
  in
  (* Ephemerality is decided here, from the carried/re-tagged origin —
     not re-derived from the string later. [resolve_explicit_bound_alias]
     can only rewrite [Stable] (explicit) names, which are non-ephemeral,
     so computing the bit before it is behavior-exact. *)
  let agent_name_is_ephemeral = minted_name_is_transient resolved_minted in
  (* Lower the typed minted name to a [string] once, after the gate
     decision. The record field [agent_name] stays a [string]. *)
  let agent_name = minted_name_to_string resolved_minted in
  let agent_name =
    resolve_identity_alias
      ~credential_owner
      ~resolve_alias:
        (resolve_explicit_bound_alias ~config ~workspace_initialized
           ~log_mcp_exn ~has_explicit_agent_name)
      agent_name
  in
  {
    agent_name;
    agent_name_is_ephemeral;
    bearer;
    has_explicit_agent_name;
    owner_keeper_identity;
    mode_gate_error;
  }
