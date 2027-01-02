open Agent_core_test_deps
open Llm_provider
open Tool_call_input

let rules =
  [ holds "a repeated key keeps its first binding and is reported" (fun () ->
      match parse_object {|{"owner":"first","owner":"second"}|} with
      | Ok (`Assoc [ ("owner", `String "first") ], [ "owner" ]) -> true
      | Ok _ | Error _ -> false)
  ; holds "the kept binding is the one Yojson member already reads" (fun () ->
      (* The execution result must not move: the tool ran on [member]'s answer
         before this boundary resolved anything. *)
      let raw = {|{"limit":10,"limit":99}|} in
      let read_by_member =
        Yojson.Safe.Util.member "limit" (Yojson.Safe.from_string raw)
      in
      match parse_object raw with
      | Ok (`Assoc [ ("limit", kept) ], [ "limit" ]) -> kept = read_by_member
      | Ok _ | Error _ -> false)
  ; holds "a repeat nested under a kept key is resolved too" (fun () ->
      match parse_object {|{"a":{"b":1,"b":2}}|} with
      | Ok (`Assoc [ ("a", `Assoc [ ("b", `Int 1) ]) ], [ "b" ]) -> true
      | Ok _ | Error _ -> false)
  ; holds "a repeat inside a list element is resolved too" (fun () ->
      match parse_object {|{"xs":[{"k":1,"k":2}]}|} with
      | Ok (`Assoc [ ("xs", `List [ `Assoc [ ("k", `Int 1) ] ]) ], [ "k" ]) -> true
      | Ok _ | Error _ -> false)
  ; holds "an object that binds every key once is returned unchanged" (fun () ->
      match parse_object {|{"a":1,"b":2}|} with
      | Ok (`Assoc [ ("a", `Int 1); ("b", `Int 2) ], []) -> true
      | Ok _ | Error _ -> false)
  ; holds "a non-object payload is still refused" (fun () ->
      match parse_object {|[1,2]|} with
      | Error Not_object -> true
      | Ok _ | Error (Invalid_json _) -> false)
  ; holds "a number JSON cannot write is refused, wherever it sits" (fun () ->
      List.for_all
        (fun (raw, problem) -> parse_object raw = Error (Invalid_json problem))
        [ {|{"a":NaN}|}, {|$.a is NaN, not a finite JSON number|}
        ; {|{"a":{"b":[1,-Infinity]}}|}, {|$.a.b[1] is -Infinity, not a finite JSON number|}
        ; {|{"a":1e999}|}, {|$.a is Infinity, not a finite JSON number|}
        ])
  ; holds "the word inside a string, or under a dropped repeat, is not such a number" (fun () ->
      parse_object {|{"a":"NaN","a":NaN}|} = Ok (`Assoc [ "a", `String "NaN" ], [ "a" ]))
  ]
;;

let suites = [ "tool_call_input", rules ]
