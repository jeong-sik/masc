type placement = {
  columns : int;
  rows : int;
}

let default_cell_pixels = (8, 16)

let fit_cells ~cell_pixels ~image_pixels ~columns ~rows =
  let max_cols = max 1 columns in
  let max_rows = max 1 rows in
  match image_pixels with
  | Some (iw, ih) when iw > 0 && ih > 0 ->
      let cw, ch =
        match cell_pixels with
        | Some (w, h) when w > 0 && h > 0 -> (w, h)
        | Some _ | None -> default_cell_pixels
      in
      let box_w_px = float_of_int max_cols *. float_of_int cw in
      let box_h_px = float_of_int max_rows *. float_of_int ch in
      let scale =
        Float.min (box_w_px /. float_of_int iw) (box_h_px /. float_of_int ih)
      in
      let scaled_cols =
        int_of_float
          (Float.floor ((float_of_int iw *. scale /. float_of_int cw) +. 1e-9))
      in
      let scaled_rows =
        int_of_float
          (Float.floor ((float_of_int ih *. scale /. float_of_int ch) +. 1e-9))
      in
      (max 1 (min max_cols scaled_cols), max 1 (min max_rows scaled_rows))
  | Some _ | None -> (max_cols, max_rows)

let apc = "\x1b_G"
let st = "\x1b\\"

type image =
  | Image_inspection
  | Memory_diagram

let all_of_image = [ Image_inspection; Memory_diagram ]

let image_id = function
  | Image_inspection -> 55
  | Memory_diagram -> 56

let resource_image_id index = 0x10000 + max 0 index

let chunk_bytes = 4096

let identity ~image_id ~placement_id =
  Printf.sprintf ",i=%d,p=%d,C=1" image_id placement_id

type crop = {
  top_px : int;
  height_px : int;
}

let extent ~rows ~cols ~crop =
  Printf.sprintf ",r=%d,c=%d%s" (max 1 rows) (max 1 cols)
    (match crop with
     | None -> ""
     | Some { top_px; height_px } ->
         Printf.sprintf ",y=%d,h=%d" (max 0 top_px) (max 1 height_px))

let put_png ~image_id ~placement_id ~rows ~cols ~crop =
  Printf.sprintf "%sa=p%s%s,q=2%s" apc
    (identity ~image_id ~placement_id)
    (extent ~rows ~cols ~crop) st

let delete_placement ~image_id ~placement_id =
  Printf.sprintf "%sa=d,d=i,i=%d,p=%d,q=2%s" apc image_id placement_id st

let delete_image ~image_id =
  Printf.sprintf "%sa=d,d=I,i=%d,q=2%s" apc image_id st

let place_png ~identity ~extent ~data =
  let encoded = Base64.encode_string data in
  let length = String.length encoded in
  if length = 0 then ""
  else
    let out = Buffer.create (length + (length / chunk_bytes * 32) + 64) in
    let rec emit offset =
      let remaining = length - offset in
      let size = min chunk_bytes remaining in
      let more = remaining > size in
      Buffer.add_string out apc;
      if offset = 0 then begin
        Buffer.add_string out "f=100,a=T";
        Buffer.add_string out identity;
        Buffer.add_string out extent;
        Buffer.add_string out (if more then ",q=2,m=1;" else ",q=2,m=0;")
      end
      else Buffer.add_string out (if more then "m=1;" else "m=0;");
      Buffer.add_substring out encoded offset size;
      Buffer.add_string out st;
      if more then emit (offset + size)
    in
    emit 0;
    Buffer.contents out

let replace_png ~image_id ~placement_id ~data ~rows ~cols ~crop =
  place_png
    ~identity:(identity ~image_id ~placement_id)
    ~extent:(extent ~rows ~cols ~crop)
    ~data

type viewport_window = {
  x : int;
  y : int;
  width : int;
  height : int;
  columns : int;
  rows : int;
}

let viewport_extent (view : viewport_window) =
  Printf.sprintf ",x=%d,y=%d,w=%d,h=%d,c=%d,r=%d" (max 0 view.x) (max 0 view.y)
    (max 1 view.width) (max 1 view.height) (max 1 view.columns)
    (max 1 view.rows)

let place_viewport ?(image_id = image_id Image_inspection) ?(placement_id = 1)
    ~data view =
  place_png
    ~identity:(identity ~image_id ~placement_id)
    ~extent:(viewport_extent view) ~data

let put_viewport ?(image_id = image_id Image_inspection) ?(placement_id = 1)
    view =
  Printf.sprintf "%sa=p%s%s,q=2%s" apc
    (identity ~image_id ~placement_id)
    (viewport_extent view) st

let png_signature = Rgb_png.signature

let png_dimensions = Rgb_png.dimensions

type embedded_png = {
  data_uri : string;
  width : int;
  height : int;
}

let png_data_uri_prefix = "data:image/png;base64,"
let png_data_offset = String.length png_data_uri_prefix
let document_png_pixel_budget = 4 * 1024 * 1024
let document_png_transfer_budget = 2 * 1024 * 1024

let within_document_pixel_budget (width, height) =
  width <= 4096 && height <= 4096 && width * height <= document_png_pixel_budget

let complete_document_png_dimensions png =
  match png_dimensions png with
  | Some size when within_document_pixel_budget size && Rgb_png.has_complete_chunks png ->
      Some size
  | Some _ | None -> None

let embedded_png_of_uri data_uri =
  (* Inspect IHDR without decoding the whole image on the UI thread. Limit
     the amount of compressed data and the terminal's eventual pixel buffer. *)
  let encoded_bytes = String.length data_uri - png_data_offset in
  if encoded_bytes < 44 || encoded_bytes > document_png_transfer_budget
     || not (String.starts_with ~prefix:png_data_uri_prefix data_uri) then None
  else
    match Base64.decode ~off:png_data_offset ~len:44 data_uri with
    | Ok header -> (
        match png_dimensions header with
        | Some ((width, height) as size) when within_document_pixel_budget size ->
            Some { data_uri; width; height }
        | None | Some _ -> None)
    | Error _ -> None

let decode_embedded_png image =
  match Base64.decode ~off:png_data_offset image.data_uri with
  | Ok png when complete_document_png_dimensions png = Some (image.width, image.height) -> Some png
  | Error _ | Ok _ -> None

type graphics_protocol =
  | Kitty_protocol
  | ITerm2_protocol
  | Unsupported_protocol

let equal_graphics_protocol a b =
  match a, b with
  | Kitty_protocol, Kitty_protocol
  | ITerm2_protocol, ITerm2_protocol
  | Unsupported_protocol, Unsupported_protocol ->
      true
  | Kitty_protocol, (ITerm2_protocol | Unsupported_protocol)
  | ITerm2_protocol, (Kitty_protocol | Unsupported_protocol)
  | Unsupported_protocol, (Kitty_protocol | ITerm2_protocol) ->
      false

let non_empty_env ~getenv key =
  match getenv key with
  | Some value -> not (String.equal (String.trim value) "")
  | None -> false

let in_multiplexer ~getenv =
  non_empty_env ~getenv "TMUX" || non_empty_env ~getenv "STY"

let effective_term_program ~getenv =
  let term_lc =
    match getenv "TERM" with
    | Some term ->
        let trimmed = String.lowercase_ascii (String.trim term) in
        if String.length trimmed > 0 && not (String.equal trimmed "dumb") then
          Some trimmed
        else None
    | None -> None
  in
  match term_lc with
  | None -> None
  | Some term ->
      if in_multiplexer ~getenv then None
      else
        match getenv "TERM_PROGRAM" with
        | Some tp when not (String.equal (String.trim tp) "") -> Some tp
        | Some _ | None -> (
            match term with
            | "xterm-kitty" -> Some "kitty"
            | "xterm-ghostty" -> Some "ghostty"
            | _ -> None)

let normalized_term_program = function
  | Some value ->
      let trimmed = String.lowercase_ascii (String.trim value) in
      if String.equal trimmed "" then None else Some trimmed
  | None -> None

let protocol_of_probe ~graphics ~term_program =
  match graphics with
  | Some Probe.Graphics_supported -> Kitty_protocol
  | Some (Probe.Graphics_refused _) -> (
      match normalized_term_program term_program with
      | Some "iterm.app" -> ITerm2_protocol
      | Some _ | None -> Unsupported_protocol)
  | None -> (
      match normalized_term_program term_program with
      | Some ("ghostty" | "wezterm" | "kitty") -> Kitty_protocol
      | Some "iterm.app" -> ITerm2_protocol
      | Some _ | None -> Unsupported_protocol)

let iterm2_place ~data ({ columns; rows } : placement) =
  let encoded = Base64.encode_string data in
  let len = String.length encoded in
  if len = 0 then ""
  else
    let out = Buffer.create (len + 72) in
    Buffer.add_string out "\x1b]1337;File=inline=1;width=";
    Buffer.add_string out (Int.to_string (max 1 columns));
    Buffer.add_string out ";height=";
    Buffer.add_string out (Int.to_string (max 1 rows));
    Buffer.add_string out ";preserveAspectRatio=1:";
    Buffer.add_string out encoded;
    Buffer.add_char out '\x07';
    Buffer.contents out

let tmux_wrapped payload =
  let len = String.length payload in
  if len = 0 then ""
  else
    let out = Buffer.create (len + 16) in
    Buffer.add_string out "\x1bPtmux;";
    let rec copy_from start i =
      if i >= len then begin
        if start < len then Buffer.add_substring out payload start (len - start)
      end
      else if Char.equal (String.unsafe_get payload i) '\x1b' then begin
        if i > start then Buffer.add_substring out payload start (i - start);
        Buffer.add_string out "\x1b\x1b";
        copy_from (i + 1) (i + 1)
      end
      else copy_from start (i + 1)
    in
    copy_from 0 0;
    Buffer.add_string out "\x1b\\";
    Buffer.contents out

let maybe_tmux_wrapped ~in_tmux payload =
  if in_tmux then tmux_wrapped payload else payload

let place_at_cursor ~in_tmux ~row ~col payload =
  if String.length payload = 0 then ""
  else
    Printf.sprintf "\x1b7\x1b[%d;%dH%s\x1b8" row col
      (maybe_tmux_wrapped ~in_tmux payload)
