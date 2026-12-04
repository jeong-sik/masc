(** The HTTP listener's address and connection ceiling, the HTTPS listener's
    port, and the H2 listener limits come from runtime.toml.

    Without --host, a server binds MASC_HOST, then [transport] host of the
    workspace's runtime.toml, then the runtime.toml this masc build carries
    ([Server_bootstrap_http.resolve_host]). The workspace's key is read
    without applying that file, so a command resolves the address the way a
    starting server does. The server writes the address it bound into
    MASC_HOST, and the settings panel does not report that write as an export
    of the shell. *)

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

(* Each H2 limit's registry default names the key of the runtime.toml this
   build carries, so the number lives in that file alone. With no variable and
   an empty boot store, the reader takes the value the registry shows. *)
let test_the_h2_limits_come_from_the_shipped_file () =
  Config_boot_overrides.reset_for_tests ();
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests
  @@ fun () ->
  List.iter
    (fun (toml_key, read) ->
      match Keeper_runtime_setting_registry.find_by_toml_key toml_key with
      | None -> failf "no registry row holds %s" toml_key
      | Some row ->
        (match row.default with
         | Keeper_runtime_setting_registry.Shipped key ->
           check string "the default names the shipped key" toml_key key
         | Keeper_runtime_setting_registry.Shown text ->
           failf "%s restates its default as %s" toml_key text);
        with_env row.env_name None
        @@ fun () ->
        check
          string
          (toml_key ^ ": the reader takes the shipped value")
          (Keeper_runtime_setting_registry.default_display row)
          (string_of_int (read ())))
    [ H2_response_limits.max_concurrent_streams_toml_key, H2_response_limits.max_concurrent_streams
    ; H2_response_limits.max_pending_bytes_toml_key, H2_response_limits.max_pending_bytes
    ; H2_response_limits.initial_window_size_toml_key, H2_response_limits.initial_window_size
    ]
;;

(* The settings panel names the layer in effect from MASC_HOST, which the
   listener writes after it binds. *)
let source_label = function
  | Config_boot_overrides.Env -> "env"
  | Config_boot_overrides.Boot_override -> "runtime file"
  | Config_boot_overrides.Default -> "default"
;;

(* [f] runs with MASC_HOST at [host], the other variables the listener writes
   unset, and an empty boot store; all of them are restored afterwards. *)
let with_listener_env ~host f =
  with_env host_env host
  @@ fun () ->
  with_env Env_config_core.http_port_env_key None
  @@ fun () ->
  with_env Env_config_core.mcp_url_env_key None
  @@ fun () ->
  with_env Env_config_core.http_base_url_env_key None
  @@ fun () ->
  with_env Env_config_core.config_dir_env_key None
  @@ fun () ->
  Config_boot_overrides.reset_for_tests ();
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests f
;;

let load_workspace base_path =
  match Keeper_runtime_config.load_and_apply ~base_path with
  | Ok (_ : int) -> ()
  | Error failure -> fail (Keeper_runtime_config.load_failure_to_string failure)
;;

let bind host =
  match Server_bootstrap_http.parse_bind_address host with
  | Error error -> fail (Server_bootstrap_http.bind_address_error_to_string error)
  | Ok address -> ignore (Server_bootstrap_http.make_http_config ~address ~port:8935)
;;

let host_source () = source_label (Config_boot_overrides.source host_env)
let loopback_workspace = "[transport]\nhost = \"127.0.0.1\"\n"

(* Every workspace made from the shipped file names 127.0.0.1. Reported as the
   environment's, the row would read as preempted by the shell on every start. *)
let test_the_bound_workspace_host_is_the_files () =
  with_workspace (Some loopback_workspace)
  @@ fun base_path ->
  with_listener_env ~host:None
  @@ fun () ->
  load_workspace base_path;
  bind "127.0.0.1";
  check string "the workspace's host, bound" "runtime file" (host_source ());
  bind "127.0.0.2";
  check string "an address the file did not name, bound" "default" (host_source ())
;;

let test_an_exported_host_stays_the_shells () =
  with_workspace (Some loopback_workspace)
  @@ fun base_path ->
  with_listener_env ~host:(Some "127.0.0.1")
  @@ fun () ->
  load_workspace base_path;
  bind "127.0.0.1";
  check string "MASC_HOST exported by the shell" "env" (host_source ())
;;

let test_a_ceiling_below_one_refuses () =
  with_env connections_env (Some "0")
  @@ fun () ->
  match Env_config_runtime.Transport.max_connections () with
  | connections -> failf "MASC_HTTP_MAX_CONNECTIONS=0 gave a ceiling of %d" connections
  | exception Env_config_core.Config_error (_ : string) -> ()
;;

(* The request rate limits take the variable, then the workspace's
   runtime.toml, then the value the runtime.toml of this build holds. The
   bucket table bound is file-owned: after the load, no variable changes it.
   Each row's registry default names its key in that file. *)
let test_the_rate_limits_come_from_runtime_toml () =
  let module Bucket = Env_config_runtime.Rate_bucket in
  let module Limits = Env_config_runtime_services.RateLimit in
  List.iter
    (fun toml_key ->
      match Keeper_runtime_setting_registry.find_by_toml_key toml_key with
      | None -> failf "no registry row holds %s" toml_key
      | Some row ->
        (match row.default with
         | Keeper_runtime_setting_registry.Shipped key ->
           check string "the default names the shipped key" toml_key key
         | Keeper_runtime_setting_registry.Shown text ->
           failf "%s restates its default as %s" toml_key text))
    [ Bucket.rate_toml_key
    ; Bucket.burst_toml_key
    ; Bucket.agent_rate_toml_key
    ; Bucket.agent_burst_toml_key
    ; Limits.cleanup_interval_toml_key
    ; Limits.entry_max_age_toml_key
    ; Limits.max_entries_toml_key
    ; Limits.full_entry_max_age_toml_key
    ];
  with_workspace
    (Some "[transport]\nrate_limit_per_sec = 7.0\nrate_limit_max_entries = 2\n")
  @@ fun base_path ->
  with_listener_env ~host:None
  @@ fun () ->
  with_env Bucket.rate_env None
  @@ fun () ->
  with_env Limits.max_entries_env None
  @@ fun () ->
  check
    (float 0.)
    "before the workspace's file loads, the shipped rate"
    (Shipped_runtime_toml.float Bucket.rate_toml_key)
    (Bucket.rate ());
  check
    int
    "before the workspace's file loads, the shipped table bound"
    (Shipped_runtime_toml.int Limits.max_entries_toml_key)
    (Limits.max_entries ());
  load_workspace base_path;
  check (float 0.) "the workspace's rate" 7.0 (Bucket.rate ());
  check int "the workspace's table bound" 2 (Limits.max_entries ());
  with_env Bucket.rate_env (Some "9")
  @@ fun () ->
  with_env Limits.max_entries_env (Some "5")
  @@ fun () ->
  check (float 0.) "the variable comes first" 9.0 (Bucket.rate ());
  check int "no variable sets the table bound" 2 (Limits.max_entries ())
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
    ; ( "bound host"
      , [ test_case
            "the bound workspace host is the file's"
            `Quick
            test_the_bound_workspace_host_is_the_files
        ; test_case
            "an exported host stays the shell's"
            `Quick
            test_an_exported_host_stays_the_shells
        ] )
    ; ( "https"
      , [ test_case
            "the port comes from the shipped file"
            `Quick
            test_the_https_port_comes_from_the_shipped_file
        ] )
    ; ( "h2"
      , [ test_case
            "the limits come from the shipped file"
            `Quick
            test_the_h2_limits_come_from_the_shipped_file
        ] )
    ; ( "validation"
      , [ test_case
            "runtime.toml refuses what the listener cannot use"
            `Quick
            test_runtime_toml_refuses_what_the_listener_cannot_use
        ; test_case "a ceiling below one refuses" `Quick test_a_ceiling_below_one_refuses
        ] )
    ; ( "rate limits"
      , [ test_case
            "the limits come from runtime.toml"
            `Quick
            test_the_rate_limits_come_from_runtime_toml
        ] )
    ]
;;
