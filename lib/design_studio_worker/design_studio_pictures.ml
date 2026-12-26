module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Shared = Design_studio_shared
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

let picture (kit : Kit.t) { Tools.called; file } =
  let* content = Shared.file kit file in
  match Image_format.of_bytes content with
  | None ->
    Error (Reply.Wrong (Address.quoted file ^ " is not a PNG, JPEG, GIF or WebP picture. An SVG goes into the page \
                                               itself."))
  | Some format ->
    let+ bytes = Kit.down (Bytes.put kit.kept content) in
    { Words.called; media = Image_format.wire_mime format; bytes }

let given kit = function
  | None -> Ok None
  | Some files -> Result.map Option.some (Masc_result_list.map (picture kit) files)
