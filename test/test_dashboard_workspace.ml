open Masc

let temp_dir prefix =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "%s_%d_%d"
         prefix
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000.)))
  in
  Unix.mkdir dir 0o755;
  dir
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir "masc_workspace" in
  Fun.protect
    ~finally:(fun () ->
      let config = Workspace.default_config dir in
      ignore (Workspace.reset config);
      try Unix.rmdir dir with
      | _ -> ())
    (fun () ->
       let config = Workspace.default_config dir in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       f config)
;;

let list_field key json = Yojson.Safe.Util.(json |> member key |> to_list)
let string_field key json = Yojson.Safe.Util.(json |> member key |> to_string)

let string_list_field key json =
  Yojson.Safe.Util.(json |> member key |> to_list |> List.map to_string)
;;

let test_workspace_projection_includes_messages_and_mentions () =
  with_workspace
  @@ fun config ->
  ignore (Workspace.bind_session config ~agent_name:"alpha" ~capabilities:[] ());
  ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"operator" ~content:"hello @alpha");
  ignore
    (Workspace.broadcast ~audience:Workspace_broadcast.System_record
       config
       ~from_agent:"alpha"
       ~content:"work remains in progress");
  let json = Dashboard_workspace.json ~config ~me:"alpha" ~limit:10 () in
  let workspace = Yojson.Safe.Util.(json |> member "workspace") in
  let messages = list_field "messages" json in
  let inbox = list_field "mentions_inbox" json in
  Alcotest.(check int) "two messages" 2 (List.length messages);
  Alcotest.(check int) "one mention" 1 (List.length inbox);
  Alcotest.(check string) "workspace id" "workspace" (string_field "id" workspace);
  Alcotest.(check bool)
    "participants include alpha"
    true
    (List.mem "alpha" (string_list_field "participants" workspace));
  let first = List.hd messages in
  Alcotest.(check string) "first sender" "operator" (string_field "sender" first);
  Alcotest.(check string) "first type" "broadcast" (string_field "type" first);
  Alcotest.(check bool)
    "first expires_at null"
    true
    Yojson.Safe.Util.(first |> member "expires_at" = `Null);
  Alcotest.(check (list string))
    "mentions"
    [ "alpha" ]
    (string_list_field "mentions" first);
  let second = List.nth messages 1 in
  Alcotest.(check string) "second type" "broadcast" (string_field "type" second);
  Alcotest.(check string) "second body" "work remains in progress"
    (string_field "body" second);
  let inbox_item = List.hd inbox in
  Alcotest.(check string) "inbox sender" "operator" (string_field "sender" inbox_item)
;;

let test_posted_view_filters_before_limit_and_separates_cached_inboxes () =
  with_workspace @@ fun config ->
  let send ?msg_type ?sender_origin audience content =
    let delivery = Workspace.broadcast ~audience ?msg_type ?sender_origin config
        ~from_agent:"operator" ~content |> Result.get_ok in
    delivery.request_id
  in
  let post = send ~sender_origin:Masc_domain.External_request Workspace_broadcast.Fleet_conversation in
  let public = post "shared record" in
  let mention = post "@alpha @beta please check" in
  let first = send Workspace_broadcast.System_record "shared record" in
  let second =
    send ~msg_type:Masc_domain.Msg_cache_invalidated ~sender_origin:Masc_domain.External_request
      Workspace_broadcast.Fleet_conversation "shared record"
  in
  let view ?posted_only me = Dashboard_workspace.json ~config ~me ?posted_only ~limit:2 () in
  let ids name value = list_field name value |> List.map (string_field "request_id") in
  let check = Alcotest.(check (list string)) in
  check "full log" [ first; second ] (ids "messages" (view "beta"));
  let selected = view ~posted_only:true "beta" in
  check "posts keep chronological order" [ public; mention ] (ids "messages" selected);
  check "secondary mention survives" [ mention ] (ids "mentions_inbox" selected);
  check "another reader sees no mention" []
    (ids "mentions_inbox" (view ~posted_only:true "other"));
  check "full view still has its own window" [ first; second ]
    (ids "messages" (view ~posted_only:false "beta"))
;;

let test_workspace_inbox_uses_committed_addresses () =
  with_workspace @@ fun config ->
  let publish content =
    match Workspace.broadcast ~audience:Workspace_broadcast.Fleet_conversation
            ~sender_origin:Masc_domain.External_request config ~from_agent:"source" ~content with
    | Ok receipt -> receipt.request_id
    | Error err -> Alcotest.fail (Workspace.broadcast_error_to_string err)
  in
  let example = "example `@beta`" in
  let public = publish example in
  let announcement = publish "@alpha @@all maintenance" in
  let targeted =
    let previous = Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun _ -> Workspace_broadcast.Rejected Workspace_broadcast.Target_not_configured) in
    Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention previous)
      (fun () -> publish "@missing @beta @missing please check `@gamma`")
  in
  let json = Dashboard_workspace.json ~config ~limit:10 () in
  let row id =
    list_field "messages" json
    |> List.find (fun message -> String.equal id (string_field "request_id" message))
  in
  Alcotest.(check string) "the public entry keeps its text" example
    (string_field "body" (row public));
  Alcotest.(check bool) "public entry is identified" true
    (Yojson.Safe.Util.member "workspace_only" (row public) = `Bool true);
  Alcotest.(check (list string)) "literal name" [] (string_list_field "mentions" (row public));
  Alcotest.(check (list string)) "selector supersedes names" []
    (string_list_field "mentions" (row announcement));
  Alcotest.(check (list string)) "deduplicated primary and secondary" [ "missing"; "beta" ]
    (string_list_field "mentions" (row targeted));
  let inbox me =
    Dashboard_workspace.json ~config ~me ~limit:10 ()
    |> list_field "mentions_inbox"
  in
  (match inbox "beta" with
   | [ item ] ->
     Alcotest.(check string) "secondary inbox" targeted (string_field "request_id" item);
     Alcotest.(check string) "the rejection belongs to the first address" "missing"
       (string_field "primary_mention" item);
     Alcotest.(check string) "the original receipt survives"
       (Masc_domain.message_mention_delivery_to_string Masc_domain.Mention_rejected)
       (string_field "mention_delivery" item)
   | items -> Alcotest.failf "expected one addressed message, got %d" (List.length items));
  Alcotest.(check int) "quoted names have no inbox item" 0 (List.length (inbox "gamma"))
;;

let test_mentions_without_me_returns_all_mentions () =
  with_workspace
  @@ fun config ->
  ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"operator" ~content:"hello @rama");
  ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"operator" ~content:"plain broadcast");
  let json = Dashboard_workspace.json ~config ~limit:10 () in
  Alcotest.(check int) "all mentions" 1 (List.length (list_field "mentions_inbox" json))
;;

(* The inbox snippet keeps 157 bytes and a "..." mark. After the 8-byte
   "@alpha x", 157 bytes end on the second byte of a Hangul syllable, and the
   snippet reached the dashboard ending in U+FFFD. *)
let test_mention_snippet_cuts_between_characters () =
  with_workspace
  @@ fun config ->
  let hangul = String.concat "" (List.init 100 (fun _ -> "\xea\xb0\x80")) in
  let content = "@alpha x" ^ hangul in
  ignore
    (Workspace.broadcast ~audience:Workspace_broadcast.System_record config
       ~from_agent:"operator" ~content);
  let json = Dashboard_workspace.json ~config ~me:"alpha" ~limit:10 () in
  match list_field "mentions_inbox" json with
  | [ item ] ->
    let snippet = string_field "snippet" item in
    Alcotest.(check bool) "snippet decodes as UTF-8" true
      (String_util.is_valid_utf8 snippet);
    Alcotest.(check string) "snippet keeps whole characters and marks the cut"
      (String.sub content 0 155 ^ "...")
      snippet;
    Alcotest.(check string) "the message body keeps the full text" content
      (string_field "body" (List.hd (list_field "messages" json)))
  | items -> Alcotest.failf "expected one mention, got %d" (List.length items)
;;

let () =
  Alcotest.run
    "Dashboard_workspace"
    [ ( "projection"
      , [ Alcotest.test_case
            "workspace projection includes messages and mentions"
            `Quick
            test_workspace_projection_includes_messages_and_mentions
        ; Alcotest.test_case
            "posted view filters before limit and separates cached inboxes"
            `Quick
            test_posted_view_filters_before_limit_and_separates_cached_inboxes
        ; Alcotest.test_case
            "workspace inbox uses committed addresses"
            `Quick
            test_workspace_inbox_uses_committed_addresses
        ; Alcotest.test_case
            "mentions without me returns all mentions"
            `Quick
            test_mentions_without_me_returns_all_mentions
        ; Alcotest.test_case
            "mention snippet cuts between characters"
            `Quick
            test_mention_snippet_cuts_between_characters
        ] )
    ]
;;
