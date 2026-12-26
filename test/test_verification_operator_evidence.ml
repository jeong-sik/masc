(* The operator projection of submitted evidence: what an image artifact looks
   like on the wire, and that nothing else about the evidence changes. *)

module Store = Workspace_verification_store
module Operator = Workspace_verification_operator_evidence

let ceiling = Store.verification_evidence_max_bytes
let budget = Tool_shard_limits.verification_operator_preview_budget_bytes

let with_base_path_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = Filename.temp_dir "operator_evidence_test" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.clear_fs ();
      Masc_test_deps.cleanup_test_workspace dir)
    (fun () -> f env dir)

let with_base_path f = with_base_path_env (fun _env base -> f base)

let png_signature = "\x89PNG\r\n\x1a\n"

(* PNG-signed bytes of an exact length. The projection does not decode the
   picture, so the signature and the length are what the fixture must get
   right. *)
let png_of_length length = png_signature ^ String.make (length - String.length png_signature) 'p'

(* A binary item as the capture path files it, so the body is read back from
   disk rather than assumed. *)
let filed_binary ~base_path ~request_id ~index ~format data =
  let body = Store.persist_binary_body ~base_path ~request_id ~index data in
  Store.Evidence_artifact_binary
    { reference = Printf.sprintf "artifact:shot-%d.%s" index
      (Store.binary_format_to_string format)
    ; bytes = String.length data
    ; sha256 = Agent_core_sha256.digest_string data
    ; format
    ; body
    }

let preview_testable =
  let pp formatter = function
    | Operator.Inline { body_base64 } ->
      Format.fprintf formatter "Inline(%d chars)" (String.length body_base64)
    | Operator.Withheld Operator.Not_image_format -> Format.pp_print_string formatter "Not_image_format"
    | Operator.Withheld Operator.Body_not_filed -> Format.pp_print_string formatter "Body_not_filed"
    | Operator.Withheld Operator.Body_unreadable -> Format.pp_print_string formatter "Body_unreadable"
    | Operator.Withheld (Operator.Body_identity_mismatch _) ->
      Format.pp_print_string formatter "Body_identity_mismatch"
    | Operator.Withheld (Operator.Over_delivery_ceiling { bytes; ceiling }) ->
      Format.fprintf formatter "Over_delivery_ceiling(%d, %d)" bytes ceiling
    | Operator.Withheld Operator.Over_response_budget ->
      Format.pp_print_string formatter "Over_response_budget"
  in
  Alcotest.testable pp ( = )

let previews_of ~base_path items =
  Operator.previews ~base_path items |> List.map (function
    | Some preview -> preview
    | None -> Alcotest.fail "a binary item carried no preview")

let test_an_image_under_the_ceiling_is_inline () =
  with_base_path (fun base_path ->
    let data = png_of_length 1000 in
    let item = filed_binary ~base_path ~request_id:"vr-a" ~index:0 ~format:(Option.get (Store.binary_format_of_string "png")) data in
    Alcotest.(check (list preview_testable))
      "inline with the bytes themselves"
      [ Operator.Inline { body_base64 = Base64.encode_string data } ]
      (previews_of ~base_path [ item ]))

let test_the_ceiling_is_inclusive_and_one_more_byte_is_withheld () =
  with_base_path (fun base_path ->
    let at = png_of_length ceiling in
    let over = png_of_length (ceiling + 1) in
    let items =
      [ filed_binary ~base_path ~request_id:"vr-b" ~index:0 ~format:(Option.get (Store.binary_format_of_string "png")) at
      ; filed_binary ~base_path ~request_id:"vr-b" ~index:1 ~format:(Option.get (Store.binary_format_of_string "png")) over
      ]
    in
    Alcotest.(check (list preview_testable))
      "an image of exactly the ceiling is sent, one byte more is named"
      [ Operator.Inline { body_base64 = Base64.encode_string at }
      ; Operator.Withheld (Operator.Over_delivery_ceiling { bytes = ceiling + 1; ceiling })
      ]
      (previews_of ~base_path items))

let test_a_missing_or_unfiled_body_is_named () =
  with_base_path (fun base_path ->
    let data = png_of_length 100 in
    let unfiled =
      Store.Evidence_artifact_binary
        { reference = "artifact:a.png"; bytes = 100; sha256 = Agent_core_sha256.digest_string data
        ; format = Option.get (Store.binary_format_of_string "png"); body = None }
    in
    let vanished =
      Store.Evidence_artifact_binary
        { reference = "artifact:b.png"; bytes = 100; sha256 = Agent_core_sha256.digest_string data
        ; format = Option.get (Store.binary_format_of_string "png"); body = Some "evidence/vr-c/9.bin" }
    in
    Alcotest.(check (list preview_testable))
      "each missing body has its own cause"
      [ Operator.Withheld Operator.Body_not_filed
      ; Operator.Withheld Operator.Body_unreadable
      ]
      (previews_of ~base_path [ unfiled; vanished ]))

let test_a_body_path_outside_the_evidence_directory_is_not_read () =
  with_base_path (fun base_path ->
    (* A real file next to the evidence directory and one at an absolute path:
       the paths that would reach them are refused, and the bytes never reach
       the response. *)
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    let data = png_of_length 100 in
    Fs_compat.mkdir_p masc_dir;
    Fs_compat.save_file (Filename.concat masc_dir "secret.bin") data;
    let outside = Filename.concat base_path "outside.bin" in
    Fs_compat.save_file outside data;
    let with_body body =
      Store.Evidence_artifact_binary
        { reference = "artifact:p.png"; bytes = 100; sha256 = Agent_core_sha256.digest_string data
        ; format = Option.get (Store.binary_format_of_string "png"); body = Some body }
    in
    let refused =
      [ "evidence/../secret.bin"; "evidence/vr-e/../../secret.bin"; outside
      ; "secret.bin"; "evidence/vr-e/0.png"; "evidence//0.bin"; "evidence/vr-e/0.bin/x" ]
    in
    Alcotest.(check (list preview_testable))
      "every path that is not evidence/<request>/<n>.bin is unreadable"
      (List.map (fun _ -> Operator.Withheld Operator.Body_unreadable) refused)
      (previews_of ~base_path (List.map with_body refused)))

let test_formats_that_never_show_are_not_read () =
  with_base_path (fun base_path ->
    (* The body is never filed: a format that cannot show must be decided
       before any read, so it is [Not_image_format] and not a missing body. *)
    let pdf =
      Store.Evidence_artifact_binary
        { reference = "artifact:r.pdf"; bytes = 5; sha256 = Agent_core_sha256.digest_string "x"; format = Option.get (Store.binary_format_of_string "pdf"); body = None }
    in
    let bare =
      Store.Evidence_artifact_binary
        { reference = "artifact:r"; bytes = 5; sha256 = Agent_core_sha256.digest_string "x"; format = Store.binary_format_of_word "unknown"; body = None }
    in
    Alcotest.(check (list preview_testable))
      "only the four image formats are candidates"
      [ Operator.Withheld Operator.Not_image_format
      ; Operator.Withheld Operator.Not_image_format
      ]
      (previews_of ~base_path [ pdf; bare ]))

let test_the_response_budget_is_spent_in_item_order_and_counts_exact_bytes () =
  with_base_path (fun base_path ->
    let images = budget / ceiling in
    let full index =
      filed_binary ~base_path ~request_id:"vr-d" ~index ~format:(Option.get (Store.binary_format_of_string "png")) (png_of_length ceiling)
    in
    let items = List.init (images + 1) full in
    let verdicts = previews_of ~base_path items in
    let inline = function Operator.Inline _ -> true | Operator.Withheld _ -> false in
    Alcotest.(check (list bool))
      "the budget admits exactly its images and then withholds"
      (List.init (images + 1) (fun index -> index < images))
      (List.map inline verdicts);
    Alcotest.(check preview_testable) "the first image past the budget is named"
      (Operator.Withheld Operator.Over_response_budget)
      (List.nth verdicts images))

let test_a_withheld_image_does_not_spend_the_budget () =
  with_base_path (fun base_path ->
    let images = budget / ceiling in
    let full index =
      filed_binary ~base_path ~request_id:"vr-e" ~index ~format:(Option.get (Store.binary_format_of_string "png")) (png_of_length ceiling)
    in
    let too_big =
      filed_binary ~base_path ~request_id:"vr-e" ~index:100 ~format:(Option.get (Store.binary_format_of_string "png"))
        (png_of_length (ceiling + 1))
    in
    let items = (too_big :: List.init images full) in
    let inline = function Operator.Inline _ -> true | Operator.Withheld _ -> false in
    Alcotest.(check (list bool)) "an oversize image ahead of them costs the rest nothing"
      (false :: List.init images (fun _ -> true))
      (List.map inline (previews_of ~base_path items)))

let test_other_kinds_have_no_preview_and_json_is_the_persisted_json () =
  with_base_path (fun base_path ->
    let binary =
      filed_binary ~base_path ~request_id:"vr-f" ~index:0 ~format:(Option.get (Store.binary_format_of_string "png")) (png_of_length 64)
    in
    let others =
      [ Store.Evidence_note "tests green"
      ; Store.Evidence_artifact
          { reference = "artifact:p.json"; content = "{}"; bytes = 2 }
      ; Store.Evidence_invalid_reference
      ; Store.Evidence_artifact_unreadable
          { reference = "artifact:gone"; reason = Store.Evidence_missing }
      ; Store.Evidence_collaboration
          { reference = "board:p1"; content = "{}"; sha256 = Agent_core_sha256.digest_string "{}" }
      ; Store.Evidence_check
          { reference = "check:run-1"
          ; run = [ "run_id", `String "run-1" ]
          ; files = Store.Differs_from_checked
          }
      ]
    in
    let items = binary :: others in
    Alcotest.(check (list bool)) "only the binary item has a preview"
      [ true; false; false; false; false; false; false ]
      (List.map Option.is_some (Operator.previews ~base_path items));
    let request : Store.request_header =
      { id = "vr-f"; task_id = "task-1"; worker = "w"; created_at = 1.0 }
    in
    let access = Store.Evidence_available { request; items } in
    let operator = Operator.access_to_yojson ~base_path access in
    let persisted = Store.submitted_evidence_access_to_yojson access in
    let items_of json = Yojson.Safe.Util.(json |> member "items" |> to_list) in
    let without_preview = function
      | `Assoc fields -> `Assoc (List.remove_assoc "preview" fields)
      | other -> other
    in
    Alcotest.(check (list string)) "every item is the persisted item once its preview is removed"
      (List.map Yojson.Safe.to_string (items_of persisted))
      (List.map (fun item -> Yojson.Safe.to_string (without_preview item)) (items_of operator));
    List.iter2
      (fun persisted_item operator_item ->
         match persisted_item with
         | `Assoc fields when List.assoc_opt "kind" fields <> Some (`String "artifact_binary") ->
           Alcotest.(check string) "a non-binary item is untouched"
             (Yojson.Safe.to_string persisted_item) (Yojson.Safe.to_string operator_item)
         | _ -> ())
      (items_of persisted) (items_of operator);
    Alcotest.(check string) "the request header is the persisted one"
      (Yojson.Safe.to_string Yojson.Safe.Util.(persisted |> member "request"))
      (Yojson.Safe.to_string Yojson.Safe.Util.(operator |> member "request"));
    let last = List.length items - 1 in
    match Operator.file_to_yojson ~base_path ~index:last access with
    | Error detail -> Alcotest.fail detail
    | Ok file ->
      let field name = Yojson.Safe.Util.(file |> member name |> to_string) in
      Alcotest.(check string) "a check run downloads under its own name" "check.json"
        (field "name");
      Alcotest.(check string) "with the persisted item in it"
        (Yojson.Safe.to_string (List.nth (items_of persisted) last))
        (Base64.decode_exn (field "body_base64")))

let test_an_unavailable_access_is_the_persisted_json () =
  with_base_path (fun base_path ->
    let access =
      Store.Evidence_unavailable { request_id = "vr-g"; reason = Store.Request_not_found }
    in
    Alcotest.(check string) "no items, no preview"
      (Yojson.Safe.to_string (Store.submitted_evidence_access_to_yojson access))
      (Yojson.Safe.to_string (Operator.access_to_yojson ~base_path access)))

(* The route's JSON must be what the TUI decodes: same bytes, same media type
   read from the bytes, withheld causes with their numbers. *)
let test_changed_bytes_are_withheld_and_the_tui_retains_the_identity_mismatch () =
  with_base_path (fun base_path ->
    let original = png_of_length 100 in
    let replacement = png_signature ^ String.make (100 - String.length png_signature) 'q' in
    let item = filed_binary ~base_path ~request_id:"vr-changed" ~index:0 ~format:(Option.get (Store.binary_format_of_string "png")) original in
    let path = Filename.concat (Common.masc_dir_from_base_path ~base_path) "evidence/vr-changed/0.bin" in
    Fs_compat.save_file path replacement;
    let mismatch : Store.binary_body_identity_mismatch =
      { expected_bytes = 100; actual_bytes = 100
      ; expected_sha256 = Agent_core_sha256.digest_string original
      ; actual_sha256 = Agent_core_sha256.digest_string replacement } in
    Alcotest.(check (list preview_testable)) "the server withholds the changed body"
      [ Operator.Withheld (Operator.Body_identity_mismatch mismatch) ]
      (previews_of ~base_path [ item ]);
    let request : Store.request_header =
      { id = "vr-changed"; task_id = "task-1"; worker = "w"; created_at = 1.0 } in
    let wire = Operator.access_to_yojson ~base_path (Store.Evidence_available { request; items = [item] }) in
    let open Yojson.Safe.Util in
    match wire |> member "items" |> to_list with
    | [ item_json ] ->
      let preview = item_json |> member "preview" in
      Alcotest.(check string) "preview state is withheld" "withheld" (preview |> member "state" |> to_string);
      Alcotest.(check string) "reason is body_identity_mismatch" "body_identity_mismatch"
        (preview |> member "reason" |> to_string);
      Alcotest.(check (pair int int)) "wire retains both sizes" (100, 100)
        (preview |> member "expected_bytes" |> to_int, preview |> member "actual_bytes" |> to_int);
      Alcotest.(check (pair string string)) "wire retains both digests"
        Agent_core_sha256.(to_hex mismatch.expected_sha256, to_hex mismatch.actual_sha256)
        (preview |> member "expected_sha256" |> to_string, preview |> member "actual_sha256" |> to_string)
    | _ -> Alcotest.fail "the mismatch must remain withheld on the wire")

let test_the_tui_decodes_what_the_server_writes () =
  with_base_path (fun base_path ->
    let data = png_of_length 300 in
    let items =
      [ filed_binary ~base_path ~request_id:"vr-h" ~index:0 ~format:(Option.get (Store.binary_format_of_string "png")) data
      ; filed_binary ~base_path ~request_id:"vr-h" ~index:1 ~format:(Option.get (Store.binary_format_of_string "png")) (png_of_length (ceiling + 1))
      ; Store.Evidence_artifact_binary
          { reference = "artifact:r.pdf"; bytes = 5; sha256 = Agent_core_sha256.digest_string "x"; format = Option.get (Store.binary_format_of_string "pdf"); body = None }
      ]
    in
    let request : Store.request_header =
      { id = "vr-h"; task_id = "task-1"; worker = "w"; created_at = 1.0 }
    in
    let wire = Operator.access_to_yojson ~base_path (Store.Evidence_available { request; items }) in
    let open Yojson.Safe.Util in
    match wire |> member "items" |> to_list with
    | [ first; second; third ] ->
      let p0 = first |> member "preview" in
      Alcotest.(check string) "first is inline" "inline" (p0 |> member "state" |> to_string);
      Alcotest.(check string) "same bytes" data (Base64.decode_exn (p0 |> member "body_base64" |> to_string));
      let p1 = second |> member "preview" in
      Alcotest.(check string) "second is withheld" "withheld" (p1 |> member "state" |> to_string);
      Alcotest.(check string) "over-ceiling reason" "over_delivery_ceiling" (p1 |> member "reason" |> to_string);
      Alcotest.(check int) "over-ceiling size" (ceiling + 1) (p1 |> member "bytes" |> to_int);
      Alcotest.(check int) "over-ceiling limit" ceiling (p1 |> member "ceiling" |> to_int);
      let p2 = third |> member "preview" in
      Alcotest.(check string) "third is withheld" "withheld" (p2 |> member "state" |> to_string);
      Alcotest.(check string) "non-image reason" "not_image_format" (p2 |> member "reason" |> to_string)
    | _ -> Alcotest.fail "expected three projected evidence items")

let access items = Store.Evidence_available {
  request={id="vr-download";task_id="task-download";worker="producer";created_at=1.};items}

let test_download_preserves_original_bytes () =
  with_base_path (fun base_path ->
    let pdf = "%PDF-1.7\n\000original binary\255" in
    let binary = filed_binary ~base_path ~request_id:"vr-download" ~index:1 ~format:(Option.get (Store.binary_format_of_string "pdf")) pdf in
    let text = "한글\r\nsecond line\r\n" in
    let items = [Store.Evidence_artifact {reference="artifact:report.txt";
      content=text;bytes=String.length text};binary] in
    List.iteri (fun index expected ->
      match Operator.file_to_yojson ~base_path ~index (access items) with
      | Error detail -> Alcotest.fail detail
      | Ok result ->
        Alcotest.(check string) "task_id matches" "task-download"
          Yojson.Safe.Util.(result |> member "task_id" |> to_string);
        Alcotest.(check string) "verification_id matches" "vr-download"
          Yojson.Safe.Util.(result |> member "verification_id" |> to_string);
        Alcotest.(check int) "item_index matches" index
          Yojson.Safe.Util.(result |> member "item_index" |> to_int);
        let encoded = Yojson.Safe.Util.(result |> member "body_base64" |> to_string) in
        Alcotest.(check string) "original bytes" expected (Base64.decode_exn encoded))
      [text;pdf])

(* A stored body is named by a content address. The store answers by the
   address alone, whatever file name the record shows. With one body stored and
   served under an agreeing record, the refusals that differ from it only in
   the recorded size or in the address name their own cause. An unreadable item
   and an index naming no item refuse too. *)
let stored_text = "a body this test stores"
let absent_text = "a body no test stores"

let body_item ~text ?(recorded_bytes = String.length text) reference =
  match
    Tool_output.make_artifact_ref ~sha256:(Agent_core_sha256.digest_string text)
      ~bytes:recorded_bytes ~preview:"" ~mime:"text/plain"
  with
  | Ok blob -> Store.Evidence_artifact_body { reference; blob }
  | Error error -> Alcotest.fail (Tool_output.make_error_to_string error)

let test_download_refuses_missing_or_partial_items () =
  with_base_path (fun base_path ->
    ignore
      (Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
         ~bytes:stored_text ~mime:"text/plain");
    let refusal items index =
      match Operator.file_to_yojson ~base_path ~index (access items) with
      | Error detail -> detail
      | Ok _ -> Alcotest.fail "incomplete evidence became a complete file" in
    (match
       Operator.file_to_yojson ~base_path ~index:0
         (access [ body_item ~text:stored_text "artifact:report.txt" ])
     with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail ("the agreeing record was refused: " ^ detail));
    Alcotest.(check string) "a record that disagrees with the stored bytes"
      "The stored text does not match its recorded size or SHA-256"
      (refusal
         [ body_item ~text:stored_text
             ~recorded_bytes:(String.length stored_text + 1) "artifact:report.txt" ]
         0);
    Alcotest.(check string) "an address that names nothing in the store"
      "The stored text is no longer in the blob store"
      (refusal [ body_item ~text:absent_text "artifact:gone.txt" ] 0);
    Alcotest.(check string) "an unreadable item keeps its own refusal"
      "No readable file snapshot was retained"
      (refusal
         [ Store.Evidence_artifact_unreadable
             { reference = "artifact:missing"; reason = Store.Evidence_missing } ]
         0);
    List.iter
      (fun index ->
         match Operator.file_to_yojson ~base_path ~index (access []) with
         | Error _ -> ()
         | Ok _ -> Alcotest.fail "an index that names no item answered")
      [ -1; 0; 1 ])

(* A text too large for the record was stored whole in the blob store. The
   operator download serves the stored bytes while they match the record, and
   refuses them once the stored bytes change. *)
let test_download_serves_a_stored_body_whole () =
  with_base_path (fun base_path ->
    let text = String.concat "\n" (List.init 3000 (fun n -> Printf.sprintf "line %04d of a long report" n)) in
    let blob =
      Tool_blob_store.put_durable (Tool_blob_store.create ~base_path) ~bytes:text ~mime:"text/plain" in
    let serve blob =
      Operator.file_to_yojson ~base_path ~index:0
        (access [ Store.Evidence_artifact_body { reference = "artifact:report.txt"; blob } ]) in
    (match serve blob with
     | Error detail -> Alcotest.fail detail
     | Ok result ->
       let open Yojson.Safe.Util in
       Alcotest.(check string) "the stored text comes back whole" text
         (Base64.decode_exn (result |> member "body_base64" |> to_string));
       Alcotest.(check string) "under its recorded digest"
         (Agent_core_sha256.to_hex blob.Tool_output.sha256)
         (result |> member "sha256" |> to_string));
    (* Bytes that no longer match their address are refused by the store
       itself, before the record is consulted. *)
    let blob_hex = Agent_core_sha256.to_hex blob.Tool_output.sha256 in
    let blob_path =
      Filename.concat
        (Filename.concat
           (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path))
           (String.sub blob_hex 0 2))
        blob_hex
    in
    Fs_compat.save_file blob_path "bytes that are not the stored text";
    (match serve blob with
     | Error detail ->
       Alcotest.(check string) "changed bytes are refused as a digest mismatch"
         "The stored text does not match its recorded size or SHA-256" detail
     | Ok _ -> Alcotest.fail "changed stored bytes were served"))

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "failed to construct loopback request authority"

let http_get_evidence ~router ?(headers = []) target =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let output=Buffer.create 1024 in
    let connection=Httpun.Server_connection.create (fun reqd ->
      Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd)) in
    let extra_headers =
      String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
    in
    let wire="GET " ^ target ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n" ^ extra_headers ^ "\r\n" in
    let input=Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () = match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes=List.fold_left (fun count (iov:Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);count+iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);drain ()
      | `Yield | `Close _ -> () in
    drain ();
    let lines=String.split_on_char '\n' (Buffer.contents output) in
    let status=match lines with
      | first::_ -> (match String.split_on_char ' ' first with _::code::_ -> int_of_string code | _ -> Alcotest.fail "invalid HTTP status")
      | [] -> Alcotest.fail "missing HTTP status" in
    let rec body = function "\r"::rest -> String.concat "\n" rest | _::rest -> body rest | [] -> Alcotest.fail "missing HTTP body" in
    status,Yojson.Safe.from_string (body lines))

let test_actual_download_route_and_local_export () =
  let open Masc in
  with_base_path_env (fun _env base ->
    Fun.protect ~finally:Server_startup_state.reset (fun () ->
      ignore (Server_startup_state.mark_state_ready ());
      Masc_test_rbac_fixture.with_fixture ~base_path:base (fun fx ->
        let state=Mcp_server.For_testing.create_state ~base_path:base in
        let admin = Masc_test_rbac_fixture.admin_headers fx in
        let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
        let prior=Server_auth.For_testing.snapshot_server_state () in
        Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state prior) (fun () ->
          Server_auth.publish_server_state state;
          let router=Server_routes_http_routes_verification.add_routes (Masc.Http_server_eio.Router.create ()) in
          let pdf="%PDF-1.7\n" ^ String.make ceiling 'p' in
          let binary=filed_binary ~base_path:base ~request_id:"vr-http-body" ~index:0 ~format:(Option.get (Store.binary_format_of_string "pdf")) pdf in
          let png=png_of_length (ceiling+1) in
          let image=filed_binary ~base_path:base ~request_id:"vr-http-body" ~index:1 ~format:(Option.get (Store.binary_format_of_string "png")) png in
          let output=`Assoc ["task_title",`String "download selected evidence";"required_artifacts",`List [];
            "submitted_evidence",`List (List.map Store.submitted_evidence_item_to_yojson [binary;image])] in
          let request=match Verification.create_request ~base_path:base ~task_id:"task-http-download" ~worker:"producer" ~output ~criteria:[] () with
            | Ok value -> value | Error detail -> Alcotest.fail detail in
          let target ?(task_id=request.task_id) ?(index="0") ?(expected_base=base) () =
            Uri.to_string (Uri.make ~path:"/api/v1/verification/evidence" ~query:[
              "task_id",[task_id];"verification_id",[request.id];"item_index",[index];
              "expected_base_path",[expected_base];"expected_masc_root",[Common.masc_dir_from_base_path ~base_path:base]] ()) in
          let get ?headers target=http_get_evidence ~router ?headers target in
          let denied status ?headers target =
            let actual,body=get ?headers target in
            Alcotest.(check int) "HTTP boundary refusal" status actual;
            Alcotest.(check bool) "no binary payload on refusal" false
              (match Yojson.Safe.Util.member "result" body with `Null -> false | _ -> true) in
          denied 401 (target ());
          denied 403 ~headers:worker (target ());
          denied 403 ~headers:admin_pat (target ());
          denied 403 ~headers:player (target ());
          denied 409 ~headers:admin (target ~expected_base:(Filename.concat base "another-workspace") ());
          denied 400 ~headers:admin (target ~task_id:"another-task" ());
          denied 400 ~headers:admin (target ~index:"-1" ());
          denied 400 ~headers:admin (target ~index:"2" ());
          List.iteri (fun item_idx (original,name) ->
            let status,wire=get ~headers:admin (target ~index:(string_of_int item_idx) ()) in
            Alcotest.(check int) "large retained file is downloadable" 200 status;
            let open Yojson.Safe.Util in
            Alcotest.(check bool) "download response ok" true (wire |> member "ok" |> to_bool);
            let result = wire |> member "result" in
            Alcotest.(check string) "download task_id matches" request.task_id
              (result |> member "task_id" |> to_string);
            Alcotest.(check string) "download verification_id matches" request.id
              (result |> member "verification_id" |> to_string);
            Alcotest.(check int) "download item_index matches" item_idx
              (result |> member "item_index" |> to_int);
            Alcotest.(check string) "original filename retained" name
              (result |> member "name" |> to_string);
            Alcotest.(check string) "real HTTP preserves original binary" original
              (Base64.decode_exn (result |> member "body_base64" |> to_string)))
            [pdf,"shot-0.pdf";png,"shot-1.png"];
          (match Operator.previews ~base_path:base [binary;image] with
          | [Some (Operator.Withheld Operator.Not_image_format);
             Some (Operator.Withheld (Operator.Over_delivery_ceiling _))] -> ()
          | _ -> Alcotest.fail "operator download changed model-facing preview rules");
          let path=match binary with
            | Store.Evidence_artifact_binary {body=Some relative;_} ->
              Filename.concat (Common.masc_dir_from_base_path ~base_path:base) relative
            | _ -> Alcotest.fail "binary was not retained" in
          let changed=Bytes.of_string pdf in
          Bytes.set changed (Bytes.length changed-1) 'q';
          Fs_compat.save_file path (Bytes.to_string changed);
          denied 400 ~headers:admin (target ());
          Fs_compat.save_file path (pdf ^ "extra");
          denied 400 ~headers:admin (target ())))))

let () =
  Alcotest.run "Verification operator evidence"
    [ ( "download", [
        Alcotest.test_case "actual HTTP permissions, identity and large binary download" `Quick test_actual_download_route_and_local_export;
        Alcotest.test_case "original text and non-image binary bytes round trip" `Quick test_download_preserves_original_bytes;
        Alcotest.test_case "partial and missing snapshots cannot be saved as complete files" `Quick test_download_refuses_missing_or_partial_items;
        Alcotest.test_case "a stored body is served whole" `Quick
          test_download_serves_a_stored_body_whole;
      ] )
    ; ( "preview"
      , [ Alcotest.test_case "an image under the ceiling is inline" `Quick
            test_an_image_under_the_ceiling_is_inline
        ; Alcotest.test_case "the ceiling is inclusive" `Quick
            test_the_ceiling_is_inclusive_and_one_more_byte_is_withheld
        ; Alcotest.test_case "a missing or unfiled body is named" `Quick
            test_a_missing_or_unfiled_body_is_named
        ; Alcotest.test_case "a body path outside the evidence directory is not read" `Quick
            test_a_body_path_outside_the_evidence_directory_is_not_read
        ; Alcotest.test_case "formats that never show are not read" `Quick
            test_formats_that_never_show_are_not_read
        ; Alcotest.test_case "the budget is spent in item order on exact bytes" `Quick
            test_the_response_budget_is_spent_in_item_order_and_counts_exact_bytes
        ; Alcotest.test_case "a withheld image does not spend the budget" `Quick
            test_a_withheld_image_does_not_spend_the_budget
        ] )
    ; ( "wire"
      , [ Alcotest.test_case "other kinds and persisted json are untouched" `Quick
            test_other_kinds_have_no_preview_and_json_is_the_persisted_json
        ; Alcotest.test_case "an unavailable access is the persisted json" `Quick
            test_an_unavailable_access_is_the_persisted_json
        ; Alcotest.test_case "the TUI decodes what the server writes" `Quick
            test_the_tui_decodes_what_the_server_writes
        ; Alcotest.test_case "changed bytes are withheld through the TUI decoder" `Quick
            test_changed_bytes_are_withheld_and_the_tui_retains_the_identity_mismatch
        ] )
    ]
