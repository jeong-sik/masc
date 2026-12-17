(** The closed tool-kind classification is declared, strict on
    parse, and visible in route/discovery evidence. Composition and batch
    kinds come from the catalog/surface declarations — never from matching on
    tool-name strings. *)

open Alcotest

module Descriptor = Masc.Keeper_tool_descriptor
module Call_log = Masc.Keeper_tool_call_log

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let cleanup_dir path =
  let rec rm target =
    if Sys.file_exists target
    then
      if Sys.is_directory target
      then (
        Sys.readdir target
        |> Array.iter (fun name -> rm (Filename.concat target name));
        Unix.rmdir target)
      else Unix.unlink target
  in
  try rm path with _ -> ()
;;

let make_meta () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
          [ "name", `String "tool-kind-keeper"
          ; "trace_id", `String "tool-kind-trace"
          ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("make_meta failed: " ^ err)
;;

let expect_tool_kind_field expected json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "tool_kind" fields with
     | Some (`String actual) when String.equal actual expected -> ()
     | Some other ->
       failf "tool_kind is %s, expected %s" (Yojson.Safe.to_string other) expected
     | None -> failf "tool_kind field missing, expected %s" expected)
  | _ -> fail "expected a JSON object carrying tool_kind"
;;

let tool_kind_testable =
  testable
    (fun fmt kind ->
       Format.pp_print_string fmt (Descriptor.tool_kind_to_string kind))
    ( = )
;;

let all_tool_kinds =
  [ Descriptor.Atomic_tool
  ; Descriptor.Composition_tool
  ; Descriptor.Async_composition_tool
  ]
;;

let test_tool_kind_string_round_trip () =
  List.iter
    (fun kind ->
       match
         Descriptor.tool_kind_of_string (Descriptor.tool_kind_to_string kind)
       with
       | Ok parsed -> check tool_kind_testable "round trip" kind parsed
       | Error detail -> fail detail)
    all_tool_kinds
;;

let test_tool_kind_strings_are_distinct () =
  let rendered = List.map Descriptor.tool_kind_to_string all_tool_kinds in
  check
    int
    "kind strings do not collide"
    (List.length all_tool_kinds)
    (List.length (List.sort_uniq String.compare rendered))
;;

let test_tool_kind_of_string_rejects_unknown () =
  match Descriptor.tool_kind_of_string "multitool" with
  | Error _ -> ()
  | Ok kind ->
    failf
      "unknown tool kind string was accepted as %s"
      (Descriptor.tool_kind_to_string kind)
;;

let expected_kind (descriptor : Descriptor.t) =
  match Tool_schemas_owned_job.find_definition descriptor.Descriptor.internal_name with
  | Some _ -> Descriptor.Async_composition_tool
  | None -> Descriptor.Atomic_tool
;;

let test_descriptors_declare_expected_kind () =
  let descriptors = Descriptor.all_descriptors () in
  check bool "descriptor registry is not empty" true (descriptors <> []);
  List.iter
    (fun (d : Descriptor.t) ->
       check
         tool_kind_testable
         (Printf.sprintf "descriptor %s declares its closed action kind" d.Descriptor.id)
         (expected_kind d)
         d.Descriptor.tool_kind)
    descriptors
;;

let test_route_evidence_carries_tool_kind () =
  Descriptor.all_descriptors ()
  |> List.iter (fun (d : Descriptor.t) ->
       match Descriptor.route_evidence_json d with
       | `Assoc fields ->
         let expected = Descriptor.tool_kind_to_string (expected_kind d) in
         (match List.assoc_opt "tool_kind" fields with
          | Some (`String actual) when String.equal actual expected -> ()
          | Some other ->
            failf
              "route evidence for %s carries the wrong tool kind: %s (expected %s)"
              d.Descriptor.id
              (Yojson.Safe.to_string other)
              expected
          | None ->
            failf "route evidence for %s omits tool_kind" d.Descriptor.id)
       | _ -> fail "route evidence is not a JSON object")
;;

let test_discovery_fields_carry_tool_kind () =
  Descriptor.all_descriptors ()
  |> List.iter (fun (d : Descriptor.t) ->
       let expected = Descriptor.tool_kind_to_string (expected_kind d) in
       match List.assoc_opt "tool_kind" (Descriptor.discovery_fields d) with
       | Some (`String actual) when String.equal actual expected -> ()
       | Some other ->
         failf
           "discovery fields for %s carry the wrong tool kind: %s (expected %s)"
           d.Descriptor.id
           (Yojson.Safe.to_string other)
           expected
       | None ->
         failf "discovery fields for %s omit tool_kind" d.Descriptor.id)
;;

let test_route_evidence_picks_composition_tool_kind () =
  let output_text =
    `Assoc
      [ "composition_tool", `String "keeper_compose_lane-inline"
      ; "tool_kind", `String "composition"
      ; "actions", `List []
      ]
    |> Yojson.Safe.to_string
  in
  match
    Call_log.route_evidence_json_of_tool_io
      ~tool_name:"keeper_compose_lane-inline"
      ~input:(`Assoc [])
      ~output_text
      ~execution_evidence:None
  with
  | Some evidence -> expect_tool_kind_field "composition" evidence
  | None -> fail "composition tool call produced no route evidence"
;;

let () =
  ignore (temp_dir, cleanup_dir, make_meta);
  run
    "keeper_tool_kind"
    [ ( "tool_kind"
      , [ test_case
            "string round trip"
            `Quick
            test_tool_kind_string_round_trip
        ; test_case
            "kind strings are distinct"
            `Quick
            test_tool_kind_strings_are_distinct
        ; test_case
            "rejects unknown kind string"
            `Quick
            test_tool_kind_of_string_rejects_unknown
        ; test_case
            "descriptors declare closed action kinds"
            `Quick
            test_descriptors_declare_expected_kind
        ; test_case
            "route evidence carries tool kind"
            `Quick
            test_route_evidence_carries_tool_kind
        ; test_case
            "discovery fields carry tool kind"
            `Quick
            test_discovery_fields_carry_tool_kind
        ; test_case
            "route evidence picks composition tool kind"
            `Quick
            test_route_evidence_picks_composition_tool_kind
        ] )
    ]
;;
