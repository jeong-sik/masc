(** See masc_cli_identity.mli. *)

module Declarations = Keeper_oauth_declarations
module Provider = Keeper_oauth_provider
module Probe = Masc.Keeper_identity_probe
module Answer = Masc.Keeper_identity_attach_answer
module Remote = Masc_cli_runtime_config_remote
module Keeper_api = Server_dashboard_http_keeper_api_types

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

let load_runtime_config ~base_path =
  match Keeper_runtime_config.load_and_apply ~base_path with
  | Ok _ -> ()
  | Error failure ->
    Printf.eprintf "runtime.toml was not read, so shipped defaults apply: %s\n"
      (Keeper_runtime_config.load_failure_to_string failure)

let probe ~base_path ~provider_id =
  load_runtime_config ~base_path;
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

(* The keeper name is one path segment, so a "/" in it is escaped too. *)
let attach_path keeper =
  Keeper_api.keeper_api_prefix
  ^ Uri.pct_encode ~component:(`Custom (`Path, "", "/")) keeper
  ^ Keeper_api.keeper_suffix_oauth_login

let refusal ~status body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
    (match List.assoc_opt "error" fields with
     | Some (`String message) -> Printf.sprintf "The server refused (HTTP %d): %s" status message
     | Some _ | None -> Printf.sprintf "The server refused (HTTP %d)." status)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Printf.sprintf "The server refused (HTTP %d)." status
  | exception Yojson.Json_error _ -> Printf.sprintf "The server refused (HTTP %d)." status

let report_answer body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error detail ->
    Printf.eprintf "The server answered 200 with a body that is not JSON (%s).\n" detail;
    1
  | json ->
    (match Answer.of_json json with
     | Error problem ->
       Printf.eprintf "The server answered 200, but %s.\n" problem;
       1
     | Ok answer ->
       List.iter print_endline (Answer.lines answer);
       0)

let attach ~base_path ~port ~keeper ~provider_id =
  load_runtime_config ~base_path;
  (* The server lists the provider's tools within this deadline before it
     answers, so the command waits as long; read from the same runtime.toml. *)
  let timeout_sec = Masc.Keeper_runtime_resolved.provider_call_deadline_sec () in
  Remote.with_client (fun ~clock ->
    match Remote.find ~clock ~base_path ~port with
    | Error message ->
      prerr_endline message;
      1
    | Ok Remote.No_server ->
      prerr_endline
        "No masc server holds this workspace. The running server writes the attachment, so \
         start it and run this again.";
      1
    | Ok (Remote.Running_server server) ->
      let body = `Assoc [ "provider", `String provider_id ] in
      (match Remote.post_json ~clock ~timeout_sec server ~path:(attach_path keeper) body with
       | Error message ->
         Printf.eprintf "%s\nWhether %s is attached to %s is unknown; the Keeper's screen shows it.\n"
           message provider_id keeper;
         1
       | Ok (200, answer) -> report_answer answer
       | Ok (status, answer) ->
         prerr_endline (refusal ~status answer);
         1))
