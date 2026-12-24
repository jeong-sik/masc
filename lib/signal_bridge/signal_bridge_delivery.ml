module Config = Signal_bridge_config
module Flow = Signal_flow_laws
module Kind = Signal_triggers.Kind
module Payload = Signal_triggers.Payload
module Sender = Signal_triggers.Sender
module Text = Signal_triggers.Text
module Time = Signal_triggers.Time
module Trouble = Signal_bridge_trouble
module Web = Signal_bridge_web

let ( let* ) = Result.bind

(* Nanoseconds. *)
let signal_cost = 50_000_000
let burst = 40 * signal_cost

type t = {
  env : Eio_unix.Stdenv.base;
  web : Web.t;
  route : Config.route;
  since : Mtime.t;
  mutable budget : Flow.budget;
}

let clock_now env = Eio.Time.Mono.now (Eio.Stdenv.mono_clock env)

let create env web route =
  { env; web; route; since = clock_now env; budget = { Flow.left_over = burst; counted = 0 } }

let env t = t.env
let web t = t.web
let now t = Int64.to_int (Mtime.Span.to_uint64_ns (Mtime.span t.since (clock_now t.env)))
let say t format = Printf.ksprintf (fun text -> Printf.eprintf "signal %s: %s\n%!" t.route.id text) format

let troubles t =
  let last = ref None in
  fun now ->
    (match now with
     | Some why when not (Option.equal String.equal now !last) -> say t "%s" why
     | Some _ | None -> ());
    last := now

let admit t =
  let passes, budget = Flow.spend signal_cost burst (now t) t.budget in
  t.budget <- budget;
  passes

type signal = Kind.t * (string * Yojson.Safe.t) list

let unwritable = function
  | Signal_triggers.Json.Not_finite number -> Printf.sprintf "the signal holds the number %h" number
  | Signal_triggers.Json.Not_utf8 -> "the signal holds text that is not UTF-8"
  | Signal_triggers.Json.Repeated_key key -> Printf.sprintf "the signal names %S twice" key
  | Signal_triggers.Json.Not_an_int -> "the signal holds a number that is none"

let longest_post = 5.

let post t (kind, fields) =
  let clock = Eio.Stdenv.clock t.env in
  let* now = Option.to_result (Time.of_seconds (Eio.Time.now clock)) ~none:"the clock of this computer is wrong" in
  let* payload = Result.map_error unwritable (Payload.make kind fields ~observed_at:now) in
  let* delivery_id = Sender.delivery_id ("sig-" ^ Text.hex (Crypto_rng.generate 8)) in
  let request = Sender.build t.route.secret ~delivery_id ~now payload in
  let* status = Trouble.attempt (fun () ->
      Eio.Time.with_timeout_exn clock longest_post (fun () ->
          Web.post t.web t.route.url ~headers:request.Sender.headers request.Sender.body)) in
  if status >= 200 && status < 300 then Ok status else Error (Printf.sprintf "masc answered %d" status)

let send t signal = match post t signal with
  | Ok status -> say t "delivered (%d)" status; Ok ()
  | Error why -> say t "not delivered: %s" why; Error why

let tell t signal = match send t signal with
  | Ok () | Error _ -> ()

let must t signal = Trouble.or_fail (send t signal)
