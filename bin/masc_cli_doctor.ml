(* See the interface. *)

open Cmdliner

let cmd =
  let json = Arg.(value & flag & info ["json"]
    ~doc:"Print the shared read-only onboarding state as JSON.") in
  let inspect requested json =
    (* The setup journey asks doctor which workspace to offer, so doctor answers
       in the same order `masc start` boots in; a workspace cwd is found here. *)
    let state = Onboarding_status.inspect
        ~run:Masc.Sandbox_readiness.system_runner
        ~base_path:(Masc_cli_workspace.selected_base_path requested) in
    print_endline (if json then Yojson.Safe.to_string (Onboarding_status.to_json state)
                   else Onboarding_status.to_text state);
    (* Reporting incomplete preparation is successful observation, never a
       claim that authentication, model calls or sandbox execution passed. *)
    0
  in
  Cmd.v (Cmd.info "doctor" ~doc:"Show workspace, model and sandbox preparation without starting models or changing files.")
    Term.(const inspect $ Masc_cli_workspace.requested_base_path $ json)
