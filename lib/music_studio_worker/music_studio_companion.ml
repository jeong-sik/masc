module Pages = Music_studio_pages
module Reply = Music_studio_reply

let ( let* ) = Result.bind

type program = {
  send : string -> (unit, string) result;
  next_line : unit -> (string, string) result;
  stop : unit -> unit;
}

type t = {
  connect : unit -> (program, string) result;  (* The one that runs, or a new one. *)
  close : unit -> unit;
}

let create ~find ~start =
  let running = ref None in
  let close () =
    Option.iter (fun (_, program) -> program.stop ()) !running;
    running := None in
  let connect () =
    let* place = find () in
    match !running with
    | Some (where, program) when where = place -> Ok program
    | Some _ | None ->
      close ();
      let* program = start place in
      running := Some (place, program);
      Ok program in
  { connect; close }

let stop companion = companion.close ()

let text = function
  | Some (`String text) -> Ok text
  | Some _ | None -> Error "an answer without its words"

let why result =
  let* code = text (Pages.field "code" result) in
  let* message = text (Pages.field "message" result) in
  Ok { Reply.code = Reply.code_of_text code; message }

let json line = match Yojson.Safe.from_string line with
  | value -> Ok value
  | exception Yojson.Json_error why -> Error why

let answer program =
  let row () = Result.bind (program.next_line ()) json in
  let* head = row () in
  match head with
  | `Assoc fields ->
    let* status = text (List.assoc_opt "status" fields) in
    let* result = Pages.of_json ~row (Option.value (List.assoc_opt "result" fields) ~default:`Null) in
    (match status with
     | "confirmed" -> Ok (Reply.Did result)
     | "failed_before_effect" -> Result.map (fun why -> Reply.Did_not why) (why result)
     | "outcome_unknown" -> Result.map (fun why -> Reply.Unsure why) (why result)
     | _ -> Error "an answer of an unknown kind")
  | _ -> Error "an answer that is not an object"

let unavailable = { Reply.code = Unavailable; message = "Music Studio companion unavailable" }

let ask companion question =
  match companion.connect () with
  | Error problem ->
    prerr_endline ("Music Studio cannot start its companion: " ^ problem);
    Reply.Did_not unavailable
  | Ok program ->
    let sent = program.send (Yojson.Safe.to_string (`Assoc question)) in
    (match Result.bind sent (fun () -> answer program) with
     | Ok heard -> heard
     | Error problem ->
       (* What it still sends would be taken for the next answer. *)
       stop companion;
       prerr_endline ("Music Studio lost its companion: " ^ problem);
       Reply.No_word unavailable)

type place = { node : string; program : string }

let in_package folder =
  let program = Filename.concat (Filename.concat folder "studio") "studio-action.mjs" in
  let is_there = try Sys.is_regular_file program with Sys_error _ -> false in
  match Executable_path.absolute_on_path "node" with
  | _ when not is_there -> Error (program ^ " is missing: this masc was built without Music Studio")
  | None -> Error "node is not on PATH"
  | Some node -> Ok { node; program }

let seconds_to_end = 3.

let caught act = match act () with
  | value -> Ok value
  | exception (Eio.Io _ as problem) -> Error (Printexc.to_string problem)
  | exception End_of_file -> Error "it ended"
  (* How Eio says that the system cannot run the file. *)
  | exception Failure why -> Error why
  | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "it sent a line that is too long"

let start ~sw env ~songs ~max_reply_bytes place =
  let manager = Eio.Stdenv.process_mgr env in
  let sizes = Yojson.Safe.to_string (`Assoc [
      "rows_per_page", `Int Pages.rows_per_page; "notes_per_page", `Int Pages.notes_per_page;
      "name_characters", `Int Music_studio_request.longest_name; "max_reply_bytes", `Int max_reply_bytes ]) in
  let its_input, questions = Eio.Process.pipe ~sw manager in
  let answers, its_output = Eio.Process.pipe ~sw manager in
  let ours () = Eio.Resource.close questions; Eio.Resource.close answers in
  let started = caught (fun () ->
      Eio.Process.spawn ~sw manager ~stdin:its_input ~stdout:its_output
        [ place.node; place.program; songs; sizes ]) in
  Eio.Resource.close its_input;
  Eio.Resource.close its_output;
  match started with
  | Error problem -> ours (); Error problem
  | Ok child ->
    let lines = Eio.Buf_read.of_flow ~max_size:max_reply_bytes answers in
    Ok {
      send = (fun line -> caught (fun () -> Eio.Flow.copy_string (line ^ "\n") questions));
      next_line = (fun () -> caught (fun () ->
          let line = Eio.Buf_read.take_while (fun letter -> letter <> '\n') lines in
          Eio.Buf_read.char '\n' lines;
          line));
      stop = (fun () ->
          ours ();
          match Eio.Time.with_timeout (Eio.Stdenv.clock env) seconds_to_end
                  (fun () -> Ok (Eio.Process.await child)) with
          | Ok (_ : Eio.Process.exit_status) -> ()
          | Error `Timeout ->
            Eio.Process.signal child Sys.sigkill;
            ignore (Eio.Process.await child : Eio.Process.exit_status)) }
