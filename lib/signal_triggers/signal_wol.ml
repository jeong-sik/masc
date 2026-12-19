type mac = string

let header = String.make 6 '\xff'
let repeats = 16
let packet_length = String.length header + (6 * repeats)

let packet mac = header ^ String.concat "" (List.init repeats (fun _ -> mac))

let detect raw =
  if String.length raw < packet_length then None
  else begin
    let mac = String.sub raw 6 6 in
    if String.equal (String.sub raw 0 packet_length) (packet mac) then Some mac else None
  end

let to_string mac = String.concat ":" (List.init 6 (fun index -> Printf.sprintf "%02x" (Char.code mac.[index])))

let hex_value = function
  | '0' .. '9' as digit -> Some (Char.code digit - Char.code '0')
  | 'a' .. 'f' as digit -> Some (Char.code digit - Char.code 'a' + 10)
  | 'A' .. 'F' as digit -> Some (Char.code digit - Char.code 'A' + 10)
  | _ -> None

let without separator text = String.concat "" (String.split_on_char separator text)

let of_string text =
  let cleaned = without '-' (without ':' (Signal_text.strip text)) in
  let rec bytes index acc =
    if index = String.length cleaned then Some (String.concat "" (List.rev acc))
    else
      match (hex_value cleaned.[index], hex_value cleaned.[index + 1]) with
      | Some high, Some low -> bytes (index + 2) (String.make 1 (Char.chr ((high * 16) + low)) :: acc)
      | None, (None | Some _) | Some _, None -> None in
  if String.length cleaned <> 12 then None else bytes 0 []
