module Image = Masc.Document_renderer_image

let failed_exit = 1
let docker_command = "docker"

let run () =
  match Image.setup ~docker:docker_command () with
  | Ok outcome ->
    Printf.printf
      "masc document-renderer-setup: %s %s (digest %s)\n%!"
      Image.image_name
      (Image.setup_outcome_to_string outcome)
      (String.sub Image.image_digest 0 12);
    0
  | Error err ->
    prerr_endline ("masc document-renderer-setup: " ^ Image.setup_error_to_string err);
    failed_exit
;;

open Cmdliner

let cmd =
  Cmd.v
    (Cmd.info
       "document-renderer-setup"
       ~doc:"Build the isolated Docker image that renders and exports documents."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "Builds masc-document-renderer:latest with LibreOffice, Poppler, pandoc, \
              Chromium, CJK fonts, and rhwp from this binary's carried image inputs and stamps \
              their SHA-256 digest label. Skips rebuilding when the local image already \
              holds the matching label."
         ])
    Term.(const (fun () -> run ()) $ const ())
