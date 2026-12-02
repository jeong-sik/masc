(* Host-local credential files for the automatic bootstrap Local_operator
   Admin principal (0600 files under <base_path>/.masc/auth/). *)

(** [<base_path>/.masc/auth]. *)
val auth_dir : base_path:string -> string

(** [<base_path>/.masc/auth/local-operator.key]: 32-byte CSPRNG hex secret
    accepted only by loopback [POST /api/v1/auth/local-login]. *)
val key_path : base_path:string -> string

(** [<base_path>/.masc/auth/local-operator.session]: [<session_id>.<secret>]
    browser session value for host-local CLI/TUI callers. *)
val session_path : base_path:string -> string

(** [<base_path>/.masc/auth/local-operator.pat]: optional scoped non-admin PAT
    for local stdio/MCP automation. Never holds [CanAdmin]. *)
val pat_path : base_path:string -> string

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

(** Atomically writes [local-operator.key] with mode [0600] via
    [Fs_compat.save_file_atomic_strict_staged]. *)
val write_key : base_path:string -> string -> (string, write_error) result

(** Atomically writes [local-operator.session] with mode [0600] via
    [Fs_compat.save_file_atomic_strict_staged]. *)
val write_session
  :  base_path:string
  -> Authz_browser_session.Cookie.t
  -> (string, write_error) result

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

(** The initial setup plan is owner-readable and contains credential digests
    only. A completed installation returns [None]. *)
val read_initial_setup : base_path:string -> (string option, string) result
val write_initial_setup : base_path:string -> string -> (unit, write_error) result
val finish_initial_setup : base_path:string -> (unit, write_error) result
val with_initial_setup_lock : base_path:string -> (unit -> 'a) -> ('a, string) result
