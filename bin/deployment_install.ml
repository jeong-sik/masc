open Cmdliner

external lock_directory : Unix.file_descr -> unit = "masc_install_lock_directory"

let path index docv =
  Arg.(required & pos index (some string) None & info [] ~docv)
;;

let perform operation =
  match operation () with
  | () -> `Ok ()
  | exception Unix.Unix_error (error, call, arg) ->
      `Error (false, Printf.sprintf "%s %s: %s" call arg (Unix.error_message error))
;;

(* Paths are positional, after [--]. The shell passes the lock descriptor
   as stdin, so this process neither reopens the directory nor assumes a
   particular descriptor number in its caller. *)
let install_lock =
  let doc = "wait for an exclusive flock on the directory passed as stdin" in
  let lock () =
    if (Unix.fstat Unix.stdin).st_kind <> Unix.S_DIR then
      `Error (false, "install-lock needs the open install parent directory")
    else perform (fun () -> lock_directory Unix.stdin)
  in
  Cmd.v (Cmd.info "install-lock" ~doc) Term.(ret (const lock $ const ()))
;;

let install_replace =
  let doc = "rename one staged path onto the exact installation path" in
  let replace source destination = perform (fun () -> Unix.rename source destination) in
  Cmd.v (Cmd.info "install-replace" ~doc)
    Term.(ret (const replace $ path 0 "SOURCE" $ path 1 "DESTINATION"))
;;

type bundle = Absent | Invalid | Declared of Source_identity.t

let kind path =
  match Unix.lstat path with
  | info -> Some info.st_kind
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
;;

(* A trailing slash or [/.] would make lstat follow a directory symlink.
   Remove those components only. In particular, never collapse [..] across
   a link to another directory. *)
let rec directory path =
  let parent = Filename.dirname path in
  let name = Filename.basename path in
  if String.equal name Filename.current_dir_name && not (String.equal parent path)
  then directory parent
  else Filename.concat parent name
;;

let read_marker root name =
  match Fs_compat.owned_relative_path [name] with
  | Error _ -> Invalid
  | Ok relative ->
      (match Fs_compat.load_single_link_regular_file_beneath ~root relative with
       | Error _ | Ok None -> Invalid
       | Ok (Some file) ->
           match Masc.Web_dashboard.parse_dashboard_source_identity file.content with
           | Some identity -> Declared identity
           | None -> Invalid)
;;

let inspect ~checkout root =
  let root = directory root in
  let name = ".build-identity.json" in
  let entry component = kind (Filename.concat root component) in
  try
    match kind root with
    | None -> Absent
    | Some kind when kind <> Unix.S_DIR -> Invalid
    | Some _ ->
        let entries = List.map entry ["index.html"; ".build-stamp"; name] in
        if checkout && List.for_all Option.is_none entries then Absent
        else if List.for_all (Option.equal ( = ) (Some Unix.S_REG)) entries then read_marker root name
        else Invalid
  with Unix.Unix_error _ -> Invalid
;;

let dashboard_source_identity =
  let doc = "read a Dashboard's declared source (exit 2 if absent, 1 if invalid)" in
  let checkout =
    Arg.(value & flag & info ["checkout"] ~doc:"An unbuilt checkout has no bundle.")
  in
  let print checkout root =
    match inspect ~checkout root with
    | Declared identity -> print_endline (Source_identity.to_string identity)
    | Invalid -> exit 1
    | Absent -> exit 2
  in
  Cmd.v (Cmd.info "dashboard-source-identity" ~doc)
    Term.(const print $ checkout $ path 0 "DIRECTORY")
;;

(* A dangling link and a missing directory both make stat return ENOENT.
   An existing ancestor must itself resolve to a directory. A failed stat
   there cannot authorise skipping the runtime configuration check. *)
let workspace_kind =
  let doc = "classify a resolved install workspace as directory or absent" in
  let require_directory path =
    if (Unix.stat path).st_kind <> Unix.S_DIR then
      raise (Unix.Unix_error (Unix.ENOTDIR, "stat", path))
  in
  let rec check_ancestor path =
    match kind path with
    | Some _ -> require_directory path
    | None ->
        let parent = Filename.dirname path in
        if String.equal path parent then raise (Unix.Unix_error (Unix.ENOENT, "lstat", path))
        else check_ancestor parent
  in
  let classify path =
    perform (fun () ->
        match require_directory path with
        | () -> print_endline "directory"
        | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
            check_ancestor (directory path);
            print_endline "absent")
  in
  Cmd.v (Cmd.info "install-workspace-kind" ~doc)
    Term.(ret (const classify $ path 0 "DIRECTORY"))
;;

(* Shell callers use stdout for both a successful value and, for a binary
   of the wrong source or architecture, the precise reason it was refused. *)
let file_command name ~doc inspect =
  let print file =
    match inspect file with
    | Ok value -> print_endline value
    | Error reason ->
        print_endline reason;
        exit 1
    | exception Sys_error detail ->
        prerr_endline detail;
        exit 1
  in
  Cmd.v (Cmd.info name ~doc) Term.(const print $ path 0 "FILE")
;;

let contents file = In_channel.with_open_bin file In_channel.input_all

let binary_source_identity =
  file_command "binary-source-identity" ~doc:"read a server or guest's embedded source"
    (fun file ->
       match Source_identity.scan (contents file) with
       | Source_identity.Declared identity -> Ok (Source_identity.to_string identity)
       | Source_identity.Undeclared -> Error "none"
       | Source_identity.Several identities ->
           let values = List.map Source_identity.to_string identities in
           Error ("several (" ^ String.concat ", " values ^ ")"))
;;

let shim_sidecar =
  file_command "install-shim-sidecar" ~doc:"read the digest field beside a guest shim"
    (fun file ->
       let field = Masc.Keeper_sandbox_microvm.shim_sidecar_digest (contents file) in
       (* A malformed field is printed in the install diagnostic. Decode
          as ASCII with replacement, including each byte of non-ASCII text. *)
       let out = Buffer.create (String.length field) in
       String.iter
         (fun c ->
            if Char.code c < 128 then Buffer.add_char out c
            else Buffer.add_utf_8_uchar out Uchar.rep)
         field;
       Ok (Buffer.contents out))
;;

let file_sha256 =
  file_command "install-sha256" ~doc:"hash a guest shim"
    (fun file -> Ok (Agent_core_sha256.hex (contents file)))
;;

let guest_arch =
  let module Shim = Masc.Keeper_ssh_machine_shims in
  let header file =
    let fd = Unix.openfile file [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
    Fun.protect ~finally:(fun () -> Unix.close fd)
      (fun () -> Fd_read_exact.read fd ~length:Shim.elf_header_bytes)
  in
  file_command "install-guest-arch" ~doc:"read a guest shim's little-endian ELF architecture"
    (fun file ->
       match header file with
       | None -> Error "not an ELF file"
       | Some bytes ->
           (match Shim.elf_machine bytes with
            | None -> Error "not an ELF file"
            | Some _ when String.get_uint8 bytes 5 <> 1 -> Error "not a little-endian ELF file"
            | Some machine ->
                (match Shim.linux_arch machine with
                 | Some arch -> Ok arch
                 | None -> Error (Printf.sprintf "ELF machine 0x%x" machine)))
       | exception Unix.Unix_error (cause, _, _) ->
           Error ("unreadable: " ^ Unix.error_message cause))
;;

let commands =
  [ dashboard_source_identity
  ; install_lock
  ; install_replace
  ; workspace_kind
  ; binary_source_identity
  ; shim_sidecar
  ; file_sha256
  ; guest_arch
  ]
;;
