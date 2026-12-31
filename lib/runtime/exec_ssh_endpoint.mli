(** SSH remote execution endpoint registry entry (Phase 1 SSH lane).

    One [t] per [\[exec.ssh.endpoints.<name>\]] table in runtime.toml.
    The registry is parsed by {!Runtime_toml} into
    {!Runtime_schema.config.exec_ssh_endpoints}; keeper dispatch (Phase 1
    task 6) resolves a keeper TOML [remote_endpoint] name against it and an
    unknown name is a config-load error. *)

val credentials_dir : string
(** [.masc/ssh] — relative to the workspace base path. The folder the two
    defaults below live in, and where bootstrap makes an endpoint's own key. *)

val default_identity_file : name:string -> string
(** [.masc/ssh/<name>.key] — relative to the workspace base path.
    [Runtime_toml] is base-agnostic, so the default is stored in this
    base-relative form; consumers join it onto the workspace base. *)

val default_known_hosts_file : name:string -> string
(** [.masc/ssh/known_hosts.d/<name>] — relative to the workspace base path,
    same convention as {!default_identity_file}. *)

val public_key_file : string -> string
(** The public half bootstrap writes beside a private key: [<identity>.pub]. *)

val default_port : int
(** [22]. *)

val default_connect_timeout_sec : int
(** [10] — maps to ssh [ConnectTimeout]. *)

val default_guest_start_timeout_sec : int
(** [120] — how long a pool's guest may take to answer before it counts as
    hung. A guest whose VM has ended is reported at once, whatever this is.
    On one Mac on 2026-12-31 a cleanup that had to boot its guest took up to
    34 seconds, and one guest was not up after 58. *)

val default_max_concurrent_sessions : int
(** [8] concurrent SSH requests across all Keepers of this endpoint.
    A shell shares one connection. A Firecracker pool opens one per Keeper
    and counts guest startup against the same limit. *)

val validate_destination : host:string -> user:string -> (unit, string) result
(** Reject values that OpenSSH could parse as an option instead of the single
    [user@host] destination argument, plus whitespace/control bytes and extra
    [@] separators. This validation is repeated at dispatch as defense in
    depth for callers that construct {!t} directly. *)

(* Path convention: the defaults above are stored relative to the workspace
   base path, and an operator-written explicit RELATIVE [identity_file] or
   [known_hosts_file] resolves the same way — consumers join either form onto
   the workspace base (Phase 1 tasks 6/9 contract). *)

type tenant = private
  { tenant_id : string
  ; remote_home : string
  ; shim_path : string
  ; shim_config : string
  }
[@@deriving show, eq]

type channel =
  | Shell
  | Firecracker_pool of
      { default_for_new_keepers : bool
      ; internet : bool
          (** The operator's switch for every guest of the pool: public
              addresses over https, never the host or its private network.
              Off unless declared. *)
      ; guest_start_timeout_sec : int
          (** Default {!default_guest_start_timeout_sec}. The worker keeps no
              limit of its own: it waits as long as its caller does. *)
      }
[@@deriving show, eq]
(** A pool takes a server-bound Keeper name and one of three shim operations.
    Its forced-command key belongs to this MASC server, never to a guest. *)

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
        Firecracker guests share the limit across separate connections. Default
        {!default_max_concurrent_sessions}. *)
  ; env_allowlist : string list
    (** Request env names allowed to cross the wire. Default [[]]. *)
  ; private_home : bool
    (** The operator's declaration that this account is the keeper's alone:
        nothing of another keeper reads or writes there. Required before a
        keeper on this endpoint may run [Observe] or [guest_local] without the
        judge: [guest_local] lets writes land inside the account, and the
        [Observe] box reads the whole account and returns what it reads.
        Default [false]: a shared account keeps the judge for both. A group
        check runs only on a private account, since a call can name a shared
        one from any remote Keeper. *)
  ; allowed_paths : string list
    (** Extra endpoint-side roots an Execute command on this endpoint may
        name, beyond the keeper workdir and [/tmp] (for example [/app] on a
        Terminal-Bench task box). Each entry is absolute and normalized (no
        empty, [.] or [..] segment, not [/]); the parser refuses anything
        else at load. The roots are endpoint paths, so the path check
        compares them lexically and never resolves them on the host.
        Default [[]]. *)
  }
[@@deriving show, eq]

val make_tenant :
  endpoint_name:string ->
  tenant_id:string ->
  remote_home:string ->
  (tenant, string) result

val effective_remote_root : t -> string
val keeper_parent : t -> string

val creation_default : t list -> (t option, string) result
(** At most one pool may be selected for new Keepers. *)

val same_account : t -> t -> bool
(** Whether two registry entries reach one remote account: the same host,
    compared without case, the same port and the same Unix user. The registry
    may hold two names for one account. *)

val toml_lines_of_tenant : tenant -> string
(** The lines of an endpoint's table that declare its tenant. *)

val toml_of_endpoint : t -> Otoml.t
val to_toml : t -> string
(** Serialize one endpoint as the standard TOML text of its
    [exec.ssh.endpoints.<name>] table, ready to be a section of runtime.toml.

    R00 serialization contract: derived from [t] itself instead of hand-writing
    it per test. [Runtime_toml]'s decoder is the consumer SSOT; this encoder is
    its type-derived mirror, so a field rename or a new knob cannot drift
    between what tests write and what the loader reads. The table body carries
    ONLY the keys the strict decoder accepts — the endpoint name is the table
    header key, not a field, and a stray [name] entry would fail the whole
    load. *)
