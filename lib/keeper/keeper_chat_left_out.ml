(* Names are newest first. *)
type t =
  { unsent : string list
  ; unconfirmed : string list
  ; unread : int
  }

let empty = { unsent = []; unconfirmed = []; unread = 0 }

let files t status names =
  match status with
  | Connector_laws.Shared _ -> t
  | Unshared -> { t with unsent = List.rev_append names t.unsent }
  | Share_unknown -> { t with unconfirmed = List.rev_append names t.unconfirmed }
;;

let unread t = { t with unread = t.unread + 1 }

(* A reply can hold dozens of files. The rest are counted, so that the notice
   stays one short message. *)
let max_names = 10

let listed names =
  (* Code style keeps a name such as [_a_b_.png] as it is. A name can hold the
     mark that would end it. *)
  let quoted name = "`" ^ String.map (function '`' -> '\'' | c -> c) name ^ "`" in
  let shown = String.concat ", " (List.map quoted (List.take max_names names)) in
  match List.length names - max_names with
  | more when more > 0 -> Printf.sprintf "%s 외 %d개" shown more
  | _ -> shown
;;

let notice t =
  let line label = function
    | [] -> []
    | names -> [ label ^ ": " ^ listed (List.rev names) ]
  in
  let lines =
    line "파일을 올리지 못했습니다" t.unsent
    @ line "파일이 올라갔는지 확인하지 못했습니다" t.unconfirmed
    @ if t.unread = 0 then [] else [ Printf.sprintf "파일 %d개를 읽지 못해 올리지 못했습니다." t.unread ]
  in
  match lines with
  | [] -> None
  | _ :: _ -> Some (String.concat "\n" lines)
;;
