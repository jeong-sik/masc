let session_title_chars = 200
let markdown_text_chars = 12_000
let section_text_chars = 3_000
let button_value_chars = 2_000
let charts_per_message = 2
let max_columns = 20
let table_rows = 100
let table_chars = 10_000
let data_table_rows = 201
let data_table_chars = 20_000
let data_table_page_size = 100

(* Slack does not say which unit its limits count. A character past the
   Basic Multilingual Plane, such as most emoji, is one code point and two
   UTF-16 units, so counting UTF-16 units keeps a name within the limit
   under either reading. A refused chart would fail the whole answer. *)
let utf_16_units text =
  let rec walk pos count =
    if pos >= String.length text then count
    else
      let decoded = String.get_utf_8_uchar text pos in
      let units = if Uchar.to_int (Uchar.utf_decode_uchar decoded) > 0xFFFF then 2 else 1 in
      walk (pos + Int.max 1 (Uchar.utf_decode_length decoded)) (count + units)
  in
  walk 0 0
;;
