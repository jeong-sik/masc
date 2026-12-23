module Image = Masc.Document_renderer_image

let failed_exit = 1
let docker_command = "docker"

let run () =
  match Image.setup ~docker:docker_command () with
  | Ok outcome ->
    Printf.printf
      "masc document-renderer-setup: %s %s (digest %s)\n%!"
      Image.image_name
      (Masc.Carried_image_build.outcome_to_string outcome)
      (String.sub Image.image_digest 0 12);
    0
  | Error err ->
    prerr_endline ("masc document-renderer-setup: " ^ Image.setup_error_to_string err);
    failed_exit
;;
