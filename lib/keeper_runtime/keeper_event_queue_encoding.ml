(* Yojson 3 can read NaN and infinities back from its formatter, while
   its compact writer rejects them even with [std:false]. The fallback
   is for previously stored values. It grants no admission authority. *)
let encode ~single_line json =
  match Yojson.Safe.to_string json with
  | bytes -> bytes
  | exception Yojson.Json_error _ ->
    let formatted = Yojson.Safe.pretty_to_string json in
    if single_line then
      (* Literal CR and LF inside strings are already escaped. *)
      String.map (function '\n' | '\r' -> ' ' | ch -> ch) formatted
    else formatted

let snapshot json = encode ~single_line:false json
let line json = encode ~single_line:true json
