type body = { sha256 : string; length : int }
type reading = { context : Digestif.SHA256.ctx; read : int }

let reading = { context = Digestif.SHA256.empty; read = 0 }
let feed reading chunk = { context = Digestif.SHA256.feed_string reading.context chunk; read = reading.read + String.length chunk }
let body reading = { sha256 = Digestif.SHA256.(to_hex (get reading.context)); length = reading.read }

type 'failure t =
  | Fetched of { status : int; body : body; etag : string option; content_type : string option }
  | Refused of { status : int; etag : string option; content_type : string option }
  | Failed of 'failure

let fetched ~status ~etag ~content_type body = Fetched { status; body; etag; content_type }
let refused ~status ~etag ~content_type = Refused { status; etag; content_type }
let failed failure = Failed failure

let first_ok = 200
let first_not_ok = 400

let status = function Fetched { status; _ } | Refused { status; _ } -> Some status | Failed _ -> None
let ok = function Fetched { status; _ } -> status >= first_ok && status < first_not_ok | Refused _ | Failed _ -> false

type 'failure event =
  | Status_changed of { previous : 'failure t; now : 'failure t }
  | Content_changed of { status : int; previous : body; body : body; etag : string option; content_type : string option }

let diff ~previous now =
  if (not (Option.equal Int.equal (status previous) (status now))) || ok previous <> ok now then
    Some (Status_changed { previous; now })
  else
    match previous, now with
    | Fetched { body = previous; _ }, Fetched { status; body; etag; content_type }
      when ok now && not (String.equal previous.sha256 body.sha256) ->
      Some (Content_changed { status; previous; body; etag; content_type })
    | (Fetched _ | Refused _ | Failed _), (Fetched _ | Refused _ | Failed _) -> None

let transport = "http_poll"
let text_or_null = function Some text -> `String text | None -> `Null
let int_or_null = function Some value -> `Int value | None -> `Null

let error ~describe = function
  | Fetched _ -> `Null
  | Refused { status; _ } -> `String (Printf.sprintf "HTTP %d" status)
  | Failed failure -> `String (describe failure)

let signal ~url ~describe event =
  let name, fields =
    match event with
    | Status_changed { previous; now } ->
      ( "status_changed",
        [
          ("previous_status", int_or_null (status previous));
          ("status", int_or_null (status now));
          ("ok", `Bool (ok now));
          ("error", error ~describe now);
        ] )
    | Content_changed { status; previous; body; etag; content_type } ->
      ( "content_changed",
        [
          ("status", `Int status);
          ("previous_sha256", `String previous.sha256);
          ("body_sha256", `String body.sha256);
          ("body_bytes", `Int body.length);
          ("etag", text_or_null etag);
          ("content_type", text_or_null content_type);
        ] ) in
  (Signal_kind.Http_poll, ("transport", `String transport) :: ("event", `String name) :: ("url", `String url) :: fields)
