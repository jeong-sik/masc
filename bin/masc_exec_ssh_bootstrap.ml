(** Interactive provisioning for one SSH execution endpoint.

    Host-key material is never trusted until the operator retypes its
    out-of-band fingerprint. GitHub tokens cross only the pinned SSH channel
    on stdin and are retained locally solely in the redaction registry. *)

open Cmdliner
open Masc

open Result.Syntax

(* Interactive SSH children are waited on synchronously inside Eio's signal
   runtime. Resume only the interrupted syscall, never spawn or stream again. *)
let rec resume_syscall operation =
  try operation () with
  | Unix.Unix_error (Unix.EINTR, _, _) -> resume_syscall operation
;;

let read_all ic =
  let buffer = Buffer.create 4096 in
  let chunk = Bytes.create 4096 in
  let rec loop () =
    match input ic chunk 0 (Bytes.length chunk) with
    | 0 -> Buffer.contents buffer
    | count ->
      Buffer.add_subbytes buffer chunk 0 count;
      loop ()
  in
  loop ()
;;

let status_error argv = function
  | Unix.WEXITED 0 -> Ok ()
  | Unix.WEXITED code ->
    Error (Printf.sprintf "%s exited %d" (List.hd argv) code)
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
    Error (Printf.sprintf "%s received signal %d" (List.hd argv) signal)
;;

let protect_process f =
  try f () with
  | Sys_error message -> Error message
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let close_fd_noerr fd =
  try Unix.close fd with
  | Unix.Unix_error _ -> ()
;;

let run_inherited argv =
  match argv with
  | [] -> Error "empty process argv"
  | program :: _ ->
    protect_process @@ fun () ->
    let pid =
      Unix.create_process program (Array.of_list argv)
        Unix.stdin Unix.stdout Unix.stderr
    in
    status_error argv (snd (resume_syscall (fun () -> Unix.waitpid [] pid)))
;;

let run_capture_stdout argv =
  match argv with
  | [] -> Error "empty process argv"
  | program :: _ ->
    protect_process @@ fun () ->
    let read_fd, write_fd = Unix.pipe ~cloexec:true () in
    let pid =
      try
        Unix.create_process program (Array.of_list argv)
          Unix.stdin write_fd Unix.stderr
      with exn ->
        close_fd_noerr read_fd;
        close_fd_noerr write_fd;
        raise exn
    in
    Unix.close write_fd;
    let ic = Unix.in_channel_of_descr read_fd in
    let output = Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () -> read_all ic) in
    let* () = status_error argv (snd (resume_syscall (fun () -> Unix.waitpid [] pid))) in
    Ok output
;;

let copy_channel source output =
  let bytes = Bytes.create (64 * 1024) in
  let rec write_all offset remaining =
    if remaining > 0
    then
      let written = resume_syscall (fun () -> Unix.write output bytes offset remaining) in
      if written = 0 then raise End_of_file;
      write_all (offset + written) (remaining - written)
  in
  let rec loop () =
    match input source bytes 0 (Bytes.length bytes) with
    | 0 -> ()
    | count ->
      write_all 0 count;
      loop ()
  in
  loop ()
;;

let run_with_file_stdin argv path =
  match argv with
  | [] -> Error "empty process argv"
  | program :: _ ->
    protect_process @@ fun () ->
    let source = open_in_bin path in
    Fun.protect ~finally:(fun () -> close_in_noerr source) @@ fun () ->
    let read_fd, write_fd = Unix.pipe ~cloexec:true () in
    let pid =
      try
        Unix.create_process program (Array.of_list argv)
          read_fd Unix.stdout Unix.stderr
      with exn ->
        close_fd_noerr read_fd;
        close_fd_noerr write_fd;
        raise exn
    in
    Unix.close read_fd;
    let write_error =
      try
        copy_channel source write_fd;
        None
      with
      | End_of_file -> Some "write returned zero bytes"
      | Sys_error message -> Some message
      | Unix.Unix_error (error, operation, target) ->
        Some
          (Printf.sprintf "%s(%s): %s" operation target
             (Unix.error_message error))
    in
    Unix.close write_fd;
    let status = snd (resume_syscall (fun () -> Unix.waitpid [] pid)) in
    let* () = status_error argv status in
    match write_error with
    | None -> Ok ()
    | Some error -> Error (Printf.sprintf "cannot stream %s: %s" path error)
;;

let ensure_dir path =
  try
    Fs_compat.mkdir_p path;
    let stat = Unix.lstat path in
    if stat.Unix.st_kind = Unix.S_DIR
    then Ok ()
    else Error (Printf.sprintf "not a directory: %s" path)
  with
  | Sys_error message -> Error message
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let ensure_dir_0700 path =
  let* () = ensure_dir path in
  try
    Unix.chmod path 0o700;
    Ok ()
  with
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let chmod_0600 path =
  try
    Unix.chmod path 0o600;
    Ok ()
  with
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let temp_counter = Atomic.make 0

let write_atomic ~mode path content =
  let* () = ensure_dir (Filename.dirname path) in
  let rec open_unique attempts =
    let seq = Atomic.fetch_and_add temp_counter 1 in
    let temp = Printf.sprintf "%s.tmp.%d.%d" path (Unix.getpid ()) seq in
    match Unix.openfile temp [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL ] mode with
    | fd -> Ok (temp, fd)
    | exception Unix.Unix_error (Unix.EEXIST, _, _) when attempts > 0 ->
      open_unique (attempts - 1)
    | exception Unix.Unix_error (error, operation, target) ->
      Error
        (Printf.sprintf "%s(%s): %s" operation target
           (Unix.error_message error))
  in
  let* temp, fd = open_unique 64 in
  try
    let oc =
      try Unix.out_channel_of_descr fd
      with exn ->
        let bt = Printexc.get_raw_backtrace () in
        (try Unix.close fd with Unix.Unix_error _ -> ());
        Printexc.raise_with_backtrace exn bt
    in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
        output_string oc content;
        flush oc;
        Unix.fsync fd);
    Unix.chmod temp mode;
    Unix.rename temp path;
    Ok ()
  with
  | Sys_error message ->
    (try Sys.remove temp with Sys_error _ -> ());
    Error message
  | Unix.Unix_error (error, operation, target) ->
    (try Sys.remove temp with Sys_error _ -> ());
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let write_existing_private path content =
  try
    let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
    let oc =
      try Unix.out_channel_of_descr fd
      with exn ->
        let bt = Printexc.get_raw_backtrace () in
        (try Unix.close fd with Unix.Unix_error _ -> ());
        Printexc.raise_with_backtrace exn bt
    in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
        output_string oc content;
        flush oc;
        Unix.fsync fd);
    Unix.chmod path 0o600;
    Ok ()
  with
  | Sys_error message -> Error message
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

(* For a file that another program reads by its path, or that holds a secret:
   it lies where no Keeper's command enters. *)
let temp_file prefix suffix =
  try Ok (Filename.temp_file ~temp_dir:(Runtime_process_folder.temp_dir ()) prefix suffix) with
  | Sys_error message -> Error message
;;

let read_regular_file path =
  try
    let stat = Unix.lstat path in
    if stat.Unix.st_kind <> Unix.S_REG
    then Error (Printf.sprintf "not a regular file: %s" path)
    else
      let ic = open_in_bin path in
      Ok (Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () -> read_all ic))
  with
  | Sys_error message -> Error message
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let path_exists path =
  match Unix.lstat path with
  | _ -> true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let require_regular_file path =
  try
    let stat = Unix.lstat path in
    if stat.Unix.st_kind = Unix.S_REG
    then Ok ()
    else Error (Printf.sprintf "not a regular file: %s" path)
  with
  | Unix.Unix_error (error, operation, target) ->
    Error
      (Printf.sprintf "%s(%s): %s" operation target
         (Unix.error_message error))
;;

let shell_quote value =
  "'" ^ String.concat "'\\''" (String.split_on_char '\'' value) ^ "'"
;;

(* [Keeper_sandbox_ssh.create] builds an OpenSSH endpoint: its request argv is
   the pinned ssh argv ending in the shim command, and that last element is
   replaced here. *)
let replace_remote_command ssh argv_command =
  match Keeper_sandbox_remote.carrier ssh with
  | Keeper_sandbox_remote.Ssh_client { request; _ } ->
    (match List.rev request with
     | _fixed :: rest -> Ok (List.rev (argv_command :: rest))
     | [] -> Ok [ "ssh"; argv_command ])
  | Keeper_sandbox_remote.Local_process _ | Keeper_sandbox_remote.Guest_agent _ ->
    Error "the bootstrap endpoint is a guest, not an OpenSSH endpoint"
;;

let remote_target (endpoint : Exec_ssh_endpoint.t) =
  endpoint.user ^ "@" ^ endpoint.host
;;

let pinned_ssh ssh command = replace_remote_command ssh command

let ensure_keypair endpoint identity_file =
  let public_file = Exec_ssh_endpoint.public_key_file identity_file in
  let private_exists = path_exists identity_file in
  let public_exists = path_exists public_file in
  if private_exists <> public_exists
  then
    Error
      (Printf.sprintf
         "dedicated SSH keypair is incomplete; expected both %s and %s"
         identity_file public_file)
  else if private_exists
  then
    let* () = require_regular_file identity_file in
    let* () = require_regular_file public_file in
    let* () = chmod_0600 identity_file in
    Ok public_file
  else
    let* () = ensure_dir_0700 (Filename.dirname identity_file) in
    let* () =
      run_inherited
        [ "ssh-keygen"; "-q"; "-t"; "ed25519"; "-N"; ""; "-C"
        ; "masc:" ^ endpoint.Exec_ssh_endpoint.name; "-f"; identity_file
        ]
    in
    let* () = chmod_0600 identity_file in
    Ok public_file
;;

let host_key_scan endpoint =
  run_capture_stdout
    [ "ssh-keyscan"; "-T"; string_of_int endpoint.Exec_ssh_endpoint.connect_timeout_sec
    ; "-p"; string_of_int endpoint.port; "-t"; "ed25519"; endpoint.host
    ]
;;

let fingerprints_of_scan scan =
  let* temp = temp_file "ssh-hostkey-" ".pub" in
  let result =
    Fun.protect
      ~finally:(fun () -> try Sys.remove temp with Sys_error _ -> ())
    @@ fun () ->
    let* () = write_existing_private temp scan in
    run_capture_stdout [ "ssh-keygen"; "-E"; "sha256"; "-lf"; temp ]
  in
  result
;;

let fingerprint_tokens output =
  output
  |> String.split_on_char '\n'
  |> List.filter_map (fun line ->
    match String.split_on_char ' ' (String.trim line) with
    | _bits :: fingerprint :: _ -> Some fingerprint
    | _ -> None)
;;

let confirm_host_key endpoint scan =
  let* fingerprints = fingerprints_of_scan scan in
  let tokens = fingerprint_tokens fingerprints in
  match tokens with
  | [ expected ] ->
    Printf.printf
      "Endpoint %s (%s:%d) ED25519 host-key fingerprint:\n%s\n\nVerify it out-of-band, then retype exactly: %!"
      endpoint.Exec_ssh_endpoint.name endpoint.host endpoint.port expected;
    (* [read_line] raises [End_of_file] on a closed stdin, and this function
       answers the other two cases with a string. A script, a CI job or an
       agent calling this with no terminal attached got that exception and an
       OCaml backtrace instead, which reads as a broken tool rather than as
       "run this where a person can read the fingerprint". *)
    (match In_channel.input_line In_channel.stdin with
     | None -> Error "remote_ssh_host_key_confirmation_needs_a_terminal"
     | Some entered ->
       if String.equal (String.trim entered) expected
       then Ok ()
       else Error "remote_ssh_host_key_confirmation_mismatch")
  | [] -> Error "ssh-keyscan returned no parseable ED25519 fingerprint"
  | _ -> Error "ssh-keyscan returned multiple ED25519 fingerprints"
;;

type known_host_entry =
  { hosts : string list
  ; key_type : string
  ; key : string
  }

(* The plain lines of a known_hosts text, read the way sshd(8) lays them out:
   host patterns, key type, key, optional comment. A blank or comment line, a
   marker line (@cert-authority, @revoked) and a hashed host (|1|...) give no
   entry, so they never count as pinning a key. *)
let known_host_entries text =
  String.split_on_char '\n' text
  |> List.filter_map (fun line ->
    let fields =
      String.map (function '\t' -> ' ' | c -> c) line
      |> String.split_on_char ' '
      |> List.filter (fun field -> not (String.equal field ""))
    in
    match fields with
    | hosts :: key_type :: key :: _ ->
      (match hosts.[0] with
       | '#' | '@' | '|' -> None
       | _ -> Some { hosts = String.split_on_char ',' hosts; key_type; key })
    | [] | [ _ ] | [ _; _ ] -> None)
;;

(* Host-key trust. The stored file already pins the key
   the host presents when one of its plain lines names the scanned host with
   the same key type and key, whatever other keys it pins. Nothing new is
   trusted and nothing is written: ssh reading this file already accepts that
   key. *)
let pins_scanned_key ~scan current =
  match known_host_entries scan with
  | [ scanned ] ->
    List.exists
      (fun stored ->
        String.equal stored.key_type scanned.key_type
        && String.equal stored.key scanned.key
        && List.exists
             (fun host -> List.exists (String.equal host) stored.hosts)
             scanned.hosts)
      (known_host_entries current)
  | [] | _ :: _ :: _ -> false
;;

let install_known_hosts ~replace endpoint path scan =
  let pin_needs_write () =
    let* current =
      if path_exists path then read_regular_file path |> Result.map Option.some
      else Ok None
    in
    match current with
    | Some value when pins_scanned_key ~scan value -> Ok false
    | Some _ when not replace ->
      Error
        (Printf.sprintf
           "known_hosts at %s does not pin the ED25519 key the host presents; verify rotation and rerun with --replace-host-key"
           path)
    | Some _ | None -> Ok true
  in
  let* needs_confirmation = pin_needs_write () in
  if not needs_confirmation
  then Ok ()
  else (
    let* () = confirm_host_key endpoint scan in
    let* needs_write = pin_needs_write () in
    if needs_write then write_atomic ~mode:0o600 path scan else Ok ())
;;

let authorize_key endpoint ~known_hosts_file public_file =
  run_inherited
    [ "ssh-copy-id"; "-i"; public_file; "-p"; string_of_int endpoint.Exec_ssh_endpoint.port
    ; "-F"; "none"; "-o"; "ForwardAgent=no"; "-o"
    ; "StrictHostKeyChecking=yes"; "-o"
    ; "UserKnownHostsFile=" ^ known_hosts_file; "-o"; "GlobalKnownHostsFile=none"
    ; remote_target endpoint
    ]
;;

let endpoint_shim_config ?(shim_conf_path = "/etc/masc-exec-shim.conf")
    ~remote_root ssh (endpoint : Exec_ssh_endpoint.t) =
  let default = "remote_root=" ^ remote_root ^ "\n" in
  let quoted_conf = shell_quote shim_conf_path in
  let* read_config =
    pinned_ssh ssh
      ("if test -e " ^ quoted_conf ^ " || test -L " ^ quoted_conf ^ "; then "
       ^ "test -f " ^ quoted_conf ^ " && test ! -L " ^ quoted_conf
       ^ " && cat " ^ quoted_conf ^ "; else printf %s "
       ^ shell_quote default ^ "; fi")
  in
  let* content = run_capture_stdout read_config in
  let* config =
    Exec_shim.parse_config content |> Result.map_error Exec_shim.Error.to_string
  in
  Ok
    (Exec_shim.render_config
       { config with remote_root
       ; env_allowlist = endpoint.env_allowlist })
;;

(* Resolve each directory through a no-follow descriptor before changing it.
   A Keeper can own its workspace, so a path check followed by install/chown
   would let a renamed symlink redirect the privileged operation. *)
let prepare_directory_script = {|
import os
import pwd
import sys

try:
    path = sys.argv[1]
    mode = int(sys.argv[2], 8)
    owner = pwd.getpwnam(sys.argv[3]).pw_uid if len(sys.argv) == 4 else None
    parts = path.split("/")
    if not os.path.isabs(path) or any(part in (".", "..") for part in parts):
        raise ValueError("directory must be an absolute path without dot segments")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    directory = os.open("/", flags)
    try:
        for part in parts:
            if not part:
                continue
            try:
                child = os.open(part, flags, dir_fd=directory)
            except FileNotFoundError:
                try:
                    os.mkdir(part, 0o755, dir_fd=directory)
                except FileExistsError:
                    pass
                child = os.open(part, flags, dir_fd=directory)
            os.close(directory)
            directory = child
        os.fchmod(directory, mode)
        if owner is not None:
            os.fchown(directory, owner, -1)
    finally:
        os.close(directory)
except (OSError, KeyError, ValueError) as error:
    print("remote_ssh_directory_prepare_failed:", error, file=sys.stderr)
    sys.exit(1)
|}
;;

(* How the SSH user reaches the install paths, observed on the host before
   anything is installed. Host-global mode needs root or passwordless [sudo -n];
   [--tenant] installs inside the operator's own user-space tree without sudo. *)
type remote_privilege =
  | Remote_user_is_root
  | Remote_user_uses_sudo
  | Remote_user_tenant_space of Sandbox_tenancy.install_layout

let as_root privilege words =
  String.concat " "
    ((match privilege with
      | Remote_user_is_root | Remote_user_tenant_space _ -> []
      | Remote_user_uses_sudo -> [ "sudo"; "-n" ])
     @ words)
;;

(* The tenant that this run makes folders in, where the server looks for them
   ([Exec_ssh_endpoint.keeper_parent]). A corporation is a folder of its tenant,
   so there is none without one. *)
type tenancy =
  { tenant_id : string
  ; corporation_id : string option
  }

let observe_remote_privilege ~tenancy ssh (endpoint : Exec_ssh_endpoint.t) =
  match tenancy with
  | Some { tenant_id; corporation_id = _ } ->
    let* home_cmd = pinned_ssh ssh "printf %s \"$HOME\"" in
    let* remote_home = run_capture_stdout home_cmd in
    let scope =
      Sandbox_tenancy.Tenant_user_space
        { tenant_id; remote_home = String.trim remote_home }
    in
    let* layout =
      Sandbox_tenancy.plan_ssh_layout ~scope ~endpoint:endpoint.name
        ~commit:"current"
    in
    Ok (Remote_user_tenant_space layout)
  | None ->
    let* uid_command = pinned_ssh ssh "id -u" in
    let* uid = run_capture_stdout uid_command in
    match int_of_string_opt (String.trim uid) with
    | None -> Error (Printf.sprintf "endpoint %s answered id -u with %S" endpoint.name uid)
    | Some 0 -> Ok Remote_user_is_root
    | Some _ ->
      let* sudo_command = pinned_ssh ssh "sudo -n true" in
      (match run_capture_stdout sudo_command with
       | Ok _ -> Ok Remote_user_uses_sudo
       | Error detail ->
         Error
           (Printf.sprintf
              "remote user %s on endpoint %s is not root and cannot run sudo -n, so the shim was not installed: %s"
              endpoint.user endpoint.name detail))
;;

let prepare_directory_command ?owner ~privilege ~path ~mode () =
  let effective_owner =
    match privilege with
    | Remote_user_tenant_space _ -> None
    | Remote_user_is_root | Remote_user_uses_sudo -> owner
  in
  as_root privilege
    ([ "python3"; "-c"; shell_quote prepare_directory_script
     ; shell_quote path; Printf.sprintf "%o" mode
     ]
     @ (match effective_owner with None -> [] | Some user -> [ shell_quote user ]))
;;

(* Each endpoint user passes through the shared root to reach its Keepers'
   directories under it. *)
let remote_root_mode = 0o755

(* Only the endpoint user can enter a Keeper's own directory. The hourly
   workspace cleanup relies on it: no other user's process can be inside
   such a root, so the processes it cannot read are passed over. A root
   that group or others can enter stops that cleanup instead. *)
let keeper_root_mode = 0o700

let effective_keeper_root ~tenancy (endpoint : Exec_ssh_endpoint.t) keeper =
  match tenancy with
  | None -> Ok (Filename.concat endpoint.remote_root keeper)
  | Some { tenant_id; corporation_id } ->
    Sandbox_tenancy.keeper_tenant_root
      ~remote_base_root:endpoint.remote_root
      ~tenant_id
      ~corporation_id
      ~keeper_id:keeper
;;

(* The command that installs an upload removes it as well, but a connection may
   end before that command runs. *)
let removing_a_failed_upload ssh ~privilege remote_temp install =
  match install () with
  | Ok () -> Ok ()
  | Error failed ->
    let removal =
      let* remove = pinned_ssh ssh (as_root privilege [ "rm"; "-f"; shell_quote remote_temp ]) in
      run_inherited remove
    in
    (match removal with
     | Ok () -> Error failed
     | Error detail ->
       Error
         (Printf.sprintf "%s; the upload %s may be left on the endpoint: %s" failed
            remote_temp detail))
;;

let install_shim ssh ~privilege (endpoint : Exec_ssh_endpoint.t) shim_path =
  let* stat =
    try Ok (Unix.lstat shim_path) with
    | Unix.Unix_error (error, operation, target) ->
      Error
        (Printf.sprintf "%s(%s): %s" operation target
           (Unix.error_message error))
  in
  if stat.Unix.st_kind <> Unix.S_REG
  then Error (Printf.sprintf "shim artifact is not a regular file: %s" shim_path)
  else
    match privilege with
    | Remote_user_is_root | Remote_user_uses_sudo ->
      let* config =
        endpoint_shim_config ~remote_root:endpoint.remote_root ssh endpoint
      in
      let* prepare_root =
        pinned_ssh ssh
          (prepare_directory_command ~privilege ~path:endpoint.remote_root
             ~mode:remote_root_mode ())
      in
      let* () = run_inherited prepare_root in
      (* Keepers' commands run on the endpoint as the user that connects here,
         and their box opens /tmp. The new shim lies where only root writes, so
         what is installed is what was uploaded. *)
      let remote_temp =
        Printf.sprintf "/usr/local/bin/.masc-exec-shim.%s" (Random_id.hex ~bytes:16)
      in
      removing_a_failed_upload ssh ~privilege remote_temp @@ fun () ->
      let* upload =
        pinned_ssh ssh (as_root privilege [ "tee"; shell_quote remote_temp; ">/dev/null" ])
      in
      let* () = run_with_file_stdin upload shim_path in
      let command =
        String.concat " && "
          [ "shim_temp=" ^ shell_quote remote_temp
          ; "trap '" ^ as_root privilege [ "rm -f \"$shim_temp\" \"$config_temp\"" ] ^ "' EXIT"
          ; "config_temp=$(" ^ as_root privilege [ "mktemp /etc/masc-exec-shim.conf.XXXXXX" ] ^ ")"
          ; "printf %s " ^ shell_quote config
            ^ " | " ^ as_root privilege [ "tee \"$config_temp\" >/dev/null" ]
          ; as_root privilege [ "chmod 0644 \"$config_temp\"" ]
          ; as_root privilege [ "chmod 0755 \"$shim_temp\"" ]
          ; as_root privilege [ "mv -f \"$shim_temp\" /usr/local/bin/masc-exec-shim" ]
          ; as_root privilege [ "mv -f \"$config_temp\" /etc/masc-exec-shim.conf" ]
          ; as_root privilege [ "install -d -m 0755 /usr/local/share/masc" ]
          ; "probe=$(masc-exec-shim --probe)"
          ; "printf '%s\\n' \"$probe\" | "
            ^ as_root privilege [ "tee /usr/local/share/masc/exec-shim.version >/dev/null" ]
          ]
      in
      let* install = pinned_ssh ssh command in
      run_inherited install
    | Remote_user_tenant_space layout ->
      let tenant_root =
        match layout.scope with
        | Sandbox_tenancy.Host_global -> endpoint.remote_root
        | Sandbox_tenancy.Tenant_user_space { tenant_id; _ } ->
          Filename.concat
            (Filename.concat endpoint.remote_root Sandbox_tenancy.tenants_dirname)
            tenant_id
      in
      let* config =
        endpoint_shim_config ~shim_conf_path:layout.shim_conf_path
          ~remote_root:tenant_root ssh endpoint
      in
      let* prepare_root =
        pinned_ssh ssh
          (prepare_directory_command ~privilege ~path:tenant_root
             ~mode:keeper_root_mode ())
      in
      let* () = run_inherited prepare_root in
      let* prepare_stage =
        pinned_ssh ssh
          ("mkdir -p -m 0700 " ^ shell_quote layout.staging_root
           ^ " " ^ shell_quote layout.versioned_dir
           ^ " " ^ shell_quote (Filename.dirname layout.active_shim_link)
           ^ " " ^ shell_quote layout.shim_conf_dir)
      in
      let* () = run_inherited prepare_stage in
      let remote_temp =
        Printf.sprintf "%s/masc-exec-shim.%s" layout.staging_root
          (Random_id.hex ~bytes:16)
      in
      removing_a_failed_upload ssh ~privilege remote_temp @@ fun () ->
      let* upload =
        pinned_ssh ssh ("set -C; umask 077; cat > " ^ shell_quote remote_temp)
      in
      let* () = run_with_file_stdin upload shim_path in
      let conf_tmp_template = layout.shim_conf_path ^ ".XXXXXX" in
      let command =
        String.concat " && "
          [ "config_temp=$(mktemp " ^ shell_quote conf_tmp_template ^ ")"
          ; "trap 'rm -f \"$config_temp\"' EXIT"
          ; "printf %s " ^ shell_quote config ^ " > \"$config_temp\""
          ; Printf.sprintf "chmod %04o \"$config_temp\"" layout.shim_conf_mode
          ; "install -m 0755 " ^ shell_quote remote_temp ^ " "
            ^ shell_quote layout.versioned_shim_path
          ; "ln -sfn " ^ shell_quote layout.versioned_shim_path ^ " "
            ^ shell_quote layout.active_shim_link
          ; "rm -f " ^ shell_quote remote_temp
          ; "mv -f \"$config_temp\" " ^ shell_quote layout.shim_conf_path
          ; "probe=$(" ^ shell_quote layout.active_shim_link ^ " --probe)"
          ; "printf '%s\\n' \"$probe\" > "
            ^ shell_quote (Filename.concat layout.shim_conf_dir "exec-shim.version")
          ]
      in
      let* install = pinned_ssh ssh command in
      run_inherited install
;;

(* The server's requests to an endpoint share one connection, and sshd refuses
   a session above its MaxSessions. *)
let check_sessions ~clock ~cwd ~base_path (endpoint : Exec_ssh_endpoint.t) =
  let sessions = Keeper_sandbox_remote.sessions_on_one_connection endpoint in
  let answer =
    Eio.Switch.run @@ fun sw ->
    Keeper_sandbox_ssh.openssh_configuration ~base_path ~endpoint ()
    |> Keeper_sandbox_remote.create_ssh_connections ~sw ~clock ~cwd ~on_change:ignore
    |> Keeper_ssh_session_check.ask ~sessions
  in
  match answer with
  | Keeper_ssh_session_check.Enough -> Ok ()
  | Keeper_ssh_session_check.Only taken ->
    Error
      (Printf.sprintf
         "endpoint %s takes %d SSH sessions at once on one connection and needs %d for \
          max_concurrent_sessions = %d. Set MaxSessions to %d or more in the sshd_config of \
          %s and reload sshd, or lower max_concurrent_sessions of [exec.ssh.endpoints.%s] in \
          runtime.toml. Then run this again."
         endpoint.name taken sessions endpoint.max_concurrent_sessions sessions endpoint.host
         endpoint.name)
  | Keeper_ssh_session_check.Unanswered detail ->
    Error
      (Printf.sprintf
         "could not see how many SSH sessions endpoint %s takes at once on one connection: %s"
         endpoint.name detail)
;;

let validate_keeper_name ~tenancy endpoint keeper =
  let* name =
    Keeper_id.Keeper_name.of_string (String.trim keeper)
    |> Result.map_error (Printf.sprintf "invalid keeper name %S: %s" keeper)
  in
  let keeper = Keeper_id.Keeper_name.to_string name in
  let* (_ : string) = effective_keeper_root ~tenancy endpoint keeper in
  Ok keeper
;;

let provision_keeper_workspace ~tenancy ssh ~privilege
    (endpoint : Exec_ssh_endpoint.t) keeper =
  let* keeper_root = effective_keeper_root ~tenancy endpoint keeper in
  let* prepare =
    pinned_ssh ssh
      (prepare_directory_command ~owner:endpoint.user ~privilege ~path:keeper_root
         ~mode:keeper_root_mode ())
  in
  run_inherited prepare
;;

let provision_keeper_identity ~tenancy ssh endpoint ~base_path
    (keeper, token_file) =
  let* keeper_root = effective_keeper_root ~tenancy endpoint keeper in
  let gh_dir = Filename.concat keeper_root ".config/gh" in
  let* raw_token = read_regular_file token_file in
  let token =
    if String.ends_with ~suffix:"\r\n" raw_token
    then String.sub raw_token 0 (String.length raw_token - 2)
    else if String.ends_with ~suffix:"\n" raw_token
    then String.sub raw_token 0 (String.length raw_token - 1)
    else raw_token
  in
  if String.length token < 8
     || not (String.equal token (String.trim token))
     || String.contains token '\n'
     || String.contains token '\r'
  then Error (Printf.sprintf "invalid GitHub token file for keeper %s" keeper)
  else
    let prepare =
      String.concat " && "
        [ "mkdir -p " ^ shell_quote gh_dir
        ; "chmod 0700 " ^ shell_quote gh_dir
        ; "env GH_CONFIG_DIR=" ^ shell_quote gh_dir
          ^ " gh auth login --hostname github.com --with-token"
        ]
    in
    let* temp = temp_file "remote-gh-token-" ".stdin" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove temp with Sys_error _ -> ())
    @@ fun () ->
    let redaction_file =
      Keeper_secret_redaction.ssh_remote_token_file ~base_path ~keeper_name:keeper
    in
    let* () = ensure_dir_0700 (Filename.dirname redaction_file) in
    let* () = write_atomic ~mode:0o600 redaction_file (token ^ "\n") in
    let* () = write_existing_private temp (token ^ "\n") in
    let* login = pinned_ssh ssh prepare in
    let* () = run_with_file_stdin login temp in
    (* The token's copy has served the login, and the two lines below do not
       read it: it is gone before they open their sessions. *)
    let* () =
      try Ok (Sys.remove temp) with
      | Sys_error detail ->
        Error (Printf.sprintf "could not remove the token file %s: %s" temp detail)
    in
    (* RFC effect-mode-stays-inside-the-keeper-root D4. A Keeper's Effect HOME
       is its root, so git reads the config under that root from now on. *)
    List.fold_left
      (fun acc command ->
         let* () = acc in
         let* run = pinned_ssh ssh command in
         run_inherited run)
      (Ok ())
      (Keeper_remote_git_config.commands ~keeper_root ~gh_dir)
;;

let parse_keeper_token value =
  match String.index_opt value '=' with
  | Some separator when separator > 0 && separator < String.length value - 1 ->
    let keeper = String.sub value 0 separator |> String.trim in
    let path =
      String.sub value (separator + 1) (String.length value - separator - 1)
      |> String.trim
    in
    if keeper = "" || path = "" then Error value else Ok (keeper, path)
  | Some _ | None -> Error value
;;

let validate_endpoint_for_bootstrap (endpoint : Exec_ssh_endpoint.t) =
  let forbidden value = String.contains value '\n' || String.contains value '\r' in
  if forbidden endpoint.remote_root
  then Error "remote_root must not contain a newline"
  else
    match
      List.find_opt
        (fun name -> forbidden name || String.contains name ',')
        endpoint.env_allowlist
    with
    | Some name ->
      Error
        (Printf.sprintf
           "env_allowlist entry cannot be encoded in shim config: %S" name)
    | None -> Ok ()
;;

let validate_optional_slug ~label = function
  | None -> Ok None
  | Some raw ->
    Sandbox_tenancy.validate_slug ~label raw |> Result.map Option.some
;;

let run ~clock ~cwd base_path endpoint_name shim_path replace_host_key tenant
    corporation keepers keeper_tokens =
  let result =
    let* tenant = validate_optional_slug ~label:"--tenant" tenant in
    let* corporation = validate_optional_slug ~label:"--corporation" corporation in
    let* endpoint =
      Keeper_sandbox_ssh.resolve_endpoint_name ~base_path ~name:endpoint_name
    in
    let* () = validate_endpoint_for_bootstrap endpoint in
    let* tenancy =
      match endpoint.tenant, tenant, corporation with
      | None, None, None -> Ok None
      | None, None, Some (_ : string) ->
        Error "--corporation names a folder of a tenant, so it needs --tenant"
      | None, Some tenant_id, corporation_id -> Ok (Some { tenant_id; corporation_id })
      | Some configured, _, _ ->
        if (Option.is_some tenant && tenant <> Some configured.tenant_id)
           || (Option.is_some corporation && corporation <> configured.corporation_id)
        then Error "tenant options conflict with the configured endpoint tenant"
        else
          Ok
            (Some
               { tenant_id = configured.tenant_id
               ; corporation_id = configured.corporation_id
               })
    in
    (* Validate all local declarations before writing keys or touching the host. *)
    let* keeper_tokens =
      List.fold_left
        (fun acc value ->
           let* parsed = acc in
           match parse_keeper_token value with
           | Error _ ->
             Error "--github-token-file must be KEEPER=PATH"
           | Ok (keeper, token_file) ->
             let* keeper = validate_keeper_name ~tenancy endpoint keeper in
             let* () = require_regular_file token_file in
             Ok ((keeper, token_file) :: parsed))
        (Ok []) keeper_tokens
      |> Result.map List.rev
    in
    let* keepers =
      List.fold_left
        (fun acc keeper ->
           let* names = acc in
           let* keeper = validate_keeper_name ~tenancy endpoint keeper in
           Ok (keeper :: names))
        (Ok (List.map fst keeper_tokens)) keepers
      |> Result.map (List.sort_uniq String.compare)
    in
    let identity_file =
      if Filename.is_relative endpoint.identity_file
      then Filename.concat base_path endpoint.identity_file
      else endpoint.identity_file
    in
    let known_hosts_file =
      if Filename.is_relative endpoint.known_hosts_file
      then Filename.concat base_path endpoint.known_hosts_file
      else endpoint.known_hosts_file
    in
    let* public_file = ensure_keypair endpoint identity_file in
    let* scan = host_key_scan endpoint in
    let* () = install_known_hosts ~replace:replace_host_key endpoint known_hosts_file scan in
    let* () = authorize_key endpoint ~known_hosts_file public_file in
    let* ssh =
      Keeper_sandbox_ssh.create ~base_path ~keeper_name:"bootstrap" ~endpoint ()
    in
    let* privilege = observe_remote_privilege ~tenancy ssh endpoint in
    let* () =
      match endpoint.tenant, privilege with
      | Some declared, Remote_user_tenant_space { scope = Tenant_user_space { remote_home; _ }; _ } ->
        if String.equal declared.remote_home remote_home
        then Ok ()
        else Error "tenant_remote_home does not match the remote account home"
      | Some _, (Remote_user_is_root | Remote_user_uses_sudo
                | Remote_user_tenant_space { scope = Host_global; _ })
      | None, _ -> Ok ()
    in
    let* () = install_shim ssh ~privilege endpoint shim_path in
    (* --probe reports protocol support. A framed request also checks that the
       selected shim can load its config and reach the matching endpoint root. *)
    let* provisioned_tenant =
      match privilege with
      | Remote_user_is_root | Remote_user_uses_sudo ->
        let* () = Keeper_sandbox_remote.check_endpoint_preflight ssh in
        Ok None
      | Remote_user_tenant_space { scope = Host_global; _ } ->
        Error "tenant installation resolved a host-global layout"
      | Remote_user_tenant_space { scope = Tenant_user_space { tenant_id; remote_home }; _ } ->
        let* configured =
          Exec_ssh_endpoint.make_tenant ~endpoint_name:endpoint.name ~tenant_id ~remote_home
            ~corporation_id:(Option.bind tenancy (fun tenancy -> tenancy.corporation_id))
        in
        let* runtime =
          Keeper_sandbox_ssh.create ~base_path ~keeper_name:"bootstrap"
            ~endpoint:{ endpoint with tenant = Some configured } ()
        in
        let* () = Keeper_sandbox_remote.check_endpoint_preflight runtime in
        Ok (Some configured)
    in
    let* () =
      check_sessions ~clock ~cwd ~base_path { endpoint with tenant = provisioned_tenant }
    in
    let* () =
      List.fold_left
        (fun acc keeper ->
           let* () = acc in
           provision_keeper_workspace ~tenancy ssh ~privilege endpoint keeper)
        (Ok ()) keepers
    in
    let* () =
      List.fold_left
        (fun acc item ->
           let* () = acc in
           provision_keeper_identity ~tenancy ssh endpoint ~base_path item)
        (Ok ()) keeper_tokens
    in
    Printf.printf
      "SSH endpoint %s provisioned. shim=%s keepers=%d%s\n%!"
      endpoint.name shim_path (List.length keepers)
      (match tenancy with None -> "" | Some { tenant_id; _ } -> " tenant=" ^ tenant_id);
    (* The server goes by what the endpoint declares, so the shim and the folders
       of a tenant that only the options name are not in use yet. *)
    (match endpoint.tenant, provisioned_tenant with
     | None, Some tenant ->
       Printf.printf
         "The server does not use this tenant yet: [exec.ssh.endpoints.%s] in runtime.toml \
          declares none. Add these lines to that table:\n%s%!"
         endpoint.name
         (Exec_ssh_endpoint.toml_lines_of_tenant tenant)
     | None, None | Some _, _ -> ());
    Ok ()
  in
  match result with
  | Ok () -> `Ok ()
  | Error message -> `Error (false, message)
;;

(* The endpoint is read below this folder and its keys are written there, so it
   is the workspace the server serves ([Workspace_root]), not the text typed.
   It is adopted: where it declares nothing, the reader of the settings takes
   the workspace of the process, and that must not be the recorded default. *)
let base_path =
  let doc =
    "Workspace whose .masc/config/runtime.toml declares the endpoint. Without it, the one \
     masc itself would use."
  in
  let named = Arg.(value & opt (some dir) None & info [ "base-path" ] ~docv:"PATH" ~doc) in
  Term.(
    ret
      (const (fun requested ->
         match Workspace_root.resolve_current ~flag:requested with
         | Ok workspace ->
           Workspace_root.adopt workspace;
           `Ok workspace.Workspace_root.root
         | Error error -> `Error (false, Workspace_root.error_message error))
       $ named))
;;

let endpoint =
  let doc = "Endpoint name under [exec.ssh.endpoints.<name>]." in
  Arg.(required & opt (some string) None & info [ "endpoint" ] ~docv:"NAME" ~doc)
;;

let shim =
  let doc = "Static Linux masc-exec-shim artifact." in
  Arg.(value & opt file "artifacts/masc-exec-shim" & info [ "shim" ] ~docv:"PATH" ~doc)
;;

let replace_host_key =
  let doc = "Replace a changed known_hosts entry after fingerprint confirmation." in
  Arg.(value & flag & info [ "replace-host-key" ] ~doc)
;;

let tenant =
  let doc =
    "Optional operator/tenant slug for multi-tenant shared SSH hosts. Installs the shim and 0600 config under the remote user's $HOME without requiring root or sudo. The server uses them once the endpoint declares the tenant in runtime.toml. For an endpoint that declares none, the lines to add are printed at the end."
  in
  Arg.(value & opt (some string) None & info [ "tenant" ] ~docv:"TENANT" ~doc)
;;

let corporation =
  let doc =
    "Optional corporation slug isolating Keeper roots under tenants/<tenant>/corps/<corp>/keepers/<keeper>. Needs a tenant, from --tenant or the endpoint's own declaration."
  in
  Arg.(value & opt (some string) None & info [ "corporation" ] ~docv:"CORP" ~doc)
;;

let keeper_tokens =
  let doc =
    "Provision one Keeper GitHub identity from a local token file. Repeat as KEEPER=PATH. Token bytes are sent on SSH stdin and registered locally only for redaction."
  in
  Arg.(value & opt_all string [] & info [ "github-token-file" ] ~docv:"KEEPER=PATH" ~doc)
;;

let keepers =
  let doc =
    "Prepare a Keeper workspace without a GitHub login. Repeat for each Keeper. A --github-token-file also prepares its named Keeper."
  in
  Arg.(value & opt_all string [] & info [ "keeper" ] ~docv:"NAME" ~doc)
;;

let command ~clock ~cwd =
  let doc = "Provision a pinned MASC SSH execution endpoint." in
  let info = Cmd.info "masc-exec-ssh-bootstrap" ~doc in
  Cmd.v info
    Term.(
      ret
        (const (run ~clock ~cwd)
         $ base_path
         $ endpoint
         $ shim
         $ replace_host_key
         $ tenant
         $ corporation
         $ keepers
         $ keeper_tokens))
;;

let () =
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  let status =
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let cwd = Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ()) in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Process_eio.init ~cwd_default:cwd ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock;
    (* The endpoint checks share a connection, which this switch owns. *)
    Eio.Switch.run @@ fun sw ->
    Eio_context.set_switch sw;
    Cmd.eval (command ~clock ~cwd)
  in
  exit status
