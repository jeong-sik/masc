type t =
  | Msx
  | Dos
[@@deriving enumerate]

let to_wire = function
  | Msx -> "msx"
  | Dos -> "dos"
;;

let of_wire raw = List.find_opt (fun machine -> String.equal (to_wire machine) raw) all

let screen_tool_name = function
  | Msx -> Msx_tool.name Msx_tool.Screen
  | Dos -> Machine_controller_contract.(dos_tool_name Dos_screen)
;;
