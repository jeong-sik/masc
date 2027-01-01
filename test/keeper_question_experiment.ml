(* Standalone measurement only. The isolated model sees the Exact body,
   without HTTP credentials, corpus, target ids or evaluation labels. *)
open Test_keeper_memory_write_fixture
open Test_keeper_memory_write_question

let run ~part ~python ~adapter ~model ~cases ~output =
  let questions = Yojson.Safe.from_file cases |> Json.to_list in
  let original, extra = List.partition (fun case -> int_field "id" case <= 22) questions in
  let external_set, separate =
    List.partition (fun case -> String.equal "validation" (string_field "group" case)) extra in
  let (inc, outc) as process =
    Unix.open_process_args python [|python; "-I"; "-B"; "-u"; adapter; model|] in
  Fun.protect ~finally:(fun () -> ignore (Unix.close_process process)) @@ fun () ->
  if input_line inc <> "ready" then failwith "the measurement model could not start";
  Out_channel.with_open_bin output @@ fun evidence ->
  let calls = ref [] in
  let evaluate _ body =
    let request = Yojson.Safe.from_string body in
    output_string outc (Yojson.Safe.to_string request);
    output_char outc '\n';
    flush outc;
    let response = input_line inc |> Yojson.Safe.from_string in
    calls := `Assoc ["body", request; "response", response] :: !calls;
    match json_field "finish" response with
    | `String "stop" ->
      (match Yojson.Safe.from_string (string_field "raw" response) with
       | answer -> answer
       | exception Yojson.Json_error _ -> `Null)
    | _ -> `Null
  in
  let measure group reversed =
    let texts =
      List.concat_map (fun row -> [string_field "foil" row; string_field "target" row]) group in
    let corpus = if reversed then List.rev texts else texts in
    let args query = ["query", `String query; "limit", `Int Request.max_results] in
    let product =
      with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events:_ ->
      List.iter (fun text -> remember text) corpus;
      let _server = serve evaluate in
      let lookup q = search (`Assoc (args q)) |> success in
      List.map (fun row ->
        let q = string_field "query" row and question = string_field "question" row in
        let original = lookup q in
        let wording = lookup question in
        let combined = lookup (q ^ " " ^ question) in
        calls := [];
        let result = search (`Assoc (("question", `String question) :: args q)) |> raw in
        row, original, wording, combined, result, `List (List.rev !calls))
        group
    in
    (* The second writer is an isolated copy of exactly the original
       lexical candidate set in the same insertion order. No intervention
       on prompts, rank, provider, judgments or the first writer. *)
    let limited row lookup =
      let page = match_texts lookup in
      let kept = List.filter (fun line -> List.mem line page) corpus in
      if List.length kept <> List.length page || List.is_empty kept then
        failwith "the control requires every original candidate";
      with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events:_ ->
      List.iter (fun text -> remember text) kept;
      let _server = serve evaluate in
      calls := [];
      let answer =
        search (`Assoc (("question", json_field "question" row) :: args (string_field "query" row)))
        |> raw in
      `Assoc ["answer", answer; "calls", `List (List.rev !calls)]
    in
    List.iter (fun (row, lookup, wording, combined, result, requests) ->
      let id = int_field "id" row in
      let reader_only =
        if String.equal (string_field "group" row) "meaning" then limited row lookup else `Null in
      let text = Yojson.Safe.to_string
        (`Assoc ["id", `Int id; "reversed", `Bool reversed; "lookup", lookup;
                 "question_lookup", wording; "verbose_lookup", combined; "reader_only", reader_only;
                 "calls", requests; "answer", result]) in
      output_string evidence text;
      output_char evidence '\n';
      flush evidence;
      Printf.printf "Question %d, reversed=%b, calls=%d, judgment=%s\n%!"
        id reversed (List.length (Json.to_list requests))
        (Json.member "judgment" result |> Yojson.Safe.to_string))
      product
  in
  match part with
  | "original" -> measure original false
  | "controls" ->
    measure original true;
    List.iter (fun reversed ->
      List.iter (fun case -> measure [case] reversed) separate;
      measure external_set reversed)
      [false;true]
  | _ -> failwith "unknown part"
;;
