(** See masc_cli_identity.mli. *)

module Declarations = Keeper_oauth_declarations
module Provider = Keeper_oauth_provider
module Probe = Masc.Keeper_identity_probe

(* The declarations the server reads, without the server's asset sync. The
   server reads its managed copy of the shipped files, which that sync makes
   equal to the copy embedded in this binary; the operator's own edits live in
   the overrides directory, which both read. So overrides first, then this
   binary's embedded copy, is what a server of this build resolves. *)
let read_declarations_of ~base_path =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  Declarations.set_runtime_dirs
    { Declarations.identity_dir = None
    ; overrides_dir = Filename.concat config_root Common.identity_overrides_dirname
    ; client_setup_dir = None
    }

let credential_source_name : Provider.credential_source -> string = function
  | Oauth_exchange -> "oauth_exchange"
  | Github_cli { hostname } -> "github_cli (" ^ hostname ^ ")"
  | No_credential -> "no_credential"
  | Operator_bearer -> "operator_bearer"

let with_client f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      Masc_http_client.with_scoped_pool ~sw ~env (fun () -> f ~clock:(Eio.Stdenv.clock env))))

let exit_code : Probe.verdict -> int = function
  | Sign_in_needed _ | Answers_without_credential _ -> 0
  | Unreachable _ | Unexpected _ -> 1

let probe ~base_path ~provider_id =
  (match Keeper_runtime_config.load_and_apply ~base_path with
   | Ok _ -> ()
   | Error failure ->
     Printf.eprintf "runtime.toml was not read, so shipped defaults apply: %s\n"
       (Keeper_runtime_config.load_failure_to_string failure));
  read_declarations_of ~base_path;
  match Declarations.find provider_id with
  | None ->
    Printf.eprintf "no declaration named %S\n" provider_id;
    2
  | Some (Declarations.Unreadable { id; problem }) ->
    Printf.eprintf "the declaration %S does not read: %s\n" id problem;
    2
  | Some (Declarations.Declared provider) ->
    let verdict =
      with_client (fun ~clock ->
        Probe.run ~transports:(Masc.Keeper_identity_tools.http_transports ~clock) ~provider)
    in
    List.iter print_endline
      ([ "provider: " ^ provider.Provider.id
       ; "url: " ^ provider.Provider.mcp_url
       ; "declared_credential: " ^ credential_source_name provider.Provider.credential_source
       ]
       @ Probe.lines verdict);
    exit_code verdict
