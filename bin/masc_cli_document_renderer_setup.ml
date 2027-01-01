module Image = Masc.Document_renderer_image

let failed_exit = 1

(* The settings of the workspace this command runs in. Without one, nothing is
   set and the values this build ships apply. A folder named with [--base-path]
   that is no workspace is refused: its settings were asked for, and the image
   would go to an engine its server may not use. *)
let apply_settings requested =
  let observation = Workspace_root.observe ~flag:requested () in
  match Workspace_root.resolve observation with
  | Ok workspace when observation.Workspace_root.is_workspace workspace.Workspace_root.root ->
    Workspace_root.adopt workspace;
    (match Keeper_runtime_config.load_and_apply ~base_path:workspace.Workspace_root.root with
     | Ok (_ : int) -> Ok ()
     | Error failure -> Error (Keeper_runtime_config.load_failure_to_string failure))
  | Ok workspace ->
    Error
      (Printf.sprintf
         "%s is not a workspace: it holds no .masc/config. Check the path, or leave out \
          --base-path to use the workspace of the current folder or the recorded one."
         workspace.Workspace_root.root)
  | Error (Workspace_root.No_workspace _) -> Ok ()
  | Error (Workspace_root.Not_created _ | Workspace_root.Unanchored _ as error) ->
    Error (Workspace_root.error_message error)
;;

let run requested =
  let outcome =
    Result.bind (apply_settings requested) Image.configured_runtime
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
