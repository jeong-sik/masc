(* Boundary mention parsing and persisted chat mentions. *)

open Alcotest

module Lane = Masc.Keeper_lane_mentions
module Kid = Masc.Keeper_identity.Keeper_id
module Store = Masc.Keeper_chat_store

let ids = list string

let parse content =
  Lane.mention_ids_of_content content |> List.map Kid.to_string

(* ── 1. Parser goldens ── *)

let test_mention_codec () =
  let names = List.filter_map Kid.of_string [ "B"; "A" ] in
  let roundtrip = Lane.ids_of_json (Lane.ids_to_json names) in
  check (result ids string) "order and canonical name" (Ok [ "b"; "a" ])
    (Result.map (List.map Kid.to_string) roundtrip);
  List.iter (fun json ->
    check bool "refuse an invalid address list" true
      (Result.is_error (Lane.ids_of_json json)))
    [ `Null; `List [ `String "A"; `String " a " ]; `List [ `String " " ];
      `List [ `String "B"; `Int 1 ] ]

let test_parser_goldens () =
  check ids "plain mention" [ "alice" ] (parse "hey @alice look");
  check ids "different token" [ "alicex" ] (parse "ping @alicex now");
  check ids "email is one token" [] (parse "send to email@alice.com");
  check ids "case folded" [ "alice" ] (parse "PING @ALICE NOW");
  (* #25601: the shared grammar preserves case; the case-fold now happens
     only inside [Keeper_id.of_string], so duplicate casings of the same
     mention still mint ONE canonical id. *)
  check ids "duplicate casings mint one id" [ "alice" ]
    (parse "@ALICE and @alice");
  check ids "trailing punctuation" [ "alice" ] (parse "ok @alice, thanks");
  check ids "no mention" [] (parse "just chatting here");
  check ids "newline separated" [ "alice" ] (parse "line one\n@alice two");
  check ids "deduplicated" [ "alice" ] (parse "@alice and @alice again");
  check ids "two distinct"
    [ "alice"; "alpha" ]
    (parse "@alpha and @alice please");
  (* Not "alice". Hard cut: the keeper name is the only spelling,
     so a keeper-shaped token is its own id and matches no keeper called
     alice. #33104 recorded the same cut in test_playground_paths. *)
  check ids "keeper-shaped form is its own id, not a second spelling"
    [ "keeper-alice" ]
    (parse "cc @keeper-alice");
  (* Apostrophe is an internal (kept) character — "@alpha's" is its own
     token and never reaches "alpha"; same as the legacy tokenizer. *)
  check ids "possessive stays distinct" [ "alpha's" ] (parse "@alpha's note")

let test_explicit_address_is_closed () =
  let check_address label expected content =
    let actual =
      match Lane.explicit_address_of_content content with
      | Lane.No_explicit_address -> "none"
      | Lane.Broadcast_all -> "broadcast"
      | Lane.Targets targets ->
        "targets:" ^ String.concat "," (List.map Kid.to_string targets)
      | Lane.Unsupported_broadcast selectors ->
        "unsupported:" ^ String.concat "," selectors
    in
    check string label expected actual
  in
  check_address "unaddressed" "none" "plain Board update";
  check_address "targets" "targets:alpha,beta" "@beta and @alpha";
  check_address "exact broadcast" "broadcast" "release note @@all";
  check_address
    "generic agent-type broadcast is not Keeper authority"
    "unsupported:delta"
    "release note @@delta";
  check_address "empty broadcast selector fails closed" "unsupported:" "release @@";
  check_address
    "mixed valid and unsupported broadcast fails closed"
    "unsupported:all,delta"
    "@@all @@delta";
  check_address
    "broadcast precedence"
    "broadcast"
    "@@all and @alpha"

let test_effective_targets_share_the_routing_fallback () =
  let project keeper_name mention_targets =
    Lane.effective_target_ids ~keeper_name ~mention_targets |> List.map Kid.to_string
  in
  check ids "unconfigured uses canonical Keeper name" [ "beta" ]
    (project " Beta " []);
  check ids "configured aliases replace name, fold and deduplicate" [ "alpha"; "omega" ]
    (project "beta" [ " Alpha "; "ALPHA"; "Omega" ]);
  check bool "alias is a route match" true
    (Lane.ids_match
       ~target_ids:(Lane.effective_target_ids ~keeper_name:"beta" ~mention_targets:[ "Alpha" ])
       (Lane.mention_ids_of_content "@ALPHA please inspect"));
  check bool "display name is not an invented alias" false
    (Lane.ids_match
       ~target_ids:(Lane.effective_target_ids ~keeper_name:"beta" ~mention_targets:[ "Alpha" ])
       (Lane.mention_ids_of_content "@beta please inspect"))
;;

let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path
    end
    else Sys.remove path

let temp_base_path prefix =
  Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let with_base prefix f =
  let base = temp_base_path prefix in
  Fun.protect ~finally:(fun () -> remove_tree base) (fun () -> f base)

let message_mentions (m : Store.chat_message) =
  List.map Kid.to_string m.mentions

let test_append_persists_mentions () =
  with_base "lane-mentions-append" (fun base ->
      Store.append_user_message ~base_dir:base ~keeper_name:"alice"
        ~content:"@alice please look at @alpha note" ();
      Store.append_turn ~base_dir:base ~keeper_name:"alice"
        ~user_content:"thanks @delta" ~user_attachments:[]
        ~assistant_content:"done" ();
      match Store.load ~base_dir:base ~keeper_name:"alice" with
      | [ first; second; third ] ->
          check ids "user message mentions"
            [ "alice"; "alpha" ]
            (message_mentions first);
          check ids "turn user line mentions" [ "delta" ]
            (message_mentions second);
          check ids "assistant line has none" [] (message_mentions third)
      | other ->
          failf "expected 3 lane lines, got %d" (List.length other))

let connector_key event =
  match Keeper_chat_delivery_identity.Request_id.of_string event with
  | Ok id -> Keeper_chat_delivery_identity.Connector_message id
  | Error detail -> fail detail

let test_durable_connector_row () =
  with_base "connector-replay" (fun base_dir ->
    let keeper_name = "alice" in
    let delivery_key = connector_key "event" in
    let append () =
      match Store.append_user_message_once ~base_dir ~keeper_name ~delivery_key
              ~content:"a table cell @alice" ~mention_policy:Supplied_mentions
              ~extra_mentions:(Lane.mention_ids_of_content "hello @bob") () with
      | Ok value -> value
      | Error detail -> fail detail
    in
    let confirm = Store.confirm_user_append ~base_dir ~keeper_name ~delivery_key in
    let first = append () in
    let repeat = append () in
    check bool "one accepted row" true
      (match first, repeat with
       | Store.Appended {row_id}, Already_present {row_id = again} -> String.equal row_id again
       | _ -> false);
    check bool "confirm exact slot" true (Result.is_ok (confirm repeat));
    check bool "refuse a different row" true
      (Result.is_error (confirm (Already_present {row_id = "another"})));
    match Store.load ~base_dir ~keeper_name with
    | [row] -> check ids "only admitted original addresses" ["bob"] (message_mentions row)
    | _ -> fail "expected a single transcript row")

let test_connector_confirmation_checks_the_user_row () =
  with_base "connector-row" (fun base_dir ->
    let keeper_name = "alice" in
    let delivery_key = connector_key "event" in
    let append () =
      match Store.append_user_message_once ~base_dir ~keeper_name ~delivery_key
              ~content:"original" () with
      | Ok value -> value
      | Error detail -> fail detail
    in
    ignore (append ());
    let receipt = match append () with
      | Store.Already_present _ as receipt -> receipt
      | Appended _ -> fail "replay appended another row"
    in
    let path = Store.chat_path ~base_dir ~keeper_name in
    let fields = Fs_compat.load_file path |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_assoc in
    let missing = List.remove_assoc "content" fields in
    let other =
      ("delivery_key", Keeper_chat_delivery_identity.delivery_key_to_yojson (connector_key "other"))
      :: List.remove_assoc "delivery_key" fields
    in
    let refuse label rows =
      let row fields = Yojson.Safe.to_string (`Assoc fields) ^ "\n" in
      let contents = String.concat "" (List.map row rows) in
      Fs_compat.save_file path contents;
      check bool label true
        (Result.is_error (Store.confirm_user_append ~base_dir ~keeper_name ~delivery_key receipt));
      check string "refusal leaves evidence intact" contents (Fs_compat.load_file path)
    in
    refuse "missing content" [missing];
    refuse "two user rows share an ID across deliveries" [fields; other];
    refuse "only another delivery has a readable row with this ID" [missing; other])

let test_extra_mentions_merge () =
  with_base "lane-mentions-extra" (fun base ->
      let extra = Option.to_list (Kid.of_string "alice") in
      Store.append_user_message ~base_dir:base ~keeper_name:"alice"
        ~content:"no at-token here" ~extra_mentions:extra ();
      match Store.load ~base_dir:base ~keeper_name:"alice" with
      | [ only ] ->
          check ids "connector-provided mention persisted" [ "alice" ]
            (message_mentions only)
      | other -> failf "expected 1 lane line, got %d" (List.length other))

let () =
  Random.self_init ();
  run "keeper_lane_mentions"
    [
      ( "parser",
        [ test_case "address list codec" `Quick test_mention_codec;
          test_case "goldens" `Quick test_parser_goldens;
          test_case "effective address projection" `Quick test_effective_targets_share_the_routing_fallback;
          test_case "closed explicit address" `Quick
            test_explicit_address_is_closed;
        ] );
      ( "store_roundtrip",
        [
          test_case "durable connector receipt" `Quick test_durable_connector_row;
          test_case "connector receipt requires its own unique user row" `Quick
            test_connector_confirmation_checks_the_user_row;
          test_case "append persists mentions" `Quick
            test_append_persists_mentions;
          test_case "extra mentions merge" `Quick test_extra_mentions_merge;
        ] );
    ]
