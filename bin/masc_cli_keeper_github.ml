(* See the interface. *)

open Cmdliner

module Keeper_config = Masc.Keeper_config
module Keeper_meta_store = Masc.Keeper_meta_store
module Keeper_meta_contract = Masc.Keeper_meta_contract
module Identity = Masc.Keeper_github_identity
module Login_lane = Masc.Keeper_github_login_lane

let keeper_arg =
  let doc = "Keeper name whose GitHub CLI identity is managed." in
  Arg.(required & opt (some string) None & info [ "keeper" ] ~docv:"NAME" ~doc)

let hostname_arg =
  let doc = "GitHub hostname." in
  Arg.(value & opt string Identity.default_hostname & info [ "hostname" ] ~docv:"HOST" ~doc)

(* Resolve the Keeper a subcommand names, the same way for
   every subcommand, before handing it the config and its effective meta. *)
let with_effective_meta base_path keeper_name run =
  let config = Workspace_utils.default_config base_path in
  if not (Keeper_config.validate_name keeper_name)
  then (
    prerr_endline (Printf.sprintf "invalid keeper name: %s" keeper_name);
    1)
  else
    (* Effective meta, not persisted meta: [sandbox_profile] is TOML-owned
       and a persisted read answers with the default, which would send every
       Keeper's login to this host. *)
    match Keeper_meta_store.read_effective_meta config keeper_name with
    | Error message ->
      prerr_endline message;
      1
    | Ok None ->
      prerr_endline (Printf.sprintf "keeper %S not found" keeper_name);
      1
    | Ok (Some meta) -> run ~config ~meta

let action_cmd name doc run =
  let invoke base_path keeper_name hostname =
    with_effective_meta base_path keeper_name (fun ~config ~meta ->
      run ~config ~meta ~hostname)
  in
  Cmd.v
    (Cmd.info name ~doc)
    Term.(
      const invoke
      $ Masc_cli_workspace.base_path
      $ keeper_arg
      $ hostname_arg)

(* The scopes the TUI and the dashboard let an operator tick, offered here by
   the same names. Parsed by cmdliner into the closed type, so a name the
   server does not offer is refused before any login starts. *)
let login_scope_arg =
  let choices =
    List.map
      (fun scope -> (Identity.login_scope_to_string scope, scope))
      Identity.all_login_scopes
  in
  let doc =
    Printf.sprintf
      "A GitHub scope to ask for beyond gh's minimum (repo, read:org, gist). \
       Repeat for more than one. One of: %s. Logging in again without it \
       replaces a token that had it with one that does not."
      (String.concat ", " (List.map fst choices))
  in
  Arg.(value & opt_all (enum choices) [] & info [ "scope" ] ~docv:"SCOPE" ~doc)

(* These commands run under [Cmd.eval'], outside the [Eio_main.run] that only
   the server enters, and a login lane needs a runtime. The remote lane's
   commands share an SSH connection, which the root switch owns. The host lane
   runs without a runtime, but an uninitialized [Process_eio] takes the
   fallback that collects the child's output and replays it after exit, so a
   device flow would show its one-time code only once the wait for that code
   had expired. *)
let in_runtime run =
  Eio_main.run (fun env ->
    Process_eio.init
      ~cwd_default:(Eio.Stdenv.cwd env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env)
      ~clock:(Eio.Stdenv.clock env);
    Eio.Switch.run (fun sw ->
      Eio_context.set_switch sw;
      run ()))

let on_login_lane ~config ~meta ~hostname run =
  in_runtime (fun () ->
    match Login_lane.for_keeper ~config ~meta ~hostname with
    | Error message ->
      prerr_endline message;
      1
    | Ok lane -> run lane)

let read_token () =
  if Unix.isatty Unix.stdin
  then (
    let term = Unix.tcgetattr Unix.stdin in
    let previous = Sys.signal Sys.sigint (Sys.Signal_handle (fun _ -> raise Sys.Break)) in
    Fun.protect
      ~finally:(fun () ->
        Sys.set_signal Sys.sigint previous;
        Unix.tcsetattr Unix.stdin Unix.TCSANOW term;
        prerr_newline ())
      (fun () ->
        Unix.tcsetattr Unix.stdin Unix.TCSANOW { term with c_echo = false };
        prerr_string "Enter this Keeper's GitHub personal access token (hidden): ";
        flush stderr;
        String.trim (read_line ())))
  else String.trim (In_channel.input_all stdin)

let login =
  let invoke base_path keeper_name hostname scopes =
    with_effective_meta base_path keeper_name (fun ~config ~meta ->
      on_login_lane ~config ~meta ~hostname (fun lane -> Identity.run_cli_login ~lane ~scopes))
  in
  Cmd.v
    (Cmd.info "login" ~doc:"Log a Keeper into GitHub CLI.")
    Term.(
      const invoke
      $ Masc_cli_workspace.base_path
      $ keeper_arg
      $ hostname_arg
      $ login_scope_arg)

let set_token =
  action_cmd
    "set-token"
    "Set a personal access token (e.g. Fine-grained PAT) for a Keeper, read from standard input."
    (fun ~(config : Masc.Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) ~hostname ->
      match read_token () with
      | exception (End_of_file | Sys.Break) ->
        prerr_endline "token entry cancelled";
        1
      | "" ->
        prerr_endline "token must not be empty";
        1
      | token ->
        on_login_lane ~config ~meta ~hostname (fun lane ->
          Identity.run_cli_set_token ~lane ~token))

(* Status and logout use the same machine and runtime as login. *)
let status =
  action_cmd
    "status"
    "Observe stored and effective Keeper GitHub identities."
    (fun ~config ~meta ~hostname ->
      in_runtime (fun () ->
        Identity.run_cli_status ~observe:(fun () -> Login_lane.observe ~config ~meta ~hostname)))

let logout =
  let user =
    let doc = "Account to remove when this Keeper has multiple logins on the same host." in
    Arg.(value & opt (some string) None & info [ "user" ] ~docv:"LOGIN" ~doc)
  in
  let invoke base_path keeper_name hostname user =
    with_effective_meta base_path keeper_name (fun ~config ~meta ->
      in_runtime (fun () ->
        Identity.run_cli_status ~observe:(fun () -> Login_lane.logout ~config ~meta ~hostname ~user)))
  in
  Cmd.v
    (Cmd.info "logout"
       ~doc:"Remove a saved GitHub CLI login on the Keeper's machine without revoking it at GitHub.")
    Term.(const invoke $ Masc_cli_workspace.base_path $ keeper_arg $ hostname_arg $ user)

let cmd =
  Cmd.group
    (Cmd.info "keeper-github" ~doc:"Manage Keeper-specific GitHub CLI identity.")
    [ login; set_token; status; logout ]
