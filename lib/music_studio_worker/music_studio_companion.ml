module Pages = Music_studio_pages
module Reply = Music_studio_reply

open Result.Syntax

type t = {
  connect : unit -> (Line_program.t, string) result;  (* The one that runs, or a new one. *)
  close : unit -> unit;
}

let create ~find ~start =
  let running = ref None in
  let close () =
    Option.iter (fun (_, program) -> program.Line_program.stop ()) !running;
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

let answer (program : Line_program.t) =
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

let in_package folder =
  Line_program.with_node ~built_without:"Music Studio"
    (Filename.concat (Filename.concat folder "studio") "studio-action.mjs")

let start ~sw env ~songs ~max_reply_bytes place =
  let sizes = Yojson.Safe.to_string (`Assoc [
      "rows_per_page", `Int Pages.rows_per_page; "notes_per_page", `Int Pages.notes_per_page;
      "name_characters", `Int Music_studio_request.longest_name; "max_reply_bytes", `Int max_reply_bytes ]) in
  Line_program.start ~sw env ~longest_line:max_reply_bytes
    [ place.Line_program.node; place.program; songs; sizes ]
