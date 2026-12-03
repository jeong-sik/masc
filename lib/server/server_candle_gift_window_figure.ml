module Draw = Keeper_portrait_draw
module Look = Keeper_portrait_look

let size =
  match Draw.size_of_int 256 with
  | Some size -> size
  | None -> invalid_arg "gift window figure size is outside the portrait renderer's range"

let render ~keeper ~item =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let body = Look.body_of_name keeper in
    let outfit = Option.fold ~none:Look.bare ~some:(fun gift ->
      Keeper_portrait_item.preview gift Look.bare) item in
    let sprite, ground = Draw.render_character ~style:Keeper_portrait_style.Gothic body outfit size in
    (* One image width down is the window sill or the pavement. Retain any
       fabric hanging below the wax, including the scarf and saucer. *)
    let padding = sprite.edge - ground in
    let rgba = String.make (padding * sprite.edge * 4) '\000' ^ sprite.rgba in
    Rgb_png.encode_rgba ~width:sprite.edge ~height:(padding + sprite.edge) ~rgba)
