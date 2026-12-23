module Bundle = Masc.Settings_bundle
module Item = Masc.Settings_item

let origin : Bundle.origin =
  { masc_version = "0.0.0"; base_path = "/a"; config_root = "/a/.masc/config" }
;;

let made ?(left_out = []) sections =
  match Bundle.make ~origin ~left_out sections with
  | Ok bundle -> bundle
  | Error error -> Alcotest.fail (Bundle.error_to_string error)
;;

let documents bundle item =
  Bundle.find_section bundle item
  |> Option.map (fun (section : Bundle.section) ->
    List.map
      (fun (document : Bundle.document) ->
        Bundle.Document_name.to_string document.name, document.content)
      section.documents)
;;

let docs = Alcotest.(option (list (pair string string)))

let test_items () =
  Alcotest.(check bool)
    "the write order is the declared order"
    true
    (List.sort Item.compare Item.all = Item.all);
  List.iter
    (fun item ->
      Alcotest.(check bool)
        (Item.to_string item)
        true
        (Item.of_string (Item.to_string item) = Some item))
    Item.all;
  Alcotest.(check (list string))
    "nothing that can act without a switch starts ticked"
    []
    (List.filter_map
       (fun item ->
         match Item.round item with
         | Item.After_keepers_start when Item.selected_by_default item ->
           Some (Item.to_string item)
         | Item.After_keepers_start | Item.First -> None)
       Item.all)
;;

let test_round_trip () =
  let keeper = "# 한글\n[keeper]\nskills.names = []\nalways_allow = false\n\n" in
  let bundle =
    made
      ~left_out:[ { path = "keepers/someone.toml"; reason = Persons_own } ]
      [ Keepers, [ "alpha.toml", keeper ]
      ; Skills, []
      ; Groups, [ "lab.toml", "[group]\nname = \"Lab\"\n" ]
      ]
  in
  match Bundle.of_string (Bundle.to_string bundle) with
  | Error error -> Alcotest.fail (Bundle.error_to_string error)
  | Ok read ->
    Alcotest.check docs "bytes survive" (Some [ "alpha.toml", keeper ]) (documents read Keepers);
    Alcotest.check docs "ticked and empty" (Some []) (documents read Skills);
    Alcotest.check docs "not ticked" None (documents read Runtime);
    Alcotest.(check (list string))
      "groups come before the Keepers that name them"
      [ "groups"; "skills"; "keepers" ]
      (List.map (fun (s : Bundle.section) -> Item.to_string s.item) read.sections);
    Alcotest.(check bool) "nothing else changed" true (Bundle.to_yojson read = Bundle.to_yojson bundle)
;;

(* A document name becomes a path on the receiving server. *)
let test_names_stay_inside () =
  List.iter
    (fun name ->
      match Bundle.make ~origin ~left_out:[] [ Skills, [ name, "x" ] ] with
      | Error (Bundle.Invalid_document_name { item = Skills; name = refused }) ->
        Alcotest.(check string) "the refused name" name refused
      | Error error -> Alcotest.fail (Bundle.error_to_string error)
      | Ok _ -> Alcotest.failf "%S was accepted" name)
    [ ""; "."; ".."; "../runtime.toml"; "/etc/passwd"; "a//b"; "a/"; "a/../b"; "a\\b"; "a\000b" ]
;;

let replace_field key value = function
  | `Assoc fields ->
    `Assoc (List.map (fun (name, old) -> name, if String.equal name key then value else old) fields)
  | _ -> Alcotest.fail "expected an object"
;;

let test_damaged_files () =
  let good = Bundle.to_yojson (made [ Groups, [ "lab.toml", "one" ] ]) in
  let refused label expected json =
    match Bundle.of_yojson json with
    | Error error -> Alcotest.(check bool) label true (expected error)
    | Ok _ -> Alcotest.failf "%s: accepted" label
  in
  let group ?(item = "groups") ~content ~sha256 () : Yojson.Safe.t =
    `Assoc
      [ "item", `String item
      ; ( "documents"
        , `List
            [ `Assoc
                [ "name", `String "lab.toml"
                ; "content", `String content
                ; "sha256", `String sha256
                ]
            ] )
      ]
  in
  let sha256 = Agent_core_sha256.(digest_string "one" |> to_hex) in
  refused
    "another version"
    (function Bundle.Unsupported_version 1 -> true | _ -> false)
    (`Assoc [ "schema_version", `Int 1; "keepers", `List [] ]);
  refused
    "changed content"
    (function Bundle.Digest_mismatch { item = Groups; _ } -> true | _ -> false)
    (replace_field "items" (`List [ group ~content:"two" ~sha256 () ]) good);
  refused
    "an item of a later release"
    (function Bundle.Unknown_item "moods" -> true | _ -> false)
    (replace_field "items" (`List [ group ~item:"moods" ~content:"one" ~sha256 () ]) good);
  refused
    "an item twice"
    (function Bundle.Duplicate_item Groups -> true | _ -> false)
    (replace_field
       "items"
       (`List [ group ~content:"one" ~sha256 (); group ~content:"one" ~sha256 () ])
       good)
;;

let test_not_text () =
  match Bundle.make ~origin ~left_out:[] [ Skills, [ "s/logo.png", "\x89PNG\xff" ] ] with
  | Error (Bundle.Not_text { item = Skills; _ }) -> ()
  | Error error -> Alcotest.fail (Bundle.error_to_string error)
  | Ok _ -> Alcotest.fail "bytes that JSON cannot hold were accepted"
;;

let () =
  Alcotest.run
    "settings bundle"
    [ ( "file"
      , [ Alcotest.test_case "items" `Quick test_items
        ; Alcotest.test_case "round trip" `Quick test_round_trip
        ; Alcotest.test_case "names stay inside" `Quick test_names_stay_inside
        ; Alcotest.test_case "damaged files" `Quick test_damaged_files
        ; Alcotest.test_case "not text" `Quick test_not_text
        ] )
    ]
;;
