module Routes = Server_routes_http_routes_office_editor
module Saves = Masc.Office_edit_saves
module Ingress = Server_http_ingress
module Setting = Office_editor_setting

let edit : Office_editor.edit =
  { document = Agent_core_sha256.digest_string "a workbook"
  ; key = "key-1"
  ; title = "예산.xlsx"
  ; editor_name = "Member"
  }
;;

let described = function
  | Routes.Not_set_up -> "not set up"
  | Routes.Connected { editor; masc; _ } -> editor.text ^ " calls " ^ masc.text
  | Routes.Misconfigured detail -> "misconfigured: " ^ detail
;;

(* The secret is an environment variable, the addresses are of runtime.toml. *)
let connection_with ?secret addresses =
  Masc_test_deps.with_process_env Setting.secret_name secret (fun () ->
    Masc_test_deps.with_file_owned_values
      (List.map (fun (which, text) -> Setting.store_name which, text) addresses)
      (fun () -> described (Routes.connection ())))
;;

let an_editor_needs_both_addresses_and_a_secret () =
  let same = Alcotest.(check string) in
  let secret = String.make 32 's' in
  let editor = Setting.Editor, "http://office.localhost:8080" in
  let masc = Setting.Masc_for_the_editor, "http://host.docker.internal:8935/" in
  same "nothing set" "not set up" (connection_with []);
  same "no editor" "not set up" (connection_with ~secret [ masc ]);
  same
    "all three"
    "http://office.localhost:8080 calls http://host.docker.internal:8935"
    (connection_with ~secret [ editor; masc ]);
  let misconfigured name addresses secret =
    Alcotest.(check bool)
      name
      true
      (String.starts_with ~prefix:"misconfigured: " (connection_with ?secret addresses))
  in
  misconfigured "no address of masc" [ editor ] (Some secret);
  misconfigured "no secret" [ editor; masc ] None;
  misconfigured "a short secret" [ editor; masc ] (Some "short");
  misconfigured
    "an address with a path"
    [ Setting.Editor, "http://office.localhost:8080/web-apps"; masc ]
    (Some secret)
;;

let the_editors_host_reaches_two_addresses () =
  let allows meth target =
    Ingress.is_office_editor_allowed_request (Httpun.Request.create meth target)
  in
  let documents = Office_editor.documents_prefix ^ "abc.DEF-1_2" in
  let saves = Office_editor.saves_prefix ^ "abc.DEF-1_2" in
  let check = Alcotest.(check bool) in
  check "it reads a document" true (allows `GET documents);
  check "it reports a save" true (allows `POST saves);
  List.iter
    (fun (meth, target) ->
       check (Httpun.Method.to_string meth ^ " " ^ target) false (allows meth target))
    [ `GET, "/"
    ; `GET, "/dashboard"
    ; `POST, "/mcp"
    ; `POST, "/api/v1/office-editor/edits/" ^ String.make 64 'a'
    ; `GET, "/api/v1/office-editor"
    ; `GET, saves
    ; `POST, documents
    ; `GET, documents ^ "?download=1"
    ; `GET, documents ^ "/more"
    ; `GET, documents ^ "%2e"
    ; `GET, Office_editor.documents_prefix
    ]
;;

let with_base f =
  let base = Filename.temp_dir "office-edits-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)
;;

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let saves_are_kept_in_order () =
  with_base (fun base_path ->
    let rows edit =
      List.map
        (fun row -> Yojson.Safe.to_string (Saves.row_to_json row))
        (ok (Saves.read ~base_path ~edit))
    in
    let same = Alcotest.(check (list string)) in
    let row at outcome : Saves.row =
      { at
      ; document = edit.document
      ; editor_name = edit.editor_name
      ; still_open = true
      ; outcome
      }
    in
    let first = row 1. (Saves.Failed "the editor answered 500 for the saved file") in
    let second = row 2. (Saves.Saved (Agent_core_sha256.digest_string "the edited workbook")) in
    let last = { (row 3. Saves.Unchanged) with still_open = false } in
    same "nothing saved yet" [] (rows edit);
    ok (Saves.append ~base_path ~edit first);
    ok (Saves.append ~base_path ~edit second);
    ok (Saves.append ~base_path ~edit last);
    same
      "a failure, the save after it, and the end"
      (List.map (fun row -> Yojson.Safe.to_string (Saves.row_to_json row)) [ first; second; last ])
      (rows edit);
    same "another edit has its own" [] (rows { edit with key = "key-2" }))
;;

let () =
  Eio_main.run (fun _ ->
    let case name run = Alcotest.test_case name `Quick run in
    Alcotest.run
      "office_editor_server"
      [ ( "settings"
        , [ case
              "an editor needs both addresses and a secret"
              an_editor_needs_both_addresses_and_a_secret
          ] )
      ; ( "ingress"
        , [ case "the editor's host reaches two addresses" the_editors_host_reaches_two_addresses ]
        )
      ; "saves", [ case "saves are kept in order" saves_are_kept_in_order ]
      ])
;;
