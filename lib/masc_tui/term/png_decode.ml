open Result.Syntax

type rgba_image = {
  width : int;
  height : int;
  rgba : bytes;
}

let default_max_pixels = 4 * 1024 * 1024

(* --- The chunks (PNG §5) --- *)

type header = {
  width : int;
  height : int;
  bit_depth : int;
  colour_type : int;
}

(* Where a chunk's data lies in the file. *)
type span = { off : int; len : int }

type chunks = {
  header : header option;
  palette : string option;
  transparency : string option;
  data : span list;  (** Image data, the last chunk first. *)
}

let no_chunks =
  { header = None; palette = None; transparency = None; data = [] }

let read_header png { off; len } =
  let int32 at = Int32.to_int (String.get_int32_be png (off + at)) in
  let byte at = Char.code png.[off + at] in
  if len <> 13 then Error "invalid IHDR chunk length"
  else if int32 0 <= 0 || int32 4 <= 0 then Error "non-positive PNG dimensions"
  else if byte 10 <> 0 || byte 11 <> 0 then
    Error "unsupported PNG compression or filter method"
  else if byte 12 <> 0 then Error "interlaced PNG is not supported"
  else
    Ok
      {
        width = int32 0;
        height = int32 4;
        bit_depth = byte 8;
        colour_type = byte 9;
      }

(* A chunk is its data's length, a four-letter kind, the data and a checksum,
   which is not checked here. *)
let rec read_chunks png off chunks =
  if off + 12 > String.length png then Ok chunks
  else
    let len = Int32.to_int (String.get_int32_be png off) in
    if len < 0 || off + 12 + len > String.length png then
      Error "malformed PNG chunk length"
    else
      let span = { off = off + 8; len } in
      let contents () = Some (String.sub png span.off span.len) in
      let next = read_chunks png (off + 12 + len) in
      match String.sub png (off + 4) 4 with
      | "IHDR" ->
          let* header = read_header png span in
          next { chunks with header = Some header }
      | "PLTE" -> next { chunks with palette = contents () }
      | "tRNS" -> next { chunks with transparency = contents () }
      | "IDAT" -> next { chunks with data = span :: chunks.data }
      | "IEND" -> Ok chunks
      | _ -> next chunks

(* --- What a pixel is made of (PNG §11.2.1, §11.3.1) --- *)

type pixels =
  | Gray of { clear : int option }  (** The sample that is transparent. *)
  | Rgb
  | Indexed of { palette : string; alphas : string }
      (** Three bytes for each colour, and one alpha for each of the first. *)
  | Gray_alpha
  | Rgba

let channels = function
  | Gray _ | Indexed _ -> 1
  | Gray_alpha -> 2
  | Rgb -> 3
  | Rgba -> 4

let pixels_of header { palette; transparency; _ } =
  match (header.colour_type, header.bit_depth) with
  | 0, (1 | 2 | 4 | 8 | 16) ->
      let clear =
        match transparency with
        | Some sample when String.length sample >= 2 ->
            Some (String.get_uint16_be sample 0)
        | Some _ | None -> None
      in
      Ok (Gray { clear })
  | 2, (8 | 16) -> Ok Rgb
  | 3, (1 | 2 | 4 | 8) ->
      let+ palette =
        Option.to_result ~none:"indexed PNG missing PLTE chunk" palette
      in
      Indexed { palette; alphas = Option.value transparency ~default:"" }
  | 4, (8 | 16) -> Ok Gray_alpha
  | 6, (8 | 16) -> Ok Rgba
  | (0 | 2 | 3 | 4 | 6), _ ->
      Error
        (Printf.sprintf "unsupported PNG bit depth %d for color type %d"
           header.bit_depth header.colour_type)
  | other, _ -> Error (Printf.sprintf "unsupported PNG color type %d" other)

(* --- The rows: a filter byte, then the samples (PNG §7, §9) --- *)

exception Inflate_limit_exceeded

(* Bytes that may follow the last row. They are dropped. *)
let max_trailing_bytes = 1024

(* The image data, which must fill [size] bytes. *)
let inflate png spans ~size =
  let rows = Bytes.create size in
  let produced = ref 0 in
  let left = ref spans in
  let rec refill buffer =
    match !left with
    | [] -> 0
    | { len = 0; _ } :: rest ->
        left := rest;
        refill buffer
    | { off; len } :: rest ->
        let take = Int.min len (Bigstringaf.length buffer) in
        Bigstringaf.blit_from_string png ~src_off:off buffer ~dst_off:0
          ~len:take;
        left := { off = off + take; len = len - take } :: rest;
        take
  in
  let flush buffer len =
    if !produced + len > size + max_trailing_bytes then
      raise Inflate_limit_exceeded;
    let kept = Int.max 0 (Int.min len (size - !produced)) in
    Bigstringaf.blit_to_bytes buffer ~src_off:0 rows
      ~dst_off:(Int.min size !produced) ~len:kept;
    produced := !produced + len
  in
  match
    Zl.Higher.uncompress
      ~allocate:(fun bits -> De.make_window ~bits)
      ~refill ~flush
      (De.bigstring_create De.io_buffer_size)
      (De.bigstring_create De.io_buffer_size)
  with
  | Ok () when !produced >= size -> Ok rows
  | Ok () ->
      Error
        (Printf.sprintf "truncated PNG scanline stream (got %d, expected %d)"
           !produced size)
  | Error (`Msg msg) -> Error ("PNG zlib inflate failed: " ^ msg)
  | exception Inflate_limit_exceeded ->
      Error "PNG IDAT exceeds expected decompressed size"

let paeth a b c =
  let p = a + b - c in
  let pa = abs (p - a) in
  let pb = abs (p - b) in
  let pc = abs (p - c) in
  if pa <= pb && pa <= pc then a else if pb <= pc then b else c

(* Put back, in place, what each row's filter took away: a byte was written as
   its difference from what the bytes before it, already put back, foretell. *)
let unfilter rows ~height ~stride ~pixel_bytes =
  let byte at = Bytes.get_uint8 rows at in
  let rec row y =
    if y = height then Ok ()
    else
      let first = (y * stride) + 1 in
      let left at = if at - pixel_bytes < first then 0 else byte (at - pixel_bytes) in
      let up at = if y = 0 then 0 else byte (at - stride) in
      let up_left at =
        if y = 0 || at - pixel_bytes < first then 0
        else byte (at - stride - pixel_bytes)
      in
      let add foretold =
        for at = first to first + stride - 2 do
          Bytes.set_uint8 rows at ((byte at + foretold at) land 0xFF)
        done;
        row (y + 1)
      in
      match byte (first - 1) with
      | 0 -> row (y + 1)
      | 1 -> add left
      | 2 -> add up
      | 3 -> add (fun at -> (left at + up at) lsr 1)
      | 4 -> add (fun at -> paeth (left at) (up at) (up_left at))
      | filter -> Error (Printf.sprintf "unsupported PNG filter type %d" filter)
  in
  row 0

(* --- The pixels --- *)

(* The [i]th sample of the row that starts at [row]. *)
let sample rows ~row ~bit_depth i =
  match bit_depth with
  | 16 -> Bytes.get_uint16_be rows (row + (2 * i))
  | 8 -> Bytes.get_uint8 rows (row + i)
  | _ ->
      (* 1, 2 or 4 bits: the first sample is in the highest ones. *)
      let per_byte = 8 / bit_depth in
      let below = bit_depth * (per_byte - 1 - (i mod per_byte)) in
      (Bytes.get_uint8 rows (row + (i / per_byte)) lsr below)
      land ((1 lsl bit_depth) - 1)

(* A sample of [bit_depth] bits as one of eight. *)
let level ~bit_depth sample =
  match bit_depth with
  | 16 -> sample lsr 8
  | 8 -> sample
  | _ -> sample * (0xFF / ((1 lsl bit_depth) - 1))

let put rgba at r g b a =
  Bytes.set_uint8 rgba at r;
  Bytes.set_uint8 rgba (at + 1) g;
  Bytes.set_uint8 rgba (at + 2) b;
  Bytes.set_uint8 rgba (at + 3) a

let put_row pixels rows ~row ~bit_depth ~width rgba ~at =
  (* Every kind with several channels has 8 or 16 bits a sample, and the
     first byte of a 16-bit sample is its level. *)
  let sample_bytes = bit_depth / 8 in
  let channel i = Bytes.get_uint8 rows (row + (i * sample_bytes)) in
  match pixels with
  | Rgba when bit_depth = 8 -> Bytes.blit rows row rgba at (width * 4)
  | Rgba ->
      for i = 0 to (width * 4) - 1 do
        Bytes.set_uint8 rgba (at + i) (channel i)
      done
  | Rgb ->
      for x = 0 to width - 1 do
        let i = x * 3 in
        put rgba (at + (x * 4)) (channel i) (channel (i + 1)) (channel (i + 2))
          0xFF
      done
  | Gray_alpha ->
      for x = 0 to width - 1 do
        let v = channel (x * 2) in
        put rgba (at + (x * 4)) v v v (channel ((x * 2) + 1))
      done
  | Gray { clear } ->
      for x = 0 to width - 1 do
        let sample = sample rows ~row ~bit_depth x in
        let v = level ~bit_depth sample in
        let is_clear =
          match clear with
          | Some clear -> Int.equal clear sample
          | None -> false
        in
        put rgba (at + (x * 4)) v v v (if is_clear then 0 else 0xFF)
      done
  | Indexed { palette; alphas } ->
      for x = 0 to width - 1 do
        let index = sample rows ~row ~bit_depth x in
        let colour = index * 3 in
        let at = at + (x * 4) in
        if colour + 3 > String.length palette then put rgba at 0 0 0 0xFF
        else
          put rgba at
            (Char.code palette.[colour])
            (Char.code palette.[colour + 1])
            (Char.code palette.[colour + 2])
            (if index < String.length alphas then Char.code alphas.[index]
             else 0xFF)
      done

(* The signature, a whole header chunk and nothing else. *)
let shortest_png = 33

let decode_rgba ?(max_pixels = default_max_pixels) png =
  let signature = Rgb_png.signature in
  if
    String.length png < shortest_png
    || not (String.starts_with ~prefix:signature png)
  then Error "not a valid PNG byte stream"
  else
    let* chunks = read_chunks png (String.length signature) no_chunks in
    let* header =
      Option.to_result ~none:"missing PNG IHDR chunk" chunks.header
    in
    let { width; height; bit_depth; _ } = header in
    if width > max_pixels || height > max_pixels / width then
      Error
        (Printf.sprintf "PNG %dx%d exceeds pixel cap (%d)" width height
           max_pixels)
    else
      let* pixels = pixels_of header chunks in
      let pixel_bits = channels pixels * bit_depth in
      let stride = 1 + (((width * pixel_bits) + 7) / 8) in
      let* rows = inflate png (List.rev chunks.data) ~size:(height * stride) in
      let+ () =
        unfilter rows ~height ~stride ~pixel_bytes:(Int.max 1 (pixel_bits / 8))
      in
      let rgba = Bytes.create (width * height * 4) in
      for y = 0 to height - 1 do
        put_row pixels rows
          ~row:((y * stride) + 1)
          ~bit_depth ~width rgba
          ~at:(y * width * 4)
      done;
      { width; height; rgba }
