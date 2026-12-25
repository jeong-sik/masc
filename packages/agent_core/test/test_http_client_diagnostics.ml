open Agent_core_test_deps
open Llm_provider
open Yojson.Safe.Util

(* What one refused request leaves in the log: the JSON of every line the
   profile wrote. *)
let profiles
      ?(code = 400)
      ?(request_headers = [ "content-type", "application/json" ])
      ?(request_body = {|{"model":"m","messages":[]}|})
      ?(response_body = "")
      ()
  =
  let captured = ref [] in
  Diag.with_sink
    (fun _level ~ctx:_ message -> captured := message :: !captured)
    (fun () ->
       Http_client_diagnostics.profile_opaque_client_error
         ~url:"https://example.test/v1/chat/completions"
         ~code
         ~resp_headers:(Http.Header.of_list [ "server", "cloudflare" ])
         ~request_headers
         ~request_body
         ~response_body);
  List.rev_map Yojson.Safe.from_string !captured
;;

let profile ?request_headers ?request_body () =
  match profiles ?request_headers ?request_body () with
  | [ json ] -> json
  | [] | _ :: _ :: _ -> failwith "an empty 400 leaves exactly one profile"
;;

let shape body = profile ~request_body:body () |> member "request_shape"
let count ~code response_body = List.length (profiles ~code ~response_body ())
let mentions text json = 
  Agent_core_strings.contains_substring ~haystack:(Yojson.Safe.to_string json) ~needle:text
;;

let gate =
  [ holds "a body that names the cause is the diagnosis" (fun () ->
      count ~code:429 {|{"error":"Rate limited: weekly usage limit reached"}|} = 0
      && count ~code:400 {|{"error":{"message":"invalid tool schema","code":400}}|} = 0)
  ; holds "a 4xx body that names no cause is profiled once" (fun () ->
      List.for_all
        (fun (code, body) -> count ~code body = 1)
        [ 400, ""
        ; 400, "Bad Request"
        ; 429, ""
        ; 400, {|{"detail":null}|}
        ; 400, {|{"error":""}|}
        ; 400, {|{"error":{"message":" "}}|}
        ])
  ; holds "only a 4xx is profiled" (fun () -> count ~code:502 "" = 0 && count ~code:200 "" = 0)
  ]
;;

let shapes =
  [ holds "a body that is not JSON is reported, not raised" (fun () ->
      member "parseable" (shape "Bad Request") = `Bool false)
  ; holds "the shape names the fields and leaves the text out" (fun () ->
      let profile =
        shape
          {|{"model":"deepseek-v4-flash","messages":[{"role":"system","content":"secret prompt"},{"role":"user","content":"private"}],"tools":[{"type":"function"}],"response_format":{"type":"json_schema"},"reasoning_effort":"high","thinking":{"type":"enabled"},"unexpected_knob":"leak-me"}|}
      in
      member "model" profile = `String "deepseek-v4-flash"
      && member "message_count" profile = `Int 2
      && member "message_roles" profile = `List [ `String "system"; `String "user" ]
      && member "response_format_type" profile = `String "json_schema"
      && member "reasoning_effort" profile = `String "high"
      && member "thinking_present" profile = `Bool true
      && member "max_tokens_present" profile = `Bool false
      (* A misspelled field is what a provider refuses, so its name is shown. *)
      && List.mem (`String "unexpected_knob") (to_list (member "top_level_keys" profile))
      && not (List.exists (fun text -> mentions text profile) [ "secret prompt"; "private"; "leak-me" ]))
  ; holds "absent, null and wrongly typed fields stay three facts" (fun () ->
      let effort body = member "reasoning_effort" (shape body) in
      let messages body = member "message_count" (shape body) in
      effort {|{"model":"m"}|} = `String "<absent>"
      && effort {|{"reasoning_effort":null}|} = `String "<null>"
      && effort {|{"reasoning_effort":3}|} = `String "<non-string>"
      && messages {|{"model":"m"}|} = `String "<absent>"
      && messages {|{"messages":[]}|} = `Int 0
      && messages {|{"messages":"oops"}|} = `String "<non-list>"
      && member "message_roles" (shape {|{"messages":"oops"}|}) = `Null)
  ; holds "the containers of the other wires are counted too" (fun () ->
      let gemini =
        shape
          {|{"contents":[{"role":"user"},{"role":"model"}],"tools":[{"functionDeclarations":[{"name":"a"},{"name":"b"},{"name":"c"}]}]}|}
      in
      let responses = shape {|{"input":[{"type":"message"}],"tools":[{"type":"function"}]}|} in
      member "contents_count" gemini = `Int 2
      && member "tool_count" gemini = `Int 1
      && member "tool_first_inner_count" gemini = `Int 3
      && member "input_count" responses = `Int 1
      && member "tool_first_inner_count" responses = `String "<n/a>")
  ; holds "a body with media in it is measured, not parsed" (fun () ->
      let body = {|{"x":"|} ^ String.make 100_000 'a' ^ {|"}|} in
      let profile = shape body in
      member "skipped_oversized" profile = `Bool true
      && member "body_bytes" profile = `Int (String.length body))
  ; holds "a key sent twice is named with its count" (fun () ->
      member "duplicate_keys" (shape {|{"model":"a","model":"b","stream":true}|})
      = `List [ `Assoc [ "name", `String "model"; "count", `Int 2 ] ]
      && member "duplicate_keys" (shape {|{"model":"a","stream":true}|}) = `List [])
  ]
;;

(* An edge refuses one header line that is too long, whatever the total is. *)
let headers =
  let largest request_headers =
    let json = profile ~request_headers () in
    ( json |> member "max_single_header_bytes" |> to_int
    , json |> member "cdn_per_header_limit_bytes" |> to_int )
  in
  [ holds "the largest header line is measured, not the total" (fun () ->
      let many, limit =
        largest (List.init 20 (fun i -> Printf.sprintf "x-h%d" i, String.make 500 'y'))
      in
      let one, _ = largest [ "x-big", String.make 9000 'x' ] in
      many < limit && one > limit)
  ; holds "header values stay out of the log" (fun () ->
      not (mentions "Bearer x" (profile ~request_headers:[ "authorization", "Bearer x" ] ())))
  ]
;;

let suites =
  [ "opaque 4xx gate", gate; "opaque 4xx request shape", shapes; "opaque 4xx headers", headers ]
;;
