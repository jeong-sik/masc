(* See the interface. *)

open Cmdliner

let run () =
  match Masc.Build_identity.embedded_commit with
  | Some commit ->
      print_endline commit;
      0
  | None ->
      prerr_endline "build commit is not embedded";
      1

let cmd =
  let doc = "Print the Git commit embedded in this server binary at build time." in
  Cmd.v (Cmd.info "build-commit" ~doc) Term.(const run $ const ())
