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
  let sample ~slots model = Eio_main.run @@ fun env ->
    run ~emit:ignore ~model env ~jobs:4 ~delay:0. ~spacing:0. ~varied:false ~trial:1 ~slots Independent in
  let result = sample ~slots:2 model in
  let int = Alcotest.(check int) in
  int "all four reached the parent" 4 result.joined;
  int "model answers" 2 result.answered;
  int "correct" 1 result.correct;
  int "wrong" 1 result.wrong;
  int "refusal and exception" 2 result.failed;
  int "unknown usage" 3 result.missing_usage;
  int "reported input" 3 result.input_tokens;
  int "reported output" 2 result.output_tokens;
  let failed = sample ~slots:1 {model with compute=(fun ~base_path:_ _ -> raise Exit)} in
  int "failures still join" 4 failed.joined;
  int "no answer" 0 failed.answered;
  int "no wrong answer" 0 failed.wrong;
  int "no successful answer" 0 failed.correct;
  int "no reported usage" 4 failed.missing_usage
;;

let () =
  Alcotest.run "fork metrics" ["outcomes",[
    Alcotest.test_case "durable settlement and answer quality" `Quick mixed]]
;;
