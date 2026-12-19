type format =
  | Wol of Signal_wol.mac
  | Osc of Signal_osc.message list
  | Json of Yojson.Safe.t
  | Text of string
  | Binary of string

type t = { format : format; bytes : int }

let looks_like_osc raw = String.starts_with ~prefix:"/" raw || String.starts_with ~prefix:"#bundle\000" raw

let text_or_binary raw =
  if not (String.is_valid_utf_8 raw) then Binary raw
  else begin
    let text = Signal_text.strip raw in
    match Signal_json.of_string text with Ok value -> Json value | Error _ -> Text text
  end

let decode raw =
  let format =
    match Signal_wol.detect raw with
    | Some mac -> Wol mac
    | None ->
      if not (looks_like_osc raw) then text_or_binary raw
      else (
        match Signal_osc.decode_packet raw with
        | Ok messages -> Osc messages
        | Error _ -> text_or_binary raw) in
  { format; bytes = String.length raw }

let messages_json messages = `List (List.map Signal_osc.message_json messages)

let fields { format; bytes } =
  let shown =
    match format with
    | Wol mac -> [ ("format", `String "wol"); ("target_mac", `String (Signal_wol.to_string mac)) ]
    | Osc messages -> [ ("format", `String "osc"); ("messages", messages_json messages) ]
    | Json value -> [ ("format", `String "json"); ("data", value) ]
    | Text text -> [ ("format", `String "text"); ("text", `String text) ]
    | Binary raw -> [ ("format", `String "binary"); ("hex", `String (Signal_text.hex raw)) ] in
  shown @ [ ("bytes", `Int bytes) ]

type osc_prefix = string

let osc_prefix prefix = if String.is_valid_utf_8 prefix then Some prefix else None

type listen = Any | Osc_only of osc_prefix

let signal listen ~peer raw =
  match listen with
  | Any -> Some (Signal_kind.Udp, ("peer", `String peer) :: fields (decode raw))
  | Osc_only prefix -> (
    match Signal_osc.decode_packet raw with
    | Error _ -> None
    | Ok messages -> (
      let kept =
        List.filter
          (fun { Signal_osc.address; args = _ } ->
             String.starts_with ~prefix address)
          messages in
      match kept with
      | [] -> None
      | _ :: _ -> Some (Signal_kind.Osc, [ ("peer", `String peer); ("messages", messages_json kept) ])))
