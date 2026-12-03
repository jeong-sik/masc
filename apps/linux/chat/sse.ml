type event = {
  name : string option;
  data : string;
  id : string option;
}

type t = {
  line : Buffer.t;
  mutable after_cr : bool;  (** The last byte was a CR, so an LF right after it ends no second line. *)
  mutable first_line : bool;
  mutable name : string option;
  data : Buffer.t;
  mutable has_data : bool;
  mutable id : string option;
}

let byte_order_mark = "\xEF\xBB\xBF"

let create () =
  {
    line = Buffer.create 256;
    after_cr = false;
    first_line = true;
    name = None;
    data = Buffer.create 1024;
    has_data = false;
    id = None;
  }

let drop_prefix ~prefix s =
  if String.starts_with ~prefix s then
    String.sub s (String.length prefix) (String.length s - String.length prefix)
  else s

let dispatch t events =
  let events =
    if t.has_data then
      { name = t.name; data = Buffer.contents t.data; id = t.id } :: events
    else events
  in
  t.name <- None;
  Buffer.clear t.data;
  t.has_data <- false;
  t.id <- None;
  events

let end_line t events =
  let line = Buffer.contents t.line in
  Buffer.clear t.line;
  let line =
    if t.first_line then begin
      t.first_line <- false;
      drop_prefix ~prefix:byte_order_mark line
    end
    else line
  in
  if line = "" then dispatch t events
  else if line.[0] = ':' then events
  else begin
    let field, value =
      match String.index_opt line ':' with
      | None -> (line, "")
      | Some colon ->
        ( String.sub line 0 colon,
          drop_prefix ~prefix:" "
            (String.sub line (colon + 1) (String.length line - colon - 1)) )
    in
    (match field with
     | "data" ->
       if t.has_data then Buffer.add_char t.data '\n';
       Buffer.add_string t.data value;
       t.has_data <- true
     | "id" -> if not (String.contains value '\000') then t.id <- Some value
     | "event" -> t.name <- Some value
     | _ ->
       (* Field names are an open set of strings: the rules ignore every
          other field, retry included. *)
       ());
    events
  end

let feed t bytes =
  let events = ref [] in
  String.iter
    (fun byte ->
      let continues_crlf = t.after_cr && byte = '\n' in
      t.after_cr <- byte = '\r';
      if continues_crlf then ()
      else if byte = '\r' || byte = '\n' then events := end_line t !events
      else Buffer.add_char t.line byte)
    bytes;
  List.rev !events
