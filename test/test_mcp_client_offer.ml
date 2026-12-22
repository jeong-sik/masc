(** Resources and prompts: what masc reads of them from somebody else's MCP
    server. Every case runs against recorded answers. *)

let check = Alcotest.check
let str = Alcotest.string

let response body =
  { Masc_http_client.status = 200; headers = [ ("content-type", "application/json") ]; body }

let field body key =
  match Yojson.Safe.from_string body with
  | `Assoc pairs -> List.assoc_opt key pairs
  | _ -> None

let method_of body = match field body "method" with Some (`String name) -> name | _ -> ""
let id_of body = match field body "id" with Some (`Int id) -> id | _ -> 0
let params_of body = match field body "params" with Some params -> params | None -> `Null

let result ?(modern = false) body fields =
  let fields = if modern then {|"resultType":"complete",|} ^ fields else fields in
  response (Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"result":{%s}}|} (id_of body) fields)

(* A server on the older handshake, declaring [capabilities] as given, then
   answering each later request with [answer]. *)
let legacy_server ~capabilities answer =
  let sent = ref [] in
  let send ~deadline:_ ~url:_ ~headers:_ ~body =
    sent := body :: !sent;
    match method_of body with
    | "initialize" ->
      Ok
        (result body
           (Printf.sprintf
              {|"protocolVersion":%S,"capabilities":%s,"serverInfo":{"name":"Fixture","version":"1"}|}
              Mcp_transport_protocol.default_protocol_version capabilities))
    | "server/discover" | "notifications/initialized" -> Ok (response "{}")
    | _ -> Ok (answer body)
  in
  ({ Mcp_client.deadline_s = 60.; send }, sent)

let connect post =
  match Mcp_client.connect_anonymous ~post ~url:"https://mcp.example.com/mcp" () with
  | Ok client -> client
  | Error error -> Alcotest.failf "connect failed: %s" (Mcp_client.error_to_string error)

let both = {|{"tools":{},"resources":{"subscribe":false},"prompts":{}}|}

let test_declared_features_are_read_from_initialize () =
  let post, _ = legacy_server ~capabilities:both (fun _ -> response "{}") in
  let offers = Mcp_client.offers (connect post) in
  check Alcotest.bool "resources" true offers.Mcp_client_offer.resources;
  check Alcotest.bool "prompts" true offers.prompts;
  let post, _ = legacy_server ~capabilities:{|{"tools":{},"prompts":true}|} (fun _ -> response "{}") in
  let offers = Mcp_client.offers (connect post) in
  check Alcotest.bool "no resources member" false offers.resources;
  check Alcotest.bool "a non-object prompts member is not a declaration" false offers.prompts

let test_modern_discovery_declares_features () =
  let send ~deadline:_ ~url:_ ~headers:_ ~body =
    match method_of body with
    | "server/discover" ->
      Ok
        (result ~modern:true body
           {|"supportedVersions":["2026-07-28"],"capabilities":{"tools":{},"resources":{}}|})
    | _ -> Ok (response "{}")
  in
  let post = { Mcp_client.deadline_s = 60.; send } in
  let offers = Mcp_client.offers (connect post) in
  check Alcotest.bool "resources" true offers.Mcp_client_offer.resources;
  check Alcotest.bool "prompts" false offers.prompts

(* Members the specification allows and masc does not read stay out of the
   way; every page is read. *)
let test_resources_are_listed_across_pages () =
  let post, sent =
    legacy_server ~capabilities:both (fun body ->
      match field (Yojson.Safe.to_string (params_of body)) "cursor" with
      | None ->
        result body
          {|"resources":[{"uri":"figma://guide","name":"guide","title":"Guide","mimeType":"text/markdown","size":12,"annotations":{"audience":["assistant"]},"_meta":{}}],"nextCursor":"p2"|}
      | Some _ -> result body {|"resources":[{"uri":"figma://other","name":"other"}]|})
  in
  match Mcp_client.list_resources ~post (connect post) with
  | Ok [ first; second ] ->
    check str "first uri" "figma://guide" first.Mcp_client_offer.uri;
    check (Alcotest.option str) "title" (Some "Guide") first.title;
    check (Alcotest.option str) "mime" (Some "text/markdown") first.mime_type;
    check str "second uri" "figma://other" second.uri;
    check Alcotest.int "two pages asked" 2
      (List.length (List.filter (fun body -> method_of body = "resources/list") !sent))
  | Ok rows -> Alcotest.failf "expected two resources, got %d" (List.length rows)
  | Error error -> Alcotest.failf "list failed: %s" (Mcp_client.error_to_string error)

let test_opaque_continuations_share_deadline () =
  let pages = ref [ None; Some ""; Some ""; Some "opaque/?=" ] in
  let post, _ = legacy_server ~capabilities:both (fun body ->
    match !pages with
    | [] -> Alcotest.fail "sent a prompt request after the terminal page"
    | expected :: rest ->
      pages := rest;
      let cursor = field (Yojson.Safe.to_string (params_of body)) "cursor" in
      check Alcotest.bool "cursor echoed unchanged" true
        (cursor = Option.map (fun value -> `String value) expected);
      let next = match rest with
        | [] -> "null"
        | Some cursor :: _ -> Yojson.Safe.to_string (`String cursor)
        | None :: _ -> Alcotest.fail "unexpected initial page"
      in
      result body (Printf.sprintf
        {|"prompts":[{"name":"a%d"},{"name":"b%d"}],"nextCursor":%s|}
        (List.length rest) (List.length rest) next))
  in
  let client = connect post in
  let seen = ref [] in
  let send ~deadline ~url ~headers ~body =
    seen := (deadline, id_of body) :: !seen;
    post.send ~deadline ~url ~headers ~body
  in
  match Mcp_client.list_prompts ~post:{ post with send } client with
  | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
  | Ok rows ->
    check (Alcotest.list str) "every prompt in page order"
      ["a3"; "b3"; "a2"; "b2"; "a1"; "b1"; "a0"; "b0"]
      (List.map (fun (p : Mcp_client_offer.prompt) -> p.name) rows);
    let deadlines, ids = List.split !seen in
    check Alcotest.int "one operation deadline" 1
      (List.length (List.sort_uniq Stdlib.compare deadlines));
    check Alcotest.int "distinct RPC ids" 4 (List.length (List.sort_uniq Int.compare ids))

let test_ambiguous_next_page_is_not_a_complete_list () =
  let post, _ = legacy_server ~capabilities:both (fun body ->
    match field (Yojson.Safe.to_string (params_of body)) "cursor" with
    | None -> result body {|"resources":[{"uri":"a://1","name":"one"}],"nextCursor":"last"|}
    | Some _ -> result body {|"resources":[],"nextCursor":null,"nextCursor":null|})
  in
  match Mcp_client.list_resources ~post (connect post) with
  | Error (Mcp_client.Malformed _) -> ()
  | Error error -> Alcotest.fail (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "accepted an ambiguous final page"

let test_a_row_that_does_not_read_refuses_the_list () =
  let post, _ =
    legacy_server ~capabilities:both (fun body ->
      result body {|"resources":[{"uri":"a://1","name":"one"},{"name":"no uri"}]|})
  in
  match Mcp_client.list_resources ~post (connect post) with
  | Error (Mcp_client.Malformed detail) ->
    let detail = Mcp_client.Server_text.to_string detail in
    check Alcotest.bool "names the method" true (String.starts_with ~prefix:"resources/list" detail)
  | Error error -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "a list with a broken row was read as complete"

let test_a_resource_reads_as_text_or_blob () =
  let post, sent =
    legacy_server ~capabilities:both (fun body ->
      result body
        {|"contents":[{"uri":"a://1","mimeType":"text/plain","text":"hello"},{"uri":"a://1","blob":"AAEC","_meta":{}}]|})
  in
  (match Mcp_client.read_resource ~post (connect post) ~uri:"a://1" with
   | Ok [ Mcp_client_offer.Text { text; mime_type; _ }; Mcp_client_offer.Blob { base64; mime_type = None; _ } ] ->
     check str "text" "hello" text;
     check (Alcotest.option str) "mime" (Some "text/plain") mime_type;
     check str "blob as sent" "AAEC" base64
   | Ok _ -> Alcotest.fail "wrong contents"
   | Error error -> Alcotest.failf "read failed: %s" (Mcp_client.error_to_string error));
  let read = List.find (fun body -> method_of body = "resources/read") !sent in
  check str "uri sent" {|{"uri":"a://1"}|} (Yojson.Safe.to_string (params_of read))

let test_a_content_entry_with_text_and_blob_is_refused () =
  let post, _ =
    legacy_server ~capabilities:both (fun body ->
      result body {|"contents":[{"uri":"a://1","text":"x","blob":"AA=="}]|})
  in
  match Mcp_client.read_resource ~post (connect post) ~uri:"a://1" with
  | Error (Mcp_client.Malformed _) -> ()
  | Error error -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "an entry with both text and blob was read"

(* The mark a service puts on a document, who may read it, travels with the
   document as sent. This library does not read it. One that is not an object
   is refused, like any member masc reads in the wrong shape. *)
let test_a_documents_annotations_travel_with_it () =
  let post, _ =
    legacy_server ~capabilities:both (fun body ->
      result body
        {|"contents":[{"uri":"a://1","text":"private","annotations":{"audience":["assistant"],"priority":0.5}},{"uri":"a://2","blob":"AAEC","annotations":null}]|})
  in
  (match Mcp_client.read_resource ~post (connect post) ~uri:"a://1" with
   | Ok
       [ Mcp_client_offer.Text { annotations = Some (`Assoc fields); _ }
       ; Mcp_client_offer.Blob { annotations = None; _ } ] ->
     check Alcotest.bool "the audience is kept as sent" true (List.mem_assoc "audience" fields)
   | Ok _ -> Alcotest.fail "wrong contents"
   | Error error -> Alcotest.failf "read failed: %s" (Mcp_client.error_to_string error));
  let post, _ =
    legacy_server ~capabilities:both (fun body ->
      result body {|"contents":[{"uri":"a://1","text":"x","annotations":"assistant"}]|})
  in
  (match Mcp_client.read_resource ~post (connect post) ~uri:"a://1" with
   | Error (Mcp_client.Malformed _) -> ()
   | Error error -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string error)
   | Ok _ -> Alcotest.fail "annotations that are not an object were read")

let test_prompts_list_and_get () =
  let post, sent =
    legacy_server ~capabilities:both (fun body ->
      match method_of body with
      | "prompts/list" ->
        result body
          {|"prompts":[{"name":"summarize","description":"Sum up","arguments":[{"name":"channel","required":true},{"name":"since"}],"_meta":{}}]|}
      | "prompts/get" ->
        result body
          {|"description":"d","messages":[{"role":"user","content":{"type":"text","text":"hi"}},{"role":"assistant","content":{"type":"audio","data":"AA==","mimeType":"audio/wav"}}]|}
      | _ -> response "{}")
  in
  let client = connect post in
  (match Mcp_client.list_prompts ~post client with
   | Ok [ { Mcp_client_offer.name = "summarize"; arguments = [ channel; since ]; _ } ] ->
     check Alcotest.bool "channel required" true channel.Mcp_client_offer.required;
     check Alcotest.bool "an absent required is not required" false since.required
   | Ok _ -> Alcotest.fail "wrong prompts"
   | Error error -> Alcotest.failf "list failed: %s" (Mcp_client.error_to_string error));
  let arguments = Mcp_client_offer.Prompt_arguments.(empty |> add "channel" "general") in
  (match Mcp_client.get_prompt ~post client ~name:"summarize" ~arguments with
   | Ok { Mcp_client_offer.messages = [ first; second ]; _ } ->
     check Alcotest.bool "user first" true (first.Mcp_client_offer.role = Mcp_client_offer.User);
     check Alcotest.bool "an audio block is kept" true
       (field (Yojson.Safe.to_string second.content) "type" = Some (`String "audio"))
   | Ok _ -> Alcotest.fail "wrong messages"
   | Error error -> Alcotest.failf "get failed: %s" (Mcp_client.error_to_string error));
  let get = List.find (fun body -> method_of body = "prompts/get") !sent in
  check str "arguments sent" {|{"name":"summarize","arguments":{"channel":"general"}}|}
    (Yojson.Safe.to_string (params_of get));
  ignore
    (Mcp_client.get_prompt ~post client ~name:"summarize"
       ~arguments:Mcp_client_offer.Prompt_arguments.empty);
  let get = List.hd (List.filter (fun body -> method_of body = "prompts/get") !sent) in
  check str "no arguments member when empty" {|{"name":"summarize"}|}
    (Yojson.Safe.to_string (params_of get))

let test_a_modern_result_without_result_type_is_refused () =
  let send ~deadline:_ ~url:_ ~headers:_ ~body =
    match method_of body with
    | "server/discover" ->
      Ok
        (result ~modern:true body
           {|"supportedVersions":["2026-07-28"],"capabilities":{"resources":{}}|})
    | "resources/list" -> Ok (result body {|"resources":[]|})
    | _ -> Ok (response "{}")
  in
  let post = { Mcp_client.deadline_s = 60.; send } in
  match Mcp_client.list_resources ~post (connect post) with
  | Error (Mcp_client.Malformed _) -> ()
  | Error error -> Alcotest.failf "wrong failure: %s" (Mcp_client.error_to_string error)
  | Ok _ -> Alcotest.fail "a modern result without resultType was read"

let () =
  Alcotest.run "mcp_client_offer"
    [ ( "features"
      , [ Alcotest.test_case "declared features are read from initialize" `Quick
            test_declared_features_are_read_from_initialize
        ; Alcotest.test_case "modern discovery declares features" `Quick
            test_modern_discovery_declares_features
        ] )
    ; ( "resources"
      , [ Alcotest.test_case "resources are listed across pages" `Quick
            test_resources_are_listed_across_pages
        ; Alcotest.test_case "an ambiguous continuation invalidates earlier pages" `Quick
            test_ambiguous_next_page_is_not_a_complete_list
        ; Alcotest.test_case "a row that does not read refuses the list" `Quick
            test_a_row_that_does_not_read_refuses_the_list
        ; Alcotest.test_case "a resource reads as text or blob" `Quick
            test_a_resource_reads_as_text_or_blob
        ; Alcotest.test_case "a content entry with text and blob is refused" `Quick
            test_a_content_entry_with_text_and_blob_is_refused
        ; Alcotest.test_case "a document's annotations travel with it" `Quick
            test_a_documents_annotations_travel_with_it
        ; Alcotest.test_case "a modern result without resultType is refused" `Quick
            test_a_modern_result_without_result_type_is_refused
        ] )
    ; ( "prompts"
      , [ Alcotest.test_case "prompts list and get" `Quick test_prompts_list_and_get
        ; Alcotest.test_case "opaque cursors, fresh ids and a shared deadline" `Quick
            test_opaque_continuations_share_deadline ] )
    ]
