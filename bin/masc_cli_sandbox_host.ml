(* See the interface. *)

open Cmdliner

let catalog_cmd =
  let module Readiness = Masc.Sandbox_readiness in
  let backend =
    let choices = List.map (fun backend -> Readiness.backend_id backend, backend) Readiness.all in
    Arg.(value & opt (some (enum choices)) None
      & info ["backend"] ~docv:"BACKEND" ~doc:"Inspect only this sandbox backend.")
  in
  let inspect backend =
    print_endline (Yojson.Safe.to_string (Readiness.inspect ~run:Readiness.system_runner ~backend));
    0 in
  Cmd.v (Cmd.info "sandbox-catalog" ~doc:"Inspect this computer's sandbox choices and prerequisites without changing settings.")
    Term.(const inspect $ backend)

(* Internal elevation endpoint: no workspace, login, or model initialization. *)
let install_apple_verified_cmd =
  let run argv = match argv with
    | [] -> Error ()
    | executable :: _ ->
      try
        let channel = Unix.open_process_args_in executable (Array.of_list argv) in
        let status = ref None in
        let output = Fun.protect
          ~finally:(fun () -> status := Some (Unix.close_process_in channel))
          (fun () -> In_channel.input_all channel) in
        (match !status with
         | Some (Unix.WEXITED 0) -> Ok output
         | Some (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | None -> Error ())
      with Unix.Unix_error _ | Sys_error _ -> Error () in
  let execute source sha256 size =
    match Masc.Apple_container_install.install_privileged ~run ~source ~sha256 ~size with
    | Ok () -> print_endline "Package installed. Sandbox service and guest execution still require verification."; Cmd.Exit.ok
    | Error error -> prerr_endline (Masc.Apple_container_install.error_message error); Cmd.Exit.some_error in
  let source = Arg.(required & opt (some string) None & info ["source"]) in
  let sha256 = Arg.(required & opt (some string) None & info ["sha256"]) in
  let size = Arg.(required & opt (some int) None & info ["size"]) in
  Cmd.v (Cmd.info "sandbox-install-apple-verified"
    ~doc:"Internal root-only installer for an explicitly selected Apple Container package.")
    Term.(const execute $ source $ sha256 $ size)

let install_docker_verified_cmd =
  let source = Arg.(required & opt (some string) None & info ["source"] ~docv:"PATH") in
  let sha256 = Arg.(required & opt (some string) None & info ["sha256"] ~docv:"SHA256") in
  let size = Arg.(required & opt (some int) None & info ["size"] ~docv:"BYTES") in
  let run source sha256 size =
    match Masc.Docker_desktop_install.install_privileged ~run:Masc.Prerequisite_terminal_runner.capture ~source ~sha256 ~size with
    | Ok completion ->
      print_endline (Yojson.Safe.to_string (Masc.Docker_desktop_install.completion_to_json completion)); 0
    | Error error -> prerr_endline (Masc.Docker_desktop_install.error_message error); 1 in
  Cmd.v (Cmd.info "sandbox-install-docker-verified" ~doc:"Internal privileged installation of the selected verified Docker package.")
    Term.(const run $ source $ sha256 $ size)
