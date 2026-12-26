open Masc

let save path text =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let save_script path text =
  save path text;
  Unix.chmod path 0o700
;;

let install ?(on_dial = "") ~dir ~shim () =
  let machine_bin = Filename.concat dir "machine-bin" in
  Fs_compat.mkdir_p machine_bin;
  save_script (Filename.concat machine_bin "masc-exec-shim") shim;
  let ssh = Filename.concat dir "ssh" in
  save_script ssh
    (String.concat "\n"
       [ "#!/bin/sh"
       ; on_dial
       ; "for command_line; do :; done"
       ; Printf.sprintf "PATH=%s:$PATH" (Filename.quote machine_bin)
       ; "export PATH"
       ; "exec /bin/sh -c \"$command_line\""
       ; ""
       ]);
  ssh
;;

(* A file that is there stays: a server that reads one while it is written
   would open another connection. *)
let save_key path =
  if not (Sys.file_exists path)
  then (
    Fs_compat.mkdir_p (Filename.dirname path);
    save path "a key of a test\n")
;;

let save_keys ~base_path (endpoint : Exec_ssh_endpoint.t) =
  List.iter
    (fun path ->
      save_key (if Filename.is_relative path then Filename.concat base_path path else path))
    [ endpoint.identity_file; endpoint.known_hosts_file ]
;;

let save_registered_keys ~base_path =
  match Keeper_sandbox_ssh.configured_endpoints ~base_path with
  | Ok endpoints -> List.iter (save_keys ~base_path) endpoints
  | Error detail -> failwith ("Ssh_stand_in: the endpoints of the test did not read: " ^ detail)
;;

let as_server ~sw f =
  let end_connections () =
    Eio.Cancel.protect (fun () ->
      Keeper_sandbox_remote.end_ssh_connections (fun (_ : Keeper_sandbox_remote.openssh) ->
        true))
  in
  Masc_test_deps.with_server_root_switch ~sw (fun () ->
    Fun.protect ~finally:end_connections f)
;;
