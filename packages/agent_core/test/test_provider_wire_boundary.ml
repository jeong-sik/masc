open Agent_core_test_deps
open Llm_provider
open Provider_wire_boundary

let rules =
  [ holds "a refusal's own message is read from every shape providers send" (fun () ->
      List.for_all
        (fun (body, message) -> String.equal (extract_error_message body) message)
        [ {|{"error":{"message":"invalid tool schema","code":400}}|}, "invalid tool schema"
        ; ( {|{"error":"Value looks like object, but can't find closing '}' symbol"}|}
          , "Value looks like object, but can't find closing '}' symbol" )
        ; ( {|{"error":{"code":"1113","message":"Insufficient balance or no resource package."}}|}
          , "Insufficient balance or no resource package." )
        ])
  ; holds "a body that says nothing is its own message" (fun () ->
      List.for_all
        (fun body -> String.equal (extract_error_message body) body)
        [ {|{"error":""}|}; {|{"error":{"message":"  "}}|}; "not json at all" ])
  ]
;;

let suites = [ "refusal message", rules ]
