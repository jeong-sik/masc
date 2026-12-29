let message_blocks = 50
let block_id_chars = 255
let heading_chars = 150
let section_fields = 10
let section_field_chars = 2_000
let context_elements = 10
let image_title_chars = 2_000
let card_body_chars = 200
let card_actions = 3
let carousel_cards = 10
let plan_tasks = 50
let actions = 25
let context_actions = 5
let session_title_chars = 200
let markdown_text_chars = 12_000
let text_object_chars = 3_000
let static_options = 100
let choice_options = 10
let overflow_options = 5
let option_label_chars = 75
let option_value_chars = 150
let option_url_chars = 3_000
let input_label_chars = 2_000
let section_text_chars = text_object_chars
let video_credit_chars = 49
let video_text_chars = 199
let button_label_chars = 75
let button_url_chars = 3_000
let button_prompt_chars = 4_000
let button_disabled_reason_chars = 150
let button_value_chars = 2_000
let image_url_chars = 3_000
let alt_text_chars = 2_000
let charts_per_message = 2
let chart_title_chars = 50
let chart_axis_label_chars = 50
let chart_name_chars = 20
let chart_series = 12
let chart_points = 20
let chart_slices = 12
let max_columns = 20
let table_rows = 100
let table_chars = 10_000
let data_table_min_rows = 2
let data_table_rows = 201
let data_table_chars = 20_000
let data_table_page_size = 100

(* Slack does not say which unit its limits count. A character past the
   Basic Multilingual Plane, such as most emoji, is one code point and two
   UTF-16 units, so counting UTF-16 units keeps a text within the limit
   under either reading. A refused block would fail the whole answer. *)
let character_units uchar = if Uchar.to_int uchar > 0xFFFF then 2 else 1

(* The byte where the first [limit] units of [text] end, and their number. *)
let first_units ~limit text =
  let rec walk pos count =
    if pos >= String.length text then pos, count
    else
      let decoded = String.get_utf_8_uchar text pos in
      let next = count + character_units (Uchar.utf_decode_uchar decoded) in
      if next > limit then pos, count
      else walk (pos + Uchar.utf_decode_length decoded) next
  in
  walk 0 0
;;

let utf_16_units text = snd (first_units ~limit:max_int text)
let cut ~limit text = String.sub text 0 (fst (first_units ~limit text))
