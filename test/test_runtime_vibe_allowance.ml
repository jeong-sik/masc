(* A Mistral Vibe prompt that the month's plan no longer covers. The host's
   error text and the form of its account are the ones Vibe 3.1.0 sent on
   2026-12-25. The data of an error that names the allowance is written as
   [UsageLimitError] of Vibe 3.2.9 writes it. *)

open Alcotest

module Retry = Llm_provider.Retry

let prompt_error =
  {|API error occurred: Status 402. Body: {"object":"error","message":"Your plan's monthly included Vibe usage is used up · resets 2027-01-01 00:00 UTC. Enable pay-as-you-go to keep going.","type":"billing_vibe_budget_exhausted","param":null,"code":"2304","raw_status_code":402}|}
;;

let resets_at_text = "2027-01-01T00:00:00Z"
let resets_at = 1_798_761_600.0

(* Fails every prompt with the same text and the next code and data, and answers
   a read of the account that follows. A step without an answer ends the host
   when the account is read, so a read that should not happen fails the next
   prompt. *)
let host_script =
  {|import json, sys
error, steps = sys.argv[1], json.loads(sys.argv[2])
answer = None
def send(request_id, **body):
    print(json.dumps({"jsonrpc": "2.0", "id": request_id, **body}), flush=True)
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    if request["method"] == "initialize":
        send(request["id"], result={"protocolVersion": 1, "agentCapabilities": {}})
    elif request["method"] == "session/prompt":
        code, data, answer = steps.pop(0)
        send(request["id"], error={"code": code, "message": error, "data": data})
    elif request["method"] == "_account/read":
        assert request["params"] == {"sessionId": "s-1"}
        send(request["id"], **answer)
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

let internal_error = -32603
let compaction_failed = -31006
let rate_limited = -31001

let no_answer : Yojson.Safe.t = `Null

(* The data of an error that the model call ended with. *)
let model_call fields : Yojson.Safe.t =
  `Assoc ([ "provider", `String "mistral"; "model", `String "mistral-large" ] @ fields)
;;

let allowance_spent = "reason", `String "usage_limit"

(* The code and data the prompt fails with, what the account answers after it,
   and until when the prompt's error then says the plan is spent. *)
let cases =
  [ "a spent plan", internal_error, `Null, account (budget 100.0), Some (Some resets_at)
  ; ( "a spent plan that names no reset"
    , internal_error
    , `Null
    , account (`Assoc [ "usagePercentage", `Int 100; "resetAt", `Null; "paygEnabled", `Bool false ])
    , Some None )
  ; ( "a compaction that a spent plan refused"
    , compaction_failed
    , `Null
    , account (budget 100.0)
    , Some (Some resets_at) )
  ; ( "a spent plan that the host names with its reset"
    , rate_limited
    , model_call [ allowance_spent; "resetAt", `String "2027-01-01T00:00:00+00:00" ]
    , no_answer
    , Some (Some resets_at) )
  ; ( "a spent plan that the host names without its reset"
    , rate_limited
    , model_call [ allowance_spent ]
    , account (budget 100.0)
    , Some (Some resets_at) )
  ; ( "a limit other than the month's that the host names"
    , rate_limited
    , model_call [ allowance_spent ]
    , account (budget 40.0)
    , Some None )
  ; "a rate limit", rate_limited, model_call [], no_answer, None
  ; "a plan with room", internal_error, `Null, account (budget 99.9), None
  ; ( "a plan that bills what is past it"
    , internal_error
    , `Null
    , account (budget ~pay_as_you_go:true 100.0)
    , None )
  ; "an account that states no allowance", internal_error, `Null, account `Null, None
  ; ( "an allowance in another form"
    , internal_error
    , `Null
    , account (`Assoc [ "usagePercentage", `String "100" ])
    , None )
  ; "a refused read", internal_error, `Null, refused_read, None
  ; "a host that ends while it is read", internal_error, `Null, no_answer, None
  ]
;;

let spent_until ~failed_with = function
  | Ok (_ : Runtime_acp_client.prompt_result) -> fail "a failed prompt was read as an answer"
  | Error (Runtime_acp_error.Rpc_error { code; message; refusal; _ })
    when Int.equal code failed_with && String.equal message prompt_error ->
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
  let steps =
    `List
      (List.map (fun (_, code, data, answer, _) -> `List [ `Int code; data; answer ]) cases)
  in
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
    ; args = [ "-c"; host_script; prompt_error; Yojson.Safe.to_string steps ]
    }
  in
  match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config () with
  | Error err -> failf "the scripted host did not start: %s" (Runtime_acp_error.error_to_string err)
  | Ok client ->
    Fun.protect
      ~finally:(fun () -> Runtime_acp_connection.close client)
      (fun () ->
        List.iter
          (fun (label, failed_with, _, _, expected) ->
             Runtime_acp_client.prompt
               client
               ~session_id:"s-1"
               ~blocks:[ Runtime_acp_protocol.Text_block "go" ]
               ()
             |> spent_until ~failed_with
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
