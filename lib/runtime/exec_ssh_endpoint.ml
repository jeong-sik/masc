(** SSH remote execution endpoint registry entry (Phase 1 SSH lane).

    One [t] per [\[exec.ssh.endpoints.<name>\]] table in runtime.toml.
    The registry is parsed by {!Runtime_toml} into
    {!Runtime_schema.config.exec_ssh_endpoints}; keeper dispatch (Phase 1
    task 6) resolves a keeper TOML [remote_endpoint] name against it and an
    unknown name is a config-load error. *)

(* The two file defaults are resolved at parse time (where the endpoint name
   is in scope) as paths RELATIVE to the workspace base path, with the name
   substituted. [Runtime_toml] is deliberately base-agnostic — credential
   [file] paths are likewise carried verbatim — so the registry stores the
   same relative form rather than resolving against [Config_dir_resolver]
   here. Consumers join them onto the workspace base (or
   [Config_dir_resolver.masc_root]). *)
let credentials_dir = Filename.concat Common.masc_dirname "ssh"

let default_identity_file ~name =
  Filename.concat credentials_dir (Printf.sprintf "%s.key" name)
;;

let default_known_hosts_file ~name =
  Filename.concat credentials_dir (Printf.sprintf "known_hosts.d/%s" name)
;;

let public_key_file identity_file = identity_file ^ ".pub"

let default_port = 22
let default_connect_timeout_sec = 10
let default_max_concurrent_sessions = 8

let validate_destination ~host ~user =
  let validate kind value =
    if value = ""
    then Error (Printf.sprintf "remote_ssh_endpoint_invalid: %s must not be empty" kind)
    else if value.[0] = '-'
    then
      Error
        (Printf.sprintf
           "remote_ssh_endpoint_invalid: %s must not begin with '-' (OpenSSH option injection)"
           kind)
    else if String.contains value '@'
    then
      Error
        (Printf.sprintf
           "remote_ssh_endpoint_invalid: %s must not contain '@'"
           kind)
    else if
      String.exists
        (fun c ->
          let code = Char.code c in
          code <= 0x20 || code = 0x7f)
        value
    then
      Error
        (Printf.sprintf
           "remote_ssh_endpoint_invalid: %s must not contain whitespace or control bytes"
           kind)
    else Ok ()
  in
  match validate "host" host with
  | Error _ as error -> error
  | Ok () -> validate "user" user
;;

type tenant =
  { tenant_id : string
  ; remote_home : string
  ; corporation_id : string option
  ; shim_path : string
  ; shim_config : string
  }
[@@deriving show, eq]

type channel =
  | Shell
  | Firecracker_pool of { default_for_new_keepers : bool }
[@@deriving show, eq]

type t =
  { name : string  (** Registry key — the [<name>] in the table header. *)
  ; channel : channel
  ; host : string  (** Remote host (required). *)
  ; user : string  (** Remote unix user (required). *)
  ; port : int  (** ssh port. Default {!default_port}. *)
  ; identity_file : string
    (** Dedicated key — a path *reference*; key material lives at 0600 under
        [<base>/.masc/ssh/] per [config/identity/] conventions. Default
        [<base>/.masc/ssh/<name>.key], stored base-relative. *)
  ; known_hosts_file : string
    (** Pinned host keys (public; may be committed). Default
        [<base>/.masc/ssh/known_hosts.d/<name>], stored base-relative. *)
  ; remote_root : string  (** Base playground root from the declaration. *)
  ; tenant : tenant option
      (** Optional user-space shim and tenant workspace namespace. *)
  ; connect_timeout_sec : int
    (** Maps to ssh [ConnectTimeout]. Default {!default_connect_timeout_sec}. *)
  ; max_concurrent_sessions : int
    (** Concurrent SSH requests admitted for this endpoint across Keepers.
        They share one connection. Default
        {!default_max_concurrent_sessions}. *)
  ; env_allowlist : string list
    (** Request env names allowed to cross the wire. Default [[]]. *)
  ; private_home : bool
    (** The operator's declaration that this account's home is the keeper's
        alone. Default [false]. *)
  ; allowed_paths : string list
    (** Extra endpoint-side roots an Execute command on this endpoint may
        name, beyond the keeper workdir and [/tmp]. Each entry is absolute
        and normalized (no empty, [.] or [..] segment, not [/]); the parser
        refuses anything else. Default [[]]. *)
  }
[@@deriving show, eq]

let creation_default endpoints =
  let selected endpoint =
    match endpoint.channel with
    | Shell -> false
    | Firecracker_pool { default_for_new_keepers } -> default_for_new_keepers
  in
  match List.filter selected endpoints with
  | [] -> Ok None
  | [ endpoint ] -> Ok (Some endpoint)
  | _ :: _ :: _ -> Error "only one workspace pool can be the default for new Keepers"
;;

let make_tenant ~endpoint_name ~tenant_id ~remote_home ~corporation_id =
  let open Result.Syntax in
  let* tenant_id = Sandbox_tenancy.validate_slug ~label:"tenant_id" tenant_id in
  let* remote_home =
    Sandbox_tenancy.validate_remote_abs_dir ~label:"tenant_remote_home" remote_home
  in
  let* corporation_id =
    match corporation_id with
    | None -> Ok None
    | Some id ->
      Sandbox_tenancy.validate_slug ~label:"tenant_corporation" id
      |> Result.map Option.some
  in
  let scope = Sandbox_tenancy.Tenant_user_space { tenant_id; remote_home } in
  let* layout = Sandbox_tenancy.plan_ssh_layout ~scope ~endpoint:endpoint_name ~commit:"current" in
  Ok
    { tenant_id
    ; remote_home
    ; corporation_id
    ; shim_path = layout.active_shim_link
    ; shim_config = layout.shim_conf_path
    }
;;

let effective_remote_root endpoint =
  match endpoint.tenant with
  | None -> endpoint.remote_root
  | Some tenant ->
    Filename.concat
      (Filename.concat endpoint.remote_root Sandbox_tenancy.tenants_dirname)
      tenant.tenant_id
;;

let keeper_parent endpoint =
  let root = effective_remote_root endpoint in
  match endpoint.tenant with
  | None -> root
  | Some { corporation_id = None; _ } -> Filename.concat root "keepers"
  | Some { corporation_id = Some id; _ } ->
    List.fold_left Filename.concat root
      [ Sandbox_tenancy.corporations_dirname; id; "keepers" ]
;;

let same_account (left : t) (right : t) =
  String.equal (String.lowercase_ascii left.host) (String.lowercase_ascii right.host)
  && left.port = right.port
  && String.equal left.user right.user
;;

let string_array values = Otoml.TomlArray (List.map (fun s -> Otoml.TomlString s) values)

let toml_keys_of_tenant (tenant : tenant) =
  [ "tenant_id", Otoml.string tenant.tenant_id
  ; "tenant_remote_home", Otoml.string tenant.remote_home
  ]
  @ Option.fold ~none:[]
      ~some:(fun id -> [ "tenant_corporation", Otoml.string id ])
      tenant.corporation_id
;;

let toml_lines_of_tenant tenant =
  Otoml.Printer.to_string (Otoml.TomlTable (toml_keys_of_tenant tenant))
;;

(** R00 serialization contract: derive the fixture/roundtrip TOML form from
    [t] itself instead of hand-writing it per test. [Runtime_toml]'s decoder
    is the consumer SSOT; this encoder is its type-derived mirror, so a field
    rename or a new knob cannot drift between what tests write and what the
    loader reads. The table body carries ONLY the keys the strict decoder
    accepts — the endpoint name is the table header key, not a field, and a
    stray [name] entry would fail the whole load. *)
let toml_of_endpoint (endpoint : t) : Otoml.t =
  let channel =
    match endpoint.channel with
    | Shell -> []
    | Firecracker_pool { default_for_new_keepers } ->
      [ "workspace_pool", Otoml.string "firecracker"
      ; "default_for_new_keepers", Otoml.boolean default_for_new_keepers
      ]
  in
  Otoml.TomlTable
    ([ ("host", Otoml.string endpoint.host)
    ; ("user", Otoml.string endpoint.user)
    ; ("port", Otoml.integer endpoint.port)
    ; ("identity_file", Otoml.string endpoint.identity_file)
    ; ("known_hosts_file", Otoml.string endpoint.known_hosts_file)
    ; ("remote_root", Otoml.string endpoint.remote_root)
    ; ("connect_timeout_sec", Otoml.integer endpoint.connect_timeout_sec)
    ; ("max_concurrent_sessions", Otoml.integer endpoint.max_concurrent_sessions)
    ; ("env_allowlist", string_array endpoint.env_allowlist)
    ; ("private_home", Otoml.boolean endpoint.private_home)
    ; ("allowed_paths", string_array endpoint.allowed_paths)
    ] @ channel @ Option.fold ~none:[] ~some:toml_keys_of_tenant endpoint.tenant)

(** Serialize one endpoint as the standard TOML text of its
    [exec.ssh.endpoints.<name>] table, ready to be a section of runtime.toml.
    The path is built as nested tables — a dotted literal key would make the
    printer emit one quoted header key instead of the section path. *)
let to_toml (endpoint : t) : string =
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ ( Runtime_toml_namespace.(key Exec)
         , Otoml.TomlTable
             [ ( "ssh"
               , Otoml.TomlTable
                   [ ( "endpoints"
                     , Otoml.TomlTable [ (endpoint.name, toml_of_endpoint endpoint) ] )
                   ] )
             ] )
       ])
