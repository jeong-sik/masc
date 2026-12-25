open Alcotest

module Operation = Keeper_chat_operation

let value = function Ok value -> value | Error detail -> fail detail
let operation_id = Operation.Operation_id.of_string "public-error-incident" |> value
let sentinel = "orchid river seventy nine"
let target = "/private/example/.masc/keepers/alpha/chat-operations.sqlite3"
let diagnostic = "provider failed: " ^ sentinel ^ "; storage target=" ^ target

let operation state : Operation.t =
  { operation_id; batch_membership = None
  ; admission_digest = Agent_core_sha256.digest_string "admission"
  ; execution_digest = Agent_core_sha256.digest_string "execution"
  ; sequence = 7L; source = `Assoc ["kind", `String "human"]
  ; input = None; state; created_at = 100. }
;;

let member name = Yojson.Safe.Util.member name

let test_failed_operation_public_boundary () =
  let check_failure kind issue =
    let original = operation (Operation.Failed
      { completed_at = 101.
      ; failure = { kind; detail = diagnostic; outcome_ref = Some target; issue } }) in
    let public = Operation.to_public_json original in
    check string "closed typed failure code" (Operation.failure_kind_to_string kind)
      Yojson.Safe.Util.(public |> member "failure_kind" |> to_string);
    let message = match issue with
      | Some issue -> Connector_notice.message issue
      | None -> Operation.public_failure_message kind
    in
    check string "fixed public message" message
      Yojson.Safe.Util.(public |> member "failure_detail" |> to_string);
    check (option string) "only a recorded issue is public"
      (Option.map Connector_notice.to_wire issue)
      (List.assoc_opt "issue" (Yojson.Safe.Util.to_assoc public)
       |> Option.map Yojson.Safe.Util.to_string);
    check string "actual operation joins operator diagnostics" "public-error-incident"
      Yojson.Safe.Util.(public |> member "incident_id" |> to_string);
    check bool "diagnostic reference is not public error content" true
      (member "outcome_ref" public = `Null);
    let text = Yojson.Safe.to_string public in
    let contains needle =
      let n = String.length needle in
      let rec loop i = i+n <= String.length text &&
        (String.sub text i n = needle || loop (i+1)) in loop 0 in
    check bool "non-prefix exact secret absent" false (contains sentinel);
    check bool "BasePath and storage target absent" false (contains target);
    let internal = Operation.to_json original in
    check string "operator facts retain the exact diagnostic" diagnostic
      Yojson.Safe.Util.(internal |> member "failure_detail" |> to_string);
    check string "operator facts retain the exact reference" target
      Yojson.Safe.Util.(internal |> member "outcome_ref" |> to_string)
  in
  List.iter (fun kind -> check_failure kind None) Operation.all_failure_kinds;
  List.iter (fun issue -> check_failure Operation.Turn_exception (Some issue)) Connector_laws.all_issues
;;

let test_nonfailure_operation_projection_is_unchanged () =
  List.iter (fun state ->
    let original = operation state in
    check bool "nonfailure state keeps the canonical facts" true
      (Operation.to_public_json original = Operation.to_json original))
    [ Operation.Queued; Running {started_at = 100.5}
    ; Succeeded {completed_at = 101.;outcome_ref = "trace-1"}
    ; Cancelled {completed_at = 101.} ]
;;

let submitted_prompt = "cobalt harbor eighty one"

(* The submitting Keeper reads an operation back by its id. The projection may
   only drop facts; every field it reports is the operation's own fact, and the
   identity, state and terminal facts survive for every state. *)
let test_status_projection_keeps_state_and_drops_the_request () =
  let failed =
    List.map (fun kind ->
      Operation.Failed
        { completed_at = 101.
        ; failure = { kind; detail = diagnostic; outcome_ref = Some target
                    ; issue = Some Connector_laws.Check_effect } })
      Operation.all_failure_kinds
  in
  let states =
    [ Operation.Queued; Running { started_at = 100.5 }
    ; Succeeded { completed_at = 101.; outcome_ref = "trace-1" }
    ; Cancelled { completed_at = 101. } ]
    @ failed
  in
  let batch =
    ({ execution_id = operation_id; input_digest = Agent_core_sha256.digest_string "batch input" }
     : Operation.batch_membership)
  in
  let carried_fact_names =
    [ "operation_id"; "created_at"; "state"; "started_at"; "completed_at"
    ; "outcome_ref"; "failure_kind"; "failure_detail"; "issue"; "batch_execution_id" ]
  in
  List.iter (fun batch_membership ->
    List.iter (fun state ->
      let original =
        { (operation state) with
          input = Some (`Assoc [ "message", `String submitted_prompt ])
        ; batch_membership }
      in
      let full = Yojson.Safe.Util.to_assoc (Operation.to_json original) in
      let status = Yojson.Safe.Util.to_assoc (Operation.to_status_json original) in
      List.iter (fun (name, value) ->
        check bool (name ^ " is the operation's own fact") true
          (List.assoc_opt name full = Some value))
        status;
      List.iter (fun name ->
        check bool (name ^ " is kept when the operation has it") (List.mem_assoc name full)
          (List.mem_assoc name status))
        carried_fact_names;
      List.iter (fun name ->
        check bool (name ^ " is not repeated to the submitter") false
          (List.mem_assoc name status))
        [ "schema"; "sequence"; "admission_digest"; "execution_digest"; "source"
        ; "input"; "batch_input_digest" ];
      check bool "the submitted prompt is not repeated" false
        (let text = Yojson.Safe.to_string (Operation.to_status_json original) in
         let n = String.length submitted_prompt in
         let rec loop i = i + n <= String.length text
           && (String.sub text i n = submitted_prompt || loop (i + 1)) in
         loop 0))
      states)
    [ None; Some batch ]
;;

(* Every object that reports an operation names its state with one word, and
   [State_name.of_wire] reads that word back as the same state. Another case of
   the word, or a word the server never writes, is refused. *)
let test_state_word_reads_back () =
  List.iter (fun state ->
    let original = operation state in
    let expected = Operation.state_name state in
    List.iter (fun (surface, json) ->
      let word = Yojson.Safe.Util.(json |> member "state" |> to_string) in
      check bool (surface ^ " state " ^ word ^ " reads back") true
        (Operation.State_name.of_wire word = Ok expected))
      [ "public", Operation.to_public_json original
      ; "internal", Operation.to_json original
      ; "status", Operation.to_status_json original ])
    [ Operation.Queued; Running { started_at = 100.5 }
    ; Succeeded { completed_at = 101.; outcome_ref = "trace-1" }
    ; Failed
        { completed_at = 101.
        ; failure = { kind = Operation.Turn_cancelled; detail = diagnostic
                    ; outcome_ref = None; issue = None } }
    ; Cancelled { completed_at = 101. } ];
  List.iter (fun word ->
    check bool (word ^ " is not a state word") true
      (Result.is_error (Operation.State_name.of_wire word)))
    [ "queued"; "Paused" ]
;;

let () =
  run "Keeper public operation failures"
    [ "public boundary",
      [ test_case "secret and path stay internal; incident survives" `Quick
          test_failed_operation_public_boundary
      ; test_case "nonfailure state is unchanged" `Quick
          test_nonfailure_operation_projection_is_unchanged
      ; test_case "the state word reads back as its state" `Quick
          test_state_word_reads_back ]
    ; "status projection",
      [ test_case "state survives and the request is not repeated" `Quick
          test_status_projection_keeps_state_and_drops_the_request ] ]
