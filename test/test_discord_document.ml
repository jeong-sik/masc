open Alcotest
module D = Discord_document
module C = Discord_components
let json = Yojson.Safe.from_string
let ok = function Ok value -> value | Error detail -> fail detail
let refused = function Error _ -> () | Ok _ -> fail "unexpected admission"
let make ?(content = "summary") ?(users = []) ?(ids = []) components =
  D.make ~content ~mention_user_ids:users ~attachment_ids:ids components
;;
let present ?content ?users ?ids nodes = make ?content ?users ?ids (`List nodes)
let values ?(uploads = []) doc =
  D.fields doc ~uploads |> ok |> List.assoc "components" |> Yojson.Safe.Util.to_list
;;
let display = C.display
let divider = json {|{"type":14}|}

let example = json {|
  [{"type":17,"accent_color":45003,"components":[
    {"type":9,"components":[{"type":10,"content":"출하량"}],
     "accessory":{"type":11,"media":{"url":"https://example.org/a.png"},
                  "size":3,"description":"1분기"}},
    {"type":14,"spacing":2,"divider":false},
    {"type":24,"items":[{"label":"지역별 추이","description":"단위는 건",
      "expanded":true,"components":[{"type":10,"content":"서울 42"}]}]},
    {"type":12,"items":[{"media":{"url":"https://example.org/b.png"},"description":"추세"}]},
    {"type":1,"components":[
      {"type":2,"style":5,"label":"자세히","url":"https://example.org/details"},
      {"type":25,"groups":[{"label":"자료","components":[
        {"type":26,"style":3,"label":"설명","url":"https://example.org/info"}]}]}
    ]}
  ]}]|}
;;

let projection () =
  let doc = ok (make ~users:[ "42" ] example) in
  check string "readable values without callback or URL"
    "<@42>\nsummary\n\n출하량\n\n1분기\n\n#### 지역별 추이\n\n단위는 건\n\n서울 42\n\n추세"
    (D.text doc);
  check bool "source unchanged" true (example = `List (D.authored doc));
  check bool "only the summary was added" true
    (values doc = display "<@42>\nsummary" :: D.authored doc);
  let hidden = json {|{"type":17,"spoiler":true,"components":[{"type":10,"content":"hidden"}]}|} in
  check string "hidden section omitted" "summary" (present [hidden] |> ok |> D.text)
;;

let callbacks () =
  let row child = `Assoc [ "type", `Int 1; "components", `List [child] ] in
  let button extra =
    `Assoc ([ "type", `Int 2; "style", `Int 5; "url", `String "https://example.org";
              "label", `String "open" ] @ extra) in
  let invalid =
    [ row (button [ "custom_id", `String "action" ])
    ; row (button [ "style", `Int 2 ])
    ; row (json {|{"type":2,"style":2,"custom_id":"ask","label":"ok"}|})
    ; row (json {|{"type":3,"options":[],"custom_id":"select"}|})
    ; json {|{"type":9,"components":[{"type":10,"content":"x"}],
             "accessory":{"type":25,"groups":[{"components":[{"type":26,
             "custom_id":"click","label":"click"}]}]}}|}
    ; json {|{"type":24,"items":[{"label":"x","components":[{"type":24,"items":[]}]}]}|}
    ; json {|{"type":17,"components":[{"type":17,"components":[{"type":14}]}]}|}
    ; json {|{"type":9,"components":[{"type":10,"content":"x"}]}|}
    ; json {|{"type":11,"media":{"url":"https://example.org/a.png"}}|}
    ; json {|{"type":14,"spacing":0}|}
    ; json {|{"type":10,"content":"a","content":"b"}|}
    ; json {|{"type":99}|} ]
  in
  List.iter (fun item -> refused (present [item])) invalid;
  refused (present []);
  refused (make `Null);
  refused (present [ display "\xff" ])
;;

let shape_diagnostics () =
  let reports input detail =
    match make (json input) with
    | Ok _ -> fail "malformed document was accepted"
    | Error actual -> check string "only the schema and location are reported"
        ("Discord components: " ^ detail) actual
  in
  reports {|[{"type":14},{"type":17,"components":[
    {"type":10,"content":"private","content":"again"}]}]|}
    "components[1].components[0] (type 10) — duplicate field content";
  reports {|[{"type":12,"items":[{"media":{"url":"https://example.org"}},
    {"media":{"url":"https://example.org","private-key":"private-value"}}]}]|}
    "components[0].items[1].media (type 12) — unknown field #2. Allowed fields are url";
  reports {|[{"type":9,"components":[{"type":10,"content":"a"}],
    "accessory":{"type":11,"media":{"url":"a","url":"b"}}}]|}
    "components[0].accessory.media (type 11) — duplicate field url";
  reports {|[{"type":1,"components":[{"type":2,"style":5,"style":2}]}]|}
    "components[0].components[0] (type 2) — duplicate field style";
  reports {|[{"type":17,"components":[{"type":10,"type":11}]}]|}
    "components[0].components[0] — duplicate field type";
  reports {|[{"type":17,"components":[{"type":1234567}]}]|}
    "components[0].components[0] — missing or unsupported component type"
;;

let text_boundary () =
  let value n = String.concat "" (List.init n (fun _ -> "봄")) in
  let present n = present ~users:["9"] ~content:"제목" [display (value n)] in
  (* <@9> plus newline and the two-character headline take seven. *)
  ignore (ok (present 3993) : D.t);
  refused (present 3994)
;;

let component_boundary () =
  let panels n = json {|{"type":17,"components":[{"type":14}]}|} :: List.init n (fun _ -> divider) in
  ignore (ok (present (panels 37)) : D.t);
  refused (present (panels 38));
  refused (present ~ids:["a"] (panels 37));
  ignore (ok (present ~ids:["a"] (panels 36)) : D.t)
;;

let overflow () =
  let link = json {|{"type":26,"style":3,"url":"https://example.org/","label":"Open"}|} in
  let group n =
    `Assoc [ "components", `List (List.init n (fun _ -> link)) ]
  in
  let row a b = `Assoc [ "type", `Int 1; "components",
    `List [`Assoc [ "type", `Int 25; "groups", `List [group a; group b] ]] ] in
  ignore (ok (present [row 3 5]) : D.t);
  refused (present [row 3 6]);
  refused (present [row 4 0])
;;

let link_emoji () =
  let link extra =
    let button = `Assoc ([ "type", `Int 2; "style", `Int 5; "url", `String "https://example.org" ] @ extra) in
    present [ `Assoc [ "type", `Int 1; "components", `List [ button ] ] ]
  in
  let label = "label", `String "Open" in
  ignore (ok (link [ label; "emoji", json {|{"name":"📎"}|} ]) : D.t);
  refused (link []);
  List.iter (fun emoji -> refused (link [ label; "emoji", json emoji ]))
    [ {|{}|}; {|{"id":"42"}|}; {|{"name":"wave","id":42}|}
    ; {|{"name":"wave","id":"0"}|}; {|{"name":"wave","id":"01"}|}; {|{"name":"wave","id":null}|}
    ; {|{"name":"📎","name":"🚀"}|}; {|{"name":"📎🚀"}|}; {|{"name":"문서"}|}
    ; {|{"name":"📎","animated":true}|}; {|{"name":"wave","id":"42","animated":"yes"}|}
    ; {|{"name":"wave","id":"42","url":"https://example.org/"}|} ];
  refused (present [json {|{"type":1,"components":[{"type":25,"groups":[{"components":[
    {"type":26,"style":3,"url":"https://example.org/","emoji":{"name":"📎"}}]}]}]}|}])
;;

let files () =
  let image = json {|{"type":12,"items":[{"media":{"url":"attachment://a"},
                                          "description":"attachment://a"}]}|} in
  let ids = ["a"; "b"] in
  let doc = ok (present ~ids [image]) in
  let a = "a", "camera.png", "image/png" and b = "b", "sound.ogg", "audio/ogg" in
  let actual = values ~uploads:[a;b] doc in
  let expected = json {|[
    {"type":10,"content":"summary"},
    {"type":12,"items":[{"media":{"url":"attachment://camera.png"},
                         "description":"attachment://a"}]},
    {"type":13,"file":{"url":"attachment://sound.ogg"}}]|} in
  check bool "only the URL changes, remaining files are shown" true
    (Yojson.Safe.equal expected (`List actual));
  refused (present ~ids:["b"] [image]);
  refused (present ~ids:["a";"a"] [image]);
  refused (D.fields doc ~uploads:[a]);
  refused (D.fields doc ~uploads:[b; a]);
  refused (D.fields doc ~uploads:[a; ("b","camera.png","image/png")]);
  refused (D.fields doc ~uploads:[("a","song.ogg","audio/ogg");b]);
  refused (present [ C.file ~url:"https://example.org/a.txt" ])
;;

let visible_uploads () =
  let nodes = json {|[
    {"type":13,"spoiler":true,"file":{"url":"attachment://file"}},
    {"type":17,"spoiler":true,"components":[
      {"type":13,"file":{"url":"attachment://shared"}},
      {"type":24,"items":[{"label":"hidden","components":[
        {"type":13,"file":{"url":"attachment://nested"}}]}]}]},
    {"type":9,"components":[{"type":10,"content":"head"}],
     "accessory":{"type":11,"spoiler":true,"media":{"url":"attachment://thumb"}}},
    {"type":12,"items":[
      {"media":{"url":"attachment://gallery"},"spoiler":true},
      {"media":{"url":"attachment://shared"},"spoiler":false}]}]|} in
  let ids = ["file"; "implicit"; "thumb"; "nested"; "gallery"; "shared"] in
  let doc = ok (make ~ids nodes) in
  let uploads = List.mapi (fun i id -> id, i) ids in
  check (list (pair string int)) "keep implicit and shared files once in upload order"
    ["implicit", 1; "shared", 5] (List.filter (fun (id, _) -> D.shows doc id) uploads)
;;

let placement () =
  let section = json {|{"type":9,"components":[{"type":10,"content":"head"}],
    "accessory":{"type":11,"media":{"url":"attachment://image"}}}|} in
  let doc = ok (present ~ids:["image"] [section]) in
  let send mime = D.fields doc ~uploads:["image","scene.png",mime] in
  ignore (ok (send "image/png") : (string * Yojson.Safe.t) list);
  refused (send "video/mp4");
  let gallery = json {|{"type":12,"items":[{"media":{"url":"attachment://video"}}]}|} in
  let doc = ok (present ~ids:["video"] [gallery]) in
  ignore (values ~uploads:["video", "scene.mp4", "video/mp4"] doc : Yojson.Safe.t list)
;;

let () =
  run "discord_document"
    [ "layout",
      [ test_case "visible text and declared links" `Quick projection
      ; test_case "emoji on links still require a valid presentation" `Quick link_emoji
      ; test_case "invalid placements and response controls" `Quick callbacks
      ; test_case "field errors locate the component without echoing input" `Quick shape_diagnostics
      ; test_case "text limit includes prefixed mentions" `Quick text_boundary
      ; test_case "component limit includes nested children and files" `Quick component_boundary
      ; test_case "menu entries across groups" `Quick overflow ]
    ; "files",
      [ test_case "approved order, wire names and implicit file displays" `Quick files
      ; test_case "visible references through nested spoilers" `Quick visible_uploads
      ; test_case "thumbnail and gallery MIME constraints" `Quick placement ] ]
;;
