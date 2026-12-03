open Masc_tui_term

type source = Dos | Msx

let source_of_addon_id = function
  | "dos-machine" -> Some Dos
  | "msx-machine" -> Some Msx
  | _ -> None

let label = function Dos -> "DOS" | Msx -> "MSX"
let wire_name = function Dos -> "dos" | Msx -> "msx"
let path source = "/api/v1/machines/stream?machine=" ^ wire_name source

type subscription = { source : source; id : int }

let equal_subscription a b = a.source = b.source && Int.equal a.id b.id

type frame = {
  change_count : int;
  incarnation : string;
  pixels : Png_decode.rgba_image;
}

type publication =
  | Frame of frame
  | No_machine
  | Unavailable

let decode_pixels screen =
  let member name = Yojson.Safe.Util.member name screen in
  match member "width", member "height", member "format", member "png_base64" with
  | `Int width, `Int height, `String "png", `String encoded
    when width > 0 && height > 0 && height <= Png_decode.default_max_pixels / width ->
      (match Base64.decode encoded with
      | Ok png when Png_decode.image_dimensions png = Some (width, height) ->
          Png_decode.decode_rgba png
      | Ok _ -> Error "machine raster length does not match its dimensions"
      | Error _ -> Error "machine raster is not base64")
  | _ -> Error "machine raster is not a bounded PNG image"

let decode_frame ~source = function
  | `Assoc _ as json ->
      let member name = Yojson.Safe.Util.member name json in
      if member "source_kind" <> `String (wire_name source ^ "_capture") then
        Error "machine frame source does not match the subscription"
      else
        (match member "state", member "change_count", member "incarnation", member "screen" with
        | `String "no_machine", _, _, _ -> Ok No_machine
        | `String "changed", `Int change_count, `String incarnation, (`Assoc _ as screen)
          when change_count >= 0 && String.length incarnation > 0 ->
            Result.map (fun pixels -> Frame { change_count; incarnation; pixels })
              (decode_pixels screen)
        | _ -> Error "machine stream published an invalid frame")
  | _ -> Error "machine stream event is not an object"

type event_kind = Frame_event | Unavailable_event | Other_event

let event_kind = function
  | Some "machine_frame" -> Frame_event
  | Some "unavailable" -> Unavailable_event
  | Some _ | None -> Other_event

let is_publication_event name =
  match event_kind name with
  | Frame_event | Unavailable_event -> true
  | Other_event -> false

let is_access_refusal = function
  | Masc_tui_core.Health.Reconnecting { reason; _ }
  | Masc_tui_core.Health.Disconnected { reason; _ } -> (
      match reason with
      | Http_status (401 | 403 | 409) -> true
      | Connect_refused | Timeout | Timeout_detail _ | Http_status _
      | Stream_eof | Protocol_error _ | Other_io _ -> false)
  | Connecting | Live _ | Stale _ | Workspace_mismatch _ -> false

let decode_event ~source ~name ~data =
  match event_kind name with
  | Frame_event ->
      (match Yojson.Safe.from_string data with
      | json -> Result.map Option.some (decode_frame ~source json)
      | exception Yojson.Json_error _ -> Error "machine stream event is not JSON")
  | Unavailable_event -> Ok (Some Unavailable)
  | Other_event -> Ok None
