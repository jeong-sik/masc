let uploaded_file ~upload_id ~bytes : Yojson.Safe.t =
  let digest = Agent_core_sha256.hex bytes in
  let id = "att_" ^ digest in
  `Assoc
    [ "ok", `Bool true
    ; "upload_id", `String upload_id
    ; "data", `Assoc
        [ "id", `String id
        ; "attachment_id", `String id
        ; "sha256", `String digest
        ; "url", `String ("/api/v1/attachments/" ^ id)
        ; "mime_type", `String "image/png"
        ; "kind", `String "image"
        ; "bytes", `Int (String.length bytes)
        ; "width", `Int 640
        ; "height", `Int 480
        ; "filename", `String "cap.png"
        ; "origin", `String "tool_capture"
        ; "created_at_unix", `Float 1234.
        ; "retention", `String "durable"
        ]
    ]
