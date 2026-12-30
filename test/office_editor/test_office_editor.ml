module O = Office_editor

let key = String.init 32 (fun at -> Char.chr (at + 1))

let secret =
  match O.Secret.of_string key with
  | Some secret -> secret
  | None -> failwith "a 32-byte secret is long enough"
;;

let origin text =
  match O.Origin.of_string text with
  | Ok origin -> origin
  | Error detail -> failwith detail
;;

let masc = origin "http://masc.internal:8935"
let editor = origin "http://127.0.0.1:8080"

let edit : O.edit =
  { document = Agent_core_sha256.digest_string "a workbook"
  ; key = "key-1"
  ; title = "예산.xlsx"
  ; editor_name = "Member"
  }
;;

let ticket = O.ticket ~secret edit

(* A token the way the editor's server writes one, signed here without the
   module under test. *)
let token ?(key = key) content =
  let encoded = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet in
  let text = encoded {|{"alg":"HS256","typ":"JWT"}|} ^ "." ^ encoded content in
  Some
    ("Bearer " ^ text ^ "." ^ encoded Digestif.SHA256.(to_raw_string (hmac_string ~key text)))
;;

let from_editor payload = token (Printf.sprintf {|{"payload":%s}|} payload)

let admitted = function
  | Ok (admitted : O.edit) ->
    if Agent_core_sha256.equal admitted.document edit.document then "this file" else "another file"
  | Error refusal -> O.refusal_to_string refusal
;;

let reads ~authorization = admitted (O.admit_read ~secret ~masc ~authorization ~ticket)

let told = function
  | Ok (_, O.Being_edited) -> "being edited"
  | Ok (_, O.Closed_unchanged) -> "closed unchanged"
  | Ok (_, O.Saved { file; still_open }) ->
    Printf.sprintf "saved %s, still open %b" (Uri.to_string file) still_open
  | Ok (_, O.Not_saved { still_open }) -> Printf.sprintf "not saved, still open %b" still_open
  | Error refusal -> O.refusal_to_string refusal
;;

let hears payload =
  told (O.news ~secret ~editor ~authorization:(from_editor payload) ~ticket)
;;

let refused refusal = O.refusal_to_string refusal
let same = Alcotest.(check string)

let file_of ticket =
  Printf.sprintf {|{"url":"http://masc.internal:8935/api/v1/office-editor/documents/%s"}|} ticket
;;

let own_file = file_of ticket

let the_editor_reads_its_file () =
  same "this file" "this file" (reads ~authorization:(from_editor own_file));
  same
    "the file of another ticket"
    (refused O.Another_document)
    (reads ~authorization:(from_editor (file_of (O.ticket ~secret { edit with key = "key-2" }))))
;;

(* A restart of masc keeps nothing in memory, and the edit goes on. *)
let a_ticket_carries_its_edit () =
  match O.edit_of_ticket ~secret ticket with
  | Error refusal -> Alcotest.fail (O.refusal_to_string refusal)
  | Ok read ->
    same "the key" edit.key read.key;
    same "the title" edit.title read.title;
    same "who edits" edit.editor_name read.editor_name;
    same
      "the workbook"
      (Agent_core_sha256.to_hex edit.document)
      (Agent_core_sha256.to_hex read.document)
;;

let a_ticket_of_someone_else_opens_nothing () =
  let opened ticket = admitted (O.edit_of_ticket ~secret ticket) in
  let other_secret =
    match O.Secret.of_string (String.make 32 'x') with
    | Some secret -> secret
    | None -> failwith "a 32-byte secret is long enough"
  in
  let body, proof =
    match String.split_on_char '.' ticket, String.split_on_char '.' (O.ticket ~secret { edit with key = "key-2" }) with
    | [ body; _ ], [ _; proof ] -> body, proof
    | _, _ -> failwith "a ticket has two parts"
  in
  same "another secret" (refused O.Not_a_ticket) (opened (O.ticket ~secret:other_secret edit));
  same "the proof of another edit" (refused O.Not_a_ticket) (opened (body ^ "." ^ proof));
  same "no proof" (refused O.Not_a_ticket) (opened body)
;;

let others_read_nothing () =
  let other_key = String.make 32 'x' in
  same "no token" (refused O.Unsigned) (reads ~authorization:None);
  same
    "another secret"
    (refused O.Wrong_signature)
    (reads ~authorization:(token ~key:other_key (Printf.sprintf {|{"payload":%s}|} own_file)))
;;

(* The browser holds this token: it opens the editor and does nothing else. *)
let a_configuration_is_no_pass () =
  match O.configuration ~secret ~masc edit with
  | `Assoc fields ->
    (match List.assoc_opt "token" fields with
     | Some (`String token) ->
       let authorization = Some ("Bearer " ^ token) in
       same "reading" (refused O.Not_from_the_editor) (reads ~authorization);
       same
         "saving"
         (refused O.Not_from_the_editor)
         (told (O.news ~secret ~editor ~authorization ~ticket))
     | Some _ | None -> Alcotest.fail "the configuration carries no token")
  | _ -> Alcotest.fail "the configuration is not an object"
;;

let saved_at url status = Printf.sprintf {|{"key":"key-1","status":%d,"url":"%s"}|} status url

let the_file_comes_from_the_known_editor () =
  same
    "the path and query of the message, at the editor masc knows"
    "saved http://127.0.0.1:8080/cache/files/a/output.xlsx?md5=x&expires=1, still open true"
    (hears (saved_at "http://elsewhere.example/cache/files/a/output.xlsx?md5=x&expires=1" 6));
  same
    "a user name in the message goes nowhere"
    "saved http://127.0.0.1:8080/output.xlsx, still open false"
    (hears (saved_at "http://name:word@elsewhere.example:99/output.xlsx" 2));
  same
    "an address without a path of its own"
    (refused (O.Unreadable "it names no saved file"))
    (hears (saved_at "x:@elsewhere.example/a" 2))
;;

let each_status_has_one_meaning () =
  let status number = hears (Printf.sprintf {|{"key":"key-1","status":%d}|} number) in
  same "1" "being edited" (status 1);
  same "3" "not saved, still open false" (status 3);
  same "4" "closed unchanged" (status 4);
  same "7" "not saved, still open true" (status 7);
  same "5" (refused (O.Unreadable "status 5 has no meaning here")) (status 5);
  same "a save without a file" (refused (O.Unreadable "it names no saved file")) (status 2)
;;

let another_edit_is_not_this_one () =
  same
    "the same secret, another key"
    (refused O.Another_edit)
    (hears {|{"key":"key-2","status":4}|})
;;

let a_server_and_nothing_more () =
  let read text = Result.is_ok (O.Origin.of_string text) in
  let check = Alcotest.(check bool) in
  check "a host and a port" true (read "http://office.localhost:8080");
  check "https" true (read "https://office.example.org");
  check "a path" false (read "https://office.example.org/editor");
  check "a user name" false (read "http://name@office.localhost:8080");
  check "a query" false (read "http://office.localhost:8080?a=1");
  check "another scheme" false (read "file:///etc/hosts")
;;

let a_short_secret_is_refused () =
  Alcotest.(check bool) "31 bytes" true (Option.is_none (O.Secret.of_string (String.make 31 'a')))
;;

let () =
  let case name run = Alcotest.test_case name `Quick run in
  Alcotest.run
    "office_editor"
    [ ( "reading"
      , [ case "the editor's server reads the file of its ticket" the_editor_reads_its_file
        ; case "nobody else reads it" others_read_nothing
        ; case "a ticket carries its edit" a_ticket_carries_its_edit
        ; case "a ticket of someone else opens nothing" a_ticket_of_someone_else_opens_nothing
        ; case "a browser's configuration is no pass" a_configuration_is_no_pass
        ] )
    ; ( "news"
      , [ case "the saved file comes from the known editor" the_file_comes_from_the_known_editor
        ; case "each status has one meaning" each_status_has_one_meaning
        ; case "another edit is not this one" another_edit_is_not_this_one
        ] )
    ; ( "settings"
      , [ case "an address names a server and nothing more" a_server_and_nothing_more
        ; case "a short secret is refused" a_short_secret_is_refused
        ] )
    ]
;;
