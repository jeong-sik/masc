(* What the shared artifact routes answer (RFC
   accounts-read-a-running-installation 3.2 and 3.3): the latest revision of
   the artifacts the operator chose, with only the columns the RFC lists and the
   ones the screens ask for. The fixture publishes a chosen artifact twice and a
   second chosen one once, beside an artifact it did not choose and shared
   outside by link, a chosen id whose metadata does not read and a chosen id
   with no artifact. Every answer is read as text for what must not be there. *)

open Alcotest
open Masc
module U = Yojson.Safe.Util
module Store = Published_artifact_store
module Wire = Masc_tui_protocol.Wire_knowledge

let () = Random.self_init ()

let old_marker = "old-revision-marker-sigma"
let hidden_marker = "hidden-marker-omega"
let task_marker = "task-marker-zeta"
let goal_marker = "goal-marker-zeta"
let never_shown = [ old_marker; hidden_marker; task_marker; goal_marker ]

let broken_id = "artifact-" ^ String.make 32 'b'
let missing_id = "artifact-" ^ String.make 32 'c'
let current_content = "The release went out in two steps."

let publish ~base_path ~author ?update ?(format = Published_artifact.Markdown) ~title content =
  let revision =
    match update with
    | None -> []
    | Some (id, expected_revision) ->
      [ "id", `String id; "expected_revision", `Int expected_revision ]
  in
  let request =
    match
      Published_artifact.request_of_json
        (`Assoc
          (revision
           @ [ "title", `String title
             ; "summary", `String (title ^ " summary")
             ; "format", `String (Published_artifact.format_name format)
             ; "content", `String content
             ; "task_id", `String task_marker
             ; "goal_id", `String goal_marker
             ]))
    with
    | Ok request -> request
    | Error message -> fail message
  in
  match Store.publish ~base_path ~author request with
  | Ok (artifact, _) -> artifact.Published_artifact.id
  | Error error -> fail (Store.error_message error)
;;

let catalog_dir base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) Store.dirname
;;

type fixture =
  { base_path : string
  ; config : Share_config.t
  ; report : string  (** Chosen, published twice. *)
  ; second : string  (** Chosen, published once. *)
  ; hidden : string  (** Not chosen, shared outside by link. *)
  }

let config_of ids =
  let text =
    Printf.sprintf
      "[share]\nartifacts = [%s]\n"
      (String.concat ", " (List.map (Printf.sprintf "\"%s\"") ids))
  in
  match Share_config.of_toml (Otoml.Parser.from_string text) with
  | Ok config -> config
  | Error message -> failf "bad fixture settings: %s" message
;;

let write_fixture base_path =
  let report = publish ~base_path ~author:"alice" ~title:"Release report" old_marker in
  let revised =
    publish
      ~base_path
      ~author:"alice"
      ~update:(report, 1)
      ~title:"Release report"
      current_content
  in
  check string "a revision keeps its id" report revised;
  let second =
    publish ~base_path ~author:"bob" ~format:Published_artifact.Html
      ~title:"Second report" "<p>One more thing.</p>"
  in
  let hidden =
    publish
      ~base_path
      ~author:hidden_marker
      ~title:("Plan " ^ hidden_marker)
      ("Nobody chose this " ^ hidden_marker)
  in
  (match Store.set_shared ~base_path ~id:hidden ~shared:true with
   | Ok shared -> check bool "the hidden artifact is shared by link" true shared
   | Error error -> fail (Store.error_message error));
  Out_channel.with_open_bin
    (Filename.concat (catalog_dir base_path) (broken_id ^ ".json"))
    (fun channel -> Out_channel.output_string channel "not an artifact record");
  { base_path
  ; config = config_of [ report; second; broken_id; missing_id ]
  ; report
  ; second
  ; hidden
  }
;;

let remove_tree path =
  let rec go path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> go (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    | _ -> Unix.unlink path
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  in
  go path
;;

let with_base f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc-test-shared-artifacts-%d-%06x"
         (Unix.getpid ())
         (Random.bits ()))
  in
  Unix.mkdir base_path 0o700;
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () -> f base_path)
;;

let with_fixture f () = with_base (fun base_path -> f (write_fixture base_path))

let contains haystack needle =
  let needle_length = String.length needle
  and haystack_length = String.length haystack in
  let rec from index =
    index + needle_length <= haystack_length
    && (String.equal (String.sub haystack index needle_length) needle || from (index + 1))
  in
  needle_length = 0 || from 0
;;

(* The status and the body of an answer, after reading all of it as text. *)
let read what ((status, json) : Server_shared_artifact_http.response) =
  let text = Yojson.Safe.to_string json in
  List.iter
    (fun marker ->
       check bool (what ^ " holds no " ^ marker) false (contains text marker))
    never_shown;
  Httpun.Status.to_code status, json
;;

let ok what answer =
  let status, json = read what answer in
  check int (what ^ " answers") 200 status;
  json
;;

let keys json = U.keys json |> List.sort String.compare

let row_keys =
  [ "author"
  ; "body"
  ; "created_at"
  ; "format"
  ; "goal_id"
  ; "id"
  ; "revision"
  ; "summary"
  ; "task_id"
  ; "title"
  ; "url"
  ]
;;

let check_row row =
  check (list string) "the columns of an artifact" row_keys (keys row);
  let blob = U.member "_blob" (U.member "body" row) in
  check (list string) "the body names its content only" [ "bytes"; "mime"; "sha256" ] (keys blob);
  check bool "no task" true (U.member "task_id" row = `Null);
  check bool "no goal" true (U.member "goal_id" row = `Null)
;;

let artifact_list fixture =
  ok
    "the list"
    (Server_shared_artifact_http.artifacts fixture.config ~base_path:fixture.base_path)
;;

let ask ?revision fixture id =
  Server_shared_artifact_http.artifact
    fixture.config
    ~base_path:fixture.base_path
    ~id
    ~revision
;;

let test_the_list_holds_the_chosen_artifacts_that_read fixture =
  let json = artifact_list fixture in
  check (list string) "its members" [ "artifacts"; "diagnostics" ] (keys json);
  check int "no diagnostic" 0 (List.length (U.to_list (U.member "diagnostics" json)));
  let rows = U.to_list (U.member "artifacts" json) in
  let ids = List.map (fun row -> U.to_string (U.member "id" row)) rows in
  check
    (list string)
    "the chosen artifacts that read"
    (List.sort String.compare [ fixture.report; fixture.second ])
    (List.sort String.compare ids);
  List.iter check_row rows;
  (match Wire.decode_artifacts_list json with
   | Error message -> fail message
   | Ok entries ->
     check
       (list (pair string string))
       "the TUI reads both shared artifact formats"
       (List.sort compare [ fixture.report, "text/markdown"; fixture.second, "text/html" ])
       (List.sort compare
          (List.map (fun (entry : Wire.artifact_entry) -> entry.id, entry.body.mime) entries)));
  let order_key row =
    U.to_string (U.member "created_at" row), U.to_string (U.member "id" row)
  in
  let rec newest_first = function
    | left :: (right :: _ as rest) ->
      let left_at, left_id = order_key left
      and right_at, right_id = order_key right in
      (String.compare left_at right_at > 0
       || (String.equal left_at right_at && String.compare left_id right_id < 0))
      && newest_first rest
    | [ _ ] | [] -> true
  in
  check bool "newest first" true (newest_first rows)
;;

let test_a_document_holds_the_latest_revision fixture =
  let json = ok "the report" (ask fixture fixture.report) in
  check (list string) "its members" [ "artifact"; "content"; "revisions" ] (keys json);
  check
    int
    "no list of revisions"
    0
    (List.length (U.to_list (U.member "revisions" json)));
  check string "the content" current_content (U.to_string (U.member "content" json));
  let artifact = U.member "artifact" json in
  check_row artifact;
  (match Wire.decode_published_artifact_detail json with
   | Error message -> fail message
   | Ok detail ->
     check bool "external sharing observation was withheld" true
       (Option.is_none detail.sharing);
     check (pair string string) "the TUI reads the shared document and its MIME"
       (current_content, "text/markdown")
       (detail.content, detail.artifact.body.mime));
  check string "the id" fixture.report (U.to_string (U.member "id" artifact));
  check int "the latest revision" 2 (U.to_int (U.member "revision" artifact));
  check string "the author" "alice" (U.to_string (U.member "author" artifact));
  check
    string
    "the dashboard path"
    ("/dashboard/#/workspace?section=artifacts&artifact=" ^ fixture.report)
    (U.to_string (U.member "url" artifact));
  let blob = U.member "_blob" (U.member "body" artifact) in
  check
    string
    "the digest of the content"
    (Auth.sha256_hash current_content)
    (U.to_string (U.member "sha256" blob));
  check
    int
    "the size of the content"
    (String.length current_content)
    (U.to_int (U.member "bytes" blob))
;;

let test_only_the_latest_revision_is_asked_for fixture =
  let status ?revision () =
    fst (read "a revision" (ask ?revision fixture fixture.report))
  in
  check int "the latest by number" 200 (status ~revision:"2" ());
  check int "an earlier one is not found" 404 (status ~revision:"1" ());
  check int "one that was never written is not found" 404 (status ~revision:"9" ());
  check int "zero is refused" 400 (status ~revision:"0" ());
  check int "a word is refused" 400 (status ~revision:"latest" ())
;;

let test_an_id_without_a_chosen_artifact_is_not_found fixture =
  List.iter
    (fun id ->
       let status, _ = read id (ask fixture id) in
       check int (Printf.sprintf "%S is not found" id) 404 status)
    [ fixture.hidden (* shared by link, not chosen *)
    ; missing_id (* chosen, no artifact *)
    ; "artifact-" ^ String.make 32 'd'
    ; "../" ^ fixture.report
    ]
;;

let test_a_chosen_artifact_that_does_not_read_answers_503 fixture =
  let status, _ = read "the broken one" (ask fixture broken_id) in
  check int "it cannot be read" 503 status
;;

let test_nothing_is_shown_without_a_chosen_artifact fixture =
  let nothing = { fixture with config = Share_config.empty } in
  check
    int
    "no artifact"
    0
    (List.length (U.to_list (U.member "artifacts" (artifact_list nothing))));
  let status, _ = read "the report" (ask nothing fixture.report) in
  check int "a document is not found" 404 status
;;

let test_a_store_that_cannot_be_listed_is_not_an_empty_one () =
  with_base
  @@ fun base_path ->
  let catalog = catalog_dir base_path in
  Fs_compat.mkdir_p (Filename.dirname catalog);
  Out_channel.with_open_bin catalog (fun channel ->
    Out_channel.output_string channel "a file where the directory belongs");
  let status, _ =
    read
      "the list"
      (Server_shared_artifact_http.artifacts (config_of [ missing_id ]) ~base_path)
  in
  check int "the list answers 503" 503 status;
  let status, _ =
    read
      "with nothing chosen"
      (Server_shared_artifact_http.artifacts Share_config.empty ~base_path)
  in
  check int "with nothing chosen the store is not read" 200 status
;;

let () =
  let case name f = test_case name `Quick (with_fixture f) in
  run
    "shared-artifacts"
    [ ( "list"
      , [ case
            "the list holds the chosen artifacts that read"
            test_the_list_holds_the_chosen_artifacts_that_read
        ; test_case
            "a store that cannot be listed is not an empty one"
            `Quick
            test_a_store_that_cannot_be_listed_is_not_an_empty_one
        ] )
    ; ( "document"
      , [ case
            "a document holds the latest revision"
            test_a_document_holds_the_latest_revision
        ; case
            "only the latest revision is asked for"
            test_only_the_latest_revision_is_asked_for
        ; case
            "an id without a chosen artifact is not found"
            test_an_id_without_a_chosen_artifact_is_not_found
        ; case
            "a chosen artifact that does not read answers 503"
            test_a_chosen_artifact_that_does_not_read_answers_503
        ] )
    ; ( "settings"
      , [ case
            "nothing is shown without a chosen artifact"
            test_nothing_is_shown_without_a_chosen_artifact
        ] )
    ]
;;
