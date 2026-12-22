type t =
  { unsent : int
  ; unconfirmed : int
  ; unread : int
  }

let empty = { unsent = 0; unconfirmed = 0; unread = 0 }

let files t status ~count =
  match status with
  | Connector_laws.Shared _ -> t
  | Unshared -> { t with unsent = t.unsent + count }
  | Share_unknown -> { t with unconfirmed = t.unconfirmed + count }
;;

let unread t = { t with unread = t.unread + 1 }

let notice t =
  let line count format = if count = 0 then [] else [ Printf.sprintf format count ] in
  match
    line t.unsent "파일 %d개를 올리지 못했습니다."
    @ line t.unconfirmed "파일 %d개가 올라갔는지 확인하지 못했습니다."
    @ line t.unread "파일 %d개를 읽지 못해 올리지 못했습니다."
  with
  | [] -> None
  | lines -> Some (String.concat "\n" lines)
;;
