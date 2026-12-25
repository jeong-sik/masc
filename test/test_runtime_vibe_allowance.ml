(* A Mistral Vibe prompt that the month's plan no longer covers. The host's
   error text and the form of its account are the ones Vibe 3.1.0 sent on
   2026-12-25. *)

open Alcotest

module Retry = Llm_provider.Retry

let prompt_error =
  {|API error occurred: Status 402. Body: {"object":"error","message":"Your plan's monthly included Vibe usage is used up · resets 2027-01-01 00:00 UTC. Enable pay-as-you-go to keep going.","type":"billing_vibe_budget_exhausted","param":null,"code":"2304","raw_status_code":402}|}
;;

let resets_at_text = "2027-01-01T00:00:00Z"
let resets_at = 1_798_761_600.0

(* Fails every prompt with the same text, and answers the reads of the
   account in the order given. *)
let host_script =
  {|import json, sys
error, answers = sys.argv[1], json.loads(sys.argv[2])
def send(request_id, **body):
    print(json.dumps({"jsonrpc": "2.0", "id": request_id, **body}), flush=True)
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    if request["method"] == "initialize":
        send(request["id"], result={"protocolVersion": 1, "agentCapabilities": {}})
    elif request["method"] == "session/prompt":
        send(request["id"], error={"code": -32603, "message": error})
    elif request["method"] == "_account/read":
        assert request["params"] == {"sessionId": "s-1"}
        send(request["id"], **answers.pop(0))
    else:
        send(request["id"], result={})
|}
;;

let account (budget : Yojson.Safe.t) : Yojson.Safe.t =
  `Assoc [ "result", `Assoc [ "status", `String "ready"; "budget", budget ] ]
;;

let budget ?(pay_as_you_go = false) used : Yojson.Safe.t =
  `Assoc
    [ "usagePercentage", `Float used
    ; "resetAt", `String resets_at_text
    ; "paygEnabled", `Bool pay_as_you_go
    ]
;;

let refused_read : Yojson.Safe.t =
  `Assoc [ "error", `Assoc [ "code", `Int (-32602); "message", `String "no such session" ] ]
;;

(* What the account answers after the failed prompt, and until when the prompt's
   error then says the plan is spent. *)
let cases =
  [ "a spent plan", account (budget 100.0), Some (Some resets_at)
  ; ( "a spent plan that names no reset"
    , account (`Assoc [ "usagePercentage", `Int 100; "resetAt", `Null; "paygEnabled", `Bool false ])
    , Some None )
  ; "a plan with room", account (budget 99.9), None
  ; "a plan that bills what is past it", account (budget ~pay_as_you_go:true 100.0), None
  ; "an account that states no allowance", account `Null, None
  ; "an allowance in another form", account (`Assoc [ "usagePercentage", `String "100" ]), None
  ; "an account that cannot be read", refused_read, None
  ]
;;

let spent_until = function
  | Ok (_ : Runtime_acp_client.prompt_result) -> fail "a failed prompt was read as an answer"
  | Error (Runtime_acp_error.Rpc_error { code = -32603; message; refusal; _ })
    when String.equal message prompt_error ->
    (match refusal with
     | None -> None
     | Some
         (Retry.Signal_hard_quota
            { refusal = Retry.Limit_spent; retry_after = None; resets_at; _ }) -> Some resets_at
     | Some _ -> fail "the prompt's error got a cause that the account did not state")
  | Error err ->
    failf "expected the host's own error, got %s" (Runtime_acp_error.error_to_string err)
;;

let test_the_account_says_whether_the_plan_is_spent () =
  let answers = `List (List.map (fun (_, answer, _) -> answer) cases) in
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
  Eio.Switch.run
  @@ fun sw ->
  let config =
    { (Runtime_acp_protocol.default_config
         ~driver:Runtime_acp_driver.Mistral_vibe
         ~cwd:(Filename.get_temp_dir_name ()))
      with
      cli_path = "python3"
    ; args = [ "-c"; host_script; prompt_error; Yojson.Safe.to_string answers ]
    }
  in
  match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config () with
  | Error err -> failf "the scripted host did not start: %s" (Runtime_acp_error.error_to_string err)
  | Ok client ->
    Fun.protect
      ~finally:(fun () -> Runtime_acp_connection.close client)
      (fun () ->
        List.iter
          (fun (label, _, expected) ->
             Runtime_acp_client.prompt
               client
               ~session_id:"s-1"
               ~blocks:[ Runtime_acp_protocol.Text_block "go" ]
               ()
             |> spent_until
             |> check (option (option (float 0.0))) label expected)
          cases)
;;

let () =
  run
    "runtime_vibe_allowance"
    [ ( "a failed prompt"
      , [ test_case
            "the account says whether the plan is spent"
            `Quick
            test_the_account_says_whether_the_plan_is_spent
        ] )
    ]
;;
