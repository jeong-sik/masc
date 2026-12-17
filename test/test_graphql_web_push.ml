(* The four Web Push fields of
   docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
   section 3.2, through Graphql_api.handle_query: who may call them, that a
   subscription saved from one session is removed from another by its id, and
   that nothing answered carries an endpoint or a key. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate
open Yojson.Safe.Util

let ok_or_fail label to_string = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %s" label (to_string error)
;;

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path
;;

let with_workspace run =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "test_graphql_web_push_" "" in
  Fun.protect
    ~finally:(fun () ->
      try remove_tree base_path with
      | Sys_error detail -> prerr_endline ("test_graphql_web_push: temp dir left behind: " ^ detail))
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      run ~config)
;;

let operator_account = "test-operator"

let operator ~session : Auth_gate.authenticated =
  let id label of_string text = ok_or_fail label Authz_id.error_to_string (of_string text) in
  { principal = Authz_types.Principal.Human (id "user id" Authz_types.User_id.of_string operator_account)
  ; binding = Auth_gate.Session (id "session id" Authz_types.Session_id.of_string session)
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Admin
  ; narrowing = Auth.Unnarrowed
  }
;;

let admin () = operator ~session:"test-operator-laptop"
let admin_from_another_session () = operator ~session:"test-operator-phone"
let worker () = { (admin ()) with Auth_gate.role = Masc_domain.Worker }

(* An Admin role on a service principal: the role table never gives one, so
   this reaches the resolver's own refusal. *)
let admin_service () =
  { (admin ()) with
    Auth_gate.principal =
      Authz_types.Principal.Service
        (ok_or_fail "service id" Authz_id.error_to_string
           (Authz_types.Service_id.of_string "svc-web-push"))
  }
;;

let run ~config ?(caller = admin ()) ?variables_json query =
  let response =
    Graphql_api.handle_query ~config ~caller ~allow_mutations:true ?variables_json ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request -> Alcotest.failf "400 Bad Request: %s" response.body);
  response.body
;;

let data body = Yojson.Safe.from_string body |> member "data"

let errors body =
  match Yojson.Safe.from_string body |> member "errors" with
  | `Null -> []
  | errors -> to_list errors
;;

(* RFC 8291 Appendix A's browser keys. *)
let endpoint = "https://fcm.googleapis.com/fcm/send/device-a-secret"

let p256dh =
  "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
;;

let auth = "BTBZMqHH6r4Tts7J_aSIgg"

let save_mutation =
  {|mutation Save($endpoint: String!, $p256dh: String!, $auth: String!) {
      saveWebPushSubscription(endpoint: $endpoint, p256dh: $p256dh, auth: $auth) {
        id origin account savedAt endpointDigest } }|}
;;

let save_variables = `Assoc [ "endpoint", `String endpoint; "p256dh", `String p256dh; "auth", `String auth ]
let list_query = "{ webPushKey webPushSubscriptions { id origin account endpointDigest } }"
let delete_mutation = {|mutation Delete($id: String!) { deleteWebPushSubscription(id: $id) }|}

let sha256_hex text = Digestif.SHA256.(to_hex (digest_string text))

let contains ~part text =
  let part_length = String.length part in
  let rec from index =
    index + part_length <= String.length text
    && (String.equal (String.sub text index part_length) part || from (index + 1))
  in
  from 0
;;

let test_saved_from_one_session_removed_from_another () =
  with_workspace
  @@ fun ~config ->
  let saved_body = run ~config ~variables_json:save_variables save_mutation in
  Alcotest.(check int) "save errors" 0 (List.length (errors saved_body));
  let saved = data saved_body |> member "saveWebPushSubscription" in
  Alcotest.(check string) "origin" "https://fcm.googleapis.com" (saved |> member "origin" |> to_string);
  Alcotest.(check string) "account" operator_account (saved |> member "account" |> to_string);
  Alcotest.(check string) "endpointDigest" (sha256_hex endpoint)
    (saved |> member "endpointDigest" |> to_string);
  let id = saved |> member "id" |> to_string in
  let listed_body = run ~config list_query in
  List.iter
    (fun secret ->
      Alcotest.(check bool) "the answers carry no endpoint or key" false
        (contains ~part:secret (saved_body ^ listed_body)))
    [ endpoint; p256dh; auth ];
  Alcotest.(check (list string)) "listed" [ id ]
    (data listed_body |> member "webPushSubscriptions" |> to_list
     |> List.map (fun row -> row |> member "id" |> to_string));
  Alcotest.(check bool) "a key is given" true
    (String.length (data listed_body |> member "webPushKey" |> to_string) > 0);
  let deleted =
    run ~config ~caller:(admin_from_another_session ()) ~variables_json:(`Assoc [ "id", `String id ])
      delete_mutation
  in
  Alcotest.(check bool) "removed from another session" true
    (data deleted |> member "deleteWebPushSubscription" |> to_bool);
  Alcotest.(check int) "nothing left" 0
    (data (run ~config list_query) |> member "webPushSubscriptions" |> to_list |> List.length)
;;

let test_only_an_admin_person_is_answered () =
  with_workspace
  @@ fun ~config ->
  List.iter
    (fun (label, caller, query, variables_json) ->
      let body = run ~config ~caller ?variables_json query in
      Alcotest.(check bool) (label ^ " is refused") true (List.length (errors body) >= 1))
    [ "a Worker's list", worker (), list_query, None
    ; "a Worker's save", worker (), save_mutation, Some save_variables
    ; "a service's save", admin_service (), save_mutation, Some save_variables
    ];
  Alcotest.(check int) "nothing was saved" 0
    (data (run ~config list_query) |> member "webPushSubscriptions" |> to_list |> List.length)
;;

let () =
  Alcotest.run "graphql_web_push"
    [ ( "fields"
      , [ Alcotest.test_case "saved from one session, removed from another" `Quick
            test_saved_from_one_session_removed_from_another
        ; Alcotest.test_case "only an Admin person is answered" `Quick
            test_only_an_admin_person_is_answered
        ] )
    ]
;;
