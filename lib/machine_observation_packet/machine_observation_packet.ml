open Result.Syntax

module Screen = struct
  type t = { width : int; height : int; png : string }

  let of_png png =
    match Rgb_png.dimensions png with
    | Some (width, height) when Rgb_png.has_complete_chunks png -> Ok { width; height; png }
    | Some _ | None -> Error "machine screen is not a complete PNG file"
end

module Screen_reference = struct
  type t = { width : int; height : int; uri : string; sha256 : string }

  let to_json r =
    `Assoc ["format", `String "png"; "width", `Int r.width; "height", `Int r.height;
      "png", `Assoc ["uri", `String r.uri; "sha256", `String r.sha256]]

  let of_json = function
    | `Assoc fields when List.sort String.compare (List.map fst fields)
                         = ["format"; "height"; "png"; "width"] ->
        (match List.assoc "format" fields, List.assoc "width" fields,
               List.assoc "height" fields, List.assoc "png" fields with
         | `String "png", `Int width, `Int height, `Assoc png
           when width > 0 && height > 0
                && List.sort String.compare (List.map fst png) = ["sha256"; "uri"] ->
             (match List.assoc "uri" png, List.assoc "sha256" png with
              | `String uri, `String sha256 when uri <> "" && sha256 <> "" ->
                  Ok { width; height; uri; sha256 }
              | _ -> Error "machine screen PNG reference needs its URI and SHA-256")
         | _ -> Error "machine screen must be a PNG with a positive size and its file reference")
    | _ -> Error "machine screen must name exactly format, width, height and png"
end

let reference_of bytes =
  let digest = Agent_core_sha256.(to_hex (digest_string bytes)) in
  digest, `Assoc ["uri", `String ("lane-evidence:" ^ digest); "sha256", `String digest]

let artifact ~id ~mime_type bytes =
  `Assoc ["id", `String id; "mime_type", `String mime_type;
    "data_base64", `String (Base64.encode_string bytes)]

(* The screen's PNG is its own image/png artifact. The host retains it as
   [evidence/<sha256>.png] and names it [lane-png:<sha256>]; the machine_live
   artifact keeps the screen's format and size and that name. *)
let with_screen ~row_id ~screen live =
  match screen, live with
  | None, _ -> Ok (live, [], [])
  | Some (_ : Screen.t), `Assoc fields when List.mem_assoc "screen" fields ->
      Error "machine_live already has a screen; the packet encoder writes it"
  | Some (screen : Screen.t), `Assoc fields ->
      let id = "machine-screen/" ^ row_id in
      let sha256, _ = reference_of screen.Screen.png in
      let reference = Screen_reference.to_json
          { Screen_reference.width = screen.Screen.width; height = screen.Screen.height;
            uri = "lane-png:" ^ sha256; sha256 } in
      Ok (`Assoc (fields @ ["screen", reference]),
          [`Assoc ["artifact_id", `String id]],
          [artifact ~id ~mime_type:"image/png" screen.Screen.png])
  | Some _, _ -> Error "machine_live must be an object to carry a screen"

let encode ~screen = function
  | `Assoc packet ->
      let* rows = match List.assoc_opt "rows" packet with
        | Some (`List rows) -> Ok rows | _ -> Error "machine packet requires rows" in
      let* rows, artifacts, screen = List.fold_left (fun acc row ->
        let* rows, artifacts, screen = acc in
        match row with
        | `Assoc fields ->
            (match List.assoc_opt "fields" fields with
             | Some (`Assoc values) ->
                 (match List.assoc_opt "machine_live" values with
                  | None -> Ok (row::rows, artifacts, screen)
                  | Some live ->
                      let* row_id = match List.assoc_opt "id" fields with
                        | Some (`String id) -> Ok id
                        | _ -> Error "machine row requires an id" in
                      let id = "machine-live/" ^ row_id in
                      let* live, screen_evidence, screen_artifacts = with_screen ~row_id ~screen live in
                      let bytes = Yojson.Safe.to_string live in
                      let _, reference = reference_of bytes in
                      let* evidence = match List.assoc_opt "evidence" fields with
                        | Some (`List evidence) -> Ok evidence | _ -> Error "machine row requires evidence" in
                      let row = `Assoc (List.map (fun (name,value) -> name,
                        if name = "fields" then `Assoc (("machine_live",reference) :: List.remove_assoc "machine_live" values)
                        else if name = "evidence" then
                          `List ((`Assoc ["artifact_id", `String id] :: screen_evidence) @ evidence)
                        else value) fields) in
                      let artifact = artifact ~id ~mime_type:"application/json" bytes in
                      Ok (row::rows, List.rev_append screen_artifacts (artifact::artifacts), None))
             | _ -> Error "machine row requires fields")
        | _ -> Error "machine row must be an object") (Ok ([],[],screen)) rows in
      (match screen with
       | Some _ -> Error "machine screen requires a row with machine_live"
       | None ->
           Ok (`Assoc (("rows", `List (List.rev rows)) :: ("artifacts", `List (List.rev artifacts))
             :: List.remove_assoc "rows" packet)))
  | _ -> Error "machine packet must be an object"
