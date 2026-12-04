open Masc_desktop_chat
open Masc_desktop_session

type block_id = Saved of string | Sent | Live
type tone = User | Keeper | Event

type block = {
  id : block_id;
  title : string;
  content : string;
  tone : tone;
}

type rendered = {
  block : block;
  offset : int;
}

type t = {
  scroll : GBin.scrolled_window;
  view : GText.view;
  buffer : GText.buffer;
  heading : GText.tag;
  user : GText.tag;
  event : GText.tag;
  body : GText.tag;
  mutable keeper : string option;
  mutable rendered : rendered list;
}

let create provider ~packing =
  let scroll = GBin.scrolled_window ~hpolicy:`NEVER ~vpolicy:`AUTOMATIC ~packing () in
  let buffer = GText.buffer () in
  let view =
    GText.view ~buffer ~editable:false ~cursor_visible:false ~wrap_mode:`WORD_CHAR ~packing:scroll#add ()
  in
  Window_style.apply provider "masc-transcript" view;
  view#set_left_margin 32;
  view#set_right_margin 32;
  view#set_top_margin 20;
  view#set_bottom_margin 24;
  view#set_pixels_inside_wrap 3;
  let heading =
    buffer#create_tag [ `WEIGHT `BOLD; `SIZE_POINTS 10.; `FOREGROUND Window_style.quiet; `PIXELS_ABOVE_LINES 11;
                        `PIXELS_BELOW_LINES 4 ]
  in
  let user =
    buffer#create_tag [ `PARAGRAPH_BACKGROUND Window_style.sent_background; `LEFT_MARGIN 66; `RIGHT_MARGIN 14;
                        `FOREGROUND Window_style.accent ]
  in
  let event =
    buffer#create_tag [ `PARAGRAPH_BACKGROUND "#f3f6fb"; `LEFT_MARGIN 14; `RIGHT_MARGIN 14;
                        `FOREGROUND Window_style.quiet ]
  in
  let body = buffer#create_tag [ `PIXELS_BELOW_LINES 10; `FOREGROUND Window_style.ink ] in
  { scroll; view; buffer; heading; user; event; body; keeper = None; rendered = [] }

let tool_status = function
  | Live_reply.Running -> "실행 중"
  | Awaiting_result -> "결과 기다림"
  | Unfinished -> "끝나지 않음"

let history_block keeper (row : Keeper_chat_wire_t.keeper_chat_history_row) =
  let fallback, tone =
    match row.role with
    | "user" -> "사용자", User
    | "assistant" -> keeper, Keeper
    | "tool" -> Option.value row.tool_call_name ~default:"도구", Event
    | "request_failure" -> "전송 오류", Event
    | "system" -> "시스템", Event
    | _ -> "메시지", Event
  in
  { id = Saved row.id; title = Option.value row.speaker_name ~default:fallback; content = row.content; tone }

let chat_blocks (chat : Chat_screen.t) =
  let pending =
    Option.to_list (Option.map (fun content -> { id = Sent; title = "나"; content; tone = User }) chat.sent_text)
  in
  let live =
    match chat.live with
    | None -> []
    | Some live ->
      let tools =
        List.map (fun (tool : Live_reply.tool) -> Printf.sprintf "%s · %s" tool.name (tool_status tool.state))
          (Live_reply.tools live)
      in
      let text = Live_reply.text live in
      let content = String.concat "\n" (if text = "" then tools else tools @ [text]) in
      if content = "" then [] else [ { id = Live; title = chat.keeper; content; tone = Keeper } ]
  in
  List.map (history_block chat.keeper) chat.rows @ pending @ live

let append t block =
  let offset = t.buffer#char_count in
  let tone = match block.tone with User -> [t.user] | Event -> [t.event] | Keeper -> [] in
  t.buffer#insert ~iter:t.buffer#end_iter ~tags:(t.heading :: tone) (block.title ^ "\n");
  t.buffer#insert ~iter:t.buffer#end_iter ~tags:(t.body :: tone) (block.content ^ "\n");
  t.buffer#insert ~iter:t.buffer#end_iter "\n";
  { block; offset }

let rec common_prefix kept shown blocks =
  match shown, blocks with
  | row :: previous, block :: next when row.block = block -> common_prefix (row :: kept) previous next
  | previous, remaining -> List.rev kept, previous, remaining

let top_anchor t =
  let y = Gdk.Rectangle.y t.view#visible_rect in
  let iter, _ = t.view#get_line_at_y y in
  let offset = iter#offset in
  List.fold_left
    (fun found row -> if row.offset <= offset then Some (row.block.id, offset - row.offset) else found)
    None t.rendered

let near_end t =
  let scroll = t.scroll#vadjustment in
  scroll#upper -. scroll#page_size -. scroll#value <= 24.

let restore_anchor t (id, within) =
  match List.find_opt (fun row -> row.block.id = id) t.rendered with
  | None -> ()
  | Some row ->
    let iter = t.buffer#get_iter_at_char (row.offset + within) in
    ignore (t.view#scroll_to_iter ~use_align:true ~yalign:0. iter)

let draw t chat =
  let keeper, blocks =
    match chat with
    | None -> None, []
    | Some (chat : Chat_screen.t) -> Some chat.keeper, chat_blocks chat
  in
  let changed_keeper = t.keeper <> keeper in
  let kept, previous, remaining =
    if changed_keeper then [], t.rendered, blocks else common_prefix [] t.rendered blocks
  in
  t.keeper <- keeper;
  match previous, remaining with
  | [], [] -> ()
  | _ ->
    let prepended =
      match previous, remaining with
      | first :: _, new_first :: _ when kept = [] && first.block.id <> new_first.id ->
        List.exists (fun block -> block.id = first.block.id) remaining
      | _ -> false
    in
    let follow = changed_keeper || (near_end t && not prepended) in
    let anchor = if follow then None else top_anchor t in
    (match previous with
     | [] -> ()
     | first :: _ ->
       t.buffer#delete ~start:(t.buffer#get_iter_at_char first.offset) ~stop:t.buffer#end_iter);
    t.rendered <- kept @ List.map (append t) remaining;
    if follow then ignore (t.view#scroll_to_iter t.buffer#end_iter)
    else Option.iter (restore_anchor t) anchor
