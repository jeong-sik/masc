(* masc.trpg_table reads the logs that the Python worker wrote. Each case of
   fixtures/trpg_table/campaigns.jsonl is a campaign that its table played:
   every line of the log, and broken copies of the line with what Python made
   of them. A line is written back byte for byte. *)

module T = Trpg_table
module Json = Addon_records.Json

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)

let field value key = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let items = function `List items -> items | _ -> Alcotest.fail "not an array"
let text = function `String text -> text | _ -> Alcotest.fail "not a string"

(* A log of these lines, read as the worker reads it. *)
let read_line folder text =
  Out_channel.with_open_bin (Filename.concat folder "log.jsonl") (fun channel ->
      Out_channel.output_string channel (text ^ "\n"));
  match T.Log.read (T.Log.create ~state:folder []) with
  | Ok [ line ] -> Ok line
  | Ok ([] | _ :: _ :: _) -> Alcotest.fail "one line reads as one"
  | Error error -> Error (message error)

let written folder line =
  Sys.remove (Filename.concat folder "log.jsonl");
  ok "write" (T.Log.append (T.Log.create ~state:folder []) line);
  In_channel.with_open_bin (Filename.concat folder "log.jsonl") In_channel.input_all

(* A line that Python refused may be one that only the table refuses. *)
let broken folder what broken =
  match field broken "table" with
  | `Null -> ()
  | _ ->
    match read_line folder (text (field broken "line")) with
    | Ok _ -> ()
    | Error why -> Alcotest.failf "%s, broken: %s: Python took it (%s)" what (text (field broken "what")) why

let campaign folder number case =
  List.iteri (fun at step ->
      let what = Printf.sprintf "campaign %d line %d" number (at + 1) in
      let line = text (field step "line") in
      let read = match read_line folder line with Ok read -> read | Error why -> Alcotest.failf "%s: %s" what why in
      Alcotest.(check string) (what ^ " is written back") (line ^ "\n") (written folder read);
      List.iter (broken folder what) (items (field step "broken"))) (items (field case "steps"))

let with_folder test =
  let folder = Filename.temp_dir "trpg-table" "" in
  Fun.protect ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat folder name)) (Sys.readdir folder);
      Sys.rmdir folder) (fun () -> test folder)

let python_logs () =
  let cases = In_channel.with_open_bin "fixtures/trpg_table/campaigns.jsonl" In_channel.input_lines in
  with_folder (fun folder ->
      List.iteri (fun number case ->
          match Json.of_string case with
          | Error why -> Alcotest.failf "case %d: %s" number why
          | Ok case ->
            match field case "steps" with
            | `Null -> ()  (* Lines of the designs' log. *)
            | _ -> campaign folder number case) cases)

let () = Alcotest.run "trpg_table_log" [
    "log", [ Alcotest.test_case "Python's lines read back as they were written" `Quick python_logs ];
  ]
