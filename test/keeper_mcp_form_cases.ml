open Alcotest
module Form = Masc.Keeper_mcp_form
module Input = Mcp_client_input
let json = Yojson.Safe.from_string
let redact s = if s = "fixture-private" then "[REDACTED]" else s
let form requested_schema = { Input.message = "Publish?"; requested_schema }
let prepare schema = Form.prepare ~redact (Input.Forms [form (json schema)])
let schema = {|
  {"type":"object","properties":{
      "text":{"type":"string","minLength":1,"maxLength":2},
      "amount":{"type":"number","minimum":0,"maximum":10,"default":0},
      "urgent":{"type":"boolean","default":false},
      "revision":{"type":"integer","minimum":0},
      "author":{"type":"string","enum":["A","B"],"enumNames":["Ana","Bo"]},
      "color":{"type":"string","oneOf":[{"const":"r","title":"Red"}]},
      "stage":{"type":"array","items":{"type":"string","enum":["plan","act"]},"maxItems":1},
      "labels":{"type":"array","items":{"anyOf":[{"const":"a","title":"Admin"}]},"default":["a"]},
      "day":{"type":"string","format":"date"}
    },"required":["urgent","amount"]}
|}

let normalized () =
  let t = Result.get_ok (prepare schema) in
  let open Yojson.Safe.Util in
  let fields = Form.view t |> member "forms" |> index 0 |> member "fields" |> to_list in
  let get name = List.find (fun f -> member "name" f = `String name) fields in
  check string "legacy label" "Ana" (get "author" |> member "options" |> index 0 |> member "title" |> to_string);
  check bool "false default" false (get "urgent" |> member "default" |> to_bool);
  check int "zero default" 0 (get "amount" |> member "default" |> to_int);
  let content = json {|{"text":"한글","amount":0,"urgent":false,"author":"A","labels":["a"],"stage":[],"day":"2028-02-29"}|} in
  let accepted = `List [`Assoc ["action", `String "accept"; "content", content]] in
  (match Form.answer ~redact t accepted with
   | Ok (Input.Replies [{action=Accept; content=Some fields}]) ->
      check bool "no omitted optional values added" true (Yojson.Safe.equal content (`Assoc fields))
   | _ -> fail "valid form rejected");
  check bool "never expose values that need masking" true
    (Result.is_error (prepare {|{"type":"object","properties":{"note":{"type":"string","default":"fixture-private"}}}|}))

let invalid_content () =
  let t = Result.get_ok (prepare schema) in
  let refuse content =
    let answers = `List [`Assoc ["action", `String "accept"; "content", json content]] in
    check bool "invalid contents" true (Result.is_error (Form.answer ~redact t answers)) in
  refuse {|{"amount":0}|};
  refuse {|{"amount":0,"urgent":false,"urgent":true}|};
  List.iter (fun field ->
    refuse ({|{"urgent":false,"amount":0,|} ^ field ^ "}"))
    [{|"extra":true|}; {|"author":"Ana"|}; {|"labels":["b"]|}; {|"labels":["a","a"]|};
     {|"color":"Red"|}; {|"stage":["act","plan"]|}; {|"revision":1.1|}; {|"text":"한글자"|};
     {|"day":"2026-02-29"|}; {|"revision":9007199254740992|}];
  refuse {|{"amount":-1,"urgent":false}|};
  refuse {|{"amount":0,"urgent":null}|};
  let free = Result.get_ok (prepare {|{"type":"object","properties":{"note":{"type":"string"}}}|}) in
  check bool "private value rejected" true
    (Result.is_error (Form.answer ~redact free (json {|[{"action":"accept","content":{"note":"fixture-private"}}]|})))

let unsupported () =
  List.iter (fun field ->
    let schema = {|{"type":"object","properties":{|} ^ field ^ "}}" in
    check bool "cannot show ambiguous or unsafe form" true (Result.is_error (prepare schema)))
    [{|"key":{"type":"object"}|}; {|"password":{"type":"string"}|};
     {|"name":{"type":"string","title":"API key"}|};
     {|"user":{"type":"string","default":false}|};
     {|"roles":{"type":"array","items":{"type":"string"}}|};
     {|"one":{"type":"string","enum":["a","a"]}|};
     {|"one":{"type":"string","enum":["a","b"],"enumNames":["A"]}|};
     {|"one":{"type":"string","enum":["a"],"oneOf":[{"const":"b","title":"B"}]}|};
     {|"day":{"type":"string","format":"date","maxLength":9}|};
     {|"day":{"type":"string","format":"date","minLength":11}|};
     {|"day":{"type":"string","format":"date-time","minLength":21,"maxLength":21}|};
     {|"n":{"type":"number","minimum":2,"maximum":1}|};
     {|"n":{"type":"integer","minimum":0.1,"maximum":0.2}|};
     {|"n":{"type":"integer","minimum":-1.9,"maximum":-1.1}|};
     {|"items":{"type":"array","minItems":2,"items":{"type":"string","enum":["a"]}}|};
     {|"items":{"type":"array","minItems":2,"items":{"anyOf":[{"const":"a","title":"A"}]}}|};
     {|"a":{"type":"string","type":"boolean"}|};
     {|"a":{"type":"string","pattern":"[ABC]" }|}];
  check bool "required field absent" true (Result.is_error (prepare {|{"type":"object","properties":{},"required":["missing"]}|}))

let formats () =
  let check_field format value valid =
    let schema default =
      `Assoc ["type",`String "object"; "properties",`Assoc [
        "one",`Assoc (["type",`String "string";"format",`String format] @ default)]] in
    let prepare default = Form.prepare ~redact (Input.Forms [form (schema default)]) in
    check bool "default" valid (Result.is_ok (prepare ["default", `String value]));
    let reply = `List [`Assoc ["action",`String "accept"; "content",`Assoc ["one",`String value]]] in
    check bool "operator response" valid
      (Result.is_ok (Form.answer ~redact (Result.get_ok (prepare [])) reply))
  in
  List.iter (fun addr -> check_field "email" addr false) ["a@"; "a@b..c"; "a..b@c"; "@b"; "a@-b.co"; "x@y."];
  check_field "email" "a.b+work@site.example" true;
  List.iter (fun uri -> check_field "uri" uri false)
    ["https:///path"; "https://site.example:abc"; "https://[::1]junk"; "git+ssh://site:bad";
     "1bad:example"; "a_b:example"; "%61:example"; "//missing"; "https://a/%ab%zz"; "https://a b"; "https://user:pass@site.example"];
  List.iter (fun value -> check_field "uri" value true)
    ["urn:test:user"; "HTTPS://[::1]:8443/path?u=a@b"; "mailto:a@b"; "file:///tmp/a"];
  check_field "uri" "git+ssh://example.org/project" true;
  check_field "uri" "https://site.example/q?q=%21" true;
  check bool "fractional limits admit integer 1" true
    (Result.is_ok (prepare {|{"type":"object","properties":{"n":{"type":"integer","minimum":0.1,"maximum":1.5}}}|}))

let confirmation () =
  let plain = form (json {|{"type":"object","properties":{}}|}) in
  let t = Form.prepare ~redact (Input.Forms [plain; plain]) |> Result.get_ok in
  let check_reply expected body =
    check bool "whole decision" expected (Result.is_ok (Form.answer ~redact t (json body))) in
  check_reply true {|[{"action":"accept","content":{}},{"action":"decline"}]|};
  check_reply true {|[{"action":"cancel"},{"action":"cancel"}]|};
  check_reply false {|[{"action":"decline","content":{}},{"action":"decline"}]|};
  check_reply false {|[{"action":"decline","action":"accept"},{"action":"decline"}]|};
  check_reply false {|[{"action":"accept","content":{}}]|};
  let state = Form.prepare ~redact Input.State_only |> Result.get_ok in
  check bool "explicit resume only" true (Form.answer ~redact state (`String "resume") = Ok Input.Resume);
  check bool "no inferred resume from empty list" true (Result.is_error (Form.answer ~redact state (`List [])))

let cases = "operator forms", [
  test_case "flat choices, defaults and exact explicit answers" `Quick normalized;
  test_case "server validates every response" `Quick invalid_content;
  test_case "unsupported forms never become empty confirmation" `Quick unsupported;
  test_case "format constraints on defaults and submissions" `Quick formats;
  test_case "distinct explicit decisions and state-only continuation" `Quick confirmation;
]
