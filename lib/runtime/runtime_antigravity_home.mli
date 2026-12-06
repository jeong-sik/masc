(** Private HOME layout the Antigravity usage read runs the official [agy]
    client under ({!Runtime_antigravity_usage}).

    The account a CLI login file names (see {!Runtime_antigravity_oauth_credential})
    reuses a private account generation, keeping native OAuth refreshes even
    when source credentials rotate or the CLI rewrites the file's shape. A changed
    selected principal publishes a fresh opaque generation so another account
    cannot reuse the prior account's HOME or session.
    Old in-flight generations remain intact.

    Every preparation takes a {!Runtime_account_access.host_account}: a HOME
    holds a copy of a credential of the host, so a multi-account process
    prepares none (multi-account plan D3b). *)

type error =
  | Invalid_runtime_root of string
  | Invalid_owner_leaf of string
  | Unsafe_directory of
      { path : string
      ; detail : string
      }
  | Invalid_oauth_source of
      { path : string
      ; detail : string
      }
  | Unrecognized_oauth_source of
      { path : string
      ; rejection : Runtime_antigravity_oauth_credential.rejection
      }
      (** The source file was read but matches no known CLI login shape. *)
  | Invalid_managed_oauth of
      { path : string
      ; detail : string
      }
  | Unrecognized_managed_oauth of
      { path : string
      ; rejection : Runtime_antigravity_oauth_credential.rejection
      }
      (** The managed login file matches no known CLI login shape. *)
  | Unrecognized_managed_keychain of
      { path : string
      ; rejection : Runtime_antigravity_oauth_credential.keychain_rejection
      }
      (** The managed login keychain at [path] holds a readable item that
          does not decode, as go-keyring reads it, to a known CLI login. *)
  | Settings_write_failed of
      { path : string
      ; detail : string
      }

type keychain_state =
  | Present
  | Provisioned
  | Unsupported  (** no usable [/usr/bin/security]; not macOS *)
  | Failed of string

type t

val error_to_string : error -> string

val keeper_home_dir : runtime_root:string -> owner_leaf:string -> string
(** The owner HOME root below
    [<runtime_root>/official-clients/antigravity/<owner_leaf>]. Pure path
    composition; does not create anything. *)

val keeper_prepare_lock_path : runtime_root:string -> owner_leaf:string -> string
(** The sibling preparation lock
    [<runtime_root>/antigravity-<owner_leaf>.prepare.lock] that
    [with_prepared_account] holds across account generation. Pure path
    composition; does not create anything. *)

val prepare
  :  host:Runtime_account_access.host_account
  -> runtime_root:string
  -> owner_leaf:string
  -> oauth_source:string
  -> (t, error) result
(** Create or verify the private Antigravity HOME below
    [<runtime_root>/official-clients/antigravity/<owner_leaf>/<generation>]. Every
    managed directory is an exact 0700 real directory owned by the effective user.
    [oauth_source] must be an effective-user-owned regular 0600 file reached
    without symbolic links. The private source is read under the preparation
    lock before account directories are created. The login file must name its
    account in a known CLI shape. A changed principal seeds a fresh
    generation; token refreshes for the same principal preserve the existing
    effective-user-owned regular 0600 managed credential only when its principal
    still matches the generation record. A managed credential that is missing
    is written again from the source: agy 1.5.9 moves the file into the HOME
    keychain on every run, and the file is what binds the account.
    A readable managed login-keychain item
    naming another principal refuses the same way, since keyring-first CLI reads
    would resume that account, and so does a readable item that does not
    decode to a known login. A missing or unreadable item leaves the file
    authoritative. The CLI writes the item through /usr/bin/security and
    {!Apple_keychain.read} reads it through the same tool, so an unreadable
    item is a locked keychain or one security(1) could read only through a
    dialog. The principal is the login's email, so a
    source login for an address Google gave to another account selects the
    previous holder's generation, and its managed credential stays in use.
    A missing pointer is first-time setup
    only in an empty owner store; populated stores refuse without reseeding.
    This local continuity
    identity is not cryptographic authentication or readiness evidence. A
    missing or corrupt generation record, and a managed credential that is
    present but unreadable, divergent or unrecognized, refuse instead of
    recreating it. The
    returned actual HOME is the opaque account identity for session binding. *)

val prepare_account
  :  host:Runtime_account_access.host_account
  -> runtime_root:string
  -> owner_leaf:string
  -> oauth_source:string
  -> (t, error) result
(** Validate and select the account generation without writing settings.
    {!prepare} does this and then writes the settings. *)

val oauth_path : t -> string
(** The managed copy of the login file. Never include it in HTTP receipts. *)

val home_dir : t -> string

val keychain_state : t -> keychain_state
(** Outcome of ensuring [<home>/Library/Keychains/login.keychain-db], the only
    path macOS resolves a HOME's login keychain from. Without it the CLI's
    token save finds no default keychain and macOS raises an operator dialog
    asking to create one; the CLI waits 5s and writes the token to a file
    instead, so a turn still completes. Preparation therefore never fails on
    this, and the caller reports the state rather than acting on it. *)

val keychain_state_to_string : keychain_state -> string

val forget_prepared_below : runtime_root:string -> unit
(** Forget the first-preparation claims of the homes below [runtime_root]. A
    caller that removes a root it prepared once (a disposable one) calls this
    with the removal, or the process keeps one table entry per root for as
    long as it runs. Homes below other roots keep their claims. *)

module For_testing : sig
  val ensure_private_child_with_sync
    : sync_parent:(string -> unit) -> string -> string -> (string, error) result

  val prepare_account_with_store_sync
    : sync_store:(string -> unit) -> ?read_keychain:(path:string -> Apple_keychain.observation)
    -> ?sync_pointer_file:(string -> unit) -> ?sync_pointer_parent:(string -> unit)
    -> runtime_root:string -> owner_leaf:string
    -> oauth_source:string -> unit -> (t, error) result
  (** Test seam over [prepare_account]. [sync_store] confirms prepared HOME
      directories and the pointer directory before reusing a visible generation. [read_keychain] observes the
      managed login-keychain item and defaults to [Apple_keychain.read].
      [sync_pointer_file] and [sync_pointer_parent] inject failures into the
      atomic pointer writer before and after rename; both default to strict
      filesystem synchronization. A post-rename failure retains its referenced
      generation for the next preparation to confirm. *)

  type paths =
    { settings_path : string
    ; mcp_config_path : string
    ; oauth_path : string
    }

  val paths : t -> paths
  val settings_json : t -> (Yojson.Safe.t, error) result
  (** The policy this HOME is prepared with. It keeps the all-files read deny,
      since no MCP bridge is published. *)

  val prepared_count_below : runtime_root:string -> int
  (** How many homes below [runtime_root] hold a first-preparation claim. *)

  val replace_keychain : home_dir:string -> string -> keychain_state
  (** Discard the keychain at the given path and build a fresh one. This is
      what a first preparation does when it finds a keychain an earlier
      process left behind, whose lock state nothing can ask about. *)

  val security_environment : home_dir:string -> string array
  (** The environment every [security] child runs under. HOME decides which
      keychain search list [create-keychain] appends to; pointing it at the
      managed home is what keeps the operator's own list out of it. *)
end

val is_keeper_prepare_lock_name : string -> bool
(** Whether [name] is a basename {!keeper_prepare_lock_path} makes. *)
