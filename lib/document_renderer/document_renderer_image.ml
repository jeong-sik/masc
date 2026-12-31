type file =
  { path : string
  ; contents : string
  }

let image_name = "masc-document-renderer:latest"
let image_label = "org.masc.document-renderer.inputs"
let contract_revision = "2"

let by_path a b = String.compare a.path b.path

let image_inputs =
  List.sort
    by_path
    [ { path = "Dockerfile"; contents = Document_renderer_image_source.dockerfile }
    ; { path = "artifact-masc-charts.ts"
      ; contents = Document_renderer_image_source.artifact_masc_charts_ts
      }
    ; { path = "hwpx_inline.py"; contents = Document_renderer_image_source.hwpx_inline_py }
    ; { path = "page_blocks.py"; contents = Document_renderer_image_source.page_blocks_py }
    ; { path = "page_browser.py"; contents = Document_renderer_image_source.page_browser_py }
    ; { path = "page_export.py"; contents = Document_renderer_image_source.page_export_py }
    ; { path = "page_look.py"; contents = Document_renderer_image_source.page_look_py }
    ; { path = "sheet_formula.py"; contents = Document_renderer_image_source.sheet_formula_py }
    ; { path = "word_reference.py"; contents = Document_renderer_image_source.word_reference_py }
    ; { path = "workbook.py"; contents = Document_renderer_image_source.workbook_py }
    ; { path = "workbook_kept.py"; contents = Document_renderer_image_source.workbook_kept_py }
    ; { path = "worker.py"; contents = Document_renderer_image_source.worker_py }
    ]
;;

let image_digest =
  let buf = Buffer.create 4096 in
  List.iter
    (fun { path; contents } ->
       Buffer.add_string buf path;
       Buffer.add_char buf '\000';
       Buffer.add_string buf (string_of_int (String.length contents));
       Buffer.add_char buf '\000';
       Buffer.add_string buf contents)
    image_inputs;
  Agent_core_sha256.hex (Buffer.contents buf)
;;

type setup_outcome =
  | Built
  | Already_built

type setup_error =
  | Image_not_built of
      { image : string
      ; reason : string
      }

let setup_outcome_to_string = function
  | Built -> "built"
  | Already_built -> "already built"
;;

let setup_error_to_string = function
  | Image_not_built { image; reason } ->
    Printf.sprintf "image %s was not built: %s" image reason
;;

let holds_label ~docker ~image digest =
  match
    With_process.with_process_args_in
      docker
      [| docker; "image"; "inspect"; "--format"; "{{json .Config.Labels}}"; image |]
      In_channel.input_all
  with
  | raw, Unix.WEXITED 0 ->
    (match Lane_addon_engine.image_label_of_inspect ~name:image_label raw with
     | Ok (Some value) -> String.equal value digest
     | Ok None | Error _ -> false)
  | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> false
  | exception (Unix.Unix_error _ | Sys_error _) -> false
;;

let write_context context files =
  List.iter
    (fun { path; contents } ->
       Out_channel.with_open_bin
         (Filename.concat context path)
         (fun ch -> Out_channel.output_string ch contents))
    files
;;

let setup ?(docker = "docker") () =
  if holds_label ~docker ~image:image_name image_digest
  then Ok Already_built
  else (
    match Runtime_process_folder.create ~purpose:"doc-renderer-image" with
    | exception Sys_error reason -> Error (Image_not_built { image = image_name; reason })
    | context ->
      let result =
        match
          write_context context image_inputs;
          With_process.with_process_args_in
            docker
            [| docker
             ; "build"
             ; "--quiet"
             ; "--label"
             ; image_label ^ "=" ^ image_digest
             ; "--tag"
             ; image_name
             ; context
            |]
            In_channel.input_all
        with
        | _, Unix.WEXITED 0 -> Ok Built
        | _, ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status) ->
          Error
            (Image_not_built
               { image = image_name; reason = "docker build " ^ Process_exit_text.of_status status })
        | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
          Error (Image_not_built { image = image_name; reason = Local_io_failure.detail exn })
      in
      (match Fs_compat.remove_tree context with
       | () -> ()
       | exception (Unix.Unix_error _ | Sys_error _) -> ());
      result)
;;
