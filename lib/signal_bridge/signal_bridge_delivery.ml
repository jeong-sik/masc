module Config = Signal_bridge_config
module Flow = Signal_flow_laws
module Kind = Signal_triggers.Kind
module Payload = Signal_triggers.Payload
module Protocol = Signal_triggers.Protocol
module Secret = Signal_triggers.Secret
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
  mutable drops : bool;
}

let clock_now env = Eio.Time.Mono.now (Eio.Stdenv.mono_clock env)

let create env web route =
  { env; web; route; since = clock_now env; budget = { Flow.left_over = burst; counted = 0 }; drops = false }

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

(* A signal under the id that masc knows it by. *)
type letter = { id : Sender.delivery_id; payload : Payload.t; written : Time.t }

let clock_reads t = Eio.Time.now (Eio.Stdenv.clock t.env)

let write t (kind, fields) =
  let* written = Option.to_result (Time.of_seconds (clock_reads t)) ~none:"the clock of this computer is wrong" in
  let* payload = Result.map_error unwritable (Payload.make kind fields ~observed_at:written) in
  let* id = Sender.delivery_id ("sig-" ^ Text.hex (Crypto_rng.generate 8)) in
  Ok { id; payload; written }

type answer = Took of int | Refused of string | Silent of string

(* What masc says of a letter. When it goes [again], masc may have it already,
   and most refusals do not tell. *)
let answer ~again status =
  let said = Printf.sprintf "masc answered %d" status in
  if status >= 200 && status < 300 then Took status
  else if not again then Refused said
  else match status with
    (* masc has a letter with this id. *)
    | 409 -> Took status
    (* This letter will not do, now or later: what it says, how long it is, or
       its time, which Linear has in the body. *)
    | 400 | 401 | 413 -> Refused said
    (* No letter will do now, such as while masc starts. *)
    | _ -> Silent said

(* masc takes a letter that it has already as one more copy of it, if its body
   is the same. Linear writes the time into the body, the others at most into
   what they sign (Signal_sender). *)
let post t ~again { id; payload; written } =
  let now =
    if Secret.protocol t.route.secret = Protocol.Linear_v1 then written
    else Option.value (Time.of_seconds (clock_reads t)) ~default:written in
  let request = Sender.build t.route.secret ~delivery_id:id ~now payload in
  match Trouble.attempt (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock t.env) longest_post (fun () ->
          Web.post t.web t.route.url ~headers:request.Sender.headers request.Sender.body)) with
  | Ok status -> answer ~again status
  | Error why -> Silent why

let send t signal =
  let sent = let* letter = write t signal in
    match post t ~again:false letter with
    | Took status -> Ok status
    | Refused why | Silent why -> Error why in
  match sent with
  | Ok status -> say t "delivered (%d)" status; Ok ()
  | Error why -> say t "not delivered: %s" why; Error why

let tell t signal = match send t signal with
  | Ok () | Error _ -> ()

let passes t =
  let passes = admit t in
  if passes then begin
    (* It is the first after a while that could have taken a whole burst. *)
    if t.budget.left_over = burst - signal_cost then t.drops <- false
  end
  else if not t.drops then begin
    t.drops <- true;
    say t "more signals come than pass (%d at once, then %d a second), and the rest is turned away"
      (burst / signal_cost) (1_000_000_000 / signal_cost)
  end;
  passes

let pass t signal = if passes t then tell t signal

type content = New of signal | Again of letter
type 'about left = { refused : 'about list; waiting : 'about list; unanswered : letter option }

let offers t =
  let known = ref [] in
  fun signals ->
    let before = !known in
    let now = ref [] in
    let trouble why =
      if not (List.mem why !now) then begin
        now := why :: !now;
        if not (List.mem why before) then say t "not delivered, and told again later: %s" why
      end in
    let rec go refused = function
      | [] -> known := !now; { refused; waiting = []; unanswered = None }
      | (about, content) :: rest as left ->
        let stop unanswered =
          (* What was not offered may still have its trouble. *)
          known := List.sort_uniq String.compare (!now @ before);
          { refused; waiting = List.map fst left; unanswered } in
        let letter, sent_before = match content with
          | New signal -> write t signal, None
          | Again letter -> Ok letter, Some letter in
        (match letter with
         | Error why -> trouble why; go (about :: refused) rest
         | Ok letter ->
           if not (admit t) then stop sent_before
           else match post t ~again:(Option.is_some sent_before) letter with
             | Took status -> say t "delivered (%d)" status; go refused rest
             | Refused why -> trouble why; go (about :: refused) rest
             | Silent why -> trouble why; stop (Some letter)) in
    go [] signals

let must t signal = Trouble.or_fail (send t signal)
