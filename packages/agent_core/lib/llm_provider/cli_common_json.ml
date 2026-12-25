let member_str key json =
  Yojson.Safe.Util.(json |> member key |> to_string_option) |> Option.value ~default:""
;;

let member_int key json =
  Yojson.Safe.Util.(json |> member key |> to_int_option) |> Option.value ~default:0
;;

let member_bool key json =
  Yojson.Safe.Util.(json |> member key |> to_bool_option) |> Option.value ~default:false
;;
