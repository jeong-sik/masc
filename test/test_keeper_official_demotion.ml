(** Compare official Start plans to complete message measurements, including
    the pending writes hidden behind placeholders of the same byte width. *)

open Alcotest
module T = Agent_core.Types
module Plan = Masc.Keeper_model_input_demotion
module Codec = Masc.Keeper_official_client_context_codec

let message role content : T.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let cycle inputs =
  let id i = Printf.sprintf "item-%d" i in
  let requests =
    List.mapi (fun i input -> T.ToolUse { id = id i; name = "sample"; input }) inputs
  in
  let replies =
    List.mapi
      (fun i _ ->
         T.ToolResult
           { tool_use_id = id i
           ; content = "ok"
           ; outcome = T.Tool_succeeded
           ; json = None
           ; content_blocks = None
           })
      inputs
  in
  [ message T.Assistant requests; message T.Tool replies ]
;;

let bind seed =
  match
    Plan.bind_completed_arguments ~completed_before:max_int ~seed
      ~replay_prefix:Masc.Keeper_replay_prefix.unchanged seed
  with
  | Ok arguments -> arguments
  | Error _ -> fail "test cycle did not bind"
;;

let measure_message_bytes = Codec.encoded_length Codec.Canonical_source

let equivalent ?completed_arguments ?(min_result_bytes = 0) ?(demote_before = max_int) messages =
  let expected =
    Plan.plan ?completed_arguments ~min_result_bytes ~measure_message_bytes
      ~measure_wire_bytes:(fun m -> Some (measure_message_bytes m))
      ~sent_from:0 ~demote_before messages
  in
  let actual =
    Plan.plan_official_start ?completed_arguments ~min_result_bytes
      ~measure_message_bytes ~demote_before messages
  in
  let encoded = List.map (Codec.encode Codec.Canonical_source) in
  check (list string) "canonical messages" (encoded expected.messages) (encoded actual.messages);
  check bool "same pending writes in order" true (expected.pending = actual.pending);
  actual
;;

let test_arguments () =
  let short = `Assoc [ "text", `String "한글\n\"quoted\"" ] in
  let long = `String (String.make (3 * Tool_blob_store.preview_max) 'x') in
  let plan inputs =
    let seed = cycle inputs in
    equivalent ~completed_arguments:(bind seed) ~min_result_bytes:2048 seed
  in
  check int "full previews" 0 (List.length (plan [ short; short ]).pending);
  check int "one long input carries both references" 2 (List.length (plan [ short; long ]).pending);
  List.iter
    (fun offset ->
       let len = Tool_blob_store.preview_max + offset - 2 in
       ignore (plan [ `String (String.make len 'a') ] : Plan.plan_result))
    [ -1; 0; 1 ];
  (* Sanitizing a broken sequence can shorten it even when no cut is made. *)
  let invalid = String.concat "" (List.init 500 (fun _ -> "\225\128x")) in
  ignore (plan [ `String invalid ] : Plan.plan_result);
  let seed = cycle [ long ] in
  let fresh = cycle [ long ] in
  let stale = equivalent ~completed_arguments:(bind seed) fresh in
  check int "different source block" 0 (List.length stale.pending)
;;

let test_nonfinite_metadata () =
  let seed = cycle [ `String "small" ] in
  let completed_arguments = bind seed in
  let messages =
    match seed with
    | call :: rest -> { call with metadata = [ "custom", `Float infinity ] } :: rest
    | [] -> fail "expected a call"
  in
  let refuses f =
    match f () with
    | exception Yojson.Json_error _ -> true
    | _ -> false
  in
  check bool "the full encoder rejects non-finite metadata" true
    (refuses (fun () ->
       Plan.plan ~completed_arguments ~measure_message_bytes
         ~measure_wire_bytes:(fun m -> Some (measure_message_bytes m))
         ~sent_from:0 ~demote_before:1 messages));
  check bool "keeping a short argument still checks the envelope" true
    (refuses (fun () ->
       Plan.plan_official_start ~completed_arguments ~min_result_bytes:0
         ~measure_message_bytes ~demote_before:1 messages))
;;

let test_provider_uses_its_own_measure () =
  let seed = cycle [ `String "short" ] in
  let measure (m : T.message) =
    match m.content with
    | [ T.ToolUse { input = `String _; _ } ] -> 2
    | _ -> 1
  in
  let plan =
    Plan.plan ~completed_arguments:(bind seed) ~min_result_bytes:2048
      ~measure_message_bytes:measure ~measure_wire_bytes:(fun _ -> None)
      ~sent_from:0 ~demote_before:1 seed
  in
  check int "provider can use a shorter encoding" 1 (List.length plan.pending)
;;

let result ?json ?content_blocks content =
  T.ToolResult
    { tool_use_id = "item-0"; content; outcome = T.Tool_succeeded; json; content_blocks }
;;

let test_result_sizes () =
  let large = String.make 8192 'x' in
  let escaped = String.make 240 '"' in
  let text = [ T.Text large; T.Text "small"; T.Text (String.make 4096 '\n') ] in
  List.iter
    (fun block -> ignore (equivalent [ message T.Tool [ block ] ] : Plan.plan_result))
    [ result large
    ; result escaped
    ; result "small"
    ; result ~content_blocks:[] large
    ; result ~content_blocks:text large
    ; result ~content_blocks:[ T.Text "small" ] large
    ; result ~json:(`Assoc [ "structured", `String large ]) large
    ];
  let hidden = equivalent [ message T.Tool [ result ~content_blocks:[] large ] ] in
  check int "blocks hide the body even when empty" 0 (List.length hidden.pending);
  let escaped_only = equivalent [ message T.Tool [ result (String.make 256 '\n') ] ] in
  check int "escaping can make a short raw body worth replacing" 1 (List.length escaped_only.pending);
  let multiple = message T.Tool [ result large; result "small"; result (String.make 9000 '"') ] in
  let plan = equivalent ~min_result_bytes:2048 [ multiple ] in
  check int "two visible bodies" 2 (List.length plan.pending);
  check int "not aged" 0 (List.length (equivalent ~demote_before:0 [ multiple ]).pending);
  let seed = cycle [ `String "small" ] in
  match seed with
  | call :: rest ->
    let mixed = { call with content = call.content @ [ result large ] } in
    let plan = equivalent ~completed_arguments:(bind seed) (mixed :: rest) in
    check int "result savings carry a small call" 2 (List.length plan.pending)
  | [] -> fail "expected a call"
;;

let test_invalid_result () =
  let block = result ~json:(`Float infinity) (String.make 8192 'x') in
  let messages = [ message T.Tool [ block ] ] in
  match
    Plan.plan_official_start ~min_result_bytes:2048 ~measure_message_bytes ~demote_before:1 messages
  with
  | exception Yojson.Json_error _ -> ()
  | _ -> fail "an unencodable structured result must still be rejected"
;;

let test_bad_result_order () =
  let first = result ~json:(`Float infinity) (String.make 8192 'x') in
  let second = result ~json:(`Float nan) "short" in
  let messages = [ message T.Tool [ first; second ] ] in
  let error f =
    match f () with
    | exception Yojson.Json_error detail -> detail
    | _ -> fail "invalid structured result reached the request"
  in
  let expected =
    error (fun () ->
      Plan.plan ~measure_message_bytes ~measure_wire_bytes:(fun m -> Some (measure_message_bytes m))
        ~sent_from:0 ~demote_before:1 messages)
  in
  let actual =
    error (fun () ->
      Plan.plan_official_start ~min_result_bytes:0 ~measure_message_bytes ~demote_before:1 messages)
  in
  check string "first malformed field" expected actual
;;

let () =
  run "Official start demotion"
    [ ( "arguments"
      , [ test_case "measure the group together" `Quick test_arguments
        ; test_case "kept inputs still validate the envelope" `Quick test_nonfinite_metadata
        ; test_case "provider measures are independent" `Quick test_provider_uses_its_own_measure
        ] )
    ; ( "results"
      , [ test_case "plain, hidden, split and mixed results" `Quick test_result_sizes
        ; test_case "validation order" `Quick test_bad_result_order
        ; test_case "validate structured results" `Quick test_invalid_result
        ] ) ]
;;
