(* When the server starts it gives the SSH machines with a folder on this host
   the shim that was installed with it (RFC
   host-and-shim-share-one-build-identity). What each folder holds afterwards
   is read from the disk, as the machine reads it. *)

open Alcotest
open Masc
module Machines = Keeper_ssh_machine_shims
module Shim = Keeper_sandbox_microvm

let this_source =
  match Source_identity.current with
  | Some identity -> identity
  | None -> failwith "this test build has no source identity"
;;

(* No git object name is all zeros. *)
let other_source = { this_source with Source_identity.commit = String.make 40 '0' }

(* e_machine of the ELF header: 183 is arm64 and 62 is amd64. *)
let arm64 = 183
let amd64 = 62

(* As much of a shim as the server reads: the ELF header up to the CPU, and
   the source the build left in it. *)
let program ?(cpu = arm64) source =
  let header = Bytes.make 20 '\000' in
  Bytes.blit_string "\x7fELF" 0 header 0 4;
  Bytes.set_uint16_le header 18 cpu;
  Bytes.to_string header ^ Source_identity.declaration source ^ "\000"
;;

let own_shim = program this_source
let other_shim = program other_source
let read path = In_channel.with_open_bin path In_channel.input_all

let write path contents =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out contents)
;;

let with_base f =
  let base = Filename.temp_dir "masc-ssh-machines-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)
;;

(* What the installer leaves beside the server's own shim. *)
let install base name contents =
  write (Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path:base) name) contents
;;

let ssh_dir base = List.fold_left Filename.concat base [ ".masc"; "ssh" ]
let shim_of dir = Filename.concat dir Shim.shim_binary_name

let add_machine ?(shim = other_shim) ?(config = Some "remote_root=/work/keepers\n") base name =
  let dir = Filename.concat (ssh_dir base) name in
  write (shim_of dir) shim;
  Option.iter (write (Filename.concat dir Shim.shim_config_name)) config;
  dir
;;

let outcome_name = function
  | Machines.Already_own -> "already its own"
  | Machines.Placed -> "placed"
  | Machines.Kept (Machines.No_own_shim _) -> "kept: no shim to give"
  | Machines.Kept (Machines.Shim_unread _) -> "kept: shim unread"
  | Machines.Kept (Machines.Config_unread _) -> "kept: config unread"
  | Machines.Kept (Machines.Config_refused _) -> "kept: config refused"
  | Machines.Kept (Machines.Not_the_same_cpu _) -> "kept: another CPU"
  | Machines.Kept (Machines.Not_written _) -> "kept: not written"
;;

let check_outcomes label base expected =
  Machines.place ~base_path:base;
  check (list (pair string string)) label expected
    (List.map
       (fun (placement : Machines.placement) ->
          placement.folder, outcome_name placement.outcome)
       (Machines.placements ~base_path:base))
;;

(* A command that is running has the old file open. It must go on with the
   shim it started with while the next command starts the new one. *)
let test_a_machine_gets_the_servers_shim () =
  with_base @@ fun base ->
  install base Shim.shim_binary_name own_shim;
  let shim = shim_of (add_machine base "box") in
  In_channel.with_open_bin shim (fun running ->
    check_outcomes "the machine is given the shim" base [ "box", "placed" ];
    check string "the folder holds the server's shim" own_shim (read shim);
    check string "a running command keeps the one it started with" other_shim
      (In_channel.input_all running));
  let placed = Unix.stat shim in
  check int "every account on the machine can run it" 0o755 placed.Unix.st_perm;
  check_outcomes "the next start finds it there" base [ "box", "already its own" ];
  check int "and does not replace it again" placed.Unix.st_ino (Unix.stat shim).Unix.st_ino
;;

(* A copy that someone made by hand. Its source says it is the right one, and
   the machine cannot run it all the same. *)
let test_a_broken_copy_of_the_servers_shim_is_replaced () =
  with_base @@ fun base ->
  install base Shim.shim_binary_name own_shim;
  let without_its_end = String.sub own_shim 0 (String.length own_shim - 1) in
  let cut_short = shim_of (add_machine base "cut-short" ~shim:without_its_end) in
  let for_its_owner = shim_of (add_machine base "for-its-owner" ~shim:own_shim) in
  let refused =
    shim_of (add_machine base "refused" ~shim:without_its_end ~config:(Some "new_key=1\n"))
  in
  Unix.chmod cut_short 0o755;
  Unix.chmod for_its_owner 0o700;
  check_outcomes "each is given a whole one that can run there" base
    [ "cut-short", "placed"; "for-its-owner", "placed"; "refused", "kept: config refused" ];
  check string "the one whose config refuses it is left" without_its_end (read refused);
  check string "with all of its bytes" own_shim (read cut_short);
  check int "and for every account" 0o755 (Unix.stat for_its_owner).Unix.st_perm
;;

(* Each of these would leave the machine without a shim that runs. The machine
   beside them is given its shim all the same. One for another CPU that was
   built from this server's source needs nothing, and one that was built for the
   host that builds it is not a Linux program at all. *)
let test_a_shim_that_could_not_run_there_is_not_placed () =
  with_base @@ fun base ->
  install base Shim.shim_binary_name own_shim;
  let script = "#!/bin/sh\nexit 0\n" in
  let for_the_host = "\xcf\xfa\xed\xfe" ^ Source_identity.declaration this_source ^ "\000" in
  let machines =
    [ "a-new-key", add_machine base "a-new-key" ~config:(Some "remote_root=/work\nnew_key=1\n")
    , other_shim, "kept: config refused"
    ; "amd64", add_machine base "amd64" ~shim:(program ~cpu:amd64 other_source)
    , program ~cpu:amd64 other_source, "kept: another CPU"
    ; "amd64-own", add_machine base "amd64-own" ~shim:(program ~cpu:amd64 this_source)
    , program ~cpu:amd64 this_source, "already its own"
    ; "box", add_machine base "box", own_shim, "placed"
    ; "for-the-host", add_machine base "for-the-host" ~shim:for_the_host
    , for_the_host, "kept: another CPU"
    ; "no-config", add_machine base "no-config" ~config:None, other_shim, "kept: config unread"
    ; "script", add_machine base "script" ~shim:script, script, "kept: another CPU"
    ]
  in
  check_outcomes "each machine by itself" base
    (List.map (fun (name, _, _, outcome) -> name, outcome) machines);
  List.iter
    (fun (name, dir, expected, _) -> check string (name ^ "'s shim") expected (read (shim_of dir)))
    machines
;;

(* [.masc/ssh] also holds keys and host keys, and an operator can point a
   machine at a shim of their own with a link. *)
let test_only_a_machine_folder_is_written () =
  with_base @@ fun base ->
  install base Shim.shim_binary_name own_shim;
  let pinned = Filename.concat base "pinned-shim" in
  write pinned other_shim;
  let linked = Filename.concat (ssh_dir base) "linked" in
  write (Filename.concat linked Shim.shim_config_name) "remote_root=/work/keepers\n";
  Unix.symlink pinned (shim_of linked);
  let key = Filename.concat (ssh_dir base) "box.key" in
  write key "a private key";
  write (List.fold_left Filename.concat (ssh_dir base) [ "known_hosts.d"; "box" ]) "a host key";
  check_outcomes "no machine folder" base [];
  check string "the linked shim" other_shim (read pinned);
  check bool "is still a link" true
    ((Unix.lstat (shim_of linked)).Unix.st_kind = Unix.S_LNK);
  check string "the key" "a private key" (read key)
;;

(* Between an install and the restart that follows it, and on a host whose
   installer left no shim, there is nothing of this server's to give. *)
let test_a_shim_that_is_not_this_servers_is_not_given () =
  let expect label prepare =
    with_base @@ fun base ->
    let behind = add_machine base "behind" in
    let current = add_machine base "current" ~shim:own_shim in
    prepare base;
    check_outcomes label base
      [ "behind", "kept: no shim to give"; "current", "already its own" ];
    check string (label ^ ": the machine keeps its shim") other_shim (read (shim_of behind));
    check string (label ^ ": and so does the current one") own_shim (read (shim_of current))
  in
  expect "none installed" (fun _ -> ());
  expect "from another source" (fun base -> install base Shim.shim_binary_name other_shim);
  expect "not the file its checksum names" (fun base ->
    install base Shim.shim_binary_name own_shim;
    install base Shim.shim_sidecar_name
      (String.make 64 '0' ^ "  " ^ Shim.shim_binary_name ^ "\n"))
;;

(* The server says which folders it could not read or write. *)
let test_a_folder_closed_to_the_server_is_reported () =
  if Unix.geteuid () = 0 then skip ();
  with_base @@ fun base ->
  install base Shim.shim_binary_name own_shim;
  let closed = add_machine base "closed" in
  let read_only = add_machine base "read-only" in
  let unread = add_machine base "unread" in
  Unix.chmod (shim_of unread) 0o000;
  Unix.chmod closed 0o000;
  Unix.chmod read_only 0o500;
  Fun.protect
    ~finally:(fun () -> List.iter (fun dir -> Unix.chmod dir 0o700) [ closed; read_only ])
    (fun () ->
      check_outcomes "each folder and why" base
        [ "closed", "kept: shim unread"
        ; "read-only", "kept: not written"
        ; "unread", "kept: shim unread"
        ]);
  check string "a folder it cannot write keeps its shim" other_shim (read (shim_of read_only))
;;

let test_a_list_of_machines_that_cannot_be_read_is_logged () =
  if Unix.geteuid () = 0 then skip ();
  with_base @@ fun base ->
  let _ : string = add_machine base "box" in
  let root = ssh_dir base in
  Unix.chmod root 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod root 0o700) (fun () ->
    Machines.place ~base_path:base);
  check bool "the log names the folder" true
    (Log.Ring.recent ~limit:50 ~module_filter:"Keeper" ()
     |> List.exists (fun (entry : Log.Ring.entry) ->
       Astring.String.is_infix ~affix:root entry.message))
;;

let test_the_server_places_them_when_it_starts () =
  with_base @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  install base_path Shim.shim_binary_name own_shim;
  let box = add_machine base_path "box" in
  let _ : string = add_machine base_path "refused" ~config:(Some "new_key=1\n") in
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let state =
    Mcp_server.create_state_eio ~sw
      ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
      ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
      ~net:(Eio.Stdenv.net env) ~base_path
  in
  check string "a started server has given its shim" own_shim (read (shim_of box));
  let fleet =
    Sandbox_fleet.build ~base_path:(Mcp_server.workspace_config state).base_path
      ~probe:{ Sandbox_fleet_types.phase = Sandbox_fleet_types.Probe_fresh; measured_at = 0. }
      ~endpoints:(Ok []) ()
  in
  check (list string) "and the fleet names the machine it could not give it to" [ "refused" ]
    (List.map
       (fun (kept : Sandbox_fleet_types.ssh_shim_not_placed) -> kept.snp_folder)
       fleet.fs_ssh_shims_not_placed)
;;

let () =
  run "Keeper_ssh_machine_shims"
    [ ( "machine folders"
      , [ test_case "a machine gets the server's shim" `Quick
            test_a_machine_gets_the_servers_shim
        ; test_case "a broken copy of the server's shim is replaced" `Quick
            test_a_broken_copy_of_the_servers_shim_is_replaced
        ; test_case "a shim that could not run there is not placed" `Quick
            test_a_shim_that_could_not_run_there_is_not_placed
        ; test_case "only a machine folder is written" `Quick
            test_only_a_machine_folder_is_written
        ; test_case "a shim that is not this server's is not given" `Quick
            test_a_shim_that_is_not_this_servers_is_not_given
        ; test_case "a folder closed to the server is reported" `Quick
            test_a_folder_closed_to_the_server_is_reported
        ; test_case "a list of machines that cannot be read is logged" `Quick
            test_a_list_of_machines_that_cannot_be_read_is_logged
        ; test_case "the server places them when it starts" `Quick
            test_the_server_places_them_when_it_starts
        ] )
    ]
;;
