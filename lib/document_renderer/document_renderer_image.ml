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
    ; { path = "hwpx_look.py"; contents = Document_renderer_image_source.hwpx_look_py }
    ; { path = "page_blocks.py"; contents = Document_renderer_image_source.page_blocks_py }
    ; { path = "page_browser.py"; contents = Document_renderer_image_source.page_browser_py }
    ; { path = "page_color.py"; contents = Document_renderer_image_source.page_color_py }
    ; { path = "page_export.py"; contents = Document_renderer_image_source.page_export_py }
    ; { path = "page_letters.py"; contents = Document_renderer_image_source.page_letters_py }
    ; { path = "page_look.py"; contents = Document_renderer_image_source.page_look_py }
    ; { path = "sheet_formula.py"; contents = Document_renderer_image_source.sheet_formula_py }
    ; { path = "slide_plan.py"; contents = Document_renderer_image_source.slide_plan_py }
    ; { path = "slide_reference.py"; contents = Document_renderer_image_source.slide_reference_py }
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

let command = function
  | Lane_addon_types.Docker -> "docker"
  | Lane_addon_types.Apple_container -> "container"
;;

let configured_runtime () =
  Document_renderer_setting.runtime ()
  |> Result.map (function
    | Document_renderer_setting.Docker -> Lane_addon_types.Docker
    | Document_renderer_setting.Apple_container -> Lane_addon_types.Apple_container)
;;

let installed ~run runtime =
  let open Result.Syntax in
  let* raw = run (Lane_addon_engine.image_arguments runtime image_name) in
  let* image = Lane_addon_engine.image_of_inspect runtime raw in
  let* raw_labels =
    run (Lane_addon_engine.image_label_arguments image ~requested:image_name)
  in
  let* label = Lane_addon_engine.image_label_of_inspect image ~name:image_label raw_labels in
  if Option.equal String.equal label (Some image_digest)
  then Ok image
  else Error (Printf.sprintf "%s was not built from this binary's inputs" image_name)
;;

let run_command command args =
  match
    With_process.with_process_args_in
      command
      (Array.of_list (command :: args))
      In_channel.input_all
  with
  | raw, Unix.WEXITED 0 -> Ok raw
  | _, ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status) ->
    Error (Process_exit_text.of_status status)
  | exception ((Unix.Unix_error _ | Sys_error _) as exn) -> Error (Local_io_failure.detail exn)
;;

let write_context context files =
  List.iter
    (fun { path; contents } ->
       Out_channel.with_open_bin
         (Filename.concat context path)
         (fun ch -> Out_channel.output_string ch contents))
    files
;;

(* Apple Container builds in a VM of its own. Given no nameserver that VM asks
   the gateway of its network, which does not answer on every Mac, and then the
   recipe can download nothing. It gets the one the workspace's other guests
   boot with; Apple replaces a builder VM that was made with another. *)
let nameserver_arguments ~nameserver = function
  | Lane_addon_types.Docker -> Ok []
  | Lane_addon_types.Apple_container ->
    Result.map (fun address -> [ "--dns"; Ipaddr.to_string address ]) (nameserver ())
;;

let setup
      ?command:engine_command
      ?(nameserver = Env_config_sandbox.Runtime.microvm_dns)
      ~runtime
      ()
  =
  let engine_command = Option.value engine_command ~default:(command runtime) in
  let run = run_command engine_command in
  match installed ~run runtime with
  | Ok _ -> Ok Already_built
  | Error _ ->
    let not_built reason = Error (Image_not_built { image = image_name; reason }) in
    (match Runtime_process_folder.create ~purpose:"doc-renderer-image" with
     | exception Sys_error reason -> not_built reason
     | context ->
       let built =
         match write_context context image_inputs with
         | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
           Error (Local_io_failure.detail exn)
         | () ->
           Result.bind (nameserver_arguments ~nameserver runtime) (fun dns ->
             (* Not [--quiet]: Apple Container up to 1.8.0 then waits for ever at
                the first line a step prints (apple/container#2387). The
                progress goes to the terminal of who asked for the image. *)
             run
               ([ "build" ]
                @ dns
                @ [ "--label"
                  ; image_label ^ "=" ^ image_digest
                  ; "--tag"
                  ; image_name
                  ; context
                  ])
             |> Result.map_error (fun detail -> engine_command ^ " build " ^ detail))
       in
       (match Fs_compat.remove_tree context with
        | () -> ()
        | exception (Unix.Unix_error _ | Sys_error _) -> ());
       (match built with
        | Ok _ -> Ok Built
        | Error reason -> not_built reason))
;;
