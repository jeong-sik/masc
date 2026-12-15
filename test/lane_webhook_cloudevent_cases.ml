open Alcotest
module E = Masc.Lane_webhook_cloudevent
let ok = function Ok x -> x | Error reason -> fail reason
let headers = ["Content-Type","application/cloudevents+json; charset=utf-8"]
let binary = ["Ce-SpecVersion","1.0";"CE-source","%2fteam%2FA";"ce-id","01";"ce-type","team.opened"]
let fields = {|"specversion":"1.0","source":"/team/A","id":"01","type":"team.opened"|}
let structured ?(headers=headers) body = E.decode ~allow_binary:false ~headers ~body
let member = Yojson.Safe.Util.member
let body extra = "{" ^ fields ^ extra ^ "}"
let decode ?(body="") headers = E.decode ~allow_binary:true ~headers ~body

let same_event () =
  let bytes = body {|,"time":"2026-04-01T09:00:00+09:00","data":{"tickets":0},"priority":1|} in
  let s, original = ok (structured bytes) in
  let b, event = ok (decode ~body:{|{"tickets":0}|}
    (("content-type","application/json; charset=utf-8")::("ce-time","2026-04-01T00:00:00Z")::
      ("ce-subject","%ED%95%9C%EA%B8%80%20%2B%25")::binary)) in
  check string "binary source is decoded exactly once" "/team/A" (E.source b);
  check string "source plus id, independent of transfer mode" (E.delivery_id s) (E.delivery_id b);
  check bool "equivalent occurrence times" true
    (Option.is_some (E.occurred_at b) && E.occurred_at b = E.occurred_at s);
  check bool "data in the same place" true (member "data" event = member "data" original);
  check bool "percent decode UTF-8, not form plus" true (member "subject" event = `String "한글 +%");
  let other = ok (decode (("ce-source","/team/B")::List.remove_assoc "CE-source" binary)) |> fst in
  check bool "same id but different source" false (E.delivery_id b = E.delivery_id other);
  check bool "no invented occurrence time" true (Option.is_none (E.occurred_at other));
  let restore context body =
    let restored = ok (E.restore (E.storage context)) in
    ok (E.payload restored ~body) in
  check bool "structured round trip" true (restore s bytes = original);
  check bool "binary round trip" true (restore b {|{"tickets":0}|} = event);
  check bool "context from another request" true (Result.is_error (E.payload s ~body:(body "")))

let payloads () =
  let read media body = ok (decode ~body (("content-type", media)::binary)) |> snd in
  check bool "opaque data" true (member "data_base64" (read "application/octet-stream" "\255\000") = `String "/wA=");
  check bool "text data" true (member "data" (read "text/plain" "one + two") = `String "one + two");
  check bool "preserve false" true (member "data" (read "application/problem+json" "false") = `Bool false);
  check bool "an absent value is not JSON null" false
    (List.mem_assoc "data" (read "application/json" "" |> Yojson.Safe.Util.to_assoc));
  List.iter (fun extra -> ignore (ok (structured (body extra))))
    [{|,"data":null|}; {|,"data_base64":"/wA="|}; {|,"subject":null,"time":null|}];
  ignore (ok (structured ~headers:(("ce-id","01")::headers) (body "")));
  check bool "no binary attributes on body-only authentication" true
    (Result.is_error (structured ~headers:binary "anything"))

let invalid () =
  List.iter (fun bytes -> check bool "invalid structured event" true (Result.is_error (structured bytes)))
    ["{}";"[]";{|{"specversion":"1.0","id":"x","type":"x"}|};
     {|{"specversion":"0.3","id":"x","source":"abc","type":"x"}|};
     {|{"specversion":"1.0","id":"x","source":"a b","type":"x"}|};
     body {|,"id":"2"|};body {|,"time":"not a time"|};body {|,"time":42|};
     body {|,"data_base64":"!"|}; body {|,"data_base64":"eA==","data":null|};
     body {|,"datacontenttype":42|};body {|,"secretKey":"x"|};body {|,"extension":{}|}];
  List.iter (fun attrs -> check bool "invalid attributes" true (Result.is_error (decode ~body:(body "") attrs)))
    [("ce-datacontenttype","text/plain")::binary; ("CE-ID","01")::binary;
      ("ce-subject","%c0%a0")::binary; ("ce-subject","%")::binary;
      ("ce-subject","line%0Afeed")::binary; ("ce-source","/team/B")::headers;
      ("content-type","application/json")::headers; ["content-type","application/cloudevents-batch+json"];
      ("ce-data","not-the-body")::binary];
  check bool "corrupt retained context" true (Result.is_error (E.restore {|["binary",{}]|}))

let strict_attributes () =
  let extra = body {|,"priority":1,"active":false,"datacontenttype":"text/plain","data":"x"|} in
  let repeated = ("ce-priority","1")::("ce-active","false")::headers in
  let _, event = ok (structured ~headers:repeated extra) in
  check bool "header repeats preserve original types" true
    (member "active" event = `Bool false && member "priority" event = `Int 1);
  check bool "noncanonical repeated integer" true
    (Result.is_error (structured ~headers:(("ce-priority","01")::headers) extra));
  let read mime bytes = ok (decode ~body:bytes (("content-type",mime)::binary)) |> snd in
  check bool "UTF-16 stays opaque even for coincidentally UTF-8 bytes" true
    (member "data_base64" (read "text/plain; charset=utf-16le" "A\000") = `String "QQA=");
  check bool "JSON subtype" true (member "data" (read "text/json" "0") = `Int 0);
  check bool "quoted parameter" true
    (member "data" (read {|text/plain; charset="utf-8"; profile="a;b"|} "한글") = `String "한글");
  let uri source = Printf.sprintf {|{"id":"x","type":"x","specversion":"1.0","source":%S}|} source in
  List.iter (fun source -> ignore (ok (structured (uri source))))
    ["https://[::1]:8080/topic"; "urn:studio:signal"; "../project:read"; "scope"; "/a%20b"; "#origin"];
  List.iter (fun source -> check bool source true (Result.is_error (structured (uri source))))
    ["1:bad";"/bad[path";"//[broken";"https://host:abc/path";"/foo%2";":empty"];
  ignore (ok (structured (body {|,"time":"2026-01-01t12:00:00z","data":"https://example.org//"|})));
  List.iter (fun extra -> check bool "invalid metadata or data" true
    (Result.is_error (structured (body extra))))
    [{|,"dataschema":"1:bad"|};{|,"time":"2026-01-01T12:00:00+0900"|};
     {|,"datacontenttype":"text/plain","data":false|};{|,"datacontenttype":"text/plain","data":{}|};
     {|,"datacontenttype":"text/plain; charset"|};{|,"datacontenttype":"text/plain; charset=\"oops" |};
     {|/*comment*/|}];
  check bool "invalid binary JSON" true
    (Result.is_error (decode ~body:"true /*comment*/" (("content-type","application/json")::binary)))

let cases = [
  test_case "explicit content types, URI references and canonical headers" `Quick strict_attributes;
  test_case "occurrence, source identity and context round trip" `Quick same_event;
  test_case "typed JSON, opaque bytes and missing values" `Quick payloads;
  test_case "malformed events and ambiguous transport" `Quick invalid;
]
