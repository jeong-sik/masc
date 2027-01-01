module Image = Masc.Document_renderer_image

let failed_exit = 1

let run requested =
  let outcome =
    Result.bind (Masc_cli_workspace.apply_settings requested) Image.configured_runtime
    |> Fun.flip Result.bind (fun runtime ->
      Image.setup ~runtime ()
      |> Result.map (fun outcome -> runtime, outcome)
      |> Result.map_error Image.setup_error_to_string)
  in
  match outcome with
  | Ok (runtime, outcome) ->
    Printf.printf
      "masc document-renderer-setup: %s %s for %s (digest %s)\n%!"
      Image.image_name
      (Image.setup_outcome_to_string outcome)
      (Image.command runtime)
      (String.sub Image.image_digest 0 12);
    0
  | Error detail ->
    prerr_endline ("masc document-renderer-setup: " ^ detail);
    failed_exit
;;

open Cmdliner

let cmd =
  Cmd.v
    (Cmd.info
       "document-renderer-setup"
       ~doc:"Build the isolated container image that renders and exports documents."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "Builds masc-document-renderer:latest with LibreOffice, Poppler, pandoc, \
              Chromium, CJK fonts, and rhwp from this binary's carried image inputs and stamps \
              their SHA-256 digest label. Skips rebuilding when the local image already \
              holds the matching label."
         ; `P
             "The image goes to the engine that document_renderer_runtime under [sandbox] in \
              the workspace's runtime.toml names: docker or apple_container. Run this again \
              after changing it."
         ])
    Term.(const run $ Masc_cli_workspace.requested_base_path)
;;
