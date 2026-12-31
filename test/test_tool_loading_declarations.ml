(** Per-tool deferral is declared in the tool's own file, and a declaration
    that cannot be read is not silently a declaration of nothing.

    The axis this replaces is per-source: every descriptor tool loaded because
    it was a descriptor, every attached tool deferred because it was attached.
    That is the shape PR #31728 removed at the Keeper level for the reason it
    recurs here — a roster somebody maintains, and the tools themselves saying
    nothing about their own cost. *)

open Alcotest

let loading = testable (fun ppf l -> Fmt.string ppf (Tool_definition_toml.loading_to_string l)) ( = )

(* Silence is the answer for a tool that declares nothing: every tool did,
   before this axis existed, and none of them should move by default. *)
let test_absent_declaration_is_always_loaded () =
  check
    loading
    "a tool with no defer_loading key rides in every request"
    Tool_definition_toml.Always_loaded
    (Tool_loading_declarations.required "keeper_tool_search")
;;

(* A name with no file declares nothing, and [required] refuses a missing
   file instead of answering [Always_loaded]: a descriptor looked up under a
   name with no file would otherwise drop its [defer_loading] with nothing
   reporting it. *)
let test_a_missing_file_is_not_a_declaration () =
  check
    (option loading)
    "a name with no tool file declares nothing"
    None
    (Tool_loading_declarations.declared "no-such-tool-exists");
  match Tool_loading_declarations.required "no-such-tool-exists" with
  | exception Failure _ -> ()
  | answer ->
    failf
      "a required tool file that is missing answered %s"
      (Tool_definition_toml.loading_to_string answer)
;;

let test_declaration_round_trips () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
defer_loading = true

[[params]]
name = "q"
type = "string"
required = true
description = "fixture param"
|}
  in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Error message -> fail message
  | Ok loaded ->
    check loading "defer_loading = true reads as Deferrable"
      Tool_definition_toml.Deferrable loaded.loading
;;

let test_false_is_always_loaded () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
defer_loading = false
|}
  in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Error message -> fail message
  | Ok loaded ->
    check loading "defer_loading = false reads as Always_loaded"
      Tool_definition_toml.Always_loaded loaded.loading
;;

(* TOML puts a bare key after a [[params]] table inside that table. The
   declaration then belongs to a parameter, where it means nothing -- so the
   loader must reject it rather than let it read as "declared nothing". *)
let test_declaration_after_a_params_table_is_rejected () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"

[[params]]
name = "q"
type = "string"
required = true
description = "fixture param"

defer_loading = true
|}
  in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Ok (_ : Tool_definition_toml.loaded) ->
    fail "a misplaced defer_loading must not load as an absent one"
  | Error message ->
    check bool
      ("the error names the key: " ^ message)
      true
      (Astring.String.is_infix ~affix:"defer_loading" message)
;;

let test_non_bool_is_rejected () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
defer_loading = "yes"
|}
  in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Ok (_ : Tool_definition_toml.loaded) -> fail "a string must not read as a flag"
  | Error message ->
    check bool
      ("the error names the key: " ^ message)
      true
      (Astring.String.is_infix ~affix:"defer_loading" message)
;;

(* A malformed declaration rejects the same tree used at startup. *)
let test_a_malformed_file_is_refused () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"

[[params]]
name = "q"
type = "string"
required = true
description = "fixture param"

defer_loading = true
|}
  in
  match Tool_definition_toml.load_tree
          ~files:["tools/fixture_tool.toml"] ~read:(fun _ -> Some contents) with
  | Ok _ -> fail "a file that does not parse must not read as one declaring nothing"
  | Error message ->
    check bool
      ("the failure names the file: " ^ message)
      true
      (Astring.String.is_infix ~affix:"tools/fixture_tool.toml" message)
;;

let test_a_well_formed_file_reads_through_the_same_door () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
defer_loading = true
|}
  in
  match Tool_definition_toml.load_tree
          ~files:["tools/fixture_tool.toml"] ~read:(fun _ -> Some contents) with
  | Error message -> fail message
  | Ok tree ->
    check (option loading) "the declaration reads as Deferrable"
      (Some Tool_definition_toml.Deferrable)
      (Option.map (fun d -> d.Tool_definition_toml.loading)
         (Tool_definition_toml.lookup tree "fixture_tool"))
;;

(* Three tools a model reads before it knows which tool it needs. A deferred
   tool is named but not described.

   [keeper_tool_search] carries the listing of deferred tools and loads them.
   Deferred, its own name would sit in a listing only it can read: the tools
   below it become unreachable, and nothing reports it, because a name in a
   listing is a live tool as far as every other check can tell.

   [keeper_capability_search] describes tools and loads none. Deferred, the
   first search would cost a [keeper_tool_search] call before it.

   [keeper_skill] reads a Skill body, so it looks like an ordinary tool to
   defer. But the list of Skills a turn carries ([Keeper_skill_catalog_block])
   tells the model to read one with it, and a deferred reader would cost a
   [keeper_tool_search] call first.

   [keeper_tools_list] is not one of them. #54350 deferred it, and it is
   reached through the listing like any other deferred tool. *)
let test_the_lookup_tools_and_the_skill_reader_are_never_deferred () =
  List.iter
    (fun name ->
       check
         loading
         (name ^ " rides in every request")
         Tool_definition_toml.Always_loaded
         (Tool_loading_declarations.required name))
    [ "keeper_tool_search"
    ; "keeper_capability_search"
    ; "keeper_skill"
    ]
;;

let () =
  run
    "tool loading declarations"
    [ ( "declaration"
      , [ test_case "absent is always loaded" `Quick test_absent_declaration_is_always_loaded
        ; test_case "a missing file is not a declaration" `Quick test_a_missing_file_is_not_a_declaration
        ; test_case "true round trips" `Quick test_declaration_round_trips
        ; test_case "false is always loaded" `Quick test_false_is_always_loaded
        ; test_case "misplaced is rejected" `Quick
            test_declaration_after_a_params_table_is_rejected
        ; test_case "non-bool is rejected" `Quick test_non_bool_is_rejected
        ; test_case "a malformed file rejects the tree" `Quick
            test_a_malformed_file_is_refused
        ; test_case "a well-formed file reads through the same door" `Quick
            test_a_well_formed_file_reads_through_the_same_door
        ; test_case "the lookup tools and the Skill reader are never deferred" `Quick
            test_the_lookup_tools_and_the_skill_reader_are_never_deferred
        ] )
    ]
;;
