(* Web Push stage 2b of
   docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md: what
   the teller sends when a wait begins, to whom, and what each answer of the
   push service does to the subscription. The push service is a function that
   records the request; the subscription is RFC 8291 Appendix A's browser, so
   a test can decrypt what was sent. *)

module Waiting = Server_operator_waiting
module Store = Web_push_subscription_store
module Dh = Mirage_crypto_ec.P256.Dh

let ok_or_fail to_string = function
  | Ok value -> value
  | Error error -> Alcotest.fail (to_string error)
;;

let octets text = ok_or_fail Fun.id (Web_push_base64url.decode text)

(* RFC 8291 Appendix A: the browser's key pair and auth secret. *)
let ua_public = octets "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
let ua_private = octets "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"
let auth_secret = octets "BTBZMqHH6r4Tts7J_aSIgg"

let keys () =
  ok_or_fail Web_push_encryption.subscription_key_error_to_string
    (Web_push_encryption.subscription_keys ~p256dh:ua_public ~auth:auth_secret)
;;

let hmac ~key message = Digestif.SHA256.(to_raw_string (hmac_string ~key message))

(* The browser's side of RFC 8291 section 3.4, written out again here so the
   check does not lean on the code it checks. *)
let decrypt body =
  let salt = String.sub body 0 16 in
  let key_id_length = Char.code body.[20] in
  let as_public = String.sub body 21 key_id_length in
  let record_at = 21 + key_id_length in
  let record = String.sub body record_at (String.length body - record_at) in
  let secret, (_ : string) = ok_or_fail (Format.asprintf "%a" Mirage_crypto_ec.pp_error) (Dh.secret_of_octets ua_private) in
  let ecdh = ok_or_fail (Format.asprintf "%a" Mirage_crypto_ec.pp_error) (Dh.key_exchange secret as_public) in
  let prk_key = hmac ~key:auth_secret ecdh in
  let ikm = hmac ~key:prk_key ("WebPush: info\000" ^ ua_public ^ as_public ^ "\001") in
  let prk = hmac ~key:salt ikm in
  let cek = String.sub (hmac ~key:prk "Content-Encoding: aes128gcm\000\001") 0 16 in
  let nonce = String.sub (hmac ~key:prk "Content-Encoding: nonce\000\001") 0 12 in
  match
    Mirage_crypto.AES.GCM.authenticate_decrypt ~key:(Mirage_crypto.AES.GCM.of_secret cek) ~nonce record
  with
  | None -> Alcotest.fail "the body does not decrypt with the subscription's keys"
  | Some padded ->
    let length = String.length padded in
    Alcotest.(check char) "last record delimiter" '\002' padded.[length - 1];
    String.sub padded 0 (length - 1)
;;

(* Each case runs in a fresh folder under its own event loop: the teller sends
   from fibers. *)
let in_dir run =
  let dir = Filename.temp_dir "masc-web-push-send" "" in
  Fun.protect
    ~finally:(fun () ->
      try Fs_compat.remove_tree dir with
      | (Sys_error _ | Unix.Unix_error _) as error ->
        prerr_endline ("test_web_push_send: temp dir left behind: " ^ Printexc.to_string error))
    (fun () -> Eio_main.run @@ fun env -> run ~env dir)
;;

let fcm_endpoint = "https://fcm.googleapis.com/fcm/send/abc"
let admin_account = "admin-1"

let current_key_id dir =
  Web_push_vapid.key_id (ok_or_fail Web_push_key_store.error_to_string (Web_push_key_store.load_or_create ~dir))
;;

let save ~dir ?(endpoint = fcm_endpoint) ?(account = admin_account) ?key_id () =
  let key_id = match key_id with Some key_id -> key_id | None -> current_key_id dir in
  ok_or_fail Store.error_to_string
    (Store.save ~dir
       (ok_or_fail Web_push_vapid.audience_error_to_string (Web_push_subscription.endpoint_of_string endpoint))
       (keys ()) ~account ~key_id ~saved_at:0.)
;;

let listed_ids dir =
  List.map
    (fun (subscription : Web_push_subscription.t) -> subscription.id)
    (ok_or_fail Store.error_to_string (Store.list ~dir))
;;

type request =
  { endpoint : string
  ; headers : (string * string) list
  ; body : string
  }

let recording ?(answer = fun (_ : string) -> Server_web_push.Status 201) () =
  let requests = ref [] in
  let post ~endpoint ~headers ~body =
    let endpoint = Web_push_subscription.endpoint_to_string endpoint in
    requests := { endpoint; headers; body } :: !requests;
    answer endpoint
  in
  requests, post
;;

let admins_only account = if String.equal account admin_account then Server_web_push.Admin else Server_web_push.Not_admin
let fixed_now = 1_766_000_000.
let question = Waiting.Question { ask_id = "ask-1"; keeper_name = "keeper-a"; prompts = [ "Which way?" ] }

let teller ?(admin_of = admins_only) ?(now = fun () -> fixed_now) ~dir post =
  Server_web_push.teller ~dir ~post ~admin_of ~now
;;

let header name (request : request) =
  match List.assoc_opt name request.headers with
  | Some value -> value
  | None -> Alcotest.failf "no %s header" name
;;

let test_a_began_wait_is_one_readable_request () =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let (_ : Web_push_subscription.t) = save ~dir () in
  let requests, post = recording () in
  teller ~dir post (Waiting.Began question);
  match !requests with
  | [ request ] ->
    Alcotest.(check string) "endpoint" fcm_endpoint request.endpoint;
    Alcotest.(check string) "TTL" "86400" (header "TTL" request);
    Alcotest.(check string) "Urgency" "high" (header "Urgency" request);
    Alcotest.(check string) "Topic" (Waiting.notice question).topic (header "Topic" request);
    Alcotest.(check int) "Topic fits Apple's 32" 32 (String.length (header "Topic" request));
    Alcotest.(check string) "Content-Encoding" "aes128gcm" (header "Content-Encoding" request);
    let key = ok_or_fail Web_push_key_store.error_to_string (Web_push_key_store.load_or_create ~dir) in
    let authorization = header "Authorization" request in
    Alcotest.(check bool) "vapid scheme with the server key" true
      (String.starts_with ~prefix:"vapid t=" authorization
       && String.ends_with ~suffix:(", k=" ^ Web_push_vapid.application_server_key key) authorization);
    let json = Yojson.Safe.from_string (decrypt request.body) in
    let field name = Yojson.Safe.Util.(to_string (member name json)) in
    Alcotest.(check string) "source" "asks" (field "source");
    Alcotest.(check string) "path" "/work/inbox/ask-1?keeper=keeper-a" (field "path");
    Alcotest.(check string) "title" "Question from keeper-a" (field "title");
    Alcotest.(check string) "body" "Which way?" (field "body")
  | sent -> Alcotest.failf "%d requests, not 1" (List.length sent)
;;

let test_an_ended_wait_sends_nothing () =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let (_ : Web_push_subscription.t) = save ~dir () in
  let requests, post = recording () in
  teller ~dir post (Waiting.Ended question);
  Alcotest.(check int) "requests" 0 (List.length !requests)
;;

let test_each_answer_keeps_or_removes () =
  List.iter
    (fun (answer, kept) ->
      in_dir
      @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
      let saved = save ~dir () in
      let (_ : request list ref), post = recording ~answer:(fun (_ : string) -> answer) () in
      teller ~dir post (Waiting.Began question);
      let label =
        match answer with
        | Server_web_push.Status status -> string_of_int status
        | Server_web_push.No_response detail -> detail
        | Server_web_push.Refused_host refusal ->
          Outbound_address.host_refusal_to_string refusal
      in
      Alcotest.(check (list string)) label (if kept then [ saved.id ] else []) (listed_ids dir))
    Server_web_push.
      [ Status 404, false
      ; Status 410, false
      ; Status 401, true
      ; Status 403, true
      ; Status 500, true
      ; No_response "no answer", true
      ]
;;

let test_only_current_administrators_are_sent_to () =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let admin = save ~dir ~endpoint:"https://fcm.googleapis.com/fcm/send/admin" () in
  let (_ : Web_push_subscription.t) =
    save ~dir ~endpoint:"https://fcm.googleapis.com/fcm/send/worker" ~account:"worker-1" ()
  in
  let (_ : Web_push_subscription.t) =
    save ~dir ~endpoint:"https://fcm.googleapis.com/fcm/send/old-key" ~key_id:"an-old-key" ()
  in
  let unknown = save ~dir ~endpoint:"https://fcm.googleapis.com/fcm/send/unknown" ~account:"unread-1" () in
  let admin_of account =
    if String.equal account "unread-1" then Server_web_push.Unknown "zone not read" else admins_only account
  in
  let requests, post = recording () in
  teller ~admin_of ~dir post (Waiting.Began question);
  Alcotest.(check (list string)) "sent to"
    [ "https://fcm.googleapis.com/fcm/send/admin" ]
    (List.map (fun request -> request.endpoint) !requests);
  Alcotest.(check (list string)) "kept" [ admin.id; unknown.id ] (listed_ids dir)
;;

(* [installation] after an administrator disabled its worker and the record of
   that could not be appended: the log is read-only while the zone writes it,
   so the store keeps an intent no record follows, and the next start holds
   the person. *)
let with_held_worker (installation : Masc_test_rbac_fixture.t) check =
  let body =
    Result.get_ok
      (Authz_principal_event.to_body
         (Authz_principal_event.Disabled { user_id = installation.worker_user_id }))
  in
  let author =
    Authz_records.Author.Authenticated (Authz_types.Principal.Human installation.admin_user_id)
  in
  Unix.chmod installation.log_path 0o400;
  Fun.protect
    ~finally:(fun () -> Unix.chmod installation.log_path 0o600)
    (fun () ->
      match
        Authz_zone.commit installation.zone
          { Authz_zone.author; kind = Authz_record.Kind.Principal; body }
      with
      | Ok (_ : Authz_zone.committed) -> Alcotest.fail "the read-only log took the record"
      | Error (_ : Authz_zone.error) -> ());
  let zone =
    ok_or_fail Authz_zone.open_error_to_string
      (Authz_zone.open_at_start ~changes:None ~now_ms:installation.now_ms ~log_path:installation.log_path
         ~store_path:installation.store_path)
  in
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Multi_account
       { zone
       ; base_path = installation.base_path
       ; now = (fun () -> Float.of_int (installation.now_ms ()) /. 1000.)
       })
    check
;;

let test_a_held_administrator_is_sent_nothing () =
  (* The superuser writes a read-only file. *)
  if Unix.geteuid () = 0 then Alcotest.skip ();
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  Masc_test_rbac_fixture.with_fixture
  @@ fun installation ->
  let account = Authz_types.User_id.to_string installation.worker_user_id in
  let saved = save ~dir ~account () in
  let requests, post = recording () in
  let sent_in label expected =
    requests := [];
    teller ~admin_of:Server_web_push.zone_admin_of ~dir post (Waiting.Began question);
    Alcotest.(check int) label expected (List.length !requests)
  in
  (match Masc_test_rbac_fixture.grant_worker_admin installation with
   | Ok (_ : Authz_zone.committed) -> ()
   | Error error -> Alcotest.fail (Authz_zone.error_detail error));
  sent_in "an administrator is sent the question" 1;
  with_held_worker installation (fun () ->
    sent_in "a held administrator is not" 0;
    Alcotest.(check (list string)) "and the subscription is kept" [ saved.id ] (listed_ids dir))
;;

let test_a_token_is_reused_until_an_hour_is_left () =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let (_ : Web_push_subscription.t) = save ~dir () in
  let at = ref fixed_now in
  let requests, post = recording () in
  let tell = teller ~now:(fun () -> !at) ~dir post in
  let authorization_after seconds =
    at := fixed_now +. seconds;
    tell (Waiting.Began question);
    header "Authorization" (List.hd !requests)
  in
  let first = authorization_after 0. in
  Alcotest.(check string) "an hour later, the same token" first (authorization_after 3600.);
  Alcotest.(check bool) "with less than an hour left, a new one" false
    (String.equal first (authorization_after ((11. *. 3600.) +. 1.)))
;;

let push_question ~keeper_name prompt =
  Waiting.Question { ask_id = "ask-2"; keeper_name; prompts = [ prompt ] }
;;

let receive ~dir item =
  let requests, post = recording () in
  teller ~dir post (Waiting.Began item);
  match !requests with
  | [ request ] ->
    let text = decrypt request.body in
    let size = String.length text in
    Alcotest.(check bool) "fits one push" true (size <= Web_push_encryption.max_plaintext_bytes);
    size, Yojson.Safe.from_string text
  | sent -> Alcotest.failf "%d requests, expected one" (List.length sent)
;;

let test_display_arguments () =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let (_ : Web_push_subscription.t) = save ~dir () in
  let check_notice item expected =
    let _, json = receive ~dir item in
    let notice = Waiting.notice item in
    let field name = Yojson.Safe.Util.(to_string (member name json)) in
    Alcotest.(check string) "same path" notice.path (field "path");
    Alcotest.(check string) "same title" notice.title (field "title");
    Alcotest.(check string) "same body" notice.body (field "body");
    let labels = Yojson.Safe.Util.member "labels" json in
    Alcotest.(check bool) "only the display arguments" true (Yojson.Safe.equal expected labels)
  in
  check_notice question (`Assoc [ "keeper", `String "keeper-a" ]);
  check_notice
    (Waiting.Installation_question { declaration_id = "test"; ask_id = "two"; title = "회의"; count = 2 })
    (`Assoc [ "count", `Int 2 ]);
  let approval_id = "held" and keeper_name = "윤" and tool_name = "publish" in
  let tool = [ "keeper", `String keeper_name; "tool", `String tool_name ] in
  check_notice (Waiting.Held_tool_call { approval_id; keeper_name; tool_name }) (`Assoc tool);
  List.iter
    (fun (reason, phase) ->
      check_notice (Waiting.Gate_request { approval_id; keeper_name; tool_name; reason })
        (`Assoc (("phase", `String phase) :: tool)))
    [ Masc.Keeper_gate_person.Queued, "queued"
    ; Masc.Keeper_gate_person.Human_required, "human_required"
    ; Masc.Keeper_gate_person.Blocked, "blocked"
    ];
  check_notice (Waiting.Goal_confirmation { goal_id = "goal"; title = "요약" }) `Null
;;

let test_labels_do_not_displace_the_question () =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let (_ : Web_push_subscription.t) = save ~dir () in
  let send prompt = receive ~dir (push_question ~keeper_name:"keeper-a" prompt) in
  let size, empty = send "" in
  let labels json = Yojson.Safe.Util.member "labels" json in
  let room = Web_push_encryption.max_plaintext_bytes - size in
  let prompt = String.make (room - String.length "한") 'a' ^ "한" in
  let full, exact = send prompt in
  Alcotest.(check int) "fits exactly with labels" Web_push_encryption.max_plaintext_bytes full;
  Alcotest.(check bool) "labels fit" true (Yojson.Safe.equal (labels empty) (labels exact));
  let longer = prompt ^ "b" in
  let _, plain = send longer in
  Alcotest.(check bool) "no room for labels" true (Yojson.Safe.equal `Null (labels plain));
  Alcotest.(check bool) "keep every character" true
    (String.equal longer Yojson.Safe.Util.(to_string (member "body" plain)))
;;

let with_body_budget run_case =
  in_dir
  @@ fun ~env:(_ : Eio_unix.Stdenv.base) dir ->
  let (_ : Web_push_subscription.t) = save ~dir () in
  let send prompt =
    let _, json = receive ~dir (push_question ~keeper_name:"keeper-a" prompt) in
    let field name = Yojson.Safe.Util.(to_string (member name json)) in
    Alcotest.(check string) "source" "asks" (field "source");
    Alcotest.(check string) "path" "/work/inbox/ask-2?keeper=keeper-a" (field "path");
    Alcotest.(check string) "title" "Question from keeper-a" (field "title");
    json, field "body"
  in
  let empty_notice, empty = send "" in
  Alcotest.(check string) "empty" "" empty;
  let required = List.remove_assoc "labels" (Yojson.Safe.Util.to_assoc empty_notice) in
  let overhead = String.length (Yojson.Safe.to_string (`Assoc required)) in
  let expect label prompt expected =
    let _, body = send prompt in
    Alcotest.(check bool) (label ^ " is valid UTF-8") true (String.is_valid_utf_8 body);
    Alcotest.(check bool) label true (String.equal expected body)
  in
  run_case ~bytes:(Web_push_encryption.max_plaintext_bytes - overhead) expect
;;

let test_json_escapes () =
  with_body_budget
  @@ fun ~bytes expect ->
  (* RFC 8259 section 7. Even a body made entirely of quotes can fill
     nearly all the available space, although each quote takes two bytes. *)
  List.iter
    (fun (ch, width) ->
      let fits = String.make (bytes / width) ch in
      expect "longest escaped prefix" (String.make bytes ch) fits;
      let exact = fits ^ String.make (bytes mod width) 'a' in
      expect "exact escaped fit" exact exact;
      expect "one more byte" (exact ^ "b") exact)
    [ '"', 2; '\\', 2; '\n', 2; '\001', 6 ]
;;

let test_a_long_body_is_cut_on_a_character () =
  with_body_budget
  @@ fun ~bytes expect ->
  let hangul n = String.concat "" (List.init n (fun (_ : int) -> "가")) in
  expect "precomposed Hangul" (hangul bytes) (hangul (bytes / String.length "가"));
  List.iter
    (fun (first, cluster) ->
      let before = String.make (bytes - String.length first) 'a' in
      expect "cut before the whole cluster" (before ^ cluster ^ "b") before;
      let exact = String.make (bytes - String.length cluster) 'a' ^ cluster in
      expect "last complete cluster fits" (exact ^ "b") exact)
    [ "ᄒ", "한"; "e", "e\u{0301}"; "👩", "👩🏽‍💻"; "🇰", "🇰🇷" ]
;;

let test_unusable_notice () =
  let refused label item =
    Alcotest.(check bool) label true (Result.is_error (Server_web_push.plaintext item))
  in
  let oversized = String.make Web_push_encryption.max_plaintext_bytes 'a' in
  refused "do not clip a title" (push_question ~keeper_name:oversized "hello");
  refused "do not replace invalid UTF-8" (push_question ~keeper_name:"keeper-a" "a\xffb")
;;

let test_a_local_endpoint_is_never_connected () =
  in_dir
  @@ fun ~env (_ : string) ->
  let post = Server_web_push.http_post ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) in
  List.iter
    (fun endpoint ->
      match
        post
          ~endpoint:
            (ok_or_fail Web_push_vapid.audience_error_to_string
               (Web_push_subscription.endpoint_of_string endpoint))
          ~headers:[] ~body:""
      with
      | Server_web_push.Refused_host (_ : Outbound_address.host_refusal) -> ()
      | Server_web_push.No_response detail -> Alcotest.failf "%s was tried: %s" endpoint detail
      | Server_web_push.Status status -> Alcotest.failf "%s answered %d" endpoint status)
    [ "https://127.0.0.1/push"; "https://localhost/push"; "https://[::1]/push"; "https://10.0.0.1/push" ]
;;

let () =
  Alcotest.run "web_push_send"
    [ ( "teller"
      , [ Alcotest.test_case "a began wait is one readable request" `Quick
            test_a_began_wait_is_one_readable_request
        ; Alcotest.test_case "an ended wait sends nothing" `Quick test_an_ended_wait_sends_nothing
        ; Alcotest.test_case "each answer keeps or removes" `Quick test_each_answer_keeps_or_removes
        ; Alcotest.test_case "only current administrators are sent to" `Quick
            test_only_current_administrators_are_sent_to
        ; Alcotest.test_case "an administrator whose removal is pending is sent nothing" `Quick
            test_a_held_administrator_is_sent_nothing
        ; Alcotest.test_case "a token is reused until an hour is left" `Quick
            test_a_token_is_reused_until_an_hour_is_left
        ; Alcotest.test_case "a long body is cut on a character" `Quick
            test_a_long_body_is_cut_on_a_character
        ; Alcotest.test_case "escaped text fills the available space" `Quick test_json_escapes
        ; Alcotest.test_case "unusable notices are refused" `Quick test_unusable_notice
        ; Alcotest.test_case "each wait carries only its display arguments" `Quick test_display_arguments
        ; Alcotest.test_case "labels never displace the question" `Quick
            test_labels_do_not_displace_the_question
        ] )
    ; ( "http"
      , [ Alcotest.test_case "a local endpoint is never connected" `Quick
            test_a_local_endpoint_is_never_connected
        ] )
    ]
;;
