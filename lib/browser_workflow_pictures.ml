module W = Browser_lane.Native_workflow
module S = Mcp_protocol.Mcp_types
open Result.Syntax

type place =
  { url : string
  ; title : string
  ; viewport : Browser_lane.Pointer.viewport
  ; region : W.region
  ; clicks : int list
  }

let mime_type = "image/png"

let taken ~index place png =
  `Assoc
    ((("index", `Int index)
      ::
      (match place with
       | Ok { url; title; viewport; region; clicks } ->
         [ "url", `String url
         ; "title", `String title
         ; "viewport", Browser_lane.Pointer.viewport_to_json viewport
         ; "region", W.region_to_json region
         ]
         @ (match clicks with
            | [] -> []
            | _ :: _ -> [ "clicks", `List (List.map (fun step -> `Int step) clicks) ])
       | Error reason -> [ "placeUnavailable", `String reason ]))
     @
     match png with
     | Ok bytes -> [ "data", `String (Base64.encode_string bytes) ]
     | Error reason -> [ "unavailable", `String reason ])
;;

let fields = function
  | [] -> []
  | _ :: _ as entries -> [ "pictures", `List entries ]
;;

(* Where the browser worker's reply lists the entries of a workflow's answer. *)
let path = [ "answer"; "payload"; "data"; "pictures" ]

let rec over_entries path f state json =
  match path, json with
  | [], `List entries ->
    let state, entries = List.fold_left_map f state entries in
    state, `List entries
  | key :: rest, `Assoc fields ->
    let state, fields =
      List.fold_left_map
        (fun state (name, value) ->
           if String.equal name key
           then (
             let state, value = over_entries rest f state value in
             state, (name, value))
           else state, (name, value))
        state
        fields
    in
    state, `Assoc fields
  | [], (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | _ :: _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) ->
    state, json
;;

let image data = S.ImageContent { type_ = "image"; data; mime_type; annotations = None }

(* What a block adds to the reply line: its JSON and the comma before it.
   Base64 has no character that JSON escapes. *)
let block_bytes data =
  String.length (Yojson.Safe.to_string (S.tool_content_to_yojson (image ""))) + 1 + String.length data
;;

type sending =
  { room : int
  ; next : int  (* the content block the next picture becomes *)
  ; blocks : S.tool_content list  (* newest first *)
  }

let send ~room reply =
  let entry sending json =
    match json with
    | `Assoc fields ->
      (match List.assoc_opt "data" fields with
       | Some (`String data) ->
         let fields = List.remove_assoc "data" fields in
         let bytes = block_bytes data in
         if bytes <= sending.room
         then
           ( { room = sending.room - bytes
             ; next = sending.next + 1
             ; blocks = image data :: sending.blocks
             }
           , `Assoc (fields @ [ "content", `Int sending.next ]) )
         else
           ( sending
           , `Assoc
               (fields @ [ "unavailable", `String "the browser worker's reply had no room left for this picture" ])
           )
       | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> sending, json)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> sending, json
  in
  (* The reply's text is block 0. *)
  let sent, reply = over_entries path entry { room; next = 1; blocks = [] } reply in
  reply, List.rev sent.blocks
;;

type received =
  { data : string
  ; bytes : string
  ; width : int
  ; height : int
  }

let picture_at content position =
  match if position < 0 then None else List.nth_opt content position with
  | Some (S.ImageContent { data; _ }) ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      let* bytes =
        Base64.decode data
        |> Result.map_error (fun (`Msg detail) -> "the picture is not base64: " ^ detail)
      in
      match Rgb_png.header_dimensions bytes with
      | Some (width, height) -> Ok { data; bytes; width; height }
      | None -> Error "the picture is not a readable PNG")
  | Some (TextContent _ | AudioContent _ | ResourceContent _ | ResourceLinkContent _) | None ->
    Error "the browser worker's reply does not carry this picture"
;;

(* How a point of the picture is said to [mouse.click]. The picture's own size
   says how far it was scaled. *)
let coordinates fields ~width ~height =
  match List.assoc_opt "region" fields, List.assoc_opt "placeUnavailable" fields with
  | Some region, None ->
    let+ { W.x; y; width = across; height = down } = W.region_of_json region in
    let across = across /. Float.of_int width
    and down = down /. Float.of_int height in
    if x = 0. && y = 0. && across = 1. && down = 1.
    then "Its pixels are mouse.click coordinates."
    else
      Printf.sprintf
        "Pixel (px, py) of it is mouse.click x = %g + px * %g, y = %g + py * %g."
        x
        across
        y
        down
  | None, Some (`String reason) ->
    Ok ("No mouse.click coordinate can be read from it: " ^ reason ^ ".")
  | Some _, Some _ | None, (Some _ | None) -> Error "the picture does not say which part of the page it shows"
;;

let receive ~store (result : S.tool_result) =
  let entry blocks json =
    match json with
    | `Assoc fields ->
      (match List.assoc_opt "content" fields, List.assoc_opt "index" fields with
       | Some (`Int position), Some (`Int index) ->
         let fields = List.remove_assoc "content" fields in
         let read =
           let* picture = picture_at result.content position in
           let+ coordinates = coordinates fields ~width:picture.width ~height:picture.height in
           picture, coordinates
         in
         (match read with
          | Error reason -> blocks, `Assoc (fields @ [ "unavailable", `String reason ])
          | Ok ({ data; bytes; width; height }, coordinates) ->
            let kept, name =
              match store bytes with
              | Ok (stored : Attachment_store.meta) ->
                ( [ "attachment_id", `String stored.id
                  ; "attachment_url", `String (Attachment_store.url_of_id stored.id)
                  ; "artifact", `String (Agent_core_sha256.to_hex stored.sha256)
                  ]
                , ", attachment_id=" ^ stored.id )
              | Error reason -> [ "notStored", `String reason ], ""
            in
            let caption =
              Printf.sprintf "steps[%d] screenshot, %dx%d px%s. %s" index width height name coordinates
            in
            ( Llm_provider.Types.Image { media_type = mime_type; source = Llm_provider.Types.Base64 data }
              :: Llm_provider.Types.Text caption
              :: blocks
            , `Assoc
                (fields
                 @ [ "media_type", `String mime_type
                   ; "width", `Int width
                   ; "height", `Int height
                   ; "bytes", `Int (String.length bytes)
                   ]
                 @ kept) ))
       | (Some _ | None), (Some _ | None) -> blocks, json)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> blocks, json
  in
  match result.structured_content with
  | None -> result, []
  | Some reply ->
    let blocks, reply = over_entries path entry [] reply in
    ( { result with
        structured_content = Some reply
      ; content = [ S.TextContent { type_ = "text"; text = Yojson.Safe.to_string reply; annotations = None } ]
      }
    , List.rev blocks )
;;
