(* Core of the masc-exec-shim remote execution shim.  See the .mli for the
   contract. *)

(* pdeathsig is Linux-only; the C stub is a no-op elsewhere (the pgid-kill
   policy is the primary reaper there).  The signal is fixed to SIGKILL
   inside the stub: OCaml's [Sys.sig*] constants are abstract codes, not
   host OS signal numbers, so they must never reach prctl. *)
external set_pdeathsig : unit -> unit = "ocaml_prctl_set_pdeathsig"

(* OCaml's [Sys.sig*] constants and the signal in [Unix.WSIGNALED] are
   portable abstract codes (negative ints), not host OS signal numbers.
   The wire trailer carries the host number, so convert through the
   runtime's own table. *)
external host_signal_number : int -> int = "ocaml_shim_host_signal_number"

type box_outcome =
  | Box_applied
  | Box_refused_no_new_privs
  | Box_refused_write
  | Box_refused_socket

(* The box. [observe_support_abi] is the Landlock ABI the kernel
   enforces, 0 where the shim cannot box a payload (no Landlock, no seccomp,
   or not Linux). [restrict_self scratch deny_fs deny_net] is applied in the
   payload's child right before exec, and in the child that removes the
   scratch; see observe_stub.c for what each flag denies.
   The stub returns [box_outcome]'s constant
   constructors as the integers 0..3 in the order declared above (enum
   shim_box_outcome in observe_stub.c); reordering either list without the
   other swaps which refusal the parent is told about. *)
external observe_support_abi : unit -> int = "ocaml_shim_observe_support"
external restrict_self : string -> bool -> bool -> box_outcome
  = "ocaml_shim_restrict_self"

(* The Effect box is a Landlock allowlist (RFC
   effect-mode-stays-inside-the-keeper-root D1·D2). [effect_support_abi] is
   the Landlock ABI alone: this box asks nothing of seccomp. The parent
   creates the ruleset and grants every root before the fork, so a root that
   cannot be granted is known while the request can still be refused with its
   reason; the child only puts the box on, right before exec. See
   observe_stub.c for what each primitive does. *)
external effect_support_abi : unit -> int = "ocaml_shim_effect_support"
external effect_ruleset : unit -> Unix.file_descr = "ocaml_shim_effect_ruleset"

(* [nofollow] refuses a link standing at [path] itself and requires a
   directory: for the roots a config or a request names. *)
external effect_grant : Unix.file_descr -> string -> bool -> bool -> unit
  = "ocaml_shim_effect_grant"

external effect_grant_device : Unix.file_descr -> string -> bool -> int -> int -> unit
  = "ocaml_shim_effect_grant_device"

external restrict_self_fd : Unix.file_descr -> unit = "ocaml_shim_restrict_self_fd"

(* The parent builds an Effect box without being in one, and the payload it
   forks runs under the same account. Not dumpable, the parent cannot be
   attached to with ptrace by that payload, and its /proc descriptors are
   not theirs to open. *)
external set_nondumpable : unit -> unit = "ocaml_prctl_set_nondumpable"

(* Landlock ABI 3 added LANDLOCK_ACCESS_FS_TRUNCATE. On ABI 1 and 2 a direct
   truncate(2) passes a ruleset that refuses writes: one Keeper could empty
   another Keeper's token file, and an observation could empty any file its
   account may write. *)
let box_minimum_abi = 3

let observe_supported () = observe_support_abi () >= box_minimum_abi
let effect_box_supported () = effect_support_abi () >= box_minimum_abi

(* Whether this kernel accepts SECCOMP_FILTER_FLAG_NEW_LISTENER. Observe
   selects the notification filter when supported; the transfer channel
   must still be prepared before fork. A successful probe alone cannot
   justify omitting the static socket filter when that preparation fails. *)
external user_notif_supported : unit -> bool = "ocaml_shim_user_notif_supported"

(* task-1575 (phase 3, observe drain wiring). The fd passing primitive is
   shim_fdpass; [observe_install] does the seccomp side from the child and
   returns the listener fd the child sends.  [drain_one] is the parent
   side: receive one notification, answer EPERM, and return the recorded
   syscall number as the wired surface — distinct from the N/W ack
   because it answers "what did the payload try?" not "did the box
   apply?". *)
external observe_install : unit -> Unix.file_descr = "ocaml_shim_observe_install"
external drain_one : Unix.file_descr -> int = "ocaml_shim_user_notif_drain_one"

module Error = struct
  type kind =
    | Jail_violation
    | Config_error
    | Effect_box_error
    | Shim_error

  type t =
    { kind : kind
    ; detail : string
    }

  let code = function
    | Jail_violation -> "remote_ssh_path_jail_violation"
    | Config_error -> "remote_ssh_shim_config_error"
    | Effect_box_error -> "effect_box_error"
    | Shim_error -> "remote_ssh_shim_error"

  let make kind detail = { kind; detail }

  let to_string { kind; detail } = Printf.sprintf "%s: %s" (code kind) detail
end

let observe_unsupported_code = "observe_unsupported"
let observe_scratch_code = "observe_scratch_error"
let effect_box_unsupported_code = "effect_box_unsupported"
let effect_box_error_code = Error.code Error.Effect_box_error

let jail_error_code = Error.code Error.Jail_violation
let config_error_code = Error.code Error.Config_error

(* {1 Environment synthesis} *)

let default_base_path = "/usr/local/bin:/usr/bin:/bin"
let default_payload_path = String.split_on_char ':' default_base_path

(* These names are authored by the SSH runner for every request. They do not
   belong to the endpoint's caller-controlled env allowlist: without them the
   preflight can prove a Keeper identity that the payload can never use. *)
let runtime_env_allowlist =
  [ "GH_CONFIG_DIR"; "GIT_TERMINAL_PROMPT" ]
  @ Exec_ssh_protocol.keeper_git_author_env_names

let env_of_process () =
  Array.to_list (Unix.environment ())
  |> List.filter_map (fun kv ->
      match String.index_opt kv '=' with
      | Some i ->
        Some (String.sub kv 0 i, String.sub kv (i + 1) (String.length kv - i - 1))
      | None -> None)

(* What the endpoint's operator declares every payload runs with ([env_file=]):
   the environment a person logged in on that host has and a fixed PATH plus
   HOME/USER/TMPDIR does not -- a venv's VIRTUAL_ENV, a CUDA LD_LIBRARY_PATH,
   the address of a service the host runs. The denylist is not applied here.
   It keeps the wire away from the loader and the lookup; this file is
   endpoint-resident, the operator's statement like [path=]. PATH is the one
   name refused, because [path=] is also the list [resolve_program] searches,
   and a second PATH would put the payload's PATH and that search out of
   step. *)
type endpoint_env = (string * string) list

let no_endpoint_env = []

let env_name_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _ -> false

let is_env_name name =
  name <> ""
  && (match name.[0] with '0' .. '9' -> false | _ -> true)
  && String.for_all env_name_char name

(* docker's --env-file grammar without its host-lookup form: NAME=VALUE, the
   value is the rest of the line byte for byte, blank lines and lines whose
   first non-blank character is '#' are skipped. docker reads lines with
   bufio.ScanLines, which drops one '\r' before the line end, so a file saved
   with CRLF endings means the same values here. A line holding only a name
   would take the value from the reading process, which here is an sshd
   session's -- not something the operator wrote -- so it is refused.

   An error names the file and the line number and says what is wrong, never
   the line's text: a malformed line may be a secret value. *)
module Env_name_map = Map.Make (String)

let parse_env_file ~path content =
  let err n fmt =
    Printf.ksprintf
      (fun m ->
        Error
          (Error.make Error.Config_error
             (Printf.sprintf "env_file %s line %d: %s" path n m)))
      fmt in
  let declare state (n, line) =
    Result.bind state (fun (declared, first_line_of_name) ->
        let line =
          if String.ends_with ~suffix:"\r" line
          then String.sub line 0 (String.length line - 1)
          else line in
        let body = String.trim line in
        if body = "" || body.[0] = '#'
        then Ok (declared, first_line_of_name)
        else
          match String.index_opt line '=' with
          | None -> err n "not NAME=VALUE"
          | Some i ->
            let name = String.sub line 0 i in
            let value = String.sub line (i + 1) (String.length line - i - 1) in
            if not (is_env_name name)
            then err n "the text before '=' is not an environment variable name"
            else if name = "PATH"
            then err n "PATH comes from path=, the directories programs are looked up in"
            else if List.mem name Exec_ssh_protocol.github_token_env_names
            then
              err n "%s would make every keeper on this endpoint one GitHub identity; \
                     each keeper's own login is its GH_CONFIG_DIR" name
            else if List.mem name runtime_env_allowlist
            then err n "%s is set by the masc runner for each request" name
            else if String.contains value '\000'
            then err n "the value holds a NUL byte, which exec cannot pass"
            else
              match Env_name_map.find_opt name first_line_of_name with
              | Some first -> err n "a name is declared twice, on lines %d and %d" first n
              | None ->
                Ok
                  ( (name, value) :: declared
                  , Env_name_map.add name n first_line_of_name )) in
  List.fold_left declare (Ok (no_endpoint_env, Env_name_map.empty))
    (List.mapi (fun i line -> (i + 1, line)) (String.split_on_char '\n' content))
  |> Result.map fst

let synthesize_env ~path ~endpoint_env ~base_env ~allowlist ~request_env =
  let shim_env = base_env in
  let lookup key default =
    match List.assoc_opt key shim_env with
    | Some v -> v
    | None -> default in
  let base = [ ("PATH", path)
             ; ("HOME", lookup "HOME" "/tmp")
             ; ("USER", lookup "USER" "masc")
             ; ("TMPDIR", lookup "TMPDIR" "/tmp") ] in
  let set env (k, v) = (k, v) :: List.remove_assoc k env in
  let upsert env (k, v) =
    if (List.mem k runtime_env_allowlist || List.mem k allowlist)
       && not (Exec_ssh_protocol.denylisted_env_name k)
    then set env (k, v)
    else env in
  List.fold_left upsert (List.fold_left set base endpoint_env) request_env

(* {1 Program lookup} *)

(* Unix.execvpe searches the PATH of the calling process, not the PATH in the
   environment it is handed (measured on OCaml 5.5 with glibc, musl and macOS
   libc: a program only in the given env PATH fails with ENOENT). The shim's
   own PATH is whatever started it -- an sshd session's -- so [path=] reached
   the payload's environment but never the lookup of the program the request
   names. The lookup is done here against the payload path instead, and the
   program handed to execvpe carries a slash, which makes libc exec it without
   searching. *)
let is_executable_file path =
  match Unix.stat path with
  | { Unix.st_kind = Unix.S_REG; _ } ->
    (try
       Unix.access path [ Unix.X_OK ];
       true
     with
     | Unix.Unix_error _ -> false)
  | { Unix.st_kind = Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } -> false
  | exception Unix.Unix_error _ -> false

(* Whether the program is looked up in [path], as against named by the
   request with a slash in it. A looked-up program is one every Keeper of
   the endpoint runs, so where it really is is read again when it is found. *)
let program_is_looked_up name = not (String.contains name '/')

let resolve_program ~payload_path ~is_executable name =
  if not (program_is_looked_up name)
  then Some name
  else
    List.find_map
      (fun dir ->
        let candidate = Filename.concat dir name in
        if is_executable candidate then Some candidate else None)
      payload_path

(* {1 Kill policy} *)

let kill_grace_sec = 2.0

type kill_trigger =
  | On_eof
  | On_timeout
  | On_child_exit

type kill_action =
  | Sigterm_pgid
  | Wait_grace of float
  | Sigkill_pgid

let kill_policy ?(grace_sec = kill_grace_sec) = function
  | On_eof | On_timeout -> [ Sigterm_pgid; Wait_grace grace_sec; Sigkill_pgid ]
  | On_child_exit -> [ Sigkill_pgid ]

(* {1 Waitpid status -> trailer} *)

(* [v] is the request's own major, echoed: a v2 server reads a v2 trailer,
   and a v3 one a v3, so the shim never answers in a version its caller did
   not speak to it in. *)
let trailer_of_status ?(observed_syscalls = []) ~v ~timed_out status
  : Exec_ssh_protocol.trailer =
  match status with
  | Unix.WEXITED n ->
    Exec_ssh_protocol.{ v
                      ; exit = Some n
                      ; signal = None
                      ; timed_out
                      ; shim_error = None
                      ; observed_syscalls }
  | Unix.WSIGNALED n | Unix.WSTOPPED n ->
    (* WSTOPPED is unreachable (waitpid without WUNTRACED); map it like
       WSIGNALED defensively rather than fabricating an exit code.  The
       trailer carries the host OS signal number, not OCaml's abstract
       code. *)
    Exec_ssh_protocol.{ v
                      ; exit = None
                      ; signal = Some (host_signal_number n)
                      ; timed_out
                      ; shim_error = None
                      ; observed_syscalls }

(* {1 Path jail} *)

(* Both jail checks are containment, so they are one function; what differs is
   which mistake the caller has to name. *)
let resolve_within ~root ~path =
  try
    let rroot = Unix.realpath root in
    let rpath = Unix.realpath path in
    if rpath = rroot || String.starts_with ~prefix:(rroot ^ "/") rpath
    then Ok ()
    else Error (`Escapes (rpath, rroot))
  with
  | Unix.Unix_error (e, _, _) -> Error (`Unresolvable (Unix.error_message e))

let check_cwd_jail ~root ~cwd =
  match resolve_within ~root ~path:cwd with
  | Ok () -> Ok ()
  | Error (`Escapes (rcwd, rroot)) ->
    Error
      (Error.make Error.Jail_violation
         (Printf.sprintf "cwd %s (resolved %s) escapes remote_root %s"
            cwd rcwd rroot))
  | Error (`Unresolvable message) ->
    Error
      (Error.make Error.Jail_violation
         (Printf.sprintf "cannot resolve cwd %s: %s" cwd message))

(* The config states the widest root this host will ever hand out; the request
   names the one it wants for this call. Checking the second inside the first
   is what lets one host serve endpoints whose roots differ -- and keeps a
   request from choosing its own jail, which would be no jail at all. *)
let check_request_root_jail ~config_root ~request_root =
  match resolve_within ~root:config_root ~path:request_root with
  | Ok () -> Ok ()
  | Error (`Escapes (rrequest, rconfig)) ->
    Error
      (Error.make Error.Jail_violation
         (Printf.sprintf
            "request remote_root %s (resolved %s) escapes this host's \
             remote_root %s"
            request_root rrequest rconfig))
  | Error (`Unresolvable message) ->
    Error
      (Error.make Error.Jail_violation
         (Printf.sprintf "cannot resolve request remote_root %s: %s"
            request_root message))

(* {1 Config file} *)

type config =
  { remote_root : string
  ; env_allowlist : string list
  ; payload_path : string list
  ; env_file : string option
  ; scratch_root : string
  ; read_roots : string list
  ; write_roots : string list
  }

let config_env_var = Exec_ssh_protocol.shim_config_env_var
let default_config_path = "/etc/masc-exec-shim.conf"

let config_keys =
  [ "remote_root"; "env_allowlist"; "path"; "env_file"; "scratch_root"; "read_roots"; "write_roots" ]

(* An absolute path as the kernel would resolve it without following links:
   repeated slashes and [.] collapse and [..] climbs. A declared root may not
   exist yet when the config is read, so nothing here touches the filesystem. *)
let lexical_path path =
  let rec fold acc = function
    | [] -> List.rev acc
    | ("" | ".") :: rest -> fold acc rest
    | ".." :: rest -> fold (match acc with [] -> [] | _ :: tail -> tail) rest
    | name :: rest -> fold (name :: acc) rest
  in
  "/" ^ String.concat "/" (fold [] (String.split_on_char '/' path))

(* Whether [path] is [ancestor] or lies beneath it; both are lexical. *)
let is_beneath ~ancestor ~path =
  path = ancestor || ancestor = "/" || String.starts_with ~prefix:(ancestor ^ "/") path

(* Whether [path] is one of [ancestors] or lies beneath one; lexical, as
   {!is_beneath} is. *)
let beneath_any ancestors path =
  let path = lexical_path path in
  List.exists (fun ancestor -> is_beneath ~ancestor:(lexical_path ancestor) ~path) ancestors

(* What an Effect box opens besides the request root and /tmp, read-only (RFC
   effect-mode-stays-inside-the-keeper-root D2). One list serves the box and
   the config check, so the two cannot disagree. *)
let effect_system_read_roots =
  [ "/usr"; "/bin"; "/sbin"; "/lib"; "/lib64"; "/etc"; "/opt"; "/proc"; "/sys" ]

(* The one shared directory an Effect box opens for writing besides the
   request root and the granted roots (RFC
   effect-mode-stays-inside-the-keeper-root D2). The host identifies paths
   there for provenance and declared-root writes, so the protocol holds
   the value. *)
let effect_shared_tmp = Exec_ssh_protocol.effect_shared_tmp

(* An error names the key or the line number and says what is wrong, never
   text from the file: a line or a value in the wrong place may be a secret.
   The one key an error prints is a known one, a fixed name. *)
let parse_config content =
  let open Result.Syntax in
  let err fmt = Printf.ksprintf (fun m -> Error (Error.make Error.Config_error m)) fmt in
  (* A NUL byte ends a path where the kernel reads it, so a value with one
     could pass every check here and name another path there. *)
  let holds_nul value = String.contains value '\000' in
  let absolute_path key = function
    | "" -> err "%s must not be empty" key
    | value when holds_nul value -> err "%s must not hold a NUL byte" key
    | value when not (String.starts_with ~prefix:"/" value) ->
      err "%s must be an absolute path" key
    | value -> Ok value in
  (* A [:-]separated list of absolute directories: [path] replaces the
     payload PATH outright, [read_roots] and [write_roots] are the endpoint's
     granted roots (RFC effect-mode-stays-inside-the-keeper-root D2). A
     [path] entry has to be absolute and non-empty on its own: an empty entry
     would be the current directory to execvp, and a relative one would
     resolve against the payload cwd -- the jail's inside, the kind of lookup
     the fixed default exists to rule out. A granted root has to be absolute
     because the overlap check below is defined on absolute paths. The
     config is endpoint-resident, so it is the endpoint operator's statement,
     never the wire's. *)
  let path_list key value =
    match String.split_on_char ':' value with
    | [] | [ "" ] -> err "%s must name at least one directory" key
    | entries ->
      (match
         List.find_opt
           (fun entry -> not (String.starts_with ~prefix:"/" entry) || holds_nul entry)
           entries
       with
       | Some "" -> err "%s has an empty entry" key
       | Some entry when holds_nul entry -> err "%s has an entry with a NUL byte" key
       | Some _ -> err "%s entries must be absolute" key
       | None -> Ok entries) in
  (* A key is judged on its own line, so an unknown one is reported by that
     line's number and a duplicate is always a known key. *)
  let parse_line n line acc =
    let line = String.trim line in
    if line = "" || String.starts_with ~prefix:"#" line
    then Ok acc
    else
      match String.index_opt line '=' with
      | None -> err "line %d is not key=value" (n + 1)
      | Some i ->
        let key = String.trim (String.sub line 0 i) in
        let value = String.trim (String.sub line (i + 1) (String.length line - i - 1)) in
        if not (List.mem key config_keys)
        then err "line %d has an unknown key" (n + 1)
        else if List.mem_assoc key acc
        then err "duplicate key %S (line %d)" key (n + 1)
        else Ok ((key, value) :: acc) in
  let* entries =
    List.fold_left
      (fun acc (n, line) -> Result.bind acc (parse_line n line))
      (Ok [])
      (List.mapi (fun i l -> (i, l)) (String.split_on_char '\n' content)) in
  let* remote_root =
    match List.assoc_opt "remote_root" entries with
    | None -> err "missing required key \"remote_root\""
    | Some root -> absolute_path "remote_root" root in
  (* RFC effect-mode-stays-inside-the-keeper-root D3. Landlock only grants, so
     a granted root cannot be taken back below where it was given. A root that
     is the jail, holds it or lies inside it would hand the payload the whole
     jail or one Keeper's part of it; a jail under a system read root would
     let every payload read every Keeper's tokens from there. Each overlap is
     refused here, when the config is read. *)
  let overlaps_jail root =
    let root = lexical_path root in
    let jail = lexical_path remote_root in
    is_beneath ~ancestor:root ~path:jail || is_beneath ~ancestor:jail ~path:root
  in
  let* () =
    match List.find_opt overlaps_jail effect_system_read_roots with
    | Some _ -> err "remote_root must not be, contain or lie inside a system read root"
    | None -> Ok ()
  in
  let env_allowlist =
    match List.assoc_opt "env_allowlist" entries with
    | None -> []
    | Some v ->
      String.split_on_char ',' v
      |> List.map String.trim
      |> List.filter (fun s -> s <> "") in
  let* payload_path =
    match List.assoc_opt "path" entries with
    | None -> Ok default_payload_path
    | Some value -> path_list "path" value in
  let* env_file =
    match List.assoc_opt "env_file" entries with
    | None -> Ok None
    | Some file -> Result.map Option.some (absolute_path "env_file" file) in
  let* scratch_root =
    match List.assoc_opt "scratch_root" entries with
    | None -> Ok Exec_ssh_protocol.default_scratch_root
    | Some root -> absolute_path "scratch_root" root in
  let granted_roots key =
    match List.assoc_opt key entries with
    | None -> Ok []
    | Some value ->
      let* roots = path_list key value in
      (match List.find_opt overlaps_jail roots with
       | Some _ -> err "%s must not name, contain or lie inside remote_root" key
       | None -> Ok roots)
  in
  let* read_roots = granted_roots "read_roots" in
  let* write_roots = granted_roots "write_roots" in
  (* RFC effect-mode-stays-inside-the-keeper-root D2. The Effect box opens the
     shared tmp to every payload, and a write root is every Keeper's to
     change. A granted root, or a program in [path], that lies under either
     is a place where one Keeper replaces what the next payload runs or
     reads with its own token. Refused here, when the config is read. *)
  let* () =
    match List.find_opt (beneath_any [ effect_shared_tmp ]) (read_roots @ write_roots) with
    | Some _ -> err "read_roots and write_roots must not lie inside the shared tmp directory"
    | None -> Ok ()
  in
  let* () =
    match List.find_opt (beneath_any write_roots) read_roots with
    | Some _ -> err "read_roots must not lie inside a write_roots entry"
    | None -> Ok ()
  in
  (* RFC effect-mode-stays-inside-the-keeper-root D2. A program in [path] is
     run by every payload of the endpoint with its own token, so it may not
     lie under a write root, wherever that root lies: a system read root
     above it would otherwise take the entry for granted. The env file is
     read for every payload, so one kept where a payload can write would let
     it hand the next payload its own environment. Refused when the config is
     read, by the entry's number; the env file's place is the operator's, so
     its message names no path. *)
  let* () =
    match
      List.find_mapi
        (fun index entry -> if beneath_any write_roots entry then Some index else None)
        payload_path
    with
    | None -> Ok ()
    | Some index -> err "path entry %d lies under a write_roots entry" (index + 1)
  in
  let* () =
    match env_file with
    | None -> Ok ()
    | Some file ->
      let beneath_tmp = beneath_any [ effect_shared_tmp ] file in
      let beneath_write = beneath_any write_roots file in
      if beneath_tmp then err "env_file must not lie inside the shared tmp directory"
      else if beneath_write then err "env_file must not lie inside a write_roots entry"
      else Ok ()
  in
  (* RFC effect-mode-stays-inside-the-keeper-root D3. A program in [path] has
     to be readable and executable inside the Effect box, or every request
     fails with EACCES before it starts. Known here, when the config is read,
     and by the entry's number. *)
  let* () =
    let granted entry = beneath_any (effect_system_read_roots @ read_roots) entry in
    match
      List.find_mapi (fun index entry -> if granted entry then None else Some index) payload_path
    with
    | None -> Ok ()
    | Some index ->
      err "path entry %d is not under a system read root or a read_roots entry" (index + 1)
  in
  Ok { remote_root; env_allowlist; payload_path; env_file; scratch_root; read_roots; write_roots }

let render_config (config : config) =
  let roots_line key = function
    | [] -> []
    | roots -> [ key ^ "=" ^ String.concat ":" roots ]
  in
  String.concat "\n"
    ([ "remote_root=" ^ config.remote_root
     ; "env_allowlist=" ^ String.concat "," config.env_allowlist
     ; "path=" ^ String.concat ":" config.payload_path
     ; "scratch_root=" ^ config.scratch_root
     ]
     @ (match config.env_file with
        | None -> []
        | Some path -> [ "env_file=" ^ path ])
     @ roots_line "read_roots" config.read_roots
     @ roots_line "write_roots" config.write_roots
     @ [ "" ])

(* Read here rather than through Env_config_core: the shim is a standalone
   binary deployed to the remote host, where masc's config layer does not
   exist. Its dune stanza names exec_ssh_protocol and unix and nothing else,
   and pulling the config library across would ship that whole layer to every
   exec host. The env-read ratchet counts this site for that reason. *)
let config_path () =
  match Sys.getenv_opt config_env_var with
  | Some p when p <> "" -> p
  | _ -> default_config_path

let root_uid = 0
let group_write_bit = 0o020
let other_write_bit = 0o002

type endpoint_file_writers =
  | Its_group
  | Every_user
  | Its_group_and_every_user

type endpoint_file_refusal =
  | Owned_by of int
  | Writable_by of endpoint_file_writers

(* Whoever can write the config names the payload PATH and the env file, and
   whoever can write the env file sets the environment of every payload on the
   host, the loader path included. The rule for both is sshd's StrictModes for
   an authorized_keys file: owned by root or by the account reading it, and
   written by no one else. The shim's own account is accepted, but it is also
   the account that runs the payloads, and a payload can rewrite a file its
   account owns; a root-owned 0644 file is the one a payload cannot change. *)
let refuse_endpoint_file ~euid ~owner ~perm =
  if owner <> root_uid && owner <> euid
  then Some (Owned_by owner)
  else
    match perm land group_write_bit <> 0, perm land other_write_bit <> 0 with
    | false, false -> None
    | true, false -> Some (Writable_by Its_group)
    | false, true -> Some (Writable_by Every_user)
    | true, true -> Some (Writable_by Its_group_and_every_user)

let endpoint_file_writers_text = function
  | Its_group -> "its group"
  | Every_user -> "every user"
  | Its_group_and_every_user -> "its group and every user"

(* Only a regular file is read, and whether the path is one is decided before a
   byte is read. The open is nonblocking, so a FIFO nobody writes to does not
   hang it; the kind then comes from the descriptor, and a FIFO, a device or a
   directory is refused. The owner and mode are judged from the same metadata,
   also before the read, so a refused file is never read. Metadata and bytes
   come from one descriptor, so the verdict is about the same file as the
   content even when the path is replaced in between. The bytes are read to end
   of file rather than to a length taken first, which a file still being written
   would make stale. Until the channel exists the descriptor is closed directly;
   once it exists the channel owns the descriptor and [close_in_noerr] is its
   only close, as Unix.in_channel_of_descr asks. *)
let read_endpoint_file ~what path =
  let config_err fmt =
    Printf.ksprintf (fun m -> Error (Error.make Error.Config_error m)) fmt in
  let cannot_read operation detail =
    config_err "cannot read %s %s: %s: %s" what path operation detail in
  let close_descriptor fd = try Unix.close fd with Unix.Unix_error _ -> () in
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (error, operation, _) ->
    cannot_read operation (Unix.error_message error)
  | fd ->
    let euid = Unix.geteuid () in
    let verdict =
      match Unix.fstat fd with
      | exception Unix.Unix_error (error, operation, _) ->
        cannot_read operation (Unix.error_message error)
      | { Unix.st_kind = Unix.S_REG; st_uid; st_perm; _ } ->
        (match refuse_endpoint_file ~euid ~owner:st_uid ~perm:st_perm with
         | None -> Ok ()
         | Some (Owned_by owner) ->
           config_err
             "%s %s is owned by uid %d; only root or the shim's own uid (%d) \
              may own it"
             what path owner euid
         | Some (Writable_by writers) ->
           config_err
             "%s %s is writable by %s (mode %04o); only its owner may write it"
             what path (endpoint_file_writers_text writers) st_perm)
      (* [openfile] follows a symbolic link, so [fstat] never reports [S_LNK];
         the kind is listed so the match stays exhaustive. *)
      | { Unix.st_kind =
            ( Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
            | Unix.S_SOCK )
        ; _
        } ->
        config_err "%s %s is not a regular file" what path
    in
    match verdict with
    | Error _ as refused ->
      close_descriptor fd;
      refused
    | Ok () ->
      (match
         Unix.clear_nonblock fd;
         Unix.in_channel_of_descr fd
       with
       | exception Unix.Unix_error (error, operation, _) ->
         close_descriptor fd;
         cannot_read operation (Unix.error_message error)
       | channel ->
         Fun.protect
           ~finally:(fun () -> close_in_noerr channel)
           (fun () ->
             match In_channel.input_all channel with
             | content -> Ok content
             | exception Sys_error detail -> cannot_read "read" detail))

let read_config_file path =
  Result.bind (read_endpoint_file ~what:"config file" path) parse_config

let load_config () = read_config_file (config_path ())

let read_env_file = function
  | None -> Ok no_endpoint_env
  | Some path ->
    Result.bind (read_endpoint_file ~what:"env_file" path) (parse_env_file ~path)

(* Named and reachable for the same reason as [jail_for_request]: the config
   naming an env file, reading it and layering it under the wire are three
   steps, and a composition only reachable through stdin is one no test pins. *)
let payload_env ~(config : config) ~base_env ~request_env =
  Result.map
    (fun endpoint_env ->
      synthesize_env
        ~path:(String.concat ":" config.payload_path)
        ~endpoint_env ~base_env ~allowlist:config.env_allowlist ~request_env)
    (read_env_file config.env_file)

(* {1 Framing} *)

let max_frame_bytes = Int64.of_int (256 * 1024 * 1024)

exception Short_read

let read_fully fd len =
  let buf = Bytes.create len in
  let rec loop off =
    if off < len
    then (
      let n = Unix.read fd buf off (len - off) in
      if n = 0 then raise Short_read;
      loop (off + n)) in
  loop 0;
  Bytes.unsafe_to_string buf

let read_frame fd =
  try
    let hdr = read_fully fd 8 in
    let len = Bytes.get_int64_be (Bytes.unsafe_of_string hdr) 0 in
    if Int64.compare len 0L < 0 || Int64.compare len max_frame_bytes > 0
    then
      Error
        (Printf.sprintf
           "remote_ssh_transport_error: frame length %Ld bytes is out of bounds"
           len)
    else (
      let body = read_fully fd (Int64.to_int len) in
      match Exec_ssh_protocol.decode_request (hdr ^ body) with
      | Error _ as e -> e
      | Ok (req, stdin_payload) -> Ok (req, stdin_payload))
  with
  | Short_read ->
    Error "remote_ssh_transport_error: truncated frame on shim stdin"

(* {1 Supervision loop} *)

let rec write_all fd s off len =
  if len > 0
  then
    match Unix.write fd (Bytes.unsafe_of_string s) off len with
    | n -> write_all fd s (off + n) (len - n)
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> write_all fd s off len

(* {1 Execution plan} *)

(* The box a payload runs in. Observe may not write the filesystem or open a
   socket; Guest_local may write and may not open a socket; Effect is an
   allowlist that leaves sockets alone: the request root, /tmp and the granted
   roots writable, the system read roots read-only (RFC
   effect-mode-stays-inside-the-keeper-root D1·D2). *)
type box =
  | Observe_box
  | Guest_local_box
  | Effect_box

type execution_plan =
  | Run_boxed of box
  | Refuse_observe_unsupported
  | Refuse_effect_unsupported

(* Decided from the request's mode and this kernel's answer, and nowhere
   else: a box the kernel cannot build is a refusal, never a quiet fall
   back to running unboxed. *)
let plan_for_mode ~supported ~effect_supported = function
  | Exec_ssh_protocol.Effect ->
    if effect_supported then Run_boxed Effect_box else Refuse_effect_unsupported
  | Exec_ssh_protocol.Observe ->
    if supported then Run_boxed Observe_box else Refuse_observe_unsupported
  | Exec_ssh_protocol.Guest_local ->
    if supported then Run_boxed Guest_local_box else Refuse_observe_unsupported

(* One directory per boxed run, the only place a boxed payload may write.
   It is also the payload's HOME and TMPDIR so tools that cache (gh) or
   need a temp file find somewhere that exists; it is removed after the
   run, so nothing written there outlives the call. *)
let make_scratch ~root =
  let name =
    Printf.sprintf "masc-observe-%d-%08x" (Unix.getpid ())
      (Random.State.bits (Random.State.make_self_init ()) land 0xffffffff) in
  let path = Filename.concat root name in
  match Unix.mkdir path 0o700 with
  | () -> Ok path
  | exception Unix.Unix_error (code, call, arg) ->
    Error
      (Printf.sprintf "%s: cannot create scratch under %s: %s(%s): %s"
         observe_scratch_code root call arg (Unix.error_message code))

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
    (match Sys.readdir path with
     | entries -> Array.iter (fun name -> remove_tree (Filename.concat path name)) entries
     | exception (Sys_error _ | Unix.Unix_error _) -> ());
    (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
    (try Unix.unlink path with Unix.Unix_error _ -> ())
  | exception (Unix.Unix_error _ | Sys_error _) -> ()

(* The names in the scratch are the payload's, and a process it left behind
   can change where one leads while the tree is walked. So a child walks it
   with the payload's own box on, and the kernel removes nothing outside the
   scratch. The scratch itself lies outside its box and goes last, empty. *)
let remove_scratch scratch =
  let rec reap walker =
    match Unix.waitpid [] walker with
    | _ -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap walker
    (* A shim started with SIGCHLD ignored has no status to read. The wait
       has lasted until the walker's end all the same. *)
    | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
  in
  (match Unix.fork () with
   | 0 ->
     Fun.protect
       ~finally:(fun () -> Unix._exit 0)
       (fun () ->
         match restrict_self scratch true true with
         | Box_applied -> remove_tree scratch
         | Box_refused_no_new_privs | Box_refused_write | Box_refused_socket -> ())
   | walker -> reap walker
   | exception Unix.Unix_error _ -> ());
  try Unix.rmdir scratch with Unix.Unix_error _ -> ()

(* Diagnostic trace: one line per request in a per-uid 0700 directory on tmpfs,
   so the mode a request was framed with and the plan it actually got are
   readable without exposing a world-writable /tmp race or FIFO hang. A
   request whose Effect box left write roots out has a second line that says
   which. *)
let request_trace_byte_cap = 4 * 1024 * 1024
let request_trace_file = "requests.log"

let same_file judged found =
  judged.Unix.st_dev = found.Unix.st_dev && judged.Unix.st_ino = found.Unix.st_ino

(* Payloads run as this user and their Effect box opens /tmp, so what stands
   at the trace's names can change between two calls. The directory is entered
   and then asked whether it is the one that was judged; from inside it the
   file's name leads nowhere else. The file is asked again once it is open. A
   line goes into the trace or nowhere. *)
let append_to_trace line =
  let euid = Unix.geteuid () in
  let is_owned_dir st =
    match st.Unix.st_kind with
    | Unix.S_DIR -> st.Unix.st_uid = euid
    | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> false
  in
  let is_owned_reg st =
    match st.Unix.st_kind with
    | Unix.S_REG -> st.Unix.st_uid = euid && st.Unix.st_size <= request_trace_byte_cap
    | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> false
  in
  let append_here () =
    (* O_EXCL makes a file only where nothing stands, not even a link. *)
    (match
       Unix.openfile request_trace_file
         [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ]
         0o600
     with
     | fd -> Unix.close fd
     | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let judged = Unix.lstat request_trace_file in
    if is_owned_reg judged then begin
      let fd =
        Unix.openfile request_trace_file
          [ Unix.O_WRONLY; Unix.O_APPEND; Unix.O_NONBLOCK; Unix.O_CLOEXEC ]
          0
      in
      Fun.protect
        ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
        (fun () ->
          if same_file judged (Unix.fstat fd) then
            ignore (Unix.write_substring fd line 0 (String.length line)))
    end
  in
  let dir = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "masc-shim-%d" euid) in
  (match Unix.mkdir dir 0o700 with
   | () -> ()
   | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let judged = Unix.lstat dir in
  if is_owned_dir judged then begin
    let before = Unix.getcwd () in
    Fun.protect
      ~finally:(fun () -> try Unix.chdir before with Unix.Unix_error _ -> ())
      (fun () ->
        Unix.chdir dir;
        if same_file judged (Unix.stat Filename.current_dir_name) then append_here ())
  end

let trace_request ~mode ~plan argv =
  let line =
    Printf.sprintf "%d v=%s mode=%s plan=%s argv0=%s\n"
      (int_of_float (Unix.time ()))
      (string_of_int Exec_ssh_protocol.protocol_version ^ Shim_build_id.suffix)
      (Exec_ssh_protocol.mode_to_string mode) plan
      (* The request's text, escaped: an argument is not
         checked, and a newline in it would write a line here. *)
      (String.escaped (match argv with arg0 :: _ -> arg0 | [] -> "-"))
  in
  try append_to_trace line with Unix.Unix_error _ | Sys_error _ -> ()
;;

let scratch_env ~scratch env =
  let upsert (k, v) env = (k, v) :: List.remove_assoc k env in
  env |> upsert ("HOME", scratch) |> upsert ("TMPDIR", scratch)

(* Setup can be refused by one of the child's own two rules. The
   acknowledgement channel is typed, so the refusal crosses as its rule's
   name, not as prose the parent would have to re-read out of stderr. *)
exception Sandbox_refused_socket
exception Sandbox_refused_write

(* {1 Effect box} *)

(* The character devices an Effect box opens, all of the memory driver
   (major 1). What stands at the path must be exactly that device, not a
   symlink or a file put in its place. /dev/null alone is writable. *)
let effect_system_devices =
  [ ("/dev/null", true, 1, 3)
  ; ("/dev/zero", false, 1, 5)
  ; ("/dev/urandom", false, 1, 9)
  ; ("/dev/random", false, 1, 8) ]

(* The directory an Effect payload gets as TMPDIR, under its own root (RFC
   effect-mode-stays-inside-the-keeper-root D4). [None] when it is not there
   and cannot be made: a request whose root the shim may not write, the
   server's own endpoint-root requests, keeps the TMPDIR it brought. A file
   or a symlink at the path is not used. *)
let effect_tmp_directory root =
  let directory = Filename.concat root ".tmp" in
  let is_directory () =
    match Unix.lstat directory with
    | { Unix.st_kind = Unix.S_DIR; _ } -> true
    | { Unix.st_kind =
          (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK); _
      } ->
      false
    | exception Unix.Unix_error _ -> false
  in
  if is_directory () then Some directory
  else
    match Unix.mkdir directory 0o700 with
    | () -> Some directory
    | exception Unix.Unix_error (Unix.EEXIST, _, _) when is_directory () -> Some directory
    | exception Unix.Unix_error _ -> None

(* Effect's HOME is the request root (RFC ... D4). Keepers on one endpoint
   share an account, and a HOME they all may write lets one Keeper's
   ~/.gitconfig run a command inside another Keeper's box. *)
let effect_env ~root ?tmpdir env =
  let upsert (k, v) env = (k, v) :: List.remove_assoc k env in
  let env = upsert ("HOME", root) env in
  match tmpdir with
  | Some tmpdir -> upsert ("TMPDIR", tmpdir) env
  | None -> env

(* The system read root the request root resolves under, if any. The config
   check of remote_root compares spellings; a link between the spelling and
   the directory can still put every Keeper's token under /opt, which the box
   opens to each of them. *)
let system_read_root_of path =
  let resolved = Unix.realpath path in
  List.find_opt
    (fun root ->
       try is_beneath ~ancestor:(Unix.realpath root) ~path:resolved with
       | Unix.Unix_error _ -> false)
    effect_system_read_roots

(* Where a path really is, or [None] when it is not on this host. *)
let resolved_opt path =
  try Some (Unix.realpath path) with Unix.Unix_error _ -> None

(* The places of one request, read on the resolved paths: where every payload
   of the endpoint can write, and the endpoint root. {!parse_config} compares
   spellings and cannot see a link in a parent directory, and the program
   lookup follows links. So the same rules are read again here, when the
   request runs. A path that is not on this host belongs to none of the
   places. *)
type resolved_places = {
  writable : string -> bool;
      (** Under the shared tmp or a [write_roots] entry. *)
  inside_jail : string -> bool;
      (** [remote_root] itself or a path under it. *)
  above_jail : string -> bool;
      (** A directory that holds [remote_root]. *)
}

let resolved_places ~jail ~write_roots =
  let resolved_write_roots = List.filter_map resolved_opt write_roots in
  let resolved_jail = resolved_opt jail in
  let writable path =
    beneath_any (Option.to_list (resolved_opt effect_shared_tmp) @ resolved_write_roots) path
  in
  let inside_jail path =
    match resolved_jail with
    | Some jail -> is_beneath ~ancestor:jail ~path
    | None -> false
  in
  let above_jail path =
    match resolved_jail with
    | Some jail -> is_beneath ~ancestor:path ~path:jail
    | None -> false
  in
  { writable; inside_jail; above_jail }

let effect_failure fmt =
  Printf.ksprintf (fun m -> Error (Error.make Error.Effect_box_error m)) fmt

(* The config's rules on the resolved places, before the box is built. A
   granted root may not resolve inside the endpoint root or to a directory
   above it, where it would open every Keeper's root to this one; a read
   root, a [path] entry and the env file may not resolve where every payload
   can write, since one could replace what the next one runs or is given. An
   error names the key and the entry's number, never a path. *)
let check_resolved_targets ~places ~write_roots ~read_roots ~payload_path ~env_file =
  let open Result.Syntax in
  (* The number, from one, of the first entry that is on this host and
     resolves to a place [belongs]. *)
  let first_in entries belongs =
    List.find_mapi
      (fun index entry ->
         match resolved_opt entry with
         | Some resolved when belongs resolved -> Some (index + 1)
         | Some _ | None -> None)
      entries
  in
  let* () =
    match first_in write_roots places.inside_jail with
    | Some entry -> effect_failure "write_roots entry %d resolves inside remote_root" entry
    | None -> Ok ()
  in
  let* () =
    match first_in write_roots places.above_jail with
    | Some entry ->
      effect_failure "write_roots entry %d resolves to remote_root or to a directory above it" entry
    | None -> Ok ()
  in
  let* () =
    match first_in read_roots places.writable with
    | Some entry ->
      effect_failure "read_roots entry %d resolves under a write_roots entry or the shared tmp directory"
        entry
    | None -> Ok ()
  in
  let* () =
    match first_in read_roots places.inside_jail with
    | Some entry -> effect_failure "read_roots entry %d resolves inside remote_root" entry
    | None -> Ok ()
  in
  let* () =
    match first_in read_roots places.above_jail with
    | Some entry ->
      effect_failure "read_roots entry %d resolves to remote_root or to a directory above it" entry
    | None -> Ok ()
  in
  let* () =
    match first_in payload_path places.writable with
    | Some entry ->
      effect_failure "path entry %d resolves under a write_roots entry or the shared tmp directory"
        entry
    | None -> Ok ()
  in
  let* () =
    match first_in payload_path places.inside_jail with
    | Some entry -> effect_failure "path entry %d resolves inside remote_root" entry
    | None -> Ok ()
  in
  let* () =
    match first_in payload_path places.above_jail with
    | Some entry ->
      effect_failure "path entry %d resolves to remote_root or to a directory above it" entry
    | None -> Ok ()
  in
  match env_file with
  | None -> Ok ()
  | Some file ->
    (match resolved_opt file with
     | Some resolved when places.writable resolved ->
       effect_failure "env_file resolves under a write_roots entry or the shared tmp directory"
     | Some _ | None -> Ok ())

(* The program a lookup has just found, read again where it really is. The
   entries of [path] were read a moment ago; this is the file itself. A link
   standing in a clean directory can name a program in a place every Keeper
   can write, and so can a directory that was not there when the entries were
   read and is now: either way one Keeper would hand the next one the program
   it runs with its own token. The lookup has just found the file, so a path
   that does not resolve now was changed in between, and is refused rather
   than run unread. Resolving asks of the directories on the way what the
   exec asks, search permission, and nothing of the program: one the account
   may execute but not read still resolves, on glibc and on the musl the
   release shim is built with. What is left open is the moment between this
   read and the exec, and the programs a shell or an interpreter that the
   request runs looks up later: those get the payload's [path] and no read. The RFC's
   section 5 has both. A program the request names with a slash is the
   Keeper's own choice, under its own box, and is not read here. *)
let check_resolved_program ~places program =
  match resolved_opt program with
  | None -> effect_failure "the program found through path= cannot be resolved"
  | Some resolved when places.writable resolved ->
    effect_failure "the program found through path= resolves under a write_roots entry or the shared tmp directory"
  | Some resolved when places.inside_jail resolved ->
    effect_failure "the program found through path= resolves inside remote_root"
  | Some _ -> Ok ()

(* Builds the Effect box, for the caller to put on and close. A system path this host does not
   have gets no rule: there is nothing to open. Every other failure is
   [Error]. A root the config declares is named by its key and its entry's
   number, never its path (the config's rule). The system roots, the devices
   and /tmp are fixed names of this shim, not config text, so they are named.
   A declared root and the request root are opened without following a link
   and must be directories: a payload that can write the link's directory
   could point one at another Keeper's root, and the rule would follow.

   A write root that is not on this host grants nothing and the request runs:
   a guest has its build volume on one backend and not on another, while the
   host's config names it for both (RFC effect-mode-stays-inside-the-keeper-root
   D6). A write root only adds access, so one that is missing takes none away,
   and [absent_write_roots] names those entries, since the box is then
   smaller than the config says. A read root that is not there refuses the
   request: [path] may name the toolchain under it, and the refusal says
   which entry. *)
type effect_box = {
  ruleset : Unix.file_descr;
  absent_write_roots : int list;
}

let build_effect_box ~request_root ~read_roots ~write_roots =
  let failure = effect_failure in
  let because call code = Printf.sprintf "%s(%s)" (Unix.error_message code) call in
  let cannot_grant what call code =
    failure "%s cannot be granted: %s" what (because call code)
  in
  let grant_system what grant =
    match grant () with
    | () -> Ok ()
    | exception Unix.Unix_error (Unix.ENOENT, "open", _) -> Ok ()
    | exception Unix.Unix_error (code, call, _) -> cannot_grant what call code
  in
  let grant_declared what grant =
    match grant () with
    | () -> Ok ()
    | exception Unix.Unix_error (code, call, _) -> cannot_grant what call code
  in
  let sequence grants =
    List.fold_left (fun acc grant -> Result.bind acc (fun () -> grant ())) (Ok ()) grants
  in
  match system_read_root_of request_root with
  | exception Unix.Unix_error (code, call, _) ->
    failure "the request root cannot be resolved: %s" (because call code)
  | Some root -> failure "the request root resolves under the system read root %s" root
  | None -> (
      match effect_ruleset () with
      | exception Unix.Unix_error (code, call, _) ->
        failure "the ruleset cannot be created: %s" (because call code)
      | ruleset ->
        let absent = ref [] in
        let granted grant what roots writable =
          List.mapi
            (fun index root ->
               fun () ->
                 grant (Printf.sprintf "%s entry %d" what (index + 1)) (fun () ->
                     effect_grant ruleset root writable true))
            roots
        in
        (* The one root a host may lack. Its entry's number is kept, in the
           config's order. *)
        let write_roots_granted =
          List.mapi
            (fun index root ->
               let entry = index + 1 in
               fun () ->
                 match effect_grant ruleset root true true with
                 | () -> Ok ()
                 | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
                   absent := entry :: !absent;
                   Ok ()
                 | exception Unix.Unix_error (code, call, _) ->
                   cannot_grant (Printf.sprintf "write_roots entry %d" entry) call code)
            write_roots
        in
        let built =
          sequence
            (List.map
               (fun root ->
                  fun () ->
                    grant_system (Printf.sprintf "the system read root %s" root) (fun () ->
                      effect_grant ruleset root false false))
               effect_system_read_roots
             @ List.map
                 (fun (path, writable, major, minor) ->
                    fun () ->
                      grant_system (Printf.sprintf "the system device %s" path) (fun () ->
                        effect_grant_device ruleset path writable major minor))
                 effect_system_devices
             @ [ (fun () ->
                    grant_declared "the request root" (fun () ->
                      effect_grant ruleset request_root true true))
                ; (fun () ->
                    grant_system effect_shared_tmp (fun () ->
                      effect_grant ruleset effect_shared_tmp true false)) ]
             @ write_roots_granted
             @ granted grant_declared "read_roots" read_roots false)
        in
        (match built with
         | Ok () -> Ok { ruleset; absent_write_roots = List.rev !absent }
         | Error err ->
           (try Unix.close ruleset with Unix.Unix_error _ -> ());
           Error err))

let spawn ?(before_exec = fun () -> ()) ?observe_sock
    ~program ~argv ~env ~cwd ()
  =
  let opened = ref [] in
  let pipe ?(cloexec = false) () =
    match Unix.pipe ~cloexec () with
    | (read_fd, write_fd) as pair ->
      opened := read_fd :: write_fd :: !opened;
      pair
    | exception exn -> List.iter Unix.close !opened; raise exn
  in
  let (stdin_r, stdin_w) = pipe () in
  let (stdout_r, stdout_w) = pipe () in
  let (stderr_r, stderr_w) = pipe () in
  let (boundary_r, boundary_w) = pipe ~cloexec:true () in
  match Unix.fork () with
  | exception exn -> List.iter Unix.close !opened; raise exn
  | 0 ->
    (* Child: own session + process group (pgid = pid), pdeathsig set
       pre-exec, pipes wired to 0/1/2, then exec.  Any failure is reported
       on the child's stderr (which the parent streams) and exits 127. *)
    Unix.close boundary_r;
    let sandbox_applied = ref false in
    let acknowledge byte =
      try write_all boundary_w byte 0 1 with Unix.Unix_error _ -> ()
    in
    (try
       ignore (Unix.setsid ());
       set_pdeathsig ();
       (* The shim ignores SIGPIPE (see [main]); ignored dispositions
          survive exec, so re-arm the default or payloads would inherit
          non-standard SIGPIPE semantics. *)
       Sys.set_signal Sys.sigpipe Sys.Signal_default;
       (* Race: the parent may have died between fork and prctl. *)
       if Unix.getppid () = 1 then exit 127;
       Unix.dup2 stdin_r Unix.stdin;
       Unix.dup2 stdout_w Unix.stdout;
       Unix.dup2 stderr_w Unix.stderr;
       List.iter Unix.close
         [ stdin_r; stdin_w; stdout_r; stdout_w; stderr_r; stderr_w ];
       Unix.chdir cwd;
       (* The box goes on last, after every path the shim itself needs is
          resolved, and before the payload has run one instruction. *)
       before_exec ();
       (* task-1575 phase 3: install the observe filter and hand the
          listener fd to the parent over the socketpair's child end. The
          filter must be installed here (after prctl, before execvpe), so
          the listener fd is valid for the whole lifetime of the payload.
          The child's copy of the parent's end is closed first: a
          socketpair has two ends, one per side, and a child that kept
          both would be sending itself a message nobody reads (verified:
          this was exactly the earlier bug -- both sides using the same
          fd meant the parent's [recv_fd] blocked forever on a message
          the child never actually delivered to it). *)
       (match observe_sock with
        | Some (child_end, parent_end) ->
          (try Unix.close parent_end with
           | Unix.Unix_error _ -> ());
          (match
             let listener = observe_install () in
             Fun.protect
               ~finally:(fun () -> Unix.close listener)
               (fun () -> Shim_fdpass.send_fd child_end listener)
           with
           | () -> Unix.close child_end
           | exception Unix.Unix_error _ -> raise Sandbox_refused_socket)
        | None -> ());
       (* This private pipe carries at most two bytes and never payload text.
          Only the child can acknowledge applied restrictions. The write end
          closes on exec; no acknowledgement is not evidence of success. *)
       acknowledge "A";
       sandbox_applied := true;
       (* [program] is argv's program resolved against the payload path
          (resolve_program); none found reads as the ENOENT execvpe reported
          before, through the same exit-127 path below. *)
       let program =
         match program with
         | Some path -> path
         | None -> raise (Unix.Unix_error (Unix.ENOENT, "execvpe", List.hd argv))
       in
       Unix.execvpe program (Array.of_list argv)
         (Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env))
     with
     | Sandbox_refused_socket ->
       acknowledge "N";
       Unix.close boundary_w;
       exit 127
     | Sandbox_refused_write ->
       acknowledge "W";
       Unix.close boundary_w;
       exit 127
     | exn ->
       acknowledge (if !sandbox_applied then "E" else "S");
       Unix.close boundary_w;
       (try
          output_string stderr
            ("masc-exec-shim: " ^ Printexc.to_string exn ^ "\n");
          flush stderr
        with
        (* output_string and flush raise Sys_error; this is not a catch-all, so
           anything else -- including an exception this library cannot name --
           leaves untouched. *)
        | Sys_error _ -> ());
       exit 127)
  | pid ->
    let prepared = ref false in
    Fun.protect
      ~finally:(fun () ->
        if not !prepared then
          (* fork succeeded, so descriptor preparation failure is not proof
             the child refused to run. Reap before dropping its handles. *)
          Fun.protect
            ~finally:(fun () ->
              List.iter
                (fun fd -> try Unix.close fd with
                  | Unix.Unix_error (Unix.EBADF, _, _) -> ())
                !opened)
            (fun () ->
              let kill target =
                try Unix.kill target Sys.sigkill with
                | Unix.Unix_error (Unix.ESRCH, _, _) -> ()
              in
              kill (-pid);
              kill pid;
              let rec reap () =
                match Unix.waitpid [] pid with
                | _ -> ()
                | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
              in
              reap ()))
      (fun () ->
        Unix.close boundary_w;
        Unix.close stdin_r;
        Unix.close stdout_w;
        Unix.close stderr_w;
        Unix.set_nonblock stdout_r;
        Unix.set_nonblock stderr_r;
        Unix.set_nonblock stdin_w;
        Unix.set_nonblock boundary_r;
        (* task-1575: receive the listener fd the child just sent over the
           socketpair's parent end. [None] is "observe mode was not
           requested". The parent's own copy of the child's end is closed
           first -- keeping it open would not corrupt this single
           exchange, but it would leave an extra live reference on the
           end the child uses, and a fd this process has no business
           holding once the handoff is done. The supervisor is the sole
           receiver. Readiness admits one receive; O_NONBLOCK does not make
           seccomp's receive ioctl nonblocking. *)
        let listener_fd =
          match observe_sock with
          | None -> Unix.stdin
          | Some (child_end, parent_end) ->
            (try Unix.close child_end with
             | Unix.Unix_error _ -> ());
            Fun.protect
              ~finally:(fun () ->
                try Unix.close parent_end with
                | Unix.Unix_error _ -> ())
              (fun () ->
                (* If the child refused setup before sending the listener fd
                   (e.g. Landlock/seccomp refusal writing "W"/"N"/"S" to
                   [boundary_w] and exiting 127), [recv_fd] raises [Failure]
                   or [Unix_error] on EOF. Fall back to [Unix.stdin] (observe
                   inactive) so supervision still reaps the child, cleans
                   scratch, and reads the exact boundary receipt from
                   [boundary_r]. *)
                match Shim_fdpass.recv_fd parent_end with
                | fd -> fd
                | exception (Failure _ | Unix.Unix_error _) -> Unix.stdin)
        in
        let handles =
          (pid, stdin_w, stdout_r, stderr_r, boundary_r, listener_fd)
        in
        prepared := true;
        handles)

let child_boundary_of_ack = function
  | "A" -> Exec_ssh_protocol.Sandbox_applied
  | "AE" -> Exec_failed
  | "S" -> Setup_failed
  (* "N"/"W" are the child attributing a setup refusal to its own rule:
     "N" is the seccomp socket filter, "W" the Landlock write ruleset. The
     child knows this from the syscall that failed, never from anything
     the payload printed. *)
  | "N" -> Exec_ssh_protocol.Refused_socket
  | "W" -> Exec_ssh_protocol.Refused_write
  | _ -> Child_ack_unavailable

let read_child_boundary fd =
  let bytes = Bytes.create 3 in
  let rec read count =
    if count = Bytes.length bytes then count
    else
      match Unix.read fd bytes count (Bytes.length bytes - count) with
      | 0 -> count
      | n -> read (count + n)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> read count
      | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> count
  in
  child_boundary_of_ack (Bytes.sub_string bytes 0 (read 0))

(* One fixed-size buffer per direction. A slow peer stops reads from that
   direction; no string accumulator grows with a live stream. *)
module Stream_pending = struct
  type t = { bytes : bytes; mutable first : int; mutable past : int }
  let capacity_bytes = 256 * 1024
  let create () = { bytes = Bytes.create capacity_bytes; first = 0; past = 0 }
  let length t = t.past - t.first
  let empty t = t.first = t.past
  let clear t = t.first <- 0; t.past <- 0
  let space t = Bytes.length t.bytes - length t
  let compact t =
    if t.first > 0 then begin
      let count = length t in
      Bytes.blit t.bytes t.first t.bytes 0 count;
      t.first <- 0;
      t.past <- count
    end
  let append t text =
    compact t;
    let count = String.length text in
    if count > space t then invalid_arg "control frame exceeds supervisor buffer";
    Bytes.blit_string text 0 t.bytes t.past count;
    t.past <- t.past + count
  let read t fd =
    compact t;
    let count = Unix.read fd t.bytes t.past (space t) in
    t.past <- t.past + count;
    count
  let write t fd =
    let count = Unix.single_write fd t.bytes t.first (length t) in
    t.first <- t.first + count;
    if empty t then clear t
end

(* Why the peer did not get all of a run's output. The run is then reported
   as a shim error: its child's exit alone would read as a whole result. *)
type output_failure = Output_peer_closed | Output_drain_incomplete

(* Every instant in this loop is an interval's endpoint -- the timeout, the
   SIGKILL grace, the post-reap drain -- and none is reported as a time. So
   they are read off a clock no correction moves; see [Shim_clock]. *)
let supervise ~v ~pid ~stdin_w ~stdout_r ~stderr_r ~stdin_payload
    ~listener_fd ~timeout_sec =
  let module Pending = Stream_pending in
  let output = Pending.create () in
  let errors = Pending.create () in
  let observe_active = ref (listener_fd <> Unix.stdin) in
  let observed = ref [] in
  let deadline = Shim_clock.elapsed_seconds () +. timeout_sec in
  let payload_off = ref 0 in
  let payload_len = String.length stdin_payload in
  let stdin_open = ref (payload_len > 0) in
  if payload_len = 0 then (try Unix.close stdin_w with Unix.Unix_error _ -> ());
  let out_open = ref true and err_open = ref true in
  let chan_eof = ref false in
  let out_dead = ref false and err_dead = ref false in
  let status = ref None in
  let timed_out = ref false in
  let kill_started = ref false in
  let kill_remaining = ref [] in
  let grace_until = ref None in
  let reaped_at = ref None in
  let output_failure = ref None in
  let fail_output failure =
    match !output_failure with None -> output_failure := Some failure | Some _ -> () in
  let close_if_open flag fd =
    if !flag then begin
      flag := false;
      try Unix.close fd with Unix.Unix_error _ -> ()
    end
  in
  let send_to_pgid sig_ =
    try Unix.kill (-pid) sig_ with
    | Unix.Unix_error _ -> () in
  let rec step_kill now =
    match !kill_remaining with
    | Sigterm_pgid :: tl ->
      send_to_pgid Sys.sigterm;
      kill_remaining := tl;
      step_kill now
    | Sigkill_pgid :: tl ->
      send_to_pgid Sys.sigkill;
      kill_remaining := tl;
      step_kill now
    | Wait_grace g :: tl ->
      (match !grace_until with
       | None -> grace_until := Some (now +. g)
       | Some t when now >= t ->
         grace_until := None;
         kill_remaining := tl;
         step_kill now
       | Some _ -> ())
    | [] -> () in
  let start_kill trigger =
    if !status = None && not !kill_started
    then (
      kill_started := true;
      kill_remaining := kill_policy trigger;
      step_kill (Shim_clock.elapsed_seconds ())) in
  let poll_child () =
    match !status with
    | Some _ -> ()
    | None ->
      (match Unix.waitpid [ Unix.WNOHANG ] pid with
       | 0, _ -> ()
       | _, st ->
         status := Some st;
         reaped_at := Some (Shim_clock.elapsed_seconds ())
       | exception Unix.Unix_error (Unix.EINTR, _, _) -> ()) in
  let read_output fd open_ dead pending =
    try
      if !dead then begin
        Pending.clear pending;
        let count = Pending.read pending fd in
        Pending.clear pending;
        if count = 0 then close_if_open open_ fd
      end else if Pending.read pending fd = 0 then close_if_open open_ fd
    with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
  in
  let write_output dst_fd dead pending =
    try Pending.write pending dst_fd with
    | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
    | Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) ->
      dead := true;
      Pending.clear pending;
      fail_output Output_peer_closed;
      start_kill On_eof
  in
  let unfinished () =
    !status = None || !out_open || !err_open
    || not (Pending.empty output) || not (Pending.empty errors)
  in
  let finish () =
    List.iter
      (function
        | Sigterm_pgid -> send_to_pgid Sys.sigterm
        | Sigkill_pgid -> send_to_pgid Sys.sigkill
        | Wait_grace _ -> ())
      (kill_policy On_child_exit);
    (match !status with
     | Some _ -> ()
     | None ->
       (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
       let rec reap () =
         match Unix.waitpid [] pid with
         | _, st -> status := Some st
         | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
         | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
       in
       reap ());
    close_if_open stdin_open stdin_w;
    close_if_open out_open stdout_r;
    close_if_open err_open stderr_r
  in
  Fun.protect ~finally:finish (fun () ->
    Shim_stream.with_nonblocking Unix.stdout (fun () ->
    Shim_stream.with_nonblocking Unix.stderr (fun () ->
    while unfinished () do
      let now = Shim_clock.elapsed_seconds () in
      if !status = None && (not !kill_started) && now >= deadline
      then (
        timed_out := true;
        start_kill On_timeout);
      step_kill now;
      poll_child ();
      (match !reaped_at with
       | Some t when now -. t > Shim_stream.drain_grace_sec ->
         close_if_open out_open stdout_r;
         close_if_open err_open stderr_r;
         (* The last pass may have read bytes it had not written yet. A peer
            that keeps up takes them here, so a background process that is
            still printing does not make a finished run incomplete. *)
         write_output Unix.stdout out_dead output;
         write_output Unix.stderr err_dead errors;
         if not (Pending.empty output && Pending.empty errors)
         then fail_output Output_drain_incomplete;
         Pending.clear output;
         Pending.clear errors
       | Some _ | None -> ());
      if unfinished () then begin
        let readfds =
          (if !out_open && (!out_dead || Pending.space output > 0) then [ stdout_r ] else [])
          @ (if !err_open && (!err_dead || Pending.space errors > 0) then [ stderr_r ] else [])
          @ (if !observe_active then [ listener_fd ] else [])
          @ if !chan_eof then [] else [ Unix.stdin ] in
        let writefds =
          (if !stdin_open then [ stdin_w ] else [])
          @ (if not !out_dead && not (Pending.empty output) then [ Unix.stdout ] else [])
          @ (if not !err_dead && not (Pending.empty errors) then [ Unix.stderr ] else []) in
        let select_timeout =
          let quantum = Shim_stream.lifecycle_poll_sec in
          let t =
            match !status, !timed_out with
            | None, false -> min quantum (max 0.0 (deadline -. now))
            | None, true | Some _, (false | true) -> quantum in
          match !grace_until with
          | Some g -> min t (max 0.0 (g -. now))
          | None -> t in
        let rec select_retry () =
          try Unix.select readfds writefds [] select_timeout with
          | Unix.Unix_error (Unix.EINTR, _, _) -> select_retry () in
        let (rdy_r, rdy_w, _) = select_retry () in
        if !out_open && List.memq stdout_r rdy_r
        then read_output stdout_r out_open out_dead output;
        if !err_open && List.memq stderr_r rdy_r
        then read_output stderr_r err_open err_dead errors;
        if !observe_active && List.memq listener_fd rdy_r
        then (
          match drain_one listener_fd with
          | -2 -> ()
          | -1 -> observe_active := false; Unix.close listener_fd
          | syscall_no -> observed := syscall_no :: !observed);
        if (not !chan_eof) && List.memq Unix.stdin rdy_r
        then (
          let junk = Bytes.create 4096 in
          match Unix.read Unix.stdin junk 0 (Bytes.length junk) with
          | 0 ->
            chan_eof := true;
            start_kill On_eof
          | _ -> ()
          | exception Unix.Unix_error (Unix.EINTR, _, _) -> ());
        if !stdin_open && List.memq stdin_w rdy_w
        then (
          match
            Unix.write stdin_w
              (Bytes.unsafe_of_string stdin_payload)
              !payload_off (payload_len - !payload_off)
          with
          | n ->
            payload_off := !payload_off + n;
            if !payload_off >= payload_len
            then close_if_open stdin_open stdin_w
          | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
          | exception Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) ->
            close_if_open stdin_open stdin_w);
        if not !out_dead && List.memq Unix.stdout rdy_w
        then write_output Unix.stdout out_dead output;
        if not !err_dead && List.memq Unix.stderr rdy_w
        then write_output Unix.stderr err_dead errors
      end
    done;
    let st = match !status with
      | Some st -> st
      | None -> snd (Unix.waitpid [] pid) in
    trailer_of_status ~v ~timed_out:!timed_out ~observed_syscalls:(List.rev !observed) st,
    (* Nobody reads the output of a run stopped on its time budget as whole,
       and the timeout is what its caller acts on. *)
    if !timed_out then None else !output_failure)))

(* Unlike a framed input, the channel is both payload input and cancellation
   authority. poll(HUP) remains active when the input buffer is full, so a
   child that never reads stdin cannot hide its caller's disappearance. *)
let supervise_interactive ~v ~pid ~stdin_w ~stdout_r ~stderr_r
    ~listener_fd ~timeout_sec ~acceptance_frame =
  let module Pending = Stream_pending in
  let input = Pending.create () in
  let output = Pending.create () in
  let errors = Pending.create () in
  if acceptance_frame then Pending.append errors (Exec_ssh_protocol.render_acceptance_frame v);
  let input_open = ref true in
  let stdout_open = ref true and stderr_open = ref true in
  let output_dead = ref false and errors_dead = ref false in
  let channel_closed = ref false in
  let observe_active = ref (listener_fd <> Unix.stdin) in
  let observed = ref [] in
  let status = ref None in
  let reaped_at = ref None in
  let timed_out = ref false in
  let kill_started = ref false in
  let kill_remaining = ref [] in
  let grace_until = ref None in
  let output_failure = ref None in
  let deadline = Shim_clock.elapsed_seconds () +. timeout_sec in
  let close_if_open flag fd =
    if !flag then begin
      flag := false;
      try Unix.close fd with Unix.Unix_error (Unix.EBADF, _, _) -> ()
    end
  in
  let fail_output failure =
    match !output_failure with None -> output_failure := Some failure | Some _ -> () in
  let signal_group signal =
    try Unix.kill (-pid) signal with Unix.Unix_error (Unix.ESRCH, _, _) -> () in
  let rec step_kill now =
    match !kill_remaining with
    | [] -> ()
    | Sigterm_pgid :: rest ->
      signal_group Sys.sigterm; kill_remaining := rest; step_kill now
    | Sigkill_pgid :: rest ->
      signal_group Sys.sigkill; kill_remaining := rest; step_kill now
    | Wait_grace seconds :: rest ->
      (match !grace_until with
       | None -> grace_until := Some (now +. seconds)
       | Some until when now >= until ->
         grace_until := None; kill_remaining := rest; step_kill now
       | Some _ -> ())
  in
  let start_kill trigger =
    if !status = None && not !kill_started then begin
      kill_started := true;
      kill_remaining := kill_policy trigger;
      close_if_open input_open stdin_w;
      Pending.clear input;
      step_kill (Shim_clock.elapsed_seconds ())
    end
  in
  let cancel_channel () =
    channel_closed := true;
    close_if_open input_open stdin_w;
    Pending.clear input;
    start_kill On_eof
  in
  let poll_child () =
    match !status with
    | Some _ -> ()
    | None ->
      (match Unix.waitpid [Unix.WNOHANG] pid with
       | 0, _ -> ()
       | _, child_status ->
         status := Some child_status;
         reaped_at := Some (Shim_clock.elapsed_seconds ());
         close_if_open input_open stdin_w;
         Pending.clear input;
         signal_group Sys.sigkill
       | exception Unix.Unix_error (Unix.EINTR, _, _) -> ())
  in
  let read_output fd open_ dead pending =
    try
      if !dead then begin
        (* Keep a cancelled child's pipe writable until its group is reaped. *)
        Pending.clear pending;
        let count = Pending.read pending fd in
        Pending.clear pending;
        if count = 0 then close_if_open open_ fd
      end else if Pending.read pending fd = 0 then close_if_open open_ fd
    with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
  in
  let write_output fd dead pending =
    try Pending.write pending fd with
    | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
    | Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) ->
      dead := true;
      Pending.clear pending;
      fail_output Output_peer_closed;
      start_kill On_eof
  in
  let unfinished () =
    !status = None || !stdout_open || !stderr_open
    || not (Pending.empty output) || not (Pending.empty errors) in
  let finish () =
    (* Unexpected I/O exceptions still release the exact child and all pipes. *)
    signal_group Sys.sigkill;
    (match !status with
     | Some _ -> ()
     | None ->
       (try Unix.kill pid Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
       let rec reap () =
         match Unix.waitpid [] pid with
         | _, child_status -> status := Some child_status
         | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap () in
       reap ());
    close_if_open input_open stdin_w;
    close_if_open stdout_open stdout_r;
    close_if_open stderr_open stderr_r
  in
  Fun.protect ~finally:finish (fun () ->
    Shim_stream.with_nonblocking Unix.stdout (fun () ->
    Shim_stream.with_nonblocking Unix.stderr (fun () ->
    while unfinished () do
      let now = Shim_clock.elapsed_seconds () in
      if not !channel_closed then
        (match Shim_stream.peer_state Unix.stdin with
         | Shim_stream.Connected -> ()
         | Shim_stream.Send_closed | Shim_stream.Disconnected -> cancel_channel ());
      if !status = None && not !kill_started && now >= deadline then begin
        timed_out := true;
        start_kill On_timeout
      end;
      step_kill now;
      poll_child ();
      (match !reaped_at with
       | Some reaped when now -. reaped >= Shim_stream.drain_grace_sec && unfinished () ->
         (* This also bounds sinks the caller left open without reading. An
            incomplete stream is a shim failure, not the child's successful exit. *)
         fail_output Output_drain_incomplete;
         close_if_open stdout_open stdout_r;
         close_if_open stderr_open stderr_r;
         Pending.clear output;
         Pending.clear errors
       | Some _ | None -> ());
      if unfinished () then begin
        let reads =
          (if !stdout_open && (!output_dead || Pending.space output > 0) then [stdout_r] else [])
          @ (if !stderr_open && (!errors_dead || Pending.space errors > 0) then [stderr_r] else [])
          @ (if !observe_active then [listener_fd] else [])
          @ (if not !channel_closed && !input_open && Pending.space input > 0 then [Unix.stdin] else []) in
        let writes =
          (if !input_open && not (Pending.empty input) then [stdin_w] else [])
          @ (if not !output_dead && not (Pending.empty output) then [Unix.stdout] else [])
          @ (if not !errors_dead && not (Pending.empty errors) then [Unix.stderr] else []) in
        (* The original supervisor's quantum also polls hangup while every
           payload queue is backpressured. It does not renew either deadline. *)
        let wait = match !status, !kill_started with
          | None, false -> min Shim_stream.lifecycle_poll_sec (max 0.0 (deadline -. now))
          | None, true | Some _, (false | true) -> Shim_stream.lifecycle_poll_sec in
        let wait = match !grace_until with
          | None -> wait | Some until -> min wait (max 0.0 (until -. now)) in
        let readable, writable, _ =
          try Unix.select reads writes [] wait with
          | Unix.Unix_error (Unix.EINTR, _, _) -> [], [], [] in
        if !observe_active && List.memq listener_fd readable then begin
          (* NOTIF_RECV is blocking; consume only the ready notification,
             then return to stream and lifecycle work before receiving again. *)
          match drain_one listener_fd with
          | -2 -> ()
          | -1 -> observe_active := false
          | syscall -> observed := syscall :: !observed
        end;
        if !stdout_open && List.memq stdout_r readable then
          read_output stdout_r stdout_open output_dead output;
        if !stderr_open && List.memq stderr_r readable then
          read_output stderr_r stderr_open errors_dead errors;
        if !input_open && List.memq Unix.stdin readable then
          (try if Pending.read input Unix.stdin = 0 then cancel_channel () with
           | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ());
        if !input_open && List.memq stdin_w writable then
          (try Pending.write input stdin_w with
           | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
           | Unix.Unix_error (Unix.EPIPE, _, _) ->
             close_if_open input_open stdin_w; Pending.clear input);
        if not !output_dead && List.memq Unix.stdout writable then
          write_output Unix.stdout output_dead output;
        if not !errors_dead && List.memq Unix.stderr writable then
          write_output Unix.stderr errors_dead errors
      end
    done;
    let child_status = match !status with
      | Some child_status -> child_status
      | None -> assert false in
    trailer_of_status ~v ~timed_out:!timed_out ~observed_syscalls:(List.rev !observed) child_status,
    !output_failure)))

(* A final control frame must not hang after the supervisor has released the
   child. Each write reuses the cleanup grace duration with its own deadline.
   A partial/unwritten trailer is no receipt; the caller exits nonzero. *)
let write_control_frame fd text =
  try Shim_stream.with_nonblocking fd (fun () ->
    let deadline = Shim_clock.elapsed_seconds () +. Shim_stream.drain_grace_sec in
    let rec write offset =
      if offset = String.length text then true
      else if Shim_clock.elapsed_seconds () >= deadline then false
      else match Unix.single_write_substring fd text offset (String.length text - offset) with
        | 0 -> false
        | count -> write (offset + count)
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> write offset
        | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) ->
          let wait = max 0.0 (deadline -. Shim_clock.elapsed_seconds ()) in
          (try ignore (Unix.select [] [fd] [] wait) with
           | Unix.Unix_error (Unix.EINTR, _, _) -> ());
          write offset
    in write 0)
  with Unix.Unix_error _ -> false

let emit_trailer_stderr ?execution_receipt (t : Exec_ssh_protocol.trailer) =
  write_control_frame Unix.stderr (Exec_ssh_protocol.render_trailer ?execution_receipt t)

(* Written once the request was read, checked and its child forked, before
   the supervise loop relays any payload byte, so it is the first thing on
   this stderr. The child's stderr is a pipe of its own, so nothing can come
   ahead of it. *)
let emit_acceptance_frame ~v =
  let s = Exec_ssh_protocol.render_acceptance_frame v in
  (* The frame is advisory and the child is already forked: a stderr that
     cannot be written must not end the run before supervision cleans up. The
     host reads a missing frame as not accepted, which is the safe side. *)
  ignore (write_control_frame Unix.stderr s : bool)

(* [v] is the request's major once a request has been read; before that --
   a frame that did not decode -- there is no caller version to echo, and
   the newest one this build speaks is the only honest answer. *)
let shim_fail ?(v = Exec_ssh_protocol.newest) ?execution_receipt msg =
  (* Trailer to our stderr, then exit 1: a shim failure must never be
     indistinguishable from a payload exit 0. *)
  ignore (emit_trailer_stderr ?execution_receipt
    Exec_ssh_protocol.{ v
                      ; exit = None
                      ; signal = None
                      ; timed_out = false
                      ; shim_error = Some msg
                      ; observed_syscalls = [] } : bool);
  exit 1

(* The jail this one call runs in, decided from what the host allows and what
   the request asked for.

   Named and reachable rather than inline in [run]: the two checks it composes
   each had a passing unit test while the dispatcher still handed
   [check_cwd_jail] the config's root, so every endpoint but one read as an
   escape. A decision only reachable through stdin is a decision no test
   pins. *)
let jail_for_request ~(config : config) ~(request : Exec_ssh_protocol.request) =
  Result.bind
    (check_request_root_jail ~config_root:config.remote_root
       ~request_root:request.Exec_ssh_protocol.remote_root)
    (fun () ->
      check_cwd_jail ~root:request.Exec_ssh_protocol.remote_root
        ~cwd:request.Exec_ssh_protocol.cwd)
;;

let run () =
  (* This parent forks the payload and holds its pipes, and for an Effect
     request it builds the box without being in one: only the child puts it
     on. The payload runs under the same account, so the parent must not be
     something that account can attach to. *)
  set_nondumpable ();
  match read_frame Unix.stdin with
  | Error e -> shim_fail e
  | Ok (req, stdin_payload) ->
    let v = req.Exec_ssh_protocol.v in
    let receipt boundary : Exec_ssh_protocol.execution_receipt =
      { mode = req.Exec_ssh_protocol.mode; boundary }
    in
    let shim_fail ?(boundary = Exec_ssh_protocol.Refused) msg =
      shim_fail ~v ~execution_receipt:(receipt boundary) msg
    in
    let shim_fail_error ?boundary err =
      shim_fail ?boundary (Error.to_string err)
    in
    (match load_config () with
     | Error e -> shim_fail_error e
     | Ok config ->
       (match jail_for_request ~config ~request:req with
        | Error e -> shim_fail_error e
        | Ok () ->
          (match req.Exec_ssh_protocol.argv with
           | [] -> shim_fail_error (Error.make Error.Shim_error "empty argv")
           | argv ->
             let cwd = Unix.realpath req.Exec_ssh_protocol.cwd in
             let env =
               match
                 payload_env ~config ~base_env:(env_of_process ())
                   ~request_env:req.Exec_ssh_protocol.env
               with
               | Ok env -> env
               | Error e -> shim_fail_error e in
             (* task-1575: whether this run's socket(2) will be observed via
                the SECCOMP_FILTER_FLAG_NEW_LISTENER filter installed below.
                Two seccomp filters on the same syscall do not layer: the
                kernel takes the highest-priority action among all matching
                filters, and SECCOMP_RET_ERRNO outranks SECCOMP_RET_USER_NOTIF
                (verified empirically -- installing both, the static ERRNO
                filter's EPERM always wins and the listener never sees a
                notification). So when the observe filter is going to own
                socket(2), the static deny_sockets() filter below must not
                also claim it -- deny_net here would silently make the
                observe path permanently inert. *)
             let observe_notif_active =
               match req.Exec_ssh_protocol.mode with
               | Exec_ssh_protocol.Observe -> user_notif_supported ()
               | Exec_ssh_protocol.Effect | Exec_ssh_protocol.Guest_local -> false
             in
             (* The two boxes that hand the payload one scratch directory,
                which is also its HOME and TMPDIR. *)
             let boxed ~deny_fs =
               trace_request ~mode:req.Exec_ssh_protocol.mode ~plan:"boxed" argv;
               let scratch =
                 match make_scratch ~root:config.scratch_root with
                   | Ok path -> path
                   | Error message -> shim_fail message in
               ( scratch_env ~scratch env
               , (fun () ->
                    (* The child knows which of its own rules refused
                       from the step that failed -- the parent never
                       guesses it back out of stderr. *)
                    match
                      restrict_self scratch deny_fs (not observe_notif_active)
                    with
                    | Box_applied -> ()
                    | Box_refused_write -> raise Sandbox_refused_write
                    | Box_refused_socket -> raise Sandbox_refused_socket
                    | Box_refused_no_new_privs ->
                      failwith "box setup refused: prctl(PR_SET_NO_NEW_PRIVS) failed")
               , (fun () -> remove_scratch scratch) )
             in
             let request_root = req.Exec_ssh_protocol.remote_root in
             let plan =
               plan_for_mode ~supported:(observe_supported ())
                 ~effect_supported:(effect_box_supported ())
                 req.Exec_ssh_protocol.mode
             in
             (* The fourth is the numbers of the [write_roots] entries the box
                could not grant, for the request trace once the request is
                whole. *)
             let env, before_exec, cleanup, absent_write_roots =
               match plan with
               | Refuse_observe_unsupported ->
                 trace_request
                   ~mode:req.Exec_ssh_protocol.mode
                   ~plan:"refused_unsupported"
                   argv;
                 shim_fail
                   (Printf.sprintf
                      "%s: this host cannot box a payload (Landlock ABI %d, the \
                       box needs %d); the request asked for %s"
                      observe_unsupported_code (observe_support_abi ())
                      box_minimum_abi
                      (Exec_ssh_protocol.mode_to_string req.Exec_ssh_protocol.mode))
               | Refuse_effect_unsupported ->
                 trace_request
                   ~mode:req.Exec_ssh_protocol.mode
                   ~plan:"refused_effect_unsupported"
                   argv;
                 shim_fail
                   (Printf.sprintf
                      "%s: this host cannot box an Effect payload (Landlock ABI %d, \
                       the box needs %d); the request asked for %s"
                      effect_box_unsupported_code (effect_support_abi ())
                      box_minimum_abi
                      (Exec_ssh_protocol.mode_to_string req.Exec_ssh_protocol.mode))
               | Run_boxed Observe_box ->
                 let env, before_exec, cleanup = boxed ~deny_fs:true in
                 (env, before_exec, cleanup, [])
               | Run_boxed Guest_local_box ->
                 let env, before_exec, cleanup = boxed ~deny_fs:false in
                 (env, before_exec, cleanup, [])
               | Run_boxed Effect_box ->
                 let refused err =
                   trace_request
                     ~mode:req.Exec_ssh_protocol.mode
                     ~plan:"refused_effect_box" argv;
                   shim_fail_error err
                 in
                 let places =
                   resolved_places ~jail:config.remote_root ~write_roots:config.write_roots
                 in
                 (match
                    check_resolved_targets ~places ~write_roots:config.write_roots
                      ~read_roots:config.read_roots ~payload_path:config.payload_path
                      ~env_file:config.env_file
                  with
                  | Ok () -> ()
                  | Error err -> refused err);
                 let box =
                   match
                     build_effect_box ~request_root ~read_roots:config.read_roots
                       ~write_roots:config.write_roots
                   with
                   | Ok box -> box
                   | Error err -> refused err
                 in
                 ( effect_env ~root:request_root ?tmpdir:(effect_tmp_directory request_root) env
                 , (fun () -> restrict_self_fd box.ruleset)
                 , (fun () -> try Unix.close box.ruleset with Unix.Unix_error _ -> ())
                 , box.absent_write_roots )
             in
             let (pid, stdin_w, stdout_r, stderr_r, boundary_r, listener_fd) =
               (* A socketpair has two ends; [spawn] uses one in the child
                  (to hand the listener fd over) and the other in the
                  parent (to receive it) -- passing the same end to both
                  would have the parent waiting on a message the child
                  never actually delivers to that end (verified: this was
                  the shape of the earlier bug, and it hung every Observe
                  request, not only ones that reached the drain loop). *)
               let observe_sock =
                 if observe_notif_active
                 then (
                   try Some (Unix.socketpair Unix.PF_UNIX Unix.SOCK_STREAM 0)
                   with Unix.Unix_error (error, _, _) ->
                     (* [before_exec] already omits static deny_sockets for
                        this plan. No channel means no replacement filter:
                        refuse before payload fork, never spawn with None. *)
                     cleanup ();
                     shim_fail_error ~boundary:Exec_ssh_protocol.Refused
                       (Error.make Error.Shim_error
                          (Printf.sprintf "cannot prepare Observe notification channel: %s"
                             (Unix.error_message error))))
                 else None
               in
               let program =
                 resolve_program ~payload_path:config.payload_path
                   ~is_executable:is_executable_file (List.hd argv)
               in
               (* Every plan is named: one added later must say here whether it
                  reads its program and what it traces. *)
               let effect_plan =
                 match plan with
                 | Run_boxed Effect_box -> true
                 | Run_boxed (Observe_box | Guest_local_box)
                 | Refuse_observe_unsupported
                 | Refuse_effect_unsupported ->
                   false
               in
               (* The request is traced once its box is whole: the entries
                  read, the box built and the found program read. A refusal
                  on the way is traced as one. *)
               (if effect_plan then
                  match program, argv with
                  | Some program, name :: _ when program_is_looked_up name ->
                    (match
                       check_resolved_program
                         ~places:
                           (resolved_places ~jail:config.remote_root
                              ~write_roots:config.write_roots)
                         program
                     with
                     | Ok () -> ()
                     | Error err ->
                       trace_request
                         ~mode:req.Exec_ssh_protocol.mode
                         ~plan:"refused_effect_box" argv;
                       cleanup ();
                       shim_fail_error err)
                  | Some _, _ | None, _ -> ());
               if effect_plan then (
                 trace_request ~mode:req.Exec_ssh_protocol.mode ~plan:"effect_boxed" argv;
                 (* The box is smaller than the config says. The line is its
                    own plan, so a count of lines whose plan is exactly
                    [effect_boxed] stays a count of requests. *)
                 match absent_write_roots with
                 | [] -> ()
                 | _ :: _ as entries ->
                   trace_request
                     ~mode:req.Exec_ssh_protocol.mode
                     ~plan:
                       (Printf.sprintf "effect_boxed_without_write_roots=%s"
                          (String.concat "," (List.map string_of_int entries)))
                     argv);
               try spawn ~before_exec ?observe_sock ~program ~argv ~env ~cwd () with
               (* In the parent, spawn runs Unix.pipe, Unix.fork and fd closes;
                  before_exec is invoked in the child after the fork. Catch
                  both Unix_error and Failure so observe socket cleanup and
                  scratch removal always run before emitting the failure
                  trailer. *)
               | (Unix.Unix_error _ | Failure _) as exn ->
                 (match observe_sock with
                  | Some (child_end, parent_end) ->
                    (try Unix.close child_end with
                     | Unix.Unix_error _ -> ());
                    (try Unix.close parent_end with
                     | Unix.Unix_error _ -> ())
                  | None -> ());
                 cleanup ();
                 shim_fail_error ~boundary:Child_ack_unavailable
                   (Error.make Error.Shim_error
                      (Printf.sprintf "spawn failed: %s" (Printexc.to_string exn))) in
             (match req.Exec_ssh_protocol.stdin with
              | Framed _ when req.acceptance_frame -> emit_acceptance_frame ~v
              | Framed _ | Interactive -> ());
             let (trailer, output_failure), boundary =
               Fun.protect
                 ~finally:(fun () ->
                   Unix.close boundary_r;
                   (if listener_fd <> Unix.stdin
                    then
                      try Unix.close listener_fd with
                      | Unix.Unix_error _ -> ());
                   cleanup ())
                 (fun () ->
                   let result = match req.Exec_ssh_protocol.stdin with
                     | Framed _ ->
                       supervise ~v ~pid ~stdin_w ~stdout_r ~stderr_r ~stdin_payload
                         ~listener_fd ~timeout_sec:req.timeout_sec
                     | Interactive ->
                       supervise_interactive ~v ~pid ~stdin_w ~stdout_r ~stderr_r
                         ~listener_fd ~timeout_sec:req.timeout_sec
                         ~acceptance_frame:req.acceptance_frame in
                   result, read_child_boundary boundary_r)
             in
             let trailer, shim_exit = match output_failure with
               | None -> trailer, 0
               | Some reason ->
                 let detail = match reason with
                   | Output_peer_closed -> "peer closed an output stream"
                   | Output_drain_incomplete ->
                     "output did not drain after child exit; print less in one call, \
                      or write it to a file and read it in parts" in
                 let ended = match trailer.exit, trailer.signal with
                   | Some code, _ -> Printf.sprintf "the command ended with exit %d" code
                   | None, Some signal -> Printf.sprintf "signal %d ended the command" signal
                   | None, None -> "how the command ended is not known" in
                 { trailer with exit = None; signal = None;
                   shim_error =
                     Some (Printf.sprintf "output_incomplete: %s. %s" ended detail) }, 1 in
             let delivered = emit_trailer_stderr ~execution_receipt:(receipt boundary) trailer in
             exit (if delivered then shim_exit else 1))))

(* Capabilities are what this host can do, read when asked, so a probe on a
   kernel without Landlock says so and the runner never sends it a box. *)
let kernel_boot_id () =
  try
    let channel = open_in "/proc/sys/kernel/random/boot_id" in
    Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
      let raw = input_line channel |> String.trim in
      match Uuidm.of_string raw with
      | Some uuid when String.equal (String.lowercase_ascii raw) (Uuidm.to_string uuid) ->
        Some (Uuidm.to_string uuid)
      | Some _ | None -> None)
  with Sys_error _ | End_of_file -> None

let probe () =
  Exec_ssh_protocol.
    { name = "masc-exec-shim"
    ; version =
      Printf.sprintf "%d.0.0%s" protocol_version Shim_build_id.suffix
    ; capabilities =
      (if observe_supported () then [ observe_capability ] else [])
      @ (if effect_box_supported () then [ Exec_ssh_protocol.effect_box_capability ] else [])
      @ (if user_notif_supported () then [ user_notif_capability ] else [])
      @ [ request_acceptance_capability; interactive_stdin_capability ]
    ; release = (if Shim_build_id.release = "" then None else Some Shim_build_id.release)
    ; boot_id = kernel_boot_id ()
    }

(* [run] reads its request from fd 0 and writes payload output and the
   trailer to fds 1 and 2; [spawn] wires the payload with one dup2 per
   standard descriptor and then closes its pipe ends. Both take those numbers
   to be this process's own streams. A process whose standard descriptor is
   closed gets that number for its next pipe: the closes after the dup2s
   would then close one of the payload's streams, and the shim would lose the
   number it writes to (#52033). While all three are open, no pipe or file
   the shim opens can take one of their numbers. *)
type standard_descriptor =
  | Standard_input
  | Standard_output
  | Standard_error

let file_descr_of_standard = function
  | Standard_input -> Unix.stdin
  | Standard_output -> Unix.stdout
  | Standard_error -> Unix.stderr

(* fstat answers EBADF exactly when the number names no open file. Any other
   error is not an answer about the descriptor and propagates. *)
let standard_descriptor_closed descriptor =
  match Unix.fstat (file_descr_of_standard descriptor) with
  | _ -> false
  | exception Unix.Unix_error (Unix.EBADF, _, _) -> true

let closed_standard_descriptors () =
  List.filter standard_descriptor_closed [ Standard_input; Standard_output; Standard_error ]

let reserve_missing_standard_descriptors () =
  closed_standard_descriptors ()
  |> List.iter (fun descriptor ->
       let target = file_descr_of_standard descriptor in
       let null = Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 in
       if null <> target then
         Fun.protect
           ~finally:(fun () -> Unix.close null)
           (fun () -> Unix.dup2 ~cloexec:true null target))

(* No message goes with it: stderr may be the descriptor that is closed. *)
let closed_standard_descriptor_exit_code = 3

let main () =
  (* OCaml does NOT ignore SIGPIPE by default; an undelivered SIGPIPE would
     kill the shim outright (signal 13) where the code expects EPIPE
     exceptions — the ssh channel going away mid-stream is a cancel path,
     handled via the On_eof kill policy.  Ignore it here; the payload child
     re-arms the default disposition pre-exec. *)
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  match Array.to_list Sys.argv with
  | [ _; "--probe" ] -> print_endline (Exec_ssh_protocol.render_probe (probe ()))
  | [ argv0; flag; socket; owner ] when String.equal flag Exec_ssh_protocol.Relay.serve_flag ->
    (* Reserve these numbers before opening the agent's listener or child
       pipes. Only the relay supplies the child's standard streams. *)
    reserve_missing_standard_descriptors ();
    Shim_agent.main ~host_signal_number ~argv0 ~socket ~owner
  | [ argv0; flag; owner ] when String.equal flag Exec_ssh_protocol.Relay.serve_vsock_flag ->
    reserve_missing_standard_descriptors ();
    Shim_agent.main_vsock ~host_signal_number ~argv0 ~owner
  | [ _ ] ->
    (match closed_standard_descriptors () with
     | [] -> run ()
     | _ :: _ -> exit closed_standard_descriptor_exit_code)
  | _ ->
    prerr_endline "usage: masc-exec-shim [--probe | --serve SOCKET UID:GID | --serve-vsock UID:GID]";
    exit 2
