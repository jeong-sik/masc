module Bytes = Design_studio_bytes
module Kit = Design_studio_kit
module Lift = Design_studio_lift
module Reply = Design_studio_reply
module Shared = Design_studio_shared
module Tools = Design_studio_tools

open Result.Syntax

let answer (kit : Kit.t) ~files ~design picture =
  let* picture = Shared.handed_over kit ~files picture in
  let* bytes = Kit.down (Bytes.put kit.kept picture) in
  match Kit.ask_for_long kit kit.colours (Lift.colours ~bytes) with
  | None -> Error (Reply.Down "The picture is still being read. Send the same call again.")
  | Some answer ->
    let+ colours = Result.map_error Kit.refusal answer in
    Reply.lines (colours @ [
        Printf.sprintf "No draft of %s was made. Write those that you choose into its foundation, such as \
                        ink = #2b211a: with design_draw for a new page, with design_edit for a draft that is there."
          design ])
