module Look = Keeper_portrait_look

type slot = Face | Neck | Head | Hand | Base | Back [@@deriving enumerate]

type t =
  | Face_item of Look.face_item
  | Neck_item of Look.neck_item
  | Head_item of Look.head_item
  | Hand_item of Look.hand_item
  | Base_item of Look.base_item
  | Back_item of Look.back_item

let face_item = function
  | Look.Bare_face -> None
  | (Look.Glasses | Look.Shades | Look.Eye_patch | Look.Plaster | Look.Freckles | Look.Beard | Look.Monocle) as item ->
    Some (Face_item item)

let neck_item = function
  | Look.Bare_neck -> None
  | (Look.Scarf | Look.Bow_tie | Look.Medal | Look.Pearl_collar) as item -> Some (Neck_item item)

let head_item = function
  | Look.Bare_head -> None
  | (Look.Bow | Look.Crown | Look.Beanie | Look.Beret | Look.Sprout) as item -> Some (Head_item item)

let hand_item = function
  | Look.Empty_hand -> None
  | (Look.Book | Look.Mug | Look.Quill | Look.Lantern | Look.Hourglass) as item -> Some (Hand_item item)

let base_item = function
  | Look.No_dish -> None
  | Look.Dish _ as item -> Some (Base_item item)

let back_item = function
  | Look.Bare_back -> None
  | (Look.Leaf_wings | Look.Moth_wings | Look.Satchel) as item -> Some (Back_item item)

let all =
  List.filter_map face_item Look.all_face_items
  @ List.filter_map neck_item Look.all_neck_items
  @ List.filter_map head_item Look.all_head_items
  @ List.filter_map hand_item Look.all_hand_items
  @ List.filter_map base_item Look.all_base_items
  @ List.filter_map back_item Look.all_back_items

let slots = all_of_slot

let slot = function
  | Face_item _ -> Face
  | Neck_item _ -> Neck
  | Head_item _ -> Head
  | Hand_item _ -> Hand
  | Base_item _ -> Base
  | Back_item _ -> Back

let slot_id = function
  | Face -> "face"
  | Neck -> "neck"
  | Head -> "head"
  | Hand -> "hand"
  | Base -> "base"
  | Back -> "back"

let slot_of_id id = List.find_opt (fun slot -> String.equal (slot_id slot) id) slots

let empty_id = function
  | Face -> "bare_face"
  | Neck -> "bare_neck"
  | Head -> "bare_head"
  | Hand -> "empty_hand"
  | Base -> "no_dish"
  | Back -> "bare_back"

let id = function
  | Face_item Look.Glasses -> "glasses"
  | Face_item Look.Shades -> "shades"
  | Face_item Look.Eye_patch -> "eye_patch"
  | Face_item Look.Plaster -> "plaster"
  | Face_item Look.Freckles -> "freckles"
  | Face_item Look.Beard -> "beard"
  | Neck_item Look.Scarf -> "scarf"
  | Neck_item Look.Bow_tie -> "bow_tie"
  | Neck_item Look.Medal -> "medal"
  | Head_item Look.Bow -> "bow"
  | Head_item Look.Crown -> "crown"
  | Head_item Look.Beanie -> "beanie"
  | Hand_item Look.Book -> "book"
  | Hand_item Look.Mug -> "mug"
  | Hand_item Look.Quill -> "quill"
  | Base_item (Look.Dish Look.Gilt) -> "dish_gilt"
  | Base_item (Look.Dish Look.Silver) -> "dish_silver"
  | Base_item (Look.Dish Look.Oak) -> "dish_oak"
  | Face_item Look.Monocle -> "monocle"
  | Neck_item Look.Pearl_collar -> "pearl_collar"
  | Head_item Look.Beret -> "beret"
  | Head_item Look.Sprout -> "sprout"
  | Hand_item Look.Lantern -> "lantern"
  | Hand_item Look.Hourglass -> "hourglass"
  | Base_item (Look.Dish Look.Jade_stone) -> "dish_jade"
  | Base_item (Look.Dish Look.Porcelain) -> "dish_porcelain"
  | Back_item Look.Leaf_wings -> "leaf_wings"
  | Back_item Look.Moth_wings -> "moth_wings"
  | Back_item Look.Satchel -> "satchel"
  (* Construction is private. The constructors' helpers exclude these
     empty-slot values before a catalog item can leave this module. *)
  | Face_item Look.Bare_face | Neck_item Look.Bare_neck
  | Head_item Look.Bare_head | Hand_item Look.Empty_hand | Base_item Look.No_dish
  | Back_item Look.Bare_back ->
    invalid_arg "Keeper_portrait_item.id: an empty slot is not an item"

let of_id value = List.find_opt (fun item -> String.equal (id item) value) all

let in_slot (equipment : Look.equipment) = function
  | Face -> face_item equipment.face
  | Neck -> neck_item equipment.neck
  | Head -> head_item equipment.head
  | Hand -> hand_item equipment.hand
  | Base -> base_item equipment.base
  | Back -> back_item equipment.back

let preview item (equipment : Look.equipment) =
  match item with
  | Face_item face -> { equipment with face }
  | Neck_item neck -> { equipment with neck }
  | Head_item head -> { equipment with head }
  | Hand_item hand -> { equipment with hand }
  | Base_item base -> { equipment with base }
  | Back_item back -> { equipment with back }
