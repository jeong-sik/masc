(* Standalone measurement only. The isolated model sees the Exact body,
   without HTTP credentials, corpus, target ids or evaluation labels. *)
open Test_keeper_memory_write_fixture
open Test_keeper_memory_write_question

let run ~part ~python ~adapter ~model ~cases ~output =
  let questions = Yojson.Safe.from_file cases |> Json.to_list in
  let original, separate = List.partition (fun case -> int_field "id" case <= 22) questions in
  let (inc, outc) as process =
    Unix.open_process_args python [|python; "-I"; "-B"; "-u"; adapter; model|] in
  Fun.protect ~finally:(fun () -> ignore (Unix.close_process process)) @@ fun () ->
  if input_line inc <> "ready" then failwith "the measurement model could not start";
  Out_channel.with_open_bin output @@ fun evidence ->
  let measure group reversed =
    with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events:_ ->
    let corpus =
      List.concat_map (fun row -> [string_field "foil" row; string_field "target" row]) group in
    List.iter (fun text -> remember text) (if reversed then List.rev corpus else corpus);
    let calls = ref [] in
    let evaluate _ body =
      output_string outc (Yojson.Safe.from_string body |> Yojson.Safe.to_string);
      output_char outc '\n';
      flush outc;
      let response = input_line inc |> Yojson.Safe.from_string in
      calls := `Assoc ["body", Yojson.Safe.from_string body; "response", response] :: !calls;
      match json_field "finish" response with
      | `String "stop" ->
        (match Yojson.Safe.from_string (string_field "raw" response) with
         | answer -> answer
         | exception Yojson.Json_error _ -> `Null)
      | _ -> `Null
    in
    (* For the reader-only comparison the measurement host supplies the
       legal empty plan once. Every evidence judgment still runs Qwen.
       The product arm receives no intervention. *)
    let empty_plan = ref false in
    let _server = serve (fun i body ->
      if !empty_plan then (
        empty_plan := false;
        ignore (string_field "query" (input body));
        plan [])
      else evaluate i body) in
    List.iter (fun row ->
      let id = int_field "id" row in
      let query = string_field "query" row in
      let args = ["query", `String query; "limit", `Int 10] in
      let lookup = search (`Assoc args) |> success in
      let full_text = query ^ " " ^ string_field "question" row in
      let verbose_query =
        search (`Assoc ["query", `String full_text; "limit", `Int 10]) |> success in
      let ask () =
        calls := [];
        let answer = search (`Assoc (("question", json_field "question" row) :: args)) |> raw in
        answer, `List (List.rev !calls)
      in
      let result, requests = ask () in
      let reader_only =
        if String.equal (string_field "group" row) "meaning" then (
          empty_plan := true;
          let answer, sent = ask () in
          empty_plan := false;
          `Assoc ["answer", answer; "calls", sent])
        else `Null
      in
      let text = Yojson.Safe.to_string
        (`Assoc ["id", `Int id; "reversed", `Bool reversed; "lookup", lookup;
                 "verbose_lookup", verbose_query; "reader_only", reader_only;
                 "calls", requests; "answer", result]) in
      output_string evidence text;
      output_char evidence '\n';
      flush evidence;
      Printf.printf "Question %d, reversed=%b, calls=%d, judgment=%s\n%!"
        id reversed (List.length (Json.to_list requests))
        (Json.member "judgment" result |> Yojson.Safe.to_string))
      group
  in
  match part with
  | "original" -> measure original false
  | "controls" ->
    measure original true;
    List.iter (fun reversed -> List.iter (fun case -> measure [case] reversed) separate)
      [false;true]
  | _ -> failwith "unknown part"
;;
