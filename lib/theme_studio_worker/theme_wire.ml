module Call = Lane_addon_call_context
module Catalog = Theme_catalog
module Palette = Theme_palette
module Request = Theme_request
module Rpc = Mcp_protocol.Mcp_types
module Wire = Lane_worker_reply
open Argument_shape

type context = string * string

let context =
  closed (let+ instance = need "instance_id" text
          and+ incarnation = need "incarnation" text in instance, incarnation)

(* The presence of records keeps the installation operator-only. Neither
   list gives the worker access to a single record or source. *)
let observe =
  let sources = need "sources" nothing_in_it in
  let binding = closed (let+ () = sources and+ () = need "records" nothing_in_it in ()) in
  closed (let+ target = need "context" context
          and+ () = need "binding" binding
          and+ () = sources in target)

let fixed value =
  text |> marked ("const", `String value)
       |> checked (fun actual -> if String.equal value actual then Ok () else Error "is invalid")

let act =
  let action =
    closed (let+ () = need "kind" (fixed "compose")
            and+ brief = need "brief" Request.brief in brief)
    |> marked ("title", `String "팔레트 만들기")
    |> told "팔레트 한 가지를 요청합니다. 직접 고를 때까지 현재 화면은 그대로 유지됩니다." in
  closed (let+ target = need "context" context
          and+ request_id = need "request_id" text
          and+ brief = need "action" action in target, request_id, brief)
  |> marked (Lane_action_wire.required_output_marker, `String Request.output_name)

let listing = closed (may "after" text)

let delivery =
  (* Keep the raw result for terminal rejection even if its shape is wrong. *)
  closed (let+ id = need "request_id" text
          and+ result = need "result" (marked ("type", `String "object") anything) in id, result)

let page_kind = "palette_page"

let older =
  closed (let+ () = need "kind" (fixed page_kind)
          and+ before = need "before" Palette.identifier in before)

let tool ?output_schema ~read_only name description shape : Rpc.tool =
  { name; description = Some description; input_schema = schema shape; output_schema;
    title = None; icon = None; execution = None;
    annotations = Some { title = None; read_only_hint = Some read_only;
                         destructive_hint = Some false; idempotent_hint = Some true;
                         open_world_hint = Some false } }

let tools =
  [ tool "lane_observe" "Show recent palettes and the latest request." observe
      ~read_only:false ~output_schema:Addon_worker.output_schema;
    tool "lane_act" "Request one palette from a design brief." act ~read_only:false;
    tool "lane_host_requests" "Read pending Exact requests after the last request ID." listing ~read_only:true;
    tool "lane_host_result" "Settle one palette request." delivery ~read_only:false;
    tool Call.operator_tool "Read older palettes before the given palette ID." older ~read_only:true ]

type reply = Rpc.tool_result
type frame = { id : Mcp_protocol.Jsonrpc.id option; max_reply_bytes : int }

let success label structured = Wire.text ~structured ~is_error:false label
let observed = success "Theme Studio"
let action transfer result output =
  success "compose" (Lane_action_wire.worker_answer transfer ~result ~output)
let confirmed transfer id = action transfer (Ok (`Assoc ["request_id", `String id]))
let refused transfer reason = action transfer (Error (`Assoc ["reason", `String reason])) `Null
let delivered accepted = success "delivery" (`Assoc ["accepted", `Bool accepted])

(* Try the full SQL page first. Otherwise, keep a contiguous prefix so that
   the last ID unambiguously resumes the same ordering. Never claim that a
   nonempty listing is finished when its first record cannot fit. *)
let pack frame values render =
  let count = List.length values in
  let try_size n =
    let selected = List.take n values in
    match render ~truncated:(n < count) selected with
    | Some reply when Wire.bytes ?id:frame.id reply <= frame.max_reply_bytes -> Some reply
    | Some _ | None -> None in
  let rec largest low high best =
    if low > high then best
    else
      let n = low + (high - low) / 2 in
      match try_size n with
      | None -> largest low (n - 1) best
      | Some _ as better -> largest (n + 1) high better in
  match try_size count with
  | Some reply -> Ok reply
  | None -> Option.to_result ~none:"a Theme Studio entry exceeds max_reply_bytes"
              (largest 1 (count - 1) None)

let requests frame requests =
  pack frame requests (fun ~truncated:_ values ->
      Some (success "requests" (`Assoc ["requests", `List values])))

let next_before ~more entries =
  match more, List.rev entries with
  | true, (_, (last : Palette.t)) :: _ -> `String last.id
  | false, (_ :: _ | []) | true, [] -> `Null

let operator kind fields =
  success kind (`Assoc (Call.operator_effect Reads_only :: ("kind", `String kind) :: fields))

let unavailable = operator "palette_unavailable" []

let page frame (page : Catalog.page) =
  pack frame page.palettes (fun ~truncated entries ->
      Some (operator page_kind [
          "palettes", `List (List.map (fun (_, palette) -> Palette.to_json palette) entries);
          "next_before", next_before ~more:(truncated || page.more) entries ]))

let row ~lane ~subject ~title ~at fields =
  `Assoc [ "id", `String (lane ^ "/" ^ subject); "lane_id", `String lane;
           "subject_id", `String subject; "title", `String title; "kind", `String "value";
           "observed_at", `Float at; "clock", `Null; "actor", `Null;
           "fields", `Assoc fields; "evidence", `List []; "related_ids", `List [] ]

let palette_row (at, (palette : Palette.t)) =
  row ~lane:"themes/palettes" ~subject:palette.id ~at ~title:palette.name
    ["palette", Palette.to_json palette]

let status_row (view : Catalog.observation) cursor =
  let state, reason = match view.latest with
    | Idle -> "idle", `Null
    | Pending -> "pending", `Null
    | Published -> "published", `Null
    | Rejected reason -> "rejected", `String (Request.reason reason) in
  row ~lane:"themes/status" ~subject:"studio" ~at:view.at ~title:"최근 작업"
    [ "state", `String state; "reason", reason; "pending", `Int view.pending;
      "total", `Int view.total; "next_before", cursor ]

let observation frame ~instance_id wrap (view : Catalog.observation) =
  pack frame view.page.palettes (fun ~truncated entries ->
      let cursor = next_before ~more:(truncated || view.page.more) entries in
      let rows = status_row view cursor :: List.map palette_row entries in
      let packet = `Assoc ["rows", `List rows; "coverage", `List []] in
      let encoded_bytes = String.length (Yojson.Safe.to_string packet) in
      match Wire.observation_bytes ~instance_id ~seq:max_int ~encoded_bytes
              ~related_ids:(fun _ -> []) rows with
      | Ok size when size <= Int64.of_int frame.max_reply_bytes -> Some (wrap packet)
      | Ok _ | Error _ -> None)
