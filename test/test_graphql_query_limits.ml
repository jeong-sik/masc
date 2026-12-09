(** The limits [Graphql_api.validate_document] puts on a query, and the
    operations the Dashboard sends measured against them.

    The depth limit counts the selection sets that fields open. An inline
    fragment or a fragment spread opens none, so a query that Relay wraps in
    [... on Union] and in one fragment per component is judged by how deep its
    response nests. Fragment nesting is bounded by the selection visit budget.

    The last case reads the operation artifacts Relay generated under
    [dashboard/src/__generated__] and validates each one. A query the server
    refuses is a screen that cannot load, and no other test sends these
    queries to the validator. *)

module Graphql_api = Masc.Graphql_api
module Graphql_schema_meta = Masc.Graphql_schema_meta

let validate ~label text =
  match Graphql_parser.parse text with
  | Error err -> Alcotest.failf "%s does not parse: %s" label err
  | Ok doc -> Graphql_api.validate_document doc

let depth_error =
  Printf.sprintf "Query depth exceeds maximum (%d)" Graphql_api.max_query_depth

let visits_error =
  Printf.sprintf "Query selection count exceeds maximum (%d)"
    Graphql_schema_meta.max_selection_visits

let accepted label = function
  | Ok () -> ()
  | Error msg -> Alcotest.failf "%s: refused: %s" label msg

let refused_with label expected = function
  | Ok () -> Alcotest.failf "%s: accepted, expected: %s" label expected
  | Error msg -> Alcotest.(check string) label expected msg

(* [nest ~opening n inner] wraps [inner] in [n] blocks that [opening] starts. *)
let nest ~opening n inner =
  let rec go n inner =
    if n <= 0 then inner else go (n - 1) (opening ^ inner ^ " }")
  in
  go n inner

(* [__schema] and [types] open two levels before the first [ofType], so a
   chain of [n] [ofType] fields reaches depth [n + 2]. *)
let levels_above_of_type = 2

let of_type_chain n =
  "{ __schema { types { " ^ nest ~opening:"ofType { " n "name" ^ " } } }"

let inline_fragment_chain n =
  "{ " ^ nest ~opening:"... on Query { " n "__typename" ^ " }"

let spread_chain n =
  let definitions =
    List.init n (fun i ->
        if i = 0 then "fragment F0 on Query { __typename }"
        else Printf.sprintf "fragment F%d on Query { ...F%d }" i (i - 1))
  in
  Printf.sprintf "{ ...F%d } %s" (n - 1) (String.concat " " definitions)

let test_depth_counts_the_levels_fields_open () =
  let deepest_allowed = Graphql_api.max_query_depth - levels_above_of_type in
  accepted "field nesting at the limit"
    (validate ~label:"at the limit" (of_type_chain deepest_allowed));
  refused_with "field nesting one level over the limit" depth_error
    (validate ~label:"over the limit" (of_type_chain (deepest_allowed + 1)))

let test_fragments_open_no_level () =
  let levels = 3 * Graphql_api.max_query_depth in
  accepted "inline fragments nested past the depth limit"
    (validate ~label:"inline fragments" (inline_fragment_chain levels));
  accepted "fragment spreads chained past the depth limit"
    (validate ~label:"fragment spreads" (spread_chain levels))

let test_fragment_nesting_is_bounded_by_the_visit_budget () =
  refused_with "inline fragments nested past the visit budget" visits_error
    (validate ~label:"inline fragments"
       (inline_fragment_chain (Graphql_schema_meta.max_selection_visits + 1)))

let test_a_fragment_that_spreads_itself_is_refused () =
  match validate ~label:"self spread" "{ ...A } fragment A on Query { ...A }" with
  | Ok () -> Alcotest.fail "a fragment that spreads itself was accepted"
  | Error msg ->
      Alcotest.(check bool)
        ("refused as a cycle, got: " ^ msg)
        true
        (String.starts_with ~prefix:"Cyclic fragment spread" msg)

let generated_dir = "../dashboard/src/__generated__"

let contains ~sub s =
  let n = String.length s and m = String.length sub in
  let rec at i = i + m <= n && (String.equal (String.sub s i m) sub || at (i + 1)) in
  at 0

(* Relay writes the document of an operation on one line, as a JSON string:
   [    "text": "query Name {\n  field\n}\n"]. *)
let text_prefix = "\"text\": "

let operation_text ~name source =
  let literal =
    String.split_on_char '\n' source
    |> List.find_map (fun line ->
           let line = String.trim line in
           if String.starts_with ~prefix:text_prefix line then
             Some
               (String.sub line (String.length text_prefix)
                  (String.length line - String.length text_prefix))
           else None)
  in
  match literal with
  | None -> Alcotest.failf "%s: an operation without a \"text\" line" name
  | Some literal -> (
      let literal =
        if String.ends_with ~suffix:"," literal then
          String.sub literal 0 (String.length literal - 1)
        else literal
      in
      match Yojson.Safe.from_string literal with
      | `String text -> text
      | _ -> Alcotest.failf "%s: \"text\" is not a string" name
      | exception Yojson.Json_error err ->
          Alcotest.failf "%s: \"text\" is not JSON: %s" name err)

(* A fragment artifact has no [operationKind]; a query or a mutation always
   has one, and a missing or unreadable text then fails instead of being
   skipped. *)
let dashboard_operations () =
  Sys.readdir generated_dir |> Array.to_list |> List.sort String.compare
  |> List.filter (fun name -> Filename.check_suffix name ".graphql.ts")
  |> List.filter_map (fun name ->
         let source =
           In_channel.with_open_bin
             (Filename.concat generated_dir name)
             In_channel.input_all
         in
         if contains ~sub:"\"operationKind\"" source then
           Some (name, operation_text ~name source)
         else None)

let test_dashboard_operations_pass_validation () =
  let operations = dashboard_operations () in
  Alcotest.(check bool) "the Dashboard commits Relay operations" true
    (operations <> []);
  let refused =
    List.filter_map
      (fun (name, text) ->
        match validate ~label:name text with
        | Ok () -> None
        | Error msg -> Some (Printf.sprintf "%s: %s" name msg))
      operations
  in
  Alcotest.(check (list string))
    "operations the server refuses before it runs them" [] refused

let () =
  Alcotest.run "graphql_query_limits"
    [ ( "depth"
      , [ Alcotest.test_case "counts the levels that fields open" `Quick
            test_depth_counts_the_levels_fields_open
        ; Alcotest.test_case "inline fragments and spreads open no level"
            `Quick test_fragments_open_no_level
        ; Alcotest.test_case "fragment nesting is bounded by the visit budget"
            `Quick test_fragment_nesting_is_bounded_by_the_visit_budget
        ; Alcotest.test_case "a fragment that spreads itself is refused"
            `Quick test_a_fragment_that_spreads_itself_is_refused
        ] )
    ; ( "dashboard"
      , [ Alcotest.test_case "every committed operation passes validation"
            `Quick test_dashboard_operations_pass_validation
        ] )
    ]
