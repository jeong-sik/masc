(** Artifact lookup helpers and actual HTTP routing, including operator
    authorization, workspace admission, and exact binary responses. *)

module A = Server_routes_http_routes_artifacts
module B = Tool_blob_store
module Http = Masc.Http_server_eio
module O = Tool_output

let with_temp_base_path f =
  let dir = Filename.temp_file "masc_artifacts_test" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let cleanup () =
    let rec rm path =
      if Sys.file_exists path then
        if Sys.is_directory path then begin
          Array.iter (fun n -> rm (Filename.concat path n)) (Sys.readdir path);
          Unix.rmdir path
        end
        else Unix.unlink path
    in
    try rm dir with _ -> ()
  in
  let r = try Ok (f dir) with e -> Error e in
  cleanup ();
  match r with Ok v -> v | Error e -> raise e

(* --- sha256 validation --- *)

let test_valid_sha256 () =
  Alcotest.(check bool) "exact 64 lowercase hex" true
    (Result.is_ok
       (B.validate_sha256
          "abc1234567890123456789012345678901234567890123456789012345678901"));
  Alcotest.(check bool) "uppercase hex" false
    (Result.is_ok
       (B.validate_sha256
          "ABC1234567890123456789012345678901234567890123456789012345678901"));
  Alcotest.(check bool) "63 chars" false
    (Result.is_ok
       (B.validate_sha256
          "abc123456789012345678901234567890123456789012345678901234567890"));
  Alcotest.(check bool) "65 chars" false
    (Result.is_ok
       (B.validate_sha256
          "abc12345678901234567890123456789012345678901234567890123456789012"));
  Alcotest.(check bool) "non-hex char" false
    (Result.is_ok
       (B.validate_sha256
          "ghi1234567890123456789012345678901234567890123456789012345678901"));
  Alcotest.(check bool) "empty" false (Result.is_ok (B.validate_sha256 ""))

let test_artifact_bytes_require_operator_auth () =
  Alcotest.(check bool)
    "route authority is CanAdmin"
    true
    (A.artifact_read_permission = Masc_domain.CanAdmin);
  Alcotest.(check bool)
    "worker cannot dereference exact bytes"
    false
    (Masc_domain.has_permission Masc_domain.Worker A.artifact_read_permission);
  Alcotest.(check bool)
    "admin can dereference exact bytes"
    true
    (Masc_domain.has_permission Masc_domain.Admin A.artifact_read_permission)

let http_request ~path ?(headers = []) ?origin () =
  let has_origin =
    List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
  in
  let origin_hdr =
    match origin with
    | Some value when not has_origin -> [ "origin", value ]
    | Some _ | None -> []
  in
  let all_headers =
    headers @ origin_hdr @ [ "host", "localhost"; "content-length", "0" ]
  in
  Httpun.Request.create
    ~headers:(Httpun.Headers.of_list all_headers)
    `GET
    path
;;

let request_trust_policy =
  match Server_request_authority.make_trust_policy
    ~bind_host:"localhost" ~bind_port:80 ~https_port:None ~explicit_base_url:None with
  | Ok policy -> policy
  | Error error ->
    Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
;;

let dispatch ?(body = "") router request =
  let response_buf = Buffer.create 1024 in
  let conn =
    Httpun.Server_connection.create (fun reqd ->
      let request = Httpun.Reqd.request reqd in
      let reqd = Masc.Http_reqd.of_httpun reqd in
      match Server_request_authority.classify_http1_request
        ~trust_policy:request_trust_policy request with
      | Server_request_authority.Single authority ->
        Server_request_authority.with_current authority (fun () ->
          Http.Router.dispatch router request reqd)
      | Server_request_authority.Missing
      | Server_request_authority.Multiple
      | Server_request_authority.Malformed
      | Server_request_authority.Untrusted ->
        Alcotest.fail "test request must have an admitted authority")
  in
  let request_head =
    Printf.sprintf
      "%s %s HTTP/1.1\r\n%s"
      (Httpun.Method.to_string request.Httpun.Request.meth)
      request.Httpun.Request.target
      (Httpun.Headers.to_string request.Httpun.Request.headers)
  in
  let wire = request_head ^ body in
  let bytes =
    Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire
  in
  let rec feed off =
    let remaining = Bigstringaf.length bytes - off in
    if remaining > 0
    then (
      let consumed =
        Httpun.Server_connection.read conn bytes ~off ~len:remaining
      in
      if consumed <= 0 then Alcotest.fail "httpun test feed made no progress";
      feed (off + consumed))
  in
  feed 0;
  let rec flush () =
    match Httpun.Server_connection.next_write_operation conn with
    | `Write iovecs ->
      List.iter
        (fun (iov : Bigstringaf.t Httpun.IOVec.t) ->
           Buffer.add_string
             response_buf
             (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len))
        iovecs;
      let written =
        List.fold_left
          (fun total (iov : Bigstringaf.t Httpun.IOVec.t) -> total + iov.len)
          0
          iovecs
      in
      Httpun.Server_connection.report_write_result conn (`Ok written);
      flush ()
    | `Yield | `Close _ -> ()
  in
  flush ();
  Buffer.contents response_buf
;;

let status_of_response response =
  match String.split_on_char ' ' response with
  | _ :: status :: _ -> int_of_string status
  | _ -> Alcotest.failf "could not parse response status: %S" response
;;

let headers_and_body response =
  match Astring.String.cut ~sep:"\r\n\r\n" response with
  | None -> Alcotest.fail "HTTP response has no header terminator"
  | Some (head, body) ->
    let lines = String.split_on_char '\n' head in
    let headers = match lines with
      | [] -> Alcotest.fail "HTTP response has no status line"
      | _status :: fields ->
        List.map (fun field ->
          match Astring.String.cut ~sep:":" field with
          | Some (name, value) -> String.lowercase_ascii name, String.trim value
          | None -> Alcotest.failf "invalid HTTP header: %S" field) fields
        |> Httpun.Headers.of_list
    in
    headers, body
;;

let check_workspace_receipt expected response =
  let headers, _ = headers_and_body response in
  Alcotest.(check (list string)) "workspace admission receipt" expected
    (Httpun.Headers.get_multi headers "x-masc-workspace-read")
;;

let test_artifact_route_enforces_admin_token () =
  with_temp_base_path (fun base_path ->
    Eio_main.run (fun _env ->
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
        let admin = Masc_test_rbac_fixture.admin_headers fx in
        let store = B.create ~base_path in
        let payload = "operator-only exact artifact bytes" in
        let sha256 =
          match B.put store ~bytes:payload ~mime:"text/plain" with
          | O.Stored { sha256; _ } -> sha256
        in
        let saved_state = Server_auth.For_testing.snapshot_server_state () in
        Fun.protect
          ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ saved_state)
          (fun () ->
             let state = Masc.Mcp_server.For_testing.create_state ~base_path in
             Server_auth.For_testing.restore_server_state (Some state);
             let router = A.add_routes (Http.Router.create ()) in
             let path = "/api/v1/artifacts/" ^ sha256 in
             let anonymous = dispatch router (http_request ~path ()) in
             let worker_response =
               dispatch router (http_request ~path ~headers:worker ())
             in
             let admin_pat_response =
               dispatch router (http_request ~path ~headers:admin_pat ())
             in
             let admin_response =
               dispatch router (http_request ~path ~headers:admin ())
             in
             Alcotest.(check int) "anonymous denied" 401 (status_of_response anonymous);
             Alcotest.(check int) "Worker denied" 403 (status_of_response worker_response);
             Alcotest.(check int) "Admin PAT denied CanAdmin" 403 (status_of_response admin_pat_response);
             Alcotest.(check int) "Admin session allowed" 200 (status_of_response admin_response);
             Alcotest.(check bool)
               "Admin receives exact bytes"
               true
               (Astring.String.is_infix ~affix:payload admin_response);
             let binary = "\000\255board\128attachment" in
             let binary_sha =
               match B.put store ~bytes:binary ~mime:"application/octet-stream" with
               | O.Stored { sha256; _ } -> sha256
             in
             let raw_path = "/api/v1/artifact-bytes/" ^ binary_sha in
             let anonymous_raw = dispatch router (http_request ~path:raw_path ()) in
             let worker_raw = dispatch router (http_request ~path:raw_path ~headers:worker ()) in
             let admin_raw = dispatch router (http_request ~path:raw_path ~headers:admin ()) in
             Alcotest.(check int) "raw anonymous denied" 401 (status_of_response anonymous_raw);
             Alcotest.(check int) "raw Worker denied" 403 (status_of_response worker_raw);
             Alcotest.(check int) "raw Admin allowed" 200 (status_of_response admin_raw);
             Alcotest.(check bool) "raw response keeps binary bytes" true
               (Astring.String.is_infix ~affix:binary admin_raw);
             Alcotest.(check bool) "raw response is a download" true
               (Astring.String.is_infix ~affix:"application/octet-stream" admin_raw);
             check_workspace_receipt [] admin_raw;
             let encode = Uri.pct_encode ~component:`Query_value in
             let base = Unix.realpath base_path in
             let root = Unix.realpath
               (Masc.Workspace.masc_dir (Masc.Mcp_server.workspace_config state)) in
             let bound_path = raw_path ^ "?expected_base_path=" ^ encode base
               ^ "&expected_masc_root=" ^ encode root in
             let matched = dispatch router (http_request ~path:bound_path ~headers:admin ()) in
             Alcotest.(check int) "matched raw read succeeds" 200 (status_of_response matched);
             check_workspace_receipt ["matched-v1"] matched;
             let headers, body = headers_and_body matched in
             Alcotest.(check string) "matched read preserves the entire binary body" binary body;
             List.iter (fun (name, value) ->
               Alcotest.(check (option string)) name (Some value)
                 (Httpun.Headers.get headers name))
               [ "content-type", "application/octet-stream"
               ; "content-length", string_of_int (String.length binary)
               ; "cache-control", "no-store"
               ; "x-content-type-options", "nosniff"
               ; "content-disposition", "attachment; filename=artifact-" ^ binary_sha ^ ".bin"
               ];
             List.iter (fun (headers, expected_status) ->
               let refused = dispatch router (http_request ~path:bound_path ~headers ()) in
               Alcotest.(check int) "bound read still requires Admin" expected_status
                 (status_of_response refused);
               check_workspace_receipt [] refused)
               [ [], 401; worker, 403 ];
             List.iter (fun (query, expected_status) ->
               let response = dispatch router
                 (http_request ~path:(raw_path ^ "?" ^ query) ~headers:admin ()) in
               Alcotest.(check int) "invalid workspace cannot read bytes" expected_status
                 (status_of_response response);
               check_workspace_receipt [] response;
               let _, body = headers_and_body response in
               Alcotest.(check bool) "refusal excludes artifact body" false
                 (Astring.String.is_infix ~affix:binary body))
               [ "expected_base_path=" ^ encode (base ^ "-foreign")
                   ^ "&expected_masc_root=" ^ encode root, 409
               ; "expected_base_path=" ^ encode base, 400
               ; "expected_base_path=" ^ encode base
                   ^ "&expected_masc_root=" ^ encode root
                   ^ "&expected_masc_root=" ^ encode root, 400
               ];
             let unbound_again = dispatch router (http_request ~path:raw_path ~headers:admin ()) in
             Alcotest.(check int) "later unbound read succeeds" 200 (status_of_response unbound_again);
             check_workspace_receipt [] unbound_again;
             let source = Filename.concat base_path "oversized.bin" in
             let fd = Unix.openfile source [ Unix.O_CREAT; Unix.O_WRONLY ] 0o600 in
             Fun.protect
               ~finally:(fun () -> Unix.close fd)
               (fun () -> Unix.ftruncate fd (A.maximum_artifact_response_bytes + 1));
             let oversized : O.artifact_ref =
               B.put_file_durable store ~path:source ~mime:"application/octet-stream"
             in
             let oversized_path = "/api/v1/artifact-bytes/" ^ oversized.sha256 in
             let oversized_response =
               dispatch router (http_request ~path:oversized_path ~headers:admin ())
             in
             Alcotest.(check int) "oversized raw artifact refused" 413
               (status_of_response oversized_response);
             Alcotest.(check bool) "response states the byte limit" true
               (Astring.String.is_infix ~affix:"maximum_bytes" oversized_response)))))
;;

(* Generated media is kept in the attachment store, which records the media
   type only when the bytes carry its signature, so each payload starts with a
   RIFF/WAVE header. [persist_result] returns the attachment URL; published
   artifacts and wiki pages embed the same bytes at the media path, which the
   voice router serves and these tests read. *)
let wav_header = "RIFF\x24\x00\x00\x00WAVEfmt "

let persist_generated_audio ~base_path payload =
  match Masc.Keeper_chat_media_store.persist_result
    ~base_dir:base_path ~media_type:"audio/wav" ~data:payload with
  | Ok (sha256, _) -> Media_ref_scan.media_path sha256
  | Error detail -> Alcotest.fail detail
;;

let test_generated_audio_workspace_receipt () =
  with_temp_base_path (fun base_path ->
    Eio_main.run (fun _env ->
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
        let headers = Masc_test_rbac_fixture.admin_headers fx in
        let saved = Server_auth.For_testing.snapshot_server_state () in
        Fun.protect
          ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved)
          (fun () ->
            let state = Masc.Mcp_server.For_testing.create_state ~base_path in
            Server_auth.For_testing.restore_server_state (Some state);
            let payload = wav_header ^ "\000\255audio\128bytes" in
            let path = persist_generated_audio ~base_path payload in
            let router = Server_routes_http_routes_voice.add_routes (Http.Router.create ()) in
            let encode = Uri.pct_encode ~component:`Query_value in
            let base = Unix.realpath base_path in
            let root = Unix.realpath (Masc.Workspace.masc_dir (Masc.Mcp_server.workspace_config state)) in
            let query base = "?expected_base_path=" ^ encode base
              ^ "&expected_masc_root=" ^ encode root in
            let matched = dispatch router (http_request ~path:(path ^ query base) ~headers ()) in
            Alcotest.(check int) "original workspace reads generated audio" 200 (status_of_response matched);
            check_workspace_receipt ["matched-v1"] matched;
            let resp_headers, body = headers_and_body matched in
            Alcotest.(check string) "audio bytes are unchanged" payload body;
            Alcotest.(check (option string)) "audio MIME" (Some "audio/wav")
              (Httpun.Headers.get resp_headers "content-type");
            let refused = dispatch router
              (http_request ~path:(path ^ query (base ^ "-other")) ~headers ()) in
            Alcotest.(check int) "different workspace cannot supply playback bytes" 409
              (status_of_response refused);
            check_workspace_receipt [] refused;
            let unbound = dispatch router (http_request ~path ~headers ()) in
            check_workspace_receipt [] unbound;
            let _, original = headers_and_body unbound in
            Alcotest.(check string) "receipt is scoped to the bound request" payload original))))
;;

let test_generated_media_cors_and_read_authority () =
  with_temp_base_path (fun base_path ->
    Eio_main.run (fun _env ->
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let worker_session = Masc_test_rbac_fixture.worker_headers fx in
        let saved = Server_auth.For_testing.snapshot_server_state () in
        Fun.protect
          ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved)
          (fun () ->
            let state = Masc.Mcp_server.For_testing.create_state ~base_path in
            Server_auth.For_testing.restore_server_state (Some state);
            let payload = wav_header ^ "\000\255media\128bytes" in
            let path = persist_generated_audio ~base_path payload in
            let router = Server_routes_http_routes_voice.add_routes (Http.Router.create ()) in
            List.iter (fun (origin, expected_origin) ->
              let response = dispatch router (http_request ~path ~headers:worker ?origin ()) in
              Alcotest.(check int) "authenticated reader receives media" 200
                (status_of_response response);
              let headers, body = headers_and_body response in
              Alcotest.(check string) "the complete media body is preserved" payload body;
              Alcotest.(check (option string)) "only an admitted Origin is reflected"
                expected_origin (Httpun.Headers.get headers "access-control-allow-origin");
              Alcotest.(check (option string)) "credentials follow Origin admission"
                (Option.map (fun _ -> "true") expected_origin)
                (Httpun.Headers.get headers "access-control-allow-credentials");
              Alcotest.(check (option string)) "responses vary by Origin" (Some "Origin")
                (Httpun.Headers.get headers "vary");
              Alcotest.(check (option string)) "the media MIME type is preserved"
                (Some "audio/wav") (Httpun.Headers.get headers "content-type");
              Alcotest.(check (option string)) "the media length is preserved"
                (Some (string_of_int (String.length payload)))
                (Httpun.Headers.get headers "content-length"))
              [ Some "http://localhost", Some "http://localhost"
              ; Some "https://foreign.example", None
              ; Some "not a serialized origin", None
              ; None, None
              ];
            (* Unauthenticated requests answer 401 regardless of Origin, while a
               browser session from a foreign Origin is refused with 403. Either
               way no media byte leaves. *)
            List.iter (fun (headers, origin, expected_status) ->
              let response = dispatch router (http_request ~path ~headers ?origin ()) in
              Alcotest.(check int) "unauthenticated or cross-origin session refused"
                expected_status (status_of_response response);
              let _, body = headers_and_body response in
              Alcotest.(check bool) "refused response excludes media" false
                (Astring.String.is_infix ~affix:payload body))
              [ [], Some "http://localhost", 401
              ; [], Some "https://foreign.example", 401
              ; worker_session, Some "https://foreign.example", 403
              ]))))
;;

(* --- blob_response shape --- *)

let assert_json_field key expected json =
  match Yojson.Safe.Util.member key json with
  | `String s -> Alcotest.(check string) key expected s
  | _ -> Alcotest.failf "%s missing or wrong type" key

let test_not_found () =
  with_temp_base_path (fun dir ->
      let json, status =
        A.blob_response ~base_path:dir ~sha256:(String.make 64 'a')
      in
      Alcotest.(check bool) "404 not found" true (status = `Not_found);
      assert_json_field "error" "not found" json)

let test_hit_returns_envelope () =
  with_temp_base_path (fun dir ->
      let store = B.create ~base_path:dir in
      let payload = "the actual blob bytes" in
      let stored = B.put store ~bytes:payload ~mime:"text/plain" in
      match stored with
      | O.Stored { sha256; _ } ->
          let json, status = A.blob_response ~base_path:dir ~sha256 in
          Alcotest.(check bool) "200 OK" true (status = `OK);
          assert_json_field "sha256" sha256 json;
          assert_json_field "mime" "text/plain" json;
          assert_json_field "content" payload json;
          (match Yojson.Safe.Util.member "bytes" json with
           | `Int n ->
               Alcotest.(check int) "byte count"
                 (String.length payload) n
           | _ -> Alcotest.fail "bytes field missing"))

let test_corporation_farm_http () =
  let module Farm = Server_routes_http_routes_corp_farm in
  with_temp_base_path (fun base_path ->
    Masc_test_rbac_fixture.with_fixture_eio ~base_path (fun fx ->
      let saved = Server_auth.For_testing.snapshot_server_state () in
      Fun.protect
        ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved)
        (fun () ->
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          Server_auth.For_testing.restore_server_state (Some state);
          let router = Farm.add_routes (Http.Router.create ()) in
          let actor = Masc_test_rbac_fixture.admin_actor fx in
          let journal =
            Filename.concat
              (Masc.Workspace.masc_dir (Masc.Mcp_server.workspace_config state))
              "corporation-exchange-events.jsonl"
          in
          let read () = In_channel.with_open_bin journal In_channel.input_all in
          let write bytes = Out_channel.with_open_bin journal (fun oc -> output_string oc bytes) in
          let rpc ?(expected = 200) request_id tool_name args =
            let body = Yojson.Safe.to_string
                (`Assoc [ "request_id", `String request_id;
                          "tool_name", `String tool_name; "args", `Assoc args ]) in
            let headers =
              Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost" ~unsafe:true fx
              @ [ "host", "localhost"; "content-type", "application/json";
                  "content-length", string_of_int (String.length body) ] in
            let request = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers)
                `POST "/api/v2/corporation-farm/rpc" in
            let response = dispatch ~body router request in
            Alcotest.(check int) response expected (status_of_response response);
            Yojson.Safe.from_string (snd (headers_and_body response))
          in
          let snapshot ?(expected = 200) query =
            let path = "/api/v2/corporation-farm/snapshot" ^ query in
            let headers = Masc_test_rbac_fixture.admin_headers fx in
            let response = dispatch router (http_request ~path ~headers ()) in
            Alcotest.(check int) response expected (status_of_response response);
            Yojson.Safe.from_string (snd (headers_and_body response))
          in
          let role query expected =
            assert_json_field "principal_role" expected
              (Yojson.Safe.Util.member "projection" (snapshot query))
          in
          let check_replay expected json =
            Alcotest.(check bool) "idempotent replay" expected
              (Yojson.Safe.Util.member "idempotent_replay" json |> Yojson.Safe.Util.to_bool)
          in
          let fund amount = [ "actor_id", `String actor; "amount_mc", `Int amount ] in
          role "?lens=shareholder" "public_spectator";
          check_replay false (rpc "fund" "masc_corp_fund_wallet" (fund 100));
          ignore (rpc "inc" "masc_corp_incorporate"
            [ "symbol", `String "CORP"; "founder_id", `String actor;
              "initial_capital_mc", `Int 10; "authorized_shares", `Int 10;
              "quorum_bps", `Int 5000 ]);
          role "" "public_spectator";
          role "?lens=unknown" "public_spectator";
          role "?lens=shareholder&holder_id=someone-else" "public_spectator";
          role "?lens=shareholder" "shareholder_observer";
          role "?lens=director&corp_id=unknown" "public_spectator";
          role "?lens=director&corp_id=CORP" "corp_director";
          let prefix = read () in
          write (prefix ^ "{\"request_id\":");
          check_replay true (rpc "fund" "masc_corp_fund_wallet" (fund 100));
          Alcotest.(check string) "only torn suffix removed" prefix (read ());
          ignore (rpc ~expected:409 "fund" "masc_corp_fund_wallet" (fund 101));
          check_replay false (rpc "fund2" "masc_corp_fund_wallet" (fund 5));
          let damaged = "{broken}\n" ^ read () in
          write damaged;
          let error = snapshot ~expected:503 "" |> Yojson.Safe.Util.member "error"
              |> Yojson.Safe.Util.to_string in
          Alcotest.(check bool) "interior corruption includes row number" true
            (String.starts_with ~prefix:"journal_corruption: complete row 1:" error);
          Alcotest.(check string) "interior corruption preserved" damaged (read ()))))
;;

let () =
  Alcotest.run "artifacts_endpoint"
    [
      ( "sha256 validation",
        [ Alcotest.test_case "valid + invalid forms" `Quick test_valid_sha256
        ; Alcotest.test_case "exact bytes require operator auth" `Quick
            test_artifact_bytes_require_operator_auth
        ; Alcotest.test_case "route enforces Admin bearer" `Quick
            test_artifact_route_enforces_admin_token
        ; Alcotest.test_case "generated audio retains workspace receipt" `Quick
            test_generated_audio_workspace_receipt
        ; Alcotest.test_case "generated media checks Origin and read authority" `Quick
            test_generated_media_cors_and_read_authority
        ] );
      ( "corporation farm HTTP",
        [ Alcotest.test_case "role admission and journal round trip" `Quick
            test_corporation_farm_http ] );
      ( "blob_response",
        [
          Alcotest.test_case "not found" `Quick test_not_found;
          Alcotest.test_case "hit returns envelope" `Quick
            test_hit_returns_envelope;
        ] );
    ]
