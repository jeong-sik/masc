(* A server on loopback that plays the installation an account server reads. It
   records what each request sent and answers what the test says. It reads one
   GET from each connection and closes it. *)

type seen =
  { target : string  (** The path and query of the request line. *)
  ; headers : (string * string) list  (** Names in lowercase. *)
  }

type t =
  { port : int
  ; mutable answer : string -> int * (string * string) list * string
        (** From the target, a status, the headers and a body.
            [Location] and [Connection] are added, and [Content-Length]
            unless the headers name one, so an answer can promise another
            length than it sends. *)
  ; mutable location : string option
        (** Sent as the [Location] header of every answer, when set. *)
  ; mutable received : seen list  (** Newest first. *)
  }

let max_request_bytes = 64 * 1024

let read_headers reader =
  let rec loop read =
    match Eio.Buf_read.line reader with
    | "" -> List.rev read
    | line ->
      (match String.index_opt line ':' with
       | Some colon ->
         let name = String.lowercase_ascii (String.sub line 0 colon) in
         let value =
           String.trim (String.sub line (colon + 1) (String.length line - colon - 1))
         in
         loop ((name, value) :: read)
       | None -> failwith ("shared origin stub: the header line " ^ line))
  in
  loop []
;;

let serve_one t flow =
  let reader = Eio.Buf_read.of_flow ~max_size:max_request_bytes flow in
  let target =
    match String.split_on_char ' ' (Eio.Buf_read.line reader) with
    | [ "GET"; target; (_ : string) ] -> target
    | words -> failwith ("shared origin stub: the request line " ^ String.concat " " words)
  in
  let headers = read_headers reader in
  t.received <- { target; headers } :: t.received;
  let status, answer_headers, body = t.answer target in
  let header_lines =
    String.concat
      ""
      (List.map
         (fun (name, value) -> Printf.sprintf "%s: %s\r\n" name value)
         answer_headers)
  in
  let length_header =
    if List.exists
         (fun (name, (_ : string)) ->
            String.equal (String.lowercase_ascii name) "content-length")
         answer_headers
    then ""
    else Printf.sprintf "Content-Length: %d\r\n" (String.length body)
  in
  let location_header =
    match t.location with
    | Some location -> Printf.sprintf "Location: %s\r\n" location
    | None -> ""
  in
  Eio.Flow.copy_string
    (Printf.sprintf
       "HTTP/1.1 %d Stub\r\n\
        %s%s\
        %sConnection: close\r\n\
        \r\n\
        %s"
       status
       header_lines
       length_header
       location_header
       body)
    flow
;;

let json_answer (status, body) =
  status, [ "Content-Type", "application/json" ], body
;;

(* Listens on a free loopback port until [sw] ends. A request is answered 200
   with an empty object until {!answers} says otherwise. *)
let start ~sw ~net =
  let socket =
    Eio.Net.listen
      ~sw
      ~backlog:16
      ~reuse_addr:true
      net
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix (_ : string) -> failwith "shared origin stub: not a TCP socket"
  in
  let t =
    { port
    ; answer = (fun (_ : string) -> json_answer (200, "{}"))
    ; location = None
    ; received = []
    }
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      Eio.Net.accept_fork
        ~sw
        socket
        ~on_error:(fun error ->
          Printf.eprintf "shared origin stub: %s\n%!" (Printexc.to_string error))
        (fun flow _address -> serve_one t flow);
      accept ()
    in
    accept ());
  t
;;

let url t = Printf.sprintf "http://127.0.0.1:%d" t.port

(* What every later request is answered, until the next call: a status and a
   JSON body. *)
let answers t answer = t.answer <- (fun target -> json_answer (answer target))

(* As {!answers}, with the headers of each answer, for bytes. *)
let answers_with t answer = t.answer <- answer

(* Every later answer carries this [Location] header. *)
let redirects t ~location = t.location <- Some location

(* The requests received since the last call, oldest first. *)
let take t =
  let received = List.rev t.received in
  t.received <- [];
  received
;;
