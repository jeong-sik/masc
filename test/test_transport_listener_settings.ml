(** The HTTP listener's address and connection ceiling, and the HTTPS
    listener's port, come from runtime.toml.

    Without --host, a server binds MASC_HOST, then [transport] host of the
    workspace's runtime.toml, then the runtime.toml this masc build carries
    ([Server_bootstrap_http.resolve_host]). The workspace's key is read before
    that file is applied, so a server takes it before the workspace lease and
    a command that reaches the server finds the same address. *)

open Alcotest

let host_env = Env_config_core.host_env_key
let connections_env = Env_config_runtime.Transport.max_connections_env

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

(* A workspace whose runtime.toml holds [text], or none when [text] is
   [None]. *)
let with_workspace text f =
  let dir = Filename.temp_file "transport-listener" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let config_dir = Filename.concat (Filename.concat dir ".masc") "config" in
  Unix.mkdir (Filename.concat dir ".masc") 0o755;
  Unix.mkdir config_dir 0o755;
  Option.iter
    (fun text ->
      Out_channel.with_open_text
        (Filename.concat config_dir Config_dir_resolver.runtime_toml_filename)
        (fun channel -> Out_channel.output_string channel text))
    text;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)
;;

let with_env name value f =
  let previous = Sys.getenv_opt name in
  (match value with
   | Some value -> Unix.putenv name value
   | None -> Unix.unsetenv name);
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv name previous
      | None -> Unix.unsetenv name)
    f
;;

let resolve ?flag base_path =
  Server_bootstrap_http.resolve_host ~flag ~base_path:(Some base_path)
;;

let shipped_host () = Shipped_runtime_toml.string Env_config_runtime.Transport.host_toml_key
let ipv6_loopback = "[transport]\nhost = \"::1\"\n"

let test_the_workspace_file_names_the_host () =
  with_env host_env None
  @@ fun () ->
  with_workspace (Some ipv6_loopback)
  @@ fun base_path ->
  check (result string string) "the workspace's [transport] host" (Ok "::1") (resolve base_path)
;;

let test_flag_and_variable_come_before_the_file () =
  with_workspace (Some ipv6_loopback)
  @@ fun base_path ->
  with_env host_env (Some "127.0.0.3")
  @@ fun () ->
  check
    (result string string)
    "--host comes first"
    (Ok "127.0.0.2")
    (resolve ~flag:"127.0.0.2" base_path);
  check (result string string) "MASC_HOST comes next" (Ok "127.0.0.3") (resolve base_path)
;;

(* A workspace made before the key existed, or one that blanks it, binds the
   address this build ships. *)
let test_without_the_key_the_shipped_host_binds () =
  with_env host_env None
  @@ fun () ->
  List.iter
    (fun (label, text) ->
      with_workspace text
      @@ fun base_path ->
      check (result string string) label (Ok (shipped_host ())) (resolve base_path))
    [ "no runtime.toml", None
    ; "no host key", Some "[transport]\nmax_connections = 64\n"
    ; "a blank host", Some "[transport]\nhost = \"  \"\n"
    ]
;;

(* The settings surface and the env snapshot show this default. It is the
   address a server binds with no flag, variable or workspace key. *)
let test_the_advertised_default_is_the_bound_one () =
  with_env host_env None
  @@ fun () ->
  match
    Keeper_runtime_setting_registry.find_by_toml_key Env_config_runtime.Transport.host_toml_key
  with
  | None -> fail "no registry row holds [transport] host"
  | Some row ->
    check
      (result string string)
      "the advertised default"
      (Server_bootstrap_http.resolve_host ~flag:None ~base_path:None)
      (Ok (Keeper_runtime_setting_registry.default_display row))
;;

(* Taking the shipped address instead would bind somewhere the operator did
   not write. *)
let test_a_host_that_is_not_a_string_refuses () =
  with_env host_env None
  @@ fun () ->
  with_workspace (Some "[transport]\nhost = 5\n")
  @@ fun base_path ->
  match resolve base_path with
  | Error (_ : string) -> ()
  | Ok host -> failf "a number at [transport] host resolved to %s" host
;;

(* The runtime config editor validates with this check before it saves, so a
   file the next start could not bind is refused while it is edited. *)
let test_runtime_toml_refuses_what_the_listener_cannot_use () =
  List.iter
    (fun (label, text, valid) ->
      match Keeper_runtime_config.validate_source_text text with
      | Error parse_error -> failf "%s: %s" label parse_error
      | Ok report ->
        check bool label valid (Keeper_runtime_config.validation_report_is_valid report))
    [ "an address and a ceiling", "[transport]\nhost = \"::1\"\nmax_connections = 64\n", true
    ; "a name is not an address", "[transport]\nhost = \"localhost\"\n", false
    ; "no connections at all", "[transport]\nmax_connections = 0\n", false
    ]
;;

(* With no variable or workspace key, the HTTPS listener takes the port the
   runtime.toml of this build names, and the settings surface shows it. *)
let test_the_https_port_comes_from_the_shipped_file () =
  match
    Keeper_runtime_setting_registry.find_by_toml_key
      Env_config_runtime.Transport.https_port_toml_key
  with
  | None -> fail "no registry row holds [transport] https_port"
  | Some row ->
    with_env row.env_name None
    @@ fun () ->
    let listener =
      match Env_config_runtime.Transport.https_port () with
      | Some port -> string_of_int port
      | None -> "0"
    in
    check
      string
      "the advertised default"
      listener
      (Keeper_runtime_setting_registry.default_display row)
;;

let test_a_ceiling_below_one_refuses () =
  with_env connections_env (Some "0")
  @@ fun () ->
  match Env_config_runtime.Transport.max_connections () with
  | connections -> failf "MASC_HTTP_MAX_CONNECTIONS=0 gave a ceiling of %d" connections
  | exception Env_config_core.Config_error (_ : string) -> ()
;;

let () =
  run
    "transport_listener_settings"
    [ ( "host"
      , [ test_case
            "the workspace file names the host"
            `Quick
            test_the_workspace_file_names_the_host
        ; test_case
            "flag and variable come before the file"
            `Quick
            test_flag_and_variable_come_before_the_file
        ; test_case
            "without the key the shipped host binds"
            `Quick
            test_without_the_key_the_shipped_host_binds
        ; test_case
            "the advertised default is the bound one"
            `Quick
            test_the_advertised_default_is_the_bound_one
        ; test_case
            "a host that is not a string refuses"
            `Quick
            test_a_host_that_is_not_a_string_refuses
        ] )
    ; ( "https"
      , [ test_case
            "the port comes from the shipped file"
            `Quick
            test_the_https_port_comes_from_the_shipped_file
        ] )
    ; ( "validation"
      , [ test_case
            "runtime.toml refuses what the listener cannot use"
            `Quick
            test_runtime_toml_refuses_what_the_listener_cannot_use
        ; test_case "a ceiling below one refuses" `Quick test_a_ceiling_below_one_refuses
        ] )
    ]
;;
