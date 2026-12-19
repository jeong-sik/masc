(* A worker that moves from addons/protocol.py to masc.addon_worker keeps
   the ids of the rows it already wrote. The digests below are what
   protocol.py's stable_id gives for the same parts. *)

let python_ids =
  [ [ "project"; "shared-1"; "task-1" ],
    "734e38ad935b4f54c64542968544c5ecf4eb9f90f34fcb7cf004859384839946";
    [ "a\"b\\c"; "line\nbreak\t\001\127" ],
    "897e392328380bd4f05e107c96c4c03af9fb687b23946ea9a7ca1be2c73e41fc";
    [ "한국어"; "🎛️ rack" ],
    "81cae5236f430e9fd760516993525aa9b27cda6dbbf4c716ec38d45e1b0c3b4a";
    [], "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945" ]

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

let stable_ids () =
  List.iter (fun (parts, expected) ->
    Alcotest.(check string) (String.concat "|" parts) expected (ok (Addon_worker.stable_id parts)))
    python_ids;
  Alcotest.(check bool) "invalid UTF-8 is refused" true
    (Result.is_error (Addon_worker.stable_id [ "\xff" ]))

let source =
  `Assoc [ "source_id", `String "project"; "incarnation", `String "shared-1";
           "cursor", `String "snapshot-1"; "complete", `Bool true; "detail", `Null;
           "observations", `List [ `Assoc [ "id", `String "task-1"; "observed_at", `Int 100;
             "actor", `Null; "evidence", `List [ `Assoc [ "uri", `String "lane://x"; "sha256", `Null ] ] ] ] ]

let row_keeps_the_python_shape () =
  let sources = ok (Addon_worker.sources_of_json (`List [ source ])) in
  let source = List.hd sources in
  let row = ok (Addon_worker.row source (List.hd source.observations) ~lane:"probe" ~subject:"s"
    ~title:"t" ~fields:[ "answer", `String "a" ]) in
  let member key = Yojson.Safe.Util.member key row in
  Alcotest.(check string) "id" "734e38ad935b4f54c64542968544c5ecf4eb9f90f34fcb7cf004859384839946"
    (Yojson.Safe.Util.to_string (member "id"));
  Alcotest.(check string) "fields"
    {|{"source_id":"project","incarnation":"shared-1","source_event_id":"task-1","answer":"a"}|}
    (Yojson.Safe.to_string (member "fields"));
  Alcotest.(check string) "coverage"
    {|{"source_id":"project","incarnation":"shared-1","cursor":"snapshot-1","complete":true,"detail":null}|}
    (Yojson.Safe.to_string (Addon_worker.coverage source));
  Alcotest.(check bool) "a field may not replace the source" true
    (Result.is_error (Addon_worker.row source (List.hd source.observations) ~lane:"probe"
       ~subject:"s" ~title:"t" ~fields:[ "source_id", `String "other" ]))

let refused_sources () =
  List.iter (fun (name, value, reason) ->
    Alcotest.(check (result reject string)) name (Error reason)
      (Addon_worker.sources_of_json value |> Result.map ignore))
    [ "not an array", `Null, "sources must be an array";
      "no observations", `List [ `Assoc [] ], "source.observations must be an array";
      "empty source id",
      `List [ `Assoc [ "observations", `List []; "source_id", `String "" ] ],
      "source_id must be a nonempty string" ]

let () =
  Alcotest.run "addon_worker"
    [ "protocol", [ Alcotest.test_case "stable ids match protocol.py" `Quick stable_ids;
                    Alcotest.test_case "rows keep protocol.py's shape" `Quick row_keeps_the_python_shape;
                    Alcotest.test_case "malformed sources are refused" `Quick refused_sources ] ]
