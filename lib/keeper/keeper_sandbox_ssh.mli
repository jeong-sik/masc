(** OpenSSH endpoint resolution for the [Remote_ssh] keeper sandbox profile.
    Execution goes through {!Keeper_sandbox_remote}. *)

val resolve_endpoint_name :
  base_path:string -> name:string -> (Exec_ssh_endpoint.t, string) result
(** Resolve one explicit endpoint name against runtime.toml. *)

val configured_endpoints :
  base_path:string -> (Exec_ssh_endpoint.t list, string) result
(** Read the effective runtime endpoint registry without connecting, probing,
    creating a runner or changing readiness state. An unavailable or invalid
    registry is an error, distinct from a successfully read empty registry. *)

type configured_endpoint =
  { endpoint : Exec_ssh_endpoint.t
  ; note : string option  (** The operator's [note] on the declaration. *)
  }

val configured_endpoints_with_notes :
  base_path:string -> (configured_endpoint list, string) result
(** As {!configured_endpoints}, paired with each endpoint's declared [note]
    from the same [runtime.toml] read. *)

val resolve_endpoint :
  base_path:string ->
  keeper_name:string ->
  (Exec_ssh_endpoint.t, string) result
(** Resolve the keeper manifest's [remote_endpoint] against runtime.toml.
    Missing configuration and unknown names fail closed. *)

val is_own_endpoint : base_path:string -> keeper_name:string -> string -> bool
(** Whether [name] is the Keeper's own [remote_endpoint], by name. A call that
    spells that name out runs where a call that names nothing runs. A Keeper
    whose manifest cannot be read, or that declares no endpoint of its own,
    has no own endpoint to match, so the answer is [false]. *)

val is_another_endpoint : base_path:string -> keeper_name:string -> string -> bool
(** Whether the Keeper's manifest names an endpoint of its own and [name] is a
    different one. When the manifest cannot be read, or names none, nothing
    shows that [name] is not the Keeper's own, so the answer is [false]. *)

(** Whether the endpoint a Keeper's declaration names is that Keeper's alone,
    among the Keepers declared under one base path. *)
type own_endpoint_claim =
  | No_endpoint_named
      (** The declaration names no endpoint, or the Keeper has no
          declaration. *)
  | Own_declaration_unread of string
      (** The Keeper's own declaration is there and does not read. *)
  | Endpoint_named_alone of string
      (** Every other declaration reads and none names this endpoint. *)
  | Endpoint_also_named_by of
      { endpoint : string
      ; keeper : string
      }  (** Another Keeper's declaration names the same endpoint. *)
  | Endpoint_maybe_named_by of
      { endpoint : string
      ; keeper : string
      ; unread : string
      }
      (** No readable declaration names it, and [keeper]'s declaration does
          not read, so it may. *)

val own_endpoint_claim : base_path:string -> keeper_name:string -> own_endpoint_claim
(** Read from the declarations under [base_path] alone. A Keeper declared
    under another base path that reads the same runtime.toml is not seen,
    and whether runtime.toml declares the name is not answered here. *)

(** Why a credential file of an entry that leaves the registry stays. *)
type credential_kept =
  | Credential_read_by of string  (** An entry that stays reads the same file. *)
  | Credential_outside_credentials_dir
      (** It is not under the workspace's {!Exec_ssh_endpoint.credentials_dir}:
          a key the operator keeps elsewhere is the operator's. *)

type credential_file =
  | Credential_dedicated of string
      (** Only this entry reads it and it is under the credentials folder.
          The path is where the file is: its folder with symlinks and [..]
          resolved as the kernel does, then the file's own name. That one
          string was judged and is the one to unlink. *)
  | Credential_kept of
      { path : string
      ; reason : credential_kept
      }

val credential_kept_to_string : credential_kept -> string

val endpoint_credential_files :
  base_path:string ->
  Exec_ssh_endpoint.t ->
  remaining:Exec_ssh_endpoint.t list ->
  (credential_file list, string) result
(** The files bootstrap writes for one entry, in the order private key,
    public key, pinned host keys, each judged against [remaining], the
    entries that stay in the registry. A file whose folder is not there is
    left out: it cannot be there. A file that is missing from a folder that
    is there is judged like one that is present. An entry that stays reads
    a file when one of its paths is the same place or leads to the same
    file through a link. [Error] when a folder cannot be resolved for a
    reason other than not being there: then where a file is, and who reads
    it, is not known. Nothing is removed here. *)

val end_connections_with_key : string -> unit
(** End the SSH connections that were opened with this private key, those of
    declarations edited since included, and the commands on them. The path is
    one that {!Credential_dedicated} names. Unlink the file first: a request
    that comes in between then finds no key to open another connection with.
    See {!Keeper_sandbox_remote.end_ssh_connections}. *)

type call_endpoint_error =
  | Endpoint_unavailable of string
      (** runtime.toml or the Keeper's own manifest could not be read, or a
          call that named nothing found the Keeper's own endpoint undeclared.
          Nothing the caller wrote caused it. *)
  | Endpoint_refused of string
      (** The call named an endpoint it may not run on: a name the registry
          does not declare, or a private account the Keeper's own endpoint
          is not on. *)

type call_endpoint = private
  { declaration : Exec_ssh_endpoint.t
  ; named : string option
  }

val select_call_endpoint :
  base_path:string ->
  keeper_name:string ->
  requested:string option ->
  (call_endpoint, call_endpoint_error) result
(** Select the declaration and decide whether the call named a different
    endpoint from the same reading of the Keeper's home. [named] is absent
    when the request omitted the endpoint or named the home itself. *)

val resolve_call_endpoint :
  base_path:string ->
  keeper_name:string ->
  requested:string option ->
  (Exec_ssh_endpoint.t, call_endpoint_error) result
(** The endpoint one tool call runs on. [None] is the Keeper's own endpoint,
    as {!resolve_endpoint} resolves it. [Some name] is a registered endpoint
    the call named; the name is used as given, so the caller trims it. An SSH
    account is private if any entry for the same configured host, port and
    Unix user declares [private_home = true]. A named private account
    resolves only for a Keeper whose own endpoint is that account, so naming
    opens no private account the Keeper does not already run on. Only the
    caller's manifest and runtime.toml are read, and nothing is contacted: a
    caller carries the result to path resolution, the Gate and dispatch. *)

(** Why an endpoint cannot carry a group check run. *)
type check_box_refusal =
  | Check_box_registry_unread of string
      (** runtime.toml could not be read. *)
  | Runner_unknown of string
      (** The registry does not declare the name. *)
  | Runner_open_to_keepers of string
      (** No name of the account declares [private_home = true], so any
          remote_ssh Keeper's call can name it and change what is there. *)
  | Runner_shared_with_keeper of
      { runner : string
      ; keeper : string
      }  (** [keeper]'s own endpoint is the same account. *)
  | Runner_claim_unread of
      { runner : string
      ; keeper : string
      ; detail : string
      }
      (** No readable declaration runs there, and [keeper]'s declaration does
          not read, so it may. *)

val check_box_refusal_to_string : check_box_refusal -> string

val resolve_check_box :
  base_path:string -> runner:string -> (Exec_ssh_endpoint.t, check_box_refusal) result
(** The endpoint a group check names as its [runner] (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3), when
    no Keeper reaches its account through masc's SSH lane: the account is
    private, so no call can name it from elsewhere, and no Keeper's own
    endpoint is that account, compared by host, port and user rather than by
    name. Only the declarations under [base_path] are read; a Keeper declared
    under another base path that reads the same runtime.toml is not seen.
    Nothing is contacted.

    This answers for the SSH lane alone. A Keeper whose runtime reads files
    on the masc host can read the endpoint's key file, as it can any
    endpoint's; the RFC's section 8 states that limit. *)

val openssh_configuration :
  ?ssh_bin:string ->
  base_path:string ->
  endpoint:Exec_ssh_endpoint.t ->
  unit ->
  Keeper_sandbox_remote.openssh
(** Resolve the transport's binary and credential path references
    exactly as {!create} does. This does not validate, read key
    contents, create directories, start a runner or contact an endpoint. *)

val create :
  ?ssh_bin:string ->
  base_path:string ->
  keeper_name:string ->
  endpoint:Exec_ssh_endpoint.t ->
  unit ->
  (Keeper_sandbox_remote.t, string) result
(** Validate the destination and build the endpoint value the runner and
    preflight take. Values built from one declaration share its connection.
    Relative identity and known-hosts paths resolve against [base_path]. *)

val admitted_secret_name : endpoint:Exec_ssh_endpoint.t -> string -> bool
(** Whether a Keeper's secret env reaches [endpoint] under [name]: the
    endpoint lists the name in [env_allowlist], the wire does not refuse it
    ({!Exec_ssh_protocol.denylisted_env_name}) and it is not a GitHub token
    name. {!secret_env_for_keeper} keeps exactly the entries this admits. *)

val secret_env_for_keeper :
  base_path:string ->
  keeper_name:string ->
  endpoint:Exec_ssh_endpoint.t ->
  ((string * string) list, string) result
(** The Keeper's secret env names that [endpoint] lists in [env_allowlist]
    ({!Keeper_secret_projection.env_entries_named}), less the names the wire
    refuses and the GitHub token names. A secret store that cannot be read,
    or a 1Password reference for a listed name that was not read, is
    [Error "remote_ssh_secret_env_unreadable: ..."]; a reference for a name
    the endpoint does not list never refuses. *)

val with_secret_env :
  (string * string) list ->
  Masc_exec.Sandbox_target.runner ->
  Masc_exec.Sandbox_target.runner
(** [with_secret_env secret_env runner] runs each command with [secret_env]
    under the env the command sets itself: a name the command sets keeps the
    command's value. The runner's own per-frame names
    ({!Keeper_sandbox_remote.injected_env}) still replace both. *)

val sandbox_endpoint :
  base_path:string ->
  workspace_root:string ->
  Exec_ssh_endpoint.t ->
  Masc_exec.Sandbox_target.ssh_endpoint
(** The endpoint as the Shell IR target carries it, with the key paths
    resolved the same way {!create} resolves them. [workspace_root] is the
    Keeper's root on the endpoint, {!Keeper_sandbox_remote.workspace_root}
    of the runtime built for it. *)

type listed_endpoint =
  { endpoint : Exec_ssh_endpoint.t
  ; note : string option  (** The operator's [note] on the declaration. *)
  ; home : bool  (** The Keeper's own [remote_endpoint]. *)
  }

val endpoints_for_keeper :
  base_path:string -> keeper_name:string -> (listed_endpoint list, string) result
(** The Keeper's own endpoint and every registered endpoint one of its calls
    may name, in registry order. A name {!resolve_call_endpoint} refuses is
    left out, and both are decided by one function, so the list and the call
    agree. A Keeper whose own endpoint is not registered gets the names it
    may still give, with none marked [home]. A manifest or registry that
    cannot be read is the error of the whole list. Reads the Keeper's
    manifest and runtime.toml once each: nothing is probed or contacted. *)

module For_testing : sig
  val set_ssh_bin_override : string option -> unit
end
