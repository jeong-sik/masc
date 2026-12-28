open Keeper_fork_workload

let mixed () =
  let compute ~base_path:_ (r:S.row) =
    let draft text input_tokens output_tokens =
      Ok F.{text;runtime="fixture";input_tokens;output_tokens} in
    match r.input.source with
    | Thought {call="0";_} -> draft "expected" (Some 3) (Some 2)
    | Thought {call="1";_} -> draft "wrong" None None
    | Thought {call="2";_} -> Error (R.Rejected "refused")
    | Thought _ -> raise Exit
    | Panel _ | Panel_delivery _ | Dialogue _ -> assert false in
  let model = {source=`Fixture;question=(fun _ r -> r);compute;correct=(fun _ (d:F.draft) -> d.text="expected")} in
  let sample model = Eio_main.run @@ fun env ->
    run ~emit:ignore ~model env ~jobs:4 ~delay:0. ~spacing:0. ~varied:false ~trial:1 Independent in
  let result = sample model in
  let int = Alcotest.(check int) in
  int "all four reached the parent" 4 result.joined;
  int "model answers" 2 result.answered;
  int "correct" 1 result.correct;
  int "wrong" 1 result.wrong;
  int "refusal and exception" 2 result.failed;
  int "unknown usage" 3 result.missing_usage;
  int "reported input" 3 result.input_tokens;
  int "reported output" 2 result.output_tokens;
  let failed = sample {model with compute=(fun ~base_path:_ _ -> raise Exit)} in
  int "failures still join" 4 failed.joined;
  int "no answer" 0 failed.answered;
  int "no wrong answer" 0 failed.wrong;
  int "no successful answer" 0 failed.correct;
  int "no reported usage" 4 failed.missing_usage
;;

let compared_batches () =
  Eio_main.run @@ fun env ->
  let sources = [| "first evidence"; "second evidence" |] in
  let batch = String.concat "\n" (Array.to_list sources) in
  let model_for mode =
    let wanted index =
      match mode with
      | Single_request -> batch
      | Serial_forks | Independent_forks -> sources.(index)
    in
    let question index (input : F.input) = { input with context = wanted index } in
    let compute ~base_path:_ (row : S.row) =
      let text, input_tokens =
        match mode with
        | Independent_forks when row.input.context = sources.(1) -> "stale evidence", None
        | Single_request -> "first evidence \r\nsecond evidence  ", Some 10
        | Serial_forks | Independent_forks -> row.input.context, Some 10
      in
      Ok F.{ text; runtime = "fixture"; input_tokens; output_tokens = Some 1 }
    in
    let correct (row : S.row) (answer : F.draft) =
      match row.input.source with
      | Thought { call; _ } ->
          let expected = String.split_on_char '\n' (wanted (int_of_string call)) in
          matches_codes ~expected answer.text
      | Dialogue _ | Panel _ | Panel_delivery _ -> false
    in
    { source = `Fixture; question; compute; correct }
  in
  let results = ref [] in
  let record ~position ~mode ~requests result =
    results := (position, mode, requests, result) :: !results
  in
  compare_trial ~record ~model_for env ~sources:(Array.length sources) ~trial:2;
  (match List.rev !results with
   | [ (1, Serial_forks, serial_requests, Measured serial)
     ; (2, Independent_forks, independent_requests, Measured independent)
     ; (3, Single_request, single_requests, Measured single)
     ] ->
       let int = Alcotest.(check int) and bool = Alcotest.(check bool) in
       int "serial references" 2 serial_requests;
       int "parallel references" 2 independent_requests;
       int "one request saw the full reference set" 1 single_requests;
       int "serial forks shared one resource" 1 serial.peak_active;
       int "all parallel results joined, including an incorrect one" 2 independent.joined;
       int "one parallel response used the wrong evidence" 1 independent.wrong;
       int "one parallel response lacked usage" 1 independent.missing_usage;
       bool "serial batch is correct" true (all_requests_correct ~requests:serial_requests serial);
       bool "parallel batch with the stale answer fails" false
         (all_requests_correct ~requests:independent_requests independent);
       bool "each line of the single response is graded like a fork response" true
         (all_requests_correct ~requests:single_requests single)
   | _ -> Alcotest.fail "the trial did not record all three configurations in order")
;;

let () =
  Alcotest.run "fork metrics" ["outcomes",[
    Alcotest.test_case "durable settlement and answer quality" `Quick mixed;
    Alcotest.test_case "matched modes grade all joined evidence" `Quick compared_batches]]
;;
