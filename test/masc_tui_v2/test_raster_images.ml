(* The size of an image from its header, and the pixels of a PNG. The images
   are put together here byte by byte, so that each case holds just the format
   it is about. *)

open Alcotest
open Masc_tui_term

let be16 v = String.init 2 (fun i -> Char.chr ((v lsr (8 * (1 - i))) land 0xFF))
let le16 v = String.init 2 (fun i -> Char.chr ((v lsr (8 * i)) land 0xFF))
let le24 v = String.init 3 (fun i -> Char.chr ((v lsr (8 * i)) land 0xFF))

let be32 v =
  let bytes = Bytes.create 4 in
  Bytes.set_int32_be bytes 0 (Int32.of_int v);
  Bytes.to_string bytes

(* [raw] in a zlib stream of blocks that are stored, not compressed. *)
let zlib raw =
  let rec blocks off =
    let len = Int.min 0xFFFF (String.length raw - off) in
    let is_last = off + len = String.length raw in
    let block =
      (if is_last then "\001" else "\000")
      ^ le16 len
      ^ le16 (len lxor 0xFFFF)
      ^ String.sub raw off len
    in
    if is_last then [ block ] else block :: blocks (off + len)
  in
  let a, b =
    String.fold_left
      (fun (a, b) c ->
        let a = (a + Char.code c) mod 65521 in
        (a, (b + a) mod 65521))
      (1, 0) raw
  in
  String.concat "" (("\x78\x01" :: blocks 0) @ [ be32 ((b lsl 16) lor a) ])

(* The decoder does not check a chunk's checksum, so it is left zero. *)
let chunk (kind, data) = be32 (String.length data) ^ kind ^ data ^ be32 0

(* [rows] is a filter byte and the samples, row after row. [split] cuts the
   compressed data into the chunks that carry it. *)
let png ?palette ?transparency ?(split = fun data -> [ data ]) ~width ~height
    ~bit_depth ~colour_type rows =
  let header =
    be32 width ^ be32 height
    ^ Printf.sprintf "%c%c\000\000\000" (Char.chr bit_depth)
        (Char.chr colour_type)
  in
  let optional kind data = Option.map (fun data -> (kind, data)) data in
  [ Some ("IHDR", header); optional "PLTE" palette; optional "tRNS" transparency ]
  @ List.map (fun data -> Some ("IDAT", data)) (split (zlib rows))
  @ [ Some ("IEND", "") ]
  |> List.filter_map (Option.map chunk)
  |> List.cons Rgb_png.signature
  |> String.concat ""

let decode png =
  match Png_decode.decode_rgba png with
  | Ok image -> image
  | Error message -> failf "the PNG was refused: %s" message

let refused png =
  match Png_decode.decode_rgba png with
  | Ok _ -> fail "the PNG was decoded"
  | Error message -> message

let test_sizes () =
  let size = check (option (pair int int)) in
  size "PNG" (Some (3, 2))
    (Raster_header.dimensions
       (png ~width:3 ~height:2 ~bit_depth:8 ~colour_type:0 "\000abc\000def"));
  size "GIF" (Some (320, 240))
    (Raster_header.dimensions ("GIF89a" ^ le16 320 ^ le16 240));
  let frame_header = "\xC0\000\011\008" ^ be16 480 ^ be16 640 in
  size "JPEG" (Some (640, 480))
    (Raster_header.dimensions ("\xFF\xD8\xFF" ^ frame_header));
  size "JPEG with bytes that fill the space before a marker" (Some (640, 480))
    (Raster_header.dimensions ("\xFF\xD8\xFF\xFF\xFF" ^ frame_header));
  size "WebP" (Some (640, 480))
    (Raster_header.dimensions
       ("RIFF\000\000\000\000WEBPVP8X\010\000\000\000\000\000\000\000"
       ^ le24 639 ^ le24 479));
  size "bytes of no image" None (Raster_header.dimensions "just some words")

let rgba = testable Fmt.(Dump.list int) ( = )

let pixels (image : Png_decode.rgba_image) =
  List.init (image.width * image.height) (fun i ->
      List.init 4 (fun channel -> Bytes.get_uint8 image.rgba ((i * 4) + channel)))

let gray ?(alpha = 0xFF) v = [ v; v; v; alpha ]

(* Rows whose samples do not end on a byte: the bits left over are not a
   pixel. *)
let test_samples_smaller_than_a_byte () =
  let gray_png = png ~colour_type:0 and indexed_png = png ~colour_type:3 in
  let shows name expected png = check (list rgba) name expected (pixels (decode png)) in
  shows "1-bit gray"
    (List.map gray [ 255; 0; 255; 0; 255; 0 ])
    (gray_png ~width:3 ~height:2 ~bit_depth:1 "\x00\xA0\x00\x40");
  shows "2-bit gray"
    (List.map gray [ 0; 85; 170; 255; 170; 85 ])
    (gray_png ~width:3 ~height:2 ~bit_depth:2 "\x00\x18\x00\xE4");
  shows "4-bit gray with a transparent sample"
    [ gray 0; gray 136; gray ~alpha:0 255 ]
    (gray_png ~width:3 ~height:1 ~bit_depth:4 ~transparency:"\x00\x0F"
       "\x00\x08\xF0");
  let red = [ 255; 0; 0; 255 ] and green = [ 0; 255; 0; 255 ] in
  let blue = [ 0; 0; 255; 255 ] and yellow = [ 255; 255; 0; 255 ] in
  let faint = [ 0; 0; 255; 64 ] in
  let palette = "\xFF\x00\x00\x00\xFF\x00\x00\x00\xFF\xFF\xFF\x00" in
  shows "1-bit palette"
    [ green; red; green; red; green; red ]
    (indexed_png ~width:3 ~height:2 ~bit_depth:1 ~palette "\x00\xA0\x00\x40");
  shows "2-bit palette" [ green; blue; yellow ]
    (indexed_png ~width:3 ~height:1 ~bit_depth:2 ~palette "\x00\x6C");
  shows "4-bit palette with an alpha for its first colours"
    [ red; green; faint; yellow; faint; green ]
    (indexed_png ~width:3 ~height:2 ~bit_depth:4 ~palette
       ~transparency:"\xFF\xFF\x40" "\x00\x01\x20\x00\x32\x10");
  shows "an index past the palette is black" [ [ 0; 0; 0; 255 ] ]
    (indexed_png ~width:1 ~height:1 ~bit_depth:8 ~palette "\x00\x04")

(* [samples] as an encoder writes them with [filter]: each byte less what the
   bytes to its left, above it and above those foretell (PNG §9.2). *)
let filtered ~filter ~row_bytes ~pixel_bytes samples =
  let byte y i = if y < 0 || i < 0 then 0 else Char.code samples.[(y * row_bytes) + i] in
  let foretold y i =
    let a = byte y (i - pixel_bytes) in
    let b = byte (y - 1) i in
    let c = if i < pixel_bytes then 0 else byte (y - 1) (i - pixel_bytes) in
    match filter with
    | 0 -> 0
    | 1 -> a
    | 2 -> b
    | 3 -> (a + b) / 2
    | _ ->
        let distance x = abs (a + b - c - x) in
        List.fold_left
          (fun nearest x -> if distance x < distance nearest then x else nearest)
          a [ b; c ]
  in
  List.init
    (String.length samples / row_bytes)
    (fun y ->
      String.make 1 (Char.chr filter)
      ^ String.init row_bytes (fun i ->
            Char.chr ((byte y i - foretold y i) land 0xFF)))
  |> String.concat ""

let test_every_filter_and_kind () =
  let width = 5 and height = 4 in
  List.iter
    (fun (kind, colour_type, channels, bit_depth) ->
      let sample_bytes = bit_depth / 8 in
      let pixel_bytes = channels * sample_bytes in
      let row_bytes = width * pixel_bytes in
      let samples =
        String.init (row_bytes * height) (fun i ->
            Char.chr (((i * i * 31) + (i * 73) + 11) land 0xFF))
      in
      let expected =
        List.init (width * height) (fun pixel ->
            let level channel =
              Char.code samples.[(pixel * pixel_bytes) + (channel * sample_bytes)]
            in
            match channels with
            | 1 -> gray (level 0)
            | 2 -> gray ~alpha:(level 1) (level 0)
            | 3 -> [ level 0; level 1; level 2; 0xFF ]
            | _ -> [ level 0; level 1; level 2; level 3 ])
      in
      for filter = 0 to 4 do
        filtered ~filter ~row_bytes ~pixel_bytes samples
        |> png ~width ~height ~bit_depth ~colour_type
        |> decode |> pixels
        |> check (list rgba) (Printf.sprintf "%s, filter %d" kind filter) expected
      done)
    [
      ("8-bit gray", 0, 1, 8);
      ("16-bit gray", 0, 1, 16);
      ("8-bit gray and alpha", 4, 2, 8);
      ("16-bit gray and alpha", 4, 2, 16);
      ("8-bit RGB", 2, 3, 8);
      ("16-bit RGB", 2, 3, 16);
      ("8-bit RGBA", 6, 4, 8);
      ("16-bit RGBA", 6, 4, 16);
    ]

let test_data_in_many_chunks () =
  let rec split data =
    if String.length data <= 7 then [ data; "" ]
    else String.sub data 0 7 :: "" :: split (String.sub data 7 (String.length data - 7))
  in
  check (list rgba) "the chunks are one stream"
    (List.map gray [ 1; 2; 3; 4; 5; 6 ])
    (png ~split ~width:3 ~height:2 ~bit_depth:8 ~colour_type:0
       "\000\001\002\003\000\004\005\006"
    |> decode |> pixels)

let test_refusals () =
  let gray_png = png ~width:2 ~height:1 ~bit_depth:8 in
  let refusal name expected png = check string name expected (refused png) in
  refusal "more data than the header says"
    "PNG IDAT exceeds expected decompressed size"
    (gray_png ~colour_type:0 (String.make (256 * 1024) '\000'));
  refusal "less data than the header says"
    "truncated PNG scanline stream (got 2, expected 3)"
    (gray_png ~colour_type:0 "\000\001");
  refusal "a filter that is not one" "unsupported PNG filter type 5"
    (gray_png ~colour_type:0 "\005\001\002");
  refusal "a palette that is not there" "indexed PNG missing PLTE chunk"
    (gray_png ~colour_type:3 "\000\001\002");
  check bool "an image over the cap" true
    (Result.is_error
       (Png_decode.decode_rgba ~max_pixels:1 (gray_png ~colour_type:0 "\000\001\002")))

let () =
  run "raster images"
    [
      ("header", [ test_case "each format's size" `Quick test_sizes ]);
      ( "PNG",
        [
          test_case "samples smaller than a byte" `Quick
            test_samples_smaller_than_a_byte;
          test_case "every filter with every kind of pixel" `Quick
            test_every_filter_and_kind;
          test_case "data in many chunks" `Quick test_data_in_many_chunks;
          test_case "refusals" `Quick test_refusals;
        ] );
    ]
