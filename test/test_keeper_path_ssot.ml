(** The on-disk layout a Keeper's sandbox root resolves to, as literal
    strings, and the rejection of retired [sandbox_profile] aliases. *)

module Workspace = Masc.Workspace

let temp_dir () =
  let path = Filename.temp_file "masc-path-ssot-" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path

let make_config () =
  let base = temp_dir () in
  Unix.mkdir (Filename.concat base ".masc") 0o755;
  Workspace.default_config base

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then mkdir_p parent;
    Unix.mkdir path 0o755)

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

(* The declaration the server reads: the resolver's path below the
   workspace's config root. *)
let declaration_path ~config name =
  Config_dir_resolver.keeper_toml_path_for_base_path
    ~base_path:config.Workspace.base_path name

let write_keeper_toml ~config ~name ~sandbox_profile =
  let path = declaration_path ~config name in
  mkdir_p (Filename.dirname path);
  write_file
    path
    (Printf.sprintf "[keeper]\nsandbox_profile = %S\n%s" sandbox_profile
       (if String.equal sandbox_profile "remote_ssh" then "" else "sandbox_image = \"base\"\n"))

let declared_root ~config name =
  Keeper_sandbox_config.host_root_abs_of_producer
    ~base_path:config.Workspace.base_path
    ~agent_name:name
    ~declaration_path:(declaration_path ~config name)

(* One spelling. The keeper name is the only name a path lookup takes, so
   the TOML is filed under [alpha] and the root is asked for [alpha]. *)
let test_config_agent_projection_docker () =
  let config = make_config () in
  write_keeper_toml ~config ~name:"alpha" ~sandbox_profile:"docker";
  Alcotest.(check string)
    "a declared Docker keeper's root"
    (Filename.concat config.Workspace.base_path ".masc/playground/docker/alpha/")
    (declared_root ~config "alpha")

let test_config_agent_projection_rejects_legacy_alias () =
  let config = make_config () in
  write_keeper_toml ~config ~name:"alpha" ~sandbox_profile:"docker_hardened";
  Alcotest.check_raises
    "legacy sandbox_profile aliases are rejected"
    (Keeper_sandbox_config.Invalid_keeper_sandbox_config
       (Printf.sprintf
          "%s: invalid sandbox_profile %S (allowed: docker, microvm, remote_ssh)"
          (declaration_path ~config "alpha")
          "docker_hardened"))
    (fun () -> ignore (declared_root ~config "alpha"))

let () =
  Alcotest.run "Keeper Path SSOT" [
    ( "config-backed sandbox contract",
      [
        Alcotest.test_case "docker projection" `Quick
          test_config_agent_projection_docker;
        Alcotest.test_case "legacy profile rejected" `Quick
          test_config_agent_projection_rejects_legacy_alias;
      ] );
  ]
