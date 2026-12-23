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

let without separator text = String.concat "" (String.split_on_char separator text)

let of_string text =
  let cleaned = without '-' (without ':' (Signal_text.strip text)) in
  if String.length cleaned <> 12 || not (String.for_all Char.Ascii.is_hex_digit cleaned) then None
  else
    let digit index = Char.Ascii.hex_digit_to_int cleaned.[index] in
    Some (String.init 6 (fun index -> Char.chr ((digit (2 * index) * 16) + digit ((2 * index) + 1))))
