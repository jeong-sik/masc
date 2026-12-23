type outcome =
  | Built
  | Already_built

let outcome_to_string = function
  | Built -> "built"
  | Already_built -> "already built"

(* [docker image inspect] prints the labels as a JSON object, or null for an
   image without labels. Anything but this label with [digest] means build:
   an absent image, an engine that does not answer, another label. The
   build that follows reports what is wrong. *)
let holds_label ~docker ~image ~label digest =
  match
    With_process.with_process_args_in docker
      [| docker; "image"; "inspect"; "--format"; "{{json .Config.Labels}}"; image |]
      In_channel.input_all
  with
  | raw, Unix.WEXITED 0 ->
    (match Lane_addon_engine.image_label_of_inspect ~name:label raw with
     | Ok (Some value) -> String.equal value digest
     | Ok None | Error _ -> false)
  | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> false
  | exception (Unix.Unix_error _ | Sys_error _) -> false

let write_context context files =
  List.iter (fun (path, contents) ->
      Out_channel.with_open_bin (Filename.concat context path)
        (fun channel -> Out_channel.output_string channel contents))
    files

(* The context holds the image inputs and nothing else, laid out as the
   Dockerfile reads them, so the label names everything the image is built
   from. [--quiet] leaves the terminal to docker's errors. *)
let build ~docker ~context_prefix ~image ~label ~digest ~files =
  if holds_label ~docker ~image ~label digest then Ok Already_built
  else
    match Filename.temp_dir context_prefix "" with
    | exception Sys_error reason -> Error reason
    | context ->
      let result =
        match
          write_context context files;
          With_process.with_process_args_in docker
            [| docker; "build"; "--quiet"; "--label"; label ^ "=" ^ digest; "--tag"; image; context |]
            In_channel.input_all
        with
        | _, Unix.WEXITED 0 -> Ok Built
        | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ as status) ->
          Error ("docker build " ^ Process_exit_text.of_status status)
        | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
          Error (Local_io_failure.detail exn)
      in
      (* The context is in the system's temporary directory and holds only
         carried files. One that cannot be removed is left to the system. *)
      (match Fs_compat.remove_tree context with
       | () -> ()
       | exception (Unix.Unix_error _ | Sys_error _) -> ());
      result
