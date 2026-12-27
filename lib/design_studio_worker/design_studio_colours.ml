module Bytes = Design_studio_bytes
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Shared = Design_studio_shared

open Result.Syntax

let answer (kit : Kit.t) ~design file =
  let* picture = Shared.file kit file in
  let* bytes = Kit.down (Bytes.put kit.kept picture) in
  match Kit.ask_for_long kit kit.colours (Protocol.colours ~bytes) with
  | None -> Error (Reply.Down "The picture is still being read. Send the same call again.")
  | Some answer ->
    let+ colours = Result.map_error Kit.refusal answer in
    Reply.lines (colours @ [
        Printf.sprintf "No draft of %s was made. Write those that you choose into its foundation, such as \
                        ink = #2b211a: with design_draw for a new page, with design_edit for a draft that is there."
          design ])
