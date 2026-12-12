(* Same whitespace set as String.trim, without allocating a trimmed row. *)
let whitespace = function
  | ' ' | '\012' | '\n' | '\r' | '\t' -> true
  | _ -> false
;;

let has_data line = String.exists (fun c -> not (whitespace c)) line

let require_single line =
  (* Yojson writes the contents of Intlit verbatim. Escaped line breaks
     in JSON strings have already become pairs of printable characters. *)
  let has_break = String.contains line '\n' || String.contains line '\r' in
  if not (Fact_cell_laws.one_line (has_data line) has_break)
  then invalid_arg "JSONL requires one nonblank physical row"
;;
