(** [Graphql_node_ref] writes one global id per Node object and reads back
    only that id. The expected texts are spelled out here, so a change to the
    format of ids the server already handed out fails these tests. *)

open Masc

let describe (node_ref : Graphql_node_ref.node_ref) =
  let open Graphql_node_ref in
  let field =
    match node_ref with
    | Goal id
    | Mcp_client id
    | Task id
    | Verification_run id
    | Goal_verification_review_run id
    | Keeper_tool_approval id
    | Wiki_page id -> id
    | Keeper_group group -> Keeper_group_ref.to_field group
  in
  Printf.sprintf "%s %S" (type_name (type_of_ref node_ref)) field

let node_ref =
  Alcotest.testable
    (fun ppf node_ref -> Format.pp_print_string ppf (describe node_ref))
    ( = )

(* One object of every Node type, with the text its global id decodes to. *)
let written_ids : (Graphql_node_ref.node_ref * string) list =
  Graphql_node_ref.
    [ (Goal "goal-1", "Goal:goal-1")
    ; (Mcp_client "agent-1", "McpClient:agent-1")
    ; (Task "task-1", "Task:task-1")
    ; (Verification_run "vr-1", "VerificationRun:vr-1")
    ; (Keeper_group (Keeper_group_ref.Named "ops"), "KeeperGroup:named:ops")
    ; (Keeper_group Keeper_group_ref.Ungrouped, "KeeperGroup:ungrouped")
    ; ( Goal_verification_review_run "run-1"
      , "GoalVerificationReviewRun:run-1" )
    ; (Keeper_tool_approval "approval-1", "KeeperToolApproval:approval-1")
    ; (Wiki_page "home", "WikiPage:home")
    ]

let test_samples_cover_every_node_type () =
  let sort = List.sort_uniq compare in
  Alcotest.(check int)
    "every Node type has a written id"
    (List.length Graphql_node_ref.all_of_node_type)
    (List.length
       (sort
          (List.map
             (fun (r, _) -> Graphql_node_ref.type_of_ref r)
             written_ids)))

let test_type_names_are_distinct () =
  let names =
    List.map Graphql_node_ref.type_name Graphql_node_ref.all_of_node_type
  in
  Alcotest.(check (list string))
    "Node type names are distinct"
    (List.sort String.compare names)
    (List.sort_uniq String.compare names)

let test_encode_writes_the_existing_format () =
  Alcotest.(check string)
    "padded standard Base64" "VGFzazphYg=="
    Graphql_node_ref.(encode (Task "ab"));
  Alcotest.(check string)
    "standard alphabet writes + and /" "R29hbDo+Pz4/"
    Graphql_node_ref.(encode (Goal ">?>?"));
  Alcotest.(check (option node_ref))
    "standard alphabet reads + and /"
    (Some (Graphql_node_ref.Goal ">?>?"))
    (Graphql_node_ref.decode "R29hbDo+Pz4/");
  List.iter
    (fun (r, text) ->
      Alcotest.(check string) text (Base64.encode_string text)
        (Graphql_node_ref.encode r))
    written_ids

let test_decode_reads_back_every_constructor () =
  let values = [ "plain"; "with:colon"; "a/b"; "50%25"; "ungrouped" ] in
  let refs =
    List.map fst written_ids
    @ List.concat_map
        (fun value ->
          Graphql_node_ref.
            [ Goal value
            ; Mcp_client value
            ; Task value
            ; Verification_run value
            ; Keeper_group (Keeper_group_ref.Named value)
            ; Goal_verification_review_run value
            ; Keeper_tool_approval value
            ; Wiki_page value
            ])
        values
  in
  List.iter
    (fun r ->
      Alcotest.(check (option node_ref))
        (describe r) (Some r)
        Graphql_node_ref.(decode (encode r)))
    refs

let test_decode_keeps_the_field_as_written () =
  List.iter
    (fun (text, expected) ->
      Alcotest.(check (option node_ref))
        text (Some expected)
        (Graphql_node_ref.decode (Base64.encode_string text)))
    Graphql_node_ref.
      [ ("Goal:a/b", Goal "a/b")
      ; ("Goal:50%25", Goal "50%25")
      ; ("Task:x:y", Task "x:y")
      ; ( "KeeperGroup:named:named:x"
        , Keeper_group (Keeper_group_ref.Named "named:x") )
      ]

let test_decode_refuses_other_text () =
  List.iter
    (fun (label, id) ->
      Alcotest.(check (option node_ref))
        label None
        (Graphql_node_ref.decode id))
    [ ("not Base64", "%%%")
    ; ("unpadded Base64", "VGFzazphYg")
    ; ("unused padding bits set", "VGFzazphYh==")
    ; ("URL-safe alphabet for Goal:>??", "R29hbDo-Pz8=")
    ; ("no separator", Base64.encode_string "Goal")
    ; ("a type that is not a Node", Base64.encode_string "Query:root")
    ; ("empty field", Base64.encode_string "Goal:")
    ; ("empty type name", Base64.encode_string ":abc")
    ; ("type name with a suffix", Base64.encode_string "Goalx:abc")
    ; ("type name in another case", Base64.encode_string "goal:abc")
    ; ("KeeperGroup with an empty field", Base64.encode_string "KeeperGroup:")
    ; ( "KeeperGroup named with an empty name"
      , Base64.encode_string "KeeperGroup:named:" )
    ; ( "KeeperGroup with another field"
      , Base64.encode_string "KeeperGroup:other" )
    ; ( "KeeperGroup tag without its colon"
      , Base64.encode_string "KeeperGroup:named" )
    ]

let test_keeper_group_field_is_the_group_id () =
  List.iter
    (fun (group_name, field) ->
      Alcotest.(check string)
        field field
        Graphql_node_ref.Keeper_group_ref.(
          to_field (of_group_name group_name)))
    [ (Some "ops", "named:ops")
    ; (Some "ungrouped", "named:ungrouped")
    ; (None, "ungrouped")
    ]

let () =
  Alcotest.run "graphql_node_ref"
    [ ( "global id"
      , [ Alcotest.test_case "the samples cover every Node type" `Quick
            test_samples_cover_every_node_type
        ; Alcotest.test_case "type names are distinct" `Quick
            test_type_names_are_distinct
        ; Alcotest.test_case "encode writes the existing format" `Quick
            test_encode_writes_the_existing_format
        ; Alcotest.test_case "decode reads back every constructor" `Quick
            test_decode_reads_back_every_constructor
        ; Alcotest.test_case "decode keeps the field as written" `Quick
            test_decode_keeps_the_field_as_written
        ; Alcotest.test_case "decode refuses other text" `Quick
            test_decode_refuses_other_text
        ; Alcotest.test_case "the KeeperGroup field is its groupId" `Quick
            test_keeper_group_field_is_the_group_id
        ] )
    ]
