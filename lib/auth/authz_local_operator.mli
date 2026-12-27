(* Host-local credential files for the automatic bootstrap Local_operator
   Admin principal (0600 files under <base_path>/.masc/auth/), and the reading
   and writing of a private file of that directory. *)

(** [<base_path>/.masc/auth]. *)
val auth_dir : base_path:string -> string

(** [<base_path>/.masc/auth/local-operator.key]: 32-byte CSPRNG hex secret
    accepted only by loopback [POST /api/v1/auth/local-login]. *)
val key_path : base_path:string -> string

(** [<base_path>/.masc/auth/local-operator.session]: [<session_id>.<secret>]
    browser session value for host-local CLI/TUI callers. *)
val session_path : base_path:string -> string

(** Draws a fresh 32-byte (64 lowercase hex characters) key from the OS
    CSPRNG. *)
val draw_key : unit -> string

(** Whether [text] is a 64-character lowercase hex local-operator key. *)
val is_valid_key : string -> bool

type write_error =
  | Directory_unusable of
      { dir : string
      ; detail : string
      }
  | Not_replaced of
      { path : string
      ; detail : string
      }
  | Replaced_but_not_durable of
      { path : string
      ; detail : string
      }

val write_error_to_string : write_error -> string

(** Atomically writes [filename] of {!auth_dir} with mode [0600] via
    [Fs_compat.save_file_atomic_strict_staged], and gives its path. The
    directory is made when it is not there. It is refused when another account
    owns it or may write it. *)
val write_private_file
  :  base_path:string
  -> filename:string
  -> string
  -> (string, write_error) result

(** Reads [filename] of {!auth_dir}, or [None] when it is not there. A file or a
    directory that another account owns or may open is an [Error]. *)
val read_private_file
  :  base_path:string
  -> filename:string
  -> (string option, string) result

(** Atomically writes [local-operator.key] with mode [0600] via
    [Fs_compat.save_file_atomic_strict_staged]. *)
val write_key : base_path:string -> string -> (string, write_error) result

(** Atomically writes [local-operator.session] with mode [0600] via
    [Fs_compat.save_file_atomic_strict_staged]. *)
val write_session
  :  base_path:string
  -> Authz_browser_session.Cookie.t
  -> (string, write_error) result

(** Atomically writes [local-operator.pat] with mode [0600] via
    [Fs_compat.save_file_atomic_strict_staged]. *)
val write_pat
  :  base_path:string
  -> Authz_credential_token.Pat.t
  -> (string, write_error) result

(** Atomically writes [local-operator-link.html] with mode [0600], a page
    that sends the browser on to [url]. [masc dashboard] opens this file
    rather than [url], so the one-time code in [url] never appears in the
    arguments of a process, which every account of the computer can read.
    The next run replaces the file; the code in it is dead once used or two
    minutes old. *)
val write_link_page : base_path:string -> url:string -> (string, write_error) result

type verify_error =
  | Key_absent
  | Key_unreadable of string
  | Key_mismatch

val verify_error_to_string : verify_error -> string

(** Owner-checked ([~owner_uid:(geteuid())] [~single_link:true] private mode)
    read of [<base_path>/.masc/auth/local-operator.key], returning the trimmed
    64-character lowercase hex key. *)
val read_key : base_path:string -> (string, verify_error) result

(** Owner-checked ([~owner_uid:(geteuid())] [~single_link:true] private mode)
    read and constant-time [Eqaf.equal] verification of [candidate] against
    [<base_path>/.masc/auth/local-operator.key]. *)
val verify_key : base_path:string -> string -> (unit, verify_error) result

(** Lightweight presence check for [GET /health] [auth_methods.local_operator]
    discovery without reading secret bytes. *)
val has_key : base_path:string -> bool

type session_read_error =
  | Session_absent
  | Session_unreadable of string
  | Session_malformed

val session_read_error_to_string : session_read_error -> string

(** Owner-checked read of [<base_path>/.masc/auth/local-operator.session]. *)
val read_session : base_path:string -> (Authz_browser_session.Cookie.t, session_read_error) result

type pat_read_error =
  | Pat_absent
  | Pat_unreadable of string
  | Pat_malformed

val pat_read_error_to_string : pat_read_error -> string

(** Owner-checked read of [<base_path>/.masc/auth/local-operator.pat]. *)
val read_pat : base_path:string -> (Authz_credential_token.Pat.t, pat_read_error) result

(** Least-privilege non-admin PAT scope issued by [masc mcp-config]:
    all runtimes, [Direct] channel, and
    [{Read_state; Invoke_model; Use_tool; Manage_own_keeper;
      Manage_operator_keeper}]. [Manage_operator_keeper] lets the operator's
    own MCP clients read and run Operator Keepers while the local operator is
    an Admin; the PAT still never holds [CanAdmin] (RFC
    keeper-events-reach-their-readers D7). *)
val mcp_pat_scope : Authz_types.Authorization_scope.t

type mcp_client =
  | Env
  | Codex
  | Claude_desktop

val mcp_client_of_string : string -> mcp_client option

(** The name of a PAT that [masc mcp-config] issues for a client when no
    [--name] was given: [mcp-config <client>]. The lists of tokens show it. *)
val mcp_pat_name : mcp_client -> Authz_name.t

(** Canonical JSON request body for [POST /api/v1/auth/pats] carrying [name],
    {!mcp_pat_scope} and [expires_at_ms] in the member order required by
    {!Login_pat_routes}. *)
val mcp_pat_issue_body : name:Authz_name.t -> expires_at_ms:int option -> string

(** Renders a ready MCP client configuration block carrying a Multi-Account
    scoped PAT and a token-free [dashboard_url]. *)
val render_mcp_client_config
  :  dashboard_url:string
  -> mcp_url:string
  -> token_env_var:string
  -> token:Authz_credential_token.Pat.t
  -> mcp_client
  -> string

(** The initial setup plan is owner-readable and contains credential digests
    only. A completed installation returns [None]. *)
val read_initial_setup : base_path:string -> (string option, string) result
val write_initial_setup : base_path:string -> string -> (unit, write_error) result
val finish_initial_setup : base_path:string -> (unit, write_error) result
val with_initial_setup_lock : base_path:string -> (unit -> 'a) -> ('a, string) result
