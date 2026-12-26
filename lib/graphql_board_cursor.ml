open Result.Syntax
module Relay = Graphql_relay_connection

let stamp = Relay.encode_float_bits_hex
let read_stamp = Relay.decode_float_bits_hex
let refused = Error "not a place in this list"
let prefix_of sort = "BoardPosts." ^ Board_dispatch.sort_order_to_string sort

(* No part of a place holds a colon: the ids of the Board have none. *)
let written ({ recent_created_at; recent_post_id } : Board_types.recent_post_key) =
  stamp recent_created_at ^ ":" ^ recent_post_id

let of_post_position (position : Board_dispatch.post_position) =
  let sort, text =
    match position with
    | Hot_position { net_vote; created_at; post_id } ->
        ( Board_dispatch.Hot
        , Printf.sprintf "%d:%s:%s" net_vote (stamp created_at) post_id )
    | Trending_position { as_of; key } ->
        ( Board_dispatch.Trending
        , Printf.sprintf "%s:%s:%s" (stamp as_of) (stamp key.score)
            (written key.written) )
    | Recent_position key -> (Board_dispatch.Recent, written key)
    | Updated_position { updated_at; post_id } ->
        (Board_dispatch.Updated, stamp updated_at ^ ":" ^ post_id)
    | Discussed_position key ->
        ( Board_dispatch.Discussed
        , Printf.sprintf "%d:%s" key.replies (written key.written) )
  in
  Relay.cursor_of_text ~prefix:(prefix_of sort) text

let read_count raw =
  match int_of_string_opt raw with
  | Some count when String.equal (Int.to_string count) raw -> Ok count
  | Some _ | None -> refused

let read_post_id raw =
  match Board_types.Post_id.of_string raw with
  | Ok id -> Ok (Board_types.Post_id.to_string id)
  | Error _ -> refused

let read_written created_at id =
  let* recent_created_at = read_stamp created_at in
  let* recent_post_id = read_post_id id in
  Ok { Board_types.recent_created_at; recent_post_id }

let post_position ~(sort_by : Board_dispatch.sort_order) cursor =
  let* text = Relay.text_of_cursor ~prefix:(prefix_of sort_by) cursor in
  match sort_by, String.split_on_char ':' text with
  | Hot, [ net_vote; created_at; id ] ->
      let* net_vote = read_count net_vote in
      let* created_at = read_stamp created_at in
      let* post_id = read_post_id id in
      Ok (Board_dispatch.Hot_position { net_vote; created_at; post_id })
  | Trending, [ as_of; score; created_at; id ] ->
      let* as_of = read_stamp as_of in
      let* score = read_stamp score in
      let* written = read_written created_at id in
      Ok (Board_dispatch.Trending_position { as_of; key = { score; written } })
  | Recent, [ created_at; id ] ->
      let* key = read_written created_at id in
      Ok (Board_dispatch.Recent_position key)
  | Updated, [ updated_at; id ] ->
      let* updated_at = read_stamp updated_at in
      let* post_id = read_post_id id in
      Ok (Board_dispatch.Updated_position { updated_at; post_id })
  | Discussed, [ replies; created_at; id ] ->
      let* replies = read_count replies in
      let* written = read_written created_at id in
      Ok (Board_dispatch.Discussed_position { replies; written })
  | (Hot | Trending | Recent | Updated | Discussed), _ -> refused

let comment_key (comment : Board.comment) =
  (comment.created_at, Board_types.Comment_id.to_string comment.id)

let comment_codec : (float * string) Relay.key_codec =
  {
    prefix = "BoardComment";
    encode_key = (fun (created_at, id) -> stamp created_at ^ ":" ^ id);
    decode_key =
      (fun text ->
        match String.split_on_char ':' text with
        | [ created_at; id ] -> (
            let* created_at = read_stamp created_at in
            match Board_types.Comment_id.of_string id with
            | Ok id -> Ok (created_at, Board_types.Comment_id.to_string id)
            | Error _ -> refused)
        | _ -> refused);
    equal_key =
      (fun (at_a, id_a) (at_b, id_b) ->
        Float.equal at_a at_b && String.equal id_a id_b);
    compare_key =
      (fun (at_a, id_a) (at_b, id_b) ->
        match Float.compare at_a at_b with
        | 0 -> String.compare id_a id_b
        | order -> order);
  }
