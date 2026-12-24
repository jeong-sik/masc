(** [Graphql_node_ref] writes one global id per Node object and reads back
    only that id. The expected texts are spelled out here, so a change to the
    format of ids the server already handed out fails these tests. *)

open Masc

let board_id of_string text =
  match of_string text with
  | Ok id -> id
  | Error error ->
      Alcotest.failf "fixture Board id %S: %s" text
        (Board_types.show_board_error error)

let post_id = board_id Board_types.Post_id.of_string
let comment_id = board_id Board_types.Comment_id.of_string
let sub_board_id = board_id Board_types.Sub_board_id.of_string

(* The one shape the store gives a comment id. *)
let a_comment_id = "c-0123456789abcdef0123456789abcdef"

let keeper_name text =
  match Keeper_id.Keeper_name.of_string text with
  | Ok name -> name
  | Error reason -> Alcotest.failf "fixture Keeper name %S: %s" text reason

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
    | Wiki_page id
    | Attachment id
    | Repository id
    | Published_artifact id -> id
    | Keeper_group group -> Keeper_group_ref.to_field group
    | Board (Post id) -> Board_types.Post_id.to_string id
    | Board (Comment id) -> Board_types.Comment_id.to_string id
    | Board (Sub_board id) -> Board_types.Sub_board_id.to_string id
    | Keeper_ask { keeper_name; ask_id } -> keeper_name ^ " | " ^ ask_id
    | Lane_addon (Ask { declaration_id; ask_id }) ->
        declaration_id ^ " | " ^ ask_id
    | Keeper name -> Keeper_id.Keeper_name.to_string name
    | Keeper_turn { keeper_name; turn_ref } ->
        keeper_name ^ " | " ^ Ids.Turn_ref.to_string turn_ref
  in
  Printf.sprintf "%s %S" (type_name (type_of_ref node_ref)) field

let node_ref =
  Alcotest.testable
    (fun ppf node_ref -> Format.pp_print_string ppf (describe node_ref))
    ( = )

let an_artifact_id = "artifact-" ^ String.make 32 'a'
let an_attachment_id = "att_" ^ String.make 64 'a'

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
    ; (Board (Post (post_id "p-1")), "BoardPost:p-1")
    ; ( Board (Comment (comment_id a_comment_id))
      , "BoardComment:" ^ a_comment_id )
    ; (Board (Sub_board (sub_board_id "sb-1")), "BoardSubBoard:sb-1")
    ; (Attachment an_attachment_id, "Attachment:" ^ an_attachment_id)
    ; (Repository "masc", "Repository:masc")
    ; (Published_artifact an_artifact_id, "PublishedArtifact:" ^ an_artifact_id)
    ; ( Keeper_ask { keeper_name = "alpha"; ask_id = "ask_01" }
      , "KeeperAsk:alpha/ask_01" )
    ; ( Lane_addon (Ask { declaration_id = "radio"; ask_id = "req-1" })
      , "LaneAddonAsk:radio/req-1" )
    ; (Keeper (keeper_name "alpha"), "Keeper:alpha")
    ; ( Keeper_turn
          { keeper_name = "alpha"
          ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1-00000" ~absolute_turn:7
          }
      , "KeeperTurn:alpha/trace-1-00000%237" )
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
  let columns = [ "a"; "a/b"; "/"; "50%25"; "%2F"; "a b"; "\xea\xb0\x80" ] in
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
            ; Repository value
            ])
        values
    @ List.concat_map
        (fun value ->
          Graphql_node_ref.
            [ Board (Post (post_id value))
            ; Board (Sub_board (sub_board_id value))
            ])
        [ "plain"; "a-b_C"; String.make 64 'a' ]
    @ List.concat_map
        (fun left ->
          List.concat_map
            (fun right ->
              Graphql_node_ref.
                [ Keeper_ask { keeper_name = left; ask_id = right }
                ; Lane_addon (Ask { declaration_id = left; ask_id = right })
                ])
            columns)
        columns
    @ List.map
        (fun name -> Graphql_node_ref.Keeper (keeper_name name))
        [ "plain"; "a.b-c_d"; "0" ]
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

(* A column is one RFC 3986 path segment: the characters a segment may hold
   stay, every other byte is [%] and two capital hex digits. *)
let test_two_columns_are_path_segments () =
  List.iter
    (fun (keeper_name, ask_id, text) ->
      Alcotest.(check string) text (Base64.encode_string text)
        Graphql_node_ref.(encode (Keeper_ask { keeper_name; ask_id })))
    [ ("a", "b", "KeeperAsk:a/b")
    ; ("a/b", "c", "KeeperAsk:a%2Fb/c")
    ; ("a", "b/c", "KeeperAsk:a/b%2Fc")
    ; ("a", "50%", "KeeperAsk:a/50%25")
    ; ("a", "x:y@z", "KeeperAsk:a/x:y@z")
    ; ("a", "-._~!$&'()*+,;=", "KeeperAsk:a/-._~!$&'()*+,;=")
    ; ("a", "b c?#", "KeeperAsk:a/b%20c%3F%23")
    ; ("a", "\xea\xb0\x80", "KeeperAsk:a/%EA%B0%80")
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
    ; ("BoardPost with a slash", Base64.encode_string "BoardPost:a/b")
    ; ( "BoardPost with a space after the id"
      , Base64.encode_string "BoardPost:p-1 " )
    ; ( "BoardComment with an id the store does not make"
      , Base64.encode_string "BoardComment:c-placeholder" )
    ; ("BoardSubBoard with an empty id", Base64.encode_string "BoardSubBoard:")
    ; ("BoardSubBoard with a slash", Base64.encode_string "BoardSubBoard:a/b")
    ; ( "BoardSubBoard with a space before the id"
      , Base64.encode_string "BoardSubBoard: sb-1" )
    ; ( "BoardSubBoard with a longer id than the store takes"
      , Base64.encode_string ("BoardSubBoard:" ^ String.make 65 'a') )
    ; ("KeeperAsk with one column", Base64.encode_string "KeeperAsk:alpha")
    ; ("KeeperAsk with three columns", Base64.encode_string "KeeperAsk:a/b/c")
    ; ("KeeperAsk with an empty Keeper", Base64.encode_string "KeeperAsk:/b")
    ; ("KeeperAsk with an empty ask", Base64.encode_string "KeeperAsk:a/")
    ; ( "KeeperAsk with an escaped letter"
      , Base64.encode_string "KeeperAsk:%61/b" )
    ; ( "KeeperAsk with lowercase hex digits"
      , Base64.encode_string "KeeperAsk:a/b%2fc" )
    ; ( "KeeperAsk with a percent sign that starts no escape"
      , Base64.encode_string "KeeperAsk:a/50%" )
    ; ( "KeeperAsk with a space that is not escaped"
      , Base64.encode_string "KeeperAsk:a/b c" )
    ; ("LaneAddonAsk with one column", Base64.encode_string "LaneAddonAsk:radio")
    ; ("Keeper with a capital letter", Base64.encode_string "Keeper:Foo")
    ; ("Keeper named ..", Base64.encode_string "Keeper:..")
    ; ("Keeper with an empty name", Base64.encode_string "Keeper:")
    ; ("Keeper with a slash", Base64.encode_string "Keeper:a/b")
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

(* An answer as text, so a check names the case that differs. *)
let show_answer show = function
  | Ok values -> "Ok " ^ show values
  | Error (Gql_field_error.Forbidden reason) -> "Forbidden " ^ reason
  | Error (Gql_field_error.Failed detail) -> "Failed " ^ detail
  | Error (Gql_field_error.Keeper_roster_unavailable detail) ->
      "Keeper_roster_unavailable " ^ detail

let test_answer_one_maps_each_case () =
  let open Graphql_node_ref in
  let show = function None -> "null" | Some n -> string_of_int n in
  List.iter
    (fun (label, loaded, expected) ->
      Alcotest.(check string) label expected
        (show_answer show (answer_one loaded)))
    [ ("Found is the object", Found 7, "Ok 7")
    ; ("Hidden is null", Hidden, "Ok null")
    ; ("Forbidden is a Forbidden error", Forbidden "no", "Forbidden no")
    ; ("Failed is its own error", Failed (Gql_field_error.Failed "down"), "Failed down")
    ; ( "a roster failure keeps its kind"
      , Failed (Gql_field_error.Keeper_roster_unavailable "down")
      , "Keeper_roster_unavailable down" )
    ]

let test_answer_each_keeps_found_and_stops_at_failed () =
  let open Graphql_node_ref in
  let show values = String.concat "," (List.map string_of_int values) in
  let loaded_of = function
    | 0 -> Hidden
    | n when n < 0 -> Forbidden "no"
    | n when n >= 100 -> Failed (Gql_field_error.Failed (Printf.sprintf "item %d" n))
    | n -> Found (n * 10)
  in
  let loads = ref [] in
  let load n =
    loads := n :: !loads;
    loaded_of n
  in
  Alcotest.(check string) "Hidden and Forbidden items are left out, in order"
    "Ok 10,30,40"
    (show_answer show (answer_each load [ 1; 0; 3; -2; 4 ]));
  loads := [];
  Alcotest.(check string) "the first Failed item fails the field"
    "Failed item 100"
    (show_answer show (answer_each load [ 1; 100; 2; 200 ]));
  Alcotest.(check (list int)) "no item after the failed one is loaded"
    [ 1; 100 ] (List.rev !loads);
  Alcotest.(check string) "no items is an empty list" "Ok "
    (show_answer show (answer_each load []))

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
        ; Alcotest.test_case "two columns are path segments" `Quick
            test_two_columns_are_path_segments
        ; Alcotest.test_case "decode refuses other text" `Quick
            test_decode_refuses_other_text
        ; Alcotest.test_case "the KeeperGroup field is its groupId" `Quick
            test_keeper_group_field_is_the_group_id
        ] )
    ; ( "answers"
      , [ Alcotest.test_case "answer_one maps each case" `Quick
            test_answer_one_maps_each_case
        ; Alcotest.test_case "answer_each keeps Found and stops at Failed"
            `Quick test_answer_each_keeps_found_and_stops_at_failed
        ] )
    ]
