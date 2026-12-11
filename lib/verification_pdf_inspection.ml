type page =
  { number : int
  ; width_points : float
  ; height_points : float
  ; text : string
  ; png : string
  }

type t =
  { source_bytes : int
  ; source_sha256 : string
  ; pages : page list
  ; diagnostics : string list
  }

type error =
  | Dependency_unavailable of string list
  | Command_failed of { program : string; status : Unix.process_status; detail : string }
  | Invalid_output of string
  | Image_policy_rejected of { page : int; bytes : int; limit : int }
  | Poppler_budget_spent of { program : string; budget_sec : float }
  | Too_many_pages of { pages : int; limit : int }
  | Rendered_bytes_exceeded of { pages : int; bytes : int; limit : int }
  | Payload_budget_exceeded of { bytes : int; limit : int }
  | Storage_failed of string

let error_to_string = function
  | Dependency_unavailable programs ->
    "pdf_dependency_unavailable: open PDF tools in masc setup, or run masc prerequisite-actions pdf-tools; missing "
    ^ String.concat ", " programs
  | Command_failed {program;status;detail} ->
    let status = match status with
      | Unix.WEXITED code -> Printf.sprintf "exit=%d" code
      | Unix.WSIGNALED signal -> Printf.sprintf "signal=%d" signal
      | Unix.WSTOPPED signal -> Printf.sprintf "stopped=%d" signal in
    Printf.sprintf "pdf_inspection_failed: %s %s: %s" program status detail
  | Invalid_output detail -> "pdf_inspection_invalid_output: " ^ detail
  | Image_policy_rejected {page;bytes;limit} ->
    Printf.sprintf "PDF page %d image has %d bytes, exceeding configured image limit %d" page bytes limit
  | Poppler_budget_spent {program;budget_sec} ->
    Printf.sprintf
      "pdf_inspection_budget_spent: %s did not finish within the %.0fs this inspection gets for every Poppler call together"
      program budget_sec
  | Too_many_pages {pages;limit} ->
    Printf.sprintf
      "pdf_page_budget_exceeded: %d pages, over the %d this verifier renders"
      pages limit
  | Rendered_bytes_exceeded {pages;bytes;limit} ->
    Printf.sprintf
      "pdf_render_budget_exceeded: %d pages rendered to %d bytes, over the %d one \
       response carries"
      pages bytes limit
  | Payload_budget_exceeded { bytes; limit } ->
    Printf.sprintf "pdf_payload_budget_exceeded: %d bytes exceed %d" bytes limit
  | Storage_failed detail -> "pdf_inspection_storage_failed: " ^ detail

open Result.Syntax

let read_owned root path =
  match Fs_compat.load_owned_regular_file ~ownership_root:root path with
  | Ok (Some bytes) -> Ok bytes
  | Ok None -> Error (Invalid_output ("missing " ^ Filename.basename path))
  | Error error -> Error (Storage_failed (Fs_compat.owned_regular_file_read_error_to_string error))

let read_bounded_owned root path ~max_bytes =
  match Fs_compat.load_owned_regular_file_prefix ~ownership_root:root ~max_bytes path with
  | Ok (Some prefix) when prefix.truncated ->
    Error (Payload_budget_exceeded { bytes = prefix.file_size; limit = max_bytes })
  | Ok (Some prefix) -> Ok prefix.content
  | Ok None -> Error (Invalid_output ("missing " ^ Filename.basename path))
  | Error error -> Error (Storage_failed (Fs_compat.owned_regular_file_read_error_to_string error))

let page_geometry node key =
  match Option.bind (Markup_document.attribute key node) float_of_string_opt with
  | Some value when Float.is_finite value && value > 0. -> Ok value
  | None | Some _ -> Error (Invalid_output ("invalid PDF page " ^ key))

let parsed_pages xml =
  let* tree = Markup_document.parse_xml xml |> Result.map_error (fun e -> Invalid_output e) in
  match Markup_document.elements_named "page" tree with
  | [] -> Error (Invalid_output "Poppler returned no document pages")
  | pages ->
    List.fold_left (fun acc node ->
      let* pages = acc in
      let* width_points = page_geometry node "width" in
      let* height_points = page_geometry node "height" in
      let text = Markup_document.elements_named "line" [node]
        |> List.map (fun line -> Markup_document.elements_named "word" [line]
          |> List.map Markup_document.text_content |> String.concat " ")
        |> String.concat "\n" in
      Ok ((width_points,height_points,text) :: pages)) (Ok []) pages
    |> Result.map List.rev

(* Wall clock for every Poppler call of one inspection together. A page of a
   well-formed document renders in well under a second; this is the ceiling for
   the whole document, so a review that hits it fails instead of holding its
   slot. *)
let poppler_budget_sec = 60.0

(* Every page can sit under [max_image_bytes] and the document still be too
   large: the render loop holds each PNG and the result base64-encodes all of
   them into one response. Both the count and the total are capped, because
   either one alone lets the other run away. *)
let max_source_bytes = 64 * 1024 * 1024
let max_extracted_bytes = 2 * 1024 * 1024
let max_page_pixels = 2048
let max_pages = 64
let max_total_image_bytes = 24 * 1024 * 1024

(* One Poppler call under a shared wall clock. Shared by [inspect] and
   [extract_text]; [budget_sec] is only what the budget error reports. *)
let make_runner ~deadline ~budget_sec ~root ~diagnostics =
  fun program arguments ->
    let remaining = Monotonic_deadline.remaining_seconds deadline in
    if remaining <= 0.0 then
      Error (Poppler_budget_spent {program;budget_sec})
    else
    let status, _stdout, stderr = Process_eio.run_argv_with_status_split
        ~timeout_sec:remaining
        ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
        ~cwd:root (program :: arguments) in
    let detail = String.trim stderr in
    match Process_eio.exit_reason_of_status status with
    | Process_eio.Completed 0 ->
      if detail <> "" then diagnostics := (program ^ ": " ^ detail) :: !diagnostics;
      Ok ()
    | Process_eio.Timed_out ->
      Error (Poppler_budget_spent {program;budget_sec})
    | Process_eio.Completed _ | Process_eio.Signaled _ | Process_eio.Stopped _ ->
      Error (Command_failed {program;status;detail})

(* The owned private directory holding one immutable copy of the PDF. It is
   removed when the switch releases, whether [f] answers, fails or is
   cancelled.

   Reading a PDF is a pure library call and callers such as
   [Keeper_media_reading.extract_pdf] reach it from a plain test or from a
   command-line path with no Eio context. [Eio.Switch.run] performs
   [Cancel.Get_context] on entry, so an unconditional switch killed those
   callers with [Effect.Unhandled(Get_context)] before the tool ever ran
   (test_doc_rendition_http_reader keeper_reader 0). Branch on the context the
   same way [Eio_guard.with_named_switch] does: a real switch only when one
   exists, and a plain call otherwise, with the cleanup run by hand. *)
let with_source ~base_path ~bytes f =
  let* () = if String.length bytes > max_source_bytes then
    Error (Payload_budget_exceeded { bytes = String.length bytes; limit = max_source_bytes })
    else Ok () in
  let missing = Pdf_runtime_dependencies.missing () in
  if missing <> [] then Error (Dependency_unavailable missing)
  else
    let body ~on_release =
      let root = Filename.concat (Keeper_execute_output_files.capture_directory ~base_path)
          ("pdf-" ^ Random_id.uuid_v7 ()) in
      try
        Fs_compat.mkdir_p root;
        Unix.chmod root 0o700;
        on_release root;
        let source = Filename.concat root "source.pdf" in
        Auth.save_private_text_file source bytes;
        Unix.chmod source 0o400;
        f ~root ~source
      with
      | Sys_error detail -> Error (Storage_failed detail)
      | Unix.Unix_error (code,operation,_) ->
        Error (Storage_failed (operation ^ ": " ^ Unix.error_message code))
    in
    match Eio_guard.execution_context () with
    | Eio_guard.Eio_fiber ->
      Eio.Switch.run @@ fun sw ->
      body ~on_release:(fun root ->
        Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree root))
    | Eio_guard.Non_eio ->
      (* No switch here, so [Fun.protect] carries the guarantee the comment
         above promises: the directory goes away when [body] answers, fails or
         raises something [body] does not catch. A plain call after [body]
         would leak the 0700 directory and its 0400 copy of the PDF whenever an
         uncaught exception (for example an [Effect.Unhandled] out of the child
         process runner) escaped. [created] is [None] when [body] failed before
         the directory existed, so [Option.iter] is safe there. *)
      let created = ref None in
      Fun.protect
        ~finally:(fun () -> Option.iter Fs_compat.remove_tree !created)
        (fun () -> body ~on_release:(fun root -> created := Some root))

let inspect_with_budget ~poppler_budget_sec ?(max_pages = max_pages) ?(max_total_image_bytes = max_total_image_bytes)
      ?(max_extracted_bytes = max_extracted_bytes)
      ~base_path ~max_image_bytes ~bytes () =
  with_source ~base_path ~bytes @@ fun ~root ~source ->
  let diagnostics = ref [] in
  (* One budget for the whole inspection, not one per call. A corrupt or
     adversarial document can hang either Poppler tool, and the page count
     comes from the document, so a per-call budget multiplied by the pages
     would bound nothing. A completion review holds one of the four global
     review slots while this runs, so an unbounded child starves the other
     three. *)
  let deadline = Monotonic_deadline.after ~seconds:poppler_budget_sec in
  let run = make_runner ~deadline ~budget_sec:poppler_budget_sec ~root ~diagnostics in
  let xml_path = Filename.concat root "pages.xhtml" in
  let* () = run "pdftotext" ["-bbox-layout";"-enc";"UTF-8";source;xml_path] in
  let* xml = read_bounded_owned root xml_path ~max_bytes:max_extracted_bytes in
  let* descriptions = parsed_pages xml in
  let page_count = List.length descriptions in
  let* () =
    if page_count > max_pages
    then Error (Too_many_pages {pages=page_count;limit=max_pages})
    else Ok () in
  let rec render number total acc = function
    | [] -> Ok (List.rev acc)
    | (width_points,height_points,text) :: rest ->
      let prefix = Filename.concat root (Printf.sprintf "page-%d" number) in
      (* Explicit single-page output gives the page its declared index,
         avoiding filename/count guesses and preserving all PDF pages. *)
      let* () = run "pdftoppm"
        ["-png";"-scale-to";string_of_int max_page_pixels;"-singlefile";"-f";string_of_int number;"-l";string_of_int number;source;prefix] in
      let* png = read_owned root (prefix ^ ".png") in
      let size = String.length png in
      let* () = if size > max_image_bytes then
          Error (Image_policy_rejected {page=number;bytes=size;limit=max_image_bytes})
        else match Keeper_vision_tool.sniff_image_media_type png with
          | Ok "image/png" -> Ok ()
          | Ok _ | Error _ -> Error (Invalid_output "Poppler page rendering is not a PNG") in
      let total = total + size in
      let* () =
        if total > max_total_image_bytes
        then Error (Rendered_bytes_exceeded
                      {pages=page_count;bytes=total;limit=max_total_image_bytes})
        else Ok () in
      render (number + 1) total ({number;width_points;height_points;text;png} :: acc) rest in
  let* pages = render 1 0 [] descriptions in
  let* retained = read_owned root source in
  if not (String.equal retained bytes) then Error (Invalid_output "captured PDF changed during inspection")
  else Ok {source_bytes=String.length bytes;source_sha256=Agent_core_sha256.(digest_string bytes |> to_hex);
           pages;diagnostics=List.rev !diagnostics}

(* The text half of [inspect] with no rendering, no image policy and no review
   slot. Each extraction owns its subprocess deadline; time spent reading a
   different attachment cannot prevent this document from being opened. *)
let extract_text_with_budget ?(max_pages = max_pages) ?(max_extracted_bytes = max_extracted_bytes)
    ~budget_sec ~base_path ~bytes () =
  with_source ~base_path ~bytes @@ fun ~root ~source ->
  let diagnostics = ref [] in
  let deadline = Monotonic_deadline.after ~seconds:budget_sec in
  let run = make_runner ~deadline ~budget_sec ~root ~diagnostics in
  let xml_path = Filename.concat root "pages.xhtml" in
  let* () = run "pdftotext" ["-bbox-layout";"-enc";"UTF-8";source;xml_path] in
  let* xml = read_bounded_owned root xml_path ~max_bytes:max_extracted_bytes in
  let* descriptions = parsed_pages xml in
  let page_count = List.length descriptions in
  if page_count > max_pages
  then Error (Too_many_pages {pages=page_count;limit=max_pages})
  else Ok (List.map (fun (_, _, text) -> text) descriptions)

let extract_text ?max_pages ?max_extracted_bytes ~base_path ~bytes () =
  extract_text_with_budget ?max_pages ?max_extracted_bytes
    ~budget_sec:poppler_budget_sec ~base_path ~bytes ()

let inspect ?max_pages ?max_total_image_bytes ?max_extracted_bytes
    ~base_path ~max_image_bytes ~bytes () =
  inspect_with_budget ~poppler_budget_sec ?max_pages ?max_total_image_bytes
    ?max_extracted_bytes ~base_path ~max_image_bytes ~bytes ()

module For_testing = struct
  let inspect_with_budget ~budget_sec ~base_path ~max_image_bytes ~bytes () =
    inspect_with_budget ~poppler_budget_sec:budget_sec ~base_path ~max_image_bytes ~bytes ()

  let extract_text_with_budget ~budget_sec ~base_path ~bytes () =
    extract_text_with_budget ~budget_sec ~base_path ~bytes ()
end
