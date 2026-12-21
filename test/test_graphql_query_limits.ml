(** The limits [Graphql_api.validate_document] puts on a query, and the
    operations the Dashboard sends measured against them.

    The depth limit counts the selection sets that fields open. An inline
    fragment or a fragment spread opens none, so a query that Relay wraps in
    [... on Union] and in one fragment per component is judged by how deep its
    response nests. Fragment nesting is bounded by the selection visit budget.

    The field merge check (§5.3.2) has a budget of its own. It remembers the
    selection sets it collected and the field pairs it compared, so a fragment
    that many fragments share is worked through once. Each pair of fields that
    share a response key is still charged when it is asked for, leaf or not, so
    a document that repeats one response key many times is refused. A pair is
    remembered with the overlap flag it was compared under, because a pair
    that passed where its parents cannot overlap has not passed where they can.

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

(* [n] fragments on [__Schema] each select [types { ...Row }], and [Row] is one
   fragment on [__Type] that selects several composite fields. Every pair of the
   [n] [types] fields reaches the same [Row]. Counted with the validator's own
   rules, the merge check makes about 29000 visits for 36 of them against its
   budget of 8192 when it remembers nothing, 9800 when it remembers only the
   collected sets, 15800 when it remembers only the compared pairs, and about
   5400 when it remembers both; the main walk makes about 610 against 2048. *)
let shared_fragment_document n =
  let spreads = String.concat " " (List.init n (Printf.sprintf "...P%d")) in
  let row =
    "fragment Row on __Type { name kind fields { name args { name } } \
     interfaces { name } possibleTypes { name } enumValues { name } \
     inputFields { name } }"
  in
  let carriers =
    List.init n (fun i ->
        Printf.sprintf "fragment P%d on __Schema { types { ...Row } }" i)
  in
  String.concat "\n"
    (Printf.sprintf "{ __schema { %s } }" spreads :: row :: carriers)

(* [n] distinct fragments each select [types { name }]: nothing is shared, so
   every one of the [n] * ([n] - 1) / 2 pairs of [types] is new work, and each
   asks for one pair of [name] on top of that. The smallest [n] whose asks pass
   the merge budget. *)
let fragments_whose_pairs_exceed_the_merge_budget =
  let rec smallest n =
    if n * (n - 1) > Graphql_schema_meta.max_merge_visits then n
    else smallest (n + 1)
  in
  smallest 2

let repeated_key_document n =
  let spreads = String.concat " " (List.init n (Printf.sprintf "...P%d")) in
  let carriers =
    List.init n (fun i ->
        Printf.sprintf "fragment P%d on __Schema { types { name } }" i)
  in
  String.concat "\n" (Printf.sprintf "{ __schema { %s } }" spreads :: carriers)

(* The same [n] [ofType] levels as [of_type_chain], with each level moved into a
   fragment definition, and with each level opened by an inline fragment. *)
let spread_of_type_chain n =
  let definitions =
    List.init n (fun i ->
        if i = n - 1 then
          Printf.sprintf "fragment T%d on __Type { ofType { name } }" i
        else
          Printf.sprintf "fragment T%d on __Type { ofType { ...T%d } }" i
            (i + 1))
  in
  "{ __schema { types { ...T0 } } } " ^ String.concat " " definitions

let inline_of_type_chain n =
  let rec level n =
    if n = 0 then "name"
    else "ofType { ... on __Type { " ^ level (n - 1) ^ " } }"
  in
  "{ __schema { types { " ^ level n ^ " } } }"

(* [n] copies of one response key that has no selections of its own: every
   pair of them is asked for, and a pair is one visit. The smallest [n] whose
   pairs alone pass the merge budget. *)
let leaf_key_repeats_past_the_merge_budget =
  let rec smallest n =
    if n * (n - 1) / 2 > Graphql_schema_meta.max_merge_visits then n
    else smallest (n + 1)
  in
  smallest 2

let repeated_leaf_document n =
  "{ " ^ String.concat " " (List.init n (fun _ -> "__typename")) ^ " }"

(* Each [F_i] selects [ofType { ...F_(i+1) }] twice, so the pairs of one level
   come back as four pairs on the next. Counted with the validator's own rules
   for [depth] = 8, the main walk makes about 1280 visits against 2048, and the
   merge check about 410 against 8192. With only the collected sets remembered
   it makes about 76000, and with nothing remembered about 270000. *)
let doubled_fragment_chain depth =
  let definition i =
    if i = depth then Printf.sprintf "fragment F%d on __Type { name }" i
    else
      Printf.sprintf
        "fragment F%d on __Type { ofType { ...F%d } ofType { ...F%d } }" i
        (i + 1) (i + 1)
  in
  "{ __schema { types { ...F0 } } } "
  ^ String.concat " " (List.init (depth + 1) definition)

(* A schema small enough to read, for a pair the Dashboard schema has no
   example of. [A] and [B] are distinct objects that implement [Node], so a
   field of [A] and a field of [B] may differ in name; two fields of [Query] may
   not. [Box.inner] is a [Node], which [H1] and [H2] each select as [p]. *)
let overlap_schema =
  let type_ref kind name =
    `Assoc [ ("kind", `String kind); ("name", `String name) ]
  in
  let field name ~kind target =
    `Assoc
      [ ("name", `String name)
      ; ("args", `List [])
      ; ("type", type_ref kind target) ]
  in
  let definition kind name ~fields ~interfaces ~possible =
    `Assoc
      [ ("kind", `String kind)
      ; ("name", `String name)
      ; ("fields", `List fields)
      ; ("interfaces", `List interfaces)
      ; ("possibleTypes", `List possible)
      ; ("enumValues", `List [])
      ; ("inputFields", `List []) ]
  in
  let id_field name = field name ~kind:"SCALAR" "ID" in
  let implements_node name =
    definition "OBJECT" name
      ~fields:[ id_field "id"; id_field "alt"; field "c" ~kind:"OBJECT" "Box" ]
      ~interfaces:[ type_ref "INTERFACE" "Node" ] ~possible:[]
  in
  let types : Yojson.Basic.t list =
    [ definition "OBJECT" "Query"
        ~fields:
          [ field "node" ~kind:"INTERFACE" "Node"
          ; field "box" ~kind:"OBJECT" "Box" ]
        ~interfaces:[] ~possible:[]
    ; definition "INTERFACE" "Node"
        ~fields:[ id_field "id"; id_field "alt" ]
        ~interfaces:[]
        ~possible:[ type_ref "OBJECT" "A"; type_ref "OBJECT" "B" ]
    ; implements_node "A"
    ; implements_node "B"
    ; definition "OBJECT" "Box"
        ~fields:[ field "inner" ~kind:"INTERFACE" "Node" ]
        ~interfaces:[] ~possible:[]
    ; definition "SCALAR" "ID" ~fields:[] ~interfaces:[] ~possible:[] ]
  in
  Graphql_schema_meta.of_introspection_response
    (`Assoc
      [ ( "data"
        , `Assoc
            [ ( "__schema"
              , `Assoc
                  [ ("queryType", `Assoc [ ("name", `String "Query") ])
                  ; ("mutationType", `Null)
                  ; ("subscriptionType", `Null)
                  ; ("types", `List types) ] ) ] ) ])

let validate_in_overlap_schema ~label text =
  match Graphql_parser.parse text with
  | Error err -> Alcotest.failf "%s does not parse: %s" label err
  | Ok doc ->
      Result.map ignore
        (Graphql_schema_meta.validate_document overlap_schema doc)

(* [m] compares [A.c] with [B.c], which may differ in name, so the pair [H1.p],
   [H2.p] passes there. [z] then compares the same two fragments under [Query],
   where [x: id] and [x: alt] name different fields. [second] is what [H2]
   selects as [x]. *)
let overlap_document ~second =
  String.concat " "
    [ "{ m: node { ... on A { c { ...H1 } } ... on B { c { ...H2 } } }"
    ; "z: box { ...H1 } z: box { ...H2 } }"
    ; "fragment H1 on Box { p: inner { x: id } }"
    ; Printf.sprintf "fragment H2 on Box { p: inner { x: %s } }" second ]

let refused_as_a_conflict_on_x label = function
  | Ok () -> Alcotest.failf "%s: a field conflict was accepted" label
  | Error msg ->
      Alcotest.(check bool)
        (label ^ ": refused as a conflict on x, got: " ^ msg)
        true
        (String.starts_with ~prefix:"Field conflict on response key \"x\"" msg)

let test_depth_counts_the_levels_fields_open () =
  let deepest_allowed = Graphql_api.max_query_depth - levels_above_of_type in
  accepted "field nesting at the limit"
    (validate ~label:"at the limit" (of_type_chain deepest_allowed));
  refused_with "field nesting one level over the limit" depth_error
    (validate ~label:"over the limit" (of_type_chain (deepest_allowed + 1)))

let test_fields_still_count_across_fragments () =
  let deepest_allowed = Graphql_api.max_query_depth - levels_above_of_type in
  accepted "field nesting at the limit, split into fragment definitions"
    (validate ~label:"spreads at the limit"
       (spread_of_type_chain deepest_allowed));
  refused_with "field nesting one level over the limit, split into fragments"
    depth_error
    (validate ~label:"spreads over the limit"
       (spread_of_type_chain (deepest_allowed + 1)));
  accepted "field nesting at the limit, behind inline fragments"
    (validate ~label:"inline at the limit"
       (inline_of_type_chain deepest_allowed));
  refused_with "field nesting one level over the limit, behind inline fragments"
    depth_error
    (validate ~label:"inline over the limit"
       (inline_of_type_chain (deepest_allowed + 1)))

let test_fragments_open_no_level () =
  let levels = 3 * Graphql_api.max_query_depth in
  accepted "inline fragments nested past the depth limit"
    (validate ~label:"inline fragments" (inline_fragment_chain levels));
  accepted "fragment spreads chained past the depth limit"
    (validate ~label:"fragment spreads" (spread_chain levels))

(* The visit budget counts field selections only: inline fragments and
   fragment spreads are transparent (Graphql_schema_meta.mli, "Inline
   fragments and fragment spreads are transparent and do not count; DAG
   fragment-spread expansion is bounded because every expanded leaf is a
   counted field"). A chain of empty inline fragments therefore never reaches
   the budget however deep it is, and a document that does reach it has to
   carry that many field selections. Each spread of a wide fragment expands to
   those counted fields again, and that is the expansion the budget bounds. *)
let wide_fragment_document ~spreads ~fields =
  (* Distinct response keys keep the merge pair budget out of the way: one
     response key repeated [fields] times asks for every pair of them, which is
     [fields] * ([fields] - 1) / 2 merge visits and passes the merge budget long
     before the visit budget is in question. What this test measures is the
     field visit budget, so each selection gets its own alias. *)
  let selected =
    String.concat " "
      (List.init fields (fun i -> Printf.sprintf "f%d: __typename" i))
  in
  let spread = String.concat " " (List.init spreads (fun _ -> "...Wide")) in
  String.concat "\n"
    [ Printf.sprintf "{ __schema { %s } }" spread
    ; Printf.sprintf "fragment Wide on __Schema { %s }" selected ]

let test_a_spread_expands_to_counted_fields () =
  let budget = Graphql_schema_meta.max_selection_visits in
  (* One spread of a wide fragment stays under the budget with room for the
     fields the operation adds around it. *)
  accepted "a fragment of many fields under the budget"
    (validate ~label:"wide fragment"
       (wide_fragment_document ~spreads:1 ~fields:(budget - 64)));
  (* The same fragment spread twice passes it: the budget bounds the fields the
     executor walks, and every spread walks them again. *)
  refused_with "a fragment spread twice past the visit budget" visits_error
    (validate ~label:"wide fragment twice"
       (wide_fragment_document ~spreads:2 ~fields:(budget / 2 + 8)))

let test_a_shared_fragment_is_compared_once () =
  accepted "36 fragments that share one fragment"
    (validate ~label:"shared fragment" (shared_fragment_document 36))

let test_a_repeated_key_in_distinct_fragments_meets_the_budget () =
  refused_with "distinct fragments that select the same key"
    (Printf.sprintf "Query selection count exceeds maximum (%d)"
       Graphql_schema_meta.max_merge_visits)
    (validate ~label:"repeated key"
       (repeated_key_document fragments_whose_pairs_exceed_the_merge_budget))

let test_a_repeated_leaf_key_meets_the_budget () =
  let n = leaf_key_repeats_past_the_merge_budget in
  accepted "half as many copies of one leaf key"
    (validate ~label:"leaf key, half" (repeated_leaf_document (n / 2)));
  refused_with "copies of one leaf key whose pairs pass the budget"
    (Printf.sprintf "Query selection count exceeds maximum (%d)"
       Graphql_schema_meta.max_merge_visits)
    (validate ~label:"leaf key" (repeated_leaf_document n))

let test_a_chain_that_repeats_its_field_is_compared_once () =
  accepted "a chain of 8 fragments that each repeat their field"
    (validate ~label:"doubled chain" (doubled_fragment_chain 8))

let test_a_conflict_inside_shared_fragments_is_refused () =
  (* Two fragments that name different fields under one response key. The pair
     fails on its first comparison, so this guards the grouping and the
     recording, not a cache hit; the next test covers the hit. *)
  refused_as_a_conflict_on_x "conflict inside fragments"
    (validate ~label:"conflict"
       "{ __schema { ...A ...B ...A } } fragment A on __Schema { types { x: \
        name } } fragment B on __Schema { types { x: description } }")

let test_a_pair_that_passed_where_it_may_differ_is_compared_again () =
  accepted "the same document with matching names"
    (validate_in_overlap_schema ~label:"control"
       (overlap_document ~second:"id"));
  refused_as_a_conflict_on_x "a pair first seen under distinct objects"
    (validate_in_overlap_schema ~label:"overlap"
       (overlap_document ~second:"alt"))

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
        ; Alcotest.test_case "fields still count across fragments" `Quick
            test_fields_still_count_across_fragments
        ; Alcotest.test_case "inline fragments and spreads open no level"
            `Quick test_fragments_open_no_level
        ; Alcotest.test_case "fragment nesting is bounded by the visit budget"
            `Quick test_a_spread_expands_to_counted_fields
        ; Alcotest.test_case "a fragment that spreads itself is refused"
            `Quick test_a_fragment_that_spreads_itself_is_refused
        ] )
    ; ( "field merge"
      , [ Alcotest.test_case "a shared fragment is compared once" `Quick
            test_a_shared_fragment_is_compared_once
        ; Alcotest.test_case
            "a repeated key in distinct fragments meets the budget" `Quick
            test_a_repeated_key_in_distinct_fragments_meets_the_budget
        ; Alcotest.test_case "a repeated leaf key meets the budget" `Quick
            test_a_repeated_leaf_key_meets_the_budget
        ; Alcotest.test_case
            "a chain that repeats its field is compared once" `Quick
            test_a_chain_that_repeats_its_field_is_compared_once
        ; Alcotest.test_case "a conflict inside shared fragments is refused"
            `Quick test_a_conflict_inside_shared_fragments_is_refused
        ; Alcotest.test_case
            "a pair that passed where it may differ is compared again" `Quick
            test_a_pair_that_passed_where_it_may_differ_is_compared_again
        ] )
    ; ( "dashboard"
      , [ Alcotest.test_case "every committed operation passes validation"
            `Quick test_dashboard_operations_pass_validation
        ] )
    ]
