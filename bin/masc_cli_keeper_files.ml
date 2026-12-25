(* See the interface. *)

open Cmdliner

let cmd =
  let keeper = Arg.(required & pos 0 (some string) None & info [] ~docv:"KEEPER" ~doc:"Keeper name.") in
  let run base_path keeper =
    match Masc.Keeper_host_exchange.prepare ~base_path ~keeper with
    | Ok room -> print_endline (Masc.Keeper_host_exchange.host_directory room); 0
    | Error reason -> prerr_endline (Masc.Keeper_host_exchange.error_message reason); 1 in
  Cmd.v (Cmd.info "keeper-files" ~doc:"Print the Keeper's private host exchange directory. Put files in to-keeper and collect them from from-keeper.")
    Term.(const run $ Masc_cli_workspace.base_path $ keeper)
