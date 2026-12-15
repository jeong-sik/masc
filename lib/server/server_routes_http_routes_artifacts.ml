(** Tool blob store HTTP surface.

    Lazy-fetch endpoint for the dashboard. Tool outputs externalized by
    [Tool_bridge.maybe_externalize] live in
    [<workspace-base-path>/.masc/tool_blobs/<sha[0..1]>/<sha>]; the dashboard
    UI displays the blob marker preview by default and fetches full
    bytes on demand via:

      GET /api/v1/artifacts/<sha256>

    Response (200): JSON envelope
      { "sha256": ..., "bytes": <int>, "mime": "text/plain",
        "content": "<the bytes>" }

    Errors:
      400 — malformed sha256 (not 64 hex chars)
      404 — sha256 not in store
      413 — artifact exceeds the 32 MiB whole-response limit
      503 — stored artifact unreadable

    The JSON route is HTTP/1 only: the H2 gateway serves only the raw-bytes
    [GET /api/v1/artifact-bytes/<sha256>]. *)

open Server_utils
open Server_auth

module Http = Http_server_eio

let artifact_read_permission = Masc_domain.CanAdmin

(* Whole responses are materialised by both HTTP backends. Bound their
   largest single allocation before serving any bytes. *)
let maximum_artifact_response_bytes = Tool_blob_store.max_served_bytes

let artifact_bytes ~base_path ~sha256 =
  Systhread_host.run ~label:__FUNCTION__ (fun () ->
    Tool_blob_store.fetch_bounded
      (Tool_blob_store.create ~base_path)
      ~sha256
      ~max_bytes:maximum_artifact_response_bytes)
;;

let too_large_response actual maximum =
  `Assoc
    [ "error", `String "artifact too large for HTTP download"
    ; "bytes", `Int actual
    ; "maximum_bytes", `Int maximum
    ]
;;

let blob_response ~base_path ~sha256 =
  let store = Tool_blob_store.create ~base_path in
  match
    Tool_blob_store.fetch_bounded
      store ~sha256 ~max_bytes:maximum_artifact_response_bytes
  with
  | Ok None ->
      ( `Assoc
          [
            ("error", `String "not found");
            ("sha256", `String sha256);
          ],
        `Not_found )
  | Ok (Some bytes) ->
      ( `Assoc
          [
            ("sha256", `String sha256);
            ("bytes", `Int (String.length bytes));
            ("mime", `String "text/plain");
            ("content", `String bytes);
          ],
        `OK )
  | Error (Tool_blob_store.Too_large { actual; maximum; _ }) ->
      too_large_response actual maximum, `Payload_too_large
  | Error
      ((Tool_blob_store.Invalid_sha256 _
       | Tool_blob_store.Owned_read_failed _
       | Tool_blob_store.Invalid_max_bytes _
       | Tool_blob_store.Integrity_mismatch _) as error) ->
      Log.Misc.error
        "tool blob read failed sha256=%s cause=%s"
        sha256
        (Tool_blob_store.fetch_error_to_string error);
      ( `Assoc
          [ ("error", `String "tool blob read failed")
          ; ("sha256", `String sha256)
          ]
      , `Service_unavailable )

(* Pages the artifact a Keeper's recorded tool result names. The request names
   the Keeper and the execution; the digest comes from the server's record. *)
let keeper_tool_result_artifact_prefix = "/api/v1/keeper-tool-result-artifacts/"

let add_routes router =
  router
  |> Server_route.prefix_get (Server_route.Token_permission artifact_read_permission) "/api/v1/artifacts/" (fun state _agent_name request reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           let path = Http.Request.path request in
           match extract_path_param ~prefix:"/api/v1/artifacts/" path with
           | None ->
               respond_json_value_with_cors ~status:`Bad_request request reqd
                 (`Assoc [ ("error", `String "sha256 path parameter required") ])
           | Some raw ->
               (match Tool_blob_store.validate_sha256 raw with
                | Error invalid ->
                    respond_json_value_with_cors
                      ~status:`Bad_request
                      request
                      reqd
                      (`Assoc
                         [ ("error", `String "invalid sha256")
                         ; ( "reason",
                             `String
                               (Tool_blob_store.invalid_sha256_to_string invalid)
                           )
                         ])
                | Ok () ->
                    let json, status =
                      Systhread_host.run ~label:__FUNCTION__ (fun () ->
                        blob_response ~base_path ~sha256:raw)
                    in
                    respond_json_value_with_cors ~status request reqd json))
  |> Server_route.prefix_get (Server_route.Token_permission artifact_read_permission) "/api/v1/artifact-bytes/" (fun state _agent_name request reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           let path = Http.Request.path request in
           match extract_path_param ~prefix:"/api/v1/artifact-bytes/" path with
           | None ->
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (`Assoc [ "error", `String "sha256 path parameter required" ])
           | Some sha256 ->
             (match Tool_blob_store.validate_sha256 sha256 with
              | Error invalid ->
                respond_json_value_with_cors ~status:`Bad_request request reqd
                  (`Assoc [ "error", `String (Tool_blob_store.invalid_sha256_to_string invalid) ])
              | Ok () ->
                (match artifact_bytes ~base_path ~sha256 with
                 | Ok (Some bytes) ->
                   Http.Response.bytes ~content_type:"application/octet-stream"
                     ~headers:
                       ([ "cache-control", "no-store"
                        ; "x-content-type-options", "nosniff"
                        ; "content-disposition", "attachment; filename=artifact-" ^ sha256 ^ ".bin"
                        ] @ Server_auth.admitted_cors_headers request)
                     bytes reqd
                 | Ok None ->
                   respond_json_value_with_cors ~status:`Not_found request reqd
                     (`Assoc [ "error", `String "not found" ])
                 | Error (Tool_blob_store.Too_large { actual; maximum; _ }) ->
                   respond_json_value_with_cors ~status:`Payload_too_large request reqd
                     (too_large_response actual maximum)
                 | Error
                     ((Tool_blob_store.Invalid_sha256 _
                      | Tool_blob_store.Owned_read_failed _
                      | Tool_blob_store.Invalid_max_bytes _
                      | Tool_blob_store.Integrity_mismatch _) as error) ->
                   Log.Misc.error "tool blob raw read failed sha256=%s cause=%s"
                     sha256 (Tool_blob_store.fetch_error_to_string error);
                   respond_json_value_with_cors ~status:`Service_unavailable request reqd
                     (`Assoc [ "error", `String "tool blob read failed" ]))))
  |> Server_route.prefix_get (Server_route.Token_permission artifact_read_permission)
       keeper_tool_result_artifact_prefix (fun state _agent_name request reqd ->
         let config = Mcp_server.workspace_config state in
         match extract_path_param ~prefix:keeper_tool_result_artifact_prefix
                 (Http.Request.path request) with
         | None ->
           respond_json_value_with_cors ~status:`Bad_request request reqd
             (`Assoc [ "error", `String "keeper path parameter required" ])
         | Some keeper ->
           (* The operator permission opens the artifact routes. The body here
              is a Keeper's private record, so the caller must also be allowed
              to read that Keeper's private records, as on the redacted view. *)
           Server_auth_gate_wrappers.with_keeper_access reqd
             ~scope:Server_auth_context.Private_read ~keeper (fun () ->
               let status, json =
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Server_keeper_tool_result.artifact_response ~config ~keeper request)
               in
               respond_no_store_json_value
                 ~cors:(admitted_cors_headers request)
                 ~status:(status :> Httpun.Status.t) request reqd json))
