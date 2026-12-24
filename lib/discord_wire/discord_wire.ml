module Snowflake = struct
  type t = int64

  let to_string id = Printf.sprintf "%Lu" id
  let max_digits = String.length (to_string Int64.minus_one)

  let of_string source =
    if String.length source > max_digits then None
    else
      match Int64.of_string_opt ("0u" ^ source) with
      | Some id when id <> 0L && String.equal (to_string id) source -> Some id
      | Some _ | None -> None

  let is_valid source = Option.is_some (of_string source)
end

let max_files_per_message = 10
