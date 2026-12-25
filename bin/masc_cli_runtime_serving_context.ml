(* See the interface. *)

open Cmdliner

let cmd =
  let spec = Arg.(required & opt (some string) None & info ["spec"] ~doc:"Private connection JSON with credential references.") in
  let model = Arg.(required & opt (some string) None & info ["model"] ~doc:"Exact selected model ID.") in
  let load = Arg.(value & flag & info ["load"] ~doc:"Preload only the selected Ollama model before observing its running context.") in
  let run path model load =
    let module Discovery = Runtime_model_discovery in
    let fail error = prerr_endline (Discovery.error_message error); 1 in
    match Runtime_model_catalog_boot.select_standalone () with
    | Error message -> prerr_endline message; 1
    | Ok _ ->
      let connection =
        try Discovery.connection_of_json (Yojson.Safe.from_file path)
        with Sys_error _ | Yojson.Json_error _ -> Error Discovery.Invalid_connection
      in
      match connection with
      | Error error -> fail error
      | Ok connection ->
        Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
          match Runtime_serving_context.observe ~sw ~net:(Eio.Stdenv.net env) connection ~model ~load with
          | Ok observed -> print_endline (Yojson.Safe.to_string observed); 0
          | Error error -> fail error))
  in
  Cmd.v (Cmd.info "runtime-serving-context" ~doc:"Observe a selected Ollama or llama.cpp serving window with its protected credential.")
    Term.(const run $ spec $ model $ load)
