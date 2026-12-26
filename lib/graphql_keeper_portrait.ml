module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Equipment = Keeper_portrait_equipment
module Item = Keeper_portrait_item
module Look = Keeper_portrait_look
module Style = Keeper_portrait_style

type portrait =
  { keeper : string
  ; equipment : Look.equipment
  }

type t =
  | Ready of portrait
  | Unavailable of string

let of_reading ~keeper = function
  | Equipment.Ready equipment -> Ready { keeper; equipment }
  | Equipment.Unavailable reason -> Unavailable reason

let item_id equipment slot =
  match Item.in_slot equipment slot with
  | Some item -> Item.id item
  | None -> Item.empty_id slot

let wax_name = function
  | Look.Ivory -> "IVORY"
  | Look.Peach -> "PEACH"
  | Look.Mint -> "MINT"
  | Look.Lavender -> "LAVENDER"
  | Look.Sky -> "SKY"
  | Look.Butter -> "BUTTER"
  | Look.Rose -> "ROSE"
  | Look.Charcoal -> "CHARCOAL"

let flame_name = function
  | Look.Ember -> "EMBER"
  | Look.Azure -> "AZURE"
  | Look.Jade -> "JADE"
  | Look.Violet -> "VIOLET"
  | Look.Pink -> "PINK"
  | Look.Gold -> "GOLD"

let horns_name = function
  | Look.Nub -> "NUB"
  | Look.Long -> "LONG"
  | Look.One -> "ONE"
  | Look.Ram -> "RAM"

let horn_colour_name = function
  | Look.Crimson -> "CRIMSON"
  | Look.Soot -> "SOOT"
  | Look.Brass -> "BRASS"
  | Look.Bone -> "BONE"
  | Look.Blossom -> "BLOSSOM"

let eyes_name = function
  | Look.Bean -> "BEAN"
  | Look.Dot -> "DOT"
  | Look.Happy -> "HAPPY"
  | Look.Sleepy -> "SLEEPY"
  | Look.Sparkle -> "SPARKLE"
  | Look.Wink -> "WINK"

let mouth_name = function
  | Look.W -> "W"
  | Look.Smile -> "SMILE"
  | Look.O -> "O"
  | Look.Flat -> "FLAT"
  | Look.Fang -> "FANG"

let style_name style = String.uppercase_ascii (Style.to_string style)

let field ?doc name typ read =
  Schema.field name ?doc
    ~typ:(Schema.non_null typ)
    ~args:Arg.[]
    ~resolve:(fun _ source -> read source)

let make () =
  let enum name wire values =
    Schema.enum name
      ~values:
        (List.map (fun value -> Schema.enum_value (wire value) ~value) values)
  in
  let equipment_typ =
    let slot name which =
      field name Schema.string (fun (equipment : Look.equipment) ->
          item_id equipment which)
    in
    Schema.obj "KeeperPortraitEquipment"
      ~fields:
        [ slot "face" Item.Face
        ; slot "neck" Item.Neck
        ; slot "head" Item.Head
        ; slot "hand" Item.Hand
        ; slot "base" Item.Base
        ; slot "back" Item.Back
        ]
  in
  let drip_typ =
    Schema.obj "KeeperPortraitDrip"
      ~fields:
        [ field "x" Schema.float
            ~doc:
              "From the middle of the candle, in the units of halfWidth. \
               Negative is to the left."
            (fun (drip : Look.drip) -> drip.drip_x)
        ; field "length" Schema.float
            ~doc:
              "From the top edge of the candle down, in the units of halfWidth."
            (fun (drip : Look.drip) -> drip.drip_length)
        ; field "width" Schema.float
            ~doc:"Its radius at the top edge, in the units of halfWidth."
            (fun (drip : Look.drip) -> drip.drip_width)
        ]
  in
  let body_typ =
    Schema.obj "KeeperPortraitBody"
      ~fields:
        [ field "wax"
            (enum "KeeperPortraitWax" wax_name Look.all_wax)
            (fun (body : Look.body) -> body.wax)
        ; field "halfWidth" Schema.float
            ~doc:
              "Half the width of the candle, in the units of the drawing. \
               halfHeight, corner, flameLean and the drips are in the same units."
            (fun (body : Look.body) -> body.half_width)
        ; field "halfHeight" Schema.float (fun (body : Look.body) ->
              body.half_height)
        ; field "corner" Schema.float
            ~doc:"The radius of the candle's corners."
            (fun (body : Look.body) -> body.corner)
        ; field "drips"
            (Schema.list (Schema.non_null drip_typ))
            (fun (body : Look.body) -> body.drips)
        ; field "flame"
            (enum "KeeperPortraitFlame" flame_name Look.all_flames)
            (fun (body : Look.body) -> body.flame)
        ; field "flameSize" Schema.float
            ~doc:"1 is the reference flame."
            (fun (body : Look.body) -> body.flame_size)
        ; field "flameLean" Schema.float
            ~doc:
              "How far to the side the tip of the flame is. Negative is to the \
               left."
            (fun (body : Look.body) -> body.flame_lean)
        ; field "twinFlame" Schema.bool (fun (body : Look.body) ->
              body.twin_flame)
        ; field "horns"
            (enum "KeeperPortraitHorns" horns_name Look.all_horn_styles)
            (fun (body : Look.body) -> body.horns)
        ; field "hornColour"
            (enum "KeeperPortraitHornColour" horn_colour_name
               Look.all_horn_colours)
            (fun (body : Look.body) -> body.horn_colour)
        ; field "hornLength" Schema.float
            ~doc:"1 is the reference length."
            (fun (body : Look.body) -> body.horn_length)
        ; field "eyes"
            (enum "KeeperPortraitEyes" eyes_name Look.all_eyes)
            (fun (body : Look.body) -> body.eyes)
        ; field "mouth"
            (enum "KeeperPortraitMouth" mouth_name Look.all_mouths)
            (fun (body : Look.body) -> body.mouth)
        ; field "blush" Schema.bool (fun (body : Look.body) -> body.blush)
        ]
  in
  let ready_typ =
    Schema.obj "KeeperPortraitReady"
      ~fields:
        [ field "equipment" equipment_typ (fun portrait -> portrait.equipment)
        ; field "style"
            (enum "KeeperPortraitStyle" style_name Style.all)
            (fun portrait -> Style.of_name portrait.keeper)
        ; field "body" body_typ (fun portrait ->
              Look.body_of_name portrait.keeper)
        ]
  in
  let unavailable_typ =
    Schema.obj "KeeperPortraitUnavailable"
      ~fields:[ field "reason" Schema.string (fun (reason : string) -> reason) ]
  in
  let reading_typ = Schema.union "KeeperPortraitReading" in
  let as_ready = Schema.add_type reading_typ ready_typ in
  let as_unavailable = Schema.add_type reading_typ unavailable_typ in
  let inject = function
    | Ready portrait -> as_ready portrait
    | Unavailable reason -> as_unavailable reason
  in
  (reading_typ, inject)
