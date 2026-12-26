module Laws = Radio_web_laws

type message = Said of Yojson.Safe.t | Last

type listener = {
  channel : string;
  client : string;
  mutable waiting : message list;
  arrived : Eio.Condition.t;
}

type t = { mutable here : listener list; mutable said : int; mutable closed : bool }
type heard = News of Yojson.Safe.t | Quiet | Over

let most = 256
let most_each = 8
let most_waiting = 32
let everybody = "*"
let create () = { here = []; said = 0; closed = false }

let count t = List.length t.here

type refusal = Client_full | Station_full

let join t ~channel ~client =
  let here = List.map (fun other -> other.client) t.here in
  match Laws.subscribe String.equal t.closed most most_each client here with
  | Laws.Welcome ->
    let listener = { channel; client; waiting = []; arrived = Eio.Condition.create () } in
    t.here <- listener :: t.here;
    Ok listener
  | Enough -> Error Client_full
  | Full -> Error Station_full

let leave t listener = t.here <- List.filter (fun other -> other != listener) t.here

let tell message listener =
  listener.waiting <- Laws.waits most_waiting listener.waiting message;
  Eio.Condition.broadcast listener.arrived

let thousandths at = Float.round (at *. 1000.) /. 1000.

let say t ~channel ~category ~reason more ~at =
  if t.here <> [] then begin
    t.said <- t.said + 1;
    let news =
      `Assoc
        ([ "seq", `Int t.said; "channel", `String (Option.value channel ~default:everybody);
           "category", `String category; "reason", `String reason; "ts", `Float (thousandths at) ] @ more) in
    let concerned listener = Option.fold channel ~none:true ~some:(String.equal listener.channel) in
    List.iter (tell (Said news)) (List.filter concerned t.here)
  end

(* Check the queue after waiting. An arrival at the deadline is heard
   before a keepalive can be sent. *)
let rec hear clock listener ~quiet =
  match listener.waiting with
  | message :: later ->
    listener.waiting <- later;
    (match message with Said news -> News news | Last -> Over)
  | [] ->
    let arrived () = Eio.Condition.await_no_mutex listener.arrived; Ok () in
    (match Eio.Time.with_timeout clock quiet arrived, listener.waiting with
     | Error `Timeout, [] -> Quiet
     | (Ok () | Error `Timeout), _ -> hear clock listener ~quiet)

let close t =
  t.closed <- true;
  List.iter (tell Last) t.here;
  t.here <- []
